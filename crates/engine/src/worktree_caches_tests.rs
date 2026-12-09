// Every test works in its own tempdir: a synthetic repository, a worktrees
// root and a data dir made for it. No test reads or sweeps a real worktrees
// directory, and git here never reads the developer's own config.
use super::*;
use std::process::Command;

/// `HOME` for git in these tests: a path that does not exist.
pub(super) const NO_HOME: &str = "/nonexistent-worktree-cache-test-home";

fn run_git(cwd: &Path, args: &[&str]) -> String {
    let output = Command::new("git")
        .current_dir(cwd)
        .args(args)
        .env("HOME", NO_HOME)
        .env("XDG_CONFIG_HOME", NO_HOME)
        .env("GIT_AUTHOR_NAME", "Synthetic Tester")
        .env("GIT_AUTHOR_EMAIL", "synthetic@example.invalid")
        .env("GIT_COMMITTER_NAME", "Synthetic Tester")
        .env("GIT_COMMITTER_EMAIL", "synthetic@example.invalid")
        .env("GIT_CONFIG_NOSYSTEM", "1")
        .env("GIT_CONFIG_GLOBAL", "/dev/null")
        .env_remove("GIT_DIR")
        .env_remove("GIT_WORK_TREE")
        .env_remove("GIT_INDEX_FILE")
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "synthetic git {args:?} failed: {}",
        String::from_utf8_lossy(&output.stderr)
    );
    String::from_utf8(output.stdout).unwrap()
}

/// A canonical path git accepts as an argument: on Windows `canonicalize`
/// returns the verbatim form, which `git worktree add` cannot create.
fn canonical(path: &Path) -> std::path::PathBuf {
    let path = std::fs::canonicalize(path).unwrap();
    match path.to_str().and_then(|text| text.strip_prefix(r"\\?\")) {
        Some(plain) => plain.into(),
        None => path,
    }
}

fn write(path: &Path, content: impl AsRef<[u8]>) {
    std::fs::create_dir_all(path.parent().unwrap()).unwrap();
    std::fs::write(path, content).unwrap();
}

const GITIGNORE: &str = "target/\nnode_modules/\n.zig-cache\nzig-out/\n.next/\n";

struct Fixture {
    _temp: tempfile::TempDir,
    base: PathBuf,
    repo: PathBuf,
    root: PathBuf,
    data: PathBuf,
}

impl Fixture {
    fn new() -> Self {
        Self::with_gitignore(GITIGNORE, &[])
    }

    /// A committed repository `project` with `gitignore` and `extra` files.
    fn with_gitignore(gitignore: &str, extra: &[(&str, &str)]) -> Self {
        let temp = tempfile::tempdir().unwrap();
        let base = canonical(temp.path());
        let repo = base.join("project");
        std::fs::create_dir(&repo).unwrap();
        run_git(&repo, &["init", "-q", "-b", "main"]);
        run_git(&repo, &["config", "commit.gpgsign", "false"]);
        write(&repo.join(".gitignore"), gitignore);
        write(&repo.join("src/main.rs"), "fn main() {}\n");
        for (path, content) in extra {
            write(&repo.join(path), content);
        }
        run_git(&repo, &["add", "-A"]);
        run_git(&repo, &["commit", "-q", "-m", "initial"]);
        Self {
            _temp: temp,
            root: base.join("worktrees"),
            data: base.join("data"),
            repo,
            base,
        }
    }

    /// A linked worktree at `<root>/project/<name>`, as the engine makes them.
    fn worktree(&self, name: &str) -> PathBuf {
        let path = self.root.join("project").join(name);
        std::fs::create_dir_all(path.parent().unwrap()).unwrap();
        run_git(
            &self.repo,
            &[
                "worktree",
                "add",
                "-q",
                "-b",
                &format!("task/{name}"),
                path.to_str().unwrap(),
                "main",
            ],
        );
        path
    }

    /// Options for a sweep `days` from now (everything on disk is that old).
    fn options(&self, days: u32, dry_run: bool) -> SweepOptions {
        SweepOptions {
            worktrees_root: self.root.clone(),
            data_dir: self.data.clone(),
            idle_days: DEFAULT_IDLE_DAYS,
            now: SystemTime::now() + DAY * days,
            dry_run,
        }
    }

    fn sweep(&self, days: u32, dry_run: bool, live: Option<Vec<PathBuf>>) -> WorktreeCacheSweep {
        sweep_blocking(&self.options(days, dry_run), &move || live.clone())
    }
}

fn result_for<'a>(report: &'a WorktreeCacheSweep, worktree: &Path) -> &'a WorktreeCacheResult {
    report
        .worktrees
        .iter()
        .find(|w| Path::new(&w.path) == worktree)
        .unwrap_or_else(|| panic!("no result for {}: {report:?}", worktree.display()))
}

