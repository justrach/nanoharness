//! Native gestures through the production transcript. The top stretches,
//! while a downward gesture at the bottom leaves the last line in place.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

pub const Fixture = struct {
    a: App,
    box: u64 = 0,

    pub fn draw(f: *@This(), c: *ui.Context) void {
        f.a.markdown_cache.beginFrame();
        f.box = @import("view_transcript.zig").entries(c, &f.a, @import("theme.zig").colors(true), &f.a.transcript, c.size.w, false, 0).box;
    }

    pub fn init(f: *@This()) !void {
        @import("theme.zig").registerFonts();
        f.* = .{ .a = .init(testing.allocator, testing.io, 1) };
        errdefer f.a.deinit();
        f.a.openChat("synthetic-bounce", null);
        var json: std.ArrayList(u8) = .empty;
        defer json.deinit(testing.allocator);
        try json.appendSlice(testing.allocator, "{\"reset\":[");
        for (0..24) |i| {
            if (i > 0) try json.appendSlice(testing.allocator, ",");
            try json.print(testing.allocator,
                \\{{"id":"reply-{d}","role":"assistant","status":"complete","parts":[{{"id":"text","kind":"text","text":"## Synthetic reply {d}\n\nA completed conversation still responds to native trackpad gestures at its bottom edge.\n\nAnother paragraph keeps this fixture taller than the viewport."}}]}}
            , .{ i, i });
        }
        try json.appendSlice(testing.allocator, "]}");
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json.items, .{});
        defer parsed.deinit();
        try f.a.transcript.apply(parsed.value);
    }

    fn bodyY(f: *const @This(), t: *ui.Tester) f32 {
        for (t.ctx.nodes.items) |n| {
            if (n.id == f.box) return t.ctx.node(n.first_child).rect.y;
        }
        unreachable;
    }
};

fn warm(f: *Fixture, t: *ui.Tester) !void {
    try t.init(testing.allocator, .init(f, Fixture.draw), .{ .width = 1000, .height = 700, .dark = true });
    t.settle(2);
    try testing.expect(t.ctx.scroll_max.get(f.box).? > 700);
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
}

/// Match AppKit's existing phase ownership, including its persistent holding
/// bit: clearEdges resets the per-frame phase, not fingers still on the pad.
pub fn gesture(t: *ui.Tester, phase: ui.ScrollPhase, dy: f32) void {
    t.ctx.input.precise = true;
    t.ctx.input.scroll_phase = phase;
    t.ctx.scroll_holding = phase == .began or phase == .changed;
    if (dy != 0) {
        t.scroll(500, 350, dy);
    } else t.frame();
}

fn overscroll(f: *const Fixture, t: *const ui.Tester) f32 {
    return t.ctx.overscroll.get(f.box) orelse 0;
}

fn scrollToTop(f: *Fixture, t: *ui.Tester) !void {
    t.scroll(500, 350, 20_000);
    // Let the scrollbar's idle timer expire before testing spring wakeups.
    t.advance(2);
    try testing.expectEqual(@as(f32, 0), t.ctx.scroll.get(f.box).?);
    try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
}

test "transcript scroll bounce at the top starts responsively and increasingly resists long pulls" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    var t: ui.Tester = undefined;
    try warm(&f, &t);
    defer t.deinit();
    try scrollToTop(&f, &t);
    const base = f.bodyY(&t);
    gesture(&t, .began, 40);
    const first = -overscroll(&f, &t);
    // The old linear 0.35 multiplier moved only 14pt. A small pull should
    // feel attached to the fingers, then stiffen instead of running away.
    try testing.expect(first > 18 and first < 24);
    try testing.expectApproxEqAbs(base + first, f.bodyY(&t), 0.1);
    try testing.expectEqual(@as(f32, 0), t.ctx.scroll.get(f.box).?);
    try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
    gesture(&t, .changed, 40);
    const second = -overscroll(&f, &t);
    try testing.expect(second > first);
    try testing.expect(second - first < first);
    // A frame between native events must not begin the return spring.
    t.frame();
    try testing.expectApproxEqAbs(second, -overscroll(&f, &t), 0.001);
    gesture(&t, .changed, -80);
    try testing.expectApproxEqAbs(@as(f32, 0), overscroll(&f, &t), 0.001);
    gesture(&t, .changed, 80);
    // Native event coalescing must not change the resistance curve.
    try testing.expectApproxEqAbs(second, -overscroll(&f, &t), 0.001);
}

