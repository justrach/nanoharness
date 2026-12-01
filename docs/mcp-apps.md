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
  Configured MCP Server (~/.codegraff/mcp.json, or a project .mcp.json that doesn't shadow it)
```

## Server Configuration & Capabilities

NanoHarness resolves Streamable HTTP server entries by `serverName` from two files:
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

Not done here: per-tool user consent before an app calls a tool that isn't read-only, and caching the MCP session and `tools/list` per open app (each call still runs `initialize` and `tools/list`).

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
| `McpAppFetchResource` | `{ serverName, resourceUri, cwd?, chatId?, toolCallId? }` | `McpAppResource` (`html`, `mimeType`, `prefersBorder`, sanitized `csp`, `allowedAppTools`, `appSessionId`, `toolInput?`, `toolResult?`) |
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
| `mcp_app_invalid_request`, `mcp_app_not_configured`, `mcp_app_invalid_config`, `mcp_app_disabled`, `mcp_app_url_refused`, `mcp_app_resource_rejected`, `mcp_app_response_too_large`, `mcp_app_upstream_error` | As named | Show the sentence in the pane; `-32000` to the app |

## SEP-1865 (`2026-01-26`) Host Bridge Contract

### Supported JSON-RPC 2.0 Methods (App -> Host)
- `ui/initialize`: Returns `protocolVersion: "2026-01-26"`, `hostInfo`, `hostCapabilities`, and `hostContext` (`theme`, `displayMode`, `account` `{ codegraffEmail?, harnessEmail?, activeHarness?, activeModel? }`, `styles.variables` mapped from `theme.zig` tokens).
- `ui/notifications/initialized`: Triggers host delivery of `ui/notifications/tool-input` and `ui/notifications/tool-result` when present.
- `tools/call`: Verified against `allowedAppTools` (`_meta.ui.visibility` including `"app"` or default visible); disallowed tools fail with JSON-RPC `-32602`.
- `ui/update-model-context`: Stores the app's summary text on the app's tab session (`context_note`) only. It does **not** reach the model or the conversation; nothing reads it back into a prompt. (As of `a39f9951` the pane header still says "Context synced", which overstates this.) Wiring it to the model later needs attribution (which app said it) and the user's confirmation.
- `ui/open-link`: Opens only `https://` or loopback `http://127.0.0.1` / `http://localhost` links externally; rejects all other schemes with `-32602`.
- `ui/request-display-mode`: Switches between `"inline"` and `"fullscreen"` (`a.view.strip.expanded = .host`).
- `ui/notifications/size-changed`: Records preferred content height without scheduling per-frame relayout loops (ADR 0007).
- `ui/message`: Prefills the active chat composer with the handed-off prompt (restoring inline view if fullscreen so the user can review active account and submit) and acknowledges `{ "accepted": true }`.
- All other methods return JSON-RPC `-32601 Method not found`.

### Host -> App Notifications & Requests
- `ui/notifications/tool-input`
- `ui/notifications/tool-result`
- `ui/notifications/host-context-changed` (pushed live when NanoHarness switches light/dark appearance)
- `ui/resource-teardown` (dispatched on reload or close)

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
