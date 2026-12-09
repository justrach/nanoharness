//! A real MCP app's session (docs/test-plans/mcp-apps-real-apps.md): the
//! domains it declares wait for the person, its permissions are asked for,
//! it is told its container and offered only the modes it has, and a
//! closed app gets a bounded time to answer its teardown. Synthetic data:
//! a made-up "seatmap" server, no network, no WebKit.
const std = @import("std");
const json = std.json;
const testing = std.testing;

const App = @import("app.zig").App;
const Browser = @import("app_browser.zig").Browser;
const host = @import("mcp_app_host.zig");
const policy = @import("mcp_app_policy.zig");
const mcp = @import("app_mcp_apps.zig");

const Capture = struct {
    msgs: std.ArrayList([]u8) = .empty,

    fn record(ctx: *anyopaque, raw: []const u8) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        const copy = testing.allocator.dupe(u8, raw) catch return;
        self.msgs.append(testing.allocator, copy) catch testing.allocator.free(copy);
    }

    fn last(self: *const @This()) []const u8 {
        return if (self.msgs.items.len > 0) self.msgs.items[self.msgs.items.len - 1] else "";
    }

    fn count(self: *const @This(), needle: []const u8) usize {
        var n: usize = 0;
        for (self.msgs.items) |m| if (std.mem.indexOf(u8, m, needle) != null) {
            n += 1;
        };
        return n;
    }

    fn deinit(self: *@This()) void {
        for (self.msgs.items) |m| testing.allocator.free(m);
        self.msgs.deinit(testing.allocator);
    }
};

const server_key = "0123456789abcdef0123456789abcdef";

/// A reply declaring a CDN, an API and a loopback origin the engine of an
/// older build might still pass on.
const reply_with_domains =
    \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app",
    \\ "csp":{"resourceDomains":["https://cdn.synthetic.example","http://localhost:3000"],"connectDomains":["https://api.synthetic.example","http://127.0.0.1:4100"]},
    \\ "allowedAppTools":["list_seats","reserve_seat"],"readOnlyAppTools":["list_seats"],"appSessionId":"sess-1",
    \\ "serverKey":"0123456789abcdef0123456789abcdef","toolInput":{"row":"C"},"toolResult":{"content":[]}}
;

const reply_plain =
    \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{},
    \\ "allowedAppTools":["list_seats"],"readOnlyAppTools":["list_seats"],"appSessionId":"sess-1",
    \\ "serverKey":"0123456789abcdef0123456789abcdef","toolInput":{"row":"C"},"toolResult":{"content":[]}}
;

fn apply(s: *mcp.Session, text: []const u8) !void {
    const v = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
    defer v.deinit();
    try s.applyResourceResponse(v.value);
}

const spec: mcp.LaunchSpec = .{
    .server_name = "seatmap",
    .resource_uri = "ui://seatmap/board.html",
    .tool_name = "list_seats",
    .title = "Seat map",
    .chat_id = "chat-1",
    .tool_call_id = "call-1",
};

