# iOS Home swipe archive transition (#425)

**Frame test: outgoing title clears the successor's path.** This fails on `main` before the fix: on both swipe paths, Session 2 slides back toward its resting position over Session 3 while Session 3 moves up. Inspect the recording, not just the settled view. `ArchiveTransitionUITests` drives the two gestures and asserts the settled positions; XCTest's settled snapshots alone cannot catch the overlapping frame.

1. Boot an isolated iPhone simulator, with Reduce Motion off. Start `xcrun simctl io <simulator-id> recordVideo archive.mov`.
2. Run `ArchiveTransitionUITests` while recording. Or, launch with `-demo -header-status-count 4 -header-status-idle -homeGroupBy none -phoneSplit off`, swipe left on Session 2, and tap **Archive**. Relaunch with the same flags and repeat with a full left swipe. Stop recording with Ctrl-C.
3. Step through the recorded frames from the action firing until Session 3 settles. **Fail** if the two titles are ever drawn on top of one another, even if the settled rows look correct. **Pass** if the outgoing title clears without returning over Session 3, the list closes the gap, and Session 2 remains available in Archived.

Use the same simulator and fixture for before/after captures. Crop to the affected rows before sharing any frames.
