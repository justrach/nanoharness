//! What a real MCP app (SEP-1865 `2026-01-26`) may load and ask for, and how
//! its frame is shown: pure rules, so the desktop's tests, the shared
//! vectors in `protocol/desktop/mcp-apps.json` and a breaker can call them.
//! The plan is `docs/test-plans/mcp-apps-real-apps.md`; each rule names its
//! row there.
//!
//! `app_mcp_apps.zig` (the session), `mcp_app_host.zig` (the frame's policy
//! and shell), `view_browser.zig` (the panel) and the engine
//! (`crates/engine/src/mcp_apps.rs`) apply them.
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
///
/// Loopback, private-network, link-local and local-only names are refused
/// outright (Q1): an app's frame never reaches this computer or its network
/// by a name the person was shown. A public name can still resolve to a
/// local address; nothing here sees what a name resolves to.
pub fn canonicalDeclaredOrigin(buf: []u8, raw: []const u8) ?[]const u8 {
    if (raw.len == 0 or raw.len > 512) return null;
    for (raw) |b| if (b <= 0x20 or b >= 0x7f) return null;
    const scheme = "https://";
    if (raw.len < scheme.len or !std.ascii.eqlIgnoreCase(raw[0..scheme.len], scheme)) return null;
    var rest = raw[scheme.len..];
    if (std.mem.endsWith(u8, rest, "/")) rest = rest[0 .. rest.len - 1];
    for (rest) |b| if (!(std.ascii.isAlphanumeric(b) or b == '.' or b == '-' or b == ':')) return null;
    var name = rest;
    var port: ?u32 = null;
    if (std.mem.indexOfScalar(u8, rest, ':')) |colon| {
        name = rest[0..colon];
        const digits = rest[colon + 1 ..];
        if (digits.len == 0 or digits.len > 5) return null;
        for (digits) |b| if (!std.ascii.isDigit(b)) return null;
        const value = std.fmt.parseUnsigned(u32, digits, 10) catch return null;
        if (value == 0 or value > 65_535) return null;
        if (value != 443) port = value;
    }
    if (name.len == 0 or name.len > 253) return null;
    var labels: usize = 0;
    var last: []const u8 = "";
    var it = std.mem.splitScalar(u8, name, '.');
    while (it.next()) |label| {
        if (label.len == 0 or label.len > 63) return null;
        if (label[0] == '-' or label[label.len - 1] == '-') return null;
        labels += 1;
        last = label;
    }
    if (labels < 2) return null;
    const punycode = last.len > 4 and std.ascii.startsWithIgnoreCase(last, "xn--");
    if (!punycode) for (last) |b| if (!std.ascii.isAlphabetic(b)) return null;
    for (local_only_tlds) |tld| if (std.ascii.eqlIgnoreCase(last, tld)) return null;
    var w: std.Io.Writer = .fixed(buf);
    w.writeAll(scheme) catch return null;
    for (name) |b| w.writeByte(std.ascii.toLower(b)) catch return null;
    if (port) |p| w.print(":{d}", .{p}) catch return null;
    const out = w.buffered();
    if (out.len > max_origin_len) return null;
    return out;
}

/// Last labels that name only this computer or a private network (RFC
/// 6761, RFC 6762 appendix G, RFC 8375's `home.arpa`, ICANN's `internal`):
/// the engine's `LOCAL_ONLY_TLDS`.
pub const local_only_tlds = [_][]const u8{ "localhost", "local", "internal", "localdomain", "lan", "home", "corp", "intranet", "private", "test", "invalid", "arpa" };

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
    const v = csp orelse return .{};
    if (v != .object) return .{};
    var out: Declared = .{};
    inline for (.{ .{ "resourceDomains", "resource" }, .{ "connectDomains", "connect" }, .{ "frameDomains", "frame" } }) |pair| {
        if (try declaredList(arena, v.object.get(pair[0]))) |list| {
            @field(out, pair[1]) = list;
        } else out.too_many = true;
    }
    return out;
}

