//! Synthetic terminal and usage-window scenarios in docs/test-plans/workflow-jobs.md.
const std = @import("std");
const testing = std.testing;
const jobs = @import("workflow_jobs.zig");
const actions = @import("app_actions.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;

test "workflow jobs stop requires a live local terminal in this chat" {
    const live: actions.Run = .{
        .name = &.{},
        .chat = @constCast("a"),
        .terminal = @constCast("managed-pty"),
        .block = 9,
        .watch = 7,
        .log = .{ .gpa = testing.allocator, .palette = undefined },
    };
    try testing.expect(jobs.canStop(&live, "a", true));
    try testing.expect(!jobs.canStop(&live, "a", false));
    try testing.expect(!jobs.canStop(&live, "b", true));
    try testing.expect(!jobs.canStop(&live, null, true));
    var other = live;
    other.host = @constCast("remote");
    try testing.expect(!jobs.canStop(&other, "a", true));
    other = live;
    other.chat = null;
    try testing.expect(!jobs.canStop(&other, "a", true));
    other = live;
    other.terminal = &.{};
    try testing.expect(!jobs.canStop(&other, "a", true));
    other = live;
    other.opening = 3;
    try testing.expect(!jobs.canStop(&other, "a", true));
    other = live;
    other.watch = null;
    try testing.expect(!jobs.canStop(&other, "a", true));
    other = live;
    other.exited = 0;
    try testing.expect(!jobs.canStop(&other, "a", true));
    other.exited = 1;
    try testing.expect(!jobs.canStop(&other, "a", true));
}

test "workflow jobs preview follows the terminal tail" {
    var log: @import("termlog.zig").Log = .{ .gpa = testing.allocator, .palette = @splat(.transparent) };
    defer log.deinit();
    try testing.expectEqualStrings("", jobs.outputTail(&log, 80));
    log.feed("old line\n\x1b[32mReady\x1b[0m\n\n");
    try testing.expectEqualStrings("Ready", jobs.outputTail(&log, 80));
    const prefix: [1024]u8 = @splat('a');
    log.feed(&prefix);
    log.feed("界ok");
    try testing.expectEqualStrings("界ok", jobs.outputTail(&log, 5));
    try testing.expectEqualStrings("ok", jobs.outputTail(&log, 4));
    try testing.expectEqualStrings("", jobs.outputTail(&log, 0));
}

test "workflow jobs idle chat shows output and stops only its agent terminal" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const a = &h.a;
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, a.gpa,
        \\{"CloseAgentTerminal":{},"CloseTerminal":{}}
    , .{});
    a.engine.state = .connected;
    for ([_][]const u8{ "older", "selected" }, 0..) |id, i| {
        try a.actions.runs.append(a.gpa, .{
            .name = try a.gpa.dupe(u8, "Agent terminal"),
            .chat = try a.gpa.dupe(u8, "a"),
            .terminal = try a.gpa.dupe(u8, id),
            .agent = .{
                .id = try a.gpa.dupe(u8, id),
                .command = try a.gpa.dupe(u8, "preview"),
                .prompt = &.{},
            },
            .watch = 9000 + i,
            .log = .{ .gpa = a.gpa, .palette = a.ansi },
        });
    }
    a.actions.runs.items[1].log.feed("Starting\nListening on port 4321\n");
    h.t.settle(0.2);
    try testing.expect(h.t.containsText("Listening on port 4321"));
    a.openChat("b", null);
    h.t.settle(0.2);
    try testing.expect(!h.t.containsText("Listening on port 4321"));
    try testing.expect(!h.t.hasText("Stop process"));
    a.openChat("a", null);
    h.t.settle(0.2);
    try h.t.clickText("Open agent terminal");
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Listening on port 4321"));
    try testing.expectEqual(@as(usize, 1), a.actions.dock_active);
    try h.t.clickText("Stop process");
    h.t.settle(0.2);
    var closes: usize = 0;
    for (a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        const method = obj.get("method") orelse continue;
        try testing.expect(!std.mem.eql(u8, method.string, "CloseTerminal"));
        if (!std.mem.eql(u8, method.string, "CloseAgentTerminal")) continue;
        closes += 1;
        const params = obj.get("params").?.object;
        try testing.expectEqualStrings("a", params.get("chatId").?.string);
        try testing.expectEqualStrings("selected", params.get("terminalId").?.string);
    }
    try testing.expectEqual(@as(usize, 1), closes);
    try testing.expectEqualStrings("older", a.actions.runs.items[0].terminal);
}

test "workflow jobs reminder fires once at reset or after sleep" {
    var reminder: jobs.Reminder = .{};
    try testing.expect(!reminder.takeDue(1000));
    try testing.expect(reminder.arm(2000, 1000));
    try testing.expect(!reminder.takeDue(1999));
    try testing.expect(reminder.takeDue(2000));
    try testing.expect(!reminder.takeDue(2000));
    try testing.expect(!reminder.takeDue(2001));
    try testing.expect(reminder.arm(3000, 2001));
    try testing.expect(reminder.takeDue(5000));
    try testing.expect(!reminder.takeDue(5001));
}

test "workflow jobs reminder rejects stale times and respects cancellation" {
    var reminder: jobs.Reminder = .{};
    try testing.expect(!reminder.arm(null, 1000));
    try testing.expect(!reminder.arm(999, 1000));
    try testing.expect(!reminder.arm(1000, 1000));
    try testing.expect(!reminder.takeDue(1000));
    try testing.expect(reminder.arm(1001, 1000));
    reminder.cancel();
    reminder.cancel();
    try testing.expect(!reminder.takeDue(1001));
    try testing.expect(!reminder.takeDue(5000));
}
