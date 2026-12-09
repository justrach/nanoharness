//! A GUI-owned checkout stays the selected ACP workspace when a saved graff
//! session is loaded. The fake server rejects the load if auto-isolation is on.

#![cfg(unix)]

use std::path::PathBuf;
use std::time::Duration;

use futures::StreamExt;
use harness_adapters::{AcpHarness, CancellationToken, Harness, RunControls};
use harness_proto::{AgentEvent, DoneStatus, RunRequest, SandboxLevel, WorktreeSpec};
use tokio::sync::{mpsc, oneshot};

#[tokio::test]
async fn graff_acp_restores_in_the_selected_workspace() {
    let fixture =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake-graff-workspace.py");
    let dir = tempfile::tempdir().unwrap();
    let cwd = dir.path().to_str().unwrap().to_owned();
    let harness = AcpHarness::graff().with_executable(fixture);
    let (_steer_tx, steering) = mpsc::channel(1);
    let controls = RunControls {
        origin: None,
        request_input: Box::new(|_| {
            let (tx, rx) = oneshot::channel();
            let _ = tx.send(Vec::new());
            rx
        }),
        steering,
        interrupt: CancellationToken::new(),
        mcp_servers: Vec::new(),
    };
    let request = RunRequest {
        turn_origin: Default::default(),
        prompt: "Hello".into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: Default::default(),
        cwd: cwd.clone(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: None,
        resume: Some("saved".into()),
        prompt_quotes: Vec::new(),
    };
    let events = tokio::time::timeout(Duration::from_secs(10), async {
        harness
            .run(request, controls)
            .await
            .unwrap()
            .collect::<Vec<_>>()
            .await
    })
    .await
    .unwrap();
    let events: Vec<_> = events.into_iter().map(Result::unwrap).collect();
    assert!(
        events.iter().any(|event| matches!(event,
            AgentEvent::SessionStarted { session_id, cwd: active, .. }
                if session_id == "saved" && active == &cwd
        )),
        "{events:?}"
    );
    assert!(
        events.iter().any(|event| matches!(
            event,
            AgentEvent::Done {
                status: DoneStatus::Completed,
                ..
            }
        )),
        "{events:?}"
    );
    assert!(
        !events
            .iter()
            .any(|event| matches!(event, AgentEvent::Error { .. })),
        "{events:?}"
    );
}

async fn run_graff_worktree_fixture(
    cwd: &str,
    resume: Option<&str>,
    worktree: Option<&str>,
) -> Vec<AgentEvent> {
    let fixture =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake-graff-worktree.py");
    let harness = AcpHarness::graff().with_executable(fixture);
    let (_steer_tx, steering) = mpsc::channel(1);
    let controls = RunControls {
        origin: None,
        request_input: Box::new(|_| {
            let (tx, rx) = oneshot::channel();
            let _ = tx.send(Vec::new());
            rx
        }),
        steering,
        interrupt: CancellationToken::new(),
        mcp_servers: Vec::new(),
    };
    let request = RunRequest {
        turn_origin: Default::default(),
        prompt: "Hello".into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: Default::default(),
        cwd: cwd.to_owned(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: worktree.map(|name| WorktreeSpec {
            repo_path: cwd.to_owned(),
            base: "main".into(),
            space_id: None,
            agent_name: Some(name.to_owned()),
        }),
        resume: resume.map(str::to_owned),
        prompt_quotes: Vec::new(),
    };
    let events = tokio::time::timeout(Duration::from_secs(10), async {
        harness
            .run(request, controls)
            .await
            .unwrap()
            .collect::<Vec<_>>()
            .await
    })
    .await
    .unwrap();
    events.into_iter().map(Result::unwrap).collect()
}

fn started_in(events: &[AgentEvent]) -> (String, PathBuf) {
    events
        .iter()
        .find_map(|event| match event {
            AgentEvent::SessionStarted { session_id, cwd, .. } => {
                Some((session_id.clone(), std::fs::canonicalize(cwd).unwrap()))
            }
            _ => None,
        })
        .unwrap_or_else(|| panic!("no SessionStarted: {events:?}"))
}

/// A Graff-owned worktree (`WorktreeSpec::agent_name`): the adapter launches
/// `graff acp -w <name>` from the repo, reports the tree Graff ran the
/// session in, and resumes there — from the repo with the spec, or from the
/// tree itself on later runs.
#[tokio::test]
async fn graff_runs_and_resumes_in_its_own_named_worktree() {
    let dir = tempfile::tempdir().unwrap();
    let root = dir.path().to_str().unwrap().to_owned();
    let tree = std::fs::canonicalize(dir.path())
        .unwrap()
        .join(".graff/worktrees/harness-chat1");

    let first = run_graff_worktree_fixture(&root, None, Some("harness-chat1")).await;
    assert_eq!(started_in(&first), ("fresh".to_owned(), tree.clone()), "{first:?}");
    assert_eq!(
        std::fs::read_to_string(tree.join("selected-base")).unwrap(),
        "main"
    );

    let respawned = run_graff_worktree_fixture(&root, Some("saved"), Some("harness-chat1")).await;
    assert_eq!(started_in(&respawned), ("saved".to_owned(), tree.clone()), "{respawned:?}");

    let inside = run_graff_worktree_fixture(tree.to_str().unwrap(), Some("saved"), None).await;
    assert_eq!(started_in(&inside), ("saved".to_owned(), tree.clone()), "{inside:?}");

    // "Send now" rebuilds the request from the re-homed chat row: the tree as
    // cwd, with the spec still attached. Graff still launches from the repo,
    // not inside the tree, where `-w` would collide (codegraff#1693).
    let send_now =
        run_graff_worktree_fixture(tree.to_str().unwrap(), Some("saved"), Some("harness-chat1"))
            .await;
    assert_eq!(
        started_in(&send_now),
        ("saved".to_owned(), tree.clone()),
        "{send_now:?}"
    );
    assert!(
        !tree.join(".graff").exists(),
        "no tree nested inside the tree"
    );

    for events in [&first, &respawned, &inside, &send_now] {
        assert!(
            !events.iter().any(|event| matches!(event, AgentEvent::Error { .. })),
            "no lost-context fallback: {events:?}"
        );
        assert!(
            events.iter().any(|event| matches!(event, AgentEvent::Done { status: DoneStatus::Completed, .. })),
            "{events:?}"
        );
    }
}

// ── #234: follow-ups against graff's real collision rule ─────────────────
//
// `fake-graff-git-worktree.py` refuses `worktree create` and `-w` the way
// graff does (`task_workspace.create`): when the tree directory OR branch
// `worktree-<name>` already exists. The repository is a real git repo, so a
// branch is a branch.

fn git(dir: &std::path::Path, args: &[&str]) -> String {
    let out = std::process::Command::new("git")
        .args([
            "-c",
            "user.name=Test",
            "-c",
            "user.email=test@example.invalid",
        ])
        .args([
            "-c",
            "commit.gpgsign=false",
            "-c",
            "core.hooksPath=/dev/null",
        ])
        .args(args)
        .current_dir(dir)
        .output()
        .unwrap();
    assert!(
        out.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&out.stderr)
    );
    String::from_utf8_lossy(&out.stdout).trim().to_owned()
}

fn git_repo() -> (tempfile::TempDir, PathBuf) {
    let dir = tempfile::tempdir().unwrap();
    let root = std::fs::canonicalize(dir.path()).unwrap();
    git(&root, &["init", "-q", "-b", "main"]);
    std::fs::write(root.join("README.md"), "synthetic\n").unwrap();
    std::fs::write(root.join(".gitignore"), ".graff/\n").unwrap();
    git(&root, &["add", "."]);
    git(&root, &["commit", "-q", "-m", "init"]);
    (dir, root)
}

/// One run through the adapter: `cwd` is the request's cwd, `spec` the
/// `(repo_path, agent_name)` of a Graff-owned worktree. `Err` carries the
/// adapter's startup error (the issue's "Graff worktree creation failed").
async fn run_git_fixture(
    cwd: &std::path::Path,
    resume: Option<&str>,
    spec: Option<(&std::path::Path, &str)>,
) -> Result<Vec<AgentEvent>, String> {
    let fixture =
        PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake-graff-git-worktree.py");
    let harness = AcpHarness::graff().with_executable(fixture);
    let (_steer_tx, steering) = mpsc::channel(1);
    let controls = RunControls {
        origin: None,
        request_input: Box::new(|_| {
            let (tx, rx) = oneshot::channel();
            let _ = tx.send(Vec::new());
            rx
        }),
        steering,
        interrupt: CancellationToken::new(),
        mcp_servers: Vec::new(),
    };
    let request = RunRequest {
        turn_origin: Default::default(),
        prompt: "Hello".into(),
        harness: None,
        model: None,
        reasoning: None,
        model_options: Default::default(),
        cwd: cwd.to_str().unwrap().to_owned(),
        sandbox: SandboxLevel::WorkspaceWrite,
        auto_approve: true,
        attachments: Vec::new(),
        worktree: spec.map(|(repo, name)| WorktreeSpec {
            repo_path: repo.to_str().unwrap().to_owned(),
            base: "main".into(),
            space_id: None,
            agent_name: Some(name.to_owned()),
        }),
        resume: resume.map(str::to_owned),
        prompt_quotes: Vec::new(),
    };
    tokio::time::timeout(Duration::from_secs(20), async {
        match harness.run(request, controls).await {
            Ok(stream) => Ok(stream.map(Result::unwrap).collect::<Vec<_>>().await),
            Err(err) => Err(err.to_string()),
        }
    })
    .await
    .unwrap()
}

fn completed(events: &[AgentEvent]) -> bool {
    events.iter().any(|event| {
        matches!(
            event,
            AgentEvent::Done {
                status: DoneStatus::Completed,
                ..
            }
        )
    })
}

/// The issue's own sequence against a real repository: the first turn
/// creates the chat's tree, then follow-ups with the spec still attached
/// arrive from the repo, from the re-homed tree ("Send now"), and from a
/// folder inside the tree, twice each. Every one reuses the tree.
#[tokio::test]
async fn graff_follow_ups_reuse_the_chat_tree_in_a_git_repo() {
    let (_dir, root) = git_repo();
    let name = "1a7188e911beeb31";
    let tree = root.join(".graff/worktrees").join(name);

    let first = run_git_fixture(&root, None, Some((&root, name)))
        .await
        .unwrap();
    assert_eq!(
        started_in(&first),
        ("fresh".to_owned(), tree.clone()),
        "{first:?}"
    );
    std::fs::create_dir_all(tree.join("src")).unwrap();

    for _ in 0..2 {
        for cwd in [root.clone(), tree.clone(), tree.join("src")] {
            let events = run_git_fixture(&cwd, Some("saved"), Some((&root, name)))
                .await
                .unwrap_or_else(|err| panic!("follow-up from {cwd:?}: {err}"));
            assert_eq!(
                started_in(&events),
                ("saved".to_owned(), tree.clone()),
                "{events:?}"
            );
            assert!(completed(&events), "{events:?}");
        }
    }
    let plain = run_git_fixture(&tree, Some("saved"), None).await.unwrap();
    assert_eq!(
        started_in(&plain),
        ("saved".to_owned(), tree.clone()),
        "{plain:?}"
    );
    assert!(
        !tree.join(".graff").exists(),
        "no tree nested inside the tree"
    );
    assert_eq!(
        git(&root, &["worktree", "list", "--porcelain"])
            .matches("worktree ")
            .count(),
        2
    );
}

/// Two dispatches for the same chat start together before its tree exists
/// (a replaced run is only waited on for a bounded time).
#[tokio::test]
async fn graff_concurrent_first_runs_share_one_tree() {
    let (_dir, root) = git_repo();
    let name = "1a7188e911beeb31";
    let tree = root.join(".graff/worktrees").join(name);
    let (a, b) = tokio::join!(
        run_git_fixture(&root, None, Some((&root, name))),
        run_git_fixture(&root, None, Some((&root, name))),
    );
    for result in [a, b] {
        let events = result.unwrap_or_else(|err| panic!("concurrent start: {err}"));
        assert_eq!(started_in(&events).1, tree, "{events:?}");
    }
}

/// The tree folder is gone but branch `worktree-<name>`, with the chat's
/// commit on it, survived (a folder deleted by hand, then `git worktree
/// prune`). Graff creates trees only on new branches (`create` and `-w`
/// both refuse), so the follow-up can't start; the error says why and how
/// to restore the tree, and the branch is left alone. The remedy works.
#[tokio::test]
async fn graff_follow_up_after_the_tree_folder_went_but_its_branch_survived() {
    let (_dir, root) = git_repo();
    let name = "1a7188e911beeb31";
    let tree = root.join(".graff/worktrees").join(name);
    run_git_fixture(&root, None, Some((&root, name)))
        .await
        .unwrap();
    std::fs::write(tree.join("work.txt"), "the chat's work\n").unwrap();
    git(&tree, &["add", "work.txt"]);
    git(&tree, &["commit", "-q", "-m", "chat work"]);
    let work = git(&root, &["rev-parse", &format!("worktree-{name}")]);
    std::fs::remove_dir_all(&tree).unwrap();
    git(&root, &["worktree", "prune"]);

    let err = run_git_fixture(&root, Some("saved"), Some((&root, name)))
        .await
        .expect_err("Graff can't create a tree on an existing branch");
    assert_eq!(
        git(&root, &["rev-parse", &format!("worktree-{name}")]),
        work,
        "the branch holding the chat's commits is never reset or deleted"
    );
    let remedy = format!("git worktree add .graff/worktrees/{name} worktree-{name}");
    for part in [
        format!("worktree folder .graff/worktrees/{name} is missing"),
        format!("branch worktree-{name} still exists"),
        remedy.clone(),
        root.to_str().unwrap().to_owned(),
    ] {
        assert!(err.contains(&part), "{part:?} missing from: {err}");
    }

    let args: Vec<&str> = remedy.split(' ').skip(1).collect();
    git(&root, &args);
    let events = run_git_fixture(&root, Some("saved"), Some((&root, name)))
        .await
        .unwrap_or_else(|err| panic!("after the remedy: {err}"));
    assert_eq!(
        started_in(&events),
        ("saved".to_owned(), tree.clone()),
        "{events:?}"
    );
    assert_eq!(git(&tree, &["rev-parse", "HEAD"]), work);
}

/// The chat moved to a linked checkout of the same repository (graff's
/// workspace switch re-homes the chat there), and a "Send now" rebuilt from
/// that row still carries the previous turn's spec.
#[tokio::test]
async fn graff_send_now_from_a_linked_checkout_keeps_the_chat_tree() {
    let (_dir, root) = git_repo();
    let name = "1a7188e911beeb31";
    let tree = root.join(".graff/worktrees").join(name);
    run_git_fixture(&root, None, Some((&root, name)))
        .await
        .unwrap();
    let linked = root.parent().unwrap().join(format!(
        "{}-linked",
        root.file_name().unwrap().to_str().unwrap()
    ));
    git(
        &root,
        &[
            "worktree",
            "add",
            "-q",
            "-b",
            "feature",
            linked.to_str().unwrap(),
        ],
    );

    let send_now = run_git_fixture(&linked, Some("saved"), Some((&root, name))).await;
    std::fs::remove_dir_all(&linked).ok();
    let events = send_now.unwrap_or_else(|err| panic!("send now from linked checkout: {err}"));
    assert_eq!(started_in(&events).1, tree, "{events:?}");
}
