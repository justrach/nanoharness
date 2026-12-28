//! Count actual ACP children rather than timing interpreter startup. No provider login.
#![cfg(unix)]

use futures::StreamExt;
use harness_adapters::{AcpHarness, CancellationToken, Harness, RunControls};
use harness_proto::{AgentEvent, DoneStatus, RunRequest, SandboxLevel};
use std::os::unix::fs::PermissionsExt;
use std::path::Path;
use std::time::Duration;
use std::{env, fs, process::Command};
use tokio::sync::{mpsc, oneshot};

// Report different metadata for global, workspace, and live prompts. Advertise
// commands *before* session/new returns, as some real ACP peers do.
const PEER: &str = r#"#!/usr/bin/env python3
import json, sys
from pathlib import Path
if '--version' in sys.argv:
    print('1.0.0')
    sys.exit()
root = Path(__file__).parent
with (root / 'starts').open('a') as log:
    print('child', file=log)
profile = 'second' if (root / '.hermes/auth.json').exists() else 'first'
def commands(name):
    print(json.dumps(dict(jsonrpc='2.0', method='session/update', params=dict(
        sessionId='synthetic', update=dict(sessionUpdate='available_commands_update',
        availableCommands=[dict(name=name, description='fixture')])))), flush=True)
for line in sys.stdin:
    request = json.loads(line)
    if 'id' not in request: continue
    method = request['method']
    if method == 'initialize':
        result = dict(protocolVersion=1, agentCapabilities={})
    elif method == 'session/new':
        cwd = Path(request['params']['cwd'])
        scope = profile if cwd == root else cwd.name
        commands(scope)
        model = 'model-' + scope
        result = dict(sessionId='synthetic', models=dict(currentModelId=model,
                      availableModels=[dict(modelId=model, name='Test model')]))
    elif method == 'session/prompt':
        commands('live-' + scope)
        result = dict(stopReason='end_turn')
    else:
        result = {}
    print(json.dumps(dict(jsonrpc='2.0', id=request['id'], result=result)), flush=True)
"#;

// Run each scenario with a private home. Do not change the runner's environment
// or let account fingerprints depend on the developer's real provider files.
fn isolated(name: &str) {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().canonicalize().unwrap();
    let exe = root.join("hermes");
    fs::write(&exe, PEER).unwrap();
    fs::set_permissions(&exe, fs::Permissions::from_mode(0o755)).unwrap();
    fs::create_dir(root.join(".hermes")).unwrap();
    let output = Command::new(env::current_exe().unwrap())
        .args(["--exact", "synthetic_discovery", "--nocapture"])
        .env_clear()
        .env("PATH", env::var_os("PATH").unwrap())
        .env("HOME", &root)
        .env("HARNESS_NO_LOGIN_SHELL", "1")
        .env("ACP_DISCOVERY_SCENARIO", name)
        .current_dir(&root)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "scenario {name} failed\n{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr),
    );
    assert!(root.join("starts").exists(), "fixture did not run");
}

#[test]
fn models_then_commands_share_a_probe() {
    isolated("models-first");
}

#[test]
fn commands_then_models_share_a_probe() {
    isolated("commands-first");
}

#[test]
fn concurrent_discovery_shares_one_probe() {
    isolated("concurrent");
}

#[test]
fn account_change_replaces_both_catalogs() {
    isolated("switch");
}

#[test]
fn foreground_commands_win_only_in_their_workspace() {
    isolated("foreground");
}

#[tokio::test]
async fn synthetic_discovery() {
    let Ok(case) = env::var("ACP_DISCOVERY_SCENARIO") else {
        return;
    };
    let root = env::current_dir().unwrap();
    let harness = AcpHarness::hermes().with_executable(root.join("hermes"));
    let starts = || {
        fs::read_to_string(root.join("starts"))
            .unwrap()
            .lines()
            .count()
    };
    match case.as_str() {
        "concurrent" => {
            let (models, commands, repeated) = tokio::join!(
                harness.model_catalog(false),
                harness.commands(),
                harness.commands(),
            );
            assert_eq!(models.unwrap().models[0].id, "model-first");
            assert_eq!(commands.unwrap()[0].name, "first");
            assert_eq!(repeated.unwrap()[0].name, "first");
            assert_eq!(starts(), 1, "concurrent requests must share their probe");
        }
        "models-first" | "commands-first" => {
            if case == "commands-first" {
                assert_eq!(harness.commands().await.unwrap()[0].name, "first");
            }
            assert_eq!(
                harness.model_catalog(false).await.unwrap().models[0].id,
                "model-first"
            );
            assert_eq!(harness.commands().await.unwrap()[0].name, "first");
            assert_eq!(starts(), 1, "the first session answered both questions");
            // Explicit refresh must still start a real probe. Two independent
            // refreshes represent the original two-process cost.
            let shared = starts();
            for _ in 0..2 {
                assert_eq!(harness.model_catalog(true).await.unwrap().source, "live");
            }
            assert_eq!(starts() - shared, 2 * shared);
        }
        "switch" => {
            assert_eq!(harness.commands().await.unwrap()[0].name, "first");
            fs::write(root.join(".hermes/auth.json"), "{}").unwrap();
            assert_eq!(
                harness.model_catalog(false).await.unwrap().models[0].id,
                "model-second"
            );
            assert_eq!(harness.commands().await.unwrap()[0].name, "second");
            assert_eq!(starts(), 2);
        }
        "foreground" => {
            tokio::time::timeout(Duration::from_secs(10), foreground(&root, &harness))
                .await
                .expect("a foreground turn must make progress");
        }
        _ => panic!("unknown discovery case"),
    }
}

async fn foreground(root: &Path, harness: &AcpHarness) {
    let project = root.join("alpha");
    let other = root.join("beta");
    fs::create_dir(&project).unwrap();
    fs::create_dir(&other).unwrap();
    let request = RunRequest {
        prompt: "Show project commands".into(),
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
    let controls = RunControls {
        steering,
        request_input: Box::new(|_| oneshot::channel().1),
        interrupt: CancellationToken::new(),
        mcp_servers: vec![],
        origin: None,
    };
    let mut stream = harness.run(request, controls).await.unwrap();
    loop {
        match stream.next().await.unwrap().unwrap() {
            AgentEvent::AvailableCommands { commands }
                if commands.iter().any(|c| c.name == "live-alpha") =>
            {
                break;
            }
            AgentEvent::Done { .. } => panic!("missing live command notification"),
            _ => {}
        }
    }
    assert_eq!(
        harness.commands_for(&project).await.unwrap()[0].name,
        "live-alpha"
    );
    assert_eq!(
        fs::read_to_string(root.join("starts"))
            .unwrap()
            .lines()
            .count(),
        1
    );
    assert_eq!(harness.commands_for(&other).await.unwrap()[0].name, "beta");
    assert_eq!(
        harness.model_catalog(false).await.unwrap().models[0].id,
        "model-first"
    );
    drop(tx);
    let mut completed = false;
    while let Some(event) = stream.next().await {
        if let AgentEvent::Done { status, .. } = event.unwrap() {
            assert_eq!(status, DoneStatus::Completed);
            assert!(!completed);
            completed = true;
        }
    }
    assert!(completed);
    // A finished turn no longer owns the workspace command list, even while
    // the UI still retains the exhausted stream and its adapter.
    assert_eq!(
        harness.commands_for(&project).await.unwrap()[0].name,
        "alpha"
    );
}
