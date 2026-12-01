//! Delayed overlays never take a decorative owner's clicks or poll while idle.
const std = @import("std");
const ui = @import("ui.zig");
const tip = @import("tooltip.zig");
const testing = std.testing;

const Scene = struct {
    custom: bool = false,
    hide_hover: bool = false,
    owner: u64 = 0,
    clicks: usize = 0,
    fn view(s: *Scene, c: *ui.Context) void {
        c.keyboard_hides_hover = s.hide_hover;
        const row = ui.div(c).size(100, 50).control();
        defer row.end();
        s.owner = row.id();
        if (row.clicked()) s.clicks += 1;
        const decorative = ui.div(c).size(40, 30);
        defer decorative.end();
        if (s.custom) {
            _ = decorative.tooltipWith(s, content, .{ .delay = 0.35 });
        } else {
            _ = decorative.tooltip("Delayed help", .{ .delay = 0.35, .text = .{ .size = 11, .line_height = 18 } });
        }
    }
    fn content(_: *Scene, c: *ui.Context) void {
        ui.text(c, "Custom help", .{ .size = 12 });
        ui.text(c, "Second line", .{ .size = 11 });
    }
};

fn shown(t: *ui.Tester) bool {
    return t.tooltipText() != null;
}

fn shownRect(t: *ui.Tester) ui.Rect {
    return t.tooltipRect().?;
}

test "a decorative tooltip waits then overlays without taking its row's hit" {
    var s: Scene = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Scene.view), .{});
    defer t.deinit();
    try testing.expect(!shown(&t));
    try testing.expectEqual(@as(?f32, null), t.ctx.frame_in);
    t.moveTo(10, 10);
    try testing.expect(!shown(&t));
    try testing.expect(t.ctx.frame_in.? > 0 and t.ctx.frame_in.? <= 0.35);
    t.advance(0.25);
    try testing.expect(!shown(&t));
    t.advance(0.15);
    try testing.expect(shown(&t));
    try testing.expectEqualStrings("Delayed help", t.ctx.tooltip.shown.?.text);
    // Below its 40×30 owner at the window's left edge: 6 points under it,
    // kept 6 points in from the edge.
    try testing.expectEqual(@as(f32, 6), shownRect(&t).x);
    try testing.expectEqual(@as(f32, 30 + 6), shownRect(&t).y);
    // 18-point line + 6-point vertical padding + 1-point border each side.
    try testing.expectEqual(@as(f32, 32), shownRect(&t).h);
    try testing.expectEqual(s.owner, t.ctx.hot);
    try testing.expectEqual(@as(?f32, null), t.ctx.frame_in);
    try testing.expect(!t.ctx.animating);
    t.click(10, 10);
    try testing.expectEqual(@as(usize, 1), s.clicks);
    try testing.expect(!shown(&t));
    t.advance(0.6);
    try testing.expect(!shown(&t));
    try testing.expect(t.ctx.wants_moves);
    try testing.expectEqual(@as(?f32, null), t.ctx.frame_in);
    t.moveTo(11, 10);
    t.advance(0.4);
    try testing.expect(shown(&t));
    t.moveTo(200, 200);
    try testing.expect(!shown(&t));
    try testing.expectEqual(@as(?f32, null), t.ctx.frame_in);
}

test "keyboard modality hides delayed help until pointer activity and restarts its delay" {
    var s: Scene = .{ .hide_hover = true };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Scene.view), .{});
    defer t.deinit();
    t.moveTo(10, 10);
    t.advance(0.4);
    try testing.expect(shown(&t));
    t.key(.escape);
    t.advance(0.5);
    try testing.expect(!shown(&t));
    try testing.expectEqual(@as(?f32, null), t.ctx.frame_in);
    t.moveTo(11, 10);
    try testing.expect(!shown(&t));
    t.advance(0.4);
    try testing.expect(shown(&t));
}

