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
| RV-10 | Makes the window narrow | "Next unreviewed" is whole; the line counts give way first, and "0/2 reviewed" after them | UI geometry | `Next unreviewed is whole in a narrow window` |
| RV-10 | Has a file deep in folders, in a narrow panel | The folders are cut, and the file's own name is whole | UI geometry | `a narrow file header cuts the folders and keeps the file's own name` |
| RV-10 | Has a file whose own name takes the row's whole width | Its line counts are left out, and come back when there is room for both | UI geometry | `a file's counts give way to its own name` |
| RV-16 | Has "Latest turn" open while the agent changes a file, and when its turn ends | The diff is asked for again both times | UI | `Latest turn is asked for again when a file changes and when a turn ends` |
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
| RV-11 | Writes half a message, presses a line in Changes and types on with one of the review's letters | The letter goes on with the message; nothing is ticked and the hunk stays | UI | `a letter typed after a press in Changes goes on with a message already started` |
| RV-13 | Looks at files, ticks one, unticks it | "Mark reviewed", "✓ Reviewed", "Mark reviewed" | UI | `a file says Mark reviewed until it is` |
| RV-13 | Saves one comment, then two, and presses the button | "Add 1 comment to chat", "Add 2 comments to chat"; the words are in the message box, which has the keyboard, and nothing was sent | UI | `the button says the comments go to the chat, and nothing is sent` |
| RV-13 | Does it with the panel filling the window | The panes come back, Changes still open, with the message box drawn and holding the keyboard | UI | `adding comments from a zoomed panel brings the message box back` |
| RV-14 | Reads the footer and the bin icon, discards everything | No "Keep changes", no "Undo"; "Discard all changes" asks first, and "Discard changes" does it, once | UI | `the footer only discards, and calls it that all the way` |

## What the breaker added

These are in `apps/nano/src/tests_ux_review_edges.zig`. "Defect" marks a test
that failed when it was written; each is fixed in the same change.

