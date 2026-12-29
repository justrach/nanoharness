# Sidebar rail and review shortcuts

Use only synthetic sessions and a simulated GitHub checkout. Pins last for the current app session. Closing the review tab must release its contents without losing the shortcut.

| ID | Action | Expected result | Layer | Test |
| --- | --- | --- | --- | --- |
| RR-1 | Collapse the sidebar at 1200 pt | Aligned, named New chat, Search and Settings targets occupy at most 64 pt and do not overlap | UI tree | `reading flow rail keeps chat, search and settings reachable and yields on narrow windows` |
| RR-2 | Resize to 390 pt, widen again, click Search | The rail yields the space on narrow windows. Search brings back the list in the same chat | UI tree | RR-1 |
| RR-3 | Pin an offline review for a known repository, close its tab, switch chats, activate the pinned item | The original chat, repository and number return once, with the offline remedy. Nothing opens externally and no merge is armed | UI tree | `reading flow pinned review returns to its chat from sidebar or rail and unpins for this session` |
| RR-4 | Repeat from the collapsed rail. Unpin with the review open | Both paths remove the shortcut without closing the review | UI tree | RR-3 |
| RR-5 | Collapse, narrow, widen, follow a link, enter fullscreen | The chat stays readable and the linked pull request remains on screen. Check the rail and pin affordance in both themes | Snap | `apps/nano/scenes/reading-rail.json` |
| RR-6 | Pin the same review number in two chats and in two repositories. Change owner and repository case and look up another section of the same review. | The identity ignores case and review section. Unpinning one shortcut leaves the others intact. | Rule | `reading flow review pins distinguish the same number in different chats and repositories` |
