//! Isolated macOS WKWebView host for SEP-1865 MCP Apps.
//! Keeps `browser_native.zig` strictly zero-IPC by isolating the
//! `HarnessNanoMcpAppDelegate` scheme & script handler in this module.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const host = @import("mcp_app_host.zig");
const policy = @import("mcp_app_policy.zig");

/// Where the answer to a permission request goes: called exactly once.
pub const PermissionReply = struct {
    ctx: *anyopaque,
    func: *const fn (*anyopaque, bool) void,
};

pub const Events = struct {
    ctx: *anyopaque,
    on_message: *const fn (*anyopaque, []const u8) void,
    on_state: *const fn (*anyopaque) void,
    /// A press or key in the app's own web view: the user gesture that
    /// `ui/open-link` and `ui/request-display-mode` need.
    on_gesture: ?*const fn (*anyopaque) void = null,
    /// The app's frame asks for the camera or the microphone (B3-7); none:
    /// refused.
    on_permission: ?*const fn (*anyopaque, policy.Permission, PermissionReply) void = null,
};

/// What a probe of the app's pixels found (A2), or null when it couldn't
/// look.
pub const ProbeFn = *const fn (ctx: *anyopaque, probe: ?policy.RootProbe) void;

/// What an app's pixels say about its root (A2): it paints its own
/// background when nearly all of the frame is opaque; its text colour is
/// the most common opaque colour (quantized), or the browser's black when
/// nothing opaque was drawn. `samples` are sRGB with alpha.
pub fn classifyPixels(samples: []const nanoui.ui.Color) policy.RootProbe {
    if (samples.len == 0) return policy.unstyled;
    var counts: [4096]u16 = @splat(0);
    var opaque_n: usize = 0;
    for (samples) |c| {
        if (c.a < 0.95) continue;
        opaque_n += 1;
        counts[bucket(c)] +|= 1;
    }
    if (opaque_n == 0) return policy.unstyled;
    var best: usize = 0;
    for (counts, 0..) |n, i| if (n > counts[best]) {
        best = i;
    };
    var sum: [3]f32 = .{ 0, 0, 0 };
    var n: f32 = 0;
    for (samples) |c| if (c.a >= 0.95 and bucket(c) == best) {
        sum[0] += c.r;
        sum[1] += c.g;
        sum[2] += c.b;
        n += 1;
    };
    const total: f32 = @floatFromInt(samples.len);
    const opaque_f: f32 = @floatFromInt(opaque_n);
    return .{
        .text = .{ .r = sum[0] / n, .g = sum[1] / n, .b = sum[2] / n },
        .background_opaque = opaque_f / total >= 0.9,
    };
}

fn bucket(c: nanoui.ui.Color) usize {
    const q = struct {
        fn f(v: f32) usize {
            return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 15));
        }
    }.f;
    return q(c.r) * 256 + q(c.g) * 16 + q(c.b);
}

test "an app's pixels: a transparent page with black text is unstyled; a painted page is its own" {
    const t = std.testing;
    const C = nanoui.ui.Color;
    var px: [100]C = undefined;
    for (&px, 0..) |*p, i| p.* = if (i < 12) C.black else C.transparent;
    const unstyled = classifyPixels(&px);
    try t.expect(!unstyled.background_opaque);
    try t.expectApproxEqAbs(@as(f32, 0), unstyled.text.r, 0.01);
    for (&px, 0..) |*p, i| p.* = if (i < 8) C.hex(0x111111) else C.hex(0xfafafa);
    const painted = classifyPixels(&px);
    try t.expect(painted.background_opaque);
    for (&px) |*p| p.* = C.transparent;
    try t.expectEqual(policy.unstyled, classifyPixels(&px));
    try t.expectEqual(policy.unstyled, classifyPixels(&.{}));
}

/// Whether the app's web view may load `address` (`decide`). The main frame
/// is the shell at exactly `host_url`; a subframe is the app's own `srcdoc`
/// document, a blank one, or an `https://` page on an origin the server
/// declared in `frameDomains`. The shell removes the app frame if it ever
/// loads a second document (`host/frame-navigated`), so a declared origin
/// only ever fills a frame nested inside the app.
pub fn navigationAllowed(main: bool, address: []const u8, host_url: ?[]const u8, frame_domains: []const []const u8) bool {
    if (main) {
        const expected = host_url orelse return false;
        return std.mem.eql(u8, address, expected);
    }
    if (std.mem.eql(u8, address, "about:srcdoc") or std.mem.eql(u8, address, "about:blank")) return true;
    if (!std.mem.startsWith(u8, address, "https://")) return false;
    for (frame_domains) |origin| {
        if (host.urlMatchesOrigin(address, origin)) return true;
    }
    return false;
}

