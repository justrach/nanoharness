# File search resource limits

Test the engine's `Repos::search_files` entry point directly, using temporary
synthetic checkouts. RPC already bounds queries; the engine must enforce its own
limits for callers that bypass RPC. Featured paths are ranking hints, not a
request to read files: ignore individual unsafe hints without suppressing
normal results or valid hints.

| Id | Caller | Then | Layer | Test |
|---|---|---|---|---|
| SR-1 | Searches with 257 Unicode characters, against both an existing checkout and a missing root | Both get the 256-character limit error; no per-root search gates or cached indexes are created | Engine, refusal | `search_limits_reject_257_unicode_characters_before_search_setup` |
| SR-2 | Passes 65 featured paths, against both an existing checkout and a missing root | Both get the 64-path limit error; no per-root search gates or cached indexes are created | Engine, refusal | `search_limits_reject_65_featured_paths_before_search_setup` |
| SR-3 | Searches with exactly 256 Unicode characters (more than 256 bytes) | The query runs and returns the matching file | Engine, boundary | `search_limits_accept_256_unicode_characters` |
| SR-4 | Passes exactly 64 existing featured paths, alternating absolute in-root paths and relative paths | Search succeeds and its first two results follow the supplied priority | Engine, boundary | `search_limits_accept_and_rank_64_relative_and_absolute_featured_paths` |
| SR-5 | Passes a 4,097-byte hint with fewer than 4,096 characters, alongside a valid hint | The oversized hint does not promote its would-be match; the valid hint still ranks first | Engine, ranking | `search_limits_ignore_overlong_featured_paths_without_losing_valid_hints` |
| SR-6 | Passes absolute and relative hints resolving to a sibling with a shared path prefix, and on Unix a symlink hint resolving there | Results and order are identical to a search with only the valid in-root hint | Engine, ranking | `search_limits_ignore_outside_root_featured_paths` |
| SR-7 | Searches 12 temporary projects in sequence for a Unicode filename | At most four cached indexes and one remaining gate; matching still works | Engine, memory | `search_limits_bound_retained_indexes_and_dead_gates` |

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib search_limits`.
The missing-root cases check that input validation takes precedence over a
root resolution error; gate and cache checks verify that rejected requests
leave no search state. These are not a syscall trace. The oversized-hint case
also guards against lexically normalizing an oversized alias into a rankable
path; an OS that already rejects the long raw path can mask a missing explicit
byte check in an implementation that always canonicalizes the raw hint.

The desktop RPC currently collects at most 32 hints from chat tool calls and
checkout diffs. It expects unusable hints to disappear, not fail the search.
No UI or persistence behavior is changed or covered by this plan.

## Breaker mutation review

Baseline: `scripts/heavy-build.sh cargo test -q -p harness-engine --lib search_limits`
passed all 7 tests. Boundary review: SR-2 rejects 65 hints before search setup,
while SR-4 accepts and ranks exactly 64 hints.

| Mutation | Result | Evidence |
|---|---|---|
| Change featured count rejection from `> 64` to `>= 64` | Killed | SR-4 failed because 64 hints were rejected; 6 other tests passed. |

One mutant tried, one killed, none surviving. The temporary mutation was undone.
