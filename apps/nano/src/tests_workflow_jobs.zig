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
    h.snap("process-preview");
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
    h.snap("process-dock");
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

test "workflow jobs failed stop preserves the watch and successful retry keeps the log" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const a = &h.a;
    a.engine.state = .connected;
    try a.actions.runs.append(a.gpa, .{
        .name = try a.gpa.dupe(u8, "Shell"),
        .chat = try a.gpa.dupe(u8, "a"),
        .terminal = try a.gpa.dupe(u8, "local-shell"),
        .block = 7,
        .watch = 9001,
        .log = .{ .gpa = a.gpa, .palette = a.ansi },
    });
    const run = &a.actions.runs.items[0];
    run.log.feed("Server started\n");
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Server started"));
    try testing.expect(h.t.hasText("Open terminal"));
    // Record only this action. The initial UI draw also asks for project data.
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, a.gpa,
        \\{"CloseTerminal":{"$seq":[{"$err":"Terminal unavailable"},{}]}}
    , .{});
    actions.stopProcess(a, 0);
    try testing.expect(run.stopping != null);
    actions.stopProcess(a, 0);
    actions.closeRun(a, 0);
    try testing.expectEqual(@as(usize, 1), a.engine.sent.items.len);
    try testing.expect(a.engine.pump());
    try testing.expect(!run.stopped);
    try testing.expect(std.mem.indexOf(u8, a.noticeText().?, "Terminal unavailable") != null);
    try testing.expect(jobs.canStop(run, a.selected, true));
    actions.stopProcess(a, 0);
    try testing.expect(a.engine.pump());
    try testing.expect(run.stopped and run.watch == null and run.stopping == null);
    try testing.expectEqualStrings("Server started", jobs.outputTail(&run.log, 80));
    actions.closeRun(a, 0);
    try testing.expectEqual(@as(usize, 2), a.engine.sent.items.len);
    for (a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const obj = parsed.value.object;
        try testing.expectEqualStrings("CloseTerminal", obj.get("method").?.string);
        const params = obj.get("params").?.object;
        try testing.expectEqualStrings("local-shell", params.get("terminalId").?.string);
        try testing.expect(params.get("targetDeviceId") == null);
    }
}

test "workflow jobs clock wakes for the earliest reminder and never retries a request" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const a = &h.a;
    const reminders = &a.view.accounts.reminders;
    var later = jobs.Alarm.init(null, "Provider", "example", "Weekly");
    var sooner = jobs.Alarm.init(null, "Provider", "example", "Session");
    try testing.expect(later.timer.arm(4000, 1000));
    try testing.expect(sooner.timer.arm(2000, 1000));
    try reminders.append(a.gpa, later);
    try reminders.append(a.gpa, sooner);
    const sent = a.engine.sent.items.len;
    try testing.expectEqual(@as(?f64, 51), jobs.tickAt(a, 50, 1000));
    try testing.expectEqual(@as(?f64, 53), jobs.tickAt(a, 51, 2000));
    try testing.expectEqualStrings("Provider · Session reached its scheduled reset time.", a.noticeText().?);
    a.clearNotice();
    try testing.expectEqual(@as(?f64, 53), jobs.tickAt(a, 51, 2000));
    try testing.expect(a.noticeText() == null);
    try testing.expect(jobs.tickAt(a, 52, 5000) == null);
    try testing.expectEqualStrings("Provider · Weekly reached its scheduled reset time.", a.noticeText().?);
    try testing.expectEqual(@as(usize, 0), reminders.items.len);
    try testing.expectEqual(sent, a.engine.sent.items.len);
}

test "workflow jobs waking after two resets reports both to the foreground user" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const a = &h.a;
    const reminders = &a.view.accounts.reminders;
    for ([_][]const u8{ "Weekly", "Session" }, [_]i64{ 4000, 2000 }) |label, reset| {
        var alarm = jobs.Alarm.init(null, "Provider", "example", label);
        try testing.expect(alarm.timer.arm(reset, 1000));
        try reminders.append(a.gpa, alarm);
    }
    const sent = a.engine.sent.items.len;
    try testing.expect(jobs.tickAt(a, 50, 5000) == null);
    const notice = a.noticeText() orelse return error.MissingReminder;
    try testing.expect(std.mem.indexOf(u8, notice, "Weekly") != null);
    try testing.expect(std.mem.indexOf(u8, notice, "Session") != null);
    try testing.expectEqual(0, reminders.items.len);
    a.clearNotice();
    try testing.expect(jobs.tickAt(a, 51, 6000) == null);
    try testing.expect(a.noticeText() == null);
    try testing.expectEqual(sent, a.engine.sent.items.len);
}
