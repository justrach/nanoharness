# Desktop parity vectors

The files here pin what the desktop client (harness-nano, Zig, `apps/nano`) and the Rust crates it talks to must agree
on, as data. Each side runs its own test against the same files, read from the repository at test time, so neither
can drift without a test failing.

| File | What it pins | Rust runner | Zig runner |
| --- | --- | --- | --- |
| `rules.json` | session times ("now", "5m", "3d"), tool chips and their detail, tool group summaries ("Ran 2 commands · 1 failed"), a tool call's outcome (blocked, no match or failed) and its row's status word and tone, a session row's status, the sidebar's order. The phone runs the tool rules too (`apps/ios/HarnessTests/ParityTests+HostOutcomes.swift`) | `crates/proto/tests/desktop_vectors.rs` | `apps/nano/src/parity.zig` |
| `acp-live-mode.json` | the active model and display-only ACP mode on one of two chats, with effort, sandbox and unrelated options preserved | `crates/engine/tests/acp_live_mode.rs` | `apps/nano/src/tests_ui_feedback.zig` |
| `pr-wake.json` | CI failures, merge conflicts and latest review identities used for opt-in PR follow-ups | `crates/engine/src/source_control.rs` | `apps/nano/src/tests_ui_change_requests.zig` |
| `registry-agent.json` | IDs, display names, setup hints and pinned installations for optional ACP agents | `crates/engine/tests/registry_agent.rs` | `apps/nano/src/tests_ui.zig` |
| `work-timings.json` | Monotonic milliseconds from the start of a segment to its first visible text, and from each tool call to its result. Normalized events and the expected optional `workTimings` fields on completed entries. | `crates/engine/src/sessions.rs` | `apps/nano/src/tests_ui_compact.zig` |
| `transcript.json` | how `WatchDocMessages` frames apply (reset, upsert after an anchor, append with its length, remove, count), which ones must be refused, and the source links (`promptQuotes`) a sent prompt's quoted passages keep | `crates/doc/tests/desktop_transcript_vectors.rs` | `apps/nano/src/parity.zig` |
| `theme.json` | the Codegraff Dark and Light roles (surfaces, text, accent and its glyph tones, status, borders, hover, diff, terminal colours) that `apps/nano/themes.json` resolves to, and that the phone's `apps/ios/Harness/Theme/themes.json` must match (`ParityTests+HostOutcomes.swift`) | none | `apps/nano/src/parity.zig` |
| [`direct-control-v1.json`](direct-control-v1.json) | [Direct controls](direct-control-v1.md): the exact independent pairing comparison and signed pair/action bytes used by the Rust host, desktop sender and Swift sender. All values, including the deterministic signing seed, are synthetic fixtures. | Rust and Swift control-protocol tests | no Zig signing; Nano talks to its local engine |
| `requests.json` | every request harness-nano sends the engine, as exact JSON | `crates/engine/tests/desktop_requests.rs` | `apps/nano/src/parity.zig` |
| `agent-updates.json` | which agent-update phases appear in the checklist, including actionable manual checks with an unknown latest version | `crates/proto/src/agent.rs` | `apps/nano/src/agent_updates.zig` |
| `mcp-apps.json` | which of an MCP app's tools the engine reports read-only from a server's `tools/list` (`readOnlyAppTools`), and which `tools/call`s the desktop then runs unasked (and the line each leaves), asks about, or refuses | `crates/engine/src/mcp_apps.rs` | `apps/nano/src/app_mcp_apps.zig` |
| `mcp-add.json` | what a pasted MCP server (a URL, a command line, or JSON) reads as, the masked preview Settings › MCP servers shows before anything is written, what is then written, the notes, and the words of each refusal; and that no secret value reaches a preview, an error or the screen | `crates/proto/tests/mcp_paste_vectors.rs` | `apps/nano/src/tests_ui_mcp_add.zig` |
| `mcp-propose.json` | an agent's proposal of an MCP server (`propose_mcp_server`): the request the tool sends, the question's words, how the agent's reason is shown, the engine's replies and the tool result each becomes, and the question's `mcpProposal` card with what it draws | `crates/proto/tests/mcp_propose_vectors.rs`, `crates/engine/tests/mcp_propose.rs` | `apps/nano/src/mcp/propose_tests.zig`, `apps/nano/src/tests_ui_mcp_propose.zig` |
| `mcp-agents.json` | which of the person's MCP servers each agent Harness runs is given (graff reads its files itself; Grok, Devin, Hermes and Antigravity are handed user-level servers; Exo nothing; the rest later), why not where withheld, the words Settings › MCP servers shows per server and for the page, what the propose tool tells an agent after an add, and the narrowed tool server's profile | `crates/proto/tests/mcp_agents_vectors.rs`, `crates/engine/tests/mcp_agents.rs` | `apps/nano/src/mcp_agents_tests.zig`, `apps/nano/src/tests_ui_mcp_agents.zig` |
| `model-download.json` | how a byte count reads ("12.4 GB", "790.3 MB") in the model download's progress line and its failure messages | `crates/engine/src/model_download_tests.rs` | `apps/nano/src/tests_native_download.zig` |
| `build-wait.json` | the reserved live-only build-slot waiting record and timestamp validation, and the record naming the command that waits (`harness:build-wait-command`) | `crates/proto/src/build_wait.rs` | `apps/nano/src/app_progress.zig` |
| `question-outcomes.json` | the host's outcome for a question's answer or Cancel question on the `WatchQueue` frame (`commands`: id, kind, request id, status, the host's reason), the statuses, how many ledger entries the engine looks at, and what the desktop does with each status (wait, keep closed, or give the answer back) | `crates/engine/src/doc_host/input_outcomes.rs` | `apps/nano/src/question_outcome.zig` |

Run them:

```sh
cargo test -p harness-proto --test desktop_vectors
cargo test -p harness-proto --lib build_wait
cargo test -p harness-proto --test mcp_paste_vectors
cargo test -p harness-proto --test mcp_propose_vectors
cargo test -p harness-proto --test mcp_agents_vectors
cargo test -p harness-doc --test desktop_transcript_vectors
cargo test -p harness-engine --test desktop_requests
cargo test -p harness-engine --lib desktop_vectors_pin_which_app_tools_are_read_only
cargo test -p harness-engine --lib input_outcomes
cargo test -p harness-engine --lib download_sizes_format_as_the_shared_vector_says
cd apps/nano && zig build test
```

In CI, `windows.yml` runs `zig build test` and the `desktop_requests` runner, and `cursor-compatibility.yml` runs
every `harness-doc` test, `desktop_transcript_vectors` among them, each on its own triggers. No workflow runs them
all, so run them locally when you change a vector.

## The expected values

For `rules.json` and `transcript.json` the expected values describe the Rust crates: the Rust runners check them
against harness-proto and harness-doc, and the Zig runner checks harness-nano gets the same answers. `theme.json`
has only the Zig runner: it checks that the built-in Codegraff variants in `apps/nano/themes.json` resolve to these
roles, so a change to a Codegraff colour changes both files.

`requests.json` goes the other way. `zig build vectors` writes it from the functions harness-nano builds its requests
with (`apps/nano/src/requests.zig`, listed in `parity_requests.zig`). The Zig runner checks the builders still produce
exactly that JSON. The Rust runner sends each request, in order, to a real engine with the mock agent, and fails on
`bad params` or `unknown method`; any other answer (a queued row that isn't there, a terminal that doesn't exist)
means the engine understood the request. `$DEVICE` and `$DIR` stand for the engine's device id and the project's
folder.

## Changing a rule

Change the vector, then every runner it breaks, in the same pull request. When a request changes on purpose, run
`zig build vectors` in `apps/nano`, then the Rust runner, which tells you whether the engine still reads it.
