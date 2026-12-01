# Test plan: the turn's "files changed" line

Under a finished reply whose turn changed files, one quiet line: "3 files
changed  +12 −4 · Review". Review opens the Changes panel. Rule in
`apps/nano/src/turn_work.zig` (`turnChanges`, `turnChangesLine`), view in
`apps/nano/src/view_turn_work.zig`, UI tests in
`apps/nano/src/tests_ui_turn_changes.zig`. All data is synthetic.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TC-1 | Asks for the line of 1, 2 and 12 changed files | "1 file changed", "2 files changed", "12 files changed" | rule | `turn changes line says file or files by count` |
| TC-2 | Asks for the line of +12 −4, +3 −0, +0 −0 | "+12" and "−4"; "+3" and no removed count; neither count; the accessible name reads the visible words | rule | `turn changes line shows only the counts that are not zero` |
| TC-3 | Asks for the line of no changes, or of a turn with zero files | No line | rule | `turn changes line is absent for a turn that changed nothing` |
| TC-4 | Two turns each edit files; asks for each turn's changes | Each turn counts only its own edits, a file edited twice counts once with summed lines, failed edits and commands count nothing | rule | `turn changes count each turn's own successful edits` |
| TC-5 | A turn has two assistant entries; asks for the first and the last | Only the last carries the line, and it sums both | rule | `turn changes belong to the turn's last reply` |
| TC-6 | A turn's reply is still streaming | No changes are reported for it | rule | `turn changes wait for the turn to finish` |
| TC-7 | Asks whether an entry is in the latest turn | True after the last human prompt, false before it | rule | `turn changes know the latest turn` |
| TC-8 | Opens a finished turn with edits in compact mode (the default) | The line shows under the reply, below the answer's text, with its counts in the diff colours and tabular figures, at the caption size | UI tree | `turn changes line shows under a finished turn in compact mode` |
| TC-9 | Same turn in expanded mode | The line shows once; the open tool group's footer does not repeat the summary | UI tree | `turn changes line shows in expanded mode without a second footer summary` |
| TC-10 | Opens a finished turn that only ran commands and read files | No "file changed"/"files changed" text and no Review control | UI tree | `turn changes line is absent for a turn with no edits` |
| TC-11 | Turn with a finished edit while its reply streams; then while the chat's session still reports working | No line in either case; it appears once the turn is done | UI tree | `turn changes line waits while the turn runs` |
| TC-12 | Turn whose edits sit in two tool groups split by narration, and across two assistant entries | Exactly one line, with all the turn's files and lines | UI tree | `turn changes line shows once for a turn with several tool groups` |
| TC-13 | Focuses the line with the keyboard and presses Enter | The keyboard ring shows; the Changes panel opens, scoped to the latest turn | UI keyboard | `turn changes line opens Changes on Enter` |
| TC-14 | Clicks the line of an older turn | The Changes panel opens unscoped (working tree), never on "Latest turn" | UI pointer | `turn changes line of an older turn opens Changes unscoped` |
| TC-15 | Measures the control | Hit target at least 32 px tall, the text inside it, and the line no taller than its own row so the lane under it doesn't move | UI geometry | `turn changes line has a 32 px target without moving its neighbours` |
| TC-16 | Splits the chat and clicks the line in the unfocused pane | The line is drawn there; the click focuses that pane, then opens Changes for it | UI split | `turn changes line in an unfocused pane focuses it first` |
| TC-16b | Splits the chat, focuses the line in the unfocused pane with the keyboard and presses Enter (added by the breaker: mutant M9) | No pointer press reaches the pane, yet the pane is focused and Changes opens for its chat | UI split | `turn changes line in an unfocused pane focuses it on Enter too` |
| TC-17 | Runs `zig build snap -- scenes/turn-changes-line.json <out>` | Finished turn with edits in compact mode, then fullscreen; `expect` steps find the line | end to end | `scenes/turn-changes-line.json` |

## Mutation pass

Run with `zig build test-build -Dtest-filter="turn changes"`, one mutant
at a time, each reverted before the next.

| Mutant | Change | Result |
|---|---|---|
| M1 | Wrong plural: `files.len == 1` → `== 0` ("1 files changed") | killed (TC-1, TC-14 and one more) |
| M2 | File count off by one in the title | killed (8 tests) |
| M3 | Added lines off by one per edit | killed (9 tests) |
| M4 | Streaming check dropped from `turnChanges` | killed (TC-6) |
| M5 | Zero-file guard dropped from `turnChangesLine` | killed (TC-3) |
| M6 | View ignores a chat that still reports work | killed (TC-11) |
| M7 | Tool tree footer summary shown again on finished turns | killed (TC-9) |
| M8 | An older turn's Review also scopes to the latest turn | killed (TC-14) |
| M9 | `review` no longer focuses the line's pane first | survived the pointer test (the pane's own press handler focuses it); TC-16b added, now killed |
| M10 | "Last reply of its turn" check dropped (a line under every reply) | killed (TC-5, TC-12) |

Not run, to spare the shared build queue: dropping the failed-edit skip
(TC-4 asserts it), dropping the empty-files guard in `changesIn` (the
"no edits means no line" rule test asserts it), and removing the 32 px
target's negative offset (TC-15 asserts it).

Failure paths: the line has no failure state of its own. Review opens the
Changes panel, whose loading and error states (not a Git repository, engine
offline) belong to that panel and are not changed here.

State: the line is derived from the transcript each frame; it stores nothing.
