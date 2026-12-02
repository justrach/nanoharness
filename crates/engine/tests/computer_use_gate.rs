//! The computer-use gate as `harness mcp computer` reaches it: the engine's
//! `ComputerUseRequest` RPC over a live turn (crates/engine/src/computer_use.rs,
//! rpc.rs, sessions.rs). The rules are tested as pure functions in the crate;
//! these pin down the wiring around them: the switch the RPC reads, which
//! answer counts, what a run is told, and the indication when a turn ends.
//! Synthetic chats and apps only; nothing touches the real Mac.

use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use futures::StreamExt;
use futures::stream::BoxStream;

use harness_adapters::{Harness, HarnessError, RunControls};
use harness_doc::{MessagePart, MessageRole};
use harness_engine::computer_use as cu;
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::{
    AgentEvent, DoneStatus, HarnessId, Model, ReasoningLevel, RunRequest, SteeringMode,
    UserInputAnswer, UserInputQuestion,
};
use harness_rpc::{RpcClient, methods};

const CHAT: &str = "chat-computer-use-gate";

/// Starts a turn, records whether it was offered computer use, and stays in
/// it until interrupted: a live turn the gate can ask in.
struct IdleHarness {
    offered: Arc<Mutex<Vec<bool>>>,
}

#[async_trait]
impl Harness for IdleHarness {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }
    fn display_name(&self) -> &str {
        "Idle"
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
        self.offered
            .lock()
            .unwrap()
            .push(controls.origin.as_ref().is_some_and(|o| o.computer_use));
        let (tx, rx) = tokio::sync::mpsc::unbounded_channel();
        let _ = tx.send(AgentEvent::SessionStarted {
            harness: HarnessId::Mock,
            model: "mock-1".into(),
            tools: vec![],
            cwd: request.cwd.clone(),
            session_id: "sess-cu".into(),
            assistant_message_id: "a-1".into(),
        });
        let interrupt = controls.interrupt.clone();
        tokio::spawn(async move {
            interrupt.cancelled().await;
            let _ = tx.send(AgentEvent::Done {
                status: DoneStatus::Interrupted,
                result: None,
                error: None,
                session_id: Some("sess-cu".into()),
            });
        });
        let mut rx = rx;
        Ok(futures::stream::poll_fn(move |cx| rx.poll_recv(cx))
            .map(Ok)
            .boxed())
    }
}

async fn wait_for<F: FnMut() -> bool>(mut predicate: F, what: &str) {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(20);
    while !predicate() {
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for {what}"
        );
        tokio::time::sleep(Duration::from_millis(15)).await;
    }
}

struct Setup {
    core: EngineCore,
    client: Arc<RpcClient>,
    offered: Arc<Mutex<Vec<bool>>>,
}

