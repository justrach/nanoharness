# Editor find and replace — buffer rules

From `apps/nano`: `../../scripts/heavy-build.sh zig test src/editor_find.zig -lc`. Synthetic buffers only; UI wiring and scenes are separate.

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| EF-1 | Searches forward from a match, inside it and at EOF | Includes the current start, advances to the nearest next match, then wraps to the first | rule | `editor find forward includes start and wraps` |
| EF-2 | Searches backward at a match end, inside a match and at zero | Chooses the latest complete match ending at or before the cursor, wrapping to the last | rule | `editor find backward requires a complete match and wraps` |
| EF-3 | Searches both ways for punctuation after UTF-8, different case, empty or missing text | Exact byte offsets only; empty or absent queries never match | rule | `editor find is literal and byte indexed` |
| EF-4 | Replaces adjacent and overlapping occurrences, including replacement text containing the query | Consumes original non-overlapping matches left to right without rescanning insertions | rule | `editor find replaces original matches once` |
| EF-5 | Replaces an absent query | Returns a separately owned mutable copy | rule | `editor find owns unchanged output` |
| EF-6 | Deletes matches or expands to exactly the byte cap | Accepts shrinking an oversized input, zero-byte output and exact fit | rule | `editor find limits output not input` |
| EF-7 | Requests replacement with an empty query | Rejects with EmptyQuery | failure | `editor find rejects empty replacement query` |
| EF-8 | Exceeds the cap by one byte through growth, trailing text or unchanged input | Rejects with TooLarge rather than truncating | failure | `editor find rejects oversized output` |
| EF-9 | Looks up lines across UTF-8, CRLF, blank lines, trailing LF and an empty buffer | Returns one-based line starts as byte offsets, including final empty line; zero and nonexistent lines return null | rule | `editor find maps physical lines to byte offsets` |

## Breaker pass

**1 tried / 1 killed / 0 surviving.** In a disposable copy, changed the replacement budget check from `replacement.len > (limit - retained) / matches` to `>=`. EF-4 and EF-6 failed with `TooLarge` on exact fits; the other seven tests passed.

With the original implementation, all nine tests plus the disposable `breaker straddle and extremes` probe passed. Both directions found `אב😀` at byte 1 in `xאב😀y` from inside the match and from `maxInt(usize)`. The maximum line number returned null. Replacing three adjacent `אב` pairs with emoji fit exactly; replacing 65,536 ASCII bytes with one emoji each failed as expected at a 262,143-byte cap. No defect found. Used the standalone command above with Zig 0.17.0 and the disposable filename; no UI exercised.
