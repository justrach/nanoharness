//! Which of the person's MCP servers each agent Harness runs is given, and
//! the words for it (docs/test-plans/mcp-agents.md, the shared vector
//! `protocol/desktop/mcp-agents.json`).
//!
//! graff reads the person's files itself. The other ACP agents (Grok, Devin,
//! Hermes, Antigravity) are handed user-level servers in `session/new` and
//! `session/load`, with Harness's own tool server narrowed to
//! `propose_mcp_server`. Exo gets nothing; Claude Code, Codex, Cursor,
//! OpenCode and Pi are later slices.
//!
//! One rule, [`decide`]: the first that applies of no mechanism, a later
//! slice, off, graff reads it itself, not user-level (project, imported,
//! session, unknown), a reserved name, an OAuth sign-in, HTTP the agent
//! doesn't take, the agent's own server of that name; else give.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::HarnessId;
use crate::mcp_paste::{McpDraftTransport, McpServerDraft};

/// The environment variable that narrows `harness mcp`'s catalog, and its
/// one value (chat-scoped tools only, A6).
pub const PROFILE_ENV: &str = "HARNESS_MCP_PROFILE";
pub const PROPOSE_PROFILE: &str = "propose";
pub const PROPOSE_PROFILE_TOOLS: [&str; 6] = [
    "propose_mcp_server",
    "open_preview",
    "show_image",
    "show_visual",
    "create_artifact",
    "update_artifact",
];

/// Names Harness already gives agents itself (its tool server, the browse
/// relay): a person's server by one of these names is never handed on.
pub const RESERVED_NAMES: &[&str] = &["harness", "browse"];

/// How Harness hands an agent servers.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Mechanism {
    /// graff reads the person's user-level and project files itself.
    ReadsFiles,
    /// The ACP frame: `session/new` and `session/load`'s `mcpServers`.
    AcpFrame,
    /// Harness can't hand this agent servers (Exo, the test agent).
    None,
    /// A later slice (Claude Code, Codex, Cursor, OpenCode, Pi).
    Later,
}

/// Whether an agent takes a remote (HTTP) server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum HttpSupport {
    Yes,
    /// Only when its `initialize` advertises
    /// `agentCapabilities.mcpCapabilities.http`.
    Advertised,
    No,
}

/// What Harness knows about one agent, as the vector's `agents` entries.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AgentSupport {
    pub id: HarnessId,
    /// As the agent is named to a person.
    pub name: String,
    pub mechanism: Mechanism,
    pub http: HttpSupport,
    /// May propose a server through Harness's tool server.
    pub proposes: bool,
    /// The agent's own command to sign in to a server, `{name}` for the
    /// server's name; none when unknown.
    pub login: Option<String>,
}

/// Why a server is not given to an agent.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Reason {
    NoMechanism,
    NotYet,
    Off,
    ProjectScope,
    Imported,
    Session,
    UnknownSource,
    ReservedName,
    SignIn,
    NoHttp,
    AgentHasOwn,
    /// graff lists it as a user-level server, but Harness can't read its
    /// entry in the user file (the paste rules refuse it: plain http off
    /// this machine, say), so it can't hand it on. The engine's, never
    /// [`decide`]'s: only the engine reads the file.
    Unreadable,
}

/// What an agent gets of one server.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case", tag = "decision")]
pub enum Decision {
    /// Handed in the agent's ACP frame.
    Give,
    /// The agent reads the person's file itself (graff).
    ReadsItself,
    Withhold {
        reason: Reason,
    },
}

/// One agent's decision on one server, as `ListMcpServers` rows carry it
/// (`agents`), for graff and the ACP agents, in the vector's order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpAgentDecision {
    pub agent: HarnessId,
    #[serde(flatten)]
    pub decision: Decision,
}

/// What the rule reads of one configured server (an `McpServerRow`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ServerFacts<'a> {
    pub name: &'a str,
    /// `stdio` | `http`
    pub transport: &'a str,
    /// `global` | `project` | `imported` | `session`
    pub source: &'a str,
    /// `none` | `bearer` | `oauth` | `unknown`
    pub auth: &'a str,
    pub enabled: bool,
}

/// What the rule reads of the agent at hand.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct AgentContext<'a> {
    /// Names of the agent's own configured servers.
    pub own_names: &'a [String],
    /// What its `initialize` said about HTTP servers; none before it ran
    /// (Settings, the engine).
    pub http_advertised: Option<bool>,
}

/// The agents Settings words decisions for, in the order it names them:
/// graff, then the ACP agents Harness hands servers to.
pub const SETTINGS_AGENTS: [HarnessId; 5] = [
    HarnessId::Graff,
    HarnessId::Grok,
    HarnessId::Devin,
    HarnessId::Hermes,
    HarnessId::Antigravity,
];

