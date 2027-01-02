//! One Tab stop for a short horizontal choice group. Arrow/Home/End move focus;
//! Enter/Space commit separately, so browsing focus never starts a host request.
//! The one "pick one of N" control: settings rows and the GitHub state
//! filter use `pick` with the `.settings` look, the GitHub panes' section
//! tabs the `.tabs` look (`choicesLook`).
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const behavior = @import("control_behavior.zig");
const max_options = 5;

const State = struct {
    id: u64 = 0,
    active: usize = 0,
    selected: ?usize = null,
    recover: bool = false,
};

/// Keyboard behavior shared by segments and wrapping pills. Only the active
/// option is in the Tab order. A stored custom value can have no matching
/// preset, and hardware limits can disable the tail of a list.
pub const Roving = struct {
    state: *State,
    available: usize,
    move_focus: bool,

    pub fn begin(c: *ui.Context, group: ui.Div, name: []const u8, selected: ?usize, available: usize, vertical: bool) Roving {
        c.addA11y(group.index, .group, name, "", false, true);
        const s = c.state(State, "roving-focus");
        const focused = s.id != 0 and s.id == c.focus;
        if (available == 0) {
            if (focused) s.recover = true;
            return .{ .state = s, .available = 0, .move_focus = false };
        }
        if (s.id == 0 or s.selected != selected or s.active >= available) {
            const at = selected orelse 0;
            s.active = if (at < available) at else 0;
        }
        s.selected = selected;
        const recover = s.recover and c.focus == 0;
        s.recover = false;
        if (focused) {
            if (keyPress(c, .left, ui.Shortcut.left) or (vertical and keyPress(c, .up, ui.Shortcut.up)))
                s.active = (s.active + available - 1) % available;
            if (keyPress(c, .right, ui.Shortcut.right) or (vertical and keyPress(c, .down, ui.Shortcut.down)))
                s.active = (s.active + 1) % available;
            if (keyPress(c, .home, ui.Shortcut.home)) s.active = 0;
            if (keyPress(c, .end, ui.Shortcut.end)) s.active = available - 1;
        }
        return .{ .state = s, .available = available, .move_focus = focused or recover };
    }

    pub fn activate(g: Roving, c: *ui.Context, k: theme.Colors, b: ui.Div, i: usize, role: ui.A11yRole, label: []const u8, selected: bool) bool {
        c.addA11y(b.index, role, label, "", selected, i < g.available);
        if (i >= g.available) return false;
        const s = g.state;
        // Focus can be assigned directly to any option. Adopt it as the
        // group's Tab stop before handling Return or Space, unless an arrow
        // is already moving focus away from this option.
        if (!g.move_focus and c.focus == b.id() and i != s.active) {
            s.active = i;
            c.changed = true;
        }
        const active = i == s.active;
        if (active) {
            s.id = b.id();
            if (g.move_focus and c.focus != s.id) {
                c.focus = s.id;
                c.changed = true;
            }
        }
        const interaction = c.interact(b.index, .{ .focusable = active });
        behavior.indicate(c, b, k, interaction.focused);
        if (!interaction.clicked) return false;
        s.active = i;
        s.id = b.id();
        c.focus = s.id;
        c.changed = true;
        return true;
    }
};

/// One choice: its words, an optional glyph before them, and the face its
/// words are set in (a font picker previews each font in itself).
pub const Option = struct {
    label: []const u8,
    icon: ?icons.Name = null,
    family: ?[]const u8 = null,
};

pub const Look = enum {
    /// 24 tall in a bordered well: toolbars and panels.
    compact,
    /// 32 tall segments in a borderless 36-point well, so a settings row's
    /// control is as tall as its tile and every segment is a full hit target.
    settings,
    /// A row of words with no well, the chosen one in primary ink over a
    /// 2-point accent rule: a pane's section tabs (Summary / Code /
    /// Activity). Each word is a full 32-point target.
    tabs,

    fn height(l: Look) f32 {
        return switch (l) {
            .compact => 24,
            .settings, .tabs => 32,
        };
    }
    fn inset(l: Look) f32 {
        return switch (l) {
            .compact, .settings => 2,
            .tabs => 0,
        };
    }
};

const pad_x: f32 = 10;
const icon_size: f32 = 12.5;
const icon_gap: f32 = 5;
const text_size: f32 = 12;
const compact_text_size: f32 = 11.5;

pub fn choices(c: *ui.Context, k: theme.Colors, key: []const u8, labels: []const []const u8, selected: usize, enabled: bool, role: ui.A11yRole) ?usize {
    std.debug.assert(labels.len > 0 and labels.len <= max_options);
    var opts: [max_options]Option = undefined;
    for (labels, 0..) |label, i| opts[i] = .{ .label = label };
    return pick(c, k, key, opts[0..labels.len], selected, enabled, role, .compact);
}

/// `choices` in another look.
pub fn choicesLook(c: *ui.Context, k: theme.Colors, key: []const u8, labels: []const []const u8, selected: usize, enabled: bool, role: ui.A11yRole, look: Look) ?usize {
    std.debug.assert(labels.len > 0 and labels.len <= max_options);
    var opts: [max_options]Option = undefined;
    for (labels, 0..) |label, i| opts[i] = .{ .label = label };
    return pick(c, k, key, opts[0..labels.len], selected, enabled, role, look);
}

const tab_pad_x: f32 = 4;
const tab_gap: f32 = 8;
const tab_text_size: f32 = 13;