test "transcript scroll bounce bounds top displacement and springs home without idle wakeups" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    var t: ui.Tester = undefined;
    try warm(&f, &t);
    defer t.deinit();
    try scrollToTop(&f, &t);
    const base = f.bodyY(&t);
    gesture(&t, .began, 20_000);
    const pulled = -overscroll(&f, &t);
    try testing.expect(pulled > 100 and pulled <= 160);
    try testing.expectApproxEqAbs(base + pulled, f.bodyY(&t), 0.1);
    gesture(&t, .ended, 0);
    try testing.expect(-overscroll(&f, &t) > 0);
    try testing.expect(-overscroll(&f, &t) < pulled);
    try testing.expect(t.ctx.animating);
    t.settle(2);
    try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
    try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
    try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
    t.frame();
    try testing.expect(!t.ctx.animating);
    try testing.expect(t.ctx.frame_in == null);
}

test "transcript scroll bounce releases bottom follow immediately on upscroll" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    var t: ui.Tester = undefined;
    try warm(&f, &t);
    defer t.deinit();
    const max = t.ctx.scroll_max.get(f.box).?;
    gesture(&t, .began, -80);
    try testing.expectApproxEqAbs(@as(f32, 0), overscroll(&f, &t), 0.001);
    try testing.expectApproxEqAbs(max, t.ctx.scroll.get(f.box).?, 0.001);
    gesture(&t, .changed, 24);
    try testing.expectApproxEqAbs(max - 24, t.ctx.scroll.get(f.box).?, 0.01);
    try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
    try testing.expectApproxEqAbs(@as(f32, 0), overscroll(&f, &t), 0.001);
}

test "transcript scroll bounce leaves discrete wheels unbounced" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    var t: ui.Tester = undefined;
    try warm(&f, &t);
    defer t.deinit();
    const max = t.ctx.scroll_max.get(f.box).?;
    t.scroll(500, 350, -120);
    try testing.expectEqual(max, t.ctx.scroll.get(f.box).?);
    try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
    // No movement at the edge, even in the frame before layout clamps it.
    // Otherwise follow and anchor code see a phantom downward scroll.
    try testing.expect(!t.ctx.scrollMoved(f.box));
    t.scroll(500, 350, 24);
    try testing.expectEqual(max - 24, t.ctx.scroll.get(f.box).?);
    try testing.expect(t.ctx.scrollMoved(f.box));
    try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
}

test "transcript scroll bounce keeps a completed turn at the bottom under a held pull" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    // A live turn establishes a reply anchor which remains after completion.
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 1000, .height = 700, .dark = true });
    defer t.deinit();
    t.settle(1);
    entries[entries.len - 1].status = .complete;
    t.advance(1);
    try testing.expect(f.a.view.reply_anchors.contains(f.box));
    // The prompt starts anchored at the top. Follow to the very end,
    // including any extra room used to settle the completed answer.
    t.scroll(500, 350, 128);
    t.settle(1);
    t.scroll(500, 350, -9000);
    t.settle(1);
    const max = t.ctx.scroll_max.get(f.box).?;
    const base = f.bodyY(&t);
    try testing.expect(max > 700);
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
    try testing.expectApproxEqAbs(max, t.ctx.scroll.get(f.box).?, 0.1);

    gesture(&t, .began, -80);
    try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
    // Neither resting fingers nor new downward deltas should move text.
    for (0..8) |_| {
        t.frame();
        try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
        try testing.expectApproxEqAbs(max, t.ctx.scroll.get(f.box).?, 0.1);
    }
    for (0..6) |_| {
        gesture(&t, .changed, -7);
        try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
        try testing.expectApproxEqAbs(max, t.ctx.scroll.get(f.box).?, 0.1);
    }
    gesture(&t, .ended, 0);
    for (0..12) |_| {
        t.frame();
        try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
        try testing.expectApproxEqAbs(max, t.ctx.scroll.get(f.box).?, 0.1);
    }
    t.settle(2);
    try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
}

pub fn appendLines(f: *Fixture, lines: usize) !void {
    const line = "\n\nAnother line of the assistant's live answer arrives as the reader scrolls.";
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.ArrayList(u8) = .empty;
    for (0..lines) |_| try text.appendSlice(a, line);
    try appendText(f, text.items);
}

pub fn appendText(f: *Fixture, delta: []const u8) !void {
    const entries = f.a.transcript.entries.items;
    const tail = &entries[entries.len - 1];
    const part = &tail.parts.items[0];
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const frame = try std.json.Stringify.valueAlloc(a, .{ .append = .{.{
        .entry = tail.id,
        .part = part.id,
        .text = delta,
        .len = part.text.items.len + delta.len,
    }} }, .{});
    try f.a.transcript.apply(try std.json.parseFromSliceLeaky(std.json.Value, a, frame, .{}));
}

