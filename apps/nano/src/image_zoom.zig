//! A picture enlarged in place: the rules behind the app's one image
//! viewer, pure so a test can call them. Where the enlarged picture lands
//! (`targetRect`, `view`), how it moves there and back (`State`, a
//! retargetable spring on one progress value), what it looks like part way
//! (`pose`), where it goes on close (`closeTo`), how it zooms and pans
//! (`fitScale`, `zoomAt`, `pan`, `toggleScale`), and what a press or a key
//! does (`pressAction`, `keyAction`, `hitCloses`, `imageRelease`, `step`).
//! The view is `view_image_zoom.zig`.
const std = @import("std");
const ui = @import("nanoui").ui;

pub const Rect = ui.Rect;
pub const Size = struct { w: f32, h: f32 };

/// The room kept clear around the enlarged picture, on every side: the
/// close control sits in it at the top, the control bar at the bottom.
pub const margin: f32 = 64;
/// The enlarged picture's corners.
pub const radius_open: f32 = 8;
/// The close control: a 32 px disc, 16 px in from the window's top right.
pub const close_size: f32 = 32;
pub const close_inset: f32 = 16;
/// The close control's rect: in the window's top right corner, below the
/// caption band a platform draws its own window buttons in (Windows' 38 pt,
/// none on macOS or in fullscreen), so the viewer's Close never sits under,
/// or beside, the window's.
pub fn closeRect(window: Rect, caption_h: f32) Rect {
    return .{
        .x = window.x + window.w - close_inset - close_size,
        .y = window.y + @max(0, caption_h) + close_inset,
        .w = close_size,
        .h = close_size,
    };
}

/// A source with less than this share of itself on screen is gone: the
/// picture fades out where it is instead of shrinking toward a sliver.
pub const min_visible_share: f32 = 0.5;
/// Closing ends here: the picture is within a thousandth of the way from
/// its source (a pixel on a 1000 px journey), so its last frame lands on it.
pub const close_done: f32 = 0.001;
/// Opening is at rest within this share of its target.
const open_done: f64 = 0.002;
/// The close control's tooltip, the same on every platform.
pub const close_tip = "Close (Esc)";

fn finite(v: f32) f32 {
    return if (std.math.isFinite(v)) v else 0;
}

/// The room the picture has: `bounds` less the margin, never negative.
fn room(bounds: Rect) Rect {
    const w = @max(0, finite(bounds.w) - 2 * margin);
    const h = @max(0, finite(bounds.h) - 2 * margin);
    return .{ .x = finite(bounds.x) + (finite(bounds.w) - w) / 2, .y = finite(bounds.y) + (finite(bounds.h) - h) / 2, .w = w, .h = h };
}

/// The largest size that fits `bounds` less the margin, never past the
/// picture's own pixels, aspect kept, centred.
pub fn targetRect(natural: Size, bounds: Rect) Rect {
    return view(natural, bounds, fitScale(natural, bounds), .{ .x = 0.5, .y = 0.5 }).rect;
}

pub fn lerpRect(a: Rect, b: Rect, t: f32) Rect {
    return .{
        .x = a.x + (b.x - a.x) * t,
        .y = a.y + (b.y - a.y) * t,
        .w = a.w + (b.w - a.w) * t,
        .h = a.h + (b.h - a.h) * t,
    };
}

/// `r` moved and, if it must, shrunk to lie inside `bounds`: a spring's
/// overshoot never draws past the window.
pub fn clampInto(r: Rect, bounds: Rect) Rect {
    var out = r;
    out.w = @min(@max(0, out.w), bounds.w);
    out.h = @min(@max(0, out.h), bounds.h);
    out.x = std.math.clamp(out.x, bounds.x, bounds.x + bounds.w - out.w);
    out.y = std.math.clamp(out.y, bounds.y, bounds.y + bounds.h - out.h);
    return out;
}

