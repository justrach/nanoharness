const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const surface = @import("menu_surface.zig");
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

const row_h: f32 = 34;
const heading_h: f32 = 28;
const inset = surface.padding + 1;

fn row(c: *ui.Context, a: *App, k: theme.Colors, icon: ?icons.Name, label: []const u8, w: f32, enabled: bool) bool {
    const d = surface.beginRow(c, k, .{ .height = row_h, .gap = 8, .allow_hover = false, .control = enabled });
    defer d.end();
    const picked = enabled and a.view.popup.row(d, k.selected, false).picked;
    c.addA11y(d.index, .button, label, "", false, enabled);
    if (icon) |name| {
        const mark = ui.div(c).size(16, 16).center().offset(0, kit.capNudge(kit.text_title));
        defer mark.end();
        icons.icon(c, name, 15, if (enabled) k.muted else k.faint, 0);
    }
    const icon_w: f32 = if (icon == null) 0 else 16 + 8;
    kit.ellipsisText(c, label, .{ .size = kit.text_title, .color = if (enabled) k.text else k.faint }, w - 2 * (inset + 8) - icon_w);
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
        const shield = surface.backdrop(c, 0, 4);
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
    // The trigger can be inside a multiline field or in the footer below it.
    // Clear the whole writing surface and scroll long lists inside the panel.
    const dock = a.view.composer_anchor orelse anchor;
    const above = @max(0, dock.y - 16);
    const bottom = @max(dock.y + dock.h, anchor.y + anchor.h);
    const below = @max(0, c.size.h - bottom - 16);
    const actions_h = 2 * (inset + row_h);
    const saved_h = if (n == 0) @as(f32, 0) else 1 + heading_h + row_h * @as(f32, @floatFromInt(n));
    const opens_down = above < actions_h and below > above;
    const w = @min(284, c.size.w - 16);
    const h = @min(340, @max(actions_h, if (opens_down) below else above), c.size.h - 16, actions_h + saved_h);
    const x = @max(8, @min(c.size.w - w - 8, anchor.x + anchor.w - w));
    const y = if (opens_down) @min(c.size.h - h - 8, bottom + 8) else @max(8, dock.y - h - 8);
    ui.key(c, "drafts-popup");
    const enter = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0.3, .y = if (opens_down) -3 else 3 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    const card = surface.panel(c, k, .{ .x = x, .y = y, .w = w, .gap = 0 }).h(h).motion(enter);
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
    surface.separator(c, k, null);
    {
        const heading = ui.div(c).row().h(heading_h).px(8).pt(4).itemsCenter();
        defer heading.end();
        ui.text(c, if (a.selected != null) "Saved in this chat" else "Saved for this project", .{ .size = kit.text_caption, .weight = .medium, .color = k.muted });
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
    if (!row(c, a, k, if (s.paths.len > 0) .paperclip else null, title, w, true)) return false;
    const id = c.alloc().dupe(u8, s.id) catch return true;
    _ = flow.restoreSelected(a, 0, id);
    return true;
}
