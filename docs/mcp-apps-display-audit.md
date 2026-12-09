# How CodeGraff displays MCP Apps: audit against SEP-1865 (`2026-01-26`)

What the specification says a host does or may do, what the desktop client does today, and whether that is done, partial, declined on purpose, or missing. Code references are to `apps/nano/src` unless a path says otherwise. See [`mcp-apps.md`](mcp-apps.md) for the host contract and [ADR 0010](adr/0010-mcp-apps-host.md) for the isolation decisions.

Status: **done**, **partial**, **declined** (a decision in ADR 0010 or `mcp-apps.md`), **missing**.

## Where an app appears

| Specification | CodeGraff | Status |
| --- | --- | --- |
| A View renders inline in the conversation, next to its tool call | The tool row keeps its result and gets an "Open app" control (`view_tool_tree.openAppButton`); the app opens in a side-panel browser tab (`app_mcp_apps.open`, `app_browser.syncNative`) | declined: `mcp-apps.md` ("inline" means the side panel, not a card in the transcript) |
| Tool row while the tool runs | An ordinary running row with its timer. The app reference arrives only with the terminal update (`crates/harness/src/acp/normalize.rs` `tool_mcp_app`), so there is no "Open app" until the call finishes | done (by design) |
| Tool row after the turn | Its own row, outside the turn's group and compact mode's "Worked for" line, with "Open app" and quiet lines for read-only runs (`tools.holdsApp`, `compact.isView`, `view_tool_tree.readOnlyRuns`) | done |
| Tool row label for graff's `mcp__<server>__<tool>` calls | Read "Called mcp__seatmap__list_seats"; now "Called seatmap · list_seats", as a call that says it is MCP (`tools.chipContent`, `crates/proto/src/view.rs`, `protocol/desktop/rules.json`) | fixed here |
| Tool row on error | A failed call that carries an app keeps "Open app"; the panel shows the engine's headline, sentence and one remedy (`app_mcp_apps.headline`, `remedy`, `view_browser.mcpError`) | done |
| Server gone or not reachable | `mcp_app_not_configured`, `mcp_app_disabled`, `mcp_app_upstream_error`, engine down: headline, sentence, remedy, and the tool's result under it | done |
| Server that runs as a local command (stdio) | Was "This server isn't set up for this project" with "Open MCP settings", which is false and can't help; now `mcp_app_local_command`, said as such, no remedy, the tool's result under it | fixed here |
| Findable later | The synced part keeps the app's identifiers, so "Open app" survives restarts and other devices (which open it without its payload and say so). Open app tabs are saved as identifiers only and come back after a restart, fetching on first show (`app_mcp_apps.saveTabs`, `restoreTabs`); read-only run lines are in memory only | done (real apps) |
| Settings → MCP servers → Apps | Lists an HTTP server's apps with Open (`view_settings_mcp`) | done |

## Display modes and sizing

| Specification | CodeGraff | Status |
| --- | --- | --- |
| `availableDisplayModes` in `hostContext` | The modes both host and app list: `["inline"]` when the app lists only inline or nothing (Q3), `["inline","fullscreen"]` when it lists fullscreen (`mcp_app_policy.offeredModes`) | done (real apps) |
| `ui/request-display-mode` returns the resulting mode; an unavailable mode returns the current one | `fullscreen` zooms the side panel, `inline` restores it, gated on screen + recent click (`Session.handleBridgeMessage`). `pip` was refused with `-32602`; it now gets `{mode: <current>}` | fixed here |
| Don't switch a View to a mode outside its `appCapabilities.availableDisplayModes` | Read at `ui/initialize` (`mcp_app_policy.appModes`); an app that doesn't list fullscreen is answered `inline`, is never told `fullscreen` when the panel zooms, and the panel's Zoom is off with the reason in its tooltip | done (real apps) |
| Picture-in-picture | Not offered | declined (not in `availableDisplayModes`) |
| `ui/notifications/size-changed`: the host resizes a flexible frame | Recorded in `preferred_height`, ignored for layout: the frame fills the side panel | declined (`mcp-apps.md`, ADR 0010 §5) |
| `containerDimensions` | Fixed `{width, height}` of the panel body in CSS pixels at `ui/initialize`, and one `host-context-changed` 150 ms after a resize settles (`mcp_app_policy.ResizeDebounce`) | done (real apps) |
| Frame follows the window, split pane and fullscreen | The web view is re-framed to the panel body every frame (`McpAppNative.mount`) | done |
| Overlays | Any layered node over the panel hides the web view (no input reaches it) and shows a still image of it taken just before, or the panel's surface until the image arrives; uncovered, the same live document returns (`Session.setCovered`) | done (real apps) |
| `prefersBorder` | Tri-state on the wire; `true` draws a border and background, `false` and absent draw neither (Q7) | done (real apps) |

