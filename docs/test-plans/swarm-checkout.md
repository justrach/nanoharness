# Swarm build checkouts

All examples create their own temporary Git repositories. The suite uses the local Git executable and synthetic contents only.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| SC-1 | One worker stages an edit and deletes a file, another adds a file | Detached worktrees remain independent. The integration checkout contains both changes. Only explicit application changes the original project, leaving its HEAD intact. | Git integration | `workers_propose_one_diff_without_touching_the_original` |
| SC-2 | Workers propose different replacements for the same line | Combining reports a conflict and leaves the original unchanged. | Git integration | `competing_assignments_never_overwrite_the_original` |
| SC-3 | The project acquires untracked, then staged, then committed unrelated work | The old proposal is refused at each step. Both the unrelated edit and the original content survive. | Git integration | `stale_or_dirty_projects_refuse_the_entire_proposal` |
| SC-4 | Reuse an existing folder or remove an independent worktree or the project itself | The operation fails and existing files remain intact. | Git integration | `checkout_lifecycle_respects_existing_folders_and_user_worktrees` |
| SC-5 | Check exactly 256 KiB, one byte over, multilingual text, invalid UTF-8, binary, link and submodule changes. | Accept the boundary and UTF-8. Reject the oversized and unsupported changes. | Rule | `swarm_checkout_patch_format_and_boundaries` |
| SC-6 | Submit two identical edits. | Report duplicated changes and leave both original and integration checkouts clean. | Git integration | `swarm_checkout_duplicate_changes_explain_the_collision` |
| SC-7 | Ask a second project to remove a managed worktree. | Only the original project may remove it. The refusal leaves worker edits intact. | Git integration | `swarm_checkout_wrong_project_does_not_own_managed_folder` |

## Mutation and failure checks

Four mutations were tried one at a time in the test binary. Two survived the first pass. After adding SC-5 through SC-7, all four failed the indicated tests.

| Mutation | First pass | Final test |
|---|---|---|
| Allow Git status to be dirty | Caught | SC-3 |
| Skip the ownership check on removal | Caught | SC-4 |
| Omit the explicit duplicate-patch check | Survived | SC-6 |
| Reject exactly 256 KiB | Survived | SC-5 |

Run with `scripts/heavy-build.sh cargo test -p harness-engine --lib swarm::checkout::tests`.

After restoration, all seven checkout tests passed in 20 consecutive runs of `swarm::` on macOS arm64.
