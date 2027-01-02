# Glimmer progress in the desktop working row

The synthetic Graff chats use managed Glimmer INT4 and INT8. The UI receives scripted `GetNativeGlimmerProgress` replies through the app's RPC multiplexer. The tests advance the UI clock and release held replies explicitly. They need no model weights or network.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| GP-1 | Waits while the server loads, reads 137 of 512 prompt tokens, then emits 23 tokens with a 4096 token limit | One visible action row retains the timer. Loading has no count, prefill shows 137/512 and generation shows only 23 tokens. | UI tree | `glimmer progress: the working row follows real phases and never treats the output limit as a goal` |
| GP-2 | Delays a status reply for three seconds, then releases it | No overlapping calls, no speculative progress, no full status requests and no extra poll after half a second. | RPC | `glimmer progress: one request in flight and at most one poll per second` |
| GP-3 | Opens other models and similar names, then starts, stops and restarts Glimmer | Only the active working Glimmer chat polls. A new turn begins without the previous sample. | Eligibility and lifecycle | `glimmer progress: only a working managed Glimmer chat polls and idle forgets its result` |
| GP-4 | Receives a null sample, the wrong model precision or a server error after valid progress | Each loss of status restores the usual working label. | Failure | `glimmer progress: null, an error or a mismatched precision clears the last sample` |
| GP-5 | Switches from local INT4 to remote INT8 with the first request outstanding | Only progress for the selected device and precision appears, even when replies arrive out of order. | UI and RPC | `glimmer progress: a late local reply cannot become the remote chat's progress` |
| GP-6 | Views a synthetic prompt in a normal window and fullscreen, then finishes the turn | The same prompt counter appears in both modes and disappears on idle. | Offscreen scene | `scenes/glimmer-progress.json` |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter='glimmer progress:'` and `../../scripts/heavy-build.sh zig build snap -- scenes/glimmer-progress.json .zig-cache/glimmer-light` separately. Repeat the scene with `"dark": true` in a temporary copy. Run the narrow test binary twenty times to check determinism.
