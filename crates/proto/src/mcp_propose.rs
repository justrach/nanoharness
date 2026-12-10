//! An agent's proposal of an MCP server (`propose_mcp_server` on Harness's
//! own tool server, the engine's `ProposeMcpServer`): the agent sends the
//! same kind of text a person pastes in Settings › MCP servers, the engine
//! reads it with [`crate::mcp_paste`] and asks the person in the agent's
//! chat with a human-only question, and only the person's Add writes it,
//! through Settings' own write. The agent never adds anything itself.
//!
//! This module holds the wire types, the words both sides agree on and the
//! pure rules (the agent's reason, and which proposals count as "the same
//! server" for the repeat rule). `protocol/desktop/mcp-propose.json` pins
//! them; the engine and the tool server each run it.

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::mcp_paste::{
    McpPreviewNote, McpServerDraft, McpServerPreview, McpServerScope, is_hidden_char,
};
use crate::mcp_servers::McpServerState;

/// The engine method behind the `propose_mcp_server` tool.
pub const METHOD: &str = "ProposeMcpServer";
/// Every proposal question's request id starts with this, so the host
/// routes its answer to the proposal, not to an agent.
pub const REQUEST_PREFIX: &str = "mcp-proposal-";
/// The question's header.
pub const HEADER: &str = "Add an MCP server?";
/// The answer that adds the server. Nothing else does.
pub const ADD_LABEL: &str = "Add";
/// The answer that doesn't.
pub const DECLINE_LABEL: &str = "Don't add";
/// The longest reason an agent may give, after it is cleaned.
pub const REASON_MAX_CHARS: usize = 280;
/// Proposals that end without an add before a chat takes no more until
/// the person writes in it.
pub const CLOSES_BEFORE_PAUSE: usize = 3;
/// How long the engine waits for the person (and the ceiling of `waitMs`).
pub const WAIT_MS: u64 = 600_000;
/// Said under "Saves to" when the chat's agent works in its own worktree,
/// which is where a project-level server is saved (O6).
pub const WORKTREE_NOTE: &str = "This chat works in its own worktree; the server is saved there, not in the project's main folder.";

/// The proposal question's id (one question per proposal).
pub const QUESTION_ID: &str = "mcp-proposal";
/// What labels the agent's reason, on the card and in the words.
pub const REASON_LABEL: &str = "In the agent's words:";

/// The refusal words for [`codes`], as the agent hears them.
pub mod words {
    pub const PROPOSAL_OPEN: &str = "A server proposal is already waiting for the person in this chat. Wait for their answer before proposing another.";
    pub const DECLINED_HERE: &str = "This server was already proposed in this chat and not added. Don't propose it again unless the person asks for it.";
    pub const PAUSED_HERE: &str = "Three server proposals in this chat ended without an add. Don't propose another unless the person asks for one.";
    pub const NO_TURN: &str =
        "A server can only be proposed while your turn is running in this chat.";
    pub const NEEDS_PROJECT: &str =
        "Pick a project first: a project-level server is saved in its .mcp.json.";
    pub const REASON_TOO_LONG: &str = "The reason is limited to 280 characters.";
    /// An answer from an agent (the existing human-only words).
    pub const AGENT_ANSWER: &str = "this prompt requires human approval in the CodeGraff UI";
    /// An answer or a dismissal from another device.
    pub const REMOTE_ANSWER: &str = "An MCP server can only be added from CodeGraff on the computer the agent runs on. Answer it there.";
    /// An answer to a proposal that is no longer open.
    pub const CLOSED: &str = "This proposal is no longer open, so nothing was added.";
    /// The turn was stopped while the person was deciding.
    pub const STOPPED: &str = "The turn was stopped before the person answered. Nothing was added.";
    /// The turn ended while the person was deciding.
    pub const TURN_ENDED: &str = "Your turn ended before the person answered. Nothing was added.";
}

/// Problem codes the engine adds to the parser's (`McpPasteErrorCode`,
/// whose snake-case names travel in the same `code` field).
pub mod codes {
    /// Another proposal in this chat is waiting for the person.
    pub const PROPOSAL_OPEN: &str = "proposal_open";
    /// The person turned these servers down in this chat already.
    pub const DECLINED_HERE: &str = "declined_here";
    /// Three proposals in this chat ended without an add.
    pub const PAUSED_HERE: &str = "paused_here";
    /// No turn is running in that chat (or it isn't on this device).
    pub const NO_TURN: &str = "no_turn";
    /// A project-level save in a chat with no project.
    pub const NEEDS_PROJECT: &str = "needs_project";
    /// The reason is too long once cleaned.
    pub const REASON_TOO_LONG: &str = "reason_too_long";
}

/// A proposal refused before any question is raised: the parser's problem
/// (its own code and words) or one of [`codes`].
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct McpProposalProblem {
    pub code: String,
    pub message: String,
}

