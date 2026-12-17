//! The enlarged inline picture's rules (image_zoom.zig): where it lands, how
//! it moves there and back, and what a press or a key does. Synthetic sizes
//! and an injected clock. Plan: docs/test-plans/inline-image-zoom.md (IZ-R rows).
const std = @import("std");
const ui = @import("nanoui").ui;
const zoom = @import("image_zoom.zig");
const testing = std.testing;

const window: zoom.Rect = .{ .x = 0, .y = 0, .w = 1440, .h = 900 };

test "image gallery shared neighbours and zoom limits" {
    const Cases = struct {
        navigation: []const struct { count: usize, at: usize, previous: ?usize, next: ?usize },
        zoom: []const struct { fit: f32, scale: f32, out: f32, toggle: f32, in: f32 },
    };
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const path = try std.fs.path.join(alloc, &.{ @import("parity_options").vectors_dir, "image-gallery.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, alloc, .limited(1 << 20));
    const cases = try std.json.parseFromSliceLeaky(Cases, alloc, text, .{});
    for (cases.navigation) |row| {
        try testing.expect(row.count <= @import("view_image_gallery.zig").max_items);
        try testing.expectEqual(row.previous, zoom.step(row.count, row.at, .previous));
        try testing.expectEqual(row.next, zoom.step(row.count, row.at, .next));
    }
    for (cases.zoom) |row| {
        try testing.expectApproxEqAbs(row.out, zoom.clampScale(row.scale / zoom.zoom_step, row.fit), 1e-5);
        try testing.expectApproxEqAbs(row.toggle, zoom.toggleScale(row.scale, row.fit), 1e-5);
        try testing.expectApproxEqAbs(row.in, zoom.clampScale(row.scale * zoom.zoom_step, row.fit), 1e-5);
    }
}

fn expectRect(want: zoom.Rect, got: zoom.Rect, tol: f32) !void {
    try testing.expectApproxEqAbs(want.x, got.x, tol);
    try testing.expectApproxEqAbs(want.y, got.y, tol);
    try testing.expectApproxEqAbs(want.w, got.w, tol);
    try testing.expectApproxEqAbs(want.h, got.h, tol);
}

fn within(outer: zoom.Rect, inner: zoom.Rect) bool {
    return inner.x >= outer.x - 0.01 and inner.y >= outer.y - 0.01 and
        inner.x + inner.w <= outer.x + outer.w + 0.01 and inner.y + inner.h <= outer.y + outer.h + 0.01;
}

test "image zoom rule a large picture fits the window less its margin, keeping its aspect, centred" {
    // 2560 × 1600 into 1440 × 900: the height binds.
    const room_h = window.h - 2 * zoom.margin;
    const room_w = window.w - 2 * zoom.margin;
    const r = zoom.targetRect(.{ .w = 2560, .h = 1600 }, window);
    try testing.expectApproxEqAbs(room_h, r.h, 0.01);
    try testing.expectApproxEqAbs(room_h * 1.6, r.w, 0.01);
    try testing.expectApproxEqAbs(window.w / 2, r.x + r.w / 2, 0.01);
    try testing.expectApproxEqAbs(window.h / 2, r.y + r.h / 2, 0.01);
    // A wide one: the width binds.
    const wide = zoom.targetRect(.{ .w = 4000, .h = 1000 }, window);
    try testing.expectApproxEqAbs(room_w, wide.w, 0.01);
    try testing.expectApproxEqAbs(wide.w / 4, wide.h, 0.01);
    // A tall one: the height binds.
    const tall = zoom.targetRect(.{ .w = 600, .h = 3000 }, window);
    try testing.expectApproxEqAbs(room_h, tall.h, 0.01);
    try testing.expectApproxEqAbs(tall.h / 5, tall.w, 0.01);
    for ([_]zoom.Rect{ r, wide, tall }) |each| {
        try testing.expect(within(.{ .x = zoom.margin, .y = zoom.margin, .w = window.w - 2 * zoom.margin, .h = window.h - 2 * zoom.margin }, each));
    }
}

test "image zoom rule a small picture centres at its natural size, never upscaled" {
    const r = zoom.targetRect(.{ .w = 240, .h = 120 }, window);
    try expectRect(.{ .x = 600, .y = 390, .w = 240, .h = 120 }, r, 0.01);
    // Exactly the room it has: still 1:1.
    const room: zoom.Size = .{ .w = window.w - 2 * zoom.margin, .h = window.h - 2 * zoom.margin };
    const fits = zoom.targetRect(room, window);
    try testing.expectApproxEqAbs(room.w, fits.w, 0.01);
    try testing.expectApproxEqAbs(room.h, fits.h, 0.01);
}

test "image zoom rule the target follows the bounds it is given, a pane or an offset window" {
    const pane: zoom.Rect = .{ .x = 720, .y = 40, .w = 720, .h = 860 };
    const r = zoom.targetRect(.{ .w = 2000, .h = 1000 }, pane);
    try testing.expectApproxEqAbs(720 - 2 * zoom.margin, r.w, 0.01);
    try testing.expectApproxEqAbs(pane.x + pane.w / 2, r.x + r.w / 2, 0.01);
    try testing.expectApproxEqAbs(pane.y + pane.h / 2, r.y + r.h / 2, 0.01);
}

test "image zoom rule degenerate sizes give a finite, non-negative rect" {
    const cases = [_]struct { natural: zoom.Size, bounds: zoom.Rect }{
        .{ .natural = .{ .w = 0, .h = 0 }, .bounds = window },
        .{ .natural = .{ .w = 100, .h = 0 }, .bounds = window },
        .{ .natural = .{ .w = 800, .h = 600 }, .bounds = .{ .w = 40, .h = 30 } },
        .{ .natural = .{ .w = 800, .h = 600 }, .bounds = .{} },
        .{ .natural = .{ .w = std.math.inf(f32), .h = 10 }, .bounds = window },
    };
    for (cases) |cs| {
        const r = zoom.targetRect(cs.natural, cs.bounds);
        for ([_]f32{ r.x, r.y, r.w, r.h }) |v| try testing.expect(std.math.isFinite(v));
        try testing.expect(r.w >= 0 and r.h >= 0);
    }
}

test "image zoom rule an overshoot is clamped into the window" {
    const spill: zoom.Rect = .{ .x = -10, .y = -4, .w = 1470, .h = 920 };
    const r = zoom.clampInto(spill, window);
    try testing.expect(within(window, r));
    // A rect already inside is unchanged.
    const inside: zoom.Rect = .{ .x = 100, .y = 80, .w = 300, .h = 200 };
    try expectRect(inside, zoom.clampInto(inside, window), 0.001);
    // Only the side that spills moves.
    const right = zoom.clampInto(.{ .x = 1300, .y = 100, .w = 200, .h = 100 }, window);
    try testing.expectApproxEqAbs(@as(f32, 1440), right.x + right.w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 100), right.y, 0.01);
}

test "image zoom rule lerp runs from the source at 0 to the target at 1" {
    const a: zoom.Rect = .{ .x = 10, .y = 20, .w = 44, .h = 28 };
    const b: zoom.Rect = .{ .x = 600, .y = 390, .w = 240, .h = 120 };
    try expectRect(a, zoom.lerpRect(a, b, 0), 0.001);
    try expectRect(b, zoom.lerpRect(a, b, 1), 0.001);
    try expectRect(.{ .x = 305, .y = 205, .w = 142, .h = 74 }, zoom.lerpRect(a, b, 0.5), 0.001);
}

test "image zoom rule the crop fills the box and is the whole picture at its own aspect" {
    // A 2:1 picture in a 44 × 28 thumbnail: cropped left and right.
    const thumb = zoom.coverPart(.{ .w = 240, .h = 120 }, .{ .w = 44, .h = 28 });
    try testing.expectApproxEqAbs(@as(f32, 0), thumb[1], 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1), thumb[3], 0.001);
    try testing.expect(thumb[0] > 0 and thumb[2] < 1);
    try testing.expectApproxEqAbs(@as(f32, 1) - thumb[2], thumb[0], 0.001);
    // A tall picture in a wide box: cropped top and bottom.
    const tall = zoom.coverPart(.{ .w = 100, .h = 400 }, .{ .w = 44, .h = 28 });
    try testing.expect(tall[1] > 0 and tall[3] < 1);
    try testing.expectApproxEqAbs(@as(f32, 0), tall[0], 0.001);
    // At its own aspect, the whole picture.
    const whole = zoom.coverPart(.{ .w = 240, .h = 120 }, .{ .w = 480, .h = 240 });
    for (whole, [_]f32{ 0, 0, 1, 1 }) |got, want| try testing.expectApproxEqAbs(want, got, 0.001);
    // Nothing to crop to: the whole picture, never NaN.
    const none = zoom.coverPart(.{ .w = 0, .h = 0 }, .{ .w = 44, .h = 28 });
    for (none, [_]f32{ 0, 0, 1, 1 }) |got, want| try testing.expectApproxEqAbs(want, got, 0.001);
}