fn followGrowingTurn(initial_lines: usize) !void {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    if (initial_lines > 0) try appendLines(&f, initial_lines);
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 1000, .height = 700, .dark = true });
    defer t.deinit();
    t.settle(1);
    t.scroll(500, 350, 128);
    t.settle(1);
    t.scroll(500, 350, -9000);
    t.advance(1);
    try testing.expect(f.a.view.reply_anchors.contains(f.box));
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
    const initial_max = t.ctx.scroll_max.get(f.box).?;

    // A new line raises the maximum before the streaming spring catches up.
    // Small downward deltas during that gap are still following the reply.
    gesture(&t, .began, 0);
    var y = f.bodyY(&t);
    var detached: usize = 0;
    for (0..26) |i| {
        try appendLines(&f, 1 + i % 2);
        for ([_]f32{ 0, -6, -12, -24 }) |dy| {
            gesture(&t, .changed, dy);
            const next = f.bodyY(&t);
            try testing.expect(next <= y + 0.1);
            y = next;
            if (!t.ctx.scroll_follow.get(f.box).?) detached += 1;
        }
    }
    try testing.expect(t.ctx.scroll_max.get(f.box).? > initial_max + 300);
    try testing.expectEqual(0, detached);
    gesture(&t, .ended, 0);
    t.advance(1);
    try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 0.1);

    // Let one ordinary line arrive with no input. Catch up within a tenth
    // of a second without overshooting or shifting a settled line back.
    try appendLines(&f, 1);
    t.frame();
    const edge = t.ctx.scroll_max.get(f.box).?;
    const offset = t.ctx.scroll.get(f.box).?;
    try testing.expect(edge > offset + 10);
    t.advance(0.1);
    try testing.expectApproxEqAbs(edge, t.ctx.scroll.get(f.box).?, 1);
    // At large offsets a subpixel remainder can keep the spring drawing
    // forever. The cap itself must reach the edge before the next gesture.
    t.advance(0.9);
    try testing.expectEqual(edge, t.ctx.scroll_cap.get(f.box).?);

    // A second pull reaches the new bottom before the glide does. The
    // spring must not take that travel back, even one frame later.
    try appendLines(&f, 1);
    t.frame();
    const max = t.ctx.scroll_max.get(f.box).?;
    const gap = max - t.ctx.scroll.get(f.box).?;
    try testing.expect(gap > 10);
    gesture(&t, .began, -gap);
    try testing.expectApproxEqAbs(max, t.ctx.scroll.get(f.box).?, 0.1);
    t.frame();
    try testing.expectApproxEqAbs(max, t.ctx.scroll.get(f.box).?, 0.1);

    // A real reversal must still let the reader move up and stay there.
    gesture(&t, .changed, -24);
    gesture(&t, .changed, 96);
    gesture(&t, .ended, 0);
    try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
    const reading = f.bodyY(&t);
    try appendLines(&f, 2);
    t.advance(0.25);
    try testing.expectApproxEqAbs(reading, f.bodyY(&t), 0.1);
}

test "bottom pin a downward gesture at an already clamped turn resumes follow" {
    for ([_]bool{ false, true }) |trackpad| {
        var f: Fixture = undefined;
        try f.init();
        defer f.a.deinit();
        f.a.offscreen = false;
        const entries = f.a.transcript.entries.items;
        entries[entries.len - 2].role = .user;
        entries[entries.len - 1].status = .streaming;
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 1000, .height = 700, .dark = true });
        defer t.deinit();
        t.settle(1);
        try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
        try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 1);
        if (trackpad) {
            gesture(&t, .began, -8);
            gesture(&t, .ended, 0);
        } else t.scroll(500, 350, -8);
        t.settle(0.3);
        try appendLines(&f, 40);
        t.settle(1);
        try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 1);
        try testing.expect(t.ctx.scroll_follow.get(f.box).?);
    }
}

test "transcript scroll bounce keeps following a long streaming reply during downward pulls" {
    try followGrowingTurn(32);
}

test "transcript scroll bounce keeps following when a short streaming reply fills the viewport" {
    try followGrowingTurn(0);
}

fn lastReplyLine(t: *ui.Tester) !f32 {
    var y: ?f32 = null;
    for (t.ctx.nodes.items) |n| {
        if (n.content != .text) continue;
        if (std.mem.indexOf(u8, n.content.text.str, "Another line") != null) y = n.rect.y;
    }
    return y orelse error.MissingLastLine;
}

test "bottom pin shows the final answer on the first jump frame" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    var t: ui.Tester = undefined;
    try warm(&f, &t);
    defer t.deinit();
    try testing.expect(t.containsText("Synthetic reply 23"));
    t.scroll(500, 350, 1650);
    t.settle(1);
    try testing.expect(!t.containsText("Synthetic reply 23"));
    try t.ctx.scroll.put(t.ctx.gpa, f.box, std.math.floatMax(f32));
    try t.ctx.scroll_follow.put(t.ctx.gpa, f.box, true);
    t.frame();
    try testing.expect(t.containsText("Synthetic reply 23"));
}