async fn setup() -> Setup {
    let path = tempfile::tempdir().unwrap().keep();
    let offered = Arc::new(Mutex::new(Vec::new()));
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(IdleHarness {
        offered: offered.clone(),
    }));
    let core = EngineCore::assemble(
        &path.join("data"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .expect("engine core assembles");
    let client = Arc::new(harness_rpc::memory_client(core.rpc_service()));
    client
        .call(
            methods::MUTATE,
            serde_json::json!({ "op": "createChat", "chatId": CHAT, "deviceId": core.device_id }),
        )
        .await
        .expect("createChat");
    core.workspace
        .rename_chat(CHAT, "Synthetic gate chat")
        .expect("rename chat");
    Setup {
        core,
        client,
        offered,
    }
}

async fn start_turn(s: &Setup) {
    let before = s.offered.lock().unwrap().len();
    s.core
        .doc_host
        .queue_message(CHAT, "use the synthetic app", Vec::new())
        .expect("send the prompt");
    wait_for(
        || s.offered.lock().unwrap().len() > before,
        "the turn to start",
    )
    .await;
    wait_for(
        || s.core.sessions.turn_in_flight(CHAT),
        "the turn to be live",
    )
    .await;
}

/// The open questions in the chat: (request id, the question).
fn open_questions(core: &EngineCore) -> Vec<(String, UserInputQuestion)> {
    core.doc_host
        .open(CHAT)
        .ok()
        .and_then(|h| h.doc().read_entries().ok())
        .unwrap_or_default()
        .into_iter()
        .filter(|e| e.role == MessageRole::Assistant)
        .flat_map(|e| e.parts)
        .filter_map(|part| match part {
            MessagePart::Input {
                request_id,
                questions,
                resolved: false,
                ..
            } => questions.into_iter().next().map(|q| (request_id, q)),
            _ => None,
        })
        .collect()
}

async fn wait_for_question(core: &EngineCore) -> (String, UserInputQuestion) {
    let mut found = None;
    wait_for(
        || {
            found = open_questions(core).into_iter().next();
            found.is_some()
        },
        "the gate's question to reach the chat",
    )
    .await;
    found.unwrap()
}

fn request(client: &Arc<RpcClient>, tool: &str, app: &str) -> tokio::task::JoinHandle<cu::Verdict> {
    let client = client.clone();
    let params = serde_json::json!({ "chatId": CHAT, "tool": tool, "app": app });
    tokio::spawn(async move {
        let v = client
            .call(methods::COMPUTER_USE_REQUEST, params)
            .await
            .expect("ComputerUseRequest answers");
        serde_json::from_value(v).expect("a verdict")
    })
}

async fn verdict_of(h: tokio::task::JoinHandle<cu::Verdict>) -> cu::Verdict {
    tokio::time::timeout(Duration::from_secs(20), h)
        .await
        .expect("the gate answered in time")
        .expect("the request task")
}

fn answer(id: &str, label: &str) -> Vec<UserInputAnswer> {
    vec![UserInputAnswer {
        question_id: id.into(),
        labels: vec![label.into()],
    }]
}

/// CU-80 (breaker): an answer that isn't to the gate's own question allows
/// nothing; an agent can't answer the question at all.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn computer_use_gate_takes_only_a_persons_answer_to_its_own_question() {
    let s = setup().await;
    start_turn(&s).await;

    let pending = request(&s.client, "click", "Synthetic Notes");
    let (request_id, q) = wait_for_question(&s.core).await;
    assert!(q.id.starts_with("permission:computer-use:"), "{}", q.id);
    assert!(q.requires_human_ui);

    // The agent, through respond_to_input, is refused.
    assert!(
        s.core
            .sessions
            .respond_input(CHAT, &request_id, answer(&q.id, cu::ALLOW_ONCE), true)
            .is_err(),
        "an agent can't answer a computer-use question"
    );
    // An answer addressed to another question, even "Allow once", is no.
    assert!(
        s.core
            .sessions
            .respond_input(
                CHAT,
                &request_id,
                answer("some-other-question", cu::ALLOW_ONCE),
                false
            )
            .expect("the person's answer is taken")
    );
    let v = verdict_of(pending).await;
    assert!(!v.allowed, "a foreign answer allowed the call: {v:?}");
    assert_eq!(v.message.as_deref(), Some(cu::DENIED));
    assert!(
        s.core
            .sessions
            .computer_use()
            .grants_of(CHAT)
            .act
            .is_empty(),
        "nothing remembered"
    );

    s.core.sessions.interrupt(CHAT).await.expect("stop");
    s.core.shutdown().await;
}

/// CU-81 (breaker): the RPC reads the switch. Off refuses with the off message
/// at once, without a question, and a turn started while off isn't offered
/// computer use; on (a Mac) it is.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn computer_use_gate_reads_the_switch_and_runs_are_told_it() {
    let s = setup().await;
    start_turn(&s).await;
    assert_eq!(
        s.offered.lock().unwrap().as_slice(),
        &[cfg!(target_os = "macos")],
        "on by default, on a Mac"
    );
    s.core.sessions.interrupt(CHAT).await.expect("stop");
    wait_for(|| !s.core.sessions.turn_in_flight(CHAT), "the turn to end").await;

    s.client
        .call(
            methods::SET_COMPUTER_USE,
            serde_json::json!({ "enabled": false }),
        )
        .await
        .expect("SetComputerUse");
    start_turn(&s).await;
    assert_eq!(
        s.offered.lock().unwrap().last(),
        Some(&false),
        "a turn started while off isn't offered computer use"
    );
    let v = verdict_of(request(&s.client, "click", "Synthetic Notes")).await;
    assert!(!v.allowed);
    let expected = if cfg!(target_os = "macos") {
        cu::OFF
    } else {
        cu::NOT_MACOS
    };
    assert_eq!(v.message.as_deref(), Some(expected));
    assert!(open_questions(&s.core).is_empty(), "off never asks");

    s.core.sessions.interrupt(CHAT).await.expect("stop");
    s.core.shutdown().await;
}

