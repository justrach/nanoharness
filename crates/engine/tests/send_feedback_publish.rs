//! #243: when the host accepts a remote Run/Steer command and writes the
//! canonical user row, `WatchDocMessages` must publish that row before
//! `dispatch_with_source_context` (e.g. `interrupt_for`) blocks `drain_commands`;
//! and when a command resolves, `resolve_command` must immediately publish
//! `WatchQueue` so the resolved prompt leaves `pendingPrompts` even if a
//! subsequent queued command blocks `drain_commands`.

use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use async_trait::async_trait;
use futures::StreamExt;
use futures::stream::BoxStream;
use tokio::sync::Notify;

use harness_adapters::{Harness, HarnessError, RunControls};
use harness_doc::{
    COMMAND_DEFAULT_TTL_MS, MessageRole, SessionCommandEntry, SessionCommandPayload,
    SessionCommandStatus,
};
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::{
    AgentEvent, DoneStatus, HarnessId, Model, ReasoningLevel, RunRequest, SandboxLevel,
    SteeringMode,
};

const CHAT: &str = "chat-send-feedback-publish-243";

struct CallGate {
    entered: Arc<Notify>,
    release: Arc<Notify>,
}

impl CallGate {
    fn new() -> Self {
        Self {
            entered: Arc::new(Notify::new()),
            release: Arc::new(Notify::new()),
        }
    }
}

/// Mock harness whose runs stay open until `controls.interrupt` fires, then
/// notify `gates[call].entered` and await `gates[call].release` before ending.
/// When `park_first` is true, call 1 emits `Done(Completed)` immediately (while
/// dropping `controls.steering`) so `turn_in_flight` becomes false while the
/// dead-mailbox runtime remains registered in `runs` for `interrupt_for`.
struct SlowExitHarness {
    calls: AtomicUsize,
    park_first: bool,
    gates: Vec<CallGate>,
}

impl SlowExitHarness {
    fn new(park_first: bool, gates: Vec<CallGate>) -> Self {
        Self {
            calls: AtomicUsize::new(0),
            park_first,
            gates,
        }
    }
}

#[async_trait]
impl Harness for SlowExitHarness {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }
    fn display_name(&self) -> &str {
        "SlowExitMock"
    }
    fn supports_steering(&self) -> bool {
        true
    }
    fn steering_mode(&self) -> SteeringMode {
        SteeringMode::TurnBoundary
    }
    fn reasoning_levels(&self) -> &[ReasoningLevel] {
        &[ReasoningLevel::Medium]
    }
    async fn models(&self) -> Result<Vec<Model>, HarnessError> {
        Ok(vec![])
    }
    async fn run(
        &self,
        request: RunRequest,
        controls: RunControls,
    ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
        let call = self.calls.fetch_add(1, Ordering::SeqCst) + 1;
        let parked = self.park_first && call == 1;
        let gate = self
            .gates
            .get(call - 1)
            .map(|g| (g.entered.clone(), g.release.clone()));
        let steering = controls.steering;
        let interrupt = controls.interrupt;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let session_id = format!("sess-{call}");
        let _ = tx.send(AgentEvent::SessionStarted {
            harness: HarnessId::Mock,
            model: request.model.clone().unwrap_or_else(|| "mock-1".into()),
            tools: vec![],
            cwd: request.cwd.clone(),
            session_id: session_id.clone(),
            assistant_message_id: format!("a-{call}"),
        });
        let _ = tx.send(AgentEvent::TextDelta {
            text: format!("Synthetic reply {call}: {}", request.prompt),
        });
        if parked {
            let _ = tx.send(AgentEvent::Done {
                status: DoneStatus::Completed,
                result: None,
                error: None,
                session_id: Some(session_id.clone()),
            });
        }
        tokio::spawn(async move {
            let _keep_steering = steering;
            interrupt.cancelled().await;
            if let Some((entered, release)) = gate {
                entered.notify_waiters();
                release.notified().await;
            }
            if !parked {
                let _ = tx.send(AgentEvent::Done {
                    status: DoneStatus::Interrupted,
                    result: None,
                    error: None,
                    session_id: Some(session_id),
                });
            }
        });
        Ok(futures::stream::poll_fn(move |cx| rx.poll_recv(cx))
            .map(Ok)
            .boxed())
    }
}

