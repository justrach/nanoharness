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
| IM-11 | Finishes setup with Reduce Motion on, switches it off, then hides and restores the plane by resizing | The current picture stays still. On reappearance the dotted trail starts in the lower left | UI | `art motion skips a reduced appearance until the plane returns` |
| IM-12 | Edits a source layer to hide it, shift or stretch its timing, parent it or hold a keyframe | The compiler rejects edits that the native tracks cannot represent | Failure | `test_compiler_rejects_unsupported_lottie_motion` |

## Mutation pass

Nine changes were tried individually against `2d1e2843`. Seven failed the original
tests. The two survivors both failed IM-11 on a second pass. None survived.

| Change | Test that caught it |
|---|---|
| Include the 1.2-second endpoint | IM-1 observed frame 36 |
| Subtract the current time from the start | IM-8 lost frame 15 |
| Ignore an artwork change | IM-8 skipped the new picture |
| Keep the start time after interruption | IM-8 resumed at frame 21 |
| Invert Reduce Motion | IM-1 and IM-8 lost the first frame |
| Move one generated Zig point by one unit | IM-10 flagged stale Zig data |
| Move the same Swift point by one unit | IM-10 flagged stale Swift data |
| Read only `reduce_motion`, ignoring `reduced_motion` | IM-11 saw motion while reduced |
| Use the welcome tracks for the plane | IM-11 reported a missing flight trail |

## Attack pass

IM-11 exercises a 607 × 440 window between two 1200 × 780 layouts.
The filtered Zig binary passed all 25 tests on each of 20 runs.
The Swift clock also passed the shared samples, all 36 frame boundaries with
each motion setting and five extreme inputs in a standalone macOS check.
No simulator was used for this pass.

IM-12 failed all five subcases on `2d1e2843` in each of 20 runs. The compiler silently produced
unchanged native data for each unsupported edit to a temporary flight composition.
The compiler now rejects each edit before writing the native tables. IM-12 passes
even when Python runs with assertions disabled.

Run `python3 scripts/test-art-motion.py` at the root and
`../../scripts/heavy-build.sh zig build test -Dtest-filter="art motion"` in `apps/nano`.