fn warmStreaming(f: *Fixture, t: *ui.Tester) !void {
    try t.init(testing.allocator, .init(f, Fixture.draw), .{ .width = 1000, .height = 700, .dark = true });
    errdefer t.deinit();
    t.settle(1);
    t.scroll(500, 350, -9000);
    t.advance(1);
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
}

fn listAnchor(t: *ui.Tester) !ui.Rect {
    for (t.ctx.nodes.items) |n| {
        if (n.content == .text and std.mem.eql(u8, n.content.text.str, "Orchard gate")) return n.rect;
    }
    return error.MissingAnchor;
}

test "bottom pin keeps earlier items still when a numbered list reaches 100" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    var list: std.ArrayList(u8) = .empty;
    defer list.deinit(testing.allocator);
    try list.appendSlice(testing.allocator, "\n");
    for (1..99) |i| {
        // Narrow characters put some lines just on the edge of wrapping.
        const suffix: [64]u8 = @splat('i');
        try list.print(testing.allocator, "\n{d}. Fresh fruit beside the river, picked just as the morning sun comes up. {s}", .{ i, suffix[0 .. i % suffix.len] });
    }
    try list.appendSlice(testing.allocator, "\n99. Orchard gate");
    try appendText(&f, list.items);
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();
    const before = try listAnchor(&t);
    try appendText(&f, "\n100. Last stop");
    t.frame();
    const next = try listAnchor(&t);
    try testing.expect(next.y <= before.y + 0.1);
    try testing.expectApproxEqAbs(before.x, next.x, 0.1);
    try testing.expectApproxEqAbs(before.w, next.w, 0.1);

    entries[entries.len - 1].status = .complete;
    t.advance(0.25);
    const done = try listAnchor(&t);
    try testing.expectApproxEqAbs(before.x, done.x, 0.1);
    try testing.expectApproxEqAbs(before.w, done.w, 0.1);
}

test "bottom pin holds text through repeated downward pulls during and after streaming" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    const tail = &entries[entries.len - 1];
    tail.status = .streaming;
    try appendLines(&f, 32);
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();
    for (0..2) |pass| {
        if (pass == 1) {
            tail.status = .complete;
            t.advance(1);
        }
        const y = try lastReplyLine(&t);
        for (0..4) |_| {
            for ([_]ui.ScrollPhase{ .began, .changed, .changed, .ended, .momentum, .none }, [_]f32{ -16, -43, -125, 0, -56, 0 }) |phase, dy| {
                gesture(&t, phase, dy);
                try testing.expectApproxEqAbs(y, try lastReplyLine(&t), 0.1);
                try testing.expect(t.ctx.scroll_follow.get(f.box).?);
                try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
            }
        }
        gesture(&t, .began, 24);
        try testing.expectApproxEqAbs(y + 24, try lastReplyLine(&t), 0.1);
        try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
        gesture(&t, .changed, -24);
        gesture(&t, .ended, 0);
        t.advance(1);
        try testing.expectApproxEqAbs(y, try lastReplyLine(&t), 0.1);
    }
}

test "bottom pin does not rearm a fling with each arriving line" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    try appendLines(&f, 32);
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();
    const start = f.bodyY(&t);
    var y = start;
    for (0..8) |_| {
        try appendLines(&f, 1);
        t.frame();
        try testing.expect(t.ctx.scroll_max.get(f.box).? > t.ctx.scroll.get(f.box).? + 10);
        for ([_]f32{ -150, -80, -30, 0, 0, 0 }) |dy| {
            gesture(&t, .momentum, dy);
            try testing.expect(t.ctx.scroll_follow.get(f.box).?);
            try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
            const now = f.bodyY(&t);
            try testing.expect(now <= y + 0.1);
            y = now;
        }
    }
    try testing.expect(start - y > 100);
}

test "bottom pin returns from reading while a new paragraph arrives without reversing" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    try appendLines(&f, 32);
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();

    for ([_]f32{ 60, 120 }) |hz| {
        t.dt = 1 / hz;
        const y = try lastReplyLine(&t);
        gesture(&t, .began, 24);
        try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
        try testing.expectApproxEqAbs(y + 24, try lastReplyLine(&t), 0.1);
        // The wheel reaches the last measured bottom in the same frame
        // that layout discovers more text. Track the same line throughout.
        try appendText(&f, "\n\nThe next paragraph arrives.");
        gesture(&t, .changed, -40);
        var prev = try lastReplyLine(&t);
        var reversal: f32 = 0;
        for (0..16) |i| {
            if (i == 0) gesture(&t, .ended, 0) else t.frame();
            const now = try lastReplyLine(&t);
            reversal = @max(reversal, now - prev);
            prev = now;
            try testing.expect(t.ctx.scroll_follow.get(f.box).?);
        }
        try testing.expectApproxEqAbs(@as(f32, 0), reversal, 0.1);
        try testing.expect(y - prev > 10);
        try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 0.1);
    }
}

