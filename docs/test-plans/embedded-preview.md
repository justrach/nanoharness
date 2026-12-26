# Embedded HTML preview beside chat

| Id | The user | Then | Layer | Test |
|---|---|---|---|---|
| EP-1 | Opens a local poster beside chat at the default 520 pt width | The filename and 390 preset share one row. View source is accessible and the page starts within 38 pt of the host content top. | UI tree | `design preview integrated toolbar shares one row above the page` |
| EP-2 | Opens the poster in a window in Light and Dark | The 6 pt gap uses the page color with one centered 1 pt divider. | UI tree | `design preview integrated divider paints one hairline on the page` |
| EP-3 | Clicks 390 | The mobile viewport is active. All four presets are named buttons and only 390 reports selection. | UI tree | `design preview integrated viewport buttons expose the selected width` |
| EP-4 | Opens the poster, switches to 390, returns to Fill and enters fullscreen | The windowed and fullscreen snapshots show the preview beside the synthetic conversation. The mobile snapshot shows the constrained page. | Scene | `apps/nano/scenes/design-preview.json` |
| EP-5 | Narrows the pane with a long filename, selects 390 and widens it | The presets fit below the filename. Source, Inspect and copy stay available. Neither the visible toolbar nor the accessibility tree offers Send to Design at narrow, default or wide widths. The mobile selection survives until Fill is clicked. | UI tree | `design preview integrated long filename wraps tools in a narrow pane` |
| EP-6 | Opens poster.html before its document title arrives | The pane says Preview and the menu keeps the filename. Both show the document title when it arrives. | UI tree | `design preview integrated pane title avoids repeating the source filename` |
| EP-7 | Selects 390, clicks Inspect and presses Escape in the toolbar | Inspection stops. The preview stays open at 390. | UI tree | `design preview integrated Escape cancels Inspect from the toolbar` |
| EP-8 | Opens a localhost preview and selects 390 | The same WebKit tab stays active at the mobile width. Send to Design is absent from the visible toolbar and accessibility tree before and after the switch. | UI tree | `design preview loopback viewport presets keep WebKit active without Send to Design` |
| EP-9 | Annotates an element on the mobile preview and clicks Add to chat | The draft receives a PNG, URL and element notes. The user decides when to send. | UI tree | `preview annotations append a PNG and element context to the draft without sending` |

The scene draws the browser controls and a placeholder for the native web view. Use the existing design preview tests for live WebKit reloads, source round trips, retained viewport selection and failed writes.

## Mutation results

The first pass on the initial implementation tried two changes. EP-3 caught the missing selected state. The later wrap survived until EP-5 was added. Both mutations now fail the focused tests.

| Change in `view_browser.zig` | Result |
|---|---|
| Pass false for the selected state of every preset | Killed by EP-3 after clicking 390 |
| Wrap below 250 pt instead of 350 pt | Killed by EP-5 because the filename and 390 share the same row in a narrow pane |

On the initial implementation, the original EP-5 passed. EP-6 found a second `poster.html` in the pane title, and EP-7 found inspection still active after Escape. Run the local file and loopback tests from `apps/nano` with `../../scripts/heavy-build.sh zig build test -Dtest-filter='design preview'`.

## Control review

| DESIGN.md rule | Application to local previews |
|---|---|
| 1. It works | EP-1, EP-3, EP-5 and EP-7 exercise the file action, width controls and inspector. Navigation arrows appear only when there is history. |
| 2. Accurate labels | The pane shows Preview until the page supplies a title. The filename offers View source. Only the chosen width reports selection. |
| 3. One action per control | The filename replaces the separate Source button. Annotate and Inspect remain available for local pages. |
| 4. Helpful errors | A missing file gives a check-the-file notice. An unsaved buffer asks the user to save before previewing. |
| 5. Retained state | Entering and leaving the editor preserves the responsive width. Only a matching clean editor can reload after a revision. |
| 6. Native text | Previewing does not replace the editor or modify the transcript. No new selection or clipboard implementation is involved. |
| 7. Markdown and math | The existing renderer receives the reply following a browser status paragraph. LD-12 verifies the file link still works. |
| 8. Honest status | The WebKit loading indicator follows the native page. A separate agent browser failure remains visible in the transcript. |
| 9. Window and fullscreen | The same controls sit above the page. The fullscreen caption stays on the window background above the divider. |
| 10. Synthetic evidence | The design-preview and live-design scenes use invented chats and a local HTML file. The desktop exercise uses an isolated test project. |
