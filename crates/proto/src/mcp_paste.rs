//! A pasted MCP server: the one parser behind Settings › MCP servers' Add
//! (and, later, an agent's proposal on a human-only card). Pure: text in,
//! drafts or a problem a person can act on out. Nothing here runs, connects
//! or writes. `protocol/desktop/mcp-add.json` pins what it accepts, what it
//! refuses and in which words.
//!
//! A draft keeps its secrets (env values, header values, a URL's query
//! values and sign-in, values of key-like flags and of `--header`/`-H`, and
//! key-like `NAME=value` arguments) for the write only:
//! its preview, its `Debug` and its error words never carry them.
//!
//! A command line is split into words here, never handed to a shell:
//! anything a shell would act on (`;`, `|`, `&`, `<`, `>`, a backtick, `$(`)
//! is refused unless quoted, and `$VAR` stays literal text.

use std::fmt;

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

/// A paste over this many bytes is refused before it is read.
pub const MAX_PASTE_BYTES: usize = 64 * 1024;
/// At most this many servers in one paste.
pub const MAX_PASTE_SERVERS: usize = 32;
/// What a secret value shows as.
pub const MASK: &str = "•••";
/// The longest server name.
const MAX_NAME_CHARS: usize = 64;

/// Why a paste can't be added. The `message` is the words a person sees.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum McpPasteErrorCode {
    Empty,
    TooLarge,
    ControlCharacters,
    BadJson,
    NoServers,
    TooManyServers,
    UnknownShape,
    NeedsName,
    BadName,
    InsecureUrl,
    BadUrl,
    NoCommand,
    UnclosedQuote,
    ShellSyntax,
    SeveralCommands,
    BadEntry,
    BadEnvName,
    BadHeaderName,
    /// Another agent's command that adds a server (`claude mcp add …`),
    /// not the server's own command.
    AgentCommand,
    /// Only the engine knows what is configured: a name in use.
    NameTaken,
    /// Invisible or direction-changing characters (bidi overrides and
    /// isolates, zero-width marks, the BOM) in what the preview shows: a
    /// command, an argument, a URL, a setting's or a header's name.
    InvisibleCharacters,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct McpPasteError {
    pub code: McpPasteErrorCode,
    pub message: String,
}

impl McpPasteError {
    pub fn new(code: McpPasteErrorCode, message: impl Into<String>) -> Self {
        Self {
            code,
            message: message.into(),
        }
    }
}

impl std::fmt::Display for McpPasteError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.message)
    }
}

impl std::error::Error for McpPasteError {}

/// A value that must never be printed, logged or sent anywhere but the
/// config file it belongs in. Its `Debug` is the mask.
#[derive(Clone, PartialEq, Eq)]
pub struct SecretValue(String);

impl SecretValue {
    pub fn new(value: impl Into<String>) -> Self {
        Self(value.into())
    }

    /// The value itself, for the write.
    pub fn expose(&self) -> &str {
        &self.0
    }
}

impl fmt::Debug for SecretValue {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str(MASK)
    }
}

/// How a draft reaches its server.
#[derive(Clone, PartialEq, Eq)]
pub enum McpDraftTransport {
    /// A command started on this computer, never through a shell.
    Stdio {
        command: String,
        args: Vec<String>,
        env: Vec<(String, SecretValue)>,
    },
    /// A remote server. The URL may hold a token in its query or sign-in.
    Http {
        url: String,
        headers: Vec<(String, SecretValue)>,
    },
}

/// Masked: the arguments with key-like flags' values hidden, the URL with
/// its sign-in, query values and fragment hidden, and every env and header
/// value as the mask.
impl fmt::Debug for McpDraftTransport {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Stdio { command, args, env } => f
                .debug_struct("Stdio")
                .field("command", command)
                .field("args", &mask_args(args).0)
                .field("env", env)
                .finish(),
            Self::Http { url, headers } => f
                .debug_struct("Http")
                .field("url", &masked_url(url))
                .field("headers", headers)
                .finish(),
        }
    }
}

/// One server read from a paste, secrets intact.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct McpServerDraft {
    pub name: String,
    pub transport: McpDraftTransport,
    /// Keys in a JSON entry that are not carried (sorted): anything but
    /// `command`, `args`, `env`, `url`, `type`, `headers` and `name`.
    pub ignored: Vec<String>,
}

/// What the page shows before anything is written: names, never values.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpServerPreview {
    pub name: String,
    /// `stdio` | `http`, as `McpServerRow::transport`.
    pub transport: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub command: Option<String>,
    /// The command's arguments; values of key-like flags are `MASK`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub args: Vec<String>,
    /// Every query value and any sign-in are `MASK`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub url: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub env_names: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub header_names: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub ignored: Vec<String>,
}

/// Where an add is saved and a remove deletes from. `Project` is the
/// project's `.mcp.json`; `User` is graff's `~/.codegraff/mcp.json`.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum McpServerScope {
    Project,
    User,
}

/// What the preview warns about, as codes the desktop puts in words.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum McpPreviewNote {
    /// A stdio server: adding it starts a command on this computer.
    RunsCommand,
    /// A project-level add whose settings hold secret values, which end up
    /// in a file that travels with the project.
    SecretsInProjectFile,
}

/// `PreviewMcpServer`'s reply when the paste reads: what would be written,
/// masked, and the id `AddMcpServer` confirms.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpAddPreview {
    pub preview_id: String,
    pub scope: McpServerScope,
    /// The file it is saved in, as a path a person recognises.
    pub saved_to: String,
    pub servers: Vec<McpServerPreview>,
    #[serde(default)]
    pub notes: Vec<McpPreviewNote>,
}

/// `PreviewMcpServer`'s reply: a preview, or the paste's problem.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(untagged)]
pub enum McpAddPreviewReply {
    Problem { problem: McpPasteError },
    Preview(McpAddPreview),
}

// ------------------------------------------------------------------ words

fn problem(code: McpPasteErrorCode, message: impl Into<String>) -> McpPasteError {
    McpPasteError::new(code, message)
}

