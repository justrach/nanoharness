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

/// The names `<name>` of the tables a TOML file defines under `<table>`:
/// `[<table>.<name>]` headers (and their sub-tables), `<name> = { … }`
/// inline tables under `[<table>]`, and dotted keys (`<table>.<name>.url =
/// …`, or `<name>.url = …` under `[<table>]`). An array of tables
/// (`[[<table>.<name>]]`) is no server. The whole document is read, values
/// included, so a multi-line string or array can't be mistaken for a
/// header; but only the first two parts of key paths are kept, and only
/// names come back, sorted. A file that isn't TOML is none, as a TOML
/// reader would refuse it, and so is one with a key deeper than
/// [`toml::MAX_KEY_PARTS`] parts or a part longer than
/// [`toml::MAX_PART_BYTES`]. The read is linear in the file's size.
fn toml_table_names(text: &str, table: &str) -> Option<Vec<String>> {
    toml::names_under(text, table)
}

/// A reader of TOML's structure (TOML 1.0, with 1.1's newlines in inline
/// tables tolerated) that drops every value and keeps, of each table path,
/// only what [`toml_table_names`] asks: its first two parts (as ids of the
/// key parts read, each kept once) and its length. Nothing is cloned per
/// line and nothing is hashed twice, so a deep or long key costs its own
/// reading once, not again on every later line.
mod toml {
    use std::collections::{HashMap, HashSet};

    /// Nesting deeper than this (arrays, inline tables) is refused.
    const MAX_DEPTH: usize = 64;
    /// A key with more parts than this is refused (no config needs it).
    pub(super) const MAX_KEY_PARTS: usize = 32;
    /// A key part longer than this is refused (a long path as a key fits).
    pub(super) const MAX_PART_BYTES: usize = 4096;

    /// The first two parts of a table path (as part ids), and how many
    /// parts it has.
    #[derive(Clone, Copy)]
    struct Path {
        head: [u32; 2],
        len: usize,
    }

    /// A path's first part, or its first two.
    type Prefix = (u32, Option<u32>);

    impl Path {
        const ROOT: Path = Path {
            head: [0, 0],
            len: 0,
        };

        fn join(self, key: &[u32]) -> Path {
            let mut out = self;
            for &part in key {
                if out.len < 2 {
                    out.head[out.len] = part;
                }
                out.len += 1;
            }
            out
        }

        /// The path without its last part.
        fn parent(self) -> Path {
            Path {
                head: self.head,
                len: self.len.saturating_sub(1),
            }
        }

        fn prefix(self, len: usize) -> Prefix {
            (self.head[0], (len >= 2).then_some(self.head[1]))
        }
    }

    /// The names of the tables under `table` (see [`super::toml_table_names`]).
    pub(super) fn names_under(text: &str, table: &str) -> Option<Vec<String>> {
        let mut reader = Reader {
            chars: text.chars().collect(),
            at: 0,
            ids: HashMap::new(),
            parts: Vec::new(),
            tables: HashSet::new(),
            arrays: HashSet::new(),
        };
        reader.document()?;
        let Some(&top) = reader.ids.get(table) else {
            return Some(Vec::new());
        };
        if reader.arrays.contains(&(top, None)) {
            return Some(Vec::new());
        }
        let mut names: Vec<String> = reader
            .tables
            .iter()
            .filter_map(|&(first, second)| {
                let second = second?;
                (first == top && !reader.arrays.contains(&(top, Some(second))))
                    .then(|| reader.parts[second as usize].clone())
            })
            .collect();
        names.sort();
        names.dedup();
        Some(names)
    }

    struct Reader {
        chars: Vec<char>,
        at: usize,
        /// Each key part read, once, and its id.
        ids: HashMap<String, u32>,
        parts: Vec<String>,
        /// The first one and two parts of every table path defined.
        tables: HashSet<Prefix>,
        /// Paths of one or two parts that are arrays of tables, or keys
        /// whose value is an array (a deeper one names no server).
        arrays: HashSet<Prefix>,
    }

    impl Reader {
        fn peek(&self) -> Option<char> {
            self.chars.get(self.at).copied()
        }

        fn peek_at(&self, ahead: usize) -> Option<char> {
            self.chars.get(self.at + ahead).copied()
        }

        fn starts_with(&self, s: &str) -> bool {
            s.chars()
                .enumerate()
                .all(|(i, c)| self.peek_at(i) == Some(c))
        }

