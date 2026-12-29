# Desktop prompt stash and Send and advance

All fixtures use made-up projects and chats. The restart test reopens temporary storage in a second app. The failure test points storage inside an ordinary file, so the write fails even with elevated permissions. The rule inputs are new draft, idle source and accepted submission, in that order. Stash rows are indexed newest first.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| WC-1 | Stashes two prompts in one chat and restarts | The other chat has none. Selecting the older prompt restores its exact text and image, leaves the newer prompt intact and sends nothing | State | `workflow composer stash restores the selected draft and its attachment after restart` |
| WC-2 | Stashes a file with no text and visits another project's tab | Only the original project can restore it. Its text stays empty | State | `workflow composer attachment-only stash follows the project across tabs` |
| WC-3 | Tries restoring over live edits | The composer and saved draft survive, with a notice | Failure | `workflow composer restore protects live text and attachment-only edits` |
| WC-4 | Stashes while an upload is in progress | An explanation appears and the file and text remain | Failure | `workflow composer incomplete upload cannot be silently dropped by stash` |
| WC-5 | Stashes with unavailable storage | An explanation appears. The editor retains the text and the stash count remains zero | Failure | `workflow composer failed stash write preserves the only copy` |
| WC-6 | Chooses an action based on source and acceptance | Only a successful idle send advances | Rule | `workflow composer advance requires acceptance and an idle source` |
| WC-7 | Sends from a project draft with a chosen branch | One run starts and the new blank draft retains the project and base | App | `workflow composer send and advance starts another draft on the same project and base` |
| WC-8 | Sends from the first idle chat with an archived row between visible chats | The engine accepts the original chat's prompt before the next visible draft comes into focus | App | `workflow composer send and advance uses the next visible chat only after acceptance` |
| WC-9 | Receives a rejection and retries offline | The user stays on the same chat with the prompt intact | Failure | `workflow composer send and advance stays on rejection or offline submission` |
| WC-10 | Opens Drafts, stashes and chooses a saved prompt | Send and advance is available separately and restoration issues no run | UI tree | `workflow composer menu stashes and restores explicitly without submitting` |
| WC-11 | Stashes two prompts and restores one in the desktop client | Both appear in the menu. The other stays saved in fullscreen | Scene | `apps/nano/scenes/workflow-composer.json` |
| WC-12 | Sends from the last visible chat | A fresh draft opens in the same project after acceptance | App | `workflow composer last visible chat opens a fresh draft in its project` |
| WC-13 | Starts another edit while the first send is awaiting acceptance | The new edit keeps focus in the same chat | App | `workflow composer late acceptance leaves new edits in place` |
| WC-14 | Receives a rejection for a new draft with an image | The original project, exact whitespace and image attachment are restored | Failure | `workflow composer rejected project send restores the exact text and file` |
| WC-15 | Stashes and restores a pending slash command | The catalog reply cannot submit it and a previous model comparison is disarmed | State | `workflow composer stash cancels held sends and comparison consent` |
| WC-16 | Switches to Elm and types while a rejected Oak prompt is in flight and local storage has become unwritable | Elm retains focus and its edits. Returning to Oak recovers its exact text without resending | Failure | `workflow composer late rejection survives switching chats when storage is blocked` |
| WC-17 | Snoozes Elm while an Oak send is pending | Acceptance leaves Oak selected and Elm asleep | App | `workflow composer late acceptance skips a newly snoozed destination` |
| WC-18 | Chooses Send and advance for a slash command before its catalog arrives | One command goes to Oak, then acceptance moves to Elm | App | `workflow composer send and advance survives delayed command discovery` |
| WC-19 | Opens Settings before the engine answers | Acceptance leaves Settings open and preserves the original chat selection | App | `workflow composer late acceptance leaves Settings open` |
| WC-20 | Opens Drafts at compact width in a new or existing chat | A single accessible icon in the footer opens the stash menu while the composer keeps its 49-point height | UI tree | `workflow composer compact footer keeps Drafts reachable without shortening the writing area` |
| WC-21 | Sends from Elm, advances to Oak and shrinks the window to 390 points | The Oak reply is visible. The footer menu stashes and restores a new prompt in that chat | Scene | `scenes/workflow-advance.json` |
| WC-22 | Stashes a prompt on a clean installation | Both the atomic file and its lock are writable, with mode 0600 on POSIX and native file permissions on Windows | Storage | `workflow composer stash and writer lock use platform file permissions` |

## Breaker results

Two mutations tried, two killed, none survived. WC-3 caught a restore guard that checked only text and allowed overwriting an attachment-only draft. WC-13 caught a late acceptance that advanced despite fresh edits. Each test passed in the unmodified run and failed in the shared mutation run.

The unmodified run reproduced four additional defects. WC-16 lost the rejected prompt, WC-17 opened a snoozed chat, WC-18 stayed in the original chat after the catalog answered and WC-19 closed Settings.
