//! Agent-side wire types: harness identity, run requests, streaming events, tool calls.

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HarnessId {
    ClaudeCode,
    Codex,
    Cursor,
    /// Cognition's Devin agent, driven over ACP (`devin acp`).
    Devin,
    /// xAI's Grok Build agent, driven over ACP (`grok agent stdio`).
    Grok,
    /// Nous Research's Hermes Agent, driven over ACP (`hermes acp`).
    Hermes,
    /// codegraff's graff agent, driven over ACP (`graff acp`).
    Graff,
    /// The Pi coding agent (pi.dev), driven over its native JSONL RPC protocol.
    Pi,
    /// SST's opencode agent, driven natively over its own HTTP/SSE server
    /// protocol (`opencode serve` — the same wire the opencode desktop app
    /// speaks).
    Opencode,
    /// google's antigravity agent over acp (`agy_acp_server`, installed from
    /// its pinned release archive).
    Antigravity,
    /// Exo (exoharness/exo), driven over ACP through Harness's own bridge
    /// (`harness exo-acp`) onto Exo's agent-cli socket.
    Exo,
    /// Opt-in CLI agents that implement ACP directly.
    Gemini,
    GithubCopilotCli,
    /// One executable explicitly configured by this host.
    LocalAcp,
    /// Test harness; never shown in production pickers.
    Mock,
}

impl HarnessId {
    /// Host-installed ACP servers that require an explicit, current opt-in and
    /// do not participate in the engine's background CLI update machinery.
    pub fn is_registry_agent(self) -> bool {
        matches!(self, Self::Gemini | Self::GithubCopilotCli | Self::LocalAcp)
    }
}

/// Durable user preference for one agent's independently-installed CLI.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HarnessUpdatePolicy {
    /// Check and surface an update, but never mutate the installation without
    /// an explicit action.
    #[default]
    Notify,
    /// Apply a discovered update after the harness execution gate becomes idle.
    AutoWhenIdle,
    /// Do not probe or update this harness.
    Off,
}

/// Best-effort classification of the installation that owns an agent CLI.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HarnessInstallSource {
    Npm,
    Homebrew,
    Cargo,
    Vendor,
    ManagedByHarness,
    #[default]
    Unknown,
}

/// The externally visible harness-update state machine.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HarnessUpdatePhase {
    Dormant,
    Checking,
    Current,
    Available,
    WaitingForIdle,
    Preparing,
    Downloading,
    Installing,
    Verifying,
    Updated,
    ManualActionRequired,
    Failed,
}