test "image zoom rule close shrinks to a source on screen and fades when it is gone or mostly hidden" {
    const full: zoom.Rect = .{ .x = 100, .y = 300, .w = 44, .h = 28 };
    // On screen: shrink to the whole source rect.
    switch (zoom.closeTo(full, full)) {
        .shrink => |r| try expectRect(full, r, 0.001),
        .fade => return error.ExpectedShrink,
    }
    // More than half showing: still shrink.
    switch (zoom.closeTo(full, .{ .x = 100, .y = 300, .w = 44, .h = 16 })) {
        .shrink => {},
        .fade => return error.ExpectedShrink,
    }
    // Culled (not drawn), scrolled out of view, or mostly hidden: fade.
    try testing.expect(zoom.closeTo(null, null) == .fade);
    try testing.expect(zoom.closeTo(full, null) == .fade);
    try testing.expect(zoom.closeTo(full, .{ .x = 100, .y = 300, .w = 0, .h = 0 }) == .fade);
    try testing.expect(zoom.closeTo(full, .{ .x = 100, .y = 300, .w = 44, .h = 10 }) == .fade);
    try testing.expect(zoom.closeTo(.{ .w = 0, .h = 0 }, .{ .w = 0, .h = 0 }) == .fade);
}

test "image zoom rule which press opens what" {
    try testing.expectEqual(zoom.PressAction.enlarge, zoom.pressAction(.picture, true));
    try testing.expectEqual(zoom.PressAction.enlarge, zoom.pressAction(.thumbnail, true));
    // No picture to show (the file is gone, another device refused it): no
    // empty overlay. The picture's own place says why; the row still folds.
    try testing.expectEqual(zoom.PressAction.nothing, zoom.pressAction(.picture, false));
    try testing.expectEqual(zoom.PressAction.toggle_row, zoom.pressAction(.thumbnail, false));
    for ([_]bool{ true, false }) |has| {
        try testing.expectEqual(zoom.PressAction.toggle_row, zoom.pressAction(.row, has));
        // The side panel is an explicit, named action: the file name.
        try testing.expectEqual(zoom.PressAction.open_side_panel, zoom.pressAction(.file_name, has));
    }
}

