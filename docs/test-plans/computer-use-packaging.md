# Computer Use in a staged macOS bundle

Run `python3 scripts/test_check_graff_computer_use.py`. Each test stages fake executables in a temporary app. No build, network, GUI or macOS permission is needed.

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| CUP-1 | Checks a staged app with caller MCP overrides present | Graff runs in a temporary home with its socket inside that home and GUI launch disabled. Its Harness.app link targets this bundle. The home is removed afterwards. | CLI | `test_reconnects_in_isolation` |
| CUP-2 | Supplies a Graff that requires standalone nanocua.app | Packaging fails and points to GRAFF_BINARY. | failure | `test_legacy_graff` |
| CUP-3 | Gets an unrelated, legacy, custom, unavailable or incomplete server | Only the enabled, ready, shipped nanocua over harness stdio with list_apps qualifies. | rule | `test_wrong_server_or_catalog` |
| CUP-4 | Gets malformed or empty output, or a failed process with plausible output | The check fails with an actionable error. | failure | `test_invalid_probe` |
| CUP-8 | Starts Harness Dev from outside Applications with `GRAFF_BINARY` set | The launch uses the staged copy and a separate Computer Use socket. An explicit `GRAFF_EXECUTABLE` still wins. | launcher | `test_dev_launch_uses_staged_graff_and_private_socket` |

On macOS, run `scripts/heavy-build.sh cargo test -p harness-adapters --lib embedded_graff` to check the installed app's resolver against synthetic Graff executables.

| Id | The caller | Then | Layer | Test |
|---|---|---|---|---|
| CUP-5 | Launches the app with a newer Graff on PATH that still requires nanocua.app | The resolver uses the bundled Graff. The status probe sees the staged app in a temporary home without the caller's MCP configuration. | resolver | `embedded_graff_prefers_compatible_binary` |
| CUP-6 | Launches the same app when the newer Graff also advertises embedded nanocua | The newer Graff on PATH still wins. | resolver | `embedded_graff_prefers_compatible_binary` |
| CUP-7 | Gets a newer Graff reporting a standalone, custom, unrelated, disabled or non-stdio server, or empty or malformed JSON | The resolver keeps the working bundle. Every probe runs in its isolated home with a private socket and GUI launch disabled. | resolver | `embedded_graff_prefers_compatible_binary` |

## Mutation and attack results

| Temporary change | First run | After extending the tests |
|---|---|---|
| Ignore a nonzero probe exit status | Killed by CUP-4 | Killed by CUP-4 |
| Drop the server origin check | Killed by CUP-3 | Killed by CUP-3 |
| Omit the isolated `NANOCUA_SOCKET` | Survived | Killed by CUP-1 |

All three mutations were reverted and the original script checksum verified.
The expanded suite rejected empty output, null reports, null servers and tools,
an incorrectly capitalized origin and a numeric enabled flag. All 20 runs
passed, with four suites running concurrently.

### macOS executable selection

| Temporary change | Initial result | Regression coverage |
|---|---|---|
| Admit the newest legacy binary | Killed | CUP-5 |
| Reject a newer compatible binary | Killed | CUP-6 |
| Ignore the advertised server origin | Survived | Killed by CUP-7 with a standalone origin |
| Ignore the server's enabled flag | Survived | Killed by CUP-7 with a disabled server |

All four mutations were caught. The production checksum matched after restoration,
and all nine synthetic launch scenarios passed with the original resolver.

## Live macOS check

For the current public Graff compatibility check, see [the release trial](computer-use-release.md). The local model results below describe the earlier baseline.

1. Stage the actual Nano UI, CLI, engine and Graff in a fresh test account's
   `Applications/Harness.app`. Run
   `python3 scripts/check-graff-computer-use.py /path/to/Harness.app` before
   signing. This checks tool discovery and requires neither a login nor a model.
2. Use a clean home, empty project and separate data directory, IPC port and
   `NANOCUA_SOCKET`. Launch through LaunchServices. Leave `GRAFF_EXECUTABLE`
   unset. Check `harness cua ctl status --json` in that same environment.
   Expect zero calls, no pending requests and all permissions and input off.
3. With a model connected, open Computer Use on an empty local Graff draft,
   choose **Use example** and send the question. Check that one
   `mcp__nanocua__list_apps` call reaches the host and the answer reaches
   the chat. Repeat with a disposable app open and then closed. No turn
   should open an app, request permission, arm input or capture the screen.
4. Repeat the read from outside Applications with the development launcher
   and `GRAFF_BINARY` set to the compatible build. Verify that the process
   uses the staged Graff and that the call lands on the development socket.

### December 13, 2026 · macOS arm64

Graff 0.302.74.103 and 0.302.74.104 looked for the standalone `nanocua.app`.
The local 0.302.74.84-dirty build with embedded discovery passed. The first
automatic launch originally chose Homebrew 0.302.74.102 and made zero calls.
After the resolver fix, the engine chose the managed copy seeded from the
compatible bundle. No standalone installation or eager loading was needed.

| Live Codegraff question | Host reads | Answer in chat |
|---|---:|---|
| Calculator absent | 1 | No |
| Disposable HarborPaint app running | 1 | Yes |
| Same app after quitting | 1 | No |

The onboarding scene exercised the clicks through the unsent draft. The
live runs submitted the draft through Harness's `create_chat` interface.
For a clean home without provider credentials, a temporary local provider
relayed model requests to Codegraff. It allowed only the app-list read and
removed unrelated app names before returning the result to the model.
Separate on-device model runs also exercised the development launch.
The normal hosted sign-in flow, input and screen capture remain outside
this check.
