# Tool access summary

The panel summarizes one chat. The transcript keeps the complete call history.
The tests use synthetic wire data and the production NanoUI views.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| TA-1 | Opens Tool access below the expanded calls in a 1440 × 1000 window | The tab belongs to that chat, includes only populated groups, and leaves successful commands and results inline | UI tree | `tool access summary opens from the footer and leaves the call history inline` |
| TA-2 | Reviews two turns including a repeated edit, a patch, and two files with the same name | Each distinct path appears once. The extra file from the patch exposes its full path. Reads and pending edits are absent. | UI tree | `tool access summary groups unique paths, failed calls and denials across turns` |
| TA-3 | Reviews two failures, a declined command, a successful command and a grep with no matches | Failures and denials are separate. The successful and empty searches stay out of the list. | UI tree | `tool access summary groups unique paths, failed calls and denials across turns` |
| TA-4 | Opens and closes an older failure, then opens a declined action | The selected diagnostic appears in place. The other failure stays closed. No replay or input editing is offered. | UI tree | `tool access summary expands the selected diagnostic in place and collapses again` |
| TA-5 | Scrolls a 300 × 190 panel with the wheel | The last blocked command fits horizontally and can be opened without panning | UI tree | `tool access summary scrolls vertically in a narrow panel` |
| TA-6 | Opens the panel after a successful call and an empty search | A single empty message replaces unused categories | UI tree | `tool access summary has a quiet empty state when there is nothing to review` |
| TA-7 | Opens the panel after a command without an output body | The original invocation remains available and the panel stays empty | UI tree | `retention 309 header-only invocation has no duplicate expandable body` |
| TA-8 | Selects a subagent | The agent boundary and model remain visible without borrowing the main chat's outcomes | UI tree | `a subagent tab shows its own boundary instead of borrowing the chat summary` |
| TA-9 | Reviews a repeated file, inline diff, unsuccessful writes and a child | Sums only successful changes per full path, separates denials from failures, and keeps child calls separate | Rule | `tool access summary counts repeated edits and filters unsuccessful writes` |
| TA-10 | Scans 125 failures and a denial | Counts them all and keeps the latest 100 diagnostics per section | Rule | `tool access summary retains the latest 100 diagnostics per section and counts the whole chat` |
| TA-11 | Streams 24 text updates, corrects a failure into a denial and unloads the chat | One initial build, fresh reason after correction, owned data while unloaded, a complete empty reset clears the list | Transcript | `tool access summary skips narration, refreshes corrections, and owns results across unload` |
| TA-12 | Opens a summary and inspects an error in Light and Dark | The three populated sections fit the panel in a window and fullscreen. The failure expands to the recorded diagnostic | Scene | `apps/nano/scenes/tool-tree-results.json`, set `dark` to false for Light |

## Before implementation

On `82d7a001`, the filter `tool access summary` compiled and all five new
tests failed on missing headings, a missing command row or missing empty
copy. The 20 other tests selected by this build passed.
