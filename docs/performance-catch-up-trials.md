# Catch-up and save trials on NanoHarness v0.2.249

Baseline: `59cdc35d`. All data was synthetic. Rust timings below use the local Cargo test profile; they are not timings of a packaged app or its first frame.

| Case | Baseline | Candidate | What was measured |
|---|---:|---:|---|
| Journal, request the last 10 of 100,000 events | 101.49 ms | 0.119 ms | Median of five warm-file calls, including parsing; 6,788,900-byte journal with a torn final record |
| Registry, export 4,096 rows and 1,024 pending edits | 49,171 allocations | 17 allocations | Allocation calls during export; both produced a 1,413,870-byte v1 snapshot |
| Read while a registry save holds the lock | 32.1 ms | 29.3 ms | Median of seven synchronized trials using the same lock/export/SQLite-write sequence as the host; not a sidebar frame time |
| Selected, fully loaded 10,000-row transcript reconnect | 3,355,847 response bytes | 3,313,261 response bytes | Skip a 42,586-byte opening tail that the client would ignore. Request grew by one byte. Client-only parse/apply was about 15 ms for both; no material latency win demonstrated. |

**Journal.** A short catch-up tries the last 64 KiB and reads backward only to the exact sequence cursor. A cursor outside the window, a cursor from a replaced file, and oversized records use the ordinary replay path. A fresh subscriber still gets full history. This isn't a speedup for every replay, and no index or new file format is required.

**Workspace.** Snapshot export borrows rows and pending operations rather than deep-copying them. It doesn't move the SQLite write out of the lock or change write ordering. Allocation count is the regression gate; contended read latency is diagnostic, not a promised percentage improvement.

**Transcript.** The experiment applied Rust-generated frame payloads to the real Zig transcript reader, with one new reply, one older edit and one deletion. Giving the existing `known` route perfect entry checksums did **not** make it a drop-in fix: the reader ignores the changed-tail preview once it has a complete transcript. In this fixture the final delta is rejected; the baseline stays intact and the full reset recovers all three changes. We kept only the safe request change. A real incremental implementation still needs validated, account/chat-bound knowledge, preview merging, order validation and reset fallback. The benchmark excludes transport, engine disk reads and painting.

**Scrolling.** Re-tested the existing draft #254 (`a81eb0d4`), without changing its branch. On the synthetic 120 Hz transcript test the old rule drew 121 of 141 refreshes and the draft drew 141 of 141, in both single and split panes. As a separate clock check, a 240 Hz macOS display link yielded a median 4.166 ms interval. Replaying those recorded target times through the draft's real pacing rule with generated late events gave 25 unchanged positions out of 176 with the old rule and zero with the draft; using every second target gave 12 out of 88 versus zero. No visible window or real trackpad input was used. This measures scheduling, **not** compositor presentation or how a gesture feels.

## Reproduce

```sh
scripts/heavy-build.sh cargo test -p harness-engine --lib run_journal:: -- --nocapture
scripts/heavy-build.sh cargo test -p harness-engine --test workspace_snapshot_cost -- --nocapture
python3 apps/nano/bench/transcript_reconnect.py
(cd apps/nano && ../../scripts/heavy-build.sh zig build test -Dtest-filter="deep lifecycle reconnect asks")
# In a checkout of draft #254:
(cd apps/nano && ../../scripts/heavy-build.sh zig build test -Doptimize=ReleaseSafe -Dtest-filter="transcript scroll draws a new position")
```