/// Unicode format characters (category Cf) that can hide text or turn it
/// around: bidi embeddings, overrides, isolates and marks, zero-width
/// characters, the BOM, invisible operators and the like.
pub fn is_hidden_char(c: char) -> bool {
    matches!(
        c,
        '\u{00AD}'
            | '\u{0600}'..='\u{0605}'
            | '\u{061C}'
            | '\u{06DD}'
            | '\u{070F}'
            | '\u{08E2}'
            | '\u{180E}'
            | '\u{200B}'..='\u{200F}'
            | '\u{202A}'..='\u{202E}'
            | '\u{2060}'..='\u{2064}'
            | '\u{2066}'..='\u{206F}'
            | '\u{FEFF}'
            | '\u{FFF9}'..='\u{FFFB}'
            | '\u{110BD}'
            | '\u{110CD}'
            | '\u{13430}'..='\u{1343F}'
            | '\u{1BCA0}'..='\u{1BCA3}'
            | '\u{1D173}'..='\u{1D17A}'
            | '\u{E0001}'
            | '\u{E0020}'..='\u{E007F}'
    )
}

fn hidden(text: &str) -> bool {
    text.chars().any(is_hidden_char)
}

/// What a person reads must be what runs: a command, an argument, a URL or
/// a name with a hidden character is refused, never quoted back. Secret
/// values are the secret's own and stay as given (they are never shown).
fn invisible_characters() -> McpPasteError {
    problem(
        McpPasteErrorCode::InvisibleCharacters,
        "The paste has invisible or direction-changing characters, which can make it read as something other than what it is. Remove them and paste again.",
    )
}

/// A command and its arguments as the preview shows them (secret values
/// masked) hold no hidden character.
fn check_shown(command: &str, args: &[String]) -> Result<(), McpPasteError> {
    if hidden(command) || mask_args(args).0.iter().any(|a| hidden(a)) {
        return Err(invisible_characters());
    }
    Ok(())
}

/// How a name a person can't use is quoted back: control and hidden
/// characters as `?`, and at most 64 characters.
fn shown_name(name: &str) -> String {
    let mut out: String = name
        .chars()
        .take(MAX_NAME_CHARS)
        .map(|c| {
            if c.is_control() || is_hidden_char(c) {
                '?'
            } else {
                c
            }
        })
        .collect();
    if name.chars().count() > MAX_NAME_CHARS {
        out.push('…');
    }
    out
}

/// The words for a name that can't be a server's name; the engine's Remove
/// uses them too.
pub fn bad_name_error(name: &str) -> McpPasteError {
    problem(
        McpPasteErrorCode::BadName,
        format!(
            "“{}” can't be a server name. Use up to 64 letters, digits, dots, dashes and underscores, starting with a letter or digit.",
            shown_name(name)
        ),
    )
}

fn needs_name() -> McpPasteError {
    problem(McpPasteErrorCode::NeedsName, "Give this server a name.")
}

fn unknown_shape() -> McpPasteError {
    problem(
        McpPasteErrorCode::UnknownShape,
        "Couldn't tell what this is. Paste a URL starting with https://, a command such as npx -y @scope/package, or JSON with an mcpServers block.",
    )
}

fn bad_url() -> McpPasteError {
    problem(
        McpPasteErrorCode::BadUrl,
        "That address needs https:// and a host, like https://mcp.example.com/mcp.",
    )
}

fn bad_entry(name: &str, what: &str) -> McpPasteError {
    problem(
        McpPasteErrorCode::BadEntry,
        format!("“{}” {what}", shown_name(name)),
    )
}

// ------------------------------------------------------------------ parse

/// Reads a paste: a URL, a command line, or JSON in the shapes other tools
/// write. `name` is the person's name for a paste of one server.
pub fn parse_mcp_paste(
    text: &str,
    name: Option<&str>,
) -> Result<Vec<McpServerDraft>, McpPasteError> {
    if text.len() > MAX_PASTE_BYTES {
        return Err(problem(
            McpPasteErrorCode::TooLarge,
            "That's more than 64 KB. Paste one server's settings, not a whole file.",
        ));
    }
    if text
        .chars()
        .any(|c| c.is_control() && !matches!(c, '\n' | '\t' | '\r'))
    {
        return Err(problem(
            McpPasteErrorCode::ControlCharacters,
            "The paste has hidden control characters. Copy it again from where it came from.",
        ));
    }
    let trimmed = text.trim();
    if trimmed.is_empty() {
        return Err(problem(
            McpPasteErrorCode::Empty,
            "Paste a server's URL, the command that starts it, or its JSON settings.",
        ));
    }
    let body = strip_fence(trimmed);
    let hint = name.map(str::trim).filter(|n| !n.is_empty());
    let mut drafts = if body.starts_with('{') || body.starts_with('[') {
        parse_json(body, hint)?
    } else if url_scheme(body).is_some() {
        vec![parse_url_paste(body, hint)?]
    } else {
        vec![parse_command_line(body, hint)?]
    };
    drafts.sort_by(|a, b| a.name.cmp(&b.name));
    Ok(drafts)
}

/// A README's fenced block (```json … ```) without its fence.
fn strip_fence(text: &str) -> &str {
    let Some(rest) = text.strip_prefix("```") else {
        return text;
    };
    let Some(newline) = rest.find('\n') else {
        return text;
    };
    let inner = &rest[newline + 1..];
    let inner = inner.trim_end();
    inner.strip_suffix("```").unwrap_or(inner).trim()
}

/// The name a person gave, checked; else the one read from the paste.
fn named(hint: Option<&str>, inferred: Option<String>) -> Result<String, McpPasteError> {
    match hint {
        Some(h) if valid_server_name(h) => Ok(h.to_string()),
        Some(h) => Err(bad_name_error(h)),
        None => inferred.ok_or_else(needs_name),
    }
}

/// Whether `name` can be a server's name (and a key in a config file).
pub fn valid_server_name(name: &str) -> bool {
    let bytes = name.as_bytes();
    !bytes.is_empty()
        && bytes.len() <= MAX_NAME_CHARS
        && bytes[0].is_ascii_alphanumeric()
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'-' | b'_'))
}

// -------------------------------------------------------------------- url

/// `scheme` when `text` starts `scheme://`.
fn url_scheme(text: &str) -> Option<&str> {
    let end = text.find("://")?;
    let scheme = &text[..end];
    let mut chars = scheme.chars();
    let first = chars.next()?;
    (first.is_ascii_alphabetic()
        && chars.all(|c| c.is_ascii_alphanumeric() || matches!(c, '+' | '-' | '.')))
    .then_some(scheme)
}

/// An address split into the parts the mask and the name need.
struct UrlParts<'a> {
    scheme: &'a str,
    userinfo: Option<&'a str>,
    hostport: &'a str,
    host: &'a str,
    path: &'a str,
    query: Option<&'a str>,
    fragment: Option<&'a str>,
}