test "the app's web view loads only its shell, its own document and declared https frames" {
    const t = std.testing;
    const shell = "mcp-app://host/7";
    const domains = [_][]const u8{"https://embed.example.com"};
    try t.expect(navigationAllowed(true, shell, shell, &domains));
    try t.expect(!navigationAllowed(true, "mcp-app://host/8", shell, &domains));
    try t.expect(!navigationAllowed(true, shell, null, &domains));
    try t.expect(!navigationAllowed(true, "https://embed.example.com/", shell, &domains));
    try t.expect(navigationAllowed(false, "about:srcdoc", shell, &domains));
    try t.expect(navigationAllowed(false, "about:blank", shell, &domains));
    try t.expect(navigationAllowed(false, "https://embed.example.com/player?id=1", shell, &domains));
    try t.expect(!navigationAllowed(false, "https://embed.example.com.evil.test/", shell, &domains));
    try t.expect(!navigationAllowed(false, "http://embed.example.com/", shell, &domains));
    try t.expect(!navigationAllowed(false, "data:text/html,<p>x", shell, &domains));
    try t.expect(!navigationAllowed(false, "javascript:alert(1)", shell, &domains));
    try t.expect(!navigationAllowed(false, "https://other.example.com/", shell, &domains));
}

/// A still image of the app (`captureSnapshot`), as PNG bytes.
pub const SnapshotFn = *const fn (ctx: *anyopaque, png: []const u8) void;

pub const McpAppNative = if (builtin.os.tag != .macos)
    struct {
        loading: bool = false,
        visible: bool = false,
        zoom: f64 = 1.0,
        error_len: usize = 0,
        error_text: [512]u8 = undefined,

        pub fn create(_: std.mem.Allocator, _: Events) !*@This() {
            return error.UnsupportedPlatform;
        }
        pub fn destroy(_: *@This()) void {}
        pub fn loadShell(_: *@This(), _: u64, _: []const u8, _: []const u8, _: []const []const u8) !void {}
        pub fn deliver(_: *@This(), _: []const u8) void {}
        pub fn mount(_: *@This(), _: anytype, _: nanoui.ui.Rect) void {}
        pub fn show(_: *@This(), _: bool) void {}
        pub fn setZoom(_: *@This(), _: f64) void {}
        pub fn setDark(_: *@This(), _: bool) void {}
        pub fn reload(_: *@This()) void {}
        pub fn captureSnapshot(_: *@This(), _: *anyopaque, _: SnapshotFn) void {}
        pub fn probeColors(_: *@This(), _: *anyopaque, _: ProbeFn) void {}
    }
else
    MacOsMcpAppNative;

const objc = nanoui.objc;
extern "c" var NSAppearanceNameAqua: objc.Object;
extern "c" var NSAppearanceNameDarkAqua: objc.Object;
extern "c" fn _Block_copy(block: *const anyopaque) ?*anyopaque;
extern "c" fn _Block_release(block: *const anyopaque) void;

/// Outlives the web view while a snapshot is in flight, so a late callback
/// after `destroy` does nothing.
const SnapshotGuard = struct {
    active: bool = true,
    refs: usize = 1,

    fn release(g: *SnapshotGuard, gpa: std.mem.Allocator) void {
        g.refs -= 1;
        if (g.refs == 0) gpa.destroy(g);
    }
};

const SnapshotJob = struct {
    gpa: std.mem.Allocator,
    guard: *SnapshotGuard,
    ctx: *anyopaque,
    cb: union(enum) { png: SnapshotFn, probe: ProbeFn },
};

