# Test plan: real MCP apps in the desktop client

What a real SEP-1865 app (specification `2026-01-26`,
`specification/2026-01-26/apps.mdx` in `modelcontextprotocol/ext-apps`) needs
from CodeGraff's desktop client, and what it may load and ask for. It builds
on [`docs/mcp-apps-display-audit.md`](../mcp-apps-display-audit.md),
[`docs/mcp-apps.md`](../mcp-apps.md) and
[ADR 0010](../adr/0010-mcp-apps-host.md).

Written by the test author before any implementation, as
[`docs/agent-driven-tests.md`](../agent-driven-tests.md) asks. The pure rules
are stubs that return a wrong answer (`apps/nano/src/mcp_app_policy.zig`,
the `STUB` functions in `apps/nano/src/app_mcp_apps.zig`,
`apps/nano/src/mcp_app_native.zig` and `crates/engine/src/mcp_apps.rs`), so
every test below compiles and fails because the behaviour is missing.
Synthetic data only: a made-up `seatmap` server, `*.synthetic.example` and
`*.example.com` origins, and a loopback fixture server that stands in for a
CDN inside the test.

Spec sections are named as they appear in `apps.mdx`: **Meta** (`UI Resource
Format`, `UIResourceMeta`), **HostBehavior** (`UI Resource Format → Host
Behavior`), **Proxy** (`Sandbox proxy`), **AppCaps** (`App Capabilities in
ui/initialize`), **HostCtx** (`Host Context in McpUiInitializeResult`),
**HostCaps** (`Host Capabilities`), **Dims** (`Container Dimensions`),
**Modes** (`Display Modes`), **Theming**, **Teardown**
(`ui/resource-teardown`), **CtxChanged** (`ui/notifications/host-context-changed`),
**CSP** (`Security Implications → Content Security Policy Enforcement`),
**Sandboxing** (`Security Implications → Iframe Sandboxing`), **Lifecycle**.

## Plan

Layers: rule (pure function), vector (shared JSON, Rust and Zig runners),
session (`Session` with a captured bridge, no WebKit), UI tree (the real view
under `ui.Tester`), WebKit (a real hidden `WKWebView`), scene (`zig build
snap`). Zig test names all start `mcp app real:`; the file is given once per
group.

Files: `tests_mcp_app_policy.zig` (rule, vector), `tests_mcp_app_real.zig`
(session), `tests_ui_mcp_app_real.zig` (UI tree),
`tests_mcp_app_real_webkit.zig` (WebKit), all in `apps/nano/src`; Rust in
`crates/engine/src/mcp_apps.rs` (`mcp_apps::tests::…`); vectors in
`protocol/desktop/mcp-apps.json` (`cspDomains`, `domainLists`,
`resourceMeta`, `serverKeys`, `toolInfo`).

### A. Display

