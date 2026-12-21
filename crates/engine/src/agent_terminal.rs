//! Local-only Graff tool → human approval → ordinary PTY. Neither the MCP
//! credential nor the relay has any method that can approve, attach or write.
use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use futures::StreamExt;
use harness_rpc::{RpcError, RpcReply};
use serde::Deserialize;
use serde_json::{Value, json};

use crate::{
    EngineError, sessions::SessionsEngine, terminals::Terminals, workspace_host::WorkspaceHost,
};

pub(crate) const PROPOSE: &str = "ProposeAgentTerminalHandoff";
const GET: &str = "GetAgentTerminalHandoff";
const APPROVE: &str = "ApproveAgentTerminalHandoff";
const SUBSCRIBE: &str = "SubscribeAgentTerminal";
const WRITE: &str = "WriteAgentTerminal";
const CLOSE: &str = "CloseAgentTerminal";
const TTL: Duration = Duration::from_secs(5 * 60);
const MAX_PENDING: usize = 32;

pub(crate) fn is_desktop_method(method: &str) -> bool {
    matches!(method, GET | APPROVE | SUBSCRIBE | WRITE | CLOSE)
}

pub(crate) struct AgentTerminals {
    sessions: SessionsEngine,
    workspace: WorkspaceHost,
    // Same PTY implementation, isolated namespace: ordinary terminal and relay
    // RPCs cannot reach these sessions even if given an ID.
    ptys: Terminals,
    state: Mutex<State>,
}

#[derive(Default)]
struct State {
    stopped: bool,
    pending: HashMap<String, Pending>,
    owners: HashMap<String, Owner>,
}

#[derive(Debug, PartialEq, Eq)]
struct Owner {
    chat: String,
    space: String,
    cwd: PathBuf,
}