impl<'a> UrlParts<'a> {
    fn local(&self) -> bool {
        let host = self.host.to_ascii_lowercase();
        matches!(host.as_str(), "localhost" | "127.0.0.1" | "[::1]")
    }

    fn masked(&self) -> String {
        let mut out = format!("{}://", self.scheme);
        if self.userinfo.is_some() {
            out.push_str(MASK);
            out.push('@');
        }
        out.push_str(self.hostport);
        out.push_str(self.path);
        if let Some(q) = self.query {
            out.push('?');
            let pairs: Vec<String> = q
                .split('&')
                .map(|pair| match pair.split_once('=') {
                    Some((k, v)) if !v.is_empty() => format!("{k}={MASK}"),
                    Some(_) => pair.to_string(),
                    None if pair.is_empty() => String::new(),
                    None => MASK.to_string(),
                })
                .collect();
            out.push_str(&pairs.join("&"));
        }
        if let Some(f) = self.fragment {
            out.push('#');
            if !f.is_empty() {
                out.push_str(MASK);
            }
        }
        out
    }

    /// Every secret piece: the sign-in, each query value (or a bare query
    /// word), the fragment.
    fn secrets(&self) -> Vec<&'a str> {
        let mut out = Vec::new();
        if let Some(u) = self.userinfo {
            out.push(u);
            if let Some((_, password)) = u.split_once(':') {
                out.push(password);
            }
        }
        if let Some(q) = self.query {
            for pair in q.split('&') {
                match pair.split_once('=') {
                    Some((_, v)) if !v.is_empty() => out.push(v),
                    Some(_) => {}
                    None if !pair.is_empty() => out.push(pair),
                    None => {}
                }
            }
        }
        if let Some(f) = self.fragment.filter(|f| !f.is_empty()) {
            out.push(f);
        }
        out.retain(|s| !s.is_empty());
        out
    }

    /// The name graff infers too: the domain before the last dot
    /// (`mcp.example.test` → `example`); none for an address on this
    /// computer or a bare IP.
    fn inferred_name(&self) -> Option<String> {
        let host = self.host.to_ascii_lowercase();
        if self.local() || host.starts_with('[') || host.parse::<std::net::Ipv4Addr>().is_ok() {
            return None;
        }
        let labels: Vec<&str> = host.split('.').filter(|l| !l.is_empty()).collect();
        let name = match labels.len() {
            0 => return None,
            1 => labels[0],
            n => labels[n - 2],
        };
        valid_server_name(name).then(|| name.to_string())
    }
}

fn parse_url(url: &str) -> Result<UrlParts<'_>, McpPasteError> {
    let scheme = url_scheme(url).ok_or_else(bad_url)?;
    let lower = scheme.to_ascii_lowercase();
    if lower != "https" && lower != "http" {
        return Err(bad_url());
    }
    let after = &url[scheme.len() + 3..];
    // A backslash reads as `/` to a WHATWG URL parser: `a\@localhost` would
    // be host `a` there and sign-in `a\` at localhost here.
    if after.chars().any(|c| c.is_whitespace() || c == '\\') {
        return Err(bad_url());
    }
    let authority_end = after.find(['/', '?', '#']).unwrap_or(after.len());
    let (authority, rest) = after.split_at(authority_end);
    let (userinfo, hostport) = match authority.rsplit_once('@') {
        Some((u, h)) => (Some(u), h),
        None => (None, authority),
    };
    let host = if hostport.starts_with('[') {
        match hostport.find(']') {
            Some(end) => &hostport[..=end],
            None => return Err(bad_url()),
        }
    } else {
        hostport.split(':').next().unwrap_or("")
    };
    let port = &hostport[host.len()..];
    if host.is_empty()
        || (!port.is_empty()
            && !port
                .strip_prefix(':')
                .is_some_and(|p| !p.is_empty() && p.bytes().all(|b| b.is_ascii_digit())))
    {
        return Err(bad_url());
    }
    let (before_fragment, fragment) = match rest.split_once('#') {
        Some((b, f)) => (b, Some(f)),
        None => (rest, None),
    };
    let (path, query) = match before_fragment.split_once('?') {
        Some((p, q)) => (p, Some(q)),
        None => (before_fragment, None),
    };
    // The host and the path are shown as they are; the sign-in, the query's
    // values and the fragment are masked, so theirs stay as given.
    let query_keys = query
        .into_iter()
        .flat_map(|q| q.split('&'))
        .filter_map(|pair| pair.split_once('=').map(|(key, _)| key));
    if hidden(hostport) || hidden(path) || query_keys.into_iter().any(hidden) {
        return Err(invisible_characters());
    }
    let parts = UrlParts {
        scheme,
        userinfo,
        hostport,
        host,
        path,
        query,
        fragment,
    };
    if lower == "http" && !parts.local() {
        return Err(problem(
            McpPasteErrorCode::InsecureUrl,
            "Use an https:// address. Plain http:// is only for servers on this computer (localhost).",
        ));
    }
    Ok(parts)
}

/// The URL as a preview shows it; the mask alone if it doesn't read.
fn masked_url(url: &str) -> String {
    parse_url(url)
        .map(|p| p.masked())
        .unwrap_or_else(|_| MASK.to_string())
}

fn parse_url_paste(text: &str, hint: Option<&str>) -> Result<McpServerDraft, McpPasteError> {
    let parts = parse_url(text)?;
    let name = named(hint, parts.inferred_name())?;
    Ok(McpServerDraft {
        name,
        transport: McpDraftTransport::Http {
            url: text.to_string(),
            headers: Vec::new(),
        },
        ignored: Vec::new(),
    })
}

// ----------------------------------------------------------- command line

fn shell_syntax(op: &str) -> McpPasteError {
    problem(
        McpPasteErrorCode::ShellSyntax,
        format!(
            "The command line uses “{op}”, which needs a shell. CodeGraff starts the command directly: put the rest in a script and paste the script's path."
        ),
    )
}

fn unclosed_quote() -> McpPasteError {
    problem(
        McpPasteErrorCode::UnclosedQuote,
        "A quote in the command line isn't closed.",
    )
}

