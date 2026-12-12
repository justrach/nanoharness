//! The desktop's 56-point removable attachment tiles, wrapping at the pill.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const attachments = @import("app_attachments.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const theme = @import("theme.zig");
const themes = @import("themes.zig");
const pasted_text = @import("view_pasted_text.zig");
const tip = @import("view_tooltip.zig");
const control = @import("control_behavior.zig");

/// Opaque hover backing for the remove badge: compositing `k.hover` onto
/// `k.composer` prevents translucent alpha from letting dark thumbnails bleed through.
pub fn removeHoverBg(k: theme.Colors) ui.Color {
    return themes.over(k.composer, k.hover);
}

pub fn strip(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const n = attachments.count(a);
    if (n == 0) return;
    const items = c.alloc().alloc(*attachments.Item, n) catch return;
    var at: usize = 0;
    for (a.attachments.items.items) |item| if (item.active(a)) {
        items[at] = item;
        at += 1;
    };
    if (attachments.hasFailure(a)) {
        ui.key(c, "attachment-failures");
        const errors = ui.div(c).column().wFull().maxH(110).px(16).pt(12).gap(6).scrollY();
        defer errors.end();
        for (items) |item| {
            if (item.status != .failed) continue;
            const reason = item.failure orelse "";
            const card = ui.div(c).column().wFull().px(10).py(7).gap(2).rounded(8).bg(k.danger.alpha(if (k.dark) 0.14 else 0.08));
            defer card.end();
            ui.text(c, c.print("Upload failed: {s}", .{item.name}), .{ .size = 12, .weight = .semibold, .color = k.danger, .wrap = true });
            if (reason.len != 0) ui.text(c, reason, .{ .size = 12, .color = k.text, .wrap = true });
            ui.text(c, "Remove this attachment to send without it.", .{ .size = 12, .color = k.muted, .wrap = true });
        }
    }
    const per_row: usize = @intFromFloat(@max(1, @floor((w - 32 + 8) / 64)));
    const area = ui.div(c).column().wFull().maxH(148).px(16).pt(12).gap(8).scrollY().scrollbar(.{ .overlay = k.muted.alpha(0.45) });
    defer area.end();
    var row: usize = 0;
    while (row < items.len) : (row += per_row) {
        const line = ui.div(c).row().gap(8);
        defer line.end();
        for (items[row..@min(row + per_row, items.len)]) |item| {
            ui.key(c, &item.id);
            const tile = ui.div(c).column().w(56).gap(2);
            defer tile.end();
            {
                const thumb = ui.div(c).row().size(56, 56).center().rounded(8).border(if (item.status == .failed) k.danger else k.border).bg(k.hover).clip();
                defer thumb.end();
                picture(c, k, &item.id, item.name, item.preview());
                if (item.pasted_text) {
                    const label = c.print("Preview {s}", .{item.name});
                    _ = tip.on(thumb.hover(k.ink(0.1)), k, .{ .text = label });
                    if (control.activate(c, thumb, k, label, true, false)) pasted_text.open(c, a, item);
                } else if (item.status == .failed and thumb.clicked()) item.start();
                if (item.status != .ready or (attachments.isImageName(item.name) and item.preview().len == 0)) {
                    const state = ui.div(c).row().absolute().offset(38, 38).size(18, 18).center().roundedFull().bg(k.composer);
                    defer state.end();
                    icons.icon(c, if (item.status == .failed) .refresh else .@"clock-circle", 12, if (item.status == .failed) k.danger else k.muted, 0);
                    if (item.pasted_text and item.status == .failed) {
                        const label = "Retry upload";
                        _ = tip.on(state.hover(removeHoverBg(k)), k, .{ .text = label });
                        if (control.activate(c, state, k, label, true, false)) item.start();
                    }
                }
            }
            kit.ellipsisText(c, item.name, .{ .size = 10, .line_height = 12, .color = k.muted }, 56);
            const remove = ui.div(c).row().absolute().offset(36, 0).size(20, 20).center().roundedFull().bg(k.composer).hover(removeHoverBg(k));
            defer remove.end();
            icons.icon(c, .close, 10, k.muted, 0);
            if (remove.clicked()) {
                item.remove();
                c.changed = true;
            }
        }
    }
}

/// Identical 56-point picture content for staged, restored and sent refs.
/// Empty/unavailable read-back stays a file tile, not a raw transport path.
pub fn picture(c: *ui.Context, k: theme.Colors, key: []const u8, name: []const u8, bytes: []const u8) void {
    if (bytes.len > 0 and bytes.len <= attachments.max_bytes and (attachments.isImageName(name) or std.mem.endsWith(u8, key, ".jpg"))) {
        if (ui.image(c, .{ .key = key, .source = .{ .encoded = bytes }, .max_width = 56, .max_height = 56, .radius = 6, .scale = 1 })) return;
    }
    icons.icon(c, .document, 24, k.muted, 0);
}