| Id | What the person does | Then | Layer | Test |
|---|---|---|---|---|
| RV-1 | Comments on a whole hunk, then leaves, or the agent changes lines above and in it | The comment is still on the hunk, and says which line that hunk changed | UI | `a comment on a hunk is still on the hunk after a visit, and says which`, `a comment on a hunk stays with the line that hunk changed` |
| RV-1 | Comments on a line that moves, and moves again | The comment follows both times | UI | `a comment follows its line through one move after another` |
| RV-1 | Comments on a line the agent then changes, while another line still reads as it did (defect) | The comment stays where the changed line is | UI | `a changed line keeps its comment though another line reads as it did` |
| RV-1 | Comments on a line that then goes, or that has two equal ones as near | It goes to the first of the two, every time | UI | `a comment whose line has gone goes to the first of two hunks as near`, `a comment between two equal lines as near goes to the first` |
| RV-1 | Looks at "Latest turn", which has only part of the changes, and goes back (defect) | The comment is on the line it was written on | UI | `a look at a smaller diff and back leaves a comment on its line` |
| RV-1 | Goes back and forth before any diff has come, has a diff fail, or closes Changes and its tab | Ticks and comments are there | failure | `going back and forth before any answer comes keeps the review`, `a review outlives a diff that fails, and closing Changes and its tab` |
| RV-2 | Types a comment while the agent adds a file above it, or writes a line wider than the panel | The next letters go on in the comment | UI keyboard | `a comment being typed goes on while the agent adds a file above it`, `a comment being typed goes on when the agent writes a line wider than the panel` |
| RV-2 | Has a comment half written when its file leaves the diff and comes back | The words are there | UI | `a comment's words are there again when its file leaves the diff and comes back` |
| RV-2 | Leaves the box empty, or comes back to one half written | An empty box isn't kept. The message box keeps the keyboard on the way back | UI | `a comment box left empty is not kept with its chat`, `coming back to a half-written comment leaves the keyboard with the message box` |
| RV-2 | Presses Escape in the comment box | That comment is thrown away | UI keyboard | `Escape in the comment box throws away that comment` |
| RV-3 | Changes the scope while the last one's diff is still on its way (defect) | Only the scope on screen shows | UI | `a diff asked for by the last scope never shows in this one` |
| RV-3 | Closes Changes, or opens a new tab, while a diff is on its way | Nothing is left "Preparing diff…", and no other chat shows it | UI | `an answer to the last chat is not kept for a chat with Changes closed`, `a new tab opened while a diff loads is not left preparing one` |
| RV-4 | Ticks a file again after it changed; ticks the second file, then presses r | One press ticks it. r unticks that second file | UI | `a file that changed after its tick is ticked again with one press`, `r after ticking the second file unticks the second` |
| RV-6 | Adds comments with a message begun and another comment being written | Both stay, and each comment is on a line of its own | UI | `adding comments keeps the message begun and the comment being written` |
| RV-6 | Presses the button twice | The comments are added once | UI | `pressing Add twice adds the comments once` |
| RV-6 | Adds comments after the changes were committed (defect: the button had gone) | They go into the message | UI | `saved comments can still go to the chat once the changes are committed` |
| RV-6 | Comments with long, right-to-left and combined text, or on a file whose path is over 500 characters (defect) | All of it is in the message, and the file is named | UI | `huge, right-to-left and combined text goes into the message whole`, `Comment on a file with a very long path still names it in the message` |
| RV-7 | Archives or deletes a chat, and the engine refuses (defect) | The review is there with the chat | failure | `a review comes back when the engine refuses to archive or delete its chat` |
| RV-7 | Gets the chat list again; has the open chat deleted on another device | Reviews of chats still in it stay. The deleted chat leaves nothing behind | UI | `the chat list coming again keeps the reviews of chats still in it`, `the open chat deleted on another device with a comment half written leaves nothing behind` |
| RV-9 | Comments on the same line number of another file | It is another comment | rule | `the same place in another file is another line` |
| RV-10 | Goes to a folded file, or past a long list of comments | The file opens, and its first line is on screen | UI geometry | `Next unreviewed and n open a folded file they go to`, `Next unreviewed finds the file under a long list of comments` |
| RV-11, RV-12 | Presses the review's keys with a menu open, another tab over Changes, Settings opening, Option or Control held, or nothing to review | The review doesn't move; with nothing to review the letters go to the message | UI keyboard | `a letter pressed with a menu open does nothing to the review behind it`, `with another tab over Changes its keys do nothing`, `a key pressed as Settings opens is not the review's`, `with Option or Control held the review's letters are not its own`, `with nothing to review its letters go to the message` |
| RV-11 | Presses ] and [ | One file on, one file back | UI keyboard | `] and [ go one file on and one back` |
| RV-12 | Presses Return after a hunk arrow, a comment's cross (defect) or Save | It is the message box's | UI keyboard | `Return after pressing a hunk arrow or a comment's cross goes to the message box`, `Return after Save goes to the message box`, `Return saves the comment and the next Return is the message box's` |
| RV-12 | Presses Tab, Escape or Return on a button Tab went to, or clicks outside Changes | Tab and Escape stay in Changes, Return presses that button, and a click outside gives the message box the keyboard at once | UI keyboard | `Tab and Escape after a press in Changes do not go to the message box`, `Return presses the button Tab went to after a tick`, `a press outside Changes gives the message box the keyboard at once` |
| RV-12 | Picks out words in the conversation after a tick | They can be copied | UI keyboard | `words picked out in the conversation after a tick can be copied` |
| RV-12 | Types a character from above the function keys | It is typed | rule | `characters past the function keys still type` |
| RV-13 | Presses the cross on one of two comments | That one goes and the other stays | UI | `the cross on a comment deletes that comment and no other` |
| RV-14 | Discards everything, and the engine refuses | The changes, the ticks and the comments stay, and it says why | failure | `discarding that the engine refuses keeps the changes and the review` |

## What a second breaker added

In the same file, marked the same way.

| Id | What the person does | Then | Layer | Test |
|---|---|---|---|---|
| RV-1 | Comments on a line the agent then changes, while another line still reads as it did and has the same neighbours, or as lines are added above it (defect) | The comment stays with the changed line. It never goes to the other one | UI | `a line the agent changes keeps its comment though its twin beside the same words is as it was`, `a line changed as others are added above it keeps its comment`, `a comment goes where its own line went, never to another that reads the same` |
| RV-1 | Comments on a line that is moved, taken out or put back | The comment goes with the line, and to the hunk once the line has gone | UI | `a changed line stays put though only a removed line read the same`, `a moved line is followed past a new one in its old place`, `a comment on a removed line follows it back into the file and out again` |
| RV-1 | Comments in a file that then grows by over a thousand lines, or is written anew | The comment keeps its line, and finding its place takes little time | UI, cost | `a comment in a long file keeps its line though over a thousand others came`, `a very long file written anew takes little to find a comment's place in` |
| RV-1 | Looks at a comment in another scope and goes back, the line having moved meanwhile (defect) | It is on its own line again, and says that line's new number | UI | `a comment looked at in another scope finds its line back in its own though it moved`, `a comment on the second of two equal lines is on the second again after a look at another scope` |
| RV-1 | Looks at a comment in a scope that has the line, or lacks it | On the very line, or on the nearest hunk and no line | UI | `a comment follows its line in the scope it is looked at or made in`, `a comment made in Branch changes is on its own line in Working tree`, `a comment on the new last line stays off the old one in another scope`, `a scope without a comment's line shows it on the nearest hunk, the first of two as near` |
| RV-3 | Presses "Review" under a turn while the working tree is shown (defect) | Nothing of the working tree is shown as that turn | UI | `Review under a turn never shows the working tree as that turn`, `Review shows nothing of the last scope while its own diff is on its way` |
| RV-3 | Gets answers out of order | The newest for the scope on screen is shown | UI | `an older answer never replaces a newer one`, `the last scope's answer coming first is not shown in this one` |
| RV-7 | Archives a chat and undoes it: from the note, from "Reopen closed tab", with the chat open again, or again and again (defects) | The review is there at once, with what was added since | UI | `Undo of an archive brings the review back, from another chat or its own`, `Undo with the chat open again brings its review back there and then`, `Reopen closed tab brings back the review its close archived`, `Reopen closed tab brings the review back though Undo is gone by then`, `a chat opened again while its archive can be undone has its review, and keeps what is added to it`, `archive and Undo again and again, answered late, keep the review` |
| RV-7 | Archives or deletes a chat while the engine is away (defect), or is refused late | The review is there once the engine says the chat is | failure | `a review survives removing its open chat while the engine is away`, `a late refusal brings the review back though Undo is gone and the list came again`, `a late refusal with the chat open again leaves its review on screen`, `two chats archived and both refused have their own reviews again`, `in a split, archiving the other side while its diff is on its way keeps this side's review` |
| RV-7 | Has a chat gone for good, or opens one from the archive, or takes one out of it later (defect) | It has no review | UI | `a chat taken out of the archive later starts with no review, however that is done`, `an archived chat opened from the archive shows no review`, `a chat archived here and brought back on another device starts with no review`, `a chat deleted after closing its tab archived it leaves no review behind`, `a chat removed while the engine is away leaves no review once the list says it is gone`, `two chats gone at once leave no review, whatever else is on its way` |
| RV-10 | Makes the window any width, alone, in fullscreen or beside one or two other chats, with a whole diff or part of one (defect), and with long, right-to-left and combined file names | Nothing above the diff overlaps or leaves the panel, and part of a diff says so | UI geometry | `nothing over the diff overlaps or leaves the panel at any width`, `nothing over the diff overlaps or leaves the panel in fullscreen`, `nothing over the diff overlaps or leaves the panel beside two panes`, `nothing over a partial diff leaves the panel beside two panes`, `a partial diff says so beside two chats or three, with nothing over it past the panel's edge`, `long, right-to-left and combined file names hold at any width and over the whole window` |
| RV-10 | Has saved comments once nothing is changed any more | Their button is there, and no hunk to step to | UI | `with nothing changed any more there is a button for the comments and no hunk to step to` |
| RV-11, RV-12 | Holds a key down in Changes, goes to another chat after a press there, steps back past the first hunk, or has a message that is only a quote or a file so far | The keys act on this review only, or go on with the message | UI keyboard | `a key held down in Changes only ever acts on the review`, `a press in one chat's Changes leaves no key to the next chat`, `Previous hunk goes round to the last, and Return after it is the message box's`, `a letter goes on with a message that is only a quote or a file so far` |
| RV-12 | Presses a number while a question waits and Changes is open | It answers the question | UI keyboard | `a number answers the question at once, with Changes open and the keyboard with no one` |
| RV-13 | Writes a comment | Its Save is the one filled button | UI | `while a comment is being written its Save is the one filled button` |
| RV-16 | Loses the connection with Changes open, and gets it back (defect) | Changes follows the folder again, and the chat list alone asks for nothing | failure | `once the engine is back Changes follows the folder again`, `Branch changes follows the folder again after a lost connection, and a chat list asks for nothing while it does` |
| RV-16 | Reads a diff while the chat's computer goes off, or as the engine restarts and forgets the turn | The diff stays, and is asked for again only once the folder has moved. One that couldn't be read is asked for again | failure | `a diff on screen stays while its computer is off, and what changed shows once it is back`, `a diff on screen stays when a restarted engine has forgotten its turn, until the folder moves`, `a diff that couldn't be read is asked for again once its computer is back` |
| RV-16 | Has a file change in this folder or another, or a turn end in this chat or another | The diff on screen is asked for once, and only when it can have changed | UI | `Branch changes is asked for once for each change of its own folder`, `a turn's end asks for a diff only for the open chat's Latest turn on screen` |

A review whose chat was archived or deleted here is put aside until that is
certain. Undo, a refusal or "Reopen closed tab" brings it back, and so does
opening the chat while Undo is still offered. If the engine was away, the next
chat list decides. After that it is dropped, and a chat taken out of the
archive later starts with none.

## Who gets a key

Changes has keys that are plain letters, and pressing something in it should
not stop a person from writing their message. While Changes is on screen with
no page, menu or dialog over it, and no text field has the keyboard:

1. **n, p, r, [ and ]**, on their own, belong to the review: next and
   previous hunk, tick, previous and next file. Once the message box holds
   words, a file or a quote, they are that message's next letters instead.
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

So the review wins for its five keys while no message has been started, and
the message box wins for the rest. The cost: a message that begins with a
lower-case n, p or r after pressing "Review" needs a click in the message box
first. The other way round, the keys would never work after the presses that
lead to them.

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

## Mutation result

Two breakers who had not seen the change being built went at it one after the
other. The second ran 152 mutants, one at a time and the first one's 92 among
them, in `app_panels.zig`, `view_diffs.zig`, `app_optimistic.zig` and the lines
in `view.zig` that notice a press in Changes. All were killed. Sixteen had
survived the first breaker's first tests and four the second's, until each
wrote the tests for them that are in their tables.

The attacks found eighteen defects, all fixed in the same change. Eight came
from the first: the seven marked in its table, and a "Next unreviewed" cut off
in a narrow window, which a test above holds. Ten came from the second, marked
in its table.

A comment used to find its line again by its words, its neighbours and its
number, each weighed against the others, and every rule of that kind met a file
it got wrong. The lines that were shown are now lined up with the ones that are
shown (`lineUp`), as a diff of the two diffs would do it.
