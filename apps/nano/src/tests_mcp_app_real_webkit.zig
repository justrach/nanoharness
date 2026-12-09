//! Real hidden WKWebView tests for real MCP apps
//! (docs/test-plans/mcp-apps-real-apps.md): an app that loads a script, a
//! stylesheet, an image and a font from a second origin (a synthetic
//! stand-in for a CDN, served on loopback by this test), an unstyled app's
//! contrast, a covered app's still image, and a teardown the app answers.
//! No network beyond 127.0.0.1, no third-party code.
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const nanoui = @import("nanoui");
const testing = std.testing;

const App = @import("app.zig").App;
const Browser = @import("app_browser.zig").Browser;
const theme = @import("theme.zig");
const host = @import("mcp_app_host.zig");
const policy = @import("mcp_app_policy.zig");
const mcp = @import("app_mcp_apps.zig");
const Native = @import("mcp_app_native.zig").McpAppNative;
const wcag = @import("tests_mcp_app_policy.zig").wcag;

// ── a synthetic CDN on loopback ──────────────────────────────────────────

/// Serves fixed bodies on 127.0.0.1 and records every path asked for.
/// `/redirect-*` answers 302 to `redirect_to` + the rest of the path.
const Fixture = struct {
    server: std.Io.net.Server,
    port: u16,
    thread: ?std.Thread = null,
    mutex: std.atomic.Mutex = .unlocked,
    paths: std.ArrayList([]u8) = .empty,
    stop: std.atomic.Value(bool) = .init(false),
    redirect_to: ?u16 = null,

    fn start(f: *Fixture) !void {
        const addr = std.Io.net.IpAddress.parseIp4("127.0.0.1", 0) catch unreachable;
        f.* = .{ .server = try addr.listen(testing.io, .{ .reuse_address = true }), .port = 0 };
        f.port = f.server.socket.address.getPort();
        f.thread = try std.Thread.spawn(.{}, run, .{f});
    }

    fn run(f: *Fixture) void {
        while (!f.stop.load(.acquire)) {
            var stream = f.server.accept(testing.io) catch return;
            defer stream.close(testing.io);
            if (f.stop.load(.acquire)) return;
            var rbuf: [2048]u8 = undefined;
            var reader = stream.reader(testing.io, &rbuf);
            _ = reader.interface.peekGreedy(1) catch continue;
            const head = reader.interface.buffered();
            const path = requestPath(head) orelse continue;
            while (!f.mutex.tryLock()) std.Thread.yield() catch {};
            if (testing.allocator.dupe(u8, path)) |copy| {
                f.paths.append(testing.allocator, copy) catch testing.allocator.free(copy);
            } else |_| {}
            f.mutex.unlock();
            var wbuf: [512]u8 = undefined;
            var writer = stream.writer(testing.io, &wbuf);
            const w = &writer.interface;
            if (std.mem.startsWith(u8, path, "/redirect-")) {
                w.print("HTTP/1.1 302 Found\r\nLocation: http://127.0.0.1:{d}/{s}\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{ f.redirect_to orelse 9, path["/redirect-".len..] }) catch {};
            } else {
                const body, const ctype = bodyFor(path);
                w.print("HTTP/1.1 200 OK\r\nContent-Type: {s}\r\nContent-Length: {d}\r\nAccess-Control-Allow-Origin: *\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n", .{ ctype, body.len }) catch {};
                w.writeAll(body) catch {};
            }
            w.flush() catch {};
        }
    }

    fn requestPath(head: []const u8) ?[]const u8 {
        if (!std.mem.startsWith(u8, head, "GET ")) return null;
        const rest = head[4..];
        const end = std.mem.indexOfScalar(u8, rest, ' ') orelse return null;
        return rest[0..end];
    }

    fn bodyFor(path: []const u8) struct { []const u8, []const u8 } {
        if (std.mem.endsWith(u8, path, ".js")) return .{ "window.__cdnScript = true;", "text/javascript" };
        if (std.mem.endsWith(u8, path, ".css")) return .{ "p.cdn { color: rgb(1, 2, 3); }", "text/css" };
        if (std.mem.endsWith(u8, path, ".png")) return .{ tiny_png, "image/png" };
        if (std.mem.endsWith(u8, path, ".woff2")) return .{ "not a real font", "font/woff2" };
        return .{ "", "text/plain" };
    }

    fn origin(f: *const Fixture, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}", .{f.port}) catch unreachable;
    }

    fn requested(f: *Fixture, path: []const u8) bool {
        while (!f.mutex.tryLock()) std.Thread.yield() catch {};
        defer f.mutex.unlock();
        for (f.paths.items) |p| if (std.mem.eql(u8, p, path)) return true;
        return false;
    }

    fn count(f: *Fixture) usize {
        while (!f.mutex.tryLock()) std.Thread.yield() catch {};
        defer f.mutex.unlock();
        return f.paths.items.len;
    }

    fn deinit(f: *Fixture) void {
        f.stop.store(true, .release);
        const wake = std.Io.net.IpAddress.parseIp4("127.0.0.1", f.port) catch unreachable;
        if (wake.connect(testing.io, .{ .mode = .stream })) |c| c.close(testing.io) else |_| {}
        if (f.thread) |t| t.join();
        f.server.deinit(testing.io);
        for (f.paths.items) |p| testing.allocator.free(p);
        f.paths.deinit(testing.allocator);
    }
};