/// Real provider progress only. An absent value means the UI must render an
/// indeterminate activity indicator rather than inventing a percentage.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HarnessUpdateProgress {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub completed_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub total_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HarnessUpdateFailure {
    pub message: String,
    #[serde(default)]
    pub retryable: bool,
    #[serde(default)]
    pub kind: HarnessUpdateFailureKind,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HarnessUpdateFailureKind {
    #[default]
    Check,
    Install,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum HarnessCompatibilityStatus {
    Supported,
    Unsupported,
    Broken,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HarnessCompatibility {
    pub status: HarnessCompatibilityStatus,
    pub version: String,
    pub message: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub recommended_version: Option<String>,
}

/// One row in the device-local harness-update stream.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct HarnessUpdateStatus {
    pub harness: HarnessId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub installed_version: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latest_version: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub channel: Option<String>,
    #[serde(default)]
    pub source: HarnessInstallSource,
    #[serde(default)]
    pub policy: HarnessUpdatePolicy,
    pub phase: HarnessUpdatePhase,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub progress: Option<HarnessUpdateProgress>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub checked_at: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub error: Option<HarnessUpdateFailure>,
    #[serde(default)]
    pub can_apply: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub manual_command: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wait_reason: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub compatibility: Option<HarnessCompatibility>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub held_back: Option<HarnessCompatibility>,
}

impl HarnessUpdateStatus {
    pub fn show_update_notice(&self) -> bool {
        matches!(
            self.phase,
            HarnessUpdatePhase::Available
                | HarnessUpdatePhase::WaitingForIdle
                | HarnessUpdatePhase::Preparing
                | HarnessUpdatePhase::Downloading
                | HarnessUpdatePhase::Installing
                | HarnessUpdatePhase::Verifying
                | HarnessUpdatePhase::Updated
                | HarnessUpdatePhase::Failed
        ) || (self.phase == HarnessUpdatePhase::ManualActionRequired && self.can_apply)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum ReasoningLevel {
    None,
    Minimal,
    Low,
    Medium,
    High,
    XHigh,
    Max,
    Ultra,
    /// xhigh + harness-specific setting.
    Ultracode,
    /// Prompt-prefix driven (Claude).
    Ultrathink,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum SandboxLevel {
    ReadOnly,
    WorkspaceWrite,
    DangerFullAccess,
}

/// How much an agent may do without asking: the user-facing default that
/// the engine stamps onto every run's [`SandboxLevel`] and `auto_approve`.
///
/// `FullAccess` is today's unattended behaviour (and what an engine with no
/// saved choice keeps doing); the other two make agents ask before acting
/// outside what they allow.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Autonomy {
    /// Read and search only; every write or command is refused or asked.
    ReadOnly,
    /// Edit files in the project; ask before anything outside it.
    Workspace,
    /// No questions asked (the existing default).
    #[default]
    FullAccess,
}

impl Autonomy {
    /// The sandbox a run executes under at this level.
    pub fn sandbox(self) -> SandboxLevel {
        match self {
            Autonomy::ReadOnly => SandboxLevel::ReadOnly,
            Autonomy::Workspace => SandboxLevel::WorkspaceWrite,
            Autonomy::FullAccess => SandboxLevel::DangerFullAccess,
        }
    }

    /// Stamp this level onto a run. Full access keeps the request's own
    /// `auto_approve` (adapters treat a full-access run exactly as before);
    /// the restricted levels always ask, so `auto_approve` is cleared.
    pub fn apply(self, request: &mut RunRequest) {
        request.sandbox = self.sandbox();
        if self != Autonomy::FullAccess {
            request.auto_approve = false;
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum SteeringMode {
    /// Steer delivered at the next step boundary within the live turn.
    StepBoundary,
    /// Steer delivered only between turns.
    TurnBoundary,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Model {
    pub id: String,
    pub label: String,
    /// Short tagline rendered under the name in the model picker (11px muted),
    /// mirroring the Electron app's `ModelInfo.description`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default)]
    pub reasoning_levels: Vec<ReasoningLevel>,
    #[serde(default)]
    pub options: Vec<ModelOption>,
    /// Who makes the model, as a lab slug (`anthropic`, `openai`, `xai`, …),
    /// for a harness that routes one list across many labs (graff, opencode).
    /// Draws the row's logo; `None` falls back to matching the model name.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub maker: Option<String>,
    /// How a run on this model is paid for, where the harness reports it:
    /// `plan` (the user's own subscription login), `local`, `credits`
    /// (CodeGraff hosted) or `api` (the user's own metered key).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub billing: Option<String>,
    /// Context window in tokens, where the harness reports it (graff's
    /// `context`). Render it with [`context_label`].
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub context: Option<u64>,
}

/// A context window in tokens, short: `272k`, `1M`, `1.05M`.
///
/// Decimal units, rounded to whole thousands below a million and to at most
/// two decimals (trailing zeros dropped) from there up. A power-of-two window
/// is a binary size and reads the way model cards quote it: 2^17 is `128k`
/// and 2^20 (1,048,576) is `1M`, not `131k` / `1.05M`.
pub fn context_label(tokens: u64) -> String {
    if tokens >= 1 << 10 && tokens.is_power_of_two() {
        return if tokens >= 1 << 20 {
            format!("{}M", tokens >> 20)
        } else {
            format!("{}k", tokens >> 10)
        };
    }
    if tokens < 1_000 {
        return tokens.to_string();
    }
    let tokens = u128::from(tokens);
    let thousands = (tokens + 500) / 1_000;
    if thousands < 1_000 {
        return format!("{thousands}k");
    }
    let hundredths = (tokens + 5_000) / 10_000;
    let (whole, frac) = (hundredths / 100, hundredths % 100);
    match frac {
        0 => format!("{whole}M"),
        f if f % 10 == 0 => format!("{whole}.{}M", f / 10),
        f => format!("{whole}.{f:02}M"),
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelOption {
    pub id: String,
    pub label: String,
    pub choices: Vec<ModelOptionChoice>,
    pub default_choice: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ModelOptionChoice {
    pub id: String,
    pub label: String,
}

/// Who owns the work, independent of peer/tool activity during that work.
/// Older senders are human by default for wire compatibility.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum TurnOrigin {
    #[default]
    Human,
    Peer,
    /// Unsolicited output from a parked runtime, with no dispatched prompt.
    Background,
}

/// A quoted passage attached to a user's prompt, with its original transcript source.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PromptQuote {
    pub entry: String,
    pub part: String,
    pub nth: usize,
    pub text: String,
    /// UTF-8 byte range occupied by this blockquote in the stored prompt.
    pub start: usize,
    pub end: usize,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RunRequest {
    pub prompt: String,
    /// Display provenance for blockquotes; adapters only receive `prompt`.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub prompt_quotes: Vec<PromptQuote>,
    #[serde(default)]
    pub turn_origin: TurnOrigin,
    /// The harness picked at send time. Rides the command plane so
    /// claim-on-first-command (chat row still in flight on the registry
    /// channel) dispatches — and records — the picked harness instead of the
    /// engine default. Additive + serde-defaulted for wire compat.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub harness: Option<HarnessId>,
    pub model: Option<String>,
    pub reasoning: Option<ReasoningLevel>,
    /// Harness-specific option selections (option id -> choice id), JSON round-tripped.
    #[serde(default)]
    pub model_options: serde_json::Map<String, serde_json::Value>,
    pub cwd: String,
    pub sandbox: SandboxLevel,
    #[serde(default)]
    pub auto_approve: bool,
    /// Harness-native session id to resume, if any.
    pub resume: Option<String>,
    /// Absolute paths of image attachments already staged on the run device
    /// (composer uploads: UploadChunk/UploadCommit → durable path). The same
    /// paths also ride the prompt text as `Attached images (local files …)`
    /// refs (harness's `withAttachments` transport — that's what persists in the
    /// doc); this field additionally lets a harness inline the bytes as image
    /// content blocks. Additive + serde-defaulted for wire compat.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub attachments: Vec<String>,
    /// Host-side isolated-worktree creation (see [`WorktreeSpec`]): when set,
    /// the HOST materializes the worktree at command-drain time and runs there
    /// instead of `cwd`. Additive + serde-defaulted for wire compat — an old
    /// host ignores it and runs in `cwd` (the repo's main checkout).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub worktree: Option<WorktreeSpec>,
}

/// Isolated-worktree directive riding [`RunRequest`]. The worktree is created
/// by the HOST while draining the queued Run — not by the sender over a
/// blocking CreateWorktree RPC — so the send path stays durable: a lost relay
/// frame can't wedge the composer on "Sending…" while the session runs anyway
/// (2026-08-18 user report).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WorktreeSpec {
    /// The repo whose worktree to create (the space's folder on the host).
    pub repo_path: String,
    /// Base ref the fresh `harness/<name>` branch is created off. Empty asks
    /// the host to resolve the repository's default branch (refs not loaded).
    pub base: String,
    /// Owning project used to resolve host-local setup Actions. Optional for
    /// wire compatibility with clients that only request worktree creation.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub space_id: Option<String>,
    /// Agent-owned worktree name, set by the host for agents that manage
    /// their own trees (Graff: the adapter launches `graff acp -w <name>`
    /// from `repo_path`, and Graff creates or reuses the tree). The host
    /// then mints nothing itself. Additive + serde-defaulted for wire compat.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub agent_name: Option<String>,
}

/// The session-scoped singleton id for the live plan/todo chip. ACP plan
/// updates carry no wire id; adapters emit every update under this one id so
/// the fold refreshes the same chip in place. Consumers that de-duplicate
/// tool ids across segment boundaries (the engine's stale-echo filter) must
/// EXEMPT this id — it legitimately reappears in every segment for the whole
/// life of a run.
pub const LIVE_PLAN_TOOL_ID: &str = "acp-plan";

/// The [`ToolCall::Unknown`] name of a context-compaction chip (ACP
/// `compaction_update`). Its result output is the agent's summary.
pub const COMPACTION_TOOL_NAME: &str = "Compact context";

/// What a saved view page is (graff ADR 0107 / 0103).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ToolViewKind {
    /// A page the model rendered (`~/.graff/views/<id>.html`).
    Html,
    /// An MCP App host page (`~/.graff/mcp-apps/<id>.html`).
    McpApp,
}

/// A page a tool saved on the host device (graff's `_meta["graff/view"]`).
/// Only the kind and id travel: the host resolves them against its own fixed
/// directories and never opens a path taken from agent output.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ToolView {
    pub kind: ToolViewKind,
    /// 32 lowercase hex characters: the page's file name without `.html`.
    pub id: String,
}

impl ToolView {
    /// `None` unless `id` has graff's snapshot-name shape, so an id can never
    /// carry a path separator or anything else into a file lookup.
    pub fn new(kind: ToolViewKind, id: &str) -> Option<Self> {
        (id.len() == 32 && id.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))).then(|| {
            Self {
                kind,
                id: id.to_owned(),
            }
        })
    }

    /// Whether a deserialized view still has a valid id.
    pub fn is_valid(&self) -> bool {
        Self::new(self.kind, &self.id).is_some()
    }
}

/// Maximum serialized byte length kept per optional payload (`toolInput` / `toolResult`)
/// on a persisted [`McpAppRef`].
pub const MCP_APP_MAX_PAYLOAD_BYTES: usize = 256 * 1024;

pub fn is_valid_mcp_identifier(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 128
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

pub fn is_valid_mcp_tool_name(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 128
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-' | b':'))
}

pub fn is_valid_mcp_ui_uri(uri: &str) -> bool {
    let Some(rest) = uri.strip_prefix("ui://") else {
        return false;
    };
    !rest.is_empty()
        && !rest.starts_with('/')
        && uri.len() >= 6
        && uri.len() <= 512
        && uri.bytes().all(|b| b.is_ascii_graphic())
        && !uri.contains("..")
        && !uri.contains('#')
}

/// Deepest container nesting accepted in untrusted MCP App JSON (tool
/// arguments from an app, payloads, synced `mcpApp` parts). The desktop's
/// JSON writer has a fixed nesting stack; this keeps well inside it.
pub const MCP_APP_MAX_JSON_DEPTH: usize = 64;
/// Most JSON values (containers and scalars) accepted in the same places.
pub const MCP_APP_MAX_JSON_NODES: usize = 65_536;

/// True when `value` nests at most `max_depth` containers deep (`[]` is 1,
/// `[[]]` is 2, a scalar 0) and holds at most `max_nodes` values in all.
/// Iterative, so a hostile value can't exhaust the stack while it is checked.
pub fn json_within_limits(value: &serde_json::Value, max_depth: usize, max_nodes: usize) -> bool {
    use serde_json::Value;
    let mut stack: Vec<(&Value, usize)> = vec![(value, 0)];
    let mut seen = 0usize;
    while let Some((v, depth)) = stack.pop() {
        seen += 1;
        let children = match v {
            Value::Array(items) => items.len(),
            Value::Object(map) => map.len(),
            _ => continue,
        };
        if depth + 1 > max_depth || seen + stack.len() + children > max_nodes {
            return false;
        }
        match v {
            Value::Array(items) => stack.extend(items.iter().map(|c| (c, depth + 1))),
            Value::Object(map) => stack.extend(map.values().map(|c| (c, depth + 1))),
            _ => {}
        }
    }
    true
}

/// [`json_within_limits`] with the MCP App bounds.
pub fn is_bounded_mcp_app_json(value: &serde_json::Value) -> bool {
    json_within_limits(value, MCP_APP_MAX_JSON_DEPTH, MCP_APP_MAX_JSON_NODES)
}

fn is_bounded_mcp_payload(value: &serde_json::Value) -> bool {
    is_bounded_mcp_app_json(value)
        && serde_json::to_vec(value)
            .map(|bytes| bytes.len() <= MCP_APP_MAX_PAYLOAD_BYTES)
            .unwrap_or(false)
}

fn bounded_mcp_payload(value: Option<serde_json::Value>) -> Option<serde_json::Value> {
    value.filter(is_bounded_mcp_payload)
}

/// Bounded reference to an interactive SEP-1865 MCP App attached to a tool call.
/// Credentials stay in local engine config; only validated identifiers and initial
/// display metadata/payloads travel in chat documents.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpAppRef {
    pub server_name: String,
    pub resource_uri: String,
    pub tool_name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_input: Option<serde_json::Value>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_result: Option<serde_json::Value>,
}

impl McpAppRef {
    pub fn new(
        server_name: &str,
        resource_uri: &str,
        tool_name: &str,
        title: Option<&str>,
        tool_input: Option<serde_json::Value>,
        tool_result: Option<serde_json::Value>,
    ) -> Option<Self> {
        if !is_valid_mcp_identifier(server_name)
            || !is_valid_mcp_ui_uri(resource_uri)
            || !is_valid_mcp_tool_name(tool_name)
        {
            return None;
        }
        let clean_title = title
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(|s| s.chars().take(200).collect());
        Some(Self {
            server_name: server_name.to_owned(),
            resource_uri: resource_uri.to_owned(),
            tool_name: tool_name.to_owned(),
            title: clean_title,
            tool_input: bounded_mcp_payload(tool_input),
            tool_result: bounded_mcp_payload(tool_result),
        })
    }

    pub fn is_valid(&self) -> bool {
        is_valid_mcp_identifier(&self.server_name)
            && is_valid_mcp_ui_uri(&self.resource_uri)
            && is_valid_mcp_tool_name(&self.tool_name)
            && self.tool_input.as_ref().is_none_or(is_bounded_mcp_payload)
            && self.tool_result.as_ref().is_none_or(is_bounded_mcp_payload)
    }

    /// The form that may enter a synced doc: identifiers only. Tool inputs
    /// and results stay in the local run journal (on `AgentEvent::McpApp`),
    /// like every other tool's full input; the engine reads them from there,
    /// keyed by the chip's chat id and tool call id, when the app opens.
    pub fn identifiers_only(&self) -> Self {
        Self {
            tool_input: None,
            tool_result: None,
            ..self.clone()
        }
    }

    /// Parse an `mcpApp` from another device's doc. A value past the depth or
    /// node bounds is rejected whole, before it is deserialized or passed on.
    pub fn from_untrusted_json(value: &serde_json::Value) -> Option<Self> {
        if !is_bounded_mcp_app_json(value) {
            return None;
        }
        serde_json::from_value::<Self>(value.clone())
            .ok()
            .filter(Self::is_valid)
    }
}

/// Sanitized CSP origin lists extracted from an MCP App resource's `_meta.ui.csp`.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpAppCsp {
    #[serde(default)]
    pub resource_domains: Vec<String>,
    #[serde(default)]
    pub connect_domains: Vec<String>,
    #[serde(default)]
    pub frame_domains: Vec<String>,
}

/// Resolved SEP-1865 MCP App HTML resource returned by `McpAppFetchResource`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpAppResource {
    pub server_name: String,
    pub resource_uri: String,
    pub mime_type: String,
    pub html: String,
    /// `_meta.ui.prefersBorder` as the resource said it: `None` (null on the
    /// wire) when it said nothing or not a boolean, "the host decides".
    #[serde(default)]
    pub prefers_border: Option<bool>,
    pub csp: McpAppCsp,
    /// A declared list was longer than 32 origins and was dropped whole.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub csp_too_many: bool,
    /// `_meta.ui.permissions`: the spec's names whose value is an object
    /// (`camera`, `microphone`, `geolocation`, `clipboardWrite`), in order.
    #[serde(default)]
    pub permissions: Vec<String>,
    #[serde(default)]
    pub allowed_app_tools: Vec<String>,
    /// The allowed tools whose `tools/list` entry the server marks read-only
    /// (`annotations.readOnlyHint: true`): the desktop runs these without
    /// asking. Only the engine's reading of the server decides this.
    #[serde(default)]
    pub read_only_app_tools: Vec<String>,
    /// Opaque engine-side session pinned to the server's resolved URL and
    /// auth decision at fetch time; every `McpAppCallTool` for this app
    /// presents it.
    #[serde(default)]
    pub app_session_id: String,
    /// An opaque key for the server's resolved URL (32 hex), under which the
    /// desktop remembers "Always" for the app's declared origins. It never
    /// contains the URL. Absent from older engines: nothing is remembered.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub server_key: Option<String>,
    /// The call's own `tools/list` entry, trimmed (`hostContext.toolInfo.tool`);
    /// only for an app opened from a tool call the server lists.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_info: Option<serde_json::Value>,
    /// The originating tool call's input, read from this device's run
    /// journal when the fetch named `chatId` + `toolCallId`; never synced.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_input: Option<serde_json::Value>,
    /// The originating tool call's result, from the same journal entry.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tool_result: Option<serde_json::Value>,
}

/// Summary of an interactive MCP App resource offered by a server (`McpAppList`).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct McpAppSummary {
    pub server_name: String,
    pub resource_uri: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default)]
    pub tool_names: Vec<String>,
}

