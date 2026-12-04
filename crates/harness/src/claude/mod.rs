//! Claude Code harness: spawns the installed `claude` CLI and speaks its
//! stream-json protocol directly — no adapter process in between. Resurrected
//! from the pre-ACP driver (see docs/research/harness.md) and modernized
//! against CLI 2.1.228.
//!
//! - stdout JSONL frames are normalized into [`AgentEvent`]s (init dedupe,
//!   subagent tagging, typed tool decoding, error-code mapping).
//! - PERMISSIONS ride the stdio control channel: `--permission-prompt-tool
//!   stdio` (undocumented — absent from `claude --help`, but it is the same
//!   transport the Claude Agent SDK's `query()` drives, and was re-validated
//!   live against 2.1.228: `can_use_tool` control requests arrive and
//!   allow/deny responses are honored). The alternative channel — an MCP
//!   permission tool — needs a server process and was rejected. Tool calls
//!   auto-allow (harness sessions run unattended, parity with the ACP
//!   harness's preferred-allow behavior); `AskUserQuestion` round-trips
//!   through [`RunControls::request_input`].
//! - DONE is the CLI's own `result` frame, eagerly: background work (a
//!   spawned subagent) never holds the turn. The CLI natively runs a second
//!   wake turn when a background task finishes — a fresh `init` (same
//!   session id, deduped) plus another `result` — and both are forwarded;
//!   the engine's parked-session resume path turns them into the
//!   done→Working→done wake.
//! - SUBAGENT frames arrive on the same stdout tagged with a top-level
//!   `parent_tool_use_id`; they are wrapped in [`AgentEvent::Subagent`] and
//!   NEVER folded into the parent feed (a background subagent interleaves
//!   with the parent's own stream — folding them in split contiguous text
//!   around phantom tool calls).
//! - Steering: queued [`SteerMessage`]s are written to stdin as user lines at
//!   any time; the CLI folds them into the running turn at its own step
//!   boundary.
//! - Interrupt: cancelling [`RunControls::interrupt`] sends the protocol-level
//!   interrupt control request, then escalates to SIGTERM and SIGKILL.

pub mod catalog;
mod discovery;
mod live_sessions;
mod normalize;
mod turn_interrupts;
mod wire;
mod workflow_tail;

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use crate::stdio::Frames;
use async_trait::async_trait;
use futures::StreamExt;
use futures::stream::BoxStream;
use serde_json::Value;
use tokio::io::AsyncWriteExt;
use tokio::sync::mpsc;

use harness_proto::{
    AgentEvent, DoneStatus, HarnessId, Model, ReasoningLevel, RunRequest, SlashCommand,
    SteeringMode, UserInputAnswer, UserInputQuestion,
};

use crate::process::{
    ChildStdin, Command, Stdio,
    owned::{self, Child},
};
use crate::{Harness, HarnessError, RunControls};
use catalog::{apply_ultrathink, to_effort};
use normalize::Normalizer;
use wire::{ControlRequestFrame, Frame, allow_response, control_response_line};

/// Locate the device's installed Claude Code CLI: our own PATH, then the
/// login-shell PATH snapshot (the user's shell init shapes PATH in ways a
/// GUI/service launch never sees — see [`crate::shell_env`]), then known
/// install locations as a last resort. The `CLAUDE_CODE_EXECUTABLE` override
/// is applied by [`resolve_claude_executable_with_override`] and
/// [`ClaudeHarness::resolve_executable`], so availability, version/update
/// checks, and launches agree on one resolution order. Resolved per call —
/// cheap after the snapshot is cached.
fn resolve_claude_executable() -> Option<PathBuf> {
    let mut extra = Vec::new();
    if let Some(home) = crate::executable::home_dir() {
        extra.push(home.join(".claude").join("local").join("claude"));
        extra.push(home.join(".local").join("bin").join("claude"));
    }
    extra.push(PathBuf::from("/opt/homebrew/bin/claude"));
    extra.push(PathBuf::from("/usr/local/bin/claude"));
    crate::executable::find_on_paths("claude", extra)
}

/// Resolve `claude` honoring `CLAUDE_CODE_EXECUTABLE` before PATH and known
/// Claude install locations so `install::resolve_executable` matches
/// [`ClaudeHarness::resolve_executable`].
pub(crate) fn resolve_claude_executable_with_override() -> Option<PathBuf> {
    if let Some(p) = std::env::var_os("CLAUDE_CODE_EXECUTABLE")
        && !p.is_empty()
    {
        return crate::executable::validate_native_override(&PathBuf::from(p)).ok();
    }
    resolve_claude_executable()
}

fn option_is_on(options: &serde_json::Map<String, Value>, key: &str) -> bool {
    match options.get(key) {
        Some(Value::Bool(b)) => *b,
        Some(Value::String(s)) => s == "on" || s == "true",
        _ => false,
    }
}

/// The Claude Code harness. Construct with [`ClaudeHarness::new`]; tests point
/// it at a fake CLI with [`ClaudeHarness::with_executable`].
pub struct ClaudeHarness {
    executable: Option<PathBuf>,
    /// Grace between the interrupt control request and SIGTERM.
    interrupt_grace: Duration,
    /// Grace between SIGTERM and SIGKILL.
    kill_grace: Duration,
    initialize: discovery::InitializeCache,
    models_cache: crate::catalog::Catalog,
    workspace_commands: crate::skills::CommandDiscovery,
    /// Live runs that can end just their current turn, by chat.
    turn_interrupts: turn_interrupts::TurnInterrupts,
}

impl Default for ClaudeHarness {
    fn default() -> Self {
        Self {
            executable: None,
            interrupt_grace: Duration::from_secs(2),
            kill_grace: Duration::from_secs(3),
            initialize: discovery::InitializeCache::default(),
            models_cache: crate::catalog::Catalog::default(),
            workspace_commands: crate::skills::CommandDiscovery::default(),
            turn_interrupts: turn_interrupts::TurnInterrupts::default(),
        }
    }
}

impl ClaudeHarness {
    pub fn new() -> Self {
        Self::default()
    }

    /// Use a fixed CLI binary instead of PATH/known-location resolution.
    pub fn with_executable(mut self, path: impl Into<PathBuf>) -> Self {
        self.executable = Some(path.into());
        self
    }

    /// Tune the interrupt→SIGTERM→SIGKILL escalation timing.
    pub fn with_graces(mut self, interrupt_grace: Duration, kill_grace: Duration) -> Self {
        self.interrupt_grace = interrupt_grace;
        self.kill_grace = kill_grace;
        self
    }

    fn resolve_executable(&self) -> Result<PathBuf, HarnessError> {
        if let Some(p) = &self.executable {
            return crate::executable::validate_native_override(p);
        }
        resolve_claude_executable_with_override().ok_or_else(|| {
            HarnessError::NotInstalled(
                "claude (searched PATH, the login shell's PATH, ~/.claude/local, \
                 ~/.local/bin, /opt/homebrew/bin, /usr/local/bin, and \
                 fnm/nvm/volta/pnpm/bun install dirs; Windows also checks USERPROFILE \
                 and explicit NVM_SYMLINK/VOLTA_HOME/PNPM_HOME; set \
                 CLAUDE_CODE_EXECUTABLE to override)"
                    .into(),
            )
        })
    }

