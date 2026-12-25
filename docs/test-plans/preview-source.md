# From Web preview to source (macOS)

| Id | Action | Expected | Layer | Test |
|---|---|---|---|---|
| PS-1 | Inspect a local React button nested inside a component | Capture the button definition, not the render site of its parent. Nothing is injected into saved pages. | Detached WKWebView | `preview source: the native DOM inspector` |
| PS-2 | Inspect at 390 px with an existing draft; choose Open source | Preserve draft, append relative path, line and column. No automatic read or send. Jump to the line in the chat's workspace editor; returning keeps the page and width. | UI tree + synthetic RPC | `preview source: inspect to editor and back` |
| PS-3 | Navigate or switch chat while inspecting, or select a node without usable metadata | No stale action or cross-chat draft. Inspection without a source still captures element context. | UI tree | `preview source: ignore stale picks and clear unavailable targets` |
| PS-4 | Resolve framework paths and line numbers | Accept project-relative web source and absolute paths under the checkout; reject outside paths and non-source files. Report a missing line rather than selecting the wrong text. | Rule | `preview source rule:` |
| PS-4a | Resolve a component filename containing U+0085 (NEXT LINE) | Reject the control character; no editor target. | Rule | `preview source rule: reject Unicode control characters in component names` |
| PS-5 | Open a source from a small local project beside chat | Show the source action, editor and retained preview in both appearances and window modes. | Offscreen scene | `preview-source.json` |

## PS-4 breaker results

- 1 tried / 1 killed / 0 surviving. Changed the coordinate cutoff from `<= 0` to `<= 1`. The checkout test failed on line 1 (`expected 1, found null`), 19/20 passed. Manually restored the cutoff; 20/20 passed.
- PS-4a: the restored resolver accepted U+0085 in a filename. With the new regression test, 20/21 passed; only PS-4a failed.

## Live preview annotations

| Id | Action | Expected | Layer | Test |
|---|---|---|---|---|
| PS-6 | Place pins on a button with pointerdown, pointerup and click | The button's click handler never runs. | Detached WKWebView | `native preview annotations` |
| PS-7 | Hide the tools with Comment armed, move and click the button | No hover outline or new pin; the button activates once. | Detached WKWebView | `native preview annotations` |
| PS-8 | Place a pin, type in the note beside it and press Enter | Editing finishes and the pin retains the note. | Detached WKWebView | `native preview annotations` |
| PS-9 | Press Escape in an empty new note | Dismiss the editor and remove the empty pin. | Detached WKWebView | `native preview annotations` |
| PS-10 | Hand off a note on an element with source metadata | The draft includes available source context alongside the note. | Detached WKWebView | `native preview annotations` |

## PS-6 breaker results

- 1 tried / 1 killed / 0 surviving. Bypassed click suppression after the tool returned to Select. The detached WKWebView reported `Annotating: 2 clicks` instead of `Annotating: 0 clicks` (19/20 passed). Restored the exact guard manually.
