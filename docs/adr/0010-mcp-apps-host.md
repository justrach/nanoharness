# ADR 0010: Isolated SEP-1865 MCP Apps Host and Engine Relay

- Status: Accepted
- Date: 2026-11-25

## Context

CodeGraff previously handled `_meta["graff/view"]` (`{ kind: "mcp_app", id }`) only as static offline HTML snapshots saved under `~/.graff/mcp-apps/<32-hex>.html` and loaded through `graff-view://mcp-app/<id>` in `apps/nano/src/browser_native.zig`. Those pages ran with `connect-src 'none'` and no host bridge (`tests_browser_native.zig` asserts zero `WKUserScript` injections and zero native IPC bridges on ordinary/generated browser panes).

Interactive MCP Apps implementing the SEP-1865 (`2026-01-26`) specification (such as the StandardHarness Review Studio) return dynamic `ui://...` HTML resources (`text/html;profile=mcp-app`) from remote or local Streamable HTTP MCP servers and rely on a structured JSON-RPC `postMessage` channel to receive host theme tokens and initial tool payloads, call allowlisted server tools (`tools/call`), offer context for the model (`ui/update-model-context`, which this host does not support: nothing reaches the model), open external links safely (`ui/open-link`), and toggle inline/fullscreen presentation (`ui/request-display-mode`).

Loading external or dynamic app HTML inside the same `WKWebView` context as `nanoui`, or granting arbitrary scripts direct access to Harness's WebSocket IPC (`HeadlessRpc`), would break CodeGraff's process and credential isolation boundaries.

## Decision

1. **Preserve strict isolation on `browser_native.zig`.** Ordinary web pages, `graff-view://` snapshots, and hosted `artifact.codegraff.com` panes keep using `HarnessNanoBrowserDelegate` with zero `WKScriptMessageHandler` and zero `WKUserScript` bridges.

2. **Double-sandbox macOS host (`mcp_app_native.zig` + `mcp_app_host.zig`).** Interactive MCP Apps mount in a separate `HarnessNanoMcpAppDelegate` `WKWebView` backed by `WKWebsiteDataStore.nonPersistentDataStore()`:
   - The outer shell loads on `mcp-app://host/<session-id>` via an in-memory `WKURLSchemeHandler` and injects no ambient cookies or storage.
   - Untrusted MCP App HTML is wrapped in an opaque-origin `<iframe id="mcp-app-frame" sandbox="allow-scripts" srcdoc="...">` with an injected `<meta http-equiv="Content-Security-Policy">` derived strictly from sanitized `_meta.ui.csp` origins (`https://<host>[:port]` on a public name only, since the amendment below; wildcards, `javascript:`, `file:`, and `data:` navigation rejected).
   - The CSP `<meta>` is the first thing in the app's document (after leading comments and a doctype), so no app script runs before it; the shell's header CSP, which the `srcdoc` frame inherits, holds the same limits on its own and allows frames only for `'self' about:` and the declared `frameDomains`.
   - Only the outer shell receives the narrow `window.webkit.messageHandlers.mcpApp` bridge, and `userContentController:didReceiveScriptMessage:` requires `message.frameInfo.isMainFrame == YES`, filtering inner iframe messages by `event.source === frame.contentWindow` and an explicit JSON-RPC method allowlist (`ui/initialize`, `ui/notifications/initialized`, `ui/notifications/size-changed`, `tools/call`, `ui/update-model-context`, `ui/open-link`, `ui/request-display-mode`, `ui/message`); no other method reaches Zig.
   - The bridge belongs to the app frame's first document. If the frame loads a second one (it navigates or reloads itself), the shell removes it and stops bridging both ways (`host/frame-navigated`). Host messages go to the frame with `'*'` because its origin is opaque and can't be named; detaching keeps them from reaching another document.
   - Host-to-app JSON-RPC frames cross from Zig into WebKit UTF-8 cleanly via base64 + `TextDecoder` into `window.__mcpHostDeliver(...)`.
   - The web view is a subclass that notes presses and keys in it; that is the user gesture `ui/open-link` and `ui/request-display-mode` need.

