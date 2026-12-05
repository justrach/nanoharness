//! What the ACP agents other than graff are given of MCP servers
//! (docs/test-plans/mcp-agents.md): the narrow `harness mcp` entry
//! (`propose_mcp_server` only, `HARNESS_MCP_PROFILE=propose`) and the
//! person's user-level servers the engine hands the run, by the shared
//! rule (`harness_proto::mcp_agents`).
//!
//! The agent's own servers win a name clash (A3), so the engine asks
//! [`own_server_names`] first. Each reader follows the agent's documented
//! config file; none of these formats was checked against a real agent
//! (the plan's "not verified" list). Only server NAMES are read from those
//! files: nothing else in them is kept, logged or sent.

use std::path::Path;
use std::sync::Arc;

use serde_json::{Value, json};

use harness_proto::HarnessId;
use harness_proto::mcp_agents::{Mechanism, PROFILE_ENV, PROPOSE_PROFILE, support};
use harness_proto::mcp_paste::{McpDraftTransport, McpServerDraft, SecretValue};

/// A config file bigger than this is not read (its names are none).
const MAX_CONFIG_BYTES: u64 = 1024 * 1024;
/// At most this many names are kept from one file, each at most this long.
const MAX_NAMES: usize = 256;
const MAX_NAME_BYTES: usize = 256;

/// The names of `agent`'s own configured MCP servers, sorted, from its
/// user-level file under `home` and its project file under `cwd`:
///
/// - Grok: `~/.grok/config.toml`, `./.grok/config.toml`
///   (`[mcp_servers.<name>]` tables);
/// - Devin: `~/.config/devin/mcp_config.json`, `./.devin/mcp_config.json`,
///   `./.devin/mcp_config.local.json` (`mcpServers` keys);
/// - Hermes: `~/.hermes/config.yaml` (`mcp_servers` keys);
/// - Antigravity: `~/.gemini/config/mcp_config.json`,
///   `./.agents/mcp_config.json` (`mcpServers` keys).
///
/// Every other agent, and a file that is missing or doesn't read: none.
pub fn own_server_names(agent: HarnessId, home: &Path, cwd: Option<&Path>) -> Vec<String> {
    enum Format {
        GrokToml,
        McpServersJson,
        HermesYaml,
    }
    let (format, user, project): (Format, &[&str], &[&str]) = match agent {
        HarnessId::Grok => (
            Format::GrokToml,
            &[".grok/config.toml"],
            &[".grok/config.toml"],
        ),
        HarnessId::Devin => (
            Format::McpServersJson,
            &[".config/devin/mcp_config.json"],
            &[".devin/mcp_config.json", ".devin/mcp_config.local.json"],
        ),
        HarnessId::Hermes => (Format::HermesYaml, &[".hermes/config.yaml"], &[]),
        HarnessId::Antigravity => (
            Format::McpServersJson,
            &[".gemini/config/mcp_config.json"],
            &[".agents/mcp_config.json"],
        ),
        _ => return Vec::new(),
    };
    let mut files: Vec<std::path::PathBuf> = user.iter().map(|rel| home.join(rel)).collect();
    if let Some(cwd) = cwd {
        files.extend(project.iter().map(|rel| cwd.join(rel)));
    }
    let mut names: Vec<String> = Vec::new();
    for file in files {
        let Some(text) = read_small(&file) else {
            continue;
        };
        let found = match format {
            Format::GrokToml => toml_table_names(&text, "mcp_servers"),
            Format::McpServersJson => json_keys(&text, "mcpServers"),
            Format::HermesYaml => yaml_keys(&text, "mcp_servers"),
        };
        names.extend(found.unwrap_or_default());
    }
    names.retain(|n| !n.is_empty() && n.len() <= MAX_NAME_BYTES);
    names.sort();
    names.dedup();
    names.truncate(MAX_NAMES);
    names
}

fn read_small(path: &Path) -> Option<String> {
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() > MAX_CONFIG_BYTES {
        return None;
    }
    std::fs::read_to_string(path).ok()
}

/// `mcpServers`' keys in a JSON file; none when it doesn't read.
fn json_keys(text: &str, key: &str) -> Option<Vec<String>> {
    let value: Value = serde_json::from_str(text).ok()?;
    Some(value.get(key)?.as_object()?.keys().cloned().collect())
}

