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