/// A segment's width in the `.settings` look: wide enough for its words at
/// the selected weight, so choosing one never moves its neighbours.
fn segmentWidth(c: *ui.Context, o: Option) f32 {
    const words = c.text.width(o.label, .{ .size = text_size, .weight = .medium, .family = o.family });
    return 2 * pad_x + (if (o.icon != null) icon_size + icon_gap else 0) + @ceil(words);
}

/// The whole group's width in the `.settings` look, for a row's words to
/// leave room for it.
pub fn width(c: *ui.Context, options: []const Option) f32 {
    const l: Look = .settings;
    var w: f32 = 2 * l.inset() + l.inset() * @as(f32, @floatFromInt(options.len - 1));
    for (options) |o| w += segmentWidth(c, o);
    return w;
}

pub fn pick(c: *ui.Context, k: theme.Colors, key: []const u8, options: []const Option, selected: usize, enabled: bool, role: ui.A11yRole, look: Look) ?usize {
    return pickImpl(c, k, key, options, selected, enabled, role, look, null);
}

pub fn pickFit(c: *ui.Context, k: theme.Colors, key: []const u8, options: []const Option, selected: usize, enabled: bool, role: ui.A11yRole, look: Look, max_w: f32) ?usize {
    return pickImpl(c, k, key, options, selected, enabled, role, look, max_w);
}

fn pickImpl(c: *ui.Context, k: theme.Colors, key: []const u8, options: []const Option, selected: usize, enabled: bool, role: ui.A11yRole, look: Look, max_w: ?f32) ?usize {
    std.debug.assert(options.len > 0 and options.len <= max_options and selected < options.len);
    const stacked = if (max_w) |mw| look == .settings and width(c, options) > mw else false;
    ui.key(c, key);
    const well = if (stacked)
        ui.div(c).column().w(max_w.?).p(look.inset()).gap(look.inset()).rounded(8)
    else
        ui.div(c).row().p(look.inset()).gap(look.inset()).itemsCenter().rounded(8);
    const group = switch (look) {
        .compact => well.bg(k.ink(if (k.dark) 0.045 else 0.04)).border(k.border).borderW(1),
        .settings => well.bg(k.ink(if (k.dark) 0.08 else 0.055)),
        .tabs => well.gap(tab_gap),
    };
    defer group.end();
    const focus = Roving.begin(c, group, key, selected, if (enabled) options.len else 0, stacked);
    var chosen: ?usize = null;
    for (options, 0..) |o, i| {
        ui.key(c, o.label);
        const is_selected = i == selected;
        // Concentric with the well: 8 outside, 2 in.
        var b = ui.div(c).row().h(look.height()).px(if (look == .tabs) tab_pad_x else pad_x).itemsCenter().rounded(6).control();
        if (look == .settings) {
            b = if (stacked)
                b.wFull().gap(icon_gap)
            else
                b.w(segmentWidth(c, o)).gap(icon_gap).justifyCenter();
        }
        if (look == .tabs) {
            b = b.bg(.transparent);
        } else if (is_selected) {
            b = switch (look) {
                .compact => b.bg(if (k.dark) k.wash(0.11) else k.background).border(if (k.dark) k.ink(0.08) else k.border).borderW(1),
                // The one lit segment: a raised face on the well, edged
                // in the strong border so it reads in both appearances.
                .settings => b.bg(if (k.dark) k.wash(0.13) else k.background).border(if (k.dark) k.ink(0.14) else k.border_strong).borderW(1),
                .tabs => unreachable,
            };
        } else {
            b = b.bg(.transparent);
        }
        defer b.end();
        if (enabled and !is_selected and look != .tabs) _ = b.hover(k.ink(if (k.dark) 0.05 else 0.045));
        if (focus.activate(c, k, b, i, role, o.label, is_selected)) chosen = i;
        const hot = enabled and look == .tabs and b.hovered();
        const color = if (!enabled) k.faint else if (is_selected or hot) k.text else k.muted;
        if (o.icon) |name| {
            // Rule 4: centred on the line box the glyph's ink sat 0.75 pt
            // below the label's cap centre (measured at 2x); half a point up
            // lands it within a quarter.
            const lift = ui.div(c).row().offset(0, -0.5);
            defer lift.end();
            icons.icon(c, name, icon_size, color, 0);
        }
        if (look == .tabs) {
            // Words that keep one weight, so choosing a tab never moves
            // its neighbours.
            const st: ui.TextStyle = .{ .size = tab_text_size, .line_height = 16, .weight = .medium, .color = color, .family = o.family };
            ui.text(c, o.label, st);
            if (is_selected) {
                // A 2-point accent rule along the bottom of the 32-point
                // target, exactly under the words: an absolute child is
                // placed from the padded content box, where the words start.
                const rule = ui.div(c).absolute().offset(0, look.height() - 2).w(@ceil(c.text.width(o.label, st))).h(2).rounded(1).bg(if (enabled) k.accent else k.faint);
                rule.end();
            }
            continue;
        }
        ui.text(c, o.label, .{
            .size = if (look == .settings) text_size else compact_text_size,
            .weight = if (is_selected) .medium else .regular,
            .color = color,
            .family = o.family,
        });
    }
    return chosen;
}

fn keyPress(c: *ui.Context, comptime key: anytype, shortcut: u21) bool {
    if (c.input.cmd or c.input.ctrl or c.input.alt or c.input.shift) return false;
    if (c.input.key == key) {
        c.input.key = null;
        return true;
    }
    return c.shortcut(.{ .key = shortcut });
}
