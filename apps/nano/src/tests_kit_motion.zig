//! Sample the settings switch on the Tester's simulated clock.
const std = @import("std");
const ui = @import("nanoui").ui;
const kit = @import("view_kit.zig");
const theme = @import("theme.zig");
const testing = std.testing;

const Switch = struct {
    on: bool = false,
    track: u32 = 0,

    fn view(s: *Switch, c: *ui.Context) void {
        s.track = kit.toggleSwitchTrack(c, theme.builtin(c.theme.dark), s.on).index;
    }

    fn knob(s: Switch, t: *ui.Tester) ui.Rect {
        return t.ctx.node(t.ctx.node(s.track).first_child).rect;
    }
};

test "kit switch motion stretches around the spatial spring through a reversal" {
    for ([_]ui.motion.Scheme{ .standard, .expressive, .crisp }) |scheme| {
        var s: Switch = .{};
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&s, Switch.view), .{});
        defer t.deinit();
        t.ctx.motion_scheme = scheme;
        t.dt = 0;
        const bounds = t.ctx.node(s.track).rect;
        const left = s.knob(&t);
        try testing.expectEqual(@as(f32, 32), bounds.w);
        try testing.expectEqual(@as(f32, 18), bounds.h);
        try testing.expectEqual(@as(f32, 14), left.w);

        s.on = true;
        t.frame();
        t.time += 0.04;
        t.frame();
        const moving = s.knob(&t);
        try testing.expect(moving.w > left.w and moving.w <= 17);
        const phase: f32 = @floatCast(1 - scheme.spatial(.fast).matrix(0.04)[0]);
        try testing.expectApproxEqAbs(left.x + 7 + 14 * phase, moving.x + moving.w / 2, 0.01);
        s.on = false;
        t.frame();
        try testing.expectEqual(moving, s.knob(&t));
        for (0..100) |_| {
            t.time += 0.01;
            t.frame();
            const r = s.knob(&t);
            try testing.expect(r.w >= 14 and r.w <= 17);
            try testing.expect(r.x >= bounds.x and r.x + r.w <= bounds.x + bounds.w);
        }
        try testing.expectEqual(left, s.knob(&t));
        try testing.expectEqual(bounds, t.ctx.node(s.track).rect);
        try testing.expect(!t.ctx.animating and t.ctx.frame_in == null);
    }
}

test "kit switch motion removes stretch immediately when Reduce Motion turns on" {
    var s: Switch = .{};
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, Switch.view), .{ .dark = true });
    defer t.deinit();
    t.dt = 0;
    const left = s.knob(&t);
    s.on = true;
    t.frame();
    t.time += 0.04;
    t.frame();
    try testing.expect(s.knob(&t).w > left.w);
    t.ctx.reduced_motion = true;
    t.frame();
    try testing.expectEqual(left.x + 14, s.knob(&t).x);
    try testing.expectEqual(left.w, s.knob(&t).w);
    try testing.expect(!t.ctx.animating and t.ctx.frame_in == null);
    s.on = false;
    t.frame();
    try testing.expectEqual(left, s.knob(&t));
    try testing.expect(!t.ctx.animating);
}
