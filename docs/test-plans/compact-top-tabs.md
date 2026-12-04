# Compact horizontal top tabs test plan

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CT-1 | Fits two workspace tabs into a roomy lane and widens the lane further | Both tabs stay reachable and share a bounded width. The selected bounds match their slot. | Rule | `compact top tabs cap a roomy run while keeping all tabs visible and aligned` |
| CT-2 | Selects different workspace tabs, opens a horizontal split, and narrows the window until one tab overflows | New tab stays at the end of the run at each width. The current tab and its overflow chip stay visible in the narrow window. The single New tab control opens one blank workspace when clicked in either size. | UI tree and pointer | `compact top tabs keep New tab with the run across selection split and overflow` |
| CT-3 | Opens a wide window with two workspace tabs | One passive rounded surface sits behind both tabs without adding a hit target. | UI tree | `compact top tabs share one passive track under the workspace tabs` |
| CT-4 | Opens three synthetic chats as separate workspace tabs, selects the first, reveals the fullscreen top bar, and then selects the last after narrowing the window | The selected conversation remains reachable using its shortcut and the narrow window displays an overflow chip. The scene renders windowed, fullscreen and narrow screenshots. | End to end and visual | `apps/nano/scenes/compact-top-tabs.json` |
