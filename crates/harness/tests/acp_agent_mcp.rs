//! What each ACP agent's `session/new` and `session/load` carry of MCP
//! servers (docs/test-plans/mcp-agents.md): Grok, Devin, Hermes and
//! Antigravity get Harness's own tool server narrowed to
//! `propose_mcp_server` and the person's user-level servers the engine
//! hands the run; Exo gets nothing; graff's frame is unchanged. No handed
//! secret or token reaches the agent's argv, its environment, a log line,
//! `Debug` output or an error the person sees.
//!
//! Every run is against the fake agent `tests/fixtures/fake-acp.sh`, which
//! keeps its argv, its environment and every session line in its working
//! folder (`.record-session`). No real agent is started. Synthetic values
//! only.
#![cfg(unix)]

use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Duration;

use futures::StreamExt;
use serde_json::{Value, json};
use tokio::sync::{mpsc, oneshot};

use harness_adapters::acp::agent_mcp::own_server_names;
use harness_adapters::{AcpHarness, CancellationToken, Harness, McpServer, RunControls, RunOrigin};
use harness_proto::{AgentEvent, HarnessId, RunRequest, SandboxLevel, UserInputAnswer};

const CHAT: &str = "chat-synthetic-notes";
const TOKEN: &str = "synthetic-run-token-4f1c9a";
const ENV_SECRET: &str = "synthetic-env-secret";
const ARG_SECRET: &str = "synthetic-arg-secret";
const HEADER_SECRET: &str = "synthetic-header-secret";
const SECRETS: [&str; 4] = [TOKEN, ENV_SECRET, ARG_SECRET, HEADER_SECRET];
/// Stands in for the `harness` program; never run (the fake agent starts
/// no server).
const BRIDGE: &str = "/synthetic/bin/harness";

// ------------------------------------------------------------------ logs

/// Every log line any run in this binary writes, at every level.
fn logs() -> &'static Arc<Mutex<Vec<u8>>> {
    static LOGS: OnceLock<Arc<Mutex<Vec<u8>>>> = OnceLock::new();
    LOGS.get_or_init(|| {
        let buf = Arc::new(Mutex::new(Vec::new()));
        let sink = buf.clone();
        let _ = tracing_subscriber::fmt()
            .with_max_level(tracing::Level::TRACE)
            .with_ansi(false)
            .with_writer(move || Sink(sink.clone()))
            .try_init();
        buf
    })
}

struct Sink(Arc<Mutex<Vec<u8>>>);

impl Write for Sink {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }
    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

// ------------------------------------------------------------------ fakes

fn fixture() -> PathBuf {
    let path = PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake-acp.sh");
    use std::os::unix::fs::PermissionsExt;
    let _ = std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755));
    path
}

fn agent(id: HarnessId) -> AcpHarness {
    let harness = match id {
        HarnessId::Grok => AcpHarness::grok(),
        HarnessId::Devin => AcpHarness::devin(),
        HarnessId::Hermes => AcpHarness::hermes(),
        HarnessId::Antigravity => AcpHarness::antigravity(),
        HarnessId::Exo => AcpHarness::exo(),
        HarnessId::Graff => AcpHarness::graff(),
        other => panic!("not an ACP agent: {other:?}"),
    };
    harness
        .with_executable(fixture())
        .with_mcp_bridge_program(BRIDGE)
}

/// A working folder the fake records into; `http` makes it advertise
/// `mcpCapabilities.http`.
fn folder(http: bool) -> tempfile::TempDir {
    let dir = tempfile::Builder::new()
        .prefix("mcp-agents")
        .tempdir()
        .unwrap();
    std::fs::write(dir.path().join(".record-session"), "").unwrap();
    if http {
        std::fs::write(dir.path().join(".advertise-http"), "").unwrap();
    }
    dir
}

