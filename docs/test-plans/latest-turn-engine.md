# Latest turn in a separate copy

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| LT-1 | Start a chat in a synthetic repo, let the agent create its own Git worktree, change a file only there, ask for Latest turn | The first baseline belongs to the new worktree, the response names that checkout, and its patch includes the new file. | Engine, in-memory RPC and Git | `graff_chats_run_and_resume_in_graffs_own_worktree` |
| LT-2 | Save an edit during resume, then report the original checkout without its trailing separator | The original baseline survives path normalization, keeping the edit visible. | Engine, synthetic session and Git | `graff_resume_normalizing_the_same_cwd_keeps_the_turn_start_tree` |

LT-1 failed on the original launch-directory snapshot and again when the breaker substituted the launch cwd for the reported checkout. LT-2 failed when the first implementation compared path strings. Both pass with the resolved checkout and directory comparison.
