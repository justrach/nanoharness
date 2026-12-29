//! Desktop project identities. The picker's preview and all project glyphs
//! share the monogram palette. Space ids distinguish same-named projects.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const wf = @import("workflow_sidebar.zig");
const icons = @import("icons.zig");
const theme = @import("theme.zig");
const rules = @import("rules.zig");
const surface = @import("menu_surface.zig");
const tip = @import("view_tooltip.zig");
const mk = @import("view_menu_kit.zig");

pub fn get(a: *const App, id: ?[]const u8) ?wf.Project {
    return a.settings.sidebar_workflow.projects.map.get(id orelse return null);
}

pub fn tint(k: theme.Colors, color: wf.Color) ui.Color {
    const tone: rules.ProjectTone = switch (color) {
        .blue => .blue,
        .green => .green,
        .orange => .orange,
        .purple => .purple,
        .red => .red,
    };
    return theme.ensureContrast(rules.projectColor(tone, k.dark), k.shell, 3);
}

pub fn draw(c: *ui.Context, k: theme.Colors, style: wf.Project, size: f32) void {
    icons.icon(c, style.icon, size, tint(k, style.color), 0);
}

pub fn glyph(c: *ui.Context, k: theme.Colors, style: ?wf.Project, size: f32, fallback: icons.Name, ink: ui.Color) void {
    if (style) |p| draw(c, k, p, size) else icons.icon(c, fallback, size, ink, 0);
}

const choices = [_]icons.Name{ .folder, .star, .terminal, .globe, .cloud };
const colors = std.enums.values(wf.Color);
const columns = choices.len;
const first_color = 1 + columns;
const reset = first_color + colors.len;
const cell = 36;
const spacing = 6;
// Header, two captions and rows, bottom inset and the optional reset action.
pub const max_height = 2 * (surface.padding + 1) + 32 + 5 + 2 * (28 + cell) + 6 + 5 + 32;
pub const width: f32 = @floatFromInt(10 + 2 * 8 + columns * cell + (columns - 1) * spacing);
pub const title = "Project appearance";

/// Back, two aligned rows of choices, then Reset when a style is saved.
pub fn keys(c: *ui.Context, cur: *mk.MenuCursor) void {
    const S = ui.Shortcut;
    const at = cur.at orelse 0;
    if (c.shortcut(.{ .key = S.left })) {
        cur.at = at -| 1;
    } else if (c.shortcut(.{ .key = S.right })) {
        cur.at = @min(at + 1, cur.count -| 1);
    } else if (c.shortcut(.{ .key = S.tab })) {
        cur.at = rules.menuStep(at, cur.count, 1);
    } else if (c.shortcut(.{ .key = S.tab, .shift = true })) {
        cur.at = rules.menuStep(at, cur.count, -1);
    } else if (c.shortcut(.{ .key = S.down })) {
        cur.at = if (at == 0) 1 else if (at < first_color) at + columns else if (at < reset and cur.count > reset) reset else 0;
    } else if (c.shortcut(.{ .key = S.up })) {
        cur.at = if (at == 0) cur.count -| 1 else if (at == reset) first_color else at -| columns;
    } else {
        _ = cur.keys(c);
        return;
    }
    cur.reveal = true;
    cur.aim.keyed();
}

fn save(a: *App, id: []const u8, value: ?wf.Project) void {
    wf.setProject(&a.settings, id, value) catch |err| {
        const reason = switch (@as(anyerror, err)) {
            error.OutOfMemory => "There’s not enough memory.",
            error.NoSpaceLeft, error.DiskQuota => "There’s no free space for the settings file.",
            error.AccessDenied, error.PermissionDenied, error.ReadOnlyFileSystem => "The settings file isn’t writable.",
            error.SyntaxError, error.UnknownField, error.InvalidEnumTag, error.UnexpectedToken => "The saved sidebar settings are invalid.",
            else => "The settings file couldn’t be read or written.",
        };
        var message: [160]u8 = undefined;
        a.setNotice(std.fmt.bufPrint(&message, "Couldn’t save project appearance. {s}", .{reason}) catch "Couldn’t save project appearance.");
    };
    a.redraw();
}