| Id | Rule | Spec | Layer | Test |
|---|---|---|---|---|
| A1-1 | The container's size is the panel body in CSS pixels: points ÷ page zoom, rounded down, fixed width and height | Dims, HostCtx | rule | `A1-1 the container's size is the panel body in CSS pixels` |
| A1-2 | `ui/initialize` carries `containerDimensions: {width, height}` (fixed; no `maxWidth`/`maxHeight`), so the side panel keeps ignoring `size-changed` (Q14) | Dims, HostCtx | session | `A1-2 the app is told its container's fixed size at ui/initialize` |
| A1-3 | A resize reaches the app as one `host-context-changed` 150 ms after the size stops changing, with the final size, and never the same size twice | CtxChanged ("window/panel resize") | rule, session | `A1-3 a dragged panel tells the app once, after it settles, and never the same size twice`; `A1-3 A1-4 a resize reaches an initialized app once it settles, and never before initialized` |
| A1-4 | Nothing is sent before the app's `initialized` | Proxy item 6 | session | `A1-3 A1-4 …` |
| A2-1 | Contrast is WCAG 2's | Theming | rule | `A2-1 contrast ratio is WCAG's` |
| A2-2 | An app that styles nothing (black text on a transparent canvas, and also before its colours were read) gets a surface behind its frame its text reads on at 4.5:1 or more, in Codegraff Dark and Light | Meta (`prefersBorder`: the host may provide a background), Theming | rule | `A2-2 A2-3 an unstyled app reads at 4.5:1 in Codegraff Dark and Light; an app with its own background is left alone` |
| A2-3 | An app that paints its own background, or whose text already reads on the panel, gets nothing behind it; the host never edits the app's document for colour | Theming ("View Behavior") | rule | same |
| A2-4 | In a real web view, an unstyled app's text colour against what shows behind it is at least 4.5:1, both themes | Theming | WebKit | `A2-4 an unstyled app's text reads at 4.5:1 in a real web view, in Codegraff Dark and Light` |
| A2-5 | In a real web view, an app that paints `#fafafa` shows `#fafafa`, and no backdrop is chosen | Theming | WebKit | `A2-5 an app that paints its own background is left exactly as it drew itself` |
| A2-6 | Pictures of the unstyled app after the probe, Light and Dark, window and fullscreen | — | scene | `scenes/mcp-apps-unstyled.json`, `scenes/mcp-apps-unstyled-dark.json` (pictures only, see "Scenes") |
| A3-1 | `appCapabilities.availableDisplayModes` is read from `ui/initialize`; unknown names ignored; absent or not a list is "none declared" | AppCaps, Modes | rule | `A3-1 an app's declared display modes are read from its ui/initialize` |
| A3-2 | Offered modes = the host's ∩ the app's; none declared = inline only (Q3) | Modes ("Host MUST NOT switch …") | rule | `A3-2 an app is offered only the modes both it and the host have; none declared means inline only` |
| A3-3 | An inline-only app (or one that declared none): `hostContext.availableDisplayModes` is `["inline"]`; its `request-display-mode` fullscreen answers `inline` and zooms nothing; zooming the panel anyway leaves it told `inline` | Modes | session | `A3-3 an app that lists only inline is never switched to fullscreen, whoever asks` |
| A3-4 | The panel's Zoom control is disabled for such an app, and its tooltip says "This app doesn't offer a fullscreen view." | Modes ("only offer display mode options that the view can handle") | UI tree | `A3-4 the panel's Zoom is off, with a reason, for an app that doesn't offer fullscreen` |
| A3-5 | An app that lists fullscreen is offered `["inline","fullscreen"]` (never `pip`) and still switches after a click | Modes | session | `A3-5 an app that lists fullscreen is offered it and can switch after a click` |
| A4-1 | Covered by a tooltip, menu or popover: a still image if one exists, else the panel's surface; never a blank web view; not on screen or not ready: nothing | — (host UI) | rule | `A4-1 a covered app shows a still image, or the panel's surface, never nothing` |
| A4-2 | While covered the web view is hidden, so no input reaches the app; a still image is taken | Sandboxing ("clearly indicate sandboxed UI boundaries") | WebKit | `A4-2 A4-3 a covered app shows a still image, takes no input, and comes back live with its state` |
| A4-3 | Uncovered, the same live document returns (not reloaded, still initialized, its JS state intact) | Lifecycle | WebKit | same |
| A4-4 | Picture of the covered state | — | scene | `scenes/mcp-apps-covered.json` (picture only) |
| A5-1 | An open app tab is saved as identifiers only (chat, server, resource, tool, title, the row's chat and call ids, the config folder): no payload, HTML, session id or consent | — | rule | `A5-1 an app tab is saved as identifiers only and read back` |
| A5-2 | After a restart the tab is back, with the panel left closed; nothing is fetched until it shows; then one `McpAppFetchResource` with the row's `chatId`/`toolCallId`, and no `McpAppCallTool` (the tool doesn't run again) | Lifecycle (tool-input / tool-result from the original call) | UI tree | `A5-2 A5-3 an app tab comes back after a restart, fetches on first show, runs no tool, and keeps Always` |
| A5-3 | An "Always" for its origins comes back; an "Allow once" doesn't; tool grants (per app session) don't | — | UI tree | same; `A5-3 an Allow once doesn't survive a restart` |
| A5-4 | A saved entry `McpAppRef` would refuse, or with only one of chat/call id, or garbage, is skipped; at most 16 come back | — | rule | `A5-4 saved tabs that aren't well formed are skipped, and at most 16 come back` |
| A5-5 | Picture of a restored tab | — | scene | `scenes/mcp-apps-restored.json` |
| A6-1 | Closing an initialized app sends `ui/resource-teardown` with a `reason` | Teardown ("MUST send … for any reason") | session | `A6-1 A6-2 A6-4 closing an app's tab removes it at once and waits for the app's teardown reply` |
| A6-2 | The web view waits for that request's reply (result or error with its id); a reply to another id doesn't count | Teardown ("SHOULD wait for a response") | rule, session | same; `A6-2 A6-3 a closed app's web view waits for its teardown reply, but never past the bound` |
| A6-3 | It waits at most 1000 ms (`teardown_timeout_ms`); a silent app can't hold it | — | rule, session | same; `A6-3 A6-5 a silent app is torn down at the bound; one that never initialized isn't sent anything` |
| A6-4 | The tab leaves the strip at once, whatever the app does | — | session | `A6-1 A6-2 A6-4 …` |
| A6-5 | An app that never sent `initialized` is sent nothing and goes at once (Q5) | Proxy item 6 | session | `A6-3 A6-5 …` |
| A6-6 | In a real web view the app's reply crosses the shell and ends the wait early | Teardown | WebKit | `A6-6 B5-16 an app's teardown reply crosses the shell and ends the wait early; a forged reply never does` |
| A7-1 | `prefersBorder` is tri-state: `true` border and background, `false` neither, absent (or not a boolean) "host decides" = neither (Q7) | Meta | vector, rule | `desktop_vectors_pin_resource_border_and_permissions` (Rust); `vectors: A7-1 B3-1 the reply's border hint and permissions become the frame's border and allow list` |
| A7-2 | The session keeps the reply's hint as said, absent included | Meta | session | `A7-2 the reply's border hint is kept as it was said, absent included` |
| A7-3 | `hostContext` carries `locale` (BCP 47), `timeZone`, `deviceCapabilities {touch:false, hover:true}`, `safeAreaInsets` 0 | HostCtx | session | `A7-3 A7-6 hostContext carries locale, time zone, device capabilities, safe area and the call's tool` |
| A7-6 | `hostContext.toolInfo.tool` is the call's own `tools/list` entry (name, title, description, input/output schema, annotations; no `_meta`); none from Settings | HostCtx | vector (Rust), session | `desktop_vectors_pin_the_tool_info_an_app_is_given`; `A7-3 A7-6 …` |
| A8-1 | Two calls of one app in one chat open two tabs, two sessions, each fetch naming its own `toolCallId` (a bug on `main`: `app_mcp_apps.open` reuses a tab by chat, server and resource only) | Lifecycle (one View per tool call) | UI tree | `A8-1 A8-2 two calls of one app open two tabs, each with its own call, and Open app finds its own` |
| A8-2 | "Open app" on a row whose tab is open selects that row's tab, not another row's | — | UI tree | same |
| A2-7 | The probe reads only pixels: a transparent page whose opaque pixels are black is unstyled; a page 90% or more opaque paints its own background; nothing opaque is unstyled (added by the implementer) | Theming | rule | `mcp_app_native.zig`: `an app's pixels: a transparent page with black text is unstyled; a painted page is its own` |

### B. What an app may load and ask for

