//! Embedded NanoCUA UI tree tests through nanoui's `ui.Tester` against real
//! `view.zig`: Settings › Agents Computer Use card (Light & Dark), inline
//! floating approval card (`view_cua_overlay.zig`), live workspace chip
//! (`view_cua_chip.zig`), and non-hardware click refusals.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const agents_view = @import("view_settings_agents.zig");
const cua_host = @import("cua_host.zig");
const mcp = @import("cua/mcp.zig");
const tools = @import("cua/tools.zig");
const testing = std.testing;

const mock_harnesses =
    \\[{"id":"graff","name":"graff","installed":true,"canInstall":false,"enabled":true,"supportsSteering":true,"steeringMode":"step-boundary","reasoningLevels":["medium","high"]}]
;

const mock_spaces =
    \\[{"id":"s1","deviceId":"d1","path":"/work/app","gitDetected":true}]
;

const mock_chats =
    \\[{"id":"c1","deviceId":"d1","title":"Demo","archived":false,"spaceId":"s1","cwd":"/work/app","branch":"main"}]
;

const TestClock = struct {
    var t: f64 = 100.0;
    fn now() f64 {
        return t;
    }
};

const PermProbe = struct {
    var acc: bool = true;
    var scr: bool = false;
    var polls: u32 = 0;
    var reveals: usize = 0;
    var last_ask: ?cua_host.Ask = null;

    fn reset(a: bool, s: bool) void {
        acc = a;
        scr = s;
        polls = 0;
        reveals = 0;
        last_ask = null;
    }

    fn reveal() void {
        reveals += 1;
    }

    fn read() cua_host.Perms {
        polls += 1;
        return .{ .accessibility = acc, .screen = scr };
    }

    fn ask(which: cua_host.Ask) void {
        last_ask = which;
    }
};

fn notRealPointer() bool {
    return false;
}

const Wire = struct {
    gpa: std.mem.Allocator,
    sent: std.ArrayList(u8) = .empty,

    fn send(ptr: *anyopaque, conn: u64, line: []const u8) void {
        const w: *Wire = @ptrCast(@alignCast(ptr));
        w.sent.print(w.gpa, "{d}:{s}\n", .{ conn, line }) catch {};
    }

    fn saw(w: *const Wire, needle: []const u8) bool {
        return std.mem.indexOf(u8, w.sent.items, needle) != null;
    }

    fn deinit(w: *Wire) void {
        w.sent.deinit(w.gpa);
    }
};

const Recorder = struct {
    calls: usize = 0,

    fn call(ptr: *anyopaque, tool: tools.Tool, _: tools.Args, reply: *mcp.Reply) void {
        const r: *Recorder = @ptrCast(@alignCast(ptr));
        r.calls += 1;
        if (tool == .list_apps)
            reply.text("Calculator — com.example.Calculator pid 42")
        else if (tool == .get_ui_tree)
            reply.text("app \"Notes\" pid 42\n[1] Window \"Notes\"")
        else
            reply.text("ok");
    }
};

fn openSettingsAgents(a: *App, t: *ui.Tester, dark: bool) !void {
    @import("theme.zig").registerFonts();
    a.* = .init(testing.allocator, testing.io, 1);
    a.offscreen = true;
    a.dark = dark;
    a.view.settings_open = true;
    a.settings.setSection(.harnesses);
    a.cua.clock = TestClock.now;
    a.cua.hub.clock = TestClock.now;
    const h = try std.json.parseFromSlice(std.json.Value, testing.allocator, mock_harnesses, .{});
    defer h.deinit();
    agents_view.setList(a, h.value);
    try t.init(testing.allocator, .init(a, @import("view.zig").view), .{ .width = 1120, .height = 2000, .dark = dark });
    t.settle(0.2);
}

fn openWorkspaceChat(a: *App, t: *ui.Tester, dark: bool) !void {
    @import("theme.zig").registerFonts();
    a.* = .init(testing.allocator, testing.io, 1);
    a.offscreen = true;
    a.dark = dark;
    a.cua.clock = TestClock.now;
    a.cua.hub.clock = TestClock.now;
    const s = try std.json.parseFromSlice(std.json.Value, testing.allocator, mock_spaces, .{});
    defer s.deinit();
    try a.spaces.replace(s.value);
    const ch = try std.json.parseFromSlice(std.json.Value, testing.allocator, mock_chats, .{});
    defer ch.deinit();
    try a.chats.replace(ch.value);
    a.openChat("c1", null);
    try t.init(testing.allocator, .init(a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = dark });
    t.settle(0.2);
}

fn sendExternalAsk(a: *App, conn: u64, id: []const u8, params_json: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, params_json, .{});
    defer parsed.deinit();
    a.cua.handleControl(conn, id, "nanocua/ask", parsed.value);
}

// ---------------------------------------------------------------------------
// CUA-U1: Settings › Agents Computer Use card permissions, 1s polling, guidance
// ---------------------------------------------------------------------------

test "cua ui: Settings Agents Computer Use card permissions, 1s polling, and Screen Recording guidance in Light and Dark" {
    for ([_]bool{ false, true }) |dark| {
        TestClock.t = 100.0;
        PermProbe.reset(true, false);

        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, dark);
        defer {
            t.deinit();
            a.deinit();
        }
        a.cua.read_perms = PermProbe.read;
        a.cua.ask_perm = PermProbe.ask;
        a.cua.refreshPerms();
        t.frame();

        try testing.expect(t.hasText("Computer Use"));
        try testing.expect(t.hasText("Looking only"));
        try testing.expect(t.hasText("Accessibility"));
        try testing.expect(t.hasText("Allowed"));
        try testing.expect(t.hasText("Screen Recording"));
        try testing.expect(t.hasText("Off"));
        try testing.expect(t.hasText("Allow…"));

        // 1s live polling while Screen Recording is off.
        const polls_before = PermProbe.polls;
        TestClock.t += 0.4;
        t.frame();
        try testing.expectEqual(polls_before, PermProbe.polls);
        TestClock.t += 0.7;
        t.frame();
        try testing.expect(PermProbe.polls > polls_before);

        // Clicking Allow… asks macOS and shows Quit & Reopen guidance with no Finder reveal text.
        try t.clickText("Allow…");
        t.frame();
        try testing.expectEqual(@as(?cua_host.Ask, .screen), PermProbe.last_ask);
        try testing.expect(a.cua.asked_screen);
        try testing.expect(t.containsText("quit and reopen Harness"));
        try testing.expect(!t.containsText("Finder"));

        // Once both permissions are granted, badges update and polling stops.
        PermProbe.scr = true;
        TestClock.t += 1.1;
        t.frame();
        try testing.expect(a.cua.perms.accessibility and a.cua.perms.screen);
        try testing.expect(!t.hasText("Allow…"));
        const polls_settled = PermProbe.polls;
        TestClock.t += 5.0;
        t.frame();
        try testing.expectEqual(polls_settled, PermProbe.polls);
    }
}

// ---------------------------------------------------------------------------
// CUA-U2: Settings › Agents Computer Use card controls, Whole screen, Activity
// ---------------------------------------------------------------------------