test "image zoom rule keys while it is up never reach the composer or the transcript" {
    for ([_]zoom.Phase{ .opening, .open }) |ph| {
        try testing.expectEqual(zoom.KeyAction.close, zoom.keyAction(ph, .escape));
        try testing.expectEqual(zoom.KeyAction.previous, zoom.keyAction(ph, .left));
        try testing.expectEqual(zoom.KeyAction.next, zoom.keyAction(ph, .right));
        try testing.expectEqual(zoom.KeyAction.activate, zoom.keyAction(ph, .enter));
        try testing.expectEqual(zoom.KeyAction.activate, zoom.keyAction(ph, .space));
        try testing.expectEqual(zoom.KeyAction.cycle, zoom.keyAction(ph, .tab));
        try testing.expectEqual(zoom.KeyAction.swallow, zoom.keyAction(ph, .other));
    }
    // Closing or closed, it holds nothing: input is the app's again at once.
    for ([_]zoom.Phase{ .closing, .closed }) |ph| {
        for (std.enums.values(zoom.Key)) |key| try testing.expectEqual(zoom.KeyAction.pass, zoom.keyAction(ph, key));
    }
}

test "image zoom rule the scrim, the picture and the close control close it, the actions don't" {
    try testing.expect(zoom.hitCloses(.scrim));
    try testing.expect(zoom.hitCloses(.image));
    try testing.expect(zoom.hitCloses(.close_button));
    try testing.expect(!zoom.hitCloses(.action));
}