fn build_output(worktree: &Path) {
    write(&worktree.join("target/debug/app"), vec![7u8; 8192]);
    write(
        &worktree.join("node_modules/pkg/index.js"),
        "module.exports = 1;\n",
    );
}

#[test]
fn an_idle_worktree_loses_only_ignored_build_output() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("idle");
    build_output(&worktree);
    write(&worktree.join("apps/web/.next/cache/page"), vec![1u8; 4096]);
    write(&worktree.join("apps/web/node_modules/a.js"), "a\n");
    write(&worktree.join("notes.txt"), "untracked, not build output\n");
    write(
        &worktree.join("src/main.rs"),
        "fn main() { /* uncommitted */ }\n",
    );
    write(
        &worktree.join("src/target.rs"),
        "// a file named like build output\n",
    );

    let report = fixture.sweep(10, false, Some(Vec::new()));

    let result = result_for(&report, &worktree);
    assert_eq!(result.kept, None, "{result:?}");
    assert_eq!(
        result.removed,
        [
            "apps/web/.next",
            "apps/web/node_modules",
            "node_modules",
            "target"
        ]
    );
    assert!(result.reclaimed_bytes >= 8192, "{result:?}");
    assert_eq!(report.reclaimed_bytes, result.reclaimed_bytes);
    for gone in [
        "target",
        "node_modules",
        "apps/web/.next",
        "apps/web/node_modules",
    ] {
        assert!(!worktree.join(gone).exists(), "{gone} should be removed");
    }
    assert_eq!(
        std::fs::read_to_string(worktree.join("src/main.rs")).unwrap(),
        "fn main() { /* uncommitted */ }\n"
    );
    assert!(worktree.join("notes.txt").is_file());
    assert!(worktree.join("src/target.rs").is_file());
    assert!(worktree.join(".git").is_file());
    let status = run_git(&worktree, &["status", "--porcelain"]);
    assert!(status.contains(" M src/main.rs"), "{status}");
}

#[test]
fn a_build_directory_holding_a_tracked_file_is_kept() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("tracked");
    write(&worktree.join("target/checked-in.txt"), "tracked\n");
    run_git(&worktree, &["add", "-f", "target/checked-in.txt"]);
    run_git(
        &worktree,
        &["commit", "-q", "-m", "track a file under target"],
    );
    write(&worktree.join("target/debug/app"), vec![7u8; 8192]);

    let report = fixture.sweep(10, false, Some(Vec::new()));

    let result = result_for(&report, &worktree);
    assert!(result.removed.is_empty(), "{result:?}");
    assert!(worktree.join("target/checked-in.txt").is_file());
    assert!(worktree.join("target/debug/app").is_file());
}

#[test]
fn a_build_directory_git_does_not_ignore_is_kept() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("unignored");
    // A nested .gitignore re-includes this one node_modules.
    write(&worktree.join("web/.gitignore"), "!node_modules/\n");
    write(&worktree.join("web/node_modules/vendored.js"), "kept\n");
    write(&worktree.join("node_modules/pkg/index.js"), "removed\n");

    let report = fixture.sweep(10, false, Some(Vec::new()));

    let result = result_for(&report, &worktree);
    assert_eq!(result.removed, ["node_modules"], "{result:?}");
    assert!(worktree.join("web/node_modules/vendored.js").is_file());
}