test "cua ui: Settings Agents Computer Use card controls, Whole screen approval flow, and Activity log" {
    TestClock.t = 200.0;
    PermProbe.reset(true, true);

    var wire: Wire = .{ .gpa = testing.allocator };
    defer wire.deinit();
    var rec: Recorder = .{};

    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.read_perms = PermProbe.read;
    a.cua.refreshPerms();
    a.cua.hub.sink = .{ .ptr = &wire, .send = Wire.send };
    a.cua.hub.backend = .{ .ptr = &rec, .call = Recorder.call };
    t.frame();

    // Empty activity log copy.
    try testing.expect(t.hasText("Activity"));
    try testing.expect(t.hasText("Nothing yet. Every call an agent makes shows here."));

    // Synthetic calls populate recent Activity entries and summary counts.
    a.cua.hub.handle(1, "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"get_ui_tree\",\"arguments\":{\"app\":\"Notes\"}}}");
    a.cua.hub.handle(1, "{\"jsonrpc\":\"2.0\",\"id\":2,\"method\":\"tools/call\",\"params\":{\"name\":\"click\",\"arguments\":{\"ref\":9}}}");
    t.frame();
    try testing.expectEqual(@as(usize, 1), rec.calls);
    try testing.expect(t.hasText("get_ui_tree"));
    try testing.expect(t.hasText("done"));
    try testing.expect(t.hasText("click"));
    try testing.expect(t.hasText("refused"));
    try testing.expect(t.hasText("2 calls, 1 refused"));

    try t.clickText("Clear");
    t.frame();
    try testing.expect(t.hasText("Nothing yet. Every call an agent makes shows here."));

    // Graff turn input arming / disarming.
    try t.clickText("Allow clicking and typing");
    t.frame();
    try testing.expect(a.cua.hub.turn_input_grants.armed);
    try testing.expect(t.hasText("Input armed"));
    try t.clickText("Allow clicking and typing");
    t.frame();
    try testing.expect(!a.cua.hub.turn_input_grants.armed);

    // Other MCP clients toggle.
    try t.clickText("Allow input for other MCP clients");
    t.frame();
    try testing.expect(a.cua.hub.policy.allow_input);
    try testing.expect(t.hasText("Input on"));

    // Whole screen ON routes through the inline approval card; OFF takes one click.
    try t.clickText("Allow whole screen");
    t.frame();
    try testing.expect(!a.cua.hub.policy.allow_whole_screen);
    try testing.expect(a.cua.gate.request != null);
    try testing.expect(t.hasText("A request from this window"));
    try testing.expect(!t.hasText("Unverified"));
    try testing.expect(t.hasText("Allow whole-screen access?"));
    TestClock.t += 0.8;
    t.frame();
    try t.clickText("Allow");
    t.frame();
    try testing.expect(a.cua.hub.policy.allow_whole_screen);
    try testing.expect(a.cua.gate.request == null);
    try t.clickText("Allow whole screen");
    t.frame();
    try testing.expect(!a.cua.hub.policy.allow_whole_screen);

    // Stop and Resume controls.
    try t.clickText("Stop");
    t.frame();
    try testing.expect(a.cua.hub.policy.stopped);
    try testing.expect(t.hasText("Stopped"));
    try testing.expect(t.hasText("Resume"));
    try t.clickText("Resume");
    t.frame();
    try testing.expect(!a.cua.hub.policy.stopped);
}

// ---------------------------------------------------------------------------
// CUA-U3 & CUA-U4: Inline floating approval card overlay (`view_cua_overlay.zig`)
// ---------------------------------------------------------------------------

fn firstRunAsk(a: *App, t: *ui.Tester, wire: *Wire, dark: bool, full: bool) !void {
    @import("theme.zig").registerFonts();
    TestClock.t = 100;
    a.* = .init(testing.allocator, testing.io, 1);
    errdefer a.deinit();
    a.offscreen = true;
    a.dark = dark;
    a.settings.setText("surface", "opaque");
    a.cua.clock = TestClock.now;
    a.cua.hub.clock = TestClock.now;
    a.cua.hub.sink = .{ .ptr = wire, .send = Wire.send };
    a.cua.perms.accessibility = true;
    const catalog = try std.json.parseFromSlice(std.json.Value, testing.allocator, mock_harnesses, .{});
    defer catalog.deinit();
    try a.harnesses.replace(catalog.value);
    if (full) a.setFullScreen(true);
    @import("view_setup.zig").open(a, 0);
    try t.init(testing.allocator, .init(a, @import("view.zig").view), .{
        .width = if (full) 1440 else 1160,
        .height = if (full) 960 else 786,
        .dark = dark,
    });
    errdefer t.deinit();
    t.settle(0.2);
    try testing.expect(t.hasText("Start with Graff"));
    try sendExternalAsk(a, 9, "42", "{\"what\":\"input\",\"from\":\"Graff\"}");
    t.settle(0.2);
}

fn setupAction(t: *ui.Tester, label: []const u8, enabled: bool) !ui.Rect {
    for (t.ctx.a11y_items.items) |item| {
        if (item.role != .button or !std.mem.eql(u8, label, item.label)) continue;
        try testing.expect(!item.hidden and item.enabled == enabled);
        const r = t.ctx.node(item.node_index).rect;
        try testing.expect(r.w >= 32 and r.h >= 32 and r.x >= 0 and r.y >= 0);
        try testing.expect(r.x + r.w <= t.size.w and r.y + r.h <= t.size.h);
        return r;
    }
    return error.MissingSetupApprovalAction;
}

test "cua setup prompt: setup stays on the same step through a hardware-checked one-turn decision" {
    for ([_]bool{ false, true }) |dark| {
        var wire: Wire = .{ .gpa = testing.allocator };
        defer wire.deinit();
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try firstRunAsk(&a, &t, &wire, dark, false);
        defer {
            t.deinit();
            a.deinit();
        }
        if (!dark) t.resize(546, 620);
        TestClock.t = 100.5;
        t.settle(0.2);
        try testing.expect(t.hasText("Allow input for one Graff turn?"));
        try testing.expect(t.hasText("A request from Graff") and t.hasText("Unverified"));
        _ = try setupAction(&t, "Allow", false);
        _ = try setupAction(&t, "Deny", true);
        try t.clickText("Allow");
        try testing.expect(!a.cua.hub.turn_input_grants.armed and a.cua.gate.request != null);
        TestClock.t = 100.75;
        t.settle(0.2);
        const allow = try setupAction(&t, "Allow", true);
        const deny = try setupAction(&t, "Deny", true);
        try testing.expect(deny.x + deny.w <= allow.x);
        // The button must still reject a simulated click after arming.
        a.cua.real_pointer = notRealPointer;
        try t.clickText("Allow");
        t.settle(0.2);
        try testing.expect(t.containsText("click came from a program"));
        try testing.expect(!a.cua.hub.turn_input_grants.armed and wire.sent.items.len == 0);
        if (dark) {
            a.cua.real_pointer = null;
            try t.clickText("Allow");
            try testing.expect(wire.saw("\"outcome\":\"allowed\""));
        } else {
            try t.clickText("Deny");
            try testing.expect(wire.saw("\"outcome\":\"denied\""));
        }
        t.frame();
        try testing.expectEqual(dark, a.cua.hub.turn_input_grants.armed);
        try testing.expect(!a.cua.hub.policy.allow_input and !a.cua.hub.policy.allow_whole_screen);
        try testing.expect(a.cua.gate.request == null and !t.hasText("Allow"));
        try testing.expect(a.view.setup != null and a.view.setup.?.step == 0);
    }
}

test "cua setup prompt: Allow paints over setup and ignores a previous chat's composer" {
    for ([_]bool{ false, true }) |dark| {
        var wire: Wire = .{ .gpa = testing.allocator };
        defer wire.deinit();
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try firstRunAsk(&a, &t, &wire, dark, dark);
        defer {
            t.deinit();
            a.deinit();
        }
        TestClock.t = 101;
        t.settle(0.2);
        const allow = try setupAction(&t, "Allow", true);
        // Replaying setup after a chat can leave this previous rect available.
        a.view.composer_anchor = .{ .x = 80, .y = 410, .w = 390, .h = 48 };
        t.settle(0.2);
        try testing.expectEqual(allow, try setupAction(&t, "Allow", true));

        // A control under the opaque setup page can still receive a click.
        // Check the painted fill against the gutter, clear of text and edges.
        const pixels = try t.render(testing.allocator);
        defer pixels.deinit(testing.allocator);
        const y: usize = @intFromFloat((allow.y + allow.h / 2) * t.scale);
        var samples: [2]ui.Color = undefined;
        for ([_]f32{ allow.x + 6, allow.x - 4 }, &samples) |point, *sample| {
            const x: usize = @intFromFloat(point * t.scale);
            const p = pixels.bytes[(y * pixels.width + x) * 4 ..];
            sample.* = .{
                .r = @as(f32, @floatFromInt(p[2])) / 255,
                .g = @as(f32, @floatFromInt(p[1])) / 255,
                .b = @as(f32, @floatFromInt(p[0])) / 255,
            };
        }
        try testing.expect(@import("surface_palette.zig").contrast(samples[0], samples[1]) >= 3);
    }
}

test "cua setup prompt: unanswered request replies expired at 60 seconds without a status poll" {
    var wire: Wire = .{ .gpa = testing.allocator };
    defer wire.deinit();
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try firstRunAsk(&a, &t, &wire, false, false);
    defer {
        t.deinit();
        a.deinit();
    }
    TestClock.t = 159.75;
    t.frame();
    try testing.expect(a.cua.gate.request != null and wire.sent.items.len == 0);
    TestClock.t = 160;
    t.frame();
    try testing.expect(wire.saw("\"outcome\":\"expired\""));
    try testing.expect(a.cua.gate.request == null and !a.cua.hub.turn_input_grants.armed);
    try testing.expect(!t.hasText("Allow") and t.hasText("Start with Graff"));
}