const MacOsMcpAppNative = struct {
    gpa: std.mem.Allocator,
    view: objc.Object,
    delegate: objc.Object,
    events: Events,
    host_url: ?[]u8 = null,
    shell_html: ?[]u8 = null,
    shell_csp: ?[]u8 = null,
    frame_domains: [][]u8 = &.{},
    loading: bool = false,
    visible: bool = false,
    attached: bool = false,
    zoom: f64 = 1.0,
    /// The appearance the web view was given (`setDark`), null before.
    dark: ?bool = null,
    error_text: [512]u8 = undefined,
    error_len: usize = 0,
    rect: ?nanoui.ui.Rect = null,
    snapshot_guard: *SnapshotGuard,

    pub const min_zoom: f64 = 0.25;
    pub const max_zoom: f64 = 4.0;
    const handler_name = "mcpApp";
    const scheme_name = "mcp-app";

    pub fn create(gpa: std.mem.Allocator, events: Events) !*MacOsMcpAppNative {
        const pool = objc.Pool.push();
        defer pool.pop();

        const self = try gpa.create(MacOsMcpAppNative);
        errdefer gpa.destroy(self);
        const guard = try gpa.create(SnapshotGuard);
        errdefer gpa.destroy(guard);
        guard.* = .{};

        const cls = objc.defineClass(.{
            .name = "HarnessNanoMcpAppDelegate",
            .protocols = &.{ "WKNavigationDelegate", "WKUIDelegate", "WKURLSchemeHandler", "WKScriptMessageHandler" },
            .methods = &.{
                .{ .name = "webView:decidePolicyForNavigationAction:decisionHandler:", .imp = &decide, .types = "v@:@@@?" },
                .{ .name = "webView:createWebViewWithConfiguration:forNavigationAction:windowFeatures:", .imp = &createPopup, .types = "@@:@@@@" },
                .{ .name = "webView:didStartProvisionalNavigation:", .imp = &started, .types = "v@:@@" },
                .{ .name = "webView:didFinishNavigation:", .imp = &finished, .types = "v@:@@" },
                .{ .name = "webView:didFailNavigation:withError:", .imp = &failed, .types = "v@:@@@" },
                .{ .name = "webView:didFailProvisionalNavigation:withError:", .imp = &failed, .types = "v@:@@@" },
                .{ .name = "webView:startURLSchemeTask:", .imp = &schemeStart, .types = "v@:@@" },
                .{ .name = "webView:stopURLSchemeTask:", .imp = &schemeStop, .types = "v@:@@" },
                .{ .name = "userContentController:didReceiveScriptMessage:", .imp = &didReceiveScriptMessage, .types = "v@:@@" },
                // Camera and microphone: the host decides each request
                // (B3-7), never WebKit on its own (macOS 12+).
                .{ .name = "webView:requestMediaCapturePermissionForOrigin:initiatedByFrame:type:decisionHandler:", .imp = &requestMediaCapture, .types = "v@:@@@q@?" },
            },
        });
        const delegate = objc.msg(objc.Object, cls, "new", .{});
        errdefer objc.release(delegate);

        const config = objc.new("WKWebViewConfiguration");
        defer objc.release(config);

        const store = objc.msg(objc.Object, objc.class("WKWebsiteDataStore"), "nonPersistentDataStore", .{});
        objc.msg(void, config, "setWebsiteDataStore:", .{store});
        objc.msg(void, config, "setURLSchemeHandler:forURLScheme:", .{ delegate, objc.nsString(scheme_name) });

        const ucc = objc.msg(objc.Object, config, "userContentController", .{});
        objc.msg(void, ucc, "addScriptMessageHandler:name:", .{ delegate, objc.nsString(handler_name) });

        // A WKWebView that notes presses and keys in it, the gesture an app
        // needs before it may open a link or change the panel's size.
        const view_cls = objc.defineClass(.{
            .name = "HarnessNanoMcpAppWebView",
            .superclass = "WKWebView",
            .methods = &.{
                .{ .name = "mouseDown:", .imp = &viewMouseDown, .types = "v@:@" },
                .{ .name = "keyDown:", .imp = &viewKeyDown, .types = "v@:@" },
            },
        });
        const view = objc.msg(objc.Object, objc.msg(objc.Object, view_cls, "alloc", .{}), "initWithFrame:configuration:", .{ objc.CGRect{}, config });
        // No white slab: until the app paints, the panel's own background shows.
        objc.msg(void, view, "setValue:forKey:", .{ objc.msg(objc.Object, objc.class("NSNumber"), "numberWithBool:", .{objc.NO}), objc.nsString("drawsBackground") });
        if (objc.msg(objc.BOOL, view, "respondsToSelector:", .{objc.sel("setUnderPageBackgroundColor:")})) {
            objc.msg(void, view, "setUnderPageBackgroundColor:", .{objc.msg(objc.Object, objc.class("NSColor"), "clearColor", .{})});
        }
        self.* = .{
            .gpa = gpa,
            .view = view,
            .delegate = delegate,
            .events = events,
            .snapshot_guard = guard,
        };
        objc.setZig(delegate, self);
        objc.setZig(view, self);
        objc.msg(void, view, "setNavigationDelegate:", .{delegate});
        objc.msg(void, view, "setUIDelegate:", .{delegate});
        objc.msg(void, view, "setAllowsBackForwardNavigationGestures:", .{objc.NO});
        objc.msg(void, view, "setHidden:", .{objc.YES});
        return self;
    }

    pub fn destroy(s: *MacOsMcpAppNative) void {
        const pool = objc.Pool.push();
        defer pool.pop();

        // Break WKUserContentController's strong retain on delegate and ignore late callbacks.
        s.snapshot_guard.active = false;
        s.snapshot_guard.release(s.gpa);
        objc.setZig(s.delegate, null);
        objc.setZig(s.view, null);
        const cfg = objc.msg(objc.Object, s.view, "configuration", .{});
        const ucc = objc.msg(objc.Object, cfg, "userContentController", .{});
        objc.msg(void, ucc, "removeScriptMessageHandlerForName:", .{objc.nsString(handler_name)});
        objc.msg(void, s.view, "setNavigationDelegate:", .{@as(?objc.Object, null)});
        objc.msg(void, s.view, "setUIDelegate:", .{@as(?objc.Object, null)});
        objc.msg(void, s.view, "stopLoading", .{});
        objc.msg(void, s.view, "removeFromSuperview", .{});
        objc.release(s.view);
        objc.release(s.delegate);
        s.freeShellBuffers();
        s.gpa.destroy(s);
    }

    fn freeShellBuffers(s: *MacOsMcpAppNative) void {
        if (s.host_url) |u| s.gpa.free(u);
        if (s.shell_html) |h| s.gpa.free(h);
        if (s.shell_csp) |c| s.gpa.free(c);
        for (s.frame_domains) |d| s.gpa.free(d);
        if (s.frame_domains.len > 0) s.gpa.free(s.frame_domains);
        s.host_url = null;
        s.shell_html = null;
        s.shell_csp = null;
        s.frame_domains = &.{};
    }

    pub fn loadShell(
        s: *MacOsMcpAppNative,
        session_id: u64,
        shell_html: []const u8,
        shell_csp: []const u8,
        frame_domains: []const []const u8,
    ) !void {
        const pool = objc.Pool.push();
        defer pool.pop();

        const next_url = try std.fmt.allocPrint(s.gpa, "mcp-app://host/{d}", .{session_id});
        errdefer s.gpa.free(next_url);
        const next_html = try s.gpa.dupe(u8, shell_html);
        errdefer s.gpa.free(next_html);
        const next_csp = try s.gpa.dupe(u8, shell_csp);
        errdefer s.gpa.free(next_csp);

        var next_frames: std.ArrayList([]u8) = .empty;
        errdefer {
            for (next_frames.items) |d| s.gpa.free(d);
            next_frames.deinit(s.gpa);
        }
        for (frame_domains) |raw| {
            const clean = std.mem.trim(u8, raw, " \t\r\n");
            if (!host.validateCspOrigin(clean)) continue;
            try next_frames.append(s.gpa, try s.gpa.dupe(u8, clean));
        }
        const owned_frames = try next_frames.toOwnedSlice(s.gpa);

        s.freeShellBuffers();
        s.host_url = next_url;
        s.shell_html = next_html;
        s.shell_csp = next_csp;
        s.frame_domains = owned_frames;
        s.error_len = 0;

        const ns_url = objc.msg(?objc.Object, objc.class("NSURL"), "URLWithString:", .{objc.nsString(next_url)}) orelse return error.InvalidUrl;
        const req = objc.msg(objc.Object, objc.class("NSURLRequest"), "requestWithURL:", .{ns_url});
        _ = objc.msg(?objc.Object, s.view, "loadRequest:", .{req});
    }

    /// Delivers one JSON-RPC message safely across ObjC/JS using base64 + UTF-8 `TextDecoder`.
    pub fn deliver(s: *MacOsMcpAppNative, json_msg: []const u8) void {
        if (json_msg.len == 0) return;
        const pool = objc.Pool.push();
        defer pool.pop();

        const b64_len = std.base64.standard.Encoder.calcSize(json_msg.len);
        const prefix = "window.__mcpHostDeliver&&window.__mcpHostDeliver('";
        const suffix = "');";
        const full = s.gpa.alloc(u8, prefix.len + b64_len + suffix.len) catch return;
        defer s.gpa.free(full);

        @memcpy(full[0..prefix.len], prefix);
        _ = std.base64.standard.Encoder.encode(full[prefix.len .. prefix.len + b64_len], json_msg);
        @memcpy(full[prefix.len + b64_len ..], suffix);

        objc.msg(void, s.view, "evaluateJavaScript:completionHandler:", .{ objc.nsString(full), @as(?*anyopaque, null) });
    }

    pub fn mount(s: *MacOsMcpAppNative, parent: objc.Object, rect: nanoui.ui.Rect) void {
        if (!s.attached) {
            objc.msg(void, parent, "addSubview:", .{s.view});
            s.attached = true;
        }
        if (s.rect == null or !std.meta.eql(s.rect.?, rect)) {
            const bounds = objc.msg(objc.CGRect, parent, "bounds", .{});
            const flipped = objc.msg(objc.BOOL, parent, "isFlipped", .{});
            objc.msg(void, s.view, "setFrame:", .{objc.CGRect{
                .origin = .{ .x = rect.x, .y = if (flipped) rect.y else bounds.size.height - rect.y - rect.h },
                .size = .{ .width = rect.w, .height = rect.h },
            }});
            s.rect = rect;
        }
        s.show(true);
    }

    pub fn show(s: *MacOsMcpAppNative, visible: bool) void {
        if (s.visible == visible) return;
        objc.msg(void, s.view, "setHidden:", .{if (visible) objc.NO else objc.YES});
        s.visible = visible;
    }

    pub fn setZoom(s: *MacOsMcpAppNative, factor: f64) void {
        const clamped = std.math.clamp(factor, min_zoom, max_zoom);
        s.zoom = clamped;
        objc.msg(void, s.view, "setPageZoom:", .{@as(objc.CGFloat, clamped)});
    }

    /// The web view's appearance is the host theme's, not the system's, so
    /// an app's `prefers-color-scheme` and `color-scheme: light dark` agree
    /// with `hostContext.theme` instead of drawing a light app in a dark
    /// panel (or the reverse) when macOS and CodeGraff differ.
    pub fn setDark(s: *MacOsMcpAppNative, dark: bool) void {
        if (s.dark == dark) return;
        s.dark = dark;
        const pool = objc.Pool.push();
        defer pool.pop();
        const name = if (dark) NSAppearanceNameDarkAqua else NSAppearanceNameAqua;
        const appearance = objc.msg(objc.Object, objc.class("NSAppearance"), "appearanceNamed:", .{name});
        objc.msg(void, s.view, "setAppearance:", .{appearance});
    }

    /// A still image of the app's web view, PNG, to show while something
    /// covers the panel (A4). Asynchronous; nothing after `destroy`.
    pub fn captureSnapshot(s: *MacOsMcpAppNative, ctx: *anyopaque, cb: SnapshotFn) void {
        s.snapshot(ctx, .{ .png = cb }, null);
    }

    /// What the app paints, read from its pixels (A2): no script runs in
    /// the app's frame, so there is nothing an app could see or call. A
    /// small snapshot, sampled (`classifyPixels`).
    pub fn probeColors(s: *MacOsMcpAppNative, ctx: *anyopaque, cb: ProbeFn) void {
        s.snapshot(ctx, .{ .probe = cb }, probe_width);
    }

    /// Points wide of the probe's snapshot.
    const probe_width: f64 = 96;

    fn snapshot(s: *MacOsMcpAppNative, ctx: *anyopaque, cb: @FieldType(SnapshotJob, "cb"), width: ?f64) void {
        const pool = objc.Pool.push();
        defer pool.pop();
        const job = s.gpa.create(SnapshotJob) catch return failJob(ctx, cb);
        s.snapshot_guard.refs += 1;
        job.* = .{ .gpa = s.gpa, .guard = s.snapshot_guard, .ctx = ctx, .cb = cb };
        const config: ?objc.Object = if (width) |w| blk: {
            const c = objc.new("WKSnapshotConfiguration");
            objc.msg(void, c, "setSnapshotWidth:", .{objc.msg(objc.Object, objc.class("NSNumber"), "numberWithDouble:", .{w})});
            break :blk c;
        } else null;
        defer if (config) |c| objc.release(c);
        var block = objc.Block(SnapshotJob, &.{ ?objc.Object, ?objc.Object }).init(job, onSnapshot);
        objc.msg(void, s.view, "takeSnapshotWithConfiguration:completionHandler:", .{ config, &block });
    }

    pub fn reload(s: *MacOsMcpAppNative) void {
        if (s.host_url) |u| {
            const pool = objc.Pool.push();
            defer pool.pop();
            const ns_url = objc.msg(?objc.Object, objc.class("NSURL"), "URLWithString:", .{objc.nsString(u)}) orelse return;
            const req = objc.msg(objc.Object, objc.class("NSURLRequest"), "requestWithURL:", .{ns_url});
            _ = objc.msg(?objc.Object, s.view, "loadRequest:", .{req});
        }
    }

    fn frameDomainRefs(s: *const MacOsMcpAppNative, buf: [][]const u8) []const []const u8 {
        const n = @min(buf.len, s.frame_domains.len);
        for (s.frame_domains[0..n], 0..) |d, i| buf[i] = d;
        return buf[0..n];
    }

    fn notifyState(s: *MacOsMcpAppNative) void {
        s.events.on_state(s.events.ctx);
    }
};

