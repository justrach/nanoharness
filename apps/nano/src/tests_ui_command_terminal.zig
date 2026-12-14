//! Offscreen regression: a finished shell fence offers Review, runs only on
//! confirmation, and reopens the same PTY without sending input to chat.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;
const actions = @import("app_actions.zig");
const source = "printf 'Synthetic prompt: '; read reply";
const fence = "```sh\n" ++ source ++ "\n```\n\n```python\nprint(42)\n```";

const Fixture = struct {
    a: App,
    capability: bool = true,

    fn draw(f: *Fixture, c: *ui.Context) void {
        const k = @import("theme.zig").colors(false);
        c.theme = @import("theme.zig").ui(false);
        const col = ui.div(c).column().sizeFull().p(12).bg(k.shell);
        defer col.end();
        const markdown = @import("view_markdown.zig");
        if (f.capability) markdown.withCommandBlocks(c, k, fence, &f.a, "chat", null) else markdown.withLinks(c, k, fence, &f.a, "chat");
        @import("view_actions.zig").dock(c, &f.a, k);
        @import("view_actions.zig").overlays(c, &f.a, k);
    }
};

fn capture(t: *ui.Tester, name: []const u8) !void {
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    var path: [4096]u8 = undefined;
    try t.screenshot(try std.fmt.bufPrint(&path, "{s}/{s}.png", .{ std.mem.span(dir), name }));
}

fn buttonCount(t: *ui.Tester, label: []const u8) usize {
    var n: usize = 0;
    for (t.ctx.a11y_items.items) |item| n += @intFromBool(std.mem.eql(u8, item.label, label));
    return n;
}

fn buttonRect(t: *ui.Tester, label: []const u8) !ui.Rect {
    for (t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, label)) return t.ctx.node(item.node_index).rect;
    }
    return error.NoTerminalButton;
}

fn clickButton(t: *ui.Tester, label: []const u8) !void {
    const r = try buttonRect(t, label);
    t.click(r.x + r.w / 2, r.y + r.h / 2);
    t.settle(0.1);
}

fn expectTarget(t: *ui.Tester, label: []const u8) !ui.Rect {
    const r = try buttonRect(t, label);
    try testing.expect(r.w >= 32 and r.h >= 32);
    try testing.expect(r.x >= 0 and r.x + r.w <= t.ctx.size.w);
    try testing.expect(r.y >= 0 and r.y + r.h <= t.ctx.size.h);
    return r;
}

fn methodCount(a: *const App, method: []const u8) !usize {
    var total: usize = 0;
    for (a.engine.sent.items) |raw| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, raw, .{});
        defer parsed.deinit();
        const m = parsed.value.object.get("method") orelse continue;
        total += @intFromBool(std.mem.eql(u8, m.string, method));
    }
    return total;
}

fn lastParams(a: *const App) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, testing.allocator, a.engine.sent.items[a.engine.sent.items.len - 1], .{});
}

