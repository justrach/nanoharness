//! A pasted MCP server: the one parser behind Settings › MCP servers' Add
//! (and, later, an agent's proposal on a human-only card). Pure: text in,
//! drafts or a problem a person can act on out. Nothing here runs, connects
//! or writes. `protocol/desktop/mcp-add.json` pins what it accepts, what it
//! refuses and in which words.
//!
//! A draft keeps its secrets (env values, header values, a URL's query
//! values and sign-in, and values of key-like flags) for the write only:
//! its preview, its `Debug` and its error words never carry them.
//!
//! TEST-AUTHOR STUB: the types are the contract the tests compile against;
//! every function below is a placeholder that makes those tests fail.

use serde::{Deserialize, Serialize};

/// A paste over this many bytes is refused before it is read.
pub const MAX_PASTE_BYTES: usize = 64 * 1024;
/// At most this many servers in one paste.
pub const MAX_PASTE_SERVERS: usize = 32;
/// What a secret value shows as.
pub const MASK: &str = "•••";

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
    /// Only the engine knows what is configured: a name in use.
    NameTaken,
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
/// config file it belongs in.
// STUB: derived Debug prints the value; the masking tests fail until this
// prints `MASK` instead.
#[derive(Debug, Clone, PartialEq, Eq)]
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

/// How a draft reaches its server.
#[derive(Debug, Clone, PartialEq, Eq)]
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

/// Reads a paste: a URL, a command line, or JSON in the shapes other tools
/// write. `name` is the person's name for a paste of one server.
pub fn parse_mcp_paste(
    text: &str,
    name: Option<&str>,
) -> Result<Vec<McpServerDraft>, McpPasteError> {
    // STUB: refuses everything, with words no vector expects.
    let _ = (text, name);
    Err(McpPasteError::new(
        McpPasteErrorCode::UnknownShape,
        "unimplemented",
    ))
}

/// Whether `name` can be a server's name (and a key in a config file).
pub fn valid_server_name(name: &str) -> bool {
    // STUB
    let _ = name;
    false
}

impl McpServerDraft {
    /// The masked view of this draft.
    pub fn preview(&self) -> McpServerPreview {
        // STUB: an empty preview.
        McpServerPreview {
            name: String::new(),
            transport: String::new(),
            command: None,
            args: Vec::new(),
            url: None,
            env_names: Vec::new(),
            header_names: Vec::new(),
            ignored: Vec::new(),
        }
    }

    /// graff's config entry for this server, secrets in the clear: for the
    /// write only.
    pub fn config_entry(&self) -> serde_json::Value {
        // STUB
        serde_json::Value::Null
    }

    /// Whether any value in this draft is secret (env, headers, a URL's
    /// query or sign-in, a key-like flag's value).
    pub fn has_secrets(&self) -> bool {
        // STUB
        false
    }
}

/// What a preview of `drafts` saved at `scope` warns about, in this order:
/// `RunsCommand`, then `SecretsInProjectFile`.
pub fn preview_notes(drafts: &[McpServerDraft], scope: McpServerScope) -> Vec<McpPreviewNote> {
    // STUB
    let _ = (drafts, scope);
    Vec::new()
}
