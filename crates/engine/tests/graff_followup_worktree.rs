//! Follow-ups in a chat that runs in a Graff-owned worktree (#234), through
//! the engine's real follow-up paths (composer Run, queue drain, "Send now"
//! after an interrupt) and the real ACP adapter, against a fake `graff` that
//! applies graff's own tree rules in a temporary git repository. A follow-up
//! reuses the chat's tree and never asks Graff to create it again; a tree
//! name that someone else's branch or another chat holds is never reused.
#![cfg(unix)]

use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use harness_adapters::AcpHarness;
use harness_doc::SessionCommandPayload;
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::graff_worktree::{GraffWorktree, default_name};
use harness_proto::{AgentEvent, DoneStatus, HarnessId, RunRequest, SandboxLevel, WorktreeSpec};

const CHAT: &str = "chat-graff-followup";

struct Rig {
    core: EngineCore,
    repo: String,
    _dir: tempfile::TempDir,
}

fn git(cwd: &str, args: &[&str]) -> String {
    let output = std::process::Command::new("git")
        .args(["-c", "user.name=Test", "-c", "user.email=test@example.com"])
        .args(args)
        .current_dir(cwd)
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "git {args:?}: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap().trim().to_owned()
}

impl Rig {
    async fn new() -> Self {
        let dir = tempfile::tempdir().unwrap();
        let root = dir.path().canonicalize().unwrap();
        let repo = root.join("repo");
        std::fs::create_dir_all(&repo).unwrap();
        let repo = repo.to_string_lossy().into_owned();
        git(&repo, &["init", "-b", "main"]);
        git(&repo, &["commit", "--allow-empty", "-m", "initial"]);
        let fixture =
            Path::new(env!("CARGO_MANIFEST_DIR")).join("tests/fixtures/fake-graff-followup.py");
        let registry = HarnessRegistry::new();
        registry.register(Arc::new(AcpHarness::graff().with_executable(fixture)));
        let core = EngineCore::assemble(
            &root.join("data"),
            Arc::new(registry),
            HarnessId::Graff,
            None,
        )
        .unwrap();
        let rig = Self {
            core,
            repo,
            _dir: dir,
        };
        rig.create_chat(CHAT).await;
        rig
    }

    async fn create_chat(&self, chat: &str) {
        harness_rpc::memory_client(self.core.rpc_service())
            .call(
                harness_rpc::methods::MUTATE,
                serde_json::json!({
                    "op": "createChat", "chatId": chat, "deviceId": self.core.device_id,
                }),
            )
            .await
            .unwrap();
        self.core.workspace.rename_chat(chat, "Login fix").unwrap();
    }

    fn tree(&self, name: &str) -> String {
        GraffWorktree::path_in(&self.repo, name)
    }

    fn spec(&self, agent_name: Option<&str>) -> WorktreeSpec {
        WorktreeSpec {
            repo_path: self.repo.clone(),
            base: "main".into(),
            space_id: None,
            agent_name: agent_name.map(str::to_owned),
        }
    }

    /// What the composer sends: a Run command, with the new chat's tree
    /// directive on its first message only.
    fn run(&self, chat: &str, id: &str, prompt: &str, cwd: &str, spec: Option<WorktreeSpec>) {
        let request = RunRequest {
            turn_origin: Default::default(),
            prompt: prompt.into(),
            harness: Some(HarnessId::Graff),
            model: None,
            reasoning: None,
            model_options: Default::default(),
            cwd: cwd.into(),
            sandbox: SandboxLevel::WorkspaceWrite,
            auto_approve: true,
            attachments: Vec::new(),
            resume: None,
            worktree: spec,
            prompt_quotes: Vec::new(),
        };
        self.core
            .doc_host
            .queue_command(
                chat,
                SessionCommandPayload::Run {
                    request,
                    message_id: id.into(),
                },
            )
            .unwrap();
    }

    fn events(&self, chat: &str) -> Vec<AgentEvent> {
        self.core
            .sessions
            .journal_events(chat)
            .unwrap_or_default()
            .into_iter()
            .map(|(_, event)| event)
            .collect()
    }

