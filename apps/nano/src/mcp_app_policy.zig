//! What a real MCP app (SEP-1865 `2026-01-26`) may load and ask for, and how
//! its frame is shown: pure rules, so the desktop's tests, the shared
//! vectors in `protocol/desktop/mcp-apps.json` and a breaker can call them.
//! The plan is `docs/test-plans/mcp-apps-real-apps.md`; each rule names its
//! row there.
//!
//! STUBS: every function below returns a wrong answer on purpose until the
//! implementer replaces it. The tests that pin each one are listed in the
//! plan. Nothing here is wired into the app yet.
const std = @import("std");
const json = std.json;
const nanoui = @import("nanoui");
const Color = nanoui.ui.Color;
const theme = @import("theme.zig");
const host = @import("mcp_app_host.zig");
const Allocator = std.mem.Allocator;

// ── B1: the origins a resource declares (`_meta.ui.csp`) ─────────────────

/// A list longer than this is dropped whole (B5-12), not cut.
pub const max_domains_per_list: usize = 32;
/// Longest canonical origin kept: `https://` + a 253-byte host + `:65535`.
pub const max_origin_len: usize = "https://".len + 253 + ":65535".len;

/// The canonical form of one declared origin, or null when it is refused
/// (B1-2, B5-1 … B5-11): `https://<host>[:port]` only, the host lowercase
/// ASCII letters, digits, `-` and `.` (punycode `xn--` labels kept as they
/// are), a trailing `/` dropped, `:443` dropped. Refused: any other scheme
/// (`http:`, `wss:`, `harness:`, `file:`), a wildcard, a path, a query, a
/// fragment, userinfo, a trailing dot, non-ASCII, an IP literal in any
/// spelling, `localhost` and `*.localhost`, a host whose last label isn't
/// alphabetic or punycode, and anything over `max_origin_len`.
pub fn canonicalDeclaredOrigin(buf: []u8, raw: []const u8) ?[]const u8 {
    // STUB: echoes the input unchanged.
    if (raw.len > buf.len) return null;
    @memcpy(buf[0..raw.len], raw);
    return buf[0..raw.len];
}

/// The three lists a resource may declare that this host honours
/// (`baseUriDomains` is declined: `base-uri 'none'` always, B1-5).
pub const Declared = struct {
    connect: []const []const u8 = &.{},
    resource: []const []const u8 = &.{},
    frame: []const []const u8 = &.{},
    /// Some list was longer than `max_domains_per_list` and was dropped.
    too_many: bool = false,

    pub fn isEmpty(d: Declared) bool {
        return d.connect.len == 0 and d.resource.len == 0 and d.frame.len == 0;
    }

    pub fn asCsp(d: Declared) host.Csp {
        return .{ .resource_domains = d.resource, .connect_domains = d.connect, .frame_domains = d.frame };
    }
};

/// The reply's `csp` (`McpAppFetchResource`), checked again here whatever
/// the engine did: each entry through `canonicalDeclaredOrigin`, duplicates
/// dropped, order kept, a list past `max_domains_per_list` dropped whole
/// and `too_many` set. Strings live in `arena`.
pub fn declaredFromReply(arena: Allocator, csp: ?json.Value) !Declared {
    // STUB: reads nothing.
    _ = arena;
    _ = csp;
    return .{};
}

// ── B2: telling the person before anything external loads ─────────────

/// Where "Always for this app" decisions about declared origins are kept
/// (`a.settings`), one key per line.
pub const domain_consent_settings_key = "mcpAppDomainConsent";

pub const DomainDecision = enum { allow_once, always, deny };