3. **What an app may do on its own (`app_mcp_apps.zig`).** An app is untrusted UI acting with the person's server credentials, so anything that reaches beyond its frame waits for the person or for their gesture:
   - `tools/call` runs at once only for tools the server marks read-only or that the person allowed for this app; any other asks first, naming the server and tool. Calls are capped at 4 in flight and 20 per 10 seconds, and arguments at 64 levels of nesting (`std.json.Stringify` panics past 256). The panel shows each call.
   - `ui/message` is a proposal the person inserts or dismisses, accepted only from the app on screen in the selected chat; it appends to the draft, never replacing it.
   - `ui/open-link` needs the app on screen, a recent press in it, and the person's confirmation of the full URL; `ui/request-display-mode` needs the first two and goes through the tab strip's own zoom.
   - The person's account (emails, agent, model) goes only to a server they shared it with in Settings → MCP servers.

4. **Engine-owned Streamable HTTP relay (`crates/engine/src/mcp_apps.rs`).** Server config secrets (`headers`, bearer tokens, query parameters in `.mcp.json` / `~/.codegraff/mcp.json`) stay in the engine and never enter chat docs, `MessagePart::Tool.mcp_app`, or WebKit state:
   - ACP normalization (`crates/harness/src/acp/normalize.rs`) emits `AgentEvent::McpApp` with bounded metadata (`McpAppRef`: `serverName`, `resourceUri`, `toolName`, optional `title`) plus the tool's `toolInput` / `toolResult`. The server is the tool call's own `mcp__<server>__<tool>` identity; `_meta` naming another server drops the app.
   - Tool inputs and outputs are not credentials, but they can hold secrets passed as arguments. The first version of this ADR said they never reach synced docs while `MessagePart::Tool.mcp_app` copied them there (up to 256 KiB each). Now they follow the existing tool policy: the payloads live in the local run journal only, the synced part carries identifiers only, and `McpAppFetchResource` reads the payload from the journal (by chat id and tool call id) when the app opens.
   - `McpAppList`, `McpAppFetchResource`, and `McpAppCallTool` are registered on `HeadlessRpc` / `EngineRpc` for local headed/UI use only — they are excluded from `McpScopedRpc` (so agents cannot invoke host MCP App relay endpoints) and excluded from `forwardable(...)`.
   - `McpAppFetchResource` validates `ui://` URIs, `text/html;profile=mcp-app` MIME type, and a 4 MiB HTML size limit, sanitizes CSP origins, and records `_meta.ui.visibility` allowlists (`allowedAppTools`). It opens an app session pinned to the server's resolved URL and CodeGraff-auth decision.
   - `McpAppCallTool` requires that session, refuses the call if the server now resolves differently, caps calls in flight (4) and rate (8 burst, 2 per second) per session, bounds argument nesting (64) and size (65,536 values), and verifies against the originating server's `tools/list` that the requested tool exists and includes `"app"` visibility (rejecting `"model"`-only or unknown tools). Per-tool consent is the desktop's (decision 3).
   - The user's CodeGraff key is attached only for an entry in the user's own `~/.codegraff/mcp.json` whose origin is exactly `https://gateway.codegraff.com` or `https://codegraff.com`. A project `.mcp.json` can't ask for it, and can't redefine a user-level server with a different URL.
   - The HTTP client disables HTTP redirects (`redirect::Policy::none()`), refuses non-loopback `http://` endpoints, and stops reading a response body at 8 MiB whether or not it declares a length. Errors returned to the desktop and app carry a code and a generic sentence, never a URL, query string or local path.

5. **Non-blocking frames (ADR 0007).** Opening an MCP App tab and invoking `tools/call` dispatch asynchronously over `RpcClient` (`app_mcp_apps.zig`). `ui/notifications/size-changed` is recorded and otherwise ignored: the side panel keeps its own height.

## Consequences