fn remote_run_entry(
    cmd_id: &str,
    message_id: &str,
    prompt: &str,
    cwd: &std::path::Path,
    model: Option<&str>,
) -> SessionCommandEntry {
    let now = chrono::Utc::now().timestamp_millis();
    SessionCommandEntry {
        id: cmd_id.into(),
        payload: SessionCommandPayload::Run {
            request: RunRequest {
                turn_origin: Default::default(),
                prompt: prompt.into(),
                harness: Some(HarnessId::Mock),
                model: model.map(str::to_owned),
                reasoning: None,
                model_options: Default::default(),
                cwd: cwd.to_string_lossy().into(),
                sandbox: SandboxLevel::WorkspaceWrite,
                auto_approve: true,
                attachments: Vec::new(),
                worktree: None,
                resume: None,
                prompt_quotes: Vec::new(),
            },
            message_id: message_id.into(),
        },
        issued_by: "ios-phone".into(),
        issued_at: now,
        based_on: None,
        expires_at: Some(now + COMMAND_DEFAULT_TTL_MS),
        status: SessionCommandStatus::Pending,
        resolution: None,
    }
}

fn remote_interrupt_entry(cmd_id: &str) -> SessionCommandEntry {
    let now = chrono::Utc::now().timestamp_millis();
    SessionCommandEntry {
        id: cmd_id.into(),
        payload: SessionCommandPayload::Interrupt {},
        issued_by: "ios-phone".into(),
        issued_at: now,
        based_on: None,
        expires_at: Some(now + COMMAND_DEFAULT_TTL_MS),
        status: SessionCommandStatus::Pending,
        resolution: None,
    }
}

