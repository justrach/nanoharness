# Fullscreen pointer controls

| ID | The user | Then | Layer | Test |
|---|---|---|---|---|
| FP-1 | Reveals the sidebar and overshoots its dock button into the top edge | The sidebar stays open, tabs stay hidden and the dock click lands | Native input | `fullscreen pointer FP-1` |
| FP-2 | Clicks near the left edge of a computer picker in an inactive draft, then clicks the same point again | Both picker targets stay fixed and the computer menu closes without opening the folder menu | Native UI tree and input | `fullscreen pointer FP-2` |
| FP-3 | Uses the visible Tabs button in a single chat and in a split | The labeled button is reachable below the edge, opens the tab strip and supports Escape without moving the workspace | Native UI tree and input | `fullscreen pointer FP-3` |
