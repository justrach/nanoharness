# Test connection in Computer Use

| Id | The user | Then | Layer | Test |
|---|---|---|---|---|
| CUC-1 | Opens Computer Use and clicks Test connection twice while discovery is pending | One status call, a visible wait state, one reconnect scoped to nanocua and confirmation after the tool list arrives. No chat, tool call, grant or permission prompt. | UI, RPC | `cua connection: one explicit check verifies the embedded catalog without acting` |
| CUC-2 | Checks an unavailable, disabled or custom server | The reason and recovery appear. No server is started, enabled or reconfigured. | refusal | `cua connection: respect disabled and custom servers and explain missing Graff support` |
| CUC-3 | Checks a stale catalog, a failed reconnect or a ready server missing list_apps, then retries | Each failure has guidance and the next check can succeed. The existing draft stays intact. | failure, recovery | `cua connection: require a live app list tool and recover on retry` |
| CUC-4 | Presses Stop during discovery | A late result does not start the reconnect or restore access. | refusal | `cua connection: Stop blocks pending discovery` |
| CUC-5 | Starts from a fresh local Graff draft and checks the connection | A missing server prompts an update and a later successful check clears that advice. | scene | `computer-use-connection.json` |
| CUC-6 | Receives a response at the 15-second deadline, then retries after a second timeout | Neither expired check reconnects. A late reply during retry is ignored, the new check can succeed and its confirmation expires after 30 seconds. | UI, clock, RPC | `cua connection: expire discovery at the deadline and ignore a stale reply during retry` |

Run from `apps/nano` on macOS. All replies come from the synthetic engine. Set
`NANO_CUA_SNAP_DIR` to an existing directory for light and dark screenshots
in a normal window and fullscreen.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="cua connection"
../../scripts/heavy-build.sh zig build snap -- scenes/computer-use-connection.json /tmp/cua-connection
```

## Mutation checks

| Temporary change | First run | Final result |
|---|---|---|
| Accept a custom server instead of requiring a shipped one | Caught | CUC-2 |
| Ignore the enabled flag when the server reports ready | Survived | CUC-2 now checks contradictory status and opt-in responses |
| Trust an on-demand catalog without a ready handshake | Caught | CUC-3 |
| Accept any tool in place of `list_apps` | Caught | CUC-3 |
| Accept a reply at exactly 15 seconds | Survived | CUC-6 now dispatches before the deadline redraw |

All five mutations were caught after extending the tests. The clean filtered
run passed 20 checks. Each mutation ran alone and the production file's
checksum matched after each restoration.

## What to do after a successful check

| Id | The user | Then | Layer | Test |
|---|---|---|---|---|
| CUC-7 | Checks the connection with Accessibility off and then grants Accessibility | The confirmation initially says to turn on Accessibility. After the next poll, the confirmation points to the existing next-turn input switch. Input stays off. | UI, clock | `cua connection: next steps distinguish Accessibility from a Graff turn` |
| CUC-8 | Asks for Accessibility while the grant remains off | Open Settings and Show in Finder are both reachable. Only an explicit Finder click invokes the fake reveal hook. No additional access is requested. Both actions disappear after the grant is recognized. | UI, refusal | `cua connection: next steps reveal the app in Finder only on request` |

Both tests run at 546 and 960 points wide with synthetic permission callbacks.

## Matching the Mac permission list

On the test Mac running macOS 27.2.1, the Accessibility link opened Privacy &
Security → Device Control and Data Access. The list had separate switches for
Harness Preview and nanocua. The old instructions always named Harness and
Accessibility. The running GUI owns the permission check.

The regression test `cua onboarding: name the running app and current Mac pane before and after opening Settings`
failed with the old labels. It also exposed a missing next step when the user
granted access without first testing the connection.

| State | Expected result |
|---|---|
| Access is off | Show the running bundle’s display name and the pane for this macOS version. |
| User opens System Settings | Keep the exact switch name visible alongside the Finder fallback. |
| macOS reports access | Remove the retry hint and name the next-turn switch. Screen Recording and input stay off. |
| User arms one turn | Remove the instruction to enable input. |
| User requests screenshots | Name the running app in the restart instructions. |

Capture the synthetic `permission` and `next` scenes with `NANO_CUA_SNAP_DIR`
and the test filter `cua onboarding: name`. The test covers Codegraff Light
and Dark in a window and fullscreen. Only the wording changes. The permission
checks, approval lifetime, controls and saved state stay the same.

## First-run approvals

On a fresh profile, a Computer Use request raised the setup window without
showing the decision. The control client reported the host as unreachable.
Setup returned before the approval overlay could draw or expire the request.

| Id | The user | Then | Layer | Test under `cua setup prompt:` |
|---|---|---|---|---|
| CUC-9 | Receives a Graff input request during the first setup step | Both buttons fit. Allow ignores clicks during the first 0.7 seconds and rejects simulated input. Deny refuses the request. A trusted click arms one turn only. Setup stays on the same step. | UI, refusal | `setup stays on the same step through a hardware-checked one-turn decision` |
| CUC-10 | Leaves the request alone | The original caller gets an expired reply at 60 seconds, even without polling the host. Input stays off. | UI, clock, RPC | `unanswered request replies expired at 60 seconds without a status poll` |
| CUC-11 | Watches the time remaining | Tabular seconds count down to the existing deadline. The decision target stays in place. | UI, clock | `the visible countdown schedules each second without moving the controls` |
| CUC-12 | Opens setup again after a chat | A stale composer anchor cannot move the approval. The rendered Allow button contrasts with the surrounding card in a light window and dark fullscreen. | UI, pixels | `Allow paints over setup and ignores a previous chat's composer` |

Run the `cua setup prompt:` filter with `NANO_CUA_SNAP_DIR` set to an
existing directory to save the synthetic first step with a request pending
in Codegraff Light and Dark at compact, normal and fullscreen sizes.

### First-run mutation checks

| Temporary change | First run | Regression |
|---|---|---|
| Wake only at expiry, leaving the countdown stale | Caught | CUC-11 |
| Draw the approval beneath the opaque setup surface | Survived | CUC-12 compares the painted button with its gutter. Hit testing alone still found the hidden control. |
| Use the previous chat's composer to position a request during setup | Survived | CUC-12 injects a stale rectangle and checks the button stays put. |

The revised tests caught all three mutations. The production source matched
its original checksum after each run. With the original source restored, the
`cua setup prompt:` filter passed 20 consecutive runs of 21 tests each.