/// A decoded tool invocation, reduced to the fields each kind renders.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum ToolCall {
    Exec {
        command: String,
    },
    ReadFile {
        path: String,
    },
    WriteFile {
        path: String,
        /// Full content; STRIPPED by the render-parts policy before entering the doc.
        #[serde(skip_serializing_if = "Option::is_none")]
        content: Option<String>,
    },
    EditFile {
        path: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        old_string: Option<String>,
        #[serde(skip_serializing_if = "Option::is_none")]
        new_string: Option<String>,
    },
    ApplyPatch {
        #[serde(skip_serializing_if = "Option::is_none")]
        path: Option<String>,
    },
    Search {
        pattern: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        path: Option<String>,
    },
    Glob {
        pattern: String,
    },
    WebFetch {
        url: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        prompt: Option<String>,
    },
    WebSearch {
        query: String,
    },
    Todo {
        #[serde(default)]
        items: Vec<TodoItem>,
    },
    Mcp {
        server: String,
        tool: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        input: Option<serde_json::Value>,
    },
    #[serde(rename_all = "camelCase")]
    AgentCommunication {
        child_key: String,
        outgoing: bool,
    },
    Unknown {
        name: String,
        #[serde(skip_serializing_if = "Option::is_none")]
        input: Option<serde_json::Value>,
    },
}