struct Pending {
    id: String,
    owner: Owner,
    command: Command,
    created: Instant,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Command {
    argv: Vec<String>,
    prompt: Option<String>,
}

impl Command {
    fn valid(&self) -> bool {
        let printable = |s: &str| s.bytes().all(|b| (b' '..=b'~').contains(&b));
        !self.argv.is_empty()
            && self.argv.len() <= 32
            && self.argv.iter().map(String::len).sum::<usize>() <= 1024
            && Path::new(&self.argv[0]).is_absolute()
            && self.argv.iter().all(|s| printable(s))
            && self
                .prompt
                .as_ref()
                .is_none_or(|s| !s.trim().is_empty() && s.len() <= 128 && printable(s))
    }
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Proposal {
    chat_id: String,
    capability: String,
    command: Command,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ChatParams {
    chat_id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct ApproveParams {
    chat_id: String,
    id: String,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct TerminalParams {
    chat_id: String,
    terminal_id: String,
    after_seq: Option<u64>,
    data: Option<String>,
}

fn parse<T: serde::de::DeserializeOwned>(params: Value) -> Result<T, RpcError> {
    // Never echo malformed input, capability, or write bytes into an error.
    serde_json::from_value(params)
        .map_err(|_| RpcError::BadParams("Invalid terminal handoff parameters".into()))
}

fn failed(message: &str) -> RpcError {
    RpcError::Failed(message.into())
}

fn engine_failed(error: EngineError) -> RpcError {
    RpcError::Failed(error.to_string())
}

impl AgentTerminals {
    pub(crate) fn new(sessions: SessionsEngine, workspace: WorkspaceHost) -> Self {
        Self {
            sessions,
            workspace,
            ptys: Terminals::new(),
            state: Mutex::new(State::default()),
        }
    }

    pub(crate) fn any_open(&self) -> bool {
        self.ptys.any_open()
    }

    pub(crate) fn shutdown(&self) {
        // Coordinate with an approval already being dispatched on another IPC task.
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        state.stopped = true;
        state.pending.clear();
        state.owners.clear();
        self.ptys.shutdown();
    }

    fn owner(&self, chat_id: &str) -> Option<Owner> {
        let chat = self.workspace.chat(chat_id).ok().flatten()?;
        let space = self
            .workspace
            .space(chat.space_id.as_deref()?)
            .ok()
            .flatten()?;
        if chat.archived
            || chat.device_id != self.workspace.device_id()
            || space.device_id != chat.device_id
        {
            return None;
        }
        let root = std::fs::canonicalize(&space.path).ok()?;
        let checkout = Path::new(chat.cwd.as_deref().unwrap_or(&space.path));
        if !checkout.is_absolute() {
            return None;
        }
        let cwd = std::fs::canonicalize(checkout).ok()?;
        if !cwd.starts_with(&root) || !cwd.is_dir() || cwd.to_str()?.chars().any(char::is_control) {
            return None;
        }
        Some(Owner {
            chat: chat_id.to_owned(),
            space: space.id,
            cwd,
        })
    }

    pub(crate) fn propose(&self, params: Value) -> Result<RpcReply, RpcError> {
        let p: Proposal = parse(params)?;
        let run_cwd = self
            .sessions
            .agent_terminal_cwd(&p.chat_id, &p.capability)
            .and_then(|cwd| std::fs::canonicalize(cwd).ok())
            .ok_or_else(|| failed("Terminal handoff is not available for this runtime"))?;
        let owner = self
            .owner(&p.chat_id)
            .filter(|owner| owner.cwd == run_cwd)
            .ok_or_else(|| {
                failed("Terminal handoff requires this chat's local project checkout")
            })?;
        if !p.command.valid() {
            return Err(RpcError::BadParams("Use an absolute executable path and short, printable ASCII arguments and prompt marker".into()));
        }
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if state.stopped {
            return Err(failed("Agent terminal handoff is shutting down"));
        }
        state
            .pending
            .retain(|_, pending| pending.created.elapsed() < TTL);
        if state.pending.contains_key(&p.chat_id) || state.pending.len() >= MAX_PENDING {
            return Err(failed(
                "A terminal request is already awaiting review; wait for review or expiry",
            ));
        }
        state.pending.insert(
            p.chat_id,
            Pending {
                id: crate::new_id(),
                owner,
                command: p.command,
                created: Instant::now(),
            },
        );
        RpcReply::value(
            &json!({"status":"awaitingReview", "message":"The person can review this request in CodeGraff on this device. Nothing has started. Do not ask for terminal responses in chat."}),
        )
    }

    pub(crate) fn desktop(&self, method: &str, params: Value) -> Result<RpcReply, RpcError> {
        let mut state = self.state.lock().unwrap_or_else(PoisonError::into_inner);
        if state.stopped {
            return Err(failed("Agent terminal handoff is shutting down"));
        }
        state
            .pending
            .retain(|_, pending| pending.created.elapsed() < TTL);
        match method {
            GET => {
                let p: ChatParams = parse(params)?;
                let Some(pending) = state
                    .pending
                    .get(&p.chat_id)
                    .filter(|pending| self.owner(&p.chat_id).as_ref() == Some(&pending.owner))
                else {
                    return RpcReply::value(&Value::Null);
                };
                let command = serde_json::to_string(&pending.command.argv)
                    .map_err(|_| failed("Could not display command"))?;
                RpcReply::value(
                    &json!({"chatId":p.chat_id, "id":pending.id, "cwd":pending.owner.cwd, "command":command, "prompt":pending.command.prompt}),
                )
            }
            APPROVE => {
                let p: ApproveParams = parse(params)?;
                if !state.pending.get(&p.chat_id).is_some_and(|pending| {
                    pending.id == p.id && self.owner(&p.chat_id).as_ref() == Some(&pending.owner)
                }) {
                    return Err(failed(
                        "This terminal request expired or the project checkout changed",
                    ));
                }
                // Consume the exact reviewed proposal before spawning, even on launch failure.
                let pending = state.pending.remove(&p.chat_id).unwrap();
                #[cfg(unix)]
                {
                    let term = self
                        .ptys
                        .open_agent_command(
                            pending.owner.cwd.to_str().unwrap(),
                            &pending.command.argv,
                        )
                        .map_err(engine_failed)?;
                    state.owners.retain(|id, _| self.ptys.contains(id));
                    state.owners.insert(term.id.clone(), pending.owner);
                    RpcReply::value(&term)
                }
                #[cfg(not(unix))]
                {
                    let _ = pending;
                    Err(failed(
                        "Agent terminal handoff is not supported on this host",
                    ))
                }
            }
            SUBSCRIBE | WRITE | CLOSE => {
                let p: TerminalParams = parse(params)?;
                if !state.owners.get(&p.terminal_id).is_some_and(|owner| {
                    owner.chat == p.chat_id
                        && (method == CLOSE || self.owner(&p.chat_id).as_ref() == Some(owner))
                }) {
                    return Err(failed("Agent terminal is not available for this chat"));
                }
                if method == CLOSE {
                    state.owners.remove(&p.terminal_id);
                }
                // A slow PTY write/close must not hold up review or other sessions.
                drop(state);
                match method {
                    SUBSCRIBE => {
                        let rx = self
                            .ptys
                            .subscribe(&p.terminal_id, p.after_seq)
                            .map_err(engine_failed)?;
                        let stream = futures::stream::unfold(rx, |mut rx| async move {
                            let event = rx.recv().await?;
                            Some((serde_json::value::to_raw_value(&event).ok()?, rx))
                        });
                        Ok(RpcReply::StreamRaw(stream.boxed()))
                    }
                    WRITE => {
                        let data = p.data.ok_or_else(|| failed("Terminal input is missing"))?;
                        self.ptys
                            .write(&p.terminal_id, &data)
                            .map_err(engine_failed)?;
                        RpcReply::value(&json!({"ok":true}))
                    }
                    _ => {
                        self.ptys.close(&p.terminal_id).map_err(engine_failed)?;
                        RpcReply::value(&json!({"ok":true}))
                    }
                }
            }
            _ => Err(failed("Not a desktop terminal handoff method")),
        }
    }
}

#[cfg(all(test, unix))]
mod tests {
    use super::*;
    use crate::{
        doc_host::{DocHost, DocHostConfig},
        registry::HarnessRegistry,
        run_journal::RunJournal,
        workspace_host::WorkspaceHostConfig,
    };
    use base64::Engine as _;
    use futures::stream::BoxStream;
    use harness_adapters::{Harness, HarnessError, RunControls};
    use harness_proto::{AgentEvent, HarnessId, Model, ReasoningLevel, RunRequest, SandboxLevel};
    use harness_rpc::RpcService;
    use std::sync::Arc;
    use tokio::sync::mpsc;

    struct RuntimeFixture(mpsc::UnboundedSender<Option<String>>);

    #[async_trait::async_trait]
    impl Harness for RuntimeFixture {
        fn id(&self) -> HarnessId {
            HarnessId::Graff
        }
        fn display_name(&self) -> &str {
            "synthetic runtime"
        }
        fn supports_steering(&self) -> bool {
            false
        }
        fn steering_mode(&self) -> harness_proto::SteeringMode {
            harness_proto::SteeringMode::TurnBoundary
        }
        fn reasoning_levels(&self) -> &[ReasoningLevel] {
            &[]
        }
        async fn models(&self) -> Result<Vec<Model>, HarnessError> {
            Ok(Vec::new())
        }
        async fn run(
            &self,
            _: RunRequest,
            controls: RunControls,
        ) -> Result<BoxStream<'static, Result<AgentEvent, HarnessError>>, HarnessError> {
            self.0
                .send(controls.origin.unwrap().agent_terminal_token)
                .unwrap();
            Ok(futures::stream::pending().boxed())
        }
    }

    struct Disconnected;
    #[async_trait::async_trait]
    impl RpcService for Disconnected {
        async fn handle(&self, _: &str, _: Value) -> Result<RpcReply, RpcError> {
            Err(failed("Not available on this surface"))
        }
    }

    #[tokio::test]
    async fn open_agent_pty_blocks_background_restart_even_without_a_running_session() {
        let dir = tempfile::tempdir().unwrap();
        let registry = Arc::new(HarnessRegistry::new());
        let sessions = SessionsEngine::new(
            "local".into(),
            Arc::new(RunJournal::open(dir.path().join("journal")).unwrap()),
            registry.clone(),
        );
        let workspace = WorkspaceHost::open(
            Arc::new(harness_sync::DocsStore::open(dir.path().join("store")).unwrap()),
            WorkspaceHostConfig {
                device_id: "local".into(),
                device_name: "Synthetic".into(),
                platform: "test".into(),
                org_id: "synthetic-org".into(),
                user_id: "synthetic-user".into(),
                edge: None,
            },
        )
        .unwrap();
        let agent = Arc::new(AgentTerminals::new(sessions.clone(), workspace.clone()));
        let idle = crate::update_quiescence(
            sessions,
            Terminals::new(),
            crate::harness_updates::HarnessUpdateCoordinator::new(dir.path(), registry),
            Some(agent.clone()),
        );
        assert!(idle());
        agent
            .ptys
            .open_agent_command(dir.path().to_str().unwrap(), &["/bin/cat".into()])
            .unwrap();
        let idle_while_open = idle();
        agent.shutdown();
        workspace.shutdown();
        assert!(!idle_while_open, "an update would kill the agent terminal");
        assert!(idle());
    }

    #[tokio::test]
    async fn agent_terminal_handoff_requires_local_approval_and_keeps_input_in_its_pty() {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().to_str().unwrap();
        let (cap_tx, mut cap_rx) = mpsc::unbounded_channel();
        let registry = Arc::new(HarnessRegistry::new());
        registry.register(Arc::new(RuntimeFixture(cap_tx)));
        let sessions = SessionsEngine::new(
            "local".into(),
            Arc::new(RunJournal::open(dir.path().join("journal")).unwrap()),
            registry,
        );
        let store = Arc::new(harness_sync::DocsStore::open(dir.path().join("store")).unwrap());
        let workspace = WorkspaceHost::open(
            store.clone(),
            WorkspaceHostConfig {
                device_id: "local".into(),
                device_name: "Synthetic".into(),
                platform: "test".into(),
                org_id: "synthetic-org".into(),
                user_id: "synthetic-user".into(),
                edge: None,
            },
        )
        .unwrap();
        let docs = DocHost::new(
            store,
            DocHostConfig {
                device_id: "local".into(),
                default_harness: HarnessId::Graff,
                edge: None,
            },
        );
        docs.set_workspace(workspace.clone());
        docs.set_sessions(sessions.clone());
        sessions.set_doc_host(docs.clone());
        sessions.enable_agent_terminals();
        workspace
            .create_space("project", "local", root, None, false)
            .unwrap();
        workspace
            .create_chat("chat", Some("project"), None, None, None)
            .unwrap();
        workspace
            .create_chat("other", Some("project"), None, None, None)
            .unwrap();
        let backend = Arc::new(AgentTerminals::new(sessions.clone(), workspace.clone()));
        let (stop_tx, _) = mpsc::unbounded_channel();
        let admin = crate::HeadlessRpc {
            inner: Arc::new(Disconnected),
            stop_tx,
            update_quiescent: Arc::new(|| true),
            agent_terminals: Some(backend.clone()),
            terminals: Terminals::new(),
        };
        let mcp = crate::rpc::McpScopedRpc::new(Arc::new(Disconnected))
            .with_agent_terminals(Some(backend.clone()));
        let relay = crate::rpc::RemoteRelayRpc::new(Arc::new(Disconnected), "local");
        let request = |sandbox| RunRequest {
            prompt: "Synthetic test".into(),
            cwd: root.into(),
            sandbox,
            ..serde_json::from_value(
                json!({"prompt":"unused","cwd":"/unused","sandbox":"read-only"}),
            )
            .unwrap()
        };
        sessions
            .registry()
            .set_autonomy(harness_proto::Autonomy::ReadOnly);
        sessions
            .dispatch(
                "other",
                HarnessId::Graff,
                request(SandboxLevel::ReadOnly),
                None,
            )
            .await
            .unwrap();
        assert!(
            tokio::time::timeout(Duration::from_secs(3), cap_rx.recv())
                .await
                .unwrap()
                .unwrap()
                .is_none()
        );
        sessions
            .registry()
            .set_autonomy(harness_proto::Autonomy::FullAccess);
        sessions
            .dispatch(
                "chat",
                HarnessId::Graff,
                request(SandboxLevel::DangerFullAccess),
                None,
            )
            .await
            .unwrap();
        let capability = tokio::time::timeout(Duration::from_secs(3), cap_rx.recv())
            .await
            .unwrap()
            .unwrap()
            .unwrap();
        let argv = [
            "/bin/sh",
            "-c",
            "test -z \"$HARNESS_IPC_TOKEN$HARNESS_AGENT_TERMINAL_TOKEN\" || exit 7; stty -echo; printf 'Synthetic prompt: '; IFS= read -r answer; test \"$answer\" = sample && printf '\\naccepted\\n'",
        ];
        let proposal = |chat, token: &str| json!({"chatId":chat,"capability":token,"command":{"argv":argv,"prompt":"Synthetic prompt: "}});
        let chat = json!({"chatId":"chat"});
        assert!(
            mcp.handle(PROPOSE, proposal("other", &capability))
                .await
                .is_err()
        );
        assert!(
            mcp.handle(PROPOSE, proposal("chat", "bogus"))
                .await
                .is_err()
        );
        assert!(
            mcp.handle(PROPOSE, {
                let mut p = proposal("chat", &capability);
                p["command"]["terminalId"] = json!("external");
                p
            })
            .await
            .is_err()
        );
        assert!(
            admin
                .handle(PROPOSE, proposal("chat", &capability))
                .await
                .is_err()
        );
        assert!(
            relay
                .handle(PROPOSE, proposal("chat", &capability))
                .await
                .is_err()
        );
        let reply = mcp
            .handle(PROPOSE, proposal("chat", &capability))
            .await
            .unwrap()
            .into_value()
            .unwrap();
        assert_eq!(reply["status"], "awaitingReview");
        assert!(reply.get("terminalId").is_none());
        assert!(!backend.any_open());
        assert!(
            admin
                .handle(GET, json!({"chatId":"other"}))
                .await
                .unwrap()
                .into_value()
                .unwrap()
                .is_null()
        );
        let pending = admin.handle(GET, chat).await.unwrap().into_value().unwrap();
        assert_eq!(pending["command"], serde_json::to_string(&argv).unwrap());
        let approve = json!({"chatId":"chat","id":pending["id"]});
        assert!(mcp.handle(APPROVE, approve.clone()).await.is_err());
        assert!(relay.handle(APPROVE, approve.clone()).await.is_err());
        assert!(
            admin
                .handle(APPROVE, json!({"chatId":"other","id":pending["id"]}))
                .await
                .is_err()
        );
        let child = dir.path().join("another-checkout");
        std::fs::create_dir(&child).unwrap();
        workspace
            .set_chat_cwd("chat", child.to_str().unwrap())
            .unwrap();
        assert!(admin.handle(APPROVE, approve.clone()).await.is_err());
        workspace.set_chat_cwd("chat", root).unwrap();
        let terminal = admin
            .handle(APPROVE, approve.clone())
            .await
            .unwrap()
            .into_value()
            .unwrap();
        assert!(admin.handle(APPROVE, approve).await.is_err());
        let attach = json!({"chatId":"chat","terminalId":terminal["id"]});
        assert!(mcp.handle(SUBSCRIBE, attach.clone()).await.is_err());
        assert!(relay.handle(SUBSCRIBE, attach.clone()).await.is_err());
        assert!(
            admin
                .terminals
                .subscribe(terminal["id"].as_str().unwrap(), None)
                .is_err()
        );
        assert!(
            admin
                .handle(
                    SUBSCRIBE,
                    json!({"chatId":"other","terminalId":terminal["id"]})
                )
                .await
                .is_err()
        );
        let mut events = admin
            .handle(SUBSCRIBE, attach.clone())
            .await
            .unwrap()
            .into_stream()
            .unwrap();
        let mut input = attach.clone();
        input["data"] = json!(base64::engine::general_purpose::STANDARD.encode(b"sample\r"));
        assert!(mcp.handle(WRITE, input.clone()).await.is_err());
        assert!(relay.handle(WRITE, input.clone()).await.is_err());
        let mut output = String::new();
        tokio::time::timeout(Duration::from_secs(5), async {
            let mut answered = false;
            while let Some(event) = events.next().await {
                if event["type"] == "exit" {
                    assert_eq!(event["exitCode"], 0);
                    assert!(answered && output.contains("accepted") && !output.contains("sample"));
                    return;
                }
                let bytes = base64::engine::general_purpose::STANDARD
                    .decode(event["data"].as_str().unwrap())
                    .unwrap();
                output.push_str(&String::from_utf8_lossy(&bytes));
                if !answered && output.contains("Synthetic prompt: ") {
                    answered = true;
                    admin.handle(WRITE, input.clone()).await.unwrap();
                }
            }
            panic!("terminal stream ended without an exit event");
        })
        .await
        .unwrap();
        admin.handle(CLOSE, attach).await.unwrap();
        assert!(!backend.any_open());
        sessions.clear_doc_host();
        docs.shutdown_workers().await;
        workspace.shutdown();
    }
}
