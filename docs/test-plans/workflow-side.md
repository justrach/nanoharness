# Side chats from selected assistant text

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| SC-1 | Selects multilingual text containing a slash command | Each line is quoted as context, with room for an editable question below it | Rule | `workflow side seeds only quoted context with room to type` |
| SC-2 | Brings back an answer to a blank draft or one with whitespace | Original bytes survive and the returned text stays quoted | Rule | `workflow side appends a quoted answer without changing existing bytes` |
| SC-3 | Supplies no text or only whitespace | Reject the action without creating a draft | Failure | `workflow side rejects an empty passage or answer` |
| SC-4 | Selects one paragraph in a working chat, opens a side chat, types, then switches panes twice | The new composer has the same project and device, only the selection and question, and no send or chat creation. The parent keeps working with its draft intact | UI tree, state | `workflow side opens beside a running parent and keeps both drafts` |
| SC-5 | Sends a side question, edits the parent, selects part of the side reply and clicks Add to parent draft | The parent draft changes only on request and includes the latest edits. The side follow-up remains intact and neither chat sends again | UI tree, state | `workflow side brings an answer back only by request and keeps later edits` |
| SC-6 | Opens a side chat, types a question, switches panes and enters fullscreen | The original draft and side question remain visible | Scene | `scenes/workflow-side.json` |
| SC-7 | Sends from the side pane, switches to the parent and back before the new chat appears in the synced list | The pending side chat keeps its identity, follow-up text and parent action, without another send | UI tree, state | `workflow side keeps a sent side chat while its creation syncs` |
| SC-8 | Restores the saved split in a new window after sending the side question | The side chat still knows its parent, and the layout contains no draft or selection text | State | `workflow side restores the parent of a sent chat without storing prompts` |
| SC-9 | Gets a side answer before the list includes the new chat, types a follow-up and switches panes twice | The side chat, parent link and both drafts survive after the optimistic message retires | UI tree, state | `workflow side keeps a follow-up after the reply beats chat list sync` |
| SC-10 | Chooses a side action and switches chats before the next frame | No side pane opens and both chats keep their own drafts | State, refusal | `workflow side ignores a queued action if the user has switched chats` |
| SC-11 | Receives a list with the new side chat and then a list without it before the first prompt echoes | Switching back to the pane cannot revive the deleted chat or its parent action | State, refusal | `workflow side does not revive a deleted chat while the first send is pending` |

From `apps/nano` run the following with the synthetic engine and offscreen renderer.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="workflow side"
../../scripts/heavy-build.sh zig build snap -- scenes/workflow-side.json /tmp/workflow-side
```

For dark captures, run the scene with `dark` set to `true`. The selection frame precedes the new action assertion so the original popover can be captured on the baseline as well.

## Breaker results

One mutation tried, one killed, none surviving. SC-5 caught a return action that appended the answer to the side follow-up in place of the latest parent draft.

SC-9 reproduced a separate failure before the fix. The reply retired the pending message before the chat list caught up, so returning to the side pane dropped its chat identity. SC-10 confirmed that changing chats cancels an action waiting for the next frame.