/// One added server, as the agent hears about it: its name and how it is
/// doing, never its settings or graff's words.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct McpProposalServer {
    pub name: String,
    pub state: McpServerState,
}

/// `ProposeMcpServer`'s reply. Nothing in it is a secret.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "outcome", rename_all = "camelCase")]
pub enum McpProposalReply {
    /// The person pressed Add and the servers were saved.
    #[serde(rename_all = "camelCase")]
    Added {
        scope: McpServerScope,
        saved_to: String,
        servers: Vec<McpProposalServer>,
        /// For an agent Harness hands servers in its frame (not graff): when
        /// the added servers reach it, or why one doesn't
        /// (`mcp_agents::reach_words`). Absent otherwise.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        reach: Option<String>,
    },
    /// The person said no (Don't add, or Cancel question).
    Declined,
    /// Nobody answered in time; the question was closed.
    TimedOut,
    /// The question closed without an answer: the turn stopped or ended.
    Withdrawn { message: String },
    /// The person said yes but the write failed; graff's words, masked.
    Failed { message: String },
    /// Refused before any question was raised.
    Refused { problem: McpProposalProblem },
}

/// The card the desktop draws for a proposal question
/// (`UserInputQuestion::mcp_proposal`): Settings' preview without its
/// `previewId`, where it is saved, the notes, and the agent's reason apart
/// from them. Masked: nothing in it is a secret.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpProposalCard {
    pub scope: McpServerScope,
    pub saved_to: String,
    pub servers: Vec<McpServerPreview>,
    #[serde(default)]
    pub notes: Vec<McpPreviewNote>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reason: Option<String>,
    /// The chat's agent works in its own worktree, which is where a
    /// project-level server is saved (O6). Absent when false.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub in_worktree: bool,
}

/// Settings' words for a preview note (`mcp-add.json` `noteWords`).
pub fn note_words(note: McpPreviewNote) -> &'static str {
    match note {
        McpPreviewNote::RunsCommand => {
            "Adding it starts this command on this computer, with your permissions, to check that it works. Agents start it again in each chat."
        }
        McpPreviewNote::SecretsInProjectFile => {
            "Its secret values will be written into this project's .mcp.json, where anyone with the project can read them."
        }
    }
}

/// The agent's reason as the person sees it: one line, no control or
/// format characters (newlines, tabs, bidi overrides, zero-width marks
/// become a space or go), runs of spaces as one, trimmed, at most
/// [`REASON_MAX_CHARS`]. Blank is `None`; longer is refused
/// ([`codes::REASON_TOO_LONG`]).
pub fn clean_reason(raw: Option<&str>) -> Result<Option<String>, McpProposalProblem> {
    let Some(raw) = raw else {
        return Ok(None);
    };
    let mut out = String::with_capacity(raw.len());
    let mut space = false;
    for c in raw.chars() {
        if is_hidden_char(c) {
            continue;
        }
        if c.is_control() || c.is_whitespace() {
            space = true;
            continue;
        }
        if space && !out.is_empty() {
            out.push(' ');
        }
        space = false;
        out.push(c);
    }
    if out.is_empty() {
        return Ok(None);
    }
    if out.chars().count() > REASON_MAX_CHARS {
        return Err(McpProposalProblem {
            code: codes::REASON_TOO_LONG.into(),
            message: words::REASON_TOO_LONG.into(),
        });
    }
    Ok(Some(out))
}

/// What makes two proposals "the same server" for the repeat rule: what
/// each would run or reach (its config entry), not its name, its spelling
/// or where it is saved. Order-free across a paste of several. Never
/// shown or logged (it is derived from secrets).
pub fn proposal_key(drafts: &[McpServerDraft]) -> String {
    let mut entries: Vec<String> = drafts
        .iter()
        .map(|d| d.config_entry().to_string())
        .collect();
    entries.sort();
    entries.dedup();
    let mut hash = Sha256::new();
    for entry in &entries {
        hash.update((entry.len() as u64).to_le_bytes());
        hash.update(entry.as_bytes());
    }
    hash.finalize().iter().map(|b| format!("{b:02x}")).collect()
}