fn request(cwd: &Path, resume: Option<&str>) -> RunRequest {
    RunRequest {
        turn_origin: Default::default(),
        prompt: "scenario:happy".into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: serde_json::Map::new(),
        cwd: cwd.to_string_lossy().into_owned(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: None,
        resume: resume.map(str::to_string),
        prompt_quotes: Vec::new(),
    }
}

fn origin(token: Option<&str>) -> RunOrigin {
    RunOrigin {
        chat_id: CHAT.into(),
        ipc_token: token.map(str::to_string),
        ..Default::default()
    }
}

/// The person's user-level servers as the engine hands them: a command
/// with a secret env value and a key-like flag's value, and a remote
/// server with a secret header.
fn handed() -> Vec<McpServer> {
    vec![
        McpServer::stdio(
            "acme-wiki",
            "uvx",
            vec![
                "acme-wiki-mcp".into(),
                "--api-key".into(),
                ARG_SECRET.into(),
            ],
            vec![("ACME_TOKEN".into(), ENV_SECRET.into())],
        ),
        McpServer::http(
            "acme-board",
            "https://mcp.acme.test/board",
            vec![("Authorization".into(), format!("Bearer {HEADER_SECRET}"))],
        ),
    ]
}

fn wiki_entry() -> Value {
    json!({
        "name": "acme-wiki",
        "command": "uvx",
        "args": ["acme-wiki-mcp", "--api-key", ARG_SECRET],
        "env": [{ "name": "ACME_TOKEN", "value": ENV_SECRET }],
    })
}

fn board_entry() -> Value {
    json!({
        "type": "http",
        "name": "acme-board",
        "url": "https://mcp.acme.test/board",
        "headers": [{ "name": "Authorization", "value": format!("Bearer {HEADER_SECRET}") }],
    })
}

fn controls(origin: Option<RunOrigin>, servers: Vec<McpServer>) -> RunControls {
    let (_steer_tx, steer_rx) = mpsc::channel(8);
    RunControls {
        origin,
        request_input: Box::new(|questions| {
            let (tx, rx) = oneshot::channel();
            let _ = tx.send(
                questions
                    .iter()
                    .map(|q| UserInputAnswer {
                        question_id: q.id.clone(),
                        labels: vec!["Yes".into()],
                    })
                    .collect(),
            );
            rx
        }),
        steering: steer_rx,
        interrupt: CancellationToken::new(),
        mcp_servers: servers,
    }
}

async fn run(harness: &AcpHarness, req: RunRequest, controls: RunControls) -> Vec<AgentEvent> {
    logs();
    let stream = harness.run(req, controls).await.expect("run starts");
    tokio::time::timeout(
        Duration::from_secs(10),
        stream.map(|r| r.expect("stream event")).collect::<Vec<_>>(),
    )
    .await
    .expect("run finished in time")
}

/// Every session/new and session/load the fake received: (method, its
/// `mcpServers`).
fn frames(dir: &Path) -> Vec<(String, Value)> {
    let text = std::fs::read_to_string(dir.join(".session-frames")).unwrap_or_default();
    text.lines()
        .map(|line| {
            let v: Value = serde_json::from_str(line)
                .unwrap_or_else(|e| panic!("the fake kept a line that isn't JSON ({e}): {line}"));
            (
                v["method"].as_str().unwrap_or_default().to_string(),
                v["params"]["mcpServers"].clone(),
            )
        })
        .collect()
}

/// The `mcpServers` of the one session the run opened (`method`).
async fn servers_sent(
    id: HarnessId,
    http: bool,
    origin: Option<RunOrigin>,
    handed: Vec<McpServer>,
    resume: Option<&str>,
) -> Value {
    let dir = folder(http);
    let _ = run(
        &agent(id),
        request(dir.path(), resume),
        controls(origin, handed),
    )
    .await;
    let frames = frames(dir.path());
    let method = if resume.is_some() {
        "session/load"
    } else {
        "session/new"
    };
    let sent: Vec<&Value> = frames
        .iter()
        .filter(|(m, _)| m == method)
        .map(|(_, s)| s)
        .collect();
    assert_eq!(sent.len(), 1, "{id:?}: one {method}, got {frames:?}");
    sent[0].clone()
}

/// The narrow `harness mcp` entry for this chat and token.
fn narrow_entry(token: &str) -> Value {
    let mut env = vec![
        json!({ "name": "HARNESS_CHAT_ID", "value": CHAT }),
        json!({ "name": "HARNESS_IPC_TOKEN", "value": token }),
        json!({ "name": "HARNESS_MCP_PROFILE", "value": "propose" }),
    ];
    if let Ok(port) = std::env::var("HARNESS_IPC_PORT") {
        env.insert(1, json!({ "name": "HARNESS_IPC_PORT", "value": port }));
    }
    json!({ "name": "harness", "command": BRIDGE, "args": ["mcp"], "env": env })
}

/// An entry's env as a name → value map (order-free).
fn env_of(entry: &Value) -> std::collections::BTreeMap<String, String> {
    entry["env"]
        .as_array()
        .unwrap_or_else(|| panic!("no env in {entry}"))
        .iter()
        .map(|e| {
            (
                e["name"].as_str().unwrap().to_string(),
                e["value"].as_str().unwrap().to_string(),
            )
        })
        .collect()
}

fn names(servers: &Value) -> Vec<String> {
    servers
        .as_array()
        .unwrap_or_else(|| panic!("mcpServers isn't a list: {servers}"))
        .iter()
        .map(|s| s["name"].as_str().unwrap_or_default().to_string())
        .collect()
}

// ------------------------------------------------------------------ tests

/// AA-1, AA-6: Grok (HTTP advertised) is given the narrow tool server,
/// then the command and the remote server the engine handed, values
/// intact; `session/load` carries exactly what `session/new` did.
#[tokio::test]
async fn grok_is_given_the_narrow_tool_server_and_the_handed_servers_on_new_and_load() {
    let fresh = servers_sent(
        HarnessId::Grok,
        true,
        Some(origin(Some(TOKEN))),
        handed(),
        None,
    )
    .await;
    assert_eq!(
        fresh,
        json!([narrow_entry(TOKEN), wiki_entry(), board_entry()]),
        "session/new"
    );
    let loaded = servers_sent(
        HarnessId::Grok,
        true,
        Some(origin(Some(TOKEN))),
        handed(),
        Some("s-old"),
    )
    .await;
    assert_eq!(loaded, fresh, "session/load carries what session/new did");
}

/// AA-2 to AA-5: what each agent takes. Every ACP agent gets the command
/// (stdio, which ACP requires of every agent); a remote server goes only to
/// one that advertised HTTP at its handshake, as the browse relay always
/// has; new and load agree. (Which remote servers the engine hands Hermes
/// and Antigravity at all is the rule's, EA-2: none.)
#[tokio::test]
async fn each_acp_agent_gets_the_command_and_http_only_where_it_takes_it() {
    let cases = [
        (HarnessId::Grok, false, vec!["harness", "acme-wiki"]),
        (
            HarnessId::Devin,
            true,
            vec!["harness", "acme-wiki", "acme-board"],
        ),
        (HarnessId::Devin, false, vec!["harness", "acme-wiki"]),
        (HarnessId::Hermes, false, vec!["harness", "acme-wiki"]),
        (HarnessId::Antigravity, false, vec!["harness", "acme-wiki"]),
    ];
    let mut wrong = Vec::new();
    for (id, http, want) in cases {
        for resume in [None, Some("s-old")] {
            let sent = servers_sent(id, http, Some(origin(Some(TOKEN))), handed(), resume).await;
            if names(&sent) != want {
                wrong.push(format!(
                    "{id:?} (http advertised {http}, resume {resume:?}): {sent}"
                ));
                continue;
            }
            if sent[0] != narrow_entry(TOKEN) || sent[1] != wiki_entry() {
                wrong.push(format!("{id:?}: entries differ: {sent}"));
            }
        }
    }
    assert!(wrong.is_empty(), "{}", wrong.join("\n"));
}

/// AA-7: Exo gets nothing: no tool server, no handed server, whatever it
/// advertises (its bridge drops them anyway).
#[tokio::test]
async fn exo_is_given_no_server_at_all() {
    for resume in [None, Some("s-old")] {
        let sent = servers_sent(
            HarnessId::Exo,
            true,
            Some(origin(Some(TOKEN))),
            handed(),
            resume,
        )
        .await;
        assert_eq!(sent, json!([]), "resume {resume:?}");
    }
}

/// AA-8 (guard): graff's frame is what it was: no narrow entry (graff's own
/// full entry comes from the running app, which a test binary isn't), the
/// browse relay where HTTP is advertised, and nothing from the test seam.
#[tokio::test]
async fn graffs_frame_is_unchanged() {
    let browse = McpServer::http(
        "browse",
        "http://127.0.0.1:5/mcp",
        vec![(
            "Authorization".into(),
            "Bearer synthetic-browse-token".into(),
        )],
    );
    let sent = servers_sent(
        HarnessId::Graff,
        true,
        Some(origin(Some(TOKEN))),
        vec![browse],
        None,
    )
    .await;
    assert_eq!(
        sent,
        json!([{
            "type": "http",
            "name": "browse",
            "url": "http://127.0.0.1:5/mcp",
            "headers": [{ "name": "Authorization", "value": "Bearer synthetic-browse-token" }],
        }])
    );
}

/// AA-9: the narrow entry exists only with the run's own token, and speaks
/// only for this run's chat and profile; without a token the agent still
/// gets the handed servers but no tool server (which would otherwise go
/// looking for a token file).
#[tokio::test]
async fn the_narrow_tool_server_needs_the_runs_token_and_speaks_for_its_chat() {
    let without = servers_sent(HarnessId::Grok, false, Some(origin(None)), handed(), None).await;
    assert_eq!(
        names(&without),
        ["acme-wiki"],
        "no token, no tool server: {without}"
    );

    let with = servers_sent(
        HarnessId::Hermes,
        false,
        Some(origin(Some(TOKEN))),
        handed(),
        None,
    )
    .await;
    let entry = &with[0];
    assert_eq!(entry["name"], "harness", "{with}");
    assert_eq!(entry["command"], BRIDGE);
    assert_eq!(entry["args"], json!(["mcp"]));
    let mut env = env_of(entry);
    env.remove("HARNESS_IPC_PORT");
    assert_eq!(
        env,
        [
            ("HARNESS_CHAT_ID".to_string(), CHAT.to_string()),
            ("HARNESS_IPC_TOKEN".to_string(), TOKEN.to_string()),
            ("HARNESS_MCP_PROFILE".to_string(), "propose".to_string()),
        ]
        .into_iter()
        .collect()
    );

    // No origin (a title run, a test): nothing of Harness's at all.
    let none = servers_sent(HarnessId::Devin, false, None, Vec::new(), None).await;
    assert_eq!(none, json!([]));
}

/// AA-10: the secrets ride only in the frame on the agent's stdin: not in
/// its argv, its environment, any log line at any level, or `Debug`.
#[tokio::test]
async fn no_handed_secret_or_token_reaches_argv_env_a_log_line_or_debug() {
    let dir = folder(true);
    let servers = handed();
    let debug = format!("{servers:?} {:?}", origin(Some(TOKEN)));
    let _ = run(
        &agent(HarnessId::Devin),
        request(dir.path(), None),
        controls(Some(origin(Some(TOKEN))), servers),
    )
    .await;
    // The frame did carry them (so the rest is not vacuous).
    let frames = frames(dir.path());
    let frame = frames
        .iter()
        .find(|(m, _)| m == "session/new")
        .map(|(_, s)| s.to_string())
        .unwrap_or_default();
    for secret in [TOKEN, ENV_SECRET, ARG_SECRET, HEADER_SECRET] {
        assert!(
            frame.contains(secret),
            "the frame should carry {secret}: {frame}"
        );
    }
    let argv = std::fs::read_to_string(dir.path().join(".argv")).unwrap();
    let env = std::fs::read_to_string(dir.path().join(".env-dump")).unwrap();
    let logged = String::from_utf8_lossy(&logs().lock().unwrap()).into_owned();
    for secret in SECRETS {
        assert!(!argv.contains(secret), "argv carries {secret}: {argv}");
        assert!(
            !env.contains(secret),
            "the agent's environment carries {secret}"
        );
        assert!(!logged.contains(secret), "a log line carries {secret}");
        if secret != TOKEN {
            assert!(!debug.contains(secret), "Debug carries {secret}: {debug}");
        }
    }
}

/// AA-11: an agent that fails its session echoing a handed value, or dies
/// printing it, never puts the value in front of the person: the run's
/// error says what failed with the value masked.
#[tokio::test]
async fn an_agent_echoing_a_handed_secret_never_shows_it() {
    for marker in [".echo-secret", ".stderr-secret"] {
        let dir = folder(false);
        std::fs::write(dir.path().join(marker), ENV_SECRET).unwrap();
        let events = run(
            &agent(HarnessId::Grok),
            request(dir.path(), None),
            controls(Some(origin(Some(TOKEN))), handed()),
        )
        .await;
        let shown = format!("{events:?}");
        assert!(
            shown.contains("acme-wiki"),
            "{marker}: the error still names what failed: {shown}"
        );
        for secret in SECRETS {
            assert!(
                !shown.contains(secret),
                "{marker}: an event carries {secret}: {shown}"
            );
        }
    }
}

// ------------------------------------------------------------------ own servers

fn write(root: &Path, rel: &str, text: &str) {
    let path = root.join(rel);
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, text).unwrap();
}