/// Split an `mcp__<server>__<tool>` tool name into `(server, tool)`.
pub fn split_mcp_tool_name(name: &str) -> Option<(&str, &str)> {
    let rest = name.strip_prefix("mcp__")?;
    let (server, tool) = rest.split_once("__")?;
    (!server.is_empty() && !tool.is_empty()).then_some((server, tool))
}

impl ToolCall {
    /// The MCP server this call ran on, from the call's own identity:
    /// `Mcp { server }`, or an `Unknown` tool named `mcp__<server>__<tool>`.
    /// The one source of truth for which server an MCP App belongs to.
    pub fn mcp_server(&self) -> Option<&str> {
        match self {
            ToolCall::Mcp { server, .. } => Some(server.as_str()),
            ToolCall::Unknown { name, .. } => split_mcp_tool_name(name).map(|(server, _)| server),
            _ => None,
        }
    }

    /// A subagent SPAWN call — the `Agent[: <description>]` naming convention
    /// every driver decodes its spawn tool into (claude/codex `Task`, cursor
    /// `task`, grok `spawn_subagent`, opencode `task`). This is the single
    /// genus gate for subagent binding: tagged subagent traffic may only ever
    /// stamp a ref/status onto a spawn call, so a driver keying bug can never
    /// turn an ordinary Run/Read chip into a spawn chip (2026-08-20: claude's
    /// background-shell `task_notification` did exactly that — the chip
    /// linked to a never-created doc and opened an empty panel).
    pub fn is_subagent_spawn(&self) -> bool {
        let name = match self {
            ToolCall::Unknown { name, .. } => name,
            ToolCall::Mcp { tool, .. } => tool,
            _ => return false,
        };
        name == "Agent" || name.starts_with("Agent: ")
    }

    /// A spawn that runs a whole WORKFLOW (claude's `Workflow` tool): its
    /// children are agents reported through progress, so the chip shows a
    /// progress summary. Marked by `subagent_type: "workflow"` on the input.
    pub fn is_workflow_spawn(&self) -> bool {
        let input = match self {
            ToolCall::Unknown { input, .. } | ToolCall::Mcp { input, .. } => input.as_ref(),
            _ => None,
        };
        self.is_subagent_spawn()
            && input
                .and_then(|i| i.get("subagent_type"))
                .and_then(serde_json::Value::as_str)
                == Some("workflow")
    }

    /// The model a subagent SPAWN was given, when the spawn named one.
    ///
    /// Read off the spawn's own input rather than the session's picked model:
    /// a spawn may override it per child (claude's `Agent` takes `model`, grok
    /// `spawn_subagent` a `model_id`), and two chips spawned in one turn can
    /// legitimately name different models. `None` means the spawn didn't say —
    /// the child inherits the parent's model, which the chip already implies,
    /// so nothing is rendered rather than guessing a name.
    ///
    /// Only ever answers for [`is_subagent_spawn`](Self::is_subagent_spawn)
    /// calls: an ordinary tool with a stray `model` argument is not a spawn.
    pub fn subagent_model(&self) -> Option<&str> {
        if !self.is_subagent_spawn() {
            return None;
        }
        let input = match self {
            ToolCall::Unknown { input, .. } | ToolCall::Mcp { input, .. } => input.as_ref()?,
            _ => return None,
        };
        SUBAGENT_MODEL_KEYS
            .iter()
            .find_map(|key| input.get(key).and_then(serde_json::Value::as_str))
            .map(str::trim)
            .filter(|model| !model.is_empty())
    }
}

/// Spawn-input keys that carry a child model, in precedence order. Drivers
/// disagree on the spelling, so the lookup is by key set, not by harness —
/// a new adapter naming it any of these needs no code change here.
pub const SUBAGENT_MODEL_KEYS: [&str; 4] = ["model", "modelId", "model_id", "subagent_model"];

/// The spawn-input keys [`sanitize_tool_call`](crate::) must preserve so the
/// chip can name the child's model. Deliberately tiny: everything else on a
/// spawn's input (the whole prompt, most of all) stays host-local.
pub const SUBAGENT_INPUT_KEEP: [&str; 5] = [
    "model",
    "modelId",
    "model_id",
    "subagent_model",
    "subagent_type",
];

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TodoItem {
    pub text: String,
    pub done: bool,
}

/// A slash command advertised by the agent (ACP `availableCommands`): typed as
/// `/name` at the start of the composer, sent to the agent as prompt text.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SlashCommand {
    pub name: String,
    #[serde(default)]
    pub description: String,
    /// Placeholder hint for the command's argument, when it takes one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub input_hint: Option<String>,
}

/// A file modification carried inline on a tool result (ACP
/// `ToolCallContent::Diff`). `old_text: None` means a new file.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ToolDiff {
    pub path: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub old_text: Option<String>,
    pub new_text: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UserInputQuestion {
    pub id: String,
    pub header: String,
    pub question: String,
    pub options: Vec<String>,
    #[serde(default)]
    pub multi_select: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prefill: Option<String>,
    #[serde(default)]
    pub multiline: bool,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub requires_human_ui: bool,
    /// An agent's MCP server proposal (`crate::mcp_propose`): the card the
    /// desktop draws. Absent on every other question, and on the wire then,
    /// so older readers see today's shape and show `question`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mcp_proposal: Option<crate::mcp_propose::McpProposalCard>,
}

