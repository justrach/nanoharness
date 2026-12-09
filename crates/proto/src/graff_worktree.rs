//! Graff-owned git worktrees. `graff -w <name>` creates (or reuses)
//! `<root>/.graff/worktrees/<name>` on branch `worktree-<name>`, runs the
//! checkout's `.graff/workspace.toml` setup there, and lands it back with
//! `graff worktree merge <name>` from `<root>`. Named trees are never reaped
//! between runs, so a chat can keep one across turns.

const MARKER: &str = "/.graff/worktrees/";

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct GraffWorktree {
    /// The main checkout the tree belongs to (where `graff worktree` runs).
    pub root: String,
    /// The `-w` name; also what `graff worktree merge|archive|remove` take.
    pub name: String,
    /// Absolute path of the worktree checkout.
    pub path: String,
}

impl GraffWorktree {
    /// The Graff worktree `path` is (or is inside), if any.
    pub fn from_path(path: &str) -> Option<Self> {
        let at = path.find(MARKER)?;
        let root = &path[..at];
        let name = path[at + MARKER.len()..].split('/').next()?;
        if root.is_empty() || !valid_name(name) {
            return None;
        }
        Some(Self {
            root: root.to_owned(),
            name: name.to_owned(),
            path: Self::path_in(root, name),
        })
    }

    /// Where `graff -w <name>` launched from `root` puts its tree.
    pub fn path_in(root: &str, name: &str) -> String {
        format!("{}{MARKER}{name}", root.trim_end_matches('/'))
    }

    pub fn branch(&self) -> String {
        format!("worktree-{}", self.name)
    }
}

/// Where `graff -w` must launch for a run whose cwd is `cwd`: the main
/// checkout. A follow-up can carry the chat's re-homed cwd, the tree itself,
/// and `-w` from inside it asks Graff for a nested tree on a branch that is
/// already checked out, which fails with a name collision.
pub fn launch_root(cwd: &str) -> &str {
    match cwd.find(MARKER) {
        Some(at) if GraffWorktree::from_path(cwd).is_some() => &cwd[..at],
        _ => cwd,
    }
}

/// What one checkout holds for the Graff trees a run could ask for, by tree
/// name. Graff's `-w <name>` reuses `<root>/.graff/worktrees/<name>` when that
/// folder exists; otherwise it creates the tree on a new branch
/// `worktree-<name>` and refuses ("already a worktree or branch") when that
/// branch exists.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct TreeFacts {
    /// Names with a folder at `<root>/.graff/worktrees/<name>`.
    pub folders: std::collections::HashSet<String>,
    /// Names whose branch `worktree-<name>` exists, with the folder that has
    /// it checked out when that folder still exists.
    pub branches: std::collections::HashMap<String, Option<String>>,
    /// Names whose tree another chat runs in.
    pub others: std::collections::HashSet<String>,
}

/// Which tree a run launches `graff -w` with (#234).
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum TreePlan {
    /// `-w <name>`: Graff reuses its folder, or creates the tree when neither
    /// the folder nor the branch exists.
    Use(String),
    /// The chat's tree folder is gone and its branch has no checkout: check
    /// the branch out there again (no new branch, no reset), then `-w <name>`
    /// reuses it.
    Reattach(String),
    /// The chat's branch is checked out in another folder, `at`.
    Moved { name: String, at: String },
}

/// The tree for a run that wants `wanted`. `ours`: the chat already runs in
/// that tree (its row points there), so its folder and branch are the chat's
/// own and are reused, never created again. Any other name is the chat's
/// only while no other chat runs in it and Graff can use it: a folder Graff
/// can reuse, or neither folder nor branch. A branch with no folder, or a
/// tree another chat runs in, belongs to someone else, so the run gets the
/// first free `<wanted>-<n>` instead and leaves that branch alone.
pub fn plan_tree(wanted: &str, ours: bool, facts: &TreeFacts) -> TreePlan {
    let folder = |name: &str| facts.folders.contains(name);
    if ours && !folder(wanted) {
        return match facts.branches.get(wanted) {
            Some(Some(at)) => TreePlan::Moved {
                name: wanted.to_owned(),
                at: at.clone(),
            },
            Some(None) => TreePlan::Reattach(wanted.to_owned()),
            None => TreePlan::Use(wanted.to_owned()),
        };
    }
    let taken = |name: &str| {
        facts.others.contains(name) || (!folder(name) && facts.branches.contains_key(name))
    };
    if ours || !taken(wanted) {
        return TreePlan::Use(wanted.to_owned());
    }
    TreePlan::Use(
        (2..=999)
            .map(|n| {
                let suffix = format!("-{n}");
                let keep = wanted.len().min(64 - suffix.len());
                format!("{}{suffix}", &wanted[..keep])
            })
            .find(|name| valid_name(name) && !taken(name))
            .unwrap_or_else(|| wanted.to_owned()),
    )
}

