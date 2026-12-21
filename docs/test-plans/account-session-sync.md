# Settings → Account: session sync

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AS-1 | Opens Account signed in to a synced workspace with two devices | One workspace-only `SyncStatus` read; Session sync, Sync now, the recent last sync and both registered devices are visible. No sign-in pitch or automatic sync. | UI tree | `account session sync: Account shows confirmed status and registered devices` |
| AS-2 | Presses Sync now twice while the engine withholds its reply, then retries a failure | One `SyncWorkspaceNow {}` before the reply, no premature success, a visible failure and one more request on Retry. | UI tree / failure | `account session sync: a held request cannot duplicate or claim success and a failure can retry` |
| AS-3 | Opens Account signed out, then signed in to a local workspace | Only the signed-out view offers sign-in. Neither offers or sends manual sync. | UI tree / refusal | `account session sync: signed-out and local workspaces cannot sync manually` |
| AS-4 | Views Account in a window and fullscreen, then asks to sync while offline | The same control and truthful account details in both sizes; the failed sync offers Retry. Run with `dark` false and true for CodeGraff Light and Dark. | Offscreen | `apps/nano/scenes/account-session-sync.json` |