    fn build_command(&self, exe: &PathBuf, request: &RunRequest) -> Command {
        let mut cmd = Command::new(exe);
        crate::compose_child_path(&mut cmd, exe);
        cmd.args([
            "--print",
            "--input-format",
            "stream-json",
            "--output-format",
            "stream-json",
            // Required by the CLI alongside `-p --output-format stream-json`.
            "--verbose",
            "--include-partial-messages",
            // Newer Claude models emit no readable thinking text unless a
            // summary is asked for (raw reasoning stays provider-private).
            "--thinking-display",
            "summarized",
            // Route permission prompts to the stdio control channel so
            // `can_use_tool` (and AskUserQuestion in particular) reaches us.
            // Undocumented flag; validated live against 2.1.228.
            "--permission-prompt-tool",
            "stdio",
        ]);
        // The 1M context window is selected via a model-id suffix
        // (`sonnet[1m]`), exactly how the CLI itself does it; fast mode and
        // always-on thinking are settings overrides.
        if let Some(model) = &request.model {
            let one_m = request
                .model_options
                .get("contextWindow")
                .and_then(Value::as_str)
                == Some("1m");
            cmd.arg("--model");
            cmd.arg(if one_m {
                format!("{model}[1m]")
            } else {
                model.clone()
            });
        }
        if let Some(effort) = to_effort(request.reasoning, request.model.as_deref()) {
            cmd.args(["--effort", effort]);
        }
        if let Some(mode) = restricted_permission_mode(&request) {
            // A restricted autonomy the user chose: Claude plans without
            // touching anything (read only) or edits the workspace without
            // asking (workspace); everything else asks through
            // `handle_control_request`.
            cmd.args(["--permission-mode", mode]);
        } else if request.auto_approve {
            cmd.args([
                "--permission-mode",
                "bypassPermissions",
                "--dangerously-skip-permissions",
            ]);
        } else {
            cmd.args(["--permission-mode", "default"]);
        }
        if let Some(resume) = &request.resume {
            cmd.arg(format!("--resume={resume}"));
        }
        // The browser-extension tools only register when a session starts
        // with Chrome on; `/chrome` isn't a command in stream-json mode.
        if option_is_on(&request.model_options, "chrome") {
            cmd.arg("--chrome");
        }
        let mut settings = serde_json::Map::new();
        if option_is_on(&request.model_options, "fastMode") {
            settings.insert("fastMode".into(), Value::Bool(true));
        }
        if option_is_on(&request.model_options, "thinking") {
            settings.insert("alwaysThinkingEnabled".into(), Value::Bool(true));
        }
        if request.reasoning == Some(ReasoningLevel::Ultracode) {
            settings.insert("ultracode".into(), Value::Bool(true));
        }
        if !settings.is_empty() {
            cmd.arg("--settings");
            cmd.arg(Value::Object(settings).to_string());
        }
        if !request.cwd.is_empty() {
            cmd.current_dir(&request.cwd);
        }
        cmd.stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::piped())
            .kill_on_drop(true);
        cmd
    }

    /// Share the complete initialize response between model and command discovery.
    /// No user message is written; the short-lived child is retired after initialize.
    async fn initialize(&self) -> Result<Value, HarnessError> {
        self.initialize
            .get(
                || self.model_context().map(|c| c.unwrap().key()),
                || self.probe_initialize(None),
            )
            .await
    }

    async fn discover_commands(
        &self,
        cwd: Option<&std::path::Path>,
    ) -> Result<Vec<SlashCommand>, HarnessError> {
        let response = match cwd {
            Some(cwd) => self.probe_initialize(Some(cwd)).await?,
            None => self.initialize().await?,
        };
        Ok(parse_initialize_commands(&response))
    }

    async fn probe_initialize(&self, cwd: Option<&std::path::Path>) -> Result<Value, HarnessError> {
        let exe = self.resolve_executable()?;
        let mut cmd = Command::new(&exe);
        crate::apply_run_environment(&mut cmd, None);
        if let Some(cwd) = cwd {
            cmd.current_dir(cwd);
        }
        crate::compose_child_path(&mut cmd, &exe);
        cmd.args([
            "--print",
            "--input-format",
            "stream-json",
            "--output-format",
            "stream-json",
            // Mandatory with --print + stream-json output; without it the
            // CLI exits immediately with a usage error.
            "--verbose",
        ]);
        cmd.stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null())
            .kill_on_drop(true);
        let mut child = owned::spawn(&mut cmd).map_err(|e| {
            if e.kind() == std::io::ErrorKind::NotFound {
                HarnessError::NotInstalled(crate::executable::binary_hint(&exe))
            } else {
                HarnessError::Io(e)
            }
        })?;
        let (Some(mut stdin), Some(stdout)) = (child.stdin.take(), child.stdout.take()) else {
            child.shutdown(self.kill_grace).await;
            return Err(HarnessError::Protocol("claude child has no stdio".into()));
        };
        const PROBE_ID: &str = "harness-command-probe";
        let discovery = async {
            let request = serde_json::json!({
                "type": "control_request",
                "request_id": PROBE_ID,
                "request": { "subtype": "initialize" },
            });
            stdin
                .write_all(format!("{request}\n").as_bytes())
                .await
                .map_err(HarnessError::Io)?;
            stdin.flush().await.map_err(HarnessError::Io)?;
            let mut lines = Frames::new(stdout);
            while let Some(line) = lines.next_line().await.map_err(HarnessError::Io)? {
                let Ok(frame) = serde_json::from_str::<Value>(&line) else {
                    continue;
                };
                if frame.get("type").and_then(Value::as_str) != Some("control_response") {
                    continue;
                }
                let response = frame.get("response").cloned().unwrap_or(Value::Null);
                if response.get("request_id").and_then(Value::as_str) != Some(PROBE_ID) {
                    continue;
                }
                if response.get("subtype").and_then(Value::as_str) == Some("error") {
                    let msg = response
                        .get("error")
                        .and_then(Value::as_str)
                        .unwrap_or("initialize control request failed");
                    return Err(HarnessError::Protocol(msg.into()));
                }
                return Ok(response);
            }
            Err(HarnessError::Protocol(
                "claude exited before answering the initialize control request".into(),
            ))
        };
        let result = tokio::time::timeout(Duration::from_secs(10), discovery).await;
        child.shutdown(self.kill_grace).await;
        match result {
            Ok(inner) => inner,
            Err(_) => Err(HarnessError::Protocol("Claude initialize timed out".into())),
        }
    }
}

/// `commands` out of an `initialize` control_response payload
/// (`response.response.commands`: name / description / argumentHint).
fn parse_initialize_commands(response: &Value) -> Vec<SlashCommand> {
    response
        .get("response")
        .and_then(|r| r.get("commands"))
        .and_then(Value::as_array)
        .map(|a| a.as_slice())
        .unwrap_or_default()
        .iter()
        .filter_map(|c| {
            let name = c.get("name").and_then(Value::as_str)?.trim();
            if name.is_empty() {
                return None;
            }
            Some(SlashCommand {
                name: name.to_owned(),
                description: c
                    .get("description")
                    .and_then(Value::as_str)
                    .unwrap_or_default()
                    .to_owned(),
                input_hint: c
                    .get("argumentHint")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|h| !h.is_empty())
                    .map(str::to_owned),
            })
        })
        .collect()
}