/// `mcp_servers`' keys in a YAML file; none when it doesn't read.
fn yaml_keys(text: &str, key: &str) -> Option<Vec<String>> {
    let value: serde_yaml_ng::Value = serde_yaml_ng::from_str(text).ok()?;
    let servers = value.get(key)?.as_mapping()?;
    Some(
        servers
            .keys()
            .filter_map(|k| k.as_str().map(str::to_string))
            .collect(),
    )
}

/// The names `<name>` of a TOML file's `[<table>.<name>]` headers (and
/// their sub-tables). Only headers are read; a file whose headers or
/// assignments don't parse is none, as a TOML reader would refuse it.
fn toml_table_names(text: &str, table: &str) -> Option<Vec<String>> {
    let mut names = Vec::new();
    let mut open_brackets: i32 = 0;
    for raw in text.lines() {
        let line = raw.trim();
        if line.is_empty() || line.starts_with('#') {
            continue;
        }
        if open_brackets > 0 {
            // Inside a multi-line array: count until it closes.
            open_brackets += bracket_balance(line);
            continue;
        }
        if let Some(rest) = line.strip_prefix('[') {
            let array = rest.starts_with('[');
            let header = strip_comment(rest);
            let inner = if array {
                header.strip_prefix('[')?.strip_suffix("]]")?
            } else {
                header.strip_suffix(']')?
            };
            let keys = toml_dotted_keys(inner)?;
            if !array && keys.len() >= 2 && keys[0] == table {
                names.push(keys[1].clone());
            }
            continue;
        }
        let (key, value) = line.split_once('=')?;
        if key.trim().is_empty() {
            return None;
        }
        let value = strip_comment(value).trim();
        if value.is_empty() {
            return None;
        }
        open_brackets = bracket_balance(value).max(0);
    }
    (open_brackets == 0).then_some(names)
}

/// `[` minus `]` outside quotes.
fn bracket_balance(text: &str) -> i32 {
    let mut balance = 0;
    let mut quote: Option<char> = None;
    for c in text.chars() {
        match (quote, c) {
            (Some(q), c) if c == q => quote = None,
            (Some(_), _) => {}
            (None, '"' | '\'') => quote = Some(c),
            (None, '#') => break,
            (None, '[') => balance += 1,
            (None, ']') => balance -= 1,
            _ => {}
        }
    }
    balance
}

/// `text` up to a `#` outside quotes, trimmed at the end.
fn strip_comment(text: &str) -> &str {
    let mut quote: Option<char> = None;
    for (at, c) in text.char_indices() {
        match (quote, c) {
            (Some(q), c) if c == q => quote = None,
            (Some(_), _) => {}
            (None, '"' | '\'') => quote = Some(c),
            (None, '#') => return text[..at].trim_end(),
            _ => {}
        }
    }
    text.trim_end()
}

/// A TOML dotted key (`a."b c".d`) as its parts; none when it doesn't read.
fn toml_dotted_keys(text: &str) -> Option<Vec<String>> {
    let mut keys = Vec::new();
    let mut rest = text.trim();
    loop {
        let (key, after) = if let Some(quoted) = rest.strip_prefix('"') {
            let end = quoted.find('"')?;
            (quoted[..end].to_string(), &quoted[end + 1..])
        } else if let Some(quoted) = rest.strip_prefix('\'') {
            let end = quoted.find('\'')?;
            (quoted[..end].to_string(), &quoted[end + 1..])
        } else {
            let end = rest
                .find(|c: char| c == '.' || c.is_whitespace())
                .unwrap_or(rest.len());
            let key = &rest[..end];
            if key.is_empty()
                || !key
                    .chars()
                    .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
            {
                return None;
            }
            (key.to_string(), &rest[end..])
        };
        keys.push(key);
        let after = after.trim_start();
        if after.is_empty() {
            return Some(keys);
        }
        rest = after.strip_prefix('.')?.trim_start();
    }
}

// ------------------------------------------------------------------ frame

