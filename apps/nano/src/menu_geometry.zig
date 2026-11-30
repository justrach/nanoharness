//! Pure geometry helpers for menus, popovers, and diagonal pointer corridors.
const std = @import("std");
const ui = @import("nanoui").ui;

pub const Side = enum { right, left };

pub const default_grace_s: f64 = 0.25;
pub const default_margin: f32 = 4;

/// True when `p` lies inside `r` expanded by `margin` points on each side.
pub fn pointInRect(p: ui.Point, r: ui.Rect, margin: f32) bool {
    return p.x >= r.x - margin and
        p.x <= r.x + r.w + margin and
        p.y >= r.y - margin and
        p.y <= r.y + r.h + margin;
}

fn cross2d(a: ui.Point, b: ui.Point, c: ui.Point) f32 {
    return (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x);
}

/// True when `p` lies inside the safe triangle formed by `anchor` (the pointer
/// apex inside the owning menu row) and the near vertical edge of `target`
/// expanded by `margin`.
pub fn pointInSafeTriangle(
    p: ui.Point,
    anchor: ui.Point,
    target: ui.Rect,
    side: Side,
    margin: f32,
) bool {
    if (target.w <= 0 or target.h <= 0) return false;
    const edge_x = switch (side) {
        .right => target.x - margin,
        .left => target.x + target.w + margin,
    };
    switch (side) {
        .right => if (p.x < anchor.x or p.x > edge_x) return false,
        .left => if (p.x > anchor.x or p.x < edge_x) return false,
    }
    const top: ui.Point = .{ .x = edge_x, .y = target.y - margin };
    const bot: ui.Point = .{ .x = edge_x, .y = target.y + target.h + margin };
    const area2 = @abs(cross2d(anchor, top, bot));
    if (area2 <= 1e-4) return false;
    const d1 = cross2d(anchor, top, p);
    const d2 = cross2d(top, bot, p);
    const d3 = cross2d(bot, anchor, p);
    const has_neg = (d1 < -1e-4) or (d2 < -1e-4) or (d3 < -1e-4);
    const has_pos = (d1 > 1e-4) or (d2 > 1e-4) or (d3 > 1e-4);
    return !(has_neg and has_pos);
}

/// True when sibling hover transitions should pause while the pointer either
/// rests inside the open submenu rect or travels diagonally inside the safe
/// triangle within `grace_s` seconds of leaving the owning row.
pub fn shouldHoldSubmenu(
    mouse: ui.Point,
    anchor: ui.Point,
    target: ui.Rect,
    side: Side,
    now: f64,
    hold_since: f64,
    grace_s: f64,
) bool {
    if (pointInRect(mouse, target, default_margin)) return true;
    if (now < hold_since or now - hold_since > grace_s) return false;
    return pointInSafeTriangle(mouse, anchor, target, side, default_margin);
}