/// Graff's `-w` name rule: 1–64 of `[A-Za-z0-9._-]`.
pub fn valid_name(name: &str) -> bool {
    (1..=64).contains(&name.len())
        && name
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

/// Legacy name, retained for compatibility with existing checkouts.
pub fn name_for_chat(chat_id: &str) -> String {
    let short: String = chat_id
        .chars()
        .filter(char::is_ascii_alphanumeric)
        .take(12)
        .collect::<String>()
        .to_ascii_lowercase();
    if short.is_empty() {
        "harness-chat".into()
    } else {
        format!("harness-{short}")
    }
}

/// A new tree gets a stable, opaque digest of the full chat id with no prompt
/// text, so auto-generated Git branch names (`worktree-<name>`) never leak
/// first-message content. Existing trees and explicit user names stay unchanged.
pub fn default_name(chat_id: &str) -> String {
    // FNV-1a has an explicitly stable algorithm, unlike DefaultHasher. Hash all
    // bytes: UUIDv7 ids share prefixes, and filtering punctuation/case loses ids.
    let digest = chat_id
        .as_bytes()
        .iter()
        .fold(0xcbf29ce484222325_u64, |hash, byte| {
            (hash ^ u64::from(*byte)).wrapping_mul(0x100000001b3)
        });
    format!("{digest:016x}")
}

/// Returns [`default_name`]`(chat_id)` regardless of `_task` so callers passing
/// prompt text cannot embed message content into the worktree or branch name.
pub fn name_for_task(chat_id: &str, _task: &str) -> String {
    default_name(chat_id)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn parses_graff_worktree_paths() {
        let tree = GraffWorktree::from_path("/repo/.graff/worktrees/harness-ab12").unwrap();
        assert_eq!(tree.root, "/repo");
        assert_eq!(tree.name, "harness-ab12");
        assert_eq!(tree.path, "/repo/.graff/worktrees/harness-ab12");
        assert_eq!(tree.branch(), "worktree-harness-ab12");
        let inside = GraffWorktree::from_path("/repo/.graff/worktrees/x/src/lib.rs").unwrap();
        assert_eq!(inside.path, "/repo/.graff/worktrees/x");
        assert_eq!(GraffWorktree::path_in("/repo/", "x"), "/repo/.graff/worktrees/x");
        for other in ["/repo", "/repo/.graff/worktrees/", "/.graff/worktrees/x", "/r/.graff/worktrees/bad name"] {
            assert_eq!(GraffWorktree::from_path(other), None, "{other}");
        }
    }

    #[test]
    fn worktree_runs_launch_from_the_main_checkout() {
        assert_eq!(launch_root("/repo"), "/repo");
        assert_eq!(launch_root("/repo/.graff/worktrees/harness-ab12"), "/repo");
        assert_eq!(
            launch_root("/repo/.graff/worktrees/harness-ab12/src"),
            "/repo"
        );
        assert_eq!(
            launch_root("/repo/.graff/worktrees/bad name"),
            "/repo/.graff/worktrees/bad name"
        );
    }

    fn facts(folders: &[&str], branches: &[(&str, Option<&str>)], others: &[&str]) -> TreeFacts {
        TreeFacts {
            folders: folders.iter().map(|s| s.to_string()).collect(),
            branches: branches
                .iter()
                .map(|(name, at)| (name.to_string(), at.map(str::to_owned)))
                .collect(),
            others: others.iter().map(|s| s.to_string()).collect(),
        }
    }

    #[test]
    fn a_chat_reuses_its_own_tree_and_never_creates_it_again() {
        let use_ = |name: &str| TreePlan::Use(name.into());
        // Folder and branch there: reuse.
        let both = facts(&["t"], &[("t", Some("/r/.graff/worktrees/t"))], &[]);
        assert_eq!(plan_tree("t", true, &both), use_("t"));
        // Another chat pointing at it too does not take it away.
        let shared = facts(&["t"], &[("t", Some("/r/.graff/worktrees/t"))], &["t"]);
        assert_eq!(plan_tree("t", true, &shared), use_("t"));
        // Folder deleted by hand, branch kept: check it out again.
        let deleted = facts(&[], &[("t", None)], &[]);
        assert_eq!(
            plan_tree("t", true, &deleted),
            TreePlan::Reattach("t".into())
        );
        // Branch checked out somewhere else: say where.
        let moved = facts(&[], &[("t", Some("/elsewhere"))], &[]);
        assert_eq!(
            plan_tree("t", true, &moved),
            TreePlan::Moved {
                name: "t".into(),
                at: "/elsewhere".into()
            }
        );
        // Both gone (landed and removed outside the app): Graff creates it.
        assert_eq!(plan_tree("t", true, &TreeFacts::default()), use_("t"));
    }

    #[test]
    fn a_name_someone_else_holds_gets_the_first_free_suffix() {
        let use_ = |name: &str| TreePlan::Use(name.into());
        // Nothing there, or a folder no chat runs in: the name is usable.
        assert_eq!(plan_tree("t", false, &TreeFacts::default()), use_("t"));
        let unowned_folder = facts(&["t"], &[("t", Some("/r/.graff/worktrees/t"))], &[]);
        assert_eq!(plan_tree("t", false, &unowned_folder), use_("t"));
        // A branch with no folder that no chat records: not this chat's.
        let stray = facts(&[], &[("t", None)], &[]);
        assert_eq!(plan_tree("t", false, &stray), use_("t-2"));
        // Another chat's tree.
        let other = facts(&["t"], &[("t", Some("/r/.graff/worktrees/t"))], &["t"]);
        assert_eq!(plan_tree("t", false, &other), use_("t-2"));
        // Skips suffixes that are taken too, but reuses a free folder.
        let crowded = facts(&["t", "t-3"], &[("t-2", None)], &["t"]);
        assert_eq!(plan_tree("t", false, &crowded), use_("t-3"));
        let full = facts(&["t", "t-3"], &[("t-2", None)], &["t", "t-3"]);
        assert_eq!(plan_tree("t", false, &full), use_("t-4"));
        // A 64-character name stays within Graff's limit.
        let long = "x".repeat(64);
        let TreePlan::Use(renamed) = plan_tree(&long, false, &facts(&[], &[], &[&long])) else {
            panic!("expected a fresh name");
        };
        assert_eq!(renamed, format!("{}-2", "x".repeat(62)));
        assert!(valid_name(&renamed));
    }

    #[test]
    fn default_name_never_leaks_prompt_text_and_ignores_prompt_changes() {
        let name = name_for_task(
            "chat-graff-tree",
            "The blue button still does nothing after I click it twice.",
        );
        assert_eq!(name, "1a7188e911beeb31");
        assert_eq!(name, default_name("chat-graff-tree"));
        assert_eq!(
            name,
            name_for_task("chat-graff-tree", "Unrelated prompt text")
        );
        for token in ["blue", "button", "click", "unrelated"] {
            assert!(!name.contains(token), "{name} leaked {token}");
        }
        assert!(valid_name(&name));
        assert!(!name.starts_with("harness-"));
        assert!(valid_name(&name_for_task("---", "***")));
        assert!(valid_name(&name_for_task("chat", &"x".repeat(100))));
        assert_ne!(
            name_for_task("chat-one", "Fix login"),
            name_for_task("chat-two", "Fix login")
        );
    }

    #[test]
    fn task_name_digests_are_stable_across_processes() {
        // Published FNV-1a 64-bit vectors pin the algorithm, not Rust's hasher.
        assert_eq!(name_for_task("", "Fix login"), "cbf29ce484222325");
        assert_eq!(name_for_task("a", "Fix login"), "af63dc4c8601ec8c");
        assert_eq!(name_for_task("foobar", "Fix login"), "85944171f73967e8");
    }

    #[test]
    fn task_names_distinguish_chat_ids_with_shared_uuidv7_prefixes() {
        let ids = [
            "019b1234-5678-7000-8000-000000000001",
            "019b1234-5678-7000-8000-000000000002",
            "019b1234-5678-7fff-bfff-ffffffffffff",
        ];
        let names: std::collections::HashSet<_> = ids
            .iter()
            .map(|id| name_for_task(id, "Fix login"))
            .collect();
        assert_eq!(names.len(), ids.len());
    }

    #[test]
    fn task_names_distinguish_punctuation_case_and_empty_chat_ids() {
        let ids = [
            "", "---", "...", "_", "chat-one", "chat_one", "chatone", "CHATONE", "é", "è",
        ];
        let names: std::collections::HashSet<_> = ids
            .iter()
            .map(|id| name_for_task(id, "Fix login"))
            .collect();
        assert_eq!(names.len(), ids.len());
        for name in names {
            assert!(valid_name(&name), "{name}");
            assert_eq!(name.len(), 16, "{name}");
            assert!(
                name.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')),
                "{name}"
            );
        }
    }

    #[test]
    fn task_names_fit_graff_limits_at_slug_boundaries() {
        for task in [
            "x".repeat(47),
            "x".repeat(48),
            "x".repeat(100),
            format!("{}-more", "x".repeat(46)),
            "CON".into(),
            "***".into(),
        ] {
            for id in ["", "---", "019b1234-5678-7000-8000-000000000001"] {
                let name = name_for_task(id, &task);
                assert!(valid_name(&name), "{name}");
                assert!(name.len() <= 64);
                assert!(!name.starts_with("harness-"));
                assert!(!name.contains("--"), "{name}");
                assert_eq!(name, default_name(id));
            }
        }
    }

    #[test]
    fn chat_names_are_valid_graff_names() {
        let name = name_for_chat("0199A1B2-C3D4-7e5f-8a9b-0c1d2e3f4a5b");
        assert_eq!(name, "harness-0199a1b2c3d4");
        assert!(valid_name(&name));
        assert!(valid_name(&name_for_chat("---")));
        assert!(!valid_name(&"x".repeat(65)));
        assert!(!valid_name("a/b"));
    }
}
