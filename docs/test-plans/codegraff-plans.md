# Desktop Settings › Accounts › CodeGraff plans

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| CP-1 | Opens Accounts signed out and presses Plans twice | A single compact Plans control beside View usage shows the three choices and billing caveats in place, then hides them. The sign-in hint stays put; neither press opens a URL. | UI tree | `CodeGraff plans: signed out, Plans reveals and hides the comparison` |
| CP-2 | Opens Accounts signed in and expands Plans | No duplicate Add credits; Sign out, View usage, account and balance remain visible, including after a usage update. | UI tree / state | `CodeGraff plans: signed in, keep usage and Sign out without Add credits` |
| CP-3 | Chooses Coding Plan or Buy credits | Each button opens only its matching public destination, signed in or out. | routing table via UI tree | `CodeGraff plans: actions open the matching public URLs` |
| CP-4 | Expands Plans after a malformed usage reply | The comparison still works. The usage error remains visible, without a fabricated account or Sign out. | failure / UI tree | `CodeGraff plans: usage failure does not block comparison` |
| CP-5 | Opens Accounts and clicks Plans, then clicks it again | The opaque window shows the native comparison only while expanded, alongside actual usage. | offscreen snap | `scenes/settings-codegraff-plans.json` |

**Control contract.** Visible **Plans**, accessible name `CodeGraff plans` in both states. The featured `Coding Plan` has a `View plan ↗` button with accessible name `Coding Plan`. `Buy credits` is both the visible and accessible name of the prepaid action. Use `App.openExternalUrl` for `https://codegraff.com/coding-plan` and `https://codegraff.com/buy` respectively: the existing offscreen harness records `view.last_opened_url` without invoking a browser. There is no checkout, entitlement check or saved preference here. Sandbox-specific recovery actions are outside this section.

**Comparison copy.** `Free app` (use `your own provider`, which `may charge`); `Coding Plan` (`$20/month`, `Qwen4 35B and Inkling 2 Mini share one quota`, `No automatic fallback to credits`); `Pay as you go` (`Prepaid credits`). `Compute is billed separately`. These are visible text fragments, not tooltips.

From `apps/nano` (synthetic fixtures only):

```sh
../../scripts/heavy-build.sh zig build test -Dtest-filter="CodeGraff plans:"
../../scripts/heavy-build.sh zig build snap -- scenes/settings-codegraff-plans.json /tmp/codegraff-plans-snap
```

## Breaker evidence

**1 tried / 1 killed / 0 surviving.** Redirecting Coding Plan to `/buy` instead of `/coding-plan` failed CP-3 with the wrong recorded URL. The `CodeGraff plans:` filter passed after reversing the edit.

A temporary offscreen probe toggled Plans three times open and closed across malformed and restored usage replies, then pressed Buy credits and Coding Plan in sequence. Toggles opened no URL, both destinations matched, and no sign-out or account activation request was recorded.
