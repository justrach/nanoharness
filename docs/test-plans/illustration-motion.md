# Illustration motion

Use a synthetic elapsed clock and the same timing cases on both clients. The
underlying illustration remains in place when no frame is active.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IM-1 | Opens an illustrated surface and samples the start, frame boundaries, final frame and later times | The overlay plays at 30 fps for 1.2 seconds, then stays off | Shared rule | `art motion plays once unless reduced`, `testArtMotionPlaysOnceUnlessReduced` |
| IM-2 | Enables Reduce Motion before or during playback | No frame is active | Shared rule | `art motion plays once unless reduced`, `testArtMotionPlaysOnceUnlessReduced` |
| IM-3 | Supplies an invalid or negative elapsed time | The illustration stays still without indexing a frame | Failure | `art motion ignores nonfinite times`, `testArtMotionIgnoresNonfiniteTimes`, IM-1 vectors |
| IM-4 | Loads flight, welcome and recovery artwork offline | Each composition contains distinct animated vector data on the shared clock | Assets | `test_local_vector_compositions` |
