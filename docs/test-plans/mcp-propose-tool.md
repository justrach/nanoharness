# Test plan: an agent proposes an MCP server, a person adds it (slice 2)

The owner asked to "make the MCP menu better so we can just add things,
and make it a tool that we can let the various harnesses add it to itself
too". Slice 1 (`docs/test-plans/mcp-add-server.md`, pull request #354)
lets a person add and remove a server in Settings › MCP servers. Slice 2
gives an agent a tool on Harness's own tool server (`harness mcp`):

- **`propose_mcp_server`** takes the same kind of text a person pastes
  (a URL, a command line or JSON) and optionally a name, a scope (this
  project or all projects) and a short reason.
- The engine reads it with slice 1's parser and asks the person, in that
  agent's own chat, with a **human-only question** whose card shows the
  same masked preview Settings shows, both notes in Settings' words and
  the agent's reason in its own block, labelled as the agent's words.
  Add <name> / Don't add.
- **Only the person's Add in this computer's app adds**, through slice 1's
  write. An agent, any MCP-scoped token, another device, or any automatic
  answer can't. A refused proposal returns the parser's words with no
  question; declined, timed out and withdrawn proposals say so; an added
  one says what was saved, where, how each server is doing, and that its
  tools reach the agent once it connects, from its next step.

Slice 3 (not here) gives `harness mcp` and the server list to the agents
other than graff.

## What the existing machinery gives, and what it doesn't

Line numbers are this branch's base, `3dc651d0`.

- **Raising a question while a turn runs.** Only a harness raises one,
  through `RunControls::request_input` (`crates/harness/src/lib.rs:95`).
  The engine's bridge mints the request id, parks the resolver in the
  run's `pending_inputs` and sends `AgentEvent::InputRequested` on the
  run's `engine_tx` (`crates/engine/src/sessions.rs:858-893`); an
  `InputRequested` whose id no resolver knows is dropped
  (`sessions.rs:4214-4227`). Both handles are on the run handle and
  already used by `respond_input` (`sessions.rs:1229-1231`), so the engine
  can raise a question for a tool call the same way. No new mechanism.
- **The tool call can wait.** The engine handler awaits the answer. The
  tool server's unary call gives up after 90 s
  (`apps/nano/src/mcp/engine_link.zig:101`, `:409-414`) and redials and
  resends once when the connection drops (`engine_link.zig:410-446`), so
  `ProposeMcpServer` needs its own deadline (P1) and a call id the engine
  dedupes (P8), as `ShowImage` already does with its `id`.
- **Endings.** A turn's `Done` answers every parked question with nothing
  (`sessions.rs:4808-4820`), so does a run interrupt
  (`sessions.rs:1155-1159`), and a parked run answers a question raised
  after its turn with nothing (`sessions.rs:4383-4392`). An empty answer
  must never mean Add. Questions live in memory: after a restart the
  question part stays open in the doc, and an answer to it takes the
  "orphan" path, which sends the answer to the agent as a new turn
  (`crates/engine/src/doc_host.rs:6118-6190`). Branch drift shows how an
  engine-owned question routes its own answers first, by request-id prefix
  (`doc_host.rs:6063-6082`, `crates/engine/src/doc_host_branch_drift.rs:17`).
- **The human-only gate.** `requires_human_ui` makes
  `is_human_approval_question` true (`crates/proto/src/agent.rs:880-906`);
  `respond_input` refuses an agent's answer (`sessions.rs:1236-1245`), so
  does the orphan path (`doc_host.rs:6152-6160`); the MCP token forces
  `fromAgent` on every `respondInput` it queues
  (`crates/engine/src/rpc.rs:5490-5493`), and the tool refuses before
  sending (`apps/nano/src/mcp/tools.zig:1236-1245`, `:1272-1277`).
  What it does **not** cover, each checked by running it:
  1. **Another device.** A person's answer from another device isn't an
     agent's: with remote control on (or that device approved,
     `doc_host.rs:5531-5583`), another device's `respondInput` to a
     `requires_human_ui` question is **Applied**. Slice 2 needs its own
     rule (P2).
  2. **Cancel question stops the turn.** The token may queue
     `dismissInput` (`rpc.rs:5504`), and a dismissal interrupts the whole
     run (`sessions.rs:1259-1276`). For a proposal it must only decline
     (P4).
  3. **The admin token is a file** (`crates/engine/src/lib.rs:1384`,
     `ipc-token-<port>` in the data folder). A process running as the
     person with read access there can call the engine as the app. This
     bounds every human-only question, not just this one; out of scope.
- **Automatic answers.** ACP permission auto-accept answers graff's own
  `session/request_permission` on the ACP wire
  (`crates/harness/src/acp/mod.rs:3555-3567`); it never sees an
  engine-raised question. Autonomy only rewrites the run request
  (`sessions.rs:546`, `:642`). Every engine path that answers by itself
  answers with nothing (above). No path answers with a label.
- **A parked run keeps its agent.** graff is steerable, so its run parks
  between turns and keeps its process (and its MCP connections) for up to
  30 minutes (`sessions.rs:3245-3256`); `RuntimeConfig`
  (`sessions.rs:80-89`) has no MCP config in it. Checked: after a turn
  ends, the person's next message goes to the same parked run (`run()`
  called once). See "What graff does" for why that is fine.
- **The chat isn't bound to the token.** The MCP token is one per engine
  (`sessions.rs:357`, `:906`; `lib.rs:1279`); the chat comes from
  `HARNESS_CHAT_ID` in `harness mcp`'s environment
  (`acp/mod.rs:614-634`). An agent with a shell can name any chat on this
  device (as with `ShowImage` today). The proposal still lands in front
  of the person in that chat and still needs their Add.

### What graff does (Q2 and Q4, read from its source)

Read with `gh api` from `justrach/codegraff` at `main` `cc3a90f`
(release `v0.302.74.92`; the graff on this machine is `0.302.74.88`).
Not run end to end: that needs a signed-in provider.

- **No deadline on a tool call over stdio.** `harness mcp` is a stdio
  server to graff (`crates/harness/src/acp/mod.rs:614-634`). graff waits
  for a stdio `tools/call` reply until it comes or the turn is cancelled:
  `src/mcp_wait.zig:1-8` and `:63-86` (`awaitStdio` races the read only
  against the cancel flag; last changed in `f6f1292`), and
  `src/mcp_rpc.zig:84-86` says so ("NO deadline. That is fine for a live
  tool call"). The only bounded stdio waits are the handshake (15 s,
  `mcp_rpc.zig:90`) and the discovery probe (5 s, `mcp_rpc.zig:317`).
  A `tool_timeout` exists only for graff's Claude Code wrapper
  (`src/claude_agent_wire.zig`). So the 10-minute wait (P1) is under
  graff's own limit, which is none; the vector's `waitMs` stays 600000
  (MP-V1 pins the engine's constant to it). Unverified: graff's ACP layer
  adding a deadline of its own (none found).
- **graff picks up new servers by itself, before its next model request.**
  `src/mcp_pages.zig:180-188` (`beforeRequest`, last changed `c20032f`)
  calls `mcp_watch.poll` before every model request; `src/mcp_watch.zig:1-7`
  and `:70-97` (`c546285`) re-read the project `.mcp.json` and the user
  config when either file changed, start every server whose name is new
  (not disabled), and give their handshakes 8 s, a slower one joining on a
  later request. The watcher is armed when graff connected its configured
  servers at start (`src/session_start.zig:508`, `:542`), which `--yolo`
  does, and Harness starts graff with `acp --yolo`
  (`crates/harness/src/acp/mod.rs:514`). So an added server reaches the
  agent at its next model request, inside the same turn: no restart is
  needed, and P9 restarts nothing (MP-E19). The tool says "from your next
  step", not "next turn" (MZ-4). Two limits: the project file graff
  watches is `.mcp.json` in graff's working folder (Q6), and other agents
  (slice 3) may not do this.

## The card (Q1)

The existing panel (`apps/nano/src/view_question.zig`) can only show the
preview as Markdown in `question` (the Before images): it has a free-text
answer (`:210`), Cancel question and Escape dismiss and so stop the turn
(`:239`, `:277`), its option rows are 13.5 pt (`:186`) and its buttons
about 28 pt (`:295-296`), digit keys pick and auto-submit (checked: `1`
answers Add today, MU-P4), and the transcript chip prints the Markdown
source (`**notes-mcp**`). The desktop reads only `id`, `header`,
`question`, `options`, `multiSelect`, `multiline`, `prefill`
(`apps/nano/src/transcript.zig:22-29`, `:552-575`).

So (O1) the question gets a new **optional** field, `mcpProposal`
(`protocol/desktop/mcp-propose.json` `card.question`):
`{ scope, savedTo, servers, notes, reason? }`, Settings' preview entries
(`McpServerPreview`) without a `previewId`. When it is present the desktop
draws a proposal variant of the question panel:

- the preview with slice 1's own drawing (`view_settings_mcp_add.zig`
  `previewBlock`, factored so both use one copy: the name and transport,
  the command line or URL, "Env: … · values hidden", "Headers: … · values
  hidden", "Saves to …", the two notes with their glyphs);
- the reason in its own block under "In the agent's words", drawn as plain
  text (Markdown in it stays literal);
- no free-text answer; exactly two actions, kit controls, one primary:
  **Add <name>** (**Add N servers** for several) and **Don't add**;
- Escape means Don't add; there is no separate close control (Don't add
  is the close); digit keys and Return do nothing; nothing answers by
  itself;
