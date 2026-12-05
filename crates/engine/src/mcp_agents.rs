//! The person's MCP servers and the agents other than graff
//! (docs/test-plans/mcp-agents.md, `protocol/desktop/mcp-agents.json`).
//!
//! graff reads the person's files itself. Grok, Devin, Hermes and
//! Antigravity are handed the person's user-level servers in their ACP
//! frame: this module works out which, by the shared rule
//! ([`harness_proto::mcp_agents::decide`]), from the user file graff keeps
//! (`<graff home>/.codegraff/mcp.json`, read entry by entry, values
//! intact) joined by name with graff's status rows (`graff mcp status
//! --json`, which carries no values); and says, for Settings and for the
//! propose tool, what each agent gets of a server.
//!
//! Values never leave the run's controls: nothing here logs, stores or
//! formats one, and the fingerprint a runtime keeps holds none.

use std::path::{Path, PathBuf};
use std::sync::Mutex;
use std::time::{Duration, Instant};

use harness_adapters::McpServer;
use harness_adapters::acp::agent_mcp::own_server_names;
use harness_proto::mcp_agents::{
    AgentContext, Decision, McpAgentDecision, Reason, SETTINGS_AGENTS, ServerFacts, decide,
    fingerprint, hands_in_frame, reach_words,
};
use harness_proto::mcp_paste::{McpDraftTransport, McpServerDraft, parse_mcp_paste};
use harness_proto::{HarnessId, McpServerRow};
use sha2::{Digest, Sha256};

/// How long an agent's start waits for graff's server states before it is
/// handed nothing (EA-4 bounds the whole start under 8 s).
pub const STATUS_BOUND: Duration = Duration::from_secs(3);
/// How long graff's states are reused while the user file is unchanged:
/// the fingerprint is worked out on every message to a parked agent, and
/// shelling out to graff each time would slow every send.
pub const STATUS_REUSE: Duration = Duration::from_secs(30);
/// A user file bigger than this is not read (nothing is handed).
const MAX_USER_FILE_BYTES: u64 = 4 * 1024 * 1024;
/// At most this many of the user file's entries are read.
const MAX_ENTRIES: usize = 256;

/// The servers handed to one run, and their digest for the runtime's
/// configuration. No `Debug` beyond the servers' own (which hides values).
#[derive(Default)]
pub struct Handed {
    pub servers: Vec<McpServer>,
    pub fingerprint: String,
}

/// graff's states, kept for [`STATUS_REUSE`] while what they depend on is
/// the same: the user file's bytes and graff's switch file's
/// (`mcp-state.json`, where `graff mcp enable|disable` keeps a server's
/// switch). Only an answer is kept: a failure is asked again next time
/// (third visit, A2).
struct Cached {
    key: [u8; 32],
    at: Instant,
    rows: Vec<McpServerRow>,
}

/// The reused states, and how many times the person changed a server
/// through Harness ([`HandedSets::forget_states`]).
#[derive(Default)]
struct States {
    cached: Option<Cached>,
    generation: u64,
}

/// Works out the handed sets for one engine.
pub struct HandedSets {
    graff_home: PathBuf,
    /// Where the agents' own configs live (the person's home).
    home: PathBuf,
    states: Mutex<States>,
}

impl HandedSets {
    pub fn new(graff_home: PathBuf, home: PathBuf) -> Self {
        Self {
            graff_home,
            home,
            states: Mutex::default(),
        }
    }

    fn user_file(&self) -> PathBuf {
        self.graff_home.join(".codegraff").join("mcp.json")
    }

    /// Where graff keeps each server's on/off switch.
    fn switch_file(&self) -> PathBuf {
        self.graff_home.join(".codegraff").join("mcp-state.json")
    }

    /// Drops graff's reused states: the person changed a server through
    /// Harness (switched, added, removed, signed in), so the next start
    /// asks graff again rather than hand what was true before.
    ///
    /// Also counts the change ([`Self::generation`]): an answer graff gave
    /// to a question asked before it isn't kept (A3), and a run handed its
    /// set before it can't be kept when graff can't say what it should
    /// have now (A2).
    pub fn forget_states(&self) {
        let mut states = self.states();
        states.cached = None;
        states.generation += 1;
    }

    /// How many times the person changed a server through Harness.
    pub fn generation(&self) -> u64 {
        self.states().generation
    }

