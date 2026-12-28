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
| WS-7 | Keep pushing down while a short answer grows by twelve paragraphs. | The marker stays still for the first paragraph, then glides up as the answer fills the viewport. | UI tree | `workflow scroll replays repeated pulls as a short answer fills the viewport` |
| WS-8 | Push down during twelve updates to an answer already taller than the viewport. | The marker follows the first update immediately and keeps pace with the no-input run. | UI tree | `workflow scroll replays repeated pulls on a long streaming answer` |
| WS-9 | Push down as three file reads join the first one in a 548-point window. | The first filename glides upward without jumping. The fourth filename appears. | UI tree | `workflow scroll replays repeated pulls while narrow tool rows arrive` |
| WS-10 | Complete a live reply, then keep pushing at the bottom through release and momentum. | The last line holds still, with peak motion and net movement each within 0.1 point. | UI tree | `workflow scroll replays repeated pulls at a completed answer` |
| WS-11 | Begin eight points above a stationary reference and move down 6.5 points in a single step. | Two frames suffice. Peak and reversal are 6.5, deviation is eight and travel is −6.5 points. | Rule | `workflow scroll measures a downward step from an offset initial frame` |

The UI tests use the production transcript and a simulated clock at 60 and 120 Hz. Each pair of runs receives identical synthetic updates every 100 ms. Only the second run receives repeated trackpad gestures. The marker must remain visible, bottom follow must stay on and overscroll must stay zero. Each frame must match its reference within 0.1 point, with at most 0.1 point of total reversal. Growing replies must move more than 20 points overall, with each frame moving less than 10 points at 60 Hz or 5 points at 120 Hz. Both runs include 200 ms after the updates to check for delayed movement.

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter="workflow scroll"` from `apps/nano`.

## Mutation results

The six original rule tests killed four of eight mutations to `measure`. WS-11 caught all four survivors on rerun, bringing the total to **8 tried, 8 killed, 0 surviving**. The seven rule tests passed 20 consecutive runs with the original implementation restored.

| Change to the measurement | Test that caught it |
|---|---|
| Count upward motion as reversal | WS-2 |
| Accept nonfinite reference positions | WS-6 |
| Return zero motion before reading any positions | WS-1 |
| Swap the observed and reference traces | WS-1 |
| Reject two-frame traces | WS-11 |
| Count only upward steps toward peak motion | WS-11 |
| Return unsigned travel | WS-11 |
| Ignore deviation at the initial Y coordinate | WS-11 |

The UI replays exercise synthetic trackpad phases at fixed frame rates. The mutation pass covered only the measurement function. It did not exercise physical input or variable frame timing.