/// Splits a command line into words as a shell would quote them, without a
/// shell: single quotes keep everything, double quotes keep all but a
/// backtick or `$(` (refused, as a shell would run them). Outside quotes a
/// backslash escapes a space, a quote, a backslash or a shell operator and
/// is kept before anything else, so a Windows path (`C:\tools\x.exe`)
/// reads as typed. `$VAR` stays as typed.
fn split_words(line: &str) -> Result<Vec<String>, McpPasteError> {
    // A README's line continuations join into one line.
    let joined = line.replace("\\\r\n", "").replace("\\\n", "");
    if joined.contains(['\n', '\r']) {
        return Err(problem(
            McpPasteErrorCode::SeveralCommands,
            "Paste one command: this one runs over more than one line.",
        ));
    }
    let mut words = Vec::new();
    let mut word = String::new();
    let mut in_word = false;
    let mut chars = joined.chars().peekable();
    while let Some(c) = chars.next() {
        match c {
            ' ' | '\t' => {
                if in_word {
                    words.push(std::mem::take(&mut word));
                    in_word = false;
                }
            }
            '\'' => {
                in_word = true;
                loop {
                    match chars.next() {
                        None => return Err(unclosed_quote()),
                        Some('\'') => break,
                        Some(x) => word.push(x),
                    }
                }
            }
            '"' => {
                in_word = true;
                loop {
                    match chars.next() {
                        None => return Err(unclosed_quote()),
                        Some('"') => break,
                        Some('`') => return Err(shell_syntax("`")),
                        Some('$') if chars.peek() == Some(&'(') => return Err(shell_syntax("$(")),
                        Some('\\') => match chars.peek() {
                            Some(&n) if matches!(n, '"' | '\\' | '$' | '`') => {
                                word.push(n);
                                chars.next();
                            }
                            _ => word.push('\\'),
                        },
                        Some(x) => word.push(x),
                    }
                }
            }
            '\\' => {
                in_word = true;
                match chars.peek() {
                    Some(&n) if escapable(n) => {
                        word.push(n);
                        chars.next();
                    }
                    _ => word.push('\\'),
                }
            }
            ';' | '|' | '&' | '<' | '>' => return Err(shell_syntax(&c.to_string())),
            '`' => return Err(shell_syntax("`")),
            '$' if chars.peek() == Some(&'(') => return Err(shell_syntax("$(")),
            _ => {
                in_word = true;
                word.push(c);
            }
        }
    }
    if in_word {
        words.push(word);
    }
    Ok(words)
}

/// What a backslash outside quotes escapes: a space, a quote, a backslash
/// or a character a shell acts on. Before anything else it is kept.
fn escapable(c: char) -> bool {
    matches!(
        c,
        ' ' | '\t' | '\'' | '"' | '\\' | ';' | '|' | '&' | '<' | '>' | '`' | '$' | '(' | ')'
    )
}

fn valid_env_name(name: &str) -> bool {
    let mut bytes = name.bytes();
    bytes
        .next()
        .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
        && bytes.all(|b| b.is_ascii_alphanumeric() || b == b'_')
}

fn valid_header_name(name: &str) -> bool {
    !name.is_empty()
        && name.bytes().all(|b| {
            b.is_ascii_alphanumeric()
                || matches!(
                    b,
                    b'!' | b'#'
                        | b'$'
                        | b'%'
                        | b'&'
                        | b'\''
                        | b'*'
                        | b'+'
                        | b'-'
                        | b'.'
                        | b'^'
                        | b'_'
                        | b'`'
                        | b'|'
                        | b'~'
                )
        })
}

/// The last part of a path, without a Windows program suffix.
fn program_name(command: &str) -> &str {
    let base = command.rsplit(['/', '\\']).next().unwrap_or(command);
    for suffix in [".exe", ".cmd", ".bat"] {
        if let Some(stem) = base.strip_suffix(suffix) {
            return stem;
        }
    }
    base
}

/// A package's own name: `@acme/docs-mcp@1.4.0` → `docs-mcp`,
/// `acme-mcp==1.2` → `acme-mcp`.
fn package_name(spec: &str) -> &str {
    let unscoped = match spec.strip_prefix('@') {
        Some(rest) => rest.split_once('/').map(|(_, n)| n).unwrap_or(rest),
        None => spec,
    };
    let unscoped = unscoped.rsplit('/').next().unwrap_or(unscoped);
    unscoped
        .split(['@', '=', '<', '>', '[', '~', '!'])
        .next()
        .unwrap_or(unscoped)
}

/// The name a command line suggests: a package runner's package, else the
/// program itself.
fn command_name(command: &str, args: &[String]) -> Option<String> {
    let program = program_name(command);
    let name = match program {
        "npx" | "bunx" | "pnpx" | "uvx" | "pipx" => {
            package_name(args.iter().find(|a| !a.starts_with('-'))?)
        }
        _ => program,
    };
    valid_server_name(name).then(|| name.to_string())
}

fn parse_command_line(line: &str, hint: Option<&str>) -> Result<McpServerDraft, McpPasteError> {
    let words = split_words(line)?;
    let mut env = Vec::new();
    let mut rest = words.into_iter().peekable();
    while let Some((key, value)) = rest
        .peek()
        .and_then(|w| w.split_once('='))
        .filter(|(k, _)| valid_env_name(k))
        .map(|(k, v)| (k.to_string(), v.to_string()))
    {
        env.push((key, SecretValue::new(value)));
        rest.next();
    }
    let Some(command) = rest.next() else {
        return Err(problem(
            McpPasteErrorCode::NoCommand,
            "The command line has settings (KEY=value) but no command after them.",
        ));
    };
    let args: Vec<String> = rest.collect();
    check_shown(&command, &args)?;
    if let Some(agent) = agent_adding_a_server(&command, &args) {
        return Err(problem(
            McpPasteErrorCode::AgentCommand,
            format!(
                "That command adds a server to {agent}; it isn't the server itself. Paste the command that starts the server (what comes after --) or the server's URL."
            ),
        ));
    }
    let name = named(hint, command_name(&command, &args))?;
    Ok(McpServerDraft {
        name,
        transport: McpDraftTransport::Stdio { command, args, env },
        ignored: Vec::new(),
    })
}

/// The agent a command manages servers for (`claude mcp add …`): its
/// program is one of the agents' own, its first argument is `mcp` and its
/// second isn't `serve` (`claude mcp serve` is Claude Code as a server).
fn agent_adding_a_server(command: &str, args: &[String]) -> Option<&'static str> {
    if args.first().map(String::as_str) != Some("mcp")
        || args.get(1).map(String::as_str) == Some("serve")
    {
        return None;
    }
    let program = program_name(command);
    [
        "claude",
        "codex",
        "graff",
        "gemini",
        "cursor-agent",
        "opencode",
    ]
    .into_iter()
    .find(|agent| *agent == program)
}