/// True when a question is a tool/permission approval prompt that only a
/// human clicking in a native UI may answer (never another agent via MCP).
pub fn is_human_approval_question(q: &UserInputQuestion) -> bool {
    q.requires_human_ui
        || q.id.starts_with("permission:")
        || q.header.eq_ignore_ascii_case("Approve tool")
        || q.header.eq_ignore_ascii_case("Approve command")
        || q.header.eq_ignore_ascii_case("Approve file change")
        || q.header.eq_ignore_ascii_case("Permission")
        || q.header.eq_ignore_ascii_case("Approve")
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UserInputAnswer {
    pub question_id: String,
    pub labels: Vec<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DoneStatus {
    Completed,
    Interrupted,
    Errored,
    Cancelled,
    Disconnected,
}

/// Fixed login routes offered by a provider-typed reauthentication failure.
/// Wire-provided commands are never executed.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
pub enum ReauthProvider {
    #[serde(rename = "chatgpt-new")]
    ChatgptNew,
    #[serde(rename = "codex")]
    Codex,
}

impl ReauthProvider {
    pub fn as_str(self) -> &'static str {
        match self {
            Self::ChatgptNew => "chatgpt-new",
            Self::Codex => "codex",
        }
    }

    /// Recognize only the complete, allowlisted ACP recovery contract.
    pub fn from_acp(data: &serde_json::Value) -> Option<Self> {
        if data.get("kind")?.as_str()? != "reauth_required" {
            return None;
        }
        let (provider, command, args) = match data.get("provider")?.as_str()? {
            "chatgpt-new" => (
                Self::ChatgptNew,
                "graff",
                serde_json::json!(["login", "chatgpt-new"]),
            ),
            "codex" => (Self::Codex, "codex", serde_json::json!(["login"])),
            _ => return None,
        };
        let login = data.get("login")?;
        (login.get("command")?.as_str()? == command && login.get("args")? == &args)
            .then_some(provider)
    }
}

/// graff's typed "the provider rejected an API key" failure: JSON-RPC error
/// data `{"kind":"api_key_rejected","provider":"<id>"}`, beside
/// [`ReauthProvider`]'s `reauth_required`. The sign-in (if any) is fine; the
/// key graff used, or fell back to after a plan ran out, is not. Carries no
/// command: the fix ("Update key") is routed by the chat, never the wire.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct KeyRejected {
    /// graff's provider id (`anthropic`, `openai`, ...), as sent.
    pub provider: String,
}

impl KeyRejected {
    /// Recognize graff's `api_key_rejected` error data.
    pub fn from_acp(data: &serde_json::Value) -> Option<Self> {
        if data.get("kind")?.as_str()? != "api_key_rejected" {
            return None;
        }
        let provider = data.get("provider")?.as_str()?.trim();
        // A provider id, not prose: short, with no spaces or control characters.
        (!provider.is_empty()
            && provider.len() <= 64
            && provider
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || matches!(c, '-' | '_' | '.')))
        .then(|| Self {
            provider: provider.to_owned(),
        })
    }
}

/// The normalized streaming event every harness emits.
///
/// Mirrors harness's `AgentEvent` tagged enum.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(tag = "type", rename_all = "camelCase")]
pub enum AgentEvent {
    #[serde(rename_all = "camelCase")]
    SessionStarted {
        harness: HarnessId,
        model: String,
        #[serde(default)]
        tools: Vec<String>,
        cwd: String,
        /// Harness-native session id (used for resume).
        session_id: String,
        assistant_message_id: String,
    },
    TextDelta {
        text: String,
    },
    /// A generated raster asset. The engine materializes this path before publication.
    #[serde(rename_all = "camelCase")]
    GeneratedImage {
        id: String,
        path: String,
        name: String,
        mime_type: String,
    },
    /// Atomic, bounded native visual source. The engine never evaluates it inline.
    GeneratedVisual {
        id: String,
        title: String,
        script: String,
    },
    /// Metadata for a CodeGraff hosted artifact (`artifact.codegraff.com`).
    #[serde(rename_all = "camelCase")]
    GeneratedArtifact {
        id: String,
        artifact_id: String,
        title: String,
        format: String,
        visibility: String,
        url: String,
    },
    ReasoningDelta {
        text: String,
    },
    /// Backend-internal steering boundary marker.
    #[serde(rename_all = "camelCase")]
    AssistantMessageCompleted {
        assistant_message_id: String,
    },
    ToolCall {
        id: String,
        call: ToolCall,
    },
    #[serde(rename_all = "camelCase")]
    ToolResult {
        id: String,
        is_error: bool,
        /// Tool output text, capped by the emitting harness (ACP tool-call
        /// content; claude/codex adapters never populate it). The doc-side
        /// fold applies its own byte cap before anything persists.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        output: Option<String>,
        /// Inline file diff for edit-shaped tools (ACP `Diff` content).
        #[serde(default, skip_serializing_if = "Option::is_none")]
        diff: Option<ToolDiff>,
    },
    /// Live output of a tool still running (an ACP `tool_call_update` with
    /// content and no terminal status). `output` REPLACES the previous one —
    /// graff sends its subagent's whole rolling log each time. Live-only:
    /// never journaled or folded into docs; the tool's `ToolResult` ends it.
    #[serde(rename_all = "camelCase")]
    ToolProgress {
        id: String,
        output: String,
        /// The child's lifecycle when the tool runs a subagent
        /// (`running`/`completed`/`failed`/`cancelled`).
        #[serde(default, skip_serializing_if = "Option::is_none")]
        state: Option<String>,
    },
    /// The finished tool `id` saved a view page (graff's `_meta["graff/view"]`
    /// on its completed `tool_call_update`). Folds onto the tool's chip.
    ToolView {
        id: String,
        view: ToolView,
    },
    /// The finished tool `id` declared a live SEP-1865 MCP App (`_meta.ui.resourceUri`
    /// or `_meta["graff/mcpApp"]`). Folds onto the tool's chip.
    McpApp {
        id: String,
        app: McpAppRef,
    },
    /// Completed delegated-task diagnostics. Counts are bytes, not parent
    /// context tokens; this event never adds a charge to account totals.
    DelegationInfo {
        id: String,
        info: crate::DelegationInfo,
    },
    /// Latest context occupancy, independent of cumulative billing usage.
    /// Missing fields preserve the previous measurement; zero tokens is valid.
    #[serde(rename_all = "camelCase")]
    ContextUsage {
        tokens: Option<u64>,
        window: Option<u64>,
    },
    /// The agent's cumulative [`ContextSavings`], replacing the previous one.
    #[serde(rename_all = "camelCase")]
    ContextSavings {
        savings: ContextSavings,
    },
    /// A Jev selection confirmed by the agent's live thought-level config
    /// update. Values are ACP ids (including MiMo's `none`/Off).
    #[serde(rename_all = "camelCase")]
    EffortChanged {
        previous: Option<String>,
        current: String,
        /// ACP offers only Off/On for this model (MiMo v2.6).
        binary: bool,
    },
    /// Kept as a harness passthrough (rate-limit probes); never persisted to docs.
    #[serde(rename_all = "camelCase")]
    Usage {
        input_tokens: u64,
        output_tokens: u64,
    },
    /// Live provider plan-usage windows from `_codegraff/usage.planWindows`;
    /// transient status only, never persisted to docs.
    #[serde(rename_all = "camelCase")]
    PlanUsage {
        #[serde(default, skip_serializing_if = "Option::is_none")]
        provider: Option<String>,
        windows: Vec<crate::AgentUsageWindow>,
    },
    /// The agent advertised (or changed) its slash-command set — ACP
    /// `available_commands_update`. The engine caches the latest list per
    /// harness for the composer's `/` popup; never persisted to docs.
    #[serde(rename_all = "camelCase")]
    AvailableCommands {
        commands: Vec<SlashCommand>,
    },
    /// The agent changed its active effort through ACP configuration (for
    /// example, a slash command). Updates the chat picker, not the transcript.
    ReasoningChanged {
        reasoning: Option<ReasoningLevel>,
    },
    /// Live ACP session reports. Missing fields are unchanged. The mode is
    /// display metadata and cannot set automation or permission policy.
    SessionPickerChanged {
        model: Option<String>,
        mode: Option<String>,
    },
    /// The agent switched the session's active working directory mid-run (for
    /// example, Graff `workspace use` emitting `session_info_update` with
    /// `_meta["graff/cwd"]`). Re-roots `show_image` and workspace state, not
    /// the transcript.
    #[serde(rename_all = "camelCase")]
    SessionCwdChanged {
        cwd: String,
    },
    Error {
        message: String,
    },
    /// A provider-typed, user-triggered sign-in recovery. Never carries argv or tokens.
    ReauthRequired {
        provider: ReauthProvider,
    },
    /// A failure the agent typed ([`crate::run_errors::RunErrorClass`]),
    /// shown by its class with `message` (the agent's own text) as detail.
    /// The `Done` after it carries no error of its own.
    RunFailed {
        class: crate::run_errors::RunErrorClass,
        message: String,
    },
    #[serde(rename_all = "camelCase")]
    InputRequested {
        request_id: String,
        questions: Vec<UserInputQuestion>,
    },
    #[serde(rename_all = "camelCase")]
    InputResolved {
        request_id: String,
    },
    /// A confirmed new assignment. When tagged as Subagent, this reopens the
    /// same child transcript even if the provider does not echo the user text.
    #[serde(rename_all = "camelCase")]
    Steered {
        assistant_message_id: Option<String>,
        next_assistant_message_id: Option<String>,
    },
    #[serde(rename_all = "camelCase")]
    Done {
        status: DoneStatus,
        result: Option<String>,
        error: Option<String>,
        session_id: Option<String>,
    },
    /// A USER-role message injected into a running session — today only seen
    /// wrapped in [`AgentEvent::Subagent`]: the PARENT agent steering its
    /// subagent mid-run (claude: a tagged user frame's text blocks). The
    /// engine writes it to the subagent doc as its own user entry, closing
    /// the streaming assistant segment above it — the subagent transcript
    /// then reads like any steered chat. Never emitted untagged (the parent
    /// chat's user messages come from doc commands, not the wire).
    #[serde(rename_all = "camelCase")]
    UserMessage {
        text: String,
    },
    /// A one-line status for a spawn chip ("1/3 agents · 26.6k tokens"),
    /// only ever wrapped in [`AgentEvent::Subagent`]. Low-frequency by
    /// contract — a driver emits it when the child's shape changes (a
    /// workflow agent starting or settling), never per stream delta. The
    /// engine stamps it onto the chip's `subagent_tail`; it is not part of
    /// the subagent's own transcript.
    #[serde(rename_all = "camelCase")]
    SubagentProgress {
        summary: String,
    },
    /// Work the agent left running past its turn: a background shell command,
    /// monitor, agent or workflow. `running: true` when it starts, `false`
    /// when it settles. Not part of the transcript; the engine keeps a parked
    /// session alive while any is open, since stopping the agent process kills
    /// that work (#517).
    #[serde(rename_all = "camelCase")]
    BackgroundTask {
        id: String,
        running: bool,
    },
    /// An event belonging to a SUBAGENT's nested transcript, attributed to
    /// the spawning tool call (`parent_tool_use_id` = the parent-feed
    /// `ToolCall::id` that launched it). Never folded into the parent chat
    /// doc — the engine routes these to the subagent's own doc; the parent
    /// keeps only the spawn chip. Additive: old consumers that don't match
    /// this variant drop the nested traffic, which is the pre-subagent-viz
    /// behavior.
    #[serde(rename_all = "camelCase")]
    Subagent {
        parent_tool_use_id: String,
        event: Box<AgentEvent>,
    },
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn agent_update_notice_visibility_matches_shared_vectors() {
        let vectors: serde_json::Value =
            serde_json::from_str(include_str!("../../../protocol/desktop/agent-updates.json"))
                .unwrap();
        for case in vectors["noticeVisibility"].as_array().unwrap() {
            let status: HarnessUpdateStatus = serde_json::from_value(serde_json::json!({
                "harness": "antigravity",
                "phase": case["phase"],
                "canApply": case["canApply"],
            }))
            .unwrap();
            assert_eq!(
                status.show_update_notice(),
                case["expect"].as_bool().unwrap(),
                "{case}"
            );
        }
    }