/// A 1×1 transparent PNG.
const tiny_png = "\x89PNG\r\n\x1a\n\x00\x00\x00\rIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x06\x00\x00\x00\x1f\x15\xc4\x89\x00\x00\x00\rIDATx\x9cc\xf8\x0f\x00\x00\x01\x01\x00\x05\x18\xd8N\x00\x00\x00\x00IEND\xaeB`\x82";

// ── a hidden window with a real app web view ─────────────────────────────

const Rig = struct {
    a: App,
    s: *mcp.Session,
    native: *Native,
    window: nanoui.objc.Object,
    seen: std.ArrayList([]u8) = .empty,

    fn init(r: *Rig, dark: bool) !void {
        const objc = nanoui.objc;
        _ = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
        r.a = .init(testing.allocator, testing.io, 1);
        r.seen = .empty;
        r.s = try mcp.Session.create(&r.a, "chat-real", .{ .server_name = "seatmap", .resource_uri = "ui://seatmap/board.html", .tool_name = "list_seats" }, null);
        r.native = try Native.create(testing.allocator, .{ .ctx = r, .on_message = onMessage, .on_state = onState });
        r.s.native = r.native;
        r.s.syncTheme(theme.colors(dark));
        r.window = objc.msg(objc.Object, objc.alloc("NSWindow"), "initWithContentRect:styleMask:backing:defer:", .{
            objc.CGRect{ .size = .{ .width = 520, .height = 420 } }, @as(objc.NSUInteger, 0), @as(objc.NSUInteger, 2), objc.NO,
        });
        r.native.mount(objc.msg(objc.Object, r.window, "contentView", .{}), .{ .x = 0, .y = 0, .w = 520, .h = 420 });
    }

    fn onMessage(ctx: *anyopaque, raw: []const u8) void {
        const r: *Rig = @ptrCast(@alignCast(ctx));
        if (testing.allocator.dupe(u8, raw)) |copy| {
            r.seen.append(testing.allocator, copy) catch testing.allocator.free(copy);
        } else |_| {}
        r.s.handleBridgeMessage(raw);
    }

    fn onState(_: *anyopaque) void {}

    fn load(r: *Rig, html: []const u8, csp: host.Csp) !void {
        const shell = try host.buildHostShellHtml(testing.allocator, html, csp);
        defer testing.allocator.free(shell);
        const header = try host.buildShellHeaderCsp(testing.allocator, csp);
        defer testing.allocator.free(header);
        try r.native.loadShell(r.s.id, shell, header, csp.frame_domains);
    }

    fn sawAny(r: *const Rig, needle: []const u8) bool {
        for (r.seen.items) |m| if (std.mem.indexOf(u8, m, needle) != null) return true;
        return false;
    }

    fn deinit(r: *Rig) void {
        r.s.destroy();
        nanoui.objc.release(r.window);
        for (r.seen.items) |m| testing.allocator.free(m);
        r.seen.deinit(testing.allocator);
        r.a.deinit();
    }
};

