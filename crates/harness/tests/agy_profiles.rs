//! Host-selected Antigravity profiles. No credentials or browser involved.
#![cfg(unix)]

use futures::StreamExt;
use harness_adapters::{AcpHarness, CancellationToken, Harness, RunControls};
use harness_proto::{AgentEvent, DoneStatus, RunRequest, SandboxLevel};
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::Duration;
use std::{env, fs, process::Command};
use tokio::sync::{mpsc, oneshot};

const PEER: &str = r#"#!/usr/bin/env python3
import json, os, sys
from pathlib import Path
if '--version' in sys.argv:
    print('1.5.32')
    sys.exit()
root = Path(__file__).parent
def record(method):
    with (root / 'trace').open('a') as log:
        print(method, os.environ.get('GEMINI_HOME', '<unset>'), sep='\t', file=log)
if sys.argv[1:] == ['acp', '--login']:
    record('login')
    sys.exit()
assert sys.argv[1:] == ['acp']
for line in sys.stdin:
    request = json.loads(line)
    if 'id' not in request: continue
    method = request['method']
    if method == 'initialize':
        result = dict(protocolVersion=1, agentCapabilities={},
                      authMethods=[dict(id='oauth-personal', name='Personal'),
                                   dict(id='oauth-business', name='Business')])
    elif method == 'authenticate':
        record(request['params']['methodId'])
        result = {}
    elif method == 'session/new':
        record(method)
        result = dict(sessionId='synthetic', models=dict(currentModelId='fixture',
                      availableModels=[dict(modelId='fixture', name='Fixture')]))
    elif method == 'session/prompt':
        record(method)
        update = dict(sessionUpdate='agent_message_chunk', content=dict(type='text', text='Hello'))
        print(json.dumps(dict(jsonrpc='2.0', method='session/update',
                              params=dict(sessionId='synthetic', update=update))), flush=True)
        result = dict(stopReason='end_turn')
    else:
        result = {}
    print(json.dumps(dict(jsonrpc='2.0', id=request['id'], result=result)), flush=True)
"#;

// Each launch has a fresh environment. Keep the same temporary home across
// launches so a switch cannot be satisfied by always choosing one named folder.
fn isolated(profiles: &[Option<&str>], base: Option<&str>, invalid: bool) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let project = root.join("project");
    fs::create_dir(&project).unwrap();
    let exe = root.join("agy");
    fs::write(&exe, PEER).unwrap();
    fs::set_permissions(&exe, fs::Permissions::from_mode(0o755)).unwrap();
    for profile in profiles {
        let mut cmd = Command::new(env::current_exe().unwrap());
        cmd.args(["--exact", "synthetic_profile", "--nocapture"])
            .env_clear()
            .env("HOME", &root)
            .env("PATH", env::var_os("PATH").unwrap())
            .env("HARNESS_NO_LOGIN_SHELL", "1")
            .env(
                "AGY_PROFILE_TEST",
                if invalid { "invalid" } else { "valid" },
            )
            .current_dir(&project);
        if let Some(base) = base {
            cmd.env("GEMINI_HOME", base);
        }
        if let Some(name) = profile {
            cmd.env("CODEGRAFF_AGY_PROFILE", name);
        }
        let output = cmd.output().unwrap();
        assert!(
            output.status.success(),
            "profile {profile:?} failed\n{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr),
        );
        if invalid {
            assert!(!root.join("trace").exists(), "unexpected ACP traffic");
        } else {
            fs::remove_file(root.join("trace")).expect("fake agy did not run");
        }
    }
}

#[test]
fn named_profiles_and_default_switch_without_moving_accounts() {
    isolated(
        &[None, Some("studio-1"), Some("second_team"), None],
        Some("custom-base"),
        false,
    );
}

#[test]
fn named_profile_respects_standard_gemini_home() {
    isolated(&[Some("studio-1")], None, false);
}

#[test]
fn invalid_profiles_do_not_fall_back_to_personal_login() {
    for name in [
        "",
        " ",
        ".",
        "..",
        "team/name",
        r"team\name",
        "/other",
        "../other",
    ] {
        isolated(&[Some(name)], None, true);
    }
}

#[tokio::test]
async fn synthetic_profile() {
    let Ok(case) = env::var("AGY_PROFILE_TEST") else {
        return;
    };
    let project = env::current_dir().unwrap();
    let root = project.parent().unwrap();
    let harness = AcpHarness::antigravity().with_executable(root.join("agy"));
    tokio::time::timeout(Duration::from_secs(15), async {
        if case == "invalid" {
            let err = harness
                .login_command()
                .await
                .err()
                .expect("invalid profile accepted");
            assert!(err.to_string().contains("CODEGRAFF_AGY_PROFILE"), "{err}");
            assert!(harness.sign_in(None, |_| {}).await.is_err());
            assert!(harness.model_catalog(true).await.is_err());
            return;
        }
        let base = root.join(env::var("GEMINI_HOME").unwrap_or_else(|_| ".gemini".into()));
        let (expected, method) = match env::var("CODEGRAFF_AGY_PROFILE") {
            Ok(name) => {
                let home = base.join("codegraff-profiles").join(name);
                let config = home.join("antigravity-cli");
                fs::create_dir_all(&config).unwrap();
                fs::write(
                    config.join("settings.json"),
                    r#"{"auth":{"type":"oauth-business"}}"#,
                )
                .unwrap();
                (home, "oauth-business")
            }
            Err(_) => (base, "oauth-personal"),
        };
        let mut login = harness.login_command().await.unwrap().spawn().unwrap();
        assert!(login.wait().await.unwrap().success());
        harness.sign_in(None, |_| {}).await.unwrap();
        let catalog = harness.model_catalog(true).await.unwrap();
        assert_eq!(catalog.source, "live");
        assert!(catalog.models.iter().any(|m| m.id == "fixture"));
        run_turn(&harness, &project).await;
        let trace = fs::read_to_string(root.join("trace")).unwrap();
        let phases: Vec<_> = trace
            .lines()
            .map(|line| {
                let (phase, path) = line.split_once('\t').unwrap();
                assert_eq!(Path::new(path), expected, "wrong home for {phase}");
                phase
            })
            .collect();
        assert!(phases.contains(&"login"), "{phases:?}");
        assert!(phases.contains(&method), "{phases:?}");
        assert!(
            phases.iter().filter(|&&p| p == "session/new").count() >= 2,
            "{phases:?}"
        );
        assert!(phases.contains(&"session/prompt"), "{phases:?}");
    })
    .await
    .expect("synthetic agy timed out");
}

async fn run_turn(harness: &AcpHarness, project: &Path) {
    let request = RunRequest {
        prompt: "Say hello".into(),
        cwd: project.display().to_string(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: Default::default(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: false,
        attachments: vec![],
        worktree: None,
        resume: None,
        prompt_quotes: vec![],
        turn_origin: Default::default(),
    };
    let (tx, steering) = mpsc::channel(1);
    // A live steering sender parks the ACP session after Done. This fixture
    // sends just one prompt and drains the stream through shutdown.
    drop(tx);
    let controls = RunControls {
        steering,
        request_input: Box::new(|_| oneshot::channel().1),
        interrupt: CancellationToken::new(),
        mcp_servers: vec![],
        origin: None,
    };
    let mut stream = harness.run(request, controls).await.unwrap();
    let mut completed = false;
    while let Some(event) = stream.next().await {
        if let AgentEvent::Done { status, .. } = event.unwrap() {
            assert_eq!(status, DoneStatus::Completed);
            assert!(!completed);
            completed = true;
        }
    }
    assert!(completed);
}
