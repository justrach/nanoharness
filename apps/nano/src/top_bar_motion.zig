//! The top bar's tweens, kept between frames by key: each eases toward
//! whatever value the view asks for, by its motion's token
//! (`motion_rules.TopBarMotion.token`), never by a duration of its own.
//!
//! - First paint, a restored tab, a key not drawn last frame: at once.
//! - A new target mid-way: from where the value is, never from its start.
//! - Reduced motion: at once.
//! - Asks for frames only while moving; at rest it asks for none.
const std = @import("std");
const ui = @import("nanoui").ui;
const rules = @import("motion_rules.zig");

pub const Motion = rules.TopBarMotion;

const Slot = struct {
    key: u64 = 0,
    used: bool = false,
    ctx: usize = 0,
    frame: u64 = 0,
    tween: rules.Tween = .at(0, .fade),
};

var slots: [384]Slot = @splat(.{});
var evict: usize = 0;

fn find(id: u64) ?*Slot {
    for (&slots) |*s| if (s.used and s.key == id) return s;
    return null;
}

fn claim(id: u64) *Slot {
    for (&slots) |*s| if (!s.used) {
        s.* = .{ .key = id, .used = true };
        return s;
    };
    const s = &slots[evict % slots.len];
    evict +%= 1;
    s.* = .{ .key = id, .used = true };
    return s;
}

pub fn reduced(c: *const ui.Context) bool {
    return c.reduced_motion or c.reduce_motion;
}

/// `target`, eased by `m`'s token, for the value keyed `key`.
fn idOf(m: Motion, key: []const u8) u64 {
    var h = std.hash.Wyhash.init(0x746f7062);
    h.update(@tagName(m));
    h.update(key);
    return h.final();
}

pub fn value(c: *ui.Context, m: Motion, key: []const u8, target: f32) f32 {
    const id = idOf(m, key);
    const token = m.token();
    const s = find(id) orelse {
        const fresh = claim(id);
        fresh.* = .{ .key = id, .used = true, .ctx = @intFromPtr(c), .frame = c.frame, .tween = .at(target, token) };
        return target;
    };
    // Mounted without a break (this frame or the last one, in this window):
    // anything else is a first paint and shows at once.
    const continuous = s.ctx == @intFromPtr(c) and (s.frame == c.frame or s.frame + 1 == c.frame);
    s.ctx = @intFromPtr(c);
    s.frame = c.frame;
    if (!continuous or reduced(c)) {
        s.tween = .at(target, token);
        return target;
    }
    s.tween.token = token;
    s.tween.retarget(target, c.time);
    const v = s.tween.sample(c.time);
    if (!s.tween.settled(c.time)) c.animationFrame();
    return v;
}

/// How far (0 to 1, eased) the value keyed `key` has come since its target
/// last changed to `target`: 1 at rest. A changed state mark fades in by it.
pub fn progress(c: *ui.Context, m: Motion, key: []const u8, target: f32) f32 {
    const v = value(c, m, key, target);
    const s = find(idOf(m, key)) orelse return 1;
    const tw = s.tween;
    if (tw.from == tw.to) return 1;
    return std.math.clamp((v - tw.from) / (tw.to - tw.from), 0, 1);
}

/// 0 to 1 as `on` turns on, 1 to 0 as it turns off.
pub fn toward(c: *ui.Context, m: Motion, key: []const u8, on: bool) f32 {
    return value(c, m, key, if (on) 1 else 0);
}

/// `m`'s token as a nanoui transition, for what nanoui moves itself (a box
/// the layout moves: `slide`): the same curve and time as `value`.
pub fn transition(c: *const ui.Context, m: Motion) ui.motion.Transition {
    if (reduced(c)) return .instant;
    return .{ .tween = .{ .duration = @floatCast(m.token().seconds()), .ease = .quint_out } };
}

/// The next box glides from where it was drawn to where the layout puts it
/// (`tab_slide`): neighbours slide when a tab opens, closes or overflows.
/// While the window, the sidebar or a new split is moving everything, it
/// follows at once instead of trailing behind. Apply with `Div.motion`; key
/// the box first (`ui.key`).
pub fn slide(c: *ui.Context, chrome_moving: bool) ui.motion.Frame {
    const tr: ui.motion.Transition = if (chrome_moving or chromeMoved(c)) .instant else transition(c, .tab_slide);
    return ui.motion.frame(c, .{ .layout = true, .transition = tr });
}

var last_size: ui.Size = .{};
var last_size_frame: u64 = 0;
var moved_frame: u64 = 0;

/// The window changed size this frame or the one before.
fn chromeMoved(c: *ui.Context) bool {
    if (last_size_frame != c.frame) {
        if (last_size.w != c.size.w or last_size.h != c.size.h) moved_frame = c.frame;
        last_size = c.size;
        last_size_frame = c.frame;
    }
    return c.frame <= moved_frame + 1;
}

/// Tests only: forget every tween.
pub fn reset() void {
    slots = @splat(.{});
    evict = 0;
}
