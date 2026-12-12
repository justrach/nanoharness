# Editor LSP: one unsaved document

`definition` takes a workspace-relative path for language selection only. Input and output are UTF-8 byte offsets in the same snapshot. On macOS, focus a local C or C++ source file in Editor mode, put the caret on a call and press F12 (Fn+F12 on media keyboards). The desktop launches clangd only for that lookup, not on startup or while typing. The command is single-file: no project index, remote device, or persistent server.

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| LSP-1 | Moves through accented text, emoji and a final newline | Bytes round-trip through zero-based UTF-16 positions | rule | `editor LSP converts byte offsets and zero-based UTF-16 positions` |
| LSP-2 | Supplies a split character, surrogate pair midpoint or out-of-buffer position | `InvalidPosition`, no jump | failure | `editor LSP rejects invalid caret and target positions` |
| LSP-3 | Selects relative C and C++ paths or a disguised text file | Stable synthetic URIs per language; `.c.txt` is unsupported | rule | `editor LSP virtual documents depend only on source language` |
| LSP-4 | Receives a local location alone or in an array | Returns its start byte, accounting for emoji | rule | `editor LSP reads the start of a local definition` |
| LSP-5 | Receives another URI with the same basename, an incomplete range or no locations | No jump | refusal | `editor LSP ignores foreign and unusable results` |
| LSP-6 | Looks up a call in synthetic unsaved C with emoji before both identifiers | `/usr/bin/clangd` returns the definition byte on macOS when executable | integration | `editor LSP system clangd finds an unsaved C definition` |
| LSP-7 | Presses F12 over an unsaved call | Moves the caret to its definition without saving | UI | `editor LSP F12 jumps within an unsaved buffer without saving` |
| LSP-8 | Uses Developer mode or a remote checkout | The shortcut hint is absent | UI | `editor LSP is unavailable outside Editor mode or on a remote checkout` |
| LSP-9 | Moves the caret during a C++ lookup | Late reply cannot move it back | UI | `editor LSP ignores a stale C++ jump after the caret moves` |

`scenes/editor-lsp.json` checks the status hint in windowed and fullscreen layouts. The mounted editor tests exercise both the key and shortcut paths, not physical AppKit key delivery.

Breaker review: a missing range end returned byte 4 instead of null on the emoji fixture. LSP-5 now covers missing and reversed ends. Only the first same-document range is converted, avoiding repeated full-buffer scans. A disposable mutation dropping the URI match failed LSP-5 (expected null, got byte 4).

From `apps/nano`: `../../scripts/heavy-build.sh zig build test -Dtest-filter='editor LSP'` or, for the client alone, `../../scripts/heavy-build.sh zig test src/editor_lsp.zig -lc`.