#[cfg(unix)]
#[test]
fn symlinks_are_never_followed_or_removed_through() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("links");
    let outside = fixture.base.join("outside");
    write(&outside.join("precious.txt"), "keep\n");
    write(&outside.join("dir/file.txt"), "keep\n");
    write(&outside.join("target/build.bin"), "keep\n");
    let link = |target: &Path, at: &Path| std::os::unix::fs::symlink(target, at).unwrap();
    // Links named like build output are not build output.
    link(&outside, &worktree.join("target"));
    link(&outside, &worktree.join(".zig-cache"));
    // A link inside real build output is removed as a link, never its target.
    write(&worktree.join("node_modules/pkg/index.js"), "x\n");
    link(&outside.join("dir"), &worktree.join("node_modules/escape"));
    // A link to a directory holding build output is not walked into.
    link(&outside, &worktree.join("src/elsewhere"));

    let report = fixture.sweep(10, false, Some(Vec::new()));

    let result = result_for(&report, &worktree);
    assert_eq!(result.removed, ["node_modules"], "{result:?}");
    for kept in ["precious.txt", "dir/file.txt", "target/build.bin"] {
        assert!(outside.join(kept).is_file(), "{kept} must survive");
    }
    for link in ["target", ".zig-cache", "src/elsewhere"] {
        let meta = std::fs::symlink_metadata(worktree.join(link)).unwrap();
        assert!(meta.file_type().is_symlink(), "{link} stays a link");
    }
}

#[test]
fn a_recently_changed_worktree_is_kept() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("recent");
    build_output(&worktree);

    let report = fixture.sweep(0, false, Some(Vec::new()));

    let result = result_for(&report, &worktree);
    assert_eq!(result.kept.as_deref(), Some("recent"));
    assert!(result.removed.is_empty());
    assert!(worktree.join("target/debug/app").is_file());
}

#[test]
fn recent_writes_inside_build_output_are_seen() {
    let temp = tempfile::tempdir().unwrap();
    write(&temp.path().join("target/debug/app"), "x");
    let now = SystemTime::now();
    assert_eq!(
        recent_inside(
            &temp.path().join("target"),
            now - Duration::from_secs(3600),
            1
        ),
        Some(true)
    );
    assert_eq!(
        recent_inside(
            &temp.path().join("target"),
            now + Duration::from_secs(3600),
            2
        ),
        Some(false)
    );
    assert_eq!(recent_inside(&temp.path().join("missing"), now, 1), None);
}

#[test]
fn a_worktree_with_live_work_is_kept() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("live");
    build_output(&worktree);
    let elsewhere = fixture.base.join("elsewhere");
    std::fs::create_dir_all(&elsewhere).unwrap();

    // A chat or terminal inside the worktree.
    let report = fixture.sweep(10, false, Some(vec![worktree.join("src")]));
    assert_eq!(result_for(&report, &worktree).kept.as_deref(), Some("live"));
    // A terminal in the repository's folder under the worktrees root.
    let report = fixture.sweep(10, false, Some(vec![fixture.root.join("project")]));
    assert_eq!(result_for(&report, &worktree).kept.as_deref(), Some("live"));
    // Liveness unknown: nothing is removed.
    let report = fixture.sweep(10, false, None);
    assert_eq!(
        result_for(&report, &worktree).kept.as_deref(),
        Some("unverified")
    );
    assert!(report.shared_caches.iter().all(|c| c.reclaimed_bytes == 0));
    assert!(worktree.join("target/debug/app").is_file());
    assert!(worktree.join("node_modules/pkg/index.js").is_file());

    // Work somewhere else does not hold it.
    let report = fixture.sweep(10, false, Some(vec![elsewhere]));
    assert_eq!(
        result_for(&report, &worktree).removed,
        ["node_modules", "target"]
    );
}

