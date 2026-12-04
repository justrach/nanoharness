//! Computer use on the desktop, driven headlessly with made-up chats and a
//! scene engine: Settings › MCP servers' switch, and the indication over the
//! composer while an agent acts in an app, with its Stop.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const settings_view = @import("view_settings.zig");
const cu = @import("app_computer_use.zig");

fn scene(h: *Harness, text: []const u8) !void {
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
}

fn applyJson(h: *Harness, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    cu.apply(&h.a, parsed.value);
}

/// Frames sent with `method`.
fn sentWith(h: *Harness, method: []const u8) usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        var needle: [96]u8 = undefined;
        const q = std.fmt.bufPrint(&needle, "\"method\":\"{s}\"", .{method}) catch continue;
        if (std.mem.indexOf(u8, frame, q) != null) n += 1;
    }
    return n;
}

fn lastSent(h: *Harness, method: []const u8) ?[]const u8 {
    var i = h.a.engine.sent.items.len;
    while (i > 0) {
        i -= 1;
        const frame = h.a.engine.sent.items[i];
        var needle: [96]u8 = undefined;
        const q = std.fmt.bufPrint(&needle, "\"method\":\"{s}\"", .{method}) catch return null;
        if (std.mem.indexOf(u8, frame, q) != null) return frame;
    }
    return null;
}

/// The rect of the first text node that is exactly `s`.
fn textRect(t: *ui.Tester, s: []const u8) ?ui.Rect {
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) return n.rect,
        else => {},
    };
    return null;
}

/// Clicks the "Stop" drawn on the same line as `beside`.
fn clickStopBeside(t: *ui.Tester, beside: []const u8) !void {
    const anchor = textRect(t, beside) orelse return error.IndicatorMissing;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "Stop") and @abs((n.rect.y + n.rect.h / 2) - (anchor.y + anchor.h / 2)) < 14) {
            t.click(n.rect.x + n.rect.w / 2, n.rect.y + n.rect.h / 2);
            return;
        },
        else => {},
    };
    return error.StopMissing;
}

fn snap(h: *Harness, name: []const u8) !void {
    const dir = std.c.getenv("NANO_COMPUTER_USE_SNAP_DIR") orelse return;
    var path: [1024]u8 = undefined;
    try h.t.screenshot(try std.fmt.bufPrint(&path, "{s}/{s}.png", .{ std.mem.span(dir), name }));
}

test "computer use: the switch is a Mac's alone" {
    try testing.expect(cu.cardShown(.macos));
    for ([_]std.Target.Os.Tag{ .linux, .windows, .ios, .freebsd }) |os| try testing.expect(!cu.cardShown(os));
}

test "computer use: the indication names the chat and the app" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("Synthetic notes is using Notes", cu.indicatorText(&buf, "Synthetic notes", "Notes"));
    try testing.expectEqualStrings("Synthetic notes is using an app", cu.indicatorText(&buf, "Synthetic notes", null));
    try testing.expectEqualStrings("A chat is using Notes", cu.indicatorText(&buf, "", "Notes"));
    // A long title is cut to fit, never past the buffer.
    var small: [24]u8 = undefined;
    const cut = cu.indicatorText(&small, "A very long synthetic chat title indeed", "Notes");
    try testing.expect(cut.len <= small.len);
    try testing.expect(std.unicode.utf8ValidateSlice(cut));
}

