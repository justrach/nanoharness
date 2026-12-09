//! Pure rules for real MCP apps (docs/test-plans/mcp-apps-real-apps.md):
//! what an app may load and ask for, and how its frame is shown. Each test
//! names its plan row. Synthetic data only.
const std = @import("std");
const json = std.json;
const testing = std.testing;
const nanoui = @import("nanoui");
const Color = nanoui.ui.Color;
const theme = @import("theme.zig");
const host = @import("mcp_app_host.zig");
const policy = @import("mcp_app_policy.zig");

fn loadVectors(ar: std.mem.Allocator) !json.Value {
    const path = try std.fs.path.join(ar, &.{ @import("parity_options").protocol_dir, "mcp-apps.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, ar, .limited(1 << 20));
    return json.parseFromSliceLeaky(json.Value, ar, text, .{});
}

fn strList(ar: std.mem.Allocator, v: ?json.Value) ![]const []const u8 {
    const val = v orelse return &.{};
    if (val != .array) return &.{};
    const out = try ar.alloc([]const u8, val.array.items.len);
    for (val.array.items, 0..) |item, i| out[i] = item.string;
    return out;
}

fn expectList(want: []const []const u8, got: []const []const u8) !void {
    if (want.len != got.len) {
        std.debug.print("want {d} entries {any}, got {d} {any}\n", .{ want.len, want, got.len, got });
        return error.TestExpectedEqual;
    }
    for (want, got) |w, g| try testing.expectEqualStrings(w, g);
}

// ── B1 / B5: shared vectors ──────────────────────────────────────────────

test "mcp app real: vectors: B1-2 B5 each declared origin is kept in its canonical form or refused, as the engine does" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const v = try loadVectors(arena.allocator());
    var wrong: usize = 0;
    for (v.object.get("cspDomains").?.array.items) |case| {
        const in = case.object.get("in").?.string;
        const want: ?[]const u8 = switch (case.object.get("out").?) {
            .string => |s| s,
            else => null,
        };
        var buf: [512]u8 = undefined;
        const got = policy.canonicalDeclaredOrigin(&buf, in);
        const same = if (want) |w| (if (got) |g| std.mem.eql(u8, w, g) else false) else got == null;
        if (!same) {
            wrong += 1;
            std.debug.print("{s}: got {?s}, want {?s}\n", .{ in, got, want });
        }
    }
    // Longer than any host name: refused.
    var long: [400]u8 = undefined;
    @memcpy(long[0..8], "https://");
    @memset(long[8..388], 'a');
    @memcpy(long[388..400], ".example.com");
    var buf: [512]u8 = undefined;
    if (policy.canonicalDeclaredOrigin(&buf, &long) != null) wrong += 1;
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "mcp app real: vectors: B1-3 B5-12 a declaration keeps its lists de-duplicated, and a list past 32 is dropped whole" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVectors(ar);
    for (v.object.get("domainLists").?.array.items) |case| {
        const d = try policy.declaredFromReply(ar, case.object.get("csp"));
        const kept = case.object.get("kept").?.object;
        try expectList(try strList(ar, kept.get("resourceDomains")), d.resource);
        try expectList(try strList(ar, kept.get("connectDomains")), d.connect);
        try expectList(try strList(ar, kept.get("frameDomains")), d.frame);
        try testing.expectEqual(case.object.get("tooMany").?.bool, d.too_many);
    }
}

test "mcp app real: vectors: A7-1 B3-1 the reply's border hint and permissions become the frame's border and allow list" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const v = try loadVectors(arena.allocator());
    for (v.object.get("resourceMeta").?.array.items) |case| {
        const reply = case.object.get("reply").?.object;
        const want = case.object.get("desktop").?.object;
        const hint: ?bool = switch (reply.get("prefersBorder").?) {
            .bool => |b| b,
            else => null,
        };
        const frame = policy.frameFor(hint);
        try testing.expectEqual(want.get("border").?.bool, frame.border);
        try testing.expectEqual(want.get("background").?.bool, frame.background);
        var buf: [128]u8 = undefined;
        const allow = policy.allowAttribute(&buf, policy.declaredPermissions(reply.get("permissions")));
        try testing.expectEqualStrings(want.get("allow").?.string, allow);
    }
}