/// CU-82 (breaker): an agent acting shows until its turn ends; the end hides
/// it and keeps what the chat was allowed.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn computer_use_turn_end_hides_the_indication_and_keeps_grants() {
    if !cfg!(target_os = "macos") {
        return;
    }
    let s = setup().await;
    start_turn(&s).await;
    let pending = request(&s.client, "click", "Synthetic Notes");
    let (request_id, q) = wait_for_question(&s.core).await;
    let always = q.options[1].clone();
    assert!(always.contains("Synthetic Notes"), "{always}");
    s.core
        .sessions
        .respond_input(CHAT, &request_id, answer(&q.id, &always), false)
        .expect("answer");
    assert!(verdict_of(pending).await.allowed);
    let active = |s: &Setup| s.core.sessions.computer_use().activity(now_ms());
    assert_eq!(active(&s).len(), 1, "acting shows");

    s.core.sessions.interrupt(CHAT).await.expect("stop");
    wait_for(|| !s.core.sessions.turn_in_flight(CHAT), "the turn to end").await;
    // Well inside the 15 s it would take to fade on its own.
    let deadline = tokio::time::Instant::now() + Duration::from_secs(3);
    while !active(&s).is_empty() {
        assert!(
            tokio::time::Instant::now() < deadline,
            "still shown as acting after its turn ended"
        );
        tokio::time::sleep(Duration::from_millis(15)).await;
    }
    assert!(
        s.core
            .sessions
            .computer_use()
            .grants_of(CHAT)
            .act
            .contains("synthetic notes"),
        "a turn end keeps grants"
    );
    s.core.shutdown().await;
}

fn now_ms() -> u64 {
    u64::try_from(chrono::Utc::now().timestamp_millis()).unwrap_or(0)
}

/// CU-83 (breaker): nobody answers within the time: refused, saying so, and
/// the question is withdrawn. Paused clock: the 85 s pass at once.
#[tokio::test(start_paused = true)]
async fn computer_use_question_nobody_answers_refuses_and_is_withdrawn() {
    if !cfg!(target_os = "macos") {
        return;
    }
    let s = setup().await;
    start_turn(&s).await;
    let pending = request(&s.client, "type_text", "Synthetic Notes");
    let _ = wait_for_question(&s.core).await;
    let v = tokio::time::timeout(Duration::from_secs(cu::ANSWER_TIMEOUT_SECS + 30), pending)
        .await
        .expect("the gate gives up on its own")
        .expect("the request task");
    assert!(!v.allowed, "an unanswered question allowed the call: {v:?}");
    assert_eq!(v.message.as_deref(), Some(cu::NO_ANSWER));
    wait_for(
        || open_questions(&s.core).is_empty(),
        "the question to be withdrawn",
    )
    .await;
    s.core.sessions.interrupt(CHAT).await.expect("stop");
    s.core.shutdown().await;
}

/// CU-94 (attack, fails until fixed): the person turns computer use off while
/// a question waits, then answers it. Off refuses every call ("any call is
/// refused"), but the gate read the switch only before asking, so the call
/// goes through and an "Always allow" is kept for when it's on again.
#[tokio::test(flavor = "multi_thread", worker_threads = 2)]
async fn computer_use_turned_off_while_a_question_waits_lets_nothing_through() {
    if !cfg!(target_os = "macos") {
        return;
    }
    let s = setup().await;
    start_turn(&s).await;
    let pending = request(&s.client, "click", "Synthetic Notes");
    let (request_id, q) = wait_for_question(&s.core).await;
    s.client
        .call(
            methods::SET_COMPUTER_USE,
            serde_json::json!({ "enabled": false }),
        )
        .await
        .expect("SetComputerUse");
    // Answered, if it is still there to answer.
    let always = q.options[1].clone();
    let _ = s
        .core
        .sessions
        .respond_input(CHAT, &request_id, answer(&q.id, &always), false);
    let v = verdict_of(pending).await;
    assert!(
        !v.allowed,
        "allowed after computer use was turned off: {v:?}"
    );
    assert!(
        s.core
            .sessions
            .computer_use()
            .grants_of(CHAT)
            .act
            .is_empty(),
        "an Always allow was kept while off"
    );
    s.core.sessions.interrupt(CHAT).await.expect("stop");
    s.core.shutdown().await;
}