test "cua setup prompt: the visible countdown schedules each second without moving the controls" {
    var wire: Wire = .{ .gpa = testing.allocator };
    defer wire.deinit();
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try firstRunAsk(&a, &t, &wire, true, false);
    defer {
        t.deinit();
        a.deinit();
    }
    TestClock.t = 100.75;
    t.settle(0.2);
    try testing.expect(t.hasText("60s left"));
    const initial = try setupAction(&t, "Allow", true);
    TestClock.t = 101.5;
    t.frame();
    try testing.expect(t.hasText("59s left"));
    try testing.expect((t.ctx.frame_in orelse return error.NoCountdownWakeup) <= 0.5);
    TestClock.t = 159.75;
    t.frame();
    try testing.expectEqual(initial, try setupAction(&t, "Allow", true));
    for (t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, "1s left")) continue;
        try testing.expect(node.content.text.style.tabular and node.content.text.style.size == 11);
        try testing.expect((t.ctx.frame_in orelse return error.NoDeadlineWakeup) <= 0.25);
        return;
    }
    return error.NoFinalSecond;
}

test "cua setup prompt: synthetic first-run pictures" {
    if (std.c.getenv("NANO_CUA_SNAP_DIR") == null) return;
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |full| {
            var wire: Wire = .{ .gpa = testing.allocator };
            defer wire.deinit();
            var a: App = undefined;
            var t: ui.Tester = undefined;
            try firstRunAsk(&a, &t, &wire, dark, full);
            defer {
                t.deinit();
                a.deinit();
            }
            TestClock.t = 103;
            try captureCua(&t, dark, full, "setup-request");
            if (!full) {
                t.resize(546, 620);
                try captureCua(&t, dark, false, "setup-compact");
            }
        }
    }
}

test "cua ui: inline approval overlay enforces 0.7s arming delay before Allow" {
    TestClock.t = 300.0;
    var wire: Wire = .{ .gpa = testing.allocator };
    defer wire.deinit();

    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, true);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.hub.sink = .{ .ptr = &wire, .send = Wire.send };

    try sendExternalAsk(&a, 9, "1", "{\"what\":\"input\",\"from\":\"graff\"}");
    t.frame();
    try testing.expect(t.hasText("A request from graff"));
    try testing.expect(t.hasText("Unverified"));
    try testing.expect(t.hasText("Allow input for one Graff turn?"));
    try testing.expect(t.hasText("Allow"));
    try testing.expect(t.hasText("Deny"));

    // Before 0.7s: clicking Allow must do nothing.
    TestClock.t = 300.5;
    t.frame();
    try t.clickText("Allow");
    t.frame();
    try testing.expect(a.cua.gate.request != null);
    try testing.expect(!a.cua.hub.turn_input_grants.armed);
    try testing.expect(!wire.saw("\"outcome\":\"allowed\""));

    // At/after 0.7s: clicking Allow grants and dismisses the card.
    TestClock.t = 300.75;
    t.frame();
    try t.clickText("Allow");
    t.frame();
    try testing.expect(a.cua.gate.request == null);
    try testing.expect(a.cua.hub.turn_input_grants.armed);
    try testing.expect(wire.saw("\"outcome\":\"allowed\""));
    try testing.expect(!t.hasText("A request from graff"));
}

test "cua ui: inline approval overlay Deny 15s cooldown and 60s expiry" {
    TestClock.t = 400.0;
    var wire: Wire = .{ .gpa = testing.allocator };
    defer wire.deinit();

    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.hub.sink = .{ .ptr = &wire, .send = Wire.send };

    // Deny works immediately (even before 0.7s) and enters 15s cooldown.
    try sendExternalAsk(&a, 9, "10", "{\"what\":\"whole_screen\",\"from\":\"Harness\"}");
    t.frame();
    try testing.expect(t.hasText("A request from Harness"));
    TestClock.t = 400.1;
    t.frame();
    try t.clickText("Deny");
    t.frame();
    try testing.expect(a.cua.gate.request == null);
    try testing.expect(!a.cua.hub.policy.allow_whole_screen);
    try testing.expect(wire.saw("\"outcome\":\"denied\""));

    // Re-asking within 15s is refused with "quiet" and does not show the card.
    wire.sent.clearRetainingCapacity();
    TestClock.t = 410.0;
    try sendExternalAsk(&a, 9, "11", "{\"what\":\"whole_screen\",\"from\":\"Harness\"}");
    t.frame();
    try testing.expect(a.cua.gate.request == null);
    try testing.expect(wire.saw("\"outcome\":\"quiet\""));
    try testing.expect(!t.hasText("A request from Harness"));

    // Past 15s cooldown, a new ask appears and expires automatically after 60s.
    wire.sent.clearRetainingCapacity();
    TestClock.t = 416.0;
    try sendExternalAsk(&a, 9, "12", "{\"what\":\"whole_screen\",\"from\":\"Harness\"}");
    t.frame();
    try testing.expect(t.hasText("A request from Harness"));

    TestClock.t = 476.5;
    t.frame();
    try testing.expect(a.cua.gate.request == null);
    try testing.expect(!a.cua.hub.policy.allow_whole_screen);
    try testing.expect(wire.saw("\"outcome\":\"expired\""));
    try testing.expect(!t.hasText("A request from Harness"));
}

// ---------------------------------------------------------------------------
// CUA-U5: Live workspace chip (`view_cua_chip.zig`)
// ---------------------------------------------------------------------------

test "cua ui: live workspace chip visibility and one-click Stop" {
    TestClock.t = 500.0;
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, true);
    defer {
        t.deinit();
        a.deinit();
    }

    // Hidden when CUA is idle.
    try testing.expect(!a.cua.isChipVisible());
    try testing.expect(!t.containsText("Computer Use"));

    // Appears when armed for next Graff turn.
    a.cua.setTurnInput(true);
    t.frame();
    try testing.expect(a.cua.isChipVisible());
    try testing.expect(t.containsText("Computer Use"));
    try testing.expect(t.hasText("Stop"));

    // Stays visible while a turn is active, and clicking Stop immediately halts CUA.
    const tok = a.cua.hub.turn_input_grants.claim(testing.allocator, 1) orelse return error.ExpectedToken;
    defer tok.release(testing.allocator);
    t.frame();
    try testing.expect(t.containsText("Computer Use"));
    try t.clickText("Stop");
    t.frame();

    try testing.expect(a.cua.hub.policy.stopped);
    try testing.expect(!tok.live.load(.acquire));
    try testing.expectEqual(@as(usize, 0), a.cua.hub.turn_input_grants.connections.count());
    try testing.expect(t.containsText("Computer Use"));
    try testing.expect(t.containsText("Stopped"));
}

// ---------------------------------------------------------------------------
// CUA-U6: Non-hardware click refusals (Settings + overlay + live chip)
// ---------------------------------------------------------------------------

test "cua ui: non-hardware clicks cannot enable controls while Stop and off still work" {
    TestClock.t = 600.0;
    PermProbe.reset(true, true);

    // 1. Settings › Agents + approval overlay refusals.
    {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openSettingsAgents(&a, &t, false);
        defer {
            t.deinit();
            a.deinit();
        }
        a.cua.read_perms = PermProbe.read;
        a.cua.refreshPerms();
        a.cua.real_pointer = notRealPointer;
        t.frame();

        try t.clickText("Allow clicking and typing");
        t.frame();
        try testing.expect(!a.cua.hub.turn_input_grants.armed);
        try testing.expect(t.containsText("program"));

        try t.clickText("Allow input for other MCP clients");
        t.frame();
        try testing.expect(!a.cua.hub.policy.allow_input);

        try t.clickText("Allow whole screen");
        t.frame();
        try testing.expect(!a.cua.hub.policy.allow_whole_screen);
        try testing.expect(a.cua.gate.request == null);

        // External approval overlay: Allow refused after 0.7s on non-hardware click; Deny still works.
        try sendExternalAsk(&a, 9, "1", "{\"what\":\"input\",\"from\":\"graff\"}");
        TestClock.t = 601.0;
        t.frame();
        try t.clickText("Allow");
        t.frame();
        try testing.expect(!a.cua.hub.turn_input_grants.armed);
        try testing.expect(a.cua.gate.request != null);
        try t.clickText("Deny");
        t.frame();
        try testing.expect(a.cua.gate.request == null);

        // Stop still works unconditionally on non-hardware click; Resume is refused.
        try t.clickText("Stop");
        t.frame();
        try testing.expect(a.cua.hub.policy.stopped);
        try t.clickText("Resume");
        t.frame();
        try testing.expect(a.cua.hub.policy.stopped);

        // Turning an already-on switch OFF still works on non-hardware click.
        a.cua.setStopped(false);
        a.cua.setInput(true);
        t.frame();
        try testing.expect(a.cua.hub.policy.allow_input);
        try t.clickText("Allow input for other MCP clients");
        t.frame();
        try testing.expect(!a.cua.hub.policy.allow_input);
    }

    // 2. Live workspace chip Stop still works unconditionally on non-hardware click.
    {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openWorkspaceChat(&a, &t, true);
        defer {
            t.deinit();
            a.deinit();
        }
        a.cua.setInput(true);
        a.cua.real_pointer = notRealPointer;
        t.frame();
        try testing.expect(t.hasText("Stop"));
        try t.clickText("Stop");
        t.frame();
        try testing.expect(a.cua.hub.policy.stopped);
    }
}