test "transcript command review, input, and reopening use the same local terminal" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    @import("theme.zig").registerFonts();
    var f: Fixture = .{ .a = .init(testing.allocator, testing.io, 1) };
    defer f.a.deinit();
    f.a.offscreen = true;
    f.a.device_id = try f.a.gpa.dupe(u8, "local");
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[ {"id":"chat","deviceId":"local","title":"Synthetic","cwd":"/synthetic/worktree"},
        \\  {"id":"other","deviceId":"remote","title":"Other","cwd":"/synthetic/other"} ]
    , .{});
    defer chats.deinit();
    try f.a.chats.replace(chats.value);
    f.a.openChat("chat", null);
    f.a.engine.scene = try std.json.parseFromSlice(std.json.Value, f.a.gpa,
        \\{"OpenLocalCommandTerminal":{"id":"synthetic-pty"},"SubscribeTerminal":{},"WriteTerminal":{},"CloseTerminal":{}}
    , .{});
    f.a.engine.state = .connected;

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 800, .height = 650, .dark = false });
    defer t.deinit();
    t.settle(0.25);
    try testing.expectEqual(@as(usize, 1), buttonCount(&t, "Review command to run"));
    f.capability = false;
    t.frame();
    try testing.expectEqual(@as(usize, 0), buttonCount(&t, "Review command to run"));
    try capture(&t, "command-terminal-before");
    f.capability = true;
    t.frame();
    try clickButton(&t, "Review command to run");
    try testing.expect(t.hasText("Review command"));
    try testing.expectEqual(@as(usize, 0), try methodCount(&f.a, "OpenLocalCommandTerminal"));
    try t.clickText("Cancel");
    try testing.expectEqual(@as(usize, 0), try methodCount(&f.a, "OpenLocalCommandTerminal"));

    try clickButton(&t, "Review command to run");
    try t.clickText("Run in terminal");
    try testing.expectEqual(@as(usize, 1), try methodCount(&f.a, "OpenLocalCommandTerminal"));
    {
        const parsed = try lastParams(&f.a);
        defer parsed.deinit();
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("/synthetic/worktree", params.get("cwd").?.string);
        try testing.expectEqualStrings("sh", params.get("command").?.object.get("shell").?.string);
        try testing.expectEqualStrings(source, std.mem.trimEnd(u8, params.get("command").?.object.get("source").?.string, "\n"));
        try testing.expect(params.get("targetDeviceId") == null);
    }
    _ = f.a.engine.pump();
    const watch = f.a.actions.runs.items[0].watch orelse return error.NoTerminalSubscription;
    var frame_buf: [256]u8 = undefined;
    try f.a.engine.mux.dispatch(try std.fmt.bufPrint(&frame_buf, "{{\"id\":{d},\"item\":{{\"type\":\"data\",\"data\":\"U3ludGhldGljIHByb21wdDog\"}}}}", .{watch}));
    t.settle(0.1);
    try testing.expect(t.hasText("Synthetic prompt: "));
    try capture(&t, "command-terminal-after");
    t.typeText("reply\n");
    {
        const parsed = try lastParams(&f.a);
        defer parsed.deinit();
        try testing.expectEqualStrings("WriteTerminal", parsed.value.object.get("method").?.string);
        const params = parsed.value.object.get("params").?.object;
        try testing.expectEqualStrings("synthetic-pty", params.get("terminalId").?.string);
        try testing.expectEqualStrings("cmVwbHk=", params.get("data").?.string);
    }
    t.key(.enter);
    // The engine may handle concurrent RPCs out of order; hold Return until
    // the pending text write has been acknowledged.
    try testing.expectEqual(@as(usize, 1), try methodCount(&f.a, "WriteTerminal"));
    _ = f.a.engine.pump();
    try testing.expectEqual(@as(usize, 2), try methodCount(&f.a, "WriteTerminal"));
    {
        const parsed = try lastParams(&f.a);
        defer parsed.deinit();
        try testing.expectEqualStrings("DQ==", parsed.value.object.get("params").?.object.get("data").?.string);
    }
    try testing.expect(!t.hasText("reply"));
    f.a.actions.dock_open = false;
    t.frame();
    try clickButton(&t, "Open command terminal");
    try testing.expect(t.hasText("Synthetic prompt: "));
    try testing.expectEqual(@as(usize, 1), try methodCount(&f.a, "OpenLocalCommandTerminal"));
    try testing.expect(actions.commandCwd(&f.a, "other") == null);
    actions.closeRun(&f.a, 0);
    try testing.expectEqual(@as(usize, 1), try methodCount(&f.a, "CloseTerminal"));
}

