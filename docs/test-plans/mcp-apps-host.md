# Test plan: the MCP apps host (desktop)

What an MCP app (SEP-1865) may do in Harness's desktop client, and what
waits for the person. Rules and bridge in `apps/nano/src/app_mcp_apps.zig`,
protocol, CSP and shell in `apps/nano/src/mcp_app_host.zig`, the web view in
`apps/nano/src/mcp_app_native.zig`, the panel in `apps/nano/src/view_browser.zig`
(`drawMcpApp`), the launcher in `apps/nano/src/view_tool_tree.zig`
(`openAppButton`), Settings → MCP servers in
`apps/nano/src/view_settings_mcp.zig`. Real-WebKit tests in
`apps/nano/src/tests_mcp_app_host.zig`. The engine half (config resolution,
the Codegraff key, body caps, payload storage) is planned with the Rust
change. All data is synthetic: `example.com` addresses, made-up servers.

"On screen" means the app's tab is the active tab of the open side panel,
in the selected chat, with Settings closed. "A recent click" means a press or
key in the app's own web view within 5 s.

| Id | The app, the person or a peer | Then | Review item | Layer | Test |
|---|---|---|---|---|---|
| MA-1 | App calls `tools/call` with `arguments` nested 260 deep | `-32602`, no call, no panic | M1 | rule | `app tool calls are capped in flight and per window, and deep arguments are refused` |
| MA-2 | A peer syncs an `mcpApp` part whose `toolInput` nests 300 deep | Part parses; the app stays launchable; the payload is dropped | M1 | rule | `a synced mcpApp part nested 300 deep keeps its app and drops the payload` |
| MA-3 | `jsonBounded` at 64, 65 and 300 levels, and past the node cap | true, false, false, false | M1 | rule | `jsonBounded refuses values nested past the limit or holding too many nodes` |
| MA-4 | App off screen (panel closed) sends `ui/message`, `ui/open-link`, `ui/request-display-mode` | No proposal, draft untouched, no link, strip unchanged; `-32003` | M2, L2, L3, design 2–3 | rule | `an app off screen can't propose a message, open a link or change the display mode` |
| MA-5 | App on screen without a recent click asks to open a link or zoom | Refused | L2, L3 | rule | `an app on screen without a recent click can't open a link or zoom the panel` |
| MA-6 | App proposes a message while the person has a draft; the person inserts it | Draft kept, message appended after a blank line, composer notes "Inserted a message from studio"; a second message within 2 s gets `-32002` | M2, design 2 | rule | `an inserted app message joins the draft instead of replacing it, and is attributed` |
| MA-7 | App calls a read-only tool, then a non-read-only one; second call while the first question is open; Deny; then Always | Read-only runs; the other waits; second question `-32002`; Deny `-32001` and "Blocked" activity; Always runs it and stops asking | M3 | rule | `a tool not marked read-only waits for the person; Always stops asking; Deny refuses` |
| MA-8 | App exceeds 4 calls in flight, then the engine's bucket (8 at once, 2 a second) | `-32002` "Too many…" / "slow down", no extra calls; one more after half a second | M3 | rule | same as MA-1 |
| MA-9 | App initializes before and after the person shares their account with `studio` | No `account` field before; the email after; a server named `stud` stays unshared | M6 | rule | `an app sees the account only for a server it was shared with` |
| MA-10 | Host context and initialize carry no account by default, no `updateModelContext`, and Harness's real version | As stated | M6, design 1, low | rule | `host context carries no account unless one is shared, and Harness's real version` |
| MA-11 | App sends `ui/update-model-context` | Kept on the session only; the app is told nothing reached the model; no "synced" pill | design 1, L5 | rule | `Session bridge handles SEP-1865 allowlists, …` |
| MA-12 | Shell sends `host/frame-navigated` | Session stops bridging both ways, error kind `navigated`, not mounted | L4 | rule | `after the app frame navigates, nothing more is bridged and the panel says why` |
| MA-13 | The app frame reloads itself in real WebKit | First document's message arrives; the second document's never do; panel says so | L4 | WebKit | `an app frame that loads itself again loses the bridge, and the host says so` |
| MA-14 | The app frame posts straight to `messageHandlers` in real WebKit | Never observed by Zig (asserted on every bridged message, not the last) | test gap | WebKit | `isolated WKWebView enforces double sandbox and completes full SEP-1865 round-trip` |
| MA-15 | A script ahead of `<head>` fetches an undeclared origin, with the app's meta and with only the shell's header CSP | A CSP violation both times: the inherited header CSP holds on its own | test gap, CSP placement | WebKit | `a script ahead of <head> can't reach an undeclared origin, by the app's meta CSP or the shell's header alone` |
| MA-16 | CSP meta placement with `<head` in a comment, in a script, after a doctype | Meta before every script | CSP placement | rule | `the app CSP meta comes before any script, even after a <head> inside a comment or script` |
| MA-17 | The shell's JS and CSP | Explicit allowlist only (no `ui/` prefix escape), detaches on a second load, no `data:`/`blob:` frames | L5, L4 | rule | `the shell bridges only the listed methods and detaches when the app frame loads again` |
| MA-18 | Navigation policy for the main frame and subframes | Shell URL only; `about:srcdoc`/`about:blank`; declared `https` origins; nothing else | test gap | rule | `the app's web view loads only its shell, its own document and declared https frames` |
| MA-19 | Engine errors (disconnected, disabled, sign-in, not found, HTTP 500, timeout) | A kind, a headline and one remedy; detail cut at the first line or markup; the app gets "The host couldn't complete the call." | design 8, L1 | rule | `engine errors become a kind with a remedy, and the app gets none of the detail` |
| MA-20 | Settings lists a server's apps and opens one | The list, the fetch and the app's calls carry the same `cwd` | L6, design 6 | rule | `Settings' app list and the app it opens read the same folder's config` |
| MA-21 | Settings: which servers offer Apps | Enabled, signed-in HTTP only; tooltip; 32 pt target | design 14, 12 | UI tree | `settings audit MCP Apps shows only on enabled, signed-in HTTP servers, …` |
| MA-22 | Settings: listing fails, then Try again finds none | Error and Try again in the server's drawer; then "This server has no apps."; Settings stays open | design 6 | UI tree | `settings audit MCP a server's apps list in its drawer, …` |
| MA-23 | Settings: keyboard Apps, list arrives, keyboard Open | Settings stays open until Open; then the app opens beside the chat with the page's `cwd` | design 6 | UI keyboard | `settings audit MCP an app opens from its drawer row by keyboard; …` |
| MA-24 | Settings: account sharing switch | Off by default; on for that server only | M6 | UI pointer | `settings audit MCP account sharing with a server's apps is off until switched on` |
| MA-25 | A tool row with an app, finished or failed | Keeps its result trail and expandable output; "Open app" control names what it opens, opens by keyboard | design 7, 11, 12 | UI tree | `a tool row with an app keeps its output and opens the app from its own control` |
| MA-27 | Opens from a tool row, then from Settings | Row fetch sends `chatId` + `toolCallId` (+ its `cwd`); Settings' sends neither; a row reply without payload marks it missing | engine contract | rule | `a fetch from a tool row names the row; from Settings it doesn't; the payload is the reply's` |
| MA-28 | The fetch reply carries `toolInput` 300 deep, then a normal payload | Deep one dropped (marked missing); the normal one is what `tool-input` sends; the synced part's payload is never read | M4 | rule | `the app's tool input and result come from the fetch reply and are bounded`, `PartData.parse keeps a synced part's identifiers and never reads its payload` |
| MA-29 | A tool call fails `mcp_app_busy` | Call carries `appSessionId`, no `cwd`; app gets `-32000` `mcp_app_busy` only; the sentence is in the activity line; the app stays | engine contract, L1 | rule | `a tool call carries the fetch's appSessionId, and a failed one gives the app only the code` |
| MA-30 | `mcp_app_arguments_rejected`, then `mcp_app_server_changed` | `-32602`; then the panel asks to reopen | engine contract | rule | `rejected arguments fail the call -32602; a changed server asks for a reopen` |
| MA-31 | `mcp_app_unknown_session` twice | One automatic fetch (new `appSessionId` used), then shown, no second fetch | engine contract | rule | `an unknown app session fetches the app again by itself, once` |
| MA-32 | Fetch fails `mcp_app_server_shadowed`, then `mcp_app_payload_mismatch` | Nothing loaded; the sentence shown | engine contract | rule | `a fetch refused for a shadowed server or a mismatched row loads nothing and says why` |
| MA-33 | A part's `mcpApp` names a server its own call doesn't (or the call has no MCP identity) | No app on the part; no "Open app" | server identity | rule, UI tree | `an mcpApp part counts only for the server its own tool call names`, `a tool row whose mcp app names another server than its call offers no app` |
| MA-34 | The engine's code table | Each code's kind and remedy; code-only text for the app | engine contract | rule | `engine error codes become a kind with a remedy; …` |
| MA-26 | Renders the panel loading, loaded and failed; Settings with Apps; the row | Light and Dark, window and fullscreen | design 5 | scene | `scenes/mcp-apps-*.json` |

