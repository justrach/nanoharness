# Test plan: what a person ticks and writes while reviewing changes

What someone wrote or ticked while reviewing changes must be there when they
come back, on the right line, and never on another chat.

The view is `apps/nano/src/view_diffs.zig`, its state is in
`apps/nano/src/app_panels.zig`, and the tests are in
`apps/nano/src/tests_ux_review.zig`. Every test name starts with
`ux review: `, left out of the table. All chats and diffs are made up.

"Guard" marks a test that should pass before the change too. It is there so
the change doesn't break what works. Every other test must fail first.

| Id | What the person does | Then | Layer | Test |
|---|---|---|---|---|
| RV-1 | Ticks a file, saves a comment, opens another chat and comes back, twice | "1/2 reviewed", the same file ticked, the comment under its line, its button there | UI | `ticks and saved comments are there after a visit to another chat` |
| RV-1 | The same, through a new tab | The same; the new tab shows none of it | UI | `ticks and comments are there after a new tab and back` |
| RV-1 | The same, by pressing the other side of a split and then this one | The same; the other side shows none of it | UI split | `in a split, a press in the other chat and one back keeps the review` |
| RV-1, RV-2 | Comes back after an edit further up the file added a hunk | The saved comment and the one being written are still beside the lines they are about | UI | `comments stay on their lines when an edit above moved them` |
| RV-1 | Comments on the second of two lines that read the same, and comes back after two lines were added above, so the first has the number the second had | The comment is still under the second, and the message gives that line's new number | UI | `a comment on one of two identical lines stays on that one when an edit above moved both` |
| RV-1 | Has comments on identical lines, on a removed line that reads the same as an added one, on a line that was changed and on one that has gone | Each finds its own line. A changed line keeps its number, and a line that has gone goes to the nearest hunk | rule | `a comment stays on its own line among identical, removed, changed and missing ones` (`app_panels.zig`) |
| RV-2 | Leaves with a comment half written in the second hunk, comes back | The box is under the same line with the words in it; Save makes a comment on that line | UI | `a comment being written is still being written after a visit to another chat` |
| RV-3 | Opens another chat with the very same changes (guard) | "0/2 reviewed", no comment, no box, no button | UI | `another chat with the same changes shows none of the first chat's review` |
| RV-3 | Opens another chat while the first one's diff is still loading; the two answers come in either order | Only the open chat's file and "0/1 reviewed"; "Preparing diff…" until its own answer is there | UI | `a diff asked for by the last chat never shows in this one` |
| RV-15 | Opens Changes with no connection, or as the connection breaks (guard) | The panel says why, and "Preparing diff…" doesn't stay | failure | `a diff that can't be asked for says so instead of Preparing diff` |
| RV-4 | Ticks two files; one changes while they are in another chat | "1/2 reviewed": the changed file's tick is gone, the other's stays | UI | `a tick lapses when that file changed while away, and the others stay` |
| RV-5 | Selects a later hunk, leaves and comes back (guard) | "Hunk 1/3" | UI | `coming back starts at the first file and hunk` |
| RV-3, RV-6 | Comments in two chats; puts the second's into its message, then the first's | Each message has its own chat's comment only. The first chat's survive the second's going; once put into the message they don't come back; ticks stay | UI | `each chat's comments go into its own message and clear only there` |
| RV-7 | Archives a chat they reviewed, from another chat; then again while it is open | Nothing is kept for it; brought back, it starts with no tick, comment or box | UI | `archiving a chat drops the review kept for it` |
| RV-7 | Deletes the chat here, or it disappears from the list | Nothing is kept for it | UI | `deleting a chat, here or on another device, drops the review kept for it` |
| RV-7 | Quits with ticks, comments and a box kept for one chat and open in another | Nothing leaks (the leak-checking allocator) | UI | `closing the app with a review kept for another chat leaks nothing` |
| RV-7 | Leaves a chat with nothing ticked or written, or ticked and unticked (guard) | Nothing is kept | UI | `a chat left with nothing ticked or written keeps nothing` |
| RV-8 | Comments on a line of the first of two files that scroll sideways, then of the second | Each box and comment is on the file and line pressed, and the message says so | UI pointer | `with two wide files, a comment on the first is on that file and line` |
| RV-9 | Half way through a comment, presses "+" on another file's line | The first is saved on its own line and the new box is empty | UI pointer | `a comment on another line saves the one being written` |
| RV-9 | The same with "+ Comment" on another hunk | The same | UI pointer | `a comment on another hunk saves the one being written` |
| RV-9 | Presses "+" again on the line being written about | The words are there, once | UI pointer | `pressing the same line again keeps what is written there` |
| RV-9 | Presses another line with the box empty, or with only spaces in it (guard) | The box moves; nothing is saved | UI pointer | `an empty comment box just moves to the next line pressed` |
| RV-9 | Writes a comment, opens a box on another line and presses Undo in it | The new box stays empty | UI keyboard | `undo in a new comment box never brings back another comment's words` |
| RV-10 | Presses "Next unreviewed" three times over three tall files | Each time the next file's first line is on screen, the hunk count is its first hunk's, and after the last file it goes round to the first | UI geometry | `Next unreviewed brings the next file into view, at its first hunk` |
| RV-11 | Presses n, ] and r after "Review" under a turn | Next hunk, next file, tick; the message box stays empty | UI keyboard | `n, ] and r work after pressing Review` |
| RV-11 | The same after a file's chevron | The same | UI keyboard | `n, ] and r work after pressing a file's chevron` |
| RV-11 | The same after a tick | The same | UI keyboard | `n, ] and r work after pressing a tick` |
| RV-11 | Types those keys in the message box and in a comment box (guard) | They are letters; no hunk or tick moves | UI keyboard | `the review keys are only letters while a text field has the keyboard` |
| RV-12 | Presses "Review", then types "look here", or "Nice work" | The whole words are in the message box, first letter included; no hunk or tick moves | UI keyboard | `after Review, other letters go to the message box without a click` |
| RV-12 | Ticks a file, then types "look here" (guard) | The same | UI keyboard | `after a tick, other letters still go to the message box` |
| RV-12 | Ticks a file, then presses Return | The file stays ticked, and the message box has the keyboard | UI keyboard | `Return after pressing a tick is the message box's, not another press` |
| RV-12 | Presses Escape in the message box with a comment half written | The comment being written stays | UI keyboard | `Escape in the message box leaves the comment being written` |
| RV-12 | Presses r and n in Settings with the panel open behind it | Nothing is ticked or moved | UI keyboard | `a letter pressed in Settings does nothing to the review behind it` |
| RV-11, RV-12 | Every row of "Who gets a key" | As written there | rule | `the rule for who gets a key` |
| RV-13 | Looks at files, ticks one, unticks it | "Mark reviewed", "✓ Reviewed", "Mark reviewed" | UI | `a file says Mark reviewed until it is` |
| RV-13 | Saves one comment, then two, and presses the button | "Add 1 comment to chat", "Add 2 comments to chat"; the words are in the message box, which has the keyboard, and nothing was sent | UI | `the button says the comments go to the chat, and nothing is sent` |
| RV-13 | Does it with the panel filling the window | The panes come back, Changes still open, with the message box drawn and holding the keyboard | UI | `adding comments from a zoomed panel brings the message box back` |
| RV-14 | Reads the footer and the bin icon, discards everything | No "Keep changes", no "Undo"; "Discard all changes" asks first, and "Discard changes" does it, once | UI | `the footer only discards, and calls it that all the way` |