fn choice(c: *ui.Context, k: theme.Colors, name: []const u8, selected: bool) ui.Div {
    ui.key(c, name);
    const box = tip.on(ui.div(c).size(cell, cell).center().rounded(surface.inner_radius).control(), k, .{ .text = name });
    c.addA11y(box.index, .button, name, "", selected, true);
    return box;
}

fn caption(c: *ui.Context, k: theme.Colors, name: []const u8) void {
    const line = ui.div(c).row().wFull().h(28).px(8).pt(4).itemsCenter();
    defer line.end();
    ui.text(c, name, .{ .size = 12, .weight = .medium, .color = k.muted });
}

/// The project menu changes pages in place, so no pointer crossing is needed.
/// A choice commits immediately and leaves the other row available.
pub fn picker(c: *ui.Context, a: *App, k: theme.Colors, id: []const u8, cur: *mk.MenuCursor) bool {
    const saved = get(a, id);
    const style = saved orelse wf.Project{ .icon = .folder, .color = .blue };
    {
        ui.key(c, "project-appearance-back");
        const back = ui.div(c).row().wFull().h(32).px(8).gap(8).itemsCenter().rounded(surface.inner_radius).control();
        defer back.end();
        c.addA11y(back.index, .button, "Back to project menu", "", false, true);
        icons.icon(c, .@"alt-arrow-left", 14, k.muted, 0);
        ui.text(c, title, .{ .size = 13, .weight = .medium, .color = k.text });
        if (cur.row(back, k.selected, false).picked) return true;
    }
    surface.separator(c, k, width);
    caption(c, k, "Icon");
    {
        const row = ui.div(c).row().px(8).gap(spacing);
        defer row.end();
        for (choices) |icon| {
            const name = c.print("Use {s} icon", .{@tagName(icon)});
            const selected = saved != null and icon == style.icon;
            const box = choice(c, k, name, selected);
            defer box.end();
            const ink = tint(k, style.color);
            if (selected) _ = box.bg(ink.alpha(0.12)).border(ink.alpha(0.55)).borderW(1);
            icons.icon(c, icon, 18, if (selected) ink else k.text, 0);
            if (cur.row(box, k.selected, false).picked) save(a, id, .{ .icon = icon, .color = style.color });
        }
    }
    caption(c, k, "Color");
    {
        const row = ui.div(c).row().px(8).gap(spacing);
        defer row.end();
        for (colors) |color| {
            const name = c.print("Use {s}", .{@tagName(color)});
            const selected = saved != null and color == style.color;
            const box = choice(c, k, name, selected);
            defer box.end();
            const ink = tint(k, color);
            const ring = ui.div(c).size(26, 26).center().roundedFull();
            defer ring.end();
            if (selected) _ = ring.border(ink).borderW(1);
            const swatch = ui.div(c).size(20, 20).center().roundedFull().bg(ink);
            defer swatch.end();
            if (selected) icons.icon(c, .check, 13, k.onColor(ink), 0);
            if (cur.row(box, k.selected, false).picked) save(a, id, .{ .icon = style.icon, .color = color });
        }
    }
    ui.div(c).h(6).end();
    if (saved != null) {
        surface.separator(c, k, width);
        ui.key(c, "project-appearance-reset");
        const row = ui.div(c).row().wFull().h(32).px(8).gap(8).itemsCenter().rounded(surface.inner_radius).control();
        defer row.end();
        const name = "Reset appearance";
        c.addA11y(row.index, .button, name, "", false, true);
        icons.icon(c, .restart, 14, k.muted, 0);
        ui.text(c, name, .{ .size = 13, .color = k.text });
        if (cur.row(row, k.selected, false).picked) {
            save(a, id, null);
            cur.at = 1;
        }
    }
    return false;
}
