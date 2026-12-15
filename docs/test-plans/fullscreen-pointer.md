# Fullscreen pointer controls

| ID | The user | Then | Layer | Test |
|---|---|---|---|---|
| FP-1 | Reveals the sidebar and overshoots its dock button into the top edge | The sidebar stays open, tabs stay hidden and the dock click lands | Native input | `fullscreen pointer FP-1` |
| FP-2 | Clicks near the left edge of a computer picker in an inactive draft, then clicks the same point again | Both picker targets stay fixed and the computer menu closes without opening the folder menu | Native UI tree and input | `fullscreen pointer FP-2` |
| FP-3 | Uses the visible Tabs button in a single chat and in a split | The labeled button is reachable below the edge, opens the tab strip and supports Escape without moving the workspace | Native UI tree and input | `fullscreen pointer FP-3` |
| FP-4 | Docks the sidebar with two draft panes at 768 × 684 pt | Both Close buttons stay entirely within their own headers | Native UI tree and input | `fullscreen pointer FP-4` |

## Mutation results

Each mutation was tested separately against `1dca4b2e` and restored. The three original tests caught all three mutations.

| Mutation | Failed test |
|---|---|
| Let pointer movement above the sidebar open tabs | FP-1 |
| Remove the inactive pane’s focus-dot slot | FP-2 |
| Ignore a press on the Tabs button | FP-3 |