## Theming

| Specification | CodeGraff | Status |
| --- | --- | --- |
| `hostContext.theme` and `host-context-changed` on a switch | Sent at `ui/initialize`, pushed when the theme's fingerprint or the shared account changes (`Session.syncTheme`, called each frame the panel draws) | done |
| A theme that changes only a status, faint or caret colour reaches the app | The fingerprint covered 9 roles, not the ones sent for danger, warning, success, faint, border-strong; it now covers every role sent (`colorFingerprint`) | fixed here |
| `styles.variables`: the standardized names | Sent 13, five of them under names the specification doesn't have (`--color-danger`, `--color-accent-primary`, ...) and no text, border or ring status colours; now 32 standard colours plus fonts, weights, text sizes and line heights, radii and border width, keeping the five older names (`styleVariables`) | fixed here |
| Fonts (`--font-sans`, `--font-mono`, `styles.css.fonts`) | None were sent, so an app that sets `font-family: var(--font-sans)` fell back to the browser's serif. Now the system's sans and mono stacks. The bundled Nanosans can't reach the frame (`font-src data:` only) | partial (system faces; no `styles.css.fonts`) |
| `light-dark()` values | Plain hex for the current theme, pushed again on a switch | declined in effect (equivalent while pushes arrive) |
| `prefers-color-scheme` inside the app matches the host | The app's web view followed the system's appearance, so with macOS in Light and Codegraff Dark an app styled by `prefers-color-scheme` drew its light design (a white slab) and an app declaring `color-scheme: light dark` drew black text on the black panel. The web view now takes the host theme's appearance (`McpAppNative.setDark`) | fixed here |
| An app that styles nothing | The host samples a snapshot of the app's pixels and, when its text wouldn't read on the panel at 4.5:1, paints a surface behind the transparent web view that it reads on; an app with its own background is left alone. The app's document is never edited and no script runs in its frame | done (real apps) |
| `locale`, `timeZone`, `deviceCapabilities`, `safeAreaInsets`, `toolInfo` | Sent: the system's language (BCP 47) and time zone, `{touch:false, hover:true}`, zero insets, and the call's own `tools/list` entry (`toolInfo.tool`; no `id`, Q13) | done (real apps) |

## Data, lifecycle and teardown