/// The agent's name as a person reads it.
pub fn agent_name(agent: HarnessId) -> &'static str {
    match agent {
        HarnessId::ClaudeCode => "Claude Code",
        HarnessId::Codex => "Codex",
        HarnessId::Cursor => "Cursor",
        HarnessId::Devin => "Devin",
        HarnessId::Grok => "Grok",
        HarnessId::Hermes => "Hermes",
        HarnessId::Graff => "graff",
        HarnessId::Pi => "Pi",
        HarnessId::Opencode => "OpenCode",
        HarnessId::Antigravity => "Antigravity",
        HarnessId::Exo => "Exo",
        HarnessId::Gemini => "Gemini CLI",
        HarnessId::GithubCopilotCli => "GitHub Copilot",
        HarnessId::LocalAcp => "Local ACP",
        HarnessId::Mock => "Mock",
    }
}

/// What Harness knows about `agent`.
pub fn support(agent: HarnessId) -> AgentSupport {
    let (mechanism, http, login) = match agent {
        HarnessId::Graff => (Mechanism::ReadsFiles, HttpSupport::Yes, None),
        HarnessId::Grok => (
            Mechanism::AcpFrame,
            HttpSupport::Advertised,
            Some("grok mcp login {name}"),
        ),
        HarnessId::Devin => (
            Mechanism::AcpFrame,
            HttpSupport::Advertised,
            Some("devin mcp login {name}"),
        ),
        HarnessId::Hermes | HarnessId::Antigravity => (Mechanism::AcpFrame, HttpSupport::No, None),
        // An ACP connection by itself does not opt an agent into our MCP servers.
        HarnessId::Exo
        | HarnessId::Gemini
        | HarnessId::GithubCopilotCli
        | HarnessId::LocalAcp
        | HarnessId::Mock => (Mechanism::None, HttpSupport::No, None),
        HarnessId::ClaudeCode
        | HarnessId::Codex
        | HarnessId::Cursor
        | HarnessId::Opencode
        | HarnessId::Pi => (Mechanism::Later, HttpSupport::No, None),
    };
    AgentSupport {
        id: agent,
        name: agent_name(agent).to_string(),
        mechanism,
        http,
        proposes: matches!(mechanism, Mechanism::ReadsFiles | Mechanism::AcpFrame),
        login: login.map(str::to_string),
    }
}

/// Whether Harness hands `agent` servers in its ACP frame (and the narrow
/// tool server with a run token).
pub fn hands_in_frame(agent: HarnessId) -> bool {
    support(agent).mechanism == Mechanism::AcpFrame
}

/// What `agent` gets of `server`.
pub fn decide(server: &ServerFacts<'_>, agent: HarnessId, ctx: &AgentContext<'_>) -> Decision {
    let withhold = |reason| Decision::Withhold { reason };
    let agent_support = support(agent);
    match agent_support.mechanism {
        Mechanism::None => return withhold(Reason::NoMechanism),
        Mechanism::Later => return withhold(Reason::NotYet),
        Mechanism::ReadsFiles | Mechanism::AcpFrame => {}
    }
    if !server.enabled {
        return withhold(Reason::Off);
    }
    if agent_support.mechanism == Mechanism::ReadsFiles {
        return Decision::ReadsItself;
    }
    match server.source {
        "global" => {}
        "project" => return withhold(Reason::ProjectScope),
        "imported" => return withhold(Reason::Imported),
        "session" => return withhold(Reason::Session),
        _ => return withhold(Reason::UnknownSource),
    }
    // Names clash whatever their letter case (design revision B1): an
    // agent or a server may read `Acme-Wiki` and `acme-wiki` as one.
    if RESERVED_NAMES
        .iter()
        .any(|reserved| reserved.eq_ignore_ascii_case(server.name))
    {
        return withhold(Reason::ReservedName);
    }
    if server.auth == "oauth" {
        return withhold(Reason::SignIn);
    }
    if server.transport == "http" {
        let takes = match agent_support.http {
            HttpSupport::Yes => true,
            HttpSupport::No => false,
            // Before the handshake (Settings, the engine) it may; the
            // adapter keeps the advertised gate for the frame itself.
            HttpSupport::Advertised => ctx.http_advertised != Some(false),
        };
        if !takes {
            return withhold(Reason::NoHttp);
        }
    }
    if ctx
        .own_names
        .iter()
        .any(|own| own.eq_ignore_ascii_case(server.name))
    {
        return withhold(Reason::AgentHasOwn);
    }
    Decision::Give
}

