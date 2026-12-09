//! Tooltips (`.tooltip(...)`, `tooltip_show_delay`): once the pointer has
//! been over a box for the delay (500 ms unless it says), a small panel
//! centred 6 points below the box (above it at the window's bottom, kept
//! inside the window), or right of a tall edge handle (`Options.side`):
//! beside the control rather than on it. Tooltips are
//! one warm group, as in macOS and the browsers: while one shows, and for
//! `cool_after` once the pointer leaves the last one, the next shows at
//! once (`effectiveDelay`). A press hides it until the pointer moves
//! again, and cools the group; leaving the box hides it. One shows at a
//! time, drawn over everything once the view is built, so it doesn't move
//! the boxes after it.
//!
//!     const b = ui.div(c).size(24, 24).center().tooltip("Sidebar view options", .{ .delay = 0.35 });
//!     defer b.end();
//!
//! Text comes in GPUI's `text_tooltip` box (colors and type from the app,
//! the theme's otherwise); `tooltipWith` draws the app's own content.
const std = @import("std");
const types = @import("types.zig");
const ctx_mod = @import("context.zig");
const Context = ctx_mod.Context;

pub const Options = struct {
    /// Seconds the pointer is over the box before it shows: GPUI's
    /// `DEFAULT_TOOLTIP_SHOW_DELAY`, or a box's `tooltip_show_delay`.
    delay: f32 = 0.5,
    /// Which side of its box it hangs on: below (`anchored`), or right of
    /// a tall, thin box such as a window-edge handle (`anchoredRight`).
    side: Side = .below,
    /// The box (`text_tooltip`: `surface_raised`, a `border_strong` line);
    /// null: the theme's surface and border. Null `background` and
    /// `border` with `tooltipWith` leave the box to the content.
    background: ?types.Color = null,
    border: ?types.Color = null,
    /// GPUI's border takes room: the padding is inside it.
    border_width: f32 = 1,
    padding: types.Edges = .xy(8, 6),
    radius: f32 = 6,
    max_width: f32 = 280,
    /// Tailwind's `shadow-md`, as GPUI's `shadow_md`.
    shadows: []const types.Shadow = &types.Shadow.md,
    /// The text's size, color and line: `ui_rems(11)`, in the system's
    /// font, as GPUI lays a tooltip out as a root of its own, outside the
    /// families the app's views set.
    text: types.TextStyle = .{ .size = 11, .system_font = true },
    /// Over every page, menu and popover.
    layer: u8 = 200,
    /// The box takes the theme's colors when the app gives none.
    themed: bool = true,
};

/// What draws a tooltip's content (`tooltipWith`).
pub const Draw = struct {
    ptr: *const anyopaque,
    call: *const fn (ptr: *const anyopaque, c: *Context) void,
};

pub const Request = struct {
    text: []const u8 = "",
    draw: ?Draw = null,
    /// Where the pointer was when it showed.
    at: types.Point,
    /// The box it belongs to, as last laid out: it hangs below this.
    anchor: ?types.Rect = null,
    opts: Options,
};

/// This frame's tooltip (`Context.tooltip`): asked for while the view is
/// built, drawn after it; and what was drawn, for tests.
pub const Frame = struct {
    request: ?Request = null,
    /// The text of the tooltip the last build drew ("" for drawn content)
    /// and its box's id; null when none showed.
    shown: ?struct { text: []const u8, id: u64 } = null,
    /// Until when the next tooltip shows without waiting: infinity while
    /// one shows, `cool_after` past the frame the last one went, 0 after a
    /// press. Kept from frame to frame (`Context.begin`).
    warm_until: f64 = 0,
};

/// How long the group stays warm after the pointer leaves the last
/// tooltip's box.
pub const cool_after: f64 = 0.3;

/// The wait before a tooltip of `delay` shows at `now`: none while the
/// group is warm (`now < warm_until`), else all of it.
pub fn effectiveDelay(delay: f32, now: f64, warm_until: f64) f32 {
    return if (now < warm_until) 0 else delay;
}

/// What a box's tooltip remembers while the pointer is over it.
const State = struct {
    /// When the pointer came onto it, or moved after a press.
    since: f64 = 0,
    seen: u64 = 0,
    shown: bool = false,
    /// A press hid it: it waits for the pointer to move from `press_at`.
    dismissed: bool = false,
    at: types.Point = .{},
    press_at: types.Point = .{},
};

const key_name = "nanoui:tooltip";