/// The Seatmap app on screen: its tab is the open side panel's active one,
/// in the selected chat, opened from tool row `call-1`.
const Fx = struct {
    a: App,
    s: *mcp.Session,
    cap: Capture,

    fn init(f: *Fx) !void {
        f.a = .init(testing.allocator, testing.io, 1);
        f.a.openChat("chat-1", null);
        const b = try Browser.create(&f.a, "chat-1");
        f.s = try mcp.Session.create(&f.a, "chat-1", spec, null);
        b.mcp_app = f.s;
        try f.a.panels.tabs.append(f.a.panels.gpa, .{ .kind = .browser, .browser = b });
        f.a.panels.active = f.a.panels.tabs.items.len - 1;
        f.a.panels.host_open = true;
        f.cap = .{};
        f.s.deliver_override = .{ .ctx = &f.cap, .func = Capture.record };
    }

    fn deinit(f: *Fx) void {
        f.cap.deinit();
        f.a.deinit();
    }

    /// Another session of an app in the same App (a later opening), not in
    /// a tab; the caller destroys it.
    fn another(f: *Fx, server: []const u8) !*mcp.Session {
        var sp = spec;
        sp.server_name = server;
        return mcp.Session.create(&f.a, "chat-1", sp, null);
    }

    /// Another session of an app, opened as a tab that becomes the side
    /// panel's active one (on screen); the tab owns it.
    fn onScreen(f: *Fx, server: []const u8) !*mcp.Session {
        var sp = spec;
        sp.server_name = server;
        const b = try Browser.create(&f.a, "chat-1");
        const s = try mcp.Session.create(&f.a, "chat-1", sp, null);
        b.mcp_app = s;
        try f.a.panels.tabs.append(f.a.panels.gpa, .{ .kind = .browser, .browser = b });
        f.a.panels.active = f.a.panels.tabs.items.len - 1;
        s.deliver_override = .{ .ctx = &f.cap, .func = Capture.record };
        return s;
    }

    /// The app's `ui/initialize`, and the result it got.
    fn initialize(f: *Fx, s: *mcp.Session, params: []const u8) !json.Parsed(json.Value) {
        var buf: [512]u8 = undefined;
        s.handleBridgeMessage(try std.fmt.bufPrint(&buf, "{{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"ui/initialize\",\"params\":{s}}}", .{params}));
        return json.parseFromSlice(json.Value, testing.allocator, f.cap.last(), .{});
    }
};

fn isDomainsPrompt(s: *const mcp.Session) bool {
    const p = s.prompt orelse return false;
    return p.kind == .domains;
}

fn shellHas(s: *const mcp.Session, needle: []const u8) bool {
    const html = s.shell_html orelse return false;
    return std.mem.indexOf(u8, html, needle) != null;
}

fn sandboxCsp(init: json.Value, list: []const u8) ?json.Value {
    const caps = init.object.get("result").?.object.get("hostCapabilities").?.object;
    const sandbox = caps.get("sandbox") orelse return null;
    const csp = sandbox.object.get("csp") orelse return null;
    return csp.object.get(list);
}

// ── B2: declared origins wait for the person ─────────────────────────────

test "mcp app real: B2-1 an app that declares other sites loads nothing until the person answers" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_with_domains);
    try testing.expect(isDomainsPrompt(f.s));
    // Not loaded at all while the question is up (Q4).
    try testing.expect(f.s.shell_html == null);
    try testing.expect(!f.s.loaded_into_native);
}

test "mcp app real: B2-3 Deny loads the app with its inline content only, and tells it so" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_with_domains);
    try testing.expect(isDomainsPrompt(f.s));
    f.s.answer(.decline);
    try testing.expect(f.s.shell_html != null);
    try testing.expect(!shellHas(f.s, "synthetic.example"));
    try testing.expect(std.mem.indexOf(u8, f.s.shell_csp.?, "synthetic.example") == null);
    var init = try f.initialize(f.s, "{}");
    defer init.deinit();
    const listed = sandboxCsp(init.value, "resourceDomains");
    try testing.expect(listed == null or listed.?.array.items.len == 0);
    // Nothing remembered.
    try testing.expect(f.a.settings.text(policy.domain_consent_settings_key) == null);
}

