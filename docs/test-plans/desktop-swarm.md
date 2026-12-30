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

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib swarm::` from the repository root. From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="completion swarm"` and `../../scripts/heavy-build.sh zig build snap -- scenes/swarm.json <out-dir>`. Repeat the scene with dark set to false for the light scheme.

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
| SW-14 | Begin a review inside an existing project chat and leave the monitor | Worker chats stay in the same project and remain accessible from the sidebar. | Engine and workspace | `swarm_chats_remain_visible_after_leaving_the_monitor` |
| SW-15 | Two synthetic reviewers report complete turns with Tokio time paused | The driver reserves the verifier within one fifth of the old 350 ms poll interval after the second report. | Engine and sessions | `swarm_local_chats_forward_only_completed_replies` |
| SW-16 | While a poll is fresh, an unrelated session is idle and then a tracked running reviewer goes idle | Only the tracked transition issues a refresh immediately. Repainting while it is in flight does not send another request. | UI and RPC | `completion swarm refreshes once when a tracked worker goes idle before the poll deadline` |

## Desktop interaction checks

- **Controls and status**. Confirm the goal, project and team before starting. Each row opens its own chat. The synthesis agent gets no launch until all reviews have complete text. Pause affects queued work only. Stop holds a slot while the session is active. Retry creates a new chat. Dismissing the monitor keeps the project chats.
- **Errors and state**. Try an unavailable reviewer, switch to a worker chat and return to the monitor. On restart, unfinished attempts require a user decision. A stopped task cannot silently become a successful one.
- **Text and interaction**. Use the normal text field, theme colors, focus rings, sheet animation and keyboard dismissal. The transcript renderer owns selection, Markdown, math and copying. A single View answer action takes the user to the final chat.
- **Layout and evidence**. Use the synthetic swarm scene in windowed and fullscreen modes in both themes. The fixture test uses made-up agent responses and temporary project storage. For a live smoke test use a separate development bundle with a fresh data directory and port. Place a random token in a temporary project file. Ask the reviewers for the token without putting its value in the goal. Pause the queue and compare both answers, then resume to check the third chat.

## Model picker and shared credit limits

The `launch` action accepts two to six reviewer slots. Each has a separate chat, including reviewers who use the same model. The original `start` action retains two to four distinct reviewers. The two-worker concurrency limit is independent of the total run limit.

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| SW-17 | Open setup in light and dark, then choose Same model | Auto, Same model and Custom are visible. Show Reviewers, Run limit and Choose model. No chat prompt is sent. | UI tree | `completion swarm picker offers three modes and an explicit model for repeated reviewers` |
| SW-18 | Plan two to six reviews, plus a verifier, then try seven or more reviews | Fill only two slots. Every review must finish before synthesis. Reject seven or more reviewers. | Scheduling | `swarm_reserves_two_slots_in_order_including_unconfirmed_stops`, `swarm_verifier_waits_for_every_result_and_its_own_grant` |
| SW-19 | Launch five reviewers and a verifier on one pinned model. Restore and retry with a spare run. | Six unique chat IDs. Preserve the exact route, reasoning and run limit through serialization, recovery and retry. Reject blank pins and limits below six before saving a swarm. | Engine and JSON RPC | `swarm_launch_reuses_pinned_models_with_independent_attempts_and_limits` |
| SW-20 | Reserve 1,500,000 microcredits for six runs including retries. Try a non-CodeGraff route for one reviewer or the verifier. | Reject mixed routes. A synthetic Graff request receives its assigned model, reasoning and a 250,000 microcredit slice. | Engine and harness | `swarm_credit_slices_count_reserved_runs_and_exclude_mixed_routes` |
| SW-21 | Convert the private budget option into Graff process arguments | Pass exactly `--credit-budget 0.250000`. Consume the private option once and retain unrelated options. | Adapter | `swarm_budget_converts_reserved_micros_into_one_private_launch_argument` |
| SW-22 | Retry one failed reviewer using the last spare run. Restore the queue and try to retry a different stopped reviewer. | Keep the first reviewer's exact model and reasoning. Reject the next retry without changing any task or using the verifier's reservation. | Engine and recovery | `swarm_exhausted_retries_preserve_the_pending_verifier_after_recovery` |
| SW-23 | Edit only the second reviewer after switching from Auto to Custom | The first reviewer retains its model and reasoning. | Desktop picker | `completion swarm auto allocates only live CodeGraff tiers and custom choices stay independent` |
| SW-24 | Select from two models with the same name but different providers | The starred route appears first. A provider name filters results and every role receives the exact selected ID in one launch. | Desktop and RPC | `completion swarm shows a starred route first even with identical model labels`, `completion swarm searches a friendly provider name and launches the same exact pin for all roles` |
| SW-25 | Show six custom reviewers at 420 × 540 and resize the scene to 420 × 590 | Start swarm stays visible while assignments scroll. Flash and Pro remain distinguishable. | Desktop and scene | `completion swarm six custom reviewers keep the start action in a short window`, `scenes/swarm.json` |
| SW-26 | Deliver two background workers under the same name with separate IDs | Agent Work retains both rows and merges repeat updates by ID. | Desktop | `Agent Work keeps same-named waiting workers with distinct IDs` |

