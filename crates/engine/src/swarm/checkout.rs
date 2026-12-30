//! Detached worktrees for builders. Never use the project index as scratch.
use anyhow::{Context, Result, ensure};
use std::{
    fs,
    io::{Read, Seek, Write},
    path::{Path, PathBuf},
    process::{Command, Stdio},
    time::Duration,
};

const MAX_PATCH: usize = 256 * 1024;
const OWNER: &str = "codegraff-swarm-owner";

fn command(dir: &Path) -> Command {
    let mut cmd = Command::new("git");
    #[cfg(windows)]
    {
        use std::os::windows::process::CommandExt;
        cmd.creation_flags(0x08000000);
    }
    for key in [
        "GIT_DIR",
        "GIT_WORK_TREE",
        "GIT_INDEX_FILE",
        "GIT_COMMON_DIR",
        "GIT_OBJECT_DIRECTORY",
        "GIT_ALTERNATE_OBJECT_DIRECTORIES",
        "GIT_CONFIG_COUNT",
        "GIT_CONFIG_PARAMETERS",
        "GIT_NAMESPACE",
        "GIT_EXTERNAL_DIFF",
        "GIT_DIFF_OPTS",
    ] {
        cmd.env_remove(key);
    }
    cmd.current_dir(dir)
        .args([
            "--no-optional-locks",
            "-c",
            "core.hooksPath=/dev/null",
            "-c",
            "core.fsmonitor=false",
            "-c",
            "submodule.recurse=false",
        ])
        .env("GIT_TERMINAL_PROMPT", "0")
        .env("LC_ALL", "C")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::null());
    cmd
}

// Bound output before buffering it. Never forward Git's stderr to the chat.
fn run(cmd: &mut Command) -> Result<Vec<u8>> {
    let mut child = cmd.spawn().context("Could not start Git")?;
    let stdout = child.stdout.take().unwrap();
    let (tx, rx) = std::sync::mpsc::channel();
    std::thread::spawn(move || {
        let mut out = Vec::new();
        let result = stdout.take(MAX_PATCH as u64 + 1).read_to_end(&mut out);
        let _ = tx.send(result.map(|_| out));
    });
    let result = rx.recv_timeout(Duration::from_secs(90));
    if !matches!(&result, Ok(Ok(bytes)) if bytes.len() <= MAX_PATCH) {
        let _ = child.kill();
    }
    let status = child.wait()?;
    let bytes = result.context("Git timed out")??;
    ensure!(
        bytes.len() <= MAX_PATCH,
        "Swarm changes exceed 256 KiB. Try a smaller task."
    );
    ensure!(status.success(), "Git could not complete the operation");
    Ok(bytes)
}

fn git_path(dir: &Path, flag: &str) -> Result<PathBuf> {
    let bytes = run(command(dir).args(["rev-parse", flag]))?;
    let path = std::str::from_utf8(&bytes)?.trim_end_matches(['\r', '\n']);
    Ok(dir.join(path).canonicalize()?)
}

fn check_sha(sha: &str) -> Result<()> {
    ensure!(
        matches!(sha.len(), 40 | 64) && sha.bytes().all(|b| b.is_ascii_hexdigit()),
        "Invalid swarm base"
    );
    Ok(())
}

pub(super) fn base(root: &Path) -> Result<String> {
    ensure!(
        git_path(root, "--show-toplevel").context("Open a Git project to build changes.")?
            == root.canonicalize()?,
        "Open the root of the Git project to build changes."
    );
    let sha = String::from_utf8(
        run(command(root).args(["rev-parse", "--verify", "HEAD^{commit}"]))
            .context("Commit the project once before starting a build.")?,
    )?;
    let sha = sha.trim();
    check_sha(sha)?;
    ensure!(
        run(command(root).args([
            "status",
            "--porcelain=v1",
            "-z",
            "--untracked-files=normal",
            "--ignore-submodules=none"
        ]))?
        .is_empty(),
        "The project has local changes. Commit or stash them first."
    );
    Ok(sha.to_owned())
}