        fn id(&mut self, part: String) -> u32 {
            if let Some(&id) = self.ids.get(&part) {
                return id;
            }
            let id = self.parts.len() as u32;
            self.parts.push(part.clone());
            self.ids.insert(part, id);
            id
        }

        /// `path` and its prefixes are tables.
        fn define(&mut self, path: Path) {
            for len in 1..=path.len.min(2) {
                self.tables.insert(path.prefix(len));
            }
        }

        /// `path` is an array (of tables, or a key's value).
        fn array(&mut self, path: Path) {
            if (1..=2).contains(&path.len) {
                self.arrays.insert(path.prefix(path.len));
            }
        }

        /// Spaces and tabs.
        fn blank(&mut self) {
            while matches!(self.peek(), Some(' ' | '\t')) {
                self.at += 1;
            }
        }

        /// A comment to the line's end, if there is one.
        fn comment(&mut self) {
            if self.peek() == Some('#') {
                while !matches!(self.peek(), None | Some('\n')) {
                    self.at += 1;
                }
            }
        }

        /// The end of a line: blanks, a comment, then a newline or the end.
        fn line_end(&mut self) -> Option<()> {
            self.blank();
            self.comment();
            match self.peek() {
                None => Some(()),
                Some('\n') => {
                    self.at += 1;
                    Some(())
                }
                Some('\r') if self.peek_at(1) == Some('\n') => {
                    self.at += 2;
                    Some(())
                }
                _ => None,
            }
        }

        /// Blanks, comments and newlines (between an array's values).
        fn space(&mut self) {
            loop {
                self.blank();
                self.comment();
                match self.peek() {
                    Some('\n' | '\r') => self.at += 1,
                    _ => return,
                }
            }
        }

        fn document(&mut self) -> Option<()> {
            let mut current = Path::ROOT;
            while self.peek().is_some() {
                self.blank();
                match self.peek() {
                    None => break,
                    Some('#' | '\n' | '\r') => self.line_end()?,
                    Some('[') => {
                        let array = self.peek_at(1) == Some('[');
                        self.at += if array { 2 } else { 1 };
                        self.blank();
                        current = Path::ROOT.join(&self.key()?);
                        self.blank();
                        let close = if array { "]]" } else { "]" };
                        if !self.starts_with(close) {
                            return None;
                        }
                        self.at += close.len();
                        self.line_end()?;
                        if array {
                            self.define(current.parent());
                            self.array(current);
                        } else {
                            self.define(current);
                        }
                    }
                    Some(_) => {
                        self.pair(current, 0)?;
                        self.line_end()?;
                    }
                }
            }
            Some(())
        }

        /// `key = value` under `table`.
        fn pair(&mut self, table: Path, depth: usize) -> Option<()> {
            let key = self.key()?;
            self.blank();
            if self.peek() != Some('=') {
                return None;
            }
            self.at += 1;
            self.blank();
            let path = table.join(&key);
            // A dotted key's prefixes are tables.
            self.define(path.parent());
            self.value(path, depth)
        }

        /// A key, dotted or not, as its parts' ids; none past
        /// [`MAX_KEY_PARTS`] parts or a part past [`MAX_PART_BYTES`].
        fn key(&mut self) -> Option<Vec<u32>> {
            let mut parts = Vec::new();
            loop {
                self.blank();
                if self.starts_with("\"\"\"") || self.starts_with("'''") {
                    return None;
                }
                let part = match self.peek()? {
                    '"' => self.basic_string()?,
                    '\'' => self.literal_string()?,
                    _ => {
                        let start = self.at;
                        while self
                            .peek()
                            .is_some_and(|c| c.is_ascii_alphanumeric() || c == '-' || c == '_')
                        {
                            self.at += 1;
                        }
                        if self.at == start {
                            return None;
                        }
                        self.chars[start..self.at].iter().collect()
                    }
                };
                if part.len() > MAX_PART_BYTES || parts.len() == MAX_KEY_PARTS {
                    return None;
                }
                parts.push(self.id(part));
                self.blank();
                if self.peek() == Some('.') {
                    self.at += 1;
                } else {
                    return Some(parts);
                }
            }
        }

