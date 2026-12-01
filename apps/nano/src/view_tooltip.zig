//! Tooltips where the GPUI app has them (`.tooltip(..)` with its
//! `tooltip_show_delay`), in each one's own box, with a nanoui that has
//! tooltips (`ui.Div.tooltip`, justrach/nanoui); none before.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");

/// Whether this nanoui shows tooltips.
pub const has = @hasDecl(ui.Div, "tooltip");

/// How long the pointer rests before a cold tooltip shows, by how often
/// the pointer passes over the control (once one shows, the next in the
/// group shows at once: `ui.tooltip.effectiveDelay`).
/// Frequent: chrome the pointer crosses all day (the sidebar), which
/// should not flicker help at every pass. Standard: GPUI's
/// `DEFAULT_TOOLTIP_SHOW_DELAY`. Obscure: unlabelled glyphs in the title
/// bar and in full screen, whose meaning the user is likely looking for.
pub const frequent: f32 = 0.7;
pub const standard: f32 = 0.5;
pub const obscure: f32 = 0.25;

/// Where a control lives, for its delay (`delayFor`).
pub const Surface = enum { sidebar, session_row, title_bar, full_screen, content };

pub fn delayFor(s: Surface) f32 {
    return switch (s) {
        .sidebar, .session_row => frequent,
        .title_bar, .full_screen => obscure,
        .content => standard,
    };
}

test "tooltip delays by surface: sidebar waits longest, unlabelled chrome glyphs least" {
    try std.testing.expectEqual(frequent, delayFor(.sidebar));
    try std.testing.expectEqual(frequent, delayFor(.session_row));
    try std.testing.expectEqual(obscure, delayFor(.title_bar));
    try std.testing.expectEqual(obscure, delayFor(.full_screen));
    try std.testing.expectEqual(standard, delayFor(.content));
    try std.testing.expect(obscure < standard and standard < frequent);
    try std.testing.expectApproxEqAbs(@as(f32, 0.7), frequent, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), standard, 0.001);
    try std.testing.expectApproxEqAbs(@as(f32, 0.25), obscure, 0.001);
    // A plain tip is standard.
    try std.testing.expectEqual(standard, (Tip{ .text = "x" }).delay);
}

const shortcuts = @import("shortcuts.zig");
const Settings = @import("settings.zig").Store;

/// "Label (badge)": an action's name with its key as the platform shows
/// it; just the name when it has no key. Pure, for tests.
pub fn labelWithBadge(buf: []u8, label: []const u8, badge: []const u8) []const u8 {
    if (badge.len == 0) return label;
    return std.fmt.bufPrint(buf, "{s} ({s})", .{ label, badge }) catch label;
}

/// The keymap entry named `action` (`shortcuts.all`); a name that isn't
/// one doesn't compile.
pub fn entry(comptime action: []const u8) shortcuts.Shortcut {
    const found = comptime blk: {
        for (shortcuts.all) |e| if (e.slot == null and std.mem.eql(u8, e.key, action)) break :blk e;
        @compileError("no rebindable shortcut named " ++ action);
    };
    return found;
}

/// The badge of `action` as the user has bound it ("" when unbound).
pub fn boundBadge(buf: []u8, settings: *const Settings, comptime action: []const u8) []const u8 {
    const combo = settings.combo(entry(action));
    if (combo.len == 0) return "";
    return shortcuts.platformBadge(buf, combo);
}

/// `label` with the user's binding of the rebindable `action`, in the
/// frame's memory: "New tab (⌘T)", "New tab (Ctrl+T)".
pub fn withKey(c: *ui.Context, settings: *const Settings, label: []const u8, comptime action: []const u8) []const u8 {
    var badge_buf: [64]u8 = undefined;
    const out = c.alloc().alloc(u8, label.len + 72) catch return label;
    return labelWithBadge(out, label, boundBadge(&badge_buf, settings, action));
}

/// `label` with a fixed chord (one Settings can't rebind), as the
/// platform shows it.
pub fn withChord(c: *ui.Context, label: []const u8, chord: ui.Shortcut) []const u8 {
    var badge_buf: [64]u8 = undefined;
    const out = c.alloc().alloc(u8, label.len + 72) catch return label;
    return labelWithBadge(out, label, shortcuts.chordBadge(&badge_buf, chord));
}

/// The title bar's sidebar toggle says which way it goes.
pub fn sidebarToggleTip(buf: []u8, open: bool, badge: []const u8) []const u8 {
    return labelWithBadge(buf, if (open) "Hide sidebar" else "Show sidebar", badge);
}

test "labelWithBadge names the key after the action, or nothing without one" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("New tab (⌘T)", labelWithBadge(&buf, "New tab", "⌘T"));
    try std.testing.expectEqualStrings("New tab (Ctrl+T)", labelWithBadge(&buf, "New tab", "Ctrl+T"));
    try std.testing.expectEqualStrings("Split down", labelWithBadge(&buf, "Split down", ""));
    var tiny: [4]u8 = undefined;
    try std.testing.expectEqualStrings("New tab", labelWithBadge(&tiny, "New tab", "⌘T"));
}