fn pumpUntil(seconds: f64, ctx: anytype, comptime done: fn (@TypeOf(ctx)) bool) bool {
    var waited: f64 = 0;
    while (waited < seconds) : (waited += 0.05) {
        if (done(ctx)) return true;
        nanoui.runFor(0.05);
    }
    return done(ctx);
}

// ── B1-7 B2-6: an app that loads from a CDN ─────────────────────────────

fn cdnApp(buf: []u8, origin: []const u8) []const u8 {
    return std.fmt.bufPrint(buf,
        \\<!doctype html><html><head>
        \\<link rel="stylesheet" href="{0s}/cdn.css">
        \\<script src="{0s}/cdn.js"></script>
        \\<style>@font-face {{ font-family: Cdn; src: url({0s}/font.woff2); }} .f {{ font-family: Cdn; }}</style>
        \\</head><body><p class="cdn f">synthetic seat map</p><img src="{0s}/img.png" alt="">
        \\<img src="{0s}/redirect-img.png" alt=""><script src="{0s}/redirect-js.js"></script>
        \\</body></html>
    , .{origin}) catch unreachable;
}

test "mcp app real: B1-7 B2-6 B5-13 a CDN app loads nothing external until allowed, then its script, stylesheet, image and font, and never a redirect's target" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const pool = nanoui.objc.Pool.push();
    defer pool.pop();
    var cdn: Fixture = undefined;
    try cdn.start();
    defer cdn.deinit();
    var other: Fixture = undefined;
    try other.start();
    defer other.deinit();
    cdn.redirect_to = other.port;
    var obuf: [64]u8 = undefined;
    const origin = cdn.origin(&obuf);
    var hbuf: [2048]u8 = undefined;
    const html = cdnApp(&hbuf, origin);

    // Before the person answers (and after Deny) the frame is built with
    // nothing approved: nothing is requested at all.
    {
        var r: Rig = undefined;
        try r.init(true);
        defer r.deinit();
        try r.load(html, policy.approvedFor(null, .{ .resource = &.{origin} }).asCsp());
        nanoui.runFor(1.5);
        try testing.expectEqual(@as(usize, 0), cdn.count());
    }
    // Allowed: each kind of static resource is fetched from the CDN.
    {
        var r: Rig = undefined;
        try r.init(true);
        defer r.deinit();
        try r.load(html, .{ .resource_domains = &.{origin} });
        const all = struct {
            fn f(c: *Fixture) bool {
                return c.requested("/cdn.js") and c.requested("/cdn.css") and c.requested("/img.png") and c.requested("/font.woff2") and c.requested("/redirect-js.js");
            }
        }.f;
        _ = pumpUntil(5, &cdn, all);
        for ([_][]const u8{ "/cdn.js", "/cdn.css", "/img.png", "/font.woff2", "/redirect-img.png", "/redirect-js.js" }) |p| {
            if (!cdn.requested(p)) std.debug.print("not requested from the declared origin: {s}\n", .{p});
            try testing.expect(cdn.requested(p));
        }
        nanoui.runFor(0.5);
        // The redirects' undeclared target got nothing.
        try testing.expectEqual(@as(usize, 0), other.count());
    }
}

// ── A2-4: an unstyled app in a real web view ─────────────────────────────

const Shot = struct {
    png: ?[]u8 = null,
    fn take(ctx: *anyopaque, png: []const u8) void {
        const self: *Shot = @ptrCast(@alignCast(ctx));
        if (self.png != null) return;
        self.png = testing.allocator.dupe(u8, png) catch null;
    }
    fn ready(self: *Shot) bool {
        return self.png != null;
    }
    fn deinit(self: *Shot) void {
        if (self.png) |p| testing.allocator.free(p);
    }
};