## Who gets a key

Changes has keys that are plain letters, and pressing something in it should
not stop a person from writing their message. While Changes is on screen with
no page, menu or dialog over it, and no text field has the keyboard:

1. **n, p, r, [ and ]**, on their own, belong to the review: next and
   previous hunk, tick, previous and next file.
2. **Every other character** goes to the message box, and so does the
   keyboard. That first character is typed too. Capitals count as other
   characters, so "Nice" can start a message. From then on the message box
   has the keyboard, and n is a letter.
3. **Everything else is as it was**: anything with Command, Control or Option
   held, Return, Escape, Tab, Backspace, arrows and function keys. A press in
   Changes used to hand the message box the keyboard at once, so after one,
   Return, Backspace and Command shortcuts still go to the box. Space
   presses the button that has the keyboard; with none, it is a character.

A text field that has the keyboard keeps every key. When the panel fills the
window there is no message box, so rule 2 does nothing.

So the review wins for its five keys, and the message box wins for the rest.
The cost: a message that begins with a lower-case n, p or r after pressing
"Review" needs a click in the message box first. The other way round, the keys
would never work after the presses that lead to them.

## Tests changed on purpose

| Test | Before | Now |
|---|---|---|
| `a finished turn keeps edit results in its tree while Changes retains review actions` (`tests_ui.zig`) | Pressed "Undo all changes", and "Keep changes" to close the panel | Presses "Discard all changes"; there is no "Keep changes", and the panel's shortcut closes it |
| `control audit: the diffs toolbar's discard and fold icons are named` (`tests_ui_control_audit.zig`) | "Undo all changes" | "Discard all changes" |
| `design craft: diff review tracks hunk signatures, comments, shortcuts, and culls offscreen files` (`tests_design_craft.zig`) | Pressed "Reviewed" | Presses "Mark reviewed" |
| `design craft: diff review hunk stepping, inline comments, and per-file/hunk revert` (`tests_design_craft.zig`) | "Send 1 comment" | "Add 1 comment to chat" |

## Left alone

- "Revert" on one file or one hunk, and its dialogs. Only throwing away every
  change is renamed.
- Nothing is kept once the app quits; coming back means within one run.

## Mutation pass

To be filled in by the breaker.