test "mcp app real: B2-4 B1-6 Allow once loads exactly the declared https origins, never loopback, and asks again next time" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_with_domains);
    try testing.expect(isDomainsPrompt(f.s));
    f.s.answer(.accept);
    const csp = f.s.shell_csp orelse return error.NotLoaded;
    try testing.expect(std.mem.indexOf(u8, csp, "script-src 'unsafe-inline' https://cdn.synthetic.example") != null);
    try testing.expect(std.mem.indexOf(u8, csp, "connect-src https://api.synthetic.example") != null);
    for ([_][]const u8{ "localhost", "127.0.0.1", "http://" }) |bad| {
        try testing.expect(std.mem.indexOf(u8, csp, bad) == null);
        try testing.expect(!shellHas(f.s, bad));
    }
    // The sandbox itself is unchanged by what was allowed (B5-16).
    const shell = f.s.shell_html.?;
    try testing.expect(std.mem.indexOf(u8, shell, "sandbox=\"allow-scripts\"") != null);
    for ([_][]const u8{ "allow-same-origin", "allow-top-navigation", "allow-popups", "allow-forms", "allow-modals", "unsafe-eval" }) |bad| {
        try testing.expect(std.mem.indexOf(u8, shell, bad) == null);
    }
    var init = try f.initialize(f.s, "{}");
    defer init.deinit();
    const listed = sandboxCsp(init.value, "resourceDomains") orelse return error.NoSandboxCsp;
    try testing.expectEqual(@as(usize, 1), listed.array.items.len);
    try testing.expectEqualStrings("https://cdn.synthetic.example", listed.array.items[0].string);
    try testing.expect(f.a.settings.text(policy.domain_consent_settings_key) == null);
    // The next fetch (a reload) asks again: "once" was this load.
    try apply(f.s, reply_with_domains);
    try testing.expect(isDomainsPrompt(f.s));
}

test "mcp app real: B2-5 B5-15 Always is remembered for exactly this server, URL, resource and set of origins" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_with_domains);
    try testing.expect(isDomainsPrompt(f.s));
    f.s.answer(.always);
    try testing.expect(f.a.settings.text(policy.domain_consent_settings_key) != null);
    // Opened again: no question, the origins load.
    {
        const s2 = try f.another("seatmap");
        defer s2.destroy();
        try apply(s2, reply_with_domains);
        try testing.expect(s2.prompt == null);
        try testing.expect(std.mem.indexOf(u8, s2.shell_csp orelse "", "https://cdn.synthetic.example") != null);
    }
    // A changed set, another serverKey (a same-named server elsewhere), or
    // another server: asked again, nothing loaded meanwhile.
    const changed = [_]struct { server: []const u8, text: []const u8 }{
        .{ .server = "seatmap", .text =
        \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{"resourceDomains":["https://cdn.synthetic.example","https://img.synthetic.example"],"connectDomains":["https://api.synthetic.example"]},
        \\ "allowedAppTools":[],"appSessionId":"sess-2","serverKey":"0123456789abcdef0123456789abcdef"}
        },
        .{ .server = "seatmap", .text =
        \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{"resourceDomains":["https://cdn.synthetic.example"],"connectDomains":["https://api.synthetic.example"]},
        \\ "allowedAppTools":[],"appSessionId":"sess-3","serverKey":"fedcba9876543210fedcba9876543210"}
        },
        .{ .server = "seatmap2", .text = reply_with_domains },
    };
    for (changed) |c| {
        const s3 = try f.another(c.server);
        defer s3.destroy();
        try apply(s3, c.text);
        try testing.expect(isDomainsPrompt(s3));
        try testing.expect(s3.shell_html == null);
    }
}

test "mcp app real: B2-7 without a serverKey from the engine, Always isn't remembered" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    const no_key =
        \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{"resourceDomains":["https://cdn.synthetic.example"]},
        \\ "allowedAppTools":[],"appSessionId":"sess-1"}
    ;
    try apply(f.s, no_key);
    try testing.expect(isDomainsPrompt(f.s));
    f.s.answer(.always);
    try testing.expect(f.a.settings.text(policy.domain_consent_settings_key) == null);
    const s2 = try f.another("seatmap");
    defer s2.destroy();
    try apply(s2, no_key);
    try testing.expect(isDomainsPrompt(s2));
}

// ── B3: permissions ──────────────────────────────────────────────────────

const Answers = struct {
    got: std.ArrayList(bool) = .empty,
    fn take(ctx: *anyopaque, granted: bool) void {
        const self: *@This() = @ptrCast(@alignCast(ctx));
        self.got.append(testing.allocator, granted) catch {};
    }
    fn reply(self: *@This()) mcp.PermissionReply {
        return .{ .ctx = self, .func = take };
    }
    fn deinit(self: *@This()) void {
        self.got.deinit(testing.allocator);
    }
};

