//! haptic drags: the app's landings (`haptic_drags.zig`) and the shared
//! vector `apps/parity/vectors/haptic-landings.json`, run against the
//! vendored nanoui rule the app uses (the iOS app runs the same file in
//! `ParityTests`).
const std = @import("std");
const testing = std.testing;
const json = std.json;
const nanoui = @import("nanoui");
const haptics = nanoui.haptics;
const ui = nanoui.ui;
const hd = @import("haptic_drags.zig");

fn feel() hd.Feel {
    return .{};
}

test "haptic divider: entering a third or the half clicks once and sits on it" {
    var f = feel();
    hd.beginDivider(&f);
    const lo: f32 = 0.2;
    const hi: f32 = 0.8;
    try testing.expectEqual(hd.DividerStep{}, hd.divider(&f, 0.40, lo, hi, .drag));
    try testing.expectEqual(hd.DividerStep{}, hd.divider(&f, 0.45, lo, hi, .drag));
    const in = hd.divider(&f, 0.48, lo, hi, .drag);
    try testing.expectEqual(@as(?hd.Pattern, .alignment), in.play);
    try testing.expectEqual(@as(?f32, 0.5), in.stop);
    // Resting and wobbling inside: it stays on the half, silently.
    for ([_]f32{ 0.49, 0.5, 0.52, 0.469, 0.535 }) |x| {
        const s = hd.divider(&f, x, lo, hi, .drag);
        try testing.expectEqual(@as(?hd.Pattern, null), s.play);
        try testing.expectEqual(@as(?f32, 0.5), s.stop);
    }
    // Out past the band: free again, then on to two thirds.
    try testing.expectEqual(hd.DividerStep{}, hd.divider(&f, 0.56, lo, hi, .drag));
    const third = hd.divider(&f, 0.65, lo, hi, .drag);
    try testing.expectEqual(@as(?hd.Pattern, .alignment), third.play);
    try testing.expectApproxEqAbs(@as(f32, 2.0 / 3.0), third.stop.?, 1e-6);
}

test "haptic divider: its clamp is an end that clicks once, generic, not a stop" {
    var f = feel();
    hd.beginDivider(&f);
    const lo: f32 = 0.2;
    const hi: f32 = 0.8;
    _ = hd.divider(&f, 0.3, lo, hi, .drag);
    const end = hd.divider(&f, lo, lo, hi, .drag);
    try testing.expectEqual(@as(?hd.Pattern, .generic), end.play);
    try testing.expectEqual(@as(?f32, null), end.stop);
    try testing.expectEqual(hd.DividerStep{}, hd.divider(&f, lo, lo, hi, .drag));
    try testing.expectEqual(hd.DividerStep{}, hd.divider(&f, 0.205, lo, hi, .drag));
    try testing.expectEqual(hd.DividerStep{}, hd.divider(&f, lo, lo, hi, .drag));
    // Away and back: again. And the other end.
    _ = hd.divider(&f, 0.25, lo, hi, .drag);
    try testing.expectEqual(@as(?hd.Pattern, .generic), hd.divider(&f, lo, lo, hi, .drag).play);
    try testing.expectEqual(@as(?hd.Pattern, .generic), hd.divider(&f, hi, lo, hi, .drag).play);
}

test "haptic divider: keys, a double-click and a drag's first frame never click" {
    var f = feel();
    hd.beginDivider(&f);
    // The press lands on the half already: not a landing.
    const first = hd.divider(&f, 0.5, 0.2, 0.8, .drag);
    try testing.expectEqual(@as(?hd.Pattern, null), first.play);
    try testing.expectEqual(@as(?f32, 0.5), first.stop);
    hd.beginDivider(&f);
    for ([_]f32{ 0.3, 1.0 / 3.0, 0.5, 0.2, 0.8 }) |x|
        try testing.expectEqual(@as(?hd.Pattern, null), hd.divider(&f, x, 0.2, 0.8, .other).play);
}

test "haptic divider: a new press forgets the last drag" {
    var f = feel();
    hd.beginDivider(&f);
    _ = hd.divider(&f, 0.3, 0.2, 0.8, .drag);
    try testing.expectEqual(@as(?hd.Pattern, .alignment), hd.divider(&f, 0.5, 0.2, 0.8, .drag).play);
    hd.beginDivider(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.divider(&f, 0.3, 0.2, 0.8, .drag).play);
    try testing.expectEqual(@as(?hd.Pattern, .alignment), hd.divider(&f, 1.0 / 3.0, 0.2, 0.8, .drag).play);
}