- People open interactive `ui://` apps from a tool row's "Open app" control or from Settings → MCP servers, beside the chat, while offline `~/.graff/mcp-apps/<32-hex>.html` snapshots continue working untouched.
- Server credentials in `.mcp.json` / `~/.codegraff/mcp.json` never reach WebKit or synced Loro chat documents, and an app's tool payloads stay on the device that ran the tool: opening the app on another device shows it without its initial tool input and result.
- Editing a server's config while its app is open makes the app's next tool call fail until the app is reopened.
- Non-macOS targets fail closed cleanly in the native pane without exposing external system-browser privileges to untrusted app HTML.

## Amendment (2026-12): real apps

What a real SEP-1865 app needs, and what it may load and ask for
([`docs/test-plans/mcp-apps-real-apps.md`](../test-plans/mcp-apps-real-apps.md)).
Every gate in decisions 1 to 5 still holds; these change or add to them.

1. **Declared origins wait for the person.** A resource's
   `resourceDomains` now reach `script-src`, `style-src`, `img-src`,
   `font-src` and `media-src` (as the specification maps them), and the
   frame's policy adds `object-src 'none'`. An app that declares any origin
   loads nothing until the person answers (Allow once, Always for this
   app, Deny); Deny loads it with inline content only. An "Always" is kept
   per server name, the engine's `serverKey` (a hash of the server's
   normalized URL), resource and exact origin set. The policy never holds
   `'self'`, eval or a wildcard, and `base-uri` stays `'none'`.
2. **Loopback and local names are refused outright (behaviour change).**
   Decision 2 allowed `http://127.0.0.1` / `localhost` origins. Declared
   origins are now `https` on public DNS names only: loopback, private,
   link-local and local-only names and every IP literal are refused, by
   the engine and again by the desktop, with no consent path. An app that
   loads assets from a local development server stops loading them. A
   public name can still resolve to a local address; the web view offers
   no hook on resolved addresses, so this is a known limit, not a promise.
3. **Permissions.** The frame's `allow` attribute names only a declared
   `camera` or `microphone`; listing grants nothing. The app's web view
   asks the host before each capture (the WKUIDelegate media-capture
   method), and the host asks the person, only while the app is on screen.
   Geolocation and clipboard writes are never granted. The camera stays
   refused until the app bundle declares a camera usage description and
   entitlement, which this change doesn't add.
4. **Three new isolation review points.**
   - *The shell bridges a response.* Only to an id the host itself sent
     (`ui/resource-teardown`), each once, rebuilt by the shell as a bare
     result or error: the app's own fields never cross, and a response to
     any other id is dropped in the shell. The host acts on it only while
     that teardown is pending.
   - *Reading an app's colours (A2).* The host runs no script in the app's
     frame. It samples a small snapshot of the web view (the same API the
     still image under overlays uses) and paints a surface behind the
     transparent web view when the app's text wouldn't read on the panel.
     Running script in an isolated content world was the alternative; a
     snapshot was chosen because it puts nothing in the app's frame or its
     process's JavaScript at all, so there is no world, handler or
     function an app could find, call or confuse, and no host capability
     to expose. Its cost: colours are inferred from pixels, not read.
   - *The frame may carry `allow="camera; microphone"`* (above).
5. **Teardown waits, boundedly.** Closing an initialized app's tab removes
   the tab at once and keeps its web view (hidden) until the app answers
   `ui/resource-teardown` or 1000 ms pass. Nothing is sent to an app that
   never sent `initialized`.
6. **The rest of the display.** `hostContext` adds `containerDimensions`
   (fixed: the side panel fills, so `size-changed` stays recorded and
   ignored), `locale`, `timeZone`, `deviceCapabilities`, `safeAreaInsets`
   and the call's `toolInfo`; `availableDisplayModes` is what both host and
   app list (none declared is inline only). While an overlay covers the
   panel, the web view is hidden (no input reaches it) and a still image
   shows. App tabs are saved as identifiers only and come back after a
   restart, fetching on first show. Each tool call opens its own tab.
