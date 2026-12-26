# Desktop HTML design preview

A local send authorizes opening a named HTML file in the chat's project root for up to ten minutes. A later local edit can refresh that same visible preview. Closing it ends this behavior until another explicit request.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| DP-1 | Ends a poster brief with “Open poster.html in the built-in browser.” or “Preview poster.html.” | Return the basename. Reject incidental mentions, negative instructions, commands, code, links, hidden files, paths and multiple targets. | Rule | `design preview requires an explicit final sentence naming one HTML file` |
| DP-2 | Sends the brief, waits for a successful write, requests an edit and closes the tab | Open once beside the composer. Reuse the browser and viewport on a matching absolute edit. Later frames leave the panel closed. | UI tree | `design preview opens once for a write and reuses the browser on revision` |
| DP-3 | Receives a failed write, read, command, or another file inside or outside the root | Leave the file server and browser untouched. A fresh successful edit can open the requested preview. | Refusal | `design preview ignores failed tools and writes outside the requested root file` |
| DP-4 | Sends a pending, failed, withdrawn, negated or remote request, changes device, or receives someone else's turn | Only the acknowledged request from this window and its matching turn can open a file. | Send and UI tree | `design preview requires this local acknowledged turn` |
| DP-5 | Replays history, switches away and back, disconnects, or waits until the time limit | Historical and stale turns stay closed. A write at 599.999 seconds qualifies. At 600 seconds the request expires. | State | `design preview ignores reset replay and expires ten minutes after sending` |
| DP-6 | Asks “Make the headline blue.” while the poster is visible, then closes it before the next edit | Re-resolve the file once on success. Preserve the foreground tab and tablet width. An ordinary edit after closing leaves it closed. | UI tree | `design preview refreshes only a visible poster on an ordinary follow-up` |
| DP-7 | Views a synthetic poster conversation beside a local preview | The responsive preview toolbar remains available in a window and fullscreen. | Snap | `scenes/design-preview.json` |
| DP-8 | Chooses View source, then navigates the browser elsewhere | Open the same file in the project's editor. Forget the association on navigation. | UI tree | `design preview opens the matching source and drops its association on navigation` |
| DP-9 | Asks for a color change while the preview is zoomed in | WebKit loads the revised HTML in the same view at the same zoom. | Native macOS | `design preview reloads the changed poster in the same zoomed WebKit view` |
| DP-10 | Hides the panel before an edit completes, then shows the panel again | Keep the tab and skip the hidden refresh even on a later frame. | UI tree | `design preview skips an edit that finishes while its panel is hidden` |
| DP-11 | Wraps “Do not open” or “Never preview” over two lines, or starts an instruction after a complete sentence | Respect the refusal across LF and CRLF. Accept the separate affirmative sentence. | Rule | `design preview distinguishes a wrapped refusal from a new command` |
| DP-12 | The file resolver returns access denied and another frame arrives | Leave the browser closed, explain what to check and avoid retrying on the next frame. | Failure | `design preview reports an unreadable file just once` |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter="design preview"` and `../../scripts/heavy-build.sh zig build snap -- scenes/design-preview.json /tmp/design-preview`. The UI tests inject a synthetic URL and exercise send acknowledgments and transcript frames without opening a network listener. The scene explicitly routes a synthetic URL to verify panel layout. Offscreen rendering does not exercise WebKit page contents.

## Design checks

1. View source opens the matching editor tab in DP-8.
2. The toolbar shows the filename while it belongs to the preview. Navigation drops the association.
3. One file icon opens source. Reload, copy address and the external browser use their existing controls.
4. A missing or unreadable file produces a notice asking the user to check that file in the project folder.
5. Follow-ups preserve the active tab, viewport and zoom. Requests expire and are never restored on restart.
6. The toolbar uses existing text and button components. Selection in the composer, transcript and page remains native.
7. Transcript Markdown and math take the same rendering path as any other message.
8. An unresolved, rejected or failed write cannot signal a new preview.
9. The window and fullscreen use the same toolbar and viewport choices in both themes.
10. DP-7 uses a made-up poster. DP-9 checks two temporary HTML documents through the app's local WebKit scheme.

The initial 27 filtered cases passed 20 consecutive runs on macOS. DP-9 checks the changed document title and page zoom in a hidden WebKit view.

## Mutation and failure checks

Three mutations were tested separately against the first implementation. The initial suite caught two. DP-10 caught the remaining mutation on a second run.

| Change in `design_preview.zig` | Initial result | Evidence |
|---|---|---|
| Expire only after 600 seconds, allowing the exact boundary | Killed | DP-5 resolved the file once at 600 seconds. It expected zero calls. |
| Drop the matching user message ID check | Killed | DP-4 resolved the file for another turn. It expected zero calls. |
| Ignore whether the host panel is open | Survived | Closing a tab removes it entirely. DP-10 instead hides the panel with the tab still active. The mutant resolved the file twice instead of once. |

The attack pass found that `Do not\nopen poster.html.` was treated as an affirmative command because the parser started over at the newline. DP-11 reproduces this on the original implementation. DP-12 passed with a synthetic access error and a repeated transcript frame.

DP-11 now requires sentence punctuation before a final command when a brief precedes it. A wrapped refusal stays intact. All 30 filtered cases passed 20 consecutive runs on macOS after this fix. All three mutations are detected.

A separate local smoke check used a temporary project and the production HTML preview server. An acknowledged synthetic write opened a poster, then an edit changed the document title and the rendered colors in the same WKWebView. These two page captures are separate from the offscreen app screenshots.