/// One list: null when it is longer than `max_domains_per_list`.
fn declaredList(arena: Allocator, v: ?json.Value) !?[]const []const u8 {
    const val = v orelse return &.{};
    if (val != .array) return &.{};
    if (val.array.items.len > max_domains_per_list) return null;
    var kept: std.ArrayList([]const u8) = .empty;
    for (val.array.items) |item| {
        if (item != .string) continue;
        var buf: [max_origin_len]u8 = undefined;
        const origin = canonicalDeclaredOrigin(&buf, item.string) orelse continue;
        const dup = for (kept.items) |k| {
            if (std.mem.eql(u8, k, origin)) break true;
        } else false;
        if (!dup) try kept.append(arena, try arena.dupe(u8, origin));
    }
    return try kept.toOwnedSlice(arena);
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
///
/// The key is a SHA-256 of those parts, each length-prefixed, with each
/// list's origins sorted (the same set in another order is the same set),
/// as 64 hex digits: one line of `domain_consent_settings_key`.
pub fn consentKey(buf: []u8, server_name: []const u8, server_key: ?[]const u8, resource_uri: []const u8, d: Declared) ?[]const u8 {
    const skey = server_key orelse return null;
    if (skey.len == 0 or buf.len < consent_key_len) return null;
    var h = std.crypto.hash.sha2.Sha256.init(.{});
    const part = struct {
        fn f(hh: *std.crypto.hash.sha2.Sha256, bytes: []const u8) void {
            var len: [8]u8 = undefined;
            std.mem.writeInt(u64, &len, bytes.len, .little);
            hh.update(&len);
            hh.update(bytes);
        }
    }.f;
    part(&h, "codegraff mcp-app domain consent v1");
    part(&h, server_name);
    part(&h, skey);
    part(&h, resource_uri);
    inline for (.{ "resource", "connect", "frame" }) |name| {
        const list = @field(d, name);
        part(&h, name);
        var sorted_buf: [max_domains_per_list][]const u8 = undefined;
        if (list.len > sorted_buf.len) return null;
        const sorted = sorted_buf[0..list.len];
        @memcpy(sorted, list);
        std.mem.sort([]const u8, sorted, {}, struct {
            fn lt(_: void, x: []const u8, y: []const u8) bool {
                return std.mem.lessThan(u8, x, y);
            }
        }.lt);
        var count: [8]u8 = undefined;
        std.mem.writeInt(u64, &count, sorted.len, .little);
        h.update(&count);
        for (sorted) |o| part(&h, o);
    }
    var digest: [32]u8 = undefined;
    h.final(&digest);
    const hex = std.fmt.bytesToHex(digest, .lower);
    @memcpy(buf[0..consent_key_len], &hex);
    return buf[0..consent_key_len];
}

/// Length of a `consentKey`.
pub const consent_key_len: usize = 64;

/// Whether `list` (the settings text: keys, one per line) holds `key`.
pub fn consentListHas(list: []const u8, key: []const u8) bool {
    var it = std.mem.splitScalar(u8, list, '\n');
    while (it.next()) |line| if (std.mem.eql(u8, line, key)) return true;
    return false;
}

/// At most this many remembered origin decisions; the oldest goes first.
pub const max_consents: usize = 256;

/// What the app's frame may load: everything declared once the person
/// allowed it (once or always), nothing while they haven't answered or
/// when they said no. `too_many` is never approved.
pub fn approvedFor(decision: ?DomainDecision, d: Declared) Declared {
    const dec = decision orelse return .{};
    return switch (dec) {
        .deny => .{},
        .allow_once, .always => .{ .connect = d.connect, .resource = d.resource, .frame = d.frame },
    };
}

/// Whether the app waits for the person before it loads (B2-1): it
/// declares an origin and no remembered "Always" covers exactly this set.
pub fn needsDomainPrompt(d: Declared, remembered: bool) bool {
    return !d.isEmpty() and !remembered;
}

/// One line of the prompt per list, naming what the origins are for.
pub fn listPurpose(list: enum { connect, resource, frame }) []const u8 {
    return switch (list) {
        .resource => "Scripts, styles, images, fonts and media",
        .connect => "Network requests",
        .frame => "Embedded pages",
    };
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
    const val = v orelse return .{};
    if (val != .array) return .{};
    var out: PermissionSet = .{};
    for (val.array.items) |item| {
        if (item != .string) continue;
        inline for (comptime std.enums.values(Permission)) |p| {
            if (std.mem.eql(u8, item.string, p.wireName())) @field(out, @tagName(p)) = true;
        }
    }
    return out;
}

/// What this host can gate per request: camera and microphone (the web
/// view asks the host each time). Geolocation and clipboard writes have no
/// per-request hook here, so they are never granted (open question Q6).
pub fn gateable(p: Permission) bool {
    return p == .camera or p == .microphone;
}

pub const PermissionDecision = enum { grant, ask, refuse };

/// A permission request from the app's frame: refused unless declared,
/// gateable and the app is on screen; granted when the person allowed it
/// for this app; otherwise the person is asked.
pub fn permissionDecision(p: Permission, declared: PermissionSet, allowed: PermissionSet, on_screen: bool) PermissionDecision {
    if (!declared.has(p) or !gateable(p) or !on_screen) return .refuse;
    return if (allowed.has(p)) .grant else .ask;
}

/// The frame's `allow` attribute: only declared, gateable permissions
/// (Permissions Policy names), so an undeclared one can't even be asked
/// for. Empty: no attribute at all.
pub fn allowAttribute(buf: []u8, declared: PermissionSet) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    for ([_]Permission{ .camera, .microphone }) |p| {
        if (!declared.has(p) or !gateable(p)) continue;
        if (w.end > 0) w.writeAll("; ") catch return "";
        w.writeAll(p.wireName()) catch return "";
    }
    return w.buffered();
}

