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
| `McpAppFetchResource` | `{ serverName, resourceUri, cwd?, chatId?, toolCallId? }` | `McpAppResource` (`html`, `mimeType`, `prefersBorder` (`true`, `false`, or `null` when the resource said nothing or not a boolean), sanitized `csp` and `cspTooMany` (a list over 32 origins was dropped whole), `permissions` (the spec's names whose value is an object: `camera`, `microphone`, `geolocation`, `clipboardWrite`), `allowedAppTools`, `readOnlyAppTools` (the allowed tools the server marks read-only), `appSessionId`, `serverKey` (32 hex: a hash of the server's normalized URL, never the URL), `toolInfo?` (the call's own `tools/list` entry, trimmed to `name`, `title`, `description`, `inputSchema`, `outputSchema`, `annotations`; only for a fetch from a tool row), `toolInput?`, `toolResult?`; a reply without `readOnlyAppTools`, from an older engine, makes every app tool call ask first, and one without `serverKey` never remembers an "Always" for its origins) |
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
- `ui/initialize`: Returns `protocolVersion: "2026-01-26"`, `hostInfo` (`CodeGraff` and Harness's own version), `hostCapabilities` (`openLinks`, `serverTools`, `message`, and `sandbox`: `permissions`, what the app holds without a question (none at first; a camera or microphone the person allowed "Always for this app"), and `csp`, the origins the person allowed it to load, empty after Deny), and `hostContext` (`theme`, `displayMode`, `availableDisplayModes` (the modes both this host and the app's `appCapabilities.availableDisplayModes` list: `["inline"]` for an app that lists only inline or nothing, `["inline","fullscreen"]` for one that lists fullscreen; never `pip`), `containerDimensions` (`{width, height}`: the panel body in CSS pixels, points ÷ page zoom rounded down; fixed, never `maxWidth`/`maxHeight`), `locale` (BCP 47, the system's first preferred language), `timeZone` (IANA), `deviceCapabilities` (`{touch: false, hover: true}`), `safeAreaInsets` (all 0), `toolInfo` (`{tool}`: the call's own `tools/list` entry from the engine's `toolInfo`; absent from Settings; no `id`, which the desktop doesn't have), `platform: "desktop"`, `userAgent`, and `styles.variables`: the specification's standard names mapped from `theme.zig` roles, the system's sans and mono faces as `--font-sans` / `--font-mono`, the desktop's text sizes, weights and corner radii, plus this host's older `--color-accent-primary`, `--color-accent-text`, `--color-danger`, `--color-warning` and `--color-success`; `mcp_app_host.styleVariables`). The app's web view takes CodeGraff's appearance, not the system's, so `prefers-color-scheme` and `color-scheme: light dark` inside the app agree with `hostContext.theme`. `account` (`{ codegraffEmail?, harnessEmail?, activeHarness?, activeModel? }`) is sent only to a server the person shared their account with in Settings → MCP servers (off by default); otherwise the field is absent.
- `ui/notifications/initialized`: Triggers host delivery of `ui/notifications/tool-input` and `ui/notifications/tool-result` when present. Nothing goes to the app before it.
- `tools/call`: Verified against `allowedAppTools` (`_meta.ui.visibility` including `"app"` or default visible); disallowed tools fail with `-32602`, and so do `arguments` nested deeper than 64 levels or holding more than 50,000 values. A tool the engine lists in `readOnlyAppTools` runs at once, and says so: once it answers, the panel's line reads "`x` ran · read-only" and the app's tool row in the chat gets a quiet line, "`x` ran · read-only" ("ran 3 times", or "failed" when it failed), which stays after the app's tab closes (in memory, not across a restart). Any other tool asks the person first, naming the server and the tool (Allow once, Always for this app, Deny → `-32001`); nothing the page sends (its params, `annotations`, another method) changes which. The desktop keeps the engine's own limits, so the app hears them first: at most 4 calls at a time, and a bucket of 8 refilled at 2 a second (`-32002` past either). Each call presents the fetch's `appSessionId`. The panel shows the latest call: "Running `x`…", "`x` failed: <the engine's sentence>", or "Blocked: `x` …". The app gets only the engine's code (`-32602` for `mcp_app_arguments_rejected` and `mcp_app_tool_not_allowed`, else `-32000`, with the code as the message). `mcp_app_server_changed` also puts "Reopen app" in the panel; `mcp_app_unknown_session` fetches the app again by itself once, and a second one in a row is shown instead.
- `ui/update-model-context`: Not supported. Nothing reaches the model: the host answers `-32601` saying so, keeps the text on the session only (cleared on reload), and shows nothing that suggests it was sent.
- `ui/open-link`: Validated first (only `https://` or loopback `http://127.0.0.1` / `http://localhost`, else `-32602`). Then only from an app on screen after a recent click (else `-32003`), one at a time and at most one per 2 seconds (`-32002`), and only after the person confirms in the panel, which shows the full URL and the server's name (Cancel → `-32001`).
- `ui/request-display-mode`: A mode this host doesn't offer (`"pip"`), or `"fullscreen"` from an app that didn't list it, changes nothing and is answered with the current mode, as the specification asks; a request with no mode is `-32602`. Otherwise only from an app on screen after a recent click (else `-32003`). `"fullscreen"` zooms the side panel through the tab strip's own zoom action (the header's Zoom panel button and ⇧⌘Enter do the same); `"inline"` restores the panes. The app's `displayMode` follows the strip's zoom, whoever changes it, and the app is told when it changes, except that an app that doesn't list fullscreen is never told it is fullscreen. For such an app the panel's Zoom button is off, and its tooltip says "This app doesn't offer a fullscreen view."
- `ui/notifications/size-changed`: Recorded and otherwise ignored: the side panel keeps its own height, and "inline" means the side panel, not a card in the transcript. The app is told its fixed size instead (`containerDimensions`).
- `ui/message`: Only from an app on screen in the selected chat (else `-32003`), one at a time and at most one per 2 seconds (`-32002`). The panel shows it as a proposal naming the server ("Insert into draft" or "Dismiss" → `-32001`). Inserting appends to the draft after a blank line, never replacing what the person typed, and the composer notes "Inserted a message from `<server>`". Nothing is sent by itself.
- All other methods return JSON-RPC `-32601 Method not found`. The shell bridges only the methods above: anything else from the app frame never reaches the host.