/// The clause after "Not given to <agent>: " (the vector's `clauses`,
/// filled in), without its full stop.
pub fn clause(agent: HarnessId, server: &str, reason: Reason) -> String {
    let who = agent_name(agent);
    match reason {
        Reason::NoMechanism => format!("CodeGraff can't hand MCP servers to {who}"),
        Reason::NotYet => format!("CodeGraff doesn't hand {who} MCP servers yet"),
        Reason::Off => "it's switched off".to_string(),
        Reason::ProjectScope => "it's saved in a project, and CodeGraff gives agents other than \
             graff only your user-level servers"
            .to_string(),
        Reason::Imported => "graff brought it in from another agent's settings".to_string(),
        Reason::Session => "graff added it for one session only".to_string(),
        Reason::UnknownSource => "CodeGraff can't tell where it's saved".to_string(),
        Reason::ReservedName => format!("CodeGraff already gives agents a server called {server}"),
        Reason::SignIn => match support(agent).login {
            Some(login) => format!(
                "it needs a sign-in, which {who} keeps itself; add it to {who} and sign in \
                 with {}",
                login.replace("{name}", server)
            ),
            None => format!(
                "it needs a sign-in, which {who} keeps itself; add it in {who}'s own \
                 settings and sign in there"
            ),
        },
        Reason::NoHttp => format!("it's reached over HTTP, which {who} doesn't take"),
        Reason::AgentHasOwn => {
            format!("{who} has its own server called {server} and uses that one")
        }
        Reason::Unreadable => "CodeGraff can't read how it's set up, so it can't hand it on".into(),
    }
}

/// `a`, `a and b`, `a, b and c`: how a list is said.
pub fn join_words<S: AsRef<str>>(items: &[S]) -> String {
    match items {
        [] => String::new(),
        [one] => one.as_ref().to_string(),
        [rest @ .., last] => format!(
            "{} and {}",
            rest.iter()
                .map(|s| s.as_ref())
                .collect::<Vec<_>>()
                .join(", "),
            last.as_ref()
        ),
    }
}

const REACH_TAIL: &str =
    "reach you from the next message in this chat, when CodeGraff starts you again.";

/// What the tool tells `agent` after the person added `servers` (each
/// with what that agent gets of it): the words that replace "from your
/// next step". None for graff, which picks up a new server itself, and
/// for the test agent.
pub fn reach_words(agent: HarnessId, servers: &[(&str, Decision)]) -> Option<String> {
    if support(agent).mechanism != Mechanism::AcpFrame || servers.is_empty() {
        return None;
    }
    let given: Vec<&str> = servers
        .iter()
        .filter(|(_, d)| matches!(d, Decision::Give))
        .map(|(n, _)| *n)
        .collect();
    let mut parts = Vec::new();
    if !given.is_empty() {
        parts.push(if given.len() == servers.len() {
            if given.len() == 1 {
                format!("Its tools {REACH_TAIL}")
            } else {
                format!("Their tools {REACH_TAIL}")
            }
        } else {
            format!("The tools of {} {REACH_TAIL}", join_words(&given))
        });
    }
    for (name, d) in servers {
        let reason = match d {
            Decision::Give => continue,
            // An agent handed servers in its frame never reads the file
            // itself; say nothing rather than something untrue.
            Decision::ReadsItself => continue,
            Decision::Withhold { reason } => *reason,
        };
        parts.push(format!(
            "{name} isn't given to you: {}.",
            clause(agent, name, reason)
        ));
    }
    (!parts.is_empty()).then(|| parts.join(" "))
}

/// A digest of the servers handed to a run, for the runtime's
/// configuration: the same for the same set in any order, different when
/// any name or value differs, empty for none, and never holding a value.
pub fn fingerprint(servers: &[McpServerDraft]) -> String {
    if servers.is_empty() {
        return String::new();
    }
    let mut sorted: Vec<&McpServerDraft> = servers.iter().collect();
    sorted.sort_by(|a, b| a.name.cmp(&b.name));
    let mut hash = Sha256::new();
    // Every field length-prefixed, so no two sets share an encoding.
    let mut field = |bytes: &[u8]| {
        hash.update((bytes.len() as u64).to_le_bytes());
        hash.update(bytes);
    };
    for server in sorted {
        field(server.name.as_bytes());
        match &server.transport {
            McpDraftTransport::Stdio { command, args, env } => {
                field(b"stdio");
                field(command.as_bytes());
                field(&(args.len() as u64).to_le_bytes());
                for arg in args {
                    field(arg.as_bytes());
                }
                field(&(env.len() as u64).to_le_bytes());
                for (key, value) in env {
                    field(key.as_bytes());
                    field(value.expose().as_bytes());
                }
            }
            McpDraftTransport::Http { url, headers } => {
                field(b"http");
                field(url.as_bytes());
                field(&(headers.len() as u64).to_le_bytes());
                for (key, value) in headers {
                    field(key.as_bytes());
                    field(value.expose().as_bytes());
                }
            }
        }
    }
    let digest = hash.finalize();
    digest.iter().map(|b| format!("{b:02x}")).collect()
}