test "custom tooltip content is drawn once outside the owner's layout" {
    var s: Scene = .{ .custom = true };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Scene.view), .{});
    defer t.deinit();
    const before = t.ctx.nodes.items[1].rect;
    t.moveTo(10, 10);
    t.advance(0.4);
    try testing.expect(shown(&t));
    try testing.expectEqual(before, t.ctx.rects.get(s.owner).?);
    try testing.expect(t.hasText("Custom help") and t.hasText("Second line"));
    var copies: usize = 0;
    for (t.ctx.nodes.items) |n| {
        if (n.content == .text and std.mem.eql(u8, n.content.text.str, "Custom help")) copies += 1;
    }
    try testing.expectEqual(@as(usize, 1), copies);
    try testing.expectEqual(s.owner, t.ctx.hot);
    try testing.expect(shownRect(&t).h > 20);
}

/// Two icon buttons side by side, 40 points in from the window's edges, and
/// a third far from them, each with a tooltip of the default delay.
const Pair = struct {
    fn view(_: *Pair, c: *ui.Context) void {
        const page = ui.div(c).column().p(40).gap(100);
        defer page.end();
        {
            const row = ui.div(c).row();
            defer row.end();
            ui.div(c).size(40, 30).control().tooltip("First", .{}).end();
            ui.div(c).size(40, 30).control().tooltip("Second", .{}).end();
        }
        ui.div(c).size(40, 30).control().tooltip("Third", .{}).end();
    }
};

fn tipText(t: *ui.Tester) ?[]const u8 {
    return t.tooltipText();
}

test "a warm tooltip group: the first waits, the next shows at once, and it cools after leaving" {
    var s: Pair = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Pair.view), .{});
    defer t.deinit();
    // Cold: the full default delay.
    t.moveTo(60, 55);
    t.advance(0.4);
    try testing.expect(tipText(&t) == null);
    t.advance(0.15);
    try testing.expectEqualStrings("First", tipText(&t).?);
    // Straight on to its neighbour: no wait at all.
    t.moveTo(100, 55);
    try testing.expectEqualStrings("Second", tipText(&t).?);
    // Off every owner, back within the cool-down: still at once.
    t.moveTo(300, 300);
    try testing.expect(tipText(&t) == null);
    t.advance(0.15);
    t.moveTo(60, 55);
    try testing.expectEqualStrings("First", tipText(&t).?);
    // Off for longer than the cool-down: the next waits again.
    t.moveTo(300, 300);
    t.advance(0.4);
    t.moveTo(60, 185);
    try testing.expect(tipText(&t) == null);
    t.advance(0.4);
    try testing.expect(tipText(&t) == null);
    t.advance(0.15);
    try testing.expectEqualStrings("Third", tipText(&t).?);
    // A press cools the group: its neighbour waits again.
    t.click(60, 185);
    try testing.expect(tipText(&t) == null);
    t.moveTo(60, 55);
    try testing.expect(tipText(&t) == null);
}

test "a tooltip hangs centred below its control, not on it" {
    var s: Pair = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Pair.view), .{});
    defer t.deinit();
    t.moveTo(85, 45);
    t.advance(0.6);
    const box = t.tooltipRect() orelse return error.NoTooltip;
    // The second button is at (80, 40, 40, 30): 6 points below it, centred.
    try testing.expectEqual(@as(f32, 30 + 40 + 6), box.y);
    try testing.expectApproxEqAbs(@as(f32, 80 + 20), box.x + box.w / 2, 0.5);
    // The pointer is not under it.
    try testing.expect(!box.contains(.{ .x = 85, .y = 45 }));
}

test "tooltip effectiveDelay: full when cold, none while warm or showing" {
    try testing.expectEqual(@as(f32, 0.5), tip.effectiveDelay(0.5, 10, 0));
    try testing.expectEqual(@as(f32, 0), tip.effectiveDelay(0.5, 10, 10.2));
    try testing.expectEqual(@as(f32, 0), tip.effectiveDelay(0.5, 10, std.math.inf(f64)));
    // Cooled exactly at `warm_until`.
    try testing.expectEqual(@as(f32, 0.7), tip.effectiveDelay(0.7, 10.3, 10.3));
    try testing.expect(tip.cool_after > 0.2 and tip.cool_after < 0.5);
}