| Specification | CodeGraff | Status |
| --- | --- | --- |
| Prefetch the UI resource | Fetched only when the person opens the app | declined (MAY) |
| `ui/notifications/tool-input-partial` | Not sent: apps open only after the call ends | declined in effect |
| `tool-input` then `tool-result` after `initialized` | From the fetch reply (this device's journal), delivered on `ui/notifications/initialized` (`deliverInitialPayloads`); another device's open says the payload stayed behind | done |
| `tool-cancelled` | Never sent; a cancelled call carries no app, so no View is ever showing during it | done in effect |
| `ui/resource-teardown`, waiting for the reply | Sent with a `reason` on reload and close. On close the tab goes at once and the web view waits for the reply, at most 1000 ms; an app that never initialized is sent nothing (Q5) | done (real apps) |
| `notifications/message` (logging), `ping`, `resources/read`, other MCP methods from the View | Answered `-32601` by the shell | declined (`mcp-apps.md`) |

## What an app may do

These were checked here and changed by the real-apps work (`docs/test-plans/mcp-apps-real-apps.md`).

| Specification | CodeGraff | Status |
| --- | --- | --- |
| `_meta.ui.csp`: `connectDomains`, `resourceDomains`, `frameDomains` | `https` origins on public names only (loopback and local names refused, Q1); `resourceDomains` reach `script-src`, `style-src`, `img-src`, `font-src` and `media-src` once the person allows them | done (real apps) |
| `baseUriDomains` | `base-uri 'none'` always | declined (stricter, allowed) |
| Warn when a UI needs an external domain | The app loads nothing until the person answers a question naming each origin and what it is for (Allow once, Always for this app, Deny) | done (real apps) |
| `_meta.ui.permissions` (camera, microphone, geolocation, clipboard) | Read; the frame's `allow` names a declared camera or microphone, and each capture asks the person on screen. Geolocation and clipboard writes are never granted (Q6); the camera stays refused until the bundle declares its usage | partial (camera, Q6) |
| `ui/message` | A proposal the person inserts into the draft or dismisses | done |
| `ui/open-link` | Validated, on screen + recent click, confirmed with the full URL | done |
| `ui/update-model-context` | Answered `-32601`, kept on the session only | declined (ADR 0010) |
| App `tools/call` and consent | App-visible tools only; read-only tools run and leave a line; others ask (Allow once, Always, Deny), showing the call's arguments as plain text | done |

## Platforms

| Specification | CodeGraff | Status |
| --- | --- | --- |
| A host renders Views | macOS only (`mcp_app_native.zig`). On Windows and Linux the panel said "Apps open on macOS." and nothing else; it now says apps open in CodeGraff on macOS and shows the tool's result (and "Show saved result" when the row has one) | fixed here (text and result); web view missing |

## Visible states checked against DESIGN.md "What every control and surface owes the user"

1. It works: "Open app" opens the panel on every platform; on Windows and Linux it now shows the result instead of a bare line.
2. It says what is true: the stdio error no longer says the server isn't set up; the row names the server and tool instead of the wire name.
3. One action, one control: one "Open app" per row; Reload and Zoom once in the panel header.
4. Errors help: each engine code has a headline and at most one remedy; the stdio case offers none because Settings can't fix it.
5. State stays put: an app's grants are per session; its tab comes back after a restart, and an "Always" for its origins with it.
8. Status is honest: a read-only run says it ran, failed, or how many times.
9. Window and fullscreen: the same panel in both; scenes `mcp-apps-*` capture both.
10. Evidence is synthetic: every scene and test uses made-up servers and data.

## Proposals (not done here)

1. **The app inline in the transcript** (size: large). A card under the tool row that hosts the web view at the app's reported height (`size-changed`), with an "Open beside" action. Risks: native views over a scrolling Metal transcript (clipping, scroll sync, z-order with menus), many live web views at once, and the gesture and "on screen" rules, which assume one panel tab.
2. ~~**`containerDimensions` and size**~~ (done). Send `{width, height}` of the panel body in `hostContext` and push a change on resize (coalesced), so apps that size themselves know the host fixes their size.
3. ~~**A fallback for apps that style nothing**~~ (done: a surface chosen by contrast). Draw the panel body behind the web view in a neutral surface, or inject `color-scheme` for apps that declare none. Risk: overriding an app's own light-only choice.
4. ~~**Overlays that don't blank the app**~~ (done). Snapshot the web view under a covering tooltip or menu instead of hiding it.
5. ~~**Honour `appCapabilities.availableDisplayModes`**~~ (done). Don't tell an app it is fullscreen when it didn't list that mode.
6. ~~**Restore app tabs after a restart**~~ (done). Save the tab's server, resource and row, and fetch again on first show.
7. **A web view on Windows and Linux** (large). WebView2 and WebKitGTK hosts with the same shell, CSP and bridge; each needs its own isolation review.
