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

use crate::mcp_paste::{McpServerDraft, McpServerScope};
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

/// The agent's reason as the person sees it: one line, no control or
/// format characters (newlines, tabs, bidi overrides, zero-width marks
/// become a space or go), runs of spaces as one, trimmed, at most
/// [`REASON_MAX_CHARS`]. Blank is `None`; longer is refused
/// ([`codes::REASON_TOO_LONG`]).
pub fn clean_reason(raw: Option<&str>) -> Result<Option<String>, McpProposalProblem> {
    // Stub for the test author's commit: no cleaning, no limit.
    Ok(raw.map(str::to_string))
}

/// What makes two proposals "the same server" for the repeat rule: what
/// each would run or reach (its config entry), not its name, its spelling
/// or where it is saved. Order-free across a paste of several. Never
/// shown or logged (it is derived from secrets).
pub fn proposal_key(drafts: &[McpServerDraft]) -> String {
    // Stub for the test author's commit: every proposal is the same.
    let _ = drafts;
    String::new()
}