test "haptic width: the slider's ends click once each, its steps never" {
    var f = feel();
    hd.beginWidth(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, 736, .drag));
    var w: f32 = 736;
    while (w > 576) : (w -= 16) try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, w, .drag));
    try testing.expectEqual(@as(?hd.Pattern, .generic), hd.width(&f, 560, .drag));
    try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, 560, .drag));
    // One step in is still within the band; two are out.
    try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, 576, .drag));
    try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, 560, .drag));
    try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, 592, .drag));
    try testing.expectEqual(@as(?hd.Pattern, .generic), hd.width(&f, 560, .drag));
    try testing.expectEqual(@as(?hd.Pattern, .generic), hd.width(&f, 1200, .drag));
    // VoiceOver's steps are not a drag.
    hd.beginWidth(&f);
    _ = hd.width(&f, 1184, .other);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, 1200, .other));
}

test "haptic split targets: entering one clicks once; its edge holds; the other clicks" {
    var f = feel();
    hd.beginSessionDrag(&f);
    const rects = [_]ui.Rect{ .{ .x = 900, .y = 46, .w = 280, .h = 700 }, .{ .x = 264, .y = 560, .w = 620, .h = 210 } };
    const off = hd.splitZone(&f, .{ .x = 500, .y = 300 }, &rects, .drag);
    try testing.expectEqual(@as(?usize, null), off.over);
    try testing.expectEqual(@as(?hd.Pattern, null), off.play);
    const in = hd.splitZone(&f, .{ .x = 901, .y = 300 }, &rects, .drag);
    try testing.expectEqual(@as(?usize, 0), in.over);
    try testing.expectEqual(@as(?hd.Pattern, .alignment), in.play);
    // Back over the edge by less than the band: still over it, silently.
    const edge = hd.splitZone(&f, .{ .x = 896, .y = 300 }, &rects, .drag);
    try testing.expectEqual(@as(?usize, 0), edge.over);
    try testing.expectEqual(@as(?hd.Pattern, null), edge.play);
    const below = hd.splitZone(&f, .{ .x = 500, .y = 700 }, &rects, .drag);
    try testing.expectEqual(@as(?usize, 1), below.over);
    try testing.expectEqual(@as(?hd.Pattern, .alignment), below.play);
    // Out of both: over neither, no click.
    const out = hd.splitZone(&f, .{ .x = 500, .y = 300 }, &rects, .drag);
    try testing.expectEqual(@as(?usize, null), out.over);
    try testing.expectEqual(@as(?hd.Pattern, null), out.play);
}

test "haptic sidebar slots: held within the band, taken once the pointer is clearly in another" {
    const p1: hd.SlotId = .{ .pinned = 1 };
    const p2: hd.SlotId = .{ .pinned = 2 };
    // On the line between slot 1 and 2: the pointer reads 2, but 1 is a
    // band away: kept.
    try testing.expectEqual(@as(?hd.SlotId, p1), hd.holdSlot(p1, p2, &.{ p1, p2, p2, p2 }));
    // Clearly in 2: taken.
    try testing.expectEqual(@as(?hd.SlotId, p2), hd.holdSlot(p1, p2, &.{ p2, p2, p2, p2 }));
    // Out of the sidebar, clearly: nothing.
    try testing.expectEqual(@as(?hd.SlotId, null), hd.holdSlot(p1, null, &.{ null, null, null, null }));
    // No slot yet: what's under the pointer.
    try testing.expectEqual(@as(?hd.SlotId, .regular), hd.holdSlot(null, .regular, &.{ null, .regular }));
    // Still on the current one: kept.
    try testing.expectEqual(@as(?hd.SlotId, p2), hd.holdSlot(p2, p2, &.{ p1, p2 }));
}