test "bottom pin distributes incoming lines across frames even under repeated scroll input" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    try appendLines(&f, 32);
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();

    // One line every 100 ms. A spring can be monotone but still move most
    // of a line in two frames, then stall until the next one arrives.
    for ([_]f32{ 60, 120 }) |hz| {
        t.dt = 1 / hz;
        const frames: usize = @intFromFloat(hz / 10);
        // A light first detent is smaller than a line. A hard fling crosses
        // the edge immediately, exercising the separate overscroll path.
        for ([_]ui.ScrollPhase{ .none, .began, .changed, .momentum, .none, .began, .began }, [_]f32{ -120, -120, -120, -120, -120, -9, -5 }) |phase, dy| {
            const start = f.bodyY(&t);
            try appendLines(&f, 1);
            t.frame();
            const distance = t.ctx.scroll_max.get(f.box).? - t.ctx.scroll.get(f.box).?;
            try testing.expect(distance > 10);
            const mean = distance / @as(f32, @floatFromInt(frames));
            var prev = start;
            for (0..frames) |i| {
                if (phase == .none and i < 2) t.frame() else gesture(&t, phase, dy);
                const y = f.bodyY(&t);
                try testing.expect(t.ctx.scroll_follow.get(f.box).?);
                try testing.expect(prev - y >= -0.1);
                try testing.expect(prev - y < 1.6 * mean);
                prev = y;
            }
            try testing.expectApproxEqAbs(start - distance, prev, 1);
        }
    }
}

fn liveWork(f: *Fixture, tail: []const u8) !void {
    return liveWorkWithParagraphs(f, 10, tail);
}

