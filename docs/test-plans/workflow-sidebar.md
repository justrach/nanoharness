# Desktop sidebar workflows

Every Zig test below starts with `workflow sidebar `. Run from `apps/nano` with
`../../scripts/heavy-build.sh zig build test -Dtest-filter="workflow sidebar"`.
The scene command is `../../scripts/heavy-build.sh zig build snap -- scenes/workflow-sidebar.json /tmp/workflow-sidebar`.
Repeat for `workflow-project.json` with its own output directory. Check the pictures in both themes.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| S1 | Checks a snooze before, at and after 10 am | The chat returns at 10 am, including when still working | Rule | `snooze wakes exactly on time` |
| S2 | Receives a session update before the deadline | Approval, question and failure wake it early. Progress, completion and unread do not | Rule | `approval question and failure interrupt snooze but progress does not` |
| S3 | Assigns two chats to a Unicode group, collapses it, snoozes one and styles two projects, then restarts | All four settings survive alongside unrelated preferences | Disk | `restart retains group members collapse snooze and project styles` |
| S4 | Enters a blank or multiline group name | InvalidGroupName preserves the previous assignment | Failure | `invalid group names leave the original group intact` |
| S5 | Moves a chat to a different group, wakes it, resets its project and ungroups it | No duplicates or changes to the other chat or project | State | `move ungroup reset and wake now are independent` |
| S6 | Opens a chat menu | Finds snooze and group controls | UI tree | `chat menu exposes snooze and task group` |
| S7 | Opens a project menu | Finds the appearance control | UI tree | `project menu exposes appearance` |
| S8 | Uses Wake now on a snoozed chat | The row returns and focus stays in Notes | UI tree | `wake now restores a hidden chat without stealing focus` |
| S9 | Receives a question on a snoozed chat and resolves it | The row stays awake and Notes stays selected | UI tree | `question wakes permanently without selecting its chat` |
| S10 | Expands a saved task spanning two devices and projects | Urgency shows even while collapsed. Both members return and the open state persists | UI tree | `collapsed cross device task retains urgency and expands both members` |
| S11 | Collapses Launch while Trail index sleeps | The urgent group stays visible, its members and the snoozed chat stay hidden | Scene | `workflow-sidebar.json` |
| S12 | Splits two chats in a narrow window and toggles fullscreen | Check the purple star for Atlas and blue terminal for Maps in sidebar and split headers | Scene, visual | `workflow-project.json` |
| S13 | Opens Atlas with Shift+F10, selects a star and green, then resets | Only Atlas changes. Maps keeps its style and the filter stays put | UI tree | `edit and reset appearance from the project picker` |
| S14 | Snoozes a chat from its menu, checks the duration and opens Snoozed | Only that section shows the sleeping chat and an expired timer restores the ordinary row | UI tree | `menu snoozes for one hour and shows the chat in Snoozed` |
| S15 | Creates a task from a chat, joins from another project and removes the first chat | The second chat stays assigned to the task | UI tree | `create join and leave a task via the chat menu` |
| S16 | Changes a group when the settings folder is missing | The write fails and the old group remains | Failure | `failed write keeps the old group` |
| S17 | Opens a second window, changes Atlas's style in the first, then moves a chat in the second | Both edits survive reopening settings | Disk | `another window changing a group preserves the latest project style` |

The scene settings represent this desktop's view of chats from multiple connected devices.
Both approval cards and questions use the existing `needs_you` session state.

## Breaker results

Three mutations tried, three killed, none survived. S1 caught changing the wake condition from `>=` to `>`. S4 caught accepting a newline in a group name. S13 caught skipping project appearance resets. Each test passed in the unmodified run and failed in the shared mutation run.

The unmodified run also reproduced S17. Saving a group change from the second window erased the project style saved from the first.
