# Computer Use with a released Graff CLI

These checks exercise the private, bundle-relative alias used by macOS Graff versions that discover the shipped MCP server beside their executable. Run `python3 scripts/test_check_graff_computer_use.py` and, in `apps/nano`, `../../scripts/heavy-build.sh zig build test -Dtest-filter="cua cli: released Graff"`.

| ID | Caller | Expected result | Layer | Test |
|---|---|---|---|---|
| CUR-1 | Released Graff invokes the private alias | Plain MCP, per-turn MCP and control commands reach the existing Computer Use parsers. Unrelated commands fail. Normal Harness MCP keeps its workspace meaning. | CLI | `cua cli: released Graff uses the bundled alias only for computer use` |
| CUR-2 | Package with a working native Graff | No alias is created. | Packaging | `test_native_stage_needs_no_alias` |
| CUR-3 | Package with a release that discovers only the legacy layout | Staging retries discovery with a relative alias to the bundled CLI. Repeated staging and read-only checks work. | Packaging | `test_release_stage_probes_the_private_alias` |
| CUR-4 | Legacy origin without the exact alias or validated tool list | Reject the result. Preserve existing files. A normal check never adds an alias. | Packaging | `test_release_check_refuses_foreign_alias`, `test_release_check_requires_ready_shipped_tool` |
| CUR-5 | An alias ancestor points outside the staged bundle | Reject before launching Graff or writing outside the bundle. | Packaging | `test_release_refuses_redirected_alias_parent` |
| CUR-6 | The CLI is missing or the CLI or its directory is a symlink | Reject before any probe. Leave no dangling alias. | Packaging | `test_release_requires_a_real_bundled_cli` |
| CUR-7 | Graff reports an unrelated error | Do not stage or retry. | Packaging | `test_release_does_not_retry_unrelated_failure` |
| CUR-8 | The second attempt fails, returns invalid JSON or omits the tool | Remove the newly created link. | Packaging | `test_release_removes_new_alias_when_reconnect_fails` |

## Packaging mutation checks

Each mutation ran against synthetic fixtures in an isolated copy of the checker. The working copy stayed unchanged.

| Change | Original tests | Regression case |
|---|---|---|
| Stage the link even without `--stage` | Caught | CUR-3 |
| Follow a linked alias ancestor | Survived | CUR-5 |
| Retry an unrelated failure | Survived | CUR-7 |
| Skip link cleanup after a failed subprocess | Survived | CUR-8 |
| Skip link cleanup after an incomplete tool list | Survived | CUR-8 |

The attack pass also reproduced three real failures in CUR-6. A missing CLI left a dangling link. A linked CLI and a linked MacOS directory both passed as the embedded host.

After the validation fix all 13 packaging checks passed. The revised suite caught all five mutations, including the four initial survivors. The production checker matched its original checksum after the rerun.

## Fresh Mac trial, December 13, 2026

The signed test app contained the published macOS arm64 Graff 0.302.74.104 binary.
The archive matched the release checksum. No standalone Computer Use app was
copied out of the archive. The private link was relative and the signed app
passed deep, strict signature verification.

| Check | Observation |
|---|---|
| First start in an empty home with a private socket and separate IPC port | No sign-in, no Apple permissions and zero Computer Use calls |
| Test connection through the engine | Scoped discovery followed by reconnect reported 10 tools including `list_apps`. The host call count stayed at zero. |
| Account menu’s device sign-in request and real browser approval | Signed in, including after restarting the test app. A direct `codegraff/auto-low` chat reached the running host. |
| Read a disposable window without Accessibility | The host refused the read and the model reported the missing permission. |
| Attempt to click and type with input off | Both returned the input-off message. The disposable app recorded zero clicks and an empty text field. |

For a positive input test, use a blank scratchpad app with a “Mark sample”
button, a “Sample text” field and an independent event counter. Approve
Accessibility for this exact app build. Leave Screen Recording and whole-screen
access off. Approve one Graff turn with a physical click. Target only the
scratchpad PID and check for one button action and the exact text
`Harbor 42`. After EOF check that the grant is gone. A successful connection
check alone cannot establish those results.

## Live Mac input trial, December 14, 2026

The signed Harness Preview used the same isolated test profile, the published
arm64 Graff 0.302.74.104 executable and a live `codegraff/auto-low` model.
No sign-in secrets or real documents were used as test fixtures. Whole-screen
access, Screen Recording and persistent input remained off.

| Check | Observation |
|---|---|
| Reconnect the shipped server and read the disposable app | Ten tools were available. Graff identified the button and the initial waiting label in one read. |
| Ask for input during setup | The original build raised the window but hid the question. The command timed out. The regression and fix are covered by CUC-9 through CUC-11 in [the connection plan](computer-use-connection.md). |
| Ask again after reaching New chat | A person clicked Allow. Only the next Graff turn was armed. |
| Send a fresh chat through the bundled Harness MCP client | The live turn made four Computer Use calls. The scratchpad independently recorded exactly one button action and an exact match for `Harbor 42` in its initially empty text field. |
| Finish the turn | Armed, held, active and persistent input were all off. Accessibility remained on. |
| Verify in a separate read-only Graff chat without telling it the expected answers | macOS did not expose the window while it was on a different Space. With the scratchpad on the current desktop, one read returned `Sample marked` and `Harbor 42`. The button count remained one. |

For the input turn, target the scratchpad PID only. Get its UI tree, click the
button by reference, type into the field by reference, then read the tree
again. Check the scratchpad's button action count and field value independently
of the agent's report. Keep the window on the current desktop through the last
read. Never substitute a scripted click for the person's approval.
