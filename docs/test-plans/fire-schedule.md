# NanoHarness sync scheduling and worker size

`crates/engine/src/schedule.fire` decides when a sync slot can change hands. The host still owns transports, deadlines, disk checks and cancellation. In particular, a positive idle decision is not enough to retire a client: the host must also confirm no pending updates. The host samples each candidate once per selection rather than sorting and cloning chat IDs to pick just one.

| Rule | Reachable flag combinations | Required behavior |
| --- | ---: | --- |
| Slot pressure | 16 | Only local pressure or a saturated, unpaused budget with waiters ends linger. |
| Idle retirement | 64 | A background client skips age, not catch-up, reopen, linger or lease protections. |
| Fairness | 8 | Overdue work wins every fourth turn, or immediately without a competing focus. |
| Rotation | 32 | Require healthy storage, contention and no teardown or handoff outstanding. |
| Displacement | 128 | Protect work until clean catch-up or service completion; protected clients require a newer focus or an eligible service turn. |

All seven `fire_schedule` tests failed against a no-decision stub before implementation. Run `scripts/heavy-build.sh cargo test --locked -p harness-engine --test fire_schedule` with and without `HARNESS_FIREC`. Both paths passed 20 runs. The 248 inputs above cover the live ABI; `python3 scripts/fire-engine.py --check` compares all 640 table positions including padding. The native verifier reported no capabilities or external symbols. `sync_lifecycle_tests` exercises the production call sites, including 48 competing writers, focus changes, cold jobs, global contention and wake handling.

## Mutation results

Fire rejected 62/62 rule mutations by postcondition, not parsing. The portable tests detected 502/509 mutations including all 248 single reachable cell changes. The seven survivors only exchanged symmetric operands (for example local and global contention); none changed a decision.

## Size attribution

Use `scripts/engine-link-map.py` on the macOS arm64 headless link map. Count live machine code, not `.rlib` files or the build directory. The original leading third-party Rust namespaces were Tokio (639,080 bytes), Loro internals (441,964), serde_json (249,144) and tokenizers (238,416). The larger SQLite archive (759,836) is bundled C. Keeping the storage engines preserves existing databases and document formats.

The host shares Tokio task machinery by boxing unit-output workers once at spawn, not once per event. Tracked workers retain their runtime handle, shutdown token and tracker. This trades an allocation and indirect polling for fewer copies of specialized task code. The Fire rules, single-pass selection and worker change together reduced the stripped binary from 15,265,712 to 14,982,960 bytes. Tokio-attributed code fell to 558,972 bytes. Link-time optimization crosses crate boundaries, so these counts are not independent savings. The runtime is still linked. Both binaries replayed the other's synthetic transcript with `scripts/bench-engine-size.mjs --port-parity --repeat=200`.

With `--macos-memory --repeat=200`, alternating build order across 12 runs, median physical footprint changed from 9.52 to 9.31 MB at startup, 12.26 to 11.90 MB at persisted replay (122 samples each), and 16.25 to 15.93 MB during mock generation (12 samples). Median RSS changed from 23.31 to 22.97 MB, 27.21 to 26.69 MB and 31.83 to 31.16 MB respectively. Ranges overlap: the size reduction is definite, the memory differences are not a guarantee.
