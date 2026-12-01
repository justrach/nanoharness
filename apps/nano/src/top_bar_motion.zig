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
    return step(c, m, key, target, .{}).value;
}

pub const Options = struct {
    /// Where a value seen for the first time starts (else at its target):
    /// a pill that is born from another one's size.
    from: ?f32 = null,
    /// At its target at once: the window, the sidebar or a new split is
    /// moving everything this frame, and a tween would trail behind.
    instant: bool = false,
};

pub const Sample = struct { value: f32, moving: bool };

/// `value`, with options, and whether it is still on its way.
pub fn step(c: *ui.Context, m: Motion, key: []const u8, target: f32, o: Options) Sample {
    const id = idOf(m, key);
    const token = m.token();
    const s = find(id) orelse {
        const fresh = claim(id);
        fresh.* = .{ .key = id, .used = true, .ctx = @intFromPtr(c), .frame = c.frame, .tween = .at(o.from orelse target, token) };
        if (o.from == null or o.instant or reduced(c)) {
            fresh.tween = .at(target, token);
            return .{ .value = target, .moving = false };
        }
        fresh.tween.retarget(target, c.time);
        c.animationFrame();
        return .{ .value = fresh.tween.sample(c.time), .moving = true };
    };
    // Mounted without a break (this frame or the last one, in this window):
    // anything else is a first paint and shows at once, unless it is born
    // `from` somewhere.
    const continuous = s.ctx == @intFromPtr(c) and (s.frame == c.frame or s.frame + 1 == c.frame);
    s.ctx = @intFromPtr(c);
    s.frame = c.frame;
    if (!continuous and o.from != null and !o.instant and !reduced(c)) s.tween = .at(o.from.?, token);
    if ((!continuous and o.from == null) or o.instant or reduced(c)) {
        s.tween = .at(target, token);
        return .{ .value = target, .moving = false };
    }
    s.tween.token = token;
    s.tween.retarget(target, c.time);
    const v = s.tween.sample(c.time);
    const moving = !s.tween.settled(c.time);
    if (moving) c.animationFrame();
    return .{ .value = v, .moving = moving };
}

/// A rectangle gliding to `target` (`focus_glide`), or null at rest: then
/// the caller draws the highlight on its box itself, exactly where the
/// layout puts it. `instant` while everything moves at once.
pub fn glide(c: *ui.Context, key: []const u8, target: ui.Rect, instant: bool) ?ui.Rect {
    var moving = false;
    var out: ui.Rect = undefined;
    inline for (.{ "x", "y", "w", "h" }) |f| {
        const s = step(c, .focus_glide, c.print("{s}-{s}", .{ key, f }), @field(target, f), .{ .instant = instant });
        @field(out, f) = s.value;
        moving = moving or s.moving;
    }
    return if (moving) out else null;
}

/// The last non-zero count keyed `key`: what a leaving "+N" chip still says
/// while it fades.
pub fn lastCount(key: []const u8, n: usize) usize {
    var h = std.hash.Wyhash.init(0x636f756e);
    h.update(key);
    const id = h.final();
    const s = find(id) orelse claim(id);
    if (n > 0) s.tween = .at(@floatFromInt(n), .swap);
    return @intFromFloat(@max(0, s.tween.to));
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
    const tr: ui.motion.Transition = if (chrome_moving or windowResizing(c)) .instant else transition(c, .tab_slide);
    return ui.motion.frame(c, .{ .layout = true, .transition = tr });
}

/// A value watched from frame to frame: whether it changed this frame or the
/// one before (in this window; another window starts afresh).
const Watch = struct {
    ctx: usize = 0,
    frame: u64 = 0,
    last: [2]f32 = .{ 0, 0 },
    moved: ?u64 = null,

    fn changed(w: *Watch, c: *ui.Context, v: [2]f32) bool {
        if (w.ctx != @intFromPtr(c)) w.* = .{ .ctx = @intFromPtr(c), .frame = c.frame, .last = v };
        if (w.frame != c.frame) {
            if (w.last[0] != v[0] or w.last[1] != v[1]) w.moved = c.frame;
            w.last = v;
            w.frame = c.frame;
        }
        const m = w.moved orelse return false;
        return c.frame <= m + 1;
    }
};

var window_watch: Watch = .{};
var sidebar_watch: Watch = .{};

/// The window changed size this frame or the one before.
pub fn windowResizing(c: *ui.Context) bool {
    return window_watch.changed(c, .{ c.size.w, c.size.h });
}

/// The sidebar's width (`sidebar_w`) changed this frame or the one before:
/// it is sliding open or shut, or being dragged.
pub fn sidebarSliding(c: *ui.Context, sidebar_w: f32) bool {
    return sidebar_watch.changed(c, .{ sidebar_w, 0 });
}

/// Tests only: forget every tween.
pub fn reset() void {
    slots = @splat(.{});
    evict = 0;
}
