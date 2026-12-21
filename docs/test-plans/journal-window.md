# Real engine: multi-window journal replay

Run `scripts/heavy-build.sh cargo test --locked -p harness-engine --test journal_window -- --nocapture` on the default build and with `HARNESS_FIREC` set to the absolute Fire 0.0.3.10 driver path. No real account or journal is needed.

| Id | Caller | Requirement | Layer | Test |
|---|---|---|---|---|
| JW1 | Reconnect for 512 of 32,768 synthetic events, beyond 64 KiB | Exact ordered suffix, >5× faster than reading all and <1/8 of the result capacity | RunJournal | `reconnect_beyond_one_window_costs_less_than_full_history` |
| JW2 | Reconnect with gaps, torn lines, very large events or a cursor past the end | Return just the missing events, or the complete replacement journal for an ahead cursor | RunJournal | `replay_handles_gaps_wide_events_and_replaced_journals` |
| JW3 | Reconnect after seq 1 when seq 3 ends mid-UTF-8 character | Recover seq 2, append seq 3, retain both full and partial replay after reopening | RunJournal | `replay_keeps_complete_events_before_a_split_utf8_tail` |
| JW4 | Resume a chat after multiple turns with empty and overwritten session IDs | Recover the newest ID and its own directory without loading the full journal; preserve an orphan Done ID | SessionsEngine | `journal_resume_looks_up_metadata_without_loading_old_turns` |

Run JW4 with `scripts/heavy-build.sh cargo test --locked -p harness-engine --lib journal_resume_looks_up -- --nocapture`.

JW1 fails on the unmodified replay path: a short reconnect retained room for all 32,768 records and cost as much as full replay. Capacity is not process RSS. No truncation of the durable journal or of the requested suffix is acceptable.

Both paths use `src/replay.fire`. On native macOS arm64, `HARNESS_FIREC` links the checked Fire object directly. Ordinary builds use the generated table of all six ordering/seen classes (see [Fire lifecycle](fire-main.md)). Both paths share I/O, JSON decoding, windowing and the same tests. No external process or compiler is needed at runtime.

The mutation pass rejected three of three changes: inclusive Fire comparison (proof failed), dropped cut record and inverted reset (JW2 failed). A torn UTF-8 write exposed a separate decoder failure covered by JW3.