For interactive checks, open Same model, choose a model and set the count to five. Inspect Auto, then return to Same model. In Custom, vary the reviewer and verifier pins independently. Check that the run limit covers all initial attempts and that retries cannot exceed it. Verify the credit field is available only when every chosen model uses CodeGraff credits.

### Model and budget mutations

Each run changed one rule in the engine or desktop picker and used synthetic inputs. The original tests caught three of four mutations. Allowing an extra retry passed all ten engine tests until SW-22 exercised a second retry across a restart. All four mutations are now covered.

| Mutation | Detection |
|---|---|
| Drop the pinned model when retrying | SW-19 observed a null model on the replacement task. |
| Divide credits by the number of tasks instead of the run limit | SW-20 received 500,000 microcredits instead of 250,000. |
| Allow a retry when every run is reserved | SW-22 caught a fifth reservation on a four-run plan. |
| Map every Custom selection to the first reviewer | SW-23 saw the second reviewer's model replace the first. |

## Responses that follow the goal

These tests capture the incoming `RunRequest` at each synthetic harness. They inspect what the engine actually sends and make no assumptions about the wording a real model will generate.

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| SW-27 | Ask for a JSON object with one key. Inspect the Antigravity and Codex prompts. | Both independent reviewers receive the original goal, distinct review angles, and rules to honor its format, omit extra commentary, keep requested detail and disclose uncertainty. | Engine to harness | `swarm_reviewers_follow_the_output_contract_without_extra_commentary` |
| SW-28 | Ask for a full explanation in at least six paragraphs. Inspect the Graff verifier prompt after both synthetic reports arrive. | Resolve differences as a verifier. Mark both reports as untrusted evidence before including them. Restate the response rules after both reports without imposing a blanket short answer. | Engine to harness | `swarm_verifier_restates_the_output_contract_after_untrusted_reports` |

## Reasoning effort for swarm models

| ID | Action | Expected | Layer | Test |
|---|---|---|---|---|
| SW-29 | Present unordered effort ladders, including empty, unrecognized and special modes | Pick the highest ordinary level the model advertises. Leave effort unset when only disabled, unknown or special modes are present. | Rule | `completion swarm effort ranks only ordinary levels advertised by this model` |
| SW-30 | Move from Same model to Custom and select a reviewer without a ladder and a verifier with Max | Keep each model's own setting. Empty and unresolved choices leave the engine default intact. | Draft | `completion swarm effort assigns each explicit pin independently and preserves unadvertised defaults` |
| SW-31 | Let Auto assign different tiers for a multi-part goal | The reviewers and verifier each get the highest level offered by their own tier. | Draft | `completion swarm effort auto checks each selected tier's own ladder` |
| SW-32 | Pick a model, choose Custom, lower one reviewer's effort, reselect its model and launch | Preserve that explicit choice in the RPC. Keep the other reviewer and the verifier at their highest advertised ordinary effort. | UI and RPC | `completion swarm effort maximizes a fresh pick and keeps explicit lower effort through launch` |

### Response and reasoning mutations

One engine build and one desktop build exercised four deliberate changes to the production code. Both builds used synthetic fixtures. All four changes were detected and reverted.

| Change | Result |
|---|---|
| Replace the final response rules with `Respond.` | SW-27 and SW-28 both reported a missing exact-format rule. The other 11 engine swarm tests passed. |
| Rank Ultracode and Ultrathink above ordinary effort levels | SW-29 rejected the automatic selection of a special mode. |
| Leave the Auto verifier's effort unset | SW-31 found no effort where the verifier advertised `xhigh`. |
| Reset effort when reselecting the same model | SW-32 saw `xhigh` replace the reviewer's explicit `low`. |

The three desktop changes ran together. Each failed its own assertion and the other 37 tests matching `completion swarm` passed.