async fn setup_engine(park_first: bool, gates: Vec<CallGate>) -> (tempfile::TempDir, EngineCore) {
    let dir = tempfile::tempdir().expect("tempdir");
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(SlowExitHarness::new(park_first, gates)));
    let core = EngineCore::assemble(
        &dir.path().join("data"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .expect("engine core assembles");
    core.registry.approve_remote_device("ios-phone");
    let client = harness_rpc::memory_client(core.rpc_service());
    client
        .call(
            harness_rpc::methods::MUTATE,
            serde_json::json!({
                "op": "createChat",
                "chatId": CHAT,
                "deviceId": core.device_id,
            }),
        )
        .await
        .expect("createChat");
    core.workspace
        .rename_chat(CHAT, "Pre-titled")
        .expect("rename chat");
    (dir, core)
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn remote_run_publishes_user_echo_while_replacing_previous_turn() {
    let gate1 = CallGate::new();
    let entered1 = gate1.entered.clone();
    let release1 = gate1.release.clone();
    // Call 2 has no gate so once turn 1 exits, turn 2 starts and ends promptly.
    let (dir, core) = setup_engine(true, vec![gate1]).await;
    let handle = core.doc_host.open(CHAT).expect("open chat");
    let mut messages_rx = handle.watch_messages();
    let mut pending_rx = handle.watch_pending_prompts();

    // Turn 1: completes promptly while keeping its runtime registered on a closed mailbox.
    handle
        .doc()
        .queue_command(&remote_run_entry(
            "cmd-setup",
            "m-setup",
            "SYNTHETIC_TURN_1",
            dir.path(),
            Some("mock-1"),
        ))
        .expect("queue turn 1");

    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let has_reply = messages_rx
                .borrow()
                .entries
                .iter()
                .any(|e| e.role == MessageRole::Assistant && !e.parts.is_empty());
            let settled = !core.sessions.turn_in_flight(CHAT);
            let pending_empty = pending_rx.borrow().is_empty();
            if has_reply && settled && pending_empty {
                break;
            }
            tokio::select! {
                _ = messages_rx.changed() => {}
                _ = pending_rx.changed() => {}
                _ = tokio::time::sleep(Duration::from_millis(15)) => {}
            }
        }
    })
    .await
    .expect("turn 1 settled cleanly");

    // Turn 2 (remote iOS follow-up): replaces turn 1 via `interrupt_for` inline in `execute()`.
    let entered1_wait = entered1.notified();
    tokio::pin!(entered1_wait);
    handle
        .doc()
        .queue_command(&remote_run_entry(
            "cmd-ios-243",
            "m-ios-243",
            "SYNTHETIC_IOS_FOLLOWUP",
            dir.path(),
            Some("mock-2"),
        ))
        .expect("queue remote follow-up");

    tokio::time::timeout(Duration::from_secs(5), entered1_wait)
        .await
        .expect("interrupt_for entered gate 1");

    let saw_echo = tokio::time::timeout(Duration::from_millis(500), async {
        loop {
            if messages_rx
                .borrow()
                .entries
                .iter()
                .any(|e| e.id == "m-ios-243" && e.role == MessageRole::User)
            {
                return true;
            }
            if messages_rx.changed().await.is_err() {
                return false;
            }
        }
    })
    .await
    .unwrap_or(false);
    assert!(
        saw_echo,
        "WatchDocMessages must publish user echo m-ios-243 while interrupt_for blocks execute()"
    );

    release1.notify_waiters();

    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let assistant_count = messages_rx
                .borrow()
                .entries
                .iter()
                .filter(|e| e.role == MessageRole::Assistant && !e.parts.is_empty())
                .count();
            let pending_empty = pending_rx.borrow().is_empty();
            if assistant_count >= 2 && pending_empty {
                break;
            }
            tokio::select! {
                _ = messages_rx.changed() => {}
                _ = pending_rx.changed() => {}
                _ = tokio::time::sleep(Duration::from_millis(15)) => {}
            }
        }
    })
    .await
    .expect("turn 2 completed and pending prompts cleared");

    core.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn resolved_command_clears_pending_prompts_before_next_command_blocks() {
    let gate1 = CallGate::new();
    let entered1 = gate1.entered.clone();
    let release1 = gate1.release.clone();
    let gate2 = CallGate::new();
    let entered2 = gate2.entered.clone();
    let release2 = gate2.release.clone();
    let (dir, core) = setup_engine(true, vec![gate1, gate2]).await;
    let handle = core.doc_host.open(CHAT).expect("open chat");
    let mut messages_rx = handle.watch_messages();
    let mut pending_rx = handle.watch_pending_prompts();

    // Turn 1: completes while staying registered with a closed mailbox.
    handle
        .doc()
        .queue_command(&remote_run_entry(
            "cmd-setup",
            "m-setup",
            "SYNTHETIC_TURN_1",
            dir.path(),
            Some("mock-1"),
        ))
        .expect("queue turn 1");

    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            let has_reply = messages_rx
                .borrow()
                .entries
                .iter()
                .any(|e| e.role == MessageRole::Assistant && !e.parts.is_empty());
            let settled = !core.sessions.turn_in_flight(CHAT);
            let pending_empty = pending_rx.borrow().is_empty();
            if has_reply && settled && pending_empty {
                break;
            }
            tokio::select! {
                _ = messages_rx.changed() => {}
                _ = pending_rx.changed() => {}
                _ = tokio::time::sleep(Duration::from_millis(15)) => {}
            }
        }
    })
    .await
    .expect("turn 1 settled cleanly");

    // Let `chat_task` finish its empty post-settle pass and park at `changed_rx.changed()`
    // so `cmd-ios-1` wakes a fresh iteration that publishes `pendingPrompts` before draining.
    tokio::time::sleep(Duration::from_millis(50)).await;

    // Queue cmd-ios-1 and wait until chat_task is paused in gate 1 while replacing turn 1.
    let entered1_wait = entered1.notified();
    tokio::pin!(entered1_wait);
    handle
        .doc()
        .queue_command(&remote_run_entry(
            "cmd-ios-1",
            "m-ios-1",
            "SYNTHETIC_FOLLOWUP_1",
            dir.path(),
            Some("mock-2"),
        ))
        .expect("queue cmd-ios-1");

    tokio::time::timeout(Duration::from_secs(5), entered1_wait)
        .await
        .expect("cmd-ios-1 entered gate 1");

    let saw_pending = tokio::time::timeout(Duration::from_secs(2), async {
        loop {
            if pending_rx
                .borrow()
                .iter()
                .any(|p| p.message_id == "m-ios-1")
            {
                return true;
            }
            if pending_rx.changed().await.is_err() {
                return false;
            }
        }
    })
    .await
    .unwrap_or(false);
    assert!(
        saw_pending,
        "pendingPrompts must list m-ios-1 while executing"
    );

    // Queue cmd-ios-2 (Interrupt) before releasing gate 1 so drain_commands loops
    // directly from resolve_command("cmd-ios-1") into cmd-ios-2 -> gate 2.
    let entered2_wait = entered2.notified();
    tokio::pin!(entered2_wait);
    handle
        .doc()
        .queue_command(&remote_interrupt_entry("cmd-ios-2"))
        .expect("queue cmd-ios-2");

    release1.notify_waiters();

    tokio::time::timeout(Duration::from_secs(5), entered2_wait)
        .await
        .expect("cmd-ios-2 entered gate 2");

    let cmd1_cleared = tokio::time::timeout(Duration::from_millis(500), async {
        loop {
            if !pending_rx
                .borrow()
                .iter()
                .any(|p| p.message_id == "m-ios-1")
            {
                return true;
            }
            if pending_rx.changed().await.is_err() {
                return false;
            }
        }
    })
    .await
    .unwrap_or(false);
    assert!(
        cmd1_cleared,
        "resolve_command must publish WatchQueue so m-ios-1 leaves pendingPrompts even while cmd-ios-2 blocks"
    );

    release2.notify_waiters();

    tokio::time::timeout(Duration::from_secs(5), async {
        loop {
            if !core.sessions.turn_in_flight(CHAT) && pending_rx.borrow().is_empty() {
                break;
            }
            tokio::select! {
                _ = pending_rx.changed() => {}
                _ = tokio::time::sleep(Duration::from_millis(15)) => {}
            }
        }
    })
    .await
    .expect("turn 2 interrupted and pending prompts emptied");

    core.shutdown().await;
}
