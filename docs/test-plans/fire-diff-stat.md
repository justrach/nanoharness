# Fire line-change counts

The public `harness_doc::diff_stat` result is persisted with a tool edit. Preserve the path and both counts on either backend. All inputs are synthetic.

| ID | Caller | Required result | Layer | Test |
|---|---|---|---|---|
| DS1 | Request the native engine and call the checked export with repeated and high-bit line IDs | The kernel exists, returns the minimal insertion plus deletion count and leaves scratch guards intact | Fire ABI | `test_line_ids` |
| DS2 | Edit an empty file, add a new file, change CR, LF, CRLF or the final newline | Preserve the new-file line rule and exact existing-file line boundaries | host | `line_endings_and_new_files` |
| DS3 | Insert, delete, move and repeat Unicode lines with a deterministic seed | Match both counts from the previous implementation in both directions | differential | `repeated_and_generated_edits` |
| DS4 | Replace a line and append a line to a 65,537-line file | Distinguish IDs above 16 bits and retain the path | differential | `large_sparse_edit` |
| DS5 | Supply exact or undersized scratch, or truncate an input by one byte | Accept exact scratch, reject malformed buffers with the sentinel and preserve guard words | Fire ABI | `test_line_ids` |
| DS6 | Rewrite 8,192 repeated lines between unchanged first and last lines | Report all additions and deletions in under 16 times the cost of an equal-size sparse edit | host cost | `disjoint_replacement_scales_like_a_sparse_edit` |
| DS7 | Mix unique, repeated and reordered shared lines in trimmed interiors of 63, 64, 65 and 521 lines | Match the original counts in both directions across the filter threshold, including additions and deletions of lines unique to each side | differential | `partially_shared_lines_at_filter_boundary` |

For native verification set `HARNESS_FIREC` to the absolute path of the Fire 0.0.3.13 macOS arm64 driver. Run `python3 crates/doc/tests/test_fire_diff_stat.py` and `scripts/heavy-build.sh cargo test --locked -p harness-doc --test fire_diff_stat`. Repeat the Rust tests with the variable unset to check portability. Compare the same optimized headless builds and check that the native runtime dependency graph drops `similar` before reporting size changes.

The native export receives at least `4 * (n + 1)` bytes of mutable scratch for `n` old lines followed by two read-only arrays of little-endian u32 line IDs. The checked return carries the distance and a success word. A malformed input returns `u64::MAX` as its distance. The host owns line interning and the distinction between a new and an existing file.

## Breaker results

Applied each mutation independently to `9a2cf151` and restored the original after each run. Of 10 tried, 6 failed the original narrow tests and 4 survived until DS5 was added. All 10 were caught.

| Mutation | Tried | Caught by |
|---|---:|---|
| Choose the smaller frontier or truncate IDs to 16 bits in Fire | 2 | DS1 |
| Swap output counts, invert prefix matching or pass the old input twice | 3 | DS2, DS3 |
| Choose the smaller frontier in portable Rust | 1 | DS2, DS3 |
| Allow one fewer scratch slot or require one extra slot | 2 | DS5 |
| Remove either input's whole-word length check | 2 | DS5 |

A separate native probe agreed with a longest-common-subsequence oracle on every pair of ID sequences of lengths zero through seven over `{0, u32::MAX}` (65,025 pairs). Exact scratch guards and read-only inputs survived. Identical, insert-only and delete-only inputs of 100,000 lines passed. DS1 and DS5 passed 20 consecutive runs.

DS6 exposed quadratic work for disjoint interiors. Before the fix, the native replacement took 242 ms against a 4.7 ms sparse edit. Portable debug took 1,139 ms against 7.1 ms. The test uses the fastest of repeated runs to limit scheduling noise.

After filtering out IDs found on only one side, DS6 met the 16× budget. DS7 confirmed that filtering still counts discarded lines and preserves the order of shared lines. All five Rust tests passed 20 consecutive runs on each backend.

## Measured effect on the engine

These are cumulative sizes of the stripped macOS arm64 executable before distribution signing, with Fire 0.0.3.13. The table separates the port from the other size changes on this branch. Link-time optimization and Mach-O alignment can change the savings on another build.

| Change | Executable bytes | Bytes saved in this step |
| --- | ---: | ---: |
| v0.2.300 candidate | 14,967,312 | — |
| Compact unwind from #502 | 14,257,296 | 710,016 |
| Fire line counts, with `similar` retained for tests only | 14,240,624 | 16,672 |
| Omit unused SQLite full-text, spatial and dbstat modules | 14,024,160 | 216,464 |
| Share Tokio task code across long-lived adapter workers | 13,974,192 | 49,968 |

The SQLite change keeps the bundled library, WAL, JSON and API armor. Synthetic store and usage tests passed. A separate smoke test opened a database with an unrelated FTS5 table read-only, then verified writes to ordinary tables, triggers and integrity with the original library. The smaller engine cannot query that FTS5 index itself. Restore its module before adding such queries.

The adapter change allocates once per worker. Typed results, per-event processing and cancellation stay on their existing paths. For the last step alone, `--max-ratio=0.998` failed on the unchanged binary and passed after sharing workers. The synthetic transcript survived restart between the first and last builds in both directions.

```sh
# Build at each revision with HARNESS_FIREC set and save each binary outside target.
scripts/heavy-build.sh scripts/engine-size.sh build
node scripts/bench-engine-size.mjs --port-parity --repeat=200 before="$BEFORE" after="$AFTER"
node scripts/bench-engine-size.mjs --samples=24 --repeat=200 before="$BEFORE" after="$AFTER"
```

For the first and last builds, median startup took 24.07 and 24.46 ms respectively. Reopening the 115,264-byte synthetic transcript took 1.99 and 2.03 ms. The size reduction is 993,120 bytes. The executable would need to lose another 4,974,193 bytes to fall below 9,000,000 bytes.