- 32 pt targets; type 11, 12 or 13 pt, regular or medium;
- the transcript row's chip shows plain words, never Markdown source.

Every other question keeps today's panel: the variant keys on the field,
not on the header or the request id (MU-P7).

Older readers ignore the field and still have the P5 words in `question`:
serde drops unknown fields (`UserInputQuestion` has no
`deny_unknown_fields`, `crates/proto/src/agent.rs:878-893`, MP-V3), the
desktop's parser reads named keys only (`transcript.zig:552-575`), and the
iOS app decodes questions with synthesized `Codable`
(`apps/ios/Harness/Models/Entities.swift:258-268`), which ignores unknown
keys. The iOS app has no `requiresHumanUi` either, so a phone shows Add and
Don't add as an ordinary question and the host refuses the answer (P2).
Not tested here (no iOS run in this slice); a follow-up should show
"Answer this on your computer" there.

## Shape

| Piece | Where | What |
|---|---|---|
| Wire types, words, pure rules | `crates/proto/src/mcp_propose.rs` | `McpProposalReply` (`added`, `declined`, `timedOut`, `withdrawn`, `failed`, `refused`), `McpProposalServer { name, state }`, `McpProposalProblem { code, message }`, `codes`, `REQUEST_PREFIX`, `HEADER`, `ADD_LABEL`, `DECLINE_LABEL`, `REASON_MAX_CHARS`, `CLOSES_BEFORE_PAUSE`, `WAIT_MS`; `clean_reason`, `proposal_key` |
| The question's card field | `crates/proto/src/agent.rs` (`UserInputQuestion`), not added | `mcpProposal`, optional; the implementer adds it (every struct literal of `UserInputQuestion` gains `mcp_proposal: None`) |
| Shared vector | `protocol/desktop/mcp-propose.json` | the words, the requests the tool sends, the reason cases, the replies and the tool result each becomes, the card's question and what it draws |
| RPC | `crates/rpc/src/lib.rs` | `ProposeMcpServer { chatId, id, text, name?, scope?, reason?, waitMs? }` → `McpProposalReply` |
| Engine | not written (the implementer's) | raise the question in the live run, route its answers and dismissals by prefix in the host, refuse a proposal dismissal on the token, write through `mcp_servers::add`'s write, the limits |
| Tool | `apps/nano/src/mcp/tools.zig`, `protocol/mcp-tools.json` | `propose_mcp_server`; `engine_link.callTimeoutMs` |
| Card | `apps/nano/src/view_question.zig`, `view_settings_mcp_add.zig`, `transcript.zig` | the proposal variant; the shared preview drawing |

Stubs committed with the tests: the method constant only (no handler, and
not on the token's allowlist, so every engine test fails at "not
permitted"); `clean_reason` returns the text as given; `proposal_key`
returns an empty string; `callTimeoutMs` returns 90 s for every method;
the catalog has no `propose_mcp_server`; no `mcpProposal` field and no
card (the UI tests fail on the controls and words they look for). The wire
types and constants are written in full (MP-V1 to MP-V3 are guards, as
slice 1's MA-7).

## Decisions

E1 to E4 and O1 to O6 are the orchestrator's ordinary defaults, not the
owner's words; P1 onwards are the test author's. A reviewer can overturn
any of them; each names the tests that pin it. **The owner should look at
O1 and O3.**

- **E1. Propose, never add.** No tool lets an agent add, enable, disable
  or remove a server. `PreviewMcpServer`, `AddMcpServer` and
  `RemoveMcpServer` stay off the token's allowlist; `ProposeMcpServer` is
  on it and only raises a question; approval reuses the human-only
  question (MR-2, MP-E3).
- **E2. Same parser, same preview, same write.** Nothing parses in Zig;
  the tool builds the request and words the reply (MP-E1, MP-E2, MP-E14).
- **E3. In the shared catalog**, so every agent given `harness mcp` sees
  it (graff today) (MZ-1).
- **E4. No remove tool, no "list my servers' config" tool.**
- **O1 (owner, please look). A structured card**, as "The card" above:
  an optional `mcpProposal` field and a proposal variant of the question
  panel; today's card is not acceptable for this (MP-E1, MP-V3, MU-P1 to
  MU-P7, MS-P1).
- **O2. Keep the blocking call**, its wait under the caller's own
  tool-call timeout. graff has none on stdio (above), so 10 minutes stays
  (P1). When the wait runs out the question is closed and the agent is
  told the person didn't answer and not to propose it again unless they
  ask (MP-E7, MZ-4).
- **O3 (owner, please look). Another device can't answer a proposal in
  this slice.** This is the conservative choice: the person's answer from
  their own approved phone is refused too. Allowing an approved device is
  a follow-up for the owner (P2, MP-E4). The same gap exists for every
  other human-only question today (another device's `respondInput` to a
  `requires_human_ui` question is Applied); it is not fixed here and has
  been raised with the owner separately.
- **O4. Restart only this chat's agent, and only if needed.** graff
  joins new servers by itself before its next model request (above), so
  nothing is restarted (P9, MP-E19).
- **O5. The repeat rule (P7) stands.**
- **O6. A chat in its own worktree saves where its agent runs.** (Q6,
  the orchestrator's default, reviewer-overturnable.) A project-level
  proposal is saved to the folder the proposing chat's agent works in (the
  chat's working folder, which is where graff watches `.mcp.json`), not the
  project's main folder: saving there would tell the agent "saved" while
  its tools never arrive. The card's "Saves to <path>" line shows exactly
  that path, and when that folder is a worktree other than the project's
  main folder, the card and the `question` words add "This chat works in
  its own worktree; the server is saved there, not in the project's main
  folder." (`worktreeNote`), and `mcpProposal` carries `inWorktree: true`
  (absent otherwise, so MP-E1's shape is unchanged) (MP-E20, MU-P9,
  MU-P10, MP-V1).
- **P1. The call waits for the person**, up to 10 minutes
  (`WAIT_MS`); `waitMs` may only shorten it (tests use it). The tool
  server's deadline for this one method outlasts that (MZ-5, MP-E7).
- **P2. Only a person's answer in this computer's app counts.** Proposal
  questions carry the request-id prefix `mcp-proposal-`; the host routes
  their answers and dismissals before the generic path (as branch drift
  does). An agent's answer is refused in the existing words; another
  device's answer or dismissal (doc-synced or relayed, remote control on
  or not) is refused with "An MCP server can only be added from Harness on
  the computer the agent runs on. Answer it there." (MP-E3, MP-E4).
- **P3. Only exactly `["Add"]`, for that question's id, adds.** A typed
  answer, another spelling, extra labels or an empty answer declines
  (MP-E6).
- **P4. Don't add, Cancel and Escape decline without stopping the turn**
  (MP-E5, MU-P5).
- **P5. The question's `question` text carries the whole preview in
  words** (name, command and arguments or URL, setting and header names,
  "value hidden", where it is saved, both notes in Settings' words), and
  its last line is the agent's reason after "In the agent's words:": the
  fallback every client without the card shows (MP-E1, MP-E15, MP-V3).
- **P6. The reason is one plain line of at most 280 characters**: control
  characters become a space, format characters (bidi overrides and
  isolates, zero-width marks, BOM) go, runs of spaces become one, trimmed;
  blank is none; longer is refused (MP-R1, MP-E14). Markdown in it stays
  literal: the engine escapes it in `question`, the card draws it as text
  (MU-P2).
- **P7. The repeat rule.** A proposal is known by what it would run or
  reach (each server's config entry, hashed, order-free), not its name,
  spelling or scope. One that ends in the person's no (Don't add, Cancel)
  or a timeout isn't raised again in that chat; three such ends pause all
  proposals in that chat. **Changed after the breaker (ruling 3, the
  orchestrator's ordinary default, reviewer-overturnable):** a proposal
  that ended because the agent's call went away (the grace ran out), the
  turn was stopped or the turn ended counts neither against the server nor
  toward the pause; before, every end without an add counted (IM-4).
  Both lift when **the person sends or queues a message in that chat**;
  another agent's message doesn't count. In memory, per engine; a restart
  clears it (MP-R2, MP-E12, MP-E13).
- **P8. One open proposal per chat.** Another is refused at once; the
  same call resent with the same `id` (the tool server's reconnect retry)
  joins the open one (MP-E11).
- **P9. No restart after an add.** graff joins the new server before its
  next model request; the turn goes on and the next message goes to the
  same run (MP-E19). If a later agent (slice 3) doesn't do this, it is
  that agent's runtime to replace, for that chat only.
- **P10. Where it is saved comes from the chat.** No scope: the chat's
  project if it has one, else all projects; `project` in a chat with no
  project is refused in Settings' words. The folder is the chat's
  working folder (its project's, or its worktree's, O6); `cwd`,
  `previewId` and `targetDeviceId` are unknown fields (MP-E14, MP-E15,
  MP-E20).
- **P11. Only while the agent's turn runs, in a chat on this device**
  (MP-E16).
- **P12. A proposal never outlives its wait.** Timeout, stop, the turn
  ending, the call going away, or a restart close the question and add
  nothing; a late Add is refused with "This proposal is no longer open,
  so nothing was added." and is never sent to the agent as a new turn
  (MP-E7 to MP-E10).
- **P13. The agent hears names and states only.** `added` carries each
  server's name and state; `failed` carries slice 1's masked words;
  `refused` and `failed` are tool errors, the rest are results (MZ-4,
  MP-E17).
- **P14. Chat-only and not read-only.** Not offered from a terminal
  (there is nobody to ask) and without `readOnlyHint` (it can end in a
  write) (MZ-1).
- **P15. An agent can't dismiss a proposal.** The token refuses
  `dismissInput` for a request id with the proposal prefix ("… not
  permitted on MCP token"); `dismissInput` on any other question is
  unchanged. A dismissal closes the person's question and would stop the
  turn; an agent that no longer wants its proposal waits for the answer
  or the timeout (MR-2, MP-E3).
- For the implementer, not pinned by a test: keep a proposal's drafts
  apart from Settings' 16 `PendingAdds`, so Settings can't confirm one
  and its eviction can't drop an open one.

## Threats

- **A malicious command with a persuasive reason.** The person sees the
  exact command and arguments, the `runs_command` note in Settings'
  words, and the reason labelled as the agent's on its own last line, one
  line, no control or format characters (MP-E1, MP-R1). Nothing runs
  before Add (MP-E1). Shell syntax and `claude mcp add …` are refused by
  the parser (MP-E14).
- **Prompt injection telling the agent to propose one.** The same card
  stands between the text and the person; the repeat rule and the pause
  stop an injected loop from re-asking (MP-E12, MP-E13).
- **Flooding the person.** One open per chat (MP-E11); a server not added
  isn't raised again (MP-E12); three ends without an add pause the chat
  (MP-E13); 64 KB / 32 servers still hold (MP-E14). Proposals in other
  chats each need that chat's own running turn (MP-E16).
- **An agent answering its own question**: `respond_to_input` from its
  own chat, another chat, a room, a forced `fromAgent: false`, or
  `dismiss_input` (MP-E3, MR-2); another device, answering or dismissing
  (MP-E4); an automatic empty answer (MP-E7, MP-E8, MP-E16); a typed
  answer (MP-E6); a digit key, Return or time passing on the card
  (MU-P4). The admin-token file is a known limit of every human-only
  question (above), out of scope.
- **Secrets.** Not in the question, its JSON or `Debug` (MP-E1), the
  transcript, the journal, the reply, a failure's words, or any file
  under the engine's data folder (MP-E17); not in the tool's result
  (MZ-4); not in the repeat rule's key (MP-R2). Not tested: tracing
  output (no handler logs params today; a reviewer should check the new
  one doesn't log `text`).
- **What is shown differs from what is written.** The write uses the
  drafts the engine read when it raised the question, never the agent's
  text again or anything in the answer (MP-E2, MP-E6); a name taken in
  between is not overwritten (MP-E18). Not tested: another device editing
  the question's text in the synced doc after it was raised (the written
  servers are still the held drafts; only what is shown could change).

## Collisions

- **#354 (slice 1, open; its checks pass).** This branch stacks on it. It
  adds a test beside slice 1's in `crates/engine/tests/mcp_server_config.rs`
  (slice 1's MR-1 unchanged) and a constant after `REMOVE_MCP_SERVER` in
  `crates/rpc/src/lib.rs`. It uses `mcp_servers::{preview_add, add}` and
  slice 1's words; a change to those words in #354 changes MP-E14 and
  MP-E18 too. The card reuses `previewBlock` in `view_settings_mcp_add.zig`,
  which the implementer factors out of the Settings panel.
- **#350 (open, "Follow the host's outcome for a submitted answer").** It
  changes `apps/nano/src/app_question.zig` (`submit`, `dismiss`,
  `onAnswered`, `tick`), `question_drafts.zig`, `view_composer.zig` and
  `doc_host.rs`'s answer outcomes. The card's Add and Don't add go through
  the same answer path, so whichever lands second rebases onto the other;
  with #350, a rejected answer (P2, P12) comes back with the host's words,
  which MU-P6 expects either way. #350's Cancel question rules don't apply
  to the card, which has none.
- **Draft #330 (computer use).** Not depended on. Both add to
  `McpScopedRpc` (`crates/engine/src/rpc.rs`, near 5469 and 5490-5504:
  #330 `COMPUTER_USE_REQUEST`, this `PROPOSE_MCP_SERVER` and P15's
  dismissal refusal): a small conflict. Both touch
  `apps/nano/src/mcp_server.zig` and `crates/engine/src/sessions.rs`.
  #330 also asks a human-only question for its approval card, so it has
  the same another-device gap; P2's prefix routing and its refusal should
  be shared rather than written twice, and #330's card is a second
  candidate for the structured-question surface O1 adds.

## Plan

Layers: **rule** (pure, Rust), **vector** (shared data), **engine** (a
whole `EngineCore` with a scripted agent, a fake graff and temp
folders), **refusal**, **tool** (the Zig tool over the scripted `World`
engine), **UI tree** (nanoui's Tester), **scene** (`zig build snap`).
"Guard" marks a test that passes on the base because refusal or the types
already hold.

| Id | The person or caller | Then | Layer | Test | Fails on the base because |
|---|---|---|---|---|---|
| MP-V1 | — | The words and limits both sides read are the vector's (`waitMs` 600000 included); state words are Settings' labels; needs-project words are Settings' | vector | `the_words_and_limits_are_the_ones_both_sides_read` | guard |
| MP-V2 | — | Every reply example is what the types write | vector | `the_reply_examples_are_what_the_types_write` | guard |
| MP-V3 | — | A reader without the card field reads the card question whole; its `question` holds the P5 words; no `previewId` | vector | `a_reader_without_the_card_field_reads_the_question_and_its_words` | guard |
| MP-R1 | Gives each reason in the vector: padded, blank, new lines, tabs, NUL, bidi overrides, zero-width marks, Markdown, 280 and 281 characters | Shown as the vector says; 281 refused with its words | rule, vector | `reasons_read_as_the_vectors_say` | stub returns the text as given |
| MP-R2 | Proposes the same server renamed, respaced and as JSON; different servers; two servers in either order; one with secrets | Same key for the same server, different for different, order-free, never holding the secret | rule | `a_proposal_is_known_by_what_it_would_run_not_its_name_or_spelling` | stub key is empty |
| MP-E1 | Proposes `ACME_TOKEN=… npx -y @acme/notes-mcp --api-key …` with a reason | A `mcp-proposal-` question, human-only, "Add an MCP server?", Add / Don't add; its text holds everything Settings shows for that text, both notes' words, the reason last after "In the agent's words:"; `mcpProposal` is Settings' preview (no `previewId`), the notes and the reason; no secret; files unchanged; no graff add; the call waits; Awaiting input | engine | `a_proposal_raises_a_human_only_question_with_the_settings_preview_and_writes_nothing` | not permitted on the token |
| MP-E2 | The person presses Add | One `graff mcp add -` in the project with exactly those servers on stdin; `added` with scope, savedTo, `notes-mcp: ready`; no secret; question closed; Working | engine | `the_persons_add_writes_exactly_the_previewed_servers_and_tells_the_agent` | same |
| MP-E3 | The agent answers Add through its token (with and without `fromAgent: false`), an agent's answer written as this computer's, and the token dismisses it | Each answer Rejected: "this prompt requires human approval in the Harness UI"; the dismissal refused "not permitted on MCP token"; nothing added; question open; still Awaiting input; the call waits | engine, refusal | `an_agent_cannot_approve_a_proposal_from_its_own_chat_or_another` | same |
| MP-E4 | Another device answers Add (synced into the doc, and relayed) and dismisses it, remote control on | Rejected with the other-device words; nothing added; question open | engine, refusal | `another_device_cannot_approve_a_proposal` | same (and today another device's answer to a human-only question is Applied) |
| MP-E5 | Don't add; then Cancel question on a second proposal | `declined` both times; questions close; the turn goes on (Working, one run, later text lands) | engine | `dont_add_and_cancel_question_decline_without_stopping_the_turn` | same |
| MP-E6 | Answers `add`, `Add `, Add plus a label, typed words, typed JSON, Add on another question id | Each `declined`; nothing added | engine, refusal | `only_exactly_add_adds` | same |
| MP-E7 | Nobody answers (`waitMs` 300) | `timedOut`; question closes; a late Add Rejected "no longer open"; nothing added | engine, failure | `an_unanswered_proposal_times_out_and_a_late_add_adds_nothing` | same |
| MP-E8 | The person stops the turn | `withdrawn` with "The turn was stopped…"; question closes; a late Add Rejected | engine, failure | `stopping_the_turn_withdraws_the_proposal` | same |
| MP-E9 | The agent's call goes away | Question closes; an Add Rejected "no longer open" | engine, failure | `when_the_agents_call_goes_away_the_question_closes_and_adds_nothing` | same |
| MP-E10 | The engine restarts with a proposal open | Question closed at start; an Add Rejected "no longer open"; no turn started | engine, state | `a_proposal_open_at_a_restart_adds_nothing_afterwards` | same |
| MP-E11 | A second proposal while one is open; the first resent with its id; another chat's own | Second refused `proposal_open`; the resend joins (one question, both get `added`, one graff add); the other chat asks separately | engine, refusal | `one_open_proposal_per_chat_and_a_resent_call_joins_it` | same |
| MP-E12 | Proposes a declined server again, renamed in JSON; after an agent's message; after the person's | Refused `declined_here` until the person writes; then asked | engine, state | `a_server_not_added_is_not_proposed_again_until_the_person_writes` | same |
| MP-E13 | Three proposals end without an add (Don't add, Cancel, timeout) | A fourth refused `paused_here`; after the person writes, asked | engine, state | `three_proposals_that_end_without_an_add_pause_the_chat_until_the_person_writes` | same |
| MP-E14 | Proposes shell syntax, blank, 33 servers, over 64 KB, `claude mcp add …`, a name in use, a 281-character reason; sends `cwd`, `previewId`, `targetDeviceId` | The parser's code and words; Settings' name-in-use words; reason words; unknown-field errors quoting no value; no question, no graff add, files unchanged | engine, failure, refusal | `a_proposal_that_does_not_read_returns_the_parsers_words_and_raises_nothing` | same |
| MP-E15 | In a chat with no project: `project`; no scope. With a project: no scope | Pick-a-project words; then all projects (`~/.codegraff/mcp.json`, `--everywhere`, no secrets-in-project note); then the project's `.mcp.json` | engine | `where_a_proposal_is_saved_follows_the_chats_project` | same |
| MP-E16 | Proposes in a chat with no run, another device's chat, a missing chat, after the turn ended | `no_turn`; "another device"; "chat not found"; `no_turn` | engine, refusal | `a_proposal_needs_a_running_turn_in_a_chat_on_this_device` | same |
| MP-E17 | Proposes two servers with URL, header, flag and env secrets; graff fails echoing two | `failed` with masked words naming both; no secret in the question, transcript, journal, reply or any file under the engine's data folder | engine, failure | `no_secret_reaches_the_reply_the_question_the_journal_or_the_engines_files` | same |
| MP-E18 | Someone adds `notes-mcp` in Settings before the person's Add | `failed` with Settings' name-in-use words; no graff add | engine, failure | `a_name_taken_before_the_person_answers_is_not_overwritten` | same |
| MP-E19 | After an add, the turn ends and the person writes | Working after the add; the next turn goes to the same run (one `run()`) | engine, state | `an_add_does_not_restart_the_chats_agent` | same |
| MP-E20 | (O6) Proposes from a chat whose agent works in a linked worktree of the project; presses Add | `savedTo` is the worktree's `.mcp.json`, `inWorktree: true`, the question names that path and the worktree note, the reason still last; `added` with that path; graff adds in the worktree; the main folder's files unchanged | engine | `a_project_proposal_in_a_worktree_chat_is_saved_in_that_worktree` | same |
| MR-2 | The token dismisses a proposal and an ordinary question; calls `ProposeMcpServer` and the three slice 1 methods; queues `respondInput` with `fromAgent: false`; the relay gets all four | The proposal dismissal not permitted, the ordinary one passes; Propose passes unchanged; the three not permitted; all four not forwardable; `fromAgent` forced true | refusal | `an_agent_token_may_propose_a_server_but_never_preview_add_or_remove_it` (`mcp_server_config.rs`) | "dismissing a proposal on an MCP token: None" (it is permitted today) |
| MZ-1 | Lists the tools from a chat and from a terminal | `propose_mcp_server` last, its schema (text 1–65536, name ≤ 64, scope project/user, reason ≤ 280, only text required, no extra fields), no annotations, a description that says it asks the person, only the person adds, it never adds, next step; not offered from a terminal | tool | `mcp propose: the catalog offers propose_mcp_server to a chat with its schema and what it does`; `mcp catalog: …` (34 tools) | not in the catalog |
| MZ-2 | Calls it with each vector request | Exactly the vector's params, its own chat, a fresh `id` per call | tool, vector | `mcp propose: the tool sends the engine exactly the vector's request, for its own chat, with a fresh id` | unknown tool |
| MZ-3 | Passes `chat`, `chatId`, `cwd`, `previewId`, `waitMs`, `targetDeviceId`, a bad scope, no text; or has no chat | Each refused, nothing sent; no chat: "propose_mcp_server needs a chat context…" | tool, refusal | `mcp propose: the destination, the folder and the wait are never the caller's` | unknown tool |
| MZ-4 | The engine answers each vector reply | The tool result is the vector's text and isError ("from your next step" for an add; "don't propose it again unless they ask" for a timeout); no secret from the text | tool, vector | `mcp propose: each engine answer becomes the vector's tool result, and no secret is in any` | unknown tool |
| MZ-5 | The engine errors; the link's deadline | The engine's words as the error; the call waits at least 10 min 30 s, others 90 s | tool | `mcp propose: an engine error is the tool's error, and the call outlasts the engine's wait for the person` | stub deadline is 90 s |
| MU-P1 | Opens a chat whose open question carries `mcpProposal` | The card draws each of the vector's `drawn` texts exactly (the name, the masked command line, "Env: ACME_TOKEN · values hidden", "Saves to …", both notes, "In the agent's words", the reason, Add notes-mcp, Don't add) and none of `notDrawn` (Cancel question, Submit, the answer field's placeholder, the Markdown fallback, the secret); no text anywhere, the chip included, holds `**` or a backtick | UI tree, vector | `mcp propose card: Settings' preview, both notes and the agent's reason in its own block, and no answer field` | today's card: "not drawn: notes-mcp" (it draws the Markdown and the chip shows `**notes-mcp**`) |
| MU-P2 | A reason in Markdown; two servers, one an HTTP server with a header | The reason drawn as written; the URL masked and "Headers: Authorization · values hidden"; one action, "Add 2 servers" | UI tree | `mcp propose card: a reason in Markdown is drawn as written, and two servers are added as one` | reason not drawn as its own text |
| MU-P3 | Measures the card | Add and Don't add at least 32 × 32 pt; every drawn text 11, 12 or 13 pt, regular or medium; no Cancel question, Submit or Close control | UI tree | `mcp propose card: Add and Don't add are 32 point targets, the card's type is 11, 12 or 13 point, regular or medium` | no control labelled "Add notes-mcp" |
| MU-P4 | Waits 30 s, presses 1, 2 and Return, waits; then clicks Add | Nothing sent until the click; then one QueueCommand: `respondInput`, this request, question `mcp-proposal`, labels exactly `["Add"]`; no dismissal, interrupt, AddMcpServer or PreviewMcpServer | UI tree, refusal | `mcp propose card: only a click on Add answers Add, for that question and nothing else; it never answers by itself` | "expected 0, found 1": pressing 1 answers Add on today's card |
| MU-P5 | Clicks Don't add; or presses Escape | One `respondInput` with `["Don't add"]` each time; never `dismissInput` or `interrupt` | UI tree | `mcp propose card: Don't add and Escape both answer Don't add, and never stop the turn` | no control labelled "Don't add" |
| MU-P6 | Leaves for the files pane and comes back; the question resolves | The card is still there and nothing was sent; once resolved, the card is gone and the composer's draft is back | UI tree, state | `mcp propose card: stays with its chat across panes until it is resolved, then the draft comes back` | no "Add notes-mcp" control |
| MU-P7 | Adds, and the answer fails with the host's "no longer open" words | The words are shown; Add and Don't add are still there | UI tree, failure | `mcp propose card: an answer that doesn't go through says why and keeps the card` | no "Add notes-mcp" control |
| MU-P8 | Opens the same question without `mcpProposal` (the proposal's header and id) | Today's panel: Cancel question, the answer field, no Add notes-mcp, no reason block; Cancel question still dismisses | UI tree | `mcp propose card: every other question keeps its ordinary panel, whatever its header or id` | guard |
| MU-P9 | (O6) Opens a card with `inWorktree: true` and a worktree's `savedTo` | "Saves to <the worktree's file>" and the worktree note drawn, 11–13 pt regular or medium; the main folder's path nowhere | UI tree, vector | `mcp propose card: a chat in its own worktree says the server is saved there, under Saves to` | no card |
| MU-P10 | (O6) Opens the ordinary card (no `inWorktree`) | No worktree note | UI tree | `mcp propose card: an ordinary chat's card has no worktree note` | no card ("Add notes-mcp" missing) |
| MS-P0 / MS-P1 | Renders a chat with the card question, in a window and in fullscreen, Light and Dark; then checks the card | Snaps `mcp-propose-window` and `mcp-propose-fullscreen` first (on the base they are the Before images; after the card, the After), then in fullscreen and in the window: Add notes-mcp, Don't add, "In the agent's words", the reason, the Env and Saves-to lines drawn; no Cancel question, answer field, `**` or secret | scene | `scenes/mcp-propose.json`, `scenes/mcp-propose-dark.json` | "step 7: not drawn: Add notes-mcp" |
| BK-1 | Answers Add beside a second answer, Add twice, or `["Add", "Add"]` | Each `declined`; nothing added | engine, refusal | `an_add_beside_other_answers_or_repeated_declines` | breaker (kills P3) |
| BK-2 | Sends a call id that is empty, 129 characters or holds a new line; then one of 128 | The three refused in the shape's words, no question, no graff call; 128 asked | engine, refusal | `a_call_id_is_one_to_128_characters_without_control_characters` | breaker (kills E2, E3, E3b) |
| BK-3 | (O6) Proposes from a symlink to a project that is itself a linked worktree, from a separate clone, from a graff worktree, and at user level from that graff worktree | No note, no note (saved in the clone), `inWorktree`, no note (`~/.codegraff/mcp.json`); card and words agree | engine | `only_a_folder_other_than_the_projects_own_is_a_worktree` | breaker (kills E4 to E7, E16) |
| BK-4 | Proposes in a chat with no turn, and while another is open | Refused; no graff call at all | engine, refusal | `a_proposal_refused_before_its_question_runs_no_graff` | breaker (kills E9, E10) |
| BK-5 | Adds the same server four times, graff failing each time | Asked each time (`failed` doesn't count toward P7) | engine, state | `a_failed_add_does_not_count_against_the_server` | breaker (kills E20) |
| BK-6 | The agent's turn ends by itself while the card is up | `withdrawn` with the turn-ended words; closed; a late Add Rejected | engine, failure | `the_turn_ending_withdraws_the_proposal_in_its_own_words` | breaker (kills E23) |
| BK-7 | The agent's RPC connection drops (a real `memory_client` dropped); the resend arrives; 3.7 s pass; Add | The resend joins, the question stays open past the grace, one question, `added` to the resend | engine, state | `a_resent_call_after_a_dropped_connection_joins_the_open_proposal` | breaker (kills E25, E26) |
| BK-8 | The same call sent twice at once | One question; both calls hear `declined` | engine | `the_same_call_sent_twice_at_once_asks_once` | breaker (kills E31) |
| BK-9 | After a decline: the agent's token queues a steer and a run said to be human; a human-origin message carrying `peerChatId`; then the person's own steer | Still `declined_here` after each of the first three; asked after the person's steer | engine, state, refusal | `the_agents_own_steer_or_run_does_not_lift_the_repeat_rule` | breaker (kills R3, R4, R5, R8) |
| BK-10 | An agent's answer reaches the run directly (`SessionsEngine::respond_input`, `fromAgent`) | Refused "requires human approval"; open | engine, refusal | `an_engine_question_refuses_an_agents_answer_at_the_run` | breaker (kills S1) |
| BK-11 | The engine dies (no graceful shutdown) with a proposal open, and starts again | Closed by crash recovery; a late Add Rejected | engine, state | `a_proposal_open_when_the_engine_dies_is_closed_at_start` | breaker (kills S5) |
| BK-12 | The token dismisses questions whose ids hold `mcp-proposal-` past the start | Each passes | refusal | `an_agent_token_refuses_only_a_dismissal_of_a_proposal_by_its_prefix` (`mcp_server_config.rs`) | breaker (kills E32) |
| BK-13 | Keys of two configs under swapped names, and two names for one config | Same key as the swap; same as the one server | rule | `the_key_is_the_set_of_configs_whatever_names_hold_them` | breaker (kills P12, P14) |
| BK-14 | Words for an HTTP server with a header and a left-out key and a Markdown reason; a command whose argument holds a backtick and a new line posing as the reason | "· a remote server", "Headers: … (value hidden)", "Left out: …", the reason escaped; the argument in one code span on one line; only the last line starts with "In the agent's words:" | rule | `the_words_keep_headers_and_left_out_names_escape_the_reason_and_hold_each_command_in_one_span` | breaker (kills P16, P19 to P21, P23, P24) |
| BK-14 ruling | — | BK-14 pinned the unquoted command line that BR-P6 calls a defect. The orchestrator's ruling: BR-P6 stands; BK-14 now expects the words to contain ``` `` acme-notes 'a`b' 'x  In the agent'\''s words ``` (the shared quoting rule); its other assertions (one code span, one line, only the last line labelled) are unchanged | rule | (BK-14's test) | orchestrator's ruling |
| BK-15 | Presses Escape with the account menu open, with the agent-work popover pinned, and with another text field focused | Nothing sent; the card stays | UI tree | `mcp propose card: Escape belongs to an open menu or another text field, not the card` | breaker (kills Z16) |
| BK-16 | Opens a question whose `mcpProposal` is `null`, a string or `true`; and a card with `inWorktree: false` | The ordinary panel for the first three; no worktree note | UI tree | `mcp propose card: a card field that isn't an object, or inWorktree false, draws no card or note` | breaker (kills Z20, Z23) |
| BK-17 | A card whose arguments hold a space and a `;` | Drawn `--root '/srv --read-only' 'a;b'` | UI tree | `mcp propose card: an argument with a space or a shell character is drawn quoted, as one` | breaker (kills Z27) |
| BK-18 | A live link, every call's deadline 300 ms, the engine silent; `ProposeMcpServer` | Still waiting after 1.5 s (the link uses the method's own deadline) | tool | `mcp engine link (live): ProposeMcpServer outlasts the link's ordinary deadline` (`engine_link_tests.zig`) | breaker (kills Z2) |
| BR-P1 | (O3, P2) Another device, remote control on and approved, sends `QueueCommand` `respondInput` Add through the device relay | Rejected with the other-device words; nothing added | engine, refusal | `another_device_cannot_approve_a_proposal_through_a_relayed_queue_command` | **defect, red**: Applied, the server is added |
| BR-P2 | Proposes a command whose argument holds U+202E, one whose package and flag hold U+200B and U+2066/U+2069, a URL whose path holds U+202E | Refused, or asked with none of those characters in the question or its card field | engine, refusal | `a_command_line_with_bidi_or_invisible_characters_is_not_shown_as_something_else` | **defect, red**: shown as is |
| BR-P3 | The call goes away, the person presses Add within the grace, the resend arrives | The resend hears `added`; nothing asked again | engine, state | `a_resent_call_after_the_person_answered_hears_that_answer` | **defect, red**: refused `name_taken` |
| BR-P4 | A different proposal reuses the open call's `id` | Refused `proposal_open`; not joined | engine, refusal | `a_different_proposal_reusing_an_open_calls_id_does_not_join_it` | **defect, red**: joins and hears `added` |
| BR-P5 | The engine restarts gracefully with only a proposal open | The proposal closes and the transcript says the restart stopped the turn | engine, state | `a_turn_cut_short_by_a_restart_with_only_a_proposal_open_says_so` | **defect, red**: no note |
| BR-P6 | The P5 words for an argument holding spaces (`--root "/srv --read-only"`) | The argument doesn't read as two | rule | `an_argument_with_spaces_reads_as_one_argument_in_the_words` (`mcp_propose_vectors.rs`) | **defect, red**: `--root /srv --read-only` |
| BR-P7 | The card for an argument holding both quotes (`it's" "--read-only`) | Drawn as one argument | UI tree | `mcp propose card: an argument holding both quotes reads as one argument` | **defect, red**: drawn `"it's" "--read-only"` |
| IM-1 | (ruling 1, the relay) Another device, approved, relays `QueueCommand` `dismissInput` for a proposal | Rejected with the other-device words; the question stays open; the call waits; Awaiting input | engine, refusal | `a_relayed_dismissal_of_a_proposal_is_refused_and_leaves_it_open` | implementer, first: Applied |
| IM-2 | (ruling 1, the doc) A `respondInput` Add written into the chat's doc under this computer's own device id, `fromAgent: false`; then the person's Add from the app | The first Rejected with the other-device words, nothing added; the person's Applied and added | engine, refusal | `a_command_in_the_doc_claiming_this_computer_cannot_approve_a_proposal` | implementer, first: Applied, added |
| IM-3 | (ruling 1's scope) Another device relays an answer to a human-only question that is not a proposal | Applied, and the question gets that answer (unchanged) | engine | `another_human_only_question_still_takes_a_relayed_answer` | guard |
| IM-4 | (ruling 3, P7) The agent's call goes away three times for the same server; then it is proposed again; the person says Don't add; proposed again | Asked the fourth time (not `declined_here`, not `paused_here`); after Don't add, `declined_here` | engine, state | `a_proposal_whose_call_went_away_does_not_count_against_the_server` | implementer, first: `declined_here` on the second |
| IM-5 | (ruling 4, BR-P3) A finished call's outcome, looked up at once, just before and at `FINISHED_KEEP`; by another id or another ask; after `FINISHED_MAX` + 1 finished calls | Found, found, gone (and gone after); not found; the oldest gone, the rest found | rule | `a_finished_calls_outcome_is_kept_for_its_while_then_forgotten`, `only_the_same_call_hears_a_finished_calls_outcome`, `only_the_last_few_finished_calls_are_kept` (`harness-engine --lib`) | implementer, first: stub keeps nothing |
| IM-6 | (ruling 2, Settings and proposals) Pastes with U+202E in an argument, U+200B in a command, U+2066/U+2069 in a JSON argument, U+202E in a URL's path, U+200D in a host, a BOM in an env name, U+200E in a header name, U+200B in a left-out key; and one whose only such characters are inside secret values | The first eight refused `invisible_characters` in words that quote nothing; the last reads, masked, its secrets written as given and shown nowhere | rule, vector | `refusals_read_as_the_vectors_say`, `no_secret_reaches_a_preview_an_error_or_debug_output`, `pastes_read_as_the_vectors_say` (`mcp_paste_vectors.rs`, cases in `mcp-add.json`); the desktop's `desktop mcp-add vectors: …` | implementer, first: accepted, or `bad_env_name` quoting the BOM |
| IM-7 | (ruling 7) Each `commandLines` case in `mcp-propose.json` | The words' `command_line` writes the vector's line | rule, vector | `each_command_line_reads_as_the_vector_says` | implementer, first: joined unquoted |
| IM-8 | (ruling 7) The same cases | The card's `formatCommandLine` writes the vector's line | UI tree, vector | `mcp propose card: each command line in the vector is drawn as the vector says` | implementer, first: stub `Unimplemented` |
| IM-9 | (E17) `waitMs` absent, 300, the ceiling, the ceiling + 1, `u64::MAX`; a ceiling of 3 | The ceiling, 300, the ceiling, the ceiling, the ceiling; 3 | rule | `the_wait_for_the_person_never_passes_its_ceiling` | implementer, first: stub honours any `waitMs` |

## Implementation notes (the implementer's, reviewer-overturnable)

- **Where it lives.** Pure rules and words: `crates/proto/src/mcp_propose.rs`
  (`clean_reason`, `proposal_key` as SHA-256 over the sorted config
  entries, `proposal_words` for P5, `answer_adds`, `McpProposalCard`).
  Engine: `crates/engine/src/mcp_propose.rs` (params, `Place`, the per-chat
  state, the driver task), `SessionsEngine::raise_engine_question` /
  `close_engine_question` (the question is the run's pending input, so
  `Done`, an interrupt and the parked gate end it as they end any other),
  `DocHost::answer_mcp_proposal` (routed by prefix before branch drift and
  the generic path), the restart close in `recover_stale` and
  `resume_after_restart`.
- **The call going away.** The proposal is driven by its own task; each
  waiting call holds a guard. When no call is left it stays open for
  `CALLER_GRACE` (3 s) so the tool server's resend (same `id`) can join,
  then closes as withdrawn and counts as an end without an add.
- **What counts toward P7** (superseded by ruling 3, below: now only
  declined, Cancel and timeout count). Declined, Cancel, timeout, stop, turn end and
  the call going away add the proposal's key and count one end; `added`
  and `failed` (the person said yes) don't.
- **Stopped or turn ended.** Read from the run's cancel flag and its
  turn-interrupt flag when empty answers arrive. A harness that ends only
  the turn (graff) clears its flag at `Done`, so a stop can be reported as
  "Your turn ended…" instead of "The turn was stopped…"; both say nothing
  was added.
- **The call id** must be 1 to 128 characters with no control characters.
- **The person writes** = `QueueMessage` with a human origin and no peer
  chat, or `QueueCommand` `run`/`steer` with a human origin.
- **Worktree (O6).** The folder is the chat's working folder (falling back
  to its project's); it is a worktree when it differs from the project's
  folder and its `.git` is a file or it is one of graff's worktrees.

## Breaker: mutation pass

110 mutants, one at a time in the worktree, each against the narrowest
binary (`harness-proto --test mcp_propose_vectors`, `harness-engine --test
mcp_propose` or `--test mcp_server_config`, `zig build test
-Dtest-filter="mcp propose"`, `"mcp propose card"` or `"mcp "`), each
restored with `git checkout` before the next. The mutants and the driver
were scripts in the breaker's scratch space; the ids below name them.

| Where | Tried | Killed by the plan's tests | Survived | Killed by a breaker test | Equivalent | Survivor without a test |
|---|---|---|---|---|---|---|
| `proto/src/mcp_propose.rs` (P1–P24, P5b, P11b, P11c) | 27 | 17 | 10 | 9 (BK-1, BK-13, BK-14) | 1 | 0 |
| `engine/src/mcp_propose.rs` (E1–E33, E3b) | 34 | 16 | 18 | 16 (BK-2 to BK-8, BK-12) | 1 | 1 |
| `engine/src/sessions.rs` (S1–S7) | 7 | 4 | 3 | 2 (BK-10, BK-11) | 0 | 1 |
| `engine/src/doc_host.rs` (D1–D6) | 6 | 6 | 0 | 0 | 0 | 0 |
| `engine/src/rpc.rs` (R1–R9) | 9 | 5 | 4 | 4 (BK-9) | 0 | 0 |
| Zig: tool, link, card, transcript, preview (Z1–Z27) | 27 | 20 | 7 | 5 (BK-15 to BK-18) | 1 | 1 |
| **All** | **110** | **68** | **42** | **36** | **3** | **3** |

(S4, dropping the doc stamp in `close_engine_question`, failed to link on
its first run and was killed by MP-E12 on its second; it is counted as
killed by the plan's tests. E31 survived the plan's tests; BK-8 kills it.)

Survivors that are equivalent (no input tells them apart):

- **P15**, `proposal_key` without the length prefix: every entry hashed is
  a JSON object, which closes its own braces, so two lists of entries can't
  concatenate to the same bytes.
- **E18**, no `close_engine_question` in `drive`'s `Gone` arm: every arm is
  followed by an unconditional `close_engine_question`.
- **Z21**, no `mcp_proposal == null` guard in `answerProposal`: its only
  caller is the card, which is drawn only when the field is there.

Survivors with no test, not equivalent:

- **E17**, `waitMs` above 600000 honoured (the `.min(WAIT_MS)` dropped):
  telling them apart means waiting ten minutes; the engine has no injected
  clock for the wait. Extracting the wait as a pure function would let a
  test pin it.
- **S2**, `raise_engine_question` without the cancelled/interrupted check:
  only differs in the window between a stop being asked for and the turn's
  `Done`; no test drives that window deterministically.
- **Z17**, `proposalEscape` without the open-menu guard: every menu tried
  (the account menu, the pinned agent-work popover) takes Escape in the
  window's own keys before the card is drawn, so the guard didn't change an
  outcome. BK-15 still pins the behaviour.

The plan's MP-E13 failed 3 times in 16 runs on the implementer's commit:
`question_in` read a proposal part while the run was still writing it (an
input part with no questions yet, its fields land one at a time) and
asserted on it. The helper now waits until the part has its questions;
the assertion is unchanged. 20 runs clean after.

## Breaker: defects

Each has a test that fails on the implementer's commit, on purpose, until
the implementer fixes it. Line numbers are at `afe4076b`.

1. **BR-P1 (high). Another device adds a server through the relay.**
   `another_device_cannot_approve_a_proposal_through_a_relayed_queue_command`.
   `QueueCommand` is forwardable over the device relay
   (`crates/engine/src/rpc.rs:2156`), and the host stamps every command it
   queues with its own device id (`crates/engine/src/doc_host.rs:3857`,
   `queue_command_with_transfers`), so a phone's relayed `respondInput`
   passes `answer_mcp_proposal`'s `entry.issued_by != self.device_id()`
   (`doc_host.rs:6239`) as this computer's: Applied, and the server is
   added. MP-E4 tested `RelayCommand` (which keeps the sender's id) and a
   doc-synced command, not a relayed `QueueCommand`. This breaks P2 and O3
   outright: an approved phone, or anything that can drive the relay with
   remote control on, can add a server that runs a command on this
   computer. The same path likely lets another device answer every other
   human-only question; that predates this slice.
2. **BR-P2 (medium). What the person reads is not what runs.**
   `a_command_line_with_bidi_or_invisible_characters_is_not_shown_as_something_else`.
   The reason is cleaned of format characters (P6), but the command, its
   arguments and a URL are not: the parser refuses only Cc control
   characters (`crates/proto/src/mcp_paste.rs:289`), and both the P5 words
   (`crates/proto/src/mcp_propose.rs:256`) and the card
   (`apps/nano/src/view_mcp_preview.zig:40`) show the rest as given. A
   right-to-left override or an invisible mark lets an agent show one
   command line and run another, which the threat "a malicious command
   with a persuasive reason" relies on the person seeing exactly. Settings'
   paste has the same gap, but there the person pasted it themselves.
3. **BR-P3 (low). An Add in the 3 s grace is never heard, and the resend
   is misreported.** `a_resent_call_after_the_person_answered_hears_that_answer`.
   After every call went away the proposal stays open for `CALLER_GRACE`
   (`crates/engine/src/mcp_propose.rs:36`); an Add pressed then adds, but
   the outcome goes only to callers still attached, and the proposal leaves
   the chat (`mcp_propose.rs:452`), so the resend finds nothing to join
   (`:242`) and starts over: Settings' name-in-use refusal for the server
   it just added (or `declined_here` after a Don't add). Keep a finished
   proposal's outcome by call id for a while.
4. **BR-P4 (low). A different proposal with an open call's id joins it.**
   `a_different_proposal_reusing_an_open_calls_id_does_not_join_it`.
   `propose` compares only the id (`mcp_propose.rs:242`, `:329`), so the
   second call is told the first's outcome as its own (here `added` for a
   server it never proposed). The tool server mints UUIDs, so this takes a
   caller reusing its own id; compare the proposal's key as well.
5. **BR-P5 (low). A turn a restart cut short ends without a word.**
   `a_turn_cut_short_by_a_restart_with_only_a_proposal_open_says_so`.
   `resume_after_restart`'s Question arm closes the proposal and
   `continue`s past the restart note (`crates/engine/src/sessions.rs:1767`):
   the transcript ends on a closed proposal and an aborted turn, neither
   resumed nor said to be stopped, unlike any other turn a restart cuts
   short ("Run interrupted by engine restart").
6. **BR-P6 (low). The words show one argument as several.**
   `an_argument_with_spaces_reads_as_one_argument_in_the_words`.
   `proposal_words` joins the command and its arguments with spaces and no
   quoting (`crates/proto/src/mcp_propose.rs:256-259`), so
   `--root "/srv --read-only"` reads as a root and a read-only flag in the
   words every client without the card shows, including an older desktop
   that can answer.
7. **BR-P7 (low). The card shows one argument as several.**
   `mcp propose card: an argument holding both quotes reads as one argument`.
   `commandLine` quotes an argument holding `'` with `"` and doesn't escape
   a `"` inside it (`apps/nano/src/view_mcp_preview.zig:122-125`, slice 1's
   drawing shared with the card): `it's" "--read-only` is drawn
   `"it's" "--read-only"`.

Looked at and not a defect here (or not one a test can pin):

- **Stopped or turn ended (graff).** Done answers the parked question with
  nothing (`sessions.rs`, the drain before `finish_segment`) before it
  clears `turn_interrupted` (`swap(false)`), and `drive` reads `stopped()`
  as soon as it wakes, so the words are almost always right; a slow wake
  could report "Your turn ended" for a stop. Nothing is added either way
  (empty answers never add). No deterministic test without a hook.
- **A real connection drop** ends the engine's handler: `serve_connection`
  aborts every running request when its inbound closes
  (`crates/rpc/src/server.rs`), so the grace starts as on an aborted task
  (BK-7 drives a real `memory_client` drop).
- **`person_wrote`** is keyed by the message's own chat id; a relayed
  message from the person's phone lifts the rule for its chat (it is the
  person); the token always writes peer turns, a `run`'s nested origin
  included (BK-9).
- **Several questions, odd answers.** The engine raises one question per
  request; `["add"]`, `[" Add"]`, an Add in free text, duplicate answers
  and `["Add", "Add"]` all decline (MP-E6, BK-1). A question whose
  `mcpProposal` isn't an object keeps the ordinary panel (BK-16).
- **Names** are ASCII by slice 1's rule, so bidi or zero-width characters
  can't reach a server name or the "Add <name>" button.
- **The scope error** echoes the agent's own `scope` value back to that
  agent only (JSON-escaped); nothing reaches the screen but the tool call
  graff already shows.
- **Self-asserted device ids.** `issuedBy` and `relayDeviceId` are what the
  sending device says; a device in the person's room that claims this
  computer's id passes P2 too. That is the remote-control model's limit,
  like the admin-token file, out of scope here.
- **Secrets.** No new tracing in the handler; the RPC server logs no
  params; `ProposeParams` has no `Debug`. MP-E17 covers files, journal,
  transcript and reply.

## Implementer: fixes after the breaker

Each ruling is the orchestrator's ordinary default, reviewer-overturnable;
the decision it changes is named.

- **BR-P1 (ruling 1; changes P2's mechanism, not its rule).** Whether an
  answer is "this computer's app" rests on how it arrived, never on the
  device id it carries. Each RPC surface is an `EngineRpc` that knows which
  it is (`doc_host::Arrival`: `LocalApp` for the engine's own local
  connection, `Relay` for `EngineCore::relay_rpc_service`, `AgentToken`
  for the MCP-scoped token's inner service). `QueueCommand` keeps the
  arrival of a proposal's `respondInput` / `dismissInput` beside its
  command id, in memory, before the command is written (at most 64, oldest
  dropped); `DocHost::answer_mcp_proposal` takes it. An agent's answer
  (`fromAgent`, or the token) gets the human-approval words; anything not
  from the app (relayed, synced, or written into the doc under any id,
  this computer's included) gets the other-device words. Tests: BR-P1,
  IM-1, IM-2, MP-E3, MP-E4. Anything holding the admin token is still
  "the app" (the known limit above).
  **Scope: only `mcp-proposal-` questions changed.** Every other question,
  human-only ones included, accepts exactly what it accepted before (IM-3):
  **the same gap exists for every other human-only question** (another
  device's relayed or synced answer to one is Applied, and a relayed
  `QueueCommand` is stamped with this computer's id), and it is **not fixed
  here**. What the relay may forward is unchanged.
- **BR-P2 (ruling 2; changes slice 1's parser, so Settings too).** The
  parser refuses a format character (bidi embeddings, overrides, isolates
  and marks, zero-width characters, the BOM and the rest of Cf, one list,
  `mcp_paste::is_hidden_char`, which the reason's cleaner now uses too) in
  anything the preview shows: the command, an argument (a key-like flag's
  masked value excepted), a URL's host, path or query names, an env or
  header name, a left-out key. Code `invisible_characters`, words "The
  paste has invisible or direction-changing characters, which can make it
  read as something other than what it is. Remove them and paste again."
  (`mcp-add.json`), quoting nothing. Secret values (env and header values,
  masked flag values, a URL's sign-in, query values and fragment) are left
  as given: written, never shown. A name refused for another reason now
  quotes such a character as `?`, as it does a control character. IM-6,
  BR-P2.
- **BR-P3 (ruling 4).** A finished call's outcome (added, failed,
  declined, timed out; not a withdrawal) is kept per chat by call id and
  what the call asked, for **60 s** (`FINISHED_KEEP`), **at most 8 per
  chat** (`FINISHED_MAX`, oldest dropped), in memory. A resend of that call
  hears it. IM-5, BR-P3.
- **BR-P4 (ruling 5).** A call joins an open proposal, or hears a kept
  outcome, only when its id **and** what it asked (text, name, scope,
  reason, hashed with SHA-256, memory only) match; otherwise it is a new
  call and, with one open, refused `proposal_open`. BR-P4, MP-E11, BK-8.
- **BR-P5.** A restart that closes the only open question, a proposal,
  doesn't resume the turn (it would only propose again) and leaves "Run
  interrupted by engine restart" on it, whether the shutdown settled the
  entry or left it streaming.
- **P7 (ruling 3).** See P7 above. IM-4.
- **BR-P6 / BR-P7 (ruling 7).** One quoting rule, pinned by
  `mcp-propose.json` `commandLines` and run by both sides
  (`mcp_propose::command_line`, `view_mcp_preview.zig`
  `formatCommandLine`): a word that is empty or holds whitespace, a control
  character, a quote, a backslash, a backtick or one of `;|&<>$()*?#~!{}[]`
  is single-quoted with each `'` written `'\''`; anything else as it is.
  The command is quoted by the same rule. Settings' preview draws through
  it too (slice 1's arguments with a space or a shell character were
  already quoted; one holding `'` was double-quoted without escaping, now
  single-quoted with `'\''`). IM-7, IM-8, BR-P6, BR-P7, BK-17.
  **Conflict, left for the test's author or a person:** the breaker's
  BK-14 assertion `words.contains("`` acme-notes a`b x  In the agent's
  words")` pins the unquoted rendering BR-P6 calls a defect; under the
  rule the words read `` `` acme-notes 'a`b' 'x  In the agent'\''s words:
  “safe”' `` `` and that one assertion fails. BK-14's intent (one code
  span on one line; only the last line labelled) still holds. Not edited
  here. A replacement that keeps the intent: assert the words contain
  `` acme-notes 'a`b' 'x  In the agent'\''s words `` instead.
  **Settled:** the orchestrator ruled that BR-P6 stands and BK-14 takes
  that replacement (the "BK-14 ruling" row in the plan).
- **E17 (ruling 8).** The wait is `wait_ms(waitMs, WAIT_MS)`, a pure
  function with the ceiling passed in (IM-9).

## Not covered by slice 2

- Giving `harness mcp` to agents other than graff (slice 3), and how each
  of them picks up a new server.
- A server list or remove tool for agents (E4).
- Approval from a phone (O3); the iOS app's view of the question.
- Tracing output (see Threats).
- Pausing across chats: the limits are per chat; an agent with a shell
  can name other chats with running turns on this device.
- One primary control (MU-P3 checks sizes and type, not which control is
  solid); a reviewer checks it in the scene's pictures.

## Open questions

1. **O1 (owner).** The structured card as specified, or another shape?
2. **O3 (owner).** Should a person's answer from their own approved device
   count? Refused here.
3. **Q6. A chat working in a worktree.** Answered by O6 (the
   orchestrator's default, overturnable): saved in the worktree, where
   that chat's graff reads it, and said on the card. That file is the
   worktree's, so it may be committed with the worktree's branch.
4. **graff, unverified by a run:** that its ACP layer adds no tool-call
   deadline of its own, and that the config watcher is armed in an ACP
   session as in the REPL (read from source above).

## Commands

From the repository root (Rust) and `apps/nano` (Zig):

```bash
CARGO_TARGET_DIR=$PWD/target scripts/heavy-build.sh cargo test -p harness-proto --test mcp_propose_vectors
CARGO_TARGET_DIR=$PWD/target scripts/heavy-build.sh cargo test -p harness-engine --test mcp_propose
CARGO_TARGET_DIR=$PWD/target scripts/heavy-build.sh cargo test -p harness-engine --test mcp_server_config an_agent_token
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="mcp propose"
zig-out/bin/test 2>&1 | cat
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="mcp "   # with the catalog tests
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-propose.json /tmp/mcp-propose-snap
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-propose-dark.json /tmp/mcp-propose-snap-dark
```
