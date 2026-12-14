# Illustration motion

Use a synthetic elapsed clock and the same timing cases on both clients. The
underlying illustration remains in place when no frame is active.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IM-1 | Opens an illustrated surface and samples the start, frame boundaries, final frame and later times | The overlay plays at 30 fps for 1.2 seconds, then stays off | Shared rule | `art motion plays once unless reduced`, `testArtMotionPlaysOnceUnlessReduced` |
| IM-2 | Enables Reduce Motion before or during playback | No frame is active | Shared rule | `art motion plays once unless reduced`, `testArtMotionPlaysOnceUnlessReduced` |
| IM-3 | Supplies an invalid or negative elapsed time | The illustration stays still without indexing a frame | Failure | `art motion ignores nonfinite times`, `testArtMotionIgnoresNonfiniteTimes`, IM-1 vectors |
| IM-4 | Loads flight, welcome and recovery artwork offline | Each composition contains distinct animated vector data on the shared clock | Assets | `test_local_vector_compositions` |
| IM-5 | Changes setup steps and enables Reduce Motion | The next glint stays inside the illustration, leaves actions in place and stops on request | UI | `art motion overlays setup without shifting actions and respects reduced motion` |
| IM-6 | Finishes setup | The flight trail settles without moving the message field | UI | `art motion flight keeps the new chat composer stationary` |
| IM-7 | Reads a connection notice | Its cue leaves Copy clear and vanishes while the notice remains | UI | `art motion recovery glint never covers Copy and stops while the notice remains` |
| IM-8 | Revisits the same screen or interrupts playback | Only a new appearance restarts an effect | Rule | `art motion stays settled across refreshes and restarts only for a new appearance` |
| IM-9 | Goes forward and back | The resting screen matches its original pixels | Scene | `scenes/illustration-motion.json` |
| IM-10 | Edits a composition | Both native clients ship the same track values | Assets | `test_native_tracks_match_lottie_sources` |
