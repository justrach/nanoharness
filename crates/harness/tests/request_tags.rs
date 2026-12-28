//! Disposable launchers record what a child (e.g. a nested graff) inherits.
#![cfg(unix)]

use std::{env, fs, os::unix::fs::PermissionsExt, process::Command, time::Duration};

use futures::StreamExt;
use harness_adapters::{
    AcpHarness, CancellationToken, ClaudeHarness, CodexHarness, CursorHarness, Harness,
    OpencodeHarness, PiHarness, RunControls, RunOrigin, set_graff_device_name,
};
use harness_proto::{RunRequest, SandboxLevel};
use tokio::sync::{mpsc, oneshot};

const BUILD: &str = concat!("harness/", env!("CARGO_PKG_VERSION"));
const FIXTURE: &str = r#"#!/bin/sh
if [ "$1" = models ]; then
    echo '{"ev":"models","items":[{"id":"fixture","name":"Fixture"}]}'
    exit 0
fi
/bin/sh -c 'printf "%s|%s|%s" "${GRAFF_HOST_APP-unset}" "${GRAFF_DEVICE_NAME-unset}" "${GRAFF_CLIENT_TAGS-unset}"' > "$0.tags"
if [ "$1" = --json ]; then echo '{"type":"title_result","title":"Synthetic title"}'; fi
"#;

// Isolate the home, device settings and environment without mutating the test runner.
fn isolated(test: &str, vars: &[(&str, &str)]) {
    let home = tempfile::tempdir().unwrap();
    let output = Command::new(env::current_exe().unwrap())
        .args(["--exact", test, "--nocapture"])
        .current_dir(home.path())
        .env_clear()
        .env("HOME", home.path())
        .env("PATH", "/bin:/usr/bin")
        .env("HARNESS_TAG_FIXTURE", "1")
        .env("HARNESS_NO_LOGIN_SHELL", "1")
        .env("HARNESS_GRAFF_AUTO_UPDATE", "off")
        .env("HARNESS_CODEDB_AUTO_INSTALL", "off")
        .envs(vars.iter().copied())
        .output()
        .unwrap();
    assert!(
        output.status.success() && String::from_utf8_lossy(&output.stdout).contains("1 passed"),
        "{}",
        String::from_utf8_lossy(&output.stderr)
    );
}

async fn capture(name: &str) -> String {
    set_graff_device_name("  Synthetic desk  ");
    let dir = tempfile::tempdir().unwrap();
    let exe = dir.path().join("synthetic private launcher");
    fs::write(&exe, FIXTURE).unwrap();
    fs::set_permissions(&exe, fs::Permissions::from_mode(0o700)).unwrap();
    let harness: Box<dyn Harness> = match name {
        "claude" => Box::new(ClaudeHarness::new().with_executable(&exe)),
        "codex" => Box::new(CodexHarness::new().with_executable(&exe)),
        "cursor" => Box::new(CursorHarness::new().with_executable(&exe)),
        "opencode" => Box::new(OpencodeHarness::new().with_executable(&exe)),
        "pi" => Box::new(PiHarness::new().with_executable(&exe)),
        _ => {
            let acp = match name {
                "graff" | "graff title" => AcpHarness::graff(),
                "grok" => AcpHarness::grok(),
                "devin" => AcpHarness::devin(),
                "hermes" => AcpHarness::hermes(),
                "antigravity" => AcpHarness::antigravity(),
                "exo" => AcpHarness::exo(),
                "gemini" => AcpHarness::gemini(),
                "github-copilot-cli" => AcpHarness::github_copilot_cli(),
                "local-acp" => AcpHarness::local_acp(),
                _ => unreachable!(),
            };
            Box::new(acp.with_registry_opt_in(|_| true).with_executable(&exe))
        }
    };
    let request = RunRequest {
        prompt: "Synthetic prompt".into(),
        cwd: dir.path().display().to_string(),
        sandbox: SandboxLevel::WorkspaceWrite,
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
    let (_tx, steering) = mpsc::channel(1);
    let controls = RunControls {
        origin: Some(RunOrigin {
            chat_id: "synthetic-chat-id".into(),
            submission_id: Some("synthetic-submission-id".into()),
            ..Default::default()
        }),
        request_input: Box::new(|_| oneshot::channel().1),
        steering,
        interrupt: CancellationToken::new(),
        mcp_servers: Vec::new(),
    };
    // The probe exits without serving a chat protocol. OpenCode reports that
    // exit at startup, the other drivers on their event stream.
    tokio::time::timeout(Duration::from_secs(5), async {
        if name == "graff title" {
            let _stream = harness.run_title(request, controls).await.unwrap();
        } else if let Ok(mut events) = harness.run(request, controls).await {
            while events.next().await.is_some() {}
        }
    })
    .await
    .unwrap_or_else(|_| panic!("{name} fixture did not exit"));
    fs::read_to_string(exe.with_extension("tags"))
        .unwrap_or_else(|e| panic!("{name} fixture did not run: {e}"))
}

#[tokio::test]
async fn request_tags_identify_each_launcher() {
    if env::var_os("HARNESS_TAG_FIXTURE").is_none() {
        return isolated("request_tags_identify_each_launcher", &[]);
    }
    let mut mismatches = Vec::new();
    let launchers = [
        "graff",
        "graff title",
        "claude",
        "codex",
        "cursor",
        "opencode",
        "pi",
        "grok",
        "devin",
        "hermes",
        "antigravity",
        "exo",
        "gemini",
        "github-copilot-cli",
        "local-acp",
    ];
    let observations = futures::future::join_all(launchers.map(capture)).await;
    for (name, actual) in launchers.into_iter().zip(observations) {
        let tag = format!("{BUILD} {name}");
        assert!(tag.is_ascii() && tag.len() <= 64);
        let device = if matches!(name, "graff" | "graff title") {
            "Synthetic desk"
        } else {
            "unset"
        };
        if actual != format!("{tag}|{device}|unset") {
            mismatches.push((name, actual));
        }
    }
    assert!(
        mismatches.is_empty(),
        "wrong app|device|opt-out: {mismatches:?}"
    );
}

#[tokio::test]
async fn request_tags_respect_independent_overrides() {
    if env::var_os("HARNESS_TAG_FIXTURE").is_none() {
        let test = "request_tags_respect_independent_overrides";
        isolated(test, &[("GRAFF_HOST_APP", "custom/1")]);
        return isolated(test, &[("GRAFF_DEVICE_NAME", "Custom desk")]);
    }
    if env::var_os("GRAFF_HOST_APP").is_some() {
        assert_eq!(capture("graff").await, "custom/1|Synthetic desk|unset");
        assert_eq!(capture("claude").await, "custom/1|unset|unset");
    } else {
        assert_eq!(
            capture("graff").await,
            format!("{BUILD} graff|Custom desk|unset")
        );
        assert_eq!(
            capture("codex").await,
            format!("{BUILD} codex|Custom desk|unset")
        );
    }
}

#[tokio::test]
async fn request_tags_off_suppresses_synthesized_values() {
    if env::var_os("HARNESS_TAG_FIXTURE").is_none() {
        return isolated(
            "request_tags_off_suppresses_synthesized_values",
            &[("GRAFF_CLIENT_TAGS", "off")],
        );
    }
    for name in ["claude", "graff", "graff title"] {
        assert_eq!(capture(name).await, "unset|unset|off", "{name}");
    }
}
