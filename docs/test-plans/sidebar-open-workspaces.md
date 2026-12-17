# Open tabs and project history

Use the synthetic `Alpha` and `Beta` conversations from the desktop tab fixture.
The Developer sidebar should only add a second navigation section when it
offers more than the visible tab strip or the user has explicitly requested it.

| ID | Action | Expected result | Layer | Test suffix after `sidebar workspace tree` |
| --- | --- | --- | --- | --- |
| OW-1 | Open two chats and an empty tab in Developer mode. Visit a chat from the top bar and return. | One row for each chat in project history. No extra blank session row. The draft survives. | UI and state | `leaves ordinary tabs in the strip and preserves drafts` |
| OW-2 | Add a split and a separate blank tab in a window. | The grouped panes are under Open workspaces. The ordinary tab stays in the top strip. | UI | `labels split panes without copying ordinary tabs` |
| OW-3 | Go fullscreen with the top strip tucked away. | The named open section lists the tabs. Clicking the first chat switches to it. | UI | `labels fullscreen navigation and respects opt-out` |
| OW-4 | Enable the workspace tree in Zen, then disable it. | Only deliberate opt-in shows the labeled tree. Project history stays intact. | UI and preferences | `honors explicit opt-in without changing Zen defaults` |
| OW-5 | Use Cmd+T to open two more tabs, compose a draft, enter fullscreen, hide and reopen the sidebar, and return to a window. | Only fullscreen shows Open tabs. The draft survives. The window has no duplicate New session row before or after fullscreen. | Offscreen scene | `scenes/sidebar-open-workspaces.json` |

Run the filter `sidebar workspace tree` under `scripts/heavy-build.sh` in
`apps/nano`. Set `NANO_SNAP_DIR` to an existing directory for Light and Dark
captures in windowed and fullscreen views.

Before the change, OW-1 found two Alpha rows in the sidebar. OW-2, OW-3
and OW-4 all reached the expected workspace state without a section label.
The synthetic scene reproduced the duplicate New session row at step 11.

## Breaker checks

| Temporary change | Result | Checks that caught it |
| --- | --- | --- |
| Invert the fullscreen check in `show_flat`. | Killed. One attempted, one caught, zero surviving. | OW-1 counted two Alpha rows. OW-2 found an extra blank session among the split panes. OW-3 lost its fullscreen heading. OW-4 still honored explicit opt-in. |

The focused mutant run failed 3 of 20 checks. The original source was
restored and its SHA-256 digest matched the pre-run digest. The clean
20-test binary passed 20 consecutive runs with distinct seeds. The
separate retention 194 check for mixed harness marks also passed.

For the visual check, repeat OW-5 with Arabic and Chinese titles and five
blank tabs. At 760 × 540 and 1340 × 800 in Codegraff Light and Dark,
all four runs kept the draft through the fullscreen round trip and the
second sidebar toggle. The initial window, fullscreen and restored window
produced 12 synthetic captures. On the original renderer this sequence
reproduced the extra New session row before entering fullscreen.