const Decision = extern struct {
    isa: ?*anyopaque,
    flags: i32,
    reserved: i32,
    invoke: *const fn (*const Decision, isize) callconv(.c) void,
};

fn decide(delegate: objc.Object, _: objc.SEL, _: objc.Object, action: objc.Object, handler: *const Decision) callconv(.c) void {
    const s = objc.getZig(MacOsMcpAppNative, delegate) orelse return handler.invoke(handler, 0);
    const pool = objc.Pool.push();
    defer pool.pop();
    const request = objc.msg(objc.Object, action, "request", .{});
    const url = objc.msg(?objc.Object, request, "URL", .{}) orelse return handler.invoke(handler, 0);
    const address = objc.fromNSString(objc.msg(?objc.Object, url, "absoluteString", .{}));
    const frame = objc.msg(?objc.Object, action, "targetFrame", .{});
    const main = if (frame) |f| objc.msg(objc.BOOL, f, "isMainFrame", .{}) else true;
    var refs: [32][]const u8 = undefined;
    const allowed = navigationAllowed(main, address, s.host_url, s.frameDomainRefs(&refs));
    handler.invoke(handler, if (allowed) 1 else 0);
}

fn noteGesture(view: objc.Object) void {
    const s = objc.getZig(MacOsMcpAppNative, view) orelse return;
    if (s.events.on_gesture) |f| f(s.events.ctx);
}