fn controlBounds(t: *ui.Tester, label: []const u8) !ui.Rect {
    const text = t.findText(label) orelse return error.MissingLabel;
    var target: ?ui.Rect = null;
    for (t.ctx.nodes.items) |n| {
        if (!n.interactive or !n.rect.contains(.{ .x = text.x + text.w / 2, .y = text.y + text.h / 2 })) continue;
        if (target == null or n.rect.w * n.rect.h < target.?.w * target.?.h) target = n.rect;
    }
    return target orelse error.MissingTarget;
}

test "cua ui: narrow chat and fresh draft keep a full Stop target inside the dock" {
    for ([_]bool{ false, true }) |draft| {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openWorkspaceChat(&a, &t, draft);
        defer {
            t.deinit();
            a.deinit();
        }
        if (draft) a.newTab();
        a.cua.setTurnInput(true);
        for ([_]f32{ 546, 720, 1200 }) |w| {
            t.resize(w, 740);
            t.settle(0.5);
            const dock = a.view.composer_anchor orelse return error.MissingDock;
            const stop = try controlBounds(&t, "Stop");
            try testing.expect(stop.x >= dock.x and stop.x + stop.w <= dock.x + dock.w);
            try testing.expect(stop.w >= 32 and stop.h >= 32);
            try testing.expect(stop.y + stop.h <= t.size.h);
            try testing.expectEqual(@as(f32, 0), stop.intersect(dock).h);
            t.click(stop.x + stop.w / 2, stop.y + 2);
            t.frame();
            try testing.expect(a.cua.hub.policy.stopped);
            a.cua.setStopped(false);
            a.cua.setTurnInput(true);
        }
    }
}

test "cua ui: active Graff turn actions fit in narrow Settings and remain usable" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, true);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.read_perms = PermProbe.read;
    a.cua.setTurnInput(true);
    const tok = a.cua.hub.turn_input_grants.claim(testing.allocator, 1) orelse return error.ExpectedToken;
    defer tok.release(testing.allocator);
    for ([_]f32{ 546, 660, 708, 1120 }) |width| {
        t.resize(width, 2000);
        t.settle(0.3);
        const stop = try controlBounds(&t, "Stop");
        const count = t.findText("Input allowed for 1 Graff turn") orelse return error.MissingCount;
        if (width == 1120) try testing.expect(count.h <= 22);
        for ([_][]const u8{ "Revoke Graff input", "Allow input for another turn" }) |label| {
            const r = try controlBounds(&t, label);
            try testing.expect(r.x + r.w <= stop.x + stop.w + 1);
            try testing.expect(r.h >= 32);
        }
    }
    t.resize(708, 2000);
    t.settle(0.3);
    try testing.expect(!t.containsText("turn(s)"));
    try t.clickText("Allow input for another turn");
    t.frame();
    try testing.expect(a.cua.hub.turn_input_grants.armed);
    try testing.expect(t.containsText("1 Graff turn and the next turn"));
    try t.clickText("Revoke Graff input");
    t.frame();
    try testing.expect(!tok.live.load(.acquire));
    try testing.expect(!a.cua.hub.turn_input_grants.armed);
}

test "cua ui: external request fits its name and clears the composer and Stop" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.setTurnInput(true);
    TestClock.t = 700;
    try sendExternalAsk(&a, 9, "31", "{\"what\":\"whole_screen\",\"from\":\"WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW\"}");
    TestClock.t += 1;
    for ([_]bool{ false, true }) |full| {
        a.setFullScreen(full);
        t.resize(if (full) 1440 else 620, 720);
        t.settle(0.4);
        const dock = a.view.composer_anchor orelse return error.MissingDock;
        const allow = try controlBounds(&t, "Allow");
        const deny = try controlBounds(&t, "Deny");
        try testing.expect(allow.y + allow.h <= dock.y and deny.y + deny.h <= dock.y);
        try testing.expect(allow.h >= 32 and deny.h >= 32);
        try testing.expect(t.containsText("Unverified"));
        try testing.expect(t.containsText("WWWW"));
        for (t.ctx.nodes.items) |n| {
            if (n.content == .text and std.mem.indexOf(u8, n.content.text.str, "WWWW") != null)
                try testing.expect(n.rect.x + n.rect.w <= t.size.w - 32);
        }
    }
    try t.clickText("Stop");
    t.frame();
    try testing.expect(a.cua.hub.policy.stopped);
    try testing.expect(!a.cua.hub.policy.allow_whole_screen);
}

test "cua ui: Settings and chat agree on concurrent grants and describe what Resume restores" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    // Exercise the Mac card on every runner without consulting the host.
    PermProbe.reset(true, false);
    a.cua.read_perms = PermProbe.read;
    a.cua.setTurnInput(true);
    a.cua.setInput(true);
    a.cua.setWholeScreen(true);
    t.settle(0.3);
    try testing.expect(t.containsText("Input on"));
    try testing.expect(t.containsText("Whole screen"));
    try t.clickText("Computer Use · Input on · Whole screen");
    try testing.expect(a.view.settings_open and a.settings.section == .harnesses);
    t.resize(1120, 2400);
    t.settle(0.3);
    try testing.expect(t.hasText("Input on"));
    try testing.expect(t.hasText("Whole screen"));
    try t.clickText("Stop");
    t.frame();
    try testing.expect(t.containsText("Resume restores input for other MCP clients and whole-screen access"));
    try testing.expect(!t.containsText("Stop anytime"));
    try t.clickText("Allow clicking and typing");
    t.frame();
    try testing.expect(!a.cua.hub.turn_input_grants.armed);
    try t.clickText("Allow whole screen");
    t.frame();
    try testing.expect(t.containsText("Resume restores input for other MCP clients"));
    try testing.expect(!t.containsText("and whole-screen access"));
    try t.clickText("Resume");
    t.frame();
    try testing.expect(a.cua.hub.policy.allow_input and !a.cua.hub.policy.allow_whole_screen);
}

test "cua ui: Settings search finds Computer Use and macOS permission names only on Mac" {
    const catalog = @import("settings_catalog.zig");
    for ([_][]const u8{ "computer use", "accessibility", "screen recording", "nanocua", "clicking and typing" }) |term| {
        try testing.expectEqual(@import("builtin").os.tag == .macos, catalog.matches(.harnesses, term));
        try testing.expectEqual(@import("builtin").os.tag == .macos, catalog.matchesComputerUse(term));
    }
    try testing.expect(catalog.matches(.harnesses, "models"));
}

test "cua ui: Agents omits the Mac permissions card without a native backend" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    const mac = @import("builtin").os.tag == .macos;
    try testing.expectEqual(mac, t.hasText("Computer Use"));
    try testing.expectEqual(mac, t.hasText("Allow clicking and typing"));
    try testing.expectEqual(mac, t.hasText("Allow input for other MCP clients"));
}

test "cua ui: a compact draft keeps the whole-screen warning legible" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    a.newTab();
    a.cua.setWholeScreen(true);
    a.cua.setInput(true);
    t.resize(546, 740);
    t.settle(0.3);
    try testing.expect(t.containsText("Whole screen"));
    try testing.expect(t.containsText("Input on"));
    try t.clickText("Stop");
    try testing.expect(a.cua.hub.policy.stopped);
}