const reply_camera =
    \\{"html":"<p>scan</p>","mimeType":"text/html;profile=mcp-app","csp":{},"permissions":["camera","geolocation"],
    \\ "allowedAppTools":[],"appSessionId":"sess-1","serverKey":"0123456789abcdef0123456789abcdef"}
;

test "mcp app real: B3-2 B3-4 B5-14 a declared camera is asked for on screen; undeclared, ungateable or off screen is refused" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_camera);
    var ans: Answers = .{};
    defer ans.deinit();
    // Not declared: refused, no question.
    f.s.requestPermission(.microphone, ans.reply());
    try testing.expectEqualSlices(bool, &.{false}, ans.got.items);
    try testing.expect(f.s.prompt == null);
    // Declared but no per-request gate here: refused (Q6).
    f.s.requestPermission(.geolocation, ans.reply());
    try testing.expectEqualSlices(bool, &.{ false, false }, ans.got.items);
    // Declared camera: the person is asked, and nothing is granted yet.
    f.s.requestPermission(.camera, ans.reply());
    try testing.expectEqual(@as(usize, 2), ans.got.items.len);
    const p = f.s.prompt orelse return error.NotAsked;
    try testing.expect(p.kind == .permission and p.permission.? == .camera);
    f.s.answer(.accept);
    try testing.expectEqualSlices(bool, &.{ false, false, true }, ans.got.items);
    // Once: the next request asks again; Deny refuses it.
    f.s.requestPermission(.camera, ans.reply());
    try testing.expect(f.s.prompt != null);
    f.s.answer(.decline);
    try testing.expectEqualSlices(bool, &.{ false, false, true, false }, ans.got.items);
    // Always for this app: granted without asking, while on screen.
    f.s.requestPermission(.camera, ans.reply());
    f.s.answer(.always);
    f.s.requestPermission(.camera, ans.reply());
    try testing.expect(f.s.prompt == null);
    try testing.expectEqualSlices(bool, &.{ false, false, true, false, true, true }, ans.got.items);
    // Off screen: refused, allowed or not.
    f.a.panels.host_open = false;
    f.s.requestPermission(.camera, ans.reply());
    try testing.expect(f.s.prompt == null);
    try testing.expectEqual(false, ans.got.items[ans.got.items.len - 1]);
}

test "mcp app real: B3-6 B5-14 a permission is never remembered across servers or sessions, and the app is told what it holds" {
    // Outlives the sessions: a question still up when one goes is answered.
    var ans: Answers = .{};
    defer ans.deinit();
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_camera);
    var init0 = try f.initialize(f.s, "{}");
    defer init0.deinit();
    const caps0 = init0.value.object.get("result").?.object.get("hostCapabilities").?.object;
    const sandbox0 = caps0.get("sandbox") orelse return error.NoSandbox;
    try testing.expectEqual(@as(usize, 0), sandbox0.object.get("permissions").?.object.count());
    f.s.requestPermission(.camera, ans.reply());
    f.s.answer(.always);
    var init1 = try f.initialize(f.s, "{}");
    defer init1.deinit();
    const perms = init1.value.object.get("result").?.object.get("hostCapabilities").?.object.get("sandbox").?.object.get("permissions").?.object;
    try testing.expect(perms.get("camera") != null);
    try testing.expect(perms.get("microphone") == null);
    // Another session, of this server or another, holds nothing: on screen
    // it is asked again, never granted. Corrected by the breaker: it was
    // asked of a session in no tab, which is off screen, where B3-4 refuses
    // without asking; the session is now the panel's active tab.
    const before = ans.got.items.len;
    for ([_][]const u8{ "seatmap", "seatmap2" }) |server| {
        const s2 = try f.onScreen(server);
        try apply(s2, reply_camera);
        try testing.expect(s2.visible());
        try testing.expect(!s2.permissions_allowed.camera);
        const asked_before = ans.got.items.len;
        s2.requestPermission(.camera, ans.reply());
        const p = s2.prompt orelse return error.NotAsked;
        try testing.expect(p.kind == .permission and p.permission.? == .camera);
        // Nothing was answered for it yet, and certainly not granted.
        try testing.expectEqual(asked_before, ans.got.items.len);
        s2.answer(.decline);
        try testing.expectEqual(false, ans.got.items[ans.got.items.len - 1]);
    }
    for (ans.got.items[before..]) |g| try testing.expect(!g);
}