// ── B1: the frame's Content-Security-Policy ──────────────────────────────

fn directive(csp: []const u8, name: []const u8) ?[]const u8 {
    var it = std.mem.splitSequence(u8, csp, ";");
    while (it.next()) |raw| {
        const d = std.mem.trim(u8, raw, " ");
        if (std.mem.startsWith(u8, d, name) and (d.len == name.len or d[name.len] == ' ')) return d;
    }
    return null;
}

fn hasToken(d: []const u8, token: []const u8) bool {
    var it = std.mem.tokenizeScalar(u8, d, ' ');
    _ = it.next();
    while (it.next()) |t| if (std.mem.eql(u8, t, token)) return true;
    return false;
}

test "mcp app real: B1-1 a declared resource origin reaches scripts, styles, images, fonts and media; connect and frame origins their own directive" {
    const cdn = "https://cdn.synthetic.example";
    const api = "https://api.synthetic.example";
    const embed = "https://embed.synthetic.example";
    const csp: host.Csp = .{ .resource_domains = &.{cdn}, .connect_domains = &.{api}, .frame_domains = &.{embed} };
    const app = try host.buildAppCsp(testing.allocator, csp);
    defer testing.allocator.free(app);
    const shell = try host.buildShellHeaderCsp(testing.allocator, csp);
    defer testing.allocator.free(shell);
    for ([_][]const u8{ app, shell }) |policy_text| {
        for ([_][]const u8{ "script-src", "style-src", "img-src", "font-src", "media-src" }) |name| {
            const d = directive(policy_text, name) orelse return error.MissingDirective;
            if (!hasToken(d, cdn)) std.debug.print("{s} lacks the resource origin: {s}\n", .{ name, d });
            try testing.expect(hasToken(d, cdn));
            try testing.expect(!hasToken(d, api));
        }
        try testing.expect(hasToken(directive(policy_text, "connect-src").?, api));
        try testing.expect(!hasToken(directive(policy_text, "connect-src").?, cdn));
        try testing.expect(hasToken(directive(policy_text, "frame-src").?, embed));
    }
}

test "mcp app real: B1-4 B1-5 the frame's policy denies by default and never adds self, eval, wildcards, object or base" {
    for ([_]host.Csp{
        .{},
        .{ .resource_domains = &.{"https://cdn.synthetic.example"}, .connect_domains = &.{"https://api.synthetic.example"} },
    }) |csp| {
        const app = try host.buildAppCsp(testing.allocator, csp);
        defer testing.allocator.free(app);
        const shell = try host.buildShellHeaderCsp(testing.allocator, csp);
        defer testing.allocator.free(shell);
        // The shell's frame-src keeps 'self' for the app's own srcdoc frame;
        // the app's own policy never names 'self' (its origin is opaque and
        // 'self' would reach the mcp-app:// shell).
        try testing.expect(std.mem.indexOf(u8, app, "'self'") == null);
        for ([_][]const u8{ app, shell }) |p| {
            try testing.expectEqualStrings("default-src 'none'", directive(p, "default-src").?);
            try testing.expectEqualStrings("object-src 'none'", directive(p, "object-src") orelse "missing object-src");
            try testing.expectEqualStrings("base-uri 'none'", directive(p, "base-uri").?);
            try testing.expectEqualStrings("form-action 'none'", directive(p, "form-action").?);
            try testing.expect(std.mem.indexOf(u8, p, "unsafe-eval") == null);
            try testing.expect(std.mem.indexOf(u8, p, "wasm-unsafe-eval") == null);
            try testing.expect(std.mem.indexOf(u8, p, "*") == null);
            try testing.expect(std.mem.indexOf(u8, p, "http://") == null);
        }
        if (csp.connect_domains.len == 0) try testing.expectEqualStrings("connect-src 'none'", directive(app, "connect-src").?);
    }
}

// ── B2: consent for declared origins ─────────────────────────────────────

const decl_a: policy.Declared = .{ .resource = &.{ "https://cdn.synthetic.example", "https://fonts.synthetic.example" }, .connect = &.{"https://api.synthetic.example"} };