pub(super) fn create(root: &Path, base: &str, dir: &Path) -> Result<()> {
    check_sha(base)?;
    ensure!(dir.is_absolute(), "Expected an absolute worktree path");
    let parent = dir.parent().context("Missing swarm worktree parent")?;
    let root_path = root.canonicalize()?;
    let ancestor = parent
        .ancestors()
        .find(|p| p.exists())
        .context("Missing swarm worktree parent")?;
    ensure!(
        !ancestor.canonicalize()?.starts_with(&root_path),
        "The swarm worktree must be outside the project"
    );
    fs::create_dir_all(parent)?;
    ensure!(
        !parent.canonicalize()?.starts_with(&root_path),
        "The swarm worktree must be outside the project"
    );
    fs::create_dir(dir).context("Could not reserve a new swarm worktree folder")?;
    if let Err(err) = run(command(root)
        .args(["worktree", "add", "--quiet", "--detach"])
        .arg(dir)
        .arg(base))
    {
        let _ = fs::remove_dir(dir);
        return Err(err.context("Could not create the isolated Git worktree"));
    }
    // Keep the marker outside the worktree, in its per-checkout Git admin folder.
    let marked = (|| -> Result<()> {
        let owner = git_path(dir, "--absolute-git-dir")?.join(OWNER);
        let mut file = fs::File::create_new(owner)?;
        serde_json::to_writer(&mut file, &(root_path, dir.canonicalize()?))?;
        Ok(())
    })();
    if marked.is_err() {
        let _ = run(command(root)
            .args(["worktree", "remove", "--force"])
            .arg(dir));
    }
    marked
}

fn check_patch(bytes: &[u8]) -> Result<()> {
    ensure!(
        bytes.len() <= MAX_PATCH,
        "Swarm changes exceed 256 KiB. Try a smaller task."
    );
    let text = std::str::from_utf8(bytes).context("Swarm builds require UTF-8 changes.")?;
    ensure!(
        !text.contains('\0')
            && !text.lines().any(|line| {
                line.starts_with("Binary files ")
                    || line == "GIT binary patch"
                    || (["new ", "old ", "deleted ", "index "]
                        .iter()
                        .any(|prefix| line.starts_with(prefix))
                        && (line.ends_with(" 120000") || line.ends_with(" 160000")))
            }),
        "Swarm builds can only apply text files. Remove binary, symlink or submodule changes."
    );
    Ok(())
}

fn diff(dir: &Path, index: &Path, base: &str) -> Result<Vec<u8>> {
    let bytes = run(command(dir).env("GIT_INDEX_FILE", index).args([
        "diff",
        "--cached",
        "--no-ext-diff",
        "--no-textconv",
        "--no-color",
        "--no-renames",
        "--src-prefix=a/",
        "--dst-prefix=b/",
        base,
        "--",
    ]))?;
    check_patch(&bytes)?;
    Ok(bytes)
}

fn seed(dir: &Path, base: &str, index: &Path) -> Result<()> {
    check_sha(base)?;
    owner(dir)?;
    run(command(dir)
        .env("GIT_INDEX_FILE", index)
        .args(["read-tree", base]))?;
    Ok(())
}

pub(super) fn collect(dir: &Path, base: &str) -> Result<Vec<u8>> {
    let scratch = tempfile::tempdir()?;
    let index = scratch.path().join("index");
    seed(dir, base, &index)?;
    // Graff saves the ACP effort selector here, including for read-only runs.
    // Leave any tracked copy at its base value in the scratch index.
    run(command(dir).env("GIT_INDEX_FILE", &index).args([
        "add",
        "--all",
        "--",
        ".",
        ":(top,exclude,literal).harness/settings.json",
    ]))?;
    diff(dir, &index, base)
}

fn apply_patch(dir: &Path, index: Option<&Path>, patch: &[u8]) -> Result<()> {
    check_patch(patch)?;
    if patch.is_empty() {
        return Ok(());
    }
    let mut file = tempfile::tempfile()?;
    file.write_all(patch)?;
    file.rewind()?;
    let mut cmd = command(dir);
    cmd.args(["apply", "--whitespace=nowarn"]).stdin(file);
    if let Some(index) = index {
        cmd.env("GIT_INDEX_FILE", index).arg("--cached");
    }
    run(&mut cmd)?;
    Ok(())
}

