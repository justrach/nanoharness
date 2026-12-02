# Privacy

NanoHarness does not ship PostHog, Sentry, or any other analytics/crash SDK in the desktop, engine, or iOS apps. Product telemetry is opt-in on desktop and on-by-default on iOS (see [defaults awaiting a maintainer decision](#defaults-awaiting-a-maintainer-decision)). This file lists every outbound call the product can make.

Killswitches, honored everywhere below:

| Variable | Effect |
| --- | --- |
| `DO_NOT_TRACK=1` (`true` / `yes` also work) | No product telemetry, no crash uploads, no telemetry IDs, no background update/catalog/npm pings |
| `HARNESS_OFFLINE=1` | Same as `DO_NOT_TRACK`, a no-network killswitch for product-initiated background calls |

User-initiated agent turns, signed-in workspace sync, and GitHub review are **not** blocked by these variables. They are the product. Set them in the process environment (`~/.harness/env` on a managed install, or the shell that launches Harness). An iPhone app has no user-editable environment, so on iOS they apply only to builds launched with them (Xcode schemes, tests).

Update checks are blocked whether they are scheduled or started by hand. A check someone starts (Settings → Check for updates, the `CheckForUpdates` and `CheckHarnessUpdates` calls, `harness update`) fails with "Update checks are off because DO_NOT_TRACK is on." (or `HARNESS_OFFLINE`) instead of doing nothing.

Neither variable set, or set to anything other than `1` / `true` / `yes`, behaves exactly as before.

The shared rules live in [`protocol/privacy-killswitch.json`](protocol/privacy-killswitch.json). Rust, Zig, and Swift each run that file.

## Product telemetry

| Call | Where | Default | Data | Stopped by |
| --- | --- | --- | --- | --- |
| `POST https://otel.codegraff.com/v1/metrics` | Desktop (`apps/nano/src/perf_transport.zig`) | **Off** (Settings → Notifications → Privacy) | OTLP histograms: app version, OS type, CPU arch, renderer, pane-count band, frame timings. No account, path, prompt, hardware model, or install ID | Toggle off, `DO_NOT_TRACK`, `HARNESS_OFFLINE`, debug/hidden/test builds |
| `POST https://otel.codegraff.com/v1/metrics` | iOS (`PerfUpload.swift` / `PerfOTLP.swift`) | **On** (Settings → Diagnostics → Performance) | OTLP histograms: app/OS version, arch, refresh rate, timings/CPU/memory/disk. Per-launch `service.instance.id` only while sharing is allowed. No hardware model, account, prompt, or path | Toggle off, `DO_NOT_TRACK`, `HARNESS_OFFLINE`, DEBUG/simulator |
| `POST https://us.i.posthog.com/i/v0/e/?ip=0` | Marketing site only (`apps/landing/public/telemetry.js`) | On at `https://codegraff.com/` | Anonymous `$pageview` / `download_clicked`. `$geoip_disable: true`. No cookies or stored ID | Browser DNT / GPC |

There is **no** telemetry ID file. Desktop never writes one. iOS mints a random per-launch id in memory only while sharing is allowed; opt-out and `DO_NOT_TRACK` skip it.

`{data_dir}/device-id` is a **sync identity** (multi-device routing), not product telemetry. It is created for the local engine even when telemetry is off.

## Crash reporting

| Call | Where | Default | Data | Stopped by |
| --- | --- | --- | --- | --- |
| Local panic/stall logs in `~/.harness/logs` | Desktop (`crash_log.zig`) | On, **local only** | Stacks; no prompts or paths | Not uploaded |
| `POST /diagnostics/crash-reports` | iOS MetricKit → edge (`CrashReports.swift`) | **On** while signed in (Settings → Crash reports) | MetricKit JSON: code addresses, build, device type, OS version. Linked to the signed-in account | Toggle off, sign out, `DO_NOT_TRACK`, `HARNESS_OFFLINE` |

## Background update and catalog pings (not analytics)

These are version checks, not usage analytics. `DO_NOT_TRACK` and `HARNESS_OFFLINE` stop them. Existing env flags still apply:

| Call | Where | Default | Stopped by |
| --- | --- | --- | --- |
| GitHub `manifest.json` / latest release | Desktop app + `update-daemon` | On for eligible installs | `DO_NOT_TRACK`, `HARNESS_OFFLINE`; `HARNESS_AUTO_UPDATE=0` still disables auto-install |
| GitHub CodeGraff releases | Managed `graff` updater | Auto-install on | `DO_NOT_TRACK`, `HARNESS_OFFLINE`, `HARNESS_GRAFF_AUTO_UPDATE=0`, `GRAFF_EXECUTABLE` |
| GitHub codedb releases | Managed codedb | On | `DO_NOT_TRACK`, `HARNESS_OFFLINE`, `HARNESS_CODEDB_AUTO_INSTALL=0` |
| npm registry / GitHub for agent CLIs | `harness_updates` (`start`, and the recheck when a client opens the agent updates list) | On, every 6h | `DO_NOT_TRACK`, `HARNESS_OFFLINE` |
| npm adapter prewarm | `prewarm_managed_adapters` | On at engine start | `DO_NOT_TRACK`, `HARNESS_OFFLINE` |

## Decorative fetches

| Call | Where | Default | Stopped by |
| --- | --- | --- | --- |
| MCP server logos: the server's own origin, its registrable domain, then a third-party favicon service | Desktop Settings → MCP and the MCP app panel's header (`view_settings_mcp.zig` `logoNetwork`, `mcp_logos.zig`) | On while the list is shown | `DO_NOT_TRACK`, `HARNESS_OFFLINE` (a logo already cached on disk still shows; otherwise the monogram) |
| GitHub commit list for author avatars (names the repository; sends `GITHUB_TOKEN` / `GH_TOKEN` when set) | Engine `Repos::history_avatar_urls` | On while history is shown | `DO_NOT_TRACK`, `HARNESS_OFFLINE` (initials instead) |

A new HTTP or WebSocket client in `crates/engine`, `crates/harness` or `crates/sync` fails `privacy::tests::every_http_client_is_classified` until it is gated or listed as product network; the background entry points above are pinned by `privacy::tests::every_background_entry_point_consults_the_killswitch` (Rust) and `privacy killswitch: every background network entry point consults it` (Zig).

## Signed-in product network (not telemetry)

These run only after the user signs in or otherwise asks:

- CodeGraff OAuth and `edge.codegraff.com` sync (chats, devices, vault)
- iOS APNs token registration (push)
- Agent and model provider APIs the user configured, including automatic chat titles (they go to the title model chosen in Settings, after the first prompt of a turn the user sent) and model lists in the picker
- Agent account usage the accounts screen asks for
- GitHub API for the in-app review pane, and GitHub images in issues and pull requests it shows
- Flint weight downloads the user starts from Settings
- MCP servers the user configured, when they list an MCP server's apps, open an app, or an open app calls one of its server's tools (`crates/engine/src/mcp_apps.rs`)
- `edge/src/install.sh` and packaging scripts fetching GitHub release assets when the user (or a maintainer) installs or builds

Remote-control execution stays off by default and still requires local approval. This document does not change that.

## Computer use (macOS)

Computer use makes no network call of its own. `nanocua.app`, which Harness
ships and copies into `~/Applications`, reads and acts on this Mac through
macOS's Accessibility and Screen Recording, and talks only to the agents on
this Mac, over a socket in `~/Library/Application Support/nanocua` that only
your user can open. Harness carries each call from an agent to it
(`harness mcp computer`), after asking you in the chat.

What an agent can read, once you allow it in a chat: the names of the apps
that are open; an app's accessibility tree (its windows, buttons, fields, and
the text and values they show, which can include what you typed there); and a
picture of an app's window, or of the whole screen if you allow that too. What
it can do, each time you allow it (or for an app you allowed for the chat):
click, type, press keys, scroll, move the pointer, set a field's value, and
open an app.

None of that leaves the Mac through Harness. What the agent receives goes into
its conversation, and so to the model provider that agent uses, like anything
else the agent reads. What you allowed lives in memory and ends when Harness
restarts; Stop on the indication forgets it at once. Settings › MCP servers ›
Computer use turns it off: agents are then not offered it, and any call is
refused. macOS's own grants stay in System Settings › Privacy & Security.

## What we do not send

Product telemetry never includes prompts, replies, diffs, file paths, emails, MAC addresses, or hardware serials. iOS crash reports can include a device type string (needed to symbolicate); they are not sent when crash upload is off or a killswitch is set. PostHog on the marketing homepage disables GeoIP.

## Docs that were wrong

- `apps/ios/README.md` previously said performance sharing “starts off”. Release iOS builds default **on**; this file and the Settings copy match the code.
- `apps/parity/PERFORMANCE.md` previously said desktop kept a per-install `install_id` file. Desktop OTLP has **no** install ID.
- `docs/releases/v0.2.87.md` described desktop stats as opt-out. Release notes are left as published; current desktop stats are opt-in (`docs/desktop-responsiveness.md`).

## Defaults awaiting a maintainer decision

These would change what a new install does. They are **not** in this change:

1. iOS performance sharing: on-by-default → opt-in
2. iOS crash “Send to Harness”: on-by-default → opt-in
3. Marketing PostHog pageviews: on-by-default (DNT already honored) → require a cookie banner / fail-closed opt-in
4. Background update checks: on-by-default → opt-in (would also need a Settings toggle that stops the GitHub ping, not only auto-install)
5. Creating `{data_dir}/device-id` before the user enables sync
