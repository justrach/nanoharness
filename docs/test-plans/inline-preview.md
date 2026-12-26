# Choosing a preview in chat

The preview request belongs to one accepted local send and the current chat's service subscription. Only eligible local sites count. Opening a preview, dismissing the request or leaving that chat ends the request. No preference is saved. The chooser keeps the decision with the user if a site disappears.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| IP-1 | Asks to open the app or mentions it in prose | Only an explicit, whole request qualifies | Rule | `context preview recognizes explicit requests only` |
| IP-2 | Sends a rejected, negated, remote, withdrawn, other-chat or valid prompt | Only the acknowledged, valid local prompt reveals the chooser | UI tree | `inline preview requires an accepted local request for the selected chat` |
| IP-3 | Selects Market from two safe sites and one ineligible site, then closes the tab | Names and endpoints appear above the composer. Only Market opens. The draft stays intact and later discovery cannot reopen the tab | UI tree | `inline preview chooses a named eligible service beside the draft` |
| IP-4 | Waits through empty, unsafe-only and mixed snapshots | Cancellable feedback stays near the composer until the sole safe site opens at its proxy address | UI tree | `inline preview waits for eligible sites and opens the sole safe proxy` |
| IP-5 | Sees two sites appear, then one disappear, and activates the remaining accessible button | The chooser updates without selecting on the user's behalf. Activation opens Docs | UI tree and accessibility | `inline preview updates a live choice without choosing for the user` |
| IP-6 | Clicks Cancel or presses Escape while waiting or choosing during work | The request disappears. No interrupt is sent. A late server cannot open until a new request | UI tree and keyboard | `inline preview Cancel and Escape dismiss only the request while a turn runs` |
| IP-7 | Waits 90 seconds, receives a remote or failed snapshot, disconnects, leaves and returns, or sends a new prompt | Stale controls disappear and later snapshots cannot grant access | UI tree and failure | `inline preview ends on timeout, invalidation or leaving the chat` |
| IP-8 | Submits “Let's open the app”, goes fullscreen and selects Market | Both sites appear inline in both layouts. The command-palette notice is gone. Market opens at port 5173 | Scene | `apps/nano/scenes/inline-preview.json` |
| IP-9 | Tabs out of a draft and uses Down and Return | The chosen site opens and the draft stays unsent | UI tree and keyboard | `inline preview keyboard chooses a service without sending the draft` |
| IP-10 | Receives two acknowledgments in reverse order | The older request cannot supersede the newer instruction | State | `inline preview drops a superseded acknowledgment from the same frame` |
| IP-11 | Activates an old accessible button as all services disappear and a new one arrives | Only the new button can open its site, and only on activation | UI tree and accessibility | `inline preview ignores an old accessible button after all sites change` |
| IP-12 | Tabs to Docs, then receives an earlier row and a second name for the Docs address | Docs retains keyboard focus, its address appears on one button, and Return opens Docs | UI tree and keyboard | `inline preview keeps keyboard focus on the same endpoint after rows change` |
| IP-13 | Uses Tab, Up and Return to cancel with another preview acknowledgment in flight | The late reply and a new snapshot leave the draft unsent and the panel closed. A fresh request succeeds | UI tree and keyboard | `inline preview keyboard Cancel invalidates a pending acknowledgment` |
| IP-14 | Chooses a site exactly 90 seconds after sending, before the next frame | The request still has a wakeup at 89.999 seconds. At 90 seconds it expires without opening a browser | State and timing | `inline preview rejects activation at the exact deadline before the next frame` |
| IP-15 | Cancels and requests the same sites again, then activates the previous Docs button | Only the new request’s button can open Docs | UI tree and accessibility | `inline preview ignores an accessible press from a canceled request for the same sites` |

## Verification

