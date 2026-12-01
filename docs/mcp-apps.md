# MCP Apps Host Specification (SEP-1865 `2026-01-26`)

NanoHarness supports interactive MCP Apps (SEP-1865 / `io.modelcontextprotocol/ui`) alongside offline `~/.graff/mcp-apps/<32-hex>.html` snapshots. See [ADR 0010](adr/0010-mcp-apps-host.md) for isolation guarantees.

## Architecture Overview

```text
  MCP App iframe (opaque origin, sandbox="allow-scripts", srcdoc + <meta CSP>)
        │  postMessage (JSON-RPC 2.0 allowlist)
        ▼
  Outer shell (mcp-app://host/<session-id>, no cookies, no storage)
        │  WKScriptMessageHandler "mcpApp" (isMainFrame required)
        ▼
  Nano Zig Host (app_mcp_apps.zig + mcp_app_host.zig + mcp_app_native.zig)
        │  Local Engine WebSocket RPC (McpAppFetchResource / McpAppCallTool)
        ▼
  Rust Engine Relay (crates/engine/src/mcp_apps.rs)
        │  HTTPS / loopback HTTP Streamable HTTP MCP (secrets stay in engine)
        ▼
  Configured MCP Server (.mcp.json -> ~/.codegraff/mcp.json)
```

## Server Configuration & Capabilities

NanoHarness resolves Streamable HTTP server entries by `serverName` from:
1. `<project_cwd>/.mcp.json` (`mcpServers.<name>`)
2. `<graff_home>/.codegraff/mcp.json` (`mcpServers.<name>`)

Accepted fields on a server entry:
- `url`, `httpUrl`, or `serverUrl`: must use `https://`, or `http://` strictly on loopback (`127.0.0.1`, `localhost`, `[::1]`).
- `headers`: optional map of HTTP headers (held strictly in the engine, never serialized to chat documents or WebKit).
- `useCodegraffAuth` (or `auth: "codegraff"`): opt-in flag instructing the engine to attach `Authorization: Bearer <cg_sk_...>` from `~/.simple-harness-codegraff.json` (`Sign in with CodeGraff`) solely when calling that server — the key never crosses into docs or WebKit.

During Streamable HTTP `initialize`, the engine advertises:

```json
{
  "protocolVersion": "2025-03-26",
  "clientInfo": { "name": "NanoHarness", "version": "0.2.x" },
  "capabilities": {
    "extensions": {
      "io.modelcontextprotocol/ui": {
        "mimeTypes": ["text/html;profile=mcp-app"]
      }
    }
  }
}
```

## Transcript Part & ACP Normalization

On terminal tool updates (`completed` or `failed`), `crates/harness/src/acp/normalize.rs` extracts `AgentEvent::McpApp { id, app }` when any of the following metadata shapes are present:
- `_meta.ui.resourceUri` or `_meta["ui/resourceUri"]` (string starting with `ui://`)
- `_meta["graff/mcpApp"]` (`{ server, resourceUri, tool?, title? }`)

Server resolution order: `_meta["graff/mcpApp"].server` -> `_meta.mcp.server` -> `mcp__<server>__<tool>` tool-name prefix.

`harness-proto::McpAppRef` enforces:
- `serverName`: 1–128 chars in `[A-Za-z0-9._-]`
- `resourceUri`: starts with `ui://`, 6–512 printable ASCII chars, no whitespace, `..`, or `#`
- `toolName`: 1–128 chars in `[A-Za-z0-9._:-]`
- `toolInput` / `toolResult`: each capped to `256 KiB` serialized JSON when folded into docs (`MessagePart::Tool.mcp_app`).

## Engine RPC Surface (`harness-rpc`)

Added to `HeadlessRpc` / `EngineRpc` only (refused by `McpScopedRpc` and excluded from `RemoteRelayRpc` `forwardable`):

| Method | Request | Response |
| --- | --- | --- |
| `McpAppList` | `{ serverName, cwd? }` | `McpAppSummary[]` |
| `McpAppFetchResource` | `{ serverName, resourceUri, cwd? }` | `McpAppResource` (`html`, `mimeType`, `prefersBorder`, sanitized `csp`, `allowedAppTools`, `readOnlyAppTools`: the allowed tools whose annotations mark them read-only; without it every app call asks first) |
| `McpAppCallTool` | `{ serverName, toolName, arguments?, cwd? }` | MCP `tools/call` JSON result (`content`, `structuredContent`, `isError`) |

## SEP-1865 (`2026-01-26`) Host Bridge Contract

"On screen" below means: the app's tab is the active tab of the open side panel, in the chat the window shows, with Settings closed. "A recent click" means a press or key in the app's own web view within the last 5 seconds.

