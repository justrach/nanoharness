# iOS swipe actions outside Home's active list (#451, #452, #453)

**Frame test: no title is drawn over another, during or after the swipe.**
Project detail's Archive, the Asleep shelf's Archive and Wake up, and the
Archived shelf's Hide and Unarchive. XCTest reads the settled accessibility
frames, which are right even when the drawn rows are not, so inspect the
recording. `ShelfSwipeTransitionUITests` drives each gesture and asserts the
settled list; it is what the recording shows.

1. Boot an isolated iPhone simulator with Reduce Motion off. Start
   `xcrun simctl io <simulator-id> recordVideo shelves.mov`.
2. Run `ShelfSwipeTransitionUITests` while recording, then stop with Ctrl-C.
   The tests launch the offline demo with four idle sessions
   (`-demo -header-status-count 4 -header-status-idle -phoneSplit off`), put
   sessions to sleep through launch arguments, and archive them through the
   context menu, so the swipe under test is the only swipe in each run.
3. Extract the frames around each action, for example
   `ffmpeg -i shelves.mov -ss <seconds> -t 1 -vf fps=30 frame-%03d.png`, and
   step through them from the tap until the list settles, and for a few
   seconds after.
   - **Fail** if the outgoing title is drawn over the title moving into its
     slot, if a woken or unarchived title shows twice, or if the rows below
     stay drawn under the row that moved up.
   - **Pass** if the outgoing row clears without returning over its
     successor and the settled rows are drawn where they are.

On `main` before the fix, every action fails: the swipe row slides back over
its successor (Archive, Hide) or lingers as a second copy beside the active
row (Wake up, Unarchive). Giving Wake up and Unarchive the destructive role,
as Home's Archive does in #443, fails the last check: the shelf stays drawn
under the row that moved up after the list settles. See `SwipeRemoval` for
which actions take that role.