/// The prompt's two lines for a permission: its name and what it gives.
pub fn permissionText(p: Permission) struct { name: []const u8, gives: []const u8 } {
    return switch (p) {
        .camera => .{ .name = "camera", .gives = "The app sees what your camera sees until you close it." },
        .microphone => .{ .name = "microphone", .gives = "The app hears what your microphone picks up until you close it." },
        .geolocation => .{ .name = "location", .gives = "The app learns where this computer is." },
        .clipboard_write => .{ .name = "clipboard", .gives = "The app can replace what you copied with its own text." },
    };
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
    const raw = args_json orelse return "no arguments";
    // Compact: the call's arguments as one line of JSON, whatever spacing
    // they came with; text that isn't JSON is shown as it is, escaped.
    const compact: []const u8 = blk: {
        const v = json.parseFromSliceLeaky(json.Value, arena, raw, .{}) catch break :blk raw;
        if (!host.jsonBounded(v, host.max_json_depth, host.max_json_nodes)) break :blk raw;
        break :blk json.Stringify.valueAlloc(arena, v, .{}) catch raw;
    };
    return shownText(arena, compact, max_argument_preview);
}

/// Longest text from an app or its server (a suggested message, a link, a
/// title, a tool name) a prompt or the panel shows before "…".
pub const max_shown_text: usize = 1200;
/// Longest app title kept (a tab's name; `SavedTab.title` allows 512).
pub const max_title_len: usize = 200;

/// Text an app or its server wrote, as the host shows it (B4-3, and every
/// other place such text reaches the panel): cut at `max` bytes on a UTF-8
/// boundary with "…", each control character (C0, DEL, C1) and each bidi
/// or zero-width format character written as a visible `\u{XXXX}`, never
/// applied, and an invalid byte as U+FFFD.
pub fn shownText(arena: Allocator, raw: []const u8, max: usize) ![]const u8 {
    return shown(arena, raw, max, false);
}

/// A command someone is asked to allow, whole: as `shownText`, but its line
/// breaks and tabs stay its own.
pub fn shownCommand(arena: Allocator, raw: []const u8) ![]const u8 {
    return shown(arena, raw, std.math.maxInt(usize), true);
}

