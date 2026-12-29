const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const flow = @import("workflow_composer.zig");
const App = @import("app.zig").App;

// A 306pt composer (336 with dictation) can still fit the original
// 200pt writing area. Keep Drafts in the footer throughout that range
// so adding a newline or deleting it never moves the trigger.
pub fn inFooter(a: *const App, w: f32) bool {
    return flow.available(a) and w >= 306 and w < 400;
}

pub const footer_size: f32 = 24;

pub fn width(a: *App, w: f32) f32 {
    if (!flow.available(a) or w < 102 or inFooter(a, w)) return 0;
    return if (w < 400) 28 else 64;
}

pub fn button(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    draw(c, a, k, width(a, w), 28);
}

pub fn footerButton(c: *ui.Context, a: *App, k: theme.Colors) void {
    draw(c, a, k, footer_size, footer_size);
}

fn draw(c: *ui.Context, a: *App, k: theme.Colors, size: f32, height: f32) void {
    if (size == 0) return;
    ui.key(c, "composer-drafts");
    const open = a.prompt_stash.menu != null;
    const base = ui.div(c).row().size(size, height).gap(4).center().rounded(7);
    const b = @import("view_tooltip.zig").on(base, k, .{ .text = "Drafts and send options" });
    defer b.end();
    if (open or b.hovered()) _ = b.bg(k.selected);
    if (size > 28) {
        ui.text(c, "Drafts", .{ .size = 12, .weight = .medium, .color = k.muted });
        icons.icon(c, .@"alt-arrow-up", 12, k.muted, 0);
    } else icons.icon(c, .@"archive-minimalistic", 16, k.muted, 0);
    if (!@import("control_behavior.zig").activate(c, b, k, "Drafts", true, open)) return;
    @import("view.zig").closeTransientPopovers(a);
    if (open) return;
    flow.reload(a) catch {
        a.setNotice("Couldn’t read saved prompts from local storage.");
        if (flow.recovered(a) == 0) return a.redraw();
    };
    a.view.focus_composer = false;
    c.focus = 0;
    a.view.popup = .{};
    a.prompt_stash.menu = c.rects.get(c.node(b.index).id);
}

fn row(c: *ui.Context, a: *App, k: theme.Colors, icon: icons.Name, label: []const u8, w: f32, enabled: bool) bool {
    const d = ui.div(c).row().wFull().h(32).px(8).gap(8).itemsCenter().rounded(7);
    defer d.end();
    const picked = enabled and a.view.popup.row(d, k.selected, false).picked;
    c.addA11y(d.index, .button, label, "", false, enabled);
    icons.icon(c, icon, 15, if (enabled) k.muted else k.faint, 0);
    kit.ellipsisText(c, label, .{ .size = 13, .color = if (enabled) k.text else k.faint }, w - 54);
    if (picked) {
        a.prompt_stash.menu = null;
        a.view.focus_composer = true;
        c.changed = true;
    }
    return picked;
}

pub fn menu(c: *ui.Context, a: *App, k: theme.Colors) void {
    const anchor = a.prompt_stash.menu orelse return;
    if (!flow.available(a) or a.view.settings_open) {
        a.prompt_stash.menu = null;
        return;
    }
    {
        const shield = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(4);
        defer shield.end();
        if (shield.clicked()) {
            a.prompt_stash.menu = null;
            c.changed = true;
            return;
        }
    }
    var n = flow.recovered(a);
    for (a.prompt_stash.rows()) |s| if (s.here(a)) {
        n += 1;
    };
    const w = @min(284, c.size.w - 16);
    const h = @min(340, c.size.h - 16, 72 + (if (n == 0) @as(f32, 0) else 25 + 32 * @as(f32, @floatFromInt(n))));
    const x = @max(8, @min(c.size.w - w - 8, anchor.x + anchor.w - w));
    const y = @max(8, anchor.y - h - 6);
    ui.key(c, "drafts-popup");
    const card = kit.shadowLg(ui.div(c).fixed().offset(x, y).size(w, h).layer(5).column().p(4).bg(k.composer).border(k.border).borderW(1).rounded(12));
    defer card.end();
    a.view.popup.begin(.drafts);
    defer a.view.popup.end();
    const at = c.nodes.items.len;
    ui.scroll(c, .{ .width = .fill, .height = .fill, .direction = .column, .scrollbar = .{ .overlay = k.faint.alpha(0.5) } });
    defer ui.end(c);
    a.view.popup.scroll = c.node(@intCast(at)).id;
    const has_draft = !flow.empty(a);
    if (row(c, a, k, .@"archive-minimalistic", "Stash prompt", w, has_draft)) {
        _ = flow.stash(a);
        return;
    }
    if (row(c, a, k, .@"arrow-up-right", "Send and advance", w, has_draft and flow.canAdvance(a))) {
        flow.sendAndAdvance(a, @import("view_sidebar.zig").visibleSessionIds(c, a));
        return;
    }
    if (n == 0) return;
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    {
        const heading = ui.div(c).row().h(24).px(8).itemsCenter();
        defer heading.end();
        ui.text(c, if (a.selected != null) "Saved in this chat" else "Saved for this project", .{ .size = 11, .weight = .medium, .color = k.muted });
    }
    for (a.prompt_stash.recovery.items) |r| {
        if (r.value.here(a) and savedRow(c, a, k, w, r.value, true)) return;
    }
    for (a.prompt_stash.rows()) |s| {
        if (s.here(a) and savedRow(c, a, k, w, s, false)) return;
    }
}

fn savedRow(c: *ui.Context, a: *App, k: theme.Colors, w: f32, s: flow.Saved, recovery: bool) bool {
    ui.key(c, s.id);
    const title = if (recovery) c.print("Unsaved · {s}", .{s.title()}) else c.alloc().dupe(u8, s.title()) catch return false;
    if (!row(c, a, k, if (s.paths.len > 0) .paperclip else .document, title, w, true)) return false;
    const id = c.alloc().dupe(u8, s.id) catch return true;
    _ = flow.restoreSelected(a, 0, id);
    return true;
}
