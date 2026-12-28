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
| OB-8 | Clicks Organization dashboard twice, with the second browser launch refused | Each click opens `https://codegraff.com/dashboard/org` once. Only the failure shows a browser remedy. | UI tree and failure | `organization billing: dashboard opens the organization URL and reports a browser failure` |
| OB-9 | Opens Accounts, refreshes after browser approval, then refreshes with an older personal reply | Windowed and fullscreen show the same sign-in choice and organization controls. Personal controls return on the final refresh. | Offscreen scene | `settings-organization-billing.json` |

Run OB-1 at the repository root and OB-2 through OB-9 from `apps/nano`.
For the dark appearance, set `dark` to `true` in a temporary copy of the scene.

```sh
scripts/heavy-build.sh cargo test --locked -p harness-engine --lib usage_round_trips_organization_billing
cd apps/nano
../../scripts/heavy-build.sh zig build test -Dtest-filter='organization billing'
../../scripts/heavy-build.sh zig build snap -- scenes/settings-organization-billing.json /tmp/organization-billing
```