/// The part of a picture of `natural` size that covers `box`, centred.
pub fn coverPart(natural: Size, box: Size) [4]f32 {
    if (!(natural.w > 0 and natural.h > 0 and box.w > 0 and box.h > 0)) return .{ 0, 0, 1, 1 };
    const pic = natural.w / natural.h;
    const want = box.w / box.h;
    if (!std.math.isFinite(pic) or !std.math.isFinite(want)) return .{ 0, 0, 1, 1 };
    if (pic > want) {
        const f = want / pic;
        return .{ (1 - f) / 2, 0, (1 + f) / 2, 1 };
    }
    const f = pic / want;
    return .{ 0, (1 - f) / 2, 1, (1 + f) / 2 };
}

pub const CloseTo = union(enum) { shrink: Rect, fade };

/// Where a closing picture goes: back into its source, when at least half
/// of it is on screen; else it fades where it is.
pub fn closeTo(full: ?Rect, visible: ?Rect) CloseTo {
    const f = full orelse return .fade;
    const v = visible orelse return .fade;
    const area = f.w * f.h;
    if (!(area > 0)) return .fade;
    if (v.w * v.h < area * min_visible_share) return .fade;
    return .{ .shrink = f };
}

pub const Press = enum { picture, thumbnail, row, file_name };
pub const PressAction = enum { enlarge, toggle_row, open_side_panel, nothing };

/// What a press does in an image row. Only a picture there is to show
/// enlarges: a missing one never opens an empty overlay.
pub fn pressAction(p: Press, has_picture: bool) PressAction {
    return switch (p) {
        .picture => if (has_picture) .enlarge else .nothing,
        .thumbnail => if (has_picture) .enlarge else .toggle_row,
        .row => .toggle_row,
        .file_name => .open_side_panel,
    };
}

pub const Phase = enum { closed, opening, open, closing };
pub const Key = enum { escape, left, right, enter, space, tab, other };
pub const KeyAction = enum { close, previous, next, activate, cycle, swallow, pass };

/// What a key does. While the picture is up it owns the keyboard; from the
/// moment it starts to close, every key is the app's again.
pub fn keyAction(phase: Phase, key: Key) KeyAction {
    if (phase == .closed or phase == .closing) return .pass;
    return switch (key) {
        .escape => .close,
        .left => .previous,
        .right => .next,
        .enter, .space => .activate,
        .tab => .cycle,
        .other => .swallow,
    };
}

pub const Hit = enum { scrim, image, close_button, action };

pub fn hitCloses(h: Hit) bool {
    return h != .action;
}

pub const Direction = enum { previous, next };

/// The neighbour of `at` among `count` pictures, without wrapping.
pub fn step(count: usize, at: usize, dir: Direction) ?usize {
    if (at >= count) return null;
    return switch (dir) {
        .previous => if (at == 0) null else at - 1,
        .next => if (at + 1 >= count) null else at + 1,
    };
}

pub const Sample = struct { p: f32, v: f32 };

