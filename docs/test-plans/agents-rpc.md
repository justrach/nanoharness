# Agents settings replies

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter="agents rpc"` from `apps/nano`. The tests deliver synthetic frames through the real RPC mux. A zero-capacity writer exercises the synchronous send failure without a socket. A failing allocator affects only RPC registration.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AR-1 | Toggles an agent remotely, returns to this computer and receives the remote catalog last | The current catalog survives in both Settings and the composer | RPC and state | `agents rpc late remote toggle preserves the local settings and composer catalogs` |
| AR-2 | Changes devices and comes back before an old toggle fails | Only the new failure is shown | RPC and state | `agents rpc late toggle error cannot follow a device switch even after switching back` |
| AR-3 | Cancels an install and starts another on the same or a different device | Only the current cancellation can report an error | RPC and state | `agents rpc late cancellation cannot report an error on another install` |
| AR-4 | Opens Agents when a socket write fails | The catalog and settings leave loading and the page reports the cause | Transport and state | `agents rpc synchronous write failure ends loading and reports why` |
| AR-5 | Changes compaction when a socket write fails and retries offline | Saving ends, the confirmed value remains, and both errors appear in turn | Transport and state | `agents rpc synchronous write failure releases saving without replacing the confirmed value` |
| AR-6 | Starts an install when the mux cannot allocate a frame | Installation fails visibly, the busy flag clears, and a retry succeeds | Allocation and state | `agents rpc failure before mux registration releases the install and permits retry` |
| AR-7 | Toggles two agents before either reply, then gets one success and a rejection for the second request | Both reply orders keep the accepted catalog in Settings and the composer, along with the later failure message | RPC and state | `agents rpc a rejected toggle preserves another accepted toggle in either order` |
| AR-8 | Toggles two agents successfully before either reply | Both reply orders keep the newer catalog in Settings and the composer | RPC and state | `agents rpc two accepted toggles keep the newest catalog in either order` |
| AR-9 | Returns to this computer before a remote toggle succeeds, without toggling locally | Neither local catalog receives the remote reply | RPC and state | `agents rpc previous device catalog is ignored even without a new toggle` |

AR-1 through AR-6 failed on the original handlers. The other 19 tests in that focused run passed.

## Breaker results from the original implementation

Nine mutations tried, nine killed, zero surviving. The first six checked the initial fix. The last three checked the revised handling of overlapping requests. Each mutation ran alone and was restored before the next.

| Mutation | Caught by |
|---|---|
| Keep the pending toggle through a device change | AR-2 |
| Leave cancellation pending when the install ends | AR-3 |
| Leave cancellation pending when the device changes | AR-3 |
| Only accept a reply when its assigned ID matches the slot | AR-4, AR-5, AR-6 |
| Omit the fallback when registration fails without a callback | AR-6 |
| Accept replies for empty slots | AR-1, AR-2, AR-3 |
| Keep the previous device's range of valid request IDs | AR-9 |
| Allow an older snapshot to replace a newer success | AR-8 |
| Only accept a successful toggle if it was the last request sent | AR-7 |

The extra sequences covered overlapping toggles, a right-to-left catalog label and late success with no local request. AR-7 exposed a defect in the first fix. A single pending toggle ID discarded the first successful change when the second request failed. The composer then had zero agents in the synthetic case instead of one. AR-8 and AR-9 already passed.

The revised handlers passed all nine cases in 20 consecutive runs on macOS.
