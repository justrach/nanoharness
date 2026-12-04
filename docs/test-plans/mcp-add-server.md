# Test plan: add and remove an MCP server from Settings (slice 1)

The owner asked to "make the MCP menu better so we can just add things".
Today Settings › MCP servers (`apps/nano/src/view_settings_mcp.zig`) lists
servers, shows tools, signs in, reconnects and switches them on and off;
there is no add, edit or remove, and the empty state sends people to a
terminal (`graff mcp add`). Slice 1:

- **Add server.** A person pastes one thing: a URL (an HTTP server), a
  command line (a stdio server: command, arguments, leading `KEY=value`
  settings), or JSON in the shapes other tools write
  (`{"mcpServers":{name:{…}}}`, VS Code's `{"servers":{…}}`, a bare
  `{name:{…}}`, or one server's settings, whose name is asked for). Before
  anything is written the page shows what was read (name, transport, the
  command and its arguments or the URL, the NAMES of settings and headers,
  values masked) and where it is saved (this project or all projects), and
  the person confirms. A paste that can't be read says what is wrong in
  words a person can act on, and keeps the text.
- **Remove.** Each row of a server saved in the project's `.mcp.json` or the
  user's `~/.codegraff/mcp.json` gets Remove, which asks first.
- Nothing runs or connects before the confirmation. Secret values (settings,
  header values, a URL's query values and sign-in, values of key-like flags)
  never reach a preview, a notice, a log line, test output, a transcript or
  sync.

Slice 2 (not here): an agent proposes a server through Harness's own MCP
tool server; a person approves it on a human-only card showing the same
preview, and approval goes through the same write. Slice 1 is shaped for it:
the parser is one pure Rust function, the preview is a wire type, and the
write takes only a `previewId` the engine issued, on a method no agent token
can call.

## Shape

| Piece | Where | What |
|---|---|---|
| Parser (pure) | `crates/proto/src/mcp_paste.rs` | `parse_mcp_paste(text, name) -> Result<Vec<McpServerDraft>, McpPasteError>`, `McpServerDraft::{preview, config_entry, has_secrets}`, `preview_notes`, `valid_server_name`, `SecretValue` |
| Shared vector | `protocol/desktop/mcp-add.json` | 20 accepted pastes, 32 refusals with their words, 6 note cases, the reply shapes, the note words |
| Engine | `crates/engine/src/mcp_servers.rs` | `PendingAdds`, `preview_add`, `add`, `remove` |
| RPC | `crates/rpc/src/lib.rs`, `crates/engine/src/rpc.rs` | `PreviewMcpServer { text, name?, scope, cwd? }` → `{ previewId, scope, savedTo, servers, notes }` or `{ problem: { code, message } }`; `AddMcpServer { previewId }` → the added rows; `RemoveMcpServer { name, scope, cwd? }` → the whole list after |
| Desktop | `apps/nano/src/view_settings_mcp.zig` (hooks), `apps/nano/src/view_settings_mcp_add.zig` (the panel, Remove and their calls) | Add server, the paste field, the scope choice, the preview, Add / Cancel; Remove with its question; a new empty state |

The stubs committed with the tests compile and fail: the parser refuses
everything with the words "unimplemented", the engine functions return
"unimplemented", `SecretValue` derives a `Debug` that prints the value, and
the page has no add or remove at all.

## Decisions

D1 to D4 are the orchestrator's ordinary defaults, not the owner's words;
D5 onwards are the test author's. A reviewer can overturn any of them; each
names the tests that pin it.

- **D1. No new store; write through graff.** Servers stay in graff's config.
  `graff mcp add` (0.302.74, checked with `--help`, the binary's strings and
  runs under an empty temp `HOME`) takes `-` and reads the servers as JSON
  on stdin, `--everywhere` for `~/.codegraff/mcp.json` (else `./.mcp.json`
  in its working folder), `--name` for a single entry, `--env K=V`,
  `--header K=V` and `--url`. So the add goes `graff mcp add - [--everywhere]`
  in the project folder with `{"mcpServers":{…}}` on stdin (ME-6, ME-7):
  secrets never on a command line, where `ps` shows them. It does **not**
  go through `graff_mcp::mcp_command`: its `VERBS` stays as it is, and its
  test `only_the_page_verbs_and_plain_names_are_launchable` still refuses
  `add`; the add needs its own builder. What graff lacks, reported for
  `justrach/codegraff` and not chosen around here:
  1. **No `graff mcp remove`** ("unknown command 'remove'"). The remove
     tests (ME-15 to ME-20) check the files, not the mechanism, so they hold
     whether the engine edits the file or a future `graff mcp remove` does
     (the fake graff would then learn that verb). Which one is the owner's
     call. A graff remove could also drop the server's cached tools and
     OAuth sign-in, which an engine file edit leaves behind.
  2. **No `--json` on `add`**, and worse: an unknown flag after `add` is
     taken as the command. `graff mcp add https://…/mcp --json` saved a
     server named `https://…/mcp` whose command is `--json`. ME-6 pins that
     the engine passes nothing after `-` (and `--everywhere`), and the rows
     come from `graff mcp status --json` afterwards.
  3. **`add` connects after saving** ("infer, save, then connect to check
     it"), so a stdio server's command runs once at the confirmation. That
     is after the person confirms, so it is allowed; the preview says so
     (`runs_command` note). There is no flag to save without connecting.
  4. **`add` exits 0 when the server saves but doesn't connect**
     ("✗ saved example, but it did not connect"). The engine treats that as
     added and shows the row's state from `status`.
  5. **`add` replaces a server of the same name without a word.** The
     engine checks names at the preview and again at the confirmation
     (ME-4, ME-13).
  6. `add` infers a name from a URL (`mcp.example.test` → `example`); the
     parser's rule matches it (MA-1).
- **D2. One parser, in Rust, pure.** Text in, drafts or a typed problem out;
  used by the preview and, through the `previewId`, by the write. The
  desktop never parses; what the two sides agree on (field names, problem
  codes and words, the masked shape, the note words) is
  `protocol/desktop/mcp-add.json`, run by both.
- **D3. An agent never adds, enables or removes a server on its own.**
  The three new methods are not on `McpScopedRpc`'s allowlist (MR-1).
- **D4. Project level writes `<project>/.mcp.json`; user level writes
  `<graff home>/.codegraff/mcp.json`.** The choice starts at the page's
  project when one is picked, else at all projects, with This project off
  (MU-6, MU-7).
- **D5. The write takes a `previewId`, not the text.** The engine keeps the
  drafts it showed, in memory only, single use, at most 16 (oldest dropped);
  `AddMcpServer { previewId }` writes exactly those. What was confirmed is
  what is written, the secrets never travel back to the desktop, and slice
  2's card confirms an agent's proposal the same way (ME-9 to ME-12).
- **D6. A paste's problem is a reply, not an RPC error.**
  `{ "problem": { code, message } }`, so the page can tell "give it a name"
  from "graff is missing" (MU-4, MU-5, ME-3).
- **D7. A name in use is refused, at any level.** No silent replace, and no
  same name at two levels (MA, ME-4, ME-13). Replacing is Remove then Add.
- **D8. Several servers in one paste are added together**, after one
  confirmation, in name order (serde_json's maps are sorted here; turning
  on `preserve_order` workspace-wide is out of scope) (ME-8, MA-1).
- **D9. Only settings are carried.** `command`, `args`, `env`, `url`,
  `type`, `headers` (and `name` for a single entry). Anything else is
  dropped and listed in the preview, including `useCodegraffAuth` and
  `auth`, which would spend the person's Codegraff key (MA-1 "keys that
  would spend…").
- **D10. Remove is offered for `project` and `global` rows only.** An
  `imported` or `session` row is in neither file this page writes (MU-10).
- **D11. The add and remove methods are not relay-forwardable.** The page
  only talks to its own engine, and a paste carries secrets (MR-1). Note
  `McpServerAction` is forwardable today.
- **D12. Values of key-like flags are masked in the preview.** A flag whose
  name contains key, token, secret, password, passwd, auth or credential:
  `--api-key X` and `--token=X` show `•••` (MA-1).
- **D13. Plain `http://` only for this computer** (`localhost`, `127.0.0.1`,
  `[::1]`), as graff requires; an address on this computer has no name to
  infer and asks for one (MA-3).
- **D14. A command line is tokenized, never given to a shell.** Unquoted
  `;`, `|`, `&`, `<`, `>`, a backtick or `$(` is refused with the operator
  named; inside single quotes each is plain text; inside double quotes a
  backtick or `$(` is still refused, as a shell would expand it. A
  backslash-newline joins lines; any other newline is "paste one command"
  (MA-3, MA-11).
- **D15. A paste is capped at 64 KB and 32 servers**, checked before it is
  read (MA-9, MA-10).

- **Answers to the open questions** (the orchestrator's ordinary defaults
  for the implementer, not the owner's words; a reviewer can overturn each):
  - **D16 (Q1). Remove edits the file in the engine**, behind one function
    (`mcp_servers::remove_from_config`) that a later `graff mcp remove` can
    replace: read, drop that one server, write a temporary file in the same
    folder with the file's own permissions and rename it over; every other
    key and server keeps its order and its own text; a file that doesn't
    parse is never rewritten. It leaves graff's cached tools and sign-in
    for that server behind (ME-15 to ME-21).
  - **D17 (Q3). `$VAR` in a pasted command line stays literal text**: not
    expanded, and no shell sees it (MA-1 "a $VAR stays literal text").
  - **D18 (Q4).** Every env and header value is secret and masked (D12
    stands).
  - **D19 (Q5).** A project-level add holding secrets is allowed, with the
    `secrets_in_project_file` note; not refused (MA-6, ME-1).
  - **D20 (Q6).** The same name at two levels stays refused (D7 stands).
  - **D21.** `graff mcp add` exits 0 when the server saved but didn't
    connect: that is an add, and the rows come from `graff mcp status`
    afterwards, so the row shows its real state (ME-6's server is `failed`
    after the add and is still returned).

## Threats

- **A stdio entry runs arbitrary code** as the person, once at the
  confirmation (graff's check) and in every chat after. The preview shows
  the exact command and arguments and says it runs (`runs_command`);
  nothing runs before the confirmation (ME-1, ME-3, MU-2); shell syntax is
  refused rather than passed on (D14); the add's arguments to graff are
  fixed (ME-6).
- **Secrets.** Masked in every preview (MA-1, MA-4, MU-13), never in a
  draft's `Debug` or an error's words (MA-4, MA-5), never on graff's command
  line (ME-6, ME-7), and masked out of graff's own error text before it
  becomes a notice (ME-14). A project-level add with secrets warns that
  they go into a file that travels with the project
  (`secrets_in_project_file`, MA-6). The pending previews live in memory,
  not in sync or on disk (D5). Not tested here: tracing output (no RPC logs
  its params today; a reviewer should check the new handlers don't), and
  the paste field's own buffer, which holds the text until Cancel, Add or a
  project switch (MU-3, MU-8).
- **A cloned project's `.mcp.json`.** `mcp_apps.rs` already refuses
  `useCodegraffAuth` in a project file (`ConfigScope::Project`, near lines
  333 and 433); D9 also keeps a paste from carrying it into the user's own
  file, where it would be trusted. Remove never rewrites a file it can't
  read (ME-19) and keeps every other key and server (ME-15). The user file's
  permissions survive a remove (ME-16).
- **Name collisions** (D7, ME-4, ME-13), **several servers in a paste**
  (D8, ME-8, MA-10), **hostile input**: 1 MB (MA-9), control characters
  raw and JSON-escaped (MA-3), a name with a path separator or a leading
  dash (MA-3, MA-8, ME-18), shell metacharacters (MA-11), `../` as a
  preview id (ME-10).

## Collisions with draft PR #330 (computer use)

#330 is open as a draft; slice 1 does not build on it. Where they touch:

- `apps/nano/src/view_settings_mcp.zig`: #330 adds one line at the end of
  `page()`, after the phase switch (`view_computer_use.zig`'s card). Keep
  slice 1's additions out of those lines: Add server goes in the header
  beside Check all, the panel between the subtitle and the switch, Remove
  in `server()`, and the empty state in `empty()`.
- `crates/rpc/src/lib.rs`: #330 inserts its constants between
  `INVOKE_NATIVE_EXTENSION` and `LIST_MCP_SERVERS`; slice 1's sit after
  `MCP_APP_CALL_TOOL`, a hunk away.
- `crates/engine/src/rpc.rs`: #330 adds `COMPUTER_USE_REQUEST` to the
  `McpScopedRpc` allowlist and a test above
  `mcp_scoped_rpc_restricts_surface_and_forces_agent_flags`; slice 1 adds
  nothing to the allowlist and keeps its refusal test in
  `crates/engine/tests/mcp_server_config.rs`. The new handlers go beside
  `LIST_MCP_SERVERS` (near line 5096), not near #330's (near 2859).
- `apps/nano/src/tests.zig`: slice 1 registers its file beside
  `view_settings_mcp.zig`, not beside #330's.
- Slice 2's human-only card should reuse the gate #330 adds
  (`requires_human_ui` questions in `crates/engine/src/sessions.rs`), so
  slice 2 waits for #330 or the two agree on that gate first.

## Plan

Layers: **rule** (pure, Rust), **vector** (shared data), **engine** (the
engine's functions against a fake graff and temp files), **refusal**,
**UI tree** (nanoui's Tester), **scene** (`zig build snap`). "Guard" marks a
test that passes on `main` because refusal is the default; it fails if the
implementation widens a surface.

| Id | The person or caller | Then | Layer | Test |
|---|---|---|---|---|
| MA-0 | — | The mask is `•••`, as the desktop expects | vector | `the_mask_is_the_one_the_desktop_expects` (guard) |
| MA-1 | Pastes each accepted shape in the vector: a URL (with a token, sign-in, on localhost), a command line (settings, quotes, a version, key-like flags, quoted shell characters, a literal `$VAR`, line continuations, a path), a Claude/Cursor block of two, a bare map, a VS Code block, one entry named by the person or by itself, a rename, extra keys, a README fence, sse types | The preview is exactly the vector's, in name order | rule, vector | `pastes_read_as_the_vectors_say` |
| MA-2 | The same | What would be written is the vector's `entries`, secrets in the clear, extra keys dropped | rule, vector | `what_is_written_is_what_was_pasted_secrets_and_all` |
| MA-3 | Pastes each refused input: blank, control characters (raw, NUL, JSON-escaped in a name), cut-off and malformed JSON, an empty block, an array, a non-map, a values-only map, an unnamed entry, a localhost address, names with paths, slashes, a leading dash, 65 characters, `http://` to another host, a hostless or `ftp://` URL, settings without a command, an open quote, `;` `\|` `&&` `$(` backtick `>`, two lines, an entry with neither or both command and url, a bad env or header name | The code and the words are the vector's; the error's Display is its words | rule, vector, failure | `refusals_read_as_the_vectors_say` |
| MA-4 | Any case with secrets | No secret in the drafts' Debug (plain and pretty), the previews' Debug, the serialized reply or problem, an error's Debug or words; and each secret is in what is written | rule, vector | `no_secret_reaches_a_preview_an_error_or_debug_output` |
| MA-5 | Prints a `SecretValue` | `•••`, never the value; `expose()` gives it | rule | `a_secret_value_never_prints` |
| MA-6 | A stdio, a plain URL, env values, a URL token, a key-like flag, at project and user level | `runs_command` for stdio; `secrets_in_project_file` only for a project-level add holding a secret | rule, vector | `notes_read_as_the_vectors_say` |
| MA-7 | — | The vector's reply examples are exactly what the wire types write | vector | `the_reply_examples_are_what_the_types_write` (guard: the wire types are the stub's) |
| MA-8 | Names | Letters, digits, `.`, `-`, `_`, up to 64, starting with a letter or digit; never empty, a path, a flag, a space, a control character or non-ASCII | rule | `server_names_are_plain_words_never_paths_or_flags` |
| MA-9 | Pastes 1 MB of valid JSON; exactly 64 KB; one byte over | "That's more than 64 KB…"; 64 KB reads; over is refused | rule, failure | `a_one_megabyte_paste_is_refused_before_it_is_read` |
| MA-10 | Pastes 32, then 33 servers | 32 read in name order; 33: "That's more than 32 servers…" | rule, failure | `thirty_two_servers_read_and_thirty_three_are_refused` |
| MA-11 | A command line with each shell operator, bare, single- and double-quoted, and backslash escapes | Bare: refused naming the operator; quoted: one literal argument (backtick and `$(` refused in double quotes); `\ ` and `\;` literal | rule, refusal | `a_command_line_is_tokenized_never_given_to_a_shell` |
| ME-1 | Previews `ACME_TOKEN=… npx -y @acme/notes-mcp --api-key …` for the project | A preview id, `savedTo` the project's `.mcp.json`, the name and env name, both notes; both files byte-identical; graff only asked `status`; no secret in the reply or graff's arguments | engine | `a_preview_writes_nothing_and_starts_nothing` |
| ME-2 | Previews a URL for all projects | `savedTo` is `~/.codegraff/mcp.json`; no notes | engine | `a_user_level_preview_says_where_it_is_saved` |
| ME-3 | Previews a command with `;` | A `ShellSyntax` problem, not an RPC error; graff never runs | engine, failure | `a_paste_that_does_not_read_is_a_problem_and_runs_nothing` |
| ME-4 | Previews a name configured at user level, and one in the project | `NameTaken`: "There's already a server named acme-docs (user level). Remove it first, or give this one another name." and "(this project)" | engine, failure | `a_name_already_configured_is_refused_at_preview` |
| ME-5 | Previews for "this project" with no project | "Pick a project first: a project-level server is saved in its .mcp.json." | engine, failure | `a_project_level_preview_needs_a_project` |
| ME-6 | Confirms ME-1's preview | One `graff mcp add -` in the project folder, nothing after `-`, no `--everywhere`; stdin is `{"mcpServers":{"notes-mcp":{…secrets…}}}`; no secret in graff's arguments; the new row returned; no add before the confirmation | engine | `confirming_writes_exactly_the_preview_through_graff_with_secrets_on_stdin_only` |
| ME-7 | Confirms a user-level URL with a token | Arguments `mcp add - --everywhere`; the token only on stdin; the preview's URL masked | engine | `a_user_level_add_says_everywhere_and_keeps_the_token_off_the_command_line` |
| ME-8 | Confirms a paste of two servers | One graff call with both, rows for both, previews in name order | engine | `a_paste_of_two_servers_is_added_in_one_go` |
| ME-9 | Confirms the same preview twice | The second: "This preview has expired or was already added. Paste it again."; one graff add | engine, failure | `a_preview_id_is_used_once` |
| ME-10 | Confirms "", a made-up id, `../../etc/passwd` | The same words; graff never runs; files unchanged | engine, refusal | `an_unknown_preview_id_writes_nothing` |
| ME-11 | Confirms one engine's preview on another's pending set | Refused: previews aren't global | engine, refusal | `previews_from_another_engine_state_are_not_shared` |
| ME-12 | Makes 17 previews | Ids are unique; the first is gone; the newest confirms | engine | `only_the_newest_previews_are_kept` |
| ME-13 | Someone adds the same name between preview and confirm | Refused with the name-in-use words; graff's add (which would overwrite) never runs | engine, failure | `a_name_taken_after_the_preview_is_not_overwritten` |
| ME-14 | graff fails and its error echoes the URL's token and the header | "Couldn't add acme-board: …permission denied", with neither secret, in Display or Debug | engine, failure | `a_graff_failure_that_echoes_a_secret_is_masked_before_it_is_shown` |
| ME-15 | Removes acme-docs from the project | Only acme-board left in the project file, other keys kept; the user's own acme-docs untouched | engine | `remove_deletes_one_server_from_the_project_file_and_keeps_the_rest` |
| ME-16 | Removes acme-docs at user level, file mode 0600 | Only acme-wiki left; project file untouched; still 0600; the removed secret gone | engine | `remove_at_user_level_leaves_the_project_alone_and_the_file_private` |
| ME-17 | Removes a name not in that file, at each level | "acme-wiki isn't in this project's .mcp.json." / "acme-board isn't in your user-level servers (~/.codegraff/mcp.json)."; files unchanged | engine, failure | `remove_of_a_server_not_in_that_file_changes_nothing` |
| ME-18 | Removes "", `-rf`, `--all`, `../acme-docs`, `acme/docs`, a name with a newline | "…can't be a server name…"; files unchanged | engine, refusal | `remove_refuses_names_that_are_paths_or_flags` |
| ME-19 | Removes from a project file that isn't valid JSON | "This project's .mcp.json couldn't be read, so nothing was removed."; bytes unchanged | engine, failure | `remove_never_rewrites_a_file_it_cannot_read` |
| ME-21 | Removes one server from a file with keys and servers out of name order | The file is replaced whole (no temporary file left), what stays keeps its order, and an untouched server its own text | engine | `remove_replaces_the_file_whole_and_keeps_what_stays_in_its_order` |
| ME-20 | Removes at project level with no project | The pick-a-project words; files unchanged | engine, failure | `a_project_level_remove_needs_a_project` |
| MR-1 | An agent's MCP token, and the device relay, call each new method | "not permitted" and "not forwardable" | refusal | `an_agent_token_and_the_device_relay_cannot_add_or_remove_servers` (guard) |
| MR-2 | The desktop's requests | `PreviewMcpServer` (project, and named at user level), `AddMcpServer`, `RemoveMcpServer` are in `requests.json`; the Zig builders write exactly them; a real engine understands each | vector | `requests: every request is still the JSON the engine was shown` (Zig), `the_engine_understands_every_request_harness_nano_sends` (Rust) |
| MU-1 | Opens the page and Add server, pastes | Add server, the field, both scope choices, Cancel and Add are at least 32 pt tall; opening focuses the field; preview type is 11, 12 or 13 pt | UI tree | `mcp add: Add server and the paste field are 32 point targets with 11, 12 or 13 point type` |
| MU-2 | Pastes `ACME_TOKEN=… npx -y @acme/docs-mcp`, then Add | One `PreviewMcpServer` with the text, scope project and the folder, no name; no add yet; the name, command, env name, "Saves to …", both note words drawn and the secret drawn nowhere; Add sends only the `previewId`; the panel closes and the row joins the list | UI tree | `mcp add: pasting shows what was read and writes nothing until Add is pressed` |
| MU-3 | Cancels a preview, opens Add again | Nothing sent; the field starts empty | UI tree, state | `mcp add: Cancel closes the panel and sends nothing` |
| MU-4 | Pastes a command with `;`, then edits it while graff is missing | The problem's words, then the engine's; the field keeps the text; no Add offered | UI tree, failure | `mcp add: an unreadable paste says what is wrong and keeps the text` |
| MU-5 | Pastes one unnamed entry, types a name | "Give this server a name." and a 32 pt Server name field; read again with `name`; Add acme-docs offered | UI tree | `mcp add: a paste of one unnamed server asks for a name and is read again with it` |
| MU-6 | With a project, switches to All projects | This project is selected first; the switch reads again with scope user, still naming the folder; nothing added | UI tree | `mcp add: where it is saved follows the page's project and can be switched before adding` |
| MU-7 | With no project | This project is off; All projects selected; scope user, no folder | UI tree | `mcp add: with no project picked it saves for all projects, and This project is off` |
| MU-8 | Switches project with a preview showing | Nothing left to confirm; nothing added | UI tree, state | `mcp add: switching project drops an unconfirmed preview` |
| MU-9 | Add fails | The engine's words; no row; the preview stays; no secret drawn | UI tree, failure | `mcp add: a failed add says so, adds no row and keeps the preview` |
| MU-10 | Remove on a project row, Keep, Remove, Yes; then on a user-level row | Nothing sent until Yes; the question names the file; Remove is 32 pt; imported rows have none; `RemoveMcpServer` with the name, scope and folder; the row goes; a user-level row says all your projects and sends scope user | UI tree, refusal | `mcp add: Remove asks first, Keep sends nothing, and the row goes once removed` |
| MU-11 | Remove fails | The engine's words; the row and its Remove stay | UI tree, failure | `mcp add: a failed remove says why and keeps the row` |
| MU-12 | Has no servers | No `graff mcp add`, "CLI" or "terminal"; Add server there, 32 pt, opens the field | UI tree | `mcp add: the empty state offers Add server, not a terminal command` |
| MU-13 | Every vector case, through the page | Each preview's name, URL, command, arguments, env and header names and dropped keys drawn, no secret drawn; each problem's words drawn | vector (Zig), UI tree | `desktop mcp-add vectors: the page shows each preview and problem the engine sends, and no secret` |
| MS-1 | Renders the list, Add open, the preview, the added row and Remove's question | Light and Dark, window and fullscreen; the secret never drawn | scene | `scenes/mcp-add.json`, `scenes/mcp-add-dark.json` |
| MS-2 | Renders the empty state and an unreadable paste | Light and Dark, window and fullscreen; no `graff mcp add` | scene | `scenes/mcp-add-empty.json`, `scenes/mcp-add-empty-dark.json` |

The scenes were written before the implementation and fail at their first
step that needs it ("no text to click: Add server"). Their first two snaps
(`mcp-add-list` and `mcp-add-empty`, each in a window and fullscreen) are
taken before that step, so the same scenes on `main` give the **Before**
images.

## Not covered by slice 1

- Editing a server in place (Remove, then Add).
- Pastes of `claude mcp add …`, `graff mcp add …` or `codex mcp add …`
  commands from READMEs; npm (`@scope/pkg`) and `uvx:` shorthands graff
  itself accepts; JSONC (comments, trailing commas); `cwd`, `disabled`,
  `timeout` and other keys (dropped and listed, D9).
- Enabling, disabling, reconnecting a newly added server: the existing
  controls do that.
- Expiry of a preview by time (only by count and use, D5).
- Slice 2 (an agent's proposal and its human-only card).
- iOS: the iOS app has no MCP page.

## Open questions

Answered for slice 1 by D16 to D20 (overturnable); kept here for the owner.

1. Remove: an engine file edit, or a `graff mcp remove` added to codegraff
   first (D1.1)? With graff, its cached tools and OAuth sign-in for the
   server could go too.
2. Should codegraff's `graff mcp add` refuse an unknown flag instead of
   saving it as the command, and offer `--json` and a save-only mode (D1.2,
   D1.3)?
3. `$VAR` in a pasted command line: refuse, keep literal, or expand from the
   engine's environment at preview time (which would put a secret in the
   file)?
4. Are all env and header values secret (D12 treats them so), or should a
   value that is plainly not (`ACME_REGION=eu`) show?
5. Should a project-level add holding secrets be refused rather than warned
   (`secrets_in_project_file`)?
6. Name collisions across levels (D7): refuse, as here, or allow a project
   server to shadow a user one of the same name?

## Breaker

Agent 3 of 3. Its tests are new functions and new vector cases; no
earlier assertion was changed. Where this section disagrees with a
decision above, it says so; the earlier decision stands until a reviewer
picks.

### Method

The mutation pass used mutant switches: each mutant was written into the
working tree behind `HARNESS_MUT=<id>` (off by default), the narrow tests
were built once and run once per id, and the switches were removed with
`git checkout -- <file>` before anything was committed. Same mutants as
editing one at a time, without a build per mutant on a shared machine.

The fake engine (`apps/nano/src/engine.zig`) answers a call within the
frame that sent it, so no reply could ever be late. It gained `hold`:
while set, its answers wait in `held` for the test to deliver, which is
how Z4's test lands an old reply after a newer read.

### Mutation result

| Where | Tried | Killed by the earlier tests | Survived | Killed by a breaker test | Equivalent |
|---|---|---|---|---|---|
| Parser (`mcp_paste.rs`) | 66 | 51 | 15 | 14 | 1 |
| Engine, RPC, graff command (`mcp_servers.rs`, `rpc.rs`, `graff_mcp.rs`) | 26 | 17 | 9 | 9 | 0 |
| Desktop (`view_settings_mcp_add.zig`) | 25 | 16 | 9 | 6 | 3 |
| **All** | **117** | **84** | **33** | **29** | **4** |

Survivors and what now kills them:

| Mutant | Killed by |
|---|---|
| P10 `[::1]` isn't this computer | vector "plain http to [::1] on this computer, named by the person" |
| P20 whitespace allowed in a URL | vectors "a URL with more words after it", "a URL with a header line under it" |
| P26 CRLF line continuation not joined | vector "a Windows line continuation (backslash, CR, LF) joins too" |
| P29 a backslash always kept inside double quotes | vector "inside double quotes a backslash escapes only \" \\ $ and a backtick" |
| P34 `auth` not key-like | vector "an --auth flag's value is masked" |
| P37 a key-like flag masks the next word even when it is a flag | vector "a key-like flag followed by another flag masks neither" |
| P38 serde's own words added to a JSON problem | `json_that_does_not_read_says_only_where` |
| P40 a person's name renames a paste of two | vector "a name the person gives doesn't rename a paste of two" |
| P41 a non-object `servers` taken as a block | vector "a stray servers value beside one server's settings is left out" |
| P43 a command entry may be typed `sse` | vector "a server with a command can't be typed sse" |
| P44 a JSON entry's url not checked | vector "a JSON server's url is plain http to another computer" |
| P45 non-text env values read as empty | vector "env values that aren't text" |
| P48 header values not among the values masked out of graff's words | notes vector "a header value at project level…", `every_secret_in_a_paste_is_one_the_engine_masks_out_of_graffs_words` |
| P60 `servers` read before `mcpServers` | vector "mcpServers is read when a servers block is there too" |
| E1 fifteen previews kept | `sixteen_previews_are_kept_not_fifteen` |
| E4 a failed add drops its preview | `a_failed_add_keeps_its_preview_for_another_try` |
| E7 only the first server's name checked | `a_name_taken_by_the_second_server_of_a_paste_is_refused` |
| E11 only whole secrets masked in graff's words | `a_graff_failure_that_echoes_one_word_of_a_secret_is_masked` |
| E13 the file written in place, not replaced | `a_reader_who_opened_the_file_before_a_remove_reads_the_old_file_whole` |
| E16 a linked user config replaced by a plain file | `remove_edits_a_linked_user_config_where_it_lives` |
| E20 an add for a project folder that's gone | `a_project_folder_gone_before_the_confirmation_adds_nothing` |
| E21 names matched ignoring case | `remove_matches_the_name_exactly` |
| E24 a missing user file read as unreadable | `remove_at_user_level_with_no_user_file_says_the_server_isnt_there` |
| Z2 every keystroke sends the paste | `mcp add: typing without a pause sends one read, after the pause` |
| Z4 a reply taken whatever call it answers | `mcp add: an old reply that lands after a switch of where it is saved is not the one confirmed` |
| Z15 Add server on with the engine down | `mcp add: Add server is off while the engine is down` |
| Z19 an edit leaves the old preview and its Add drawn | `mcp add: an edit takes the old preview and its Add away at once` |
| Z21 the scope stays "This project" when the project goes | `mcp add: when the page's project goes away, it saves for all projects` |
| Z22 arguments drawn bare | `mcp add: an argument with a space is drawn quoted` |

Equivalent (no input tells them apart):

- **P55** drafts not sorted at the end of `parse_mcp_paste`: JSON blocks
  are read in sorted key order already, and every other shape reads as one
  server.
- **Z3** Add ready while an edit is waiting to be read: `edited` drops the
  preview, and a preview is only kept by `onPreview`, which only takes the
  reply to the read that cleared `edited_at`; so a preview and a pending
  edit never coexist and `ready` is false either way.
- **Z12** `confirm` without its in-flight guard: its only caller is the Add
  button, which is disabled (`ready` false) while an add or a read is in
  flight.
- **Z18** a problem reply that keeps the old preview: `read` drops the
  preview before it sends, so no preview exists when a reply arrives.

### Defects (attack pass)

Each is a failing test committed before its fix.

| Id | The person or caller | Then | Layer | Test |
|---|---|---|---|---|
| BR-1 | Pastes `http://evil.example.test\@localhost/mcp` or `https://evil.example.test\@mcp.acme.test/mcp` | Refused (`bad_url`). Before: read as sign-in `evil.example.test\` at localhost, so plain http to another computer passed the localhost rule, and the preview named a host graff wouldn't connect to (a WHATWG URL parser reads `\` as `/`) | rule, vector, refusal | vector "a backslash in an http address…", "a backslash in an https address…" |
| BR-2 | Pastes `claude mcp add …`, `codex mcp add …`, `graff mcp add …` from a README | Refused (`agent_command`) naming the tool and what to paste instead. Before: saved as a server whose command is `claude`/`codex`/`graff`, run at the confirmation and in every chat | rule, vector | vectors "a claude mcp add command is not a server", "a codex …", "a graff …" |
| BR-3 | Pastes `--header "Authorization: Bearer …"`, `-H "X-Acme-Key: …"`, `-e ACME_API_TOKEN=…`, or `--api-key -…` | Each value masked in the preview and among the values masked out of graff's words. Before: shown in the clear | rule, vector | vectors "a --header flag's value…", "an -H flag's value…", "a key-like NAME=value argument…", "a key-like flag's value that starts with a dash…" |
| BR-4 | Pastes `C:\tools\acme\acme-mcp.exe --stdio` | The path keeps its backslashes. Before: `C:toolsacmeacme-mcp.exe`, a command that can't start | rule, vector | vector "an unquoted Windows path keeps its backslashes" |
| BR-5 | Removes from a file with `mcpServers` twice | Refused as unreadable, bytes unchanged. Before: the edited first block was written over both, losing the second block's servers (graff itself lists nothing from such a file) | engine, failure | `remove_refuses_a_file_with_two_mcp_servers_blocks` |
| BR-6 | Removes from a 4-space, CRLF file | Only the removed server's lines go; every other byte stays. Before: keys re-indented to 2 spaces, LF endings, the kept servers' inner lines left at 4 (a mixed file and a diff on every line) | engine | `remove_keeps_every_other_line_of_the_file_as_it_was` |
| BR-7 | Removes from a project `.mcp.json` that is a link to a file outside the project | Refused: "This project's .mcp.json links to a file outside the project, so nothing was removed."; the target untouched. Before: Remove edited the linked file (a cloned repo can link `.mcp.json` to any of the person's files) | engine, refusal | `remove_refuses_a_project_file_that_links_outside_the_project` |
| BR-8 | Removes from a file the person made read-only | Refused: "This project's .mcp.json is read-only, so nothing was removed."; bytes and mode kept. Before: replaced (a rename needs only the folder writable) | engine, refusal | `remove_leaves_a_read_only_file_alone` |
| BR-9 | Two windows remove two servers from one file at once (twelve here) | Each takes effect. Before: read-modify-write raced and a later write brought an earlier-removed server back | engine, state | `removes_at_the_same_time_each_take_effect` |
| BR-10 | graff's error echoes a secret percent-decoded, or JSON-escaped | Masked. Before: only the pasted spelling (and its long words) was masked | engine, failure | `a_graff_failure_that_echoes_a_secret_in_another_spelling_is_masked` |
| BR-11 | Sends `PreviewMcpServer`, `AddMcpServer` or `RemoveMcpServer` params of the wrong type (a scope that is a secret, a number for a string) | The refusal names the method and quotes no value. Before: serde's words (`unknown variant \`…\``, `invalid type: integer \`…\``) came back as the error, which the page draws | refusal | `wrong_typed_params_never_quote_a_value_back` (`crates/engine/tests/mcp_add_params.rs`) |
| BR-12 | Pastes `claude mcp serve` (Claude Code run as an MCP server) | Read as a stdio server. Before (after BR-2's first fix): refused as an add command, because the rule took any `mcp` first argument | rule, vector | vector "claude mcp serve is a server…" |

### Decisions (the breaker's; a reviewer can overturn each)

- **B1.** A pasted `claude | codex | graff | gemini | cursor-agent | opencode
  mcp …` command is refused (except `mcp serve`, which starts the tool as a
  server, BR-12), not unwrapped (BR-2). Unwrapping (taking what
  follows `--`, or graff's URL) is the alternative; the plan already lists
  these pastes as not covered by slice 1, so a refusal that says what to
  paste fits it.
- **B2.** Masking reaches further (BR-3): the word after `--header`/`-H` is
  masked after its first colon (`Authorization: •••`); any `NAME=value`
  argument whose NAME is key-like is masked (`ACME_API_TOKEN=•••`); a
  key-like flag's next word is masked unless it starts with `--`.
- **B3.** A backslash in a URL is refused (BR-1).
- **B4.** Outside quotes, a backslash that comes before an ordinary
  character stays (BR-4); before a space, a quote, a backslash or a shell
  operator it escapes it, as MA-11 pins.
- **B5.** Remove edits the text, not a re-serialisation (BR-6), refuses
  duplicate top-level keys (BR-5), a read-only file (BR-8) and a project
  file linked outside the project (BR-7); a linked user-level file is still
  edited where it lives. Removes of one file take turns (BR-9).
- **B6.** graff's words are masked for the secret in its percent-decoded,
  percent-encoded and JSON-escaped spellings too (BR-10).
- **B7.** A params refusal for the three methods names the method and the
  shape it wants, never a value (BR-11).

### Checked and not a defect

- **Trust.** `graff mcp status` (which the preview and Remove run) lists a
  project's stdio server without starting it (checked with graff 0.302.74
  under an empty temp `HOME`: a server whose command would create a file
  didn't). Nothing in slice 1 starts a server before the confirmation;
  `useCodegraffAuth` and `auth` are dropped from a paste (D9). The three
  methods are refused on an MCP token and on the relay (MR-1; the relay
  surface is `RemoteRelayRpc`, which only passes `forwardable` methods).
  `cwd` comes from the person's own app only; Remove only touches a file
  named `.mcp.json` in it (and, after BR-7, never a link out of it).
- **Logging.** No new handler logs params; the RPC server sends errors to
  the caller and doesn't log them; the desktop doesn't log params.
- **The preview store** is per engine, in memory, keyed by a v4 UUID, and
  reachable only by the three methods above.
- **`sse` saved without `type`.** graff 0.302.74 drops `type` itself (its
  own `add` of `"type":"sse"` writes no type) and speaks only streamable
  HTTP: against a server it POSTs to the URL and never opens an SSE
  stream, with or without `"type":"sse"` in the file. Saving `type` would
  change nothing for graff; an SSE-only server won't connect either way.
  Recorded for codegraff, not fixed here.
- **A BOM** makes the file unreadable to Remove; graff lists nothing from
  it either.

### Not covered (gaps a reviewer should know)

- A secret in a URL's path (`https://host/sk-…/mcp`) or a bare positional
  argument with no key-like name is shown: no rule can tell it from a path
  or a word.
- Remove refuses a server whose name isn't a valid server name (`My
  Server`, added by hand), with words that say the name can't be one,
  though the row is listed. Editing the file by hand is the way out.
- `sudo`, `env`, `~` and non-breaking spaces in a pasted command line are
  taken literally.
- Two windows of one app on the page share one panel state; two engines
  (two apps) keep separate previews (ME-11).