fn key(buf: []u8, server: []const u8, server_key: ?[]const u8, uri: []const u8, d: policy.Declared) ?[]const u8 {
    return policy.consentKey(buf, server, server_key, uri, d);
}

test "mcp app real: B2-5 B5-15 an Always is remembered per server, server URL, resource and exact domain set" {
    var b0: [1024]u8 = undefined;
    const base = key(&b0, "seatmap", "0123456789abcdef0123456789abcdef", "ui://seatmap/board.html", decl_a) orelse return error.NoKey;
    var b1: [1024]u8 = undefined;
    // The same declaration in another order is the same set.
    const reordered: policy.Declared = .{ .resource = &.{ "https://fonts.synthetic.example", "https://cdn.synthetic.example" }, .connect = &.{"https://api.synthetic.example"} };
    try testing.expectEqualStrings(base, key(&b1, "seatmap", "0123456789abcdef0123456789abcdef", "ui://seatmap/board.html", reordered).?);
    // One more origin, one fewer, one moved to another list, another
    // resource, another serverKey, another server name: each asks again.
    const cases = [_]struct { server: []const u8, skey: []const u8, uri: []const u8, d: policy.Declared }{
        .{ .server = "seatmap", .skey = "0123456789abcdef0123456789abcdef", .uri = "ui://seatmap/board.html", .d = .{ .resource = &.{ "https://cdn.synthetic.example", "https://fonts.synthetic.example", "https://img.synthetic.example" }, .connect = &.{"https://api.synthetic.example"} } },
        .{ .server = "seatmap", .skey = "0123456789abcdef0123456789abcdef", .uri = "ui://seatmap/board.html", .d = .{ .resource = &.{"https://cdn.synthetic.example"}, .connect = &.{"https://api.synthetic.example"} } },
        .{ .server = "seatmap", .skey = "0123456789abcdef0123456789abcdef", .uri = "ui://seatmap/board.html", .d = .{ .resource = &.{ "https://cdn.synthetic.example", "https://fonts.synthetic.example" }, .frame = &.{"https://api.synthetic.example"} } },
        // Another resource of the same server.
        .{ .server = "seatmap", .skey = "0123456789abcdef0123456789abcdef", .uri = "ui://seatmap/admin.html", .d = decl_a },
        // A same-named server at another URL (another serverKey).
        .{ .server = "seatmap", .skey = "fedcba9876543210fedcba9876543210", .uri = "ui://seatmap/board.html", .d = decl_a },
        // Another server with the same key text.
        .{ .server = "seatmap2", .skey = "0123456789abcdef0123456789abcdef", .uri = "ui://seatmap/board.html", .d = decl_a },
    };
    for (cases) |cs| {
        var b2: [1024]u8 = undefined;
        const other = key(&b2, cs.server, cs.skey, cs.uri, cs.d) orelse return error.NoKey;
        try testing.expect(!std.mem.eql(u8, base, other));
    }
    // No serverKey (an older engine): never remembered.
    try testing.expect(key(&b1, "seatmap", null, "ui://seatmap/board.html", decl_a) == null);
}

test "mcp app real: B2-1 B2-3 B2-4 nothing external loads until the person allows it; Deny loads the app with inline content only" {
    try testing.expect(policy.needsDomainPrompt(decl_a, false));
    try testing.expect(!policy.needsDomainPrompt(decl_a, true));
    try testing.expect(!policy.needsDomainPrompt(.{}, false));
    // Unanswered or denied: nothing.
    try testing.expect(policy.approvedFor(null, decl_a).isEmpty());
    try testing.expect(policy.approvedFor(.deny, decl_a).isEmpty());
    // Allowed: exactly what was declared.
    for ([_]policy.DomainDecision{ .allow_once, .always }) |dec| {
        const ok = policy.approvedFor(dec, decl_a);
        try expectList(decl_a.resource, ok.resource);
        try expectList(decl_a.connect, ok.connect);
        try testing.expectEqual(@as(usize, 0), ok.frame.len);
    }
}