        fn value(&mut self, path: Path, depth: usize) -> Option<()> {
            if depth > MAX_DEPTH {
                return None;
            }
            match self.peek()? {
                '"' => self.basic_string().map(drop),
                '\'' => self.literal_string().map(drop),
                '[' => {
                    self.array(path);
                    self.at += 1;
                    loop {
                        self.space();
                        if self.peek()? == ']' {
                            self.at += 1;
                            return Some(());
                        }
                        // An array's inline tables are no tables of
                        // `path` (it is listed as an array).
                        self.value(path, depth + 1)?;
                        self.space();
                        match self.peek()? {
                            ',' => self.at += 1,
                            ']' => {}
                            _ => return None,
                        }
                    }
                }
                '{' => {
                    self.define(path);
                    self.at += 1;
                    let mut first = true;
                    loop {
                        self.space();
                        if self.peek()? == '}' {
                            self.at += 1;
                            return Some(());
                        }
                        if !first {
                            if self.peek()? != ',' {
                                return None;
                            }
                            self.at += 1;
                            self.space();
                            if self.peek()? == '}' {
                                self.at += 1;
                                return Some(());
                            }
                        }
                        first = false;
                        self.pair(path, depth + 1)?;
                    }
                }
                _ => {
                    // A number, boolean or date: up to what ends a value.
                    let start = self.at;
                    while self
                        .peek()
                        .is_some_and(|c| !matches!(c, ',' | ']' | '}' | '#' | '\n' | '\r'))
                    {
                        self.at += 1;
                    }
                    let token: String = self.chars[start..self.at].iter().collect();
                    let token = token.trim_end();
                    self.at = start + token.chars().count();
                    // One space only between a date and a time.
                    let spaces = token.matches(' ').count();
                    let ok = !token.is_empty()
                        && token.chars().all(|c| {
                            c.is_ascii_alphanumeric()
                                || matches!(c, '+' | '-' | '.' | '_' | ':' | ' ')
                        })
                        && (spaces == 0
                            || (spaces == 1 && token.contains([':']) && token.contains(['-'])));
                    ok.then_some(())
                }
            }
        }

        /// `"…"` or `"""…"""`, its text unescaped enough to be a key.
        fn basic_string(&mut self) -> Option<String> {
            if self.starts_with("\"\"\"") {
                self.at += 3;
                loop {
                    match self.peek()? {
                        '\\' => self.at += 2,
                        '"' if self.starts_with("\"\"\"") => {
                            self.at += 3;
                            // Up to two quotes may end the text itself.
                            for _ in 0..2 {
                                if self.peek() == Some('"') {
                                    self.at += 1;
                                }
                            }
                            return Some(String::new());
                        }
                        _ => self.at += 1,
                    }
                }
            }
            self.at += 1;
            let mut text = String::new();
            loop {
                match self.peek()? {
                    '"' => {
                        self.at += 1;
                        return Some(text);
                    }
                    '\n' => return None,
                    '\\' => {
                        self.at += 1;
                        text.push(self.escape()?);
                    }
                    c => {
                        text.push(c);
                        self.at += 1;
                    }
                }
            }
        }

        /// One escape after a backslash in a basic string.
        fn escape(&mut self) -> Option<char> {
            let c = self.peek()?;
            self.at += 1;
            let hex = |reader: &mut Self, n: usize| {
                let digits: String = reader.chars.get(reader.at..reader.at + n)?.iter().collect();
                reader.at += n;
                char::from_u32(u32::from_str_radix(&digits, 16).ok()?)
            };
            match c {
                'b' => Some('\u{8}'),
                't' => Some('\t'),
                'n' => Some('\n'),
                'f' => Some('\u{c}'),
                'r' => Some('\r'),
                'e' => Some('\u{1b}'),
                '"' | '\\' => Some(c),
                'u' => hex(self, 4),
                'U' => hex(self, 8),
                _ => None,
            }
        }

        /// `'…'` or `'''…'''`.
        fn literal_string(&mut self) -> Option<String> {
            if self.starts_with("'''") {
                self.at += 3;
                loop {
                    if self.starts_with("'''") {
                        self.at += 3;
                        for _ in 0..2 {
                            if self.peek() == Some('\'') {
                                self.at += 1;
                            }
                        }
                        return Some(String::new());
                    }
                    self.peek()?;
                    self.at += 1;
                }
            }
            self.at += 1;
            let start = self.at;
            loop {
                match self.peek()? {
                    '\'' => {
                        let text = self.chars[start..self.at].iter().collect();
                        self.at += 1;
                        return Some(text);
                    }
                    '\n' => return None,
                    _ => self.at += 1,
                }
            }
        }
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
            // Long enough to be a secret, or named as one (A5).
            values.extend(draft.values_to_mask().into_iter().map(str::to_string));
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

