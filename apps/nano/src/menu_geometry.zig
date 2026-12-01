//! Pure geometry helpers for menus, popovers, and diagonal pointer corridors.
//!
//! The safe triangle (menu aim): while the pointer travels from the row
//! that owns an open submenu toward that submenu, the rows it crosses don't
//! take the menu. The triangle's apex is the pointer's previous position;
//! its other two corners are the submenu's near top and bottom corners.
//! Leaving the triangle, turning away, or stalling past `default_idle_s`
//! hands the menu back to the row under the pointer at once. `decide` and
//! `shouldHoldSubmenu` are the one rule; `view_menu_kit.Aim` asks it once a
//! frame for every nested menu, and the shared cursor obeys it.
const std = @import("std");
const ui = @import("nanoui").ui;

pub const Point = ui.Point;
pub const Rect = ui.Rect;

pub const Side = enum { right, left };

/// How long a still pointer keeps the hold before the row under it wins.
pub const default_idle_s: f64 = 0.300;
/// Room around the triangle and the submenu, in points.
pub const default_margin: f32 = 4;
pub const default_padding: f32 = default_margin;

pub const trail_cap: usize = 24;

/// Always on in the app. Tests set this false to exercise the old steal path.
pub var enabled: bool = true;
/// Tests, or `NANO_MENU_AIM_DEBUG=1`, draw the triangle. Never a setting.
pub var debug: bool = false;

pub fn debugOn() bool {
    if (debug) return true;
    const v = std.c.getenv("NANO_MENU_AIM_DEBUG") orelse return false;
    return std.mem.eql(u8, std.mem.span(v), "1");
}

pub fn resetHook() void {
    enabled = true;
    debug = false;
}

pub fn options() Options {
    return .{};
}

pub const Options = struct {
    padding: f32 = default_padding,
    idle_s: f64 = default_idle_s,
};

pub const Triangle = struct {
    apex: Point,
    a: Point,
    b: Point,
};

pub const Hold = enum { hold, release };

/// True when `p` lies inside `r` expanded by `margin` points on each side.
pub fn pointInRect(p: Point, r: Rect, margin: f32) bool {
    return p.x >= r.x - margin and
        p.x <= r.x + r.w + margin and
        p.y >= r.y - margin and
        p.y <= r.y + r.h + margin;
}

/// The pointer's path: where it is, the last place it was before it last
/// moved, and when that was. A still pointer keeps its last step, so a
/// frame drawn twice, or a pause, judges the same step again.
pub const Tracker = struct {
    current: ?Point = null,
    prev: ?Point = null,
    last_move_s: f64 = 0,
    trail: [trail_cap]Point = undefined,
    trail_len: u8 = 0,
    trail_i: u8 = 0,

    pub fn reset(t: *Tracker) void {
        t.* = .{};
    }

    pub fn note(t: *Tracker, p: Point, time: f64) void {
        if (t.current) |cur| {
            if (isMoving(cur, p)) {
                t.prev = cur;
                t.last_move_s = time;
                t.pushTrail(p);
            }
        } else {
            t.last_move_s = time;
            t.pushTrail(p);
        }
        t.current = p;
    }

    pub fn previous(t: *const Tracker) ?Point {
        return t.prev;
    }

    fn pushTrail(t: *Tracker, p: Point) void {
        t.trail[t.trail_i] = p;
        t.trail_i = @intCast((@as(usize, t.trail_i) + 1) % trail_cap);
        if (t.trail_len < trail_cap) t.trail_len += 1;
    }

    /// Oldest to newest, copied into `out`.
    pub fn copyTrail(t: *const Tracker, out: *[trail_cap]Point) []Point {
        const n: usize = t.trail_len;
        if (n == 0) return out[0..0];
        if (n < trail_cap) {
            @memcpy(out[0..n], t.trail[0..n]);
            return out[0..n];
        }
        const start: usize = t.trail_i;
        for (0..trail_cap) |i| out[i] = t.trail[(start + i) % trail_cap];
        return out[0..trail_cap];
    }
};

