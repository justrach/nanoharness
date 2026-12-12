# Live editor analysis

These integration tests use synthetic unsaved C buffers and `/usr/bin/clangd` on macOS, with the same availability gate as definition lookup. Editor wiring and UI coverage are separate.

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| LSP-1 | Analyzes an undeclared name after an emoji with no caret, then fixes the same buffer | One diagnostic names the identifier at its UTF-8 byte offset, no hover; after the fix the count, offset and both texts are clear | clangd integration | `editor LSP system clangd reports and clears unsaved C diagnostics` |
| LSP-2 | Places the byte caret on a function call after emoji while another line has an error | Hover identifies the function and return type, and the result retains the unrelated diagnostic and its byte offset | clangd integration | `editor LSP system clangd returns hover alongside diagnostics` |

## Breaker pass

**1 tried / 1 killed / 0 surviving.** In a disposable copy, required `pos != null` as well as `analysis != null` to collect diagnostics. LSP-1 expected one diagnostic without a caret and received zero. The other eight tests passed, including LSP-2.

With the original implementation, all nine tests plus the disposable `breaker analysis limits and repeated diagnostics` probe passed. A 512-byte copy dropped a split emoji but kept an exact-fit emoji intact. A caret inside an emoji and a 1 MiB + 1 byte document returned `InvalidPosition` and `DocumentTooLarge` respectively. Empty C input at caret zero returned no diagnostics or hover. Two undeclared names in CRLF input with Hebrew and emoji produced two diagnostics and the expected first byte offset. No defect found. No UI or server fault injection exercised.

From `apps/nano`: `../../scripts/heavy-build.sh zig test src/editor_lsp.zig -lc` (Zig 0.17.0; substitute the disposable filename for breaker runs).