#[async_trait]
impl Harness for ClaudeHarness {
    fn id(&self) -> HarnessId {
        HarnessId::ClaudeCode
    }
    fn display_name(&self) -> &str {
        "Claude Code"
    }
    fn supports_steering(&self) -> bool {
        true
    }
    fn steering_mode(&self) -> SteeringMode {
        SteeringMode::StepBoundary
    }
    /// Steers inline their images (stream-json user frames take image
    /// blocks), so an image send reaches the live process (#364).
    fn steers_attachments(&self) -> bool {
        true
    }
    fn reasoning_levels(&self) -> &[ReasoningLevel] {
        &[
            ReasoningLevel::Low,
            ReasoningLevel::Medium,
            ReasoningLevel::High,
            ReasoningLevel::XHigh,
            ReasoningLevel::Max,
        ]
    }
    fn installed(&self) -> bool {
        // The launch resolver, not bare discovery: a valid CLAUDE_CODE_EXECUTABLE
        // (or a test `executable`) must report installed, and an invalid one
        // must not — availability and launches share one resolution.
        self.resolve_executable().is_ok()
    }
    /// Done is the CLI's own terminal frame, for wake turns too.
    fn deterministic_turn_end(&self) -> bool {
        true
    }
    /// The CLI's `interrupt` control request ends the turn and leaves the
    /// process, and its background tasks, running (#364).
    fn interrupt_turn(&self, chat_id: &str) -> bool {
        self.turn_interrupts.request(chat_id)
    }

    /// Credential and executable identity scopes both initialize and catalog caches.
    fn model_context(&self) -> Result<Option<crate::ModelContext>, HarnessError> {
        crate::model_context::context(self.id(), &self.resolve_executable()?, &[]).map(Some)
    }
    fn fallback_models(&self) -> Vec<Model> {
        catalog::configured_models()
    }
    async fn model_catalog(&self, force: bool) -> Result<crate::ModelCatalog, HarnessError> {
        self.model_context()?.unwrap().log();
        self.models_cache
            .get_with_timeout(
                force,
                Duration::from_secs(35),
                || self.model_context().map(|c| c.unwrap().key()),
                || async {
                    let response = self.initialize().await?;
                    catalog::with_discovered_models(catalog::configured_models(), &response)
                },
            )
            .await
    }
    async fn models(&self) -> Result<Vec<Model>, HarnessError> {
        self.resolve_executable()?;
        match self.model_catalog(false).await {
            Ok(catalog) => Ok(catalog.models),
            Err(error) => {
                tracing::warn!(%error, source = "static", "Claude model discovery failed");
                Ok(self.fallback_models())
            }
        }
    }

    /// Slash commands from the CLI's `initialize` control-request handshake —
    /// the same channel the Claude Agent SDK's `query()` opens. The response
    /// carries every command with description + argument hint and involves no
    /// model turn (verified live, 2.1.228: the control_response is the first
    /// stdout line, well before any API traffic). Cached on success.
    async fn skills(
        &self,
        cwd: &std::path::Path,
    ) -> Result<Option<Vec<harness_proto::invocation::Skill>>, HarnessError> {
        let (skills, commands) = tokio::try_join!(
            crate::skills::discover(self.id(), cwd),
            self.workspace_commands
                .get(cwd, self.discover_commands(Some(cwd)))
        )?;
        // The native advertised catalog controls availability (including plugin
        // enablement and skillOverrides). Shared Agent Skills can use file delivery.
        Ok(Some(
            skills
                .into_iter()
                .filter_map(|mut skill| {
                    if crate::skills::is_shared_skill(&skill.path) {
                        // Shared files are not Claude command definitions. A
                        // same-named built-in must not replace their identity.
                        Some(skill)
                    } else if harness_proto::invocation::valid_skill_command_name(&skill.name)
                        && commands.iter().any(|command| command.name == skill.name)
                    {
                        skill.command = Some(harness_proto::invocation::SkillCommand {
                            name: skill.name.clone(),
                            harness: self.id(),
                        });
                        Some(skill)
                    } else {
                        None
                    }
                })
                .collect(),
        ))
    }

    async fn commands(&self) -> Result<Vec<SlashCommand>, HarnessError> {
        self.discover_commands(None).await
    }

    async fn commands_for(&self, cwd: &std::path::Path) -> Result<Vec<SlashCommand>, HarnessError> {
        self.workspace_commands
            .get(cwd, self.discover_commands(Some(cwd)))
            .await
    }

    async fn run(
        &self,
        request: RunRequest,
        controls: RunControls,
    ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
        self.run_with_mode(request, controls, false).await
    }

    async fn run_title(
        &self,
        mut request: RunRequest,
        controls: RunControls,
    ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
        request.resume = None;
        request.worktree = None;
        request.attachments.clear();
        request.model_options.clear();
        request.auto_approve = false;
        self.run_with_mode(request, controls, true).await
    }
}