### Host -> App Notifications & Requests
- `ui/notifications/tool-input`
- `ui/notifications/tool-result`
- `ui/notifications/host-context-changed` (pushed when the appearance, the display mode or a shared account changes, and when the panel's size settles: one notification 150 ms after the size stops changing, never the same size twice, never before `initialized`)
- `ui/resource-teardown` (with `params.reason`: `"closed"` or `"reload"`). On close, the tab leaves the strip at once; an app that sent `initialized` is sent the request and its web view waits for the reply (a result or an error with that id) for at most 1000 ms, then goes. An app that never sent `initialized` is sent nothing and goes at once. A reload sends it and reloads without waiting.

### The app frame
- The shell passes one kind of message from the app that has no `method`: a response to a request the host itself sent (today only `ui/resource-teardown`), each id once, rebuilt by the shell as `{jsonrpc, id, result: {}}` or `{jsonrpc, id, error}` so nothing the app wrote crosses. Any other response, a made-up id included, is dropped in the shell.
- The frame's `allow` attribute names only the `camera` and `microphone` the resource declared (`_meta.ui.permissions`); listing one grants nothing (below).
- The app runs in one `srcdoc` frame. If that frame loads a second document (it navigates or reloads itself), the shell removes it, stops bridging in both directions, and the panel says "The app tried to load another page and was stopped." Reload starts it again.
- `frameDomains` origins can fill frames nested inside the app; the app's own frame never leaves its `srcdoc`.
- The frame's origin is opaque, which `postMessage` can't name as a target, so host messages are posted with `'*'` to the frame's current window; detaching on a second load keeps them from reaching any other document.

### What an app may load and ask for
- **Other origins.** An app whose resource declares origins (`_meta.ui.csp`, canonical as below) loads nothing at all until the person answers the panel's question, which names the server, each origin in full (punycode as it is) under what it is for ("Scripts, styles, images, fonts and media", "Network requests", "Embedded pages"), and offers the tool prompt's three answers. **Allow once** loads exactly those origins for this load; the next fetch (a reload, reopening) asks again. **Always for this app** loads them and remembers the decision in settings (`mcpAppDomainConsent`, one SHA-256 key per line, at most 256) under the server's name, the engine's `serverKey`, the resource and the exact set of origins per list, so one more or one fewer origin, an origin moved to another list, another resource, a same-named server at another URL, or another server asks again. It survives a restart, which the prompt says ("after restarts too, until the list changes"); the tool prompt's "Always for this app" lasts the app session, which its prompt says too. Without a `serverKey` (an older engine) "Always" isn't offered. **Deny** loads the app with its inline content only and remembers nothing. Whatever is allowed, the frame stays `sandbox="allow-scripts"`.
- **Permissions.** `camera` and `microphone`, when the resource declares them, are asked for each time the app's frame wants them (`webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:`, macOS 12+), only while the app is on screen: "`server` wants to use your camera", with what it gives, and Allow once (this request), Always for this app (the rest of the app session; never another session or server), Deny. Anything undeclared, anything off screen, and anything while another question is up is refused without a question. `geolocation` and `clipboardWrite` are never granted: this web view has no per-request hook for them (Q6). The app's web view asks the host before any capture; macOS may ask too. A request from the shell's own frame is refused.
- **Tool arguments.** The tool prompt shows the call's arguments as compact JSON, as plain text in a monospaced face: markup stays literal, and C0, DEL, C1, bidi overrides and isolates, zero-width and BOM characters are written as `\u{XXXX}`. Over 600 bytes it is cut on a character boundary with "…"; with none it says "no arguments".
- **Everything else an app or its server wrote.** A suggested message, a link, a title (the tab, the header, the loading line) and a tool name in the activity line are shown the same way: control, bidi and zero-width characters written as `\u{XXXX}`, a byte that isn't UTF-8 as U+FFFD, cut on a character boundary with "…" (1,200 bytes; a title 200).
- **Answers wait a moment.** A prompt appears above the app and pushes it down, so a click or key meant for the app could land on it. Its answers that allow something (Allow once, Always for this app, Insert into draft, Open) stay off for 0.5 s after it first shows (`policy.prompt_arm_s`); Deny, Cancel and Dismiss work at once. Nothing is focused by default, and Esc doesn't answer: the question stays until it is answered or the app closes.

### The panel
- The web view is mounted only once the app's HTML is in it, and draws no background of its own, so no empty white view ever shows. While the app loads, the panel shows the tool row's own output.
- **Readability.** The host never edits an app's document for colour. It looks at the app's pixels instead: a small snapshot of the web view, sampled (no script runs in the app's frame). If the app paints its own background (90% or more of it is opaque), nothing is drawn behind it. Otherwise, if its most common opaque colour (its text) reads on the panel at 4.5:1 or better, nothing is drawn either; if not, the panel draws a surface behind the transparent frame that it reads on: the other Codegraff appearance's background, else white or black. Before the first look, an app counts as unstyled (black text). The host looks when the app first talks to it, 0.4 s and 1.5 s after it loads, and after a theme change, at most 12 times per load.
- **`prefersBorder`.** `true` draws a border and a background; `false`, and nothing said, draw neither (the host decides, Q7). The readability surface applies either way.
- **Overlays.** While a tooltip, menu or popover covers the app's body, the web view is hidden, so no input reaches the app, and a still image of it (taken just before) is drawn in its place; until the image arrives, the panel's own surface. Uncovered, the same live document comes back: not reloaded, still initialized.
- **One tab per call.** Two calls of one app in a chat open two tabs, each fetching with its own `toolCallId`; "Open app" on a row selects that row's tab. An app opened from Settings reuses the tab for its server and resource.
- **After a restart.** Open app tabs are saved (settings key `mcpAppTabs`, at most 16) as identifiers only: the chat, server, resource, tool and title, the row's chat and call ids, and the config folder. No payload, HTML, session or consent. They come back with the panel as it was left, and fetch their app the first time they show, from the row's call; the tool doesn't run again. An "Always" for its origins comes back; an "Allow once" and tool grants don't. A saved tab that `McpAppRef` would refuse, or has only one of the row's ids, is skipped. An app opened before the chat list arrives (before the last run's tabs are read) keeps them: they stay saved after it and are restored when the list comes. The tabs are written only when the set of open app tabs changes, not every frame.
- From a tool row the fetch sends `chatId` and `toolCallId`; the app's `tool-input` / `tool-result` come from the reply. When the reply has neither (the tool ran on another computer, or the payload was over its limit), the app gets no such notification and the panel says why.
- Errors show a short headline for the engine's code and the engine's sentence, and offer the one remedy that applies (none for `mcp_app_local_command`, which also keeps the tool's result on screen): Try again (`mcp_app_upstream_error`, an unknown session seen twice, a timeout, a navigated frame), Reopen app (`mcp_app_server_changed`), Open MCP settings (`mcp_app_disabled`, `mcp_app_not_configured`, `mcp_app_invalid_config`, `mcp_app_server_shadowed`, `mcp_app_auth_refused`, `mcp_app_url_refused`), Sign in to Codegraff (`mcp_app_signed_out`), or none where retrying can't help (`mcp_app_payload_mismatch`, `mcp_app_resource_rejected`, `mcp_app_response_too_large`). A shadowed server or a mismatched row loads nothing. When the engine reconnects, the app loads again by itself. A tool row that also carries a saved snapshot offers "Show saved result".
- The desktop trusts an app's server only from the tool call's own identity (`{kind: "mcp", server}` or `mcp__<server>__<tool>`): an `mcpApp` naming any other server, or on a call with no MCP identity, gets no "Open app".
- On Windows and Linux there is no app web view: the panel says that apps open in CodeGraff on macOS, and shows the tool's result (and "Show saved result" where the row has a snapshot) instead of an empty pane.
- A chat that runs on another computer opens no app here: the panel's launcher says the app opens on the computer running that chat. The `McpApp*` calls are never forwarded.
- In the transcript, a tool row that carries an app keeps its result and expandable output, and opens the app from its own "Open app" control (a 32 pt target). The row is never folded into its turn's group of calls, nor into compact mode's "Worked for …" line: it stays its own row directly below them, and the group's label counts only the calls it holds (`tools.holdsApp`, `compact.isView`).
- In Settings → MCP servers, an HTTP server that is on and signed in offers "Apps": its drawer lists the server's apps (each with "Open") and the account-sharing switch. The list and every app opened from it read the server's config from the same folder. An engine that reports `hasApps` on a server row decides whether "Apps" shows.

## Content Security Policy & Limits

- **HTML payload cap:** 4 MiB (`4 * 1024 * 1024` bytes), MIME type must be `text/html;profile=mcp-app`.
- **Iframe CSP** (the origins are the ones the person allowed; none before an answer or after Deny):
  - `default-src 'none'`
  - `script-src 'unsafe-inline' <resourceDomains>`
  - `style-src 'unsafe-inline' <resourceDomains>`
  - `img-src data: blob: <resourceDomains>`
  - `media-src data: blob: <resourceDomains>`
  - `font-src data: <resourceDomains>`
  - `connect-src <connectDomains | 'none'>`
  - `frame-src <frameDomains | 'none'>`
  - `object-src 'none'; form-action 'none'; base-uri 'none'`
  - Never `'self'` (the frame's origin is opaque; `'self'` would name the `mcp-app://` shell), `unsafe-eval`, `wasm-unsafe-eval` or a wildcard. `baseUriDomains` is not honoured (`base-uri 'none'` always).
- The app's CSP `<meta>` is the first thing in its document (after any leading comments and doctype), so no script runs before it, whatever `<head>` text appears in comments or scripts. The shell's header CSP, which the `srcdoc` frame inherits, holds the same limits on its own: `frame-src` / `child-src` are `'self' about:` plus `frameDomains`, with no `data:` or `blob:`.
- **Declared origins** (`_meta.ui.csp.{resourceDomains,connectDomains,frameDomains}`) are kept only as `https://<host>[:port]`: scheme and host lowercased, a bare trailing `/` and `:443` dropped. The host is two or more DNS labels of ASCII letters, digits and `-`, the last alphabetic or punycode (`xn--…`, kept and shown as it is). Refused: any other scheme (`http:` and `wss:` included), a wildcard, a path, query, fragment or userinfo, whitespace, non-ASCII (a Unicode look-alike is never converted), a trailing dot or empty label, a port of 0 or over 65535, an IP literal in any spelling (public, IPv6, hex, decimal, octal), and the loopback, private-network and local-only names `localhost`, `*.localhost`, `*.local`, `*.internal`, `*.localdomain`, `*.lan`, `*.home`, `*.corp`, `*.intranet`, `*.private`, `*.test`, `*.invalid`, `*.arpa` (so `*.home.arpa`). Duplicates drop out and order is kept; a list of more than 32 entries is dropped whole and the panel says so. The engine (`sanitize_csp_domain`, `declared_csp`) and the desktop (`mcp_app_policy.canonicalDeclaredOrigin`, `declaredFromReply`) apply the same rule, pinned by `cspDomains` and `domainLists` in `protocol/desktop/mcp-apps.json`; the desktop checks a reply's lists again whatever the engine sent.
- **Behaviour change (Q1 in `docs/test-plans/mcp-apps-real-apps.md`).** Before this, `http://127.0.0.1`, `http://localhost` and `http://[::1]` origins were accepted in all three lists. They are now refused outright, with no consent path: an app that loads scripts, styles or data from a local development server stops loading them. Whether to offer a separately worded consent for local addresses is the owner's decision.
- **Known limit: DNS.** The rule refuses what the text of an origin shows. A public name can still resolve to `127.0.0.1` or a private address (DNS rebinding), and `WKWebView` has no public hook that sees a subresource's resolved address, so this host can't promise that a declared public name never reaches the local network.
- **Known limit: camera.** `dist/macos/Info.plist` has no `NSCameraUsageDescription` and the entitlements no `com.apple.security.device.camera`, so the web view's camera requests are refused before any question (the native delegate checks the bundle's usage description; without it macOS would end the process that captures). The microphone has both. Adding the camera is the owner's decision.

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
