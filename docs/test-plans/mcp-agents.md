# Test plan: the other agents propose and receive MCP servers (slice 3)

The owner asked to "make the MCP menu better so we can just add things over
… and make it a tool that we can let the various harnesses add it to itself
too". Slice 1 (`docs/test-plans/mcp-add-server.md`, #354) is the menu:
Settings › MCP servers adds and removes servers in graff's files. Slice 2
(`docs/test-plans/mcp-propose-tool.md`, #355) is the tool:
`propose_mcp_server` on `harness mcp`, which asks the person; only their Add
adds. Until now only graff is given `harness mcp`, and only graff sees the
configured servers (it reads the files itself).

Slice 3 is "the various harnesses", for the ACP agents the app runs besides
graff:

- **Grok, Devin, Hermes and Antigravity** are handed the person's
  **user-level** servers in `session/new` and `session/load`, by one shared
  rule, and Harness's own tool server **narrowed to `propose_mcp_server`**,
  with a token of their own run that acts only for their chat.
- **Exo** gets nothing (its bridge can't pass servers on), and says so.
- A changed set reaches an agent at the person's **next message** (its
  parked run is replaced and resumed); the tool tells it so.
- **Settings** says, per server, which agents use it and why the others
  don't, and once for the page which agents can propose one.

Claude Code and Codex are slice 4; Cursor, OpenCode and Pi slice 5 ("Later
slices", no tests here). Nothing here starts a real agent: every test runs
against fakes, and what only a real agent can show is in "Not verified".

Sources: the research pass
(`/private/tmp/claude-501/s/641013686431/scratchpad/mcp-agents/research.md`,
read with its [read]/[ran]/[web-doc] marks; only [read] and [ran] are leaned
on below, anything else is in "Not verified"), the code, and draft #330's
diff.

## What the existing machinery gives, and what it doesn't

Line numbers are this branch's base, `29a96958` (slice 2's tip).

- **How graff gets `harness mcp`.** `harness_mcp_servers`
  (`crates/harness/src/acp/mod.rs:614-633`) returns one stdio entry, for
  `HarnessId::Graff` only, when the run has an origin and
  `mcp_bridge_program()` (`:562-591`) finds the `harness` binary: `{name:
  "harness", command, args: ["mcp"], env: [HARNESS_CHAT_ID,
  HARNESS_IPC_PORT?, HARNESS_IPC_TOKEN?]}`. The ACP v2 preview path builds
  the same (`acp/preview/mod.rs:259`). Every other agent gets `[]`.
- **What a session carries.** `session/new`'s params are built once
  (`acp/mod.rs:4295-4304`) and `session/load` reuses them with `sessionId`
  (`:4306-4308`), so whatever new carries, load carries. `mcpServers` is
  `session_mcp_servers(base, init, controls.mcp_servers)` (`:3505-3533`):
  Harness's entry, then the run's HTTP servers only if the agent's
  `initialize` advertised `agentCapabilities.mcpCapabilities.http`.
  Discovery sessions send `[]` (`:1897`, `:1982`).
- **What a run is handed.** `RunControls::mcp_servers` (`crates/harness/src/
  lib.rs:104`) is `Vec<McpServer>`, an HTTP-only type (`:66-90`, its `Debug`
  hides header values); today only the browse relay's per-run server
  (`crates/engine/src/browse_link/mod.rs:499-525`). The engine builds the
  controls at `crates/engine/src/sessions.rs:946-965`. `RunControls` has 52
  struct literals across the crates; `McpServer` has 2.
- **The token.** One scoped token per engine (`crates/engine/src/
  lib.rs:1296-1297`), handed to every run's `RunOrigin::ipc_token`
  (`sessions.rs:957`); the IPC listener knows two bearers, admin and MCP
  (`crates/rpc/src/server.rs:241-246`, `:331-339`). `McpScopedRpc`
  (`crates/engine/src/rpc.rs:5500-5587`) allows rooms, chats, images,
  artifacts, bots and `ProposeMcpServer`, for any chat (the chat comes from
  `HARNESS_CHAT_ID`, which the token doesn't bind). `harness mcp` without a
  token in its environment reads `ipc-mcp-token-<port>` and **then
  `ipc-token-<port>`, the admin token** (`apps/nano/src/ws.zig:124-139`,
  called with `prefer_mcp = true` at `apps/nano/src/mcp/engine_link.zig:250`).
- **The catalog** is filtered only by whether there is a chat
  (`apps/nano/src/mcp/tools.zig:89-104`).
- **A parked run keeps its servers.** Every driver is steerable; a run parks
  after its turn and keeps its process for up to 30 minutes, and the next
  message is routed to it while `RuntimeConfig` (`sessions.rs:99-135`, no MCP
  field) is unchanged. graff picks up new servers itself before its next
  model request (slice 2's "What graff does"); no other agent does over ACP
  (no ACP method adds a server to a live session [web-src], so: the next
  start).
- **Where values are.** `graff mcp status --json` (`crates/engine/src/
  mcp_servers.rs:33-41`) gives each server's name, source, transport, auth
  and switch, never a value. The values are in `<graff_home>/.codegraff/
  mcp.json`, which Remove already reads (`mcp_servers.rs:452-480`), in the
  paste parser's JSON shape (`crates/proto/src/mcp_paste.rs`
  `McpServerDraft`, `config_entry`, `secret_values`).
- **Exo.** The bridge advertises no MCP capability
  (`crates/harness/src/acp/exo_bridge.rs:159-173`) and drops `mcpServers`.
- **What the run's error shows.** An agent's error text and the stderr tail
  pass through `redact_secrets` (`crates/harness/src/lib.rs:532`), which
  knows `bearer `, `sk-`, `api_key=` and a few others, not an arbitrary env
  value such as `ACME_TOKEN=…` (AA-6 shows it today).
- **The fixture.** `crates/harness/tests/fixtures/fake-acp.sh:75` exited
  unless `session/new` carried `"mcpServers":[]`. It no longer requires it:
  with `.record-session` in its working folder it keeps its argv, its
  environment and every session line there; `.advertise-http` makes it
  advertise HTTP; `.echo-secret` / `.stderr-secret` make it fail echoing a
  value. Every existing ACP test still passes (132 in `--test acp`).

## Shape

| Piece | Where | What |
|---|---|---|
| The rule and its words | `crates/proto/src/mcp_agents.rs` (stub) | `support`, `decide`, `clause`, `reach_words`, `fingerprint`; `Mechanism`, `HttpSupport`, `AgentSupport`, `Reason`, `Decision`, `McpAgentDecision`, `ServerFacts`, `AgentContext`, `PROFILE_ENV`, `PROPOSE_PROFILE`, `RESERVED_NAMES` |
| Shared vector | `protocol/desktop/mcp-agents.json` | every agent's support; 210 decisions (12 agents × 11 servers, the HTTP capability both ways, the agent's own names); 120 withheld clauses; 12 Settings rows; 12 "reach" words; the page's two lines; the profile |
| A handed command | `crates/harness/src/lib.rs` | `McpServer` gains `command: Option<McpCommand>` and the constructors `McpServer::http` / `McpServer::stdio`; `Debug` hides env values and arguments |
| Adapter | `crates/harness/src/acp/agent_mcp.rs` (stub), `AcpHarness::with_mcp_bridge_program` (test seam, stub) | `own_server_names`; the narrow entry and the handed servers in the frame are the implementer's |
| Run tokens | `crates/rpc/src/server.rs` `IpcAuth::run_tokens`, `RunTokens` (stub: unread); `EngineCore::agent_token_service` (stub: none) | a third bearer tier, per run |
| Engine | not written (the implementer's) | read the user file and graff's status, plan per agent, hand, mint and revoke run tokens, the fingerprint, `reach` on `added`, `agents` on rows |
| Tool server | `apps/nano/src/mcp/profile.zig` (stub), `tools.Origin.profile`, `engine_link.toolServerToken` (stub: falls back) | `HARNESS_MCP_PROFILE` |
| Settings | `apps/nano/src/mcp_agents.zig` (stub) | `usedBy`, `withheldLines`, `page_lines`; drawing them in `view_settings_mcp.zig` is the implementer's |

Stubs return a wrong value: `support` says every agent has no mechanism,
`decide` withholds everything as `no_mechanism`, the words and fingerprint
are empty, `own_server_names` is empty, `agent_token_service` is none,
`run_tokens` is never read, `with_mcp_bridge_program` is stored and never
read, a handed command is skipped by `session_mcp_servers`, `fromEnv` is
always `full`, `allows` always true, `toolServerToken` always falls back to
the files, the Settings words are null, empty and blank. The wire types,
constants and `McpServer`'s redacting `Debug` are written in full (MG-V0 is
a guard, as slice 1's MA-7).

## Decisions

A1 to A10 are the orchestrator's defaults, reviewer-overturnable; B1 is the
test author's. Where reading the code changed a default it says so. **The
owner should look at A2, A6 and B1.**

- **A1. One rule, in Rust, as data; the desktop words its decisions.**
  `harness_proto::mcp_agents::decide(server, agent, context)` is the one
  implementation: the first that applies of *no mechanism* (Exo, the test
  agent), *a later slice* (Claude Code, Codex, Cursor, OpenCode, Pi), *off*,
  *graff reads it itself*, *not user-level* (project, imported, session,
  unknown source), *a reserved name* (`harness`, `browse`), *an OAuth
  sign-in*, *HTTP the agent doesn't take*, *the agent's own server of that
  name*; else *give*. **Changed:** the default had the rule run in both Rust
  and Zig. The clash half needs each agent's own config, which only the
  engine reads, and two copies of a rule drift; so the engine decides and
  attaches each row's decisions (`ListMcpServers` rows gain `agents: [{agent,
  decision, reason?}]` for graff and the four ACP agents), and the desktop
  only words them. The vector pins both sides: Rust runs `decisions`,
  `clauses` and `reach`; Zig runs `rows` (the words) and `page`. (MG-V1 to
  MG-V4, ZV-1, ZV-2, EA-13.)
  **Transport fit, split:** the static support (Hermes and Antigravity take
  no HTTP; Grok and Devin take it when they advertise it) is the rule's and
  the engine applies it; the adapter keeps today's gate, the agent's
  advertised `mcpCapabilities.http`, for every HTTP server, so the browse
  relay reaches exactly the agents it reaches today. SSE needs nothing:
  slice 1 stores a pasted SSE server as HTTP and graff runs it as
  streamable HTTP. (AA-2, EA-2.)
- **A2 (owner, please look). Only user-level servers are handed to other
  agents.** A project's `.mcp.json`, graff's imported servers and graff's
  session servers are not: agents apply their own trust to project files,
  and supplying a repository's server by parameter steps around it (Grok's
  untrusted-folder rule, the ACP spec's "SHOULD NOT send a stdio server from
  workspace files … until the user has approved its exact command"
  [web-doc]). Settings says so per server. (MG-V2, EA-1, ZU-2.)
- **A3. The agent's own server wins a name clash.** The engine asks the
  agent's own files for its server names first (`own_server_names`: Grok
  `~/.grok/config.toml` and `./.grok/config.toml`; Devin
  `~/.config/devin/mcp_config.json`, `./.devin/mcp_config.json`,
  `./.devin/mcp_config.local.json`; Hermes `~/.hermes/config.yaml`;
  Antigravity `~/.gemini/config/mcp_config.json`, `./.agents/mcp_config.json`),
  and withholds Harness's copy of any such name. The paths of Grok and
  Devin come from their own `mcp add --help` [ran]; the keys inside, and
  Hermes's and Antigravity's files, from docs, unverified. A file that is
  missing or doesn't read is no names (the agent's own merge then applies).
  Names Harness itself gives (`harness`, `browse`) are reserved. graff's
  imported servers are not handed back (A2). (AA-7, EA-3, MG-V2.)
- **A4. A server that signs in with OAuth is withheld**, with the agent's
  own sign-in command where Harness knows it (`grok mcp login <name>`,
  `devin mcp login <name>` [ran]) and "add it in <agent>'s own settings and
  sign in there" otherwise. (MG-V3, EA-1, ZU-2.)
- **A5. Values travel only in the ACP frame**: not argv, the agent's
  environment, a log line at any level, `Debug`, an error the person sees,
  the engine's files, the chat's doc or the journal. The engine reads them
  from graff's user file, as Remove does; `graff mcp status --json` carries
  none. **Added:** an agent that echoes a handed value in its error (or
  prints it and dies) has it masked before the person sees it, because
  `redact_secrets` doesn't know arbitrary env values (AA-5, AA-6, EA-12).
  Gap recorded, not changed: `RunOrigin` derives `Debug`, which prints the
  token; nothing formats it today, and #330 edits that struct too.
- **A6 (owner, please look). The other agents get a narrow tool server.**
  Their `harness` entry carries `HARNESS_MCP_PROFILE=propose`; that server
  lists and runs only `propose_mcp_server`, and the run's token allows only
  `ProposeMcpServer` for that run's chat. A profile value this build doesn't
  know offers nothing (fail closed). Widening it (rooms, chats) is the
  owner's call. (AA-1, AA-4, ZT-1, ZT-2, ZT-3, EA-6.)
- **A7. A token per run, bound to its chat, dying with the run.** A run of
  an agent other than graff gets a fresh token in `RunOrigin::ipc_token`;
  the IPC listener gains a third tier (`IpcAuth::run_tokens`) that reaches
  that run's service while the run lives (a parked run included) and never
  after; another chat is refused. Without a token there is no tool server
  entry at all. **Strengthened:** a narrowed tool server never reads a token
  file, neither the admin one nor the engine-wide MCP one (which is broader
  than the narrow profile). **graff is unchanged** in this slice: it keeps
  the engine-wide token and, without one in its environment, the MCP file
  then the admin file; that gap is recorded, not closed. (ER-1, EA-5,
  EA-6, EA-7, AA-4, ZT-4.)
- **A8. A changed set takes effect at the agent's next start.** A digest of
  the handed set (names and every value, order-free, holding none) joins
  `RuntimeConfig`; a different one at the person's next message replaces the
  parked run, which resumes its session with the new set. A project change
  doesn't count (never handed), nor does anything for graff (it reads its
  files). After an Add, slice 2's `added` reply gains an optional `reach`
  (absent for graff and the test agent): the words that replace "from your
  next step", per server: given, "from the next message in this chat, when
  Harness starts you again"; withheld, "<name> isn't given to you: <why>".
  (MG-R1, MG-V4, EA-8 to EA-11c, ZT-5.)
- **B1 (owner, please look; the test author's). A proposal from an agent
  other than graff, with no scope, is saved for all projects.** Slice 2 saves
  to the chat's project when it has one (P10), which under A2 never reaches
  Grok, Devin, Hermes or Antigravity: the agent would be told "added" for
  something it never gets. So without a scope they save at user level (the
  card shows "Saves to ~/.codegraff/mcp.json" before the person decides); an
  explicit `project` still saves in the project and the agent is told it
  isn't given to it. graff is unchanged. (EA-11, EA-11b.)
- **A9. Settings says what each agent gets, with no new control.** Each row
  gets a "Used by graff, Grok and Devin" line (12 pt); its drawer gets one
  "Not given to <agents>: <why>." line per reason (12 pt; agents sharing an
  agent-free reason share a line); the page gets two lines under its
  subtitle, once: who can propose a server, and who gets servers (Exo none;
  the later-slice agents their own settings only). They appear only when
  the engine reports `agents` (an older engine draws none: a claim it can't
  back). An off server has no "Used by" line. No switch: the research
  suggested one per agent; nothing here needs one, and a switch nobody reads
  would break DESIGN's rule 1. (ZU-1 to ZU-5, MS-A1.)
- **A10. Nothing is claimed that was not run.** Fakes only; "Not verified"
  lists the rest.

### DESIGN.md, "What every control and surface owes the user"

1. *It works:* no new control; the lines are words. ZU-5 checks the set of
   controls is identical with and without them.
2. *It says what is true:* the lines come from the engine's decisions and
   vanish when the engine doesn't report them (ZU-4); "Used by" excludes an
   off server (ZU-1). An HTTP server is listed as used by Grok and Devin
   before their handshake says whether they take HTTP ("Not verified" 3).
3. *One action, one control:* none added; each page line is drawn once in a
   window and in fullscreen (ZU-3).
4. *Errors help:* each withheld line says why and, for a sign-in, what to
   run (MG-V3); an agent's echoed value is masked, its error still names the
   server (AA-6).
5. *State stays put:* the lines come back after leaving the section (ZU-5).
6. *Text behaves natively / 7. Markdown:* plain text lines; no Markdown.
8. *Status is honest:* a graff that hangs or fails hands nothing rather than
   guessing which servers are off (EA-4); open question 4 on saying so.
9. *A window and fullscreen are one design:* ZU-3 and the scenes' four
   snaps.
10. *Evidence is synthetic:* `scenes/mcp-agents*.json`, synthetic servers.

## Threats

- **A hostile agent proposing.** It proposes through the same card (slice 2
  unchanged); its token is good only for `ProposeMcpServer` in its own chat
  (EA-6), and B1 makes the default save visible on the card.
- **A hostile agent reading or acting.** The narrow catalog (ZT-1, ZT-2)
  and the run token's allowlist (EA-6: watches, rooms, messages, mutations,
  Settings' preview/add/remove, answering, dismissing and interrupting are
  all refused) say it twice. Limit, as slice 2's: an agent with a shell runs
  as the person and can read the token files in the data folder itself; the
  narrowing protects against a confused or injected agent using its tools,
  not against one with a shell.
- **A second agent's token.** Tokens are per run; another chat's proposal is
  refused and nothing is asked there (EA-6); the engine's own token is not a
  run token (EA-5).
- **A token outliving its run.** Gone when the run stops or is replaced
  (EA-7); an unknown or forgotten token is refused at the listener (ER-1).
- **The admin-token fallback.** A narrowed tool server reads no file at all
  (ZT-4); without a token it isn't given (AA-4). graff's path keeps the
  fallback (A7's recorded gap).
- **Secrets on every surface.** Frame only (AA-1); not argv, env, logs,
  `Debug` (AA-5), errors (AA-6), files, doc or journal (EA-12), the
  fingerprint (MG-R1), the tool's reply (only names and words, MG-V4).
- **Trust-prompt bypass.** No project, imported or session server is handed
  (A2, EA-1, EA-10).
- **Name clashes.** The agent's own wins (EA-3); `harness`/`browse` reserved
  (MG-V2, EA-1).
- **A server that hangs an agent's start.** Harness doesn't start the
  servers; the agent does, under its own handshake bounds ("Not verified"
  4). A graff that hangs or fails when asked for the states never holds the
  start up (EA-4, bound under 8 s).
- **A relayed or synced request.** Run tokens are local IPC only; the relay
  surface takes no bearer, and `ProposeMcpServer` stays unforwardable
  (slice 2's MR-2, re-run). Another device's answer to a proposal is still
  refused (slice 2's `Arrival`, re-run).

## Collisions

- **#330 (draft, `feat/own-nanocua`), hunk by hunk.** Slice 3 was cut to
  leave its hunks alone:
  1. `acp/mod.rs @@ -559` (`mcp_bridge_program` made `pub(crate)`): not
     touched here. The test seam `with_mcp_bridge_program` lives on
     `AcpHarness` (a new field in `with_spec`, which #330 doesn't touch).
  2. `acp/mod.rs @@ -612` (`harness_mcp_servers` →
     `harness_mcp_servers_for(harness, origin, program, macos, own)`): not
     touched by the stubs. **The implementer should leave it alone too**:
     build the narrow entry in `acp/agent_mcp.rs` and join it at the
     session-params call site (`:4295-4304` base), which #330 doesn't
     touch. Semantic overlap to settle when the second lands: #330's
     `takes_harness_servers` (graff and Claude only) and its tests assert
     that Devin, Grok, Hermes and Antigravity get nothing from
     `harness_mcp_servers_for` — still true, since the narrow entry is
     built elsewhere — but there should be one capability table, and it
     should become `mcp_agents::support`.
  3. `acp/mod.rs @@ -6582` (the test's `RunOrigin` literal gains
     `computer_use`): this branch adds `command: None` to the `McpServer`
     literal at `:6544`, 38 lines above; separate hunks.
  4. `harness/src/lib.rs @@ -121` (`RunOrigin::computer_use`): this branch
     edits `McpServer` (`:66-90`) above it. No overlap; every `RunOrigin`
     in this slice's tests uses `..Default::default()`, so #330's field
     doesn't break them.
  5. `engine/src/lib.rs` (`pub mod computer_use`, nanocua seeding at
     `:944`): this branch adds `agent_token_service` after
     `relay_rpc_service` and `run_tokens: None` in `IpcAuth`. No overlap.
  6. `engine/src/rpc.rs` (+114, `McpScopedRpc`'s `COMPUTER_USE_REQUEST`):
     not touched by the stubs; the implementer's per-run service should be
     its own type beside `McpScopedRpc`, not an arm in it.
  7. `engine/src/sessions.rs` (+75): **shared hunk ahead.** Both change the
     controls block (`:946-965`): #330 sets `computer_use` on the origin,
     the implementer here sets `mcp_servers` and a run token. Small; rebase
     by hand.
  8. `crates/rpc/src/lib.rs` (method constants): this branch adds
     `RunTokens` to the `pub use` and a test at the end. No overlap.
  9. `view_settings_mcp.zig` (#330 adds its computer-use card at the end of
     `page`): the implementer adds the page lines after the subtitle and a
     line in `server`; adjacent, not the same lines.
  10. `mcp_server.zig` test block (#330 adds three imports): avoided; this
      branch registers its tests in `tests.zig`.
  11. `tests.zig` (#330 at `:122`): this branch at `:98` and the
      non-Windows block. No overlap.
  12. `docs/mcp.md`: both will rewrite the "what each harness launches
      with" part (`:72-75`, already stale); the implementer here owns the
      per-agent table.
  Beyond hunks: #330's Claude config relies on the token file (no token in
  argv). Slice 4 should settle Claude's token delivery for both (see "Later
  slices").
- **#350 (open, question outcomes).** `tests.zig` (other lines),
  `protocol/desktop/README.md` (both add a table row: a trivial conflict),
  `engine/src/rpc.rs` (doc-host input outcomes; not this slice's lines).
- **#354, #355.** This branch stacks on #355 (which stacks on #354). It uses
  slice 1's user file and status rows and slice 2's `ProposeMcpServer`; a
  change to slice 2's `added` words changes ZT-5's guard half.

## Plan

Layers: **rule** and **vector** (pure Rust), **adapter** (the real ACP
driver against `fake-acp.sh`), **rpc** (the IPC listener), **engine** (a
whole `EngineCore`, recording agents under each harness id, a fake graff,
temp folders), **tool** (the Zig tool server over the scripted `World`),
**UI tree** (nanoui's Tester), **scene**. "Guard" marks a test that passes
on the base.

| Id | The person or caller | Then | Layer | Test | Fails on the base because |
|---|---|---|---|---|---|
| MG-V0 | — | The profile, reserved names, row decisions and agent entries read and write as the vector | vector | `the_profile_reserved_names_and_wire_shapes_are_the_vectors` | guard |
| MG-V1 | — | Every agent there is (a new one fails to compile) has the vector's support | rule, vector | `each_agents_support_is_the_vectors` | stub: no mechanism |
| MG-V2 | Each of 12 agents × 11 servers (stdio, HTTP, OAuth, off, project, imported, session, unknown source, `harness`, `browse`), HTTP advertised or not, own names or not | The vector's decision; every reason reached | rule, vector | `every_agent_and_server_decides_as_the_vector_says` | stub: all `no_mechanism` |
| MG-V3 | — | The clause after "Not given to <agent>: " per agent and reason, with the sign-in command where known | rule, vector | `the_words_for_a_withheld_server_are_the_vectors` | stub: empty |
| MG-V4 | An add of one or several servers, for each agent | None for graff and the test agent; "next message" words; "<name> isn't given to you: …" | rule, vector | `what_an_agent_is_told_after_an_add_is_the_vectors` | stub: none |
| MG-R1 | Two servers with secrets, reordered, renamed, a value or header rotated, an argument added | Same digest reordered, different otherwise, empty for none, no value or name inside | rule | `a_handed_sets_fingerprint_follows_every_value_and_holds_none` | stub: empty |
| AA-1 | Grok (advertises HTTP) runs with a token and two handed servers; then resumes | `session/new` is exactly [the narrow `harness` entry, the command with its env and arguments, the HTTP server with its header]; `session/load` the same | adapter | `grok_is_given_the_narrow_tool_server_and_the_handed_servers_on_new_and_load` | only the HTTP server is sent |
| AA-2 | Grok without HTTP, Devin with and without, Hermes, Antigravity; new and load | Each gets `harness` and the command; HTTP only where advertised | adapter | `each_acp_agent_gets_the_command_and_http_only_where_it_takes_it` | no `harness`, no command |
| AA-3 | Exo (advertising HTTP) with a token and servers; new and load | `[]` | adapter | `exo_is_given_no_server_at_all` | gets the HTTP server |
| AA-G | graff with a token, the browse relay, HTTP advertised, the seam set | `[browse]` exactly, as before | adapter | `graffs_frame_is_unchanged` | guard |
| AA-4 | Grok without a token; Hermes with one; Devin with no origin | No `harness` entry but the command; env exactly chat, token, profile `propose` (port if set); `[]` | adapter | `the_narrow_tool_server_needs_the_runs_token_and_speaks_for_its_chat` | no command, no entry |
| AA-5 | Devin runs with values and a token | The frame carries them all; the agent's argv, its environment, every TRACE log line and `Debug` carry none | adapter | `no_handed_secret_or_token_reaches_argv_env_a_log_line_or_debug` | the frame doesn't carry them |
| AA-6 | The agent fails `session/new` echoing `ACME_TOKEN=<value>`; or prints it and dies | The run's events name acme-wiki and hold no value | adapter, failure | `an_agent_echoing_a_handed_secret_never_shows_it` | the value is in `Done`'s error |
| AA-7 | Synthetic homes and projects with each agent's own files; none; broken ones | Each agent's own names, sorted; user-level only without a project; none for others and broken files | adapter | `each_agents_own_servers_are_read_from_its_own_files` | stub: none |
| ER-1 | A live run token, an unknown one, the same after its run is forgotten; the MCP token | Its own service; refused; refused; MCP unchanged | rpc, refusal | `authenticated_ipc_routes_a_run_token_to_its_own_service_until_it_is_forgotten` | the run tier is never read |
| EA-1 | A Grok turn starts | Handed exactly acme-wiki (command, env, arguments) and acme-board (URL, header), values intact; not OAuth, off, `harness`, imported or project | engine | `a_grok_run_is_handed_the_persons_user_level_servers_with_their_values` | nothing handed |
| EA-2 | Devin, Hermes, Antigravity, Exo, Claude Code, graff turns | Both; the command; the command; nothing; nothing; nothing | engine | `each_agent_is_handed_what_the_rule_gives_it` | nothing handed |
| EA-3 | Grok's own config names acme-wiki | Grok gets only acme-board; Devin both | engine | `an_agents_own_server_of_the_same_name_wins` | nothing handed |
| EA-4 | graff's status hangs 30 s; then fails | Grok starts in under 8 s, handed nothing, each time | engine, failure | `a_graff_that_hangs_or_fails_never_holds_up_an_agents_start` | guard (nothing is read) |
| EA-12 | A Grok turn with handed values ends | No value in any file under the data folder, in the doc or journal | engine | `no_handed_value_reaches_the_engines_files_or_the_chat` | nothing handed (the positive check) |
| EA-5 | Grok and Devin turns; then graff | Each a token of its own, not the engine's, known to the engine; graff's the engine's | engine | `an_agent_other_than_graff_gets_a_token_of_its_own_run` | Grok has the engine's token |
| EA-6 | Grok's token proposes in its chat, in another chat with a turn, and calls 15 other methods | Asked in its chat; another refused, nothing asked there; every other "not permitted"; the call still waits | engine, refusal | `a_run_token_proposes_only_for_its_own_chat_and_does_nothing_else` | no service for the token |
| EA-7 | Hermes's token after its turn ends, after a stop; after a replacement | Live while parked; gone when stopped; the replaced run's gone, the new one's live | engine, state | `a_run_token_dies_with_its_run` | no service |
| EA-8 | Grok parked; a user server added; the next message | A new run, resuming `hs-Grok`, handed the new set | engine, state | `a_changed_set_replaces_a_parked_agent_at_the_next_message` | routed to the parked run |
| EA-9 | Devin parked; the env value rotated; the next message | A new run with the rotated value | engine, state | `a_rotated_secret_replaces_a_parked_agent_at_the_next_message` | routed to the parked run |
| EA-10 | Nothing changed; a project-only change; graff with a user change | The parked run each time | engine, state | `an_unchanged_set_a_project_change_or_graff_keeps_the_parked_run` | guard |
| EA-11 | (B1, A8) Grok proposes `npx -y @acme/notes-mcp` with no scope in a project chat; the person adds | Saved for all projects (`--everywhere`); `reach` is the vector's "next message" words | engine | `a_proposal_from_grok_is_saved_for_all_projects_and_says_when_it_arrives` | saved in the project, no `reach` |
| EA-11b | (B1) The same with `scope: project` | Saved in the project; `reach` "notes-mcp isn't given to you: it's saved in a project, …" | engine | `a_project_proposal_from_grok_is_saved_in_the_project_and_says_it_does_not_reach_it` | no `reach` |
| EA-11c | Hermes proposes `https://mcp.acme.test/notes` as acme-notes; the person adds | `reach` "acme-notes isn't given to you: it's reached over HTTP, which Hermes doesn't take." | engine | `an_http_server_proposed_by_hermes_says_it_does_not_reach_it` | no `reach` |
| EA-13 | Settings lists the project's servers; Grok has its own acme-wiki | Each row's `agents` is the vector row's | engine | `listed_servers_say_what_each_agent_gets` | rows have no `agents` |
| ZT-1 | Lists tools with profile `propose`, an unknown profile, and graff's | Only `propose_mcp_server`; none; the whole catalog | tool | `mcp agents: a propose-only server lists propose_mcp_server and nothing else; an unknown profile lists nothing` | lists 34 |
| ZT-2 | Calls whoami, list_chats, send_message, respond_to_input, show_image, create_chat on a propose-only server; propose on an unknown profile | Each refused; the engine is sent nothing | tool, refusal | `mcp agents: a propose-only server refuses every other tool and sends the engine nothing` | runs whoami |
| ZT-3 | `HARNESS_MCP_PROFILE` unset, `  propose \n`, `everything`, blank | full, propose, none, full | tool | `mcp agents: the profile comes from HARNESS_MCP_PROFILE, and a value this build doesn't know offers nothing` | always full |
| ZT-4 | Resolves its bearer with both token files present, with and without one in its environment | Its environment's always; a narrowed server none; graff's the MCP file (unchanged) | tool, refusal | `mcp agents: a narrowed server never reads a token file; graff's still falls back as before` | reads the MCP file |
| ZT-5 | The engine answers `added` with `reach`; graff's without | The tool's words end with `reach`; graff's "from your next step" (guard half) | tool, vector | `mcp agents: an add is worded by what the engine says reaches this agent, not from your next step` | "from your next step" |
| ZV-1 | Each vector row's decisions | "Used by …" and the "Not given to …" lines exactly | UI words, vector | `desktop mcp-agents vectors: each row's Used by line and Not given lines are the vector's` | stub: null |
| ZV-2 | — | The page's two lines | UI words, vector | `desktop mcp-agents vectors: the page's two lines are the vector's` | stub: blank |
| ZV-3 | — | The profile's name, value and its one tool | tool, vector | `desktop mcp-agents vectors: the narrowed tool server's profile is the vector's` | always full |
| ZU-1 | Opens Settings › MCP servers with five rows carrying `agents` | Within each row's own subtree, its vector "Used by" line drawn exactly once and no other "Used by" line; none in the off row; four rows have one and none is drawn outside a row | UI tree | `mcp agents ui: each row says which agents use it, and an off server says none` | not drawn |
| ZU-2 | Opens acme-board's, acme-calendar's and acme-project's drawers | Each "Not given to" line drawn once at 12 pt, only when open | UI tree | `mcp agents ui: a row's drawer says why each agent that doesn't get it doesn't` | not drawn |
| ZU-3 | Opens the page (Dark), then fullscreen | Each page line drawn once, 11–13 pt; once again in fullscreen | UI tree | `mcp agents ui: the page says once which agents propose servers and which get them, in a window and in fullscreen` | not drawn |
| ZU-4 | An engine whose rows have no `agents`; then one whose rows do | No "Used by", "Not given" or page line; then some | UI tree | `mcp agents ui: an engine that doesn't say what agents get draws no agent lines at all` | the second half |
| ZU-5 | Compares the controls without and with the lines; leaves for Appearance and returns | The same controls; the lines still there | UI tree, state | `mcp agents ui: the agent lines add no control, and stay through leaving Settings and coming back` | no lines |
| MS-A1 | Renders the page in a window and fullscreen, Light and Dark; checks the lines; opens acme-board | Snaps `mcp-agents-window`, `mcp-agents-fullscreen` (Before on the base, After once drawn), then the page lines, two "Used by" lines, no per-row Exo line, the drawer's two lines in fullscreen and in the window | scene | `scenes/mcp-agents.json`, `scenes/mcp-agents-dark.json` | "step 7: not drawn: graff, Grok, Devin, Hermes and Antigravity can propose a server in their chats. Only you can add it." |
| AA-14 | (implementer's) Synthetic Grok and Hermes files whose server holds a command, arguments and an env value | Only the name comes back; no log line holds the value or the command | adapter, privacy | `only_server_names_come_back_from_an_agents_own_file` | stub: no names |
| EA-14 | (implementer's, open question 6) The IPC listener as the engine builds it (`EngineCore::ipc_auth`); a live Grok run's token; the run stopped | Accepted and narrow ("not permitted" for a list); refused after the run; a connection opened during the run can't act after it; the engine's MCP token unchanged | engine, refusal, state | `the_engines_ipc_listener_takes_a_runs_token_only_while_the_run_lives` | stub: `run_tokens` none |
| EA-15 | (implementer's) A user file with an entry that doesn't read, 40 more servers, over 64 KB | Every other server handed, values intact | engine, failure | `a_bad_entry_or_a_file_past_the_paste_limits_drops_nothing_else` | nothing handed |
| EA-16 | (implementer's) Six messages to a parked Grok, the user file unchanged | Routed each time; graff asked for its states at least once and at most a third as often as messages (once, with the cache) | engine, performance | `an_unchanged_set_asks_graff_once_not_on_every_message` | graff never asked |
| EA-17 | (implementer's) Grok's own acme-wiki holds a command, an argument and an env value | Grok isn't handed acme-wiki; the value and command reach no reply, handed server or engine file | engine, privacy | `another_agents_config_is_read_for_names_only` | nothing handed |
| Re-run | slice 1's and 2's guards | MR-1, MR-2, BK-12 (`mcp_server_config`), slice 2's engine suite (`Arrival`, the human-only gate), the proto vectors, every Zig test named "mcp", the browse relay's unit tests, `--test acp` | all | see "Commands" | still pass |

Sizes: rule and vector 6 (1 guard), adapter 8 (1 guard), rpc 1, engine 15
(2 guards), tool 5, UI words 3, UI tree 5, scene 2 files. 43 tests, 39
failing on the base for the reason in the last column, 4 guards passing.
The implementer added AA-14 and EA-14 to EA-17 (five tests, each failing
on the test author's stubs for the reason given), committed before the
implementation.

## Implementer notes (not pinned)

- Read the user file's entries one by one (as `parse_mcp_paste` reads one
  JSON entry), so one bad entry, or a file over the paste limits (32
  servers, 64 KB), doesn't drop the rest; join with graff's status rows by
  name (`source: global`). graff's status failing or hanging: hand nothing,
  bounded well under EA-4's 8 s.
- The fingerprint is needed at every dispatch to a parked agent other than
  graff (`can_route`); cache on the user file's bytes and graff's status if
  `graff mcp status` per message is too slow.
- The adapter's narrow entry: built in `acp/agent_mcp.rs`, joined at the
  session-params site, also in the preview path if a non-graff agent ever
  runs ACP v2. The program: `with_mcp_bridge_program`, else
  `mcp_bridge_program()`; for graff only the latter (AA-G).
- Mask echoed values with the run's handed values (as slice 1's
  `mask_secrets`) in every error and crash message the ACP run emits.
- The run's service: its own type (`ProposeMcpServer` only, `chatId` equal
  to the run's, `Arrival::AgentToken` inner), minted at run start beside the
  browse relay's token, removed in `remove_run`; `EngineCore` implements
  `RunTokens` and `lib.rs` passes it in `IpcAuth`. The lib.rs wiring has no
  test (open question 6).
- `docs/mcp.md` `:72-75` is stale (it says every harness launches with an
  empty config); rewrite it with the per-agent table.

## What the implementer did beyond the plan (reviewer-overturnable)

The orchestrator's rulings on the open questions, each an ordinary default
a reviewer may overturn (A2, A6 and B1 are still for the owner): 1. project
servers are not handed (A2); 2. the narrow server only proposes (A6); 3. B1
stands, and the card shows "Saves to ~/.codegraff/mcp.json" with the usual
user-level note; 4. a graff that hangs or fails hands nothing, silent in the
chat (a log line without values); 5. Settings always names graff and the
four ACP agents; 6. `EngineCore::ipc_auth` builds the listener's bearers and
EA-14 tests it; 7. graff keeps its engine-wide token and file fallback; 8.
an agent config that doesn't read is no names, so everything is handed and
the agent's own merge decides ("Not verified" 9).

- **graff's states are reused**, keyed by the user file's SHA-256 and for at
  most 30 s (`mcp_agents::STATUS_REUSE`): the fingerprint is worked out on
  every message to a parked Grok, Devin, Hermes or Antigravity, from the
  user file (read every time), the agent's own names (read every time) and
  the cached states. A changed user file asks graff again. Asking graff is
  bounded at 3 s (`STATUS_BOUND`). EA-16 holds the shape.
- **When the set can't be told** (graff failed or hung, the user file
  doesn't read) a parked run is kept, not replaced: a passing graff failure
  must not restart an agent without its servers. A fresh start is handed
  nothing.
- **B1 applies to the agents handed servers in their frame** (Grok, Devin,
  Hermes, Antigravity), not to every agent other than graff: the test agent
  (slice 2's suite) keeps slice 2's project default.
- **A run token lives as long as its `RunHandle`**: liveness is "this handle
  is the chat's run" (`SessionsEngine::agent_token_chat`), so nothing is
  added to `remove_run` (#330's hunk); a connection opened during the run is
  refused once the run ends (`AgentRunRpc` checks on every call). Tokens are
  minted only while the engine serves the IPC MCP tier.
- **An off server gets no "Not given" line** (its row already says it is
  off), matching the vector's empty `withheld` for acme-off.
- **Rows from Check all, an action, Remove and Add carry `agents` too**, so
  the lines don't vanish after an action (Add's with the user-level own
  names only: its reply has no project folder).
- **A narrowed `harness mcp` answers `initialize` with its own short
  instructions** (the full ones describe tools it doesn't offer).
- **Masking** moved slice 1's `mask_secrets` rule to
  `harness_proto::mcp_paste::mask_secret_values`, shared by the engine and
  the ACP adapter (which masks `Done`/`Error` events, the setup failure log
  line and the `session/load` fallback with the run's handed values and its
  token).
- **The ACP v2 preview path is unchanged**: only graff runs it; a non-graff
  agent there would get nothing of Harness's (fail closed).

## Later slices (no tests here)

- **Slice 4: Claude Code and Codex.** Mechanism: Claude `--mcp-config` with
  a `0600` temp file (never inline JSON on argv), joined with #330's nanocua
  entry into one config, passed again on every `--resume`; or
  `mcp_set_servers` on the stream-json control channel. Codex: the
  `thread/start` / `thread/resume` `config` map (`mcp_servers.<name>`,
  `tool_timeout_sec` raised past slice 2's 600 s wait, an explicit approval
  mode for `harness`), never `-c` on argv. Risks: Claude already loads a
  project's `.mcp.json` unasked under `--print`; Codex's default 60 s tool
  timeout; a resumed Codex thread may ignore overrides; Claude's name
  precedence for `--mcp-config` is undocumented. Reuses: `decide` (their
  `Mechanism::Later` becomes a real one), the run tokens, the profile, the
  fingerprint, the vector (new `decisions` rows), AA-5/AA-6's checks per
  driver, Settings' lines unchanged.
- **Slice 5: Cursor, OpenCode, Pi.** Cursor: `mcpServers` on `Agent.create`
  / `Agent.resume` through the shim's `run` op (not on `send()`, buggy on
  SDK 1.0.31). OpenCode: the runtime API (`POST /mcp` on 1.x, `PUT
  /api/experimental/mcp/{name}` on 2.x) over the per-run loopback server,
  not `OPENCODE_CONFIG_CONTENT` (readable in the server's environment). Pi:
  ≥0.99's built-in MCP or a shipped `-e` extension reading a `0600` file;
  Pi < 0.99 has no MCP. Risks: the Cursor shim deliberately leaves the
  project source out; OpenCode reads project config unasked; Pi's floor is
  0.85.1. Reuses the same pieces as slice 4.

## Open questions (each with the default taken)

1. **A2:** hand project servers to agents that would otherwise read them
   under their own trust? Default: no.
2. **A6:** give the other agents more of `harness mcp` (rooms, chats)?
   Default: propose only.
3. **B1:** user level by default for a non-graff proposal? Default: yes.
4. **A graff that fails or hangs when asked for states:** say so in the
   chat ("started without your MCP servers")? Default: silent, nothing
   handed, a log line without values.
5. **Only installed agents in Settings' lines?** Default: graff and the
   four ACP agents always (the engine can't cheaply say which are
   installed).
6. **The `lib.rs` wiring of `run_tokens`** is untested; factor the
   `IpcAuth` construction into a function a test can call? Default: the
   implementer does, if small.
7. **graff's own gaps (A7):** move graff to a per-run token and drop its
   file fallback? Default: a later slice; recorded here.
8. **Unreadable agent config (A3):** hand everything (the agent's merge
   decides) or withhold anything whose name could clash? Default: hand.

## Not verified

1. Nothing was run against a real agent: no `initialize`, no session with a
   handed server, for any of graff, Grok, Devin, Hermes, Antigravity, Exo.
2. That each agent starts a handed stdio server, and how each merges a
   handed name with its own (Grok replaces its own with the client's
   [web-src]; Hermes keeps its own [web-src]; Devin, Antigravity unknown).
   A3 doesn't depend on it, since Harness withholds a clashing name.
3. Which agents advertise `mcpCapabilities.http` (Grok [web-src]; Devin
   from its changelog [web-doc]; Hermes none [web-src]; Antigravity
   unknown, and its HTTP servers need `--process-per-session`, not passed).
   Settings may list a remote server as used by Grok or Devin before their
   handshake shows they take it.
4. Each agent's own deadline for a handed server's handshake, and for a
   tool call (slice 2's proposal waits up to 600 s).
5. The formats inside each agent's own config (`own_server_names`): Grok's
   `[mcp_servers.<name>]`, Devin's and Antigravity's `mcpServers`, Hermes's
   `mcp_servers`; only Grok's and Devin's file paths are from their own
   `--help`.
6. That a replaced Grok, Devin, Hermes or Antigravity run resumes its
   session with `session/load` and the new servers (the fake shows Harness
   sends them).
7. What each agent logs of a handed `env` or header itself.
8. That `graff mcp status --json`'s `source` is `global` for every server
   in the user file, and `auth: oauth` for every server that needs a
   sign-in.
9. What each agent does with a handed server whose name its own config
   also has, when that config didn't read (Harness then hands it).
10. ZU-1 as first written couldn't pass: the vector gives acme-calendar and
    acme-project the same line, "Used by graff", so it is drawn twice on the
    page while the test asked each line to be drawn once. The implementer
    left it failing; the test author corrected it (the vector unchanged): the
    count is now per row, inside the subtree that holds the row's name (the
    child of the container all five rows share). A page-wide count per line
    would have passed a view drawing acme-calendar's line twice and
    acme-project's not at all; the per-row count fails it. Checked against
    four temporary view mutants, none committed: that one, every line drawn
    twice in its row, acme-board's line dropped, and "Used by graff" drawn on
    acme-off. ZU-1 failed on each. It is no longer an open item.

## Commands

From the worktree's root (Rust, each its own call) and `apps/nano` (Zig):

```bash
export CARGO_TARGET_DIR=$PWD/target CARGO_INCREMENTAL=0
scripts/heavy-build.sh cargo test -p harness-proto --test mcp_agents_vectors
scripts/heavy-build.sh cargo test -p harness-adapters --test acp_agent_mcp
scripts/heavy-build.sh cargo test -p harness-rpc --lib authenticated_ipc
scripts/heavy-build.sh cargo test -p harness-engine --test mcp_agents
# guards
scripts/heavy-build.sh cargo test -p harness-adapters --test acp
scripts/heavy-build.sh cargo test -p harness-adapters --lib acp::
scripts/heavy-build.sh cargo test -p harness-engine --test mcp_server_config
scripts/heavy-build.sh cargo test -p harness-engine --test mcp_propose
scripts/heavy-build.sh cargo test -p harness-engine --lib browse_link
scripts/heavy-build.sh cargo test -p harness-proto --test mcp_propose_vectors --test mcp_paste_vectors

cd apps/nano
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="mcp"   # the new tests and every MCP one
zig-out/bin/test 2>&1 | cat
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents.json /tmp/mcp-agents-snap
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents-dark.json /tmp/mcp-agents-snap-dark
```