impl ClaudeHarness {
    async fn run_with_mode(
        &self,
        request: RunRequest,
        controls: RunControls,
        title_only: bool,
    ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
        let exe = self.resolve_executable()?;
        // A replaced run's process may still be exiting: two processes on
        // one session drop the new prompt (live_sessions.rs).
        if let Some(resume) = request.resume.as_deref().filter(|_| !title_only)
            && !live_sessions::wait_until_closed(resume, live_sessions::WAIT).await
        {
            tracing::warn!(
                target: "harness_adapters::claude",
                session = %resume,
                "previous claude process still open; resuming anyway"
            );
        }
        let mut cmd = self.build_command(&exe, &request);
        crate::apply_run_environment(&mut cmd, controls.origin.as_ref().filter(|_| !title_only));
        // Computer use through Harness's `nanocua` server, unless Claude has
        // its own (looked for only when it could be offered).
        let origin = controls.origin.as_ref().filter(|_| !title_only);
        if cfg!(target_os = "macos") && origin.is_some_and(|o| o.computer_use) {
            let own = claude_has_own_nanocua(std::path::Path::new(&request.cwd));
            cmd.args(computer_use_args(
                origin,
                crate::acp::mcp_bridge_program().as_deref(),
                true,
                own,
            ));
        }
        if title_only {
            cmd.args([
                "--system-prompt",
                crate::TITLE_INSTRUCTIONS,
                "--tools",
                "",
                "--strict-mcp-config",
                "--mcp-config",
                "{\"mcpServers\":{}}",
                "--setting-sources",
                "",
            ]);
        }
        let mut child = owned::spawn(&mut cmd).map_err(|e| {
            if e.kind() == std::io::ErrorKind::NotFound {
                HarnessError::NotInstalled(crate::executable::binary_hint(&exe))
            } else {
                HarnessError::Io(e)
            }
        })?;

        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| HarnessError::Protocol("claude child has no stdin".into()))?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| HarnessError::Protocol("claude child has no stdout".into()))?;
        let stderr_tail = crate::StderrTail::default();
        let mut tasks = tokio::task::JoinSet::new();
        if let Some(stderr) = child.stderr.take() {
            tasks.spawn(crate::stdio::drain_stderr(stderr, stderr_tail.clone()));
        }

        let (stdin_tx, stdin_rx) = mpsc::unbounded_channel::<StdinMsg>();
        tasks.spawn(stdin_writer(stdin, stdin_rx));

        // The initial prompt as the first stdin user line (streaming-input
        // mode). Ultrathink rides every user message — steers included.
        // Staged image attachments are inlined as base64 image content blocks
        // ahead of the text (verified against the real CLI); their path refs
        // also ride the prompt text, so a skipped/unreadable file degrades to
        // the old-app behavior (the agent opens the path with its Read tool).
        let images = load_image_blocks(&request.attachments).await;
        let first = wire::user_message_line_with_images(
            &apply_ultrathink(request.reasoning, &request.prompt),
            &images,
        );
        let _ = stdin_tx.send(StdinMsg::Line(first));

        let (event_tx, event_rx) = mpsc::channel::<Result<AgentEvent, HarnessError>>(256);
        let turn_interrupt = controls
            .origin
            .as_ref()
            .filter(|_| !title_only)
            .map(|origin| self.turn_interrupts.register(&origin.chat_id));
        tokio::spawn(run_session(Session {
            title_only,
            child,
            stdout_lines: Frames::new(stdout),
            tasks,
            stdin_tx,
            event_tx,
            controls,
            reasoning: request.reasoning,
            ask_permission: restricted_permission_mode(&request).is_some(),
            interrupt_grace: self.interrupt_grace,
            kill_grace: self.kill_grace,
            stderr_tail,
            turn_interrupt,
        }));

        Ok(futures::stream::unfold(event_rx, |mut rx| async move {
            rx.recv().await.map(|ev| (ev, rx))
        })
        .boxed())
    }
}

enum StdinMsg {
    Line(String),
    /// Close stdin (end of steering input): the CLI finishes the current turn
    /// and exits, which ends the run stream at stdout EOF.
    Close,
}

/// Anthropic's API caps inline images at 5MB of raw bytes; larger files stay
/// path refs only.
pub(crate) const MAX_INLINE_IMAGE_BYTES: u64 = 5 * 1024 * 1024;

/// Media type for an inline image block — extension first, magic bytes as the
/// fallback (pasted screenshots may carry odd names). Only the API-supported
/// inline types map; anything else (svg/bmp/tiff/…) returns `None`.
pub(crate) fn image_media_type(path: &std::path::Path, bytes: &[u8]) -> Option<&'static str> {
    let by_ext = match path
        .extension()
        .and_then(|e| e.to_str())
        .map(|e| e.to_ascii_lowercase())
        .as_deref()
    {
        Some("png") => Some("image/png"),
        Some("jpg" | "jpeg") => Some("image/jpeg"),
        Some("gif") => Some("image/gif"),
        Some("webp") => Some("image/webp"),
        _ => None,
    };
    by_ext.or(match bytes {
        [0x89, b'P', b'N', b'G', ..] => Some("image/png"),
        [0xFF, 0xD8, 0xFF, ..] => Some("image/jpeg"),
        [b'G', b'I', b'F', b'8', ..] => Some("image/gif"),
        [
            b'R',
            b'I',
            b'F',
            b'F',
            _,
            _,
            _,
            _,
            b'W',
            b'E',
            b'B',
            b'P',
            ..,
        ] => Some("image/webp"),
        _ => None,
    })
}

/// Load `RunRequest::attachments` into inline image blocks, best-effort: an
/// unreadable, oversized, or unsupported file is skipped — its path ref still
/// rides the prompt text — never fatal to the run.
async fn load_image_blocks(paths: &[String]) -> Vec<wire::ImageBlock> {
    use base64::Engine as _;
    let mut blocks = Vec::new();
    for path in paths {
        let bytes = match tokio::fs::read(path).await {
            Ok(bytes) => bytes,
            Err(err) => {
                tracing::warn!(target: "harness_adapters::claude", %path, error = %err, "attachment unreadable; path ref only");
                continue;
            }
        };
        if bytes.len() as u64 > MAX_INLINE_IMAGE_BYTES {
            tracing::debug!(target: "harness_adapters::claude", %path, "attachment over inline cap; path ref only");
            continue;
        }
        let Some(media_type) = image_media_type(std::path::Path::new(path), &bytes) else {
            tracing::debug!(target: "harness_adapters::claude", %path, "attachment not an inline-supported image; path ref only");
            continue;
        };
        blocks.push(wire::ImageBlock {
            media_type: media_type.to_string(),
            data: base64::engine::general_purpose::STANDARD.encode(&bytes),
        });
    }
    blocks
}

/// Owns the child's stdin; a write failure (EPIPE after the child died) is
/// tolerated and logged.
async fn stdin_writer(mut stdin: ChildStdin, mut rx: mpsc::UnboundedReceiver<StdinMsg>) {
    while let Some(msg) = rx.recv().await {
        match msg {
            StdinMsg::Line(line) => {
                let write = async {
                    stdin.write_all(line.as_bytes()).await?;
                    stdin.write_all(b"\n").await?;
                    stdin.flush().await
                };
                if let Err(e) = write.await {
                    tracing::debug!(target: "harness_adapters::claude", "stdin write failed (tolerated): {e}");
                    return;
                }
            }
            StdinMsg::Close => {
                let _ = stdin.shutdown().await;
                return;
            }
        }
    }
}

struct Session {
    title_only: bool,
    child: Child,
    stdout_lines: Frames<crate::process::ChildStdout>,
    tasks: tokio::task::JoinSet<()>,
    stdin_tx: mpsc::UnboundedSender<StdinMsg>,
    event_tx: mpsc::Sender<Result<AgentEvent, HarnessError>>,
    controls: RunControls,
    reasoning: Option<ReasoningLevel>,
    /// The user's autonomy is restricted: tool permission requests ask
    /// yes/no instead of being allowed outright.
    ask_permission: bool,
    interrupt_grace: Duration,
    kill_grace: Duration,
    /// Rolling stderr tail for the crash message on an unexpected exit.
    stderr_tail: crate::StderrTail,
    /// Turn-only interrupts for this chat's run (see `turn_interrupts`).
    turn_interrupt: Option<(turn_interrupts::Registration, mpsc::UnboundedReceiver<()>)>,
}

/// The next turn-interrupt request, or never for a run that can't take one.
async fn next_turn_interrupt(rx: &mut Option<mpsc::UnboundedReceiver<()>>) -> Option<()> {
    match rx {
        Some(rx) => rx.recv().await,
        None => std::future::pending().await,
    }
}

