# Test plan: workspace directory cursor validation

Reject invalid cursors in `list_directory_blocking` before accessing the
workspace directory. The refusal tests use a missing root as a deterministic
check on error precedence: cursors rejected up front return `BadParams`;
requests that reach the directory check get `Io`. This checks ordering without
filesystem tracing, large directory fixtures, or timing thresholds.

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| WC-1 | Supplies a cursor with invalid hex | `BadParams` before directory access | engine failure | `cursor_rejects_invalid_hex_before_directory_access` |
| WC-2 | Supplies valid hex that decodes to invalid JSON | `BadParams` before directory access | engine failure | `cursor_rejects_invalid_json_before_directory_access` |
| WC-3 | Supplies a 128 KiB hex cursor containing otherwise-valid JSON with trailing whitespace | `BadParams` before directory access; syntactic validity does not bypass the size bound | engine failure | `cursor_rejects_oversized_json_before_directory_access` |
| WC-4 | Supplies an unsupported version, with all other fields matching | `BadParams` before directory access | engine failure | `cursor_rejects_wrong_version_before_directory_access` |
| WC-5 | Supplies a cursor for a different directory | `BadParams` before directory access | engine failure | `cursor_rejects_wrong_directory_before_directory_access` |
| WC-6 | Supplies a cursor with a different ignore mode | `BadParams` before directory access | engine failure | `cursor_rejects_wrong_ignore_mode_before_directory_access` |
| WC-7 | Supplies offset `MAX_DIRECTORY_ENTRIES + 1` | `BadParams` before directory access | engine failure | `cursor_rejects_offset_above_directory_entry_limit_before_directory_access` |
| WC-8 | Supplies a matching cursor with a 4,096-byte path at six JSON bytes per path byte, then hex encoded, and offset exactly `MAX_DIRECTORY_ENTRIES` | Preflight accepts both inclusive limits; the missing root still produces `Io` | engine boundary guard | `cursor_preflight_allows_maximally_escaped_path_and_max_offset` |
| WC-9 | Lists a synthetic directory over two pages, then reuses the cursor after adding an entry | Directory ordering and pagination are unchanged; the stale cursor still asks the caller to restart | engine pagination guard | `cursor_list_orders_directories_pages_and_detects_stale_cursors` |
| WC-10 | Supplies a short or non-hex SHA-256 fingerprint | `BadParams` before directory access | engine failure | `cursor_rejects_malformed_fingerprint_before_directory_access` |

```bash
scripts/heavy-build.sh cargo test -p harness-engine --lib workspace_files::tests::cursor -- --nocapture
```

These tests exercise the engine only, with synthetic temporary paths and no
live app. The boundary path is accepted by the workspace path validator and
is not created on disk, so the test does not depend on host path limits.

## Breaker results

All 10 tests passed at baseline. Three independent mutations were tried, three
were killed, and none survived. Each mutation was reverted before the next run.

| Mutation | Test that failed | Observed result |
|---|---|---|
| Reject offsets equal to the entry limit (`>` → `>=`) | WC-8 | `BadParams` instead of `Io` at the inclusive limit |
| Disable the encoded cursor size check | WC-3 | Oversized valid JSON reached the missing root (`Io`) |
| Keep the fingerprint length check but remove the hex check | WC-10 | A 64-byte non-hex fingerprint reached the missing root (`Io`) |

Boundary review (not additional runtime tests): empty input fails JSON parsing;
odd-length and non-ASCII hex fail decoding. Directory names, including
right-to-left text, are compared to the request's wire path. The post-scan
bounds check rejects offsets beyond the actual entry count before slicing.
No new defect was found in these cases.