test "agent terminal handoff is reviewed and uses only the local PTY dock" {
    if (builtin.os.tag != .macos and builtin.os.tag != .linux) return error.SkipZigTest;
    @import("theme.zig").registerFonts();
    var f: Fixture = .{ .a = .init(testing.allocator, testing.io, 1), .capability = false };
    defer f.a.deinit();
    f.a.offscreen = true;
    f.a.device_id = try f.a.gpa.dupe(u8, "local");
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[ {"id":"chat","spaceId":"project","deviceId":"local","title":"Synthetic","cwd":"/synthetic/project"},
        \\  {"id":"other","spaceId":"project","deviceId":"local","title":"Other","cwd":"/synthetic/project"} ]
    , .{});
    defer chats.deinit();
    try f.a.chats.replace(chats.value);
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"project","deviceId":"local","path":"/synthetic/project"}]
    , .{});
    defer spaces.deinit();
    try f.a.spaces.replace(spaces.value);
    f.a.openChat("chat", null);
    f.a.engine.scene = try std.json.parseFromSlice(std.json.Value, f.a.gpa,
        \\{"GetAgentTerminalHandoff":{"chatId":"chat","id":"proposal","cwd":"/synthetic/project","command":"[\"/bin/sh\",\"-c\",\"synthetic\"]","prompt":"Now: "},
        \\ "ApproveAgentTerminalHandoff":{"id":"synthetic-pty"},"SubscribeAgentTerminal":{},"WriteAgentTerminal":{},"CloseAgentTerminal":{}}
    , .{});
    f.a.engine.state = .connected;
    _ = f.a.tick(1);
    _ = f.a.engine.pump();

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 800, .height = 650, .dark = false });
    defer t.deinit();
    t.settle(0.25);
    try testing.expectEqual(@as(usize, 0), buttonCount(&t, dismiss_notice));
    try testing.expect(!t.hasText("View output"));
    try t.clickText("Review terminal request");
    try testing.expect(t.hasText("Review agent terminal request"));
    try testing.expectEqual(@as(usize, 0), try methodCount(&f.a, "ApproveAgentTerminalHandoff"));
    t.key(.escape);
    try testing.expect(!t.hasText("Review agent terminal request"));
    try t.clickText("Review terminal request");
    try t.clickText("Run in terminal");
    _ = f.a.engine.pump();
    t.settle(0.1);
    try testing.expect(t.hasText("Running"));
    const watch = f.a.actions.runs.items[0].watch orelse return error.NoTerminalSubscription;
    var buf: [256]u8 = undefined;
    try f.a.engine.mux.dispatch(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":{{\"type\":\"data\",\"data\":\"Tm8=\"}}}}", .{watch}));
    try f.a.engine.mux.dispatch(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":{{\"type\":\"data\",\"data\":\"dzog\"}}}}", .{watch}));
    t.settle(0.1);
    try testing.expect(t.hasText("Waiting for input"));
    try testing.expect(t.hasText("Now: "));
    t.typeText("sample");
    t.key(.enter);
    _ = f.a.engine.pump();
    _ = f.a.engine.pump();
    t.settle(0.1);
    try testing.expect(t.hasText("Running"));
    try testing.expectEqual(@as(usize, 2), try methodCount(&f.a, "WriteAgentTerminal"));
    try testing.expectEqual(@as(usize, 0), try methodCount(&f.a, "WriteTerminal"));
    try testing.expect(!t.hasText("sample"));
    try f.a.engine.mux.dispatch(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":{{\"type\":\"exit\",\"exitCode\":0}}}}", .{watch}));
    t.settle(0.1);
    try testing.expect(t.hasText("Done"));
    f.a.openChat("other", null);
    t.settle(0.1);
    try testing.expect(!t.hasText("Review terminal request"));
    try testing.expect(!t.hasText("Now: "));
    f.a.openChat("chat", null);
    t.settle(0.1);
    try testing.expect(t.hasText("Done"));
    try testing.expectEqual(@as(usize, 1), try methodCount(&f.a, "ApproveAgentTerminalHandoff"));
    try testing.expectEqual(@as(usize, 0), try methodCount(&f.a, "OpenLocalCommandTerminal"));
    try clickButton(&t, "Close Agent terminal");
    try testing.expectEqual(@as(usize, 1), try methodCount(&f.a, "CloseAgentTerminal"));
    try testing.expectEqual(@as(usize, 0), f.a.actions.runs.items.len);
}

const dismiss_notice = "Dismiss terminal notice";

fn finishedAgent(a: *App, id: []const u8, code: i64) !void {
    const gpa = a.gpa;
    try a.actions.runs.append(gpa, .{
        .chat = try gpa.dupe(u8, "chat"),
        .terminal = try gpa.dupe(u8, id),
        .name = try gpa.dupe(u8, "Agent terminal"),
        .agent = .{
            .id = try gpa.dupe(u8, id),
            .command = try gpa.dupe(u8, "check-links --verbose"),
            .prompt = &.{},
        },
        .log = .{ .gpa = gpa, .palette = a.ansi },
        .exited = code,
    });
}