/// AA-13: each agent's own servers, read from its own user-level and
/// project files (the formats its CLI and docs describe), so the agent's
/// own server wins a name clash (A3); a missing or unreadable file is none.
#[test]
fn each_agents_own_servers_are_read_from_its_own_files() {
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    let project = root.path().join("project");
    write(
        &home,
        ".grok/config.toml",
        "model = \"grok-4.5\"\n\n[mcp_servers.acme-wiki]\ncommand = \"uvx\"\nargs = [\"acme-wiki-mcp\"]\n\n[mcp_servers.\"acme notes\"]\nurl = \"https://mcp.acme.test/notes\"\n\n[ui]\ntheme = \"dark\"\n",
    );
    write(
        &project,
        ".grok/config.toml",
        "[mcp_servers.acme-board]\nurl = \"https://mcp.acme.test/board\"\n",
    );
    write(
        &home,
        ".config/devin/mcp_config.json",
        r#"{"mcpServers":{"acme-wiki":{"command":"uvx"},"acme-tasks":{"url":"https://mcp.acme.test/tasks"}}}"#,
    );
    write(
        &project,
        ".devin/mcp_config.json",
        r#"{"mcpServers":{"acme-board":{"url":"https://mcp.acme.test/board"}}}"#,
    );
    write(
        &project,
        ".devin/mcp_config.local.json",
        r#"{"mcpServers":{"acme-local":{"command":"acme-local"}}}"#,
    );
    write(
        &home,
        ".hermes/config.yaml",
        "model: hermes-4-70b\nmcp_servers:\n  acme-wiki:\n    command: uvx\n    args: [acme-wiki-mcp]\n  acme-mail:\n    url: https://mcp.acme.test/mail\n",
    );
    write(
        &home,
        ".gemini/config/mcp_config.json",
        r#"{"mcpServers":{"acme-wiki":{"command":"uvx"}}}"#,
    );
    write(
        &project,
        ".agents/mcp_config.json",
        r#"{"mcpServers":{"acme-sheets":{"serverUrl":"https://mcp.acme.test/sheets"}}}"#,
    );
    let read = |id| own_server_names(id, &home, Some(&project));
    assert_eq!(
        read(HarnessId::Grok),
        ["acme notes", "acme-board", "acme-wiki"]
    );
    assert_eq!(
        read(HarnessId::Devin),
        ["acme-board", "acme-local", "acme-tasks", "acme-wiki"]
    );
    assert_eq!(read(HarnessId::Hermes), ["acme-mail", "acme-wiki"]);
    assert_eq!(read(HarnessId::Antigravity), ["acme-sheets", "acme-wiki"]);
    // Without a project, only the user-level files.
    assert_eq!(
        own_server_names(HarnessId::Grok, &home, None),
        ["acme notes", "acme-wiki"]
    );
    for other in [
        HarnessId::Graff,
        HarnessId::Exo,
        HarnessId::ClaudeCode,
        HarnessId::Codex,
    ] {
        assert!(read(other).is_empty(), "{other:?}");
    }
    // A broken or missing file is no names, never a panic.
    let broken = root.path().join("broken");
    write(
        &broken,
        ".grok/config.toml",
        "[mcp_servers.acme-wiki\ncommand = ",
    );
    write(
        &broken,
        ".config/devin/mcp_config.json",
        "{\"mcpServers\": [1,",
    );
    write(&broken, ".hermes/config.yaml", "mcp_servers: [unclosed");
    for id in [
        HarnessId::Grok,
        HarnessId::Devin,
        HarnessId::Hermes,
        HarnessId::Antigravity,
    ] {
        assert!(own_server_names(id, &broken, None).is_empty(), "{id:?}");
    }
    // The positive half is what fails on the stub.
    assert!(!read(HarnessId::Grok).is_empty());
}