/// The side of `cursor` that `submenu` hangs on.
pub fn sideOf(cursor: Point, submenu: Rect) Side {
    return if (submenu.x + submenu.w * 0.5 >= cursor.x) .right else .left;
}

/// Apex at `apex`, the other two corners on `target`'s edge nearest it.
pub fn toward(apex: Point, target: Rect, side: Side) Triangle {
    const near_x = switch (side) {
        .right => target.x,
        .left => target.x + target.w,
    };
    return .{
        .apex = apex,
        .a = .{ .x = near_x, .y = target.y },
        .b = .{ .x = near_x, .y = target.y + target.h },
    };
}

/// Apex at `cursor`, the other two vertices on the submenu's near edge.
pub fn fromCursor(cursor: Point, submenu: Rect) Triangle {
    return toward(cursor, submenu, sideOf(cursor, submenu));
}

pub fn area2(tri: Triangle) f32 {
    return @abs(orient(tri.apex, tri.a, tri.b));
}

pub fn degenerate(tri: Triangle) bool {
    return area2(tri) < 1e-3;
}

/// Point-in-triangle, including the boundary, with `padding` around the
/// edges. Degenerate triangles fall back to a padded segment (or point).
pub fn contains(tri: Triangle, p: Point, padding: f32) bool {
    if (strictContains(tri, p)) return true;
    const pad = @max(0, padding);
    if (pad == 0) return false;
    if (degenerate(tri)) {
        const d_ab = distToSegment(p, tri.a, tri.b);
        const d_ap = distToSegment(p, tri.apex, tri.a);
        const d_bp = distToSegment(p, tri.apex, tri.b);
        return @min(d_ab, @min(d_ap, d_bp)) <= pad;
    }
    return distToSegment(p, tri.apex, tri.a) <= pad or
        distToSegment(p, tri.a, tri.b) <= pad or
        distToSegment(p, tri.b, tri.apex) <= pad;
}

/// True when `p` lies inside the safe triangle from `anchor` to the near
/// edge of `target`, on `side` of it, within `margin`.
pub fn pointInSafeTriangle(p: Point, anchor: Point, target: Rect, side: Side, margin: f32) bool {
    if (target.w <= 0 or target.h <= 0) return false;
    return contains(toward(anchor, target, side), p, margin);
}

fn strictContains(tri: Triangle, p: Point) bool {
    if (degenerate(tri)) return false;
    const ab = orient(tri.apex, tri.a, p);
    const bc = orient(tri.a, tri.b, p);
    const ca = orient(tri.b, tri.apex, p);
    const has_neg = ab < 0 or bc < 0 or ca < 0;
    const has_pos = ab > 0 or bc > 0 or ca > 0;
    return !(has_neg and has_pos);
}

/// Whether the step from `prev` to `now` points at the submenu's near edge.
pub fn movingToward(prev: Point, now: Point, submenu: Rect) bool {
    return movingTowardSide(prev, now, submenu, sideOf(now, submenu));
}

fn movingTowardSide(prev: Point, now: Point, submenu: Rect, side: Side) bool {
    if (!isMoving(prev, now)) return false;
    const dest = aimPoint(now, submenu, side);
    const vx = now.x - prev.x;
    const vy = now.y - prev.y;
    const dx = dest.x - now.x;
    const dy = dest.y - now.y;
    return vx * dx + vy * dy > 0;
}

pub fn isMoving(a: Point, b: Point) bool {
    return dist2(a, b) > 0.25;
}