test "mcp app real: B3-3 the app's frame may ask only for the camera and microphone it declared" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s,
        \\{"html":"<p>scan</p>","mimeType":"text/html;profile=mcp-app","csp":{},"permissions":["camera","microphone","geolocation","clipboardWrite"],
        \\ "allowedAppTools":[],"appSessionId":"sess-1","serverKey":"0123456789abcdef0123456789abcdef"}
    );
    try testing.expect(shellHas(f.s, "allow=\"camera; microphone\""));
    const s2 = try f.another("seatmap");
    defer s2.destroy();
    try apply(s2, reply_plain);
    try testing.expect(s2.shell_html != null);
    try testing.expect(!shellHas(s2, " allow="));
    // Declared, it isn't granted by being listed: the person is still asked.
    try testing.expect(f.s.permissions_allowed.camera == false);
    try testing.expect(f.s.permissions_declared.camera);
}

// ── A1: the container's size ─────────────────────────────────────────────

test "mcp app real: A1-2 the app is told its container's fixed size at ui/initialize" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_plain);
    f.s.noteContainer(520, 420, 1_000);
    var init = try f.initialize(f.s, "{}");
    defer init.deinit();
    const ctx = init.value.object.get("result").?.object.get("hostContext").?.object;
    const dims = (ctx.get("containerDimensions") orelse return error.NoContainerDimensions).object;
    try testing.expectEqual(@as(i64, 520), dims.get("width").?.integer);
    try testing.expectEqual(@as(i64, 420), dims.get("height").?.integer);
    try testing.expect(dims.get("maxWidth") == null and dims.get("maxHeight") == null);
}

test "mcp app real: A1-3 A1-4 a resize reaches an initialized app once it settles, and never before initialized" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_plain);
    // Before `initialized`: nothing is sent, however long it waits.
    f.s.noteContainer(500, 400, 1_000);
    f.s.tickContainer(5_000);
    try testing.expectEqual(@as(usize, 0), f.cap.count("host-context-changed"));
    var init = try f.initialize(f.s, "{}");
    init.deinit();
    f.s.handleBridgeMessage("{\"jsonrpc\":\"2.0\",\"method\":\"ui/notifications/initialized\"}");
    const before = f.cap.count("host-context-changed");
    // A drag: many sizes, quickly.
    var now: i64 = 10_000;
    var w: f32 = 500;
    while (w < 800) : (w += 20) {
        f.s.noteContainer(w, 400, now);
        f.s.tickContainer(now);
        now += 16;
    }
    try testing.expectEqual(before, f.cap.count("host-context-changed"));
    f.s.tickContainer(now + policy.resize_quiet_ms);
    try testing.expectEqual(before + 1, f.cap.count("host-context-changed"));
    try testing.expect(std.mem.indexOf(u8, f.cap.last(), "\"containerDimensions\":{\"width\":780,\"height\":400}") != null);
}

// ── A3: display modes ────────────────────────────────────────────────────

test "mcp app real: A3-3 an app that lists only inline is never switched to fullscreen, whoever asks" {
    for ([_][]const u8{
        "{\"appCapabilities\":{\"availableDisplayModes\":[\"inline\"]}}",
        // Declared nothing: inline only (Q3).
        "{\"appCapabilities\":{}}",
    }) |params| {
        var f: Fx = undefined;
        try f.init();
        defer f.deinit();
        try apply(f.s, reply_plain);
        var init = try f.initialize(f.s, params);
        defer init.deinit();
        const modes = init.value.object.get("result").?.object.get("hostContext").?.object.get("availableDisplayModes").?.array.items;
        try testing.expectEqual(@as(usize, 1), modes.len);
        try testing.expectEqualStrings("inline", modes[0].string);
        f.s.handleBridgeMessage("{\"jsonrpc\":\"2.0\",\"method\":\"ui/notifications/initialized\"}");
        f.s.noteGesture();
        f.s.handleBridgeMessage("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ui/request-display-mode\",\"params\":{\"mode\":\"fullscreen\"}}");
        try testing.expect(f.a.view.strip.pending == null);
        try testing.expect(std.mem.indexOf(u8, f.cap.last(), "\"mode\":\"inline\"") != null);
        // The person zooms the panel anyway: the app still hears inline.
        f.a.view.strip.expanded = .host;
        f.s.syncDisplay();
        try testing.expectEqual(host.DisplayMode.inline_mode, f.s.display_mode);
        try testing.expectEqual(@as(usize, 0), f.cap.count("\"displayMode\":\"fullscreen\""));
    }
}