test "mcp app real: B2-2 the prompt says what each list of origins is for" {
    try testing.expectEqualStrings("Scripts, styles, images, fonts and media", policy.listPurpose(.resource));
    try testing.expectEqualStrings("Network requests", policy.listPurpose(.connect));
    try testing.expectEqualStrings("Embedded pages", policy.listPurpose(.frame));
}

// ── B3: permissions ──────────────────────────────────────────────────────

test "mcp app real: B3-1 B3-2 a permission is granted only if declared, gateable, allowed and on screen" {
    const P = policy.Permission;
    const declared: policy.PermissionSet = .{ .camera = true, .geolocation = true, .clipboard_write = true };
    const allowed: policy.PermissionSet = .{ .camera = true };
    // Undeclared: refused, even if somehow allowed.
    try testing.expectEqual(policy.PermissionDecision.refuse, policy.permissionDecision(.microphone, declared, .{ .microphone = true }, true));
    // Declared, not yet allowed, on screen: ask.
    try testing.expectEqual(policy.PermissionDecision.ask, policy.permissionDecision(.camera, declared, .{}, true));
    // Allowed and on screen: granted.
    try testing.expectEqual(policy.PermissionDecision.grant, policy.permissionDecision(.camera, declared, allowed, true));
    // Off screen: refused, allowed or not (B3-4).
    try testing.expectEqual(policy.PermissionDecision.refuse, policy.permissionDecision(.camera, declared, allowed, false));
    try testing.expectEqual(policy.PermissionDecision.refuse, policy.permissionDecision(.camera, declared, .{}, false));
    // No per-request gate on this host: refused even when declared (Q6).
    for ([_]P{ .geolocation, .clipboard_write }) |p| {
        try testing.expect(!policy.gateable(p));
        try testing.expectEqual(policy.PermissionDecision.refuse, policy.permissionDecision(p, declared, .{ .geolocation = true, .clipboard_write = true }, true));
    }
    try testing.expect(policy.gateable(.camera) and policy.gateable(.microphone));
}

test "mcp app real: B3-3 the frame's allow list names only declared, gateable permissions" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("", policy.allowAttribute(&buf, .{}));
    try testing.expectEqualStrings("camera", policy.allowAttribute(&buf, .{ .camera = true }));
    try testing.expectEqualStrings("camera; microphone", policy.allowAttribute(&buf, .{ .camera = true, .microphone = true, .geolocation = true, .clipboard_write = true }));
    // The reply's names, the spec's four only; a non-list is nothing.
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const v = try json.parseFromSliceLeaky(json.Value, arena.allocator(), "[\"microphone\",\"usb\",\"camera \",7]", .{});
    try testing.expectEqual(policy.PermissionSet{ .microphone = true }, policy.declaredPermissions(v));
    try testing.expectEqual(policy.PermissionSet{}, policy.declaredPermissions(null));
}

test "mcp app real: B3-5 a permission prompt names the permission and says what it gives" {
    const names = [_]struct { policy.Permission, []const u8 }{
        .{ .camera, "camera" }, .{ .microphone, "microphone" }, .{ .geolocation, "location" }, .{ .clipboard_write, "clipboard" },
    };
    for (names) |n| {
        const t = policy.permissionText(n[0]);
        try testing.expectEqualStrings(n[1], t.name);
        try testing.expect(t.gives.len > 12);
    }
}

// ── B4: arguments in the tool prompt ─────────────────────────────────────

fn hasBytes(hay: []const u8, needle: []const u8) bool {
    return std.mem.indexOf(u8, hay, needle) != null;
}

test "mcp app real: B4-1 B4-2 a tool prompt's arguments are compact, cut safely and shown as text" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try testing.expectEqualStrings("no arguments", try policy.argumentsPreview(ar, null));
    try testing.expectEqualStrings("{\"seat\":\"C4\"}", try policy.argumentsPreview(ar, "{\"seat\":\"C4\"}"));
    // Markup stays literal: the prompt is text, never markdown or HTML.
    const markup = try policy.argumentsPreview(ar, "{\"note\":\"<b>x</b> **y** [z](https://e.example)\"}");
    try testing.expect(hasBytes(markup, "<b>x</b> **y** [z](https://e.example)"));
    // A long value is cut on a UTF-8 boundary, with an ellipsis.
    var long: std.ArrayList(u8) = .empty;
    try long.appendSlice(ar, "{\"text\":\"");
    for (0..2000) |_| try long.appendSlice(ar, "é");
    try long.appendSlice(ar, "\"}");
    const cut = try policy.argumentsPreview(ar, long.items);
    try testing.expect(cut.len <= policy.max_argument_preview + "…".len);
    try testing.expect(std.mem.endsWith(u8, cut, "…"));
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
}