test "haptic sidebar slots: a level change per new slot, not the first, not while resting" {
    var f = feel();
    hd.beginSessionDrag(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.slot(&f, null, .drag));
    try testing.expectEqual(@as(?hd.Pattern, .level_change), hd.slot(&f, .{ .pinned = 0 }, .drag));
    try testing.expectEqual(@as(?hd.Pattern, null), hd.slot(&f, .{ .pinned = 0 }, .drag));
    try testing.expectEqual(@as(?hd.Pattern, .level_change), hd.slot(&f, .{ .pinned = 1 }, .drag));
    try testing.expectEqual(@as(?hd.Pattern, .level_change), hd.slot(&f, .regular, .drag));
    try testing.expectEqual(@as(?hd.Pattern, null), hd.slot(&f, null, .drag));
    try testing.expectEqual(@as(?hd.Pattern, .level_change), hd.slot(&f, .regular, .drag));
    hd.beginSessionDrag(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.slot(&f, .{ .pinned = 3 }, .drag));
    try testing.expectEqual(@as(?hd.Pattern, null), hd.slot(&f, .{ .pinned = 4 }, .other));
}

test "haptic play: logged under test, nothing when the setting is off" {
    var f = feel();
    hd.play(&f, true, .alignment);
    hd.play(&f, false, .level_change);
    hd.play(&f, true, .generic);
    try testing.expectEqualSlices(hd.Pattern, &.{ .alignment, .generic }, f.log.slice());
    f.log.clear();
    try testing.expectEqual(@as(usize, 0), f.log.slice().len);
}

// The shared vector, against the vendored nanoui rule.

fn load(arena: std.mem.Allocator) !json.Value {
    const path = try std.fs.path.join(arena, &.{ @import("parity_options").vectors_dir, "haptic-landings.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(1 << 20));
    return json.parseFromSliceLeaky(json.Value, arena, text, .{});
}

fn num(v: json.Value) f32 {
    return switch (v) {
        .integer => |i| @floatFromInt(i),
        .float => |x| @floatCast(x),
        else => std.math.nan(f32),
    };
}

fn floats(arena: std.mem.Allocator, v: json.Value) ![]f32 {
    const out = try arena.alloc(f32, v.array.items.len);
    for (v.array.items, out) |x, *o| o.* = num(x);
    return out;
}

fn index(v: ?json.Value) ?usize {
    const x = v orelse return null;
    return if (x == .null) null else @intCast(x.integer);
}

fn input(frame: json.Value) haptics.detents.Input {
    return if (std.mem.eql(u8, frame.object.get("input").?.string, "drag")) .drag else .other;
}

/// Checks one frame's answer and, where the vector gives it, `at`.
fn expectFrame(case: json.Value, i: usize, frame: json.Value, fired: ?usize, at: ?usize) !void {
    const want = index(frame.object.get("fire"));
    const ok_at = if (frame.object.get("at")) |w| index(w) == at else true;
    if (want != fired or !ok_at) {
        std.debug.print("haptic-landings.json \"{s}\" frame {d}: fired {?d} (want {?d}), at {?d}\n", .{ case.object.get("name").?.string, i, fired, want, at });
        return error.TestExpectedEqual;
    }
}

test "haptic-landings.json: every case, frame by frame, against nanoui's rule" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const v = try load(a);
    var frames: usize = 0;
    for (v.object.get("detents").?.array.items) |case| {
        const targets = try floats(a, case.object.get("targets").?);
        const o: haptics.Detents.Options = .{ .radius = num(case.object.get("radius").?), .hysteresis = num(case.object.get("hysteresis").?) };
        var d: haptics.Detents = .{};
        for (case.object.get("frames").?.array.items, 0..) |fr, i| {
            if (fr.object.get("reset") != null) {
                d.reset();
                continue;
            }
            const fired = d.update(num(fr.object.get("value").?), targets, o, input(fr));
            try expectFrame(case, i, fr, fired, d.at);
            frames += 1;
        }
    }
    for (v.object.get("steps").?.array.items) |case| {
        const edges = try floats(a, case.object.get("edges").?);
        const h = num(case.object.get("hysteresis").?);
        var s: haptics.Steps = .{};
        for (case.object.get("frames").?.array.items, 0..) |fr, i| {
            if (fr.object.get("reset") != null) {
                s.reset();
                continue;
            }
            const fired = s.update(num(fr.object.get("value").?), edges, h, input(fr));
            try expectFrame(case, i, fr, fired, s.at);
            frames += 1;
        }
    }
    for (v.object.get("zones").?.array.items) |case| {
        const raw = case.object.get("rects").?.array.items;
        const rects = try a.alloc(ui.Rect, raw.len);
        for (raw, rects) |r, *out| {
            const n = r.array.items;
            out.* = .{ .x = num(n[0]), .y = num(n[1]), .w = num(n[2]), .h = num(n[3]) };
        }
        const h = num(case.object.get("hysteresis").?);
        var z: haptics.Zones = .{};
        for (case.object.get("frames").?.array.items, 0..) |fr, i| {
            if (fr.object.get("reset") != null) {
                z.reset();
                continue;
            }
            const p: ui.Point = .{ .x = num(fr.object.get("x").?), .y = num(fr.object.get("y").?) };
            const fired = z.update(p, rects, h, input(fr));
            try expectFrame(case, i, fr, fired, z.at);
            frames += 1;
        }
    }
    // Every frame ran (a reset is not a frame): none skipped, none extra.
    try testing.expectEqual(@as(usize, 78), frames);
}

test "haptic divider: near its end is not at its end; only the clamp clicks" {
    var f = feel();
    hd.beginDivider(&f);
    _ = hd.divider(&f, 0.3, 0.2, 0.8, .drag);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.divider(&f, 0.21, 0.2, 0.8, .drag).play);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.divider(&f, 0.79, 0.2, 0.8, .drag).play);
    try testing.expectEqual(@as(?hd.Pattern, .generic), hd.divider(&f, 0.8, 0.2, 0.8, .drag).play);
}

