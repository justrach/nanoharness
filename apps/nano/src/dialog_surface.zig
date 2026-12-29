//! The shared centered sheet. Fields, copy, and actions use the same inset
//! even in a narrow window. Only the sheet moves when it appears.
const ui = @import("nanoui").ui;
const Colors = @import("theme.zig").Colors;
const kit = @import("view_kit.zig");
const control = @import("control_behavior.zig");

pub const gutter = 12;

pub fn width(c: *ui.Context) f32 {
    return @min(392, @max(0, c.size.w - 2 * gutter));
}

pub fn inset(c: *ui.Context) f32 {
    return if (width(c) < 360) 16 else 20;
}

pub fn innerWidth(c: *ui.Context) f32 {
    return @max(0, width(c) - 2 * (inset(c) + 1));
}

pub fn scrim(c: *ui.Context, k: Colors) ui.Div {
    ui.key(c, "dialog-scrim");
    const d = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(6).bg(shade(k)).center();
    _ = d.interaction();
    return d;
}

pub fn shade(k: Colors) ui.Color {
    return .{ .a = if (k.dark) 0.44 else 0.23 };
}

pub fn reveal(c: *ui.Context, d: ui.Div) ui.Div {
    return d.motion(ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0, .y = 4 },
        .target = .{ .opacity = 1, .y = 0 },
    }));
}

pub fn dialog(c: *ui.Context, k: Colors) ui.Div {
    ui.key(c, "dialog-card");
    const pad = inset(c);
    const sheet = ui.div(c).w(width(c)).maxH(@max(0, c.size.h - 2 * gutter)).p(pad + 1).column().rounded(16)
        .bg(if (k.frosted) .transparent else k.overlay)
        .border(k.ink(if (k.dark) 0.16 else 0.12)).borderW(1).scrollY();
    const d = reveal(c, sheet);
    if (!k.frosted) return kit.shadowLg(d);
    @import("view_palette.zig").frostedBackdropInset(c, k, d, pad);
    return d;
}

pub fn heading(c: *ui.Context, k: Colors, words: []const u8) void {
    ui.text(c, words, .{ .size = 16, .line_height = 22, .weight = .semibold, .wrap = true, .color = k.text });
}

pub fn gap(c: *ui.Context, points: f32) void {
    _ = c.leaf(.{ .height = .{ .px = points } }, .none, null);
}

/// Draw the focus edge on the same frame as initial focus. All the
/// selection, clipboard and keyboard behavior belongs to NanoUI.
pub fn field(c: *ui.Context, k: Colors, buffer: *ui.TextBuffer, autofocus: *bool, label: []const u8, invalid: bool) bool {
    const box = ui.div(c).row().wFull().itemsCenter().px(12).py(8).rounded(8).border(k.border).borderW(1).bg(k.background);
    defer box.end();
    const at = c.nodes.items.len;
    const result = ui.textField(c, buffer, .{
        .placeholder = label,
        .placeholder_color = k.faint,
        .width = .fill,
        .bare = true,
        .size = 14,
        .line_height = 20,
        .caret_color = k.caretColor(),
    });
    if (autofocus.*) {
        c.focus = c.node(@intCast(at)).id;
        c.changed = true;
        autofocus.* = false;
    }
    if (invalid) {
        _ = box.border(k.danger);
    } else if (c.focus == c.node(@intCast(at)).id) {
        _ = box.border(k.caretColor().alpha(if (k.dark) 0.85 else 0.78));
    }
    return result.submitted;
}

pub const Role = enum { quiet, primary, danger };

pub fn action(c: *ui.Context, k: Colors, label: []const u8, role: Role, enabled: bool) bool {
    const fill = switch (role) {
        .quiet => ui.Color.transparent,
        .primary => k.accent,
        .danger => k.danger,
    };
    const b = ui.div(c).row().h(34).px(14).center().rounded(8).control();
    defer b.end();
    const hot = enabled and b.hovered();
    const bg = if (!hot) fill else if (role == .quiet) k.hover else fill.mix(k.text, 0.07);
    _ = b.bg(bg);
    if (!enabled) _ = b.opacity(0.55);
    ui.text(c, label, .{
        .size = 13,
        .weight = .medium,
        .color = if (role == .quiet) k.text else if (role == .primary and !hot) k.onAccent() else k.onColor(bg),
    });
    const activated = control.activate(c, b, k, label, enabled, false);
    // The default focus edge uses the accent, also the primary button fill.
    if (enabled and role != .quiet and c.keyboard_modality and c.focus == c.node(b.index).id)
        _ = b.border(k.onColor(bg)).borderW(2);
    return activated;
}

pub const Answer = enum { none, cancel, confirm };

pub fn buttons(c: *ui.Context, k: Colors, confirm: []const u8, danger: bool) Answer {
    gap(c, 20);
    const r = ui.div(c).row().wFull().gap(8).justifyEnd();
    defer r.end();
    const cancel = action(c, k, "Cancel", .quiet, true);
    if (action(c, k, confirm, if (danger) .danger else .primary, true)) return .confirm;
    return if (cancel) .cancel else .none;
}