pub fn liveWorkWithParagraphs(f: *Fixture, paragraphs: usize, tail: []const u8) !void {
    var json: std.ArrayList(u8) = .empty;
    defer json.deinit(testing.allocator);
    try json.appendSlice(testing.allocator,
        \\{"upsert":[{"after":"reply-23","entry":{"id":"work","role":"assistant","status":"streaming","parts":[{"id":"why","kind":"reasoning","text":"
    );
    for (0..paragraphs) |_| try json.appendSlice(testing.allocator, "Compare each seasonal total with the notes in the index.\\n\\n");
    try json.appendSlice(testing.allocator, "Ready to compare.\"}");
    try json.appendSlice(testing.allocator, tail);
    try json.appendSlice(testing.allocator, "]}}]}");
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json.items, .{});
    defer parsed.deinit();
    try f.a.transcript.apply(parsed.value);
}

test "bottom pin keeps live reasoning in place when the first answer byte arrives" {
    for ([_]f32{ 60, 120 }) |hz| {
        var f: Fixture = undefined;
        try f.init();
        defer f.a.deinit();
        f.a.offscreen = false;
        f.a.settings.set(.transcript_compact_mode, true);
        const entries = f.a.transcript.entries.items;
        entries[entries.len - 1].role = .user;
        try liveWorkWithParagraphs(&f, 55,
            \\,{"id":"answer","kind":"text","text":""}
        );
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 548, .height = 717, .dark = true });
        defer t.deinit();
        t.dt = 1 / hz;
        t.settle(1);
        t.scroll(270, 350, -9000);
        t.advance(1);
        try testing.expect(t.ctx.scroll_follow.get(f.box).?);
        try testing.expect(t.containsText("Ready to compare."));
        var y = f.bodyY(&t);
        // A live ACP answer may reveal one byte for several frames before
        // showing the rest of the first burst. Repeat trackpad input at the edge.
        for ([_][]const u8{ "1", "1. Orchard gate opens for the winter market." }) |text| {
            var buf: [160]u8 = undefined;
            try liveWorkWithParagraphs(&f, 55, try std.fmt.bufPrint(&buf, ",{{\"id\":\"answer\",\"kind\":\"text\",\"text\":\"{s}\"}}", .{text}));
            for (0..18) |i| {
                if (i % 4 == 3) gesture(&t, .momentum, -9) else t.frame();
                const next = f.bodyY(&t);
                errdefer std.debug.print("reversed by {d} points at {d} Hz on frame {d}\n", .{ next - y, hz, i });
                try testing.expect(next <= y + 0.1);
                try testing.expect(t.ctx.scroll_follow.get(f.box).?);
                y = next;
            }
        }
        try testing.expect(t.containsText("Orchard gate opens"));

        var answer: std.ArrayList(u8) = .empty;
        defer answer.deinit(testing.allocator);
        try answer.appendSlice(testing.allocator,
            \\,{"id":"answer","kind":"text","text":"1. Orchard gate opens for the winter market.
        );
        for (2..46) |n| {
            try answer.print(testing.allocator, "\\n{d}. Another line of winter market copy wraps around the narrow poster beside the produce stand.", .{n});
            if (n % 5 != 0) continue;
            try answer.appendSlice(testing.allocator, "\"}");
            try liveWorkWithParagraphs(&f, 55, answer.items);
            answer.items.len -= 2;
            for (0..18) |frame| {
                if (frame % 3 == 1) gesture(&t, .changed, -26) else t.frame();
                try testing.expect(f.bodyY(&t) <= y + 0.1);
                y = f.bodyY(&t);
                try testing.expect(t.ctx.scroll_follow.get(f.box).?);
            }
        }
        gesture(&t, .ended, 0);
        t.advance(0.5);
        const replies = f.a.transcript.entries.items;
        replies[replies.len - 1].status = .complete;
        t.advance(2);
        const settled = try lastReplyLine(&t);
        try testing.expect(settled > 0 and settled < 717);
        for (0..8) |_| {
            for ([_]ui.ScrollPhase{ .began, .changed, .ended, .momentum }) |phase| {
                gesture(&t, phase, -30);
                try testing.expectApproxEqAbs(settled, try lastReplyLine(&t), 0.1);
                try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
            }
        }
    }
}

test "bottom pin starts from the visible command when long reasoning gives way to tools" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    f.a.settings.set(.transcript_compact_mode, true);
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    // There is already enough text in this turn to fill the viewport,
    // even after the reasoning disappears. Track its last visible line.
    try appendLines(&f, 24);
    try liveWork(&f, "");
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();
    t.dt = 1.0 / 120.0;
    const before = t.ctx.scroll_max.get(f.box).?;
    const command =
        \\,{"id":"first","kind":"tool","resolved":true,"call":{"kind":"exec","command":"inspect-spring"}}
    ;
    try liveWork(&f, command);
    // Give layout four frames to clamp to the shorter page, then add
    // work before the previous 100 ms glide would have finished.
    for (0..4) |_| t.frame();
    const short = t.ctx.scroll_max.get(f.box).?;
    try testing.expect(before > short + 120);
    try testing.expectApproxEqAbs(short, t.ctx.scroll.get(f.box).?, 1);
    const start = try lastReplyLine(&t);
    try liveWork(&f, command ++
        \\,{"id":"second","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"notes/spring.md"}}
        \\,{"id":"summary","kind":"text","text":"The spring totals match. Checking the next season."}
    );
    var prev = start;
    var peak: f32 = 0;
    var reverse: f32 = 0;
    for (0..18) |i| {
        if (i % 3 == 2) gesture(&t, .momentum, -9) else t.frame();
        const y = try lastReplyLine(&t);
        peak = @max(peak, prev - y);
        reverse += @max(0, y - prev);
        prev = y;
        try testing.expect(t.ctx.scroll_follow.get(f.box).?);
    }
    const growth = t.ctx.scroll_max.get(f.box).? - short;
    errdefer std.debug.print("reasoning shrank by {d}, new work grew by {d}, peak {d}, reverse {d}\n", .{ before - short, growth, peak, reverse });
    try testing.expect(growth > 40);
    // A stale cap from the tall page spends the whole new block at once.
    try testing.expect(peak < growth / 4 and reverse <= 1);
    try testing.expectApproxEqAbs(start - growth, prev, 1);
}

test "bottom pin finishes a partial glide before the next wheel event" {
    try completeDuringGlide(false);
    try completeDuringGlide(true);
}

fn completeDuringGlide(keep_scrolling: bool) !void {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    const answer = &entries[entries.len - 1];
    answer.status = .streaming;
    try appendLines(&f, 32);
    var sessions = [_]@import("workspace.zig").Session{.{
        .chat_id = "synthetic-bounce",
        .status = .working,
        .updated_ms = f.a.nowMs(),
    }};
    f.a.sessions.items = &sessions;
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();

    // The last two lines arrive just before the model stops. Completion
    // must not freeze the gap and leave it for the next wheel event.
    try appendLines(&f, 2);
    t.frame();
    t.frame();
    const gap = t.ctx.scroll_max.get(f.box).? - t.ctx.scroll.get(f.box).?;
    try testing.expect(gap > 10);
    answer.status = .complete;
    sessions[0].status = .idle;
    const before = try lastReplyLine(&t);
    t.frame();
    try testing.expect(before - try lastReplyLine(&t) < gap / 2);
    var prev = try lastReplyLine(&t);
    for (0..12) |_| {
        if (keep_scrolling) gesture(&t, .momentum, -120) else t.frame();
        const next = try lastReplyLine(&t);
        try testing.expect(next <= prev + 0.1);
        try testing.expect(prev - next < gap / 2);
        prev = next;
    }
    t.advance(2);
    try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 1);
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
    const y = try lastReplyLine(&t);
    gesture(&t, .none, -120);
    try testing.expectApproxEqAbs(y, try lastReplyLine(&t), 0.1);
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
}

test "finishing a followed streaming reply holds the last line in place" {
    try finishReply(.together);
}

test "bottom pin holds the last line if the entry completes first" {
    try finishReply(.entry);
}

test "bottom pin holds the last line if the session goes idle first" {
    try finishReply(.session);
}

fn finishReply(first: enum { together, entry, session }) !void {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    try appendLines(&f, 32);
    var sessions = [_]@import("workspace.zig").Session{.{
        .chat_id = "synthetic-bounce",
        .status = .working,
        .updated_ms = f.a.nowMs(),
    }};
    f.a.sessions.items = &sessions;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 1000, .height = 700, .dark = true });
    defer t.deinit();
    t.settle(1);
    t.scroll(500, 350, -9000);
    t.advance(1);
    try testing.expect(t.ctx.scroll_follow.get(f.box).?);
    const y = try lastReplyLine(&t);

    // Session status and transcript changes can arrive on separate frames.
    if (first != .together) {
        if (first == .session) sessions[0].status = .idle else entries[entries.len - 1].status = .complete;
        for (0..4) |_| {
            t.frame();
            try testing.expectApproxEqAbs(y, try lastReplyLine(&t), 0.1);
        }
    }
    // The copy row replaces the running indicator without changing the text.
    sessions[0].status = .idle;
    entries[entries.len - 1].status = .complete;
    t.frame();
    try testing.expectApproxEqAbs(y, try lastReplyLine(&t), 0.1);
    t.advance(1);
    try testing.expect(t.containsText("Copy answer"));
    try testing.expectApproxEqAbs(y, try lastReplyLine(&t), 0.1);
}

test "transcript scroll bounce stops momentum at the bottom with either motion setting" {
    for ([_]bool{ false, true }) |reduced| {
        var f: Fixture = undefined;
        try f.init();
        defer f.a.deinit();
        var t: ui.Tester = undefined;
        try warm(&f, &t);
        defer t.deinit();
        t.ctx.reduced_motion = reduced;
        t.ctx.reduce_motion = reduced;
        const base = f.bodyY(&t);
        const max = t.ctx.scroll_max.get(f.box).?;
        gesture(&t, .began, 24);
        gesture(&t, .ended, 0);
        gesture(&t, .momentum, -120);
        const impact = overscroll(&f, &t);
        try testing.expectEqual(max, t.ctx.scroll.get(f.box).?);
        try testing.expect(t.ctx.scroll_follow.get(f.box).?);
        try testing.expectEqual(@as(f32, 0), impact);
        try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
        gesture(&t, .momentum, -80);
        try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
        try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
        t.settle(2);
        try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
        try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
        // Advance through the overlay scroller's delayed timer.
        t.advance(2);
        try testing.expect(!t.ctx.animating);
        try testing.expect(t.ctx.frame_in == null);
    }
}

fn bouncePixels(full_tree: bool) ![6]u64 {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = full_tree;
    var t: ui.Tester = undefined;
    try warm(&f, &t);
    defer t.deinit();
    const pulses = [_]struct { phase: ui.ScrollPhase, dy: f32 }{
        .{ .phase = .began, .dy = 48 },
        .{ .phase = .ended, .dy = 0 },
        .{ .phase = .momentum, .dy = -240 },
        .{ .phase = .momentum, .dy = -80 },
        .{ .phase = .none, .dy = 0 },
        .{ .phase = .none, .dy = 0 },
    };
    var hashes: [6]u64 = undefined;
    for (pulses, 0..) |pulse, i| {
        gesture(&t, pulse.phase, pulse.dy);
        if (i == 5) t.settle(2);
        const pixels = try t.render(testing.allocator);
        defer pixels.deinit(testing.allocator);
        hashes[i] = std.hash.Wyhash.hash(0, pixels.bytes);
        if (std.c.getenv("NANO_SCROLL_SNAP_DIR")) |dir| {
            var path: [1024]u8 = undefined;
            try t.screenshot(try std.fmt.bufPrint(&path, "{s}/bounce-{s}-{d}.png", .{ std.mem.span(dir), if (full_tree) "full" else "culled", i }));
        }
    }
    return hashes;
}

test "transcript scroll bounce culling preserves pixels through impact and recovery" {
    const full = try bouncePixels(true);
    const culled = try bouncePixels(false);
    try testing.expectEqualSlices(u64, &full, &culled);
}

test "transcript scroll bounce respects Reduce Motion on release at the top" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    var t: ui.Tester = undefined;
    try warm(&f, &t);
    defer t.deinit();
    t.ctx.reduced_motion = true;
    t.ctx.reduce_motion = true;
    try scrollToTop(&f, &t);
    const base = f.bodyY(&t);
    gesture(&t, .began, 80);
    try testing.expect(overscroll(&f, &t) < 0);
    gesture(&t, .ended, 0);
    try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
    try testing.expectApproxEqAbs(base, f.bodyY(&t), 0.1);
    t.settle(2);
    try testing.expect(!t.ctx.animating);
    try testing.expect(t.ctx.frame_in == null);
}

