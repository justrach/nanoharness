# Stale local engine restart — test plan

Scope: explicit restart of a stale local managed headless engine only. Confirmation sends one `StopEngine` RPC on the current connection; no process signal or premature restart claim is allowed. The synthetic RPC scene and temporary lock fixtures do not contact or signal a real engine.

| Id | User/caller | Then | Layer | Test |
|---|---|---|---|---|
| SR-1 | Confirm restart of a stale same-connection local bundled/managed endpoint with no explicit token | Exactly one `StopEngine` is sent, with no PID override | RPC scene | `confirmed stale restart sends one StopEngine on its current connection` |
| SR-2 | Cancel with the button or Escape | Zero RPCs | state/UI | `cancelling stale restart sends no RPC and duplicate confirmation is ignored`; `restart confirmation traps Cmd+K and Escape cancels without an RPC` |
| SR-3 | Confirm twice | Only one RPC is sent | state | `cancelling stale restart sends no RPC and duplicate confirmation is ignored` |
| SR-4 | Confirm and receive acknowledgment while socket remains connected | Restart remains pending; acknowledgment alone does not claim a restart | RPC/state | `confirmed stale restart sends one StopEngine on its current connection` |
| SR-5 | Connection drops after confirmation and the replacement is still old | Keep the warning actionable; clear stale pending state on the new connection | lifecycle/state | `an old fallback clears pending restart state for explicit retry without looping`; actual managed process startup is not exercised by the synthetic fixture |
| SR-6 | Replacement binary is still stale | Do not automatically repeat automatic replacement | state | `an old fallback clears pending restart state for explicit retry without looping` |
| SR-7 | Endpoint reports unsupported RPC or acknowledges without disconnecting | Keep stale state, show an actionable error, and don't claim restart | failure/UI | `unsupported StopEngine response is reported without claiming restart`; `an acknowledged stop that never disconnects returns an actionable timeout`; UI error-modal trapping is covered by `restart confirmation traps Cmd+K and Escape cancels without an RPC` |
| SR-8 | Offscreen mode, `HARNESS_NANO_NO_ENGINE_START`, or explicit external token | No restart action | refusal/state | `stale restart refuses external-token, offscreen, and unmanaged endpoints` |
| SR-9 | Local engine lock owner changes after version observation | Do not open confirmation or send RPC to the replacement owner | refusal/state | `stale restart refuses when the local lock owner changes after version observation` |
| SR-10 | Engine acknowledges, disconnects, and nothing reconnects before the timeout | Release the pending dialog with "hasn't reconnected"; offer only Close, and no restart control in the sidebar, until an engine is connected | lifecycle/UI | `a confirmed restart whose engine never reconnects releases the dialog`; `restart warning and confirmation render windowed and fullscreen in both appearances` |
| SR-11 | A failed attempt is retried before its timer fires | The first attempt's timer doesn't end the second attempt early | state | `an earlier attempt's timeout doesn't cut a later restart short` |

The current-version clearing path is covered by `a current engine version clears stale restart state`. Confirmation/error rendering and keyboard trapping are covered by `restart confirmation traps Cmd+K and Escape cancels without an RPC`. The scene RPC fake is the in-memory `Engine.scene` fixture; tests create only a synthetic temporary data directory and lock stamp and never contact or signal a real engine. Timeout handling is covered by `an acknowledged stop that never disconnects returns an actionable timeout`. Actual managed process startup is not exercised by the synthetic fixture. Late timer delivery is covered by SR-10 and SR-11; late RPC replies are dropped by the request id and connection generation checks in `onForceStop`.

## Breaker results

Mutation pass (each source edit was reversed immediately after its test; no mutant remains installed):

| Mutation | Narrow test | Result |
|---|---|---|
| Reverse stale-pending generation comparison (`!=` to `==`) | `old fallback clears pending restart state` | Killed: failed because `force_pending` remained set after the fallback connection. |
| Bypass stale-PID/current-owner comparison in `openForceRestart` | `stale restart refuses when the local lock owner changes after version observation` | Killed: the mutated code opened confirmation after the lock changed. |
| Remove explicit-token refusal from `openForceRestart` | `stale restart refuses external-token` | Killed: external-token fixture unexpectedly opened confirmation. |
| Invert StopEngine `ok: true` validation | `unsupported StopEngine response is reported`; then `confirmed stale restart sends one StopEngine` | First test passed (unsupported error still refused); confirmation test killed it because the valid acknowledgment no longer left restart pending. |
| Invert acknowledged-timeout branch | `an acknowledged stop that never disconnects returns an actionable timeout` | Killed: the timeout message no longer identified the acknowledged-but-still-connected engine. |
| Drop error-modal state from key trap | `restart confirmation traps Cmd+K and Escape cancels without an RPC` | Killed: Cmd+K opened the palette while the error dialog was visible. |
| Ignore a pending restart from an earlier connection in the timeout (the previous behaviour) | `a confirmed restart whose engine never reconnects releases the dialog` | Killed: `force_pending` stayed set, so the dialog held every key. |
| Let every armed timer time out the restart | `an earlier attempt's timeout doesn't cut a later restart short` | Killed: the first attempt's timer ended the second attempt. |
| Draw **Restart engine…** without a connection to the old engine | `restart warning and confirmation render windowed and fullscreen in both appearances` | Killed: the button was drawn while disconnected. |

Attack pass: repeated confirmation/cancel, old fallback, unsupported RPC, lock-owner replacement, acknowledged-without-disconnect timeout, and Cmd+K/Escape are covered by the named synthetic tests. The generation, owner, timeout, and modal mutations were killed by their respective regressions. All fixtures are in-memory RPC/temp-lock fixtures, not live-engine tests. Actual managed process startup and late callback delivery remain unverified.