fn viewMouseDown(self_obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    noteGesture(self_obj);
    objc.msgSuper(void, self_obj, objc.class("WKWebView"), "mouseDown:", .{event});
}

fn viewKeyDown(self_obj: objc.Object, _: objc.SEL, event: objc.Object) callconv(.c) void {
    noteGesture(self_obj);
    objc.msgSuper(void, self_obj, objc.class("WKWebView"), "keyDown:", .{event});
}

fn createPopup(_: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, _: objc.Object, _: objc.Object) callconv(.c) ?objc.Object {
    return null;
}

fn started(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: ?objc.Object) callconv(.c) void {
    const s = objc.getZig(MacOsMcpAppNative, delegate) orelse return;
    s.loading = true;
    s.error_len = 0;
    s.notifyState();
}

fn finished(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: ?objc.Object) callconv(.c) void {
    const s = objc.getZig(MacOsMcpAppNative, delegate) orelse return;
    s.loading = false;
    s.notifyState();
}

fn failed(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: ?objc.Object, err: objc.Object) callconv(.c) void {
    const s = objc.getZig(MacOsMcpAppNative, delegate) orelse return;
    const pool = objc.Pool.push();
    defer pool.pop();
    const text = objc.fromNSString(objc.msg(?objc.Object, err, "localizedDescription", .{}));
    s.error_len = @min(text.len, s.error_text.len);
    @memcpy(s.error_text[0..s.error_len], text[0..s.error_len]);
    s.loading = false;
    s.notifyState();
}

