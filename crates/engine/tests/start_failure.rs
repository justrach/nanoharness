//! An agent that can't start has no stream to fold into the chat. The reason
//! went to the run's journal alone, and the chat showed a failure and no words.

use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use futures::stream::BoxStream;

use harness_adapters::{Harness, HarnessError, RunControls};
use harness_doc::{MessagePart, MessageRole, MessageStatus, SessionMessageEntry};
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::run_errors::RunErrorClass;
use harness_proto::{
    AgentEvent, HarnessId, Model, ReasoningLevel, ReauthProvider, RunRequest, SandboxLevel,
    SessionStatus, SteeringMode,
};

const CHAT: &str = "chat-no-start";

/// An agent whose start fails with `why`, every time.
struct NoStart(fn() -> HarnessError);

#[async_trait]
impl Harness for NoStart {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }
    fn display_name(&self) -> &str {
        "No start"
    }
    fn supports_steering(&self) -> bool {
        false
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
        _request: RunRequest,
        _controls: RunControls,
    ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
        Err((self.0)())
    }
}

fn request(prompt: &str) -> RunRequest {
    RunRequest {
        turn_origin: Default::default(),
        prompt: prompt.into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: Default::default(),
        cwd: "/tmp".into(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: None,
        resume: None,
        prompt_quotes: Vec::new(),
    }
}

fn assemble(path: &std::path::Path, why: fn() -> HarnessError) -> EngineCore {
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(NoStart(why)));
    EngineCore::assemble(path, Arc::new(registry), HarnessId::Mock, None).expect("engine core")
}

async fn send(core: &EngineCore, id: &str) {
    core.sessions
        .dispatch(CHAT, HarnessId::Mock, request("hello"), Some(id.into()))
        .await
        .expect("the message is taken");
    tokio::time::timeout(Duration::from_secs(10), async {
        while core.sessions.session_status(CHAT).map(|s| s.status) != Some(SessionStatus::Errored) {
            tokio::time::sleep(Duration::from_millis(10)).await;
        }
    })
    .await
    .expect("the run ends");
}

fn entries(core: &EngineCore) -> Vec<SessionMessageEntry> {
    let chat = core.doc_host.open(CHAT).expect("the chat opens");
    chat.doc().read_entries().expect("the chat reads")
}

/// The one error a failed start leaves in the chat: its text and what it is.
fn only_error(
    entry: &SessionMessageEntry,
) -> (&str, Option<ReauthProvider>, Option<RunErrorClass>) {
    assert_eq!(entry.role, MessageRole::Assistant);
    assert_eq!(entry.status, Some(MessageStatus::Complete));
    match entry.parts.as_slice() {
        [
            MessagePart::Error {
                message,
                reauth,
                error_class,
                ..
            },
        ] => (message, *reauth, *error_class),
        parts => panic!("one error, not {parts:?}"),
    }
}

#[tokio::test]
async fn an_agent_that_cannot_start_says_why_in_the_chat() {
    let dir = tempfile::tempdir().unwrap();
    let mut core = assemble(dir.path(), || {
        HarnessError::Protocol("Graff worktree creation failed: the disk is full".into())
    });
    send(&core, "first").await;
    let seen = entries(&core);
    assert_eq!(seen.len(), 2, "the message and what became of it: {seen:?}");
    assert_eq!(seen[0].id, "first");
    // The agent's own words, and not twice.
    assert_eq!(
        only_error(&seen[1]),
        (
            "Graff worktree creation failed: the disk is full",
            None,
            None
        )
    );
    core.shutdown().await;
}

#[tokio::test]
async fn a_missing_agent_says_so_and_where_it_was_looked_for() {
    let dir = tempfile::tempdir().unwrap();
    let mut core = assemble(dir.path(), || {
        HarnessError::NotInstalled("graff (searched PATH)".into())
    });
    send(&core, "first").await;
    assert_eq!(
        only_error(&entries(&core)[1]).0,
        "The agent isn't installed on the computer running this chat: graff (searched PATH)"
    );
    core.shutdown().await;
}

#[tokio::test]
async fn a_failed_start_keeps_the_kind_its_card_offers_a_way_out_for() {
    let dir = tempfile::tempdir().unwrap();
    let mut core = assemble(dir.path(), || HarnessError::ReauthRequired {
        provider: ReauthProvider::ChatgptNew,
    });
    send(&core, "first").await;
    assert_eq!(
        only_error(&entries(&core)[1]).1,
        Some(ReauthProvider::ChatgptNew)
    );
    core.shutdown().await;

    let dir = tempfile::tempdir().unwrap();
    let mut core = assemble(dir.path(), || HarnessError::RunFailed {
        class: RunErrorClass::StallRetryRejected,
        message: "the retry was rejected".into(),
    });
    send(&core, "first").await;
    assert_eq!(
        only_error(&entries(&core)[1]),
        (
            "the retry was rejected",
            None,
            Some(RunErrorClass::StallRetryRejected)
        )
    );
    core.shutdown().await;
}
