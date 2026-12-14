# Automatic chat titles

Use a disposable workspace, an empty provider registry for offline checks
and synthetic prompts only. [Issue #264](https://github.com/justrach/nanoharness/issues/264)
and [PR #265](https://github.com/justrach/nanoharness/pull/265) cover Graff's
native title command. These cases also cover what happens when the command
is unavailable or a model returns poor output.

| ID | Action | Expected result | Layer | Test |
|---|---|---|---|---|
| AT-1 | Start a Graff chat about a stalled calendar sync with the fake title executable | The workspace saves the native title. The title call receives the quoted user prompt in a scratch directory. | Adapter and engine | `graff_sessions_use_native_titles_instead_of_prompt_prefixes` from #265 |
| AT-2 | Receive a labeled Markdown title, an issue number or a quoted Vietnamese phrase | Remove surrounding decoration and explanatory lines. Preserve #264, C++, iOS and accented letters. | Rule | `title_cleanup_keeps_the_subject_and_technical_spelling` |
| AT-3 | Receive an empty wrapper or generic placeholder | Reject it so the normal retry and fallback can run. | Rule | `title_cleanup_rejects_placeholders_and_empty_wrappers` |
| AT-4 | Receive a title whose next word crosses 60 characters | End at the last complete word. | Rule | `title_cleanup_ends_at_a_word_boundary` |
| AT-5 | Ask politely for a calendar fix with no provider registered | Save “Fix iOS calendar sync” without conversational filler. | Engine and workspace | `unavailable_title_provider_keeps_the_task_in_the_saved_name` |
| AT-6 | Send an attachment preamble followed by a request, then try a separate Chinese prompt | Use the sidebar request instead of file metadata. Preserve the Chinese subject. | Engine and workspace | `unavailable_title_provider_keeps_the_task_in_the_saved_name` |
| AT-7 | Manually rename a generated chat and send another prompt | Preserve the exact user name including punctuation. | State | `unavailable_title_provider_keeps_the_task_in_the_saved_name` |
| AT-8 | Choose an explicit title model or simulate attempted tool use | Run only in the scratch directory with read-only permissions. Reject a tool call. | Isolation | `configured_title_harness_and_model_run_outside_the_project`, `tool_use_rejects_the_title_instead_of_accepting_coding_output` |
| AT-9 | Name a chat with an exact-limit Chinese title, a quoted Arabic phrase, a filename, or mixed-case identifiers | Keep 60 title characters and 48 offline characters when no word boundary exists, preserve spelling and retain a literal My request heading outside the attachment envelope. | Rule | `titles_preserve_exact_limits_and_technical_words_in_any_script` |
| AT-10 | Rename the chat while its title provider is responding | Save the manual name, including its punctuation, when the response arrives. | State | `user_rename_during_the_title_request_wins` |
| AT-11 | Receive a model title with just its label in bold | Strip the label, preserve the issue number and identifier, and reject a placeholder behind the label. | Rule | `bold_title_label_preserves_issue_and_identifier` |

Run `scripts/heavy-build.sh cargo test --locked -p harness-engine --lib titles::`
from the repository root. The tests need no live account.

On the starting checkout, four existing tests passed and the four new
tests failed. The engine kept the model's Markdown dressing, accepted
“New chat”, clipped “notifications” to “notific” and saved
“Hey, could you please help me fix” for the offline calendar request.

### Mutation check

| Temporary change | First run | After added coverage |
|---|---|---|
| Shorten the scalar limit by one | Survived | AT-9 caught a title shortened to 59 characters. |
| Remove the second title check after the model returns | Survived | AT-10 caught the generated text overwriting the manual name. |
| Wrap the Graff prompt in generic instructions before sending it to the native title command | AT-1 caught the unexpected argument. | Covered by the same test. |

All three changes were reverted and each restoration was checked against
the source bytes saved before that run. The independent AT-11 case showed
that the bold label in `**Title:** #264 C++ login` survived cleanup. The
same defect reproduced with each of the three unrelated mutations.

### Desktop title agent

| Case | Interaction | Expected |
|---|---|---|
| TP-1 | Open Settings → Agents → Session titles with installed Graff, disabled Codex, missing Claude Code and unsupported Cursor. | The title menu includes Automatic and Graff. It omits the disabled, missing and unsupported agents. |
| TP-2 | Pick Graff with no model override. | One SetTitleSettings call chooses graff with no explicit model. The selected row is Graff and the model row describes the Graff default. |
| TP-3 | Compare the title menu in Codegraff Light and Dark, in a window and fullscreen. | All options and the current selection are readable. |

Use the focused filter `session titles` and set `NANO_SNAP_DIR` to a temporary directory to capture the synthetic settings screens.

### Desktop title picker mutation

The clean picker passed all 18 focused checks. Removing the installation
check kept disabled agents out but let an enabled, missing Claude Code
installation appear in the picker. TP-1 caught the unwanted row. The
production source was restored byte for byte and verified by SHA-256.

TP-4 covers a second interaction in the unmodified picker. Start with
Graff and an explicit title model, open Title harness and choose Graff
again. The menu should close with the same model and no settings write.
The test `session titles preserve the chosen model when reselecting Graff`
failed at the unexpected SetTitleSettings request. The other 18 checks
passed.

After both fixes, the engine passed all 12 title tests and the desktop passed all 19 session title checks. Reselecting the current agent closes the menu and preserves its model.

### Live check

Create a local Graff conversation in an isolated test profile. Omit the
title and ask for a way to organize a reading list by genre. The native
title request produced “organizing reading list by genre”. The title
appeared in the sidebar and selecting it opened the right conversation.
The Computer Use call count stayed unchanged. Specific wording can vary.

### Control review

| DESIGN.md check | Result |
|---|---|
| 1. Operation | The chosen harness is saved through SetTitleSettings. The engine reads that preference before choosing a driver. |
| 2. Wording | Automatic follows the session agent when supported. The model label reflects the chosen agent. |
| 3. One action | Graff is an option in the existing picker. |
| 4. Failure | The engine falls back to a short local title if the title request times out, fails or returns unusable output. |
| 5. State | Selecting the current harness preserves the model. Manually renamed conversations keep their names. |
| 6. Text | Existing rename and text selection controls remain available. |
| 7. Formatting | Generated names are plain text. The cleanup tests cover markup, issue numbers and identifiers. |
| 8. Status | Disabled or missing agents are omitted from the available choices. |
| 9. Size and theme | TP-3 covers the same choices and labels in four layouts. |
| 10. Evidence | TP-1 through TP-4 use synthetic agents and settings. The live check used a made-up request. |