test "sidebarToggleTip says what a click does now, with its key" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Hide sidebar (⌘B)", sidebarToggleTip(&buf, true, "⌘B"));
    try std.testing.expectEqualStrings("Show sidebar (⌘B)", sidebarToggleTip(&buf, false, "⌘B"));
    try std.testing.expectEqualStrings("Show sidebar", sidebarToggleTip(&buf, false, ""));
}

/// Action labels now share `popover::tooltip_surface`, including queue,
/// file and surface-tab labels. Keep the call-site names for rich-card callers.
pub const Look = enum { text, queue, file, tab };

const label_shadow = [_]ui.Shadow{.{ .color = .{ .a = 0.18 }, .y = 2, .blur = 6 }};

pub const Tip = struct {
    text: []const u8,
    delay: f32 = standard,
    look: Look = .text,
    /// Right of a tall, thin control (a window-edge handle) rather than
    /// below it, where it would hang far from the pointer.
    beside: bool = false,
};

/// GPUI's line for `size`-point text (`phi` times it, on the device pixel).
fn line(size: f32) f32 {
    return @round(size * 1.618 * 2) / 2;
}

/// `size`-point text in `color` on GPUI's line. A tooltip is laid out as a
/// root of its own, so it is in the window's font, the system's, unless it
/// sets the app's (`FileEditorTooltip` does: `app_font`).
fn style(size: f32, color: ui.Color, app_font: bool) ui.TextStyle {
    var s: ui.TextStyle = .{ .size = size, .line_height = line(size), .color = color };
    if (comptime @hasField(ui.TextStyle, "system_font")) s.system_font = !app_font;
    return s;
}

/// `d` with the tooltip `t` (nothing for an empty text).
pub fn on(d: ui.Div, k: theme.Colors, t: Tip) ui.Div {
    if (comptime !has) return d;
    if (t.text.len == 0) return d;
    var o = options(k, t.look, t.delay);
    if (t.beside) o.side = .right;
    return d.tooltip(t.text, o);
}

/// The box and text of `look`.
pub fn options(k: theme.Colors, look: Look, delay: f32) if (has) ui.TooltipOptions else void {
    if (comptime !has) return;
    _ = k;
    _ = look;
    // Theme::tooltip_colors is deliberately the same opaque charcoal in
    // light and dark appearances, independent of popup/glass surface roles.
    return .{
        .delay = delay,
        .background = ui.Color.hex(0x282828),
        .border = ui.Color.hex(0x383838),
        .padding = .xy(12, 5),
        .radius = 13,
        .max_width = 380,
        .shadows = &label_shadow,
        .text = .{ .size = 13, .line_height = 18, .color = ui.Color.hex(0xf8f8f8) },
    };
}

/// `ProjectIconTooltip` (shell/project_icon.rs): the project's name over
/// its device, in a frosted card (max_w 320, px 9, py 7, gap 3, a
/// `border_strong` line, `shadow_md`), after the session row's delay.
pub fn project(c: *ui.Context, d: ui.Div, k: theme.Colors, name: []const u8, device: []const u8) ui.Div {
    if (comptime !has) return d;
    // Drawn after the view: kept in the frame's memory till then.
    const p = c.alloc().create(Project) catch return d;
    p.* = .{ .name = name, .device = device, .k = k };
    var o = options(k, .text, delayFor(.session_row));
    // Project previews remain rich cards, not compact action labels.
    o.background = k.composer;
    o.border = k.border_strong;
    o.padding = .xy(9, 7);
    o.radius = 6;
    o.shadows = &ui.Shadow.md;
    o.max_width = 320;
    return d.tooltipWith(p, Project.draw, o);
}

test "compact action tooltips use the shared opaque app-font bubble in both appearances" {
    if (comptime !has) return error.SkipZigTest;
    for ([_]bool{ false, true }) |dark| {
        for ([_]Look{ .text, .queue, .file, .tab }) |look| {
            const o = options(theme.colors(dark), look, obscure);
            try std.testing.expectEqual(ui.Color.hex(0x282828), o.background.?);
            try std.testing.expectEqual(ui.Color.hex(0x383838), o.border.?);
            try std.testing.expectEqual(ui.Color.hex(0xf8f8f8), o.text.color.?);
            try std.testing.expectEqual(@as(f32, 13), o.text.size);
            try std.testing.expectEqual(@as(f32, 18), o.text.line_height);
            try std.testing.expect(!o.text.system_font);
            try std.testing.expectEqual(@as(f32, 12), o.padding.left);
            try std.testing.expectEqual(@as(f32, 5), o.padding.top);
            try std.testing.expectEqual(@as(f32, 13), o.radius);
            try std.testing.expectEqual(@as(f32, 380), o.max_width);
            try std.testing.expectEqual(obscure, o.delay);
            try std.testing.expectEqual(@as(usize, 1), o.shadows.len);
            try std.testing.expectEqual(label_shadow[0], o.shadows[0]);
        }
    }
}

const Project = struct {
    name: []const u8,
    device: []const u8,
    k: theme.Colors,

    fn draw(p: *Project, c: *ui.Context) void {
        const col = ui.div(c).column().gap(3);
        defer col.end();
        var name = style(11, p.k.text, false);
        name.weight = .medium;
        name.truncate = .ellipsis;
        var device = style(11, p.k.muted, false);
        device.truncate = .ellipsis;
        ui.text(c, p.name, name);
        ui.text(c, p.device, device);
    }
};