fn shown(arena: Allocator, raw: []const u8, max: usize, own_lines: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < raw.len) {
        if (own_lines and (raw[i] == '\n' or raw[i] == '\t' or std.mem.startsWith(u8, raw[i..], "\r\n"))) {
            try out.append(arena, raw[i]);
            i += 1;
            continue;
        }
        // A byte that starts no sequence (a lone continuation byte, 0xF8 and
        // up) is one invalid byte: `utf8Decode` would take it as Latin-1.
        const lead = std.unicode.utf8ByteSequenceLength(raw[i]) catch null;
        const len = lead orelse 1;
        const unit = raw[i..@min(raw.len, i + len)];
        const cp: ?u21 = if (lead != null and len == unit.len) std.unicode.utf8Decode(unit) catch null else null;
        var esc: [12]u8 = undefined;
        const piece: []const u8 = if (cp) |c|
            (if (shownAsEscape(c)) std.fmt.bufPrint(&esc, "\\u{{{X:0>4}}}", .{c}) catch unreachable else unit)
        else
            "\u{FFFD}";
        if (out.items.len + piece.len > max) {
            try out.appendSlice(arena, "…");
            return out.items;
        }
        try out.appendSlice(arena, piece);
        i += unit.len;
    }
    return out.items;
}

/// How long a prompt's answers that allow something stay off after it
/// first shows, so a click or key meant for the app (the prompt pushes the
/// app down as it appears) can't land on them. Deny works at once.
pub const prompt_arm_s: f64 = 0.5;

/// Whether a prompt first shown at `shown_at` (UI seconds; null: not shown
/// yet) may be allowed at `now`.
pub fn promptArmed(shown_at: ?f64, now: f64) bool {
    const t = shown_at orelse return false;
    return now - t >= prompt_arm_s;
}

/// A character a prompt shows as `\u{XXXX}` rather than applies: C0, DEL,
/// C1, the bidi, zero-width and tag characters that can reorder or hide what
/// a person reads, the separators that break a line and the letters drawn
/// as nothing.
fn shownAsEscape(c: u21) bool {
    return switch (c) {
        0...0x1f, 0x7f...0x9f, 0x00ad, 0x061c, 0x180e, 0xfeff => true,
        0x200b...0x200f, 0x2028...0x202e, 0x2060...0x206f, 0xfff9...0xfffb, 0xe0000...0xe007f => true,
        0x115f, 0x1160, 0x3164, 0xffa0 => true,
        else => false,
    };
}

// ── A2: an app that styles nothing ───────────────────────────────────────