test "cua ui: Stop stays put when a request starts near the footer breakpoint" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, true);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.setTurnInput(true);
    for ([_]f32{ 756, 770, 784, 798, 812, 826, 840, 854, 868, 882, 896, 910 }) |w| {
        t.resize(w, 740);
        t.settle(0.3);
        const before = try controlBounds(&t, "Stop");
        a.cua.hub.pending = 1;
        t.settle(0.3);
        const during = try controlBounds(&t, "Stop");
        try testing.expect(t.containsText("In use"));
        try testing.expectEqual(before, during);
        a.cua.hub.pending = 0;
    }
}

test "cua ui: Resume describes all remaining grants even for an external request named this window" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openWorkspaceChat(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.setStopped(true);
    try sendExternalAsk(&a, 9, "32", "{\"what\":\"resume\",\"from\":\"this window\"}");
    t.settle(0.3);
    try testing.expect(t.hasText("Unverified"));
    try testing.expect(t.hasText("Resume Computer Use?"));
    try testing.expect(t.containsText("view apps again. Input stays off."));
    a.cua.setWholeScreen(true);
    t.settle(0.3);
    try testing.expect(t.containsText("view the whole screen. Input stays off."));
    a.cua.setInput(true);
    t.settle(0.3);
    try testing.expect(t.containsText("other MCP clients and whole-screen access"));
    a.cua.setWholeScreen(false);
    t.settle(0.3);
    try testing.expect(t.hasText("Resume restores input for other MCP clients."));
    try t.clickText("Deny");
    try testing.expect(a.cua.hub.policy.stopped);
}

fn captureCua(t: *ui.Tester, dark: bool, full: bool, name: []const u8) !void {
    const dir = std.c.getenv("NANO_CUA_SNAP_DIR") orelse return;
    var buf: [4096]u8 = undefined;
    t.settle(0.4);
    const path = try std.fmt.bufPrint(&buf, "{s}/{s}-{s}-{s}.png", .{ std.mem.span(dir), name, if (dark) "dark" else "light", if (full) "full" else "window" });
    try t.screenshot(path);
}

test "cua ui: synthetic settings and approval screenshots" {
    if (std.c.getenv("NANO_CUA_SNAP_DIR") == null) return;
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |full| {
            TestClock.t = 101;
            var a: App = undefined;
            var t: ui.Tester = undefined;
            {
                PermProbe.reset(true, false);
                try openSettingsAgents(&a, &t, dark);
                defer {
                    t.deinit();
                    a.deinit();
                }
                a.settings.setText("surface", "opaque");
                a.cua.read_perms = PermProbe.read;
                a.cua.refreshPerms();
                a.cua.stop_key_registered = true;
                if (full) a.setFullScreen(true);
                t.resize(if (full) 1440 else 960, if (full) 960 else 780);
                t.settle(0.5);
                const r = t.findText("Computer Use") orelse return error.MissingCard;
                if (r.y > 100) t.scroll(r.x, 470, 76 - r.y);
                t.moveTo(0, 0);
                try captureCua(&t, dark, full, "settings");
                a.cua.setInput(true);
                a.cua.setWholeScreen(true);
                a.cua.setTurnInput(true);
                const tok = a.cua.hub.turn_input_grants.claim(testing.allocator, 1) orelse return error.ExpectedToken;
                defer tok.release(testing.allocator);
                a.cua.connected_agents = 1;
                if (!full) t.resize(708, 800);
                try captureCua(&t, dark, full, "active");
                a.cua.setStopped(true);
                try captureCua(&t, dark, full, "paused");
            }
            {
                try openWorkspaceChat(&a, &t, dark);
                defer {
                    t.deinit();
                    a.deinit();
                }
                a.settings.setText("surface", "opaque");
                a.cua.setTurnInput(true);
                if (full) a.setFullScreen(true);
                t.resize(if (full) 1440 else 960, if (full) 960 else 780);
                try captureCua(&t, dark, full, "chat");
                if (!full) {
                    t.resize(546, 740);
                    try captureCua(&t, dark, full, "compact");
                    t.resize(960, 780);
                }
                try sendExternalAsk(&a, 9, "10", "{\"what\":\"whole_screen\",\"from\":\"Graff\"}");
                TestClock.t += 1;
                try captureCua(&t, dark, full, "approval");
                _ = a.cua.gate.take();
                try sendExternalAsk(&a, 9, "11", "{\"what\":\"whole_screen\",\"from\":\"WWWWWWWWWWWWWWWWWWWWWWWWWWWWWWWW\"}");
                TestClock.t += 1;
                try captureCua(&t, dark, full, "long");
                _ = a.cua.gate.take();
                if (!full) t.resize(546, 740);
                a.cua.setWholeScreen(true);
                a.cua.setInput(true);
                a.newTab();
                try captureCua(&t, dark, full, "draft");
            }
        }
    }
}

// Fresh local draft and a catalog long enough to push the old card below the fold.
fn onboardingDraft(a: *App, t: *ui.Tester, dark: bool) !void {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    TestClock.t = 800;
    PermProbe.reset(false, false);
    try openWorkspaceChat(a, t, dark);
    errdefer {
        t.deinit();
        a.deinit();
    }
    a.settings.setText("surface", "opaque");
    a.cua.read_perms = PermProbe.read;
    a.cua.ask_perm = PermProbe.ask;
    a.cua.reveal_app = PermProbe.reveal;
    a.cua.refreshPerms();
    a.device_id = try testing.allocator.dupe(u8, "d1");
    a.newTab();
    @import("app_agent.zig").setHarness(a, "graff");
    const catalog = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"graff","name":"Graff"},{"id":"codex"},{"id":"claude-code"},{"id":"cursor"},
        \\ {"id":"devin"},{"id":"grok"},{"id":"hermes"},{"id":"pi"},{"id":"opencode"},{"id":"antigravity"},{"id":"exo"}]
    , .{});
    defer catalog.deinit();
    agents_view.setList(a, catalog.value);
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
    a.engine.state = .connected;
    t.resize(960, 780);
    t.settle(0.3);
}

fn visibleAction(t: *ui.Tester, label: []const u8) !ui.Rect {
    const r = try controlBounds(t, label);
    try testing.expect(r.x >= 0 and r.y >= 0 and r.x + r.w <= t.size.w and r.y + r.h <= t.size.h);
    try testing.expect(r.h >= 32 and r.w >= 32);
    return r;
}

fn expectCard(a: *App, t: *ui.Tester, stopped: bool) !void {
    t.settle(0.3);
    try testing.expect(a.view.settings_open and a.settings.section == .harnesses);
    const header = try visibleAction(t, if (stopped) "Resume" else "Stop");
    try testing.expect(header.y < t.size.h / 2);
    if (!stopped) _ = try visibleAction(t, "Use example");
}

fn expectNoAction(a: *App) !void {
    try testing.expect(a.selected == null and PermProbe.last_ask == null and a.cua.gate.request == null);
    try testing.expect(!a.cua.hub.turn_input_grants.armed);
    try testing.expect(!a.cua.hub.policy.allow_input and !a.cua.hub.policy.allow_whole_screen);
    try testing.expect(a.cua.hub.log.calls == 0);
    for (a.engine.sent.items) |frame| {
        for ([_][]const u8{ "createChat", "QueueCommand", "QueueMessage", "list_apps" }) |token|
            try testing.expect(std.mem.indexOf(u8, frame, token) == null);
    }
}

test "cua onboarding: start from a blank Graff draft and edit an unsent example" {
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |full| {
            var a: App = undefined;
            var t: ui.Tester = undefined;
            try onboardingDraft(&a, &t, dark);
            defer {
                t.deinit();
                a.deinit();
            }
            if (full) {
                a.setFullScreen(true);
                t.resize(1440, 960);
                t.settle(0.3);
            }
            if (a.view.sidebar_open) {
                _ = t.shortcut(.{ .key = 'b', .cmd = true });
                t.settle(0.5);
            }
            try expectComputerUseDraft(&a, &t, true);
            try captureCua(&t, dark, full, "starter");
            _ = try visibleAction(&t, "Computer Use");
            try t.clickText("Computer Use");
            try expectCard(&a, &t, false);
            try captureCua(&t, dark, full, "onboarding");
            try testing.expect(t.containsText("no macOS permissions"));
            try testing.expectEqualStrings("", a.composer.text());
            try expectNoAction(&a);

            try t.clickText("Use example");
            t.settle(0.3);
            try testing.expect(!a.view.settings_open);
            for ([_][]const u8{ "Calculator", "list_apps", "running" }) |word|
                try testing.expect(std.mem.indexOf(u8, a.composer.text(), word) != null);
            // Graff defers MCP schemas. A bare "list_apps" is not a callable
            // tool on a clean session, whereas the qualified name loads it.
            try testing.expect(std.mem.indexOf(u8, a.composer.text(), "mcp__nanocua__list_apps") != null);
            try captureCua(&t, dark, full, "example");
            const before = a.composer.text().len;
            t.typeText("!");
            try testing.expectEqual(before + 1, a.composer.text().len);
            try expectNoAction(&a);
        }
    }
}

