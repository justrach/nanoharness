# Fire line-change counts

The public `harness_doc::diff_stat` result is persisted with a tool edit. Preserve the path and both counts on either backend. All inputs are synthetic.

| ID | Caller | Required result | Layer | Test |
|---|---|---|---|---|
| DS1 | Request the native engine and call the checked export with repeated and high-bit line IDs | The kernel exists, returns the minimal insertion plus deletion count and leaves scratch guards intact | Fire ABI | `test_line_ids` |
| DS2 | Edit an empty file, add a new file, change CR, LF, CRLF or the final newline | Preserve the new-file line rule and exact existing-file line boundaries | host | `line_endings_and_new_files` |
| DS3 | Insert, delete, move and repeat Unicode lines with a deterministic seed | Match both counts from the previous implementation in both directions | differential | `repeated_and_generated_edits` |
| DS4 | Replace a line and append a line to a 65,537-line file | Distinguish IDs above 16 bits and retain the path | differential | `large_sparse_edit` |

For native verification set `HARNESS_FIREC` to the absolute path of the Fire 0.0.3.13 macOS arm64 driver. Run `python3 crates/doc/tests/test_fire_diff_stat.py` and `scripts/heavy-build.sh cargo test --locked -p harness-doc --test fire_diff_stat`. Repeat the Rust tests with the variable unset to check portability. Compare the same optimized headless builds and check that the native runtime dependency graph drops `similar` before reporting size changes.

The native export receives mutable scratch of `4 * (2 * (n + m) + 3)` bytes followed by two read-only arrays of little-endian u32 line IDs. The checked return carries the distance and a success word. The host owns line interning and the distinction between a new and an existing file.
