# Desktop agent swarms

Each bit in a plan identifies one task. Bits zero through N−1 are the independent workers, and bit N is the verifier. An engine turn may reserve at most two slots, counting running and stopping workers once each. The synthetic UI exercise uses no model credentials.

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| SW-1 | Try every combination of eight admission flags and three unknown values | Only an approved, ready, unowned task with a slot and budget on a reconciled, unpaused, uncancelled run can start. Unknown flags require reconciliation. | Rule | `swarm_admission_preserves_every_reason_and_priority` |
| SW-2 | Offer two to four workers, stop one and acknowledge a result. Also try out-of-range counts. | Reserve the first eligible tasks up to two slots. A requested stop retains its slot. Reject invalid sizes. | Plan | `swarm_reserves_two_slots_in_order_including_unconfirmed_stops` |
| SW-3 | Cancel a missing worker, retry after approval, then approve verification | An incomplete or cancelled dependency blocks verification. Start the verifier once, after approval and all results. | Plan | `swarm_verifier_waits_for_every_result_and_its_own_grant` |
| SW-4 | Recover with a running child, pause, exhaust the budget and resume | No dispatch before reconciliation, while paused or without budget. On resume, skip owned and cancelled children. | Plan | `swarm_resume_reconciles_before_dispatch_and_obeys_pause_and_budget` |
| SW-5 | Accept the slash suggestion by keyboard under both themes | Show the workers and the start action. Opening the setup cannot start a model. | UI tree | `completion swarm menu opens setup without dispatch in both themes` |
| SW-6 | Submit a synthetic goal | Show the goal and the three agent names. Require explicit confirmation before sending a worker action or chat prompt. | UI tree + wire | `completion swarm with a goal asks before starting workers` |
| SW-7 | Specify a native count, use a longer command name or mention the command in prose | Preserve the original prompt. | UI tree + wire | `completion swarm preserves the explicit native agent count and unrelated text` |
| SW-8 | Click the menu entry and toggle fullscreen | Setup remains visible at both sizes. | Scene | `apps/nano/scenes/swarm.json` |

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib swarm::tests` from the repository root. From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="completion swarm"` and `../../scripts/heavy-build.sh zig build snap -- scenes/swarm.json <out-dir>`. Repeat the scene with dark set to false for the light scheme.

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| SW-9 | Stop a worker, simulate shutdown, retry the attempt and reuse its old control | The queue waits for resume. Old controls cannot stop or restart the replacement. | Recovery | `swarm_recovery_rejects_stale_actions_and_retries_under_new_identity` |
| SW-10 | Start synthetic reviewers and a verifier with the device on full access | Reject duplicate teams, missing folders and second launch. Create three restricted chats without app MCP access. Only completed trailing answers reach the verifier. | Engine integration | `swarm_local_chats_forward_only_completed_replies` |

The initial integration run reproduced the live handoff problem. The synthetic verifier received progress-only prose from before an intermediate step. The fix takes the final text after work, following the desktop answer boundary. The test separately checks that both completed reports arrive.

## Mutation and edge cases

The four portable scheduling tests passed 20 consecutive runs. Ten mutations were tried, ten were killed, and none survived. Each run changed one condition in the working tree, compiled the rule and its tests with the generated Fire table using `scripts/heavy-build.sh rustc --test --edition 2024`, then restored the file. The isolated test build excluded the host and adapter code. The full engine checks cover those separately.

| Mutation | Killed by |
|---|---|
| Permit a third concurrent launch | SW-2 and SW-4 |
| Release a stopping worker’s slot immediately | SW-2 |
| Start the verifier before every review completes | SW-2 and SW-3 |
| Ignore pause | SW-4 |
| Ignore recovery reconciliation | SW-4 |
| Ignore exhausted budget | SW-4 |
| Ignore missing approval | SW-3 |
| Ignore cancellation | SW-3 and SW-4 |
| Invert the admission decision | SW-2, SW-3 and SW-4 |
| Accept five reviewers | SW-2 |

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| SW-11 | Send a goal beginning with a Markdown bullet | The swarm setup requests confirmation before any prompt is sent. | UI tree and wire | `completion swarm a bulleted goal still requires confirmation` |
| SW-12 | Retry an independent reviewer while another has failed | The monitor keeps checking the runnable task even with the sheet closed. | UI and RPC | `completion swarm keeps polling a retried worker despite another failure` |
| SW-13 | Restore a saved review with two workers sharing a chat ID | Reject the ambiguous target before a control can affect the wrong worker. | Recovery | `swarm_recovery_rejects_ambiguous_worker_controls` |
