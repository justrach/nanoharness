//! Synthetic screen coordinates, in points. Y increases down the screen.
const std = @import("std");
const testing = std.testing;
const measure = @import("workflow_scroll.zig").measure;

test "workflow scroll catches a completed reply jumping and settling between pulls" {
    const still: [7]f32 = @splat(612);
    const actual = [_]f32{ 612, 605, 609, 612, 612, 612, 612 };
    const motion = try measure(&actual, &still);
    try testing.expectEqual(@as(f32, 7), motion.peak);
    try testing.expectEqual(@as(f32, 7), motion.reverse);
    try testing.expectEqual(@as(f32, 7), motion.deviation);
    try testing.expectEqual(@as(f32, 0), motion.travel);
}

test "workflow scroll counts repeated subpoint reversals throughout a long stream" {
    const natural = [_]f32{ 574, 569, 569, 564, 564, 559, 559, 554, 554 };
    const actual = [_]f32{ 574, 569, 569.5, 564, 564.5, 559, 559.5, 554, 554 };
    const motion = try measure(&actual, &natural);
    try testing.expectEqual(@as(f32, 5.5), motion.peak);
    try testing.expectEqual(@as(f32, 1.5), motion.reverse);
    try testing.expectEqual(@as(f32, 0.5), motion.deviation);
    try testing.expectEqual(@as(f32, 20), motion.travel);
}

test "workflow scroll accepts a short stream filling the viewport before following" {
    const natural = [_]f32{ 510, 510, 510, 510, 509, 506, 502, 497, 491, 484 };
    const motion = try measure(&natural, &natural);
    try testing.expectEqual(@as(f32, 7), motion.peak);
    try testing.expectEqual(@as(f32, 0), motion.reverse);
    try testing.expectEqual(@as(f32, 0), motion.deviation);
    try testing.expectEqual(@as(f32, 26), motion.travel);
}

test "workflow scroll detects a narrow tool row arriving one frame early" {
    // Both traces glide up 39 points with the same peak and no reversal.
    const natural = [_]f32{ 552, 552, 549, 543, 534, 525, 519, 515, 513 };
    const actual = [_]f32{ 552, 549, 543, 534, 525, 519, 515, 513, 513 };
    const motion = try measure(&actual, &natural);
    try testing.expectEqual(@as(f32, 9), motion.peak);
    try testing.expectEqual(@as(f32, 0), motion.reverse);
    try testing.expectEqual(@as(f32, 9), motion.deviation);
    try testing.expectEqual(@as(f32, 39), motion.travel);
}

test "workflow scroll measures a downward step from an offset initial frame" {
    // Two frames suffice. A correction can shrink the initial error while
    // moving down the screen, so the peak is positive and travel negative.
    const motion = try measure(&.{ 512, 518.5 }, &.{ 520, 520 });
    try testing.expectEqual(@as(f32, 6.5), motion.peak);
    try testing.expectEqual(@as(f32, 6.5), motion.reverse);
    try testing.expectEqual(@as(f32, 8), motion.deviation);
    try testing.expectEqual(@as(f32, -6.5), motion.travel);
}

test "workflow scroll rejects missing frames instead of reporting no jitter" {
    const pair = [_]f32{ 540, 540 };
    try testing.expectError(error.IncompleteReplay, measure(&.{}, &.{}));
    try testing.expectError(error.IncompleteReplay, measure(pair[0..1], pair[0..1]));
    try testing.expectError(error.IncompleteReplay, measure(&pair, &.{ 540, 540, 540 }));
    try testing.expectError(error.IncompleteReplay, measure(&.{ 540, 540, 540 }, &pair));
}

test "workflow scroll rejects nonfinite positions in either replay" {
    const still = [_]f32{ 500, 500, 500 };
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32) }) |invalid| {
        for (0..still.len) |i| {
            var broken = still;
            broken[i] = invalid;
            try testing.expectError(error.InvalidPosition, measure(&broken, &still));
            try testing.expectError(error.InvalidPosition, measure(&still, &broken));
        }
    }
}

const ui = @import("nanoui").ui;
const bounce = @import("tests_scroll_bounce.zig");
const Scenario = enum { short, long, tools, completed };