### Supported JSON-RPC 2.0 Methods (App -> Host)
- `ui/initialize`: Returns `protocolVersion: "2026-01-26"`, `hostInfo` (`NanoHarness` and Harness's own version), `hostCapabilities` (`openLinks`, `serverTools`, `message`), and `hostContext` (`theme`, `displayMode`, `styles.variables` mapped from `theme.zig` tokens). `account` (`{ codegraffEmail?, harnessEmail?, activeHarness?, activeModel? }`) is sent only to a server the person shared their account with in Settings → MCP servers (off by default); otherwise the field is absent.
- `ui/notifications/initialized`: Triggers host delivery of `ui/notifications/tool-input` and `ui/notifications/tool-result` when present.
- `tools/call`: Verified against `allowedAppTools` (`_meta.ui.visibility` including `"app"` or default visible); disallowed tools fail with `-32602`, and so do `arguments` nested deeper than 64 levels or holding more than 50,000 values. A tool the server lists in `readOnlyAppTools` runs at once; any other asks the person first, naming the server and the tool (Allow once, Always for this app, Deny → `-32001`). At most 4 calls run at a time and 20 start per 10 seconds (`-32002` past either). The panel shows the latest call: "Running `x`…", "`x` failed: …", or "Blocked: `x` …". The engine's error text stays in the panel; the app gets "The host couldn't complete the call."
- `ui/update-model-context`: Not supported. Nothing reaches the model: the host answers `-32601` saying so, keeps the text on the session only (cleared on reload), and shows nothing that suggests it was sent.
- `ui/open-link`: Validated first (only `https://` or loopback `http://127.0.0.1` / `http://localhost`, else `-32602`). Then only from an app on screen after a recent click (else `-32003`), one at a time and at most one per 2 seconds (`-32002`), and only after the person confirms in the panel, which shows the full URL and the server's name (Cancel → `-32001`).
- `ui/request-display-mode`: Only from an app on screen after a recent click (else `-32003`). `"fullscreen"` zooms the side panel through the tab strip's own zoom action (the header's Zoom panel button and ⇧⌘Enter do the same); `"inline"` restores the panes. The app's `displayMode` follows the strip's zoom, whoever changes it, and the app is told when it changes.
- `ui/notifications/size-changed`: Recorded and otherwise ignored: the side panel keeps its own height, and "inline" means the side panel, not a card in the transcript.
- `ui/message`: Only from an app on screen in the selected chat (else `-32003`), one at a time and at most one per 2 seconds (`-32002`). The panel shows it as a proposal naming the server ("Insert into draft" or "Dismiss" → `-32001`). Inserting appends to the draft after a blank line, never replacing what the person typed, and the composer notes "Inserted a message from `<server>`". Nothing is sent by itself.
- All other methods return JSON-RPC `-32601 Method not found`. The shell bridges only the methods above: anything else from the app frame never reaches the host.

### Host -> App Notifications & Requests
- `ui/notifications/tool-input`
- `ui/notifications/tool-result`
- `ui/notifications/host-context-changed` (pushed when the appearance, the display mode or a shared account changes)
- `ui/resource-teardown` (dispatched on reload or close)

### The app frame
- The app runs in one `srcdoc` frame. If that frame loads a second document (it navigates or reloads itself), the shell removes it, stops bridging in both directions, and the panel says "The app tried to load another page and was stopped." Reload starts it again.
- `frameDomains` origins can fill frames nested inside the app; the app's own frame never leaves its `srcdoc`.
- The frame's origin is opaque, which `postMessage` can't name as a target, so host messages are posted with `'*'` to the frame's current window; detaching on a second load keeps them from reaching any other document.

### The panel
- The web view is mounted only once the app's HTML is in it, and draws no background of its own, so no empty white view ever shows. While the app loads, the panel shows the tool's own result text.
- Errors say what happened and offer the one remedy that applies: Try again (timeouts, network, a navigated frame), Open MCP settings (a switched-off or unknown server), or Sign in to Codegraff. When the engine reconnects, the app loads again by itself. A tool row that also carries a saved snapshot offers "Show saved result".
- A chat that runs on another computer opens no app here: the panel's launcher says the app opens on the computer running that chat. The `McpApp*` calls are never forwarded.
- In the transcript, a tool row that carries an app keeps its result and expandable output, and opens the app from its own "Open app" control.
- In Settings → MCP servers, an HTTP server that is on and signed in offers "Apps": its drawer lists the server's apps (each with "Open") and the account-sharing switch. The list and every app opened from it read the server's config from the same folder. An engine that reports `hasApps` on a server row decides whether "Apps" shows.

## Content Security Policy & Limits

- **HTML payload cap:** 4 MiB (`4 * 1024 * 1024` bytes), MIME type must be `text/html;profile=mcp-app`.
- **Iframe CSP:**
  - `default-src 'none'`
  - `script-src 'unsafe-inline'`
  - `style-src 'unsafe-inline'`
  - `img-src data: blob: <sanitized resourceDomains>`
  - `media-src data: blob:`
  - `font-src data: <sanitized resourceDomains>`
  - `connect-src <sanitized connectDomains | 'none'>`
  - `frame-src <sanitized frameDomains | 'none'>`
  - `form-action 'none'; base-uri 'none'`
- The app's CSP `<meta>` is the first thing in its document (after any leading comments and doctype), so no script runs before it, whatever `<head>` text appears in comments or scripts. The shell's header CSP, which the `srcdoc` frame inherits, holds the same limits on its own: `frame-src` / `child-src` are `'self' about:` plus `frameDomains`, with no `data:` or `blob:`.
- `_meta.ui.csp` domains are accepted only when strictly formatted as `https://<host>[:port]` or loopback `http://127.0.0.1[:port]` / `http://localhost[:port]` (no wildcards, paths, queries, fragments, or userinfo).

## Verification Gates

```sh
rustfmt --edition 2024 --config skip_children=true --check \
  crates/proto/src/agent.rs crates/doc/src/parts.rs crates/doc/src/schema.rs \
  crates/harness/src/acp/normalize.rs crates/rpc/src/lib.rs \
  crates/engine/src/lib.rs crates/engine/src/mcp_apps.rs crates/engine/src/rpc.rs

bash scripts/heavy-build.sh cargo test --locked -p harness-proto -p harness-doc -p harness-adapters -p harness-rpc
bash scripts/heavy-build.sh cargo test --locked -p harness-engine --lib mcp
cd apps/nano && bash ../../scripts/heavy-build.sh zig build test
```
