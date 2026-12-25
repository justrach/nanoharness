//! The Artifacts pane: a header with the item switcher, a caption and the
//! item's actions, then the page. `app_browser.syncNative` mounts the web
//! view over the body's rectangle (`Browser.body_node`); where there is none
//! (a test, a snap, another platform) the body says why.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const menu_surface = @import("menu_surface.zig");
const control_behavior = @import("control_behavior.zig");
const art = @import("artifact_url.zig");
const viewer = @import("artifact_viewer.zig");
const av = @import("app_artifact_viewer.zig");
const artifacts = @import("app_artifacts.zig");
const browser = @import("app_browser.zig");
const App = @import("app.zig").App;

const header_h: f32 = 38;
const button: f32 = 32;
const switcher_pad: f32 = 8;
const row_h: f32 = 34;
const menu_w: f32 = 320;

/// The host pane's width as last laid out.
fn hostWidth(a: *const App) f32 {
    return if (a.view.chrome.host_width > 0) a.view.chrome.host_width else 520;
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors) void {
    const tab = a.panels.activeTab() orelse return;
    const list = av.items(a, c.alloc());
    var item: ?viewer.Item = null;
    if (av.currentKey(a)) |key| for (list) |it| if (std.mem.eql(u8, it.key, key)) {
        item = it;
    };
    // Drawn, so seen (and a page changed while hidden loads again).
    av.markSeen(a);
    // An item gone from the transcript leaves its page up under its own name.
    header(c, a, k, list, item, if (tab.browser) |b| b.title.text() else "Artifacts");
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    if (item) |it| if (it.kind == .hosted) if (artifacts.errorFor(a, it.key)) |why| {
        ui.key(c, "artifact-error");
        const band = ui.div(c).row().wFull().px(12).py(8);
        defer band.end();
        ui.text(c, why, kit.style(c, 12, 16, .{ .color = k.danger, .wrap = true }));
    };
    if (tab.browser) |b| if (b.notice.text().len > 0) {
        const band = ui.div(c).row().wFull().px(12).py(8);
        defer band.end();
        ui.text(c, b.notice.text(), kit.style(c, 12, 16, .{ .color = k.danger, .wrap = true }));
    };
    body(c, a, k, tab.browser, item);
}

fn publicUrlOrCanonical(buf: []u8, item: viewer.Item, public: bool) ?[]const u8 {
    return if (public) art.publicUrl(buf, item.key) else art.canonicalUrl(buf, item.key);
}

