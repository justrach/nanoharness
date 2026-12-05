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
//!
//! STUB (test author): the wire types and constants are written in full;
//! every function returns a wrong value until the implementer writes it.

use serde::{Deserialize, Serialize};

use crate::HarnessId;
use crate::mcp_paste::McpServerDraft;

/// The environment variable that narrows `harness mcp`'s catalog, and its
/// one value: only `propose_mcp_server` (A6).
pub const PROFILE_ENV: &str = "HARNESS_MCP_PROFILE";
pub const PROPOSE_PROFILE: &str = "propose";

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

/// What Harness knows about `agent`.
pub fn support(agent: HarnessId) -> AgentSupport {
    // STUB: every agent reads as one Harness can't hand anything.
    AgentSupport {
        id: agent,
        name: String::new(),
        mechanism: Mechanism::None,
        http: HttpSupport::No,
        proposes: false,
        login: None,
    }
}

/// What `agent` gets of `server`.
pub fn decide(server: &ServerFacts<'_>, agent: HarnessId, ctx: &AgentContext<'_>) -> Decision {
    let _ = (server, agent, ctx);
    // STUB
    Decision::Withhold {
        reason: Reason::NoMechanism,
    }
}

/// The clause after "Not given to <agent>: " (the vector's `clauses`,
/// filled in), without its full stop.
pub fn clause(agent: HarnessId, server: &str, reason: Reason) -> String {
    let _ = (agent, server, reason);
    // STUB
    String::new()
}

/// What the tool tells `agent` after the person added `servers` (each
/// with what that agent gets of it): the words that replace "from your
/// next step". None for graff, which picks up a new server itself, and
/// for the test agent.
pub fn reach_words(agent: HarnessId, servers: &[(&str, Decision)]) -> Option<String> {
    let _ = (agent, servers);
    // STUB
    None
}

/// A digest of the servers handed to a run, for the runtime's
/// configuration: the same for the same set in any order, different when
/// any name or value differs, empty for none, and never holding a value.
pub fn fingerprint(servers: &[McpServerDraft]) -> String {
    let _ = servers;
    // STUB
    String::new()
}
