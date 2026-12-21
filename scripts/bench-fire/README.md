# Engine memory experiment (macOS arm64)

Two different questions: what does the full engine use, and what does changing the language buy for one bounded operation? All numbers below use decimal MB (10 MB = 10,000,000 bytes), isolated synthetic data and the engine process alone. Neither test changes desktop launch settings.

## Full engine

From the repo root, with Node 24, the pinned Rust toolchain and Xcode command-line tools:

```sh
engine=$(scripts/heavy-build.sh scripts/engine-size.sh build)
for n in 200 1000; do
  node scripts/bench-engine-size.mjs --macos-memory=small --repeat="$n" default="$engine" small="$engine"
done
```

`--macos-memory` compares binaries with their actual defaults. `--macos-memory=LABEL` applies `TOKIO_WORKER_THREADS=1` and `MIMALLOC_PURGE_DELAY=0` to that benchmark label only. The other process uses its defaults. Measurements use `scripts/macos-resource-stat.c` one second after readiness, mock generation or first replay. `memoryBytes` includes the current physical footprint, RSS, and the OS lifetime peak footprint through that point, not just a periodic sample. Each replay uses the same persisted seed. Generation, startup and replay each use `--samples` fresh processes per label (default ten), rotating which binary runs first. The first generation sample supplies the common replay seed. This is not a long-session, multi-agent or latency acceptance test.

Example for `harness-engine` 0.2.289 (Rust 1.100.1, 15,382,112-byte headless binary). Cells show **median settled / highest peak** physical footprint in MB:

| Phase | Default | Single worker, immediate purge |
|---|---:|---:|
| Empty startup (200 run) | 13.38 / 13.60 | 7.80 / 7.98 |
| Generate ~115 kB | 21.38 / 21.38 | 11.60 / 12.01 |
| Replay ~115 kB | 15.42 / 15.99 | 9.08 / 9.44 |
| Generate ~573 kB | 36.26 / 36.26 | 11.85 / 13.60 |
| Replay ~573 kB | 24.34 / 24.73 | 9.48 / 12.96 |

The tuned process still had ~21.9 MB median RSS at startup. This is **not** a hard 10 MB cap. A single worker also reduces parallelism; do not infer interactive performance from these samples.

## Production Fire turn and CLI migration

Compare the **full** macOS arm64 `headless` artifacts. Save the prior build before rebuilding; set `HARNESS_FIREC` to the absolute pinned driver path as in [the build instructions](../../docs/test-plans/fire-main.md).

```sh
candidate=$(scripts/heavy-build.sh scripts/engine-size.sh build)
node scripts/bench-engine-size.mjs --port-parity --repeat=10 baseline="$baseline" candidate="$candidate"
node scripts/bench-engine-size.mjs --macos-memory --repeat=10 baseline="$baseline" candidate="$candidate"
```

The baseline already used Fire for lifecycle and replay. The candidate also runs Fire's [turn rules](../../docs/test-plans/fire-turn.md) and [command parser](../../docs/test-plans/fire-cli.md), removes Clap, writes journal records into one buffer and caps the default headless Tokio pool at four (an explicit `TOKIO_WORKER_THREADS` still wins). This is not a language-only comparison. The executable went from 15,382,192 to 15,265,664 bytes; the same two transcript entries survived cross-version recovery in both directions.

| Phase (10 mock repeats) | Baseline footprint / RSS, MB | Candidate footprint / RSS, MB |
|---|---:|---:|
| After authenticated IPC and device lookup | 15.28 / 29.00 | 11.68 / 25.49 |
| After generation (one run) | 19.81 / 34.80 | 15.22 / 30.69 |
| First persisted replay | 16.60 / 31.38 | 13.36 / 28.34 |

Medians for startup and replay were 34.47 → 33.50 ms and 1.36 → 1.34 ms respectively. Small differences are not evidence of a speedup. In a separate three-launch check at an open TCP listener **before authenticated IPC**, median footprint was 11.37 → 7.90 MB. Limiting the unchanged baseline to four workers already gave 7.88 MB, so most of that reduction came from worker count. Neither startup nor active RSS stayed under 10 MB.

A separate 200-repeat sweep on the candidate compared four workers, two, immediate purge, and two with immediate purge. The last combination reduced settled replay footprint from 11.99 to 9.95 MB, but median peak was 10.02 MB, generation reached 11.75 MB peak and replay time rose from 2.51 to 2.72 ms. Keep parallelism and the allocator defaults rather than treating one small settled sample as a memory guarantee.

## Fire replay experiment

Use [Fire 0.0.3.10](https://github.com/justrach/firelang/releases/tag/v0.0.3.10) (`fire` on PATH), Python 3.9+ and the repository Rust compiler:

```sh
mkdir -p target/fire-lab
fire check scripts/bench-fire/replay.fire
fire build scripts/bench-fire/replay.fire --small -o target/fire-lab/replay-fire
scripts/heavy-build.sh rustc --edition=2024 -C opt-level=z -C strip=symbols -C lto=fat -C codegen-units=1 scripts/bench-fire/replay.rs -o target/fire-lab/replay-rust
python3 scripts/bench-fire/replay.py target/fire-lab/replay-fire target/fire-lab/replay-rust
```

`replay.fire` implements the cursor and replacement behavior of `RunJournal::replay` on a **subset** of the input. `replay.rs` is an equal-work streaming control, not the production Rust engine. Both use a 64 KiB window on a seekable, immutable file of canonical JSONL with `seq` first, ascending positive sequence numbers of at most 18 digits, newline-terminated rows up to 64 KiB and an optional incomplete final row. The runner checks gaps, cursor reset, boundary splits, escaped text, and a torn tail. It compares every output byte in three full replays of a 37,016,734-byte synthetic journal, and fails if executable size, peak footprint or peak RSS reaches 10 MB. No real data should be passed to these programs.

| Replay only | Executable bytes | Max footprint bytes | Max RSS bytes |
|---|---:|---:|---:|
| Fire | 35,352 | 1,786,264 | 2,228,224 |
| Rust | 302,864 | 1,769,880 | 2,260,992 |

These programs forward record bytes rather than validating and constructing typed events. They omit arbitrary malformed-record recovery, live appends, agent execution, IPC, storage and sync. Their sizes cannot be extrapolated to a complete port. The evidence supports a much smaller Fire executable for this operation, but not a significant RAM advantage over a bounded Rust implementation.
