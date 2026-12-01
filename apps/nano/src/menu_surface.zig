//! Shared floating popup menu chrome: outer card corner radius, concentric
//! inner row radius (`kit.nestedRadius`), single-highlight row rules, and
//! matching hairline separators.
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");

pub const outer_radius: f32 = 10;
pub const padding: f32 = 4;
pub const inner_radius: f32 = kit.nestedRadius(outer_radius, padding);

/// A press on a popup card (its inset or separator) stays inside the popup so
/// only an outside press closes it (`on_mouse_down_out`).
pub fn held(d: ui.Div) ui.Div {
    _ = d.interaction();
    kit.noteCard(d.c, d);
    return d;
}

/// Transparent click-away backdrop beneath floating popups.
pub fn backdrop(c: *ui.Context, top: f32, layer: u8) ui.Div {
    return ui.div(c).fixed().offset(0, top).size(c.size.w, @max(0, c.size.h - top)).layer(layer);
}

pub const PanelOpts = struct {
    x: f32,
    y: f32,
    w: f32,
    layer: u8 = 5,
    max_h: ?f32 = null,
    gap: f32 = 2,
    bg: ?ui.Color = null,
    scroll_y: bool = false,
    clip: bool = false,
};

/// Floating menu card with unified corner radius, card padding, border and shadow.
pub fn panel(c: *ui.Context, k: theme.Colors, opts: PanelOpts) ui.Div {
    var d = ui.div(c).fixed().offset(opts.x, opts.y).w(opts.w);
    if (opts.max_h) |mh| d = d.maxH(mh);
    d = d.layer(opts.layer).column().p(padding + 1).gap(opts.gap).bg(opts.bg orelse k.composer).border(k.border).borderW(1).rounded(outer_radius);
    if (opts.scroll_y) d = d.scrollY();
    if (opts.clip) d = d.clip();
    return held(kit.shadowLg(d));
}

pub const RowOpts = struct {
    selected: bool = false,
    height: ?f32 = null,
    px: f32 = 8,
    py: f32 = 6,
    gap: f32 = 10,
    hover_bg: ?ui.Color = null,
    allow_hover: bool = true,
    opacity: f32 = 1,
    control: bool = true,
};

/// Shared popup menu row enforcing concentric inner radius and a single
/// active highlight: selected rows never stack hover fills on top of selection.
pub fn beginRow(c: *ui.Context, k: theme.Colors, opts: RowOpts) ui.Div {
    var d = ui.div(c).row().wFull().px(opts.px);
    if (opts.height) |h| {
        d = d.h(h);
    } else {
        d = d.py(opts.py);
    }
    d = d.gap(opts.gap).itemsCenter().rounded(inner_radius);
    if (opts.opacity < 1) d = d.opacity(opts.opacity);
    if (opts.selected) {
        d = d.bg(k.selected);
    } else if (opts.allow_hover) {
        d = d.hover(opts.hover_bg orelse k.hover);
    }
    if (opts.control) d = d.control();
    return d;
}

/// Hairline menu separator: full-bleed across card padding when `w` is known,
/// or contained when `w` is null.
pub fn separator(c: *ui.Context, k: theme.Colors, w: ?f32) void {
    if (w) |width| {
        const box = ui.div(c).column().wFull().py(2);
        defer box.end();
        const line: ui.Color = if (k.dark) .{ .r = 1, .g = 1, .b = 1, .a = 0.07 } else .{ .a = @min(0.07 * 1.35, 0.5) };
        _ = c.leaf(.{ .width = .{ .px = width - 2 }, .height = .{ .px = 1 }, .background = line, .offset = .{ .x = -padding } }, .none, null);
    } else {
        _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    }
}