    fn states(&self) -> std::sync::MutexGuard<'_, States> {
        self.states.lock().unwrap_or_else(|e| e.into_inner())
    }

    /// What a run of `harness` in `cwd` is handed. Nothing for an agent
    /// Harness doesn't hand servers in its frame. None when it can't be
    /// told (graff failed or hung, the user file doesn't read): the start
    /// is handed nothing, and a parked run is kept rather than replaced.
    /// The files are read off the async workers (A1: a large or hostile
    /// agent config must never stall one).
    pub async fn for_run(&self, harness: HarnessId, cwd: Option<&Path>) -> Option<Handed> {
        if !hands_in_frame(harness) {
            return Some(Handed::default());
        }
        let user_file = self.user_file();
        let read = off_worker(move || {
            read_user_file(&user_file).map(|bytes| bytes.map(|b| (user_entries(&b), b)))
        })
        .await?;
        let (drafts, bytes) = match read {
            Ok(Some(read)) => read,
            // No user file: no user-level servers, nothing to ask graff.
            Ok(None) => return Some(Handed::default()),
            Err(()) => {
                tracing::info!(
                    target: "harness_engine::mcp_agents",
                    "the user-level MCP file doesn't read; no servers handed"
                );
                return None;
            }
        };
        if drafts.is_empty() {
            return Some(Handed::default());
        }
        let rows = self.status_rows(&bytes).await?;
        let own = self.own_names(harness, cwd).await?;
        let ctx = AgentContext {
            own_names: &own,
            http_advertised: None,
        };
        let given: Vec<McpServerDraft> = drafts
            .into_iter()
            .filter(|draft| {
                let Some(row) = rows.iter().find(|r| r.name == draft.name) else {
                    return false;
                };
                let facts = ServerFacts {
                    name: &draft.name,
                    transport: transport_of(draft),
                    source: &row.source,
                    auth: &row.auth,
                    enabled: row.enabled,
                };
                decide(&facts, harness, &ctx) == Decision::Give
            })
            .collect();
        Some(Handed {
            fingerprint: fingerprint(&given),
            servers: given.iter().map(handed_server).collect(),
        })
    }

    /// `agent`'s own servers' names, read off the async workers.
    async fn own_names(&self, agent: HarnessId, cwd: Option<&Path>) -> Option<Vec<String>> {
        let home = self.home.clone();
        let cwd = cwd.map(Path::to_path_buf);
        off_worker(move || own_server_names(agent, &home, cwd.as_deref())).await
    }

    /// graff's states for the user file `bytes` holds: reused while those
    /// bytes and graff's switch file are the same, nothing was changed
    /// through Harness, and [`STATUS_REUSE`] hasn't passed; else asked for,
    /// bounded by [`STATUS_BOUND`]. A failure is never kept, and neither is
    /// an answer to a question asked before a change through Harness.
    async fn status_rows(&self, bytes: &[u8]) -> Option<Vec<McpServerRow>> {
        let asked_at = self.generation();
        let switch_file = self.switch_file();
        let switches = off_worker(move || read_user_file(&switch_file).ok().flatten()).await?;
        let mut digest = Sha256::new();
        // Each part length-prefixed, so no two pairs share a key.
        for part in [Some(bytes.to_vec()), switches] {
            match part {
                Some(part) => {
                    digest.update([1]);
                    digest.update((part.len() as u64).to_le_bytes());
                    digest.update(&part);
                }
                None => digest.update([0]),
            }
        }
        let key: [u8; 32] = digest.finalize().into();
        {
            let states = self.states();
            if let Some(c) = states.cached.as_ref()
                && c.key == key
                && c.at.elapsed() < STATUS_REUSE
            {
                return Some(c.rows.clone());
            }
        }
        let rows = crate::mcp_servers::list_within(&self.graff_home, None, &[], STATUS_BOUND)
            .await
            .ok();
        if rows.is_none() {
            // Open question 4's default: silent in the chat, a line here
            // (graff's words can hold a value: not logged).
            tracing::info!(
                target: "harness_engine::mcp_agents",
                "graff's MCP server states are unavailable; no servers handed"
            );
        }
        let mut states = self.states();
        if let Some(rows) = &rows
            && states.generation == asked_at
        {
            states.cached = Some(Cached {
                key,
                at: Instant::now(),
                rows: rows.clone(),
            });
        }
        rows
    }

    /// Each row's `agents`: what graff and the ACP agents get of it, the
    /// agents' own servers (under `cwd` too) included. For Settings, which
    /// says an agent uses a server only when Harness can hand it: a
    /// user-level server whose entry Harness can't read is withheld. The
    /// files are read off the async workers.
    pub async fn attach_decisions(&self, rows: &mut [McpServerRow], cwd: Option<&Path>) {
        let home = self.home.clone();
        let user_file = self.user_file();
        let cwd = cwd.map(Path::to_path_buf);
        let Some((own, readable)) = off_worker(move || {
            let own: Vec<(HarnessId, Vec<String>)> = SETTINGS_AGENTS
                .iter()
                .map(|&agent| (agent, own_server_names(agent, &home, cwd.as_deref())))
                .collect();
            (own, readable_names(&user_file))
        })
        .await
        else {
            return;
        };
        for row in rows {
            row.agents = own
                .iter()
                .map(|(agent, names)| McpAgentDecision {
                    agent: *agent,
                    decision: handable(
                        decide(
                            &row_facts(row),
                            *agent,
                            &AgentContext {
                                own_names: names,
                                http_advertised: None,
                            },
                        ),
                        &row.name,
                        &readable,
                    ),
                })
                .collect();
        }
    }

    /// What the propose tool tells `agent` after the person added `rows`:
    /// none for graff and any agent Harness doesn't hand servers.
    pub async fn reach(
        &self,
        agent: HarnessId,
        rows: &[McpServerRow],
        cwd: Option<&Path>,
    ) -> Option<String> {
        if !hands_in_frame(agent) {
            return None;
        }
        let own = self.own_names(agent, cwd).await?;
        let ctx = AgentContext {
            own_names: &own,
            http_advertised: None,
        };
        // What the person just added went through the paste parser, so
        // its entry reads: no `handable` check here.
        let decided: Vec<(&str, Decision)> = rows
            .iter()
            .map(|row| (row.name.as_str(), decide(&row_facts(row), agent, &ctx)))
            .collect();
        reach_words(agent, &decided)
    }
}