/// The proposal question's `question` text (P5): everything the card shows,
/// in words, for every client that doesn't draw the card (older desktops,
/// the phone). Markdown, with the agent's reason escaped and last.
pub fn proposal_words(card: &McpProposalCard) -> String {
    let mut paragraphs: Vec<String> = Vec::new();
    for server in &card.servers {
        let what = if server.transport == "http" {
            "a remote server"
        } else {
            "a command on this computer"
        };
        paragraphs.push(format!("**{}** · {what}", server.name));
        if let Some(url) = &server.url {
            paragraphs.push(code(url));
        } else if let Some(command) = &server.command {
            // Quoted by the card's rule, so one argument reads as one.
            paragraphs.push(code(&command_line(command, &server.args)));
        }
        if let Some(line) = names_line("Settings", &server.env_names) {
            paragraphs.push(line);
        }
        if let Some(line) = names_line("Headers", &server.header_names) {
            paragraphs.push(line);
        }
        if !server.ignored.is_empty() {
            let names: Vec<String> = server.ignored.iter().map(|n| code(n)).collect();
            paragraphs.push(format!("Left out: {}", names.join(", ")));
        }
    }
    let place = match card.scope {
        McpServerScope::Project => "for this project",
        McpServerScope::User => "for all projects",
    };
    paragraphs.push(format!("Saves to {}, {place}", code(&card.saved_to)));
    if card.in_worktree {
        paragraphs.push(WORKTREE_NOTE.to_string());
    }
    for note in &card.notes {
        paragraphs.push(note_words(*note).to_string());
    }
    if let Some(reason) = &card.reason {
        paragraphs.push(format!("{REASON_LABEL} “{}”", escape_markdown(reason)));
    }
    paragraphs.join("\n\n")
}

/// "Settings: `A`, `B` (values hidden)"; none for no names.
fn names_line(label: &str, names: &[String]) -> Option<String> {
    if names.is_empty() {
        return None;
    }
    let hidden = if names.len() == 1 {
        "(value hidden)"
    } else {
        "(values hidden)"
    };
    let names: Vec<String> = names.iter().map(|n| code(n)).collect();
    Some(format!("{label}: {} {hidden}", names.join(", ")))
}

/// `text` as one Markdown code span, fenced longer than any run of
/// backticks inside it, on one line.
fn code(text: &str) -> String {
    let text: String = text
        .chars()
        .map(|c| if c.is_control() { ' ' } else { c })
        .collect();
    let mut longest = 0;
    let mut run = 0;
    for c in text.chars() {
        run = if c == '`' { run + 1 } else { 0 };
        longest = longest.max(run);
    }
    let fence = "`".repeat(longest + 1);
    if longest == 0 {
        format!("{fence}{text}{fence}")
    } else {
        format!("{fence} {text} {fence}")
    }
}

/// The agent's reason with Markdown's syntax characters escaped, so it reads
/// as written wherever `question` is rendered as Markdown.
fn escape_markdown(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    for c in text.chars() {
        if matches!(
            c,
            '\\' | '`' | '*' | '_' | '[' | ']' | '<' | '>' | '#' | '~' | '|' | '!' | '$'
        ) {
            out.push('\\');
        }
        out.push(c);
    }
    out
}

/// A command and its arguments as one line a person reads, each argument
/// reading as one (`commandLines` in `protocol/desktop/mcp-propose.json`;
/// the card draws the same with `view_mcp_preview.zig` `formatCommandLine`).
pub fn command_line(command: &str, args: &[String]) -> String {
    std::iter::once(command)
        .chain(args.iter().map(String::as_str))
        .map(shell_word)
        .collect::<Vec<_>>()
        .join(" ")
}

/// One word of [`command_line`]: as it is when it is plain, else in single
/// quotes with each `'` inside written `'\''`, as a POSIX shell reads it.
/// Plain is non-empty with no whitespace, no control character, no quote,
/// backslash or backtick, and none of `;|&<>$()*?#~!{}[]`.
fn shell_word(word: &str) -> std::borrow::Cow<'_, str> {
    let plain = !word.is_empty()
        && !word.chars().any(|c| {
            c.is_whitespace()
                || c.is_control()
                || matches!(
                    c,
                    '\'' | '"'
                        | '\\'
                        | ';'
                        | '|'
                        | '&'
                        | '<'
                        | '>'
                        | '`'
                        | '$'
                        | '('
                        | ')'
                        | '*'
                        | '?'
                        | '#'
                        | '~'
                        | '!'
                        | '{'
                        | '}'
                        | '['
                        | ']'
                )
        });
    if plain {
        return word.into();
    }
    format!("'{}'", word.replace('\'', "'\\''")).into()
}

/// How long the engine waits for the person: what the call asked for, never
/// more than `ceiling` (`WAIT_MS`), and `ceiling` when it asked nothing.
pub fn wait_ms(requested: Option<u64>, ceiling: u64) -> u64 {
    requested.unwrap_or(ceiling).min(ceiling)
}

/// The tool's view of how a proposal question was answered: only exactly
/// one answer, to [`QUESTION_ID`], labelled exactly [`ADD_LABEL`], adds.
pub fn answer_adds(answers: &[crate::UserInputAnswer]) -> bool {
    matches!(
        answers,
        [only] if only.question_id == QUESTION_ID && only.labels.len() == 1 && only.labels[0] == ADD_LABEL
    )
}
