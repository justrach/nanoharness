#![cfg(unix)]

//! Opt-in, real-Graff / Nano-adapter interoperability (no accounts or GUI).
//!
//! From the Nano checkout, after building/downloading the Graff binary:
//! GRAFF_INTEROP_BIN=/absolute/path/to/graff scripts/heavy-build.sh cargo test --offline -p harness-adapters --test graff_worker_interop -- --ignored --nocapture
//!
//! The test re-execs itself with a disposable HOME and an allowlisted
//! environment. Its executable shim only sets the loopback model URL and
//! forwards `acp --yolo` to the real binary with fixture model arguments; it
//! never implements ACP or enables the server-side v2 flag.

use std::collections::{HashMap, HashSet};
use std::io::{BufRead, BufReader};
use std::os::unix::fs::PermissionsExt;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::time::Duration;

use futures::StreamExt;
use harness_adapters::{AcpHarness, CancellationToken, Harness, RunControls, RunOrigin};
use harness_proto::{AgentEvent, DoneStatus, RunRequest, SandboxLevel};
use tokio::sync::{mpsc, oneshot};

const TEST_NAME: &str = "graff_worker_interop";
const CHILD: &str = "GRAFF_INTEROP_ISOLATED";

struct Model(Child);
impl Drop for Model {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

fn quote(path: &Path) -> String {
    format!("'{}'", path.to_str().unwrap().replace('\'', "'\\''"))
}

fn controls(submission: &str) -> (RunControls, mpsc::Sender<harness_adapters::SteerMessage>) {
    let (sender, steering) = mpsc::channel(1);
    (
        RunControls {
            origin: Some(RunOrigin {
                chat_id: "synthetic-chat".into(),
                submission_id: Some(submission.into()),
                ..Default::default()
            }),
            request_input: Box::new(|_| {
                let (tx, rx) = oneshot::channel();
                let _ = tx.send(Vec::new());
                rx
            }),
            steering,
            interrupt: CancellationToken::new(),
            mcp_servers: Vec::new(),
        },
        sender,
    )
}

fn request(work: &Path, prompt: &str, resume: Option<String>) -> RunRequest {
    let mut model_options = serde_json::Map::new();
    // The same per-chat selection used by Nano's "Try ACP v2 Preview".
    model_options.insert("harnessAcpV2Preview".into(), serde_json::json!(true));
    RunRequest {
        turn_origin: Default::default(),
        prompt: prompt.into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options,
        cwd: work.display().to_string(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: None,
        resume,
        prompt_quotes: Vec::new(),
    }
}

fn fixture_ok(work: &Path) {
    if let Ok(error) = std::fs::read_to_string(work.join("fixture-error")) {
        panic!("loopback model fixture failed: {error}");
    }
}

fn relevant(events: &[AgentEvent]) -> Vec<&AgentEvent> {
    events
        .iter()
        .filter(|e| !matches!(e, AgentEvent::AvailableCommands { .. }))
        .collect()
}

async fn exercise(work: &Path, binary: &Path) {
    assert!(std::env::var_os("GRAFF_ACP_V2").is_none());
    let fixture =
        Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/graff_worker_model.py");
    let mut model = Model(
        Command::new("python3")
            .arg(fixture)
            .arg(work)
            .stdout(Stdio::piped())
            .spawn()
            .expect("python3 is required for this opt-in test"),
    );
    let mut port = String::new();
    BufReader::new(model.0.stdout.take().unwrap())
        .read_line(&mut port)
        .unwrap();
    let port: u16 = port.trim().parse().expect("loopback fixture did not start");
    let shim = work.join("graff-forwarder");
    std::fs::write(
        &shim,
        format!(
            "#!/bin/sh\nexport GRAFF_VERCEL_URL='http://127.0.0.1:{port}/v1/chat/completions'\nexec {} \"$@\" --old --model vercel\n",
            quote(binary)
        ),
    )
    .unwrap();
    std::fs::set_permissions(&shim, std::fs::Permissions::from_mode(0o700)).unwrap();
    for file in ["alpha.txt", "beta.txt"] {
        std::fs::write(work.join(file), "Synthetic review input.\n").unwrap();
    }
    let harness = AcpHarness::graff().with_executable(shim);
    let first = request(
        work,
        "NANO_ROOT Inspect alpha.txt and beta.txt using two independent background workers.",
        None,
    );
    assert!(!harness.supports_steering_for(&first));
    let (ctl, sender) = controls("first-submission");
    let mut stream = tokio::time::timeout(Duration::from_secs(60), harness.run(first, ctl))
        .await
        .expect("first ACP negotiation timed out")
        .expect("start first adapter run");
    let mut events = Vec::new();
    let sid = tokio::time::timeout(Duration::from_secs(65), async {
        loop {
            let event = stream
                .next()
                .await
                .expect("stream ended before root Done")
                .unwrap();
            let done = match &event {
                AgentEvent::Done {
                    status,
                    session_id,
                    error,
                    ..
                } => {
                    assert_eq!(
                        *status,
                        DoneStatus::Completed,
                        "first root failed: {error:?}; {events:?}"
                    );
                    Some(session_id.clone().expect("missing session ID"))
                }
                _ => None,
            };
            events.push(event);
            if let Some(id) = done {
                break id;
            }
        }
    })
    .await
    .expect("first root completion timed out");
    fixture_ok(work);
    assert!(
        work.join("started-ALPHA").exists() && work.join("started-BETA").exists(),
        "both workers must have reached the model: {events:?}"
    );
    assert!(
        !work.join("finished-BETA").exists(),
        "held worker completed before the root"
    );
    assert!(events.iter().any(|e| matches!(e, AgentEvent::BackgroundTask { id, running: true } if id.starts_with("acp2:"))), "missing v2 background task: v2 may have silently fallen back to v1: {:?}", relevant(&events));
    let first_text: String = events
        .iter()
        .filter_map(|e| match e {
            AgentEvent::TextDelta { text } => Some(text.as_str()),
            _ => None,
        })
        .collect();
    assert!(
        first_text.contains("VISIBLE_ROOT_FIRST"),
        "missing visible root answer: {events:?}"
    );
    let root_done = events.len() - 1;
    std::fs::write(work.join("release-beta"), "release").unwrap();
    tokio::time::timeout(Duration::from_secs(45), async {
        while let Some(event) = stream.next().await {
            events.push(event.unwrap());
        }
    })
    .await
    .expect("background workers did not settle");
    drop(sender);
    fixture_ok(work);
    let mut children: HashMap<String, String> = HashMap::new();
    let mut completed = HashSet::new();
    for event in &events {
        if let AgentEvent::Subagent {
            parent_tool_use_id,
            event,
        } = event
        {
            assert!(
                parent_tool_use_id.starts_with("acp2-child:"),
                "not a Preview child: {event:?}"
            );
            match event.as_ref() {
                AgentEvent::TextDelta { text } => children
                    .entry(parent_tool_use_id.clone())
                    .or_default()
                    .push_str(text),
                AgentEvent::Done {
                    status: DoneStatus::Completed,
                    ..
                } => {
                    completed.insert(parent_tool_use_id.clone());
                }
                AgentEvent::Done { status, error, .. } => {
                    panic!("worker failed: {status:?} {error:?}")
                }
                _ => (),
            }
        }
    }
    assert_eq!(
        children.len(),
        2,
        "expected distinct Preview worker sessions: {events:?}"
    );
    assert_eq!(
        completed,
        children.keys().cloned().collect::<HashSet<_>>(),
        "each visible child must complete: {events:?}"
    );
    assert!(
        children
            .values()
            .any(|s| s.contains("VISIBLE_WORKER_ALPHA")),
        "missing alpha message: {children:?}"
    );
    let beta = children
        .iter()
        .find(|(_, text)| text.contains("VISIBLE_WORKER_BETA"))
        .map(|(id, _)| id)
        .expect("missing beta message");
    assert!(
        !events[..root_done].iter().any(|e| matches!(e,
            AgentEvent::Subagent { parent_tool_use_id, event } if parent_tool_use_id == beta
                && matches!(event.as_ref(), AgentEvent::TextDelta { .. } | AgentEvent::Done { .. })
        )),
        "held child's output or completion arrived before root completion"
    );
    assert!(work.join("finished-BETA").exists());

    // A fresh adapter run is a fresh process, using Nano's normal session ID
    // resume. The adapter itself rejects a missing ACP v2 replay barrier.
    let (ctl, sender) = controls("second-submission");
    let mut resumed = tokio::time::timeout(
        Duration::from_secs(60),
        harness.run(
            request(
                work,
                "NANO_RESUME Continue the previous conversation.",
                Some(sid.clone()),
            ),
            ctl,
        ),
    )
    .await
    .expect("resume negotiation timed out")
    .expect("start resumed adapter run");
    let resumed_events = tokio::time::timeout(Duration::from_secs(65), async {
        let mut rows = Vec::new();
        while let Some(event) = resumed.next().await {
            rows.push(event.unwrap());
        }
        rows
    })
    .await
    .expect("resumed turn did not settle");
    drop(sender);
    fixture_ok(work);
    assert!(resumed_events.iter().any(|e| matches!(e, AgentEvent::Done { status: DoneStatus::Completed, session_id: Some(id), .. } if id == &sid)), "regular resume failed (including a missing replay marker): {resumed_events:?}");
    // Also rule out a v1 fallback on just the restarted connection. Otherwise
    // v1's load could preserve history while bypassing the replay barrier.
    assert!(
        resumed_events
            .iter()
            .any(|e| matches!(e, AgentEvent::ToolCall { id, .. } if id.starts_with("acp2:"))),
        "resumed run did not use Preview: {resumed_events:?}"
    );
    let resumed_text: String = resumed_events
        .iter()
        .filter_map(|e| match e {
            AgentEvent::TextDelta { text } => Some(text.as_str()),
            _ => None,
        })
        .collect();
    assert!(
        resumed_text.contains("VISIBLE_ROOT_RESUMED"),
        "missing visible resumed final: {resumed_events:?}"
    );
    assert!(
        work.join("resume-history-ok").exists(),
        "resume did not replay the first turn to the model"
    );
}

#[tokio::test]
#[ignore = "opt in with GRAFF_INTEROP_BIN pointing to an actual Graff executable"]
async fn graff_worker_interop() {
    if std::env::var_os(CHILD).is_some() {
        let work = PathBuf::from(std::env::var_os("GRAFF_INTEROP_WORK").unwrap());
        let binary = PathBuf::from(std::env::var_os("GRAFF_INTEROP_BIN").unwrap());
        exercise(&work, &binary).await;
        return;
    }
    let binary = PathBuf::from(
        std::env::var_os("GRAFF_INTEROP_BIN")
            .expect("set GRAFF_INTEROP_BIN to the real Graff executable"),
    )
    .canonicalize()
    .expect("Graff executable not found");
    assert!(binary.is_file(), "GRAFF_INTEROP_BIN must be a file");
    let temp = tempfile::tempdir().unwrap();
    let home = temp.path().join("home");
    let work = temp.path().join("work");
    let bin = temp.path().join("bin");
    std::fs::create_dir_all(home.join(".harness")).unwrap();
    std::fs::create_dir(&work).unwrap();
    std::fs::create_dir(&bin).unwrap();
    // Even a future Graff version that probes macOS Keychain must not read
    // the invoking person's credentials in this synthetic test.
    let security = bin.join("security");
    std::fs::write(&security, "#!/bin/sh\nexit 44\n").unwrap();
    std::fs::set_permissions(&security, std::fs::Permissions::from_mode(0o700)).unwrap();
    std::fs::write(
        home.join(".harness/settings.json"),
        r#"{"ai_title":false,"skills":{"codedbpro":false}}"#,
    )
    .unwrap();
    std::fs::write(home.join("empty-mcp.json"), r#"{"mcpServers":{}}"#).unwrap();
    let status = Command::new(std::env::current_exe().unwrap())
        .args(["--exact", TEST_NAME, "--ignored", "--nocapture"])
        .env_clear()
        .env(CHILD, "1")
        .env("GRAFF_INTEROP_BIN", binary)
        .env("GRAFF_INTEROP_WORK", &work)
        .env("HOME", &home)
        .env("CODEX_HOME", home.join(".codex"))
        .env("CLAUDE_CONFIG_DIR", home.join(".claude"))
        .env("XDG_CONFIG_HOME", home.join(".config"))
        .env("XDG_CACHE_HOME", home.join(".cache"))
        .env("XDG_DATA_HOME", home.join(".local/share"))
        .env("TMPDIR", temp.path())
        .env("PATH", format!("{}:/usr/bin:/bin", bin.display()))
        .env("NO_PROXY", "*")
        .env("no_proxy", "*")
        .env("NO_COLOR", "1")
        .env("HARNESS_GRAFF_AUTO_UPDATE", "0")
        .env("HARNESS_CODEDB_AUTO_INSTALL", "0")
        .env("AI_GATEWAY_API_KEY", "local")
        .env("GRAFF_FLEET", "off")
        .env("GRAFF_NO_TELEMETRY", "1")
        .env("GRAFF_BEHAVIOR_UPLOAD", "off")
        .env("GRAFF_NO_SMOLIFY", "1")
        .env("GRAFF_NO_SUBAGENT_TIER", "1")
        .env("GRAFF_LEARN_AUTO", "off")
        .env("GRAFF_MCP_CONFIG", home.join("empty-mcp.json"))
        .status()
        .expect("start isolated test process");
    assert!(
        status.success(),
        "isolated real-Graff interop test failed: {status}"
    );
}
