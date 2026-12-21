# Fire engine turn decisions

Preserve the host decisions in `sessions.rs`, `doc_host.rs` and `lib.rs`. The standalone tests cover every flag combination, including inconsistent inputs, with synthetic ages and attempt counts. They check decisions, not the host's timers, queue locking, IPC or persistence. No UI changes.

| Id | Caller | Required result | Layer | Test |
|---|---|---|---|---|
| FT1 | Complete a turn, including a late completion after cancellation or a pending steer | Success, never aborted or errored. Notify only for an active, uncancelled turn without a pending steer. Park only if steerable and uncancelled. | rule | `completion_separates_success_notification_and_parking` |
| FT2 | Interrupt a turn or cancel the run | Abort without success, notification or error. Only a turn-only interrupt on an uncancelled, steerable run parks. | state | `only_a_turn_interrupt_can_preserve_a_steerable_run` |
| FT3 | Error, cancel or disconnect, even with a stale turn-interrupt flag | Error alone sets errored; cancellation and disconnect abort. None succeeds, notifies or parks. | failure | `failures_never_park_even_with_a_stale_interrupt` |
| FT4 | Restart with an open question, even with no entry or prompt, stale work or exhausted retries | Await the answer instead of replaying or settling. | state | `an_open_question_always_survives_recovery` |
| FT5 | Restart without a question at either side of 12 hours and three attempts, including clock skew and integer extremes | Only a present age below 43,200,000 ms (including negatives), a prompt and 0–2 attempts permit resume. Otherwise settle. | rule | `resume_requires_a_fresh_entry_prompt_and_remaining_attempt` |
| FT6 | Report working, awaiting, both or neither on a fresh or continuing turn | Working takes precedence: start if fresh or previously inactive, otherwise resume. Awaiting alone holds; settled clears. | state | `elapsed_base_belongs_only_to_the_current_turn` |
| FT7 | Drain with a turn in flight, an earlier command or a pause | Only the all-clear case releases the head. | refusal | `any_queue_blocker_holds_the_head` |
| FT8 | Request a normal or update stop | Always allow normal stops. For updates reject a changed PID even when busy, then reject a busy engine; otherwise allow. | refusal | `only_update_stop_checks_identity_before_idleness` |
| FT9 | Publish matching and nonmatching deltas at 32 KiB or one second | Flush matching deltas at either threshold; replace different streams and flush before non-deltas. | boundary | `journal_flushes_only_matching_deltas_at_the_limit` |
| FT10 | Dispatch with a different configuration, server set, attachment support or mailbox | Replace incompatible runs, distinguish closed mailboxes, otherwise steer. | rule | `changed_configuration_precedes_mailbox_availability` |
| FT11 | A mailbox closes with pending steers | Errors hold even on cancellation. Otherwise discard on cancellation and retry on clean exit. | failure | `errors_hold_pending_steers_even_on_cancellation` |
| FT12 | Record a prompt's origin in the journal | Preserve human work through the current turn, never inherit it across turns. | state | `human_origin_lasts_until_the_turn_boundary` |
| FT13 | Check a self-continued turn's budget | Only new resumes are count-limited; active time always applies. | boundary | `count_limit_prevents_new_resumes_but_does_not_stop_streaming` |
| FT14 | Choose a silence watchdog | Never park unanswered questions, ordinary foreground tools, cancelled, idle or unsteerable runs. Self-continued open tools need a separate timeout. | state | `watchdog_never_parks_questions_or_foreground_tools` |

Before implementation, the original suite compiled against a standalone constant-result stub and all eight tests failed assertions. Its 472 cases cover 160 finish, 280 recovery, 16 clock, 8 drain and 8 stop decisions. FT9–14 add 152 cases. Run from the repository root:

```sh
mkdir -p target/fire-hill
scripts/heavy-build.sh rustc --edition 2024 --test crates/engine/tests/fire_turn.rs -o target/fire-hill/test-turn
for i in $(seq 20); do target/fire-hill/test-turn || exit 1; done
```

Mutation pass: five focused Fire contracts rejected changes to completion, recovery, MCP routing, cancellation and tool timeouts. The portable tests caught 12 of 13 binding/table changes initially. Truncating a byte count to `u16` survived: even `usize::MAX` truncates to a value above the limit. FT9 now includes 65,536 bytes (the regression failed against the mutant) and a high-bit-only value. Final: **18 tried, 18 caught**.