    fn done(&self, chat: &str) -> Vec<DoneStatus> {
        self.events(chat)
            .into_iter()
            .filter_map(|event| match event {
                AgentEvent::Done { status, .. } => Some(status),
                _ => None,
            })
            .collect()
    }

    async fn wait_done(&self, chat: &str, turns: usize) {
        wait_for(|| self.done(chat).len() >= turns, &format!("{turns} turns")).await;
    }

    fn errors(&self, chat: &str) -> Vec<String> {
        self.events(chat)
            .into_iter()
            .filter_map(|event| match event {
                AgentEvent::Error { message } => Some(message),
                AgentEvent::Done {
                    error: Some(error), ..
                } => Some(error),
                _ => None,
            })
            .collect()
    }

    /// The fake graff's record: launches, creations, collisions, prompts.
    fn log(&self) -> Vec<serde_json::Value> {
        std::fs::read_to_string(Path::new(&self.repo).join(".git/fake-graff.jsonl"))
            .unwrap_or_default()
            .lines()
            .map(|line| serde_json::from_str(line).unwrap())
            .collect()
    }

    fn logged(&self, event: &str, field: &str) -> Vec<String> {
        self.log()
            .iter()
            .filter(|entry| entry["event"] == event)
            .map(|entry| entry[field].as_str().unwrap_or_default().to_owned())
            .collect()
    }

    fn created(&self) -> Vec<String> {
        self.logged("create", "name")
    }

    /// Where the agent ran the prompt containing `text`.
    fn prompt_cwd(&self, text: &str) -> PathBuf {
        let entry = self
            .log()
            .into_iter()
            .rev()
            .find(|entry| {
                entry["event"] == "prompt" && entry["text"].as_str().unwrap().contains(text)
            })
            .unwrap_or_else(|| panic!("no prompt {text:?} in {:#?}", self.log()));
        canonical(entry["cwd"].as_str().unwrap())
    }

    fn chat_cwd(&self, chat: &str) -> PathBuf {
        canonical(
            &self
                .core
                .workspace
                .chat(chat)
                .unwrap()
                .unwrap()
                .cwd
                .unwrap(),
        )
    }

    /// Queue a message while `[hold]` runs, then "Send now" it.
    async fn send_now_during_a_held_turn(&self, held: &str, follow_up: &str) {
        self.core
            .doc_host
            .queue_message(CHAT, held, Vec::new())
            .unwrap();
        wait_for(
            || {
                self.logged("prompt", "text")
                    .iter()
                    .any(|p| p.contains(held))
            },
            "the held turn to start",
        )
        .await;
        let id = self
            .core
            .doc_host
            .queue_message(CHAT, follow_up, Vec::new())
            .unwrap();
        assert!(
            self.core.doc_host.send_queued_now(CHAT, &id).await.unwrap(),
            "the queued follow-up was sent now"
        );
    }
}

fn canonical(path: &str) -> PathBuf {
    std::fs::canonicalize(path).unwrap_or_else(|_| PathBuf::from(path))
}