/// The per-run event loop: one task multiplexing stdout frames, the steering
/// mailbox, the interrupt token, and consumer liveness.
async fn run_session(session: Session) {
    let Session {
        title_only,
        mut child,
        mut stdout_lines,
        mut tasks,
        stdin_tx,
        event_tx,
        controls,
        reasoning,
        ask_permission,
        interrupt_grace,
        kill_grace,
        stderr_tail,
        turn_interrupt,
    } = session;
    // The registration lives as long as this loop: the run takes turn
    // interrupts until it ends.
    let (_turn_registration, mut turn_interrupt_rx) = match turn_interrupt {
        Some((registration, rx)) => (Some(registration), Some(rx)),
        None => (None, None),
    };
    let RunControls {
        request_input,
        mut steering,
        interrupt,
        ..
    } = controls;
    let request_input = Arc::new(request_input);

    let mut norm = Normalizer::new();
    // Held while this child lives, once its session id is known.
    let mut registration: Option<live_sessions::Registration> = None;
    let mut steering_open = true;
    let mut interrupted = false;
    let mut interrupt_sent = false;
    let mut any_done = false;
    let mut done_after_interrupt = false;
    let mut escalation = owned::Escalation::idle();
    // A turn is running: the first prompt went in; each Done ends it and
    // each steer starts the next. Only a running turn can be interrupted.
    let mut turn_active = true;
    // A turn-only interrupt was sent and the turn's Done hasn't come back.
    let mut turn_interrupting = false;
    let mut turn_interrupts_sent: u64 = 0;
    // Workflow agents' own transcripts (see `workflow_tail`).
    let (transcripts, transcript_reader) = workflow_tail::spawn(event_tx.clone());

    'main: loop {
        tokio::select! {
            signal = escalation.ready() => escalation.apply(&child, signal, kill_grace),
            _ = tasks.join_next(), if !tasks.is_empty() => {},
            line = stdout_lines.next_line() => match line {
                Ok(Some(line)) => {
                    let line = line.trim();
                    if line.is_empty() {
                        continue;
                    }
                    let frame = match wire::parse_frame(line) {
                        Ok(frame) => frame,
                        Err(e) => {
                            tracing::debug!(target: "harness_adapters::claude", "unparseable frame (skipped): {e}");
                            continue;
                        }
                    };
                    if let Frame::ControlRequest(req) = frame {
                        if title_only {
                            let line = control_response_line(&req.request_id, serde_json::json!({
                                "behavior": "deny", "message": "Tools are disabled for title generation"
                            }));
                            let _ = stdin_tx.send(StdinMsg::Line(line));
                        } else {
                            handle_control_request(
                                req,
                                &request_input,
                                &stdin_tx,
                                ask_permission,
                                &mut tasks,
                            );
                        }
                        continue;
                    }
                    let events = norm.normalize(frame, interrupted || turn_interrupting);
                    if registration.is_none()
                        && !title_only
                        && let Some(id) = norm.session_id.as_deref()
                    {
                        registration = Some(live_sessions::register(id));
                    }
                    for ev in events {
                        let is_done = matches!(ev, AgentEvent::Done { .. });
                        // A turn the agent started itself (a background
                        // subagent's wake) is a running turn too.
                        if !is_done && !matches!(ev, AgentEvent::Usage { .. }) {
                            turn_active = true;
                        }
                        // A workflow (or workflow agent) settle queues behind
                        // its transcripts so no line lands after it.
                        if let AgentEvent::Subagent { parent_tool_use_id, event } = &ev
                            && matches!(event.as_ref(), AgentEvent::Done { .. })
                            && norm.is_workflow_parent(parent_tool_use_id)
                        {
                            let _ = transcripts.send(workflow_tail::TailCmd::Settle(ev));
                            continue;
                        }
                        if event_tx.send(Ok(ev)).await.is_err() {
                            break 'main; // consumer gone — reap below
                        }
                        if is_done {
                            any_done = true;
                            turn_active = false;
                            if interrupted {
                                done_after_interrupt = true;
                                break 'main;
                            }
                            if turn_interrupting {
                                // The CLI ended the turn and kept running:
                                // its background tasks live on, so no signal.
                                turn_interrupting = false;
                                escalation.cancel();
                            }
                        }
                    }
                    // After the frame's events: an agent's chip is out before
                    // its transcript starts replaying.
                    for (file, chip) in norm.take_workflow_transcripts() {
                        let _ = transcripts.send(workflow_tail::TailCmd::Follow(file, chip));
                    }
                }
                Ok(None) => break 'main, // stdout EOF: the CLI exited
                Err(e) => {
                    let _ = event_tx.send(Err(HarnessError::Io(e))).await;
                    break 'main;
                }
            },

            steer = steering.recv(), if steering_open && !interrupted => match steer {
                Some(msg) => {
                    // Images ride the steer like the first prompt's: the live
                    // process takes them, so an image send never replaces it.
                    let images = load_image_blocks(&msg.attachments).await;
                    let line = wire::user_message_line_with_images(
                        &apply_ultrathink(reasoning, &msg.prompt),
                        &images,
                    );
                    let _ = stdin_tx.send(StdinMsg::Line(line));
                    turn_active = true;
                    // The CLI consumes the queued line at its own step
                    // boundary; rotate the assistant message id so post-steer
                    // output folds into a fresh message.
                    let (prev, next) = norm.rotate_for_steer();
                    let ev = AgentEvent::Steered {
                        assistant_message_id: Some(prev),
                        next_assistant_message_id: Some(next),
                    };
                    if event_tx.send(Ok(ev)).await.is_err() {
                        break 'main;
                    }
                }
                None => {
                    // Mailbox closed: end the input so the run can finish
                    // after the current turn.
                    steering_open = false;
                    let _ = stdin_tx.send(StdinMsg::Close);
                }
            },

            request = next_turn_interrupt(&mut turn_interrupt_rx), if !interrupted && !turn_interrupting => {
                let Some(()) = request else {
                    // The registry let go of this run: no more requests.
                    turn_interrupt_rx = None;
                    continue;
                };
                if !turn_active {
                    continue; // between turns there is nothing to stop
                }
                turn_interrupting = true;
                turn_interrupts_sent += 1;
                let id = format!("int_turn_{turn_interrupts_sent}");
                let _ = stdin_tx.send(StdinMsg::Line(wire::interrupt_request_line(&id)));
                // A CLI that doesn't end the turn in time gets the same
                // SIGTERM/SIGKILL fallback as a whole-run interrupt; the
                // turn's Done aborts it.
                escalation.start(interrupt_grace);
            },

            _ = interrupt.cancelled(), if !interrupt_sent => {
                interrupt_sent = true;
                interrupted = true;
                escalation.cancel();
                let _ = stdin_tx.send(StdinMsg::Line(wire::interrupt_request_line("int_1")));
                // Escalate if the CLI doesn't wind down within the grace
                // periods: SIGTERM (kills bash trees, runs SessionEnd hooks),
                // then SIGKILL. Aborted once the child is reaped.
                escalation.start(interrupt_grace);
            },

            _ = event_tx.closed() => break 'main,
        }
    }

    // Let the transcript reader finish what the agents already wrote (and
    // forward its queued settles) before the run's own end.
    drop(transcripts);
    let mut transcript_reader = transcript_reader;
    if tokio::time::timeout(Duration::from_secs(3), &mut transcript_reader)
        .await
        .is_err()
    {
        transcript_reader.abort();
    }

    // Terminal bookkeeping: never end the stream without a Done unless the
    // consumer already hung up.
    if !event_tx.is_closed() {
        // A turn interrupt the CLI never acknowledged ends here too (its
        // fallback signals took the process down): still an interrupt.
        if (interrupted || turn_interrupting) && !done_after_interrupt {
            let _ = event_tx
                .send(Ok(AgentEvent::Done {
                    status: DoneStatus::Interrupted,
                    result: None,
                    error: None,
                    session_id: norm.session_id.clone(),
                }))
                .await;
        } else if !interrupted && !any_done {
            let status = child.try_wait().ok().flatten();
            stderr_tail.wait_closed().await;
            let _ = event_tx
                .send(Ok(AgentEvent::Done {
                    status: DoneStatus::Errored,
                    result: None,
                    error: Some(crate::crash_message("claude", status, &stderr_tail)),
                    session_id: norm.session_id.clone(),
                }))
                .await;
        }
    }

    child.shutdown(kill_grace).await;
    tasks.shutdown().await;
    // The child is gone: a resume of this session may start now.
    drop(registration);
}