/// AA-14: only the names are read from another agent's file: what its
/// servers hold (commands, arguments, env values) comes back nowhere and
/// is logged nowhere.
#[test]
fn only_server_names_come_back_from_an_agents_own_file() {
    const OWN_SECRET: &str = "synthetic-own-config-secret";
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    write(
        &home,
        ".grok/config.toml",
        &format!(
            "[mcp_servers.acme-wiki]\ncommand = \"acme-wiki-of-its-own\"\nargs = [\"--key\", \"{OWN_SECRET}\"]\n\n[mcp_servers.acme-wiki.env]\nACME_OWN = \"{OWN_SECRET}\"\n"
        ),
    );
    write(
        &home,
        ".hermes/config.yaml",
        &format!(
            "mcp_servers:\n  acme-wiki:\n    command: acme-wiki-of-its-own\n    env:\n      ACME_OWN: {OWN_SECRET}\n"
        ),
    );
    logs();
    let grok = own_server_names(HarnessId::Grok, &home, None);
    let hermes = own_server_names(HarnessId::Hermes, &home, None);
    assert_eq!(grok, ["acme-wiki"]);
    assert_eq!(hermes, ["acme-wiki"]);
    let logged = String::from_utf8_lossy(&logs().lock().unwrap()).into_owned();
    assert!(!logged.contains(OWN_SECRET), "a log line carries it");
    assert!(
        !logged.contains("acme-wiki-of-its-own"),
        "a log line carries it"
    );
}

