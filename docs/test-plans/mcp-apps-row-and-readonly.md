# Test plan: an MCP app's row after the turn, and read-only app tools

Two decisions about MCP apps (SEP-1865) in the desktop client and engine:

- **A. "Open app" stays reachable after the turn.** A tool call that ships an
  app is not folded into its turn's group of calls (or compact mode's
  "Worked for …" line). It stays its own row, "MCP · server · tool" with
  "Open app", directly below the group, and the group's label counts only
  the calls it still holds. A turn whose only call is an app call shows just
  that row. The same after a reload. "Open app" has a 32 pt target.
- **B. Read-only app tools run without asking, and say so.** The engine
  reports which of an app's tools the server's own `tools/list` marks
  read-only (`annotations.readOnlyHint: true`) as `readOnlyAppTools` on the
  `McpAppFetchResource` reply. The desktop runs those without a question and
  each run leaves a quiet line, "list_seats ran · read-only", under the app's
  tool row and in its panel. Anything else (a missing, false or non-boolean
  hint, a claim anywhere else, a claim from the app's page) asks, as before.

Rules in `apps/nano/src/tools.zig` (`holdsApp`, `splitApps`),
`apps/nano/src/compact.zig` (`isView`), `apps/nano/src/app_mcp_apps.zig`
(`ReadOnlyRun`, `readOnlyLine`, `readOnlyRunsFor`), and
`crates/engine/src/mcp_apps.rs` (`tool_is_read_only`, `app_tool_lists`).
Shared data: `protocol/desktop/mcp-apps.json` (new) and a case in
`protocol/desktop/transcript.json`. Synthetic data only: a made-up
"seatmap" server whose `list_seats` is read-only and `reserve_seat` isn't.

| Id | The user, the app or the server | Then | Layer | Test |
|---|---|---|---|---|
| AR-1 | A run holds a read, a command, an app call and another command | The app call leaves the group, order kept; the group's label is "Ran 2 commands · read 1 file"; a run of only an app call holds nothing; reasoning and a plain MCP call stay | rule | `a run's app calls leave its group, and its label counts only what it holds` |
| AR-2 | Compact mode, a finished turn with work and an app call | The app call is a row after the fold, as a saved view is; the fold starts closed | rule | `an app call stays a row after the compact fold, and the fold starts closed` |
| AR-3 | Expanded mode: a finished turn as in AR-1 | Closed group "Ran 2 commands · read 1 file", no "called 1 tool"; "Open app" (Open Seat map) shows below it without opening anything; opening the group doesn't draw the app row twice | UI tree | `a finished turn keeps its app call's row and Open app below the group` |
| AR-4 | A turn whose only call is an app call | No group header; just the row with "Open app" | UI tree | `a turn whose only call is an app call shows just that row`; `a tool row with an mcp app keeps its output and opens the app from its own control` (updated: no group to open) |
| AR-5 | Compact mode, the turn in AR-3 | "Worked for 3s", then "Open app" below it, unopened; opening the work shows the group and still one "Open app" | UI tree | `compact mode keeps the app call's row after the Worked for line` |
| AR-6 | The transcript arrives again (restore), the person switches chat and back | The row stays out of the group | UI tree, state | `the app row stays out of the group after the transcript reloads and the chat changes` |
| AR-7 | Pointer or keyboard on "Open app" | Target at least 32 × 32 pt; the 22 pt pill stays centred in it | UI tree | `the Open app control's target is at least 32 points` |
| AR-8 | A part whose app names another server than its call | No app, so it folds as any call (unchanged) | UI tree | `a tool row whose mcp app names another server than its call offers no app` (guard) |
| AR-9 | A reload's frames carry the app's tool part | Both runners keep the app's identifiers on that part | vector | `transcript.json` case "a tool call that ships an MCP app keeps it after a reload": `frames_apply_as_the_vectors_say` (Rust), `transcript: frames apply as the desktop applies them` (Zig) (guard) |
| AR-10 | Renders the row | Light and Dark, window and fullscreen | scene | `scenes/mcp-apps-row.json`, `scenes/mcp-apps-row-dark.json`; `scenes/mcp-apps-launcher.json` (updated: no group to open) |
| RO-1 | A server lists tools with `readOnlyHint` true, false, missing, `"true"`, `1`, `[true]`, at the top level, or in `_meta` | Only `annotations.readOnlyHint` equal to JSON `true` is read-only; a model-only or invalidly named tool is neither allowed nor read-only | rule | `mcp_apps::tests::only_a_true_read_only_hint_in_annotations_counts` |
| RO-2 | `protocol/desktop/mcp-apps.json`'s `tools` | The engine's lists equal the vector's `reply` | vector (Rust) | `mcp_apps::tests::desktop_vectors_pin_which_app_tools_are_read_only` |
| RO-3 | An app is opened from a server whose `tools/list` marks one tool read-only | The reply's `readOnlyAppTools` names it, and only it, on the wire | end to end (loopback server) | `mcp_apps::tests::a_fetch_reports_the_tools_its_server_marks_read_only` |
| RO-4 | The vector's calls after its reply: read-only, not, no hint, string hint, hint elsewhere, the page's own claim, model-only, an older engine with no list, a read-only name that isn't an app tool | run / ask / refuse as the vector says; each run leaves its `line` in the panel and under the row | vector (Zig) | `desktop mcp-apps vectors: read-only app tools run unasked, others ask or are refused` |
| RO-5 | The app runs a read-only tool, then one the person allows once, then always, then the read-only one fails | One "list_seats ran · read-only" line; allowed runs leave none and the panel never says read-only; the failure adds "list_seats failed · read-only" | rule | `a read-only run leaves a quiet line; an asked or allowed one doesn't; a failed one says so` |
| RO-6 | The app runs `list_seats` three times and `seat_notes` once | "list_seats ran 3 times · read-only", then "seat_notes ran · read-only" | rule | `repeated read-only runs share one line with a count` |
| RO-7 | The page names its own read-only tools through `ui/initialize`, `ui/update-model-context`, an unknown method and the `tools/call` params | The session's read-only list is the engine's; the call still asks; no line | refusal | `a page's own read-only claim never skips the question` |
| RO-8 | An app opened from Settings (no tool row) runs a read-only tool | Its panel says so; no tool row gets a line | rule | `an app opened from Settings shows its read-only runs in its panel, not on a tool row` |
| RO-9 | An app runs more than 64 distinct read-only tools | 64 lines kept, oldest out first | rule | `the read-only runs kept are bounded, oldest first out` |
| RO-10 | The person opens the app from its row; the app runs `list_seats`, then `reserve_seat`; the tab closes; the chat changes and comes back | No question for `list_seats`; its line in the panel and under the row; `reserve_seat` asks and leaves no line; the row keeps its line after the tab closes and after the switch | UI tree, state | `a read-only run shows a quiet line under its tool row, and stays after the app's tab closes` |
| RO-12 | The app fires two read-only calls before either answers (added by the breaker) | Each reply is put on its own tool's line, not on the tool the panel showed last | rule | `two read-only calls at once each leave their own line` |
| RO-11 | Renders the line and the question that remains | Light and Dark, window and fullscreen | scene | `scenes/mcp-apps-readonly.json`, `scenes/mcp-apps-readonly-dark.json` |

Each scene drives the app's frame with the snap step `{"mcpAppMessage": …}`
(`apps/nano/src/snap.zig`): offscreen there is no WebKit.

## Mutation pass

One mutant at a time on the committed implementation, run against the
narrow tests (`cargo test -p harness-engine --lib mcp_apps`; Zig
`zig build test-build -Dtest-filter=read-only` or `=app`), then reverted.
Tried 20, killed 20, surviving 0.

| # | Mutant | Killed by |
|---|---|---|
| R1 | Engine: a missing `readOnlyHint` counts as read-only | `only_a_true_read_only_hint_in_annotations_counts`, `desktop_vectors_pin_which_app_tools_are_read_only` |
| R2 | Engine: a string hint counts | the two above, `a_fetch_reports_the_tools_its_server_marks_read_only` |
| R3 | Engine: read-only taken from every tool, not only the app's | the three above, `lists_fetches_sanitizes_and_calls_visible_tools_only` |
| Z1 | Desktop: the page's own `annotations.readOnlyHint` in its `tools/call` skips the question | `a page's own read-only claim never skips the question`, the vector runner |
| Z2 | Desktop: a reply without `readOnlyAppTools` treats every allowed tool as read-only | the vector runner (older-engine case) |
| Z3 | Desktop: every allowed tool runs unasked | the vector runner, the page-claim test, the UI test, `a tool not marked read-only waits for the person; …` |
| Z4 | Desktop: a read-only name skips the allowlist | the vector runner (`drop_table` case) |
| Z5 | Desktop: no line is left for a read-only run (the panel still says so) | the vector runner and four more |
| Z6 | Desktop: a tool allowed with "Always" counts as read-only | `a read-only run leaves a quiet line; an asked or allowed one doesn't; …` |
| Z7 | Desktop: a failed read-only run reads "ran" | the same |
| Z8 | Desktop: lines ignore which tool row the app came from | `an app opened from Settings shows its read-only runs in its panel, not on a tool row` |
| Z9 | Desktop: kept runs unbounded | `the read-only runs kept are bounded, oldest first out` |
| Z10 | Desktop: repeats not counted | `repeated read-only runs share one line with a count` |
| Z11 | Desktop: the tool row doesn't draw its lines | `a read-only run shows a quiet line under its tool row, …` |
| Z12 | Desktop: the app call folds into the group again | five tests in `tests_ui_mcp_app_rows.zig`, the updated surfaces test |
| Z13 | Desktop: compact mode folds the app call | `an app call stays a row after the compact fold, …`, `compact mode keeps the app call's row …` |
| Z14 | Desktop: "Open app" target back to 28 pt | `the Open app control's target is at least 32 points` |
| Z15 | Desktop: a failed app call folds away | `a tool row with an mcp app keeps its output and opens the app from its own control` |
| Z16 | Desktop: an empty group is still drawn for an app-only run | the same (index out of bounds) |
| Z17 | Desktop: a reply's tool taken from the panel's latest line | `two read-only calls at once each leave their own line` (RO-12, added by the breaker) |

Attack pass: two read-only calls in flight at once were attributed to
whichever tool the panel showed last (the reply handler read the tool from
the panel's activity line). The implementer's change already keeps the
tool on each pending call; RO-12 now pins it and kills Z17. Tool names
past 64 bytes are cut in the panel's line (as before) but kept whole under
the row; the engine only passes names of 1 to 128 characters from
`[A-Za-z0-9._:-]`, so right-to-left or other non-ASCII names never arrive.

## Commands

```bash
scripts/heavy-build.sh cargo test -p harness-engine --lib mcp_apps
scripts/heavy-build.sh cargo test -p harness-doc --test desktop_transcript_vectors
cd apps/nano
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="read-only"
zig-out/bin/test
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="app"
zig-out/bin/test
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-apps-row.json /tmp/mcp-apps-row
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-apps-readonly.json /tmp/mcp-apps-readonly
```

## Not covered here, and why

- A read-only run's line lives in the desktop's memory for as long as the
  app runs: it survives closing the app's tab and switching chats, not a
  restart. The engine doesn't journal an app's own tool calls; adding that
  is a separate change.
- `hasApps` on MCP server rows stays unsent. graff's server rows don't say
  whether a server serves apps, and the engine could only find out by asking
  the server, a network call this change doesn't add. Settings already stops
  offering "Apps" for a server once its list comes back empty.
- The server is trusted for its own annotations, as the MCP spec has it. A
  server that marks a tool that changes things as read-only is believed. The
  engine reads the annotations again on every fetch; a call doesn't re-check
  them.
