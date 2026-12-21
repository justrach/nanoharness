# NanoHarness journal decoding and system SQLite

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| FD-1 | Decodes serde rows for both delta kinds at decimal, 32-bit, signed and unsigned sequence boundaries | Recovers the exact sequence, type and text, including empty strings, controls, UTF-8, escapes and a long row | native | `canonical_deltas_match_serde` |
| FD-2 | Supplies invalid sequences, raw controls, invalid escapes or unescaped quotes | Returns `None` without partial decoding | native | `rejects_bad_sequences_and_strings` |
| FD-3 | Truncates rows, appends bytes, adds or reorders fields, or changes event type | Returns `None` so serde retains responsibility for other shapes | native | `declines_other_shapes_and_incomplete_frames` |
| FD-4 | Replays a mixed synthetic journal from the start, a cursor and a reset | Keeps canonical and fallback rows in order and skips malformed ones | public, both builds | `mixed_replay_preserves_serde_fallback` |
| FD-5 | Opens a journal with a torn tail and appends a delta | Recovers the latest valid row and next sequence, isolates the fragment and reports the new tail | public, both builds | `tail_skips_torn_rows_and_resumes_sequence` |
| FD-6 | Damage the fixed delimiters, digit or escape, or send `\u0100` | Decline the row instead of returning fabricated text or a sequence | native | `declines_damaged_frames_and_delegates_non_control_unicode` |
| SQL-1 | Inspect release engine | Bundled SQLite file header, no direct SQLite dylib | Mach-O | `test-system-sqlite.sh` |
| SQL-2 | Inspect local system engine | Only Apple SQLite linked; reject Homebrew | Mach-O | `test-system-sqlite.sh` |
| SQL-3 | Check system symbol ownership | Import `sqlite3_step`, no local SQLite copy | binary | `test-system-sqlite.sh` |
| SQL-4 | Recover synthetic chat in each direction | Identical transcripts | persistence | `test-system-sqlite.sh` |

FD-1–3 fail with a decoder returning `None`. FD-4–5 preserve existing behaviour on both native and portable builds. The linkage test rejects two copies of the bundled engine before attempting recovery.

## Results

The Fire verifier accepted `decode.fire` without capabilities or external symbols. The native ABI tests caught 4 of 10 compiled mutations initially and all 10 with FD-6. The six native decoder tests and the two portable replay tests each passed 20 runs. Nine sync store tests passed using Apple SQLite. Both engine pairs (before/after decoding, bundled/system) recovered identical synthetic transcripts in both directions.

The SQLite script checks caught five mutations. Additional synthetic cases exposed three gaps: malformed or multiline versions, truncated install names with spaces, and treating a read error as an absent header. All five new cases and 15 controls passed after tightening those checks.

## Reproduce on macOS arm64

Set `HARNESS_FIREC` to the absolute path of the Fire 0.0.3.10 driver. The local comparison requires Apple SQLite 3.54.x or later in the 3.x series. It uses a separate Cargo target directory; do not package that binary for macOS 12, where the system SQLite cannot be assumed to support the schema and APIs. The release retains patched bundled SQLite. The storage API and format are unchanged.

```sh
scripts/heavy-build.sh cargo test --locked -p harness-engine --test fire_decode --test journal_window --test fire_port
scripts/heavy-build.sh scripts/bench-fire/system-sqlite.sh test
bundled=$(scripts/heavy-build.sh scripts/engine-size.sh build)
apple=$(scripts/heavy-build.sh scripts/bench-fire/system-sqlite.sh build)
scripts/test-system-sqlite.sh "$bundled" "$apple"
node scripts/bench-engine-size.mjs --macos-memory --samples=12 --repeat=200 "bundled=$bundled" "apple=$apple"
```

For the three-way comparison, add `"baseline=$before"` before the two labels, where `before` points to the saved native executor build from before the decoder change. Medians below are for the full headless engine, 12 samples per build and a 115,190-byte synthetic transcript. Footprint and resident set size (RSS) are decimal MB, in startup / replay / generation order.

| Build | Executable bytes | Footprint (MB) | RSS (MB) | Startup / first replay (ms) |
|---|---:|---|---|---|
| Before decoder | 14,916,576 | 9.36 / 12.01 / 16.86 | 23.01 / 26.64 / 32.25 | 29.68 / 2.44 |
| Fire decoder, bundled | 14,916,592 | 9.18 / 12.06 / 17.02 | 22.79 / 26.70 / 32.35 | 30.28 / 2.48 |
| Fire decoder, system | 14,029,392 | 9.34 / 12.08 / 17.20 | 22.39 / 26.19 / 32.13 | 32.40 / 2.47 |

The 887,200-byte reduction comes from linking the OS library, not from removing serde. It did not produce a comparable reduction in physical footprint. The native decoder handles text and reasoning deltas; other shapes and portable builds still use serde.