/// Whether a flag's value is a secret: its name says key, token, secret,
/// password, passwd, auth or credential.
fn key_like(flag: &str) -> bool {
    let name = flag.trim_start_matches('-');
    let name = name.split('=').next().unwrap_or(name).to_ascii_lowercase();
    [
        "key",
        "token",
        "secret",
        "password",
        "passwd",
        "auth",
        "credential",
    ]
    .iter()
    .any(|w| name.contains(w))
}

/// Whether `arg` passes a header (`--header`, `-H`), whose value is
/// `Name: value`.
fn header_flag(arg: &str) -> bool {
    matches!(arg, "--header" | "-H")
}

/// A header's value as a preview shows it: masked after its first colon
/// (`Authorization: •••`), whole when it has none; and the secret part.
fn mask_header(value: &str) -> (String, &str) {
    match value.split_once(':') {
        Some((name, rest)) if !rest.trim().is_empty() => (format!("{name}: {MASK}"), rest.trim()),
        Some(_) => (value.to_string(), ""),
        None => (MASK.to_string(), value),
    }
}

/// Whether `name` (before `=` in a `NAME=value` argument) names a setting,
/// not a path or an address.
fn setting_name(name: &str) -> bool {
    let mut bytes = name.bytes();
    bytes
        .next()
        .is_some_and(|b| b.is_ascii_alphabetic() || b == b'_')
        && bytes.all(|b| b.is_ascii_alphanumeric() || matches!(b, b'_' | b'-' | b'.'))
}

/// The arguments as a preview shows them, and the secret values hidden:
/// a key-like flag's value (the next word unless it is another `--` flag,
/// or after its `=`), a header flag's value after its name, and the value
/// of a `NAME=value` argument whose NAME is key-like.
fn mask_args(args: &[String]) -> (Vec<String>, Vec<&str>) {
    let mut shown = Vec::with_capacity(args.len());
    let mut secrets = Vec::new();
    let mut i = 0;
    while i < args.len() {
        let arg = &args[i];
        let next = args.get(i + 1).filter(|n| !n.starts_with("--"));
        if header_flag(arg) {
            shown.push(arg.clone());
            if let Some(next) = next {
                let (masked, secret) = mask_header(next);
                shown.push(masked);
                secrets.push(secret);
                i += 1;
            }
        } else if let Some((flag, value)) = arg
            .split_once('=')
            .filter(|(flag, _)| flag.starts_with("--") && header_flag(flag))
        {
            let (masked, secret) = mask_header(value);
            shown.push(format!("{flag}={masked}"));
            secrets.push(secret);
        } else if arg.starts_with('-') && key_like(arg) {
            match arg.split_once('=') {
                Some((flag, value)) if !value.is_empty() => {
                    shown.push(format!("{flag}={MASK}"));
                    secrets.push(value);
                }
                Some(_) => shown.push(arg.clone()),
                None => {
                    shown.push(arg.clone());
                    if let Some(next) = next {
                        shown.push(MASK.to_string());
                        secrets.push(next.as_str());
                        i += 1;
                    }
                }
            }
        } else if let Some((name, value)) = arg
            .split_once('=')
            .filter(|(name, value)| setting_name(name) && key_like(name) && !value.is_empty())
        {
            shown.push(format!("{name}={MASK}"));
            secrets.push(value);
        } else {
            shown.push(arg.clone());
        }
        i += 1;
    }
    secrets.retain(|s| !s.is_empty());
    (shown, secrets)
}

// ------------------------------------------------------------------- json

fn json_problem(err: serde_json::Error) -> McpPasteError {
    if err.classify() == serde_json::error::Category::Eof {
        return problem(
            McpPasteErrorCode::BadJson,
            "That JSON stops before it ends: check for a missing } or ].",
        );
    }
    // Only the place: serde's own words can quote the text, secrets and all.
    problem(
        McpPasteErrorCode::BadJson,
        format!(
            "That JSON couldn't be read (line {}, column {}). Check for a missing or extra comma, quote or bracket there.",
            err.line(),
            err.column()
        ),
    )
}

fn parse_json(text: &str, hint: Option<&str>) -> Result<Vec<McpServerDraft>, McpPasteError> {
    let value: Value = serde_json::from_str(text).map_err(json_problem)?;
    let Value::Object(root) = value else {
        return Err(unknown_shape());
    };
    let block = match (root.get("mcpServers"), root.get("servers")) {
        (Some(block), _) => Some(block.clone()),
        (None, Some(block)) if block.is_object() => Some(block.clone()),
        _ => None,
    };
    if block.is_none() && (root.contains_key("command") || root.contains_key("url")) {
        // One server's settings: its name is the person's, else its own.
        let own = root
            .get("name")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|n| !n.is_empty());
        let name = match (hint, own) {
            (Some(h), _) => named(Some(h), None)?,
            (None, Some(own)) if valid_server_name(own) => own.to_string(),
            (None, Some(own)) => return Err(bad_name_error(own)),
            (None, None) => return Err(needs_name()),
        };
        return Ok(vec![entry(&name, &root, true)?]);
    }
    // A block of servers, or a bare map of names to servers.
    let servers = match block {
        Some(Value::Object(servers)) => servers,
        Some(_) => return Err(unknown_shape()),
        None => root,
    };
    if servers.is_empty() {
        return Err(problem(
            McpPasteErrorCode::NoServers,
            "That JSON has no servers in it.",
        ));
    }
    if servers.len() > MAX_PASTE_SERVERS {
        return Err(problem(
            McpPasteErrorCode::TooManyServers,
            "That's more than 32 servers. Add them a few at a time.",
        ));
    }
    if servers.values().any(|v| !v.is_object()) {
        return Err(unknown_shape());
    }
    let mut names: Vec<&String> = servers.keys().collect();
    names.sort();
    let rename = hint.filter(|_| servers.len() == 1);
    let mut drafts = Vec::with_capacity(servers.len());
    for key in names {
        let name = match rename {
            Some(h) => named(Some(h), None)?,
            None if valid_server_name(key) => key.clone(),
            None => return Err(bad_name_error(key)),
        };
        let Some(Value::Object(settings)) = servers.get(key) else {
            return Err(unknown_shape());
        };
        drafts.push(entry(&name, settings, false)?);
    }
    Ok(drafts)
}

