# Standalone Fire session engine

Run synthetic data only. Keep `harness-engine` as the shipping reference. The first port covers live control and recent replay, not the desktop IPC protocol. Compare the same numbered events against `RunJournal` and the Fire process, not a second implementation of the cursor rule in the test harness.

| Id | Caller | Required result | Layer | Test |
|---|---|---|---|---|
| FE1 | Start, stream, finish/cancel, restart a slot | Only one active run; no writes after terminal; next run continues sequence | stdin | `test_lifecycle` |
| FE2 | Replay missing, partial, caught-up and ahead cursors, including cancellation | Ordered exact suffix, or full replay for a replaced journal | shared fixture | `test_vectors`, `journal_vectors` |
| FE3 | Interleave all eight slots, including terminal events | Only the requested slot's state and records change | stdin | `test_isolation` |
| FE4 | Send invalid slots, malformed frames and 1024/1025-byte deltas, then continue | No rejected write changes state, one response per complete line | failure | `test_rejection` |
| FE5 | Request 32 and 33 events at the retained boundary | Exact suffix or explicit gap, never silent loss | ring | `test_window` |
| FE6 | Split and batch frames while keeping stdin open, then truncate the last | Replies before EOF, no partial mutation | live pipe | `test_pipe` |
| FE7 | Fill all sessions and wrap repeatedly with max-sized deltas | Correct last window, binary <1 MB, peak physical footprint and RSS each <10 MB | macOS | `profile` |
| FE8 | Change replay arithmetic or slot bounds | Fire contract check must fail on a broken invariant | proof | `fire check`, mutation pass |
| FE9 | Reopen the store between runs and after a torn tail | Restore last valid sequence, detect unfinished run, keep complete history | migration | `recovery_vectors`, `test_durable_replay` (future Fire gate) |
| FE10 | Cancel before the first delta and immediately restart the same slot | Running again; replay preserves cancellation and continues numbering through completion | stdin | `test_restart_after_cancel` |
| FE11 | Substitute a colon or tab for the space after a delta slot, then send a payload starting with a space | Reject both malformed frames without advancing sequence; preserve the payload space | failure | `test_delta_separator` |
| FE12 | Have one headless engine create a synthetic project, chat and mock turn via IPC; open a copy on the other, then reverse the direction | Both authenticate, finish the turn and return identical ordered transcript entries after restart | full engine | `bench-engine-size.mjs --port-parity` |

## Mutation and readiness results

All six original scenarios and the future disk case failed against the empty executable stub. Of six mutations, Fire rejected a shifted retention boundary, and process tests caught the wrong event at 1024 bytes, swapped terminal events and rejection of an exact-length frame. Two survived initially: refusal to restart after cancellation and acceptance of invalid delta separators. FE10 and FE11 caught those on rerun: **6 tried, 6 caught, 0 surviving**. The eight in-memory scenarios passed 20 consecutive runs.

FE9 passes on Rust but the Fire process still loses history on exit. FE12 passed between pre- and post-update Rust builds, not Fire. Before switching engines, require the full-history and recovery gate, then the existing engine suites for interrupted runs, message queues, tool consent, provider transport, and the shared chat2 vectors. Those are separate from proof of pure rules and from this experiment's process budget.