test "image zoom rule left and right step through a card's pictures without wrapping" {
    try testing.expectEqual(@as(?usize, 1), zoom.step(3, 0, .next));
    try testing.expectEqual(@as(?usize, 2), zoom.step(3, 1, .next));
    try testing.expectEqual(@as(?usize, null), zoom.step(3, 2, .next));
    try testing.expectEqual(@as(?usize, 1), zoom.step(3, 2, .previous));
    try testing.expectEqual(@as(?usize, null), zoom.step(3, 0, .previous));
    try testing.expectEqual(@as(?usize, null), zoom.step(1, 0, .next));
    try testing.expectEqual(@as(?usize, null), zoom.step(0, 0, .next));
    // An index past the end (the list changed) steps nowhere.
    try testing.expectEqual(@as(?usize, null), zoom.step(2, 5, .previous));
}

/// Seconds until `s` stops animating, sampled at 120 Hz from `t0`.
fn settleTime(s: *zoom.State, t0: f64) f64 {
    var t = t0;
    while (s.animating() and t < t0 + 3) : (t += 1.0 / 120.0) _ = s.tick(t);
    return t - t0;
}

test "image zoom rule opening grows to the target in about a fifth of a second with each motion scheme" {
    for (std.enums.values(ui.motion.Scheme)) |scheme| {
        var s: zoom.State = .{};
        s.open(10, scheme, false);
        try testing.expectEqual(zoom.Phase.opening, s.phase);
        try testing.expect(s.interactive());
        try testing.expectApproxEqAbs(@as(f32, 0), s.tick(10), 0.001);
        // Most of the way there by 150 ms (Expressive is the slowest of the
        // three), never further than a small overshoot, and at rest well
        // inside the 800 ms DESIGN.md allows any motion.
        var t: f64 = 10;
        var peak: f32 = 0;
        var at_150: f32 = 0;
        while (t < 10.6) : (t += 1.0 / 240.0) {
            const p = s.tick(t);
            peak = @max(peak, p);
            if (t - 10 <= 0.150) at_150 = p;
        }
        try testing.expect(at_150 > 0.85);
        try testing.expect(peak < 1.05);
        try testing.expectEqual(zoom.Phase.open, s.phase);
        try testing.expectApproxEqAbs(@as(f32, 1), s.tick(t), 0.001);
        var again: zoom.State = .{};
        again.open(0, scheme, false);
        try testing.expect(settleTime(&again, 0) < 0.5);
    }
}

test "image zoom rule closing is quicker than opening and ends at its source" {
    for (std.enums.values(ui.motion.Scheme)) |scheme| {
        var a: zoom.State = .{};
        a.open(0, scheme, false);
        const open_time = settleTime(&a, 0);
        try testing.expectEqual(zoom.Phase.open, a.phase);
        a.close(5, scheme, false, .{ .shrink = .{ .x = 1, .y = 1, .w = 44, .h = 28 } });
        try testing.expectEqual(zoom.Phase.closing, a.phase);
        try testing.expect(!a.interactive());
        try testing.expect(!a.fade);
        const close_time = settleTime(&a, 5);
        try testing.expect(close_time < open_time);
        try testing.expectEqual(zoom.Phase.closed, a.phase);
        // It never shrinks past its source on the way (no undershoot shown).
        var b: zoom.State = .{};
        b.open(0, scheme, false);
        _ = settleTime(&b, 0);
        b.close(1, scheme, false, .fade);
        try testing.expect(b.fade);
        var t: f64 = 1;
        while (b.animating()) : (t += 1.0 / 240.0) try testing.expect(b.tick(t) >= 0);
    }
}

