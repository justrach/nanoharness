const std = @import("std");
const testing = std.testing;
const ui = @import("../ui.zig");
const motion = ui.motion;
const Spring = motion.Spring;
const Scheme = motion.Scheme;
const Speed = motion.Speed;
const Role = motion.Role;

fn evalStep(s: Spring, t: f64) f64 {
    return 1.0 - s.matrix(t)[0];
}

test "motion physics tokens and damping ratio conversions match catalog" {
    const cases = [_]struct { scheme: Scheme, role: Role, speed: Speed, zeta: f32, k: f32 }{
        .{ .scheme = .standard, .role = .spatial, .speed = .fast, .zeta = 0.9, .k = 1400 },
        .{ .scheme = .standard, .role = .spatial, .speed = .default, .zeta = 0.9, .k = 700 },
        .{ .scheme = .standard, .role = .spatial, .speed = .slow, .zeta = 0.9, .k = 300 },
        .{ .scheme = .standard, .role = .effects, .speed = .fast, .zeta = 1.0, .k = 3800 },
        .{ .scheme = .standard, .role = .effects, .speed = .default, .zeta = 1.0, .k = 1600 },
        .{ .scheme = .standard, .role = .effects, .speed = .slow, .zeta = 1.0, .k = 800 },

        .{ .scheme = .expressive, .role = .spatial, .speed = .fast, .zeta = 0.6, .k = 800 },
        .{ .scheme = .expressive, .role = .spatial, .speed = .default, .zeta = 0.8, .k = 380 },
        .{ .scheme = .expressive, .role = .spatial, .speed = .slow, .zeta = 0.8, .k = 200 },
        .{ .scheme = .expressive, .role = .effects, .speed = .fast, .zeta = 1.0, .k = 3800 },
        .{ .scheme = .expressive, .role = .effects, .speed = .default, .zeta = 1.0, .k = 1600 },
        .{ .scheme = .expressive, .role = .effects, .speed = .slow, .zeta = 1.0, .k = 800 },

        .{ .scheme = .crisp, .role = .spatial, .speed = .fast, .zeta = 1.0, .k = 2200 },
        .{ .scheme = .crisp, .role = .spatial, .speed = .default, .zeta = 1.0, .k = 1100 },
        .{ .scheme = .crisp, .role = .spatial, .speed = .slow, .zeta = 1.0, .k = 500 },
        .{ .scheme = .crisp, .role = .effects, .speed = .fast, .zeta = 1.0, .k = 4400 },
        .{ .scheme = .crisp, .role = .effects, .speed = .default, .zeta = 1.0, .k = 2000 },
        .{ .scheme = .crisp, .role = .effects, .speed = .slow, .zeta = 1.0, .k = 1000 },
    };

    for (cases) |c| {
        const tok = c.scheme.token(c.role, c.speed);
        try testing.expectApproxEqAbs(c.zeta, tok.damping_ratio, 1e-5);
        try testing.expectApproxEqAbs(c.k, tok.stiffness, 1e-4);
        const s = c.scheme.spring(c.role, c.speed);
        try testing.expectApproxEqAbs(c.k, s.stiffness, 1e-3);
        try testing.expectApproxEqAbs(c.zeta, s.dampingRatio(), 1e-4);
    }

    const clamped = Spring.fromRatio(-2, -10);
    try testing.expect(clamped.stiffness >= 1);
    try testing.expect(clamped.dampingRatio() >= 0.049);
}

test "motion physics schemes separate expressive spatial bounce from damped effects" {
    const schemes = [_]Scheme{ .standard, .expressive, .crisp };
    const speeds = [_]Speed{ .fast, .default, .slow };
    for (schemes) |s| {
        for (speeds) |sp| {
            const eff = s.effects(sp);
            const spat = s.spatial(sp);
            var eff_peak: f64 = 0;
            var spat_peak: f64 = 0;
            var step: usize = 0;
            while (step <= 400) : (step += 1) {
                const t = @as(f64, @floatFromInt(step)) * 0.005;
                const ev = evalStep(eff, t);
                const sv = evalStep(spat, t);
                try testing.expect(ev >= -1e-6 and ev <= 1.0 + 1e-5);
                if (ev > eff_peak) eff_peak = ev;
                if (sv > spat_peak) spat_peak = sv;
            }
            const end_eff = eff.matrix(2.5);
            const end_spat = spat.matrix(2.5);
            try testing.expect(eff.settled(end_eff[0], end_eff[2], 1e-3));
            try testing.expect(spat.settled(end_spat[0], end_spat[2], 1e-3));
            if (s == .crisp) try testing.expect(spat_peak <= 1.0001);
            if (s == .standard) try testing.expect(spat_peak <= 1.005);
            if (s == .expressive and sp == .fast) try testing.expect(spat_peak > 1.03);
            if (s == .expressive and sp == .default) try testing.expect(spat_peak > 1.01);
        }
    }
}

const SplitScene = struct {
    y: f32 = 0,
    opacity: f32 = 1,
    last: motion.Frame = .{},
    speed: Speed = .fast,

    fn view(s: *SplitScene, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        ui.key(c, "split-box");
        s.last = motion.springFrame(c, s.speed, .{
            .initial = .{ .y = 100, .opacity = 0 },
            .target = .{ .y = s.y, .opacity = s.opacity },
        });
        ui.div(c).w(80).h(24).motion(s.last).bg(.white).end();
    }
};

test "motion physics springFrame splits spatial and effects channels per frame" {
    var s: SplitScene = .{ .y = 100, .opacity = 0, .speed = .fast };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, SplitScene.view), .{ .width = 240, .height = 240 });
    defer t.deinit();

    t.ctx.motion_scheme = .expressive;
    s.y = 0;
    s.opacity = 1;
    t.frame();
    var min_y: f32 = 100;
    var step: usize = 0;
    while (step < 80) : (step += 1) {
        t.advance(0.01);
        if (s.last.y < min_y) min_y = s.last.y;
        try testing.expect(s.last.opacity >= 0 and s.last.opacity <= 1.0001);
    }
    try testing.expect(min_y < -2.0);
    t.advance(1.5);
    try testing.expect(!s.last.animating and !t.ctx.animating);

    // Mid-flight retarget keeps spatial continuity, and reduced_motion snaps immediately.
    s.y = 80;
    s.opacity = 0.2;
    t.frame();
    t.advance(0.04);
    const mid_y = s.last.y;
    try testing.expect(mid_y > 0 and mid_y < 80);
    t.dt = 0;
    t.time = t.ctx.time;
    s.y = 10;
    t.frame();
    try testing.expectApproxEqAbs(mid_y, s.last.y, 1e-4);
    t.dt = 1.0 / 60.0;

    t.ctx.reduced_motion = true;
    t.frame();
    try testing.expectApproxEqAbs(@as(f32, 10), s.last.y, 1e-5);
    try testing.expectApproxEqAbs(@as(f32, 0.2), s.last.opacity, 1e-5);
    try testing.expect(!s.last.animating and !t.ctx.animating);
}
