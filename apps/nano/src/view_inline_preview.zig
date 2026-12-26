//! A request stays in the selected chat's dock. Its controls never replace
//! the writing field, and a live snapshot can only act on its own endpoints.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const previews = @import("app_previews.zig");
const kit = @import("view_kit.zig");
const theme = @import("theme.zig");
const icons = @import("icons.zig");

pub fn cancel(a: *App) void {
    a.previews.cancelRequest();
    a.view.focus_composer = true;
    a.redraw();
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors, width: f32, has_gap: bool) void {
    const p = &a.previews;
    if (p.request == null) return;
    const waiting = p.local_sites.len == 0;
    ui.key(c, c.print("inline-preview-{d}", .{p.accepted_sequence}));
    const wrap = ui.div(c).column().w(width).pb(if (has_gap) 0 else @import("view_queue.zig").gap);
    defer wrap.end();
    const card = ui.div(c).column().wFull().border(k.border).borderW(1).rounded(12).clip();
    defer card.end();
    const first = c.focusable_ids.items.len;
    {
        const head = ui.div(c).row().wFull().itemsCenter().pl(12).pr(4).py(4).gap(8);
        defer head.end();
        if (width >= 280) {
            const mark = ui.div(c).size(16, 16).center().offset(0, kit.capNudge(kit.type_body));
            defer mark.end();
            if (waiting) kit.miniSpinner(c, k.accent) else icons.icon(c, .globe, 15, k.muted, 0);
        }
        {
            const words = ui.div(c).column().grow().w(0).clip();
            defer words.end();
            ui.text(c, if (waiting) "Waiting for a preview server…" else "Which preview do you want?", kit.style(c, kit.type_body, 18, .{
                .weight = .medium,
                .color = if (waiting) k.muted else k.text,
                .wrap = true,
            }));
        }
        if (kit.actionButton(c, k, "Cancel", .{
            .kind = .quiet,
            .name = "Cancel preview request",
            .tip = "Cancel preview request (Esc)",
            .icon = if (width < 240) .close else null,
            .icon_only = width < 240,
        })) return cancel(a);
    }
    if (!waiting) {
        kit.hairline(c, k);
        const inset = ui.div(c).column().wFull().p(4);
        defer inset.end();
        const pane_h = @import("view_transcript.zig").paneHeight(c, a) orelse c.size.h;
        const rows = ui.div(c).column().wFull().maxH(@max(36, @min(144, pane_h * 0.22)))
            .scrollY().scrollbar(.{ .overlay = k.muted.alpha(0.5) });
        defer rows.end();
        for (p.local_sites) |index| {
            if (site(c, k, p.services[index], width, rows.id())) {
                previews.choose(a, index);
                return;
            }
        }
    }
    navigate(c, a, c.focusable_ids.items[first..]);
}

fn site(c: *ui.Context, k: theme.Colors, service: previews.Service, width: f32, scroll: u64) bool {
    const clean = @import("tools.zig").singleLine(c.alloc(), service.name);
    const name = if (clean.len == 0) "Local server" else clean;
    const endpoint = service.url["http://".len..];
    const label = c.print("Open {s} at {s}", .{ name, endpoint });
    // A pointer-down or assistive press from the previous tree cannot choose a
    // different service that has moved into this row in the meantime.
    ui.key(c, service.url);
    const row = kit.pressFeedback(ui.div(c).row().wFull().h(36).px(8).gap(8).itemsCenter()
        .rounded(kit.nestedRadius(12, 4)).hover(k.hover).control());
    defer row.end();
    const pressed = @import("control_behavior.zig").activate(c, row, k, label, true, false);
    if (c.focus == row.id() and c.keyboard_modality) @import("view_menu_kit.zig").revealRow(c, scroll, row);
    const room = @max(0, width - 24 - 8 - 14);
    const addr_style = kit.tabular(kit.style(c, kit.type_caption, 16, .{ .color = k.muted, .mono = true }));
    const meta = @min(@ceil(c.text.width(endpoint, addr_style)), @max(0, room - 64), room * 0.6);
    const show_meta = meta >= 50;
    const name_width = if (show_meta) room - meta - 8 else room;
    const st = kit.style(c, kit.type_body, 18, .{ .color = k.text });
    if (!show_meta or c.text.width(name, st) > name_width or c.text.width(endpoint, addr_style) > meta)
        _ = @import("view_tooltip.zig").on(row, k, .{ .text = label });
    {
        const text = ui.div(c).row().w(0).grow().clip();
        defer text.end();
        kit.ellipsisText(c, name, st, name_width);
    }
    if (show_meta) {
        const buf = c.alloc().alloc(u8, endpoint.len + 3) catch return pressed;
        const measure = @import("view_git_workflow.zig").Measure{ .c = c, .st = addr_style };
        ui.text(c, @import("github_display.zig").middleTruncate(buf, endpoint, meta, measure), addr_style);
    }
    const arrow = ui.div(c).size(14, 14).center().offset(0, kit.capNudge(kit.type_body));
    defer arrow.end();
    icons.icon(c, .@"arrow-right", 14, k.muted, 0);
    return pressed;
}

/// Tab enters the choices from the composer. Navigation within the card uses
/// real button focus, so Enter, Space, clicks and VoiceOver use one action.
fn navigate(c: *ui.Context, a: *App, ids: []const u64) void {
    if (ids.len == 0 or @import("view.zig").menuKeepsKeys(a)) return;
    const from_field = c.focus == a.view.composer_id and c.focus != 0;
    const current = std.mem.indexOfScalar(u64, ids, c.focus);
    if (from_field) {
        if (c.edits.get(c.focus)) |e| if (e.marked != null) return;
        if (!c.shortcut(.{ .key = ui.Shortcut.tab }) and c.input.key != .tab) return;
        c.focus = ids[if (ids.len > 1) @as(usize, 1) else 0];
    } else if (current) |at| {
        if (c.shortcut(.{ .key = ui.Shortcut.down })) {
            c.focus = ids[(at + 1) % ids.len];
        } else if (c.shortcut(.{ .key = ui.Shortcut.up })) {
            c.focus = ids[(at + ids.len - 1) % ids.len];
        } else return;
    } else return;
    c.input.ops = &.{};
    c.input.key = null;
    c.focus_indicated = true;
    c.changed = true;
}
