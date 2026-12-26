# Short reply motion

The synthetic chat starts with “Hello!” and receives “Hey there!” in a single completed update. The tests use the UI tester's frame clock in seconds.

| Id | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| SR-1 | Receive a complete answer, then count-only updates | The answer starts dimmed, requests another frame, brightens and reaches full opacity within 400 ms. The prompt stays opaque, the answer keeps its layout and a later count update does not replay it. | UI tree | `short reply motion reveals a complete answer once without reflow` |
| SR-2 | Load history, reject a bad append, then reload during a live arrival | History and the rolled-back answer stay opaque. Reset ends a live fade immediately. | UI tree, failure | `short reply motion skips history and stops on reset` |
| SR-3 | Receive an answer with reduced motion on, then off | Only the second answer animates. | UI tree | `short reply motion respects reduced motion on arrival` |
| SR-4 | Deliver one live update in a recorded chat | The greeting appears on arrival and remains in place through the intermediate and settled frames. | Snap | `scenes/short-reply-motion.json` |
| SR-5 | Show three words including accented text and an emoji | Opacity decreases from left to right during the reveal. Word boundaries stay intact and the wave ends by 270 ms with no retained state. | Rule | `short reply motion staggers intact words and finishes the last by 270ms` |
| SR-6 | Leave an empty assistant row for one second, fill it with Arabic text and an emoji, repeat the completed update, then add and remove another prompt | The fade starts when the text arrives. Repeating the update and uncovering the old answer both leave the answer opaque. | UI tree | `short reply motion reveals the first text in an empty row once` |

## Mutation pass

| Change | Result |
|---|---|
| Set the word stagger to zero | SR-5 caught equal word opacity. |
| Skip the reveal whenever the row ID matches, including an empty placeholder | Survived SR-1 through SR-5. SR-6 caught the fully opaque first frame. |
| Drop the check for an existing answer and restart on every update | SR-1 caught the count update and SR-6 caught the repeated answer. Both measured 0.35 opacity instead of 1. |

Three mutations tried, three killed, zero surviving after adding SR-6. Run `../../scripts/heavy-build.sh zig build test -Dtest-filter='short reply motion'` from `apps/nano`.
