# Computer Use onboarding on macOS

## Simulated walkthroughs

Three reviewers took different user roles and reviewed the native screens before and after the changes. Automated tests exercise the controls and check state. These results describe the simulated tasks and do not measure human completion rates.

| Goal | Initial difficulty | Outcome |
|---|---|---|
| Inspect an app without giving it input | The blank chat had no entry point. | **Computer Use → Use example** stages an editable Calculator question. Sending it shares the running app list. For text exposed by an app, the Accessibility row explains what the user needs. |
| Allow one action and know when it ends | A turn sounded like a single click. A connected agent still appeared after Stop. | The reviewer chose to leave input off because the grant covers multiple actions across apps in any Graff chat. Stop blocks new requests. Resume leaves Graff input off. |
| Recover after skipping a Mac permission | Searching for Accessibility opened a long list of agents. The permission button offered no next step after a denial. | The result leads to the permission rows. The relevant retry opens System Settings, and the hint clears when Harness sees the grant. |

The initial six UI tests failed against the existing embedded Computer Use implementation. The initial scene stopped at the missing starter. The final onboarding filter passed 20 consecutive runs. No live model, user app list or system permission change was involved. Live use requires a Graff build that discovers the embedded Computer Use server.

## Scenarios

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CUO-1 | Opens Computer Use from a blank local Graff draft with eleven agents installed | Settings opens to Agents with Stop near the top and Use example visible. Both permissions can stay off. | UI tree | `cua onboarding: start from a blank Graff draft and edit an unsent example` |
| CUO-2 | Chooses Use example and types | The same draft contains an editable Calculator question using list_apps. No chat, tool call, permission prompt or grant was created. | UI tree, state | `cua onboarding: start from a blank Graff draft and edit an unsent example` |
| CUO-3 | Changes agent, targets a remote device, or arms input | The idle starter is exclusive to local Graff and never duplicates a status chip. | UI eligibility | `cua onboarding: only idle local Graff offers a starter` |
| CUO-4 | Searches Settings for “computer use”, “accessibility”, “Screen Recording”, “whole screen” or “nanocua” and chooses Computer Use | The card and actions are in view in a normal window without scrolling. | UI tree | `cua onboarding: search takes the user directly to the controls` |
| CUO-5 | Clicks the stopped status chip | Resume is in view. The example cannot change the draft or resume access. | UI tree, refusal | `cua onboarding: stopped chip reveals Resume and blocks the example` |
| CUO-6 | Opens the card with work in the composer | The example cannot replace existing text. | State, refusal | `cua onboarding: preserve an existing draft` |
| CUO-7 | Asks for Accessibility, retries after denial, then grants it | Guidance names the setting, the retry requests only Accessibility, and the guidance clears after polling. | Failure, recovery | `cua onboarding: explain and retry Accessibility until granted` |
| CUO-8 | Starts in a new project chat, visits Computer Use and chooses the example | The starter, permission explanation and editable example are visible in sequence. | Snap | `scenes/computer-use-onboarding.json` |
| CUO-9 | Simulated Graff requests the example tool, then tries to open Calculator | The fake app list reaches Graff. The action is refused before it reaches the backend. | Scoped MCP, fake backend | `cua onboarding: the example tool works without input or either Mac permission` |
| CUO-10 | Stops with one active turn and another armed, then resumes | Both grants are revoked and the controls explain what will stay off. | UI tree, state | `cua onboarding: Stop cancels active and armed turns and Resume keeps them off` |
| CUO-11 | Searches for Accessibility, requests it, then reopens from Stopped | Capture search, destination, retry and Resume with eleven agents in Codegraff Light and Dark, windowed and fullscreen. | Offscreen screenshots | `cua walkthrough: capture Settings discovery and return with synthetic agents` |
| CUO-12 | Attaches a file with an Arabic name to an otherwise empty draft, visits Computer Use, then removes the attachment | The file stays in the draft. Use example is available only after removal. | UI tree, state | `cua onboarding: an attachment alone protects a draft from the example` |
| CUO-13 | Opens Computer Use at 546 × 740, scrolls past Stop, closes Settings and returns from the starter | Stop and Use example are back in view. The example still opens an unsent draft. | UI tree, state | `cua onboarding: return to the top after scrolling on a narrow Mac` |
| CUO-14 | Arms input for the next Graff turn while viewing the example | Use example disappears until access returns to idle. | UI tree, refusal | `cua onboarding: Stop cancels active and armed turns and Resume keeps them off` |
| CUO-15 | A client stays connected after Stop | The connection count explicitly says new requests are blocked. The warning clears after Resume. | UI tree, state | `cua onboarding: Stop cancels active and armed turns and Resume keeps them off` |
| CUO-16 | Starts with Graff’s default deferred MCP schemas | The example names `mcp__nanocua__list_apps` so Graff can resolve it on the first turn. | UI tree, snap | `cua onboarding: start from a blank Graff draft and edit an unsent example` |

