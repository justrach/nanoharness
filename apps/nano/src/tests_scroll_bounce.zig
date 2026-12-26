//! Native gestures through the production transcript. The top stretches,
//! while a downward gesture at the bottom leaves the last line in place.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const Fixture = struct {
    a: App,
    box: u64 = 0,

    fn draw(f: *@This(), c: *ui.Context) void {
        f.a.markdown_cache.beginFrame();
        f.box = @import("view_transcript.zig").entries(c, &f.a, @import("theme.zig").colors(true), &f.a.transcript, c.size.w, false, 0).box;
    }

    fn init(f: *@This()) !void {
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
fn gesture(t: *ui.Tester, phase: ui.ScrollPhase, dy: f32) void {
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

fn appendLines(f: *Fixture, lines: usize) !void {
    const entries = f.a.transcript.entries.items;
    const tail = &entries[entries.len - 1];
    const part = &tail.parts.items[0];
    const line = "\n\nAnother line of the assistant's live answer arrives as the reader scrolls.";
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var text: std.ArrayList(u8) = .empty;
    for (0..lines) |_| try text.appendSlice(a, line);
    const frame = try std.json.Stringify.valueAlloc(a, .{ .append = .{.{
        .entry = tail.id,
        .part = part.id,
        .text = text.items,
        .len = part.text.items.len + text.items.len,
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
