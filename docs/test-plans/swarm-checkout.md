# Swarm build checkouts

All examples create their own temporary Git repositories. The suite uses the local Git executable and synthetic contents only.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| SC-1 | One worker stages an edit and deletes a file, another adds a file | Detached worktrees remain independent. The integration checkout contains both changes. Only explicit application changes the original project, leaving its HEAD intact. | Git integration | `workers_propose_one_diff_without_touching_the_original` |
| SC-2 | Workers propose different replacements for the same line | Combining reports a conflict and leaves the original unchanged. | Git integration | `competing_assignments_never_overwrite_the_original` |
| SC-3 | The project acquires untracked, then staged, then committed unrelated work | The old proposal is refused at each step. Both the unrelated edit and the original content survive. | Git integration | `stale_or_dirty_projects_refuse_the_entire_proposal` |
| SC-4 | Reuse an existing folder or remove an independent worktree or the project itself | The operation fails and existing files remain intact. | Git integration | `checkout_lifecycle_respects_existing_folders_and_user_worktrees` |