/// Whether the pointer is over box `index` (as last laid out) with
/// nothing over it: the box needn't take the pointer itself, so a tooltip
/// on an icon inside a row leaves the row's clicks alone.
pub fn pointerOver(c: *Context, index: u32) bool {
    if (c.keyboard_hides_hover and c.keyboard_modality) return false;
    const n = c.node(index);
    const r = c.rects.get(n.id) orelse return false;
    if (!r.contains(c.input.mouse)) return false;
    if (c.hot == 0) return true;
    // The box that takes the pointer is this one or a box it is in…
    var at = index;
    while (at != ctx_mod.none) : (at = c.node(at).parent) if (c.node(at).id == c.hot) return true;
    // …or a box inside it (its button).
    const hr = c.rects.get(c.hot) orelse return false;
    return hr.x >= r.x and hr.y >= r.y and hr.x + hr.w <= r.x + r.w and hr.y + hr.h <= r.y + r.h;
}

/// Shows `text` over the box `index` once the pointer has rested on it.
/// `text` is copied into the frame: it may go when the view returns.
pub fn tooltip(c: *Context, index: u32, text: []const u8, opts: Options) void {
    ask(c, index, .{ .text = text, .at = .{}, .opts = opts });
}

/// Shows what `draw_fn(ptr, c)` draws over box `index`, inside the
/// tooltip's box (style it, or give null colors for a bare one).
pub fn tooltipWith(c: *Context, index: u32, ptr: anytype, comptime draw_fn: fn (@TypeOf(ptr), *Context) void, opts: Options) void {
    const P = @TypeOf(ptr);
    const d: Draw = .{ .ptr = @ptrCast(ptr), .call = struct {
        fn call(p: *const anyopaque, cx: *Context) void {
            draw_fn(@as(P, @ptrCast(@alignCast(@constCast(p)))), cx);
        }
    }.call };
    ask(c, index, .{ .draw = d, .at = .{}, .opts = opts });
}

fn ask(c: *Context, index: u32, req_in: Request) void {
    const id = c.node(index).id;
    var h = std.hash.Wyhash.init(id);
    h.update(key_name);
    const k = h.final();
    if (!pointerOver(c, index)) {
        _ = c.memory.remove(k);
        return;
    }
    const gop = c.memory.getOrPut(c.gpa, k) catch return;
    const st: *State = @ptrCast(&gop.value_ptr.bytes);
    // New, or not drawn in the last frame: the wait starts now.
    if (!gop.found_existing or st.seen + 1 < c.frame) st.* = .{ .since = c.time };
    gop.value_ptr.frame = c.frame;
    st.seen = c.frame;
    if (c.input.pressed or c.input.secondary) {
        st.* = .{ .since = c.time, .seen = c.frame, .dismissed = true, .press_at = c.input.mouse };
    }
    if (st.dismissed) {
        const m = c.input.mouse;
        if (m.x == st.press_at.x and m.y == st.press_at.y) {
            // Every move, so the one off the press point re-arms it.
            c.wants_moves = true;
            return;
        }
        st.dismissed = false;
        st.since = c.time;
    }
    if (!st.shown) {
        const waited: f32 = @floatCast(c.time - st.since);
        const delay = effectiveDelay(req_in.opts.delay, c.time, c.tooltip.warm_until);
        if (waited + 1e-4 < delay) {
            c.frameIn(delay - waited);
            return;
        }
        st.shown = true;
        st.at = c.input.mouse;
    }
    var req = req_in;
    req.at = st.at;
    // Drawn after the view function returns: the text goes into the frame.
    req.text = c.alloc().dupe(u8, req.text) catch req.text;
    req.anchor = c.rects.get(id);
    c.tooltip.request = req;
}

/// Space between a tooltip and its box, and its least distance from the
/// window's sides (`kit.overlay.place` keeps popovers the same).
pub const gap: f32 = 6;

/// Where a tooltip of `size` for the box `anchor` goes: centred `gap`
/// below it; above it when it would leave the window's bottom and fits
/// there; kept `gap` inside the window's sides, and inside its height
/// when it fits neither way.
pub fn anchored(anchor: types.Rect, size: types.Size, window: types.Size) types.Point {
    var y = anchor.y + anchor.h + gap;
    if (y + size.h > window.h) {
        const above = anchor.y - gap - size.h;
        y = if (above >= 0) above else @max(0, window.h - size.h);
    }
    const x = anchor.x + (anchor.w - size.w) / 2;
    return .{ .x = std.math.clamp(x, gap, @max(gap, window.w - size.w - gap)), .y = y };
}

pub const Side = enum { below, right };

/// Where a tooltip of `size` goes beside the box `anchor`: `gap` right of
/// it and centred on it; on its left when it would leave the window's
/// right side and fits there; kept `gap` inside the window's top and
/// bottom. For a tall, thin box (a window-edge handle), where `anchored`
/// would put it far below the pointer.
pub fn anchoredRight(anchor: types.Rect, size: types.Size, window: types.Size) types.Point {
    var x = anchor.x + anchor.w + gap;
    if (x + size.w > window.w) {
        const left = anchor.x - gap - size.w;
        x = if (left >= 0) left else @max(0, window.w - size.w);
    }
    const y = anchor.y + (anchor.h - size.h) / 2;
    return .{ .x = x, .y = std.math.clamp(y, gap, @max(gap, window.h - size.h - gap)) };
}