test "image zoom rule a close mid-open reverses from where it is, without a jump" {
    for (std.enums.values(ui.motion.Scheme)) |scheme| {
        var s: zoom.State = .{};
        s.open(0, scheme, false);
        const before = s.sample(0.05);
        try testing.expect(before.p > 0.05 and before.p < 0.95);
        try testing.expect(before.v > 0);
        s.close(0.05, scheme, false, .{ .shrink = .{ .w = 44, .h = 28 } });
        const after = s.sample(0.05);
        // Same place and the same velocity at the moment of the switch.
        try testing.expectApproxEqAbs(before.p, after.p, 0.0005);
        try testing.expectApproxEqAbs(before.v, after.v, 0.01 * @abs(before.v) + 0.001);
        // Then back down, continuously: no frame moves further than the
        // spring could in a frame.
        var t: f64 = 0.05;
        var last = after.p;
        var max_p = after.p;
        while (s.animating()) : (t += 1.0 / 120.0) {
            const p = s.tick(t);
            try testing.expect(@abs(p - last) < 0.25);
            max_p = @max(max_p, p);
            last = p;
        }
        try testing.expectEqual(zoom.Phase.closed, s.phase);
        try testing.expect(max_p < 1);
        // And an open mid-close turns it round again.
        var r: zoom.State = .{};
        r.open(0, scheme, false);
        _ = settleTime(&r, 0);
        r.close(1, scheme, false, .{ .shrink = .{ .w = 44, .h = 28 } });
        const mid = r.sample(1.03);
        r.open(1.03, scheme, false);
        try testing.expectEqual(zoom.Phase.opening, r.phase);
        try testing.expectApproxEqAbs(mid.p, r.sample(1.03).p, 0.0005);
    }
}

test "image zoom rule reduced motion shows and hides at once" {
    var s: zoom.State = .{};
    s.open(0, .expressive, true);
    try testing.expectEqual(zoom.Phase.open, s.phase);
    try testing.expectApproxEqAbs(@as(f32, 1), s.tick(0), 0.0001);
    try testing.expect(!s.animating());
    s.close(0.5, .expressive, true, .{ .shrink = .{ .w = 44, .h = 28 } });
    try testing.expectEqual(zoom.Phase.closed, s.phase);
    try testing.expect(!s.animating());
    try testing.expect(!s.interactive());
}

test "image zoom rule a closed or closing zoom ignores a second close" {
    var s: zoom.State = .{};
    s.close(0, .standard, false, .fade);
    try testing.expectEqual(zoom.Phase.closed, s.phase);
    s.open(0, .standard, false);
    _ = settleTime(&s, 0);
    s.close(1, .standard, false, .{ .shrink = .{ .w = 44, .h = 28 } });
    const at = s.sample(1.04);
    // Esc and a click in the same frame, or a click on a closing picture:
    // the close in flight carries on unchanged.
    s.close(1.04, .standard, false, .fade);
    try testing.expect(!s.fade);
    try testing.expectApproxEqAbs(at.p, s.sample(1.04).p, 0.0001);
}

test "image zoom rule the pose grows from the source, dims the scrim and rounds the corners with it" {
    const src: zoom.Rect = .{ .x = 1200, .y = 500, .w = 44, .h = 28 };
    const dst = zoom.targetRect(.{ .w = 1280, .h = 800 }, window);
    const at0 = zoom.pose(src, 4, dst, window, 0, false);
    try expectRect(src, at0.rect, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 4), at0.radius, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0), at0.scrim, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1), at0.image_alpha, 0.001);
    const at1 = zoom.pose(src, 4, dst, window, 1, false);
    try expectRect(dst, at1.rect, 0.001);
    try testing.expectApproxEqAbs(zoom.radius_open, at1.radius, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1), at1.scrim, 0.001);
    const mid = zoom.pose(src, 4, dst, window, 0.5, false);
    try testing.expect(mid.scrim > 0.4 and mid.scrim < 0.6);
    try testing.expect(mid.radius > 4 and mid.radius < zoom.radius_open);
    // An overshoot stays inside the window, and the scrim never past full.
    const over = zoom.pose(src, 4, .{ .x = 0, .y = 0, .w = 1440, .h = 900 }, window, 1.04, false);
    try testing.expect(within(window, over.rect));
    try testing.expect(over.scrim <= 1);
    // An undershoot never turns the rect inside out.
    const under = zoom.pose(src, 4, dst, window, -0.2, false);
    try testing.expect(under.rect.w >= 0 and under.rect.h >= 0);
    try testing.expect(under.scrim >= 0);
}

test "image zoom rule a fading picture stays where it is and fades with the scrim" {
    const dst = zoom.targetRect(.{ .w = 1280, .h = 800 }, window);
    for ([_]?zoom.Rect{ null, zoom.Rect{ .x = 5, .y = 5, .w = 44, .h = 28 } }) |src| {
        const p = zoom.pose(src, 4, dst, window, 0.3, true);
        try expectRect(dst, p.rect, 0.001);
        try testing.expectApproxEqAbs(@as(f32, 0.3), p.image_alpha, 0.001);
        try testing.expectApproxEqAbs(@as(f32, 0.3), p.scrim, 0.001);
    }
    // No source at all (it was never seen): it fades even without the flag.
    const lost = zoom.pose(null, 4, dst, window, 0.6, false);
    try expectRect(dst, lost.rect, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 0.6), lost.image_alpha, 0.001);
}

