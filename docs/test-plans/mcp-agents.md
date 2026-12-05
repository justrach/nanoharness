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

Sources: the research pass (a scratch note, not kept in the repository,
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
| MG-R2 | (breaker) Reverses the handed list itself; changes the command, the URL, an env variable's name; splits the same characters into other arguments | The same digest reversed; a different one for each change | rule | `a_handed_sets_fingerprint_is_order_free_over_the_list_and_follows_every_field` | — (kills P9, P10, P12, P13) |
| MG-V4b | (breaker) An add, for every agent not handed servers in its frame, whatever was decided | No words | rule | `an_agent_not_handed_servers_in_its_frame_is_told_nothing_after_an_add` | — (kills P14) |
| AA-15 | (breaker) Grok fails `session/new` echoing, in turn, the run's token, the env value, the flag's value and the header's | No event and no log line carries it; the error still names acme-wiki | adapter, failure | `an_agent_echoing_any_handed_value_or_its_token_shows_it_nowhere` | — (kills A1, A2, A3) |
| AA-16 | (breaker) Devin's `session/load` fails echoing the env value | The fallback is taken; no event and no log line carries it | adapter, failure | `a_failed_session_load_echoing_a_handed_value_shows_it_nowhere` | — (kills A5) |
| AA-17 | (breaker) Hermes's turn fails echoing the env value (`scenario:turn-error-echo`) | The error reaches the person; no event carries the value | adapter, failure | `a_turn_that_fails_echoing_a_handed_value_shows_it_nowhere` | — (kills A4) |
| AA-18 | (breaker) Grok with an empty run token | No narrow tool server entry; the handed command still | adapter, refusal | `an_empty_run_token_gets_no_narrow_tool_server` | — (kills A7) |
| AA-19 | (breaker) Grok's file has `[[mcp_servers.acme-list]]`; Devin's file is past 1 MB | acme-list is no name; Devin's file isn't read | adapter | `an_array_of_tables_names_no_server_and_a_config_past_a_megabyte_is_not_read` | — (kills A9, A10) |
| EA-18 | (breaker) Grok's run token calls every method in `harness_rpc::methods` (read from its source) but propose, for its own chat | Each "not permitted" | engine, refusal | `a_run_token_is_refused_every_method_but_propose` | — (kills E1) |
| EA-19 | (breaker) A message to a parked Grok, nothing changed; to a parked graff after a user change; to the parked Grok when the user file changed and graff fails | The same run each time (compared by run, not by a count of runs) | engine, state | `a_parked_run_is_kept_when_nothing_changed_for_graff_and_when_the_set_cant_be_told` | — (kills E5, E8) |
| EA-20 | (breaker) The user file has acme-unlisted, which graff's states don't list | Not handed | engine | `a_user_server_graff_doesnt_list_is_not_handed` | — (kills E7) |
| EA-21 | (breaker) Grok's own project file (`./.grok/config.toml`) names acme-wiki | Grok's run there isn't handed it; Settings' row says `agent_has_own` for Grok | engine | `an_agents_own_server_in_its_project_file_wins_in_the_run_and_in_settings` | — (kills E15) |
| ZT-6 | (breaker) `initialize` on a propose, an unknown and a full profile | Each its own instructions | tool | `mcp agents: a narrowed server's initialize describes only what it offers` | — (kills Z5) |
| ZU-6 | (breaker) An off row whose `agents` say graff and Grok use it | No "Used by" line | UI tree | `mcp agents ui: an off server draws no Used by line even when its row says an agent uses it` | — (kills Z10) |
| DA-1 | (breaker, defect) Grok's servers written as an inline table under `[mcp_servers]`, and as dotted keys | Their names are read | adapter | `groks_servers_written_as_inline_tables_or_dotted_keys_are_its_own_too` | **fails now**: no name is read |
| DA-2 | (breaker, defect) A multi-line string elsewhere in Grok's config | Its servers' names are still read | adapter | `a_multi_line_string_in_groks_config_hides_none_of_its_servers` | **fails now**: the whole file reads as no names |
| DA-3 | (breaker, defect) The agent dies printing a 745-byte line that starts with a handed value | No part of the value shows | adapter, failure | `a_handed_value_cut_by_the_stderr_tail_shows_no_part_of_it` | **fails now**: its last 30 characters show |
| DE-1 | (breaker, defect) The person adds a user server while Grok's turn runs, then sends a message | It steers the running turn | engine, state | `a_message_while_the_turn_runs_steers_it_even_when_the_set_changed` | **fails now**: the working turn is interrupted and replaced |
| DE-2 | (breaker, defect) graff lists acme-lan (`http://192.168.20.7:8080/mcp`), which the user file's reader refuses | Settings says no agent is given it | engine | `settings_doesnt_say_an_agent_uses_a_server_harness_cant_hand_it` | **fails now**: "give" for Grok and Devin |
| DE-3 | (breaker, defect) The person switches acme-wiki off in Settings; Grok starts within 30 s | Grok isn't handed it | engine, refusal | `a_server_switched_off_in_settings_is_not_handed_at_the_next_start` | **fails now**: handed, values and all |
| MG-V5 | (design revision B1) A person's `Acme-Wiki`/`ACME-WIKI` beside Grok's own `acme-wiki`, `acme-wiki` beside Devin's `Acme-Wiki`, `Harness`, `BROWSE`, `Browse`; guards `acme-wiki-2`, `harness-notes`, graff | `agent_has_own` / `reserved_name` as an exact clash; the guards given or read | rule, vector (`caseDecisions`) | `a_name_differing_only_in_letter_case_clashes_as_an_exact_one` | **fails now**: 6 of 9 given |
| MG-M1 | (design revision B2) An agent echoes a handed value percent-encoded with upper, lower and mixed hex digits | Masked every time; the server still named | rule | `a_handed_value_echoed_percent_encoded_in_either_hex_case_is_masked` | **fails now**: lower and mixed show |
| EA-6 (repaired) | Another chat's proposal on a run token | Refused at once; a let-through call fails after 10 s instead of hanging | engine, refusal | `a_run_token_proposes_only_for_its_own_chat_and_does_nothing_else` | guard (shown failing in 10.3 s with E3, the `chatId` check dropped) |
| ZV-1 (changed) | (M1, M3, S3, S6) Each vector row's name, decisions and state; the "Used by" line through `usedByFor` with the row's name, as the page draws it (corrected: it called the name-less `usedBy`, which no code can pass for `harness` and `browse`) | The revised "Used by" line and the drawer's lines, a sign-in's command apart | UI words, vector | `desktop mcp-agents vectors: each row's Used by line and Not given lines are the vector's` | **fails now**: 15 differences (corrected runner: kills `usedByFor` ignoring the name, 2 rows) |
| ZV-2 (changed) | (S5) — | The page's two new lines, who gets servers first | UI words, vector | `desktop mcp-agents vectors: the page's two lines are the vector's` | **fails now**: the old lines |
| ZV-4 | (S1, S2) `foreignRows`: no reason, an unknown reason, none used, none reported | "Harness can't tell why", "Used by no agent", no line | UI words, vector | `desktop mcp-agents vectors: a row from another engine's version is worded as the vector's foreign rows` | **fails now**: "can't tell where it's saved", no "Used by no agent" |
| ZD-1 | (S2) A page with acme-nobody (agents reported, none uses it), acme-old (no `agents`), acme-wiki | "Used by no agent" once; no line for acme-old | UI tree | `mcp agents ui: an enabled server no agent uses says Used by no agent, and an older engine's row says nothing` | **fails now**: not drawn |
| ZD-2 | (M2) Light and Dark, opaque surface; the rows, then each of three drawers | Every "Used by", "Not given to" and page line ≥ 4.5:1 on the surface it's drawn on (`design_canvas.measure`, backgrounds composited from the window down) | UI tree | `mcp agents ui: the agent lines reach 4.5 to 1 on their surface in Light and Dark` | **fails now**: Light 3.19:1 (rows), 3.84:1 (drawers); Dark 3.96:1, 4.40:1 |
| ZD-3 | (M3) acme-calendar's drawer; click each command | No command inside a sentence; each command its own mono text below its sentence; a click copies exactly it, `copy_feedback` on its box with the success mark; Hermes and Antigravity share one line with none | UI tree | `mcp agents ui: a sign-in's command is drawn on its own line in mono and copies on click` | **fails now**: the command is in the sentence |
| ZD-4 | (S4) acme-board with a tool, its drawer open | "Other agents" once, size, weight and colour of "Available tools"; the first line 8 px below it | UI tree | `mcp agents ui: a drawer's withheld lines sit under an Other agents heading styled as Available tools` | **fails now**: no heading |
| ZD-5 | (S5) The page in a project | Between the title and the filters, exactly the new subtitle and the two page lines, in order; nothing says "graff starts" or "for now" | UI tree | `mcp agents ui: the page explains itself in three lines: the subtitle, who gets servers, who proposes them` | **fails now**: the old three |
| ZD-6 | (S7) 760 px window; long names with a long `npx` command (Reconnect), a long URL with Apps and Reconnect, with Sign in and Reconnect | Each name and origin ends before the row's first button and, if cut, ends in "…" (or an ellipsis truncation) | UI tree | `mcp agents ui: a long name or origin is cut with an ellipsis before the row's buttons in the narrowest window` | **fails now**: 6 texts run under the buttons |
| ZD-7 | (S8) The list's answer held, then delivered | The filters land no more than 4 px below where the loading cards stood | UI tree, state | `mcp agents ui: the page lines keep their room while the list loads, so the list doesn't jump down` | **fails now**: moves down 87.5 px |
| ZD-8 | (P1) The page | "Used by" 4 px under the line above it | UI tree | `mcp agents ui: the Used by line is 4 px under the line above it` | **fails now**: 3 px |
| ZD-9 | (P2) acme-wiki's and acme-project's drawers | "Saved to " then `~/.codegraff/mcp.json` / `<project>/.mcp.json` in mono (a mono span, or mono text beside the words) | UI tree | `mcp agents ui: a drawer says Saved to with the path in the mono face` | **fails now**: "Saved for all your projects (…)" |
| ZD-10 | (P2) A proposal card saving to `~/.codegraff/mcp.json` | "Saves to " then the path in mono | UI tree (`tests_ui_mcp_propose.zig`) | `mcp agents ui: the proposal card says Saves to with the path in the mono face` | **fails now**: one plain text |
| MS-A2 | (all) Both themes: the new copy, the sign-in and project drawers, the Off filter, 760 px; a Grok proposal's card | `expect`s for the new copy; snaps `mcp-agents-signin-drawer`, `-project-drawer`, `-off`, `-narrow`, `mcp-agents-propose-card` (and `-dark`) | scene | `scenes/mcp-agents.json`, `-dark.json`, `mcp-agents-propose.json`, `-propose-dark.json` | **fails now** at step 7: the new subtitle (the propose scenes pass: their copy isn't new) |
| DE-3b | (implementer's) graff switches acme-wiki off itself (`mcp-state.json` changes, not through Harness); Grok starts within 30 s | Grok isn't handed it | engine, refusal | `a_server_switched_off_with_graff_itself_is_not_handed_at_the_next_start` | — (shown failing with the switch file left out of the reuse key) |
| DE-2b | (implementer's) graff lists acme-lan, which the user file's reader refuses | Settings' row is the vector's `acme-lan` row: `unreadable` for Grok and Devin | engine, vector | `a_server_harness_cant_read_is_listed_as_the_vectors_unreadable_row` | — |
| AA-20 | (implementer's) Every form TOML gives a table, across multi-line strings and arrays, CRLF, quoted and escaped keys; arrays of tables, an array's inline tables and plain values; ten broken files | The seven server names; none for each broken file | adapter (unit) | `the_toml_reader_names_every_table_toml_can_write_and_nothing_else` | — |
| MG-M2 | (implementer's, DA-3's rule) A value's end at a cut head, its start at a cut tail, both, a percent-encoded end | Masked however short; uncut text kept | rule (unit) | `a_cut_value_is_masked_at_the_edge_it_was_cut_at` | — |
| ZT-7 | (implementer's, Z6) `harness mcp`'s engine link set up from its environment (`mcp_server.engineLink`) with both token files present: propose and an unknown profile without a token, propose with one, graff's | No bearer; no bearer; the run's; the MCP file's | tool, refusal | `mcp agents: harness mcp's engine link, set up from its environment, gives a narrowed server no token file` | — (shown failing with Z6 applied) |
| ZV-5 | (implementer's) Each vector row and foreign row, with the row's name as the page passes it (`usedByFor`) | Its "Used by" line, the reserved names' rows ("a server called harness") included | UI words, vector | `desktop mcp-agents vectors: with the row's name, each row's Used by line is the vector's` | — |
| ZU-7 | (test author's correction) A page with `harness`, `browse` (identical decisions, four `reserved_name`) and acme-wiki | In each row's own subtree, its vector "Used by" line ("… a server called harness", "… called browse") exactly once and no other; three lines on the page | UI tree | `mcp agents ui: a row withheld for a reserved name names that server in its Used by line` | — (shown failing with the view calling the name-less `usedBy`, which no other test caught) |
| AA-21 | (third visit, A1) Grok's config near the 1 MB cap: a 32-part header then plain lines; 32-part dotted keys on every line; arrays 32 parts deep; a 3000-part header; a 33-part key; a key part past 4 KiB | The first three read their one name within ten times a plain file of the same size and 5 s; the last three are refused at once; a 4 KiB part (a long path as a key) is read | adapter (unit), performance | `a_deep_or_long_key_near_the_size_cap_reads_in_time_linear_in_the_file` | **failed on `88006460`**: "a 32-part header, then plain lines: the read took longer than 5s" |
| EA-22 | (third visit, A2) Grok parked; the person switches acme-wiki off through Harness; graff then fails; the next message | The parked run is replaced, the new one handed nothing | engine, state | `a_graff_failure_after_a_change_through_harness_replaces_the_parked_run_and_hands_nothing` | **failed on `88006460`**: the same run (it kept acme-wiki) |
| EA-23 | (third visit, A2) graff fails at a start, then answers; a second start | The second start is handed acme-board and acme-wiki | engine, state | `a_graff_failure_is_not_reused_once_graff_answers` | **failed on `88006460`**: handed `[]` (the failure reused) |
| EA-24 | (third visit, A3) graff's answer to a start's question is held (a FIFO gate) while the person switches acme-wiki off through Harness, then released; a second start | The second start is handed acme-board only | engine, state | `a_states_answer_that_lands_after_a_change_through_harness_is_not_reused` | **failed on `88006460`**: handed acme-wiki too |
| EA-25 | (third visit, A6) Two messages to Grok in a chat with no run, the first's start held on graff (the gate) | One run drives the chat; any other is stopped | engine, state | `two_messages_racing_into_a_chat_leave_one_run_driving_it` | **failed on `88006460`**: timed out, two live runs (the first orphaned) |
| AA-22 | (third visit, A4) Grok refuses a setting (`session/set_config_option`), refuses a steer (`_session/steering`), and sends a request Harness doesn't handle, each echoing a handed value | No event and no log line carries the value; each refusal is still logged | adapter, failure | `an_agents_refusal_of_a_setting_or_a_steer_or_its_odd_request_logs_no_handed_value` | **failed on `88006460`**: each of the three log lines carried it |
| MG-M3 | (third visit, A5) Two values, one's end the other's start, in either order; a shorter one | One mask over both, no remainder | rule (unit) | `overlapping_values_leave_no_remainder_of_either` | **failed on `88006460`**: `x synthetic-abcdef-••• y` |
| MG-M4 | (third visit, A5) Env `DEBUG=1`, `LEVEL=trace`, `MODE=verbose`, `ACME_API_KEY=42`, `acme_token=z7`, a key-like flag's `k9`, headers `X-Trace: on`, `Authorization: ab`, a URL's `v=2` | "1", "trace", "on", "2" kept; "verbose", "42", "z7", "k9", "ab" masked | adapter (unit) | `a_short_value_is_masked_only_when_its_name_says_it_is_a_secret` | **failed on `88006460`**: `exit status: •••; ••• •••; v•••; …` |
| ZV-2 (changed) | (third visit, B1) — | The vector's two new lines, `pageEveryProject`, `pageWithoutAgents`, `reconnectTip` | UI words, vector | `desktop mcp-agents vectors: the page's two lines are the vector's` | **failed on `88006460`**: the old lines |
| ZV-1 (changed) | (third visit, B5) acme-calendar's row | One line for Grok and Devin with both commands | UI words, vector | `desktop mcp-agents vectors: each row's Used by line and Not given lines are the vector's` | **failed on `88006460`**: three lines, no commands |
| ZD-11 | (third visit, B1) Hover Reconnect | Its tooltip is the vector's `reconnectTip`; the page doesn't say it | UI tree | `mcp agents ui: Reconnect's tooltip says it refreshes the tools the next turn sees` | **failed on `88006460`**: no tooltip |
| ZD-12 | (third visit, B2) 760 px; acme-wiki, acme-board, acme-calendar (Sign in), acme-project | Every row: its scope pill and host (or "stdio") on the name's line, the host 8 characters at least; Reconnect a 32 pt target, named "Reconnect <name>" when its icon alone | UI tree | `mcp agents ui: in the narrowest window every row keeps its scope and at least 8 characters of its host` | **failed on `88006460`** |
| ZD-13 | (third visit, B3) acme-wiki's drawer, Light and Dark | The drawer's fill darker than its row's; a button's border contrasts with the drawer at least as with the row | UI tree | `mcp agents ui: an open drawer recedes from its row in Light and Dark, and its buttons' borders stay visible` | **failed on `88006460`**: Dark's drawer lighter |
| ZD-2 (extended) | (third visit, B4) acme-board's drawer with a tool | "Other agents" and "Available tools" ≥ 4.5:1 too | UI tree | `mcp agents ui: the agent lines reach 4.5 to 1 on their surface in Light and Dark` | **failed on `88006460`**: about 3.1:1 and 3.8:1 |
| ZD-14 | (third visit, B5) acme-calendar's drawer | Each command's control ≥ 32 pt tall, the chip 24, its words 5 px under the sentence; the two chips 4 px apart | UI tree | `mcp agents ui: a sign-in command is a 32 pt target, its words unmoved, and two chips stand 4 px apart` | **failed on `88006460`** |
| ZD-15 | (third visit, B6) An older engine's list held, then delivered | The filters move no more than 4 px either way | UI tree, state | `mcp agents ui: an older engine's list doesn't move when it arrives` | **failed on `88006460`**: moved up |
| ZD-16 | (third visit, B7) 3 tools on, 1 off; the Off filter | "1 tool", not "4 tools" | UI tree | `mcp agents ui: the tools count counts the rows the filter shows` | **failed on `88006460`** |
| MA-B9 | (third visit, B9) A row with apps | No Apps control or text on the row; opening its drawer by pointer lists its apps (`McpAppList`); closed, then opened by keyboard on its disclosure control ("Show <name>'s details") | UI tree | `settings audit MCP a row has no Apps button: opening its drawer lists its apps, by pointer or keyboard` (`view_settings_mcp.zig`) | **failed on `88006460`** |
| MS-A3 | (third visit, B1, B5, B7, B8) Both themes: the new copy and sign-in line, the Off count; a page of acme-nobody, acme-unsure and a long name, its drawer, 760 px | `expect`s; snaps `mcp-agents-edge`, `-edge-unsure`, `-edge-narrow` (and `-dark`) | scene | `scenes/mcp-agents.json`, `-dark.json`, `mcp-agents-edge.json`, `-edge-dark.json` | **failed on `88006460`** at the new copy |
| Re-run | slice 1's and 2's guards | MR-1, MR-2, BK-12 (`mcp_server_config`), slice 2's engine suite (`Arrival`, the human-only gate), the proto vectors, every Zig test named "mcp", the browse relay's unit tests, `--test acp` | all | see "Commands" | still pass |

Sizes: rule and vector 6 (1 guard), adapter 8 (1 guard), rpc 1, engine 15
(2 guards), tool 5, UI words 3, UI tree 5, scene 2 files. 43 tests, 39
failing on the base for the reason in the last column, 4 guards passing.
The implementer added AA-14 and EA-14 to EA-17 (five tests, each failing
on the test author's stubs for the reason given), committed before the
implementation.
The breaker added 13 tests that kill surviving mutants (MG-R2, MG-V4b,
AA-15 to AA-19, EA-18 to EA-21, ZT-6, ZU-6) and 6 that pin defects and
**fail now** (DA-1 to DA-3, DE-1 to DE-3), left failing for the
implementer; see "Mutation pass" and "Attack pass". The fixture gained
`scenario:turn-error-echo`, and its `.echo-secret` reply no longer races
the agent's exit.
The third visit added 18 rows (AA-21, AA-22, EA-22 to EA-25, MG-M3,
MG-M4, ZD-11 to ZD-16, MA-B9, MS-A3, and ZV-1, ZV-2 and ZD-2 changed),
each committed failing on `88006460` before its fix (see "Third visit").
The fixtures gained `.config-echo`, `.steer-echo` and
`scenario:server-request-echo` (fake ACP agent) and a FIFO gate on
`graff mcp status` (fake graff), so a race is ordered by the test.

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

### Second visit (the breaker's defects, Z6, the design revision)

- **graff's reused states** are keyed on the user file's bytes and graff's
  switch file's (`~/.codegraff/mcp-state.json`, where `graff mcp
  enable|disable` keeps the switch), and dropped at once by a switch, Add,
  Remove, sign-in or reconnect through Harness (`McpServerAction`,
  `AddMcpServer`, `RemoveMcpServer`, a proposal's Add): DE-3, DE-3b. EA-16's
  shape holds (unchanged messages still ask graff once).
- **A message while the turn runs** routes as a steer without working the
  handed set out at all (`dispatch_inner` skips `current_mcp` while
  `turn_in_flight`): DE-1. The changed set waits for the next start, which
  is a parked run's next message.
- **A server Harness can't read** (graff lists it as `global`; the user
  file's reader refuses its entry) is withheld in Settings with a new
  reason, `unreadable` ("Harness can't read how it's set up, so it can't
  hand it on"), the engine's alone: `decide` never gives it (it can't see
  the file), so MG-V2's "every reason" count stays 11 over `decide`'s
  reasons. The vector gains `clauses.unreadable`, four `withheldWords`
  cases, `settingsClauses.unreadable`, `rowReasons.unreadable` and two
  `rows` (acme-lan, acme-unread); EA-13 skips rows its engine doesn't list.
  `reach` (after an Add) doesn't apply it: what was just added went through
  the paste parser. DE-2, DE-2b.
- **Grok's TOML** is read by a structure reader written here
  (`agent_mcp::toml`), not a crate: no TOML parser is in the workspace's
  dependency tree (`Cargo.lock` has none) and nothing may be fetched. It
  reads the whole document (strings of all four kinds, arrays, inline
  tables, dotted keys, dates, CRLF, escapes), keeps only key paths and
  returns only the names; nesting past 64 levels, and anything that isn't
  TOML, is no names. AA-14, AA-19 and EA-17 hold; the 1 MB bound is
  unchanged. DA-1, DA-2, AA-20.
- **The stderr tail** holds the run's handed values (`StderrTail::hide`)
  and masks them when it is read, each kept line with what was cut from it
  (`TailLine::head_cut`, `tail_cut`), then the joined tail's own cut edge
  again: `mask_secret_values_cut` masks a value's end at a cut head or its
  start at a cut tail however short. DA-3, MG-M2.
- **DA-3 was flaky under load (5 of 360 parallel runs)**, not in what it
  pins: the value never showed, but its first assertion ("exited
  unexpectedly") lost a race when the agent's stdout closed a moment
  before its exit was reapable, and the setup failure was worded as "app-
  server exited before responding; stderr: …". The setup-failure path now
  waits up to 500 ms for the child's exit before wording it, so a child
  that died says so whichever side noticed first (`acp/mod.rs`, the
  "agent setup failed" branch). 0 of 360 parallel runs fail after.
- **Masking matches a percent-encoding in either hex case** by comparing
  the text and the values with the two digits after each `%` upper-cased
  (indices unchanged): MG-M1.
- **Clashes ignore ASCII letter case** (`eq_ignore_ascii_case`) for the
  reserved names and the agent's own: MG-V5.
- **Settings' words**: the desktop words a decision this build doesn't
  know, or one with no reason, as "Harness can't tell why"; Hermes's and
  Antigravity's sign-in is `sign_in_no_login`; `usedByFor` takes the row's
  name (for "a server called harness"). The view: "Other agents" is the
  drawer's first part, under the row's "Used by" line it explains, then
  Apps and the tools, then "Saved to" and Remove. A sign-in command is a
  quiet mono chip that copies on click (a control named "Copy <command>",
  keyboard-activated too) with the tool rows' feedback. While the list
  loads, the page lines' room is kept with a blank of their measured
  height, never their words (an older engine can't back them). A stdio
  server's command is drawn in the mono face (DESIGN: commands shown as
  code), beside the state when it has 140 px, else on a line of its own;
  a long name and host share the room, the host capped at 40 % when both
  must be cut. The meta line, the "Used by" line and the drawer's lines
  use the muted colour at full strength.

- **ZV-1 was wrong for the `harness` and `browse` rows, and is corrected
  (test author).** Its runner called `usedBy(a, decisions, state)` with no
  server name, but the vector's `rowReasons.reserved_name` is "Harness
  already gives agents a server called {name}": the two rows' inputs to
  it are identical (graff reads it, four `reserved_name`, no state), their
  expected lines differ by the name, so no function of those inputs passes
  both. The runner (`rowWrong`, shared with ZV-4) now calls
  `usedByFor(a, name, …)`, the function the page draws with; every row
  and every assertion stay, the vector's words unchanged. ZV-5's checks
  are now a subset of ZV-1's and ZV-4's together (the "Used by" line of
  `rows` and `foreignRows`); it is kept. Shown to discriminate: with
  `usedByFor` ignoring the name, ZV-1 and ZV-5 fail (the two rows); with
  the view calling the name-less `usedBy`, no vector test can see it and
  no UI test drew those rows, so ZU-7 was added and fails with it.

### Third visit (a code review and a second design review)

Each finding was checked before it was fixed, and each fix came after a
test that failed on `88006460` for the finding's reason (the rows above,
"third visit"). What was decided:

- **A1, Grok's TOML.** The structure reader keeps, of each table path,
  only its first two parts (as ids of the key parts it read, each kept
  once) and its length: nothing is cloned per line or hashed twice, so the
  read is linear in the file's size. A key of more than 32 parts, or a part
  past 4 KiB, refuses the file (no names, as a file that isn't TOML); 4 KiB
  keeps a long project path as a key readable. Every agent config, the
  user file and graff's switch file are read on tokio's blocking pool
  (`mcp_agents::off_worker`), from `for_run`, `attach_decisions` (now
  async, as `with_agents` is) and `reach`. AA-21 is the shape test; no
  test pins the blocking pool itself.
- **A2, a failing graff.** A failure is never reused: the next start asks
  graff again (bounded at 3 s), so a hung graff now costs each message to a
  parked agent up to 3 s instead of being remembered for 30 s. Open
  question 4's decision stands (silent, nothing handed): "can't tell" keeps
  a parked run only while nothing was changed through Harness since the
  run was handed its set (`HandedSets::generation`, counted by
  `forget_states`, kept in `RuntimeConfig::mcp_generation`); after such a
  change it reads as the empty set, so a run holding servers is replaced
  and the new one handed nothing. A change made outside Harness (EA-19's
  third case) still keeps the parked run.
- **A3, a late answer.** `status_rows` keeps graff's answer only if the
  generation is the one it asked at. The test holds graff's answer on a
  FIFO the fake reads (`status-gate`), so the order is the test's, with no
  sleep.
- **A4, log lines.** The refused `session/set_config_option` and
  `_session/steering` lines are masked with the run's handed values. A
  sweep of `acp/mod.rs`, `agent_mcp.rs` and `stdio.rs` found one more
  agent-supplied string reaching a log: an unhandled request's method,
  logged by `handle_server_request`, which has no mask; it now logs no
  method. Every other error an agent's words reach (setup, the
  `session/load` fallback, a turn's `Done`/`Error`, a crash) was already
  masked.
- **A5, what is masked.** A handed value is masked whole when it has 6
  characters or more, or its name looks like a secret's (`key_like`: key,
  token, secret, password, passwd, auth, credential, any case); a key-like
  flag's value, a URL's sign-in and the run's token always
  (`McpServerDraft::values_to_mask`, `mcp_paste::worth_masking`). The
  stderr tail's cut-aware masking uses the same values. Masking is now by
  stretches: every match of every spelling, and a cut edge, is a stretch,
  and overlapping or touching stretches are masked as one, so when one
  value's end is another's start nothing of either shows. Slice 1's
  masking of graff's own errors still masks every secret value whatever
  its length (unchanged here; a follow-up).
- **A6, two dispatches for one chat** were not serialised: both could find
  no run, both start one, and the first's handle was overwritten (its
  process left running, out of Stop's reach). A per-chat async lock
  (`Inner::dispatch_turns`) is held from the routing decision to the run's
  insert; a routed steer lets go as it returns. It is held across
  `interrupt_for` (bounded at 5 s), so a replacement waits for the old run
  to settle; the whole engine suite passes with it.
- **A7.** The plan names no local scratch path.
- **B1.** The page's copy is the vector's two lines (`page`, `{project}`
  filled; `pageEveryProject` without a project). Reconnect's tooltip says
  what it refreshes (`reconnectTip`).
- **B2, B9.** The row's Apps button is gone (DESIGN rule 3: the drawer's
  apps section does the same). What it did is kept: opening a drawer, by
  its row or by its disclosure, lists the server's apps once (again after
  a failure), as the button did, while the page can act; "Look for apps"
  stays in the drawer. The disclosure is now a control of its own (32 pt,
  "Show <name>'s details"), so the drawer, and so the apps, open by
  keyboard too: before, only the Apps button reached them by keyboard.
  One layout rule for every row: the name, the scope pill and the host (or
  "stdio") on the first line; a long host is cut with "…" first, to 8
  characters at least, then the name; the pill never gives. When any row
  shown can't keep 120 pt of its name, its pill and 8 characters of its
  host beside whole buttons, every row's Reconnect (and a waiting row's
  Sign in) is its icon alone, 32 pt, named and tipped "Reconnect <name>"
  ("Sign in to <name>"), so the rows at one width look alike. Reconnect
  alone wasn't enough: at 760 px a row waiting for a sign-in still cut
  acme-calendar to "ac…". A stdio row keeps its command on the line under
  the state when it has less than 140 pt beside it, as before.
- **B3.** The drawer's fill darkens in Dark (black at 16 %), as Light's
  does, so it recedes in both; ZD-13 measures it and compares a drawer
  button's edge with a row button's.
- **B4.** "Other agents" and "Available tools" use the muted colour at full
  strength. The tools count beside "Available tools", the drawer's "Apps"
  heading, the badges and the filter counts predate this slice and are
  left as they were (follow-ups).
- **B5.** Agents whose sign-in command Harness knows share one sentence
  ("Not given to Grok or Devin: each keeps its own sign-in. Add
  acme-calendar to each, then run:"), their commands as chips under it, 4 px
  apart side by side; where they don't fit side by side, one under the
  other 8 px apart, so their 32 pt targets don't overlap. Each chip is
  still drawn 24 pt tall: its target is 4 pt taller above and below,
  offset back by 4, so nothing moved. The vector's withheld lines carry
  `commands` (a list) instead of `command`.
- **B6.** From an engine that reports no `agents`, the first line is drawn
  without its claim about the rows (`pageWithoutAgents`) and the rest of
  the two lines' room is kept as a blank, so the list stays where the
  loading cards stood; the same while loading.
- **B7.** The tools count counts the rows the filter shows.
- **B8.** `scenes/mcp-agents-edge.json` (and `-dark`): "Used by no agent",
  "Harness can't tell why" and its drawer, and a long name cut at 760 px.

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

## Mutation pass (breaker)

On `77d58371`, one mutant at a time in the working tree, each restored
with `git checkout` before the next and none committed. "Killed" names
the test that failed; a survivor got a test that fails with it and
passes without it (shown both ways, then twenty runs), or a reason it is
equivalent. Narrow targets: `-p harness-proto --test mcp_agents_vectors`,
`-p harness-adapters --test acp_agent_mcp`, `-p harness-engine --test
mcp_agents`, `-p harness-rpc --lib authenticated_ipc`, and the Zig tests
named "mcp".

| # | Where | The change | Result | Killed by, or what was done |
|---|---|---|---|---|
| P1 | `mcp_agents.rs` `decide` | The off check dropped | killed | MG-V2 |
| P2 | `decide` | `"project"` given | killed | MG-V2 |
| P3 | `decide` | an unknown source given | killed | MG-V2 |
| P4 | `decide` | The reserved-name check dropped | killed | MG-V2 |
| P5 | `decide` | The OAuth check never matches | killed | MG-V2 |
| P6 | `decide` | `Advertised` takes HTTP only once advertised (`== Some(true)`) | killed | MG-V2 |
| P7 | `decide` | The agent's own names ignored | killed | MG-V2 |
| P8 | `support` | Hermes and Antigravity take HTTP when advertised | killed | MG-V1, MG-V2 |
| P9 | `fingerprint` | No sort: the digest follows the list's order | survived | MG-R1 reorders the JSON, which the paste parser returns sorted. New MG-R2 |
| P10 | `fingerprint` | Fields not length-prefixed | survived | New MG-R2 (the same characters split into other arguments) |
| P11 | `fingerprint` | A header's value left out | killed | MG-R1 |
| P12 | `fingerprint` | The URL left out | survived | New MG-R2 |
| P13 | `fingerprint` | The command left out | survived | New MG-R2 |
| P14 | `reach_words` | The guard loosened to `Mechanism::None` (a later-slice agent gets words) | survived | No vector case for one. New MG-V4b |
| M1 | `mcp_paste.rs` `mask_secret_values` | Only words of 60 characters or more masked alone | killed | AA-15 (a header's value, `Bearer <value>`, is echoed alone) |
| A1 | `agent_mcp.rs` `HandedSecrets::of` | The run's token not masked | survived | AA-6 echoes the env value only. New AA-15 |
| A2 | `HandedSecrets::of` | Header values not masked | survived | New AA-15 |
| A3 | `acp/mod.rs` setup failure | Not masked at its source (the event stream still masks) | survived | The "agent setup failed" log line carried the value. New AA-15 checks every log line |
| A4 | `AcpHarness::run` | The event stream's mask dropped | survived | Every tested path was also masked at its source; a failing turn isn't. New AA-17 (`scenario:turn-error-echo`) |
| A5 | `session/load` fallback | Not masked at its source | survived | Its debug log line carried the value. New AA-16 |
| A6 | `narrow_entry` | `HARNESS_MCP_PROFILE` left out | killed | AA-1, AA-2, AA-4 |
| A7 | `narrow_entry` | An empty token still gets the entry | survived | New AA-18 |
| A8 | `session_servers` | Exo handled as graff | killed | AA-3 |
| A9 | `toml_table_names` | `[[mcp_servers.x]]` read as a server | survived | New AA-19 |
| A10 | `read_small` | The 1 MB bound dropped | survived | New AA-19 |
| A11 | crash path (`run_session`'s last `Done`) | Not masked at its source | survived, **equivalent** | That `Done` goes through the event stream, which masks it with the same values; masking twice is masking once, and nothing logs it on the way. No input tells them apart (A4 is the mutant that removes the other layer) |
| E1 | `rpc.rs` `AgentRunRpc` | `ShowVisual` admitted too | survived | EA-6 asks fifteen methods. New EA-18 asks all of them |
| E2 | `AgentRunRpc` | The run-still-lives check dropped | killed | EA-14 |
| E3 | `AgentRunRpc` | The `chatId` check dropped | killed | EA-6, by hanging: the other chat is asked and the call waits on the person (EA-6 has no deadline on that call; it was stopped by hand after 3 minutes) |
| E4 | `sessions.rs` `hand_mcp` | The engine's token kept on the origin | killed | EA-5, EA-6, EA-7, EA-14 |
| E5 | `RuntimeConfig::same_mcp` | "Can't be told" counted as changed (graff replaced every message) | survived | EA-10 and EA-16 count runs before a replacement reaches the agent. New EA-19 compares runs |
| E6 | `RuntimeConfig::can_route` | The digest compared against the request's empty one | killed | EA-10, EA-16 |
| E7 | `HandedSets::for_run` | A user server graff doesn't list is handed | survived | New EA-20 |
| E8 | `HandedSets::for_run` | graff failing is an empty set, not "can't be told" | survived | A parked Grok restarted without its servers. New EA-19 |
| E9 | `mcp_propose::propose` | B1 dropped (Grok's proposal saves in the project) | killed | EA-11 |
| E10 | `HandedSets::status_rows` | The cache ignores a changed user file | killed | EA-7, EA-8 |
| E11 | `agent_token_chat` | The empty-token guard dropped | survived, **equivalent** | No run holds an empty token: a run handed servers in its frame holds `new_ipc_token()` (64 hex characters) or none, every other run none, so `""` matches nothing either way |
| E12 | `agent_token_chat` | `==` for `constant_time_eq` | survived, **equivalent in every output** | Both return the same for every input; the difference is timing only, which no deterministic test can see. Kept as `constant_time_eq` (the listener's own helper) |
| E13 | `rpc/src/server.rs` | The run tier never consulted | killed | ER-1 |
| E14 | `EngineCore::ipc_auth` | `run_tokens: None` | killed | EA-14 |
| E15 | `HandedSets::attach_decisions` | The agent's own project file ignored in Settings | survived | EA-13 uses the home file only. New EA-21 |
| E16 | `STATUS_BOUND` | 9 s instead of 3 | killed | EA-4 |
| E17 | `user_entries` | The one draft's name not compared with its key | survived, **equivalent** | `parse_json` names a `mcpServers` entry by its key when no name is given and refuses a key that isn't a valid name, so the one draft's name is always the key |
| M2 | `mcp_paste.rs` `spellings` | JSON-escaped spelling dropped | killed | slice 1's `a_graff_failure_that_echoes_a_secret_in_another_spelling_is_masked` |
| Z1 | `engine_link.zig` `toolServerToken` | A narrowed server reads the token files | killed | ZT-4 |
| Z2 | `tools.zig` `call` | The profile not checked | killed | ZT-2 |
| Z3 | `tools.zig` `list` | The profile not checked | killed | ZT-1 |
| Z4 | `profile.zig` `fromEnv` | An unknown profile is `full` | killed | ZT-3 |
| Z5 | `mcp_server.zig` `handleRequest` | A propose server answers `initialize` with the full instructions | survived | New ZT-6 |
| Z6 | `mcp_server.zig` `serveStdio` | `ws_link.profile` never set (the narrowed server's link reads the token files, admin one included) | survived, **now killed** | No test could reach it: `serveStdio` reads the process's own stdin and stdout. The implementer's seam: `mcp_server.engineLink(gpa, io, Config, data_dir)` sets the link up (`serveStdio` calls it) and `WsEngine.bearer` says what it would dial with. New ZT-7 fails with the mutant applied in `engineLink` (the propose case dials with "mcp-tok") and passes without it |
| Z7 | `propose.zig` `added` | The engine's `reach` and then the old tail too | killed | ZT-5 |
| Z8 | `mcp_agents.zig` `uses` | `reads_itself` isn't a use (graff dropped) | killed | ZV-1, ZU-1, ZU-4 |
| Z9 | `withheldLines` | An off server gets a "Not given" line | killed | ZV-1 |
| Z10 | `view_settings_mcp.zig` `server` | "Used by" drawn whatever the switch | survived | The engine never reports a use for an off server, so only a row that disagrees with itself shows it. New ZU-6 |
| Z11 | `agentLines` | The page lines drawn for an engine that reports no `agents` | killed | ZU-4 |
| Z12 | `agentFree` | `imported` not shared across agents | killed | ZV-1 |
| Z13 | `withheldLines` | Every reason shared across agents | killed | ZV-1, ZU-2 |

**Totals: 57 tried, 32 killed by the tests as they stood, 25 survived.**
Of the 25: 20 are killed by the breaker's tests (MG-R2, MG-V4b, AA-15 to
AA-19, EA-18 to EA-21, ZT-6, ZU-6; each shown failing with its mutant and
passing without it), 4 are equivalent (A11, E11, E12, E17, reasons in the
table), and 1 (Z6), `serveStdio` not passing the profile to the engine
link, which would let a narrowed `harness mcp` fall back to the token
files (the admin one included), was open until the implementer's seam
(`mcp_server.engineLink`, `WsEngine.bearer`): ZT-7 now kills it.

Seen along the way: EA-6 hangs rather than fails when another chat's
proposal is let through (E3), because it awaits that call with no
deadline; and EA-10 and EA-16 can't see a replaced run, because they
count the agent's runs before the replacement reaches it (E5). EA-19
compares the run each message went to instead.

## Attack pass (breaker)

What was tried beyond the plan, and what it showed. "Pinned" means a test
that fails now (the defect rows above); the rest found nothing to fix or
is recorded as a limit.

- **Grok's config in other valid TOML forms.** `[mcp_servers]` with
  `acme-wiki = { … }`, and `mcp_servers.acme-board.url = "…"`: no name is
  read, so Harness hands its own copy and Grok's own loses (A3).
  **Pinned: DA-1.** One multi-line string (`"""…"""`) anywhere in the file
  makes the whole file no names. **Pinned: DA-2.** `[[mcp_servers.x]]`
  (an array of tables) is no name, as it should be (AA-19).
- **A handed value echoed in an error.** Each handed value and the run's
  token echoed whole: masked in events and logs (AA-15); echoed by a failed
  `session/load` (AA-16) and by a failing turn (AA-17): masked. A value in
  a header (`Bearer <value>`) echoed alone: masked (its long word). A value
  cut by the stderr tail, which keeps a long line's last 700 bytes: its
  remaining characters show. **Pinned: DA-3** (31 of 42 characters).
  Read from `mask_secret_values`, not pinned: a value echoed with its
  percent-encoding in lowercase hex (`%2f`), base64-encoded, or in another
  letter case is not masked (the spellings are as given, percent-decoded,
  percent-encoded in uppercase, and JSON-escaped). No agent is known to
  re-encode a handed value; a limit, recorded. A value split across two
  `Error` events would show in halves; no path in the adapter splits one.
- **A server switched off.** graff keeps the switch in
  `~/.codegraff/mcp-state.json` (checked by running `graff mcp disable`
  against a temp HOME), and the engine reuses graff's states for 30 s
  keyed on `mcp.json` alone: the next Grok start within 30 s is handed the
  off server. **Pinned: DE-3.**
- **A server graff lists that Harness can't read.** A plain-http server on
  the local network (the paste rules take https or localhost): never
  handed, yet Settings says "Used by graff, Grok and Devin". **Pinned:
  DE-2.**
- **A run replaced mid-turn.** A message while Grok's turn runs, after the
  person added a server (or added the one Grok proposed): the working turn
  is interrupted and replaced instead of steered. **Pinned: DE-1.**
- **Every method on a run token.** All 194 `harness_rpc::methods`, own
  chat: each refused but propose (EA-18).
- **A token reused across chats; two runs for one chat.** Another chat's
  proposal is refused (EA-6). One chat has one run (the runs map is keyed
  by chat), so two live runs of one chat can't exist; a replaced run's
  token dies (EA-7), and a connection opened before can't act (EA-14).
- **An empty token.** No narrow entry (AA-18); `agent_token_chat("")` is
  none, and no run holds an empty token (E11).
- **The same proposal twice, two at once.** Through the run token they
  reach slice 2's `propose` unchanged (its repeat rule and single open
  card); B1 reads the chat's run's agent per call. Not re-run here.
- **Names differing only by case or Unicode form.** `valid_server_name`
  takes ASCII letters, digits, `.`, `-`, `_` only, and the user file's
  reader drops any other entry, so a precomposed vs combining name can't be
  handed. Case: a person's `Harness` or `Acme-Wiki` is handed beside
  Harness's `harness` or Grok's own `acme-wiki` (the checks are exact).
  Whether an agent treats names case-insensitively is unknown ("Not
  verified" 2, 5); not pinned.
- **Empty, huge, non-ASCII and right-to-left names and values.** An empty
  or non-ASCII name in the user file is a bad entry, skipped (EA-15's
  rule); in an agent's own file, names longer than 256 bytes are dropped
  and at most 256 kept. A 2 KB argument in each of 40 servers is handed
  intact (EA-15). Values are passed through as given (only the frame
  carries them).
- **An agent's config that is a symlink, a directory, unreadable, huge, or
  changes between reads.** `read_small` follows a symlink to a small file
  (names only), and takes a directory, a FIFO, an unreadable file or one
  past 1 MB as no names (AA-19 for the size), so everything is handed and
  the agent's own merge decides (open question 8). A change after the
  read is seen at the next message (the digest is worked out again). The
  size is checked before the read, so a file that grows in between is
  read whole; a local file of the person's own, not pinned.
- **graff slow, hung, failing or answering garbage.** Hung or failing:
  bounded at 3 s, nothing handed, a parked run kept (EA-4, EA-19).
  Garbage: a parse failure, the same as failing. A failure is reused for
  30 s, so graff isn't asked again on every message while it's down.
- **A restart part way.** Run tokens live in memory with their run; after
  an engine restart no old token is known, and a new run gets a new one.
- **Narrow window and fullscreen.** ZU-3 draws the page lines once in a
  window and in fullscreen; the lines wrap within the section's width. The
  snap scenes were not re-rendered by the breaker (no view code changed).

## Design revision

A design reviewer looked at the rendered page; the owner wants its
findings fixed before this ships. Each is pinned by a failing test (the
rows above), or marked by eye. Stubs only: `mcp_agents.usedBy` takes the
row's state (unread), `withheldLines` returns `Line{text, command}`
(command always none), and `design_canvas.measure` / `over` are public.

| Finding | What is pinned | Tests |
|---|---|---|
| M1 | A row withheld from some agents says so: "Used by graff only: it's saved in this project" when one agent-free reason covers everyone withheld (`rowReasons`), else "Used by graff, Grok and Devin · not Hermes or Antigravity". Off withholds aren't named | ZV-1, ZU-1 |
| M2 | 12 px agent lines ≥ 4.5:1, measured. Checked: the muted colour at full alpha passes both themes (a temporary mutant, not committed) | ZD-2 |
| M3 | "Not given to Grok: Grok keeps its own sign-in. Add it to Grok, then run:", then `grok mcp login acme-calendar` on its own line, mono, copies with the tool rows' feedback | ZV-1, ZU-2, ZD-3 |
| S1 | A withhold with no reason or an unknown one: "Harness can't tell why" (`unknown_source` keeps "can't tell where it's saved") | ZV-4 |
| S2 | Agents reported, none uses it: "Used by no agent"; none reported: no line | ZV-4, ZD-1 |
| S3 | Agents withheld for one reason share a line, with a plural clause (`settingsClauses.*.many`). Exception: an agent whose sign-in command Harness knows keeps its own line, since each has its own command | ZV-1, ZU-2 |
| S4 | "Other agents" heading, styled as "Available tools", the first line 8 px below it (read as heading-to-lines; the reviewer's "8 px above the lines") | ZD-4 |
| S5 | The new subtitle and the two page lines (`page`), nothing else between the title and the filters; no "graff starts", no "for now". The every-project subtitle isn't pinned (the reviewer gave the project one); by eye, it should follow the same wording | ZV-2, ZU-3, ZD-5 |
| S6 | `needs_login`: "Used by graff once you sign in · not …" | ZV-1, ZU-1 |
| S7 | Names and origins cut with "…" before the buttons at 760 px. A row can't carry both Apps and Sign in (`mayHaveApps` is false while a sign-in is needed); each pair it can carry is checked | ZD-6 |
| S8 | The list doesn't move down when servers arrive | ZD-7 |
| P1 | 4 px before "Used by" | ZD-8 |
| P2 | "Saves to" / "Saved to" with the path in mono, card and drawer. A mono span keeps one text node, so slice 1's and 2's `Saves to …` assertions keep passing | ZD-9, ZD-10 |
| B1 | Case-insensitive clashes with the agent's own names and the reserved ones | MG-V5 |
| B2 | Lowercase and mixed-case percent-encoding masked | MG-M1 |
| EA-6 | Its wait on another chat's proposal bounded at 10 s | EA-6 |

The vector gains `words.usedByOnly`, `usedByNot`, `usedByNone`,
`onceSignedIn`, `withheldCommand`; `settingsClauses` (one and many per
reason), `rowReasons`, `foreignRows` (rows an engine of another version may
send; kept out of `rows` because the Rust wire type can't read a missing
or unknown reason, and EA-13 compares `rows` with the engine's), and
`caseDecisions`. Each row's `withheld` is now `{text, command?}`. The
agent-facing `clauses` and `reach` are unchanged: they are what an agent is
told, and Rust words them. Settings' lines are the desktop's alone (A1), so
the Zig runners are the ones that run them; Rust runs `caseDecisions`.

A9 says "no new control", and gives the reason as no per-agent switch. M3's
copyable command is a new control in the drawer, drawn the way the tool rows
already are. I read A9 as ruling out a switch, not this. ZU-5 compares the
collapsed page's controls and still holds. The owner may overrule this.

## Commands

From the worktree's root (Rust, each its own call) and `apps/nano` (Zig):

```bash
export CARGO_TARGET_DIR=$PWD/target CARGO_INCREMENTAL=0
scripts/heavy-build.sh cargo test -p harness-proto --test mcp_agents_vectors
scripts/heavy-build.sh cargo test -p harness-adapters --test acp_agent_mcp
scripts/heavy-build.sh cargo test -p harness-rpc --lib authenticated_ipc
scripts/heavy-build.sh cargo test -p harness-engine --test mcp_agents
scripts/heavy-build.sh cargo test -p harness-proto --lib mcp_paste   # MG-M2, MG-M3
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
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="settings audit MCP"   # the apps rows (B9)
zig-out/bin/test 2>&1 | cat
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-apps-settings.json <out-dir>/apps
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents.json <out-dir>/light
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents-dark.json <out-dir>/dark
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents-edge.json <out-dir>/edge
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents-edge-dark.json <out-dir>/edge-dark
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents-propose.json <out-dir>/propose
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-agents-propose-dark.json <out-dir>/propose-dark
```
