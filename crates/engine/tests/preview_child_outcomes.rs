//! Synthetic engine-boundary regression. No provider or real app state.
use std::{path::Path, sync::Arc, time::Duration};

use async_trait::async_trait;
use futures::stream::BoxStream;
use harness_adapters::{Harness, HarnessError, RunControls};
use harness_doc::{MessagePart, MessageStatus, SessionMessageEntry, SubagentStatus};
use harness_engine::{EngineCore, EngineProfile, HarnessRegistry};
use harness_proto::{
    AgentEvent, DoneStatus, HarnessId, Model, ReasoningLevel, RunRequest, SandboxLevel,
    SteeringMode, ToolCall,
};

const CHAT: &str = "preview-child-synthetic";
const CHILD: &str = "acp2-child:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";

struct Fixture;

#[async_trait]
impl Harness for Fixture {
    fn id(&self) -> HarnessId {
        HarnessId::Mock
    }

    fn display_name(&self) -> &str {
        "Synthetic preview"
    }
    fn supports_steering(&self) -> bool {
        false
    }
    fn steering_mode(&self) -> SteeringMode {
        SteeringMode::TurnBoundary
    }
    fn reasoning_levels(&self) -> &[ReasoningLevel] {
        &[]
    }
    async fn models(&self) -> Result<Vec<Model>, HarnessError> {
        Ok(vec![])
    }

    async fn run(
        &self,
        _: RunRequest,
        _: RunControls,
    ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
        fn child(event: AgentEvent) -> AgentEvent {
            AgentEvent::Subagent {
                parent_tool_use_id: CHILD.into(),
                event: Box::new(event),
            }
        }
        fn handoff(id: &str, outgoing: bool) -> [AgentEvent; 2] {
            [
                AgentEvent::ToolCall {
                    id: id.into(),
                    call: ToolCall::AgentCommunication {
                        child_key: CHILD.into(),
                        outgoing,
                    },
                },
                AgentEvent::ToolResult {
                    id: id.into(),
                    is_error: false,
                    output: Some("Synthetic handoff".into()),
                    diff: None,
                },
            ]
        }
        let events = handoff("before", true)
            .into_iter()
            .chain([
                child(AgentEvent::TextDelta {
                    text: "Synthetic partial work".into(),
                }),
                child(AgentEvent::Done {
                    status: DoneStatus::Errored,
                    error: Some("Synthetic child failed".into()),
                    result: None,
                    session_id: None,
                }),
            ])
            .chain(handoff("after", false))
            .chain([AgentEvent::Done {
                status: DoneStatus::Completed,
                error: None,
                result: None,
                session_id: None,
            }])
            .map(Ok);
        Ok(Box::pin(futures::stream::iter(events)))
    }
}

fn assemble(path: &Path) -> EngineCore {
    let registry = Arc::new(HarnessRegistry::new());
    registry.register(Arc::new(Fixture));
    EngineCore::assemble_with_profile(
        EngineProfile::development(path, "synthetic-org", "synthetic-user"),
        registry,
        HarnessId::Mock,
        None,
    )
    .unwrap()
}

fn entries(core: &EngineCore, id: &str) -> Vec<SessionMessageEntry> {
    core.doc_host
        .open(id)
        .unwrap()
        .doc()
        .read_entries()
        .unwrap()
}

#[tokio::test]
async fn preview_failed_handoff_status_survives_reopen() {
    let dir = tempfile::tempdir().unwrap();
    let core = assemble(dir.path());
    core.sessions
        .dispatch(
            CHAT,
            HarnessId::Mock,
            RunRequest {
                turn_origin: Default::default(),
                prompt: "Synthetic work".into(),
                harness: None,
                model: None,
                reasoning: None,
                model_options: Default::default(),
                cwd: dir.path().display().to_string(),
                sandbox: SandboxLevel::ReadOnly,
                auto_approve: false,
                attachments: vec![],
                worktree: None,
                resume: None,
                prompt_quotes: Vec::new(),
            },
            Some("synthetic-request".into()),
        )
        .await
        .unwrap();
    tokio::time::timeout(Duration::from_secs(5), async {
        while !entries(&core, CHAT).iter().any(|e| {
            e.status == Some(MessageStatus::Complete) && e.parts.iter().any(|p| p.id() == "after")
        }) {
            tokio::task::yield_now().await;
        }
    })
    .await
    .expect("parent and both communication rows persisted");
    core.shutdown().await;
    drop(core);

    let core = assemble(dir.path());
    let parent = entries(&core, CHAT);
    let links: Vec<_> = parent
        .iter()
        .flat_map(|e| &e.parts)
        .filter_map(|p| match p {
            MessagePart::Tool {
                id,
                subagent_ref: Some(doc),
                subagent_status,
                call: ToolCall::AgentCommunication { .. },
                ..
            } => Some((id.as_str(), doc.as_str(), *subagent_status)),
            _ => None,
        })
        .collect();
    assert_eq!(links.len(), 2);
    assert_eq!(links[0].0, "before");
    assert_eq!(links[1].0, "after");
    assert_eq!(links[0].1, links[1].1);
    assert_eq!([links[0].2, links[1].2], [Some(SubagentStatus::Failed); 2]);
    assert!(entries(&core, links[0].1).iter().any(|entry| {
        entry.status == Some(MessageStatus::Aborted) && entry.parts.iter().any(|part| {
            matches!(part, MessagePart::Error { message, .. } if message == "Synthetic child failed")
        })
    }));
    core.shutdown().await;
}