/// The picture's progress from its source (0) to its target (1), on the
/// app's spatial spring: retargeted mid-flight it keeps its position and
/// its velocity, so a close during the open reverses from where it is.
pub const State = struct {
    phase: Phase = .closed,
    from: f32 = 0,
    to: f32 = 0,
    velocity: f32 = 0,
    started: f64 = 0,
    spring: ui.motion.Spring = .{},
    fade: bool = false,

    pub fn sample(s: *const State, now: f64) Sample {
        const dt = @max(0, now - s.started);
        if (dt == 0) return .{ .p = s.from, .v = s.velocity };
        const m = s.spring.matrix(dt);
        const x0: f64 = @as(f64, s.from) - @as(f64, s.to);
        const v0: f64 = s.velocity;
        return .{
            .p = @floatCast(@as(f64, s.to) + m[0] * x0 + m[1] * v0),
            .v = @floatCast(m[2] * x0 + m[3] * v0),
        };
    }

    fn retarget(s: *State, now: f64, to: f32, spring: ui.motion.Spring) void {
        const at: Sample = if (s.phase == .closed) .{ .p = 0, .v = 0 } else s.sample(now);
        s.* = .{ .phase = s.phase, .from = at.p, .to = to, .velocity = at.v, .started = now, .spring = spring, .fade = s.fade };
    }

    /// Grow toward the target: Spatial default, ease-out by nature.
    pub fn open(s: *State, now: f64, scheme: ui.motion.Scheme, reduced: bool) void {
        if (reduced) {
            s.* = .{ .phase = .open, .from = 1, .to = 1, .started = now };
            return;
        }
        if (s.phase == .open) return;
        if (s.phase == .closed) s.fade = false;
        s.retarget(now, 1, scheme.spatial(.default));
        s.phase = .opening;
        s.fade = false;
    }

    /// Back toward the source (or fade where it is): Spatial fast, so a
    /// close is a little quicker than the open. A second close carries on.
    pub fn close(s: *State, now: f64, scheme: ui.motion.Scheme, reduced: bool, to: CloseTo) void {
        if (s.phase == .closed or s.phase == .closing) return;
        if (reduced) {
            s.* = .{ .phase = .closed, .started = now };
            return;
        }
        s.retarget(now, 0, scheme.spatial(.fast));
        s.phase = .closing;
        s.fade = to == .fade;
    }

    /// The progress at `now`, moving the phase on when it arrives.
    pub fn tick(s: *State, now: f64) f32 {
        switch (s.phase) {
            .closed => return 0,
            .open => return 1,
            .opening => {
                const at = s.sample(now);
                const disp: f64 = @as(f64, at.p) - 1;
                if (s.spring.settled(disp, at.v, open_done)) {
                    s.* = .{ .phase = .open, .from = 1, .to = 1, .started = now, .spring = s.spring };
                    return 1;
                }
                return at.p;
            },
            .closing => {
                const at = s.sample(now);
                if (at.p <= close_done) {
                    s.* = .{ .phase = .closed, .started = now };
                    return 0;
                }
                return @max(0, at.p);
            },
        }
    }

    pub fn animating(s: *const State) bool {
        return s.phase == .opening or s.phase == .closing;
    }

    /// Whether it takes pointer and keyboard input: not while it closes.
    pub fn interactive(s: *const State) bool {
        return s.phase == .opening or s.phase == .open;
    }
};

pub const Pose = struct { rect: Rect, radius: f32, scrim: f32, image_alpha: f32 };

/// The picture part way between its source and its target: its rect (held
/// inside the window), its corners and the scrim move together. Without a
/// source, or fading, it stays at its target and fades with the scrim.
pub fn pose(source: ?Rect, source_radius: f32, target: Rect, bounds: Rect, p: f32, fade: bool) Pose {
    const q = std.math.clamp(p, 0, 1);
    const radius = source_radius + (radius_open - source_radius) * q;
    const src = source orelse return .{ .rect = target, .radius = radius_open, .scrim = q, .image_alpha = q };
    if (fade) return .{ .rect = target, .radius = radius_open, .scrim = q, .image_alpha = q };
    const r = clampInto(lerpRect(src, target, @max(0, p)), bounds);
    return .{ .rect = r, .radius = radius, .scrim = q, .image_alpha = 1 };
}

// ------------------------------------------------------------ inspection

pub const max_scale: f32 = 4;
pub const zoom_step: f32 = 1.5;
pub const drag_slop: f32 = 4;

/// The scale (screen pixels per picture pixel) at which it fits the room,
/// never past 1:1.
pub fn fitScale(natural: Size, bounds: Rect) f32 {
    if (!(natural.w > 0 and natural.h > 0) or !std.math.isFinite(natural.w) or !std.math.isFinite(natural.h)) return 1;
    const r = room(bounds);
    return @max(0, @min(1, @min(r.w / natural.w, r.h / natural.h)));
}

pub fn clampScale(scale: f32, fit: f32) f32 {
    return std.math.clamp(scale, fit, @max(fit, max_scale));
}

/// The honest percentage: the picture's own pixels, not the fit.
pub fn percent(scale: f32) u32 {
    return @intFromFloat(@round(@max(0, scale) * 100));
}

pub const View = struct { rect: Rect, part: [4]f32, center: ui.Point };