test "haptic: a new press starting where another target is doesn't click for the last drag's" {
    var f = feel();
    // A divider drag that ended on the half; the next press is on a third.
    hd.beginDivider(&f);
    _ = hd.divider(&f, 0.4, 0.2, 0.8, .drag);
    _ = hd.divider(&f, 0.5, 0.2, 0.8, .drag);
    hd.beginDivider(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.divider(&f, 1.0 / 3.0, 0.2, 0.8, .drag).play);
    // One that ended at its minimum; the next starts at its maximum.
    hd.beginDivider(&f);
    _ = hd.divider(&f, 0.4, 0.2, 0.8, .drag);
    _ = hd.divider(&f, 0.2, 0.2, 0.8, .drag);
    hd.beginDivider(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.divider(&f, 0.8, 0.2, 0.8, .drag).play);
    // A session drag that ended over one split target; the next starts
    // over the other.
    const rects = [_]ui.Rect{ .{ .x = 900, .y = 46, .w = 280, .h = 700 }, .{ .x = 264, .y = 560, .w = 620, .h = 210 } };
    hd.beginSessionDrag(&f);
    _ = hd.splitZone(&f, .{ .x = 500, .y = 300 }, &rects, .drag);
    _ = hd.splitZone(&f, .{ .x = 1000, .y = 300 }, &rects, .drag);
    hd.beginSessionDrag(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.splitZone(&f, .{ .x = 500, .y = 700 }, &rects, .drag).play);
}

/// Just enough of an app for `fire`: its setting, offscreen or not.
const FakeApp = struct {
    offscreen: bool,
    on: bool,
    haptic: hd.Feel = .{},
    settings: struct {
        on: *const bool,
        pub fn get(s: @This(), comptime _: anytype) bool {
            return s.on.*;
        }
    } = undefined,
};

test "haptic fire: an offscreen scene logs only what the setting allows" {
    for ([_]bool{ true, false }) |offscreen| {
        var a: FakeApp = .{ .offscreen = offscreen, .on = true };
        a.settings = .{ .on = &a.on };
        hd.fire(&a, .alignment);
        a.on = false;
        hd.fire(&a, .generic);
        try testing.expectEqualSlices(hd.Pattern, &.{.alignment}, a.haptic.log.slice());
    }
}

test "haptic width: a new drag starting at the other end doesn't click for the last one" {
    var f = feel();
    hd.beginWidth(&f);
    _ = hd.width(&f, 736, .drag);
    try testing.expectEqual(@as(?hd.Pattern, .generic), hd.width(&f, 560, .drag));
    hd.beginWidth(&f);
    try testing.expectEqual(@as(?hd.Pattern, null), hd.width(&f, 1200, .drag));
}
