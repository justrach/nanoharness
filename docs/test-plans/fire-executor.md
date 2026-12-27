# NanoHarness blocking executor

Each engine shares one lazy, four-worker queue across RPCs and workspace file operations. `executor.fire` chooses whether to reject, enqueue or grow on submission, then dispatch, park or retire on each worker turn. The native `worker.fire` loop uses `--system` to call the verified decision and the host effect. Its opaque context is borrowed synchronously on the worker thread. The portable build loops over the same generated decisions. Rust owns the mutex, condition variable, closures, threads and replies. Tokio still runs async I/O, timers and remaining blocking operations outside these paths.

| Id | Caller | Expected | Layer | Test |
|---|---|---|---|---|
| EX-1 | Submit work from current-thread Tokio | Owned, Send future; another thread enters the caller's runtime | integration | `worker_enters_runtime_off_async_thread` |
| EX-2 | Saturate two slots with gated jobs | Two run concurrently, never more; queued jobs progress | integration | `parallelism_is_bounded` |
| EX-3 | Queue jobs through clones behind a blocked worker | FIFO starts; each result reaches its receiver | integration | `one_worker_runs_in_submission_order` |
| EX-4 | Never poll one job, drop a queued job's receiver | Both execute before shutdown | integration | `submission_is_eager_and_drop_detaches` |
| EX-5 | Panic in the only worker's job | Error returned; next job succeeds | failure | `panic_does_not_lose_the_worker` |
| EX-6 | Close with running and detached queued work | Reject new work across clones, drain both jobs, allow repeated shutdown | lifecycle | `shutdown_closes_then_drains` |
| EX-7 | Reuse a parked worker, then need another slot | No stale idle count, no spurious growth | lifecycle | `parked_worker_wakes_and_relinquishes_idle_slot` |
| EX-8 | Expire while work arrives, then expire empty | Work first; reset expiry after dispatch; retire when empty | rule | `expired_worker_drains_pending_work_before_retiring` |
| EX-9 | Shut down twice with two gated workers | Only the final exit wakes both shutdowns | lifecycle | `only_last_exit_completes_both_shutdowns` |
| EX-10 | Inspect the queue inside a job | Worker has released the lock | integration | `job_does_not_hold_queue_lock` |
| EX-11 | Drop a panic payload whose destructor panics | Report failure, execute the next accepted job and drain | failure | `panic_payload_drop_must_not_strand_accepted_work` |

Run `scripts/heavy-build.sh cargo test --locked -p harness-engine --test fire_executor` with `HARNESS_FIREC` set to the pinned macOS arm64 release driver and again with it unset. `python3 scripts/fire-engine.py --check` compares all 16 portable decisions with native Fire. The postconditions constrain decisions, not thread scheduling, queue synchronization or the `--system` loop.

## Mutation and failure results

EX-1–6 failed against the stub. The verifier rejected all 38 decision mutations by postcondition, including changes to bit decoding, command bounds and work priority. Of 13 host mutations, five failed assertions, one hung and seven survived the initial suite. EX-7–10 detected all seven survivors and turned the lock hang into an assertion failure. EX-11 separately reproduced a stranded job in 20/20 portable runs: the first panic was caught but dropping its payload could unwind through the worker. The worker now catches the secondary panic and deliberately forgets only that secondary payload to prevent recursive unwinding.

## Full-engine comparison

On macOS arm64, moving blocking submissions from Tokio to this pool reduced the headless executable from 14,982,960 to 14,916,576 bytes. The link map attributed 558,972 → 469,964 code bytes to Tokio. That attribution is not the net saving: the host and Fire worker also take space.

`node scripts/bench-engine-size.mjs --macos-memory --samples=12 --repeat=200 baseline=<before> candidate=<after>` used one 115,189-byte synthetic transcript for both builds. A separate `--port-parity` run confirmed cross-version recovery in both directions. Medians in decimal MB, engine process only:

| Stage | Footprint before → after | RSS before → after |
|---|---:|---:|
| Startup | 9.37 → 9.38 | 23.08 → 22.99 |
| Replay | 11.86 → 12.03 | 26.68 → 26.71 |
| Generation | 16.53 → 16.97 | 31.92 → 32.23 |

The ranges overlap. This is a binary-size improvement, not a demonstrated RAM saving or a 10 MB memory ceiling.