// ------------------------------------------------------------------ breaker

/// Every log line written so far in this binary.
fn logged() -> String {
    String::from_utf8_lossy(&logs().lock().unwrap()).into_owned()
}

/// AA-15 (breaker): an agent that fails its session echoing any one value
/// it was handed (the run's token, the env value, the key-like flag's
/// value, the header's) shows none of them, in its events or in a log line.
#[tokio::test]
async fn an_agent_echoing_any_handed_value_or_its_token_shows_it_nowhere() {
    for echoed in [TOKEN, ENV_SECRET, ARG_SECRET, HEADER_SECRET] {
        let dir = folder(false);
        std::fs::write(dir.path().join(".echo-secret"), echoed).unwrap();
        let events = run(
            &agent(HarnessId::Grok),
            request(dir.path(), None),
            controls(Some(origin(Some(TOKEN))), handed()),
        )
        .await;
        let shown = format!("{events:?}");
        assert!(
            shown.contains("acme-wiki"),
            "{echoed}: the error still names what failed: {shown}"
        );
        assert!(
            !shown.contains(echoed),
            "{echoed}: an event carries it: {shown}"
        );
        assert!(
            !logged().contains(echoed),
            "{echoed}: a log line carries it"
        );
    }
}

/// AA-16 (breaker): a `session/load` that fails echoing a handed value
/// falls back to a new session (Devin keeps that fallback) and neither the
/// fallback's words nor its log line carry the value.
#[tokio::test]
async fn a_failed_session_load_echoing_a_handed_value_shows_it_nowhere() {
    let dir = folder(false);
    std::fs::write(dir.path().join(".echo-secret"), ENV_SECRET).unwrap();
    let events = run(
        &agent(HarnessId::Devin),
        request(dir.path(), Some("hs-synthetic-previous")),
        controls(Some(origin(Some(TOKEN))), handed()),
    )
    .await;
    let shown = format!("{events:?}");
    assert!(
        shown.contains("could not restore session"),
        "the fallback was taken: {shown}"
    );
    assert!(!shown.contains(ENV_SECRET), "an event carries it: {shown}");
    assert!(!logged().contains(ENV_SECRET), "a log line carries it");
}