/// The names of the user file's entries Harness can read (and so hand
/// on); empty when the file is missing or doesn't read.
fn readable_names(user_file: &Path) -> Vec<String> {
    match read_user_file(user_file) {
        Ok(Some(bytes)) => user_entries(&bytes).into_iter().map(|d| d.name).collect(),
        _ => Vec::new(),
    }
}

/// `work` on tokio's blocking pool (file reads, a config's parse), so a
/// slow disk or a large file never holds an async worker; none if it
/// panicked.
async fn off_worker<T: Send + 'static>(work: impl FnOnce() -> T + Send + 'static) -> Option<T> {
    tokio::task::spawn_blocking(work).await.ok()
}

/// `decision`, unless it gives a server whose user-file entry Harness
/// can't read: [`HandedSets::for_run`] never hands one, so it isn't given.
fn handable(decision: Decision, name: &str, readable: &[String]) -> Decision {
    match decision {
        Decision::Give if !readable.iter().any(|n| n == name) => Decision::Withhold {
            reason: Reason::Unreadable,
        },
        other => other,
    }
}

fn row_facts(row: &McpServerRow) -> ServerFacts<'_> {
    ServerFacts {
        name: &row.name,
        transport: &row.transport,
        source: &row.source,
        auth: &row.auth,
        enabled: row.enabled,
    }
}

fn transport_of(draft: &McpServerDraft) -> &'static str {
    match draft.transport {
        McpDraftTransport::Stdio { .. } => "stdio",
        McpDraftTransport::Http { .. } => "http",
    }
}

/// The user file's bytes; none when there is no file; an error when it
/// can't be read or is too big.
fn read_user_file(path: &Path) -> Result<Option<Vec<u8>>, ()> {
    match std::fs::metadata(path) {
        Ok(meta) if !meta.is_file() || meta.len() > MAX_USER_FILE_BYTES => return Err(()),
        Ok(_) => {}
        Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) => return Err(()),
    }
    std::fs::read(path).map(Some).map_err(|_| ())
}

/// The user file's servers, read one entry at a time with the paste
/// parser (as one pasted JSON entry), so an entry that doesn't read, or a
/// file past the parser's limits, drops nothing else.
fn user_entries(bytes: &[u8]) -> Vec<McpServerDraft> {
    let Ok(config) = serde_json::from_slice::<serde_json::Value>(bytes) else {
        return Vec::new();
    };
    let Some(servers) = config.get("mcpServers").and_then(|s| s.as_object()) else {
        return Vec::new();
    };
    servers
        .iter()
        .take(MAX_ENTRIES)
        .filter_map(|(name, entry)| {
            let one = serde_json::json!({ "mcpServers": { name: entry } }).to_string();
            let mut drafts = parse_mcp_paste(&one, None).ok()?;
            (drafts.len() == 1 && drafts[0].name == *name).then(|| drafts.remove(0))
        })
        .collect()
}

/// A draft as the run's controls carry it, values intact.
fn handed_server(draft: &McpServerDraft) -> McpServer {
    let exposed = |pairs: &[(String, harness_proto::mcp_paste::SecretValue)]| {
        pairs
            .iter()
            .map(|(k, v)| (k.clone(), v.expose().to_string()))
            .collect::<Vec<_>>()
    };
    match &draft.transport {
        McpDraftTransport::Stdio { command, args, env } => {
            McpServer::stdio(&draft.name, command, args.clone(), exposed(env))
        }
        McpDraftTransport::Http { url, headers } => {
            McpServer::http(&draft.name, url, exposed(headers))
        }
    }
}