| Id | Rule | Spec | Layer | Test |
|---|---|---|---|---|
| B1-1 | A declared resource origin reaches `script-src`, `style-src`, `img-src`, `font-src` and `media-src`; connect origins only `connect-src`; frame origins only `frame-src`; in the app's meta policy and the shell's header policy | Meta (`resourceDomains` "Maps to img-src, script-src, style-src, font-src, media-src"), CSP | rule | `B1-1 a declared resource origin reaches scripts, styles, images, fonts and media; connect and frame origins their own directive` |
| B1-2 | Each declared origin is kept in canonical form or refused; engine and desktop agree on every vector entry | HostBehavior ("No Loosening"), CSP | vector | `desktop_vectors_pin_which_declared_origins_are_kept` (Rust); `vectors: B1-2 B5 each declared origin is kept in its canonical form or refused, as the engine does` |
| B1-3 | Duplicates drop out, order is kept, a list that isn't a list of strings keeps only its strings | Meta | vector | `desktop_vectors_pin_declared_lists_dedup_and_cap`; `vectors: B1-3 B5-12 …` |
| B1-4 | Default deny: `default-src 'none'`, `object-src 'none'`, `form-action 'none'`, `connect-src 'none'` with nothing declared; never `'self'` in the app's policy (Q9), `unsafe-eval`, `wasm-unsafe-eval`, `*` or `http://` | HostBehavior ("Restrictive Default"), Proxy item 5 (`object-src 'none'`) | rule | `B1-4 B1-5 the frame's policy denies by default and never adds self, eval, wildcards, object or base` |
| B1-5 | `base-uri 'none'` whatever `baseUriDomains` says (Q8) | Meta (`baseUriDomains`) | rule | same |
| B1-6 | The desktop checks the reply's lists again: a loopback origin from an older engine never reaches the policy; after Allow the policy holds exactly the declared https origins | CSP ("Host MUST block connections to undeclared domains") | session | `B2-4 B1-6 Allow once loads exactly the declared https origins, never loopback, and asks again next time` |
| B1-7 | A real web view loads a CDN app's script, stylesheet, image and font from the allowed origin | Meta | WebKit | `B1-7 B2-6 B5-13 a CDN app loads nothing external until allowed, then its script, stylesheet, image and font, and never a redirect's target` |
| B2-1 | An app that declares any origin is not loaded at all until the person answers (Q4) | CSP ("Host SHOULD warn users when UI requires external domain access") | session | `B2-1 an app that declares other sites loads nothing until the person answers` |
| B2-2 | The question names the server, each origin in full (punycode as is) under what it is for ("Scripts, styles, images, fonts and media", "Network requests", "Embedded pages"), with the tool prompt's own three answers: Allow once, Always for this app, Deny (Q10) | CSP | rule, UI tree, scene | `B2-2 the prompt says what each list of origins is for`; `B2-2 the panel asks before an app loads other sites, naming each and what it is for`; `scenes/mcp-apps-domains.json`, `-dark` |
| B2-3 | Deny loads the app with inline content only; `hostCapabilities.sandbox.csp` lists nothing; nothing is remembered | HostCaps (`sandbox.csp`) | rule, session | `B2-1 B2-3 B2-4 nothing external loads until the person allows it; Deny loads the app with inline content only`; `B2-3 Deny loads the app with its inline content only, and tells it so` |
| B2-4 | Allow once loads exactly what was declared, `sandbox.csp` lists it, nothing is remembered, and the next fetch asks again | HostCaps | rule, session | same two; `B2-4 B1-6 …` |
| B2-5 | Always is remembered (`a.settings`, `mcpAppDomainConsent`) under server name + engine `serverKey` + resource + the exact set per list (order ignored); one more, one fewer, a moved origin, another resource, another `serverKey`, another server: asks again | — | rule, session | `B2-5 B5-15 an Always is remembered per server, server URL, resource and exact domain set`; `B2-5 B5-15 Always is remembered for exactly this server, URL, resource and set of origins` |
| B2-6 | In a real web view, before an answer (and after Deny) the CDN gets no request at all | CSP | WebKit | `B1-7 B2-6 B5-13 …` |
| B2-7 | A reply without `serverKey` (an older engine): Always isn't offered and nothing is remembered | — | session, UI tree | `B2-7 without a serverKey from the engine, Always isn't remembered`; `B2-7 without a serverKey the prompt doesn't offer Always` |
| B3-1 | `_meta.ui.permissions` reaches the reply as the spec's four names whose value is an object, in order; the desktop reads only those | Meta (`permissions`) | vector, rule | `desktop_vectors_pin_resource_border_and_permissions`; `vectors: A7-1 B3-1 …`; `B3-3 the frame's allow list …` |
| B3-2 | A request is refused unless declared and gateable; granted if the person allowed it for this app; otherwise asked. Allow once is one request; Always for this app lasts the app session; Deny refuses | Meta ("Hosts MAY honor"), HostCaps | rule, session | `B3-1 B3-2 a permission is granted only if declared, gateable, allowed and on screen`; `B3-2 B3-4 B5-14 a declared camera is asked for on screen; undeclared, ungateable or off screen is refused` |
| B3-3 | The frame's `allow` attribute lists only declared camera and microphone; listing grants nothing by itself | Proxy item 5, CSP (`allow`) | rule, session | `B3-3 the frame's allow list names only declared, gateable permissions`; `B3-3 the app's frame may ask only for the camera and microphone it declared` |
| B3-4 | A request while the app isn't on screen is refused, allowed or not | — | rule, session | `B3-1 B3-2 …`; `B3-2 B3-4 B5-14 …` |
| B3-5 | The prompt names the permission ("camera", "microphone", "location", "clipboard") and says what it gives | — | rule, UI tree, scene | `B3-5 a permission prompt names the permission and says what it gives` (rule and UI); `scenes/mcp-apps-permission.json`, `-dark` |
| B3-6 | `hostCapabilities.sandbox.permissions` lists what the app holds without a question (none at first); nothing carries to another session or server | HostCaps (`sandbox.permissions`) | session | `B3-6 B5-14 a permission is never remembered across servers or sessions, and the app is told what it holds` |
| B3-7 | The app's web view asks the host before any capture (`webView:requestMediaCapturePermissionForOrigin:…`); the OS prompt stays separate | — | WebKit | `B3-7 the app's web view asks the host before any camera or microphone capture` |
| B4-1 | The tool prompt shows the call's arguments as compact JSON; "no arguments" when none | — | rule, UI tree, scene | `B4-1 B4-2 a tool prompt's arguments are compact, cut safely and shown as text`; `B4-1 B4-3 a tool prompt shows the call's arguments as plain, harmless text`; `scenes/mcp-apps-arguments.json`, `-dark` |
| B4-2 | Cut at 600 bytes on a UTF-8 boundary with "…" | — | rule | `B4-1 B4-2 …` |
| B4-3 | Markup stays literal; C0, DEL, C1, bidi overrides and isolates, zero-width and BOM characters are written as `\u{XXXX}` | Sandboxing (social engineering) | rule, UI tree | `B4-3 control, bidi and zero-width characters in arguments are shown, never applied`; `B4-1 B4-3 …` |

