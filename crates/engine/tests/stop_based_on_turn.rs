//! A Stop is stamped with the newest transcript row its composer had seen
//! (`basedOn.turnId`). The turn it meant to stop goes on adding rows after
//! that one, so the host must still apply it; a Stop from a turn that is over
//! (a later turn started, or nothing runs) must not stop anything (#433).

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use futures::StreamExt;
use futures::stream::BoxStream;

use harness_adapters::{Harness, HarnessError, RunControls};
use harness_doc::{
    COMMAND_DEFAULT_TTL_MS, CommandBasedOn, MessageRole, SessionCommandEntry,
    SessionCommandPayload, SessionCommandStatus,
};
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::{
    AgentEvent, DoneStatus, HarnessId, Model, ReasoningLevel, RunRequest, SteeringMode,
};

const CHAT: &str = "chat-stop-based-on";

/// Answers each turn with one assistant row at once, then stays in the turn
/// until it is interrupted or the test finishes it. A parking harness keeps
/// its run open after a finished turn, the way a persistent agent does, so
/// the next prompt reaches the same run through its mailbox.
struct AnsweringHarness {
    finish: tokio::sync::broadcast::Sender<()>,
    parks: bool,
}

#[async_trait]
impl Harness for AnsweringHarness {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }
    fn display_name(&self) -> &str {
        "Answering"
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
        let mut finish = self.finish.subscribe();
        let parks = self.parks;
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let interrupt = controls.interrupt.clone();
        let mut steering = controls.steering;
        let _ = tx.send(AgentEvent::SessionStarted {
            harness: HarnessId::Mock,
            model: "mock-1".into(),
            tools: vec![],
            cwd: request.cwd.clone(),
            session_id: "sess-stop".into(),
            assistant_message_id: "a-0".into(),
        });
        let _ = tx.send(AgentEvent::TextDelta {
            text: format!("Working on {}.", request.prompt),
        });
        tokio::spawn(async move {
            let done = |status| AgentEvent::Done {
                status,
                result: None,
                error: None,
                session_id: Some("sess-stop".into()),
            };
            let mut turn = 0;
            loop {
                tokio::select! {
                    _ = finish.recv() => {
                        let _ = tx.send(done(DoneStatus::Completed));
                    }
                    _ = interrupt.cancelled() => {
                        let _ = tx.send(done(DoneStatus::Interrupted));
                        return;
                    }
                }
                if !parks {
                    return;
                }
                // Parked between turns: the next prompt arrives as a steer
                // and opens the next turn of this same run.
                let Some(next) = steering.recv().await else {
                    return;
                };
                turn += 1;
                let _ = tx.send(AgentEvent::Steered {
                    assistant_message_id: None,
                    next_assistant_message_id: Some(format!("a-{turn}")),
                });
                let _ = tx.send(AgentEvent::TextDelta {
                    text: format!("Working on {}.", next.prompt),
                });
            }
        });
        Ok(futures::stream::poll_fn(move |cx| rx.poll_recv(cx))
            .map(Ok)
            .boxed())
    }
}

async fn wait_for<F: FnMut() -> bool>(mut predicate: F, what: &str) {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
    while !predicate() {
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for {what}"
        );
        tokio::time::sleep(Duration::from_millis(15)).await;
    }
}