/// The key an "Always" decision is remembered under: the server's name,
/// the engine's `serverKey` for its resolved URL, the resource, and each
/// list's canonical origins in order, so a changed set (added, removed or
/// moved between lists) asks again (B2-5) and a same-named server at
/// another URL never inherits it (B5-15). Null when there is no
/// `serverKey` (an older engine): such a decision is never remembered.
pub fn consentKey(buf: []u8, server_name: []const u8, server_key: ?[]const u8, resource_uri: []const u8, d: Declared) ?[]const u8 {
    // STUB: the server's name alone.
    _ = server_key;
    _ = resource_uri;
    _ = d;
    if (server_name.len > buf.len) return null;
    @memcpy(buf[0..server_name.len], server_name);
    return buf[0..server_name.len];
}

/// What the app's frame may load: everything declared once the person
/// allowed it (once or always), nothing while they haven't answered or
/// when they said no. `too_many` is never approved.
pub fn approvedFor(decision: ?DomainDecision, d: Declared) Declared {
    // STUB: everything declared, whatever was answered.
    _ = decision;
    return d;
}

/// Whether the app waits for the person before it loads (B2-1): it
/// declares an origin and no remembered "Always" covers exactly this set.
pub fn needsDomainPrompt(d: Declared, remembered: bool) bool {
    // STUB: never asks.
    _ = d;
    _ = remembered;
    return false;
}

/// One line of the prompt per list, naming what the origins are for.
pub fn listPurpose(list: enum { connect, resource, frame }) []const u8 {
    // STUB: says nothing.
    _ = list;
    return "";
}

// ── B3: `_meta.ui.permissions` ───────────────────────────────────────────

pub const Permission = enum {
    camera,
    microphone,
    geolocation,
    clipboard_write,

    /// The spec's key in `_meta.ui.permissions` and in the reply.
    pub fn wireName(p: Permission) []const u8 {
        return switch (p) {
            .camera => "camera",
            .microphone => "microphone",
            .geolocation => "geolocation",
            .clipboard_write => "clipboardWrite",
        };
    }
};

pub const PermissionSet = packed struct {
    camera: bool = false,
    microphone: bool = false,
    geolocation: bool = false,
    clipboard_write: bool = false,

    pub fn has(s: PermissionSet, p: Permission) bool {
        return switch (p) {
            .camera => s.camera,
            .microphone => s.microphone,
            .geolocation => s.geolocation,
            .clipboard_write => s.clipboard_write,
        };
    }
};

/// The reply's `permissions` (a list of the spec's names); anything else
/// is ignored.
pub fn declaredPermissions(v: ?json.Value) PermissionSet {
    // STUB: every permission, declared or not.
    _ = v;
    return .{ .camera = true, .microphone = true, .geolocation = true, .clipboard_write = true };
}

/// What this host can gate per request: camera and microphone (the web
/// view asks the host each time). Geolocation and clipboard writes have no
/// per-request hook here, so they are never granted (open question Q6).
pub fn gateable(p: Permission) bool {
    // STUB: all of them.
    _ = p;
    return true;
}

pub const PermissionDecision = enum { grant, ask, refuse };

/// A permission request from the app's frame: refused unless declared,
/// gateable and the app is on screen; granted when the person allowed it
/// for this app; otherwise the person is asked.
pub fn permissionDecision(p: Permission, declared: PermissionSet, allowed: PermissionSet, on_screen: bool) PermissionDecision {
    // STUB: always granted.
    _ = p;
    _ = declared;
    _ = allowed;
    _ = on_screen;
    return .grant;
}

/// The frame's `allow` attribute: only declared, gateable permissions
/// (Permissions Policy names), so an undeclared one can't even be asked
/// for. Empty: no attribute at all.
pub fn allowAttribute(buf: []u8, declared: PermissionSet) []const u8 {
    // STUB: everything.
    _ = declared;
    const all = "camera; microphone; geolocation; clipboard-write";
    if (buf.len < all.len) return "";
    @memcpy(buf[0..all.len], all);
    return buf[0..all.len];
}

/// The prompt's two lines for a permission: its name and what it gives.
pub fn permissionText(p: Permission) struct { name: []const u8, gives: []const u8 } {
    // STUB: nothing to say.
    _ = p;
    return .{ .name = "", .gives = "" };
}