const ScrollPaint = struct { glyphs: usize, pixels: u64 };

fn middleOfReply(full_tree: bool) !ScrollPaint {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = full_tree;
    // Keep both edges well inside a single reply. Whole-entry culling
    // cannot remove any of the paragraphs just outside this viewport.
    try appendLines(&f, 96);
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&f, Fixture.draw), .{ .width = 1000, .height = 400, .dark = true });
    defer t.deinit();
    t.settle(1);
    gesture(&t, .began, 1200);
    const before = f.bodyY(&t);
    gesture(&t, .changed, 17);
    try testing.expectApproxEqAbs(before + 17, f.bodyY(&t), 0.1);
    try testing.expect(!t.ctx.scroll_follow.get(f.box).?);
    try testing.expect(!t.ctx.retain.scroll_scene_ok);

    var glyphs: usize = 0;
    for (t.instances.items) |it| {
        if (it.kind == 1) glyphs += 1; // gpu.Kind.text
    }
    const image = try t.render(testing.allocator);
    defer image.deinit(testing.allocator);
    return .{ .glyphs = glyphs, .pixels = std.hash.Wyhash.hash(0, image.bytes) };
}

test "transcript scroll bounce spends fewer glyphs on ordinary scrolling with identical pixels" {
    const full = try middleOfReply(true);
    const live = try middleOfReply(false);
    try testing.expectEqual(full.pixels, live.pixels);
    try testing.expect(live.glyphs > 100);
    if (std.c.getenv("NANO_SCROLL_PAINT_STATS") != null or live.glyphs * 2 >= full.glyphs) std.debug.print("mid-scroll glyphs {d} vs full {d}\n", .{ live.glyphs, full.glyphs });
    try testing.expect(live.glyphs * 2 < full.glyphs);
}

