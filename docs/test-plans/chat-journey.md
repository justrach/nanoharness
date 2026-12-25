# Desktop chat journey

The tests drive the native views through `ui.Tester` with synthetic users,
projects and transcripts. The mock engine supplies browser approval states.
Sign-in requests return an empty object, so the tests never launch a browser.
The first-run cases live in `apps/nano/src/tests_ui_setup.zig`. The remaining
cases use `tests_ui.zig`, `tests_question_surface.zig` and `tests_ui_compact.zig`
in the same directory.

| Id | The user | Expected result | Layer | Test |
|---|---|---|---|---|
| CJ-1 | Opens setup in a synced workspace, then clicks Sign in with Codegraff | The button is accessible and only the click sends a single sign-in request. Workspace sync alone cannot establish a Codegraff login. | UI, RPC | `journey: synced workspace still needs its own explicit Codegraff sign-in` |
| CJ-2 | Opens setup with a local workspace, then the engine connects | The app checks login once, shows the existing Codegraff session, and makes no sign-in request. | Cold start, RPC | `journey: local setup refreshes the agent login once after a cold engine connection` |
| CJ-3 | Waits for browser approval | Setup names the browser and avoids duplicate sign-ins or premature success. | UI, refusal | `journey: pending browser approval is neither a login nor a new sign-in` |
| CJ-4 | Finishes setup before choosing a project or signing in | The summary explains the draft, the home folder and Settings › Accounts. Choosing a starter fills the draft without sending. | UI, state | `journey: projectless setup explains the editable draft and where to sign in` |
| CJ-5 | Moves from setup to new chat, then shrinks the window | The untinted PNG fits the welcome pane and clears the heading, starter controls and composer. At 607 × 440 the artwork yields space to the controls. | Layout | `journey: welcome illustration stays clear of setup actions and the new chat composer` |
| CJ-6 | Chooses Codex in a coding draft | The greeting names the selected agent. | UI | `journey: coding greeting follows the selected agent` |
| CJ-7 | Types into a project draft, clicks Build something new and later clears the draft | While typing, the starter remains visible but disabled and explains why. The text and project survive the click. Clearing the text enables the starter and its fresh-folder behavior. | UI, state, accessibility | `journey: existing text and project survive a starter click` |
| CJ-8 | Receives a sign-in reply without a browser link and retries | Setup displays retry guidance on the same step. Polling stays off and each click sends one request. | RPC, failure | `journey: a sign-in reply without a browser link leaves a visible retry in setup` |
| CJ-9 | Replays setup while writing a draft | The project starter stays visible and disabled. Neither a click nor the Right arrow selects a starter. Return preserves the draft. | State, keyboard, accessibility | `journey: replaying setup protects an existing draft from starter clicks and arrow keys` |
| CJ-10 | Opens setup during a browser sign-in started elsewhere | A pending status starts polling. The next status shows the signed-in account and ends polling. No new sign-in starts. | RPC, clock | `journey: opening setup during an existing browser sign-in observes completion without a second request` |
| CJ-11 | Types, changes the follow-up setting during a turn, clears the text and activates Stop through accessibility | One visible, enabled button names the current action. The draft survives the setting change. Stop sends one interrupt for the selected chat. | UI, accessibility, RPC | `journey: composer names Send, Queue, Steer and Stop and lets assistive input stop the turn` |
| CJ-12 | Waits 90 seconds without an update in a 320-point window | The wait reason and elapsed time stay inside the transcript, including the measured ends of wrapped lines. | Layout, reduced motion | `journey: a quiet turn keeps the wait reason and elapsed time inside a narrow transcript` |
| CJ-13 | Reads a two-page question headed “Đặt tên 📚” | Unicode text stays intact and clears the page counter at 440 points wide. | Layout, Unicode | `journey: an agent's Unicode question header stays readable beside its page number` |
| CJ-14 | Picks an option and advances to a free-text question | The placeholder changes to “Type your answer”. The second page shows Submit and drops the instruction to pick an option. | UI, keyboard | `journey: a free text question does not offer nonexistent choices` |
| CJ-15 | Returns to an interrupted reply in either transcript mode | Partial text stays readable. Empty and partial replies say “Response interrupted” unless a diagnostic already explains the failure. | Transcript, failure | `journey: an interrupted reply keeps partial text and explains an empty response without duplicating errors` |
| CJ-16 | Hovers a tool-only turn or an error | Tool-only turns offer no empty copy action. An error keeps just its diagnostic copy action. | UI, accessibility | `journey: hovering a tool or error never offers to copy an empty response` |
| CJ-17 | Copies the latest completed answer without hovering | Both transcript modes show one reachable Copy answer button. The clipboard contains only the final answer. The button disappears during a live turn. | UI, clipboard | `journey: Copy answer is reachable without hovering and excludes pre-tool narration` |
| CJ-18 | Returns to a chat, reconnects and edits a queued message | “Ask a follow-up…” appears only after a completed answer in a connected chat. Waiting, empty, interrupted, live, tool-only and queue-edit states retain their own prompts. | UI, state | `journey: invite a follow-up only for a connected chat with a completed answer` |
| CJ-19 | Views setup at widths of 320, 390, 448 and 860 points with both optional CLIs missing | Check again and both Install CLI controls stay inside the window. Installation actions clear agent names and status labels. | Layout | `journey: narrow setup keeps agent names, install status and actions separate` |
| CJ-20 | Checks both notification options at 320, 390 and 860 points wide | Each line of text ends before the selection mark. Both options remain compact. | Layout | `journey: both notification descriptions keep clear of compact selection controls` |
| CJ-21 | Reviews settings on a 320-point window | The single notification value uses the entire row and reads “Desktop banners on”. | Layout | `journey: compact review spells out notification status` |
| CJ-22 | Advances through all five setup pages, revisits each prior page with Back and starts a chat | Each page and the new chat have distinct PNG content and cache keys. The same page keeps its art on Back and resize. Artwork clears the heading and controls, yields space at 607 × 440 and returns when the chat grows. | UI, image cache, layout | `journey: each setup step and new chat have distinct illustrations stable across Back and resize` |
| CJ-23 | Resizes each setup page from 1200 × 780 to 390 × 684 and then 607 × 440 | The narrow layout reuses the page’s PNG and key beside the step count or review label. The thumbnail clears the heading and respects the 24-point side margins. Short windows retain the labels without the art. | UI, image cache, layout | `journey: narrow setup pairs each progress label with its own thumbnail when height permits` |