#[test]
fn paths_outside_the_managed_root_are_refused() {
    let fixture = Fixture::new();
    std::fs::create_dir_all(fixture.root.join("project")).unwrap();
    let root = canonical(&fixture.root);
    // A real linked worktree, but not under the root.
    let outside = fixture.base.join("elsewhere/wt");
    std::fs::create_dir_all(outside.parent().unwrap()).unwrap();
    run_git(
        &fixture.repo,
        &[
            "worktree",
            "add",
            "-q",
            "-b",
            "task/outside",
            outside.to_str().unwrap(),
            "main",
        ],
    );
    build_output(&outside);
    assert_eq!(managed_worktree(&root, &outside), Err("outside-root"));
    assert_eq!(managed_worktree(&root, &fixture.repo), Err("outside-root"));
    assert_eq!(
        managed_worktree(&root, &root.join("project")),
        Err("not-a-worktree")
    );

    // A full repository (not a linked worktree) under the root.
    let full = root.join("project/full");
    std::fs::create_dir_all(&full).unwrap();
    run_git(&full, &["init", "-q", "-b", "main"]);
    write(&full.join(".gitignore"), "target/\n");
    write(&full.join("target/x"), "x");

    #[cfg(unix)]
    {
        // Links under the root that lead outside it.
        std::os::unix::fs::symlink(&outside, root.join("project/linked")).unwrap();
        std::os::unix::fs::symlink(outside.parent().unwrap(), root.join("other")).unwrap();
        // It resolves outside the root.
        assert_eq!(
            managed_worktree(&root, &root.join("project/linked")),
            Err("outside-root")
        );
    }

    let report = fixture.sweep(10, false, Some(Vec::new()));

    assert!(outside.join("target/debug/app").is_file());
    assert!(outside.join("node_modules/pkg/index.js").is_file());
    assert!(full.join("target/x").is_file());
    assert_eq!(
        result_for(&report, &full).kept.as_deref(),
        Some("not-a-worktree")
    );
    assert!(
        report.worktrees.iter().all(|w| w.removed.is_empty()),
        "{report:?}"
    );
}

#[test]
fn a_nested_repository_keeps_its_build_output() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("nested");
    let vendored = worktree.join("vendor/lib");
    std::fs::create_dir_all(&vendored).unwrap();
    run_git(&vendored, &["init", "-q", "-b", "main"]);
    write(&vendored.join(".gitignore"), "target/\n");
    write(&vendored.join("target/out"), "x");
    write(&worktree.join("target/debug/app"), "x");

    let report = fixture.sweep(10, false, Some(Vec::new()));

    assert_eq!(result_for(&report, &worktree).removed, ["target"]);
    assert!(vendored.join("target/out").is_file());
}

#[test]
fn a_dry_run_removes_nothing() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("dry");
    build_output(&worktree);

    let report = fixture.sweep(10, true, Some(Vec::new()));

    assert!(report.dry_run);
    let result = result_for(&report, &worktree);
    assert_eq!(result.removed, ["node_modules", "target"]);
    assert!(result.reclaimed_bytes >= 8192);
    assert!(worktree.join("target/debug/app").is_file());
    assert!(worktree.join("node_modules/pkg/index.js").is_file());
}

#[test]
fn the_stamp_allows_one_sweep_a_day() {
    let temp = tempfile::tempdir().unwrap();
    let stamp = temp.path().join("worktree-caches/last-sweep");
    let now = SystemTime::now();
    assert!(sweep_due(&stamp, now), "never swept");
    write_stamp(&stamp, now).unwrap();
    assert!(!sweep_due(&stamp, now));
    assert!(!sweep_due(&stamp, now + Duration::from_secs(23 * 3600)));
    assert!(sweep_due(&stamp, now + DAY));
    assert!(
        sweep_due(&stamp, now - Duration::from_secs(3600)),
        "future stamp"
    );
    std::fs::write(&stamp, "garbage").unwrap();
    assert!(sweep_due(&stamp, now));
}

#[tokio::test]
async fn a_sweep_stamps_the_day_and_a_dry_run_does_not() {
    let fixture = Fixture::new();
    let worktree = fixture.worktree("stamped");
    build_output(&worktree);
    let live: LivePaths = Arc::new(|| Some(Vec::new()));
    let sweeper = Sweeper::new(fixture.root.clone(), fixture.data.clone(), 3, live);
    let stamp = stamp_path(&fixture.data);

    let dry = sweeper.sweep(true).await.unwrap();
    assert!(dry.dry_run);
    assert!(!stamp.exists(), "a dry run is not the day's sweep");

    let report = sweeper.sweep(false).await.unwrap();
    // Just written, so the worktree is recent and kept.
    assert_eq!(
        result_for(&report, &worktree).kept.as_deref(),
        Some("recent")
    );
    assert!(stamp.is_file());
    assert!(!sweep_due(&stamp, SystemTime::now()));
    assert!(worktree.join("target/debug/app").is_file());
}

