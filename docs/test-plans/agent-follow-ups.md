# Agent follow-ups

Synthetic chats under `ui.Tester`. Test names below omit `ux next: `.

| Id | What the person does | Then | Layer | Test |
|---|---|---|---|---|
| FU-1 | Chooses Steer, attaches two files to a note during a run and presses Return | One queued note contains both paths once, nothing is promoted, the draft clears and Return still steers the next text | UI + engine | `Return queues files once and the next text still steers` |
| FU-2 | Chooses Queue and uses ⌘Return or ⌥⌘Return on a file alone | One queued file, no promotion or refusal; the same keys still steer plain text without changing Queue | UI + engine | `alternate send queues a file without a caption` |
| FU-3 | Adds and removes a file while Steer is selected | The hint, chip and send button describe Queue only while the file is attached | UI | `the composer says Queue only while the file is attached` |
| FU-4 | Receives status, progress and failure notices | Status and progress show their text without a clock or warning; failure still shows a warning | UI + failure | `only failed notices have a warning and progress has no clock` |
| FU-5 | Types a draft and presses ⌥⌘] through the chat list | Visits working and awaiting-input chats, skips idle, archived and child chats, and wraps back to the draft | UI + state | `next active chat wraps to the draft` |
| FU-6 | Presses ⌥⌘[ from the first running chat and continues backwards | Wraps to the last running chat, visits the waiting chat and returns to the original draft without leaking it | UI + state | `previous active chat wraps and skips inactive chats` |

## Checks against DESIGN.md

1. Return and both alternate sends queue an attachment exactly once. The shortcut pair visits running and waiting chats in either direction.
2. The chip, tooltip and send action describe the draft, not just the saved preference. Removing the file restores the normal choice.
3. The chip becomes a label when it cannot toggle. The checkout label adds no button or second Merge back action.
4. An unfinished upload still blocks sending and offers wait, remove or retry. The failed-notice warning remains.
5. FU-1–3 and FU-5–6 exercise preference and draft isolation. [Review recovery](review-recovery.md) covers normal shutdown and restart.
6. The existing text fields and selection handlers are unchanged. Native system text services were not exercised in the offscreen check.
7. No Markdown or math rendering changes.
8. Progress is neutral, not a failure or a success. [Checkout review](checkout-review.md) checks stale patches and the merge outcome.
9. Compare the same two states in window and fullscreen in Codegraff Light and Dark. Only the checkout context and effective send label change.
10. Offscreen `snap` inputs derive from `apps/nano/scenes/separate-copy.json`: set both branch fields to `fix/photo-retries`. For the composer variant set the session to `working`, `settings.followUpBehavior` to `steer`, attach a synthetic text file, supply successful `UploadChunk` and `UploadCommit` (with `path`) replies and type a follow-up. Capture both sides of `ctrl+cmd+f` in each theme.

## Mutation results

Showing the preference instead of the effective chip label failed FU-3. Skipping awaiting-input chats failed FU-5 and FU-6. Both mutations were removed.