/// The sRGB colour at (`fx`, `fy`), fractions of the image, over `under`.
fn pixel(png: []const u8, fx: f64, fy: f64, under: nanoui.ui.Color) !nanoui.ui.Color {
    const objc = nanoui.objc;
    const data = objc.msg(objc.Object, objc.class("NSData"), "dataWithBytes:length:", .{ png.ptr, @as(objc.NSUInteger, png.len) });
    const rep = objc.msg(?objc.Object, objc.class("NSBitmapImageRep"), "imageRepWithData:", .{data}) orelse return error.BadSnapshot;
    const w: f64 = @floatFromInt(objc.msg(objc.NSInteger, rep, "pixelsWide", .{}));
    const h: f64 = @floatFromInt(objc.msg(objc.NSInteger, rep, "pixelsHigh", .{}));
    const raw = objc.msg(?objc.Object, rep, "colorAtX:y:", .{ @as(objc.NSInteger, @intFromFloat(w * fx)), @as(objc.NSInteger, @intFromFloat(h * fy)) }) orelse return error.BadSnapshot;
    const srgb = objc.msg(objc.Object, objc.class("NSColorSpace"), "sRGBColorSpace", .{});
    const c = objc.msg(?objc.Object, raw, "colorUsingColorSpace:", .{srgb}) orelse return error.BadSnapshot;
    const a: f32 = @floatCast(objc.msg(objc.CGFloat, c, "alphaComponent", .{}));
    const r: f32 = @floatCast(objc.msg(objc.CGFloat, c, "redComponent", .{}));
    const g: f32 = @floatCast(objc.msg(objc.CGFloat, c, "greenComponent", .{}));
    const b: f32 = @floatCast(objc.msg(objc.CGFloat, c, "blueComponent", .{}));
    return .{ .r = r * a + under.r * (1 - a), .g = g * a + under.g * (1 - a), .b = b * a + under.b * (1 - a) };
}

/// An app that sets no colour: a block painted in its own text colour
/// (`currentColor`), so the text's colour can be sampled.
const unstyled_app =
    \\<!doctype html><html><head></head><body>
    \\<div style="width:240px;height:160px;background:currentColor"></div><p>Synthetic seat map</p>
    \\<script>window.parent.postMessage({jsonrpc:"2.0",method:"ui/notifications/size-changed",params:{height:1}},"*");</script>
    \\</body></html>
;

const own_background_app =
    \\<!doctype html><html style="background:#fafafa;color:#111"><head></head><body>
    \\<div style="width:240px;height:160px;background:currentColor"></div>
    \\<script>window.parent.postMessage({jsonrpc:"2.0",method:"ui/notifications/size-changed",params:{height:1}},"*");</script>
    \\</body></html>
;

fn snapshotOf(r: *Rig, shot: *Shot) !void {
    const loaded = struct {
        fn f(rr: *Rig) bool {
            return rr.s.preferred_height != null;
        }
    }.f;
    if (!pumpUntil(5, r, loaded)) return error.AppNeverLoaded;
    nanoui.runFor(0.5);
    r.native.captureSnapshot(shot, Shot.take);
    if (!pumpUntil(3, shot, Shot.ready)) return error.NoSnapshot;
}

test "mcp app real: A2-4 an unstyled app's text reads at 4.5:1 in a real web view, in Codegraff Dark and Light" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const pool = nanoui.objc.Pool.push();
    defer pool.pop();
    for ([_]bool{ true, false }) |dark| {
        var r: Rig = undefined;
        try r.init(dark);
        defer r.deinit();
        try r.load(unstyled_app, .{});
        var shot: Shot = .{};
        defer shot.deinit();
        try snapshotOf(&r, &shot);
        // What the panel shows behind a transparent frame: the backdrop if
        // the host paints one there, else the panel itself.
        const k = theme.colors(dark);
        const under = r.s.backdrop() orelse k.background;
        const text = try pixel(shot.png.?, 0.15, 0.15, under);
        const back = try pixel(shot.png.?, 0.9, 0.9, under);
        const ratio = wcag(text, back);
        if (ratio < 4.5) std.debug.print("dark={} contrast {d:.2}\n", .{ dark, ratio });
        try testing.expect(ratio >= 4.5);
    }
}

test "mcp app real: A2-5 an app that paints its own background is left exactly as it drew itself" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const pool = nanoui.objc.Pool.push();
    defer pool.pop();
    var r: Rig = undefined;
    try r.init(true);
    defer r.deinit();
    try r.load(own_background_app, .{});
    var shot: Shot = .{};
    defer shot.deinit();
    try snapshotOf(&r, &shot);
    try testing.expect(r.s.backdrop() == null);
    const back = try pixel(shot.png.?, 0.9, 0.9, theme.colors(true).background);
    try testing.expectApproxEqAbs(@as(f32, 0xfa) / 255, back.r, 0.02);
}

// ── A4-2 A4-3: covered by an overlay ─────────────────────────────────────