fn schemeStart(delegate: objc.Object, _: objc.SEL, _: objc.Object, task: objc.Object) callconv(.c) void {
    const s = objc.getZig(MacOsMcpAppNative, delegate) orelse return schemeFail(task);
    const pool = objc.Pool.push();
    defer pool.pop();
    const request = objc.msg(objc.Object, task, "request", .{});
    const url = objc.msg(?objc.Object, request, "URL", .{}) orelse return schemeFail(task);
    const address = objc.fromNSString(objc.msg(?objc.Object, url, "absoluteString", .{}));
    const expected = s.host_url orelse return schemeFail(task);
    if (!std.mem.eql(u8, address, expected)) return schemeFail(task);
    const body = s.shell_html orelse return schemeFail(task);
    const csp_val = s.shell_csp orelse host.buildShellCsp();

    const keys = [_]objc.Object{
        objc.nsString("Content-Type"),
        objc.nsString("Content-Security-Policy"),
        objc.nsString("Cache-Control"),
    };
    const values = [_]objc.Object{
        objc.nsString("text/html; charset=utf-8"),
        objc.nsString(csp_val),
        objc.nsString("no-store"),
    };
    const headers = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionaryWithObjects:forKeys:count:", .{ &values, &keys, @as(objc.NSUInteger, keys.len) });
    const response = objc.msg(objc.Object, objc.alloc("NSHTTPURLResponse"), "initWithURL:statusCode:HTTPVersion:headerFields:", .{ url, @as(objc.NSInteger, 200), objc.nsString("HTTP/1.1"), headers });
    defer objc.release(response);
    objc.msg(void, task, "didReceiveResponse:", .{response});
    const data = objc.msg(objc.Object, objc.class("NSData"), "dataWithBytes:length:", .{ body.ptr, @as(objc.NSUInteger, body.len) });
    objc.msg(void, task, "didReceiveData:", .{data});
    objc.msg(void, task, "didFinish", .{});
}