    #[test]
    fn context_label_is_short_and_rounded() {
        for (tokens, label) in [
            (1_000_000, "1M"),
            (1_050_000, "1.05M"),
            (1_500_000, "1.5M"),
            (2_000_000, "2M"),
            (1_048_576, "1M"),
            (2_097_152, "2M"),
            (131_072, "128k"),
            (272_000, "272k"),
            (200_000, "200k"),
            (204_800, "205k"),
            (128_000, "128k"),
            (999_499, "999k"),
            (999_500, "1M"),
            (1_004_999, "1M"),
            (1_005_000, "1.01M"),
            (512, "512"),
            (0, "0"),
            (u64::MAX, "18446744073709.55M"),
        ] {
            assert_eq!(context_label(tokens), label, "{tokens}");
        }
    }

    #[test]
    fn model_context_is_optional_on_the_wire() {
        let model: Model =
            serde_json::from_value(serde_json::json!({"id": "m", "label": "m"})).unwrap();
        assert_eq!(model.context, None);
        assert_eq!(serde_json::to_value(&model).unwrap().get("context"), None);
        let model: Model = serde_json::from_value(
            serde_json::json!({"id": "m", "label": "m", "context": 1_000_000}),
        )
        .unwrap();
        assert_eq!(model.context, Some(1_000_000));
    }

    #[test]
    fn turn_origins_are_explicit_and_legacy_runs_default_to_human() {
        for (origin, wire) in [
            (TurnOrigin::Human, "human"),
            (TurnOrigin::Peer, "peer"),
            (TurnOrigin::Background, "background"),
        ] {
            assert_eq!(serde_json::to_value(origin).unwrap(), wire);
            assert_eq!(
                serde_json::from_value::<TurnOrigin>(serde_json::json!(wire)).unwrap(),
                origin
            );
        }
        let legacy = serde_json::json!({
            "prompt": "[Message from Harness chat looks like attribution but is user text]",
            "model": null, "reasoning": null, "cwd": "/tmp", "sandbox": "workspace-write",
            "resume": null
        });
        let mut request: RunRequest = serde_json::from_value(legacy).unwrap();
        assert_eq!(request.turn_origin, TurnOrigin::Human);
        request.turn_origin = TurnOrigin::Peer;
        let restored: RunRequest =
            serde_json::from_value(serde_json::to_value(&request).unwrap()).unwrap();
        assert_eq!(restored, request);
    }

    #[test]
    fn reasoning_none_serializes_as_an_explicit_level() {
        assert_eq!(
            serde_json::to_string(&ReasoningLevel::None).unwrap(),
            "\"none\""
        );
        assert_eq!(
            serde_json::from_str::<ReasoningLevel>("\"none\"").unwrap(),
            ReasoningLevel::None
        );
        assert_eq!(
            serde_json::to_string(&Option::<ReasoningLevel>::None).unwrap(),
            "null"
        );
    }

    #[test]
    fn agent_event_round_trips() {
        let ev = AgentEvent::ToolCall {
            id: "t1".into(),
            call: ToolCall::Exec {
                command: "cargo test".into(),
            },
        };
        let json = serde_json::to_string(&ev).unwrap();
        assert_eq!(serde_json::from_str::<AgentEvent>(&json).unwrap(), ev);
    }