// The starter is a fallback for a hidden sidebar. Once armed or stopped,
// the status chip takes over in the conversation.
fn expectComputerUseDraft(a: *App, t: *ui.Tester, starter: bool) !void {
    var sidebar: usize = 0;
    var canvas: usize = 0;
    for (t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, "Computer Use")) continue;
        if (node.rect.x < a.view.sidebar_width) sidebar += 1 else canvas += 1;
    }
    try testing.expectEqual(@as(usize, @intFromBool(a.view.sidebar_open)), sidebar);
    try testing.expectEqual(@as(usize, @intFromBool(starter)), canvas);
}

test "cua onboarding: only idle local Graff offers a starter" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try onboardingDraft(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    try expectComputerUseDraft(&a, &t, false);
    _ = t.shortcut(.{ .key = 'b', .cmd = true });
    t.settle(0.5);
    try testing.expect(!a.view.sidebar_open);
    try expectComputerUseDraft(&a, &t, true);
    @import("app_agent.zig").setHarness(&a, "codex");
    t.settle(0.2);
    try testing.expect(!t.hasText("Computer Use"));
    @import("app_agent.zig").setHarness(&a, "graff");
    a.pickDraftDevice("remote");
    t.settle(0.2);
    try testing.expect(!t.hasText("Computer Use"));
    a.pickDraftDevice("d1");
    t.settle(0.2);
    try expectComputerUseDraft(&a, &t, true);
    _ = t.shortcut(.{ .key = 'b', .cmd = true });
    t.settle(0.5);
    try testing.expect(a.view.sidebar_open);
    try expectComputerUseDraft(&a, &t, false);
    a.cua.setTurnInput(true);
    t.settle(0.2);
    try testing.expect(t.containsText("Input armed"));
    try expectComputerUseDraft(&a, &t, false);
}

test "cua onboarding: search takes the user directly to the controls" {
    for ([_][]const u8{ "computer use", "accessibility", "Screen Recording", "whole screen", "nanocua", "click and type", "Allow clicking and typing" }) |query| {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try onboardingDraft(&a, &t, false);
        defer {
            t.deinit();
            a.deinit();
        }
        a.settings.setSection(.appearance);
        @import("view_settings.zig").open(&a);
        t.settle(0.2);
        t.typeText(query);
        t.settle(0.2);
        _ = try visibleAction(&t, "Computer Use");
        try t.clickText("Computer Use");
        try expectCard(&a, &t, false);
        try expectNoAction(&a);
    }
}

test "cua onboarding: stopped chip reveals Resume and blocks the example" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try onboardingDraft(&a, &t, true);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.setStopped(true);
    t.settle(0.3);
    try expectComputerUseDraft(&a, &t, false);
    try t.clickText("Computer Use · Stopped");
    try expectCard(&a, &t, true);
    if (t.hasText("Use example")) try t.clickText("Use example");
    t.settle(0.2);
    try testing.expect(a.cua.hub.policy.stopped);
    try testing.expectEqualStrings("", a.composer.text());
    try expectNoAction(&a);
}

test "cua onboarding: preserve an existing draft" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try onboardingDraft(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    a.settings.setSection(.harnesses);
    @import("view_settings.zig").open(&a);
    t.resize(1120, 2600);
    t.settle(0.3);
    try testing.expect(t.hasText("Use example"));
    const original = "Keep my notes 📝";
    a.composer.set(original);
    t.settle(0.2);
    if (t.hasText("Use example")) try t.clickText("Use example");
    t.settle(0.2);
    try testing.expectEqualStrings(original, a.composer.text());
    try expectNoAction(&a);
}

test "cua onboarding: an attachment alone protects a draft from the example" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try onboardingDraft(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    const attachments = @import("app_attachments.zig");
    try attachments.attachExisting(&a, "/synthetic/ملاحظات.txt");
    @import("view_settings.zig").openComputerUse(&a);
    t.settle(0.3);
    _ = try visibleAction(&t, "Stop");
    try testing.expect(!t.hasText("Use example"));
    try testing.expectEqual(@as(usize, 1), attachments.count(&a));
    try testing.expectEqualStrings("", a.composer.text());
    try expectNoAction(&a);
    attachments.clear(&a);
    try expectCard(&a, &t, false);
}

test "cua onboarding: return to the top after scrolling on a narrow Mac" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try onboardingDraft(&a, &t, true);
    defer {
        t.deinit();
        a.deinit();
    }
    t.resize(546, 740);
    t.settle(0.3);
    _ = try visibleAction(&t, "Computer Use");
    try t.clickText("Computer Use");
    try expectCard(&a, &t, false);
    const example = try visibleAction(&t, "Use example");
    t.scroll(example.x, example.y, -620);
    t.settle(0.4);
    if (t.findText("Stop")) |stop| try testing.expect(stop.y + stop.h < 0);
    @import("view_settings.zig").close(&a);
    t.settle(0.3);
    try t.clickText("Computer Use");
    try expectCard(&a, &t, false);
    try t.clickText("Use example");
    t.settle(0.3);
    try testing.expect(!a.view.settings_open and std.mem.indexOf(u8, a.composer.text(), "list_apps") != null);
    try expectNoAction(&a);
}

test "cua onboarding: explain and retry Accessibility until granted" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openSettingsAgents(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    PermProbe.reset(false, false);
    a.cua.read_perms = PermProbe.read;
    a.cua.ask_perm = PermProbe.ask;
    a.cua.refreshPerms();
    t.settle(0.2);
    const guidance = "Turn on Harness under Accessibility";
    try testing.expect(!t.containsText(guidance));
    try t.clickText("Allow…");
    t.settle(0.2);
    try testing.expectEqual(@as(?cua_host.Ask, .accessibility), PermProbe.last_ask);
    try testing.expect(t.containsText(guidance));
    PermProbe.last_ask = null;
    try t.clickText("Open Settings");
    t.settle(0.2);
    try testing.expectEqual(@as(?cua_host.Ask, .accessibility), PermProbe.last_ask);
    PermProbe.acc = true;
    TestClock.t += 1.1;
    t.settle(0.2);
    try testing.expect(a.cua.perms.accessibility and !a.cua.perms.screen);
    try testing.expect(!t.containsText(guidance) and !t.hasText("Open Settings"));
    try testing.expect(t.hasText("Allow…"));
}

test "cua onboarding: name the running app and current Mac pane before and after opening Settings" {
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |full| {
            var a: App = undefined;
            var t: ui.Tester = undefined;
            try openConnectionCard(&a, &t, dark, full, connection_scene);
            defer {
                t.deinit();
                a.deinit();
            }
            a.cua.permission_app = "Harness Preview";
            a.cua.accessibility_pane = "Device Control and Data Access";
            t.settle(0.2);
            const hint = "Turn on Harness Preview under Device Control and Data Access";
            try testing.expect(t.containsText(hint));
            try t.clickText("Allow…");
            t.moveTo(0, 0);
            t.settle(0.2);
            try captureCua(&t, dark, full, "permission");
            try testing.expect(t.containsText(hint));
            try testing.expect(t.hasText("Open Settings") and t.hasText("Show in Finder"));
            PermProbe.acc = true;
            TestClock.t += 1.1;
            t.settle(0.3);
            try testing.expect(!t.containsText(hint) and t.hasText("Allowed"));
            try testing.expect(!a.cua.hub.turn_input_grants.armed and !a.cua.perms.screen);
            const next = "Turn on “Allow clicking and typing”";
            try testing.expect(t.containsText(next));
            try captureCua(&t, dark, full, "next");
            try t.clickText("Allow clicking and typing");
            t.settle(0.2);
            try testing.expect(a.cua.hub.turn_input_grants.armed and !t.containsText(next));
            try t.clickText("Allow…");
            t.settle(0.2);
            try testing.expect(t.containsText("quit and reopen Harness Preview"));
        }
    }
}