pub(super) fn combine(dir: &Path, sha: &str, patches: &[Vec<u8>]) -> Result<Vec<u8>> {
    ensure!(base(dir)? == sha, "The integration worktree has changed.");
    let scratch = tempfile::tempdir()?;
    let index = scratch.path().join("index");
    seed(dir, sha, &index)?;
    // A conflict discards only the throwaway index. The verifier sees either
    // all the proposed edits in one worktree or none of them.
    for (i, patch) in patches.iter().enumerate() {
        ensure!(
            patch.is_empty() || !patches[..i].contains(patch),
            "Two workers made identical changes. Split the task and try again."
        );
        apply_patch(dir, Some(&index), patch)
            .context("Worker changes conflict. Try separate file assignments.")?;
    }
    let patch = diff(dir, &index, sha)?;
    apply_patch(dir, None, &patch).context("Could not prepare the combined changes for review.")?;
    Ok(patch)
}

pub(super) fn apply(root: &Path, sha: &str, patch: &[u8]) -> Result<()> {
    ensure!(
        base(root)? == sha,
        "The project HEAD changed. Start a new build."
    );
    apply_patch(root, None, patch)
        .context("Could not apply the proposed changes. Check the project and try again.")
}

fn owner(dir: &Path) -> Result<PathBuf> {
    ensure!(
        !dir.is_symlink() && dir.join(".git").is_file(),
        "Expected a linked swarm worktree"
    );
    let admin = git_path(dir, "--absolute-git-dir")?;
    let (root, checkout): (PathBuf, PathBuf) =
        serde_json::from_reader(fs::File::open(admin.join(OWNER))?.take(32768))?;
    ensure!(
        checkout == dir.canonicalize()? && checkout != root,
        "Worktree is not managed by this swarm"
    );
    let managed = git_path(&root, "--git-common-dir")?.join("worktrees");
    ensure!(
        admin.parent() == Some(managed.as_path()),
        "Worktree belongs to a different project"
    );
    Ok(root)
}

