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