/// AA-17 (breaker): a turn that fails echoing a handed value (an agent
/// whose MCP server failed mid-turn) shows the failure, not the value.
#[tokio::test]
async fn a_turn_that_fails_echoing_a_handed_value_shows_it_nowhere() {
    let dir = folder(false);
    std::fs::write(dir.path().join(".turn-echo"), ENV_SECRET).unwrap();
    let mut req = request(dir.path(), None);
    req.prompt = "scenario:turn-error-echo".into();
    let events = run(
        &agent(HarnessId::Hermes),
        req,
        controls(Some(origin(Some(TOKEN))), handed()),
    )
    .await;
    let shown = format!("{events:?}");
    assert!(
        shown.contains("tool acme-wiki failed"),
        "the turn's error reached the person: {shown}"
    );
    assert!(!shown.contains(ENV_SECRET), "an event carries it: {shown}");
}

/// AA-18 (breaker): an empty token is no token: no narrow tool server
/// entry (it would dial the engine with nothing), the handed command still.
#[tokio::test]
async fn an_empty_run_token_gets_no_narrow_tool_server() {
    let sent = servers_sent(
        HarnessId::Grok,
        false,
        Some(origin(Some(""))),
        handed(),
        None,
    )
    .await;
    assert_eq!(names(&sent), ["acme-wiki"], "{sent}");
}

