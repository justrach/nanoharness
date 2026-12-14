# Codegraff browser sign-in failures

Run `../../scripts/heavy-build.sh zig build test -Dtest-filter='Codegraff browser sign-in'` from `apps/nano`. These tests use synthetic status replies and start after the browser opens. They require no credentials or network.

| ID | The caller | Then | Layer | Test |
|---|---|---|---|---|
| CG-1 | Starts signing in and denies the browser request | Pending remains while approval is outstanding. Denial stops polling, names the reason once and restores **Sign in with Codegraff**. Workspace sync stays separate. | Engine replies and account menu | `Codegraff browser sign-in denial stops polling and offers a retry` |
| CG-2 | Leaves the browser link until the gateway expires it | The expired-link notice appears once, polling ends and the menu offers a fresh sign-in. Opening the menu again does not repeat the cached error. | Engine replies and account menu | `Codegraff browser sign-in expired link stops polling and offers a retry` |
| CG-3 | Receives a familiar denial followed by a synthetic URL and token | Only the generic recovery instruction is shown. Polling ends. | Status handler | `Codegraff browser sign-in hides an unfamiliar terminal error` |
| CG-4 | Receives a stale expiry while waiting and after approval | The pending attempt continues. Approval ends polling and shows the account. Neither reply triggers a failure notice. | Status handler and account menu | `Codegraff browser sign-in ignores stale errors while waiting and after approval` |

## Mutation pass

| Temporary change | Result |
|---|---|
| Return an unfamiliar gateway error verbatim | Survived the original tests. CG-3 caught the synthetic URL and token on rerun. |
| Treat a stale error as terminal during browser approval | Survived the original tests. CG-4 caught the interrupted attempt on rerun. |
| Report a stale error after sign-in succeeds | CG-4 caught the incorrect notice. |
| Report the previous failure every time the menu opens | CG-1 and CG-2 caught the repeated notice. |

All four mutations were caught and the original production checksum was verified after restoration. The focused test binary passed 20 consecutive runs.
