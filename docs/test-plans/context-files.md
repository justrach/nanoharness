# Files in the pinned Context card

The agent reports total usage. The card already estimates the Files share from tool output in this chat. Opening Files should explain that same estimate with the evidence the transcript holds. Keep the overview on hover. Use the same card for browsing, with one row per path ordered by contribution. Give each row a full path in its accessible name. Do not open the file, fetch a sidecar, or switch panels.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CF-1 | Reads and changes two files named month.ts, with finished and pending compactions | Only output since the last finished compaction counts. Repeat paths combine, different paths stay distinct, and a patch without a path stays unattributed. Empty output and commands contribute nothing. | Rule | `context preview files groups current evidence by full path and retains unattributed bytes` |
| CF-2 | Reports a smaller total than the transcript suggests | Estimates divide the scaled Files budget by bytes and sum exactly to it, including tiny budgets. Zero budget or no evidence yields no rows. | Rule | `context preview files apportions the scaled Files total without rounding it up per file` |
| CF-3 | Pins Context beside a phone preview, clicks Files, a path, then Back twice | The card shows estimates, then just the chosen path's tool output sizes. Accessible buttons have at least 32 px targets. Preview, load count, pending draft and sent request count stay unchanged. | macOS UI tree | `context preview files opens local evidence and backs out without disturbing preview or draft` |
| CF-4 | Pins Context with a draft, uses Enter, Down, Enter, then Escape three times | The second file's evidence opens. Each Escape returns one level through the list and overview before dismissal. No send. | UI tree | `context preview files keyboard selects a row and Escape returns one level at a time` |
| CF-5 | Receives a zero usage report while inspecting a file | Stale details and the Files button disappear. A later report returns to the overview. | UI tree, unavailable evidence | `context preview files drops stale details when usage disappears` |
| CF-6 | Opens Files and inspects the largest estimate in a window and fullscreen | The full path, both output sizes and the unsent draft are visible. Returning through the list restores the original usage. | Scene | `apps/nano/scenes/context-files.json` |
| CF-7 | Uses Up and Down to wrap between the ends of a 24-file list in a short window and checks both estimates | The selected row scrolls fully into view, the evidence belongs to that row, and Escape preserves the selection. The unsent draft stays intact. | UI tree | `context preview files reveals the keyboard selection across a long list` |
| CF-8 | Receives updated evidence while inspecting a path, then loses that path while another file with the same basename remains | The displayed bytes follow the full path when its position changes. When it disappears, the card returns to the list without displaying another file’s bytes. | UI tree | `context preview files follows the path across reordering and returns to the list on removal` |
| CF-9 | Opens Files via accessibility while the composer has an unsent draft, then receives a native Return command | Return opens the selected file’s evidence. The composer keeps its text and no message is sent or queued. | UI tree, native text operations | `context preview files native Return opens evidence without submitting a focused draft` |
| CF-10 | Uses native Return, arrows, Tab, Shift-Tab and Cancel while a draft has focus | Navigation stays in the card. The selected evidence, composer focus, caret and draft remain correct. | UI tree, native text operations | `context preview files native arrows Tab and cancel stay in the card` |
| CF-11 | Commits marked text in the same event as a newline, inserts a line break and presses Command-Return | The composition and line break reach the draft. The list stays open and no message is submitted. | UI tree, native text operations | `context preview files keeps IME edits and line breaks without sending modified Return` |

## Reproduction

Run from `apps/nano` with synthetic data. To capture the dark variant, set the scene's `dark` field to true in a temporary copy and run the scene again in its own output directory.

```sh
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="context preview files"
zig-out/bin/test
../../scripts/heavy-build.sh zig build snap -- scenes/context-files.json /tmp/context-files
```

On `8e379beb` the Files category displayed an aggregate. Clicking it in the scene left the path hidden, failing the first path check. The rule stub returns an empty slice so the missing estimates are observable as assertion failures.

## Control review

| DESIGN.md rule | Check |
|---|---|
| 1. It works | Pin the card and use Files, a file row and Back. CF-3 checks the 32 px minimum targets. CF-4 covers Enter, arrow keys and Escape. The list uses 38 px rows with one selection. |
| 2. It says what is true | The header identifies estimated tokens. The detail page reports bytes of tool output, with no claim about file size or content. CF-1 and CF-2 check the compaction boundary, attribution and rounding. |
| 3. One action, one control | The legend owns one accessible Files button and one disclosure chevron. A Files map region at least 32 px in both directions accepts the same gesture. Each distinct path has one list row. Both pages reuse the card's single Back button. |
| 4. Errors help | The card reads local transcript metadata. There is no request to retry. CF-5 checks that losing the Files share clears the detail and removes the action. An allocation or counting error explains why the list cannot be shown and leaves Back available. |
| 5. State stays put | CF-3 preserves the draft, preview, viewport and load count. CF-4 verifies that Enter never sends the draft. The detail follows the path if the order changes. The card is transient and closes on a chat switch. |
| 6. Text behaves natively | Only the controls suppress selection. The detail shows the whole path as wrapping, selectable text. The rows shorten paths in the middle and expose the full path to accessibility. Transcript and composer selection code is unchanged. |
| 7. Markdown and math render | Paths are literal text, and the tool output is represented by its size. The card uses no Markdown or math renderer and leaves the transcript renderer alone. |
| 8. Status is honest | Read, edit, write and patch identify the type of call. The card infers no success status. Missing paths show as Unattributed and missing usage clears the estimate. |
| 9. Window and fullscreen agree | Reviewed the three CF-6 captures in each mode and appearance. The same card, controls, path order, byte counts and draft are visible in each. |
| 10. Evidence is synthetic | The before and after views use the planting calendar fixture in `apps/nano/scenes/context-files.json`. The UI tests use `context_files_frame`. No personal data is read. |

The focused `context preview` test binary passed all 40 entries in twenty consecutive runs. Both scene runs passed the window and fullscreen checks in CF-6. The review did not exercise a screen reader, OS text services, low-memory conditions or a restart.

## Breaker checks

Three mutations were tried, all three were caught, and none survived. Each was restored after its focused run.

| Deliberate change | Result |
|---|---|
| Group files by basename alone | CF-1 found two rows instead of three. |
| Give the spare token to the smallest remainder | CF-2 assigned two tokens to the large file instead of three. |
| Remove native Return from the card’s accepted editing commands after the fix | CF-9 and CF-10 failed to open the expected evidence. The other 28 checks passed. |

CF-7 and CF-8 exercise a 24-file list with non-ASCII paths, a short window, keyboard wraparound, changing estimates and replacement evidence. CF-9 uses the native text command path, which differs from the shortcut event used in CF-4.

On `d3d20a6a`, CF-9 fails after the native Return operation. The focused composer contained “Highlight today.” before Return and was empty afterward. The synthetic transport cannot contact a real engine. The other 27 filtered tests, including CF-7 and CF-8, passed with both mutations restored.

## Native input follow-up

With a text field focused, AppKit can deliver Return as `insertNewline:` in a batch of editing operations. The original shortcut handler missed this path. The pinned card now consumes standalone navigation commands before the text field. The composer keeps text edits and explicit line breaks, suppresses completion choices and blocks submission while the card holds the keys. The synthetic transport in CF-9 and CF-11 checks that no send reaches the engine.

The `context preview files` binary passed all 30 entries on each of twenty runs after the fix. The tests inject native editing commands through nanoui's UI tester. They do not drive a live macOS input method.