async fn wait_for(mut predicate: impl FnMut() -> bool, what: &str) {
    let deadline = tokio::time::Instant::now() + Duration::from_secs(30);
    while !predicate() {
        assert!(
            tokio::time::Instant::now() < deadline,
            "timed out waiting for {what}"
        );
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
}

/// The issue's sequence: a turn running in the chat's tree is interrupted by
/// "Send now", and the follow-up starts in the same tree, created once.
#[tokio::test(flavor = "multi_thread")]
async fn graff_send_now_after_an_interrupt_reuses_the_chat_tree() {
    let rig = Rig::new().await;
    let name = default_name(CHAT);
    rig.run(
        CHAT,
        "m1",
        "Start the login fix",
        &rig.repo,
        Some(rig.spec(None)),
    );
    rig.wait_done(CHAT, 1).await;
    let tree = canonical(&rig.tree(&name));
    assert_eq!(rig.chat_cwd(CHAT), tree);

    rig.send_now_during_a_held_turn("[hold] keep going", "Send this now")
        .await;
    rig.wait_done(CHAT, 3).await;

    assert_eq!(rig.errors(CHAT), Vec::<String>::new());
    assert_eq!(
        rig.done(CHAT),
        vec![
            DoneStatus::Completed,
            DoneStatus::Interrupted,
            DoneStatus::Completed
        ]
    );
    assert_eq!(rig.prompt_cwd("[hold] keep going"), tree);
    assert_eq!(rig.prompt_cwd("Send this now"), tree);
    assert_eq!(rig.created(), vec![name], "the tree was created once");
    assert_eq!(rig.logged("collision", "name"), Vec::<String>::new());
    rig.core.shutdown().await;
}

/// Graff moved the session into another of its trees mid-turn. The queue
/// and "Send now" rebuild the request with the first turn's directive, whose
/// name is the old tree; the follow-ups must stay where the chat runs now.
#[tokio::test(flavor = "multi_thread")]
async fn graff_follow_ups_stay_in_the_tree_graff_moved_the_chat_to() {
    let rig = Rig::new().await;
    let name = default_name(CHAT);
    rig.run(
        CHAT,
        "m1",
        "Start, then [switch:login-redirect]",
        &rig.repo,
        Some(rig.spec(None)),
    );
    rig.wait_done(CHAT, 1).await;
    let moved = canonical(&rig.tree("login-redirect"));
    wait_for(
        || rig.chat_cwd(CHAT) == moved,
        "the chat to follow Graff's move",
    )
    .await;

    rig.send_now_during_a_held_turn("[hold] keep going", "Send this now")
        .await;
    rig.wait_done(CHAT, 3).await;

    assert_eq!(rig.errors(CHAT), Vec::<String>::new());
    assert_eq!(rig.prompt_cwd("[hold] keep going"), moved);
    assert_eq!(rig.prompt_cwd("Send this now"), moved);
    assert_eq!(rig.chat_cwd(CHAT), moved);
    assert_eq!(rig.created(), vec![name, "login-redirect".to_owned()]);
    rig.core.shutdown().await;
}

/// The chat's tree folder was deleted by hand; its branch, with the chat's
/// commit, survived. Follow-ups by "Send now" (which carries the tree
/// directive) and by the composer (which runs in the tree's path) check that
/// branch out again and continue on it; nothing is created and the branch
/// is never moved.
#[tokio::test(flavor = "multi_thread")]
async fn graff_follow_up_restores_a_tree_folder_deleted_by_hand() {
    let rig = Rig::new().await;
    let name = default_name(CHAT);
    let branch = format!("worktree-{name}");
    rig.run(
        CHAT,
        "m1",
        "Start the login fix",
        &rig.repo,
        Some(rig.spec(None)),
    );
    rig.wait_done(CHAT, 1).await;
    let tree = rig.tree(&name);
    git(
        &tree,
        &["commit", "--allow-empty", "-m", "Fix the login redirect"],
    );
    let work = git(&tree, &["rev-parse", "HEAD"]);

    std::fs::remove_dir_all(&tree).unwrap();
    rig.core
        .doc_host
        .queue_message(CHAT, "Continue after the folder went", Vec::new())
        .unwrap();
    rig.wait_done(CHAT, 2).await;
    assert_eq!(rig.errors(CHAT), Vec::<String>::new());
    assert_eq!(
        rig.prompt_cwd("Continue after the folder went"),
        canonical(&tree)
    );
    assert_eq!(
        git(&tree, &["rev-parse", "HEAD"]),
        work,
        "the chat's commit is there"
    );

    std::fs::remove_dir_all(&tree).unwrap();
    rig.run(CHAT, "m3", "Continue from the composer", &tree, None);
    rig.wait_done(CHAT, 3).await;
    assert_eq!(rig.errors(CHAT), Vec::<String>::new());
    assert_eq!(
        rig.prompt_cwd("Continue from the composer"),
        canonical(&tree)
    );
    assert_eq!(git(&tree, &["rev-parse", "HEAD"]), work);
    assert_eq!(
        git(&rig.repo, &["rev-parse", &branch]),
        work,
        "the branch never moved"
    );
    assert_eq!(rig.created(), vec![name], "nothing was created again");
    rig.core.shutdown().await;
}

/// Branch `worktree-<name>` exists, no folder, and no chat runs in it: it
/// isn't this chat's. The chat gets a fresh tree, keeps it on its
/// follow-ups, and the stray branch is left as it was.
#[tokio::test(flavor = "multi_thread")]
async fn graff_first_run_leaves_a_branch_no_chat_owns_alone() {
    let rig = Rig::new().await;
    let name = default_name(CHAT);
    let stray = format!("worktree-{name}");
    git(&rig.repo, &["branch", &stray, "main"]);
    let stray_head = git(&rig.repo, &["rev-parse", &stray]);

    rig.run(
        CHAT,
        "m1",
        "Start the login fix",
        &rig.repo,
        Some(rig.spec(None)),
    );
    rig.wait_done(CHAT, 1).await;
    let fresh = format!("{name}-2");
    assert_eq!(rig.errors(CHAT), Vec::<String>::new());
    assert_eq!(rig.chat_cwd(CHAT), canonical(&rig.tree(&fresh)));

    rig.send_now_during_a_held_turn("[hold] keep going", "Send this now")
        .await;
    rig.wait_done(CHAT, 3).await;
    assert_eq!(rig.errors(CHAT), Vec::<String>::new());
    assert_eq!(
        rig.prompt_cwd("Send this now"),
        canonical(&rig.tree(&fresh))
    );
    assert_eq!(rig.created(), vec![fresh]);
    assert_eq!(git(&rig.repo, &["rev-parse", &stray]), stray_head);
    assert!(!Path::new(&rig.tree(&name)).exists());
    rig.core.shutdown().await;
}

/// Two chats asking for one name (a stale or explicit directive): the second
/// chat gets a tree of its own instead of running in the first chat's.
#[tokio::test(flavor = "multi_thread")]
async fn graff_chat_never_runs_in_another_chats_tree() {
    let rig = Rig::new().await;
    let name = default_name(CHAT);
    rig.run(
        CHAT,
        "m1",
        "Start the login fix",
        &rig.repo,
        Some(rig.spec(None)),
    );
    rig.wait_done(CHAT, 1).await;
    let first = canonical(&rig.tree(&name));
    assert_eq!(rig.chat_cwd(CHAT), first);

    let other = "chat-graff-followup-other";
    rig.create_chat(other).await;
    rig.run(
        other,
        "o1",
        "Fix the signup form",
        &rig.repo,
        Some(rig.spec(Some(&name))),
    );
    rig.wait_done(other, 1).await;

    assert_eq!(rig.errors(other), Vec::<String>::new());
    let second = canonical(&rig.tree(&format!("{name}-2")));
    assert_eq!(rig.prompt_cwd("Fix the signup form"), second);
    assert_eq!(rig.chat_cwd(other), second);
    assert_eq!(rig.chat_cwd(CHAT), first, "the first chat keeps its tree");
    assert_eq!(rig.created(), vec![name.clone(), format!("{name}-2")]);
    rig.core.shutdown().await;
}

/// Both the chat's tree folder and its `worktree-<name>` branch were removed
/// outside the app. A composer follow-up still carrying the old tree path
/// (`worktree = None`) must recreate the tree instead of failing to spawn in
/// a deleted directory.
#[tokio::test(flavor = "multi_thread")]
async fn graff_composer_follow_up_recreates_tree_when_folder_and_branch_are_both_gone() {
    let rig = Rig::new().await;
    let name = default_name(CHAT);
    let branch = format!("worktree-{name}");
    rig.run(
        CHAT,
        "m1",
        "Start the login fix",
        &rig.repo,
        Some(rig.spec(None)),
    );
    rig.wait_done(CHAT, 1).await;
    let tree = rig.tree(&name);

    std::fs::remove_dir_all(&tree).unwrap();
    git(&rig.repo, &["worktree", "prune"]);
    git(&rig.repo, &["branch", "-D", &branch]);

    rig.run(
        CHAT,
        "m2",
        "Continue after folder and branch went",
        &tree,
        None,
    );
    rig.wait_done(CHAT, 2).await;

    assert_eq!(rig.errors(CHAT), Vec::<String>::new());
    assert_eq!(
        rig.prompt_cwd("Continue after folder and branch went"),
        canonical(&tree)
    );
    assert!(Path::new(&tree).exists());
    rig.core.shutdown().await;
}
