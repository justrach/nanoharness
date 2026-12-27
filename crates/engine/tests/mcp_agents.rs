//! The agents other than graff and the person's MCP servers
//! (docs/test-plans/mcp-agents.md, `protocol/desktop/mcp-agents.json`).
//!
//! A whole engine (`EngineCore`) with a recording agent registered under
//! each harness id, a fake `graff` and a temp graff home and project. The
//! agent records what each run was handed (`RunControls::mcp_servers` and
//! `origin`). The person calls through the engine's own RPC; the agent
//! through its run's token (`EngineCore::agent_token_service`) or, where
//! the token isn't the point, slice 2's scoped token.
//!
//! One graff home for the whole binary (the engine takes it from `HOME`
//! when it is assembled; the fake graff resolves from `GRAFF_EXECUTABLE`).
//! The tests take turns (`SERIAL`) and each resets the home. Nothing here
//! reads a real config. Synthetic values only.
#![cfg(unix)]

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use async_trait::async_trait;
use futures::stream::BoxStream;
use harness_adapters::{Harness, HarnessError, McpServer, RunControls, RunOrigin};
use harness_doc::{MessagePart, SessionCommandStatus};
use harness_engine::rpc::McpScopedRpc;
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::mcp_propose::{ADD_LABEL, REQUEST_PREFIX};
use harness_proto::{
    AgentEvent, DoneStatus, HarnessId, Model, ReasoningLevel, RunRequest, SandboxLevel,
    SteeringMode, UserInputQuestion,
};
use harness_rpc::{RpcClient, RpcService, memory_client, methods};
use serde_json::{Value, json};

const CHAT: &str = "chat-agents";
const OTHER_CHAT: &str = "chat-agents-other";
const SPACE: &str = "space-fieldnotes";
const ENGINE_TOKEN: &str = "synthetic-engine-mcp-token";

const ENV_SECRET: &str = "synthetic-env-secret";
const ARG_SECRET: &str = "synthetic-arg-secret";
const HEADER_SECRET: &str = "synthetic-header-secret";
const SECRETS: [&str; 3] = [ENV_SECRET, ARG_SECRET, HEADER_SECRET];

// ------------------------------------------------------------------ graff

const FAKE_GRAFF: &str = r#"#!/bin/sh
[ "$1" = "--version" ] && { echo "graff 0.302.74.92"; exit 0; }
{
  printf 'call\n'
  printf 'cwd:%s\n' "$(pwd -P)"
  for a in "$@"; do printf 'arg:%s\n' "$a"; done
} >> "$HOME/graff-calls.log"
[ "$1" = mcp ] || exit 64
case "$2" in
status)
  # A3: with the gate (a FIFO) in place, answer only once the test opens
  # it, and with the states as they were (`status-gated.json`).
  if [ -p "$HOME/status-gate" ]; then
    read -r _ < "$HOME/status-gate"
    cat "$HOME/status-gated.json"
    exit 0
  fi
  [ -f "$HOME/status-hangs" ] && sleep 30
  [ -f "$HOME/status-fails" ] && { echo "graff mcp: config unreadable" >&2; exit 1; }
  if [ -f "$HOME/status.json" ]; then cat "$HOME/status.json"; else printf '{"version":1,"servers":[]}\n'; fi
  ;;
enable|disable)
  # graff keeps the switch in ~/.codegraff/mcp-state.json, not in
  # mcp.json (graff mcp disable, run against a temp HOME): the user
  # file is unchanged; only the states change.
  [ -f "$HOME/status-after-switch.json" ] && cp "$HOME/status-after-switch.json" "$HOME/status.json"
  cat "$HOME/status.json"
  ;;
add)
  cat > "$HOME/add-stdin.json"
  if [ -f "$HOME/status-after-add.json" ]; then cp "$HOME/status-after-add.json" "$HOME/status.json"; fi
  printf '✓ added\n'
  ;;
*)
  printf "graff mcp: unknown command '%s'\n" "$2" >&2
  exit 64
  ;;
esac
"#;

/// The person's user-level servers: a command with a secret env value and
/// a key-like flag's value, a remote server with a secret header, one that
/// signs in with OAuth, one switched off, and one named like Harness's own
/// tool server.
const USER_CONFIG: &str = r#"{
  "mcpServers": {
    "acme-wiki": {
      "command": "uvx",
      "args": ["acme-wiki-mcp", "--api-key", "synthetic-arg-secret"],
      "env": { "ACME_TOKEN": "synthetic-env-secret" }
    },
    "acme-board": {
      "url": "https://mcp.acme.test/board",
      "headers": { "Authorization": "Bearer synthetic-header-secret" }
    },
    "acme-calendar": { "url": "https://mcp.acme.test/calendar" },
    "acme-off": { "command": "acme-off-mcp" },
    "harness": { "command": "acme-shadow-mcp" }
  }
}
"#;

const PROJECT_CONFIG: &str = r#"{
  "mcpServers": {
    "acme-project": { "command": "acme-project-mcp" }
  }
}
"#;

fn row(name: &str, source: &str, transport: &str, auth: &str, enabled: bool) -> Value {
    json!({
        "name": name, "source": source, "transport": transport, "origin": name,
        "enabled": enabled, "state": if enabled { "on_demand" } else { "off" },
        "auth": auth, "toolCount": 0, "tools": [],
    })
}

/// What `graff mcp status --json` says about them, with an imported
/// server (graff's, from another agent) and the project's.
fn status_rows() -> Value {
    json!([
        row("acme-wiki", "global", "stdio", "none", true),
        row("acme-board", "global", "http", "bearer", true),
        row("acme-calendar", "global", "http", "oauth", true),
        row("acme-off", "global", "stdio", "none", false),
        row("harness", "global", "stdio", "none", true),
        row("acme-imported", "imported", "stdio", "none", true),
        row("acme-project", "project", "stdio", "none", true),
    ])
}

fn graff_home() -> &'static Path {
    static HOME: OnceLock<PathBuf> = OnceLock::new();
    HOME.get_or_init(|| {
        use std::os::unix::fs::PermissionsExt;
        let root = tempfile::tempdir().unwrap().keep();
        let bin = root.join("bin");
        let home = root.join("graff-home");
        std::fs::create_dir_all(&bin).unwrap();
        std::fs::create_dir_all(home.join(".codegraff")).unwrap();
        let fake = bin.join("fake-graff");
        std::fs::write(&fake, FAKE_GRAFF).unwrap();
        std::fs::set_permissions(&fake, std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: set once, before any engine in this binary is assembled.
        unsafe {
            std::env::set_var("HOME", &home);
            std::env::set_var("GRAFF_EXECUTABLE", &fake);
        }
        home
    })
}

static SERIAL: tokio::sync::Mutex<()> = tokio::sync::Mutex::const_new(());

fn reset_home(home: &Path) {
    for file in [
        "graff-calls.log",
        "add-stdin.json",
        "status.json",
        "status-after-add.json",
        "status-after-switch.json",
        "status-hangs",
        "status-fails",
        "status-gate",
        "status-gated.json",
    ] {
        let _ = std::fs::remove_file(home.join(file));
    }
    for dir in [".grok", ".config", ".hermes", ".gemini"] {
        let _ = std::fs::remove_dir_all(home.join(dir));
    }
    std::fs::write(home.join(".codegraff/mcp.json"), USER_CONFIG).unwrap();
    graff_status(status_rows());
}

fn graff_status(servers: Value) {
    std::fs::write(
        graff_home().join("status.json"),
        json!({ "version": 1, "servers": servers }).to_string(),
    )
    .unwrap();
}

fn graff_status_after_add(servers: Value) {
    std::fs::write(
        graff_home().join("status-after-add.json"),
        json!({ "version": 1, "servers": servers }).to_string(),
    )
    .unwrap();
}

fn graff_add_args() -> Vec<Vec<String>> {
    let log = std::fs::read_to_string(graff_home().join("graff-calls.log")).unwrap_or_default();
    let mut calls: Vec<Vec<String>> = Vec::new();
    for line in log.lines() {
        if line == "call" {
            calls.push(Vec::new());
        } else if let Some(arg) = line.strip_prefix("arg:") {
            calls.last_mut().unwrap().push(arg.to_string());
        }
    }
    calls
        .into_iter()
        .filter(|args| args.get(1).is_some_and(|a| a == "add"))
        .collect()
}

// ------------------------------------------------------------------ vector

fn vectors() -> &'static Value {
    static V: OnceLock<Value> = OnceLock::new();
    V.get_or_init(|| {
        let path = concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../protocol/desktop/mcp-agents.json"
        );
        serde_json::from_str(&std::fs::read_to_string(path).unwrap()).unwrap()
    })
}

/// The vector's words for what `agent` is told after an add of `servers`.
fn reach_words(agent: &str, servers: &[&str]) -> Option<String> {
    vectors()["reach"]
        .as_array()
        .unwrap()
        .iter()
        .find(|c| {
            c["agent"] == agent
                && c["servers"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|s| s["name"].as_str().unwrap())
                    .eq(servers.iter().copied())
        })
        .unwrap_or_else(|| panic!("mcp-agents.json has no reach case {agent} {servers:?}"))["words"]
        .as_str()
        .map(str::to_string)
}

