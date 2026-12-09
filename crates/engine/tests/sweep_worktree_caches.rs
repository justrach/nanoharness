//! `SweepWorktreeCaches` over the engine's RPC, against a worktrees root and a
//! data dir made in a tempdir for this test (set before the engine reads it).

use std::path::Path;
use std::process::Command;
use std::sync::Arc;

use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::WorktreeCacheSweep;
use harness_rpc::methods;
use serde_json::json;

/// A canonical path git accepts as an argument: on Windows `canonicalize`
/// returns the verbatim form, which `git worktree add` cannot create.
fn canonical(path: &Path) -> std::path::PathBuf {
    let path = std::fs::canonicalize(path).unwrap();
    match path.to_str().and_then(|text| text.strip_prefix(r"\\?\")) {
        Some(plain) => plain.into(),
        None => path,
    }
}

fn git(cwd: &Path, args: &[&str]) {
    let output = Command::new("git")
        .current_dir(cwd)
        .args(args)
        .env("GIT_AUTHOR_NAME", "Synthetic Tester")
        .env("GIT_AUTHOR_EMAIL", "synthetic@example.invalid")
        .env("GIT_COMMITTER_NAME", "Synthetic Tester")
        .env("GIT_COMMITTER_EMAIL", "synthetic@example.invalid")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
}

#[tokio::test]
async fn the_rpc_reports_per_worktree_and_keeps_live_ones() {
    let tmp = tempfile::tempdir().unwrap();
    let base = canonical(tmp.path());
    let root = base.join("worktrees");
    // The only test in this binary: nothing else reads the variable.
    unsafe { std::env::set_var("HARNESS_WORKTREES_DIR", &root) };

    let repo = base.join("project");
    std::fs::create_dir(&repo).unwrap();
    git(&repo, &["init", "-q", "-b", "main"]);
    std::fs::write(repo.join(".gitignore"), "target/\n").unwrap();
    git(&repo, &["add", "-A"]);
    git(&repo, &["commit", "-q", "-m", "initial"]);
    let worktree = root.join("project/chat");
    std::fs::create_dir_all(worktree.parent().unwrap()).unwrap();
    git(
        &repo,
        &[
            "worktree",
            "add",
            "-q",
            "-b",
            "task/chat",
            worktree.to_str().unwrap(),
            "main",
        ],
    );
    std::fs::create_dir_all(worktree.join("target/debug")).unwrap();
    std::fs::write(worktree.join("target/debug/app"), vec![0u8; 4096]).unwrap();

    let core = EngineCore::assemble(
        &base.join("data"),
        Arc::new(HarnessRegistry::new()),
        harness_proto::HarnessId::Mock,
        None,
    )
    .unwrap();
    let client = harness_rpc::memory_client(core.rpc_service());

    // Just written: recent, so kept even outside a dry run.
    let reply = client
        .call(methods::SWEEP_WORKTREE_CACHES, json!({}))
        .await
        .unwrap();
    let sweep: WorktreeCacheSweep = serde_json::from_value(reply).unwrap();
    assert!(!sweep.dry_run);
    assert_eq!(sweep.idle_days, harness_proto::DEFAULT_IDLE_DAYS);
    assert_eq!(sweep.worktrees.len(), 1, "{sweep:?}");
    assert_eq!(Path::new(&sweep.worktrees[0].path), worktree);
    assert_eq!(sweep.worktrees[0].kept.as_deref(), Some("recent"));
    assert!(worktree.join("target/debug/app").is_file());

    // A terminal in the worktree makes it live.
    #[cfg(unix)]
    {
        let terminal = core
            .terminals
            .open(worktree.to_str().unwrap(), 80, 24)
            .unwrap();
        let reply = client
            .call(methods::SWEEP_WORKTREE_CACHES, json!({ "dryRun": true }))
            .await
            .unwrap();
        let sweep: WorktreeCacheSweep = serde_json::from_value(reply).unwrap();
        assert!(sweep.dry_run);
        assert_eq!(sweep.worktrees[0].kept.as_deref(), Some("live"));
        core.terminals.close(&terminal.id).unwrap();
    }
    assert!(worktree.join("target/debug/app").is_file());
    core.shutdown().await;
}