test "mcp app real: B4-3 control, bidi and zero-width characters in arguments are shown, never applied" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // U+202E (right-to-left override), U+2066, U+200B, U+FEFF, BEL, ESC, DEL, U+0085.
    const raw = "{\"to\":\"alice\u{202E}gpj.exe\",\"a\":\"\u{2066}x\u{200B}y\u{FEFF}\",\"c\":\"\\u0007\\u001b\u{7f}\u{85}\"}";
    const out = try policy.argumentsPreview(ar, raw);
    for ([_][]const u8{ "\u{202E}", "\u{2066}", "\u{200B}", "\u{FEFF}", "\u{85}", "\x7f", "\x07", "\x1b" }) |bad| {
        if (hasBytes(out, bad)) std.debug.print("raw character left in: {x}\n", .{bad});
        try testing.expect(!hasBytes(out, bad));
    }
    for (out) |b| try testing.expect(b >= 0x20);
    try testing.expect(hasBytes(out, "\\u{202E}"));
    try testing.expect(hasBytes(out, "alice"));
}

// ── A2: readability of an app that styles nothing ────────────────────────

test "mcp app real: A2-1 contrast ratio is WCAG's" {
    const white: Color = .{ .r = 1, .g = 1, .b = 1 };
    const black: Color = .{ .r = 0, .g = 0, .b = 0 };
    try testing.expectApproxEqAbs(@as(f32, 21), policy.contrastRatio(black, white), 0.01);
    try testing.expectApproxEqAbs(@as(f32, 21), policy.contrastRatio(white, black), 0.01);
    try testing.expectApproxEqAbs(@as(f32, 1), policy.contrastRatio(white, white), 0.01);
    // #777777 on white is just under AA.
    try testing.expectApproxEqAbs(@as(f32, 4.48), policy.contrastRatio(Color.hex(0x777777), white), 0.02);
}

/// WCAG 2 contrast, computed here so a wrong `policy.contrastRatio` can't
/// make the readability test pass.
pub fn wcag(a: Color, b: Color) f32 {
    const lum = struct {
        fn ch(v: f32) f32 {
            return if (v <= 0.03928) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
        }
        fn of(c: Color) f32 {
            return 0.2126 * ch(c.r) + 0.7152 * ch(c.g) + 0.0722 * ch(c.b);
        }
    };
    const la = lum.of(a);
    const lb = lum.of(b);
    return (@max(la, lb) + 0.05) / (@min(la, lb) + 0.05);
}

test "mcp app real: A2-2 A2-3 an unstyled app reads at 4.5:1 in Codegraff Dark and Light; an app with its own background is left alone" {
    for ([_]bool{ true, false }) |dark| {
        const k = theme.colors(dark);
        // Styles nothing (and before the probe answers): a surface its
        // black text reads on.
        for ([_]?policy.RootProbe{ policy.unstyled, null }) |probe| {
            const back = policy.backdropFor(probe, k) orelse k.background;
            if (wcag(policy.unstyled.text, back) < 4.5) std.debug.print("dark={} unreadable unstyled app\n", .{dark});
            try testing.expect(wcag(policy.unstyled.text, back) >= 4.5);
        }
        // Paints its own background: nothing behind it.
        try testing.expect(policy.backdropFor(.{ .text = Color.hex(0x111111), .background_opaque = true }, k) == null);
        try testing.expect(policy.backdropFor(.{ .text = Color.hex(0xf5f5f5), .background_opaque = true }, k) == null);
        // Uses the host's text colour on the host's panel: nothing added.
        try testing.expect(policy.backdropFor(.{ .text = k.text, .background_opaque = false }, k) == null);
        // Light text with no background in Light: a surface it reads on.
        const pale: policy.RootProbe = .{ .text = Color.hex(0xf2f2f2), .background_opaque = false };
        const back = policy.backdropFor(pale, k) orelse k.background;
        try testing.expect(wcag(pale.text, back) >= 4.5);
    }
}

