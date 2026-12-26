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
| DF-11 | Hide the poster while a change is running, then show it again | Neither view does any background work. On return, just the visible view refreshes. Preview reloads once at 390 px. | UI tree, RPC | `design preview defers a hidden page or editor update until its tab returns` |
| DF-12 | Read another file while the poster changes, then return to its tab | The poster reads its updated contents only on return. | UI tree, RPC | `design preview updates a parked source only after leaving another file` |
| DF-13 | Hide the poster before sending an ordinary edit, then show the source or page | No background read, grant or load. The visible side refreshes once on return, preserving phone width. | UI tree, RPC | `design preview refreshes a poster hidden before the edit was acknowledged` |
| DF-14 | Save, type a newer right-to-left draft, receive an agent edit, then deliver the earlier save acknowledgement | Comparison and another save wait for the outstanding write. Its acknowledgement advances only the original snapshot. The newer draft stays protected and Compare shows the file on disk. | UI tree, delayed RPC | `design preview keeps newer typing when a save acknowledgement follows a disk change` |

Run the desktop test filter `design preview` and the synthetic `design-file.json` scene with `dark` set to false and true. The scene captures both window sizes. The fake file server accepts only the synthetic poster path. The native test uses a temporary HTML file with the app's own local scheme.

## Control review

1. **It works.** DF-1 through DF-4 switch in both directions and check the displayed content. DF-6 and DF-8 exercise Compare and Save.
2. **Labels match state.** The filename opens the source. Preview returns to the page. A clean file has an inactive Save file button. A changed file offers Compare.
3. **One control per action.** The single tab switches between the editor toolbar and the page controls. The second tab counter disappears.
4. **Errors help.** The unreadable-file test checks the one-time notice and its project-folder advice. Compare lets a writer inspect a changed file before deciding what to keep.
5. **State stays put.** DF-3, DF-6 through DF-9 and DF-11 through DF-14 cover zoom, viewport, ownership, drafts, delayed saves and deferred updates within a session. These tests do not exercise a restart.
6. **Native text.** DF-7 covers marking and committing text during an external edit. DF-14 checks a draft containing Arabic and emoji. System text services and selection gestures were outside this pass.
7. **Markdown and math.** This change leaves both renderers untouched. The scene checks HTML source in the editor, and DF-3 checks the native page.
8. **Status is honest.** DF-5 rejects incomplete and failed edits. DF-14 keeps a newer draft modified after an older save succeeds.
9. **Window and fullscreen.** Compared the source snapshots from DF-10 before and after in Light and Dark. The header loses the duplicate tab count in both sizes. Preview, Save file and Reload file stay in place.
10. **Reproducible evidence.** DF-10 uses a synthetic poster, a mocked file response and an offscreen browser placeholder. The native view is checked separately in DF-3.

## Breaker pass

DF-13 failed on the unmodified implementation at `085c9999`. A poster hidden before the send acknowledgment still showed `07` on return after the acknowledged edit had changed the file to `08`. DF-11 had hidden the panel only after the acknowledgment. DF-14 passed against the same build with a delayed write and a newer Arabic draft.

| Mutation | Result | Evidence |
|---|---|---|
| Drop the stale flag on an edited hidden preview | Killed | DF-4 and DF-11 both expected one reload and saw zero. |
| Reload on every clean switch from source back to the page | Killed | DF-3 and DF-4 each saw two reloads where only the preceding edit required one. |
| Let Compare start a read while a save is outstanding | Killed | DF-14 observed a second file read before the write acknowledgment. |

Three mutations tried, three killed, none survived. Each mutation ran alone and was reverted before the next build. The first targeted `085c9999`. The last two targeted `d9cb1cc5`, which keeps track of the active file while the host is hidden.

After restoring the production code, all 60 tests passed in 20 consecutive runs, including DF-13 in both modes and DF-14 with the delayed save. From `apps/nano`, run `../../scripts/heavy-build.sh zig build test-build -Dtest-filter="design preview"` once and then `zig-out/bin/test` for each pass. This check uses synthetic data and a temporary WebKit page on macOS.
