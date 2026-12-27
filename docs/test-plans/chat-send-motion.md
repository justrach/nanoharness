# Desktop prompt motion

Use the synthetic QueueCommand transport and NanoUI's frame clock. Sample the
bubble's paint transform separately from its untransformed layout rectangle.
Check text opacity including its ancestors. Leave transcript scrolling alone.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CS-1 | Send a local prompt, then receive the document echo during the transition | One readable bubble moves up and right. The matching row continues the same movement without a jump or replay. Its layout stays fixed and motion ends within 160 ms. | Desktop UI | `chat send motion continues through an early echo without reflow` |
| CS-2 | Delay the echo until after the movement ends, then reload the same row | The local prompt settles once. Neither the delayed echo nor the history snapshot starts it again. | Desktop UI | `chat send motion finishes before a delayed echo and never replays on history` |
| CS-3 | Receive another device's pending prompt alongside a local send, with Reduce motion on and off | The remote bubble stays still. Only the local bubble moves and only when motion is enabled. | Desktop UI | `chat send motion skips remote prompts and respects Reduce motion` |
| CS-4 | Send below a previous prompt and check the same message ID against a different chat | The earlier row stays still and motion requires both the chat and the local message to match. | Desktop UI | `chat send motion matches both the local message and its conversation` |

Set `NANO_SNAP_DIR` to an existing directory for synthetic first-frame,
midpoint and settled captures. Run the desktop suite with
`-Dtest-filter="chat send motion"`.

The isolated Zig checks caught five of five mutations to the send path.
Reversing direction, ignoring Reduce Motion and extending the animation
failed immediately. Removing either identity check survived until CS-4.
