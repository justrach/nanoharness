//! Only disposable local fixtures; no provider requests and no PID-based test cleanup.
#![cfg(unix)]

use std::{os::unix::fs::PermissionsExt, time::Duration};

use futures::StreamExt;
use harness_adapters::{
    CancellationToken, ClaudeHarness, CodexHarness, CursorHarness, Harness, OpencodeHarness,
    RunControls,
};
use harness_proto::{AgentEvent, DoneStatus, RunRequest, SandboxLevel};
use tokio::{
    io::AsyncReadExt,
    net::TcpListener,
    sync::{mpsc, oneshot},
    time::timeout,
};

const FIXTURE: &str = r#"#!/usr/bin/env python3
import http.server, os, socket, socketserver, subprocess, sys, time

if sys.argv[1:2] == ['models']:
    # Cursor's initial catalog probe must finish before it starts the run.
    print('{"ev":"models","items":[{"id":"fixture","name":"Fixture"}]}')
    sys.exit(0)

def setup_started():
    with open(os.path.join(os.path.dirname(__file__), 'setup-started'), 'w'):
        pass

# A connection held by the descendant (never by its parent) proves it is
# running. EOF proves that teardown reached it even if it is briefly a zombie.
with open(os.path.join(os.path.dirname(__file__), 'port')) as f:
    witness_port = int(f.read())
sys.stderr.buffer.write(b"invalid byte: \xff\n" + b"x" * 70000 + b"\nfixture setup stalled\n")
sys.stderr.flush()
subprocess.Popen([sys.executable, '-c', '''
import socket, sys, time
with socket.create_connection(('127.0.0.1', int(sys.argv[1]))) as witness:
    witness.sendall(b'x')
    time.sleep(12)
''', str(witness_port)], stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

if sys.argv[1:2] == ['serve']:
    class Server(http.server.BaseHTTPRequestHandler):
        def do_GET(self):
            self.send_response(200)
            self.end_headers()
            self.wfile.write(b'{"version":"2.0.3"}')
        def do_POST(self):
            setup_started()
            time.sleep(12)
    class LoopbackServer(http.server.HTTPServer):
        def server_bind(self):
            socketserver.TCPServer.server_bind(self)
            self.server_name, self.server_port = self.server_address[:2]
    server = LoopbackServer(('127.0.0.1', int(sys.argv[sys.argv.index('--port') + 1])), Server)
    server.timeout = 0.2
    deadline = time.monotonic() + 12
    while time.monotonic() < deadline:
        server.handle_request()
else:
    if sys.argv[1:2] == ['app-server']:
        sys.stdin.readline()
        setup_started()
    time.sleep(12)
"#;

async fn exercise_teardown(name: &str, setup_timeout: bool) {
    let tmp = tempfile::tempdir().unwrap();
    let fixture = tmp.path().join("fixture");
    let listener = TcpListener::bind(("127.0.0.1", 0)).await.unwrap();
    std::fs::write(
        tmp.path().join("port"),
        listener.local_addr().unwrap().port().to_string(),
    )
    .unwrap();
    std::fs::write(&fixture, FIXTURE).unwrap();
    std::fs::set_permissions(&fixture, std::fs::Permissions::from_mode(0o700)).unwrap();
    let short = Duration::from_millis(25);
    let harness: Box<dyn Harness> = match name {
        "claude" => Box::new(
            ClaudeHarness::new()
                .with_executable(&fixture)
                .with_graces(short, short),
        ),
        "codex" => Box::new(
            CodexHarness::new()
                .with_executable(&fixture)
                .with_graces(short, short),
        ),
        "cursor" => Box::new(
            CursorHarness::new()
                .with_executable(&fixture)
                .with_graces(short, short),
        ),
        "opencode" => Box::new(
            OpencodeHarness::new()
                .with_executable(&fixture)
                .with_graces(short, short),
        ),
        _ => unreachable!(),
    };
    let (_steer, steering) = mpsc::channel(1);
    let controls = RunControls {
        origin: None,
        request_input: Box::new(|_| oneshot::channel().1),
        steering,
        interrupt: CancellationToken::new(),
        mcp_servers: Vec::new(),
    };
    let request = RunRequest {
        prompt: "fixture".into(),
        cwd: tmp.path().to_str().unwrap().into(),
        sandbox: SandboxLevel::DangerFullAccess,
        auto_approve: true,
        turn_origin: Default::default(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: Default::default(),
        attachments: Vec::new(),
        worktree: None,
        resume: None,
        prompt_quotes: Vec::new(),
    };
    let mut stream = timeout(Duration::from_secs(4), harness.run(request, controls))
        .await
        .unwrap()
        .unwrap();
    let (mut witness, _) = timeout(Duration::from_secs(4), listener.accept())
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        timeout(Duration::from_secs(2), witness.read_u8())
            .await
            .unwrap()
            .unwrap(),
        b'x'
    );
    if setup_timeout {
        // Establish that the fixture received a setup request before moving
        // the clock. Switch back to wall time before waiting for OS reaping.
        timeout(Duration::from_secs(2), async {
            while !tmp.path().join("setup-started").exists() {
                tokio::time::sleep(Duration::from_millis(5)).await;
            }
        })
        .await
        .expect("fixture received its setup request");
        tokio::time::pause();
        tokio::time::advance(Duration::from_secs(31)).await;
        tokio::time::resume();
        let terminal = timeout(Duration::from_secs(2), async {
            loop {
                match stream.next().await {
                    Some(Ok(AgentEvent::Done { status, error, .. })) => {
                        break (status, error.unwrap_or_default());
                    }
                    Some(Ok(_)) => {}
                    Some(Err(e)) => panic!("fixture stream: {e}"),
                    None => panic!("no terminal setup event"),
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(terminal.0, DoneStatus::Errored);
        assert!(terminal.1.contains("setup timed out"), "{}", terminal.1);
        assert!(
            terminal.1.contains("fixture setup stalled"),
            "{}",
            terminal.1
        );
    }
    drop(stream);
    assert_eq!(
        timeout(Duration::from_secs(2), witness.read(&mut [0]))
            .await
            .expect("descendant kept running")
            .unwrap(),
        0
    );
}

#[tokio::test]
async fn claude_stream_drop_reaches_descendant() {
    exercise_teardown("claude", false).await;
}
#[tokio::test]
async fn codex_stream_drop_reaches_descendant_during_setup() {
    exercise_teardown("codex", false).await;
}
#[tokio::test]
async fn cursor_stream_drop_reaches_descendant() {
    exercise_teardown("cursor", false).await;
}
#[tokio::test]
async fn opencode_stream_drop_reaches_descendant_during_setup() {
    exercise_teardown("opencode", false).await;
}

#[tokio::test]
async fn codex_setup_deadline_reports_lossy_stderr() {
    exercise_teardown("codex", true).await;
}

#[tokio::test]
async fn opencode_setup_deadline_reports_lossy_stderr() {
    exercise_teardown("opencode", true).await;
}
