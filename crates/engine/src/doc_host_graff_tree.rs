//! Which Graff-owned tree a run asks `graff acp -w` for (#234). A chat that
//! already runs in a tree keeps it on every follow-up, whichever path built
//! the request (composer, queue, "Send now", steer and answer fallbacks); a
//! tree is created only when the chat has none; and a name that someone
//! else's branch or another chat's tree holds is never reused.

use harness_proto::graff_worktree::{GraffWorktree, TreeFacts, TreePlan, plan_tree};

use super::*;

fn same_dir(left: &str, right: &str) -> bool {
    left == right
        || matches!(
            (std::fs::canonicalize(left), std::fs::canonicalize(right)),
            (Ok(left), Ok(right)) if left == right
        )
}

impl DocHost {
    /// Settle the tree for a Graff run before it dispatches. A request that
    /// carries a named tree (`WorktreeSpec::agent_name`) gets the chat's own
    /// tree when the chat runs in one under the same checkout, whatever
    /// name the request carried; a request that runs in the chat's tree
    /// directly is left alone unless that tree's folder has gone.
    pub(super) async fn resolve_graff_tree(
        &self,
        chat_id: &str,
        request: &mut harness_proto::RunRequest,
    ) -> Result<(), EngineError> {
        let Some(repos) = self.inner.repos.get() else {
            return Ok(());
        };
        let row_tree = self
            .workspace()
            .and_then(|ws| ws.chat(chat_id).ok().flatten())
            .and_then(|chat| chat.cwd)
            .and_then(|cwd| GraffWorktree::from_path(&cwd));
        let (root, wanted, ours) = match request.worktree.as_ref() {
            Some(spec) => {
                let Some(name) = spec
                    .agent_name
                    .clone()
                    .filter(|name| harness_proto::graff_worktree::valid_name(name))
                else {
                    return Ok(());
                };
                let repo = if Path::new(&spec.repo_path).is_absolute() {
                    spec.repo_path.as_str()
                } else {
                    request.cwd.as_str()
                };
                let root = harness_proto::graff_worktree::launch_root(repo).to_owned();
                match row_tree.filter(|tree| same_dir(&tree.root, &root)) {
                    Some(tree) => (tree.root, tree.name, true),
                    None => (root, name, false),
                }
            }
            None => {
                let Some(tree) = row_tree.filter(|tree| {
                    GraffWorktree::from_path(&request.cwd).is_some_and(|run| run.path == tree.path)
                }) else {
                    return Ok(());
                };
                if tokio::fs::try_exists(&tree.path).await.unwrap_or(true) {
                    return Ok(());
                }
                (tree.root, tree.name, true)
            }
        };
        let facts = self.graff_tree_facts(repos, chat_id, &root).await;
        let (name, reattached) = match plan_tree(&wanted, ours, &facts) {
            TreePlan::Use(name) => (name, false),
            TreePlan::Reattach(name) => {
                let tree = GraffWorktree::path_in(&root, &name);
                let branch = format!("worktree-{name}");
                repos
                    .reattach_worktree(Path::new(&root), Path::new(&tree), &branch)
                    .await
                    .map_err(|err| {
                        EngineError::Other(format!(
                            "This chat's Graff worktree folder {tree} is missing, and checking \
                             its branch {branch} out there again failed: {err}. The branch and \
                             its commits were left as they are. Run `git worktree add {tree} \
                             {branch}` in {root}, then send again."
                        ))
                    })?;
                tracing::info!(chat = %chat_id, %tree, %branch,
                    "restored a missing graff worktree folder from its branch");
                (name, true)
            }
            TreePlan::Moved { name, at } => {
                let tree = GraffWorktree::path_in(&root, &name);
                return Err(EngineError::Other(format!(
                    "This chat's Graff worktree branch worktree-{name} is checked out at {at}, \
                     not at {tree}, so Graff can't open it. Run `git worktree move {at} {tree}` \
                     in {root}, then send again."
                )));
            }
        };
        if name != wanted {
            tracing::info!(chat = %chat_id, %wanted, %name,
                "graff worktree name held by another branch or chat; using a fresh one");
        }
        if let Some(spec) = request.worktree.as_mut() {
            spec.agent_name = Some(name);
            spec.repo_path = root;
        } else if !reattached {
            let base = repos
                .branches(Path::new(&root))
                .await?
                .into_iter()
                .next()
                .ok_or_else(|| {
                    EngineError::Other("No committed base for a new worktree.".into())
                })?;
            request.cwd = root.clone();
            request.worktree = Some(harness_proto::WorktreeSpec {
                repo_path: root,
                base,
                space_id: None,
                agent_name: Some(name),
            });
        }
        Ok(())
    }

    async fn graff_tree_facts(
        &self,
        repos: &crate::repos::Repos,
        chat_id: &str,
        root: &str,
    ) -> TreeFacts {
        let mut facts = TreeFacts::default();
        let dir = Path::new(root).join(".graff").join("worktrees");
        if let Ok(mut entries) = tokio::fs::read_dir(&dir).await {
            while let Ok(Some(entry)) = entries.next_entry().await {
                if entry.file_type().await.is_ok_and(|kind| kind.is_dir()) {
                    facts
                        .folders
                        .insert(entry.file_name().to_string_lossy().into_owned());
                }
            }
        }
        match repos.graff_tree_branches(Path::new(root)).await {
            Ok(branches) => facts.branches = branches,
            Err(err) => {
                tracing::warn!(chat = %chat_id, error = %err, "graff tree branches unreadable");
            }
        }
        if let Some(chats) = self.workspace().and_then(|ws| ws.read_chats().ok()) {
            facts.others = chats
                .into_iter()
                .filter(|chat| chat.id != chat_id && chat.device_id == self.inner.config.device_id)
                .filter_map(|chat| GraffWorktree::from_path(chat.cwd.as_deref()?))
                .filter(|tree| same_dir(&tree.root, root))
                .map(|tree| tree.name)
                .collect();
        }
        facts
    }
}