// ── A1: the container's size ─────────────────────────────────────────────

test "mcp app real: A1-1 the container's size is the panel body in CSS pixels" {
    try testing.expectEqual(policy.Dims{ .width = 520, .height = 420 }, policy.containerDimensions(520, 420, 1));
    try testing.expectEqual(policy.Dims{ .width = 260, .height = 210 }, policy.containerDimensions(520, 420, 2));
    // Corrected by the breaker: both sides are divided by the zoom (the
    // row's rule); `{333, 266}` divided only the height.
    try testing.expectEqual(policy.Dims{ .width = 222, .height = 266 }, policy.containerDimensions(333.7, 400, 1.5));
    // Rounded down, never up, on either side.
    try testing.expectEqual(policy.Dims{ .width = 99, .height = 99 }, policy.containerDimensions(99.99, 99.99, 1));
}

test "mcp app real: A1-3 a dragged panel tells the app once, after it settles, and never the same size twice" {
    var r: policy.ResizeDebounce = .{};
    var now: i64 = 10_000;
    var sent: usize = 0;
    var w: u32 = 400;
    while (w < 1000) : (w += 10) {
        r.note(.{ .width = w, .height = 600 }, now);
        if (r.due(now) != null) sent += 1;
        now += 16;
    }
    const last = now - 16;
    try testing.expectEqual(@as(usize, 0), sent);
    try testing.expect(r.due(last + policy.resize_quiet_ms - 1) == null);
    const final = r.due(last + policy.resize_quiet_ms) orelse return error.NeverSent;
    try testing.expectEqual(policy.Dims{ .width = 990, .height = 600 }, final);
    try testing.expect(r.due(last + 10 * policy.resize_quiet_ms) == null);
    // The same size noted again (a frame redraw): nothing new.
    r.note(final, last + 1000);
    try testing.expect(r.due(last + 1000 + policy.resize_quiet_ms) == null);
}

// ── A3: display modes ────────────────────────────────────────────────────

fn modesOf(text: []const u8) !?policy.ModeSet {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const v = try json.parseFromSliceLeaky(json.Value, arena.allocator(), text, .{});
    return policy.appModes(v);
}

test "mcp app real: A3-1 an app's declared display modes are read from its ui/initialize" {
    try testing.expectEqual(@as(?policy.ModeSet, .{ .inline_mode = true }), try modesOf("{\"appCapabilities\":{\"availableDisplayModes\":[\"inline\"]}}"));
    try testing.expectEqual(@as(?policy.ModeSet, .{ .inline_mode = true, .fullscreen = true, .pip = true }), try modesOf("{\"appCapabilities\":{\"availableDisplayModes\":[\"inline\",\"fullscreen\",\"pip\",\"theatre\"]}}"));
    try testing.expectEqual(@as(?policy.ModeSet, null), try modesOf("{\"appCapabilities\":{}}"));
    try testing.expectEqual(@as(?policy.ModeSet, null), try modesOf("{\"appCapabilities\":{\"availableDisplayModes\":\"fullscreen\"}}"));
    try testing.expectEqual(@as(?policy.ModeSet, null), try modesOf("{}"));
}

test "mcp app real: A3-2 an app is offered only the modes both it and the host have; none declared means inline only" {
    try testing.expectEqual(policy.ModeSet{ .inline_mode = true }, policy.offeredModes(null));
    try testing.expectEqual(policy.ModeSet{ .inline_mode = true }, policy.offeredModes(.{ .inline_mode = true }));
    try testing.expectEqual(policy.ModeSet{ .inline_mode = true, .fullscreen = true }, policy.offeredModes(.{ .inline_mode = true, .fullscreen = true, .pip = true }));
}

// ── A4: an overlay over the app ──────────────────────────────────────────