/// Where GPUI puts a tooltip of `size` for the pointer at `mouse`
/// (`Window::prepaint_tooltip`): 1 point right of and below it; turned to
/// its left (above it) where it would leave the window's right (bottom)
/// edge, and at the window's edge where it wouldn't fit there either.
pub fn place(mouse: types.Point, size: types.Size, window: types.Size) types.Point {
    var at: types.Point = .{ .x = mouse.x + 1, .y = mouse.y + 1 };
    if (at.x + size.w > window.w) {
        const x = mouse.x - size.w - 1;
        at.x = if (x >= 0) x else 0;
    }
    if (at.y + size.h > window.h) {
        const y = mouse.y - size.h - 1;
        at.y = if (y >= 0) y else 0;
    }
    return at;
}

/// Draws the tooltip asked for, over the page: called once the view is
/// built, with only the root open.
pub fn flush(c: *Context) void {
    const req = c.tooltip.request orelse {
        c.tooltip.shown = null;
        // The last one just went: warm a little longer; a press cools.
        if (c.input.pressed or c.input.secondary) {
            c.tooltip.warm_until = 0;
        } else if (std.math.isInf(c.tooltip.warm_until)) {
            c.tooltip.warm_until = c.time + cool_after;
        }
        return;
    };
    c.tooltip.warm_until = std.math.inf(f64);
    c.tooltip.request = null;
    const o = req.opts;
    c.next_key = key_name;
    const id = c.peekId(null);
    var pad = o.padding;
    const bw = if (o.border != null or (o.themed and o.border_width > 0)) o.border_width else 0;
    pad.left += bw;
    pad.right += bw;
    pad.top += bw;
    pad.bottom += bw;
    var text_style = o.text;
    // Its size: from the text, or as last laid out (the first frame of
    // drawn content guesses, then is placed again in the next).
    var size: types.Size = .{};
    var width: ?f32 = null;
    if (req.draw == null) {
        const inner = o.max_width - pad.horizontal();
        const natural = @ceil(c.text.width(req.text, text_style));
        const lines: f32 = if (natural > inner) blk: {
            width = o.max_width;
            text_style.wrap = true;
            break :blk @floatFromInt(@max(1, c.text.wrapAttributed(req.text, text_style, &.{}, inner).len));
        } else 1;
        size = .{ .w = width orelse natural + pad.horizontal(), .h = c.text.lineHeight(text_style) * lines + pad.vertical() };
    } else if (c.rects.get(id)) |r| {
        size = .{ .w = r.w, .h = r.h };
    } else c.frameIn(0);
    const at = if (req.anchor) |r| switch (o.side) {
        .below => anchored(r, size, c.size),
        .right => anchoredRight(r, size, c.size),
    } else place(req.at, size, c.size);
    var st: types.Style = .{
        .absolute = true,
        .fixed = true,
        .offset = at,
        .layer = o.layer,
        .padding = pad,
        .radius = o.radius,
        .max_width = o.max_width,
        .shadows = o.shadows,
        .background = o.background orelse if (o.themed) c.theme.surface else null,
        .border = o.border orelse if (o.themed) c.theme.border else null,
        .border_width = bw,
    };
    if (width) |w| st.width = .{ .px = w };
    _ = c.open(st, null);
    if (req.draw) |d| d.call(d.ptr, c) else {
        const color = text_style.color orelse c.theme.text;
        _ = c.leaf(.{ .width = if (text_style.wrap) .fill else .auto }, .{ .text = .{ .str = req.text, .style = text_style, .color = color } }, null);
    }
    c.end();
    c.tooltip.shown = .{ .text = req.text, .id = id };
}

test "a tooltip goes by the pointer, kept in the window as GPUI keeps it" {
    const win: types.Size = .{ .w = 400, .h = 300 };
    try std.testing.expectEqual(types.Point{ .x = 101, .y = 51 }, place(.{ .x = 100, .y = 50 }, .{ .w = 80, .h = 30 }, win));
    // Past the right edge: left of the pointer.
    try std.testing.expectEqual(types.Point{ .x = 269, .y = 51 }, place(.{ .x = 350, .y = 50 }, .{ .w = 80, .h = 30 }, win));
    // Past the bottom: above it.
    try std.testing.expectEqual(types.Point{ .x = 101, .y = 259 }, place(.{ .x = 100, .y = 290 }, .{ .w = 80, .h = 30 }, win));
    // Wider than room on either side: at the window's left edge.
    try std.testing.expectEqual(@as(f32, 0), place(.{ .x = 100, .y = 50 }, .{ .w = 380, .h = 30 }, win).x);
}