fn string_map(
    name: &str,
    value: Option<&Value>,
    what: &str,
    valid_key: fn(&str) -> bool,
    bad_key: fn(&str) -> McpPasteError,
) -> Result<Vec<(String, SecretValue)>, McpPasteError> {
    let Some(value) = value else {
        return Ok(Vec::new());
    };
    let Value::Object(map) = value else {
        return Err(bad_entry(
            name,
            &format!("has {what} that aren't a map of names to text."),
        ));
    };
    let mut keys: Vec<&String> = map.keys().collect();
    keys.sort();
    let mut out = Vec::with_capacity(map.len());
    for key in keys {
        if hidden(key) {
            return Err(invisible_characters());
        }
        if !valid_key(key) {
            return Err(bad_key(key));
        }
        let Some(text) = map[key].as_str() else {
            return Err(bad_entry(
                name,
                &format!("has {what} whose values aren't text."),
            ));
        };
        out.push((key.clone(), SecretValue::new(text)));
    }
    Ok(out)
}

fn bad_env_name(key: &str) -> McpPasteError {
    problem(
        McpPasteErrorCode::BadEnvName,
        format!(
            "“{}” can't be an environment variable name.",
            shown_name(key)
        ),
    )
}

fn bad_header_name(key: &str) -> McpPasteError {
    problem(
        McpPasteErrorCode::BadHeaderName,
        format!("“{}” can't be an HTTP header name.", shown_name(key)),
    )
}

/// One server's settings from JSON. Only `command`, `args`, `env`, `url`,
/// `type` and `headers` (and `name` for a single entry) are carried;
/// anything else is listed as ignored.
fn entry(
    name: &str,
    settings: &Map<String, Value>,
    single: bool,
) -> Result<McpServerDraft, McpPasteError> {
    let command = settings.get("command");
    let url = settings.get("url");
    let kind = match settings.get("type") {
        None => None,
        Some(Value::String(t)) => Some(t.as_str()),
        Some(_) => return Err(bad_entry(name, "has a type that isn't text.")),
    };
    let (transport, carried): (McpDraftTransport, &[&str]) = match (command, url) {
        (Some(_), Some(_)) => {
            return Err(bad_entry(name, "has both a command and a url; keep one."));
        }
        (None, None) => return Err(bad_entry(name, "needs a command or a url.")),
        (Some(command), None) => {
            if !matches!(kind, None | Some("stdio")) {
                return Err(bad_entry(
                    name,
                    "has a command, so its type can only be stdio.",
                ));
            }
            let command = command
                .as_str()
                .map(str::trim)
                .filter(|c| !c.is_empty())
                .ok_or_else(|| bad_entry(name, "has a command that isn't text."))?
                .to_string();
            let args = match settings.get("args") {
                None => Vec::new(),
                Some(Value::Array(list)) => list
                    .iter()
                    .map(|a| a.as_str().map(String::from))
                    .collect::<Option<Vec<_>>>()
                    .ok_or_else(|| bad_entry(name, "has args that aren't all text."))?,
                Some(_) => return Err(bad_entry(name, "has args that aren't a list.")),
            };
            check_shown(&command, &args)?;
            let env = string_map(
                name,
                settings.get("env"),
                "env settings",
                valid_env_name,
                bad_env_name,
            )?;
            (
                McpDraftTransport::Stdio { command, args, env },
                &["command", "args", "env", "type"],
            )
        }
        (None, Some(url)) => {
            if !matches!(
                kind,
                None | Some("http" | "sse" | "streamable-http" | "streamableHttp")
            ) {
                return Err(bad_entry(
                    name,
                    "has a url, so its type can only be http, streamable-http or sse.",
                ));
            }
            let url = url
                .as_str()
                .map(str::trim)
                .ok_or_else(|| bad_entry(name, "has a url that isn't text."))?;
            parse_url(url)?;
            let headers = string_map(
                name,
                settings.get("headers"),
                "headers",
                valid_header_name,
                bad_header_name,
            )?;
            (
                McpDraftTransport::Http {
                    url: url.to_string(),
                    headers,
                },
                &["url", "headers", "type"],
            )
        }
    };
    let mut ignored: Vec<String> = settings
        .keys()
        .filter(|k| !carried.contains(&k.as_str()) && !(single && k.as_str() == "name"))
        .cloned()
        .collect();
    ignored.sort();
    if ignored.iter().any(|k| hidden(k)) {
        return Err(invisible_characters());
    }
    Ok(McpServerDraft {
        name: name.to_string(),
        transport,
        ignored,
    })
}

// ------------------------------------------------------------------ draft

impl McpServerDraft {
    /// The masked view of this draft.
    pub fn preview(&self) -> McpServerPreview {
        match &self.transport {
            McpDraftTransport::Stdio { command, args, env } => McpServerPreview {
                name: self.name.clone(),
                transport: "stdio".into(),
                command: Some(command.clone()),
                args: mask_args(args).0,
                url: None,
                env_names: env.iter().map(|(k, _)| k.clone()).collect(),
                header_names: Vec::new(),
                ignored: self.ignored.clone(),
            },
            McpDraftTransport::Http { url, headers } => McpServerPreview {
                name: self.name.clone(),
                transport: "http".into(),
                command: None,
                args: Vec::new(),
                url: Some(masked_url(url)),
                env_names: Vec::new(),
                header_names: headers.iter().map(|(k, _)| k.clone()).collect(),
                ignored: self.ignored.clone(),
            },
        }
    }

    /// graff's config entry for this server, secrets in the clear: for the
    /// write only.
    pub fn config_entry(&self) -> serde_json::Value {
        let pairs = |list: &[(String, SecretValue)]| -> Value {
            Value::Object(
                list.iter()
                    .map(|(k, v)| (k.clone(), Value::String(v.expose().to_string())))
                    .collect(),
            )
        };
        let mut entry = Map::new();
        match &self.transport {
            McpDraftTransport::Stdio { command, args, env } => {
                entry.insert("command".into(), json!(command));
                if !args.is_empty() {
                    entry.insert("args".into(), json!(args));
                }
                if !env.is_empty() {
                    entry.insert("env".into(), pairs(env));
                }
            }
            McpDraftTransport::Http { url, headers } => {
                entry.insert("url".into(), json!(url));
                if !headers.is_empty() {
                    entry.insert("headers".into(), pairs(headers));
                }
            }
        }
        Value::Object(entry)
    }

    /// Whether any value in this draft is secret (env, headers, a URL's
    /// query or sign-in, a key-like flag's value).
    pub fn has_secrets(&self) -> bool {
        !self.secret_values().is_empty()
    }

