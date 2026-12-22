# Settings → Account: session sync

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| AS-1 | Opens Account signed in to a synced workspace with two devices | One workspace-only `SyncStatus` read; Session sync, Sync now, the recent last sync and both registered devices are visible. No sign-in pitch or automatic sync. | UI tree | `account session sync: Account shows confirmed status and registered devices` |
| AS-2 | Presses Sync now twice while the engine withholds its reply, then retries a failure | One `SyncWorkspaceNow {}` before the reply, no premature success, a visible failure and one more request on Retry. | UI tree / failure | `account session sync: a held request cannot duplicate or claim success and a failure can retry` |
| AS-3 | Opens Account signed out, then signed in to a local workspace | Only the signed-out view offers sign-in. Neither reads status nor offers or sends manual sync. | UI tree / refusal | `account session sync: signed-out and local workspaces cannot sync manually` |
| AS-4 | Views Account in a window and fullscreen, then asks to sync while offline | The same control and truthful account details in both sizes; the failed sync offers Retry. Run with `dark` false and true for CodeGraff Light and Dark. | Offscreen | `apps/nano/scenes/account-session-sync.json` |
| AS-5 | Receives a stale unconfirmed timestamp, then retries | Only the confirmed reply shows a new last sync time. | UI tree | `account session sync: an unconfirmed manual reply needs Retry before showing a new sync time` |
| AS-6 | Refreshes a missing remote chat in an already-open desktop, then loses HTTP and retries | The existing sidebar watch receives the chat. A failed fetch is refused despite the healthy socket; retry confirms a new pull. | Engine IPC / loopback registry | `manual_workspace_sync_refreshes_the_open_sidebar` |
| AS-7 | Requests a workspace refresh from a local-only profile | The engine refuses without contacting the edge. | Engine | `manual_workspace_sync_refuses_a_local_profile` |

Mutation pass: removing the confirmed-state guard and allowing local-profile polling both survived initially. AS-5 and the strengthened AS-3 killed both mutants; none survived.
