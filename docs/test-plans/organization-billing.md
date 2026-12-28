# CodeGraff organization billing on desktop

Settings → Accounts uses the billing identity in the selected device's
`CodegraffUsage` reply. The browser handles membership and the choice of
account. These tests use synthetic gateway replies and the desktop's
existing sign-in RPC. They neither store a selection nor require a login.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| OB-1 | Decodes a gateway summary and serializes it for desktop | The optional `organization_name` and usage fields survive. Legacy and null values keep the same personal identity. | Rust wire | `usage_round_trips_organization_billing_from_the_gateway_to_the_desktop` |
| OB-2 | Opens Accounts signed out on another computer, then locally | Only this device explains the Personal or organization choice in the browser and offers sign-in. | UI tree | `organization billing: only local sign-in explains the browser choice` |
| OB-3 | Clicks Sign in and gets no browser URL | One `CodegraffSignIn` call, an explanation, and the same choice and retry control. | Failure | `organization billing: only local sign-in explains the browser choice` |
| OB-4 | Opens Accounts with organization usage | The organization name, badge, billing context, credits, spend, requests, budget, dashboard and sign-out are visible. The synthetic email, free tier and personal billing actions are absent. | UI tree | `organization billing: show the organization and usage, then clear both on sign-out` |
| OB-5 | Signs out of the organization | One sign-out call. The usage, organization and dashboard clear, and the browser choice returns. | State | `organization billing: show the organization and usage, then clear both on sign-out` |
| OB-6 | Refreshes with absent, null, empty and blank names, then a named organization | An organization-like address stays personal. An explicit organization replaces even an ordinary address. | Rule and UI tree | `organization billing: only a nonempty name changes personal controls on refresh` |
| OB-7 | Refreshes organization usage through a gateway error and a personal reply | The page shows the reason, removes the stale organization and then restores personal controls. | Failure and state | `organization billing: only a nonempty name changes personal controls on refresh` |
| OB-8 | Clicks Organization dashboard three times. The browser refuses the second launch. | Each click requests `https://codegraff.com/dashboard/org` once. The failure shows a browser remedy and the successful retry clears it. | UI tree and failure | `organization billing: dashboard opens the organization URL and reports a browser failure` |
| OB-9 | Opens Accounts, refreshes after browser approval, then refreshes with an older personal reply | Windowed and fullscreen show the same sign-in choice and organization controls. Personal controls return on the final refresh. | Offscreen scene | `settings-organization-billing.json` |
| OB-10 | Parses an invisible name and a long Arabic name with a directional override | The invisible name counts as absent. The Arabic name keeps its letters, drops the override and ends in an ellipsis within the UTF-8 byte limit. | Rule | `organization billing: ignore invisible names and keep long right-to-left names legible` |

Run OB-1 at the repository root and the remaining cases from `apps/nano`.
For the dark appearance, set `dark` to `true` in a temporary copy of the scene.

```sh
scripts/heavy-build.sh cargo test --locked -p harness-engine --lib usage_round_trips_organization_billing
cd apps/nano
../../scripts/heavy-build.sh zig build test -Dtest-filter='organization billing'
../../scripts/heavy-build.sh zig build snap -- scenes/settings-organization-billing.json /tmp/organization-billing
```

## Mutation results

Five tried, five killed, zero surviving. OB-8 initially missed a stale
browser error because it stopped at the failed launch. The third click
made the test fail with the mutation and pass with the original code.

| Mutation | Test that failed |
|---|---|
| Drop the organization from the serialized usage reply | OB-1 |
| Show personal billing actions alongside the organization dashboard | OB-4 |
| Accept a blank organization name | OB-6 |
| Require an `org-` email prefix to show the dashboard after refresh | OB-6 |
| Leave the browser error on screen after a successful retry | OB-8 |

After restoring the implementation, all 57 Rust `codegraff_auth` tests
and all 25 tests in the filtered Nano binary passed. OB-1 and the Nano
binary each passed 20 consecutive runs, including the expanded OB-8 and
new OB-10 in Nano.

## Switching accounts in an existing chat

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| OB-11 | Fails to save a key, then signs in, signs out and signs back in with an organization under the same email | A failed save leaves the login generation unchanged. Each successful change advances it, so the new login differs from the original one. | Engine state | `organization_billing_tracks_saved_logins_and_sign_out` |
| OB-12 | Sends another prompt to a parked graff run after signing out or switching accounts | The next prompt replaces the stale runtime. Active steering, unchanged logins and other agents keep their runtime. | Routing rule | `organization_billing_replaces_only_parked_graff_after_a_login_change` |
| OB-13 | Views another computer's personal or organization usage | The account stays visible without a control to sign out this computer. OB-4 and OB-6 cover the local control. | UI tree | `organization billing: remote usage never offers local sign-out` |
| OB-14 | Signs out during a turn and sends a steer while busy, then another just after the turn ends | The active turn receives the first steer. The second returns `NotSteerable` for fresh dispatch and leaves the old mailbox empty. | Engine mailbox | `organization_billing_declines_a_late_steer_after_sign_out` |

```sh
scripts/heavy-build.sh cargo test --locked -p harness-engine --lib -- organization_billing codegraff_auth:: sessions::tests::live_routing
cd apps/nano
../../scripts/heavy-build.sh zig build test -Dtest-filter='organization billing'
```

### Account switch mutation results

Four tried, four killed, zero surviving. Each pair ran in one build, with
a distinct failed assertion for each change.

| Mutation | Failure |
|---|---|
| Skip the generation increment after saving the login | OB-11 saw generation 0 after a successful save. |
| Accept a later login generation as a match | OB-12 chose `Steer` when it expected `Replace`. |
| Offer local sign-out while viewing another computer | OB-13 found the sign-out text. |
| Restore the fixed 48-pixel meter label width | OB-4 could no longer find “Key budget”. |

After restoring the code, the focused Rust run passed all 59 tests and
Nano passed all 26 filtered tests plus 38 native math tests. The three
Rust organization billing tests and the filtered Nano binary each passed
20 consecutive runs.

A separate check found that a steer arriving after the turn ended could
still reach the old graff mailbox. OB-14 reproduces this with a synthetic
run. Both typed and queued steers can fall back to normal dispatch using
the original message ID when the mailbox returns `NotSteerable`.

OB-14 failed 20 times before the fix. After applying the same login
check to direct steering, all 60 focused engine tests passed. The four
organization billing tests passed 20 consecutive runs. This covers
desktop sign-in and sign-out events. It does not detect a credential
file changed by a separate terminal process.
