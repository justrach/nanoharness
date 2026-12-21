# Fire session engine experiment

For the **production** Fire control path see [the engine build and verification guide](../../docs/test-plans/fire-main.md). This directory is a standalone, in-memory slice of `harness-engine`, not `graff` or a replacement for the desktop daemon. Feed synthetic events on stdin. No providers, network, accounts, persistent storage or child processes. Keep the Rust engine as the reference.

## Run from the repository root

Use the [Fire 0.0.3.10 release](https://github.com/justrach/firelang/releases/tag/v0.0.3.10) driver (`firec --version` should report `fire 0.0.3.10`), Z3, Python 3.9+ and the pinned Rust toolchain. On macOS arm64 with the release already unpacked:

```sh
f=target/fire-lab/fire-0.0.3.10-macos-arm64/firec
src=experiments/fire-engine/engine.fire
bin=target/fire-lab/sessions
scripts/heavy-build.sh "$f" check "$src"
scripts/heavy-build.sh "$f" axioms "$src"
scripts/heavy-build.sh "$f" build "$src" --small -o "$bin"
python3 experiments/fire-engine/check.py "$bin" --profile
scripts/heavy-build.sh cargo test --locked -p harness-engine --test fire_port
printf 'start 0\ndelta 0 hello\ndone 0\nreplay 0 0\n' | "$bin"
```

`--profile` is macOS only. It writes 4,096 × 1,024 payload bytes per slot, checks every acknowledgement and the last 32 records of each slot, and fails for a binary ≥1,000,000 bytes or either OS memory high-water mark ≥10,000,000 bytes. The parent generating the fixture is not measured. Example Apple Silicon run: 35,320-byte executable, 2,163,120-byte peak physical footprint, 2,588,672-byte maximum RSS. These are observations for this workload, **not** a process limit or a comparison to the entire Rust engine. See [earlier measurements](../../scripts/bench-fire/README.md) for the equal-work scanner comparison.

## Protocol and proof boundaries

One LF-terminated command at a time; `S` is a digit `0`–`7`. `start S` opens a run, `delta S TEXT` appends 1–1024 non-LF bytes, `done S` or `cancel S` appends a terminal event. Success returns `ok`; a malformed command or invalid transition returns `err` without changing history. `status S` returns `idle`, `running`, `done` or `cancelled`. The engine discards an unfinished frame at EOF.

`replay S CURSOR` returns numbered events strictly after an unsigned decimal u64 cursor, followed by `end`. An ahead cursor resets to zero. Each slot keeps the last 32 events across turns; an unavailable prefix returns **only** `gap`. This differs from Rust's disk-backed full history. All data is lost at process exit.

Fire checks the executable helpers for disjoint slot bounds, cell indexing, accepted transitions, resulting state, cursor reset and retention. The verifier assumes the standard runtime's buffer and I/O operations. It does not establish liveness, disk durability or actual RSS. The [test plan](../../docs/test-plans/fire-engine.md) covers malformed frames, live pipes and state isolation. `journal.json` supplies typed events and expected sequence numbers to both Fire's black-box tests and Rust's real `RunJournal`.

## Gates before a full port

1. `python3 experiments/fire-engine/check.py "$bin" --require-durable` **fails today**: a future `--store DIR` mode must preserve more than 32 events and continue numbering across processes. The Rust test also exercises torn tails and stale sessions. Disk mode must handle both before adoption.
2. Once a candidate implements the authenticated headless protocol, run `node scripts/bench-engine-size.mjs --port-parity rust="$rust" candidate="$candidate"` (Node 24, paths to full binaries). It generates a mock turn via IPC and compares the entire ordered transcript after reopening a copy with the other binary, in both directions. This gate was exercised with two Rust builds; the Fire stdin experiment cannot serve IPC.
3. Before switching the app, cover provider streaming, interrupted runs, queue pause/resume, approvals and refusals, document sync and [shared chat2 vectors](../../protocol/README.md). Repeat memory checks with the full workload; a passing bounded session test is not evidence for those paths.