From `apps/nano`, run the following with the shared build queue. The scene captures both layouts before its first chooser assertion so the same input can record the baseline. For the dark images, run a copy of the scene with `"dark": true`.

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="inline preview"
../../scripts/heavy-build.sh zig build test -Dtest-filter="context preview"
../../scripts/heavy-build.sh zig build snap -- scenes/inline-preview.json .zig-cache/inline-light
```

All data is synthetic. The existing context preview suite also guards the single-site fast path, the 89.999-second boundary, stale acknowledgments and refusals.

## Baseline at 8e379beb

All six new UI tests compiled and failed with `MissingInlinePreview` on every one of 20 runs. Both scene appearances failed on step 11 after the windowed and fullscreen captures. The old notice sends the user to the command palette. A single-service control using the same scene reached `localhost:5173` successfully.

## Control review

1. **It works.** The whole 36 px service row opens its displayed address. Tab from the composer, arrow keys and Return, pointer clicks and accessibility activation use the same buttons. Cancel and Escape dismiss the request without interrupting the turn (IP-3, IP-5, IP-6, IP-9).
2. **It says what is true.** Empty and ineligible results show “Waiting for a preview server…”. The question appears when a choice is needed. Each endpoint uses the address that will actually open, including the proxy port (IP-3 to IP-5).
3. **One action, one control.** Each distinct local address gets one row. The header has one Cancel button with a 32 px target. There is no second notice pointing to the palette.
4. **Errors help.** The 90-second deadline, discovery failure, disconnect and remote host each remove the request and explain what happened. A missing server calls for starting one. A lost connection calls for reconnecting (IP-7).
5. **State stays put.** The chooser is a sibling of the keyed composer. Existing drafts stay intact and switching chats clears the transient request. It writes no preferences. Late replies and removed buttons cannot reopen the preview (IP-3, IP-7, IP-9 to IP-11).
6. **Text behaves natively.** The composer keeps its own editor and remains focused when the chooser appears. Moving into the list with Tab preserves the draft. Marked text stays with the editor. The labels are buttons, with full names and addresses available to assistive technology.
7. **Markdown and math render.** Service labels are plain UI text. This change leaves transcript Markdown, math rendering and text selection code unchanged.
8. **Status is honest.** Waiting, choosing and failure have distinct states. A disappearing site cannot trigger an automatic selection. No status promises that a server has loaded successfully (IP-4, IP-5, IP-7, IP-11).
9. **Window and fullscreen match.** The Codegraff Light and Dark captures show the same two rows, addresses, spacing and Cancel action in both layouts. Extra checks at 500 × 530 using Catppuccin Mocha in Developer, Design and Zen showed the question wrapping within the pane.
10. **Evidence is synthetic.** The windowed and fullscreen images come from `scenes/inline-preview.json` and its dark variant. Market and Docs are synthetic discovery entries. The final scene checks the integrated browser address without contacting a server.

## Implementation checks

The nine inline UI tests passed on twenty consecutive runs of the filtered executable. For this check, build once from `apps/nano` with `../../scripts/heavy-build.sh zig build test-build -Dtest-filter="inline preview"` and run `zig-out/bin/test` twenty times. Both appearances passed the scene through selection of Market at `localhost:5173`.

## Breaker checks

The focused tests run against `3d4a7b7f` with synthetic service snapshots and an injected clock. Each mutation changes one line and is removed before the next build.

| Mutation | What the test caught | Result |
|---|---|---|
| Allow automatic selection when a list shrinks to one site | The remaining site opened without a choice | Killed by IP-5 and IP-11 |
| Expire only after 90 seconds instead of at 90 seconds | Activation at the deadline queued a browser before the next frame | Killed by IP-14 |
| Clear the chooser on Cancel but leave pending acknowledgments valid | A late acknowledgment restored the chooser after keyboard cancellation | Killed by IP-13 |
| Reuse one chooser key across requests for the same endpoints | Pressing a stale accessibility button opened Docs for the next request | Killed by IP-15 |

Four mutations tried, four killed, none surviving. IP-13 to IP-15 each caught a change that passed the original nine inline tests. IP-12 checks keyboard selection when rows move and discovery reports the same address under both English and Arabic names.

After restoring the production files, the filtered executable passed on 20 consecutive runs. Each run included all 13 inline preview cases and 35 tests in total. The four additional cases found no defect in the restored implementation.