    #[test]
    fn workflow_spawns_are_marked_by_subagent_type() {
        let call = |name: &str, kind: &str| ToolCall::Unknown {
            name: name.into(),
            input: Some(serde_json::json!({ "subagent_type": kind })),
        };
        assert!(call("Agent: Repo scan", "workflow").is_workflow_spawn());
        assert!(!call("Agent: scan", "general-purpose").is_workflow_spawn());
        // Genus first: a non-spawn never answers, whatever it carries.
        assert!(!call("Workflow", "workflow").is_workflow_spawn());
    }

    /// Drivers spell the key differently; the chip must not care which one
    /// spawned the child. Non-spawns never answer, whatever they carry.
    #[test]
    fn subagent_model_reads_every_spelling_and_only_off_a_spawn() {
        let spawn = |input: serde_json::Value| ToolCall::Unknown {
            name: "Agent: scan".into(),
            input: Some(input),
        };
        for key in SUBAGENT_MODEL_KEYS {
            let call = spawn(serde_json::json!({ key: "haiku" }));
            assert_eq!(call.subagent_model(), Some("haiku"), "key {key}");
        }
        // An MCP-shaped spawn (cursor routes its `task` through MCP) too.
        assert_eq!(
            ToolCall::Mcp {
                server: "s".into(),
                tool: "Agent: scan".into(),
                input: Some(serde_json::json!({ "model": "sonnet" })),
            }
            .subagent_model(),
            Some("sonnet")
        );
        // Not a spawn: the name gate wins over the key.
        assert_eq!(
            ToolCall::Unknown {
                name: "Bash".into(),
                input: Some(serde_json::json!({ "model": "haiku" })),
            }
            .subagent_model(),
            None
        );
        // A spawn that named nothing usable inherits — nothing to render.
        assert_eq!(
            spawn(serde_json::json!({ "model": " " })).subagent_model(),
            None
        );
        assert_eq!(
            spawn(serde_json::json!({ "prompt": "x" })).subagent_model(),
            None
        );
        assert_eq!(
            ToolCall::Unknown {
                name: "Agent".into(),
                input: None
            }
            .subagent_model(),
            None
        );
        // Non-string values are not names.
        assert_eq!(
            spawn(serde_json::json!({ "model": 5 })).subagent_model(),
            None
        );
    }

    #[test]
    fn run_request_attachments_default_and_round_trip() {
        // Old-wire JSON without the field parses (additive compat)…
        let old = r#"{"prompt":"p","model":null,"reasoning":null,"cwd":".","sandbox":"workspace-write","resume":null}"#;
        let req: RunRequest = serde_json::from_str(old).unwrap();
        assert!(req.attachments.is_empty());
        // …and an empty list serializes away (old readers never see it).
        let json = serde_json::to_value(&req).unwrap();
        assert!(json.get("attachments").is_none());
        // Populated lists round-trip.
        let req = RunRequest {
            turn_origin: TurnOrigin::Human,
            attachments: vec!["/tmp/a.png".into()],
            ..req
        };
        let round: RunRequest =
            serde_json::from_value(serde_json::to_value(&req).unwrap()).unwrap();
        assert_eq!(round.attachments, vec!["/tmp/a.png".to_string()]);
    }

    #[test]
    fn run_request_worktree_default_and_round_trip() {
        // Old-wire JSON without the field parses (additive compat)…
        let old = r#"{"prompt":"p","model":null,"reasoning":null,"cwd":".","sandbox":"workspace-write","resume":null}"#;
        let req: RunRequest = serde_json::from_str(old).unwrap();
        assert!(req.worktree.is_none());
        // …and `None` serializes away (old readers never see it).
        let json = serde_json::to_value(&req).unwrap();
        assert!(json.get("worktree").is_none());
        // A populated spec round-trips camelCased.
        let req = RunRequest {
            turn_origin: TurnOrigin::Human,
            worktree: Some(WorktreeSpec {
                repo_path: "/repos/comet".into(),
                base: "main".into(),
                space_id: Some("space-1".into()),
                agent_name: None,
            }),
            ..req
        };
        let json = serde_json::to_value(&req).unwrap();
        assert_eq!(json["worktree"]["repoPath"], "/repos/comet");
        assert_eq!(json["worktree"]["spaceId"], "space-1");
        let round: RunRequest = serde_json::from_value(json).unwrap();
        assert_eq!(round.worktree, req.worktree);
    }

    #[test]
    fn harness_id_uses_kebab_case() {
        assert_eq!(
            serde_json::to_string(&HarnessId::ClaudeCode).unwrap(),
            "\"claude-code\""
        );
    }
}

/// Host-owned context snapshot, replicated with the chat document.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContextUsage {
    pub tokens: Option<u64>,
    pub window: Option<u64>,
    /// What the agent reported keeping out of its context (graff only).
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub savings: Option<ContextSavings>,
}

/// graff's `_meta["codegraff/savings"]` on its context meter: cumulative,
/// measured counts for the agent process, never an estimate of what another
/// agent would have spent.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ContextSavings {
    /// Tool-result bytes kept in files instead of the conversation.
    #[serde(default)]
    pub handle_bytes: u64,
    /// Estimated context tokens freed by compaction.
    #[serde(default)]
    pub compacted_tokens: u64,
    /// Input tokens the provider served from its prompt cache.
    #[serde(default)]
    pub cache_read_tokens: u64,
}

impl ContextSavings {
    /// Tool-result bytes as tokens, at the usual ~4 bytes per token.
    pub fn handle_tokens(self) -> u64 {
        self.handle_bytes / 4
    }

    /// Tokens that never had to sit in the model's context.
    pub fn kept_out_tokens(self) -> u64 {
        self.handle_tokens().saturating_add(self.compacted_tokens)
    }
}

impl ContextUsage {
    pub fn fraction(self) -> Option<f64> {
        Some(self.tokens? as f64 / self.window.filter(|n| *n > 0)? as f64)
    }
}

/// Reserved live-only progress keys for ACP Preview session status.
pub const ACP_PREVIEW_STATUS_PREFIX: &str = "harness:acp-preview:";

/// One running tool's latest [`AgentEvent::ToolProgress`], as the host
/// serves it to viewers (`WatchToolProgress`). Live-only, never synced.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ToolProgressItem {
    pub tool_id: String,
    pub output: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub state: Option<String>,
}

#[cfg(test)]
mod key_rejected_tests {
    use super::*;
    use serde_json::json;

    #[test]
    fn reads_only_graffs_api_key_rejected_data() {
        assert_eq!(
            KeyRejected::from_acp(&json!({"kind":"api_key_rejected","provider":"anthropic"})),
            Some(KeyRejected {
                provider: "anthropic".into()
            })
        );
        for data in [
            json!({"kind":"reauth_required","provider":"anthropic"}),
            json!({"kind":"api_key_rejected"}),
            json!({"kind":"api_key_rejected","provider":""}),
            json!({"kind":"api_key_rejected","provider":"run this; rm -rf"}),
            json!({"kind":"api_key_rejected","provider":7}),
            json!("api_key_rejected"),
        ] {
            assert_eq!(KeyRejected::from_acp(&data), None, "{data}");
        }
    }
}

#[cfg(test)]
mod generated_image_tests {
    use super::*;

    #[test]
    fn generated_visual_event_round_trip() {
        let event = AgentEvent::GeneratedVisual {
            id: "show-visual:one".into(),
            title: "Overview".into(),
            script: "return function() return ui.text(\"Hello\") end".into(),
        };
        let value = serde_json::to_value(&event).unwrap();
        assert_eq!(value["type"], "generatedVisual");
        assert_eq!(value["title"], "Overview");
        assert_eq!(serde_json::from_value::<AgentEvent>(value).unwrap(), event);
    }