test "mcp app real: A3-5 an app that lists fullscreen is offered it and can switch after a click" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_plain);
    var init = try f.initialize(f.s, "{\"appCapabilities\":{\"availableDisplayModes\":[\"inline\",\"fullscreen\",\"pip\"]}}");
    defer init.deinit();
    const modes = init.value.object.get("result").?.object.get("hostContext").?.object.get("availableDisplayModes").?.array.items;
    try testing.expectEqual(@as(usize, 2), modes.len);
    try testing.expect(f.s.app_modes != null and f.s.app_modes.?.fullscreen);
    f.s.noteGesture();
    f.s.handleBridgeMessage("{\"jsonrpc\":\"2.0\",\"id\":5,\"method\":\"ui/request-display-mode\",\"params\":{\"mode\":\"fullscreen\"}}");
    try testing.expectEqual(host.DisplayMode.fullscreen, f.s.display_mode);
}

// ── A6: teardown ─────────────────────────────────────────────────────────

/// Closes the active tab as the person does, then ends the frame, which
/// releases closed tabs (`app_subagents.settleFrame`).
fn closeAppTab(a: *App) void {
    @import("app_panels.zig").closeTab(a, a.panels.active);
    @import("app_subagents.zig").settleFrame(a);
}

fn teardownId(cap: *const Capture) !i64 {
    for (cap.msgs.items) |m| if (std.mem.indexOf(u8, m, "ui/resource-teardown") != null) {
        const v = try json.parseFromSlice(json.Value, testing.allocator, m, .{});
        defer v.deinit();
        const params = v.value.object.get("params").?.object;
        // The spec's `reason`.
        if (params.get("reason") == null) return error.NoReason;
        return v.value.object.get("id").?.integer;
    };
    return error.NoTeardown;
}

test "mcp app real: A6-1 A6-2 A6-4 closing an app's tab removes it at once and waits for the app's teardown reply" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_plain);
    const s = f.s;
    var init = try f.initialize(s, "{}");
    init.deinit();
    s.handleBridgeMessage("{\"jsonrpc\":\"2.0\",\"method\":\"ui/notifications/initialized\"}");
    closeAppTab(&f.a);
    // The tab is gone now, whatever the app does.
    try testing.expectEqual(@as(usize, 0), f.a.panels.tabs.items.len);
    // The web view waits for the reply (STUB: it doesn't, so stop here
    // before touching a destroyed session).
    try testing.expectEqual(@as(usize, 1), mcp.tearingDownCount(&f.a));
    const id = try teardownId(&f.cap);
    mcp.tickTeardowns(&f.a, f.a.nowMs());
    try testing.expectEqual(@as(usize, 1), mcp.tearingDownCount(&f.a));
    // A reply to another id doesn't end it; its own does.
    s.handleBridgeMessage("{\"jsonrpc\":\"2.0\",\"id\":987654,\"result\":{}}");
    mcp.tickTeardowns(&f.a, f.a.nowMs());
    try testing.expectEqual(@as(usize, 1), mcp.tearingDownCount(&f.a));
    var buf: [128]u8 = undefined;
    s.handleBridgeMessage(try std.fmt.bufPrint(&buf, "{{\"jsonrpc\":\"2.0\",\"id\":{d},\"result\":{{}}}}", .{id}));
    mcp.tickTeardowns(&f.a, f.a.nowMs());
    try testing.expectEqual(@as(usize, 0), mcp.tearingDownCount(&f.a));
}