test "cua walkthrough: capture Settings discovery and return with synthetic agents" {
    if (std.c.getenv("NANO_CUA_SNAP_DIR") == null) return;
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |full| {
            var a: App = undefined;
            var t: ui.Tester = undefined;
            try onboardingDraft(&a, &t, dark);
            defer {
                t.deinit();
                a.deinit();
            }
            a.setFullScreen(full);
            if (full) t.resize(1440, 960);
            if (a.view.sidebar_open) {
                _ = t.shortcut(.{ .key = 'b', .cmd = true });
                t.settle(0.5);
            }
            try expectComputerUseDraft(&a, &t, true);
            try captureCua(&t, dark, full, "starter");
            a.settings.setSection(.appearance);
            const settings = @import("view_settings.zig");
            settings.open(&a);
            t.settle(0.3);
            t.typeText("accessibility");
            try captureCua(&t, dark, full, "search");
            try t.clickText("Computer Use");
            t.moveTo(0, 0);
            try captureCua(&t, dark, full, "destination");
            try expectCard(&a, &t, false);
            try t.clickText("Allow…");
            t.moveTo(0, 0);
            try captureCua(&t, dark, full, "retry");
            PermProbe.acc = true;
            TestClock.t += 1.1;
            t.settle(0.3);
            try t.clickText("Allow…");
            t.moveTo(0, 0);
            try captureCua(&t, dark, full, "screen");
            PermProbe.scr = true;
            TestClock.t += 1.1;
            try captureCua(&t, dark, full, "allowed");
            settings.close(&a);
            a.cua.setStopped(true);
            t.settle(0.3);
            try t.clickText("Computer Use · Stopped");
            t.moveTo(0, 0);
            try captureCua(&t, dark, full, "stopped");
        }
    }
}

test "cua onboarding: the example tool works without input or either Mac permission" {
    var wire: Wire = .{ .gpa = testing.allocator };
    defer wire.deinit();
    var rec: Recorder = .{};
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try onboardingDraft(&a, &t, false);
    defer {
        t.deinit();
        a.deinit();
    }
    a.cua.hub.sink = .{ .ptr = &wire, .send = Wire.send };
    a.cua.hub.backend = .{ .ptr = &rec, .call = Recorder.call };
    try t.clickText("Computer Use");
    try expectCard(&a, &t, false);
    try t.clickText("Use example");
    t.settle(0.3);
    try expectNoAction(&a);

    // Simulate Graff's request separately, without sending the draft to a model.
    a.cua.hub.handleScoped(1,
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_apps","arguments":{}}}
    , true);
    try testing.expect(wire.saw("Calculator") and rec.calls == 1);
    a.cua.hub.handleScoped(1,
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"open_app","arguments":{"app":"Calculator"}}}
    , true);
    try testing.expectEqual(@as(usize, 1), rec.calls);
    try testing.expect(wire.saw("Input for this turn is off"));
    try testing.expect(PermProbe.last_ask == null and !a.cua.perms.accessibility and !a.cua.perms.screen);
    try testing.expect(!a.cua.isChipVisible());
}

test "cua onboarding: Stop cancels active and armed turns and Resume keeps them off" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try onboardingDraft(&a, &t, true);
    defer {
        t.deinit();
        a.deinit();
    }
    try t.clickText("Computer Use");
    try expectCard(&a, &t, false);
    try testing.expect(t.containsText("multiple actions across apps"));
    try testing.expect(t.containsText("text that apps share"));
    try t.clickText("Allow clicking and typing");
    t.settle(0.2);
    try testing.expect(!t.hasText("Use example"));
    const grants = &a.cua.hub.turn_input_grants;
    const token = grants.claim(testing.allocator, 1) orelse return error.ExpectedToken;
    defer token.release(testing.allocator);
    t.settle(0.3);
    try t.clickText("Allow input for another turn");
    try testing.expect(grants.armed and token.live.load(.acquire));
    a.cua.connected_agents = 1;
    try t.clickText("Stop");
    try expectCard(&a, &t, true);
    try testing.expect(t.containsText("Graff input is off"));
    try testing.expect(t.containsText("New requests blocked"));
    try testing.expect(!grants.armed and !token.live.load(.acquire));
    try t.clickText("Resume");
    try expectCard(&a, &t, false);
    try testing.expect(!t.containsText("New requests blocked"));
    try testing.expect(!a.cua.hub.policy.stopped and !grants.armed and grants.connections.count() == 0);
}

const embedded_server =
    \\[{"name":"nanocua","source":"shipped","transport":"stdio","origin":"harness","enabled":true,"state":"unknown"}]
;
const ready_server =
    \\[{"name":"nanocua","source":"shipped","transport":"stdio","origin":"harness","enabled":true,"state":"ready","tools":[{"name":"list_apps"}]}]
;

fn openConnectionCard(a: *App, t: *ui.Tester, dark: bool, full: bool, replies: []const u8) !void {
    try onboardingDraft(a, t, dark);
    errdefer {
        t.deinit();
        a.deinit();
    }
    const scene = try std.json.parseFromSlice(std.json.Value, a.gpa, replies, .{});
    a.engine.scene.?.deinit();
    a.engine.scene = scene;
    if (full) {
        a.setFullScreen(true);
        t.resize(1440, 960);
        t.settle(0.3);
    }
    try t.clickText("Computer Use");
    try expectCard(a, t, false);
    try expectConnectionCalls(a, 0, 0);
}

fn expectConnectionCalls(a: *App, lists: usize, reconnects: usize) !void {
    try expectNoAction(a);
    var seen_lists: usize = 0;
    var seen_reconnects: usize = 0;
    for (a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, a.gpa, frame, .{});
        defer parsed.deinit();
        const request = parsed.value.object;
        const method = request.get("method").?.string;
        if (std.mem.eql(u8, method, "ListMcpServers")) {
            const params = request.get("params").?.object;
            try testing.expect(!params.contains("cwd"));
            if (params.get("names")) |names| {
                try testing.expectEqual(1, names.array.items.len);
                try testing.expectEqualStrings("nanocua", names.array.items[0].string);
            }
            seen_lists += 1;
        } else if (std.mem.eql(u8, method, "McpServerAction")) {
            const params = request.get("params").?.object;
            try testing.expect(!params.contains("cwd"));
            try testing.expectEqualStrings("reconnect", params.get("action").?.string);
            try testing.expectEqualStrings("nanocua", params.get("name").?.string);
            seen_reconnects += 1;
        }
    }
    try testing.expectEqual(lists, seen_lists);
    try testing.expectEqual(reconnects, seen_reconnects);
}

const connection_ok = "Graff can reach Computer Use";
const connection_scene = "{\"ListMcpServers\":" ++ embedded_server ++ ",\"McpServerAction\":" ++ ready_server ++ "}";

// A click can rebuild the view several times in one frame. Intercept just
// the discovery reply before the next build pumps the scene's RPC queue.
fn clickHoldingDiscovery(a: *App, t: *ui.Tester) ![]u8 {
    const Hold = struct {
        app: *App,
        reply: ?[]u8 = null,

        fn view(h: *@This(), c: *ui.Context) void {
            const engine = &h.app.engine;
            const start = engine.sent.items.len;
            @import("view.zig").view(h.app, c);
            if (h.reply != null) return;
            for (engine.sent.items[start..]) |frame| {
                const req = std.json.parseFromSlice(std.json.Value, h.app.gpa, frame, .{}) catch continue;
                defer req.deinit();
                const method = req.value.object.get("method") orelse continue;
                if (!std.mem.eql(u8, method.string, "ListMcpServers")) continue;
                const id = req.value.object.get("id").?.integer;
                for (engine.queued.items, 0..) |raw, i| {
                    const response = std.json.parseFromSlice(std.json.Value, h.app.gpa, raw, .{}) catch continue;
                    defer response.deinit();
                    if (response.value.object.get("id").?.integer != id) continue;
                    h.reply = engine.queued.orderedRemove(i);
                    return;
                }
            }
        }
    };
    var hold: Hold = .{ .app = a };
    const previous = t.view;
    defer t.view = previous;
    t.view = .init(&hold, Hold.view);
    try t.clickText("Test connection");
    return hold.reply orelse error.MissingDiscovery;
}

test "cua connection: one explicit check verifies the embedded catalog without acting" {
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |full| {
            var a: App = undefined;
            var t: ui.Tester = undefined;
            try openConnectionCard(&a, &t, dark, full, connection_scene);
            defer {
                t.deinit();
                a.deinit();
            }
            _ = try visibleAction(&t, "Test connection");
            try testing.expect(!t.containsText(connection_ok));
            const reply = try clickHoldingDiscovery(&a, &t);
            defer a.gpa.free(reply);
            t.advance(0.1);
            try testing.expect(t.hasText("Testing…"));
            try t.clickText("Testing…");
            try expectConnectionCalls(&a, 1, 0);
            try a.engine.mux.dispatch(reply);
            t.advance(0.2);
            try expectConnectionCalls(&a, 1, 1);
            try testing.expect(t.containsText(connection_ok));
            try testing.expectEqualStrings("", a.composer.text());
            _ = try visibleAction(&t, "Test connection");
            _ = try visibleAction(&t, "Use example");
            try captureCua(&t, dark, full, "connection");
        }
    }
}

