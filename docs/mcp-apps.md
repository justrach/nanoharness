# MCP Apps Host Specification (SEP-1865 `2026-01-26`)

CodeGraff supports interactive MCP Apps (SEP-1865 / `io.modelcontextprotocol/ui`) alongside offline `~/.graff/mcp-apps/<32-hex>.html` snapshots. See [ADR 0010](adr/0010-mcp-apps-host.md) for isolation guarantees.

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
  Configured MCP Server (~/.codegraff/mcp.json, or a project .mcp.json that doesn't shadow it)
```

## Server Configuration & Capabilities

CodeGraff resolves Streamable HTTP server entries by `serverName` from two files:
- the user's `<graff_home>/.codegraff/mcp.json` (`mcpServers.<name>`), and
- the project's `<project_cwd>/.mcp.json` (`mcpServers.<name>`), which arrives with a cloned repository or can be written by an agent, so it is trusted less.

Resolution (`crates/engine/src/mcp_apps.rs`, `resolve_server_config_with_key`):
- Only the user file defines the name: its entry is used.
- Only the project file defines the name: its entry is used, but it may not ask for CodeGraff auth.
- Both define the name: if their URLs are the same after normalization, the user's entry (headers, auth) is used. If they differ, or the project entry has no URL, the request fails closed with `mcp_app_server_shadowed`; the engine does not guess which one graff ran.

Accepted fields on a server entry:
- `url`, `httpUrl`, or `serverUrl`: must use `https://`, or `http://` strictly on loopback (`127.0.0.1`, `localhost`, `[::1]`).
- `headers`: optional map of HTTP headers (held strictly in the engine, never serialized to chat documents or WebKit).
- `useCodegraffAuth` (or `auth: "codegraff"`): asks the engine to attach `Authorization: Bearer <cg_sk_...>` from `~/.simple-harness-codegraff.json` (`Sign in with CodeGraff`). The key never crosses into docs or WebKit, and the engine attaches it only when all of these hold; otherwise the request fails before anything is sent:
  - the entry comes from the user's `~/.codegraff/mcp.json`, never a project `.mcp.json` (`mcp_app_auth_refused`);
  - the URL's origin is exactly one of `CODEGRAFF_AUTH_ORIGINS`: `https://gateway.codegraff.com` and `https://codegraff.com`, the two origins the engine already sends the key to (`codegraff_auth::GATEWAY` and `codegraff_auth::computer::CODEGRAFF_API_BASE`). Exact scheme, host and default port; no subdomains, other ports or the `HARNESS_CODEGRAFF_*` development overrides (`mcp_app_auth_refused`);
  - the user is signed in (`mcp_app_signed_out`).
  An entry that sets its own `Authorization` header keeps it and gets no key.

### App sessions and pinning

`McpAppFetchResource` opens an engine-side app session and returns its opaque id as `appSessionId`. The session pins the working directory, the server's resolved URL (normalized) and whether the CodeGraff key is attached. Every `McpAppCallTool` must present the id. The engine resolves the config again from the pinned working directory and refuses the call before sending anything if:
- the id is unknown, or belongs to another server name (`mcp_app_unknown_session`);
- the URL or the auth decision changed, for example someone edited `.mcp.json` after the app loaded (`mcp_app_server_changed`);
- a project config now shadows the server (`mcp_app_server_shadowed`), or the user signed out (`mcp_app_signed_out`).

The engine keeps at most 64 sessions and drops the least recently used. Sessions live in memory, so an engine restart ends them: reopen the app.

### Limits on app tool calls

Per app session, in the engine:
- at most 4 `McpAppCallTool` calls in flight; another is refused with `mcp_app_busy` without consuming rate budget;
- a token bucket of 8 calls that refills at 2 per second; past it, `mcp_app_rate_limited`;
- `arguments` nested at most 64 containers deep with at most 65,536 JSON values (`mcp_app_arguments_rejected`, nothing sent); a `tools/call` result past the same bounds is not passed on (`mcp_app_upstream_error`).

Every HTTP response body is read as a stream and abandoned at 8 MiB (`mcp_app_response_too_large`), with or without `Content-Length`. Redirects are never followed.

The desktop asks the person before an app's first call to a tool not marked read-only (see the bridge contract below). A tool is read-only only when the server's own `tools/list` entry says `annotations.readOnlyHint: true` (the JSON value `true`); a missing, `false` or non-boolean hint, or a hint anywhere else, is not (`tool_is_read_only`, `app_tool_lists`; pinned in `protocol/desktop/mcp-apps.json`). The server is believed about its own tools, as the MCP spec has it; the app's page never is. Not done here: caching the MCP session and `tools/list` per open app (each call still runs `initialize` and `tools/list`).

During Streamable HTTP `initialize`, the engine advertises:

```json
{
  "protocolVersion": "2025-03-26",
  "clientInfo": { "name": "NanoHarness", "title": "CodeGraff", "version": "0.2.x" },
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

The app's server is the tool call's own identity, `mcp__<server>__<tool>` (the ACP `title` or `toolName`; `ToolCall::Mcp { server }` for native drivers). `_meta["graff/mcpApp"].server` and `_meta.mcp.server` are only checked against it: one that names a different server drops the app, so one server's tool result can't be attached to another server's app. The check runs twice, in ACP normalization and again when the event folds onto its chip (where the chip's recorded tool name is authoritative); a chip whose tool has no `mcp__` identity gets no app.

`harness-proto::McpAppRef` enforces:
- `serverName`: 1–128 chars in `[A-Za-z0-9._-]`
- `resourceUri`: starts with `ui://`, 6–512 printable ASCII chars, no whitespace, `..`, or `#`
- `toolName`: 1–128 chars in `[A-Za-z0-9._:-]`
- `toolInput` / `toolResult`: each at most `256 KiB` serialized and nested at most 64 deep with at most 65,536 values, or dropped.

### What syncs and what stays local

Tool inputs and outputs follow the same policy as every other tool: full inputs stay in the local run journal, and outputs reach the doc only through the tool part's existing capped `output` / `output_ref`.
- `AgentEvent::McpApp` carries `toolInput` / `toolResult` (bounded as above). It goes to the local run journal (`{data_dir}/journals/<chat>.jsonl`) and the live event stream, like `AgentEvent::ToolCall`'s full input.
- `MessagePart::Tool.mcp_app`, which syncs, carries identifiers only: `serverName`, `resourceUri`, `toolName`, `title`. The payloads are stripped when the event folds onto the chip, when parts are rendered for the doc, when a part is written, and again when a doc from any device is read. The local reference is the chip itself: its chat id and tool part id, which key the journal entry. A part is a few hundred bytes, far under `MSG_INLINE_MAX` (256 KiB).
- A synced `mcpApp` nested deeper than 64 or with more than 65,536 values is dropped whole, before it is deserialized.

## Engine RPC Surface (`harness-rpc`)

Added to `HeadlessRpc` / `EngineRpc` only (refused by `McpScopedRpc` and excluded from `RemoteRelayRpc` `forwardable`). Because `McpAppFetchResource` now also reads the local journal, that exclusion covers the payload too.

| Method | Request | Response |
| --- | --- | --- |
| `McpAppList` | `{ serverName, cwd? }` | `McpAppSummary[]` |
| `McpAppFetchResource` | `{ serverName, resourceUri, cwd?, chatId?, toolCallId? }` | `McpAppResource` (`html`, `mimeType`, `prefersBorder`, sanitized `csp`, `allowedAppTools`, `readOnlyAppTools` (the allowed tools the server marks read-only), `appSessionId`, `toolInput?`, `toolResult?`; a reply without `readOnlyAppTools`, from an older engine, makes every app tool call ask first) |
| `McpAppCallTool` | `{ serverName, toolName, appSessionId, arguments?, cwd? }` | MCP `tools/call` JSON result (`content`, `structuredContent`, `isError`) |

`cwd` on `McpAppCallTool` is accepted and ignored: the session's pinned working directory is used.

### What the desktop must do

1. **Opening an app from a chip.** Send `McpAppFetchResource` with `serverName` and `resourceUri` from the chip's `mcpApp`, `cwd` as today, and `chatId` (the chip's chat) plus `toolCallId` (the tool part's `id`); send both or neither. Take the initial `ui/notifications/tool-input` from the reply's `toolInput` and `ui/notifications/tool-result` from its `toolResult`. Either may be absent: the tool ran on another device (the journal is per device), or the payload was over its bounds. Then send neither notification for it. The chip's `mcpApp.toolInput` / `toolResult` are no longer filled; don't read them.
2. **Opening from Settings ("Open App").** Omit `chatId` / `toolCallId`; the reply has no payload.
3. **Tool calls.** Keep the reply's `appSessionId` on the app's session and send it with every `McpAppCallTool`. A reload that fetches the resource again gets a new id; use the new one.
4. **Errors.** Every failure is `RpcError::Failed` with text `<code>: <sentence>`. The sentence names no URL, query string, header or path, so it can be shown in the native pane; give the app only the code (as the JSON-RPC `-32000` message, for example). Codes and what to do:

| Code | Meaning | Desktop action |
| --- | --- | --- |
| `mcp_app_busy` | 4 calls already in flight for this app session | Fail that `tools/call` (`-32000`); the app may retry later |
| `mcp_app_rate_limited` | Over 8 calls in a burst / 2 per second | Fail that `tools/call`; don't retry in a loop |
| `mcp_app_server_changed` | URL or auth decision changed since the fetch | Fail the call and show "the server's configuration changed; reopen the app" in the pane; a reload fetches and pins again |
| `mcp_app_server_shadowed` | The project's `.mcp.json` redefines a user server with another URL | Show the sentence in the pane, not the app; don't load the app |
| `mcp_app_auth_refused` | `useCodegraffAuth` from a project config or for a non-CodeGraff origin | Show the sentence in the pane |
| `mcp_app_signed_out` | Needs Sign in with CodeGraff | Offer Settings > Accounts |
| `mcp_app_unknown_session` | No such app session (engine restarted, evicted, or another server's id) | Reload the app (fetch again) |
| `mcp_app_arguments_rejected` | `arguments` past 64 deep / 65,536 values | Fail the call with `-32602` |
| `mcp_app_payload_mismatch` | `toolCallId`'s journal entry belongs to another server or resource | Show the sentence; don't load the app |
| `mcp_app_tool_not_allowed` | Undeclared or model-only tool | `-32602`, as before |
| `mcp_app_local_command` | The server runs as a local command (stdio) with no Streamable HTTP URL: it is set up, but the engine can't fetch its apps | Say so in the pane, with the tool's result under it; no remedy (Settings can't fix it) |
| `mcp_app_invalid_request`, `mcp_app_not_configured`, `mcp_app_invalid_config`, `mcp_app_disabled`, `mcp_app_url_refused`, `mcp_app_resource_rejected`, `mcp_app_response_too_large`, `mcp_app_upstream_error` | As named | Show the sentence in the pane; `-32000` to the app |

## SEP-1865 (`2026-01-26`) Host Bridge Contract

"On screen" below means: the app's tab is the active tab of the open side panel, in the chat the window shows, with Settings closed. "A recent click" means a press or key in the app's own web view within the last 5 seconds.

### Supported JSON-RPC 2.0 Methods (App -> Host)
- `ui/initialize`: Returns `protocolVersion: "2026-01-26"`, `hostInfo` (`CodeGraff` and Harness's own version), `hostCapabilities` (`openLinks`, `serverTools`, `message`), and `hostContext` (`theme`, `displayMode`, `availableDisplayModes`, `platform: "desktop"`, `userAgent`, and `styles.variables`: the specification's standard names mapped from `theme.zig` roles, the system's sans and mono faces as `--font-sans` / `--font-mono`, the desktop's text sizes, weights and corner radii, plus this host's older `--color-accent-primary`, `--color-accent-text`, `--color-danger`, `--color-warning` and `--color-success`; `mcp_app_host.styleVariables`). The app's web view takes CodeGraff's appearance, not the system's, so `prefers-color-scheme` and `color-scheme: light dark` inside the app agree with `hostContext.theme`. `account` (`{ codegraffEmail?, harnessEmail?, activeHarness?, activeModel? }`) is sent only to a server the person shared their account with in Settings → MCP servers (off by default); otherwise the field is absent.
- `ui/notifications/initialized`: Triggers host delivery of `ui/notifications/tool-input` and `ui/notifications/tool-result` when present.
- `tools/call`: Verified against `allowedAppTools` (`_meta.ui.visibility` including `"app"` or default visible); disallowed tools fail with `-32602`, and so do `arguments` nested deeper than 64 levels or holding more than 50,000 values. A tool the engine lists in `readOnlyAppTools` runs at once, and says so: once it answers, the panel's line reads "`x` ran · read-only" and the app's tool row in the chat gets a quiet line, "`x` ran · read-only" ("ran 3 times", or "failed" when it failed), which stays after the app's tab closes (in memory, not across a restart). Any other tool asks the person first, naming the server and the tool (Allow once, Always for this app, Deny → `-32001`); nothing the page sends (its params, `annotations`, another method) changes which. The desktop keeps the engine's own limits, so the app hears them first: at most 4 calls at a time, and a bucket of 8 refilled at 2 a second (`-32002` past either). Each call presents the fetch's `appSessionId`. The panel shows the latest call: "Running `x`…", "`x` failed: <the engine's sentence>", or "Blocked: `x` …". The app gets only the engine's code (`-32602` for `mcp_app_arguments_rejected` and `mcp_app_tool_not_allowed`, else `-32000`, with the code as the message). `mcp_app_server_changed` also puts "Reopen app" in the panel; `mcp_app_unknown_session` fetches the app again by itself once, and a second one in a row is shown instead.
- `ui/update-model-context`: Not supported. Nothing reaches the model: the host answers `-32601` saying so, keeps the text on the session only (cleared on reload), and shows nothing that suggests it was sent.
- `ui/open-link`: Validated first (only `https://` or loopback `http://127.0.0.1` / `http://localhost`, else `-32602`). Then only from an app on screen after a recent click (else `-32003`), one at a time and at most one per 2 seconds (`-32002`), and only after the person confirms in the panel, which shows the full URL and the server's name (Cancel → `-32001`).
- `ui/request-display-mode`: Only from an app on screen after a recent click (else `-32003`). `"fullscreen"` zooms the side panel through the tab strip's own zoom action (the header's Zoom panel button and ⇧⌘Enter do the same); `"inline"` restores the panes. A mode this host doesn't offer (`"pip"`) changes nothing and is answered with the current mode, as the specification asks; a request with no mode is `-32602`. The app's `displayMode` follows the strip's zoom, whoever changes it, and the app is told when it changes.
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
- The web view is mounted only once the app's HTML is in it, and draws no background of its own, so no empty white view ever shows. While the app loads, the panel shows the tool row's own output.
- From a tool row the fetch sends `chatId` and `toolCallId`; the app's `tool-input` / `tool-result` come from the reply. When the reply has neither (the tool ran on another computer, or the payload was over its limit), the app gets no such notification and the panel says why.
- Errors show a short headline for the engine's code and the engine's sentence, and offer the one remedy that applies (none for `mcp_app_local_command`, which also keeps the tool's result on screen): Try again (`mcp_app_upstream_error`, an unknown session seen twice, a timeout, a navigated frame), Reopen app (`mcp_app_server_changed`), Open MCP settings (`mcp_app_disabled`, `mcp_app_not_configured`, `mcp_app_invalid_config`, `mcp_app_server_shadowed`, `mcp_app_auth_refused`, `mcp_app_url_refused`), Sign in to Codegraff (`mcp_app_signed_out`), or none where retrying can't help (`mcp_app_payload_mismatch`, `mcp_app_resource_rejected`, `mcp_app_response_too_large`). A shadowed server or a mismatched row loads nothing. When the engine reconnects, the app loads again by itself. A tool row that also carries a saved snapshot offers "Show saved result".
- The desktop trusts an app's server only from the tool call's own identity (`{kind: "mcp", server}` or `mcp__<server>__<tool>`): an `mcpApp` naming any other server, or on a call with no MCP identity, gets no "Open app".
- On Windows and Linux there is no app web view: the panel says that apps open in CodeGraff on macOS, and shows the tool's result (and "Show saved result" where the row has a snapshot) instead of an empty pane.
- A chat that runs on another computer opens no app here: the panel's launcher says the app opens on the computer running that chat. The `McpApp*` calls are never forwarded.
- In the transcript, a tool row that carries an app keeps its result and expandable output, and opens the app from its own "Open app" control (a 32 pt target). The row is never folded into its turn's group of calls, nor into compact mode's "Worked for …" line: it stays its own row directly below them, and the group's label counts only the calls it holds (`tools.holdsApp`, `compact.isView`).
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

The security tests and their mutation pass are listed in [`docs/test-plans/mcp-apps-security.md`](test-plans/mcp-apps-security.md).