Run from `apps/nano` on macOS with an empty output directory. The fake permission callbacks and engine use synthetic data throughout.

```sh
mkdir -p /tmp/cua-onboarding
NANO_CUA_SNAP_DIR=/tmp/cua-onboarding ../../scripts/heavy-build.sh zig build test -Dtest-filter='cua'
../../scripts/heavy-build.sh zig build snap -- scenes/computer-use-onboarding.json /tmp/cua-onboarding/scene
```

## Mutation pass

Each change ran separately with `../../scripts/heavy-build.sh zig build test -Dtest-filter='cua onboarding' --summary all`. The original file was restored byte for byte after each run.

| Temporary change | Result |
|---|---|
| Ignore attachments when checking for an empty draft | Survived the original suite. CUO-12 caught it on rerun. |
| Route an Accessibility retry to Screen Recording | CUO-7 caught the wrong permission. |
| Offer the example while input is armed | Survived the original suite. CUO-14 caught it on rerun. |
| Keep the previous scroll position on a return visit | CUO-13 caught Stop outside the window. |

Four mutations tried, four caught, zero surviving after the added coverage.

## Finding Computer Use in an existing chat

The new-chat starter disappears after the first message. With no active grant,
there was no corresponding route below the composer. These tests use the
desktop view with a synthetic local Mac, a remote computer and an unsent draft.
The shortcut opens the existing controls without authorizing a request.

| Id | Action | Expected result | Layer | Test under `cua session shortcut:` |
|---|---|---|---|---|
| CUO-17 | Click the outside edge of Computer Use under a local Graff chat | One labelled monitor button has a 32 pt target. The one-turn switch is in view. Escape restores the same chat and draft without a permission request or tool call. | UI, pointer | `click from a local Graff chat to review access and return to the draft` |
| CUO-18 | Use the icon on a 390 pt window with the sidebar closed | The accessible Computer Use button opens the same settings without changing access. | UI, accessibility | `compact icon opens the same controls via accessibility` |
| CUO-19 | Switch from a remote chat to a different agent or a chat with an unknown host | Only a Graff chat on this Mac offers the local shortcut. | UI, scope | `remote, unknown and other agents never point to this Mac` |
| CUO-20 | Arm one turn, stop Computer Use, then resume | Existing status controls replace the idle shortcut. Resume brings the shortcut back with input off. | UI, status | `active and stopped controls take its place` |
| CUO-21 | In a 390 × 684 chat, use the shortcut twice in each theme | Stop, Test connection, the next-turn switch and Back fit in the window. Clicking Back and pressing Escape each restore the same chat, shortcut and draft. | UI, compact layout and navigation | `compact controls fit and both Back and Escape restore the draft` |

From `apps/nano`, set `NANO_CUA_SNAP_DIR` to an existing empty directory
and run `../../scripts/heavy-build.sh zig build test -Dtest-filter='cua session shortcut:'`.
The `synthetic pictures` test saves the chat and its settings destination in
Codegraff Light and Dark at windowed, fullscreen and compact sizes.

### Existing chat mutation and interaction checks

| Temporary change | Result |
|---|---|
| Treat two known device IDs as local even when they differ | CUO-19 caught the shortcut appearing on a remote chat. |
| Clear the composer when the shortcut opens | CUO-17 caught the lost draft after a pointer click and CUO-18 caught it after an accessibility press. |

Both mutations were caught. The shortcut implementation matched its original
bytes after each run. Before CUO-21 was added, the original 21-test binary
passed 20 consecutive runs without mutations.

The compact screenshot exposed a separate defect. The Settings navigation
occupied most of the window, cutting off Stop and pushing the one-turn
switch below the initial viewport. CUO-21 failed before the fix because
Stop extended 38 pt beyond the right edge of the 390 pt window. It checks
the actual control bounds and both ways back to the chat.


After the layout fix, all 22 focused tests passed. At 390 × 684 the direct
route displays one scrolling settings column with a pinned Back control.
Back and Escape both restore the draft. The control screenshots at normal
and fullscreen sizes were unchanged in Light and Dark.