type RequestInputFn = Box<
    dyn Fn(Vec<UserInputQuestion>) -> tokio::sync::oneshot::Receiver<Vec<UserInputAnswer>>
        + Send
        + Sync,
>;

/// Serve one `can_use_tool` control request. Every tool is auto-approved
/// (unattended parity — the CLI still blocks until SOME response arrives, so
/// every request must be answered); `AskUserQuestion` is intercepted —
/// surface the questions through the engine's input bridge (which owns the
/// `InputRequested`/`InputResolved` lifecycle), wait for the user's answers
/// (in a subtask so the frame loop keeps flowing), and hand them back keyed
/// by question text, as the tool expects.
fn handle_control_request(
    req: ControlRequestFrame,
    request_input: &Arc<RequestInputFn>,
    stdin_tx: &mpsc::UnboundedSender<StdinMsg>,
    ask_permission: bool,
    tasks: &mut tokio::task::JoinSet<()>,
) {
    if req.request.subtype != "can_use_tool" {
        tracing::debug!(
            target: "harness_adapters::claude",
            "unhandled control_request subtype: {}", req.request.subtype
        );
        return;
    }
    if req.request.tool_name != "AskUserQuestion" && ask_permission {
        // A restricted autonomy: the user approves each tool Claude's
        // permission mode didn't already allow. A dropped sender degrades to
        // a deny so the agent is unblocked, never silently allowed.
        let question = permission_question(&req.request.tool_name, &req.request.input);
        let request_input = Arc::clone(request_input);
        let stdin_tx = stdin_tx.clone();
        tasks.spawn(async move {
            let answers = (request_input)(vec![question.clone()])
                .await
                .unwrap_or_default();
            let line = control_response_line(
                &req.request_id,
                if approved(&question, &answers) {
                    allow_response(req.request.input)
                } else {
                    serde_json::json!({
                        "behavior": "deny",
                        "message": "The user declined this tool call"
                    })
                },
            );
            let _ = stdin_tx.send(StdinMsg::Line(line));
        });
        return;
    }
    if req.request.tool_name != "AskUserQuestion" {
        let line = control_response_line(&req.request_id, allow_response(req.request.input));
        let _ = stdin_tx.send(StdinMsg::Line(line));
        return;
    }
    let request_input = Arc::clone(request_input);
    let stdin_tx = stdin_tx.clone();
    tasks.spawn(async move {
        let request_id = req.request_id;
        let input = req.request.input;
        let questions = parse_questions(&input);
        // The engine's input bridge is the SOLE emitter of
        // `InputRequested`/`InputResolved`: it mints the request id, parks the
        // resolver for `respond_input`, and surfaces both events. Emitting our
        // own copy here (keyed by Claude's control-request id) folded a SECOND
        // input part into the doc whose id no resolver knew — the QuestionPanel
        // answered that unanswerable twin and the run never resumed.
        //
        // A dropped sender (caller went away) degrades to empty answers so the
        // agent is unblocked rather than wedged.
        let answers = (request_input)(questions.clone()).await.unwrap_or_default();
        let updated = updated_input_with_answers(&input, &questions, &answers);
        let line = control_response_line(&request_id, allow_response(updated));
        let _ = stdin_tx.send(StdinMsg::Line(line));
    });
}

/// The `--permission-mode` for a restricted autonomy, or `None` when the run
/// keeps today's behaviour (full access, or a caller predating the setting).
fn restricted_permission_mode(request: &RunRequest) -> Option<&'static str> {
    use harness_proto::SandboxLevel;
    if request.auto_approve {
        return None;
    }
    match request.sandbox {
        SandboxLevel::ReadOnly => Some("plan"),
        SandboxLevel::WorkspaceWrite => Some("acceptEdits"),
        SandboxLevel::DangerFullAccess => None,
    }
}

/// `--mcp-config` with Harness's `nanocua` server, for a chat run with
/// computer use on, when Claude has no nanocua of its own
/// (`computer_use::offer`). Title runs have no origin and get nothing.
fn computer_use_args(
    origin: Option<&crate::RunOrigin>,
    program: Option<&std::path::Path>,
    macos: bool,
    claude_has_own: bool,
) -> Vec<String> {
    let (Some(origin), Some(program)) = (origin, program) else {
        return Vec::new();
    };
    let offer = crate::computer_use::offer(macos, origin.computer_use, true, claude_has_own);
    if offer != crate::computer_use::Offer::Harness {
        return Vec::new();
    }
    let port = std::env::var("HARNESS_IPC_PORT").ok();
    vec![
        "--mcp-config".to_owned(),
        crate::computer_use::claude_mcp_config(program, &origin.chat_id, port.as_deref()),
    ]
}

/// Claude's own nanocua, from the config files it reads: its user config
/// (`$CLAUDE_CONFIG_DIR/.claude.json`, else `~/.claude.json`) and the
/// project's `.mcp.json`. Unreadable files count as none.
fn claude_has_own_nanocua(cwd: &std::path::Path) -> bool {
    let read = |path: std::path::PathBuf| -> Option<Value> {
        let text = std::fs::read_to_string(path).ok()?;
        serde_json::from_str(&text).ok()
    };
    let user_path = std::env::var_os("CLAUDE_CONFIG_DIR")
        .filter(|dir| !dir.is_empty())
        .map(|dir| std::path::PathBuf::from(dir).join(".claude.json"))
        .or_else(|| crate::executable::home_dir().map(|home| home.join(".claude.json")));
    let user = user_path.and_then(read);
    let project = read(cwd.join(".mcp.json"));
    crate::computer_use::claude_has_own(user.as_ref(), project.as_ref(), cwd)
}

/// The yes/no question for one tool permission request.
fn permission_question(tool: &str, input: &Value) -> UserInputQuestion {
    let detail = input
        .get("command")
        .or_else(|| input.get("file_path"))
        .or_else(|| input.get("path"))
        .or_else(|| input.get("url"))
        .and_then(Value::as_str)
        .filter(|s| !s.is_empty());
    UserInputQuestion {
        id: uuid::Uuid::new_v4().to_string(),
        header: "Approve tool".into(),
        question: match detail {
            Some(detail) => format!("Claude wants to use {tool} on `{detail}`. Allow it?"),
            None => format!("Claude wants to use {tool}. Allow it?"),
        },
        options: vec!["Yes".into(), "No".into()],
        prefill: None,
        multiline: false,
        multi_select: false,
        requires_human_ui: true,
    }
}