/// The rule. Keep the open submenu (`hold`) or let the row under the
/// pointer take the menu (`release`), from the pointer's last step
/// (`prev` to `cursor`), when it last moved, and where the submenu is.
///
/// The hold tests the current pointer against the triangle from the
/// *previous* position, so the triangle can follow the pointer without the
/// pointer being inside it by definition. Inside the submenu nothing is
/// held: no parent row is under the pointer.
pub fn decide(
    opts: Options,
    cursor: Point,
    prev: ?Point,
    now_s: f64,
    last_move_s: f64,
    submenu: Rect,
    inside_submenu: bool,
) Hold {
    const apex = prev orelse return .release;
    return decideSide(opts, cursor, apex, now_s, last_move_s, submenu, sideOf(apex, submenu), inside_submenu);
}

fn decideSide(opts: Options, cursor: Point, apex: Point, now_s: f64, last_move_s: f64, submenu: Rect, side: Side, inside_submenu: bool) Hold {
    if (inside_submenu) return .release;
    if (submenu.w <= 0 or submenu.h <= 0) return .release;
    if (!contains(toward(apex, submenu, side), cursor, opts.padding)) return .release;
    if (now_s - last_move_s >= opts.idle_s) return .release;
    if (isMoving(apex, cursor) and !movingTowardSide(apex, cursor, submenu, side)) return .release;
    return .hold;
}

/// The same rule for a menu that knows which side its submenu opened on:
/// true while the pointer rests in the submenu, or its last step from
/// `prev` stays in the triangle, heads for the submenu and is no older
/// than `idle_s` at `now`.
pub fn shouldHoldSubmenu(
    mouse: Point,
    prev: Point,
    target: Rect,
    side: Side,
    now: f64,
    last_move: f64,
    idle_s: f64,
) bool {
    if (pointInRect(mouse, target, default_margin)) return true;
    const opts: Options = .{ .padding = default_margin, .idle_s = idle_s };
    return decideSide(opts, mouse, prev, now, last_move, target, side, false) == .hold;
}

pub fn paintDebug(cv: *ui.Canvas, tri: Triangle, trail: []const Point, show_triangle: bool) void {
    const grey: ui.Color = .{ .r = 0.55, .g = 0.55, .b = 0.55, .a = 0.9 };
    if (show_triangle) {
        var outline = [_]Point{ tri.apex, tri.a, tri.b, tri.apex };
        cv.polyline(&outline, .{ .width = 1.25, .color = grey });
    }
    for (trail) |p| {
        const h: f32 = 3.5;
        var sq = [_]Point{
            .{ .x = p.x - h, .y = p.y - h },
            .{ .x = p.x + h, .y = p.y - h },
            .{ .x = p.x + h, .y = p.y + h },
            .{ .x = p.x - h, .y = p.y + h },
            .{ .x = p.x - h, .y = p.y - h },
        };
        cv.polyline(&sq, .{ .width = 1, .color = grey });
    }
}

fn aimPoint(cursor: Point, submenu: Rect, side: Side) Point {
    const near_x = switch (side) {
        .right => submenu.x,
        .left => submenu.x + submenu.w,
    };
    const y = std.math.clamp(cursor.y, submenu.y, submenu.y + submenu.h);
    return .{ .x = near_x, .y = y };
}