// ------------------------------------------------------------ inspection

const big: zoom.Size = .{ .w = 2560, .h = 1600 };
const small: zoom.Size = .{ .w = 240, .h = 120 };
const mid_center: ui.Point = .{ .x = 0.5, .y = 0.5 };

test "image zoom rule fit is the largest scale that fits, never past 1:1, and the percentage says so" {
    const fit = zoom.fitScale(big, window);
    try testing.expectApproxEqAbs((window.h - 2 * zoom.margin) / 1600, fit, 0.0001);
    try testing.expectEqual(@as(f32, 1), zoom.fitScale(small, window));
    // The percentage is the picture's own pixels: 50% is half of them.
    try testing.expectEqual(@as(u32, 50), zoom.percent(0.5));
    try testing.expectEqual(@as(u32, 100), zoom.percent(1));
    try testing.expectEqual(@as(u32, 33), zoom.percent(0.3333));
    try testing.expectEqual(@as(u32, 400), zoom.percent(4));
    // At fit, the view is the target rect and the whole picture.
    const v = zoom.view(big, window, fit, mid_center);
    const target = zoom.targetRect(big, window);
    try expectRect(target, v.rect, 0.01);
    for (v.part, [_]f32{ 0, 0, 1, 1 }) |got, want| try testing.expectApproxEqAbs(want, got, 0.0001);
}

test "image zoom rule scale stays between fit and four times the picture's pixels" {
    const fit = zoom.fitScale(big, window);
    try testing.expectApproxEqAbs(fit, zoom.clampScale(0.01, fit), 0.0001);
    try testing.expectApproxEqAbs(zoom.max_scale, zoom.clampScale(100, fit), 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 2), zoom.clampScale(2, fit), 0.0001);
    // A picture whose fit is past 4 (never: fit is at most 1) still keeps its fit.
    try testing.expectApproxEqAbs(@as(f32, 1), zoom.clampScale(0.2, 1), 0.0001);
}

test "image zoom rule zooming in grows the picture to the room it has, then crops it" {
    // A small picture at 2x: 480 × 240, still all of it.
    const two = zoom.view(small, window, 2, mid_center);
    try testing.expectApproxEqAbs(@as(f32, 480), two.rect.w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 240), two.rect.h, 0.01);
    for (two.part, [_]f32{ 0, 0, 1, 1 }) |got, want| try testing.expectApproxEqAbs(want, got, 0.0001);
    // A large one at 1:1: the room is full and the middle shows.
    const one = zoom.view(big, window, 1, mid_center);
    try testing.expectApproxEqAbs(window.w - 2 * zoom.margin, one.rect.w, 0.01);
    try testing.expectApproxEqAbs(window.h - 2 * zoom.margin, one.rect.h, 0.01);
    try testing.expectApproxEqAbs((window.w - 2 * zoom.margin) / 2560, one.part[2] - one.part[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.5), (one.part[0] + one.part[2]) / 2, 0.0001);
    // The centre is held inside the picture: never an edge past it.
    const edge = zoom.view(big, window, 1, .{ .x = 0, .y = 1 });
    try testing.expectApproxEqAbs(@as(f32, 0), edge.part[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 1), edge.part[3], 0.0001);
}

/// The picture point drawn at screen point `p` in view `v`.
fn pointAt(v: zoom.View, p: ui.Point) ui.Point {
    return .{
        .x = v.part[0] + (p.x - v.rect.x) / v.rect.w * (v.part[2] - v.part[0]),
        .y = v.part[1] + (p.y - v.rect.y) / v.rect.h * (v.part[3] - v.part[1]),
    };
}