fn header(c: *ui.Context, a: *App, k: theme.Colors, list: []const viewer.Item, item: ?viewer.Item, fallback_title: []const u8) void {
    const bar = ui.div(c).row().wFull().h(header_h).px(8).gap(4).itemsCenter();
    defer bar.end();
    const avail = hostWidth(a) - 16;
    const hosted = if (item) |it| it.kind == .hosted else false;
    const public = if (item) |it| (hosted and std.mem.eql(u8, artifacts.effectiveVisibility(a, it.key, it.visibility), "public")) else false;

    // The trailing group's width, from the labels it will draw.
    const share_label: []const u8 = if (public) "Make private" else "Share";
    const share_style = kit.style(c, 12, 16, .{ .weight = theme.ui_medium_weight, .color = k.text });
    const share_w: f32 = if (hosted) @ceil(c.text.width(share_label, share_style)) + 22 else 0;
    const trailing_w: f32 = button + (if (hosted) share_w + button * 2 + 12 else 0);
    var cap_buf: [96]u8 = undefined;
    const cap_text: []const u8 = if (item) |it| viewer.caption(&cap_buf, it, public) else "";
    const cap_style = kit.style(c, 11, 15, .{ .color = if (public) k.success else k.muted });
    const cap_w: f32 = if (cap_text.len > 0) @ceil(c.text.width(cap_text, cap_style)) else 0;
    const switcher_extra: f32 = switcher_pad * 2 + 14 + 6 + (if (list.len > 1) @as(f32, 12 + 6) else 0);
    // The caption is the first to give way; the title keeps what is left.
    const show_cap = cap_w > 0 and avail - trailing_w - 8 - cap_w - switcher_extra >= 120;
    const title_room = @max(0, avail - trailing_w - 8 - (if (show_cap) cap_w + 8 else 0) - switcher_extra);

    const title: []const u8 = if (item) |it| it.title else fallback_title;
    const title_style = kit.style(c, 13, 18, .{ .weight = theme.ui_medium_weight, .color = k.text });
    if (list.len > 1) {
        ui.key(c, "artifact-switcher");
        const open = a.artifact_viewer.switcher_open;
        var btn = ui.div(c).row().h(button).px(switcher_pad).gap(6).itemsCenter().rounded(6).hover(k.hover).control();
        if (open) btn = btn.bg(k.hover);
        btn = kit.pressFeedback(btn);
        defer btn.end();
        const clicked = control_behavior.activate(c, btn, k, "Choose an artifact", true, open);
        icons.icon(c, .@"file-code", 14, k.accent, 0);
        kit.ellipsisText(c, title, title_style, title_room);
        icons.icon(c, .@"alt-arrow-down", 12, k.muted, 0);
        if (c.rects.get(c.node(btn.index).id)) |r| a.artifact_viewer.switcher_anchor = r;
        if (clicked) a.artifact_viewer.switcher_open = !open;
    } else {
        // One item has nothing to choose between: its title, not a control.
        const label = ui.div(c).row().h(button).px(switcher_pad).gap(6).itemsCenter();
        defer label.end();
        icons.icon(c, .@"file-code", 14, k.accent, 0);
        kit.ellipsisText(c, title, title_style, title_room);
    }
    if (show_cap) ui.text(c, cap_text, cap_style);
    ui.spacer(c);

    const it = item orelse return;
    ui.key(c, "artifact-reload");
    if (kit.iconButton(c, k, .refresh, .{ .size = button, .icon = 14, .label = "Reload", .tip = .{ .text = @import("view_tooltip.zig").withKey(c, &a.settings, "Reload", "browserReload") } })) av.refreshInPlace(a);
    if (!hosted) return;

    ui.key(c, "artifact-visibility");
    {
        const toggling = if (a.hosted_artifacts.entry(it.key)) |e| e.toggling else false;
        const outer = ui.div(c).row().h(button).px(2).itemsCenter().control();
        defer outer.end();
        const clicked = control_behavior.activate(c, outer, k, share_label, !toggling, false);
        const hot = !toggling and outer.hovered();
        const chip = ui.div(c).row().h(24).px(10).itemsCenter().rounded(7).border(k.border).borderW(1).bg(if (hot) k.hover else k.ink(0)).opacity(if (toggling) 0.55 else 1);
        defer chip.end();
        ui.text(c, if (toggling) "Updating…" else share_label, share_style);
        if (clicked) artifacts.toggleVisibility(a, it.key, it.visibility);
    }
    var url_buf: [64]u8 = undefined;
    const url = publicUrlOrCanonical(&url_buf, it, public) orelse return;
    ui.key(c, c.print("artifact-copy-{s}", .{it.key}));
    if (kit.copyButton(c, k, &a.view.copy_feedback, .{ .size = button, .icon = 14, .tip = .{ .text = if (public) "Copy public link" else "Copy link" } })) {
        c.clipboard.write(c.clipboard.ctx, url);
    }
    ui.key(c, "artifact-web");
    if (kit.iconButton(c, k, .@"arrow-up-right", .{ .size = button, .icon = 14, .tip = .{ .text = "Open on web" } })) {
        _ = browser.open_external_url(url);
    }
}