fn schemeFail(task: objc.Object) void {
    const err = objc.msg(objc.Object, objc.class("NSError"), "errorWithDomain:code:userInfo:", .{ objc.nsString("HarnessNanoMcpApp"), @as(objc.NSInteger, 1), @as(?objc.Object, null) });
    objc.msg(void, task, "didFailWithError:", .{err});
}

fn schemeStop(_: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object) callconv(.c) void {}

fn didReceiveScriptMessage(delegate: objc.Object, _: objc.SEL, _: objc.Object, message: objc.Object) callconv(.c) void {
    const s = objc.getZig(MacOsMcpAppNative, delegate) orelse return;
    const pool = objc.Pool.push();
    defer pool.pop();

    const frame = objc.msg(?objc.Object, message, "frameInfo", .{}) orelse return;
    if (!objc.msg(objc.BOOL, frame, "isMainFrame", .{})) return;
    const req = objc.msg(?objc.Object, frame, "request", .{}) orelse return;
    const url = objc.msg(?objc.Object, req, "URL", .{}) orelse return;
    const addr = objc.fromNSString(objc.msg(?objc.Object, url, "absoluteString", .{}));
    const expected = s.host_url orelse return;
    if (!std.mem.eql(u8, addr, expected)) return;

    const body = objc.msg(?objc.Object, message, "body", .{}) orelse return;
    if (!objc.msg(objc.BOOL, body, "isKindOfClass:", .{objc.class("NSString")})) return;
    const text = objc.fromNSString(body);
    if (text.len == 0 or text.len > host.max_bridge_message_bytes) return;
    s.events.on_message(s.events.ctx, text);
}

fn failJob(ctx: *anyopaque, cb: @FieldType(SnapshotJob, "cb")) void {
    switch (cb) {
        .png => {},
        .probe => |f| f(ctx, null),
    }
}

fn onSnapshot(job: *SnapshotJob, maybe_img: ?objc.Object, _: ?objc.Object) void {
    const gpa = job.gpa;
    const guard = job.guard;
    const ctx = job.ctx;
    const cb = job.cb;
    gpa.destroy(job);
    defer guard.release(gpa);
    if (!guard.active) return;
    const pool = objc.Pool.push();
    defer pool.pop();
    const rep = blk: {
        const img = maybe_img orelse break :blk null;
        const tiff = objc.msg(?objc.Object, img, "TIFFRepresentation", .{}) orelse break :blk null;
        break :blk objc.msg(?objc.Object, objc.class("NSBitmapImageRep"), "imageRepWithData:", .{tiff});
    } orelse return failJob(ctx, cb);
    switch (cb) {
        .png => |f| {
            const props = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionary", .{});
            // NSBitmapImageFileTypePNG = 4
            const data = objc.msg(?objc.Object, rep, "representationUsingType:properties:", .{ @as(objc.NSUInteger, 4), props }) orelse return;
            const len = objc.msg(objc.NSUInteger, data, "length", .{});
            if (len == 0) return;
            const ptr = objc.msg(?[*]const u8, data, "bytes", .{}) orelse return;
            f(ctx, ptr[0..len]);
        },
        .probe => |f| f(ctx, probeRep(gpa, rep)),
    }
}

/// At most this many samples a side.
const probe_grid: usize = 48;

