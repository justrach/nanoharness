# Test plan: Harness owns nanocua (computer use on macOS)

Harness vendors nanocua from its upstream source, builds and ships
`nanocua.app` itself, and offers computer use to the agents it runs through its
own MCP server (`harness mcp computer`, named `nanocua`), with every call behind
Harness's permission questions.

Layers: **rule** (pure function, table), **process** (a real child process: a
stand-in `nanocua mcp` shell script), **RPC** (the engine's scoped surfaces),
**UI tree** (nanoui `ui.Tester` on made-up chats), **scene** (`zig build snap`),
**script** (shell, run by hand and in CI).

## Gate: what asks, what is allowed (crates/engine/src/computer_use.rs)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CU-1 | Calls each of nanocua's tools, and `run_shell`, `Click`, `list_apps ` | 3 see, 7 act, by name; the rest refused "Not a computer-use tool." | rule | `each_tool_sees_or_acts_by_its_name_and_unknown_ones_are_refused` |
| CU-2 | Calls any tool with computer use off, or off macOS, even one granted | Refused, saying where the switch is / that it's macOS only | rule | `off_or_not_macos_refuses_every_call_even_a_granted_one` |
| CU-3 | An agent clicks, types, presses, scrolls, moves, sets, opens in Notes; the user picks Allow once | Allowed once; nothing remembered; the next call asks again | rule | `acting_always_asks_and_allow_once_remembers_nothing` |
| CU-4 | The user picks "Always allow in Notes in this chat" | Any action and reading in Notes, any spelling, no question; Safari still asks | rule | `always_allow_covers_that_app_in_that_chat_only` |
| CU-5 | The user lets the agent read Notes in this chat | Screenshot of Notes allowed; every action in Notes still asks | rule | `reading_an_app_never_lets_the_agent_act_in_it` |
| CU-6 | The agent lists open apps; the user allows it in this chat | Listing no longer asks; reading Notes still does | rule | `seeing_which_apps_are_open_is_asked_once_per_chat` |
| CU-7 | `whole_screen: true`, or no app known (blank name, pid only) | Asks every time, only Allow once / Deny, even with grants | rule | `the_whole_screen_and_an_unknown_app_ask_every_time_and_cant_be_remembered` |
| CU-8 | The user denies, dismisses, answers nothing, or an answer from another app's question or with wrong case arrives | Refused "The user denied this…"; nothing remembered | rule | `deny_no_answer_or_a_foreign_label_refuses_and_remembers_nothing` |
| CU-9 | A question is raised | `requires_human_ui`, id `permission:…`, header "Computer use"; names the app and the typed text (cut short), the pointer for whole screen, "last" for an unknown app | rule | `the_question_is_for_a_person_and_says_what_and_where` |
| CU-10 | Chat A always allows Notes; chat B clicks in Notes and is denied | B is asked and refused; A is not asked again; only A shows as acting | rule | `grants_and_activity_belong_to_their_chat` |
| CU-11 | No live turn to ask in, no answer within the time, or off | Refused with the reason; nothing shows as acting; off never asks | rule | `no_one_to_ask_or_no_answer_refuses_with_the_reason` |
| CU-12 | Reads, then acts; time passes; the turn ends; Stop | Reading doesn't show; acting shows for 15 s; a turn end hides it and keeps grants; Stop hides it and forgets grants | rule | `only_acting_shows_and_it_fades_stop_forgets_and_a_turn_end_hides` |
| CU-13 | Activity at different times, a clock that went back | Shown for its window only | rule | `activity_is_current_for_its_window_only` |

## Who may switch it (crates/engine/src/rpc.rs, registry.rs)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CU-20 | An agent, with the MCP token, calls the gate, then tries Set/Get/Watch/Stop | The gate is allowed; the rest "not permitted" | RPC | `agents_ask_the_computer_use_gate_but_cant_switch_it` |
| CU-21 | Another device, over the relay, tries Set, the gate, Stop, Watch | "not forwardable" | RPC | same |
| CU-22 | Fresh install; turns it off; restarts; turns it on; an older prefs file | On; off; still off; on; on | rule | `computer_use_is_on_until_turned_off_and_stays_off_across_a_restart` |

## Which agents get Harness's set (crates/harness/src/computer_use.rs, acp, claude)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CU-30 | Platform × switch | Only macOS with the switch on offers anything | rule | `only_macos_with_computer_use_on_offers_anything` |
| CU-31 | An agent that already has nanocua by its own route | Harness adds nothing (one set); off still wins | rule | `an_agent_with_its_own_nanocua_gets_no_second_set` |
| CU-32 | Each agent kind | graff and Claude Code take Harness's servers; no other | rule | `graff_and_claude_take_harness_servers_and_nothing_else_does` |
| CU-33 | Config entries named `nanocua`, running `nanocua mcp`, `nanocua ctl`, a lookalike path, a URL | Only the first two count as nanocua | rule | `nanocua_is_known_by_name_or_by_the_program_it_runs`, `a_config_has_nanocua_only_in_its_servers` |
| CU-34 | Claude's user config (top level / this project / another project), the project's `.mcp.json` | Its own route found where Claude reads it | rule | `claude_has_its_own_from_user_project_or_mcp_json` |
| CU-35 | nanocua.app in `~/Applications` or `/Applications` (temp dirs) | graff has its own route | rule | `graff_has_its_own_when_the_app_is_where_graff_looks` |
| CU-36 | The ACP entry and Claude's `--mcp-config` | `harness mcp computer`, the chat, the port; the token only in the ACP env, never in argv | rule | `the_acp_entry_runs_harness_mcp_computer_for_the_chat`, `claudes_config_names_nanocua_and_carries_no_token` |
| CU-37 | A graff run with computer use on/off, own route or not, macOS or not; other ACP agents | `harness` + `nanocua` only on macOS, on, without its own | rule | `graff_is_offered_harness_computer_use_only_when_it_has_none_of_its_own` |
| CU-38 | A Claude run, likewise; a title run; no `harness` CLI | `--mcp-config` only when it applies; never the token | rule | `claude_gets_harness_computer_use_only_on_macos_when_on_and_without_its_own` |

## The MCP server (apps/nano/src/mcp/computer*.zig)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CU-40 | Platform × switch, and `HARNESS_COMPUTER_USE` values | Listed on macOS while on; only "1" is on | rule | `computer use: listed on macOS while on, nowhere else` |
| CU-41 | Levels of each tool | 3 see, 7 act | rule | `computer use: three tools see, seven act` |
| CU-42 | tools/list | nanocua's 10 tools with schemas; read-only hints match; `get_ui_tree` takes `include_frames`, `interactive_only`, `format`; nothing when off or not macOS | rule | `computer use: the list is nanocua's tools, text first, or nothing` |
| CU-43 | The vendored nanocua's tool enum | Same names, same count | rule | `computer use: the tool names are the vendored nanocua's` |
| CU-44 | Which app a call is about: name, app, last read, pid only, blank, non-string | As named; pid-only and blank are unknown | rule | `computer use: the app a call is about` |
| CU-45 | Arguments to nanocua | The approved app pinned when implicit; `include_frames`/`format` passed through | rule | `computer use: nanocua gets the approved app and no Harness-only arguments` |
| CU-46 | Tree first lines, including non-ASCII names | The app's name, or none | rule | `computer use: the app is read off the tree's first line` |
| CU-47 | nanocua says Accessibility or Screen Recording is missing | The reply names System Settings › Privacy & Security and the pane | rule | `computer use: a withheld permission says where to grant it`, `computer use: a missing macOS permission comes back with where to grant it` |
| CU-48 | The gate refuses, the engine is unreachable, the tool is unknown | Never reaches nanocua; says why | rule | `computer use: a refused call never reaches nanocua and says why` |
| CU-49 | Reads Notes (frontmost), clicks without an app, opens Calculator, types, a refused open | Asks about and acts in the app last read or opened; a refused open moves nothing | rule | `computer use: the app read last is the one asked about and acted in` |
| CU-50 | `include_frames`/`format`, whole screen | Passed to nanocua, reply untouched; whole screen reaches the gate | rule | `computer use: frames and format are nanocua's to apply, and whole_screen reaches the gate` |
| CU-51 | Calls a stand-in `nanocua mcp`: an action, a failure, one during which it quits, one after | One handshake per start; arguments and image blocks carried; the interrupted action fails (never sent twice); the next starts it again | process | `computer use: calls go to a nanocua stand-in, one handshake per start` (amended in implementation: the stand-in first quit *after* answering, which made the next call race a dying process) |
| CU-52 | No nanocua.app; one that exits at once | Says it isn't installed / stopped answering | process | `computer use: no nanocua, or one that dies at once, is an error that says so` |
| CU-53 | Where nanocua is found | Override, `~/Applications`, `/Applications`, else none (temp dirs only) | rule | `computer use: nanocua is found where Harness puts it, or where it is told` |
| CU-54 | The gate over the engine; a denial, an engine error, a malformed reply, no chat | The request names chat, tool, app, whole screen, text; all but `allowed: true` refuse; no chat refuses without a call | rule | `computer use: the gate asks the engine for this chat, and a failure is a no` |
| CU-55 | initialize, tools/list on/off, ping, an unknown method | Server named `nanocua`; list only while on | rule | `computer use server: a handshake as nanocua, the list only while on` |
| CU-56 | tools/call while off or not macOS; while on; without params | Off refuses before gate and nanocua; on passes content through | rule | `computer use server: off refuses every call before anyone is asked` |
| CU-57 | `harness mcp computer`, `mcp rooms`, extra arguments | A command; the rest refused | rule | `cli_main parses subcommands, flags, and unexpected arguments` |

## Delivery (crates/harness/src/nanocua_bundle.rs, graff_bundle.rs, scripts)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CU-60 | The engine runs from `Harness.app/Contents/MacOS/…` or elsewhere | Resources found only inside a bundle | rule | `the_bundle_is_found_from_the_running_program` |
| CU-61 | Starts with computer use off/on; same version installed; the release it came after; a newer release; a dev build | Off: nothing. On: installs; same: untouched; older gives way; newer stays; dev: nothing | rule | `the_engine_seeds_its_copy_only_when_on_and_never_over_a_newer_one` |
| CU-62 | A graff update, current or not, beta or stable, with nanocua in its tarball | `~/Applications` untouched; a current graff isn't fetched again for nanocua | rule | `a_current_graff_is_current_whether_or_not_nanocua_is_there`, `graff_updates_leave_applications_alone_on_either_channel` |
| CU-63 | Re-vendors the pin twice; edits a vendored file; checks against upstream | Same bytes; `--check` fails naming the hash; `--check --upstream` passes | script | `scripts/vendor-nanocua.sh --check --upstream` (Attribution workflow) |
| CU-64 | Builds nanocua.app here | Info.plist equals the shipped one's but the version; bundle id guarded; team checked against the bundled graff when signing | script | `scripts/build-nanocua.sh` |

## Desktop (apps/nano/src/tests_ui_computer_use.zig, scenes)

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CU-70 | Platforms | The switch only on macOS | rule | `computer use: the switch is a Mac's alone` |
| CU-71 | An indication for a chat, an unknown chat, no app, a long title | "<chat> is using <app>"; cut to fit, valid UTF-8 | rule | `computer use: the indication names the chat and the app` |
| CU-72 | Opens Settings › MCP servers; turns it off; on again | Loads once; sends `SetComputerUse`; the caption says the engine's state | UI tree | `computer use: Settings › MCP servers switches it, and the words follow the state` |
| CU-73 | Turning it off fails | The error shows; the old state and caption stay | UI tree | `computer use: a failed switch says so and keeps the old state` |
| CU-74 | An agent acts in Notes from Alpha; the user opens Beta; presses Stop | Shown over the composer in both chats; Stop sends `ComputerUseStop` and an interrupt for Alpha, and hides it at once | UI tree | `computer use: an agent acting shows over the composer in every chat, and Stop stops it` |
| CU-75 | Nothing acting; an unknown chat acting; a malformed reply | Nothing; "A chat is using an app"; nothing | UI tree | `computer use: nothing acting, nothing shown; reading isn't acting` |
| CU-76 | The setting, a question and the indication, window and fullscreen, light and dark | Pictures | scene | `scenes/computer-use-*.json` |

## Breaker: mutation survivors and attack findings

Rows marked **fixed** are defects the attack pass found: each test failed on
the implementation as first committed and passes with the fix that follows it.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CU-80 | A gate question in a live turn is answered by the agent, then by the person addressed to another question | The agent is refused; the foreign answer is a Deny; nothing remembered | RPC (integration) | `computer_use_gate_takes_only_a_persons_answer_to_its_own_question` |
| CU-81 | A turn starts with the switch on; the switch is turned off; a turn starts; the agent asks | The first turn is offered computer use, the second isn't; the RPC refuses with the off message, asking no one | RPC (integration) | `computer_use_gate_reads_the_switch_and_runs_are_told_it` |
| CU-82 | An agent acts after "Always allow"; its turn ends | Shown as acting, then hidden within 3 s (not by the 15 s fade); the grant stays | RPC (integration) | `computer_use_turn_end_hides_the_indication_and_keeps_grants` |
| CU-83 | Nobody answers a question (paused clock) | Refused "didn't answer in time"; the question is withdrawn | RPC (integration) | `computer_use_question_nobody_answers_refuses_and_is_withdrawn` |
| CU-84 | An answer of Deny followed by Allow once, or by the remembering option | Deny; nothing remembered | rule | `the_first_label_is_the_answer_so_a_deny_first_is_a_deny` |
| CU-85 | Typed text of 80 and 81 characters; text with a newline and a tab | 80 shown whole, 81 cut with "…"; one line | rule | `typed_text_shows_whole_up_to_its_limit_and_on_one_line` |
| CU-86 | Typed text and an app name carrying U+2028/U+2029, a right-to-left override, isolates, a newline | None of them reach the question or its options. **Fixed** (was: `cut` blanks only C0/C1 controls, and the remembering option uses the raw app name) | rule | `what_the_agent_types_or_names_cant_rearrange_the_question` |
| CU-87 | An app name of 10,000 characters | Every option under 200 characters, as the question is. **Fixed** (was: the option carries the whole name) | rule | `a_huge_app_name_is_cut_in_the_options_too` |
| CU-88 | `backendArgs` for a call by pid with an approved app | No name pinned beside the pid | rule | `computer use: a pid is the agent naming its app, so nothing is pinned over it` |
| CU-89 | Reads Synthetic Notes; `open_app` fails (no such app); presses a key | Asked about and pinned to Synthetic Notes | rule | `computer use: a failed open leaves the app acted in where it was` |
| CU-90 | `click`/`type_text`/`get_ui_tree` with `app: "Synthetic Notes"` and another app's `pid` | Asked about no app, or nanocua isn't sent the pid. **Fixed** (was: asked about (or allowed by a grant for) Notes, while nanocua's `namedPid` takes the pid first and acts in the other app) | rule | `computer use: a call naming both an app and a pid is asked about the app nanocua acts in` |
| CU-91 | Reads Synthetic Terminal; `set_value` ref 3 with `app: "Synthetic Notes"`; opens Notes; clicks ref 3 | Asked about Terminal (or no app). **Fixed** (was: asked about Notes, while nanocua presses or sets Terminal's element (a ref is the last tree's; `set_value` ignores app and pid)) | rule | `computer use: a ref is asked about the app whose tree it came from` |
| CU-92 | graff run on a Mac, nanocua.app in a temp `HOME/Applications` (own process, named `harness`) | `harness` only; without it, `harness,nanocua` | rule (process) | `graff_with_nanocua_where_it_looks_gets_no_second_set` |
| CU-93 | Claude turn and title run against a stand-in `claude` (own process): nothing of its own; nanocua in the project's `.mcp.json`; in `CLAUDE_CONFIG_DIR/.claude.json` | Turn: one `--mcp-config` naming nanocua; title: only `{"mcpServers":{}}`; its own: none | rule (process) | `claude_offers_harness_nanocua_only_to_turns_without_their_own` |
| CU-94 | Turns computer use off while a question waits, then answers "Always allow" | Refused, nothing remembered. **Fixed** (was: the gate read the switch only before asking, so the call goes through and the grant is kept for when it's on again) | RPC (integration) | `computer_use_turned_off_while_a_question_waits_lets_nothing_through` |
| CU-95 | `press_key` with `keys: "enter"` and `text: "cmd+q"`; `set_value` with `value` and `text` | The question shows what nanocua will press or set. **Fixed** (was: nanocua takes `text` before `keys`/`value`, the question shows `keys`/`value`) | rule | `computer use: the question shows the keys pressed and the value set, not a decoy` |

Re-run: the commands at the top of the breaker's report, plus
`cargo test -p harness-engine --test computer_use_gate` and the adapter filters
`graff_with_nanocua claude_offers_harness`.

### Mutation result

50 mutants tried (25 in the engine: gate, RPC, sessions, registry; 10 in the
offer rule and drivers; 15 in the MCP server, backend and desktop switch).
36 were killed by the implementer's tests; 13 of the 14 survivors are killed by
CU-80 to CU-85, CU-88, CU-89, CU-92 and CU-93; one is equivalent:

- `app_key` without `.filter(|a| !a.is_empty())` (a blank name gets the key
  `""`): equivalent. Grants are inserted only in `answer`, only after the person
  picked the prompt's remembering option, and `remember` is `None` whenever
  `app_name` is blank (it filters blanks itself), so `""` is never inserted and
  `contains("")` is false in both versions for every input.

How each was fixed: CU-86 and CU-87, `cut` also blanks line and paragraph
separators and bidirectional marks, embeddings, overrides and isolates, and the
remembering option carries the cut name (the grant keeps the whole one).
CU-90, a call with a `pid` names no app (asked every time, nothing pinned).
CU-91, a call by `ref`, and every `set_value`, is about the app whose tree was
read last on this connection (unnamed if that tree's app couldn't be read).
CU-94, the gate reads the switch again once the person answers, and turning
computer use off forgets every grant. CU-95, the question shows `text`, else
`keys`, else `value`, the order nanocua acts on them.

### Found, without a test, and why

- An agent passing another chat's id: the `nanocua` server takes its chat from
  `HARNESS_CHAT_ID`, never from tool arguments, so a call can't name another
  chat. At the RPC, though, the MCP token isn't bound to a chat (for any method),
  so anything holding it can ask the gate for any chat: use that chat's grants
  or put a question in front of the person there. A test would have to choose
  the binding (per-chat tokens, or a run check), a design decision.
- nanocua answering a call with a line Harness can't parse, then staying alive:
  `awaitReply` skips it and waits with no deadline, so `harness mcp computer`
  blocks and every later call queues behind it. A test would hang rather than
  fail until a deadline is chosen.
- Typed text over 80 characters is shown cut: the person approves a prefix.
  The ellipsis says so; whether that's enough is a design call.

## Not tested here, and why

- Driving a real app on a real Mac: the tests must not move the pointer,
  capture windows or raise macOS permission prompts on the machine running them.
- A Developer ID–signed build: signing needs the release identity, which only
  the release workflow has.