/// Whether the user answered Yes to `question`.
fn approved(question: &UserInputQuestion, answers: &[UserInputAnswer]) -> bool {
    answers.iter().any(|a| {
        a.question_id == question.id && a.labels.iter().any(|l| l.eq_ignore_ascii_case("yes"))
    })
}

/// Parse Claude's `AskUserQuestion` tool input into [`UserInputQuestion`]s
/// (tolerant of `header`/`title`, `question`/`prompt`, string or object
/// options — option descriptions are dropped, the wire type carries labels).
fn parse_questions(input: &Value) -> Vec<UserInputQuestion> {
    let raw = input.get("questions").and_then(Value::as_array);
    raw.map(|a| a.as_slice())
        .unwrap_or_default()
        .iter()
        .map(|q| {
            let field =
                |keys: [&str; 2]| keys.iter().find_map(|k| q.get(*k).and_then(Value::as_str));
            UserInputQuestion {
                id: uuid::Uuid::new_v4().to_string(),
                header: field(["header", "title"]).unwrap_or("Question").into(),
                question: field(["question", "prompt"]).unwrap_or("").into(),
                prefill: None,
                multiline: false,
                multi_select: ["multiSelect", "multi_select"]
                    .iter()
                    .find_map(|k| q.get(*k).and_then(Value::as_bool))
                    .unwrap_or(false),
                requires_human_ui: false,
                options: q
                    .get("options")
                    .and_then(Value::as_array)
                    .map(|a| a.as_slice())
                    .unwrap_or_default()
                    .iter()
                    .map(|op| match op {
                        Value::String(s) => s.clone(),
                        other => other
                            .get("label")
                            .or_else(|| other.get("value"))
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .into(),
                    })
                    .collect(),
            }
        })
        .collect()
}