test "mcp app real: A4-1 a covered app shows a still image, or the panel's surface, never nothing" {
    const P = policy.Presentation;
    try testing.expectEqual(P.live, policy.presentation(true, true, false, false));
    try testing.expectEqual(P.live, policy.presentation(true, true, false, true));
    try testing.expectEqual(P.snapshot, policy.presentation(true, true, true, true));
    try testing.expectEqual(P.surface, policy.presentation(true, true, true, false));
    try testing.expectEqual(P.hidden, policy.presentation(false, true, true, true));
    try testing.expectEqual(P.hidden, policy.presentation(true, false, true, true));
}

// ── A6: teardown ─────────────────────────────────────────────────────────

test "mcp app real: A6-2 A6-3 a closed app's web view waits for its teardown reply, but never past the bound" {
    const w: policy.TeardownWait = .{ .id = 7, .since_ms = 50_000 };
    try testing.expect(!w.finished(50_000, null));
    try testing.expect(!w.finished(50_000 + policy.teardown_timeout_ms - 1, null));
    try testing.expect(!w.finished(50_100, 8));
    try testing.expect(w.finished(50_100, 7));
    try testing.expect(w.finished(50_000 + policy.teardown_timeout_ms, null));
    try testing.expect(policy.teardown_timeout_ms <= 2_000);
}

// ── A5: saved app tabs ───────────────────────────────────────────────────

test "mcp app real: A5-1 an app tab is saved as identifiers only and read back" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const tabs = [_]policy.SavedTab{
        .{ .chat = "chat-1", .server_name = "seatmap", .resource_uri = "ui://seatmap/board.html", .tool_name = "list_seats", .title = "Seat map", .chat_id = "chat-1", .tool_call_id = "call-1" },
        .{ .chat = "chat-2", .server_name = "board", .resource_uri = "ui://board/main.html", .cwd = "/synthetic/project" },
    };
    const text = try policy.encodeTabs(ar, &tabs);
    // Corrected by the breaker: the rule is identifiers only, not "no
    // `html` anywhere" (the resource `ui://seatmap/board.html` is one).
    // No markup, no payload, no session or consent words at all.
    for ([_][]const u8{ "<", ">", "toolInput", "toolResult", "grant", "allow", "consent", "appSessionId", "sess-", "csp", "Domains", "permissions" }) |word| {
        try testing.expect(std.mem.indexOf(u8, text, word) == null);
    }
    // Each entry holds only the identifier fields, each a string that was
    // one of the tab's own identifiers.
    const allowed = [_][]const u8{ "chat", "serverName", "resourceUri", "toolName", "title", "chatId", "toolCallId", "cwd" };
    const wire = try json.parseFromSliceLeaky(json.Value, ar, text, .{});
    try testing.expectEqual(@as(usize, 2), wire.array.items.len);
    for (wire.array.items, 0..) |entry, i| {
        var it = entry.object.iterator();
        while (it.next()) |kv| {
            const known = for (allowed) |k| {
                if (std.mem.eql(u8, k, kv.key_ptr.*)) break true;
            } else false;
            if (!known) std.debug.print("saved tab field not an identifier: {s}\n", .{kv.key_ptr.*});
            try testing.expect(known);
            try testing.expect(kv.value_ptr.* == .string);
            const t = tabs[i];
            const own = [_]?[]const u8{ t.chat, t.server_name, t.resource_uri, t.tool_name, t.title, t.chat_id, t.tool_call_id, t.cwd };
            const from_tab = for (own) |o| {
                if (o) |x| if (std.mem.eql(u8, x, kv.value_ptr.string)) break true;
            } else false;
            try testing.expect(from_tab);
        }
    }
    // And the saved shape itself can't grow a payload field.
    const names = comptime std.meta.fieldNames(policy.SavedTab);
    try testing.expectEqual(@as(usize, 8), names.len);
    inline for (names) |fname| {
        const ok = comptime for ([_][]const u8{ "chat", "server_name", "resource_uri", "tool_name", "title", "chat_id", "tool_call_id", "cwd" }) |n| {
            if (std.mem.eql(u8, n, fname)) break true;
        } else false;
        try testing.expect(ok);
    }
    const back = try policy.decodeTabs(ar, text);
    try testing.expectEqual(@as(usize, 2), back.len);
    try testing.expectEqualStrings("seatmap", back[0].server_name);
    try testing.expectEqualStrings("call-1", back[0].tool_call_id.?);
    try testing.expectEqualStrings("Seat map", back[0].title.?);
    try testing.expectEqualStrings("/synthetic/project", back[1].cwd.?);
    try testing.expect(back[1].tool_call_id == null);
}