// Windows `canonicalize` gives `\\?\C:\…`. Reports and every comparison use
// the plain form, so a root, a worktree and a live folder written either way
// still match. Pure string rules: these run on every platform.
#[test]
fn verbatim_drive_paths_read_in_plain_form() {
    assert_eq!(
        plain_drive_path(r"\\?\C:\Users\dev\worktrees\project\chat"),
        Some(r"C:\Users\dev\worktrees\project\chat")
    );
    assert_eq!(plain_drive_path(r"\\?\d:\"), Some(r"d:\"));
    // Already plain, not Windows, or not a drive path: nothing to strip.
    for other in [
        r"C:\Users\dev",
        "/tmp/worktrees/project/chat",
        r"\\?\UNC\server\share\project",
        r"\\?\Volume{0000}\project",
        r"\\?\C:",
    ] {
        assert_eq!(plain_drive_path(other), None, "{other}");
    }
    // The plain form would name something else: stays verbatim (and so is
    // never matched, which keeps the worktree).
    for reads_differently in [
        r"\\?\C:\worktrees\project\chat.",
        r"\\?\C:\worktrees\project\chat ",
        r"\\?\C:\worktrees\CON\chat",
        r"\\?\C:\worktrees\project\nul.txt",
        r"\\?\C:\worktrees\project\Com1",
        r"\\?\C:\worktrees\project\lpt9.log",
    ] {
        assert_eq!(
            plain_drive_path(reads_differently),
            None,
            "{reads_differently}"
        );
    }
    // Names that only look like devices, multibyte names included.
    assert_eq!(
        plain_drive_path(r"\\?\C:\worktrees\console\comx\éé"),
        Some(r"C:\worktrees\console\comx\éé")
    );
}

#[test]
fn removed_directories_are_named_with_forward_slashes() {
    let nested: PathBuf = ["apps", "web", ".next"].iter().collect();
    assert_eq!(relative_name(&nested).as_deref(), Some("apps/web/.next"));
    assert_eq!(
        relative_name(Path::new("target")).as_deref(),
        Some("target")
    );
}

#[test]
fn the_switches_read_like_other_engine_toggles() {
    assert!(enabled_value(None));
    assert!(enabled_value(Some("1")));
    for off in ["0", "false", "FALSE", "no", "off", " off "] {
        assert!(!enabled_value(Some(off)), "{off}");
    }
    assert_eq!(idle_days_value(None), DEFAULT_IDLE_DAYS);
    assert_eq!(idle_days_value(Some("7")), 7);
    assert_eq!(idle_days_value(Some("0")), DEFAULT_IDLE_DAYS);
    assert_eq!(idle_days_value(Some("soon")), DEFAULT_IDLE_DAYS);
}

// ── shared Zig cache ─────────────────────────────────────────────────────────

#[cfg(unix)]
fn zig_fixture(gitignore: &str) -> Fixture {
    Fixture::with_gitignore(
        gitignore,
        &[
            ("build.zig", "// root\n"),
            ("apps/nano/build.zig", "// app\n"),
            ("apps/plain/readme.md", "no build.zig here\n"),
            ("tools/deep/build.zig", "// not a documented location\n"),
        ],
    )
}

#[cfg(unix)]
#[test]
fn new_worktrees_link_one_shared_zig_cache_when_git_ignores_the_link() {
    let fixture = zig_fixture(GITIGNORE);
    let first = fixture.worktree("first");
    let second = fixture.worktree("second");

    let linked = link_shared_zig_caches(&fixture.data, &first);
    assert_eq!(
        linked,
        [
            PathBuf::from(".zig-cache"),
            PathBuf::from("apps/nano/.zig-cache")
        ]
    );
    assert_eq!(link_shared_zig_caches(&fixture.data, &second).len(), 2);

    let target = std::fs::read_link(first.join(".zig-cache")).unwrap();
    assert!(
        target.starts_with(shared_zig_root(&fixture.data)),
        "{target:?}"
    );
    assert!(target.is_dir());
    for (worktree, dir) in [(&first, "apps/nano"), (&second, ""), (&second, "apps/nano")] {
        assert_eq!(
            std::fs::read_link(worktree.join(dir).join(".zig-cache")).unwrap(),
            target,
            "one cache per repository"
        );
    }
    assert!(!first.join("apps/plain/.zig-cache").exists());
    assert!(!first.join("tools/deep/.zig-cache").exists());
    // The links are ignored: the worktree stays clean.
    assert_eq!(run_git(&first, &["status", "--porcelain"]), "");
}

#[cfg(unix)]
#[test]
fn no_link_unless_git_would_ignore_it_and_nothing_is_there() {
    // `.zig-cache/` matches directories only; a link would show as untracked.
    let fixture = zig_fixture("target/\n.zig-cache/\n");
    let worktree = fixture.worktree("dir-only");
    assert!(link_shared_zig_caches(&fixture.data, &worktree).is_empty());
    assert!(std::fs::symlink_metadata(worktree.join(".zig-cache")).is_err());
    assert_eq!(run_git(&worktree, &["status", "--porcelain"]), "");

    // Not ignored at all.
    let fixture = zig_fixture("target/\n");
    let worktree = fixture.worktree("unignored");
    assert!(link_shared_zig_caches(&fixture.data, &worktree).is_empty());

    // No build.zig.
    let fixture = Fixture::new();
    let worktree = fixture.worktree("no-zig");
    assert!(link_shared_zig_caches(&fixture.data, &worktree).is_empty());
    assert!(!fixture.data.exists(), "nothing created");

    // A .zig-cache already there is left as it is.
    let fixture = zig_fixture(GITIGNORE);
    let worktree = fixture.worktree("existing");
    write(&worktree.join(".zig-cache/own"), "x");
    assert_eq!(
        link_shared_zig_caches(&fixture.data, &worktree),
        [PathBuf::from("apps/nano/.zig-cache")]
    );
    assert!(
        std::fs::symlink_metadata(worktree.join(".zig-cache"))
            .unwrap()
            .is_dir()
    );
}

#[cfg(unix)]
#[tokio::test]
async fn creating_a_worktree_links_the_shared_zig_cache() {
    let fixture = zig_fixture(GITIGNORE);
    let repos = crate::Repos::with_worktrees_root(&fixture.data, "device", fixture.root.clone());
    let worktree = repos
        .create_worktree_for_task(&fixture.repo, "main", "zig work")
        .await
        .unwrap();
    let link = Path::new(&worktree.path).join(".zig-cache");
    let target = std::fs::read_link(&link).unwrap();
    assert!(
        target.starts_with(shared_zig_root(&fixture.data)),
        "{target:?}"
    );
}

#[cfg(unix)]
#[test]
fn the_shared_cache_is_emptied_only_when_every_linked_worktree_is_idle() {
    let fixture = zig_fixture(GITIGNORE);
    let busy = fixture.worktree("busy");
    let idle = fixture.worktree("idle");
    link_shared_zig_caches(&fixture.data, &busy);
    link_shared_zig_caches(&fixture.data, &idle);
    let shared = std::fs::read_link(idle.join(".zig-cache")).unwrap();
    // Written through the link, as zig would.
    write(&idle.join(".zig-cache/o/abc/artifact"), vec![3u8; 8192]);
    write(&shared.join("h/manifest"), "m");

    // One linked worktree is live: the shared cache is in use.
    let report = fixture.sweep(10, false, Some(vec![busy.clone()]));
    assert_eq!(report.shared_caches.len(), 1);
    assert_eq!(report.shared_caches[0].kept.as_deref(), Some("in-use"));
    assert!(shared.join("o/abc/artifact").is_file());
    // The idle worktree's link was not removed or followed.
    assert!(
        std::fs::symlink_metadata(idle.join(".zig-cache"))
            .unwrap()
            .file_type()
            .is_symlink()
    );
    assert!(result_for(&report, &idle).removed.is_empty());

    // A dry run reports and keeps.
    let report = fixture.sweep(10, true, Some(Vec::new()));
    assert!(report.shared_caches[0].reclaimed_bytes >= 8192);
    assert!(shared.join("o/abc/artifact").is_file());

    // Everything idle: emptied, the directory and the links stay usable.
    let report = fixture.sweep(10, false, Some(Vec::new()));
    assert_eq!(report.shared_caches[0].kept, None, "{report:?}");
    assert!(report.shared_caches[0].reclaimed_bytes >= 8192);
    assert!(shared.is_dir());
    assert_eq!(std::fs::read_dir(&shared).unwrap().count(), 0);
    assert!(idle.join(".zig-cache").is_dir(), "the link still resolves");
    assert!(busy.join("build.zig").is_file());
}
