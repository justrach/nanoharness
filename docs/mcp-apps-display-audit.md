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
| Findable later | The synced part keeps the app's identifiers, so "Open app" survives restarts and other devices (which open it without its payload and say so). App tabs are not restored after a restart; read-only run lines are in memory only | partial |
| Settings → MCP servers → Apps | Lists an HTTP server's apps with Open (`view_settings_mcp`) | done |

## Display modes and sizing

| Specification | CodeGraff | Status |
| --- | --- | --- |
| `availableDisplayModes` in `hostContext` | `["inline","fullscreen"]` (`mcp_app_host.writeHostContextFields`) | done |
| `ui/request-display-mode` returns the resulting mode; an unavailable mode returns the current one | `fullscreen` zooms the side panel, `inline` restores it, gated on screen + recent click (`Session.handleBridgeMessage`). `pip` was refused with `-32602`; it now gets `{mode: <current>}` | fixed here |
| Don't switch a View to a mode outside its `appCapabilities.availableDisplayModes` | The host never reads `appCapabilities`; zooming the panel tells every app `fullscreen` | missing |
| Picture-in-picture | Not offered | declined (not in `availableDisplayModes`) |
| `ui/notifications/size-changed`: the host resizes a flexible frame | Recorded in `preferred_height`, ignored for layout: the frame fills the side panel | declined (`mcp-apps.md`, ADR 0010 §5) |
| `containerDimensions` | Not sent, so an app can't tell that the host fixes its size | missing |
| Frame follows the window, split pane and fullscreen | The web view is re-framed to the panel body every frame (`McpAppNative.mount`) | done |
| Overlays | Any layered node (a tooltip, a menu) over the panel hides the whole web view (`app_browser.overlayCovers`); a header tooltip that reaches the body blanks the app while it shows | partial; needs a live check |
| `prefersBorder` | The engine reads it; the desktop ignores it (no border either way) | partial |

## Theming

| Specification | CodeGraff | Status |
| --- | --- | --- |
| `hostContext.theme` and `host-context-changed` on a switch | Sent at `ui/initialize`, pushed when the theme's fingerprint or the shared account changes (`Session.syncTheme`, called each frame the panel draws) | done |
| A theme that changes only a status, faint or caret colour reaches the app | The fingerprint covered 9 roles, not the ones sent for danger, warning, success, faint, border-strong; it now covers every role sent (`colorFingerprint`) | fixed here |
| `styles.variables`: the standardized names | Sent 13, five of them under names the specification doesn't have (`--color-danger`, `--color-accent-primary`, ...) and no text, border or ring status colours; now 32 standard colours plus fonts, weights, text sizes and line heights, radii and border width, keeping the five older names (`styleVariables`) | fixed here |
| Fonts (`--font-sans`, `--font-mono`, `styles.css.fonts`) | None were sent, so an app that sets `font-family: var(--font-sans)` fell back to the browser's serif. Now the system's sans and mono stacks. The bundled Nanosans can't reach the frame (`font-src data:` only) | partial (system faces; no `styles.css.fonts`) |
| `light-dark()` values | Plain hex for the current theme, pushed again on a switch | declined in effect (equivalent while pushes arrive) |
| `prefers-color-scheme` inside the app matches the host | The app's web view followed the system's appearance, so with macOS in Light and Codegraff Dark an app styled by `prefers-color-scheme` drew its light design (a white slab) and an app declaring `color-scheme: light dark` drew black text on the black panel. The web view now takes the host theme's appearance (`McpAppNative.setDark`) | fixed here |
| An app that styles nothing | Its text is black on Codegraff Dark's black panel: unreadable. The host can't fix that without editing the app's document | missing (proposal 3) |
| `locale`, `timeZone`, `deviceCapabilities`, `safeAreaInsets`, `toolInfo` | Not sent; `platform` (`desktop`) and `userAgent` are now sent | partial |

## Data, lifecycle and teardown