/// AA-19 (breaker): `[[mcp_servers.<name>]]` (an array of tables) names no
/// server of Grok's (its servers are tables), and an agent's config past
/// 1 MB isn't read at all.
#[test]
fn an_array_of_tables_names_no_server_and_a_config_past_a_megabyte_is_not_read() {
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    write(
        &home,
        ".grok/config.toml",
        "[[mcp_servers.acme-list]]\ncommand = \"acme-list-mcp\"\n\n[mcp_servers.acme-wiki]\ncommand = \"uvx\"\n",
    );
    assert_eq!(
        own_server_names(HarnessId::Grok, &home, None),
        ["acme-wiki"]
    );
    let pad = "x".repeat(1024 * 1024);
    write(
        &home,
        ".config/devin/mcp_config.json",
        &format!(r#"{{"pad":"{pad}","mcpServers":{{"acme-wiki":{{"command":"uvx"}}}}}}"#),
    );
    assert!(own_server_names(HarnessId::Devin, &home, None).is_empty());
}

/// DA-1 (breaker, defect): Grok's servers written as TOML a TOML reader
/// accepts, but not as `[mcp_servers.<name>]` headers: an inline table
/// under `[mcp_servers]`, and dotted keys. Grok's own server of that name
/// must still win (A3), so its name must be read.
#[test]
fn groks_servers_written_as_inline_tables_or_dotted_keys_are_its_own_too() {
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    let project = root.path().join("project");
    write(
        &home,
        ".grok/config.toml",
        "model = \"grok-4.5\"\n\n[mcp_servers]\nacme-wiki = { command = \"uvx\", args = [\"acme-wiki-mcp\"] }\n",
    );
    write(
        &project,
        ".grok/config.toml",
        "mcp_servers.acme-board.url = \"https://mcp.acme.test/board\"\n",
    );
    assert_eq!(
        own_server_names(HarnessId::Grok, &home, Some(&project)),
        ["acme-board", "acme-wiki"]
    );
}

/// DA-2 (breaker, defect): a multi-line string elsewhere in Grok's config
/// (custom instructions, say) is ordinary TOML; it mustn't hide the
/// servers' names.
#[test]
fn a_multi_line_string_in_groks_config_hides_none_of_its_servers() {
    let root = tempfile::tempdir().unwrap();
    let home = root.path().join("home");
    write(
        &home,
        ".grok/config.toml",
        "instructions = \"\"\"\nKeep answers short.\nCite the synthetic notes.\n\"\"\"\n\n[mcp_servers.acme-wiki]\ncommand = \"uvx\"\n",
    );
    assert_eq!(
        own_server_names(HarnessId::Grok, &home, None),
        ["acme-wiki"]
    );
}

/// DA-3 (breaker, defect): an agent that dies printing a long line that
/// starts with a handed value: the stderr tail keeps the last 700 bytes of
/// a line (`stdio::drain_stderr`), which cuts the value's head off, and
/// the cut value is no longer the value the mask looks for. No part of it
/// may show.
#[tokio::test]
async fn a_handed_value_cut_by_the_stderr_tail_shows_no_part_of_it() {
    const LONG: &str = "synthetic-long-env-secret-0123456789abcdef";
    let servers = vec![McpServer::stdio(
        "acme-wiki",
        "uvx",
        vec!["acme-wiki-mcp".into()],
        vec![("ACME_TOKEN".into(), LONG.into())],
    )];
    let dir = folder(false);
    // The fixture prints "mcp acme-wiki failed: ACME_TOKEN=" (33 bytes),
    // then this and a newline: 745 bytes, so the kept 700 start 12 bytes
    // into the value and hold its last 30.
    std::fs::write(
        dir.path().join(".stderr-secret"),
        format!("{LONG} {}", "x".repeat(668)),
    )
    .unwrap();
    let events = run(
        &agent(HarnessId::Grok),
        request(dir.path(), None),
        controls(Some(origin(Some(TOKEN))), servers),
    )
    .await;
    let shown = format!("{events:?}");
    assert!(shown.contains("exited unexpectedly"), "{shown}");
    let leaked: Vec<&str> = (0..=LONG.len() - 12)
        .map(|at| &LONG[at..at + 12])
        .filter(|part| shown.contains(part))
        .collect();
    assert!(
        leaked.is_empty(),
        "part of the value shows: {leaked:?} in {shown}"
    );
}

// ------------------------------------------------------------------ third visit

/// One command server whose env value is `value`, for a test whose value
/// no other test in this binary uses (the log is the binary's).
fn handed_with(value: &str) -> Vec<McpServer> {
    vec![McpServer::stdio(
        "acme-wiki",
        "uvx",
        vec!["acme-wiki-mcp".into()],
        vec![("ACME_TOKEN".into(), value.into())],
    )]
}

/// A4 (third visit): what an agent says back reaches a log line only
/// masked, on every path, not only the run's errors: refusing a setting
/// (`session/set_config_option`), refusing a steer (`_session/steering`)
/// and a request Harness doesn't handle, each echoing a handed value.
#[tokio::test]
async fn an_agents_refusal_of_a_setting_or_a_steer_or_its_odd_request_logs_no_handed_value() {
    const CONFIG: &str = "synthetic-config-echo-secret";
    const STEER: &str = "synthetic-steer-echo-secret";
    const REQUEST: &str = "synthetic-request-echo-secret";

    // A setting refused.
    let dir = folder(false);
    std::fs::write(dir.path().join(".config-echo"), CONFIG).unwrap();
    let mut req = request(dir.path(), None);
    req.reasoning = Some(harness_proto::ReasoningLevel::Low);
    let events = run(
        &agent(HarnessId::Grok),
        req,
        controls(Some(origin(Some(TOKEN))), handed_with(CONFIG)),
    )
    .await;
    assert!(
        !format!("{events:?}").contains(CONFIG),
        "an event carries it"
    );
    assert!(
        logged().contains("session/set_config_option"),
        "the refusal was logged"
    );
    assert!(
        !logged().contains(CONFIG),
        "the refused setting's log line carries it"
    );

    // A steer refused.
    let dir = folder(false);
    std::fs::write(dir.path().join(".steer-echo"), STEER).unwrap();
    let mut req = request(dir.path(), None);
    req.prompt = "scenario:steer-queue".into();
    let mut ctl = controls(Some(origin(Some(TOKEN))), handed_with(STEER));
    let (steer_tx, steer_rx) = mpsc::channel(8);
    ctl.steering = steer_rx;
    let stream = agent(HarnessId::Grok)
        .run(req, ctl)
        .await
        .expect("run starts");
    let events = tokio::time::timeout(Duration::from_secs(10), async move {
        let mut stream = stream;
        let mut steer = Some(steer_tx);
        let mut events = Vec::new();
        while let Some(ev) = stream.next().await {
            let ev = ev.expect("stream event");
            if matches!(&ev, AgentEvent::TextDelta { text } if text == "first")
                && let Some(steer) = &steer
            {
                steer
                    .send(harness_adapters::SteerMessage {
                        prompt: "redirect please".into(),
                        message_id: None,
                        attachments: Vec::new(),
                    })
                    .await
                    .expect("steer sent");
            }
            if matches!(&ev, AgentEvent::TextDelta { text } if text == "boundary") {
                steer = None;
            }
            events.push(ev);
        }
        events
    })
    .await
    .expect("run finished in time");
    assert!(
        !format!("{events:?}").contains(STEER),
        "an event carries it"
    );
    assert!(
        logged().contains("_session/steering failed"),
        "the refusal was logged"
    );
    assert!(
        !logged().contains(STEER),
        "the refused steer's log line carries it"
    );

    // A request Harness doesn't handle.
    let dir = folder(false);
    std::fs::write(dir.path().join(".request-echo"), REQUEST).unwrap();
    let mut req = request(dir.path(), None);
    req.prompt = "scenario:server-request-echo".into();
    let events = run(
        &agent(HarnessId::Grok),
        req,
        controls(Some(origin(Some(TOKEN))), handed_with(REQUEST)),
    )
    .await;
    assert!(
        !format!("{events:?}").contains(REQUEST),
        "an event carries it"
    );
    assert!(
        logged().contains("unhandled server request"),
        "the request was logged"
    );
    assert!(
        !logged().contains(REQUEST),
        "the odd request's log line carries it"
    );
}

#[tokio::test]
async fn antigravity_session_new_and_load_include_eager_mcp_and_preview_hint_meta() {
    for resume in [None, Some("s-old")] {
        let dir = folder(false);
        std::fs::write(dir.path().join(".antigravity-init"), "").unwrap();
        let _ = run(
            &agent(HarnessId::Antigravity),
            request(dir.path(), resume),
            controls(Some(origin(Some(TOKEN))), handed()),
        )
        .await;
        let text = std::fs::read_to_string(dir.path().join(".session-frames")).unwrap_or_default();
        let method = if resume.is_some() {
            "session/load"
        } else {
            "session/new"
        };
        let frame = text
            .lines()
            .filter_map(|line| serde_json::from_str::<Value>(line).ok())
            .find(|v| v["method"] == method)
            .unwrap_or_else(|| panic!("missing {method} frame: {text}"));
        let ag = &frame["params"]["_meta"]["antigravity"];
        assert_eq!(
            ag["eagerMcpServers"],
            json!(["harness"]),
            "{method}: {frame}"
        );
        let hint = ag["systemPrompt"]["append"]
            .as_str()
            .unwrap_or_else(|| panic!("{method}: missing systemPrompt.append in {frame}"));
        assert!(hint.contains("open_preview"), "{method}: {hint:?}");
    }
}