    /// The values to mask in what a program handed this draft says back
    /// (an agent's error, crash or log line): each secret value that is
    /// long enough to be one, or whose name says it is one
    /// ([`worth_masking`]); a key-like flag's value and a URL's sign-in
    /// always. A short value under an ordinary name (`DEBUG=1`) isn't: it
    /// would mask every "1" the program says. Never show or log what this
    /// returns.
    pub fn values_to_mask(&self) -> Vec<&str> {
        let mut out: Vec<&str> = Vec::new();
        match &self.transport {
            McpDraftTransport::Stdio { args, env, .. } => {
                out.extend(
                    env.iter()
                        .filter(|(k, v)| worth_masking(Some(k), v.expose()))
                        .map(|(_, v)| v.expose()),
                );
                out.extend(mask_args(args).1);
            }
            McpDraftTransport::Http { url, headers } => {
                out.extend(
                    headers
                        .iter()
                        .filter(|(k, v)| worth_masking(Some(k), v.expose()))
                        .map(|(_, v)| v.expose()),
                );
                if let Ok(parts) = parse_url(url) {
                    let signin = parts.userinfo.map(|u| (u, u.split_once(':')));
                    out.extend(parts.secrets().into_iter().filter(|s| {
                        signin.is_some_and(|(u, p)| *s == u || p.is_some_and(|(_, p)| *s == p))
                            || worth_masking(None, s)
                    }));
                }
            }
        }
        out.retain(|s| !s.is_empty());
        out
    }

    /// Every secret value in this draft, for masking what another program
    /// says back (graff's error text) before a person sees it. Never show
    /// or log what this returns.
    pub fn secret_values(&self) -> Vec<&str> {
        let mut out: Vec<&str> = Vec::new();
        match &self.transport {
            McpDraftTransport::Stdio { args, env, .. } => {
                out.extend(env.iter().map(|(_, v)| v.expose()));
                out.extend(mask_args(args).1);
            }
            McpDraftTransport::Http { url, headers } => {
                out.extend(headers.iter().map(|(_, v)| v.expose()));
                if let Ok(parts) = parse_url(url) {
                    out.extend(parts.secrets());
                }
            }
        }
        out.retain(|s| !s.is_empty());
        out
    }
}

/// A value this short is masked whole only when its name says it is a
/// secret ([`worth_masking`]).
pub const MIN_SECRET_CHARS: usize = 6;

/// Whether a value named `name` (an env variable, a header) is masked in
/// what a program handed it says back: when it has at least
/// [`MIN_SECRET_CHARS`] characters, or its name looks like a secret's
/// (key, token, secret, password, passwd, auth, credential, in any case).
pub fn worth_masking(name: Option<&str>, value: &str) -> bool {
    value.chars().count() >= MIN_SECRET_CHARS || name.is_some_and(key_like)
}

/// `text` with every one of `values` replaced by the mask: in each
/// spelling another program may echo it in (see [`spellings`]; a
/// percent-encoding's hex digits in either case), and each long word of
/// one, in case only part of it is echoed. For what a program that was
/// handed secrets says back (graff's error text, an agent's error or
/// crash), before a person or a log sees it.
pub fn mask_secret_values<'a>(text: &str, values: impl IntoIterator<Item = &'a str>) -> String {
    mask_secret_values_cut(text, values, false, false)
}

/// [`mask_secret_values`] for text cut out of something longer:
/// `head_cut` when its beginning was dropped (it may start with the end of
/// a value), `tail_cut` when its end was (it may end with a value's
/// beginning). Such a part of a value, however short, is masked too, so a
/// cut never shows what the whole value would have hidden.
pub fn mask_secret_values_cut<'a>(
    text: &str,
    values: impl IntoIterator<Item = &'a str>,
    head_cut: bool,
    tail_cut: bool,
) -> String {
    let mut secrets: Vec<String> = Vec::new();
    for value in values {
        for (spelling, split) in spellings(value) {
            if split {
                secrets.extend(
                    spelling
                        .split_whitespace()
                        .filter(|w| w.len() >= 6)
                        .map(String::from),
                );
            }
            secrets.push(spelling);
        }
    }
    secrets.retain(|s| !s.is_empty());
    if secrets.is_empty() {
        return text.to_string();
    }
    for secret in &mut secrets {
        *secret = hex_upper(secret);
    }
    secrets.sort_by(|a, b| b.len().cmp(&a.len()).then_with(|| a.cmp(b)));
    secrets.dedup();
    // `norm` and `text` differ only in ASCII hex digits, so an index into
    // one is the same character boundary in the other.
    let norm = hex_upper(text);
    // Every stretch a value (or a cut part of one) covers; overlapping or
    // touching stretches are masked as one, so when one value's end is
    // another's start no remainder of either shows.
    let mut spans: Vec<(usize, usize)> = Vec::new();
    if head_cut {
        // The longest end of a value the text starts with.
        let cut = secrets
            .iter()
            .flat_map(|s| (1..s.len()).map(move |k| (s, k)))
            .filter(|(s, k)| {
                let from = s.len() - k;
                s.is_char_boundary(from) && norm.starts_with(&s[from..])
            })
            .map(|(_, k)| k)
            .max();
        if let Some(k) = cut {
            spans.push((0, k));
        }
    }
    if tail_cut {
        // The longest beginning of a value the text ends with.
        let cut = secrets
            .iter()
            .flat_map(|s| (1..s.len()).map(move |k| (s, k)))
            .filter(|(s, k)| s.is_char_boundary(*k) && norm.ends_with(&s[..*k]))
            .map(|(_, k)| k)
            .max();
        if let Some(k) = cut {
            spans.push((norm.len() - k, norm.len()));
        }
    }
    for secret in &secrets {
        // Overlapping occurrences too.
        let mut from = 0;
        while let Some(at) = norm[from..].find(secret.as_str()) {
            let at = from + at;
            spans.push((at, at + secret.len()));
            from = at + norm[at..].chars().next().map_or(1, char::len_utf8);
        }
    }
    if spans.is_empty() {
        return text.to_string();
    }
    spans.sort();
    let mut out = String::with_capacity(text.len());
    let mut last = 0;
    let mut open: Option<(usize, usize)> = None;
    for (start, end) in spans {
        match open {
            Some((s, e)) if start <= e => open = Some((s, e.max(end))),
            _ => {
                if let Some((s, e)) = open {
                    out.push_str(&text[last..s]);
                    out.push_str(MASK);
                    last = e;
                }
                open = Some((start, end));
            }
        }
    }
    if let Some((s, e)) = open {
        out.push_str(&text[last..s]);
        out.push_str(MASK);
        last = e;
    }
    out.push_str(&text[last..]);
    out
}