// ── B4: a tool call's arguments in the prompt ────────────────────────────

/// Longest argument text the prompt shows before "…".
pub const max_argument_preview: usize = 600;

/// The arguments of a held `tools/call` as the prompt shows them: compact
/// JSON, cut at `max_argument_preview` bytes on a UTF-8 boundary with "…",
/// every control character (C0, DEL, C1) and every bidi or zero-width
/// format character (U+200B–U+200F, U+202A–U+202E, U+2066–U+2069, U+FEFF)
/// written as a visible `\u{XXXX}`, never interpreted. Null arguments: "no
/// arguments".
pub fn argumentsPreview(arena: Allocator, args_json: ?[]const u8) ![]const u8 {
    // STUB: the raw text, uncut.
    _ = arena;
    return args_json orelse "";
}

// ── A2: an app that styles nothing ───────────────────────────────────────

/// WCAG 2 contrast ratio of two opaque colours, 1 to 21.
pub fn contrastRatio(a: Color, b: Color) f32 {
    // STUB: always "enough".
    _ = a;
    _ = b;
    return 21;
}

/// What the app's root draws, read once it loaded (the computed `color`
/// of its body and whether its root or body paints an opaque background).
pub const RootProbe = struct {
    text: Color,
    background_opaque: bool,
};

/// What a frame whose author set nothing draws: the browser's black text
/// on a transparent canvas (`color-scheme` normal).
pub const unstyled: RootProbe = .{ .text = .{ .r = 0, .g = 0, .b = 0 }, .background_opaque = false };

/// The surface the host paints behind the frame (A2), or null for none:
/// none when the app paints its own background (left alone); none when
/// its text already reads at 4.5:1 on the panel; otherwise a neutral
/// surface its text reads on at 4.5:1 or more. No probe yet counts as
/// `unstyled`.
pub fn backdropFor(probe: ?RootProbe, k: theme.Colors) ?Color {
    // STUB: never paints one.
    _ = probe;
    _ = k;
    return null;
}

// ── A1: the container's size ─────────────────────────────────────────────

pub const Dims = struct { width: u32, height: u32 };

/// `hostContext.containerDimensions` for a panel body `w` × `h` points at
/// page zoom `zoom`: fixed width and height in CSS pixels, rounded down.
pub fn containerDimensions(w: f32, h: f32, zoom: f64) Dims {
    // STUB: ignores the zoom.
    _ = zoom;
    return .{ .width = @intFromFloat(@max(0, w)), .height = @intFromFloat(@max(0, h)) };
}

/// A panel resize settles this long before the app hears it.
pub const resize_quiet_ms: i64 = 150;

/// Coalesces panel sizes so a drag doesn't flood the app: `note` each size
/// as it changes; `due` gives the size to send once it has held for
/// `resize_quiet_ms`, and only if it differs from the last one sent.
pub const ResizeDebounce = struct {
    pending: ?Dims = null,
    changed_ms: i64 = 0,
    sent: ?Dims = null,

    pub fn note(r: *ResizeDebounce, d: Dims, now_ms: i64) void {
        r.pending = d;
        r.changed_ms = now_ms;
    }

    pub fn due(r: *ResizeDebounce, now_ms: i64) ?Dims {
        // STUB: every noted size goes out at once.
        _ = now_ms;
        const d = r.pending orelse return null;
        r.pending = null;
        r.sent = d;
        return d;
    }
};

// ── A3: display modes ────────────────────────────────────────────────────

pub const ModeSet = packed struct {
    inline_mode: bool = false,
    fullscreen: bool = false,
    pip: bool = false,
};

/// The modes this host can show an app in.
pub const host_modes: ModeSet = .{ .inline_mode = true, .fullscreen = true };

/// `appCapabilities.availableDisplayModes` from the app's `ui/initialize`
/// params, or null when it declared none (or not as a list).
pub fn appModes(params: ?json.Value) ?ModeSet {
    // STUB: never reads it.
    _ = params;
    return null;
}

