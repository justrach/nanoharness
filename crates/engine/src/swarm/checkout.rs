//! Isolated staging for a swarm build.
use anyhow::{Result, bail};
use std::path::Path;

pub(super) fn base(_root: &Path) -> Result<String> {
    bail!("Build checkout not implemented")
}

pub(super) fn create(_root: &Path, _base: &str, _dir: &Path) -> Result<()> {
    bail!("Build checkout not implemented")
}

pub(super) fn collect(_dir: &Path, _base: &str) -> Result<Vec<u8>> {
    bail!("Build checkout not implemented")
}

pub(super) fn combine(_dir: &Path, _base: &str, _patches: &[Vec<u8>]) -> Result<Vec<u8>> {
    bail!("Build checkout not implemented")
}

pub(super) fn apply(_root: &Path, _base: &str, _patch: &[u8]) -> Result<()> {
    bail!("Build checkout not implemented")
}

pub(super) fn remove(_root: &Path, _dir: &Path) -> Result<()> {
    bail!("Build checkout not implemented")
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