test "computer use: Settings › MCP servers switches it, and the words follow the state" {
    if (!cu.cardShown(@import("builtin").os.tag)) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.engine.state = .connected;
    try scene(&h,
        \\{"GetComputerUse":{"supported":true,"enabled":true,"active":[]},
        \\ "SetComputerUse":{"supported":true,"enabled":false,"active":[]},
        \\ "ListMcpServers":[]}
    );
    settings_view.open(&h.a);
    h.a.settings.setSection(.mcp);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Computer use"));
    try testing.expect(h.t.hasText(cu.on_caption));
    try testing.expectEqual(@as(usize, 1), sentWith(&h, "GetComputerUse"));
    try snap(&h, "after-settings-on");

    try h.t.clickText("Computer use");
    h.t.settle(1);
    const frame = lastSent(&h, "SetComputerUse") orelse return error.NotSent;
    try testing.expect(std.mem.indexOf(u8, frame, "\"enabled\":false") != null);
    try testing.expect(h.t.hasText(cu.off_caption));
    try testing.expect(!h.t.hasText(cu.on_caption));
    try testing.expect(!h.a.computer_use.enabled);
    try snap(&h, "after-settings-off");

    // Back on: the engine's word is what shows.
    try scene(&h,
        \\{"SetComputerUse":{"supported":true,"enabled":true,"active":[]}}
    );
    try h.t.clickText("Computer use");
    h.t.settle(1);
    try testing.expect(h.t.hasText(cu.on_caption));
    try testing.expectEqual(@as(usize, 2), sentWith(&h, "SetComputerUse"));
}

test "computer use: a failed switch says so and keeps the old state" {
    if (!cu.cardShown(@import("builtin").os.tag)) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.engine.state = .connected;
    try scene(&h,
        \\{"GetComputerUse":{"supported":true,"enabled":true,"active":[]},
        \\ "SetComputerUse":{"$err":"Couldn't save the setting: disk full"},
        \\ "ListMcpServers":[]}
    );
    settings_view.open(&h.a);
    h.a.settings.setSection(.mcp);
    h.t.settle(1);
    try h.t.clickText("Computer use");
    h.t.settle(1);
    try testing.expect(h.t.containsText("Couldn't save the setting: disk full"));
    try testing.expect(h.a.computer_use.enabled);
    try testing.expect(h.t.hasText(cu.on_caption));
}

test "computer use: an agent acting shows over the composer in every chat, and Stop stops it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.engine.state = .connected;
    try scene(&h,
        \\{"ComputerUseStop":{"supported":true,"enabled":true,"active":[]},
        \\ "QueueCommand":{"commandId":"cmd-1"}}
    );
    try testing.expect(!h.t.containsText("is using"));
    try applyJson(&h,
        \\{"supported":true,"enabled":true,"active":[{"chatId":"a","app":"Notes","tool":"click","atMs":1}]}
    );
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("Alpha is using Notes"));
    try snap(&h, "after-indicator");

    // Another chat open: still shown, still naming Alpha.
    h.a.openChat("b", null);
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("Alpha is using Notes"));

    try clickStopBeside(&h.t, "Alpha is using Notes");
    h.t.settle(0.5);
    const stop = lastSent(&h, "ComputerUseStop") orelse return error.StopNotSent;
    try testing.expect(std.mem.indexOf(u8, stop, "\"chatId\":\"a\"") != null);
    const interrupt = lastSent(&h, "QueueCommand") orelse return error.InterruptNotSent;
    try testing.expect(std.mem.indexOf(u8, interrupt, "\"chatId\":\"a\"") != null);
    try testing.expect(std.mem.indexOf(u8, interrupt, "\"interrupt\"") != null);
    // Gone at once, not after the engine's next word.
    try testing.expect(!h.t.containsText("is using"));
}

test "computer use: nothing acting, nothing shown; reading isn't acting" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try applyJson(&h,
        \\{"supported":true,"enabled":true,"active":[]}
    );
    h.t.settle(0.5);
    try testing.expect(!h.t.containsText("is using"));
    // A reply naming a chat this window doesn't know still shows, generically.
    try applyJson(&h,
        \\{"supported":true,"enabled":true,"active":[{"chatId":"zzz","tool":"scroll","atMs":1}]}
    );
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("A chat is using an app"));
    // A reply whose list can't be read shows nobody acting, never a stale name.
    try applyJson(&h, "{\"active\":7}");
    h.t.settle(0.5);
    try testing.expect(h.a.computer_use.active.items.len == 0);
}