/// The page's room. The native web view covers it where there is one.
fn body(c: *ui.Context, a: *App, k: theme.Colors, view: ?*browser.Browser, item: ?viewer.Item) void {
    const room = ui.div(c).column().wFull().grow().h(0).center().gap(8);
    defer room.end();
    if (view) |b| b.body_node = c.node(room.index).id;
    const it = item orelse {
        ui.text(c, "No artifacts in this chat yet.", .{ .size = 12, .color = k.muted });
        return;
    };
    if (builtin.os.tag != .macos) {
        ui.text(c, "The artifact viewer is available on macOS.", .{ .size = 12, .color = k.muted });
        if (it.kind == .hosted) {
            var buf: [64]u8 = undefined;
            const public = std.mem.eql(u8, artifacts.effectiveVisibility(a, it.key, it.visibility), "public");
            if (publicUrlOrCanonical(&buf, it, public)) |url| {
                ui.key(c, "artifact-body-web");
                const open = ui.div(c).row().px(10).py(5).rounded(7).bg(k.solid).hover(k.solid.alpha(0.88)).control();
                defer open.end();
                const clicked = control_behavior.activate(c, open, k, "Open on web", true, false);
                ui.text(c, "Open on web", kit.style(c, 12, 16, .{ .weight = theme.ui_medium_weight, .color = k.on_solid }));
                if (clicked) _ = browser.open_external_url(url);
            }
        }
        return;
    }
    // A test or a snap has no window, so no web view to draw there.
    if (a.window == null) {
        ui.text(c, "Artifact preview", .{ .size = 12, .color = k.faint });
        return;
    }
    const waiting = if (view) |b| (it.kind == .hosted and b.frame_url == null) else false;
    if (waiting) {
        const failed = artifacts.errorFor(a, it.key) != null and !artifacts.isLoading(a, it.key);
        ui.text(c, if (failed) "This artifact isn't open yet." else "Opening…", .{ .size = 12, .color = k.muted });
    }
}

/// The switcher's popup, over the window: this chat's items, newest first.
pub fn overlays(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.artifact_viewer;
    if (!s.switcher_open) return;
    const on_screen = if (a.panels.activeTab()) |t| (t.kind == .artifacts and a.panels.host_open) else false;
    const anchor = s.switcher_anchor orelse {
        s.switcher_open = false;
        return;
    };
    if (!on_screen) {
        s.switcher_open = false;
        return;
    }
    {
        const back = menu_surface.backdrop(c, 0, 4);
        defer back.end();
        if (back.clicked()) s.switcher_open = false;
    }
    const list = av.items(a, c.alloc());
    const w = @min(menu_w, @max(220, hostWidth(a) - 16));
    const x = @max(8, @min(anchor.x, c.size.w - w - 8));
    const m = menu_surface.panel(c, k, .{ .x = x, .y = anchor.y + anchor.h + 4, .w = w, .gap = 1, .max_h = @max(120, c.size.h - anchor.y - anchor.h - 24), .scroll_y = true });
    defer m.end();
    a.view.popup.begin(.artifact_switcher);
    defer a.view.popup.end();
    const current = av.currentKey(a);
    // Shown once every row is drawn: showing one frees `current`.
    var chosen: ?[]const u8 = null;
    var i = list.len;
    while (i > 0) {
        i -= 1;
        const it = list[i];
        ui.key(c, c.print("artifact-pick-{s}", .{it.key}));
        const is_current = if (current) |key| std.mem.eql(u8, key, it.key) else false;
        const row = ui.div(c).row().wFull().h(row_h).px(8).gap(8).itemsCenter().rounded(menu_surface.inner_radius).control();
        defer row.end();
        const picked = a.view.popup.row(row, k.selected, is_current).picked;
        const note_w = @ceil(c.text.width(it.format_label, kit.style(c, 11, 15, .{})));
        // The card's inset, the row's padding, four gaps, the caption, the dot and the check's slot.
        kit.ellipsisText(c, it.title, kit.style(c, 13, 18, .{ .color = k.text }), @max(0, w - 10 - 16 - 8 * 4 - note_w - 6 - 12));
        ui.spacer(c);
        if (av.isUnseen(a, it.key)) {
            const dot = ui.div(c).size(6, 6).roundedFull().bg(k.accent);
            dot.end();
        }
        ui.text(c, it.format_label, kit.style(c, 11, 15, .{ .color = k.muted }));
        // Every row keeps the check's room, so the captions line up.
        if (is_current) {
            icons.icon(c, .check, 12, k.muted, 0);
        } else {
            const slot = ui.div(c).size(12, 12);
            slot.end();
        }
        if (picked) chosen = it.key;
    }
    if (chosen) |key| {
        s.switcher_open = false;
        av.showKey(a, key);
    }
}
