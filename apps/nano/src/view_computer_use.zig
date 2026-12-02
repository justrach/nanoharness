//! Computer use's two surfaces: the switch in Settings › MCP servers, and the
//! indication over the composer while an agent acts in an app on this Mac
//! (app_computer_use.zig holds the state).
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const cu = @import("app_computer_use.zig");
const App = @import("app.zig").App;

/// Settings › MCP servers' Computer use row (macOS only).
pub fn card(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!cu.cardShown(builtin.os.tag)) return;
    const s = &a.computer_use;
    if (!s.known) cu.load(a);
    ui.key(c, "computer-use");
    const live = a.engine.up() and s.known and !s.saving;
    const box = set.card(c, k);
    defer box.end();
    {
        var r = set.row(c, k, true, !live);
        if (live) r = r.control();
        defer r.end();
        const activated = @import("control_behavior.zig").activate(c, r, k, "Computer use", live, s.enabled);
        set.tile(c, k, .monitor);
        const meta = if (!s.known) "Checking…" else if (s.enabled) cu.on_caption else cu.off_caption;
        set.words(c, k, "Computer use", meta, 40);
        const toggled = set.toggle(c, k, s.enabled, live);
        if (toggled or activated) cu.setEnabled(a, !s.enabled);
    }
    if (s.failure.items.len > 0) {
        if (@import("view_settings_accounts_rows.zig").errorStrip(c, k, s.failure.items, false)) s.failure.clearRetainingCapacity();
    }
}

/// Over the composer, in every chat, while an agent acts on this Mac: the
/// chat, the app, and Stop. A soft tint of the warning hue, never a fill.
pub fn banner(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const s = &a.computer_use;
    if (s.active.items.len == 0) return;
    // Stop changes the list: it runs once the rows are drawn.
    var stop_buf: [128]u8 = undefined;
    var stop_id: ?[]const u8 = null;
    defer if (stop_id) |id| cu.stop(a, id);
    const wrap = ui.div(c).column().w(w).pb(6).gap(4);
    defer wrap.end();
    for (s.active.items) |item| {
        ui.key(c, item.chat_id);
        const title = if (a.findChat(item.chat_id)) |chat| chat.title orelse "" else "";
        var buf: [160]u8 = undefined;
        const words = cu.indicatorText(&buf, title, item.app);
        const hue = k.warning;
        const ink = if (k.dark) hue.mix(.white, 0.2) else hue.mix(.black, 0.35);
        const row = ui.div(c).row().wFull().px(10).py(5).gap(8).itemsCenter().rounded(10)
            .bg(hue.alpha(if (k.dark) 0.16 else 0.12));
        defer row.end();
        icons.icon(c, .monitor, 13, ink, 0);
        {
            const text = ui.div(c).row().grow().minW(0);
            defer text.end();
            kit.ellipsisText(c, words, .{ .size = 12, .line_height = 16, .color = ink, .weight = .medium }, @max(w - 10 * 2 - 13 - 8 * 2 - 52, 40));
        }
        ui.key(c, "stop");
        const stop = kit.pressFeedback(ui.div(c).row().px(8).py(2).rounded(6).hover(hue.alpha(0.18)).control());
        defer stop.end();
        c.addA11y(stop.index, .button, "Stop the agent using this Mac", "", false, true);
        ui.text(c, "Stop", .{ .size = 12, .line_height = 16, .weight = .medium, .color = ink });
        if (stop.clicked() and item.chat_id.len <= stop_buf.len) {
            @memcpy(stop_buf[0..item.chat_id.len], item.chat_id);
            stop_id = stop_buf[0..item.chat_id.len];
        }
    }
}