async fn setup(parks: bool) -> (EngineCore, tokio::sync::broadcast::Sender<()>) {
    let path = tempfile::tempdir().unwrap().keep();
    let (finish, _) = tokio::sync::broadcast::channel(16);
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(AnsweringHarness {
        finish: finish.clone(),
        parks,
    }));
    let core = EngineCore::assemble(
        &path.join("data"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .expect("engine core assembles");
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
    // Pre-titled, so no title run of its own joins the test.
    core.workspace
        .rename_chat(CHAT, "Pre-titled")
        .expect("rename chat");
    (core, finish)
}

/// Transcript rows, oldest first, as (id, role).
fn rows(core: &EngineCore) -> Vec<(String, MessageRole)> {
    core.doc_host
        .open(CHAT)
        .ok()
        .and_then(|h| h.doc().read_entries().ok())
        .unwrap_or_default()
        .into_iter()
        .map(|e| (e.id, e.role))
        .collect()
}

/// Send `prompt` and wait until its turn runs and has answered with its own
/// assistant row. Returns the turn's user row id.
async fn start_turn(core: &EngineCore, prompt: &str) -> String {
    let user_row = core
        .doc_host
        .queue_message(CHAT, prompt, Vec::new())
        .expect("send the prompt");
    wait_for(
        || {
            let rows = rows(core);
            let at = rows.iter().position(|(id, _)| *id == user_row);
            core.sessions.turn_in_flight(CHAT)
                && at.is_some_and(|at| {
                    rows[at + 1..]
                        .iter()
                        .any(|(_, role)| *role == MessageRole::Assistant)
                })
        },
        "the turn to run and add its first assistant row",
    )
    .await;
    user_row
}

/// A Stop from another composer, stamped with `based_on` the way the phone
/// stamps it: the newest row that composer had seen when Stop was tapped.
/// Returns the status the host resolved it to.
async fn stop_based_on(core: &EngineCore, based_on: &str) -> SessionCommandStatus {
    let handle = core.doc_host.open(CHAT).expect("open chat");
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64;
    let id = format!("synthetic-stop-{based_on}");
    handle
        .doc()
        .queue_command(&SessionCommandEntry {
            id: id.clone(),
            payload: SessionCommandPayload::Interrupt {},
            issued_by: core.device_id.clone(),
            issued_at: now,
            based_on: Some(CommandBasedOn {
                turn_id: Some(based_on.to_owned()),
                frontier: None,
            }),
            expires_at: Some(now + COMMAND_DEFAULT_TTL_MS),
            status: SessionCommandStatus::Pending,
            resolution: None,
        })
        .expect("queue the stop");
    // The doc change wakes the host's own drain; a second, explicit drain
    // here would race it.
    let mut status = SessionCommandStatus::Pending;
    wait_for(
        || {
            status = handle
                .doc()
                .read_commands()
                .unwrap_or_default()
                .into_iter()
                .find(|c| c.id == id)
                .map(|c| c.status)
                .unwrap_or(SessionCommandStatus::Pending);
            status != SessionCommandStatus::Pending
        },
        "the host to resolve the stop",
    )
    .await;
    status
}

/// The phone stamped the turn's user row; by the time the host reads the
/// Stop, that same turn has added its first assistant row. Fails on `main`,
/// which resolved it `superseded` and left the turn running.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stop_based_on_the_running_turns_user_row_stops_it_after_it_answers() {
    let (core, finish) = setup(false).await;
    let user_row = start_turn(&core, "first task").await;
    assert_ne!(
        rows(&core).last().map(|(id, _)| id.clone()),
        Some(user_row.clone()),
        "the stamped row is no longer the transcript's tail"
    );

    assert_eq!(
        stop_based_on(&core, &user_row).await,
        SessionCommandStatus::Applied,
        "the Stop targets the turn still running"
    );
    wait_for(
        || !core.sessions.turn_in_flight(CHAT),
        "the stopped turn to end",
    )
    .await;
    let _ = finish.send(());
    core.shutdown().await;
}

/// Guard: a Stop stamped with an earlier turn's rows must not stop the turn
/// that started after it, whether that turn is a fresh run or the next turn
/// of a run that parked between turns.
async fn earlier_turn_stop_leaves_the_later_turn_running(parks: bool) {
    let (core, finish) = setup(parks).await;
    let first = start_turn(&core, "first task").await;
    let first_answer = rows(&core).last().map(|(id, _)| id.clone()).unwrap();
    let _ = finish.send(());
    wait_for(
        || !core.sessions.turn_in_flight(CHAT),
        "the first turn to finish",
    )
    .await;

    start_turn(&core, "second task").await;
    for stale in [&first, &first_answer] {
        assert_eq!(
            stop_based_on(&core, stale).await,
            SessionCommandStatus::Superseded,
            "a Stop from the first turn ({stale}) must not stop the second (parks={parks})"
        );
    }
    tokio::time::sleep(Duration::from_millis(150)).await;
    assert!(
        core.sessions.turn_in_flight(CHAT),
        "the second turn is still running (parks={parks})"
    );
    let _ = finish.send(());
    core.shutdown().await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stop_based_on_an_earlier_turn_leaves_the_later_turn_running() {
    earlier_turn_stop_leaves_the_later_turn_running(false).await;
}

#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stop_based_on_an_earlier_turn_leaves_the_parked_runs_next_turn_running() {
    earlier_turn_stop_leaves_the_later_turn_running(true).await;
}

/// The same run parked between turns: a Stop stamped with its current
/// turn's user row still stops it after that turn answers.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stop_based_on_the_parked_runs_current_turn_stops_it_after_it_answers() {
    let (core, finish) = setup(true).await;
    start_turn(&core, "first task").await;
    let _ = finish.send(());
    wait_for(
        || !core.sessions.turn_in_flight(CHAT),
        "the first turn to park",
    )
    .await;
    let second = start_turn(&core, "second task").await;
    assert_eq!(
        stop_based_on(&core, &second).await,
        SessionCommandStatus::Applied,
        "the Stop targets the parked run's turn still running"
    );
    wait_for(
        || !core.sessions.turn_in_flight(CHAT),
        "the stopped turn to end",
    )
    .await;
    core.shutdown().await;
}

/// Guard: a Stop for a turn that already finished, with nothing running,
/// is superseded.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn stop_based_on_a_finished_turn_is_superseded() {
    let (core, finish) = setup(true).await;
    let first = start_turn(&core, "first task").await;
    let _ = finish.send(());
    wait_for(
        || !core.sessions.turn_in_flight(CHAT),
        "the first turn to finish",
    )
    .await;

    assert_eq!(
        stop_based_on(&core, &first).await,
        SessionCommandStatus::Superseded
    );
    core.shutdown().await;
}