pub(super) fn remove(root: &Path, dir: &Path) -> Result<()> {
    ensure!(
        owner(dir)? == root.canonicalize()?,
        "Worktree belongs to a different project"
    );
    run(command(root)
        .args(["worktree", "remove", "--force"])
        .arg(dir))
    .context("Could not remove the isolated swarm worktree")?;
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::{fs, path::PathBuf, process::Command};

    fn git(path: &Path, args: &[&str]) -> String {
        let out = Command::new("git")
            .current_dir(path)
            .args(args)
            .env("GIT_CONFIG_GLOBAL", path.join("unused-config"))
            .env("GIT_CONFIG_NOSYSTEM", "1")
            .env("GIT_AUTHOR_NAME", "Synthetic Tester")
            .env("GIT_AUTHOR_EMAIL", "tester@example.invalid")
            .env("GIT_COMMITTER_NAME", "Synthetic Tester")
            .env("GIT_COMMITTER_EMAIL", "tester@example.invalid")
            .env_remove("GIT_WORK_TREE")
            .env_remove("GIT_DIR")
            .env_remove("GIT_INDEX_FILE")
            .output()
            .unwrap();
        assert!(
            out.status.success(),
            "{args:?} failed: {}",
            String::from_utf8_lossy(&out.stderr)
        );
        String::from_utf8(out.stdout).unwrap().trim().to_owned()
    }

    fn repo() -> (tempfile::TempDir, PathBuf, String) {
        let temp = tempfile::tempdir().unwrap();
        let root = temp.path().join("example project");
        fs::create_dir(&root).unwrap();
        git(&root, &["init", "-q"]);
        git(&root, &["config", "core.autocrlf", "false"]);
        fs::write(root.join("guide.txt"), "start\n").unwrap();
        fs::write(root.join("old.txt"), "old\n").unwrap();
        git(&root, &["add", "."]);
        git(&root, &["commit", "-qm", "Synthetic base"]);
        let sha = git(&root, &["rev-parse", "HEAD"]);
        assert_eq!(base(&root).unwrap(), sha);
        (temp, root, sha)
    }

    #[test]
    fn workers_propose_one_diff_without_touching_the_original() {
        let (temp, root, sha) = repo();
        let a = temp.path().join("worker one");
        let b = temp.path().join("worker two");
        let integration = temp.path().join("integration");
        for dir in [&a, &b, &integration] {
            create(&root, &sha, dir).unwrap();
            assert_eq!(git(dir, &["rev-parse", "--abbrev-ref", "HEAD"]), "HEAD");
            assert_eq!(git(dir, &["rev-parse", "HEAD"]), sha);
        }
        fs::write(a.join("guide.txt"), "staged\n").unwrap();
        git(&a, &["add", "guide.txt"]);
        fs::remove_file(a.join("old.txt")).unwrap();
        assert_eq!(fs::read_to_string(b.join("guide.txt")).unwrap(), "start\n");
        fs::write(b.join("new file.txt"), "added\n").unwrap();
        let patches = [collect(&a, &sha).unwrap(), collect(&b, &sha).unwrap()];
        let combined = combine(&integration, &sha, &patches).unwrap();
        assert_eq!(
            fs::read_to_string(integration.join("guide.txt")).unwrap(),
            "staged\n"
        );
        assert_eq!(
            fs::read_to_string(integration.join("new file.txt")).unwrap(),
            "added\n"
        );
        assert!(!integration.join("old.txt").exists());
        assert_eq!(git(&root, &["status", "--porcelain"]), "");
        for dir in [&a, &b, &integration] {
            remove(&root, dir).unwrap();
            assert!(!dir.exists());
        }

        apply(&root, &sha, &combined).unwrap();
        assert_eq!(
            fs::read_to_string(root.join("guide.txt")).unwrap(),
            "staged\n"
        );
        assert_eq!(
            fs::read_to_string(root.join("new file.txt")).unwrap(),
            "added\n"
        );
        assert!(!root.join("old.txt").exists());
        assert_eq!(git(&root, &["rev-parse", "HEAD"]), sha);
    }

    #[test]
    fn swarm_checkout_omits_only_agent_effort_settings() {
        for tracked in [false, true] {
            let (temp, root, mut sha) = repo();
            if tracked {
                fs::create_dir(root.join(".harness")).unwrap();
                fs::write(root.join(".harness/settings.json"), r#"{"effort":"low"}"#).unwrap();
                git(&root, &["add", "-f", ".harness/settings.json"]);
                git(&root, &["commit", "-qm", "Existing settings"]);
                sha = base(&root).unwrap();
            }
            let worker = temp.path().join("worker");
            create(&root, &sha, &worker).unwrap();
            fs::create_dir_all(worker.join(".harness")).unwrap();
            fs::write(
                worker.join(".harness/settings.json"),
                r#"{"effort":"ultra"}"#,
            )
            .unwrap();
            fs::write(worker.join(".harness/example.txt"), "keep this file").unwrap();
            fs::write(worker.join("settings.json"), "{}").unwrap();
            let patch = String::from_utf8(collect(&worker, &sha).unwrap()).unwrap();
            assert!(
                !patch.contains(".harness/settings.json"),
                "tracked={tracked}"
            );
            assert!(patch.contains(".harness/example.txt"));
            assert!(patch.contains("a/settings.json b/settings.json"));
            assert_eq!(base(&root).unwrap(), sha);
        }
    }

    #[test]
    fn competing_assignments_never_overwrite_the_original() {
        let (temp, root, sha) = repo();
        let integration = temp.path().join("integration");
        create(&root, &sha, &integration).unwrap();
        let patches = ["first", "second"].map(|name| {
            let dir = temp.path().join(name);
            create(&root, &sha, &dir).unwrap();
            fs::write(dir.join("guide.txt"), format!("{name}\n")).unwrap();
            collect(&dir, &sha).unwrap()
        });
        assert!(combine(&integration, &sha, &patches).is_err());
        assert_eq!(git(&root, &["status", "--porcelain"]), "");
        assert_eq!(
            fs::read_to_string(root.join("guide.txt")).unwrap(),
            "start\n"
        );
    }

    #[test]
    fn stale_or_dirty_projects_refuse_the_entire_proposal() {
        let (temp, root, sha) = repo();
        let worker = temp.path().join("worker");
        create(&root, &sha, &worker).unwrap();
        fs::write(worker.join("guide.txt"), "proposal\n").unwrap();
        let patch = collect(&worker, &sha).unwrap();
        assert!(!patch.is_empty());
        fs::write(root.join("other.txt"), "personal edit\n").unwrap();
        assert!(base(&root).is_err());
        assert!(apply(&root, &sha, &patch).is_err());
        git(&root, &["add", "other.txt"]);
        assert!(base(&root).is_err());
        assert!(apply(&root, &sha, &patch).is_err());
        git(&root, &["commit", "-qm", "Unrelated edit"]);
        assert_ne!(base(&root).unwrap(), sha);
        assert!(apply(&root, &sha, &patch).is_err());
        assert_eq!(
            fs::read_to_string(root.join("other.txt")).unwrap(),
            "personal edit\n"
        );
        assert_eq!(
            fs::read_to_string(root.join("guide.txt")).unwrap(),
            "start\n"
        );
        assert_eq!(git(&root, &["status", "--porcelain"]), "");
    }

    #[test]
    fn swarm_checkout_patch_format_and_boundaries() {
        assert!(check_patch(&vec![b'x'; MAX_PATCH]).is_ok());
        assert!(check_patch(&vec![b'x'; MAX_PATCH + 1]).is_err());
        assert!(check_patch("案内\nمرحبا\n".as_bytes()).is_ok());
        for patch in [
            &b"\xff"[..],
            b"zero\0byte",
            b"GIT binary patch\n",
            b"new file mode 120000\n",
            b"index 123..456 160000\n",
        ] {
            assert!(check_patch(patch).is_err());
        }
    }

    #[test]
    fn swarm_checkout_duplicate_changes_explain_the_collision() {
        let (temp, root, sha) = repo();
        let worker = temp.path().join("editor");
        let integration = temp.path().join("integration");
        create(&root, &sha, &worker).unwrap();
        create(&root, &sha, &integration).unwrap();
        fs::write(worker.join("guide.txt"), "once\n").unwrap();
        let patch = collect(&worker, &sha).unwrap();
        let err = combine(&integration, &sha, &[patch.clone(), patch]).unwrap_err();
        assert!(err.to_string().contains("identical changes"));
        assert_eq!(base(&integration).unwrap(), sha);
        assert_eq!(base(&root).unwrap(), sha);
    }

    #[test]
    fn swarm_checkout_wrong_project_does_not_own_managed_folder() {
        let (temp, root, sha) = repo();
        let (_other, other, _) = repo();
        let worker = temp.path().join("editor");
        create(&root, &sha, &worker).unwrap();
        fs::write(worker.join("guide.txt"), "still owned\n").unwrap();
        assert!(remove(&other, &worker).is_err());
        assert_eq!(
            fs::read_to_string(worker.join("guide.txt")).unwrap(),
            "still owned\n"
        );
        remove(&root, &worker).unwrap();
        assert!(!worker.exists());
    }

    #[test]
    fn checkout_lifecycle_respects_existing_folders_and_user_worktrees() {
        let (temp, root, sha) = repo();
        let existing = temp.path().join("existing");
        fs::create_dir(&existing).unwrap();
        assert!(create(&root, &sha, &existing).is_err());
        assert!(existing.is_dir());
        assert!(!existing.join(".git").exists());
        let user = temp.path().join("separate");
        git(
            &root,
            &["worktree", "add", "--detach", user.to_str().unwrap(), &sha],
        );
        fs::write(user.join("notes.txt"), "keep\n").unwrap();
        assert!(remove(&root, &user).is_err());
        assert_eq!(
            fs::read_to_string(user.join("notes.txt")).unwrap(),
            "keep\n"
        );
        assert!(remove(&root, &root).is_err());
        assert_eq!(base(&root).unwrap(), sha);
    }
}