test "mcp app real: A6-3 A6-5 a silent app is torn down at the bound; one that never initialized isn't sent anything" {
    {
        var f: Fx = undefined;
        try f.init();
        defer f.deinit();
        try apply(f.s, reply_plain);
        var init = try f.initialize(f.s, "{}");
        init.deinit();
        f.s.handleBridgeMessage("{\"jsonrpc\":\"2.0\",\"method\":\"ui/notifications/initialized\"}");
        const closed_at = f.a.nowMs();
        closeAppTab(&f.a);
        try testing.expectEqual(@as(usize, 1), mcp.tearingDownCount(&f.a));
        mcp.tickTeardowns(&f.a, closed_at + policy.teardown_timeout_ms - 50);
        try testing.expectEqual(@as(usize, 1), mcp.tearingDownCount(&f.a));
        mcp.tickTeardowns(&f.a, closed_at + policy.teardown_timeout_ms + 50);
        try testing.expectEqual(@as(usize, 0), mcp.tearingDownCount(&f.a));
    }
    {
        // The spec: nothing goes to a View before `initialized`.
        var f: Fx = undefined;
        try f.init();
        defer f.deinit();
        try apply(f.s, reply_plain);
        closeAppTab(&f.a);
        try testing.expectEqual(@as(usize, 0), f.cap.count("ui/resource-teardown"));
        try testing.expectEqual(@as(usize, 0), mcp.tearingDownCount(&f.a));
    }
}

// ── A7: border, toolInfo and the smaller context fields ──────────────────

test "mcp app real: A7-2 the reply's border hint is kept as it was said, absent included" {
    const cases = [_]struct { field: []const u8, want: ?bool }{
        .{ .field = ",\"prefersBorder\":true", .want = true },
        .{ .field = ",\"prefersBorder\":false", .want = false },
        .{ .field = "", .want = null },
        .{ .field = ",\"prefersBorder\":\"true\"", .want = null },
    };
    for (cases) |c| {
        var f: Fx = undefined;
        try f.init();
        defer f.deinit();
        // Starts as the opposite of what's wanted, so a stub can't pass.
        f.s.prefers_border = if (c.want) |w| !w else true;
        var buf: [512]u8 = undefined;
        try apply(f.s, try std.fmt.bufPrint(&buf, "{{\"html\":\"<p>x</p>\",\"mimeType\":\"text/html;profile=mcp-app\",\"csp\":{{}},\"allowedAppTools\":[],\"appSessionId\":\"s\"{s}}}", .{c.field}));
        try testing.expectEqual(c.want, f.s.prefers_border);
    }
}

test "mcp app real: A7-3 A7-6 hostContext carries locale, time zone, device capabilities, safe area and the call's tool" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s,
        \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{},"allowedAppTools":[],"appSessionId":"s",
        \\ "toolInfo":{"name":"list_seats","description":"Seats left","inputSchema":{"type":"object"}}}
    );
    var init = try f.initialize(f.s, "{}");
    defer init.deinit();
    const ctx = init.value.object.get("result").?.object.get("hostContext").?.object;
    const locale = (ctx.get("locale") orelse return error.NoLocale).string;
    try testing.expect(locale.len >= 2 and std.ascii.isAlphabetic(locale[0]));
    try testing.expect(std.mem.indexOfScalar(u8, locale, '_') == null);
    const tz = (ctx.get("timeZone") orelse return error.NoTimeZone).string;
    try testing.expect(tz.len > 0);
    const dev = ctx.get("deviceCapabilities").?.object;
    try testing.expectEqual(false, dev.get("touch").?.bool);
    try testing.expectEqual(true, dev.get("hover").?.bool);
    const safe = ctx.get("safeAreaInsets").?.object;
    inline for (.{ "top", "right", "bottom", "left" }) |side| try testing.expectEqual(@as(i64, 0), safe.get(side).?.integer);
    const tool = ctx.get("toolInfo").?.object.get("tool").?.object;
    try testing.expectEqualStrings("list_seats", tool.get("name").?.string);
    // From Settings (no tool row, no toolInfo): none.
    const s2 = try mcp.Session.create(&f.a, "chat-1", .{ .server_name = "seatmap", .resource_uri = "ui://seatmap/board.html" }, null);
    defer s2.destroy();
    s2.deliver_override = .{ .ctx = &f.cap, .func = Capture.record };
    try apply(s2, reply_plain);
    var init2 = try f.initialize(s2, "{}");
    defer init2.deinit();
    try testing.expect(init2.value.object.get("result").?.object.get("hostContext").?.object.get("toolInfo") == null);
}