/// Keeps `n` from its tool input; answers each host-context change with a
/// size of n + 1, so its state can be read after it was covered.
const stateful_app =
    \\<!doctype html><html><head></head><body style="background:#123456;color:#fff"><p>Seats</p><script>
    \\(function(){
    \\  var n = 0;
    \\  function send(o){ window.parent.postMessage(o, "*"); }
    \\  window.addEventListener("message", function(ev){
    \\    var d = ev.data || {};
    \\    if (d.id === 1 && d.result) { send({jsonrpc:"2.0",method:"ui/notifications/initialized"}); return; }
    \\    if (d.method === "ui/notifications/tool-input") { n = d.params.arguments.n; send({jsonrpc:"2.0",method:"ui/notifications/size-changed",params:{height:n}}); return; }
    \\    if (d.method === "ui/notifications/host-context-changed") { send({jsonrpc:"2.0",method:"ui/notifications/size-changed",params:{height:n + 1}}); }
    \\  });
    \\  send({jsonrpc:"2.0",id:1,method:"ui/initialize",params:{appCapabilities:{}}});
    \\})();
    \\</script></body></html>
;

test "mcp app real: A4-2 A4-3 a covered app shows a still image, takes no input, and comes back live with its state" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const pool = nanoui.objc.Pool.push();
    defer pool.pop();
    var r: Rig = undefined;
    try r.init(true);
    defer r.deinit();
    r.s.tool_input_json = try testing.allocator.dupe(u8, "{\"n\":41}");
    try r.load(stateful_app, .{});
    const got41 = struct {
        fn f(rr: *Rig) bool {
            return rr.s.preferred_height != null and rr.s.preferred_height.? == 41;
        }
    }.f;
    try testing.expect(pumpUntil(5, &r, got41));
    // Covered: hidden (no input reaches it) and a still image is taken.
    r.s.setCovered(true);
    try testing.expect(!r.native.visible);
    const snapped = struct {
        fn f(rr: *Rig) bool {
            return rr.s.snapshot_png != null;
        }
    }.f;
    try testing.expect(pumpUntil(3, &r, snapped));
    try testing.expectEqual(policy.Presentation.snapshot, policy.presentation(true, true, r.s.covered, r.s.snapshot_png != null));
    // Uncovered: the same live document, not reloaded.
    r.s.setCovered(false);
    try testing.expect(r.native.visible);
    try testing.expect(r.s.initialized);
    r.s.syncTheme(theme.colors(false));
    const got42 = struct {
        fn f(rr: *Rig) bool {
            return rr.s.preferred_height != null and rr.s.preferred_height.? == 42;
        }
    }.f;
    try testing.expect(pumpUntil(3, &r, got42));
}

// ── A6-6: a teardown the app answers through the shell ───────────────────

const teardown_app =
    \\<!doctype html><html><head></head><body><script>
    \\(function(){
    \\  function send(o){ window.parent.postMessage(o, "*"); }
    \\  // A made-up response to a request the host never sent: dropped.
    \\  send({jsonrpc:"2.0",id:4242,result:{forged:true}});
    \\  window.addEventListener("message", function(ev){
    \\    var d = ev.data || {};
    \\    if (d.id === 1 && d.result) { send({jsonrpc:"2.0",method:"ui/notifications/initialized"}); return; }
    \\    if (d.method === "ui/resource-teardown") send({jsonrpc:"2.0",id:d.id,result:{}});
    \\  });
    \\  send({jsonrpc:"2.0",id:1,method:"ui/initialize",params:{}});
    \\})();
    \\</script></body></html>
;