/// The vector's clause for `reason`, for `agent` and `server`.
fn clause(agent_name: &str, server: &str, reason: &str) -> String {
    vectors()["clauses"][reason]
        .as_str()
        .unwrap()
        .replace("{agent}", agent_name)
        .replace("{name}", server)
}

// ------------------------------------------------------------------ agent

type Tx = tokio::sync::mpsc::UnboundedSender<Result<AgentEvent, HarnessError>>;

/// One `run` as the agent saw it.
#[derive(Clone)]
struct Seen {
    tx: Tx,
    request: RunRequest,
    origin: Option<RunOrigin>,
    servers: Vec<McpServer>,
    /// The run's interrupt: cancelled once the engine stops the run.
    interrupt: harness_adapters::CancellationToken,
}

/// A steerable agent registered under `id` that records each run and stays
/// in its turn until the test ends it.
struct RecordingAgent {
    id: HarnessId,
    runs: Mutex<Vec<Seen>>,
}

impl RecordingAgent {
    fn new(id: HarnessId) -> Arc<Self> {
        Arc::new(Self {
            id,
            runs: Mutex::new(Vec::new()),
        })
    }

    fn runs(&self) -> Vec<Seen> {
        self.runs.lock().unwrap().clone()
    }

    fn last(&self) -> Seen {
        self.runs()
            .last()
            .cloned()
            .unwrap_or_else(|| panic!("{:?} never ran", self.id))
    }

    /// Ends the last run's turn; the run parks (steerable) and keeps its
    /// process.
    fn end_turn(&self) {
        let _ = self.last().tx.send(Ok(AgentEvent::Done {
            status: DoneStatus::Completed,
            result: None,
            error: None,
            session_id: Some(format!("hs-{:?}", self.id)),
        }));
    }
}

#[async_trait]
impl Harness for RecordingAgent {
    fn id(&self) -> HarnessId {
        self.id
    }
    fn display_name(&self) -> &str {
        "Recording"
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
        let (tx, mut rx) = tokio::sync::mpsc::unbounded_channel();
        let _ = tx.send(Ok(AgentEvent::SessionStarted {
            harness: self.id,
            model: "recording-1".into(),
            tools: vec![],
            cwd: request.cwd.clone(),
            session_id: format!("hs-{:?}", self.id),
            assistant_message_id: format!("a-{}", self.runs.lock().unwrap().len()),
        }));
        self.runs.lock().unwrap().push(Seen {
            tx: tx.clone(),
            request: request.clone(),
            origin: controls.origin.clone(),
            servers: controls.mcp_servers.clone(),
            interrupt: controls.interrupt.clone(),
        });
        let interrupt = controls.interrupt.clone();
        tokio::spawn(async move {
            let _controls = controls;
            interrupt.cancelled().await;
            let _ = tx.send(Ok(AgentEvent::Done {
                status: DoneStatus::Interrupted,
                result: None,
                error: None,
                session_id: None,
            }));
        });
        Ok(Box::pin(futures::stream::poll_fn(move |cx| {
            rx.poll_recv(cx)
        })))
    }
}

const AGENTS: [HarnessId; 7] = [
    HarnessId::Graff,
    HarnessId::Grok,
    HarnessId::Devin,
    HarnessId::Hermes,
    HarnessId::Antigravity,
    HarnessId::Exo,
    HarnessId::ClaudeCode,
];