    /// The values, for the stderr tail to hide ([`crate::StderrTail::hide`]).
    pub(crate) fn values(&self) -> Vec<String> {
        self.0.as_ref().clone()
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

#[cfg(test)]
mod tests {
    use super::toml_table_names;

    /// MG-M4 (third visit, A5): a value is masked whole only when it is long
    /// enough to be a secret (six characters or more) or its name says it
    /// is one (KEY, TOKEN, SECRET, PASSWORD, PASSWD, AUTH, CREDENTIAL);
    /// `{"DEBUG":"1"}` no longer masks every "1" in what the agent says.
    #[test]
    fn a_short_value_is_masked_only_when_its_name_says_it_is_a_secret() {
        let servers = [
            crate::McpServer::stdio(
                "acme-wiki",
                "uvx",
                vec!["acme-wiki-mcp".into(), "--api-key".into(), "k9".into()],
                vec![
                    ("DEBUG".into(), "1".into()),
                    ("LEVEL".into(), "trace".into()),
                    ("MODE".into(), "verbose".into()),
                    ("ACME_API_KEY".into(), "42".into()),
                    ("acme_token".into(), "z7".into()),
                ],
            ),
            crate::McpServer::http(
                "acme-board",
                "https://mcp.acme.test/board?v=2",
                vec![
                    ("X-Trace".into(), "on".into()),
                    ("Authorization".into(), "ab".into()),
                ],
            ),
        ];
        let secrets = super::HandedSecrets::of(&servers, None);
        assert_eq!(
            secrets
                .mask("exit status: 1; trace on; v2; verbose; key 42; token z7; flag k9; auth ab"),
            "exit status: 1; trace on; v2; •••; key •••; token •••; flag •••; auth •••"
        );
    }

    fn names(text: &str) -> Option<Vec<String>> {
        toml_table_names(text, "mcp_servers")
    }

    /// AA-20 (implementer's): the TOML reader takes every form TOML gives a
    /// table (headers, sub-tables, inline tables, dotted keys at the top
    /// and under `[mcp_servers]`), across multi-line strings of both kinds,
    /// multi-line arrays with comments, CRLF lines, quoted and escaped
    /// keys; an array of tables, an array's inline tables and a key with a
    /// plain value are no server; what isn't TOML is none.
    #[test]
    fn the_toml_reader_names_every_table_toml_can_write_and_nothing_else() {
        let text = concat!(
            "# a synthetic config\r\n",
            "model = \"grok-4.5\" # trailing\r\n",
            "notes = '''\n[mcp_servers.not-a-header]\n'''\n",
            "prompt = \"\"\"\nmcp_servers.also-not = 1\n\"\"\"\"\n",
            "list = [\n  \"a\", # comment\n  [1, 2],\n  { k = \"[mcp_servers.inside]\" },\n]\n",
            "when = 1979-05-27 07:32:00Z\n",
            "mcp_servers.acme-dotted.url = \"https://mcp.acme.test/d\"\n",
            "\n[mcp_servers]\n",
            "acme-inline = { command = \"uvx\", env = { K = \"v\" } }\n",
            "acme-sub.command = \"uvx\"\n",
            "plain = \"not a server\"\n",
            "listed = [{ command = \"uvx\" }]\n",
            "\"acme quoted\" = {}\n",
            "\"acme-\\u0065sc\" = {}\n",
            "\n[mcp_servers.acme-header]\ncommand = \"uvx\"\n",
            "[mcp_servers.acme-header.env]\nK = \"v\"\n",
            "[ mcp_servers . 'acme-literal' ]\n",
            "[[mcp_servers.acme-array]]\ncommand = \"uvx\"\n",
            "[[agents]]\n[agents.mcp_servers]\n",
            "[other.mcp_servers.acme-elsewhere]\n",
        );
        assert_eq!(
            names(text).unwrap(),
            [
                "acme quoted",
                "acme-dotted",
                "acme-esc",
                "acme-header",
                "acme-inline",
                "acme-literal",
                "acme-sub",
            ]
        );
        for broken in [
            "[mcp_servers.acme",
            "[mcp_servers.acme]] \n",
            "key = \n",
            "key = \"unclosed\n",
            "key = '''never closed\n",
            "key = [1, 2\n",
            "key = { a = 1 \n",
            "= 1\n",
            "key = 1 2\n",
            &format!("x = {}{}\n", "[".repeat(100), "]".repeat(100)),
        ] {
            assert_eq!(names(broken), None, "{broken:?}");
        }
    }

    /// Reads `text` on a thread of its own and returns what it named and
    /// how long it took; a read still running after `bound` fails the test
    /// there (the thread is left to the process's exit).
    fn timed(
        what: &str,
        text: String,
        bound: std::time::Duration,
    ) -> (Option<Vec<String>>, std::time::Duration) {
        let (tx, rx) = std::sync::mpsc::channel();
        std::thread::spawn(move || {
            let started = std::time::Instant::now();
            let got = names(&text);
            let _ = tx.send((got, started.elapsed()));
        });
        rx.recv_timeout(bound)
            .unwrap_or_else(|_| panic!("{what}: the read took longer than {bound:?}"))
    }

    /// `head`, then `line` repeated up to `size` bytes.
    fn filled(head: &str, line: &str, size: usize) -> String {
        let mut text = String::with_capacity(size);
        text.push_str(head);
        while text.len() + line.len() <= size {
            text.push_str(line);
        }
        text
    }

    /// A1 (third visit, the shape): reading Grok's config is linear in the
    /// file's size. A file just under the 1 MB cap whose keys are as deep
    /// as the reader takes (a 32-part header, 32-part dotted keys, arrays
    /// at that depth) reads within a generous multiple of a plain file of
    /// the same size, and within a hard bound; a key deeper than that, or a
    /// part longer than 4 KiB, is refused at once. The reader used to keep
    /// every prefix of every key path, so a deep header cost each later
    /// line its whole depth again (quadratic or worse): a cloned
    /// repository's `.grok/config.toml` could hang the engine.
    #[test]
    fn a_deep_or_long_key_near_the_size_cap_reads_in_time_linear_in_the_file() {
        const SIZE: usize = 1000 * 1024;
        const HARD: std::time::Duration = std::time::Duration::from_secs(5);
        let part = "a".repeat(30);
        let deep = |n: usize| vec![part.as_str(); n].join(".");
        let plain = filled("[mcp_servers.acme-wiki]\n", "x = 1\n", SIZE);
        let base = (0..3)
            .map(|_| timed("a plain file", plain.clone(), HARD).1)
            .min()
            .unwrap();
        let cases = [
            (
                "a 32-part header, then plain lines",
                filled(
                    &format!("[mcp_servers.acme-deep.{}]\n", deep(30)),
                    "x = 1\n",
                    SIZE,
                ),
                Some(vec!["acme-deep".to_string()]),
            ),
            (
                "32-part dotted keys on every line",
                filled(
                    "[mcp_servers]\n",
                    &format!("acme-dot.{} = 1\n", deep(30)),
                    SIZE,
                ),
                Some(vec!["acme-dot".to_string()]),
            ),
            (
                "arrays 32 parts deep on every line",
                filled(
                    "[mcp_servers.acme-arr]\n",
                    &format!("{} = [1, {{ k = 1 }}]\n", deep(31)),
                    SIZE,
                ),
                Some(vec!["acme-arr".to_string()]),
            ),
            (
                "a 3000-part header, then plain lines",
                filled(
                    &format!("[mcp_servers.{}]\n", vec!["a"; 2999].join(".")),
                    "x = 1\n",
                    SIZE,
                ),
                None,
            ),
            (
                "a 33-part dotted key",
                format!("mcp_servers.acme.{} = 1\n", deep(31)),
                None,
            ),
            (
                "a key part past 4 KiB",
                format!("[mcp_servers.\"{}\"]\n", "a".repeat(4097)),
                None,
            ),
        ];
        let limit = (base * 10).max(std::time::Duration::from_millis(50));
        for (what, text, want) in cases {
            let (got, took) = timed(what, text, HARD);
            assert_eq!(got, want, "{what}");
            assert!(
                took <= limit,
                "{what}: {took:?}, past ten times a plain file's {base:?}"
            );
        }
        // A part of 4 KiB exactly is read (a long project path as a key).
        let long = format!(
            "[projects.\"{}\"]\n[mcp_servers.acme-wiki]\n",
            "a".repeat(4096)
        );
        assert_eq!(names(&long), Some(vec!["acme-wiki".to_string()]));
    }
}