/// The picture at `scale`, `center` being the picture point (0 to 1) in the
/// middle of the view: it grows to the room it has, then is cropped, and the
/// centre is held so no edge passes the picture's.
pub fn view(natural: Size, bounds: Rect, scale: f32, center: ui.Point) View {
    const r = room(bounds);
    const ok = natural.w > 0 and natural.h > 0 and std.math.isFinite(natural.w) and std.math.isFinite(natural.h);
    const nw: f32 = if (ok) natural.w else 1;
    const nh: f32 = if (ok) natural.h else 1;
    const s = @max(0, finite(scale));
    const dw = nw * s;
    const dh = nh * s;
    const bw = @min(dw, r.w);
    const bh = @min(dh, r.h);
    const pu: f32 = if (dw > 0) bw / dw else 1;
    const pv: f32 = if (dh > 0) bh / dh else 1;
    const cx = std.math.clamp(finite(center.x), pu / 2, 1 - pu / 2);
    const cy = std.math.clamp(finite(center.y), pv / 2, 1 - pv / 2);
    return .{
        .rect = .{ .x = r.x + (r.w - bw) / 2, .y = r.y + (r.h - bh) / 2, .w = bw, .h = bh },
        .part = .{ cx - pu / 2, cy - pv / 2, cx + pu / 2, cy + pv / 2 },
        .center = .{ .x = cx, .y = cy },
    };
}

/// The centre that keeps the picture point under `pointer` where it is
/// when the scale goes from `scale` to `new_scale`.
pub fn zoomAt(natural: Size, bounds: Rect, scale: f32, center: ui.Point, new_scale: f32, pointer: ui.Point) ui.Point {
    const before = view(natural, bounds, scale, center);
    if (!(before.rect.w > 0 and before.rect.h > 0)) return center;
    const px = std.math.clamp(pointer.x, before.rect.x, before.rect.x + before.rect.w);
    const py = std.math.clamp(pointer.y, before.rect.y, before.rect.y + before.rect.h);
    const u = before.part[0] + (px - before.rect.x) / before.rect.w * (before.part[2] - before.part[0]);
    const v = before.part[1] + (py - before.rect.y) / before.rect.h * (before.part[3] - before.part[1]);
    const after = view(natural, bounds, new_scale, .{ .x = 0.5, .y = 0.5 });
    if (!(after.rect.w > 0 and after.rect.h > 0)) return center;
    const pu = after.part[2] - after.part[0];
    const pv = after.part[3] - after.part[1];
    const c: ui.Point = .{
        .x = u - (px - after.rect.x) / after.rect.w * pu + pu / 2,
        .y = v - (py - after.rect.y) / after.rect.h * pv + pv / 2,
    };
    return view(natural, bounds, new_scale, c).center;
}

/// The centre after the pointer dragged the picture by (`dx`, `dy`).
pub fn pan(natural: Size, bounds: Rect, scale: f32, center: ui.Point, dx: f32, dy: f32) ui.Point {
    const s = @max(finite(scale), 1e-6);
    const nw = @max(natural.w, 1);
    const nh = @max(natural.h, 1);
    return view(natural, bounds, scale, .{ .x = center.x - dx / (nw * s), .y = center.y - dy / (nh * s) }).center;
}

const same: f32 = 1e-3;

/// The fit / actual size control: at fit it goes to 1:1, anywhere else back
/// to fit.
pub fn toggleScale(scale: f32, fit: f32) f32 {
    if (@abs(scale - fit) < same and fit < 1 - same) return 1;
    return fit;
}

pub fn toggleLabel(scale: f32, fit: f32) []const u8 {
    return if (scale > fit + same) "Zoom to fit" else "Actual size";
}

pub const Release = enum { close, pin, nothing };

/// What letting go on the picture does: a click closes it (in annotate
/// mode, drops a pin); a drag only panned.
pub fn imageRelease(annotating: bool, moved: f32) Release {
    if (moved >= drag_slop) return .nothing;
    return if (annotating) .pin else .close;
}