/// Merge the user's answers back into the tool input, keyed by question text
/// (single-select ⇒ a string, multi-select ⇒ an array), as the tool expects.
fn updated_input_with_answers(
    input: &Value,
    questions: &[UserInputQuestion],
    answers: &[UserInputAnswer],
) -> Value {
    let mut updated = match input {
        Value::Object(map) => map.clone(),
        _ => serde_json::Map::new(),
    };
    let mut by_question = serde_json::Map::new();
    for q in questions {
        let labels: Vec<String> = answers
            .iter()
            .find(|a| a.question_id == q.id)
            .map(|a| a.labels.clone())
            .unwrap_or_default();
        let value = if q.multi_select {
            Value::Array(labels.into_iter().map(Value::String).collect())
        } else {
            // One answer, but files attached to it ride as a second label.
            Value::String(labels.join("\n\n"))
        };
        by_question.insert(q.question.clone(), value);
    }
    updated.insert("answers".into(), Value::Object(by_question));
    Value::Object(updated)
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    /// Breaker (CU-93): the arguments a stand-in `claude` (`FAKE_CLAUDE`) is
    /// started with for a turn, or a title run with `TITLE_RUN`, in `RUN_CWD`,
    /// in a process of its own (`computer_use::rerun`).
    #[test]
    #[ignore = "run in its own process by claude_offers_harness_nanocua_only_to_turns_without_their_own"]
    fn claude_argv_in_own_process() {
        if !crate::computer_use::rerun::in_child() {
            return;
        }
        let fake = std::path::PathBuf::from(std::env::var_os("FAKE_CLAUDE").unwrap());
        let cwd = std::env::var("RUN_CWD").unwrap();
        let title = std::env::var_os("TITLE_RUN").is_some();
        let rt = tokio::runtime::Builder::new_current_thread()
            .enable_all()
            .build()
            .unwrap();
        rt.block_on(async move {
            let harness = ClaudeHarness::new().with_executable(&fake);
            let request: RunRequest = serde_json::from_value(json!({
                "prompt": "synthetic prompt",
                "cwd": cwd,
                "sandbox": "workspace-write",
                "autoApprove": false,
                "reasoning": "low",
            }))
            .unwrap();
            let (_steer, steering) = tokio::sync::mpsc::channel(1);
            let controls = RunControls {
                origin: Some(crate::RunOrigin {
                    chat_id: "c1".into(),
                    computer_use: true,
                    ..Default::default()
                }),
                request_input: Box::new(|_| tokio::sync::oneshot::channel().1),
                steering,
                interrupt: tokio_util::sync::CancellationToken::new(),
                mcp_servers: Vec::new(),
            };
            let started = if title {
                harness.run_title(request, controls).await
            } else {
                harness.run(request, controls).await
            };
            let _stream = started.unwrap();
            let args = fake.with_extension("args");
            // Generous: the first launch after a build can be slow on macOS.
            for _ in 0..6000 {
                if args.is_file() {
                    break;
                }
                tokio::time::sleep(std::time::Duration::from_millis(10)).await;
            }
            let text = std::fs::read_to_string(&args).unwrap();
            println!("ARGS={}", text.replace('\n', "\u{1f}"));
        });
    }

    /// Breaker (CU-93): the real lookups and the title-run filter, not only
    /// the rule: a turn with nothing of its own gets Harness's nanocua; a
    /// title run gets only its own empty config; Claude's own nanocua in the
    /// project's `.mcp.json` or in its user config means no second set.
    #[test]
    fn claude_offers_harness_nanocua_only_to_turns_without_their_own() {
        if !cfg!(target_os = "macos") {
            return;
        }
        let tmp = tempfile::tempdir().unwrap();
        let dir = tmp.path();
        let mkdir = |name: &str| {
            let p = dir.join(name);
            std::fs::create_dir_all(&p).unwrap();
            p
        };
        let fake = dir.join("claude");
        std::fs::write(
            &fake,
            "#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$0.args.tmp\" && mv \"$0.args.tmp\" \"$0.args\"\n",
        )
        .unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o755)).unwrap();
        }
        let own = r#"{"mcpServers":{"nanocua":{"command":"x"}}}"#;
        let home = mkdir("home");
        let no_config = mkdir("no-config");
        let own_config = mkdir("own-config");
        std::fs::write(own_config.join(".claude.json"), own).unwrap();
        let plain = mkdir("plain-project");
        let with_mcp = mkdir("project-with-nanocua");
        std::fs::write(with_mcp.join(".mcp.json"), own).unwrap();

        let configs = |cwd: &std::path::Path, config: &std::path::Path, title: bool| {
            let _ = std::fs::remove_file(dir.join("claude.args"));
            let mut env: Vec<(&str, &std::ffi::OsStr)> = vec![
                ("FAKE_CLAUDE", fake.as_os_str()),
                ("RUN_CWD", cwd.as_os_str()),
                ("HOME", home.as_os_str()),
                ("CLAUDE_CONFIG_DIR", config.as_os_str()),
            ];
            if title {
                env.push(("TITLE_RUN", std::ffi::OsStr::new("1")));
            }
            let out = crate::computer_use::rerun::as_harness(
                dir,
                "claude::tests::claude_argv_in_own_process",
                &env,
            );
            let line = out
                .lines()
                .find_map(|l| l.split_once("ARGS=").map(|(_, args)| args))
                .unwrap_or_else(|| panic!("no arguments recorded:\n{out}"));
            let args: Vec<&str> = line.split('\u{1f}').collect();
            args.windows(2)
                .filter(|w| w[0] == "--mcp-config")
                .map(|w| w[1].to_owned())
                .collect::<Vec<_>>()
        };
        let turn = configs(&plain, &no_config, false);
        assert_eq!(turn.len(), 1, "{turn:?}");
        assert!(
            turn[0].contains("\"nanocua\"") && turn[0].contains("\"computer\""),
            "{turn:?}"
        );
        assert_eq!(
            configs(&plain, &no_config, true),
            [r#"{"mcpServers":{}}"#],
            "a title run gets no computer use"
        );
        assert!(
            configs(&with_mcp, &no_config, false).is_empty(),
            "the project's .mcp.json has nanocua"
        );
        assert!(
            configs(&plain, &own_config, false).is_empty(),
            "Claude's user config has nanocua"
        );
    }

    #[test]
    fn claude_gets_harness_computer_use_only_on_macos_when_on_and_without_its_own() {
        let on = crate::RunOrigin {
            chat_id: "c9".into(),
            ipc_token: Some("secret-token".into()),
            computer_use: true,
            ..Default::default()
        };
        let program = Some(std::path::Path::new("/opt/harness"));
        let args = computer_use_args(Some(&on), program, true, false);
        assert_eq!(args.len(), 2, "{args:?}");
        assert_eq!(args[0], "--mcp-config");
        let config: Value = serde_json::from_str(&args[1]).unwrap();
        assert_eq!(
            config["mcpServers"]["nanocua"]["args"],
            json!(["mcp", "computer"])
        );
        assert_eq!(
            config["mcpServers"]["nanocua"]["env"]["HARNESS_CHAT_ID"],
            "c9"
        );
        assert!(!args[1].contains("secret-token"), "argv is visible to ps");
        assert!(
            computer_use_args(Some(&on), program, true, true).is_empty(),
            "its own"
        );
        assert!(
            computer_use_args(Some(&on), program, false, false).is_empty(),
            "not macOS"
        );
        assert!(
            computer_use_args(None, program, true, false).is_empty(),
            "title runs"
        );
        assert!(
            computer_use_args(Some(&on), None, true, false).is_empty(),
            "no harness CLI"
        );
        let off = crate::RunOrigin {
            computer_use: false,
            ..on
        };
        assert!(
            computer_use_args(Some(&off), program, true, false).is_empty(),
            "turned off"
        );
    }

    fn autonomy_request(sandbox: &str, auto_approve: bool) -> RunRequest {
        serde_json::from_value(json!({
            "prompt": "p", "cwd": "", "sandbox": sandbox, "autoApprove": auto_approve
        }))
        .unwrap()
    }

    #[test]
    fn restricted_autonomy_picks_a_permission_mode() {
        assert_eq!(
            restricted_permission_mode(&autonomy_request("read-only", false)),
            Some("plan")
        );
        assert_eq!(
            restricted_permission_mode(&autonomy_request("workspace-write", false)),
            Some("acceptEdits")
        );
        assert_eq!(
            restricted_permission_mode(&autonomy_request("danger-full-access", false)),
            None
        );
        assert_eq!(
            restricted_permission_mode(&autonomy_request("workspace-write", true)),
            None
        );
    }

    #[test]
    fn permission_questions_are_yes_no_and_need_yes() {
        let q = permission_question("Bash", &json!({"command": "rm -rf build"}));
        assert_eq!(q.options, vec!["Yes".to_string(), "No".to_string()]);
        assert!(q.question.contains("rm -rf build"));
        let yes = UserInputAnswer {
            question_id: q.id.clone(),
            labels: vec!["Yes".into()],
        };
        let no = UserInputAnswer {
            question_id: q.id.clone(),
            labels: vec!["No".into()],
        };
        assert!(approved(&q, &[yes]));
        assert!(!approved(&q, &[no]));
        assert!(!approved(&q, &[]));
    }

    #[cfg(unix)]
    #[test]
    fn chrome_option_starts_the_session_with_chrome() {
        let args = |options: Value| -> Vec<String> {
            let request: RunRequest = serde_json::from_value(json!({
                "prompt": "hi",
                "model": null,
                "reasoning": null,
                "modelOptions": options,
                "cwd": "",
                "sandbox": "workspace-write",
                "resume": null
            }))
            .unwrap();
            let cmd = ClaudeHarness::new().build_command(&PathBuf::from("claude"), &request);
            cmd.as_std()
                .get_args()
                .map(|a| a.to_string_lossy().into_owned())
                .collect()
        };
        assert!(args(json!({ "chrome": "on" })).contains(&"--chrome".to_string()));
        assert!(!args(json!({ "chrome": "off" })).contains(&"--chrome".to_string()));
        assert!(!args(json!({})).contains(&"--chrome".to_string()));
    }

    #[test]
    fn parses_questions_tolerantly() {
        let input = json!({
            "questions": [
                {
                    "header": "Choice",
                    "question": "Pick one",
                    "options": ["A", {"label": "B", "description": "second"}],
                    "multiSelect": false
                },
                { "title": "Alt", "prompt": "Pick many", "multi_select": true }
            ]
        });
        let qs = parse_questions(&input);
        assert_eq!(qs.len(), 2);
        assert_eq!(qs[0].header, "Choice");
        assert_eq!(qs[0].options, vec!["A".to_string(), "B".to_string()]);
        assert!(!qs[0].multi_select);
        assert_eq!(qs[1].header, "Alt");
        assert_eq!(qs[1].question, "Pick many");
        assert!(qs[1].multi_select);
    }

    #[test]
    fn answers_key_by_question_text() {
        let input =
            json!({"questions": [{"header": "H", "question": "Pick one", "options": ["A", "B"]}]});
        let qs = parse_questions(&input);
        let answers = vec![UserInputAnswer {
            question_id: qs[0].id.clone(),
            labels: vec!["B".into()],
        }];
        let updated = updated_input_with_answers(&input, &qs, &answers);
        assert_eq!(updated["answers"]["Pick one"], json!("B"));
        // Original input is preserved alongside the answers.
        assert!(updated["questions"].is_array());
    }

    #[test]
    fn a_single_answer_keeps_its_attached_files() {
        let input =
            json!({"questions": [{"header": "H", "question": "Pick one", "options": ["A", "B"]}]});
        let qs = parse_questions(&input);
        let answers = vec![UserInputAnswer {
            question_id: qs[0].id.clone(),
            labels: vec!["B".into(), "Attached images:\n- /tmp/a.png".into()],
        }];
        let updated = updated_input_with_answers(&input, &qs, &answers);
        assert_eq!(
            updated["answers"]["Pick one"],
            json!("B\n\nAttached images:\n- /tmp/a.png")
        );
    }
}
