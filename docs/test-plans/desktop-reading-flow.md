# Desktop reading position and jump control

Run the NanoUI tests with the filter `reading flow` and the offscreen scene `scenes/reading-flow.json`. All content and pointer events are synthetic.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| RF-1 | Expand a four-line draft at the bottom of a completed split and a streaming chat. | A visible line holds its y coordinate every frame. The peer stays still. A single accessible jump appears above the composer. | UI and layout | reading flow growing a draft holds the reading line until a pull or jump in live and completed panes |
| RF-2 | Return to the end via a scroll or click. Add a paragraph, finish, wait three seconds, and pull down ten times per state with momentum and wheel input. | The transcript moves by the new distance once. More text follows. Every pull leaves the line within 0.1 pt, overscroll at zero and the draft unchanged. | UI and input | reading flow growing a draft holds the reading line until a pull or jump in live and completed panes |
| RF-3 | Resize a mounted dock from 520 to 140 pt and back. | A centered square icon target of at least 28 pt stays clear of the queue and returns to the end when clicked. | UI | reading flow composer dock floats one jump above the queue at every pane width |
| RF-4 | Show or hide the jump while changing model choices in a narrow pane. | The model can use the old jump slot. The model and jump never displace each other. | UI | reading flow composer dock uses the former jump slot for the model without shifting the narrow footer |
| RF-5 | Add queue items and attachments and grow the input. | The arrow sits above the whole tray and input. Both scrolling the queue and clicking the arrow work. | UI | reading flow composer dock separates queue tray jump button and growing input |
| RF-6 | Expand a draft, scroll up, then repeatedly scroll to the bottom. | Compare the Sunday market heading across bottom and draft, then caught-up and held. The arrow appears while reading away from the bottom. | Scene | reading-flow.json |
| RF-7 | Twice expand and clear a multilingual draft, first at the end and then 64 pt above it. Append a line at 1× and 2×. | Each edit keeps the text in place. Clearing restores follow only at the end. New output leaves the reader who scrolled up alone. | UI and layout | reading flow clearing a draft follows new lines only for a reader who stayed at the end |
| RF-8 | Deliver 60 numbered lines in 20 bursts at 120 Hz. Replay with 120 downward inputs during 240 frames and 10 more after completion. | Both traces agree within 0.1 pt, never reverse or stretch, and keep following. Three seconds after completion, the final offset stays fixed. | UI and input | reading flow rapid numbered replies keep the same trajectory under repeated end pulls |
| RF-9 | Miss a paint for 53 or 155 ms while four new paragraphs appear, with and without downward momentum. Repeat the longer gap twice. | A single late frame moves at most one third of the distance plus rounding. The text never reverses. Consecutive slow frames still catch up. | UI and timing | bottom pin spreads a delayed streaming frame across the next paints |

## Desktop mutation pass

The six independent changes ran together under the `reading flow` filter. Seven tests failed, including two that detected a 106 pt shift. After restoration all 35 tests passed.

| Mutation | Test that caught it | Result |
|---|---|---|
| Reverse the editor growth comparison | RF-1 and RF-7 above | Killed |
| Shrink the jump target to 26 pt | RF-3 above | Killed |
| Reveal removal on hover alone | [Attachment RF-3](reading-flow-focus.md) | Killed |
| Discard the pending Settings return | [Settings RF-1](reading-flow-focus.md) | Killed |
| Route rail search to a new chat | [RR-2](reading-rail.md) | Killed |
| Omit selection of a pinned review's chat | [RR-3](reading-rail.md) | Killed |