test "tooltip anchored: centred below with a gap, flipped above at the bottom, kept in the window" {
    const win: ui.Size = .{ .w = 400, .h = 300 };
    const size: ui.Size = .{ .w = 80, .h = 30 };
    // Centred under the control, `gap` below it.
    try testing.expectEqual(ui.Point{ .x = 80, .y = 130 }, tip.anchored(.{ .x = 100, .y = 100, .w = 40, .h = 24 }, size, win));
    // No room below: above it.
    try testing.expectEqual(ui.Point{ .x = 80, .y = 260 - 6 - 30 }, tip.anchored(.{ .x = 100, .y = 260, .w = 40, .h = 24 }, size, win));
    // At the right edge: pulled in, 6 points from it.
    try testing.expectEqual(@as(f32, 400 - 80 - 6), tip.anchored(.{ .x = 380, .y = 10, .w = 20, .h = 20 }, size, win).x);
    // At the left edge: 6 points from it.
    try testing.expectEqual(@as(f32, 6), tip.anchored(.{ .x = 0, .y = 10, .w = 20, .h = 20 }, size, win).x);
    // Room on neither side: inside the window.
    const tall = tip.anchored(.{ .x = 100, .y = 100, .w = 40, .h = 100 }, .{ .w = 80, .h = 150 }, win);
    try testing.expect(tall.y >= 0 and tall.y + 150 <= 300);
}

test "tooltip anchoredRight: beside a tall edge handle, centred on it, kept in the window" {
    const win: ui.Size = .{ .w = 400, .h = 300 };
    const size: ui.Size = .{ .w = 80, .h = 30 };
    // A 10×96 handle at the left edge: `gap` right of it, centred on it.
    try testing.expectEqual(ui.Point{ .x = 10 + 6, .y = 100 + 48 - 15 }, tip.anchoredRight(.{ .x = 0, .y = 100, .w = 10, .h = 96 }, size, win));
    // At the right edge: on its left instead.
    try testing.expectEqual(@as(f32, 390 - 6 - 80), tip.anchoredRight(.{ .x = 390, .y = 100, .w = 10, .h = 96 }, size, win).x);
    // Near the bottom: kept `gap` inside it.
    try testing.expectEqual(@as(f32, 300 - 30 - 6), tip.anchoredRight(.{ .x = 0, .y = 280, .w = 10, .h = 20 }, size, win).y);
}

/// A tall handle at the window's left edge whose tooltip asks to sit beside it.
const Handle = struct {
    fn view(_: *Handle, c: *ui.Context) void {
        const page = ui.div(c).column().pt(100);
        defer page.end();
        ui.div(c).size(10, 96).control().tooltip("Show sidebar", .{ .side = .right }).end();
    }
};

test "a tooltip that asks for the right side hangs beside its handle, by the pointer" {
    var s: Handle = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Handle.view), .{});
    defer t.deinit();
    t.moveTo(5, 148);
    t.advance(0.6);
    const box = t.tooltipRect() orelse return error.NoTooltip;
    try testing.expectEqual(@as(f32, 10 + 6), box.x);
    try testing.expectApproxEqAbs(@as(f32, 100 + 48), box.y + box.h / 2, 0.5);
}

test "tooltip placement flips each overflowing axis and clamps an oversized panel" {
    const window: ui.Size = .{ .w = 100, .h = 80 };
    try testing.expectEqual(ui.Point{ .x = 59, .y = 49 }, tip.place(.{ .x = 90, .y = 70 }, .{ .w = 30, .h = 20 }, window));
    try testing.expectEqual(ui.Point{ .x = 0, .y = 0 }, tip.place(.{ .x = 20, .y = 20 }, .{ .w = 120, .h = 90 }, window));
}