test "image zoom rule a zoom keeps the picture point under the pointer where it is" {
    const fit = zoom.fitScale(big, window);
    const before = zoom.view(big, window, fit, mid_center);
    const pointer: ui.Point = .{ .x = before.rect.x + before.rect.w * 0.7, .y = before.rect.y + before.rect.h * 0.4 };
    const under = pointAt(before, pointer);
    for ([_]f32{ 0.6, 1, 2.5 }) |to| {
        const c = zoom.zoomAt(big, window, fit, mid_center, to, pointer);
        const after = zoom.view(big, window, to, c);
        const now = pointAt(after, pointer);
        try testing.expectApproxEqAbs(under.x, now.x, 0.002);
        try testing.expectApproxEqAbs(under.y, now.y, 0.002);
    }
    // A small picture grows about the pointer too, until it fills the room.
    const s0 = zoom.view(small, window, 1, mid_center);
    const sp: ui.Point = .{ .x = s0.rect.x + s0.rect.w * 0.25, .y = s0.rect.y + s0.rect.h * 0.5 };
    const sc = zoom.zoomAt(small, window, 1, mid_center, 3, sp);
    const s1 = zoom.view(small, window, 3, sc);
    // 720 × 360 fits the room: the whole picture, centred, so the anchor
    // can only hold once it is cropped. It stays the picture's own point.
    try testing.expectApproxEqAbs(@as(f32, 720), s1.rect.w, 0.01);
}

test "image zoom rule a drag pans the picture with the pointer, held inside its edges" {
    const c = zoom.pan(big, window, 1, mid_center, -100, 40);
    // Dragging left moves the view right across the picture, by the same pixels.
    try testing.expectApproxEqAbs(@as(f32, 0.5 + 100.0 / 2560.0), c.x, 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0.5 - 40.0 / 1600.0), c.y, 0.0001);
    // Far past the edge: the view stops at it.
    const far = zoom.pan(big, window, 1, mid_center, 100000, 100000);
    const v = zoom.view(big, window, 1, far);
    try testing.expectApproxEqAbs(@as(f32, 0), v.part[0], 0.0001);
    try testing.expectApproxEqAbs(@as(f32, 0), v.part[1], 0.0001);
}

test "image zoom rule one control toggles fit and actual size, and says which" {
    const fit = zoom.fitScale(big, window);
    try testing.expectApproxEqAbs(@as(f32, 1), zoom.toggleScale(fit, fit), 0.0001);
    try testing.expectEqualStrings("Actual size", zoom.toggleLabel(fit, fit));
    try testing.expectApproxEqAbs(fit, zoom.toggleScale(1, fit), 0.0001);
    try testing.expectEqualStrings("Zoom to fit", zoom.toggleLabel(1, fit));
    try testing.expectApproxEqAbs(fit, zoom.toggleScale(2.5, fit), 0.0001);
    // A small picture is already at its actual size when it fits.
    try testing.expectApproxEqAbs(@as(f32, 1), zoom.toggleScale(1, 1), 0.0001);
    try testing.expectEqualStrings("Zoom to fit", zoom.toggleLabel(2, 1));
}

test "image zoom rule a click on the picture closes it, a drag pans, in annotate a click drops a pin" {
    try testing.expectEqual(zoom.Release.close, zoom.imageRelease(false, 0));
    try testing.expectEqual(zoom.Release.close, zoom.imageRelease(false, zoom.drag_slop - 0.5));
    try testing.expectEqual(zoom.Release.nothing, zoom.imageRelease(false, zoom.drag_slop + 0.5));
    try testing.expectEqual(zoom.Release.pin, zoom.imageRelease(true, 0));
    try testing.expectEqual(zoom.Release.nothing, zoom.imageRelease(true, 40));
}

test "image zoom rule Close sits in the top right corner, below a platform's caption buttons" {
    const r = zoom.closeRect(window, 0);
    try expectRect(.{ .x = window.w - zoom.close_inset - zoom.close_size, .y = zoom.close_inset, .w = zoom.close_size, .h = zoom.close_size }, r, 0.001);
    // Windows draws 138 × 38 pt of its own buttons in the top right.
    const caption: zoom.Rect = .{ .x = window.w - 138, .y = 0, .w = 138, .h = 38 };
    const below = zoom.closeRect(window, 38);
    try testing.expect(below.y >= caption.y + caption.h);
    try testing.expectApproxEqAbs(r.x, below.x, 0.001);
    // Still clear of the picture: it sits in the margin's right column.
    const img = zoom.targetRect(.{ .w = 4000, .h = 2500 }, window);
    try testing.expect(below.x >= img.x + img.w);
}
