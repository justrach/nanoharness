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