test "mcp app real: A5-4 saved tabs that aren't well formed are skipped, and at most 16 come back" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const text =
        \\[{"chat":"c","serverName":"bad name","resourceUri":"ui://a/b.html"},
        \\ {"chat":"c","serverName":"ok","resourceUri":"https://a.example/b.html"},
        \\ {"chat":"c","serverName":"ok","resourceUri":"ui://a/../b.html"},
        \\ {"chat":"c","serverName":"ok","resourceUri":"ui://a/b.html","chatId":"c"},
        \\ {"serverName":"ok","resourceUri":"ui://a/b.html"},
        \\ {"chat":"c","serverName":"ok","resourceUri":"ui://a/b.html","toolName":"ok tool"},
        \\ {"chat":"c","serverName":"good","resourceUri":"ui://good/app.html"}]
    ;
    const back = try policy.decodeTabs(ar, text);
    try testing.expectEqual(@as(usize, 1), back.len);
    try testing.expectEqualStrings("good", back[0].server_name);
    // Garbage is nothing, not an error.
    try testing.expectEqual(@as(usize, 0), (try policy.decodeTabs(ar, "{not json")).len);
    // At most 16.
    var many: std.ArrayList(policy.SavedTab) = .empty;
    for (0..40) |_| try many.append(ar, .{ .chat = "c", .server_name = "good", .resource_uri = "ui://good/app.html" });
    try testing.expectEqual(policy.max_saved_tabs, (try policy.decodeTabs(ar, try policy.encodeTabs(ar, many.items))).len);
}

// ── Found by the breaker ─────────────────────────────────────────────────

test "mcp app real: X-2 X-3 shown text writes out what it would apply, and a prompt allows nothing at first" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    try testing.expectEqualStrings("a\\u{202E}b\\u{2066}c\\u{200B}d\\u{0000}e\\u{0085}f", try policy.shownText(ar, "a\u{202E}b\u{2066}c\u{200B}d\x00e\u{0085}f", 100));
    try testing.expectEqualStrings("é漢字", try policy.shownText(ar, "é漢字", 100));
    // Cut on a character, never inside one.
    try testing.expectEqualStrings("ab…", try policy.shownText(ar, "ab漢字", 4));
    // A broken byte is the replacement character, not passed on.
    try testing.expectEqualStrings("a\u{FFFD}b", try policy.shownText(ar, "a\xffb", 100));
    // Idempotent: shown text shown again is the same.
    const once = try policy.shownText(ar, "x\u{202E}y", 100);
    try testing.expectEqualStrings(once, try policy.shownText(ar, once, 100));
    try testing.expect(!policy.promptArmed(null, 100));
    try testing.expect(!policy.promptArmed(10, 10));
    try testing.expect(!policy.promptArmed(10, 10 + policy.prompt_arm_s - 0.01));
    try testing.expect(policy.promptArmed(10, 10 + policy.prompt_arm_s));
    try testing.expect(policy.prompt_arm_s >= 0.3 and policy.prompt_arm_s <= 1.5);
}

test "mcp app real: X-5 a byte that isn't UTF-8 in a tool call's arguments is shown as the replacement character" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // Not JSON (a raw byte): shown as text, the byte replaced, never passed on.
    const shown = try policy.argumentsPreview(ar, "{\"seat\":\"C4\xff\x85\xc0\"}");
    try testing.expect(std.unicode.utf8ValidateSlice(shown));
    try testing.expect(std.mem.indexOf(u8, shown, "\u{FFFD}") != null);
    // A lone continuation byte isn't U+0085.
    try testing.expect(std.mem.indexOf(u8, shown, "\\u{0085}") == null);
}