| Specification | CodeGraff | Status |
| --- | --- | --- |
| Prefetch the UI resource | Fetched only when the person opens the app | declined (MAY) |
| `ui/notifications/tool-input-partial` | Not sent: apps open only after the call ends | declined in effect |
| `tool-input` then `tool-result` after `initialized` | From the fetch reply (this device's journal), delivered on `ui/notifications/initialized` (`deliverInitialPayloads`); another device's open says the payload stayed behind | done |
| `tool-cancelled` | Never sent; a cancelled call carries no app, so no View is ever showing during it | done in effect |
| `ui/resource-teardown`, waiting for the reply | Sent on reload and close, but the web view is destroyed at once without waiting (`Session.destroy`) | partial |
| `notifications/message` (logging), `ping`, `resources/read`, other MCP methods from the View | Answered `-32601` by the shell | declined (`mcp-apps.md`) |

## What an app may do

These were checked, not changed: anything that changes what an app may do is out of this audit's scope.

| Specification | CodeGraff | Status |
| --- | --- | --- |
| `_meta.ui.csp`: `connectDomains`, `resourceDomains`, `frameDomains` | Sanitized; `resourceDomains` reach `img-src` and `font-src` only. The specification also maps them to `script-src`, `style-src` and `media-src`, so an app that loads a script or stylesheet from a declared CDN runs without it (often a blank page) | partial; report only |
| `baseUriDomains` | `base-uri 'none'` always | declined (stricter, allowed) |
| Warn when a UI needs an external domain | Nothing tells the person an app talks to other origins | missing; report only |
| `_meta.ui.permissions` (camera, microphone, geolocation, clipboard) | Not read; no `allow` on the frame, so every such request is denied silently | missing; report only |
| `ui/message` | A proposal the person inserts into the draft or dismisses | done |
| `ui/open-link` | Validated, on screen + recent click, confirmed with the full URL | done |
| `ui/update-model-context` | Answered `-32601`, kept on the session only | declined (ADR 0010) |
| App `tools/call` and consent | App-visible tools only; read-only tools run and leave a line; others ask (Allow once, Always, Deny). The prompt names the tool but not its arguments | done; arguments not shown (report only) |

## Platforms

| Specification | CodeGraff | Status |
| --- | --- | --- |
| A host renders Views | macOS only (`mcp_app_native.zig`). On Windows and Linux the panel said "Apps open on macOS." and nothing else; it now says apps open in CodeGraff on macOS and shows the tool's result (and "Show saved result" when the row has one) | fixed here (text and result); web view missing |

## Visible states checked against DESIGN.md "What every control and surface owes the user"

1. It works: "Open app" opens the panel on every platform; on Windows and Linux it now shows the result instead of a bare line.
2. It says what is true: the stdio error no longer says the server isn't set up; the row names the server and tool instead of the wire name.
3. One action, one control: one "Open app" per row; Reload and Zoom once in the panel header.
4. Errors help: each engine code has a headline and at most one remedy; the stdio case offers none because Settings can't fix it.
5. State stays put: an app's tab and grants are per session; tabs are not restored after a restart (proposal 6).
8. Status is honest: a read-only run says it ran, failed, or how many times.
9. Window and fullscreen: the same panel in both; scenes `mcp-apps-*` capture both.
10. Evidence is synthetic: every scene and test uses made-up servers and data.

## Proposals (not done here)

1. **The app inline in the transcript** (size: large). A card under the tool row that hosts the web view at the app's reported height (`size-changed`), with an "Open beside" action. Risks: native views over a scrolling Metal transcript (clipping, scroll sync, z-order with menus), many live web views at once, and the gesture and "on screen" rules, which assume one panel tab.
2. **`containerDimensions` and size** (small). Send `{width, height}` of the panel body in `hostContext` and push a change on resize (coalesced), so apps that size themselves know the host fixes their size.
3. **A fallback for apps that style nothing** (small to medium). Draw the panel body behind the web view in a neutral surface, or inject `color-scheme` for apps that declare none. Risk: overriding an app's own light-only choice.
4. **Overlays that don't blank the app** (medium). Snapshot the web view under a covering tooltip or menu instead of hiding it.
5. **Honour `appCapabilities.availableDisplayModes`** (small). Don't tell an app it is fullscreen when it didn't list that mode.
6. **Restore app tabs after a restart** (small to medium). Save the tab's server, resource and row, and fetch again on first show.
7. **A web view on Windows and Linux** (large). WebView2 and WebKitGTK hosts with the same shell, CSP and bridge; each needs its own isolation review.