const marker = "Orchard gate";
const tools = [_][]const u8{
    \\,{"id":"gate","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"orchard.md"}}
    ,
    \\,{"id":"spring","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"spring.md"}}
    ,
    \\,{"id":"summer","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"summer.md"}}
    ,
    \\,{"id":"autumn","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"autumn.md"}}
    ,
};

fn showTools(f: *bounce.Fixture, count: usize) !void {
    const parts = try std.mem.concat(testing.allocator, u8, tools[0..count]);
    defer testing.allocator.free(parts);
    try bounce.liveWorkWithParagraphs(f, 0, parts);
}

fn anchorY(t: *ui.Tester, scenario: Scenario) !f32 {
    // Track a unique line that predates the first gesture, even as new
    // lines arrive below it. On the tool card this is the first file.
    const line = t.findText(if (scenario == .tools) "orchard.md" else marker) orelse return error.MissingAnchor;
    try testing.expect(line.y >= 0 and line.y + line.h <= t.size.h);
    return line.y;
}

// Rest a finger between changes, release, coast and wait two frames.
fn pull(t: *ui.Tester, frame: usize) void {
    switch (frame % 12) {
        0 => bounce.gesture(t, .began, -16),
        1 => bounce.gesture(t, .changed, -5),
        3 => bounce.gesture(t, .changed, -43),
        4 => bounce.gesture(t, .changed, -125),
        5 => bounce.gesture(t, .ended, 0),
        6 => bounce.gesture(t, .momentum, -80),
        7 => bounce.gesture(t, .momentum, -32),
        8 => bounce.gesture(t, .momentum, -9),
        9 => bounce.gesture(t, .momentum, -2),
        else => t.frame(),
    }
}

fn replay(scenario: Scenario, hz: usize, with_input: bool, trace: []f32) !void {
    var f: bounce.Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    f.a.settings.set(.transcript_compact_mode, true);
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    if (scenario != .short) try bounce.appendLines(&f, 32);
    if (scenario == .tools) {
        try showTools(&f, 1);
    } else {
        try bounce.appendText(&f, "\n\n" ++ marker);
    }

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, bounce.Fixture.draw), .{
        .width = if (scenario == .tools) 548 else 1000,
        .height = 700,
        .dark = true,
    });
    defer t.deinit();
    t.dt = 1 / @as(f32, @floatFromInt(hz));
    t.settle(1);
    t.scroll(500, 350, -9000);
    t.advance(0.25);
    if (scenario == .completed) {
        entries[entries.len - 1].status = .complete;
        t.advance(1);
    }
    try testing.expect(f.a.view.reply_anchors.contains(f.box));
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
    try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 0.1);

    trace[0] = try anchorY(&t, scenario);
    const interval = hz / 10;
    for (trace[1..], 0..) |*sample, i| {
        errdefer std.debug.print("{s} at {d} Hz, input {}, frame {d}\n", .{ @tagName(scenario), hz, with_input, i + 1 });
        // Identical updates every 100 ms. Keep sampling after the last
        // change to catch a delayed spring.
        if (i % interval == 0) {
            const burst = i / interval;
            switch (scenario) {
                .short, .long => if (burst < 12) try bounce.appendText(&f, "\n\nAnother orchard opens."),
                .tools => if (burst + 1 < tools.len) try showTools(&f, burst + 2),
                .completed => {},
            }
        }
        const before = t.time;
        if (with_input) pull(&t, i) else t.frame();
        try testing.expectEqual(before + t.dt, t.time);
        try testing.expect(t.ctx.scroll_follow.get(f.box).?);
        try testing.expectEqual(@as(f32, 0), t.ctx.overscroll.get(f.box) orelse 0);
        sample.* = try anchorY(&t, scenario);
    }
    if (scenario == .tools) try testing.expect(t.hasText("autumn.md"));
    try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 0.1);
}

fn compareReplays(scenario: Scenario) !void {
    for ([_]usize{ 60, 120 }) |hz| {
        const frames = hz / 10;
        const bursts: usize = switch (scenario) {
            .short, .long => 12,
            .tools => tools.len - 1,
            .completed => 6,
        };
        const count = 1 + (bursts + 2) * frames;
        var actual: [1 + 14 * 12]f32 = undefined;
        var reference: [actual.len]f32 = undefined;
        try replay(scenario, hz, false, reference[0..count]);
        try replay(scenario, hz, true, actual[0..count]);
        const motion = try measure(actual[0..count], reference[0..count]);
        errdefer std.debug.print("{s} at {d} Hz: {any}\n", .{ @tagName(scenario), hz, motion });
        try testing.expect(motion.deviation <= 0.1);
        try testing.expect(motion.reverse <= 0.1);
        if (scenario == .completed) {
            try testing.expect(motion.peak <= 0.1 and @abs(motion.travel) <= 0.1);
        } else {
            // Even an identical jump in both runs must fail. A paragraph
            // or tool row should glide over a tenth of a second.
            try testing.expect(motion.peak < 60 / @as(f32, @floatFromInt(frames)));
            try testing.expect(motion.travel > 20);
            if (scenario == .short) try testing.expectApproxEqAbs(actual[0], actual[frames], 0.1);
            if (scenario == .long) try testing.expect(actual[0] > actual[frames] + 10);
        }
    }
}

test "workflow scroll replays repeated pulls as a short answer fills the viewport" {
    try compareReplays(.short);
}

test "workflow scroll replays repeated pulls on a long streaming answer" {
    try compareReplays(.long);
}

test "workflow scroll replays repeated pulls while narrow tool rows arrive" {
    try compareReplays(.tools);
}

test "workflow scroll replays repeated pulls at a completed answer" {
    try compareReplays(.completed);
}