fn orient(a: Point, b: Point, c: Point) f32 {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

fn dist2(a: Point, b: Point) f32 {
    const dx = b.x - a.x;
    const dy = b.y - a.y;
    return dx * dx + dy * dy;
}

fn distToSegment(p: Point, a: Point, b: Point) f32 {
    const vx = b.x - a.x;
    const vy = b.y - a.y;
    const len2 = vx * vx + vy * vy;
    if (len2 < 1e-12) return @sqrt(dist2(p, a));
    const t = std.math.clamp(((p.x - a.x) * vx + (p.y - a.y) * vy) / len2, 0, 1);
    return @sqrt(dist2(p, .{ .x = a.x + vx * t, .y = a.y + vy * t }));
}

const testing = std.testing;

const share_sub: Rect = .{ .x = 200, .y = 10, .w = 120, .h = 180 };
const aim_opts: Options = .{ .padding = 4, .idle_s = 0.300 };

test "menu-aim point in triangle includes the interior, vertices and padding" {
    const tri = fromCursor(.{ .x = 40, .y = 40 }, share_sub);
    try testing.expect(contains(tri, .{ .x = 40, .y = 40 }, 0));
    try testing.expect(contains(tri, .{ .x = 200, .y = 10 }, 0));
    try testing.expect(contains(tri, .{ .x = 200, .y = 190 }, 0));
    try testing.expect(contains(tri, .{ .x = 120, .y = 80 }, 0));
    try testing.expect(!contains(tri, .{ .x = 40, .y = 160 }, 0));
    try testing.expect(contains(tri, .{ .x = 36, .y = 40 }, 4));
    try testing.expect(!contains(tri, .{ .x = 20, .y = 40 }, 4));
}

test "menu-aim degenerate triangles reject the interior and keep a padded segment" {
    const flat: Triangle = .{
        .apex = .{ .x = 10, .y = 10 },
        .a = .{ .x = 20, .y = 10 },
        .b = .{ .x = 30, .y = 10 },
    };
    try testing.expect(degenerate(flat));
    try testing.expect(!contains(flat, .{ .x = 20, .y = 40 }, 0));
    try testing.expect(contains(flat, .{ .x = 20, .y = 12 }, 4));
    const point: Triangle = .{
        .apex = .{ .x = 5, .y = 5 },
        .a = .{ .x = 5, .y = 5 },
        .b = .{ .x = 5, .y = 5 },
    };
    try testing.expect(contains(point, .{ .x = 6, .y = 5 }, 2));
    try testing.expect(!contains(point, .{ .x = 20, .y = 5 }, 2));
}

test "menu-aim a submenu on either side of its parent uses the near edge" {
    const right = fromCursor(.{ .x = 40, .y = 50 }, share_sub);
    try testing.expectEqual(@as(f32, 200), right.a.x);
    try testing.expectEqual(@as(f32, 200), right.b.x);
    const left_sub: Rect = .{ .x = 10, .y = 10, .w = 80, .h = 100 };
    const left = fromCursor(.{ .x = 200, .y = 40 }, left_sub);
    try testing.expectEqual(@as(f32, 90), left.a.x);
    try testing.expectEqual(@as(f32, 90), left.b.x);
    try testing.expect(contains(left, .{ .x = 140, .y = 50 }, 0));
    try testing.expect(!contains(left, .{ .x = 200, .y = 120 }, 0));
}

test "menu-aim diagonal toward the submenu holds; a dive down or away releases" {
    const share: Point = .{ .x = 40, .y = 24 };
    const over_move_to: Point = .{ .x = 110, .y = 70 };
    const dive: Point = .{ .x = 42, .y = 90 };
    const away: Point = .{ .x = 20, .y = 40 };
    try testing.expectEqual(Hold.hold, decide(aim_opts, over_move_to, share, 1.0, 0.95, share_sub, false));
    try testing.expectEqual(Hold.release, decide(aim_opts, dive, share, 1.0, 0.95, share_sub, false));
    try testing.expectEqual(Hold.release, decide(aim_opts, away, share, 1.0, 0.95, share_sub, false));
    try testing.expectEqual(Hold.release, decide(aim_opts, over_move_to, share, 1.0, 0.95, share_sub, true));
}

test "menu-aim idling in the triangle falls through after the configured delay" {
    const share: Point = .{ .x = 40, .y = 24 };
    const over_move_to: Point = .{ .x = 110, .y = 70 };
    try testing.expectEqual(Hold.hold, decide(aim_opts, over_move_to, share, 1.00, 0.85, share_sub, false));
    try testing.expectEqual(Hold.release, decide(aim_opts, over_move_to, share, 1.20, 0.85, share_sub, false));
    const fast: Options = .{ .padding = 4, .idle_s = 0.050 };
    try testing.expectEqual(Hold.release, decide(fast, over_move_to, share, 1.00, 0.94, share_sub, false));
}

test "menu-aim the first sample and a missing previous point do not hold" {
    const cursor: Point = .{ .x = 110, .y = 70 };
    try testing.expectEqual(Hold.release, decide(aim_opts, cursor, null, 1.0, 1.0, share_sub, false));
}

test "menu-aim moving away from a left-hand submenu cancels the hold" {
    const left_sub: Rect = .{ .x = 10, .y = 10, .w = 80, .h = 100 };
    const from: Point = .{ .x = 160, .y = 50 };
    const toward_left: Point = .{ .x = 130, .y = 55 };
    const away: Point = .{ .x = 190, .y = 50 };
    try testing.expectEqual(Hold.hold, decide(aim_opts, toward_left, from, 1.0, 0.95, left_sub, false));
    try testing.expectEqual(Hold.release, decide(aim_opts, away, from, 1.0, 0.95, left_sub, false));
}

test "menu-aim is on unless a test flips the internal hook" {
    try testing.expect(enabled);
    try testing.expect(!debug);
    try testing.expect(!debugOn());
    enabled = false;
    debug = true;
    try testing.expect(!enabled);
    try testing.expect(debugOn());
    resetHook();
    try testing.expect(enabled);
    try testing.expect(!debug);
}

test "menu-aim the tracker records movement, idle time and a ring of trail points" {
    var t: Tracker = .{};
    t.note(.{ .x = 10, .y = 10 }, 0.10);
    t.note(.{ .x = 20, .y = 12 }, 0.12);
    t.note(.{ .x = 20.1, .y = 12.1 }, 0.40);
    try testing.expect(t.previous() != null);
    try testing.expect(t.last_move_s < 0.40);
    var buf: [trail_cap]Point = undefined;
    try testing.expect(t.copyTrail(&buf).len >= 1);
    t.reset();
    try testing.expect(t.previous() == null);
    try testing.expectEqual(@as(u8, 0), t.trail_len);
}

test "menu-aim a still pointer keeps judging its last step, not a step of zero" {
    // Toward the submenu, then still: held until the stall ends.
    var t: Tracker = .{};
    t.note(.{ .x = 40, .y = 24 }, 1.00);
    t.note(.{ .x = 110, .y = 70 }, 1.02);
    t.note(.{ .x = 110, .y = 70 }, 1.10);
    try testing.expectEqual(Hold.hold, decide(aim_opts, t.current.?, t.previous(), 1.10, t.last_move_s, share_sub, false));
    try testing.expectEqual(Hold.release, decide(aim_opts, t.current.?, t.previous(), 1.33, t.last_move_s, share_sub, false));
    // Away from it, then still: released, and it stays released.
    var u: Tracker = .{};
    u.note(.{ .x = 110, .y = 70 }, 1.00);
    u.note(.{ .x = 90, .y = 72 }, 1.02);
    u.note(.{ .x = 90, .y = 72 }, 1.05);
    try testing.expectEqual(Hold.release, decide(aim_opts, u.current.?, u.previous(), 1.05, u.last_move_s, share_sub, false));
}

test "menu-aim a submenu taller than its parent row keeps the whole near edge" {
    // A 30-point row and a 400-point submenu that starts above it and ends
    // far below: a steep path down toward the submenu's lower rows holds.
    const tall: Rect = .{ .x = 300, .y = 40, .w = 200, .h = 400 };
    const row_mid: Point = .{ .x = 180, .y = 120 };
    try testing.expectEqual(Hold.hold, decide(aim_opts, .{ .x = 220, .y = 220 }, row_mid, 1.0, 0.98, tall, false));
    try testing.expectEqual(Hold.hold, decide(aim_opts, .{ .x = 200, .y = 110 }, row_mid, 1.0, 0.98, tall, false));
    // Straight down the parent stays outside.
    try testing.expectEqual(Hold.release, decide(aim_opts, .{ .x = 180, .y = 220 }, row_mid, 1.0, 0.98, tall, false));
}