fn probeRep(gpa: std.mem.Allocator, rep: objc.Object) ?policy.RootProbe {
    const w: usize = @intCast(@max(0, objc.msg(objc.NSInteger, rep, "pixelsWide", .{})));
    const h: usize = @intCast(@max(0, objc.msg(objc.NSInteger, rep, "pixelsHigh", .{})));
    if (w == 0 or h == 0) return null;
    const step_x = @max(1, w / probe_grid);
    const step_y = @max(1, h / probe_grid);
    var samples: std.ArrayList(nanoui.ui.Color) = .empty;
    defer samples.deinit(gpa);
    const srgb = objc.msg(objc.Object, objc.class("NSColorSpace"), "sRGBColorSpace", .{});
    var y: usize = step_y / 2;
    while (y < h) : (y += step_y) {
        var x: usize = step_x / 2;
        while (x < w) : (x += step_x) {
            const raw = objc.msg(?objc.Object, rep, "colorAtX:y:", .{ @as(objc.NSInteger, @intCast(x)), @as(objc.NSInteger, @intCast(y)) }) orelse continue;
            const c = objc.msg(?objc.Object, raw, "colorUsingColorSpace:", .{srgb}) orelse continue;
            samples.append(gpa, .{
                .r = @floatCast(objc.msg(objc.CGFloat, c, "redComponent", .{})),
                .g = @floatCast(objc.msg(objc.CGFloat, c, "greenComponent", .{})),
                .b = @floatCast(objc.msg(objc.CGFloat, c, "blueComponent", .{})),
                .a = @floatCast(objc.msg(objc.CGFloat, c, "alphaComponent", .{})),
            }) catch return null;
        }
    }
    return classifyPixels(samples.items);
}

/// `WKPermissionDecision`'s block.
const DecisionBlock = extern struct {
    isa: ?*anyopaque,
    flags: i32,
    reserved: i32,
    invoke: *const fn (*const DecisionBlock, isize) callconv(.c) void,
};

/// A camera or microphone request waiting for the person, holding WebKit's
/// copied decision block until it is answered (exactly once).
const Capture = struct {
    gpa: std.mem.Allocator,
    block: *const DecisionBlock,
    events: Events,
    steps: [2]?policy.Permission,
    at: usize = 0,

    fn ask(c: *Capture) void {
        const p = c.steps[c.at] orelse return c.finish(true);
        const f = c.events.on_permission orelse return c.finish(false);
        f(c.events.ctx, p, .{ .ctx = c, .func = answered });
    }

    fn answered(ctx: *anyopaque, granted: bool) void {
        const c: *Capture = @ptrCast(@alignCast(ctx));
        if (!granted) return c.finish(false);
        c.at += 1;
        if (c.at < c.steps.len and c.steps[c.at] != null) return c.ask();
        c.finish(true);
    }

    fn finish(c: *Capture, granted: bool) void {
        // WKPermissionDecisionGrant = 1, WKPermissionDecisionDeny = 2.
        c.block.invoke(c.block, if (granted) 1 else 2);
        _Block_release(c.block);
        c.gpa.destroy(c);
    }
};

/// Whether this app's bundle says why it uses `key`'s device: without the
/// usage description, macOS ends the process that captures, so nothing is
/// granted.
fn usageDescribed(key: []const u8) bool {
    const bundle = objc.msg(?objc.Object, objc.class("NSBundle"), "mainBundle", .{}) orelse return false;
    const value = objc.msg(?objc.Object, bundle, "objectForInfoDictionaryKey:", .{objc.nsString(key)}) orelse return false;
    return objc.msg(objc.BOOL, value, "isKindOfClass:", .{objc.class("NSString")}) and objc.msg(objc.NSUInteger, value, "length", .{}) > 0;
}

fn requestMediaCapture(delegate: objc.Object, _: objc.SEL, _: objc.Object, _: objc.Object, frame: objc.Object, kind: objc.NSInteger, handler: *const DecisionBlock) callconv(.c) void {
    const deny = struct {
        fn f(h: *const DecisionBlock) void {
            h.invoke(h, 2);
        }
    }.f;
    const s = objc.getZig(MacOsMcpAppNative, delegate) orelse return deny(handler);
    const pool = objc.Pool.push();
    defer pool.pop();
    // Only the app's own frame may ask; the shell never does.
    if (objc.msg(objc.BOOL, frame, "isMainFrame", .{})) return deny(handler);
    // WKMediaCaptureType: camera 0, microphone 1, both 2.
    const steps: [2]?policy.Permission = switch (kind) {
        0 => .{ .camera, null },
        1 => .{ .microphone, null },
        2 => .{ .camera, .microphone },
        else => return deny(handler),
    };
    for (steps) |step| if (step) |p| {
        const key = if (p == .camera) "NSCameraUsageDescription" else "NSMicrophoneUsageDescription";
        if (!usageDescribed(key)) return deny(handler);
    };
    if (s.events.on_permission == null) return deny(handler);
    const copied = _Block_copy(handler) orelse return deny(handler);
    const c = s.gpa.create(Capture) catch {
        _Block_release(copied);
        return deny(handler);
    };
    c.* = .{ .gpa = s.gpa, .block = @ptrCast(@alignCast(copied)), .events = s.events, .steps = steps };
    c.ask();
}