/// The modes offered to an app (`hostContext.availableDisplayModes`) and
/// the only ones it may be switched to: the host's, intersected with the
/// app's; an app that declared none gets inline only (Q3).
pub fn offeredModes(app: ?ModeSet) ModeSet {
    // STUB: the host's, whatever the app said.
    _ = app;
    return host_modes;
}

/// Why the panel's Zoom control is off for an app that doesn't offer
/// fullscreen (A3-4).
pub const no_fullscreen_reason = "This app doesn't offer a fullscreen view.";

// ── A4: an overlay over the app ──────────────────────────────────────────

pub const Presentation = enum {
    /// Not on screen, or not ready: nothing of the app shows.
    hidden,
    /// The live web view, taking input.
    live,
    /// A still image of the app while something covers it; the web view is
    /// hidden, so no input reaches the app.
    snapshot,
    /// Covered with no image yet: the panel's own surface, never white.
    surface,
};

pub fn presentation(on_screen: bool, ready: bool, covered: bool, has_snapshot: bool) Presentation {
    // STUB: today's rule: covered hides the app.
    _ = has_snapshot;
    if (!on_screen or !ready or covered) return .hidden;
    return .live;
}

// ── A6: teardown ─────────────────────────────────────────────────────────

/// How long a closed app gets to answer `ui/resource-teardown`.
pub const teardown_timeout_ms: i64 = 1000;

/// A teardown waiting for the app's reply (A6).
pub const TeardownWait = struct {
    id: u64,
    since_ms: i64,

    /// Whether the web view can go: the app answered this request (result
    /// or error), or `teardown_timeout_ms` passed.
    pub fn finished(w: TeardownWait, now_ms: i64, reply_id: ?u64) bool {
        // STUB: never waits.
        _ = w;
        _ = now_ms;
        _ = reply_id;
        return true;
    }
};

// ── A7: `prefersBorder` ──────────────────────────────────────────────────

pub const Frame = struct { border: bool, background: bool };

/// `true`: a visible border and background; `false`: neither; absent: the
/// host decides, and this host draws neither (Q7). The readability
/// backdrop (A2) is separate and applies either way.
pub fn frameFor(prefers_border: ?bool) Frame {
    // STUB: never draws one.
    _ = prefers_border;
    return .{ .border = false, .background = false };
}

// ── A5: app tabs after a restart ─────────────────────────────────────────

/// Where open app tabs are kept (`a.settings`): JSON, no payloads, no
/// consent.
pub const app_tabs_settings_key = "mcpAppTabs";
/// At most this many app tabs are restored.
pub const max_saved_tabs: usize = 16;

pub const SavedTab = struct {
    /// The chat the panel tab belongs to.
    chat: []const u8,
    server_name: []const u8,
    resource_uri: []const u8,
    tool_name: []const u8 = "",
    title: ?[]const u8 = null,
    /// The tool row that opened it; both or neither.
    chat_id: ?[]const u8 = null,
    tool_call_id: ?[]const u8 = null,
    /// The folder its server's config was read from; null: the chat's.
    cwd: ?[]const u8 = null,
};

/// The saved form: a JSON array of the tabs' identifiers only.
pub fn encodeTabs(gpa: Allocator, tabs: []const SavedTab) ![]u8 {
    // STUB: saves nothing.
    _ = tabs;
    return gpa.dupe(u8, "[]");
}

/// Reads `encodeTabs`' text back. An entry whose server name, resource URI
/// or tool name `harness-proto`'s `McpAppRef` would refuse is skipped, so
/// is one with a chat id but no tool call id (or the reverse); at most
/// `max_saved_tabs`. Strings live in `arena`.
pub fn decodeTabs(arena: Allocator, text: []const u8) ![]SavedTab {
    // STUB: restores nothing.
    _ = arena;
    _ = text;
    return &.{};
}