test "bottom pin spreads a delayed streaming frame across the next paints" {
    var f: Fixture = undefined;
    try f.init();
    defer f.a.deinit();
    f.a.offscreen = false;
    const entries = f.a.transcript.entries.items;
    entries[entries.len - 2].role = .user;
    entries[entries.len - 1].status = .streaming;
    try appendLines(&f, 32);
    var t: ui.Tester = undefined;
    try warmStreaming(&f, &t);
    defer t.deinit();

    // A late paint can spend a whole 100 ms glide on a single frame.
    // Check visual travel both with and without pressure on the edge.
    for ([_]f32{ 0.053, 0.155 }) |gap| {
        for ([_]bool{ false, true }) |pull| {
            t.dt = 1.0 / 120.0;
            try appendLines(&f, 4);
            t.frame();
            const start = f.bodyY(&t);
            const distance = t.ctx.scroll_max.get(f.box).? - t.ctx.scroll.get(f.box).?;
            try testing.expect(distance > 60);
            var prev = start;
            var peak: f32 = 0;
            for (0..16) |i| {
                t.dt = if (i == 1) gap else 1.0 / 120.0;
                if (pull) gesture(&t, .momentum, -120) else t.frame();
                const y = f.bodyY(&t);
                try testing.expect(y <= prev + 0.1);
                peak = @max(peak, prev - y);
                prev = y;
                try testing.expect(t.ctx.scroll_follow.get(f.box).?);
                try testing.expectEqual(@as(f32, 0), overscroll(&f, &t));
            }
            errdefer std.debug.print("gap {d} s, peak {d} pt over {d} pt\n", .{ gap, peak, distance });
            try testing.expect(peak <= distance / 3 + 1);
            try testing.expectApproxEqAbs(start - distance, prev, 1);
        }
    }

    // A consistently slow renderer should still catch up to a moving end.
    try appendLines(&f, 4);
    t.frame();
    t.dt = 0.155;
    t.frame();
    t.frame();
    try testing.expectApproxEqAbs(t.ctx.scroll_max.get(f.box).?, t.ctx.scroll.get(f.box).?, 0.1);
}