## Mutation pass

Filtered build `zig build test-build -Dtest-filter=mcp` (plus the row test's
own filter), one mutant at a time, reverted before the next. At most six.

| Mutant | Change | Result |
|---|---|---|
| M1 | `ui/message` no longer checks that the app is on screen | killed (MA-4) |
| M2 | `ui/open-link` no longer needs a recent click | killed (MA-5) |
| M3 | A tool not marked read-only runs without asking | killed (MA-7) |
| M4 | `tools/call` arguments' depth limit raised to 100,000 | killed (MA-1; through the real engine path this is the Stringify panic) |
| M5 | The account goes to every app, shared or not | killed (MA-9) |
| M6 | The shell never detaches when the app frame loads again | killed (MA-13, real WebKit) |

Six tried, six killed, none surviving. Not run, to keep within six builds:
the off-screen check on `ui/request-display-mode` (MA-4 asserts it), the
in-flight and per-window caps (MA-8), the explicit method allowlist in the
shell (MA-17 and the `ui/does-not-exist` check in MA-14), and the mount
gate in `syncNative` (offscreen tests have no web view; the scenes show it).

## Not covered here, and why

- The engine side: H1, M4, M5, the engine's caps and codes. They are in
  `docs/test-plans/mcp-apps-security.md`; this plan covers the desktop's half
  of that contract (MA-27 to MA-34). The engine's session/tool-list cache is
  a follow-up.
- `readOnlyAppTools` now comes from the engine (see
  [`mcp-apps-row-and-readonly.md`](mcp-apps-row-and-readonly.md)). `hasApps`
  still doesn't: every enabled, signed-in HTTP server offers Apps until its
  list comes back empty.
- Gestures come from the web view's own `mouseDown:`/`keyDown:`; the rule tests
  set the gesture time directly. No test drives a real click into WebKit.
- iOS shows an app's tool row as a plain row; there is no hint there yet.