fn expectFailedNotice(t: *ui.Tester) !void {
    try testing.expect(t.hasText("Failed") and t.hasText("Exit 1") and t.hasText("View output"));
    try testing.expect(!t.hasText("Open agent terminal"));
    try testing.expect(!t.containsText("check-links") and !t.containsText("Bookmark missing"));
    var error_ink = false;
    for (t.ctx.nodes.items) |node| {
        if (node.content != .text) continue;
        const text = node.content.text;
        if (std.mem.eql(u8, text.str, "Failed")) error_ink = std.meta.eql(text.style.color, t.ctx.theme.danger);
    }
    try testing.expect(error_ink);
    const code = t.findText("Exit 1") orelse return error.MissingExitCode;
    const output = try expectTarget(t, "View output");
    const dismiss = try expectTarget(t, dismiss_notice);
    try testing.expect(code.x + code.w <= output.x and output.x + output.w <= dismiss.x);
    try testing.expect(dismiss.x - (output.x + output.w) <= 16 and t.ctx.size.w - (dismiss.x + dismiss.w) <= 32);
    try testing.expect(@abs(output.y + output.h / 2 - (dismiss.y + dismiss.h / 2)) <= 1);
}

test "agent terminal dismisses only the finished notice and leaves its output available" {
    const theme = @import("theme.zig");
    const dockHeight = @import("view_actions.zig").dockHeight;
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.device_id = try a.gpa.dupe(u8, "local");
    a.settings.setText("surface", "opaque");
    const chats = try std.json.parseFromSlice(std.json.Value, a.gpa,
        \\[{"id":"chat","deviceId":"local","title":"Check bookmarks"},{"id":"other","deviceId":"local","title":"Reading list"}]
    , .{});
    defer chats.deinit();
    try a.chats.replace(chats.value);
    a.openChat("chat", null);
    a.composer.set("Keep this draft");
    a.view.sidebar_open = false;
    try finishedAgent(&a, "first", 0);
    try finishedAgent(&a, "second", 1);
    a.actions.dock_active = 1;
    a.actions.runs.items[1].log.feed("Bookmark missing");
    var t: ui.Tester = undefined;
    try t.init(a.gpa, .init(&a, @import("view.zig").view), .{ .width = 840, .height = 620, .theme = theme.ui(false) });
    defer t.deinit();
    for ([_]bool{ false, true }) |dark| {
        a.dark = dark;
        t.theme = theme.ui(dark);
        for ([_]bool{ false, true }) |full| {
            a.view.full_screen = full;
            t.resize(if (full) 1280 else 840, if (full) 800 else 620);
            t.settle(0.5);
            var buf: [64]u8 = undefined;
            try capture(&t, try std.fmt.bufPrint(&buf, "notice-{s}-{s}", .{ if (dark) "dark" else "light", if (full) "full" else "window" }));
            actions.toggleDock(&a);
            t.settle(0.2);
            try capture(&t, try std.fmt.bufPrint(&buf, "dock-{s}-{s}", .{ if (dark) "dark" else "light", if (full) "full" else "window" }));
            actions.toggleDock(&a);
            t.settle(0.2);
        }
    }
    a.view.full_screen = false;
    t.resize(390, 640);
    t.settle(0.5);
    try capture(&t, "notice-compact");
    actions.toggleDock(&a);
    t.settle(0.2);
    try capture(&t, "dock-compact");
    actions.toggleDock(&a);
    t.settle(0.2);
    try expectFailedNotice(&t);
    try testing.expectEqual(@as(f32, 34), dockHeight(&a));
    try testing.expectEqual(@as(usize, 1), buttonCount(&t, dismiss_notice));
    a.actions.dock_active = 0;
    try clickButton(&t, "View output");
    try testing.expect(t.hasText("Bookmark missing") and t.hasText("check-links --verbose"));
    try testing.expect(!t.hasText("Terminal is not accepting input"));
    try testing.expectEqual(@as(usize, 0), buttonCount(&t, "Focus terminal input"));
    try testing.expectEqual(@as(usize, 0), buttonCount(&t, dismiss_notice));
    try testing.expectEqual(@as(usize, 2), buttonCount(&t, "Close Agent terminal"));
    const close = try expectTarget(&t, "Close Agent terminal");
    const hide = try expectTarget(&t, "Hide terminal");
    try testing.expect(close.x + close.w <= hide.x and t.ctx.size.w - (hide.x + hide.w) <= 32);
    t.moveTo(close.x + close.w / 2, close.y + close.h / 2);
    t.advance(0.8);
    try testing.expectEqualStrings("Close Agent terminal", t.tooltipText() orelse return error.NoCloseTooltip);
    t.moveTo(hide.x + hide.w / 2, hide.y + hide.h / 2);
    t.advance(0.8);
    const tip = @import("view_tooltip.zig").withKey(&t.ctx, &a.settings, "Hide terminal", "toggleTerminal");
    try testing.expectEqualStrings(tip, t.tooltipText() orelse return error.NoHideTooltip);
    try clickButton(&t, "Hide terminal");
    try testing.expect(!a.actions.dock_open);
    try expectFailedNotice(&t);
    try clickButton(&t, dismiss_notice);
    try capture(&t, "notice-dismissed");
    try testing.expect(!t.hasText("View output") and !t.hasText("Open agent terminal"));
    try testing.expectEqual(@as(f32, 0), dockHeight(&a));
    try testing.expectEqualStrings("Keep this draft", a.composer.text());
    try testing.expectEqual(@as(usize, 2), a.actions.runs.items.len);
    try testing.expectEqual(@as(usize, 0), try methodCount(&a, "CloseAgentTerminal"));

    a.openChat("other", null);
    t.settle(0.2);
    a.openChat("chat", null);
    t.settle(0.2);
    try testing.expect(!t.hasText("View output") and !t.hasText("Open agent terminal"));
    actions.toggleDock(&a);
    t.settle(0.2);
    try testing.expect(t.hasText("Bookmark missing"));
    actions.toggleDock(&a);
    t.settle(0.2);
    try testing.expectEqual(@as(f32, 0), dockHeight(&a));

    try finishedAgent(&a, "third", 0);
    const third = &a.actions.runs.items[2];
    third.exited = null;
    third.watch = 1;
    for ([_]bool{ false, true }) |waiting| {
        third.agent.?.waiting = waiting;
        t.settle(0.2);
        try testing.expect(t.hasText(if (waiting) "Waiting for input" else "Running"));
        try testing.expect(t.hasText("Open agent terminal") and !t.hasText("View output"));
        try testing.expectEqual(@as(usize, 0), buttonCount(&t, dismiss_notice));
    }
    third.watch = null;
    third.exited = 0;
    t.settle(0.2);
    try testing.expect(t.hasText("Done") and t.hasText("View output"));
    try clickButton(&t, dismiss_notice);
    try testing.expectEqual(@as(f32, 0), dockHeight(&a));

    // The latest run may be beyond the visible tab strip. Show its tab
    // and its own close control alongside the newly selected output.
    try finishedAgent(&a, "fourth", 0);
    a.actions.runs.items[3].log.feed("Fourth visible output");
    a.actions.dock_active = 0;
    t.settle(0.2);
    try clickButton(&t, "View output");
    t.settle(0.5);
    try capture(&t, "dock-overflow");
    try testing.expect(t.hasText("Fourth visible output"));
    const panel_toggle = try expectTarget(&t, "Hide terminal");
    var last_close: ?ui.Rect = null;
    for (t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, "Close Agent terminal")) last_close = t.ctx.node(item.node_index).rect;
    }
    const target = last_close orelse return error.NoCloseTarget;
    try testing.expect(target.x >= 0 and target.x + target.w <= panel_toggle.x);
    t.click(target.x + target.w / 2, target.y + target.h / 2);
    t.settle(0.2);
    try testing.expectEqual(@as(usize, 3), a.actions.runs.items.len);
    try testing.expect(!t.hasText("Fourth visible output"));
}