/// `text` with the two hex digits after each `%` in upper case, so a
/// percent-encoding matches whichever case its digits were written in.
/// Only ASCII letters change: every index is kept.
fn hex_upper(text: &str) -> String {
    let mut bytes = text.as_bytes().to_vec();
    let mut i = 0;
    while i + 2 < bytes.len() {
        if bytes[i] == b'%' && bytes[i + 1].is_ascii_hexdigit() && bytes[i + 2].is_ascii_hexdigit()
        {
            bytes[i + 1] = bytes[i + 1].to_ascii_uppercase();
            bytes[i + 2] = bytes[i + 2].to_ascii_uppercase();
            i += 3;
        } else {
            i += 1;
        }
    }
    String::from_utf8(bytes).unwrap_or_else(|_| text.to_string())
}

/// The ways a secret can come back in another program's words, and whether
/// its long words are masked alone too: as pasted, percent-decoded (with a
/// `+` kept, and read as a space), percent-encoded, and JSON-escaped.
fn spellings(value: &str) -> Vec<(String, bool)> {
    let mut out = vec![(value.to_string(), true)];
    if let Some(decoded) = percent_decoded(value) {
        out.push((decoded.replace('+', " "), false));
        out.push((decoded, true));
    }
    out.push((percent_encoded(value), true));
    if let Ok(quoted) = serde_json::to_string(value) {
        let escaped = &quoted[1..quoted.len() - 1];
        out.push((escaped.to_string(), true));
    }
    out
}

/// `value` with each `%XX` decoded; none when it has none or the result
/// isn't text.
fn percent_decoded(value: &str) -> Option<String> {
    if !value.contains('%') {
        return None;
    }
    let bytes = value.as_bytes();
    let mut out = Vec::with_capacity(bytes.len());
    let mut i = 0;
    while i < bytes.len() {
        let hex = |b: u8| (b as char).to_digit(16);
        match (bytes[i], bytes.get(i + 1), bytes.get(i + 2)) {
            (b'%', Some(&h), Some(&l)) if hex(h).is_some() && hex(l).is_some() => {
                out.push((hex(h)? * 16 + hex(l)?) as u8);
                i += 3;
            }
            (b, _, _) => {
                out.push(b);
                i += 1;
            }
        }
    }
    String::from_utf8(out).ok()
}

/// `value` with every byte but an unreserved one (`A-Z a-z 0-9 - . _ ~`)
/// written `%XX`.
fn percent_encoded(value: &str) -> String {
    let mut out = String::with_capacity(value.len());
    for b in value.bytes() {
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'.' | b'_' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

/// What a preview of `drafts` saved at `scope` warns about, in this order:
/// `RunsCommand`, then `SecretsInProjectFile`.
pub fn preview_notes(drafts: &[McpServerDraft], scope: McpServerScope) -> Vec<McpPreviewNote> {
    let mut notes = Vec::new();
    if drafts
        .iter()
        .any(|d| matches!(d.transport, McpDraftTransport::Stdio { .. }))
    {
        notes.push(McpPreviewNote::RunsCommand);
    }
    if scope == McpServerScope::Project && drafts.iter().any(McpServerDraft::has_secrets) {
        notes.push(McpPreviewNote::SecretsInProjectFile);
    }
    notes
}

#[cfg(test)]
mod tests {
    use super::*;

    /// MG-M2 (implementer's, DA-3's rule): text cut from something longer
    /// has a value's end at its head, or its beginning at its tail, masked
    /// however short; uncut text keeps a word that merely shares letters
    /// with a value; a percent-encoding is matched in either case.
    #[test]
    fn a_cut_value_is_masked_at_the_edge_it_was_cut_at() {
        let value = "synthetic-long-secret-0123456789";
        let tail = "456789 then the rest";
        assert_eq!(
            mask_secret_values_cut(tail, [value], true, false),
            format!("{MASK} then the rest")
        );
        assert_eq!(mask_secret_values(tail, [value]), tail, "not cut: kept");
        let head = "the start then synthetic-lo";
        assert_eq!(
            mask_secret_values_cut(head, [value], false, true),
            format!("the start then {MASK}")
        );
        assert_eq!(
            mask_secret_values_cut(
                "9 and synthetic-long-secret-0123456789 again",
                [value],
                true,
                true
            ),
            format!("{MASK} and {MASK} again")
        );
        assert_eq!(
            mask_secret_values_cut("e%2fv rest", ["a/e/v"], true, false),
            format!("{MASK} rest")
        );
    }

    /// MG-M3 (third visit, A5): when one value's end is another's start,
    /// no remainder of either shows, whichever order they're given in and
    /// whichever is longer.
    #[test]
    fn overlapping_values_leave_no_remainder_of_either() {
        let a = "synthetic-abcdef-123456";
        let b = "123456-ghijkl-synthetic";
        for values in [[a, b], [b, a]] {
            assert_eq!(
                mask_secret_values("x synthetic-abcdef-123456-ghijkl-synthetic y", values),
                format!("x {MASK} y")
            );
        }
        let short = "123456-gh";
        assert_eq!(
            mask_secret_values("x synthetic-abcdef-123456-gh y", [a, short]),
            format!("x {MASK} y")
        );
    }

    #[test]
    fn a_dollar_word_is_kept_and_a_substitution_is_refused() {
        let words = split_words(r#"acme --root $HOME "${USER}" '$(x)'"#).unwrap();
        assert_eq!(words, ["acme", "--root", "$HOME", "${USER}", "$(x)"]);
        assert_eq!(
            split_words("acme $(x)").unwrap_err().code,
            McpPasteErrorCode::ShellSyntax
        );
    }

    #[test]
    fn a_masked_url_keeps_its_shape() {
        let p = parse_url("https://u:p@h.example.test:8443/a?x=1&flag#frag").unwrap();
        assert_eq!(
            p.masked(),
            "https://•••@h.example.test:8443/a?x=•••&•••#•••"
        );
        assert_eq!(p.secrets(), ["u:p", "p", "1", "flag", "frag"]);
        assert!(matches!(
            parse_url("https://h.example.test:80x/"),
            Err(e) if e.code == McpPasteErrorCode::BadUrl
        ));
    }
}