test "cua connection: respect disabled and custom servers and explain missing Graff support" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openConnectionCard(&a, &t, false, false,
        \\{"ListMcpServers":{"$seq":[
        \\ [],
        \\ [{"name":"nanocua","source":"shipped","transport":"stdio","origin":"harness","enabled":false,"state":"off"}],
        \\ [{"name":"nanocua","source":"shipped","transport":"stdio","origin":"harness","enabled":false,"state":"ready"}],
        \\ [{"name":"nanocua","source":"shipped","transport":"stdio","origin":"harness","enabled":true,"state":"opt_in"}],
        \\ [{"name":"nanocua","source":"global","transport":"stdio","origin":"harness","enabled":true,"state":"ready"}]
        \\]}}
    );
    defer {
        t.deinit();
        a.deinit();
    }
    for ([_][]const u8{ "Update Graff", "MCP servers", "MCP servers", "MCP servers", "MCP servers" }, 1..) |hint, i| {
        try t.clickText("Test connection");
        t.advance(0.2);
        try expectConnectionCalls(&a, i, 0);
        // "MCP servers" also appears in the navigation rail. Only the
        // Computer Use card's own guidance counts as an explanation.
        const title = t.findText("Computer Use") orelse return error.MissingCard;
        var explained = false;
        for (t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (node.rect.x >= title.x - 1 and std.mem.indexOf(u8, tx.str, hint) != null) {
                explained = true;
            },
            else => {},
        };
        try testing.expect(explained);
        try testing.expect(!t.containsText(connection_ok));
    }
}

test "cua connection: require a live app list tool and recover on retry" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openConnectionCard(
        &a,
        &t,
        true,
        false,
        "{\"ListMcpServers\":" ++ embedded_server ++ ",\"McpServerAction\":{\"$seq\":[" ++
            \\ {"$err":"synthetic handshake failure"},
            \\ [{"name":"nanocua","source":"shipped","transport":"stdio","origin":"harness","enabled":true,"state":"on_demand","tools":[{"name":"list_apps"}]}],
            \\ [{"name":"nanocua","source":"shipped","transport":"stdio","origin":"harness","enabled":true,"state":"ready","tools":[{"name":"another_tool"}]}],
        ++ ready_server ++ "]}}",
    );
    defer {
        t.deinit();
        a.deinit();
    }
    a.composer.set("Keep this question.");
    t.resize(546, 740);
    t.advance(0.2);
    for (1..5) |i| {
        _ = try visibleAction(&t, "Test connection");
        try t.clickText("Test connection");
        t.advance(0.2);
        try expectConnectionCalls(&a, i, i);
        try testing.expectEqualStrings("Keep this question.", a.composer.text());
        try testing.expectEqual(i == 4, t.containsText(connection_ok));
        try testing.expectEqual(i != 4, t.containsText("try again") or t.containsText("Try again"));
    }
}

test "cua connection: Stop blocks pending discovery" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openConnectionCard(&a, &t, true, false, connection_scene);
    defer {
        t.deinit();
        a.deinit();
    }
    const reply = try clickHoldingDiscovery(&a, &t);
    defer a.gpa.free(reply);
    t.advance(0.1);
    try t.clickText("Stop");
    try a.engine.mux.dispatch(reply);
    t.advance(0.2);
    try testing.expect(a.cua.hub.policy.stopped);
    try testing.expect(!t.hasText("Test connection") and !t.containsText(connection_ok));
    _ = try visibleAction(&t, "Resume");
    try expectConnectionCalls(&a, 1, 0);
}

test "cua connection: expire discovery at the deadline and ignore a stale reply during retry" {
    var a: App = undefined;
    var t: ui.Tester = undefined;
    try openConnectionCard(&a, &t, false, false, connection_scene);
    defer {
        t.deinit();
        a.deinit();
    }
    // The reply can arrive at the deadline before the next redraw.
    const late = try clickHoldingDiscovery(&a, &t);
    defer a.gpa.free(late);
    TestClock.t += 15;
    try a.engine.mux.dispatch(late);
    t.advance(0.2);
    try expectConnectionCalls(&a, 1, 0);
    try testing.expect(t.containsText("too long"));

    // A silent server also times out. Its reply cannot complete a new check.
    const stale = try clickHoldingDiscovery(&a, &t);
    defer a.gpa.free(stale);
    TestClock.t += 15;
    t.advance(0.2);
    try testing.expect(t.containsText("too long"));
    const retry = try clickHoldingDiscovery(&a, &t);
    defer a.gpa.free(retry);
    try a.engine.mux.dispatch(stale);
    t.advance(0.2);
    try testing.expect(t.hasText("Testing…"));
    try expectConnectionCalls(&a, 3, 0);
    try a.engine.mux.dispatch(retry);
    t.advance(0.2);
    try expectConnectionCalls(&a, 3, 1);
    try testing.expect(t.containsText(connection_ok));
    TestClock.t += 30;
    t.advance(0.2);
    try testing.expect(!t.containsText(connection_ok));
}

// Test the confirmation itself. The matching input switch is already present
// farther down the card even before the user has checked the connection.
fn hasConnectionHint(t: *ui.Tester, needle: []const u8) bool {
    const accessibility = t.findText("Accessibility") orelse return false;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (n.rect.y < accessibility.y and std.mem.indexOf(u8, tx.str, needle) != null) return true,
        else => {},
    };
    return false;
}

test "cua connection: next steps distinguish Accessibility from a Graff turn" {
    for ([_]f32{ 546, 960 }) |width| {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openConnectionCard(&a, &t, width == 546, false, connection_scene);
        defer {
            t.deinit();
            a.deinit();
        }
        t.resize(width, 740);
        t.advance(0.2);
        try t.clickText("Test connection");
        t.advance(0.2);
        const turn = "Allow clicking and typing";
        try testing.expect(t.containsText(connection_ok));
        try testing.expect(hasConnectionHint(&t, "Turn on Accessibility"));
        try testing.expect(!hasConnectionHint(&t, turn));
        try testing.expect(!a.cua.perms.accessibility and !t.hasText("Allowed"));
        try expectConnectionCalls(&a, 1, 1);

        PermProbe.acc = true;
        TestClock.t += 1.1;
        t.advance(0.2);
        try testing.expect(t.containsText(connection_ok));
        try testing.expect(!hasConnectionHint(&t, "Turn on Accessibility"));
        try testing.expect(hasConnectionHint(&t, turn));
        try testing.expect(t.hasText(turn));
        try testing.expect(a.cua.perms.accessibility and !a.cua.perms.screen);
        try expectConnectionCalls(&a, 1, 1);
    }
}

test "cua connection: next steps reveal the app in Finder only on request" {
    for ([_]f32{ 546, 960 }) |width| {
        var a: App = undefined;
        var t: ui.Tester = undefined;
        try openConnectionCard(&a, &t, width == 546, false, connection_scene);
        defer {
            t.deinit();
            a.deinit();
        }
        t.resize(width, 740);
        t.advance(0.2);
        try t.clickText("Test connection");
        t.advance(0.2);
        try testing.expect(!t.hasText("Show in Finder"));
        try t.clickText("Allow…");
        t.advance(0.2);
        try testing.expectEqual(@as(?cua_host.Ask, .accessibility), PermProbe.last_ask);
        PermProbe.last_ask = null;
        try testing.expectEqual(0, PermProbe.reveals);
        _ = try visibleAction(&t, "Open Settings");
        _ = try visibleAction(&t, "Show in Finder");
        try t.clickText("Show in Finder");
        t.advance(0.2);
        try testing.expectEqual(1, PermProbe.reveals);
        try testing.expect(!a.cua.perms.accessibility and !t.hasText("Allowed"));
        try expectConnectionCalls(&a, 1, 1);

        PermProbe.acc = true;
        TestClock.t += 1.1;
        t.advance(0.2);
        try testing.expect(!t.hasText("Show in Finder") and !t.hasText("Open Settings"));
        try testing.expectEqual(1, PermProbe.reveals);
        try expectConnectionCalls(&a, 1, 1);
    }
}