## Control and surface review

These checks follow [the ten desktop design obligations](../../DESIGN.md#what-every-control-and-surface-owes-the-user).

| Obligation | How to check it |
|---|---|
| 1. It works | Check the sign-in request and retry, starter draft, assistive Stop and clipboard contents in CJ-1, CJ-4, CJ-8, CJ-11 and CJ-17. The existing follow-up setting determines Queue or Steer. |
| 2. It says what is true | Compare workspace sync with Codegraff status, the selected agent with the greeting, and the question type with its placeholder in CJ-1–3, CJ-6 and CJ-14. |
| 3. One action, one control | Count one composer action for each state and one Copy answer for the latest reply. Errors keep their diagnostic action. See CJ-11 and CJ-16–17. |
| 4. Errors help | A missing browser link leaves sign-in available with retry guidance. An interrupted reply keeps useful text and gives priority to an existing diagnostic. See CJ-8 and CJ-15. |
| 5. State stays put | Exercise setup replay and starter clicks with an existing draft, then change the follow-up setting during a turn. Check text, target project and queue-edit state in CJ-7, CJ-9, CJ-11 and CJ-18. |
| 6. Text behaves natively | Check Unicode and clipboard contents in CJ-13 and CJ-17. Recheck native selection and copy across transcript blocks and composer focus changes with the existing text controls. |
| 7. Markdown and math render | The status and copy controls sit alongside the transcript. Review formatted answers and the existing native math cases to check that rendering remains intact. |
| 8. Status is honest | Check signed-out, pending and signed-in states separately. Only a completed answer invites a follow-up. See CJ-1–3, CJ-10, CJ-12, CJ-15 and CJ-18. |
| 9. Window and fullscreen agree | Compare setup, new chat, waiting, questions and answers in both sizes and appearances. At short heights the artwork yields to essential controls. See CJ-5, CJ-12 and CJ-13. |
| 10. Evidence is synthetic | Use the fixtures above. The narrow wait and question captures are named `journey-quiet-narrow`, `journey-question-unicode` and `journey-question-text`. |

## Mutation results

The breaker applied each temporary change separately. All six produced
test failures. The original implementation was restored after each run.

| Temporary change | Result | Regression covered |
|---|---|---|
| In `view_newchat.zig`, allow a starter to replace a draft shorter than 500 bytes | Caught | CJ-7 protects short drafts and their project. |
| In `view_setup.zig`, infer Codegraff sign-in from the workspace user | Caught | CJ-1 and CJ-2 distinguish the two accounts. |
| In `view_question.zig`, apply byte-wise letter spacing to non-ASCII headers | Caught | CJ-13 preserves the Vietnamese header and emoji. |
| In `view_transcript.zig`, copy every response part | Caught | CJ-17 excludes the narration before the tool call. |
| In `welcome.zig`, reuse one cache key for every illustration | Caught | CJ-22 checks the six keys and PNGs independently. |
| In `view_setup.zig`, show the crane on every compact page | Caught | CJ-23 checks the thumbnail against its wide counterpart. |

## Compact windows and verification

Run these checks from `apps/nano`. The first scene walks through setup,
resizes the window, types into a new chat and attempts to replace the draft.
The second scene begins at a completed answer, clicks Copy answer and
types a follow-up.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="journey:"
../../scripts/heavy-build.sh zig build snap -- scenes/chat-journey.json /tmp/harness-welcome
../../scripts/heavy-build.sh zig build snap -- scenes/chat-follow-up.json /tmp/harness-follow-up
```

Compare the native renders in Codegraff Light and Dark at 390 × 684,
1160 × 786 and 1440 × 960 fullscreen. Use synthetic account and project
names. In compact setup, scroll through the optional installers. Verify that
the header actions and each agent’s own action have room, then check the
notification descriptions and the complete status on the review screen.

The crane welcomes people to Graff. The fox accompanies thinking, the
bridge represents access and the bell marks notifications. Review uses a
sailboat. A paper plane rises from a book in the first chat. In the stacked
setup layout at 600 points tall and above, the art sits beside progress.

## Results

All 23 journey cases passed 20 consecutive runs. The complete desktop suite
passed 1,807 tests and skipped seven. All 20 Lean modules and 1,042 witness
rows verified. The two native scenes passed all 13 text assertions. The
visual comparison covers 12 stages in two themes, three sizes and both
versions, for 144 native captures.

The first full run caught two additional regressions. Passing the existing
transcript column width to the progress row avoids an extra animation frame.
The copy icon now returns to its original tint after the feedback timer,
including while hovered. Both original tests passed unchanged.

In a separate live check, a signed-in Graff session returned the requested
acknowledgment, then recalled a synthetic two-word phrase on the next turn.
Only the original sample prompts were sent. This checks chat continuity.
It does not establish macOS input permission.
