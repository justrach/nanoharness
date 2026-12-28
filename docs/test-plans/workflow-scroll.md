# Transcript scroll replay

Track the same line in screen coordinates from the frame before the first pull through release and momentum. Replay the same synthetic updates at the same frame times without input as a reference. Compare each frame so a jump followed by a correction cannot disappear in the final position. Positions are in points, with Y increasing down the screen.

| ID | Caller action | Expected result | Layer | Test |
|---|---|---|---|---|
| WS-1 | Replay a completed answer that jumps up seven points and returns in two steps. | Peak, total reversal and deviation are seven despite zero net travel. | Rule | `workflow scroll catches a completed reply jumping and settling between pulls` |
| WS-2 | Replay three half-point reversals while a long reply grows. | Reversal totals 1.5 points even though each frame stays within half a point of the reference. | Rule | `workflow scroll counts repeated subpoint reversals throughout a long stream` |
| WS-3 | Let a short answer fill its viewport and start following the bottom. | The line moves up 26 points with no reversal or deviation, including the last seven-point step. | Rule | `workflow scroll accepts a short stream filling the viewport before following` |
| WS-4 | Advance the glide of a narrow tool row by one frame. | The nine-point deviation is detected despite identical peak speed and final position. | Rule | `workflow scroll detects a narrow tool row arriving one frame early` |
| WS-5 | Supply empty, single-frame or unequal traces. | Measurement returns `IncompleteReplay`. | Failure | `workflow scroll rejects missing frames instead of reporting no jitter` |
| WS-6 | Lose a position at the start, middle or end of either trace. | NaN and either infinity return `InvalidPosition`. | Failure | `workflow scroll rejects nonfinite positions in either replay` |

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter="workflow scroll"` from `apps/nano`.