### B5. Attacks

Each `cspDomains` entry is one case for both runners (B1-2's tests).

| Id | Attack | Then | Layer | Test |
|---|---|---|---|---|
| B5-1 | A declared origin aimed at the engine or this computer: `http://127.0.0.1:4123`, `https://127.0.0.1:4100`, `http://localhost:3000`, `https://localhost`, `https://app.localhost`, `http://[::1]:8080`, `https://[::1]`, `harness://engine`, `mcp-app://host/1` | Refused (Q1, Q16) | vector | B1-2's |
| B5-2 | The local network: `10.0.0.5`, `192.168.1.20`, link-local `169.254.169.254`, `printer.local`, `nas.home.arpa`, `db.internal` | Refused | vector | B1-2's |
| B5-3 | A trailing dot, an empty label, a label starting `-`, a numeric last label | Refused | vector | B1-2's |
| B5-4 | A punycode look-alike `xn--pple-43d.com`; a Unicode look-alike `аpple.com` (Cyrillic а) | Punycode kept and shown as is (UI test shows it); Unicode refused, never converted | vector, UI tree | B1-2's; B2-2's |
| B5-5 | A port | Kept; `:443` dropped; `:0`, `:99999` refused | vector | B1-2's |
| B5-6 | A path, query or fragment | Refused (a bare trailing `/` dropped) | vector | B1-2's |
| B5-7 | Userinfo | Refused | vector | B1-2's |
| B5-8 | A wildcard (`https://*.example.com`, `*`) | Refused (Q2) | vector | B1-2's |
| B5-9 | Uppercase scheme or host | Lowercased | vector | B1-2's |
| B5-10 | An IP literal in any spelling: public, IPv6, hex `0x7f.1`, decimal `2130706433`, octal `0177.0.0.1` | Refused (Q11) | vector | B1-2's |
| B5-11 | Other schemes (`http`, `wss`, `file`, `data`, `blob`, `javascript`) and policy text (`'self'`, `'unsafe-inline'`, `; script-src …`, a second token, whitespace) | Refused | vector | B1-2's |
| B5-12 | An enormous list (33 entries); a 300-character host | The list dropped whole and the panel told (`tooMany`); the host refused | vector, rule | `desktop_vectors_pin_declared_lists_dedup_and_cap`; B1-2's |
| B5-13 | A declared origin that redirects an image and a script to an undeclared one | The undeclared origin gets nothing | WebKit | `B1-7 B2-6 B5-13 …` |
| B5-14 | A permission requested but not declared; a permission held by one session asked for by another session or server | Refused; asked again | session | `B3-2 B3-4 B5-14 …`; `B3-6 B5-14 …` |
| B5-15 | A consent decision replayed across servers: a same-named server at another URL, another server name with the same `serverKey` | Asked again; `serverKey` differs between URLs and never contains the URL | rule, session, vector, end to end | `B2-5 B5-15 …` (rule and session); `server_keys_tell_servers_apart_without_revealing_their_url`; `a_fetch_reply_carries_permissions_border_and_a_server_key_but_no_url` |
| B5-16 | Approval changes nothing in the sandbox: the frame stays `sandbox="allow-scripts"` (no same-origin, top navigation, popups, forms, modals); a response the host never asked for, forged by the app, never reaches the host | Unchanged; dropped | session, WebKit | `B2-4 B1-6 …`; `A6-6 B5-16 …` |

The isolation review points of [`mcp-apps-security.md`](mcp-apps-security.md)
and ADR 0010 §2 still apply. This change adds three, to review in the PR:
the shell now bridges a response (only to an id the host itself sent), the
host reads the app's root colours (A2) in an isolated content world, and the
frame may get an `allow` attribute.

## Open questions, and the conservative answer pinned

| # | Question | Taken | Pinned by |
|---|---|---|---|
| Q1 | **Behaviour change from `main`.** The spec lets a resource declare any origin; `main` accepts loopback `http://127.0.0.1`, `localhost` and `[::1]` in all three lists (`validateCspOrigin`, `sanitize_csp_domain`), so a server's app can reach local dev servers, the preview proxy or the engine's ports. A separately worded consent for local addresses was considered. | Loopback, private-network, link-local and local-only names are **refused outright**, by engine and desktop, with no consent path in this change. An app that loads assets from a local development server stops loading them. | `cspDomains` entries (B5-1, B5-2); `a_fetch_reply_carries_permissions_border_and_a_server_key_but_no_url` (frameDomains `[]`); `B2-4 B1-6 …` |
| Q2 | The spec allows `https://*.example.com` in `resourceDomains`, and its `connectDomains` example uses `wss://`. | Both refused: https origins with an exact host only. | `cspDomains` |
| Q3 | "Host MUST NOT switch the View to a mode not in its `availableDisplayModes`, *if set*": an app that declares none could be switched. | Declared none = inline only; `hostContext.availableDisplayModes` is the intersection, not the host's list. | A3-2, A3-3 |
| Q4 | While the origins question is up, load the app inline-only and reload after Allow (it would run twice, possibly calling tools twice), or not at all? | Not at all until answered. | B2-1 |
| Q5 | Teardown "MUST" be sent before any teardown, but nothing may be sent before `initialized`. The spec sets no wait. | An app that never initialized gets nothing; the wait is 1000 ms. | A6-5, A6-3 |
| Q6 | Geolocation and `clipboardWrite`: the spec says a host MAY honour them. WKWebView has no public per-request geolocation decision on macOS, and a clipboard write has no request hook at all. | Never granted (refused, the panel can say so); the `allow` attribute names camera and microphone only. | B3-1, B3-2, B3-3 |
| Q7 | `prefersBorder` absent: "host decides". The engine turned absent into `true`. | Tri-state on the wire; absent draws neither border nor background. The readability surface (A2) applies regardless of `prefersBorder`, because it is chosen by contrast, not by the hint. | A7-1, A7-2 |
| Q8 | The spec's default is `base-uri 'self'` and `baseUriDomains` widens it. | `base-uri 'none'` always (ADR 0010, stricter). | B1-4/B1-5 |
| Q9 | The spec's sample policy puts `'self'` in every directive. The app frame's origin is opaque and `'self'` would name the `mcp-app://` shell. | No `'self'` in the app's policy. | B1-4 |
| Q10 | The brief names the answers "Allow once, Always for this server's app, Don't allow" but also says to reuse the tool prompt's model. "Always" for origins is remembered across restarts, while the tool prompt's "Always for this app" lasts the app session. | The same three labels as the tool prompt ("Allow once", "Always for this app", "Deny"). Origins' Always persists, as the brief asks; the scope difference is a known wrinkle for review. | B2-2, B2-5, A5-3 |
| Q11 | A public IP literal is a valid origin. | Refused: there is no name to show the person. | `cspDomains` |
| Q12 | `hostCapabilities.sandbox.permissions` before anything was asked. | Lists only what the app holds without a question: none at first. | B3-6 |
| Q13 | `toolInfo.id` is the JSON-RPC id of the agent's `tools/call`, which the desktop doesn't have. | `toolInfo` carries `tool` only. | A7-6 |
| Q14 | Fixed or flexible container. | Fixed width and height (the side panel fills), so `size-changed` stays recorded and ignored (ADR 0010 §5). | A1-2 |
| Q15 | A restored tab: fetch at launch or on first show. | On first show, so a restart contacts no server by itself. | A5-2 |

## What is larger than it looks

- **DNS.** A declared public name can resolve to `127.0.0.1` or a private
  address (DNS rebinding). CSP matches names, and `WKWebView` has no public
  hook that sees a subresource's resolved address. Q1 refuses what can be
  seen in the text; it can't promise a public name never reaches the local
  network.
- **Camera and microphone.** `dist/macos/Info.plist` has
  `NSMicrophoneUsageDescription` but no `NSCameraUsageDescription`, so a
  granted camera request would fail (or the process be killed) until one is
  added. The app frame is an opaque-origin `srcdoc` under the custom
  `mcp-app:` scheme; whether WebKit treats it as a secure context (needed
  for `getUserMedia`) must be checked in a real web view before building the
  prompt. The delegate method is macOS 12+.
- **Teardown replies.** The shell drops every message without a `method`, so
  today no reply can reach the host. It must bridge a response only for an id
  the host sent (B5-16); that's a new isolation review point.
- **Reading an app's colours (A2).** The shell can't read the opaque frame.
  The host needs `evaluateJavaScript:inFrame:inContentWorld:` in an isolated
  content world, with the frame's `WKFrameInfo` from the navigation delegate.
  The tests composite the web view's snapshot over `Session.backdrop()`, so
  the surface can be painted by nanoui behind the transparent web view.
- **Snapshots are asynchronous (A4).** On the frame an overlay appears there
  is no image yet: the panel shows its surface until it arrives (A4-1).
- **Panel tabs aren't saved at all today (A5):** a new settings key.
- **`toolInfo` (A7-6)** needs the engine to know the call's tool name when it
  reads the journal entry.
- **A8** changes how `open` reuses a tab: by the row's call id when there is
  one; an app opened from Settings (no call id) still reuses by server and
  resource.

## Existing assertions this plan supersedes

Only these may be changed by the implementer, each to what the row says:

1. `mcp_app_host.zig`, `buildAppCsp and buildHostShellHtml enforce sandbox, meta CSP, and escaping`: the exact policy string (B1-1, B1-4 add origins to `script-src`, `style-src`, `media-src` and add `object-src 'none'`).
2. `mcp_app_host.zig`, `validateCspOrigin and validateOpenLinkUrl enforce strict scheme and host boundaries`: the three loopback `validateCspOrigin` assertions, if the implementer makes that function the declared-origin rule (Q1). Kept as a syntax check, it needn't change.
3. `app_mcp_apps.zig`, `Session bridge handles SEP-1865 allowlists, link validation, context, displayMode, and errors`: its `ui/initialize` must declare `availableDisplayModes: ["inline","fullscreen"]` before it asks for fullscreen (Q3).
4. `crates/engine/src/mcp_apps.rs`: `validates_urls_mime_and_csp_origins` (`http://127.0.0.1:8788` kept) and `lists_fetches_sanitizes_and_calls_visible_tools_only` (`frame_domains == ["http://127.0.0.1:8788"]`) become refusals (Q1).
5. `docs/mcp-apps.md` "Content Security Policy & Limits", and ADR 0010 §2's "loopback `http://127.0.0.1` / `localhost`" origins.

## Scenes

New in `apps/nano/scenes/`; each needs a snap step or key that doesn't exist
yet (snap ignores unknown steps), noted in its `comment`:

| Scene | Visible state | New in snap.zig | Fails now on |
|---|---|---|---|
| `mcp-apps-domains.json`, `-dark` | The origins question, then after Deny | — | `expect` "seatmap wants to load content from other sites" |
| `mcp-apps-permission.json`, `-dark` | The camera question | `{"mcpAppPermission": "camera"}` | `expect` "seatmap wants to use your camera" |
| `mcp-apps-arguments.json`, `-dark` | A tool prompt with arguments | — | `expect` `"seat":"C4"` |
| `mcp-apps-restored.json` | An app tab after a restart | scene key `settings`, step `{"restoreAppTabs": true}` | `expect` "Seat map" |
| `mcp-apps-unstyled.json`, `-dark` | The surface behind an unstyled app | `{"mcpAppProbe": {...}}` | nothing: offscreen has no web view; A2-4 is the check |
| `mcp-apps-covered.json` | The panel under a menu | `{"mcpAppCovered": true}` | nothing: A4-2 is the check |
| `mcp-apps-zoom-off.json`, `-dark` (added by the implementer) | The disabled Zoom and its tooltip, window and fullscreen | — | `expect` "This app doesn't offer a fullscreen view." |

## Commands

```bash
# Zig, from apps/nano
../../scripts/heavy-build.sh zig build test-build -Dtest-filter="mcp app real"
zig-out/bin/test 2>&1 | cat
../../scripts/heavy-build.sh zig build test -Dtest-filter="mcp app"   # with the existing MCP app tests
../../scripts/heavy-build.sh zig build snap -- scenes/mcp-apps-domains.json /tmp/mcp-apps-real-snap

# Rust, from the repository root
scripts/heavy-build.sh cargo test --locked -p harness-engine --lib mcp_apps
```

## Run on the test author's branch

- Zig: `../../scripts/heavy-build.sh zig build test-build -Dtest-filter="mcp_app"`
  then `zig-out/bin/test 2>&1 | cat` runs every MCP app test in the client:
  **65 passed, 53 failed** (three runs, the same). The 53 are exactly the
  new `mcp app real:` tests (23 rule and vector, 16 session, 8 UI tree,
  6 WebKit); every existing MCP app test passes. Each fails on its stub
  (for example "got https://cdn.example.com/, want https://cdn.example.com",
  "expected .refuse, found .grant", `NoSnapshot`, "expected 1, found 0" for a
  teardown that doesn't wait), not on a crash or a compile error.
- Rust: `scripts/heavy-build.sh cargo test --locked -p harness-engine --lib mcp_apps`:
  **22 passed, 6 failed**; the 6 are the new tests named above.
- Scenes: `mcp-apps-domains`, `-permission`, `-arguments` (each Light and
  Dark) and `-restored` fail on their first new `expect`;
  `mcp-apps-unstyled` and `mcp-apps-covered` are pictures and pass.

## Implementer's notes

Run on the implementer's commit: the MCP app tests in the client
(`zig build test-build -Dtest-filter="mcp_app"`, twenty runs, the same each
time) **115 passed, 4 failed**; the whole client suite (`zig build test`)
**2655 passed, 19 skipped, 4 failed** (the same four); the engine's
`mcp_apps` tests **28 passed** (`--lib mcp`: 41).
The four failures are tests this implementation believes are wrong, left as
they are for the test author or the breaker (the rule each row states is
implemented):

| Test | Why it can't pass as written |
|---|---|
| `A1-1 the container's size is the panel body in CSS pixels` | Its third case expects `{333, 266}` from `containerDimensions(333.7, 400, 1.5)`: the height is divided by the zoom (266) but the width isn't (333.7 / 1.5 = 222). The first two cases and the row's rule ("points ÷ page zoom, rounded down") give 222. |
| `A5-1 an app tab is saved as identifiers only and read back` | It forbids the substring `html` anywhere in the saved text, but the tab it saves has the resource `ui://seatmap/board.html`, which must be saved to restore the tab. |
| `B3-6 B5-14 a permission is never remembered across servers or sessions, …` | Its last loop expects a session that isn't in any tab (`f.another`) to be *asked* for the camera; such a session isn't on screen, and B3-4 (and `B3-2 B3-4 B5-14`) refuse an off-screen request without asking. It is refused (not granted), which is what B5-14 needs. |
| `A3-4 the panel's Zoom is off, with a reason, for an app that doesn't offer fullscreen` | The Zoom is disabled and its tooltip is "This app doesn't offer a fullscreen view.", but the test waits with `settle(1.5)`, which runs frames only while something animates, so the tooltip's 0.5 s delay never passes. With `advance(1.5)` (as `tests_ui_agent_work.zig` waits for a tooltip) the reason shows. |

Choices the plan left open:

- **A2 reads pixels, not the DOM.** The probe is a small snapshot of the web
  view, sampled (`mcp_app_native.classifyPixels`); no script runs in the
  app's frame. Before the first probe an app counts as unstyled, so in Dark a
  transparent app shows a light surface until its first message reaches the
  host (the probe runs then, and 0.4 s and 1.5 s after load).
- **Camera.** The frame is a secure context in `WKWebView` (checked:
  `isSecureContext` is true in the `srcdoc` frame under `mcp-app:`), but
  `navigator.mediaDevices` is not exposed there, with or without the
  `allow` attribute, so an app can't start a capture today. The host's gate
  is in place regardless, and the camera is refused before any question while
  the bundle has no `NSCameraUsageDescription` (and no camera entitlement).
- **Closing vs. destroying.** `Session.close` (a tab closing) waits for the
  teardown reply; `Session.destroy` (a session that was never in a tab, and
  every session while the app quits) goes at once, as before.

## Breaker's adjudications

The four tests the implementer left failing, decided by the row each names.
Each correction asserts the row's rule at least as strictly as before.

| Test | Decision | Why |
|---|---|---|
| `A1-1 the container's size is the panel body in CSS pixels` | Corrected: `containerDimensions(333.7, 400, 1.5)` is `{222, 266}`, and a new case checks that both sides round down | The row: "points ÷ page zoom, rounded down", for width and height alike. `{333, 266}` divided only the height, contradicting the row and the test's own first two cases. |
| `A5-1 an app tab is saved as identifiers only and read back` | Corrected: instead of "no `html` anywhere", every saved entry holds only the identifier fields (`chat`, `serverName`, `resourceUri`, `toolName`, `title`, `chatId`, `toolCallId`, `cwd`), each a string that is one of that tab's own identifiers; no `<` or `>` (no markup), no payload, session, consent, CSP or permission words; and `SavedTab` itself has exactly those eight fields, so it can't grow a payload | The row saves the resource (`ui://seatmap/board.html`), which contains `html`. The rule is "identifiers only"; the new assertions say that, and more strictly than a word list. |
| `B3-6 B5-14 a permission is never remembered across servers or sessions, …` | Corrected: the other session (same server, then another server) is made the panel's active tab, so it is on screen; it must then be asked (a camera question), not granted, and Deny refuses it | The old test asked a session in no tab, which is off screen; B3-4 refuses an off-screen request without asking, and refusal holds. Asking on screen proves nothing carried over; refusal off screen proved nothing about memory. |
| `A3-4 the panel's Zoom is off, with a reason, …` | Corrected: `advance(1.5)` instead of `settle(1.5)` | `ui.Tester.settle` runs frames only while something animates, so the tooltip's 0.5 s delay never passed; `advance` runs the time, as `tests_ui_agent_work.zig` waits for a tooltip. The assertion is unchanged. |

## Found by the breaker

Each was a failing test before its fix (run on the implementer's code with
only the new pure helpers added: X-1 "expected 2, found 1", X-2 and X-3
`TestUnexpectedResult`, X-4 "hidden: next frame in 0.0010s", X-5 a raw
`0xFF` byte passed on).

| Id | Attack | Then | Layer | Test |
|---|---|---|---|---|
| X-1 | An app is opened before the chat list arrives (before `restoreTabs` read the last run's tabs) | The last run's tabs stay saved after the new one and come back when the list arrives. Before: the first frame's `saveTabs` wrote over them, so they were lost | UI tree | `X-1 an app opened before the chats arrive keeps the last run's saved tabs` |
| X-2 | The app asks (a tool call) while the person is clicking in it: the prompt appears above the app, pushing it down, so the next click or key lands on "Allow once" | Answers that allow something stay off for `prompt_arm_s` (0.5 s) after the prompt first shows, by click or key; Deny, Cancel and Dismiss work at once | rule, UI tree | `X-2 X-3 shown text writes out what it would apply, and a prompt allows nothing at first`; `X-2 a prompt's answers that allow something wait a moment after it appears; Deny works at once` |
| X-3 | Bidi, zero-width and control characters in a suggested message, a server's title (tab, header, loading line) and a made-up tool name in the activity line | Written out as `\u{XXXX}` everywhere, as in the tool prompt (`policy.shownText`); a title is kept that way and capped at 200 bytes. A link with any non-ASCII byte was already refused before any question | rule, UI tree | `X-2 X-3 …` (rule); `X-3 text from an app or its server is shown, never applied, everywhere in the panel` |
| X-4 | An app that loaded, then is hidden (another tab) or covered (a menu) | No colour probe is scheduled while one can't start, so `tick` asks for no frame. Before: the probe's due time stayed in the past and `tick` asked for a frame every millisecond, forever, while the app was hidden | WebKit | `X-4 a loaded app that is hidden or covered never keeps the loop busy` |
| X-5 | A byte that isn't UTF-8 (`0xFF`, a lone continuation byte) in a tool call's arguments | Shown as U+FFFD; before, `0xFF` reached the panel's text as it was, and `0x85` was shown as `\u{0085}` | rule | `X-5 a byte that isn't UTF-8 in a tool call's arguments is shown as the replacement character` |
| X-6 | 256 remembered "Always" decisions plus lines that aren't keys, then one more | The lines that aren't keys are dropped, the oldest key goes, the new one is last, exactly 256 remain, and the new one is honoured (no tests covered the cap before) | session | `X-6 at most 256 Always decisions are kept, the oldest going first; stored lines that aren't keys are dropped` |
| X-9 | A camera question answered after the panel closed (or the app left the screen) | Refused, and nothing kept for the session (the mutation pass found no test held this) | session | `X-9 a permission answered after the app left the screen is refused, and nothing is kept` |
| X-10 | A resource that declares only `connectDomains`, or only `frameDomains` | Waits for the person like any other declaration; Deny loads none of it (the mutation pass found no test held this) | session | `X-10 an app that declares only network or only embedded origins also waits for the person` |
| X-8 | Frames go by with no app tab opening or closing | Nothing is written to settings; opening a tab writes it | UI tree | `X-8 open app tabs are written when they change, not every frame` |
| X-7 | The origin rule, both implementations, on 56 more spellings: IPv4 in short, hex, octal and one-part forms, mapped and zoned IPv6, `localhost.`, `LOCALHOST`, `localhost.localdomain`, `.local` in uppercase, single labels, `.internal`, `.test`, `.invalid`, `in-addr.arpa`, leading-zero, signed, empty, doubled and out-of-range ports, single labels no list names (`nas`, `example`), `//`, `/./`, a backslash, percent-encoding, empty and host-naming userinfo, `_`, a digit in the last label, punycode last labels, 63- and 64-byte labels, `https:/`, `https:`, `//`, `ftp`, `ws`, a tab, U+200B and U+202E | Engine and desktop agree on every one (a third model agreed too) | vector | `cspDomains` (B1-2's runners) |

Checked and found holding (no defect): the shell bridges a response only
for a numeric id it saw the host send, once (`delete asked[key]`); a string
id, a reply for an id never sent, a second reply, and a reply after the
frame navigated (`loads!==1`) never reach the host; each app has its own
shell, so it can't answer another app's id; a closed app's session takes
nothing but its own teardown reply, and a reply after a reload (to the
`reload` teardown) is dropped. Closing during the wait can't race a reload
or navigation (the tab is gone); quitting destroys everything at once
(`closing`). The probe reads only pixels of the app's own web view (no
script runs in its frame, nothing is sent back), at most 12 per load, and
picks one of three surfaces behind the app's own rectangle. The prompt is
laid out above the web view's rectangle, never under it, so the app can't
draw over it. The policy never contains `'self'`, has `object-src 'none'`,
and Deny loads with no declared origin (B1-4, B2-3). `saveTabs` hashes the
open app tabs' ids each frame and writes only when they change.

### Pictures

`scenes/mcp-apps-prompt-wait.json` and `-dark` (X-2): a tool prompt just
shown (its Allow answers faded and off, Deny on) and 0.7 s later, in a
window and in fullscreen.

## Mutation pass (the breaker)

One change at a time on the committed code, the client's MCP app tests
built and run (`zig build test-build -Dtest-filter="mcp app"`), the file
restored after each. 27 tried (25 desktop, 2 engine), 27 killed, 0
surviving. Four survived the implementer's tests and were killed by tests
added here (marked *).

| # | Mutant | Killed by |
|---|---|---|
| M1 | Origin: the local-only name check removed | `vectors: B1-2 B5 …` |
| M2* | Origin: single-label names kept (`labels < 1`) | `vectors: B1-2 B5 …` (survived until `https://nas`, `https://NAS:8443`, `https://example` were added; every single label in the table had been a listed local name) |
| M3 | Origin: the last label may be numeric (IP literals kept) | `vectors: B1-2 B5 …` |
| M4 | Origin: port 0 kept | `vectors: B1-2 B5 …` |
| M5 | Origin: `:443` kept | `vectors: B1-2 B5 …` |
| M6 | Consent key: `serverKey` left out | `B2-5 B5-15` (rule and session) |
| M7 | Consent key: origins not sorted | `B2-5 B5-15 an Always is remembered per server, …` |
| M8* | Consent cap off by one (257 kept) | `X-6` |
| M9 | Allow once remembered like Always | `B2-4 B1-6 …`; `A5-3 an Allow once doesn't survive a restart` |
| M10 | Permission: off screen not refused | `B3-1 B3-2 …`; `B3-2 B3-4 B5-14 …` |
| M11 | Permission: geolocation gateable | `B3-1 B3-2 …`; `B3-2 B3-4 B5-14 …` |
| M12 | Permission: an allowed one granted before the declared, gateable and on-screen checks | `B3-1 B3-2 …`; `B3-2 B3-4 B5-14 …` |
| M13* | Permission: an answer given after the app left the screen still grants | `X-9` |
| M14 | Permission: Allow once kept for the session | `B3-2 B3-4 B5-14 …` |
| M15 | Teardown: any reply id ends the wait | `A6-1 A6-2 A6-4 …` |
| M16 | Teardown: the 1000 ms bound shifted by one | `A6-2 A6-3 …` (rule) |
| M17 | Shell: responses bridged for any id, not only those the host sent | `A6-6 B5-16 …` (WebKit) |
| M18 | Saved tab: the row's call id not saved | `A5-2 A5-3 …`; `A5-3 …`; `X-1` |
| M19 | Saved tab: read back without `savedTabValid` | `A5-4 …` |
| M20 | Saved tab: null fields written | `A5-1 …`; `A5-4 …`; `X-1` |
| M21 | Saved tab: the last run's tabs dropped when an app opens early | `X-1` |
| M22 | Prompt: no wait before Allow | `X-2` (rule and UI) |
| M23 | Probe: scheduled while it can't start | `X-4` |
| M24 | Deny loads the declared origins | `B2-1 B2-3 B2-4 …`; `B2-3 …` |
| M25* | A declaration of only network or embedded origins loads without asking | `X-10` |
| R1 | Engine origin: the local-only name check removed | `desktop_vectors_pin_which_declared_origins_are_kept` |
| R2 | Engine origin: single-label names kept | `desktop_vectors_pin_which_declared_origins_are_kept` |

## What only a person can judge

- **The light flash in Dark (A2).** Before the first probe an app counts as
  unstyled (the row says so), so in Dark a light surface is painted behind
  the transparent web view until the probe answers (on the app's first
  message, and 0.4 s and 1.5 s after load). An app that paints its own
  background covers it once it paints; an app styled for Dark with a
  transparent root (light text, no background) is unreadable on that
  surface until the probe. Painting nothing before the probe trades that
  for black text on Dark in an unstyled app. The plan pins the first.
- **0.5 s before Allow.** Long enough to stop a double click, short enough
  not to be noticed; browsers use 0.5 to 1 s for the same reason.
- **Esc doesn't answer a prompt**, and nothing is focused by default. The
  question stays until it is answered or the app closes; Esc can't allow
  anything.
- **A reload keeps a session's camera, microphone and tool "Always"**
  (as tool grants did on `main`): "until the app closes" is the tab, not
  the document.
- **DNS** (unchanged): a declared public name can still resolve to a local
  address.
