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

Docking a narrow split exposed FP-4. Only 8.5 of 22 points in each Close target fit the header. Both now fit in full. The four native pointer scenarios passed in 20 consecutive runs.

## Native walkthrough

Run `scenes/fullscreen-pointer.json` through the desktop snapshot renderer. It opens Tabs with a click, dismisses with Escape and clicks the computer menu twice in place. It docks the sidebar after moving through the top edge, then closes and reopens it directly. The synthetic window is 768 × 684 points. Set `dark` to `true` for the second appearance.
