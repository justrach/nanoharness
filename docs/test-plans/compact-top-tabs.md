# Compact horizontal top tabs test plan

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CT-1 | Fits two workspace tabs into a roomy lane and widens the lane further | Both tabs stay reachable and share a bounded width. The selected bounds match their slot. | Rule | `compact top tabs cap a roomy run while keeping all tabs visible and aligned` |
| CT-2 | Selects different workspace tabs, opens a horizontal split, and narrows the window until one tab overflows | New tab stays at the end of the run at each width. The current tab and its overflow chip stay visible in the narrow window. The single New tab control opens one blank workspace when clicked in either size. | UI tree and pointer | `compact top tabs keep New tab with the run across selection split and overflow` |
| CT-3 | Opens a wide window with two workspace tabs, then splits the active workspace horizontally | One passive rounded surface sits behind both tabs and ends before the New tab button in both layouts. | UI tree | `compact top tabs share one passive track under the workspace tabs` |
| CT-4 | Opens three synthetic chats as separate workspace tabs, selects the first, reveals the fullscreen top bar, and then selects the last after narrowing the window | The selected conversation remains reachable using its shortcut and the narrow window displays an overflow chip. The scene renders windowed, fullscreen and narrow screenshots. | End to end and visual | `apps/nano/scenes/compact-top-tabs.json` |
| CT-5 | Selects a workspace by clicking its tab in the fullscreen peek, narrows the layout with a docked sidebar, then uses overflow and activates New tab through the accessibility tree | The overflow control shares the track with the visible tab and lets the user return to the split. A single enabled New tab button fits before the exit target and opens one blank workspace. | UI tree, pointer, keyboard and accessibility | `compact top tabs stay actionable in the fullscreen peek` |

## Mutation pass

Four mutations tried, four caught by the final test suite.

| Change made for the test | Result |
|---|---|
| Restore the 240 pt width cap for a roomy tab run | CT-1 fails on the width and CT-2 fails on the New tab position. |
| Remove the track fill | CT-3 finds zero painted tracks. |
| Skip the track only in the horizontal split | The original cases pass. The expanded CT-3 finds zero tracks after opening the split. |
| Move overflow outside the track in the single-pane row | CT-5 finds zero tracks containing both the selected tab and the overflow control. |

## Re-run

Run from `apps/nano`.

```bash
../../scripts/heavy-build.sh zig build test -Dtest-filter="compact top tabs"
../../scripts/heavy-build.sh zig build snap -- scenes/compact-top-tabs.json /tmp/compact-top-tabs
```

The focused binary passed all 19 tests in 20 consecutive runs. The UI checks use synthetic chats and nanoui's offscreen input and accessibility actions. The native VoiceOver process and a live engine are outside this layout check.
