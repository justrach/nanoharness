# One local design file, one tab

The local HTML source and its integrated preview share one workspace tab. The two tab-count assertions in the source-first test used to require a second tab. They now require one, keeping all prior checks for browser identity, viewport, ownership, file path and eligibility. A simple mode change leaves the page loaded. A successful write invalidates its contents. Closing or hiding the pane takes precedence over an ordinary follow-up.

| Id | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| DF-1 | Click View source on the poster, then navigate the browser away | The same tab shows its editor. Navigation clears the file association. | UI tree | `design preview opens the matching source and drops its association on navigation` |
| DF-2 | Choose Preview from a clean root HTML editor, return, preview and edit again | One tab keeps the same browser, viewport and editor. Dirty, remote, nested and non-HTML sources never open a local page. | UI tree, eligibility | `design preview switches directly from clean HTML source and reuses the browser on edits` |
| DF-3 | Zoom the poster, change its color, then switch to source and back | The original native view displays the new page at the same zoom. A clean round trip issues zero reloads. | macOS WebKit | `design preview reloads the changed poster in the same zoomed WebKit view` |
| DF-4 | With mobile source visible, acknowledge a same-chat edit or write, then replay the count | The editor reads the revised file and hash exactly once. The hidden page waits, then reloads once on return at 390 px. | UI tree, RPC | `design preview updates visible source once and refreshes the phone only on return` |
| DF-5 | Send failed, unfinished, unrelated, escaping and read-only tools, then hide the pane before a successful edit | No new read, grant, open or load. One tab remains. | Refusal | `design preview source ignores unmatched writes and never opens a closed pane` |
| DF-6 | Keep a draft across a successful agent edit and choose Compare | The changed-file notice leads to the disk text. The draft and original hash survive. No write or extra tab. | UI tree, conflict | `design preview source protects a draft and compares the changed file without saving` |
| DF-7 | Begin an IME mark, receive an external edit, then commit the mark | No automatic read or write. The mark survives, and the new draft can be compared. | Input, state | `design preview source preserves marked input on a live edit` |
| DF-8 | Edit locally, close, cancel, save, switch to Preview and close | The draft survives Cancel. Save writes once. Returning refreshes the same phone view and closing leaves no stray editor. | UI tree, RPC | `design preview saves source in place and closes both modes with the dirty guard` |
| DF-9 | Switch to another file while a follow-up is running | The late edit keeps the unrelated editor active, with no read, grant or reload. | Ownership | `design preview source leaves another active editor alone through a late change` |
| DF-10 | Select 390, open poster source, enter and leave fullscreen | Save and Preview are available. The two-tab counter is absent. | Scene | `apps/nano/scenes/design-file.json` |

Run the desktop test filter `design preview` and the synthetic `design-file.json` scene with `dark` set to false and true. The scene captures both window sizes. The fake file server accepts only the synthetic poster path. The native test uses a temporary HTML file with the app's own local scheme.
