# Windowed workspace tabs

| ID | The user | Then | Layer | Test |
|---|---|---|---|---|
| WWP-1 | Opens a side-by-side split in light or dark with the sidebar closed | The two pane names and sidebar toggle stay visible. Workspace tabs are tucked away and have a named reveal button. | Native UI tree | `windowed workspace peek WWP-1` |
| WWP-2 | Reveals tabs using the handle, then clicks the composer | The existing tabs open without moving the pane or composer. The click dismisses the tabs and returns focus to the same draft. | Native UI tree | `windowed workspace peek WWP-2` |
| WWP-3 | Reaches the top edge and presses Esc without moving the pointer | The tab strip stays tucked away until the pointer leaves and returns. | Native input and UI tree | `windowed workspace peek WWP-3` |
| WWP-4 | Uses one pane, a stacked split or fullscreen | The windowed handle applies only to a side-by-side split. Fullscreen keeps its own handle and dismissal. | Native UI tree | `windowed workspace peek WWP-4` |
| WWP-5 | Reveals tabs from the window edge, then dismisses the tabs and enters fullscreen | The headless desktop renderer shows the real reveal, keeps the draft and shows the existing fullscreen reveal. | Offscreen scene | `scenes/windowed-workspace-peek.json` |

The reveal is local to the window and introduces no saved state or engine request.