/// WCAG 2 contrast ratio of two opaque colours, 1 to 21.
pub fn contrastRatio(a: Color, b: Color) f32 {
    const la = luminance(a);
    const lb = luminance(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

fn luminance(c: Color) f32 {
    const ch = struct {
        fn f(v: f32) f32 {
            const x = std.math.clamp(v, 0, 1);
            return if (x <= 0.03928) x / 12.92 else std.math.pow(f32, (x + 0.055) / 1.055, 2.4);
        }
    }.f;
    return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
}

/// The contrast an app's text needs on what shows behind it (WCAG AA).
pub const min_contrast: f32 = 4.5;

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
///
/// The surface is the other Codegraff appearance's background (a light
/// page behind an app drawn for light, in Dark, and the reverse), else
/// white or black, whichever reads better.
pub fn backdropFor(probe: ?RootProbe, k: theme.Colors) ?Color {
    const p = probe orelse unstyled;
    if (p.background_opaque) return null;
    const text = solidOf(p.text);
    const panel = solidOf(k.background);
    if (contrastRatio(text, panel) >= min_contrast) return null;
    const other = solidOf(theme.colors(!k.dark).background);
    if (contrastRatio(text, other) >= min_contrast) return other;
    return if (contrastRatio(text, Color.white) >= contrastRatio(text, Color.black)) Color.white else Color.black;
}

fn solidOf(c: Color) Color {
    return .{ .r = c.r, .g = c.g, .b = c.b, .a = 1 };
}

// ── A1: the container's size ─────────────────────────────────────────────

pub const Dims = struct { width: u32, height: u32 };

/// `hostContext.containerDimensions` for a panel body `w` × `h` points at
/// page zoom `zoom`: fixed width and height in CSS pixels, rounded down.
pub fn containerDimensions(w: f32, h: f32, zoom: f64) Dims {
    const z: f64 = if (std.math.isFinite(zoom) and zoom > 0) zoom else 1;
    const css = struct {
        fn f(points: f32, zz: f64) u32 {
            if (!std.math.isFinite(points) or points <= 0) return 0;
            return @intFromFloat(@min(@floor(@as(f64, points) / zz), 1_000_000));
        }
    }.f;
    return .{ .width = css(w, z), .height = css(h, z) };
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
        const d = r.pending orelse return null;
        if (now_ms - r.changed_ms < resize_quiet_ms) return null;
        r.pending = null;
        if (r.sent) |s| if (std.meta.eql(s, d)) return null;
        r.sent = d;
        return d;
    }

    /// When the pending size will be due, if one is pending.
    pub fn dueAt(r: *const ResizeDebounce) ?i64 {
        if (r.pending == null) return null;
        return r.changed_ms + resize_quiet_ms;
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
    const p = params orelse return null;
    if (p != .object) return null;
    const caps = p.object.get("appCapabilities") orelse return null;
    if (caps != .object) return null;
    const list = caps.object.get("availableDisplayModes") orelse return null;
    if (list != .array) return null;
    var out: ModeSet = .{};
    for (list.array.items) |item| {
        if (item != .string) continue;
        if (std.mem.eql(u8, item.string, "inline")) out.inline_mode = true;
        if (std.mem.eql(u8, item.string, "fullscreen")) out.fullscreen = true;
        if (std.mem.eql(u8, item.string, "pip")) out.pip = true;
    }
    return out;
}

/// The modes offered to an app (`hostContext.availableDisplayModes`) and
/// the only ones it may be switched to: the host's, intersected with the
/// app's; an app that declared none gets inline only (Q3).
pub fn offeredModes(app: ?ModeSet) ModeSet {
    const m = app orelse return .{ .inline_mode = true };
    return .{
        // Inline is where every app starts: always offered.
        .inline_mode = true,
        .fullscreen = m.fullscreen and host_modes.fullscreen,
        .pip = m.pip and host_modes.pip,
    };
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
    if (!on_screen or !ready) return .hidden;
    if (!covered) return .live;
    return if (has_snapshot) .snapshot else .surface;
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
        if (reply_id) |id| if (id == w.id) return true;
        return now_ms - w.since_ms >= teardown_timeout_ms;
    }
};

// ── A7: `prefersBorder` ──────────────────────────────────────────────────

pub const Frame = struct { border: bool, background: bool };

/// `true`: a visible border and background; `false`: neither; absent: the
/// host decides, and this host draws neither (Q7). The readability
/// backdrop (A2) is separate and applies either way.
pub fn frameFor(prefers_border: ?bool) Frame {
    const said = prefers_border orelse false;
    return .{ .border = said, .background = said };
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
    const Wire = struct {
        chat: []const u8,
        serverName: []const u8,
        resourceUri: []const u8,
        toolName: ?[]const u8 = null,
        title: ?[]const u8 = null,
        chatId: ?[]const u8 = null,
        toolCallId: ?[]const u8 = null,
        cwd: ?[]const u8 = null,
    };
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;
    try w.writeByte('[');
    var n: usize = 0;
    for (tabs) |t| {
        if (n == max_saved_tabs) break;
        if (!savedTabValid(t)) continue;
        if (n > 0) try w.writeByte(',');
        const row = t.chat_id != null and t.tool_call_id != null;
        try json.Stringify.value(Wire{
            .chat = t.chat,
            .serverName = t.server_name,
            .resourceUri = t.resource_uri,
            .toolName = if (t.tool_name.len > 0) t.tool_name else null,
            .title = t.title,
            .chatId = if (row) t.chat_id else null,
            .toolCallId = if (row) t.tool_call_id else null,
            .cwd = t.cwd,
        }, .{ .emit_null_optional_fields = false }, w);
        n += 1;
    }
    try w.writeByte(']');
    return aw.toOwnedSlice();
}

/// Reads `encodeTabs`' text back. An entry whose server name, resource URI
/// or tool name `harness-proto`'s `McpAppRef` would refuse is skipped, so
/// is one with a chat id but no tool call id (or the reverse); at most
/// `max_saved_tabs`. Strings live in `arena`.
pub fn decodeTabs(arena: Allocator, text: []const u8) ![]SavedTab {
    if (text.len > 1 << 20) return &.{};
    const v = json.parseFromSliceLeaky(json.Value, arena, text, .{}) catch return &.{};
    if (v != .array) return &.{};
    var out: std.ArrayList(SavedTab) = .empty;
    for (v.array.items) |item| {
        if (out.items.len == max_saved_tabs) break;
        if (item != .object) continue;
        const o = item.object;
        const s = struct {
            fn f(obj: json.ObjectMap, key: []const u8) ?[]const u8 {
                const x = obj.get(key) orelse return null;
                return if (x == .string) x.string else null;
            }
        }.f;
        const t: SavedTab = .{
            .chat = s(o, "chat") orelse continue,
            .server_name = s(o, "serverName") orelse continue,
            .resource_uri = s(o, "resourceUri") orelse continue,
            .tool_name = s(o, "toolName") orelse "",
            .title = s(o, "title"),
            .chat_id = s(o, "chatId"),
            .tool_call_id = s(o, "toolCallId"),
            .cwd = s(o, "cwd"),
        };
        // A key present but not a string is not the saved form.
        for ([_][]const u8{ "toolName", "title", "chatId", "toolCallId", "cwd" }) |key| {
            if (o.get(key)) |x| if (x != .string) break;
        } else if (savedTabValid(t)) try out.append(arena, t);
    }
    return out.items;
}

/// What `harness-proto`'s `McpAppRef` accepts, and the rest of a tab's
/// identifiers: a chat, both or neither of the row's ids, bounded text.
fn savedTabValid(t: SavedTab) bool {
    if (!idText(t.chat, 256)) return false;
    if (!serverNameValid(t.server_name) or !resourceUriValid(t.resource_uri)) return false;
    if (t.tool_name.len > 0 and !toolNameValid(t.tool_name)) return false;
    if ((t.chat_id == null) != (t.tool_call_id == null)) return false;
    if (t.chat_id) |x| if (!idText(x, 256)) return false;
    if (t.tool_call_id) |x| if (!idText(x, 256)) return false;
    if (t.title) |x| if (x.len > 512 or !std.unicode.utf8ValidateSlice(x)) return false;
    if (t.cwd) |x| if (x.len > 4096 or !std.unicode.utf8ValidateSlice(x)) return false;
    return true;
}

fn idText(x: []const u8, max: usize) bool {
    if (x.len == 0 or x.len > max) return false;
    for (x) |b| if (b < 0x21 or b > 0x7e) return false;
    return true;
}

/// `McpAppRef.serverName`: 1–128 of `[A-Za-z0-9._-]`.
pub fn serverNameValid(x: []const u8) bool {
    if (x.len == 0 or x.len > 128) return false;
    for (x) |b| if (!(std.ascii.isAlphanumeric(b) or b == '.' or b == '_' or b == '-')) return false;
    return true;
}

/// `McpAppRef.toolName`: 1–128 of `[A-Za-z0-9._:-]`.
pub fn toolNameValid(x: []const u8) bool {
    if (x.len == 0 or x.len > 128) return false;
    for (x) |b| if (!(std.ascii.isAlphanumeric(b) or b == '.' or b == '_' or b == ':' or b == '-')) return false;
    return true;
}

/// `McpAppRef.resourceUri`: `ui://`, 6–512 printable ASCII, no whitespace,
/// `..` or `#`.
pub fn resourceUriValid(x: []const u8) bool {
    if (x.len < 6 or x.len > 512 or !std.mem.startsWith(u8, x, "ui://")) return false;
    for (x) |b| if (b < 0x21 or b > 0x7e or b == '#') return false;
    return std.mem.indexOf(u8, x, "..") == null;
}