    #[test]
    fn generated_artifact_event_round_trip() {
        let id = "art-0123456789abcdef01234567";
        let event = AgentEvent::GeneratedArtifact {
            id: format!("show-artifact:{id}"),
            artifact_id: id.into(),
            title: "Architecture".into(),
            format: "html".into(),
            visibility: "private".into(),
            url: format!("https://codegraff.com/a/{id}"),
        };
        let value = serde_json::to_value(&event).unwrap();
        assert_eq!(value["type"], "generatedArtifact");
        assert_eq!(value["artifactId"], id);
        assert_eq!(value["format"], "html");
        assert_eq!(value["visibility"], "private");
        assert_eq!(serde_json::from_value::<AgentEvent>(value).unwrap(), event);
    }

    #[test]
    fn generated_image_event_round_trip() {
        let event = AgentEvent::GeneratedImage {
            id: "item:image".into(),
            path: "/uploads/generated.png".into(),
            name: "generated.png".into(),
            mime_type: "image/png".into(),
        };
        let value = serde_json::to_value(&event).unwrap();
        assert_eq!(value["type"], "generatedImage");
        assert_eq!(value["mimeType"], "image/png");
        assert_eq!(serde_json::from_value::<AgentEvent>(value).unwrap(), event);
    }

    #[test]
    fn mcp_app_ref_validates_identifiers_uris_and_payload_bounds() {
        let app = McpAppRef::new(
            "standardharness",
            "ui://standardharness/review-studio.html",
            "list_screens",
            Some("  Review Studio  "),
            Some(serde_json::json!({ "status": "waiting" })),
            Some(serde_json::json!({ "count": 19 })),
        )
        .expect("valid app ref");
        assert!(app.is_valid());
        assert_eq!(app.title.as_deref(), Some("Review Studio"));

        let oversized = serde_json::json!({ "blob": "x".repeat(MCP_APP_MAX_PAYLOAD_BYTES + 32) });
        let capped = McpAppRef::new(
            "standardharness",
            "ui://standardharness/review-studio.html",
            "get_screen",
            None,
            Some(oversized.clone()),
            Some(oversized),
        )
        .expect("oversized optional payloads drop cleanly");
        assert_eq!(capped.tool_input, None);
        assert_eq!(capped.tool_result, None);
        assert!(capped.is_valid());

        for (srv, uri, tool) in [
            ("../bad", "ui://ok/app.html", "t"),
            ("ok", "https://not-ui/app.html", "t"),
            ("ok", "ui://host/../secret.html", "t"),
            ("ok", "ui://host/app.html#frag", "t"),
            ("ok", "ui://", "t"),
            ("ok", "ui://ok/app.html", "bad tool name"),
        ] {
            assert!(
                McpAppRef::new(srv, uri, tool, None, None, None).is_none(),
                "expected rejection for {srv} / {uri} / {tool}"
            );
        }
    }

    fn nested_arrays(depth: usize) -> serde_json::Value {
        let mut v = serde_json::json!(1);
        for _ in 0..depth {
            v = serde_json::json!([v]);
        }
        v
    }

    fn nested_objects(depth: usize) -> serde_json::Value {
        let mut v = serde_json::json!("leaf");
        for _ in 0..depth {
            v = serde_json::json!({ "k": v });
        }
        v
    }

    /// M1: untrusted MCP App JSON is bounded at 64 levels and 65,536 values.
    #[test]
    fn mcp_app_json_is_bounded_in_depth_and_node_count() {
        assert!(is_bounded_mcp_app_json(&serde_json::json!(null)));
        for nest in [nested_arrays, nested_objects] {
            assert!(is_bounded_mcp_app_json(&nest(MCP_APP_MAX_JSON_DEPTH)));
            assert!(!is_bounded_mcp_app_json(&nest(MCP_APP_MAX_JSON_DEPTH + 1)));
            // Deeper than serde_json's own parse limit (128); building and
            // dropping much deeper values overflows a test thread by itself.
            assert!(!is_bounded_mcp_app_json(&nest(500)));
        }
        // The array itself is a value: n - 1 elements fill the budget.
        let flat = |n: usize| serde_json::Value::Array(vec![serde_json::json!(0); n]);
        assert!(is_bounded_mcp_app_json(&flat(MCP_APP_MAX_JSON_NODES - 1)));
        assert!(!is_bounded_mcp_app_json(&flat(MCP_APP_MAX_JSON_NODES)));
        assert!(json_within_limits(&serde_json::json!([[1]]), 2, 3));
        assert!(!json_within_limits(&serde_json::json!([[1]]), 1, 3));
        assert!(!json_within_limits(&serde_json::json!([[1]]), 2, 2));

        // A payload past the bounds is dropped, not kept.
        let app = McpAppRef::new(
            "standardharness",
            "ui://standardharness/review-studio.html",
            "list_screens",
            None,
            Some(nested_arrays(MCP_APP_MAX_JSON_DEPTH + 1)),
            Some(nested_objects(MCP_APP_MAX_JSON_DEPTH)),
        )
        .unwrap();
        assert_eq!(app.tool_input, None);
        assert!(app.tool_result.is_some());
        let mut deep = app.clone();
        deep.tool_result = Some(nested_objects(MCP_APP_MAX_JSON_DEPTH + 1));
        assert!(!deep.is_valid());

        // From another device's doc: rejected whole, including through an
        // unknown field.
        let synced = |extra: serde_json::Value| {
            let mut v = serde_json::json!({
                "serverName": "standardharness",
                "resourceUri": "ui://standardharness/review-studio.html",
                "toolName": "list_screens"
            });
            v["extra"] = extra;
            McpAppRef::from_untrusted_json(&v)
        };
        assert!(synced(nested_arrays(8)).is_some());
        assert_eq!(synced(nested_arrays(MCP_APP_MAX_JSON_DEPTH)), None);
        assert_eq!(synced(nested_arrays(500)), None);
    }
}

#[cfg(test)]
mod autonomy_tests {
    use super::*;

    #[test]
    fn autonomy_wire_names_and_default() {
        assert_eq!(
            serde_json::to_value(Autonomy::ReadOnly).unwrap(),
            "read-only"
        );
        assert_eq!(
            serde_json::to_value(Autonomy::Workspace).unwrap(),
            "workspace"
        );
        assert_eq!(
            serde_json::to_value(Autonomy::FullAccess).unwrap(),
            "full-access"
        );
        assert_eq!(Autonomy::default(), Autonomy::FullAccess);
    }

    #[test]
    fn restricted_levels_clear_auto_approve() {
        let mut request: RunRequest = serde_json::from_value(serde_json::json!({
            "prompt": "p", "cwd": "", "sandbox": "workspace-write", "autoApprove": true
        }))
        .unwrap();
        Autonomy::FullAccess.apply(&mut request);
        assert_eq!(request.sandbox, SandboxLevel::DangerFullAccess);
        assert!(request.auto_approve);
        Autonomy::Workspace.apply(&mut request);
        assert_eq!(request.sandbox, SandboxLevel::WorkspaceWrite);
        assert!(!request.auto_approve);
        Autonomy::ReadOnly.apply(&mut request);
        assert_eq!(request.sandbox, SandboxLevel::ReadOnly);
        assert!(!request.auto_approve);
    }
}