test "mcp app real: A6-6 B5-16 an app's teardown reply crosses the shell and ends the wait early; a forged reply never does" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    _ = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.openChat("chat-real", null);
    const b = try Browser.create(&a, "chat-real");
    const s = try mcp.Session.create(&a, "chat-real", .{ .server_name = "seatmap", .resource_uri = "ui://seatmap/board.html" }, null);
    b.mcp_app = s;
    try a.panels.tabs.append(a.panels.gpa, .{ .kind = .browser, .browser = b });
    a.panels.active = 0;
    a.panels.host_open = true;
    const Seen = struct {
        s: *mcp.Session,
        forged: bool = false,
        fn on(ctx: *anyopaque, raw: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (std.mem.indexOf(u8, raw, "4242") != null) self.forged = true;
            self.s.handleBridgeMessage(raw);
        }
        fn state(_: *anyopaque) void {}
    };
    var seen: Seen = .{ .s = s };
    const native = try Native.create(testing.allocator, .{ .ctx = &seen, .on_message = Seen.on, .on_state = Seen.state });
    s.native = native;
    const window = objc.msg(objc.Object, objc.alloc("NSWindow"), "initWithContentRect:styleMask:backing:defer:", .{
        objc.CGRect{ .size = .{ .width = 520, .height = 420 } }, @as(objc.NSUInteger, 0), @as(objc.NSUInteger, 2), objc.NO,
    });
    defer objc.release(window);
    native.mount(objc.msg(objc.Object, window, "contentView", .{}), .{ .x = 0, .y = 0, .w = 520, .h = 420 });
    const shell = try host.buildHostShellHtml(testing.allocator, teardown_app, .{});
    defer testing.allocator.free(shell);
    try native.loadShell(s.id, shell, host.buildShellCsp(), &.{});
    const inited = struct {
        fn f(ss: *mcp.Session) bool {
            return ss.initialized;
        }
    }.f;
    try testing.expect(pumpUntil(5, s, inited));
    try testing.expect(!seen.forged);
    const closed_at = a.nowMs();
    @import("app_panels.zig").closeTab(&a, 0);
    @import("app_subagents.zig").settleFrame(&a);
    // Waiting for the reply (STUB: nothing waits; stop before the
    // destroyed session is touched again).
    try testing.expectEqual(@as(usize, 1), mcp.tearingDownCount(&a));
    const done = struct {
        fn f(aa: *App) bool {
            mcp.tickTeardowns(aa, aa.nowMs());
            return mcp.tearingDownCount(aa) == 0;
        }
    }.f;
    try testing.expect(pumpUntil(2, &a, done));
    try testing.expect(a.nowMs() - closed_at < policy.teardown_timeout_ms);
}

// ── B3-7: the web view asks the host about the camera ────────────────────

test "mcp app real: B3-7 the app's web view asks the host before any camera or microphone capture" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    var r: Rig = undefined;
    try r.init(true);
    defer r.deinit();
    // Without this delegate method WebKit decides by itself.
    try testing.expect(objc.msg(objc.BOOL, r.native.delegate, "respondsToSelector:", .{objc.sel("webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:")}));
}

// ── Found by the breaker ─────────────────────────────────────────────────

test "mcp app real: X-4 a loaded app that is hidden or covered never keeps the loop busy" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const pool = nanoui.objc.Pool.push();
    defer pool.pop();
    var r: Rig = undefined;
    try r.init(true);
    defer r.deinit();
    try r.load(unstyled_app, .{});
    // As `loadShellIfReady` marks it, long enough ago that both scheduled
    // looks at its colours are due.
    r.s.loaded_into_native = true;
    r.s.loaded_at_ms = r.a.nowMs() - 5_000;
    try testing.expect(r.s.nextProbeAt() != null);
    const now: f64 = 1_000;
    // Hidden (another tab is active): nothing is due, so no frame is asked for.
    r.native.show(false);
    for (0..3) |_| {
        if (mcp.tick(&r.a, now)) |next| {
            if (next - now < 0.1) std.debug.print("hidden: next frame in {d:.4}s\n", .{next - now});
            try testing.expect(next - now >= 0.1);
        }
    }
    // Covered by a menu: the same.
    r.native.show(true);
    r.s.covered = true;
    for (0..3) |_| {
        if (mcp.tick(&r.a, now)) |next| {
            if (next - now < 0.1) std.debug.print("covered: next frame in {d:.4}s\n", .{next - now});
            try testing.expect(next - now >= 0.1);
        }
    }
    try testing.expectEqual(@as(u8, 0), r.s.probes);
    // On screen again: the look runs.
    r.s.covered = false;
    _ = mcp.tick(&r.a, now);
    try testing.expectEqual(@as(u8, 1), r.s.probes);
    const landed = struct {
        fn f(s: *mcp.Session) bool {
            return !s.probe_in_flight;
        }
    }.f;
    try testing.expect(pumpUntil(3, r.s, landed));
}