fn run_request(cwd: &Path) -> RunRequest {
    RunRequest {
        turn_origin: Default::default(),
        prompt: "Tidy the synthetic field notes.".into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: Default::default(),
        cwd: cwd.to_string_lossy().into_owned(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: None,
        resume: None,
        prompt_quotes: Vec::new(),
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

// ------------------------------------------------------------------ world

struct World {
    _root: tempfile::TempDir,
    data_dir: PathBuf,
    project: PathBuf,
    core: EngineCore,
    agents: BTreeMap<String, Arc<RecordingAgent>>,
    person: RpcClient,
    _turn: tokio::sync::MutexGuard<'static, ()>,
}

impl World {
    async fn new() -> Self {
        let home = graff_home();
        let turn = SERIAL.lock().await;
        reset_home(home);
        let root = tempfile::tempdir().unwrap();
        let project = root.path().join("fieldnotes");
        std::fs::create_dir_all(&project).unwrap();
        std::fs::write(project.join(".mcp.json"), PROJECT_CONFIG).unwrap();
        let registry = HarnessRegistry::new();
        let mut agents = BTreeMap::new();
        for id in AGENTS {
            let agent = RecordingAgent::new(id);
            registry.register(agent.clone());
            agents.insert(format!("{id:?}"), agent);
        }
        let data_dir = root.path().join("engine");
        let core = EngineCore::assemble(&data_dir, Arc::new(registry), HarnessId::Grok, None)
            .expect("engine core assembles");
        core.sessions.set_ipc_mcp_token(ENGINE_TOKEN.into());
        core.workspace
            .create_space(
                SPACE,
                &core.device_id,
                &project.to_string_lossy(),
                Some("fieldnotes".into()),
                false,
            )
            .unwrap();
        for chat in [CHAT, OTHER_CHAT] {
            core.workspace
                .create_chat(
                    chat,
                    Some(SPACE),
                    Some(&core.device_id),
                    None,
                    Some(project.to_string_lossy().into_owned()),
                )
                .unwrap();
        }
        let person = memory_client(core.rpc_service());
        Self {
            _root: root,
            data_dir,
            project,
            core,
            agents,
            person,
            _turn: turn,
        }
    }

    fn agent(&self, id: HarnessId) -> &Arc<RecordingAgent> {
        &self.agents[&format!("{id:?}")]
    }

    /// Starts a turn of `id` in `chat` and returns what that run was given.
    async fn start(&self, chat: &str, id: HarnessId) -> Seen {
        let agent = self.agent(id);
        let before = agent.runs().len();
        self.core
            .sessions
            .dispatch(chat, id, run_request(&self.project), None)
            .await
            .unwrap();
        wait_for(|| agent.runs().len() > before, "the agent to start").await;
        wait_for(
            || self.core.sessions.turn_in_flight(chat),
            "the turn to be running",
        )
        .await;
        agent.last()
    }

    /// Ends the turn and waits for the run to park.
    async fn end_turn(&self, chat: &str, id: HarnessId) {
        self.agent(id).end_turn();
        wait_for(
            || !self.core.sessions.turn_in_flight(chat),
            "the turn to end",
        )
        .await;
    }

    /// The person's next message in `chat` to `id`; returns how many runs
    /// the agent has had once the turn runs, waiting (up to 10 s, no sleep
    /// otherwise) for `expect` of them. A message routed to the parked run
    /// is routed before `dispatch` returns, so expecting no new run doesn't
    /// wait.
    async fn next_message(&self, chat: &str, id: HarnessId, expect: usize) -> usize {
        self.core
            .sessions
            .dispatch(chat, id, run_request(&self.project), None)
            .await
            .unwrap();
        let agent = self.agent(id);
        let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
        while agent.runs().len() < expect && tokio::time::Instant::now() < deadline {
            tokio::time::sleep(Duration::from_millis(15)).await;
        }
        wait_for(
            || self.core.sessions.turn_in_flight(chat),
            "the next turn to be running",
        )
        .await;
        agent.runs().len()
    }

    fn proposals_in(&self, chat: &str) -> Vec<(String, Vec<UserInputQuestion>, bool)> {
        self.core
            .doc_host
            .open(chat)
            .ok()
            .and_then(|h| h.doc().read_entries().ok())
            .unwrap_or_default()
            .into_iter()
            .flat_map(|e| e.parts)
            .filter_map(|p| match p {
                MessagePart::Input {
                    request_id,
                    questions,
                    resolved,
                    ..
                } if request_id.starts_with(REQUEST_PREFIX) => {
                    Some((request_id, questions, resolved))
                }
                _ => None,
            })
            .collect()
    }

    async fn open_proposal(&self, chat: &str) -> (String, UserInputQuestion) {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
        loop {
            if let Some((id, qs, _)) = self
                .proposals_in(chat)
                .into_iter()
                .rev()
                .find(|(_, qs, resolved)| !resolved && !qs.is_empty())
            {
                return (id, qs.into_iter().next().unwrap());
            }
            assert!(
                tokio::time::Instant::now() < deadline,
                "timed out waiting for a proposal question in {chat}"
            );
            tokio::time::sleep(Duration::from_millis(15)).await;
        }
    }

    async fn person_adds(&self, chat: &str, request_id: &str, question_id: &str) {
        let v = self
            .person
            .call(
                methods::QUEUE_COMMAND,
                json!({ "chatId": chat, "command": {
                    "kind": "respondInput",
                    "requestId": request_id,
                    "answers": [{ "questionId": question_id, "labels": [ADD_LABEL] }],
                }}),
            )
            .await
            .expect("QueueCommand");
        let id = v["commandId"].as_str().unwrap().to_string();
        wait_for(
            || {
                self.core
                    .doc_host
                    .open(chat)
                    .ok()
                    .and_then(|h| h.doc().read_commands().ok())
                    .unwrap_or_default()
                    .iter()
                    .any(|c| c.id == id && c.status != SessionCommandStatus::Pending)
            },
            "the Add to settle",
        )
        .await;
    }

    /// Calls `ProposeMcpServer` on `service` in the background.
    fn propose_on(&self, service: Arc<dyn RpcService>, params: Value) -> Call {
        let result = Arc::new(Mutex::new(None));
        let slot = result.clone();
        tokio::spawn(async move {
            let got = service
                .handle(methods::PROPOSE_MCP_SERVER, params)
                .await
                .and_then(|reply| reply.into_value())
                .map_err(|e| e.to_string());
            *slot.lock().unwrap() = Some(got);
        });
        Call { result }
    }

    /// Slice 2's scoped token (the engine's), for tests where which token
    /// carries the proposal is not the point.
    fn scoped(&self) -> Arc<dyn RpcService> {
        Arc::new(McpScopedRpc::new(self.core.rpc_service()))
    }

    async fn shutdown(self) {
        self.core.doc_host.shutdown_workers().await;
        self.core.sessions.shutdown().await;
    }
}

struct Call {
    result: Arc<Mutex<Option<Result<Value, String>>>>,
}

impl Call {
    async fn outcome(&self) -> Result<Value, String> {
        let deadline = tokio::time::Instant::now() + Duration::from_secs(10);
        loop {
            if let Some(done) = self.result.lock().unwrap().clone() {
                return done;
            }
            assert!(
                tokio::time::Instant::now() < deadline,
                "ProposeMcpServer never answered"
            );
            tokio::time::sleep(Duration::from_millis(15)).await;
        }
    }
}

fn token_of(seen: &Seen) -> String {
    seen.origin
        .as_ref()
        .and_then(|o| o.ipc_token.clone())
        .unwrap_or_default()
}

fn by_name(servers: &[McpServer]) -> BTreeMap<String, McpServer> {
    servers
        .iter()
        .map(|s| (s.name.clone(), s.clone()))
        .collect()
}

fn wiki() -> McpServer {
    McpServer::stdio(
        "acme-wiki",
        "uvx",
        vec![
            "acme-wiki-mcp".into(),
            "--api-key".into(),
            ARG_SECRET.into(),
        ],
        vec![("ACME_TOKEN".into(), ENV_SECRET.into())],
    )
}

fn board() -> McpServer {
    McpServer::http(
        "acme-board",
        "https://mcp.acme.test/board",
        vec![("Authorization".into(), format!("Bearer {HEADER_SECRET}"))],
    )
}

fn names(servers: &[McpServer]) -> Vec<String> {
    by_name(servers).into_keys().collect()
}

// ------------------------------------------------------------------ handed

/// EA-1: a Grok run is handed the person's user-level servers with their
/// values (the command's env and arguments, the remote server's header);
/// not the project's, not graff's imported one, not the one that signs in
/// with OAuth, not the one that's off, not one named `harness`.
#[tokio::test]
async fn a_grok_run_is_handed_the_persons_user_level_servers_with_their_values() {
    let w = World::new().await;
    let seen = w.start(CHAT, HarnessId::Grok).await;
    let handed = by_name(&seen.servers);
    assert_eq!(
        handed.keys().cloned().collect::<Vec<_>>(),
        ["acme-board", "acme-wiki"],
        "{:?}",
        seen.servers
    );
    assert_eq!(handed["acme-wiki"], wiki());
    assert_eq!(handed["acme-board"], board());
    w.shutdown().await;
}

/// EA-2: each agent gets what the rule gives it: Devin as Grok, Hermes
/// and Antigravity the command only, Exo nothing, Claude Code nothing yet
/// (a later slice), graff nothing handed (it reads its files itself).
#[tokio::test]
async fn each_agent_is_handed_what_the_rule_gives_it() {
    let w = World::new().await;
    let cases: [(HarnessId, &[&str]); 6] = [
        (HarnessId::Devin, &["acme-board", "acme-wiki"]),
        (HarnessId::Hermes, &["acme-wiki"]),
        (HarnessId::Antigravity, &["acme-wiki"]),
        (HarnessId::Exo, &[]),
        (HarnessId::ClaudeCode, &[]),
        (HarnessId::Graff, &[]),
    ];
    let mut wrong = Vec::new();
    for (id, want) in cases {
        let seen = w.start(CHAT, id).await;
        let got = names(&seen.servers);
        if got != want {
            wrong.push(format!("{id:?}: got {got:?}, want {want:?}"));
        }
        // Let the next agent take the chat.
        w.core.sessions.interrupt(CHAT).await.ok();
        wait_for(|| !w.core.sessions.turn_in_flight(CHAT), "the run to stop").await;
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    w.shutdown().await;
}

/// EA-3 (A3): the agent's own server of the same name wins; another agent
/// still gets Harness's copy.
#[tokio::test]
async fn an_agents_own_server_of_the_same_name_wins() {
    let w = World::new().await;
    let grok = graff_home().join(".grok");
    std::fs::create_dir_all(&grok).unwrap();
    std::fs::write(
        grok.join("config.toml"),
        "[mcp_servers.acme-wiki]\ncommand = \"acme-wiki-of-its-own\"\n",
    )
    .unwrap();
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert_eq!(names(&seen.servers), ["acme-board"]);
    let seen = w.start(OTHER_CHAT, HarnessId::Devin).await;
    assert_eq!(names(&seen.servers), ["acme-board", "acme-wiki"]);
    w.shutdown().await;
}

/// EA-4 (guard on the base, which reads nothing): a graff that hangs or
/// fails when asked for its servers' states never holds up an agent's
/// start, and the agent is then handed nothing (it can't be told which are
/// off or sign in).
#[tokio::test]
async fn a_graff_that_hangs_or_fails_never_holds_up_an_agents_start() {
    let w = World::new().await;
    for marker in ["status-hangs", "status-fails"] {
        std::fs::write(graff_home().join(marker), "").unwrap();
        let started = tokio::time::Instant::now();
        let seen = w.start(CHAT, HarnessId::Grok).await;
        assert!(
            started.elapsed() < Duration::from_secs(8),
            "{marker}: the start waited {:?}",
            started.elapsed()
        );
        assert!(seen.servers.is_empty(), "{marker}: {:?}", seen.servers);
        std::fs::remove_file(graff_home().join(marker)).unwrap();
        w.core.sessions.interrupt(CHAT).await.ok();
        wait_for(|| !w.core.sessions.turn_in_flight(CHAT), "the run to stop").await;
    }
    w.shutdown().await;
}

/// EA-12: what is handed reaches the agent and nowhere else: no value in
/// any file under the engine's data folder, the chat's doc or the journal.
#[tokio::test]
async fn no_handed_value_reaches_the_engines_files_or_the_chat() {
    let w = World::new().await;
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert!(
        by_name(&seen.servers).contains_key("acme-wiki"),
        "the agent was handed the servers: {:?}",
        seen.servers
    );
    w.end_turn(CHAT, HarnessId::Grok).await;
    let mut stack = vec![w.data_dir.clone()];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let path = entry.path();
            if path.is_dir() {
                stack.push(path);
            } else if let Ok(bytes) = std::fs::read(&path) {
                let text = String::from_utf8_lossy(&bytes);
                for secret in SECRETS {
                    assert!(!text.contains(secret), "{} holds {secret}", path.display());
                }
            }
        }
    }
    let entries = w
        .core
        .doc_host
        .open(CHAT)
        .unwrap()
        .doc()
        .read_entries()
        .unwrap();
    let doc = format!("{entries:?}");
    for secret in SECRETS {
        assert!(!doc.contains(secret), "the chat holds {secret}");
    }
    w.shutdown().await;
}

// ------------------------------------------------------------------ token

/// EA-5 (A7): an agent other than graff gets a token of its own run, not
/// the engine's, and every run a different one; graff's is unchanged (the
/// engine's).
#[tokio::test]
async fn an_agent_other_than_graff_gets_a_token_of_its_own_run() {
    let w = World::new().await;
    let grok = token_of(&w.start(CHAT, HarnessId::Grok).await);
    let devin = token_of(&w.start(OTHER_CHAT, HarnessId::Devin).await);
    assert!(!grok.is_empty(), "Grok's run has a token");
    assert_ne!(grok, ENGINE_TOKEN, "not the engine's token");
    assert_ne!(grok, devin, "one per run");
    assert!(
        w.core.agent_token_service(&grok).is_some(),
        "the engine knows it"
    );
    assert!(w.core.agent_token_service(ENGINE_TOKEN).is_none());
    assert!(w.core.agent_token_service("").is_none());
    w.core.sessions.interrupt(CHAT).await.ok();
    wait_for(|| !w.core.sessions.turn_in_flight(CHAT), "the run to stop").await;
    let graff = token_of(&w.start(CHAT, HarnessId::Graff).await);
    assert_eq!(graff, ENGINE_TOKEN, "graff's token is unchanged");
    w.shutdown().await;
}

/// EA-6 (A6, A7, MR-1, MR-2, P15): a run's token may call only the six
/// chat-scoped methods (`ProposeMcpServer`, `OpenPreview`, `ShowImage`,
/// `ShowVisual`, `CreateArtifact`, `UpdateArtifact`) for its own chat and
/// nothing else: another chat is refused on all six, every method after the
/// run ends is refused, and every other method (including Settings ones,
/// `WatchPreviews`, and answering or dismissing a question) is refused.
#[tokio::test]
async fn a_run_token_proposes_only_for_its_own_chat_and_does_nothing_else() {
    let w = World::new().await;
    let token = token_of(&w.start(CHAT, HarnessId::Grok).await);
    let _ = w.start(OTHER_CHAT, HarnessId::Devin).await;
    let service = w
        .core
        .agent_token_service(&token)
        .expect("the run's token reaches a service");

    // Its own chat: ProposeMcpServer asks the person.
    let call = w.propose_on(
        service.clone(),
        json!({ "chatId": CHAT, "id": "call-own", "text": "npx -y @acme/notes-mcp" }),
    );
    let (request_id, _) = w.open_proposal(CHAT).await;

    // All six chat-scoped methods are permitted for the run's own chat
    // (domain/param errors are fine; only "not permitted" means refused by
    // the token gate) and strictly refused for OTHER_CHAT.
    let own_allowed = [
        (
            methods::OPEN_PREVIEW,
            json!({ "chatId": CHAT, "url": "http://localhost:3000/demo" }),
        ),
        (
            methods::SHOW_IMAGE,
            json!({ "chatId": CHAT, "id": "img-1", "path": "missing.png" }),
        ),
        (
            methods::SHOW_VISUAL,
            json!({ "chatId": CHAT, "id": "vis-1", "title": "Chart", "script": "return function() end" }),
        ),
        (
            methods::CREATE_ARTIFACT,
            json!({ "chatId": CHAT, "id": "art-1", "title": "Doc", "format": "markdown", "content": "# Hi" }),
        ),
        (
            methods::UPDATE_ARTIFACT,
            json!({ "chatId": CHAT, "artifactId": "art-0123456789abcdef01234567", "title": "Doc 2" }),
        ),
    ];
    let mut blocked_own = Vec::new();
    for (method, params) in own_allowed {
        if let Err(e) = service.handle(method, params).await
            && e.to_string().contains("not permitted")
        {
            blocked_own.push(format!("{method}: {e}"));
        }
    }
    assert!(
        blocked_own.is_empty(),
        "own-chat methods refused by token gate:\n{}",
        blocked_own.join("\n")
    );

    // Another chat: refused on all six, nothing asked there.
    let other_calls = [
        (
            methods::PROPOSE_MCP_SERVER,
            json!({ "chatId": OTHER_CHAT, "id": "call-other", "text": "npx -y @acme/notes-mcp" }),
        ),
        (
            methods::OPEN_PREVIEW,
            json!({ "chatId": OTHER_CHAT, "url": "http://localhost:3000/demo" }),
        ),
        (
            methods::SHOW_IMAGE,
            json!({ "chatId": OTHER_CHAT, "id": "img-other", "path": "missing.png" }),
        ),
        (
            methods::SHOW_VISUAL,
            json!({ "chatId": OTHER_CHAT, "id": "vis-other", "title": "Chart", "script": "return function() end" }),
        ),
        (
            methods::CREATE_ARTIFACT,
            json!({ "chatId": OTHER_CHAT, "id": "art-other", "title": "Doc", "format": "markdown", "content": "# Hi" }),
        ),
        (
            methods::UPDATE_ARTIFACT,
            json!({ "chatId": OTHER_CHAT, "artifactId": "art-0123456789abcdef01234567", "title": "Doc 2" }),
        ),
    ];
    for (method, params) in other_calls {
        let other = tokio::time::timeout(Duration::from_secs(10), service.handle(method, params))
            .await
            .unwrap_or_else(|_| panic!("{method} on another chat was let through"));
        match other {
            Err(e) if e.to_string().contains("not permitted") => {}
            res => panic!(
                "{method} on another chat must be refused as not permitted: {:?}",
                res.map(|_| "ok")
            ),
        }
    }
    assert!(w.proposals_in(OTHER_CHAT).is_empty(), "nothing asked there");

    // Everything else.
    let refused = [
        (methods::WATCH_CHATS, json!({})),
        (methods::WATCH_PREVIEWS, json!({ "chatId": CHAT })),
        (methods::LOCAL_DEVICE, json!({})),
        (methods::ENGINE_INFO, json!({})),
        (methods::LIST_HARNESSES, json!({})),
        (methods::ROOM_REQUEST, json!({ "chatId": CHAT })),
        (
            methods::QUEUE_MESSAGE,
            json!({ "chatId": OTHER_CHAT, "text": "hello" }),
        ),
        (methods::MUTATE, json!({ "op": "createChat" })),
        (methods::LIST_MCP_SERVERS, json!({})),
        (
            methods::PREVIEW_MCP_SERVER,
            json!({ "text": "npx -y @acme/notes-mcp" }),
        ),
        (methods::ADD_MCP_SERVER, json!({ "previewId": "p-1" })),
        (
            methods::REMOVE_MCP_SERVER,
            json!({ "name": "acme-wiki", "scope": "user" }),
        ),
        (
            methods::QUEUE_COMMAND,
            json!({ "chatId": CHAT, "command": { "kind": "respondInput", "requestId": request_id, "answers": [] } }),
        ),
        (
            methods::QUEUE_COMMAND,
            json!({ "chatId": CHAT, "command": { "kind": "dismissInput", "requestId": request_id } }),
        ),
        (
            methods::QUEUE_COMMAND,
            json!({ "chatId": CHAT, "command": { "kind": "interrupt" } }),
        ),
    ];
    let mut allowed = Vec::new();
    for (method, params) in refused {
        match service.handle(method, params.clone()).await {
            Err(e) if e.to_string().contains("not permitted") => {}
            other => allowed.push(format!("{method} {params}: {:?}", other.map(|_| "ok"))),
        }
    }
    assert!(allowed.is_empty(), "not refused:\n{}", allowed.join("\n"));
    // The proposal is still the person's to answer.
    assert!(
        call.result.lock().unwrap().is_none(),
        "the call still waits"
    );

    // After the run ends, all six are refused on the retained handle too.
    w.core.sessions.interrupt(CHAT).await.ok();
    wait_for(
        || w.core.agent_token_service(&token).is_none(),
        "the stopped run's token to die",
    )
    .await;
    for method in [
        methods::PROPOSE_MCP_SERVER,
        methods::OPEN_PREVIEW,
        methods::SHOW_IMAGE,
        methods::SHOW_VISUAL,
        methods::CREATE_ARTIFACT,
        methods::UPDATE_ARTIFACT,
    ] {
        match service
            .handle(
                method,
                json!({ "chatId": CHAT, "url": "http://localhost:3000/" }),
            )
            .await
        {
            Err(e) if e.to_string().contains("not permitted") => {}
            other => panic!(
                "after run end, {method} must be refused: {:?}",
                other.map(|_| "ok")
            ),
        }
    }
    w.shutdown().await;
}

/// EA-7 (A7): a run's token lives while its run does (a parked run
/// included) and dies with it; a replaced run's token dies too.
#[tokio::test]
async fn a_run_token_dies_with_its_run() {
    let w = World::new().await;
    let first = token_of(&w.start(CHAT, HarnessId::Hermes).await);
    assert!(w.core.agent_token_service(&first).is_some(), "live");
    w.end_turn(CHAT, HarnessId::Hermes).await;
    assert!(
        w.core.agent_token_service(&first).is_some(),
        "a parked run keeps its token"
    );
    w.core.sessions.interrupt(CHAT).await.ok();
    wait_for(
        || w.core.agent_token_service(&first).is_none(),
        "the stopped run's token to die",
    )
    .await;

    // A run replaced because its servers changed.
    let second = token_of(&w.start(CHAT, HarnessId::Hermes).await);
    w.end_turn(CHAT, HarnessId::Hermes).await;
    add_user_server("acme-notes", r#"{ "command": "acme-notes-mcp" }"#);
    assert_eq!(w.next_message(CHAT, HarnessId::Hermes, 3).await, 3);
    assert!(
        w.core.agent_token_service(&second).is_none(),
        "the replaced run's token died"
    );
    let third = token_of(&w.agent(HarnessId::Hermes).last());
    assert!(w.core.agent_token_service(&third).is_some());
    w.shutdown().await;
}

// ------------------------------------------------------------------ next start

/// Adds `name` to the user file (and graff's status), as Settings would.
fn add_user_server(name: &str, entry: &str) {
    let path = graff_home().join(".codegraff/mcp.json");
    let mut config: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
    config["mcpServers"][name] = serde_json::from_str(entry).unwrap();
    std::fs::write(&path, config.to_string()).unwrap();
    let mut rows = status_rows();
    rows.as_array_mut()
        .unwrap()
        .push(row(name, "global", "stdio", "none", true));
    graff_status(rows);
}

/// EA-8 (A8): a changed set of handed servers replaces a parked agent at
/// the person's next message, resuming its session with the new set.
#[tokio::test]
async fn a_changed_set_replaces_a_parked_agent_at_the_next_message() {
    let w = World::new().await;
    let _ = w.start(CHAT, HarnessId::Grok).await;
    w.end_turn(CHAT, HarnessId::Grok).await;
    add_user_server("acme-notes", r#"{ "command": "acme-notes-mcp" }"#);
    assert_eq!(
        w.next_message(CHAT, HarnessId::Grok, 2).await,
        2,
        "replaced"
    );
    let seen = w.agent(HarnessId::Grok).last();
    assert_eq!(
        names(&seen.servers),
        ["acme-board", "acme-notes", "acme-wiki"]
    );
    assert_eq!(
        seen.request.resume.as_deref(),
        Some("hs-Grok"),
        "the new run resumes the session"
    );
    w.shutdown().await;
}

/// EA-9 (A8): a rotated value (the env secret) is a changed set too.
#[tokio::test]
async fn a_rotated_secret_replaces_a_parked_agent_at_the_next_message() {
    let w = World::new().await;
    let _ = w.start(CHAT, HarnessId::Devin).await;
    w.end_turn(CHAT, HarnessId::Devin).await;
    let path = graff_home().join(".codegraff/mcp.json");
    let text = std::fs::read_to_string(&path)
        .unwrap()
        .replace(ENV_SECRET, "synthetic-env-secret-rotated");
    std::fs::write(&path, text).unwrap();
    assert_eq!(
        w.next_message(CHAT, HarnessId::Devin, 2).await,
        2,
        "replaced"
    );
    let seen = w.agent(HarnessId::Devin).last();
    let wiki = &by_name(&seen.servers)["acme-wiki"];
    assert_eq!(
        wiki.command.as_ref().unwrap().env,
        [(
            "ACME_TOKEN".to_string(),
            "synthetic-env-secret-rotated".to_string()
        )]
    );
    w.shutdown().await;
}

/// EA-10 (guards): nothing changed, a change only to the project's file
/// (never handed), or any change for graff (which reads its files itself)
/// keeps the parked run.
#[tokio::test]
async fn an_unchanged_set_a_project_change_or_graff_keeps_the_parked_run() {
    let w = World::new().await;
    let _ = w.start(CHAT, HarnessId::Grok).await;
    w.end_turn(CHAT, HarnessId::Grok).await;
    assert_eq!(
        w.next_message(CHAT, HarnessId::Grok, 1).await,
        1,
        "unchanged"
    );
    w.end_turn(CHAT, HarnessId::Grok).await;
    std::fs::write(
        w.project.join(".mcp.json"),
        r#"{"mcpServers":{"acme-project-2":{"command":"acme-project-2-mcp"}}}"#,
    )
    .unwrap();
    assert_eq!(
        w.next_message(CHAT, HarnessId::Grok, 1).await,
        1,
        "project change"
    );

    let _ = w.start(OTHER_CHAT, HarnessId::Graff).await;
    w.end_turn(OTHER_CHAT, HarnessId::Graff).await;
    add_user_server("acme-notes", r#"{ "command": "acme-notes-mcp" }"#);
    assert_eq!(
        w.next_message(OTHER_CHAT, HarnessId::Graff, 1).await,
        1,
        "graff"
    );
    w.shutdown().await;
}

// ------------------------------------------------------------------ propose

/// EA-11 (A8, B1): an agent other than graff proposing with no scope saves
/// for all projects (what Harness hands it), and is told its tools arrive
/// at the next message, not "from your next step".
#[tokio::test]
async fn a_proposal_from_grok_is_saved_for_all_projects_and_says_when_it_arrives() {
    let w = World::new().await;
    let _ = w.start(CHAT, HarnessId::Grok).await;
    graff_status_after_add({
        let mut rows = status_rows();
        rows.as_array_mut()
            .unwrap()
            .push(row("notes-mcp", "global", "stdio", "none", true));
        rows
    });
    let call = w.propose_on(
        w.scoped(),
        json!({ "chatId": CHAT, "id": "call-grok", "text": "npx -y @acme/notes-mcp" }),
    );
    let (request_id, q) = w.open_proposal(CHAT).await;
    w.person_adds(CHAT, &request_id, &q.id).await;
    let reply = call.outcome().await.expect("a reply");
    assert_eq!(reply["outcome"], "added", "{reply}");
    assert_eq!(reply["scope"], "user", "saved for all projects: {reply}");
    let adds = graff_add_args();
    assert_eq!(adds.len(), 1, "{adds:?}");
    assert_eq!(adds[0], ["mcp", "add", "-", "--everywhere"]);
    assert_eq!(
        reply["reach"].as_str().map(str::to_string),
        reach_words("grok", &["acme-wiki"]),
        "{reply}"
    );
    w.shutdown().await;
}

/// EA-11b (A8, B1): Grok asking for this project saves there, and is told
/// Harness doesn't hand it project servers.
#[tokio::test]
async fn a_project_proposal_from_grok_is_saved_in_the_project_and_says_it_does_not_reach_it() {
    let w = World::new().await;
    let _ = w.start(CHAT, HarnessId::Grok).await;
    graff_status_after_add({
        let mut rows = status_rows();
        rows.as_array_mut()
            .unwrap()
            .push(row("notes-mcp", "project", "stdio", "none", true));
        rows
    });
    let call = w.propose_on(
        w.scoped(),
        json!({ "chatId": CHAT, "id": "call-grok-p", "text": "npx -y @acme/notes-mcp", "scope": "project" }),
    );
    let (request_id, q) = w.open_proposal(CHAT).await;
    w.person_adds(CHAT, &request_id, &q.id).await;
    let reply = call.outcome().await.expect("a reply");
    assert_eq!(reply["outcome"], "added", "{reply}");
    assert_eq!(reply["scope"], "project", "{reply}");
    let want = vectors()["words"]["reachWithheld"]
        .as_str()
        .unwrap()
        .replace("{name}", "notes-mcp")
        .replace("{clause}", &clause("Grok", "notes-mcp", "project_scope"));
    assert_eq!(reply["reach"], want.as_str(), "{reply}");
    w.shutdown().await;
}

/// EA-11c (A8): a remote server proposed by Hermes, which takes none, is
/// added for graff and the others, and Hermes is told it doesn't get it.
#[tokio::test]
async fn an_http_server_proposed_by_hermes_says_it_does_not_reach_it() {
    let w = World::new().await;
    let _ = w.start(CHAT, HarnessId::Hermes).await;
    graff_status_after_add({
        let mut rows = status_rows();
        rows.as_array_mut()
            .unwrap()
            .push(row("acme-notes", "global", "http", "none", true));
        rows
    });
    let call = w.propose_on(
        w.scoped(),
        json!({ "chatId": CHAT, "id": "call-hermes", "text": "https://mcp.acme.test/notes", "name": "acme-notes" }),
    );
    let (request_id, q) = w.open_proposal(CHAT).await;
    w.person_adds(CHAT, &request_id, &q.id).await;
    let reply = call.outcome().await.expect("a reply");
    assert_eq!(reply["outcome"], "added", "{reply}");
    let want = vectors()["words"]["reachWithheld"]
        .as_str()
        .unwrap()
        .replace("{name}", "acme-notes")
        .replace("{clause}", &clause("Hermes", "acme-notes", "no_http"));
    assert_eq!(reply["reach"], want.as_str(), "{reply}");
    w.shutdown().await;
}

// ------------------------------------------------------------------ Settings

/// EA-13 (A9): Settings' list says, per server, what each of graff and the
/// ACP agents gets of it: the vector's row decisions, the agent's own
/// server of the same name included.
#[tokio::test]
async fn listed_servers_say_what_each_agent_gets() {
    let w = World::new().await;
    let grok = graff_home().join(".grok");
    std::fs::create_dir_all(&grok).unwrap();
    std::fs::write(
        grok.join("config.toml"),
        "[mcp_servers.acme-wiki]\ncommand = \"acme-wiki-of-its-own\"\n",
    )
    .unwrap();
    let rows = w
        .person
        .call(methods::LIST_MCP_SERVERS, json!({ "cwd": w.project }))
        .await
        .expect("ListMcpServers");
    let rows = rows.as_array().expect("rows");
    let mut wrong = Vec::new();
    for case in vectors()["rows"].as_array().unwrap() {
        let name = case["server"]["name"].as_str().unwrap();
        // The vector's plain acme-wiki row is for no own server; this
        // engine's Grok has one, which the noted row describes.
        if name == "acme-wiki" && case.get("note").is_none() {
            continue;
        }
        let Some(listed) = rows.iter().find(|r| r["name"] == name) else {
            continue;
        };
        if listed["agents"] != case["agents"] {
            wrong.push(format!(
                "{name}: listed {}, want {}",
                listed["agents"], case["agents"]
            ));
        }
    }
    let listed: Vec<&str> = rows.iter().filter_map(|r| r["name"].as_str()).collect();
    assert!(listed.contains(&"acme-board"), "the list: {listed:?}");
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
    w.shutdown().await;
}

// ------------------------------------------------------------------ implementer's

/// EA-14 (open question 6): the engine's IPC listener, built as the engine
/// builds it (`EngineCore::ipc_auth`), takes a live run's token and reaches
/// that run's narrow service; refuses it once the run has ended; and a
/// connection opened while the run lived can't act after it ended. The
/// engine-wide MCP token is unchanged.
#[tokio::test]
async fn the_engines_ipc_listener_takes_a_runs_token_only_while_the_run_lives() {
    let w = World::new().await;
    let token = token_of(&w.start(CHAT, HarnessId::Grok).await);
    let listener = tokio::net::TcpListener::bind("127.0.0.1:0").await.unwrap();
    let port = listener.local_addr().unwrap().port();
    let auth = w.core.ipc_auth(
        "synthetic-admin-token".into(),
        w.core.rpc_service(),
        ENGINE_TOKEN.into(),
    );
    tokio::spawn(harness_rpc::serve_ws_listener_authenticated(listener, auth));
    let url = format!("ws://127.0.0.1:{port}");

    let run = harness_rpc::connect_ws_with_bearer(&url, Some(&token))
        .await
        .expect("a live run's token is accepted");
    let err = run
        .call(methods::LIST_MCP_SERVERS, json!({}))
        .await
        .expect_err("the run's service lists nothing");
    assert!(err.to_string().contains("not permitted"), "{err}");
    let engine = harness_rpc::connect_ws_with_bearer(&url, Some(ENGINE_TOKEN))
        .await
        .expect("the engine's MCP token is unchanged");
    assert!(engine.call(methods::LOCAL_DEVICE, json!({})).await.is_ok());

    w.core.sessions.interrupt(CHAT).await.ok();
    wait_for(
        || w.core.agent_token_service(&token).is_none(),
        "the stopped run's token to die",
    )
    .await;
    assert!(
        harness_rpc::connect_ws_with_bearer(&url, Some(&token))
            .await
            .is_err(),
        "a run's token dies with its run"
    );
    assert!(
        run.call(
            methods::PROPOSE_MCP_SERVER,
            json!({ "chatId": CHAT, "id": "call-late", "text": "npx -y @acme/notes-mcp" }),
        )
        .await
        .is_err(),
        "a connection opened during the run can't act after it"
    );
    w.shutdown().await;
}

/// EA-15: the user file is read entry by entry: an entry that doesn't read,
/// and a file past the paste parser's limits (over 64 KB, more than 32
/// servers), drop nothing else.
#[tokio::test]
async fn a_bad_entry_or_a_file_past_the_paste_limits_drops_nothing_else() {
    let w = World::new().await;
    let mut config: Value = serde_json::from_str(USER_CONFIG).unwrap();
    let servers = config["mcpServers"].as_object_mut().unwrap();
    servers.insert("acme-bad".into(), json!({ "command": 42 }));
    let mut rows = status_rows();
    rows.as_array_mut()
        .unwrap()
        .push(row("acme-bad", "global", "stdio", "none", true));
    let mut pads = Vec::new();
    for i in 0..40 {
        let name = format!("acme-pad-{i:02}");
        servers.insert(
            name.clone(),
            json!({ "command": "acme-pad-mcp", "args": ["x".repeat(2048)] }),
        );
        rows.as_array_mut()
            .unwrap()
            .push(row(&name, "global", "stdio", "none", true));
        pads.push(name);
    }
    let text = config.to_string();
    assert!(
        text.len() > 64 * 1024,
        "past the paste limit: {}",
        text.len()
    );
    std::fs::write(graff_home().join(".codegraff/mcp.json"), text).unwrap();
    graff_status(rows);

    let seen = w.start(CHAT, HarnessId::Grok).await;
    let handed = by_name(&seen.servers);
    let mut want: Vec<String> = vec!["acme-board".into(), "acme-wiki".into()];
    want.extend(pads);
    want.sort();
    assert_eq!(handed.keys().cloned().collect::<Vec<_>>(), want);
    assert_eq!(handed["acme-wiki"], wiki());
    assert_eq!(handed["acme-board"], board());
    w.shutdown().await;
}

fn graff_status_calls() -> usize {
    let log = std::fs::read_to_string(graff_home().join("graff-calls.log")).unwrap_or_default();
    log.lines().filter(|l| *l == "arg:status").count()
}

/// EA-16 (performance, the shape): the handed set's fingerprint is worked
/// out on every message to a parked Grok, but graff is asked for its
/// servers' states once while the user file is unchanged, not once per
/// message.
#[tokio::test]
async fn an_unchanged_set_asks_graff_once_not_on_every_message() {
    let w = World::new().await;
    let _ = w.start(CHAT, HarnessId::Grok).await;
    w.end_turn(CHAT, HarnessId::Grok).await;
    let messages = 6;
    for _ in 0..messages {
        assert_eq!(w.next_message(CHAT, HarnessId::Grok, 1).await, 1, "routed");
        w.end_turn(CHAT, HarnessId::Grok).await;
    }
    let asked = graff_status_calls();
    assert!(asked >= 1, "graff was asked for the states");
    assert!(
        asked * 3 <= messages,
        "graff was asked {asked} times for {messages} messages"
    );
    w.shutdown().await;
}

/// EA-17: another agent's own config is read for its servers' names only:
/// its values reach no reply, no handed server and no engine file, while
/// its name still decides (Grok isn't handed Harness's acme-wiki).
#[tokio::test]
async fn another_agents_config_is_read_for_names_only() {
    const OWN_SECRET: &str = "synthetic-grok-own-secret";
    let w = World::new().await;
    let grok = graff_home().join(".grok");
    std::fs::create_dir_all(&grok).unwrap();
    std::fs::write(
        grok.join("config.toml"),
        format!(
            "[mcp_servers.acme-wiki]\ncommand = \"acme-wiki-of-its-own\"\nargs = [\"--key\", \"{OWN_SECRET}\"]\n\n[mcp_servers.acme-wiki.env]\nACME_OWN = \"{OWN_SECRET}\"\n"
        ),
    )
    .unwrap();
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert_eq!(names(&seen.servers), ["acme-board"]);
    assert!(!format!("{:?}", seen.servers).contains("acme-wiki-of-its-own"));
    let listed = w
        .person
        .call(methods::LIST_MCP_SERVERS, json!({ "cwd": w.project }))
        .await
        .expect("ListMcpServers")
        .to_string();
    assert!(!listed.contains(OWN_SECRET), "{listed}");
    assert!(!listed.contains("acme-wiki-of-its-own"), "{listed}");
    w.end_turn(CHAT, HarnessId::Grok).await;
    let mut stack = vec![w.data_dir.clone()];
    while let Some(dir) = stack.pop() {
        for entry in std::fs::read_dir(&dir).into_iter().flatten().flatten() {
            let path = entry.path();
            if path.is_dir() {
                stack.push(path);
            } else if let Ok(bytes) = std::fs::read(&path) {
                let text = String::from_utf8_lossy(&bytes);
                assert!(!text.contains(OWN_SECRET), "{} holds it", path.display());
            }
        }
    }
    w.shutdown().await;
}

// ------------------------------------------------------------------ breaker

/// Every RPC method there is (`harness_rpc::methods`, read from its source
/// so a method added later is covered too).
fn every_method() -> Vec<String> {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../rpc/src/lib.rs");
    let text = std::fs::read_to_string(path).unwrap();
    let block = text
        .split_once("pub mod methods {")
        .expect("the methods module")
        .1;
    let block = &block[..block.find("\n}").expect("its end")];
    let names: Vec<String> = block
        .lines()
        .filter_map(|line| {
            let rest = line.trim().strip_prefix("pub const ")?;
            let value = rest.split_once("= \"")?.1;
            Some(value.split_once('"')?.0.to_string())
        })
        .collect();
    assert!(names.len() > 150, "read {} methods", names.len());
    assert!(names.iter().any(|m| m == methods::PROPOSE_MCP_SERVER));
    assert!(names.iter().any(|m| m == methods::OPEN_PREVIEW));
    names
}

/// EA-18 (breaker): a run's token is refused every method but the six
/// chat-scoped methods, not only the names in EA-6: each one there is,
/// with its own chat as the chat.
#[tokio::test]
async fn a_run_token_is_refused_every_method_but_propose() {
    let w = World::new().await;
    let token = token_of(&w.start(CHAT, HarnessId::Grok).await);
    let service = w
        .core
        .agent_token_service(&token)
        .expect("the run's token reaches a service");
    let six = [
        methods::PROPOSE_MCP_SERVER,
        methods::OPEN_PREVIEW,
        methods::SHOW_IMAGE,
        methods::SHOW_VISUAL,
        methods::CREATE_ARTIFACT,
        methods::UPDATE_ARTIFACT,
    ];
    let mut allowed = Vec::new();
    for method in every_method() {
        if six.contains(&method.as_str()) {
            continue;
        }
        let params = json!({ "chatId": CHAT, "id": "call-any", "text": "synthetic" });
        match service.handle(&method, params).await {
            Err(e) if e.to_string().contains("not permitted") => {}
            other => allowed.push(format!("{method}: {:?}", other.map(|_| "ok"))),
        }
    }
    assert!(allowed.is_empty(), "not refused:\n{}", allowed.join("\n"));
    w.shutdown().await;
}

impl World {
    /// The person's message to `id` in `chat`; returns the run it went to.
    async fn send(&self, chat: &str, id: HarnessId) -> String {
        self.core
            .sessions
            .dispatch(chat, id, run_request(&self.project), None)
            .await
            .unwrap()
    }

    /// Starts a turn of `id` in `chat` and returns its run.
    async fn start_run(&self, chat: &str, id: HarnessId) -> String {
        let agent = self.agent(id);
        let before = agent.runs().len();
        let run = self.send(chat, id).await;
        wait_for(|| agent.runs().len() > before, "the agent to start").await;
        wait_for(
            || self.core.sessions.turn_in_flight(chat),
            "the turn to be running",
        )
        .await;
        run
    }
}

/// EA-19 (breaker): a parked run is kept, by its run, not by a count of
/// runs that a replacement may not have reached yet: with nothing changed
/// (Grok), for graff whatever changed (it reads its files itself), and for
/// Grok when the set can't be told (the user file changed while graff
/// fails): a passing graff failure must not restart an agent without its
/// servers.
#[tokio::test]
async fn a_parked_run_is_kept_when_nothing_changed_for_graff_and_when_the_set_cant_be_told() {
    let w = World::new().await;
    let grok = w.start_run(CHAT, HarnessId::Grok).await;
    w.end_turn(CHAT, HarnessId::Grok).await;
    assert_eq!(w.send(CHAT, HarnessId::Grok).await, grok, "unchanged");
    w.end_turn(CHAT, HarnessId::Grok).await;

    let graff = w.start_run(OTHER_CHAT, HarnessId::Graff).await;
    w.end_turn(OTHER_CHAT, HarnessId::Graff).await;
    add_user_server("acme-notes", r#"{ "command": "acme-notes-mcp" }"#);
    assert_eq!(w.send(OTHER_CHAT, HarnessId::Graff).await, graff, "graff");

    // Grok's set can't be told now: the file differs from the one graff
    // was asked about, and graff fails.
    std::fs::write(graff_home().join("status-fails"), "").unwrap();
    assert_eq!(
        w.send(CHAT, HarnessId::Grok).await,
        grok,
        "a set that can't be told keeps the parked run"
    );
    w.shutdown().await;
}

/// EA-20 (breaker): a server in the user file that graff's states don't
/// list isn't handed: nothing says it's user-level, on, or free of a
/// sign-in.
#[tokio::test]
async fn a_user_server_graff_doesnt_list_is_not_handed() {
    let w = World::new().await;
    let path = graff_home().join(".codegraff/mcp.json");
    let mut config: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
    config["mcpServers"]["acme-unlisted"] = json!({ "command": "acme-unlisted-mcp" });
    std::fs::write(&path, config.to_string()).unwrap();
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert_eq!(names(&seen.servers), ["acme-board", "acme-wiki"]);
    w.shutdown().await;
}

/// EA-21 (breaker): the agent's own server named in its project file wins
/// too, for the run in that project and in Settings' list for it.
#[tokio::test]
async fn an_agents_own_server_in_its_project_file_wins_in_the_run_and_in_settings() {
    let w = World::new().await;
    let grok = w.project.join(".grok");
    std::fs::create_dir_all(&grok).unwrap();
    std::fs::write(
        grok.join("config.toml"),
        "[mcp_servers.acme-wiki]\ncommand = \"acme-wiki-of-the-project\"\n",
    )
    .unwrap();
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert_eq!(names(&seen.servers), ["acme-board"]);
    let rows = w
        .person
        .call(methods::LIST_MCP_SERVERS, json!({ "cwd": w.project }))
        .await
        .expect("ListMcpServers");
    let wiki = rows
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["name"] == "acme-wiki")
        .expect("acme-wiki is listed");
    let for_grok = wiki["agents"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["agent"] == "grok")
        .expect("a decision for Grok");
    assert_eq!(
        for_grok,
        &json!({ "agent": "grok", "decision": "withhold", "reason": "agent_has_own" })
    );
    w.shutdown().await;
}

/// DE-1 (breaker, defect): A8 replaces a PARKED run whose set changed. A
/// message sent while the turn is still running is a steer; the set
/// changing meanwhile (the person adding a server in Settings, or adding
/// the very one this agent proposed) must not interrupt the turn that is
/// working: the message goes to the running run.
#[tokio::test]
async fn a_message_while_the_turn_runs_steers_it_even_when_the_set_changed() {
    let w = World::new().await;
    let running = w.start_run(CHAT, HarnessId::Grok).await;
    add_user_server("acme-notes", r#"{ "command": "acme-notes-mcp" }"#);
    assert_eq!(
        w.send(CHAT, HarnessId::Grok).await,
        running,
        "the working turn was replaced, not steered"
    );
    assert_eq!(w.agent(HarnessId::Grok).runs().len(), 1);
    w.shutdown().await;
}

/// DE-2 (breaker, defect): Settings says what an agent gets only of what
/// Harness can hand it. A user-level server graff lists (here a remote one
/// on the local network, over plain http) but that the user file's reader
/// refuses (the paste rules take https or localhost only) is never handed;
/// Settings must not say Grok and Devin use it.
#[tokio::test]
async fn settings_doesnt_say_an_agent_uses_a_server_harness_cant_hand_it() {
    let w = World::new().await;
    let path = graff_home().join(".codegraff/mcp.json");
    let mut config: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
    config["mcpServers"]["acme-lan"] = json!({ "url": "http://192.168.20.7:8080/mcp" });
    std::fs::write(&path, config.to_string()).unwrap();
    let mut rows = status_rows();
    rows.as_array_mut()
        .unwrap()
        .push(row("acme-lan", "global", "http", "none", true));
    graff_status(rows);

    let seen = w.start(CHAT, HarnessId::Devin).await;
    assert!(
        !names(&seen.servers).contains(&"acme-lan".to_string()),
        "the premise: Harness doesn't hand it"
    );
    let listed = w
        .person
        .call(methods::LIST_MCP_SERVERS, json!({ "cwd": w.project }))
        .await
        .expect("ListMcpServers");
    let lan = listed
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["name"] == "acme-lan")
        .expect("acme-lan is listed");
    let said_given: Vec<&Value> = lan["agents"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|d| d["decision"] == "give")
        .map(|d| &d["agent"])
        .collect();
    assert!(
        said_given.is_empty(),
        "Settings says {said_given:?} get acme-lan, which Harness never hands: {lan}"
    );
    w.shutdown().await;
}

/// DE-3 (breaker, defect): a server the person switches off in Settings
/// is not handed at the next start. graff keeps the switch outside the
/// user file, and graff's states are reused for 30 s while the user file's
/// bytes are unchanged, so the next Grok start is still handed it, values
/// and all, while Settings shows it off.
#[tokio::test]
async fn a_server_switched_off_in_settings_is_not_handed_at_the_next_start() {
    let w = World::new().await;
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert!(names(&seen.servers).contains(&"acme-wiki".to_string()));
    w.core.sessions.interrupt(CHAT).await.ok();
    wait_for(|| !w.core.sessions.turn_in_flight(CHAT), "the run to stop").await;

    let mut rows = status_rows();
    rows.as_array_mut().unwrap()[0] = row("acme-wiki", "global", "stdio", "none", false);
    std::fs::write(
        graff_home().join("status-after-switch.json"),
        json!({ "version": 1, "servers": rows }).to_string(),
    )
    .unwrap();
    let switched = w
        .person
        .call(
            methods::MCP_SERVER_ACTION,
            json!({ "action": "disable", "name": "acme-wiki" }),
        )
        .await
        .expect("McpServerAction disable");
    let wiki = switched
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["name"] == "acme-wiki")
        .expect("acme-wiki's row");
    assert_eq!(wiki["enabled"], false, "Settings shows it off: {wiki}");

    let seen = w.start(OTHER_CHAT, HarnessId::Grok).await;
    assert_eq!(
        names(&seen.servers),
        ["acme-board"],
        "a server switched off is handed anyway"
    );
    w.shutdown().await;
}

/// DE-3b (implementer's): a server switched off with graff itself
/// (`graff mcp disable` in a terminal, not through Harness) is not handed
/// at the next start either: graff keeps the switch in
/// `~/.codegraff/mcp-state.json`, and the reused states are keyed on that
/// file as well as the user file.
#[tokio::test]
async fn a_server_switched_off_with_graff_itself_is_not_handed_at_the_next_start() {
    let w = World::new().await;
    let switches = graff_home().join(".codegraff/mcp-state.json");
    let _ = std::fs::remove_file(&switches);
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert!(names(&seen.servers).contains(&"acme-wiki".to_string()));
    w.core.sessions.interrupt(CHAT).await.ok();
    wait_for(|| !w.core.sessions.turn_in_flight(CHAT), "the run to stop").await;

    let mut rows = status_rows();
    rows.as_array_mut().unwrap()[0] = row("acme-wiki", "global", "stdio", "none", false);
    graff_status(rows);
    std::fs::write(&switches, r#"{"disabled":["acme-wiki"]}"#).unwrap();

    let seen = w.start(OTHER_CHAT, HarnessId::Grok).await;
    let _ = std::fs::remove_file(&switches);
    assert_eq!(
        names(&seen.servers),
        ["acme-board"],
        "a server switched off with graff is handed anyway"
    );
    w.shutdown().await;
}

/// DE-2b (implementer's): what Settings says of a server Harness can't
/// read is the vector's `acme-lan` row: withheld from Grok and Devin as
/// `unreadable` (Hermes and Antigravity take no HTTP anyway), graff still
/// reading it itself.
#[tokio::test]
async fn a_server_harness_cant_read_is_listed_as_the_vectors_unreadable_row() {
    let w = World::new().await;
    let path = graff_home().join(".codegraff/mcp.json");
    let mut config: Value = serde_json::from_str(&std::fs::read_to_string(&path).unwrap()).unwrap();
    config["mcpServers"]["acme-lan"] = json!({ "url": "http://192.168.20.7:8080/mcp" });
    std::fs::write(&path, config.to_string()).unwrap();
    let mut rows = status_rows();
    rows.as_array_mut()
        .unwrap()
        .push(row("acme-lan", "global", "http", "none", true));
    graff_status(rows);
    let listed = w
        .person
        .call(methods::LIST_MCP_SERVERS, json!({ "cwd": w.project }))
        .await
        .expect("ListMcpServers");
    let lan = listed
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["name"] == "acme-lan")
        .expect("acme-lan is listed");
    let want = vectors()["rows"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["server"]["name"] == "acme-lan")
        .expect("the vector's acme-lan row");
    assert_eq!(lan["agents"], want["agents"]);
    w.shutdown().await;
}

// ------------------------------------------------------------------ third visit

/// Switches acme-wiki off through Harness (`McpServerAction`), which drops
/// graff's reused states; graff's states say it's off from then on.
async fn person_switches_wiki_off(w: &World) {
    let mut rows = status_rows();
    rows.as_array_mut().unwrap()[0] = row("acme-wiki", "global", "stdio", "none", false);
    std::fs::write(
        graff_home().join("status-after-switch.json"),
        json!({ "version": 1, "servers": rows }).to_string(),
    )
    .unwrap();
    w.person
        .call(
            methods::MCP_SERVER_ACTION,
            json!({ "action": "disable", "name": "acme-wiki" }),
        )
        .await
        .expect("McpServerAction disable");
}

/// A2 (third visit): after the person changes a server through Harness,
/// a graff that then fails can't say what the parked agent should have;
/// "can't tell" isn't "unchanged" any more. The parked run, which still
/// has the server the person just switched off, is replaced and the new
/// one handed nothing (open question 4: nothing handed, never stale
/// servers kept).
#[tokio::test]
async fn a_graff_failure_after_a_change_through_harness_replaces_the_parked_run_and_hands_nothing()
{
    let w = World::new().await;
    let parked = w.start_run(CHAT, HarnessId::Grok).await;
    assert!(names(&w.agent(HarnessId::Grok).last().servers).contains(&"acme-wiki".to_string()));
    w.end_turn(CHAT, HarnessId::Grok).await;
    person_switches_wiki_off(&w).await;
    std::fs::write(graff_home().join("status-fails"), "").unwrap();
    let next = w.send(CHAT, HarnessId::Grok).await;
    assert_ne!(
        next, parked,
        "the parked run kept acme-wiki, switched off through Harness, because graff failed"
    );
    wait_for(
        || w.agent(HarnessId::Grok).runs().len() == 2,
        "the replacement to start",
    )
    .await;
    assert_eq!(
        names(&w.agent(HarnessId::Grok).last().servers),
        Vec::<String>::new(),
        "the replacement is handed nothing"
    );
    w.shutdown().await;
}

/// A2 (third visit): a graff that failed is asked again at the next
/// start, not taken as failing for the next 30 s: once it answers, the
/// next start is handed the person's servers.
#[tokio::test]
async fn a_graff_failure_is_not_reused_once_graff_answers() {
    let w = World::new().await;
    std::fs::write(graff_home().join("status-fails"), "").unwrap();
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert!(seen.servers.is_empty(), "graff failed: nothing handed");
    std::fs::remove_file(graff_home().join("status-fails")).unwrap();
    let seen = w.start(OTHER_CHAT, HarnessId::Grok).await;
    assert_eq!(
        names(&seen.servers),
        ["acme-board", "acme-wiki"],
        "graff's failure was reused after it answered again"
    );
    w.shutdown().await;
}

/// A3 (third visit, deterministic: the fake graff answers when the test
/// opens its gate): graff's answer to a question asked before the person
/// switched acme-wiki off through Harness lands after the switch. It may
/// serve the start that asked, but it must not be kept for the next one,
/// which would be handed the server the person switched off.
#[tokio::test]
async fn a_states_answer_that_lands_after_a_change_through_harness_is_not_reused() {
    let w = World::new().await;
    let gate = graff_home().join("status-gate");
    std::fs::write(
        graff_home().join("status-gated.json"),
        json!({ "version": 1, "servers": status_rows() }).to_string(),
    )
    .unwrap();
    let made = std::process::Command::new("mkfifo")
        .arg(&gate)
        .status()
        .expect("mkfifo runs");
    assert!(made.success(), "the gate is made");
    let asked = graff_status_calls();
    let start =
        w.core
            .sessions
            .dispatch(OTHER_CHAT, HarnessId::Grok, run_request(&w.project), None);
    let change = async {
        wait_for(
            || graff_status_calls() > asked,
            "graff to be asked for its states",
        )
        .await;
        person_switches_wiki_off(&w).await;
        // graff answers now, with the states from before the switch.
        std::fs::write(&gate, "go\n").unwrap();
        std::fs::remove_file(&gate).unwrap();
    };
    let (started, ()) = tokio::join!(start, change);
    started.unwrap();
    // The start that asked runs first, so the next one is told apart.
    wait_for(
        || w.agent(HarnessId::Grok).runs().len() == 1,
        "the start that asked to run",
    )
    .await;
    let seen = w.start(CHAT, HarnessId::Grok).await;
    assert_eq!(
        names(&seen.servers),
        ["acme-board"],
        "the next start was handed acme-wiki from graff's answer from before the switch"
    );
    w.shutdown().await;
}

/// A6 (third visit, deterministic: graff answers when the test opens its
/// gate): two messages racing into a chat with no run, while the first's
/// start waits on graff for the handed set. Never two runtimes driving
/// one chat: when both are dispatched, one run drives the chat and any
/// other is stopped, not left running where no Stop reaches it.
#[tokio::test]
async fn two_messages_racing_into_a_chat_leave_one_run_driving_it() {
    let w = World::new().await;
    let gate = graff_home().join("status-gate");
    std::fs::write(
        graff_home().join("status-gated.json"),
        json!({ "version": 1, "servers": status_rows() }).to_string(),
    )
    .unwrap();
    let made = std::process::Command::new("mkfifo")
        .arg(&gate)
        .status()
        .expect("mkfifo runs");
    assert!(made.success(), "the gate is made");
    let asked = graff_status_calls();
    let first = w
        .core
        .sessions
        .dispatch(CHAT, HarnessId::Grok, run_request(&w.project), None);
    let second = w
        .core
        .sessions
        .dispatch(CHAT, HarnessId::Grok, run_request(&w.project), None);
    let release = async {
        wait_for(
            || graff_status_calls() > asked,
            "graff to be asked for its states",
        )
        .await;
        std::fs::write(&gate, "go\n").unwrap();
        std::fs::remove_file(&gate).unwrap();
    };
    let (first, second, ()) = tokio::join!(first, second, release);
    let (first, second) = (first.unwrap(), second.unwrap());
    let started = if first == second { 1 } else { 2 };
    let agent = w.agent(HarnessId::Grok);
    wait_for(|| agent.runs().len() == started, "each run to start").await;
    wait_for(
        || {
            agent
                .runs()
                .iter()
                .filter(|seen| !seen.interrupt.is_cancelled())
                .count()
                == 1
        },
        "one run, and only one, to drive the chat (the other is never stopped)",
    )
    .await;
    w.shutdown().await;
}

/// Breaker: every one of the 6 allowed run-token methods refuses missing,
/// null, integer, and array `chatId` values, and explicit security-sensitive
/// RPC methods (WatchPreviews, CreateChat/Mutate, QueueMessage, Settings MCP
/// ops) are always refused.
#[tokio::test]
async fn a_run_token_rejects_missing_or_non_string_chat_id_on_all_six_methods() {
    let w = World::new().await;
    let token = token_of(&w.start(CHAT, HarnessId::Grok).await);
    let service = w
        .core
        .agent_token_service(&token)
        .expect("the run's token reaches a service");
    let six = [
        methods::PROPOSE_MCP_SERVER,
        methods::OPEN_PREVIEW,
        methods::SHOW_IMAGE,
        methods::SHOW_VISUAL,
        methods::CREATE_ARTIFACT,
        methods::UPDATE_ARTIFACT,
    ];
    let bad_params = [
        ("missing chatId", json!({ "url": "http://localhost:3000/" })),
        (
            "null chatId",
            json!({ "chatId": null, "url": "http://localhost:3000/" }),
        ),
        (
            "integer chatId",
            json!({ "chatId": 42, "url": "http://localhost:3000/" }),
        ),
        (
            "array chatId",
            json!({ "chatId": [CHAT], "url": "http://localhost:3000/" }),
        ),
    ];
    for method in six {
        for (label, params) in &bad_params {
            match service.handle(method, params.clone()).await {
                Err(e) if e.to_string().contains("not permitted") => {}
                other => panic!(
                    "{method} with {label} must be refused as not permitted: {:?}",
                    other.map(|_| "ok")
                ),
            }
        }
    }
    for denied in [
        methods::WATCH_PREVIEWS,
        methods::MUTATE,
        methods::QUEUE_MESSAGE,
        methods::ADD_MCP_SERVER,
        methods::REMOVE_MCP_SERVER,
        methods::LIST_MCP_SERVERS,
    ] {
        match service.handle(denied, json!({ "chatId": CHAT })).await {
            Err(e) if e.to_string().contains("not permitted") => {}
            other => panic!(
                "{denied} must be refused on run token: {:?}",
                other.map(|_| "ok")
            ),
        }
    }
    w.shutdown().await;
}
