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
| GP-7 | Holds a replacement status request after a valid prompt counter | The old counter disappears after its freshness window, and no overlapping request starts. | RPC and UI tree | `glimmer progress: a stalled replacement sample drops the previous counter` |
| GP-8 | Changes the turn start timestamp while the same chat still reports working | The previous turn's sample clears before the fresh request answers. | Lifecycle and UI tree | `glimmer progress: a new turn on the same working chat cannot reuse its old sample` |
| GP-9 | Sends empty values, negative, fractional and oversized counts, a count above its total, a string count and a right-to-left phase | Each invalid sample clears valid progress and restores the ordinary working label. | Input validation | `glimmer progress: malformed counts and phases clear progress without inventing a counter` |
| GP-10 | Stops, opens Settings, changes agent or loses the engine connection | Polling stops. Returning from an inactive state starts with no stale sample. | Lifecycle and RPC | `glimmer progress: stopping, leaving, other agents and offline stop polling` |
| GP-11 | Receives an unsupported-method error, waits, then reconnects | The old engine is not polled repeatedly. A new connection can report progress again. | Failure and reconnect | `glimmer progress: an unsupported engine stays quiet until a new connection` |

From `apps/nano`, run `../../scripts/heavy-build.sh zig build test -Dtest-filter='glimmer progress:'` and `../../scripts/heavy-build.sh zig build snap -- scenes/glimmer-progress.json .zig-cache/glimmer-light` separately. Repeat the scene with `"dark": true` in a temporary copy. Run the narrow test binary twenty times to check determinism.

## Mutation and attack pass

Four focused production mutations were tried one at a time after the implementation commit. Every mutation was restored before the next. The freshness mutation initially survived the original cases; GP-7 was added and killed it on the repeat run. No mutant remains in production.

| Mutation | Initial result | Final result |
|---|---|---|
| Accept a response for the wrong Glimmer precision | GP-4 failed; 29/30 tests passed | Killed by GP-4 |
| Keep an old counter while its replacement RPC stalls | Original 30/30 tests passed | Killed by added GP-7; 30/31 passed under the mutant |
| Remove the one-request-in-flight branch | GP-2 and GP-7 failed; 29/31 passed | Killed by GP-2 and GP-7 |
| Ignore a changed start timestamp on the same working chat | Added GP-8 failed; 31/32 passed | Killed by GP-8 |

Result: **4 tried, 4 killed, 0 surviving** after the added coverage. GP-9 through GP-11 attack malformed input, Stop and inactive states, engine disconnection, unsupported methods and reconnects. All fixtures and replies are synthetic. No production defect was found. The existing guards already handle the added cases.

The progress RPC identifies the host and model precision, not an individual server request. Attribution between simultaneous turns using the same model on the same host remains outside what this Zig endpoint can prove. No live model weights, network, on-screen app interaction or release action was used in the breaker pass.

The final clean-production `glimmer progress:` filtered build passed with GP-7 through GP-11 included. Production files were verified restored before the tests/docs-only commit.