/// The narrow `harness mcp` entry for a run of an agent other than graff:
/// `propose_mcp_server` only, speaking for the run's chat with the run's
/// own token. None without a token (it would otherwise go looking for a
/// token file) or without the program.
fn narrow_entry(origin: &crate::RunOrigin, program: &Path) -> Option<Value> {
    let token = origin.ipc_token.as_deref().filter(|t| !t.is_empty())?;
    let mut env = vec![json!({ "name": "HARNESS_CHAT_ID", "value": origin.chat_id })];
    if let Ok(port) = std::env::var("HARNESS_IPC_PORT") {
        env.push(json!({ "name": "HARNESS_IPC_PORT", "value": port }));
    }
    env.push(json!({ "name": "HARNESS_IPC_TOKEN", "value": token }));
    env.push(json!({ "name": PROFILE_ENV, "value": PROPOSE_PROFILE }));
    Some(json!({
        "name": "harness",
        "command": program.to_string_lossy(),
        "args": ["mcp"],
        "env": env,
    }))
}

/// `session/new`'s (and `session/load`'s) `mcpServers` for `harness`:
///
/// - the agents Harness hands servers in their frame (Grok, Devin, Hermes,
///   Antigravity): the narrow tool server, then the run's servers;
/// - an agent Harness can't hand anything (Exo): none at all;
/// - graff and the rest: as before (graff's full `harness mcp` entry).
///
/// `bridge` is the test seam's program, used for the narrow entry only.
pub(super) fn session_servers(
    harness: HarnessId,
    origin: Option<&crate::RunOrigin>,
    bridge: Option<&Path>,
    init: &Value,
    servers: &[crate::McpServer],
) -> Value {
    match support(harness).mechanism {
        Mechanism::AcpFrame => {
            let program = bridge
                .map(Path::to_path_buf)
                .or_else(super::mcp_bridge_program);
            let base: Vec<Value> = match (origin, program) {
                (Some(origin), Some(program)) => {
                    narrow_entry(origin, &program).into_iter().collect()
                }
                _ => Vec::new(),
            };
            super::session_mcp_servers(Value::Array(base), init, servers)
        }
        Mechanism::None => json!([]),
        Mechanism::ReadsFiles | Mechanism::Later => {
            super::session_mcp_servers(super::harness_mcp_servers(harness, origin), init, servers)
        }
    }
}

// ------------------------------------------------------------------ masking

/// Masks every value a run was handed (env, headers, a key-like flag's
/// value, a URL's secrets, the run's token) in what the agent says back,
/// before a person or a log sees it. `redact_secrets` knows a few shapes
/// of credential; this knows the run's own values.
#[derive(Clone, Default)]
pub(crate) struct HandedSecrets(Arc<Vec<String>>);

impl HandedSecrets {
    pub(crate) fn of(servers: &[crate::McpServer], origin: Option<&crate::RunOrigin>) -> Self {
        let mut values: Vec<String> = Vec::new();
        for server in servers {
            let transport = match &server.command {
                Some(command) => McpDraftTransport::Stdio {
                    command: command.program.clone(),
                    args: command.args.clone(),
                    env: secret_pairs(&command.env),
                },
                None => McpDraftTransport::Http {
                    url: server.url.clone(),
                    headers: secret_pairs(&server.headers),
                },
            };
            let draft = McpServerDraft {
                name: server.name.clone(),
                transport,
                ignored: Vec::new(),
            };
            values.extend(draft.secret_values().into_iter().map(str::to_string));
        }
        if let Some(token) = origin.and_then(|o| o.ipc_token.as_deref()) {
            values.push(token.to_string());
        }
        values.retain(|v| !v.is_empty());
        Self(Arc::new(values))
    }

    pub(crate) fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    /// `text` with every handed value masked.
    pub(crate) fn mask(&self, text: &str) -> String {
        if self.0.is_empty() {
            return text.to_string();
        }
        harness_proto::mcp_paste::mask_secret_values(text, self.0.iter().map(String::as_str))
    }

    /// `event` with the words a person sees masked.
    pub(crate) fn mask_event(&self, event: harness_proto::AgentEvent) -> harness_proto::AgentEvent {
        use harness_proto::AgentEvent;
        match event {
            AgentEvent::Done {
                status,
                result,
                error,
                session_id,
            } => AgentEvent::Done {
                status,
                result,
                error: error.map(|e| self.mask(&e)),
                session_id,
            },
            AgentEvent::Error { message } => AgentEvent::Error {
                message: self.mask(&message),
            },
            other => other,
        }
    }
}

fn secret_pairs(pairs: &[(String, String)]) -> Vec<(String, SecretValue)> {
    pairs
        .iter()
        .map(|(k, v)| (k.clone(), SecretValue::new(v.clone())))
        .collect()
}