// ── Found by the breaker ─────────────────────────────────────────────────

test "mcp app real: X-6 at most 256 Always decisions are kept, the oldest going first; stored lines that aren't keys are dropped" {
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    var kb: [80]u8 = undefined;
    try list.appendSlice(testing.allocator, "not a key\n\n");
    for (0..policy.max_consents) |i| {
        try list.appendSlice(testing.allocator, try std.fmt.bufPrint(&kb, "{x:0>64}\n", .{i}));
    }
    try list.appendSlice(testing.allocator, "ZZZZ");
    f.a.settings.setText(policy.domain_consent_settings_key, list.items);
    try apply(f.s, reply_with_domains);
    try testing.expect(isDomainsPrompt(f.s));
    f.s.answer(.always);
    const kept = f.a.settings.text(policy.domain_consent_settings_key) orelse return error.NothingKept;
    var n: usize = 0;
    var first: []const u8 = "";
    var last: []const u8 = "";
    var it = std.mem.splitScalar(u8, kept, '\n');
    while (it.next()) |line| {
        try testing.expectEqual(policy.consent_key_len, line.len);
        if (n == 0) first = line;
        last = line;
        n += 1;
    }
    try testing.expectEqual(policy.max_consents, n);
    // The oldest went; the next oldest is first; the new one is last.
    try testing.expectEqualStrings(try std.fmt.bufPrint(&kb, "{x:0>64}", .{1}), first);
    var key_buf: [policy.consent_key_len]u8 = undefined;
    const key = policy.consentKey(&key_buf, "seatmap", server_key, "ui://seatmap/board.html", f.s.declared) orelse return error.NoKey;
    try testing.expectEqualStrings(key, last);
    // And it is honoured: opened again, no question.
    const s2 = try f.another("seatmap");
    defer s2.destroy();
    try apply(s2, reply_with_domains);
    try testing.expect(s2.prompt == null);
}

test "mcp app real: X-9 a permission answered after the app left the screen is refused, and nothing is kept" {
    var ans: Answers = .{};
    defer ans.deinit();
    var f: Fx = undefined;
    try f.init();
    defer f.deinit();
    try apply(f.s, reply_camera);
    f.s.requestPermission(.camera, ans.reply());
    try testing.expect(f.s.prompt != null);
    // The panel closed while the question was up; then it is answered.
    f.a.panels.host_open = false;
    f.s.answer(.always);
    try testing.expectEqualSlices(bool, &.{false}, ans.got.items);
    try testing.expect(!f.s.permissions_allowed.camera);
}

test "mcp app real: X-10 an app that declares only network or only embedded origins also waits for the person" {
    for ([_][]const u8{
        \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{"connectDomains":["https://api.synthetic.example"]},
        \\ "allowedAppTools":[],"appSessionId":"sess-1","serverKey":"0123456789abcdef0123456789abcdef"}
        ,
        \\{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{"frameDomains":["https://embed.synthetic.example"]},
        \\ "allowedAppTools":[],"appSessionId":"sess-1","serverKey":"0123456789abcdef0123456789abcdef"}
        ,
    }) |reply| {
        var f: Fx = undefined;
        try f.init();
        defer f.deinit();
        try apply(f.s, reply);
        try testing.expect(isDomainsPrompt(f.s));
        try testing.expect(f.s.shell_html == null);
        f.s.answer(.decline);
        try testing.expect(!shellHas(f.s, "synthetic.example"));
    }
}
