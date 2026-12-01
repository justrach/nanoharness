//! The sidebar's popovers, drawn over the window under the control that
//! opened them: the new session's project, and the account badge's (the
//! header's are view_sidebar_menus.zig).
//! A click outside closes them.
const std = @import("std");
const rules = @import("rules.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const account = @import("app_account.zig");
const kit = @import("view_kit.zig");
const App = @import("app.zig").App;

pub fn anyOpen(a: *const App) bool {
    const v = &a.view;
    return v.account_menu or v.checkout_menu or v.ref_menu or v.star_menu;
}

pub fn keys(c: *ui.Context, a: *App) bool {
    if (!anyOpen(a)) return false;
    const S = ui.Shortcut;
    const v = &a.view;
    if (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape) {
        v.account_menu = false;
        v.space_menu = false;
        v.checkout_menu = false;
        v.ref_menu = false;
        v.star_menu = false;
        v.header_menu_cursor = 0;
        v.header_menu_activate = false;
        c.input.key = null;
        a.redraw();
        return true;
    }
    const count = v.header_menu_rows;
    if (count > 0) {
        if (c.shortcut(.{ .key = S.down })) {
            v.header_menu_cursor = rules.menuStep(v.header_menu_cursor, count, 1) orelse 0;
            v.ref_reveal = v.ref_menu;
            a.redraw();
            return true;
        }
        if (c.shortcut(.{ .key = S.up })) {
            v.header_menu_cursor = rules.menuStep(v.header_menu_cursor, count, -1) orelse 0;
            v.ref_reveal = v.ref_menu;
            a.redraw();
            return true;
        }
        if (c.shortcut(.{ .key = S.enter }) or c.shortcut(.{ .key = ' ' })) {
            v.header_menu_activate = true;
            a.redraw();
            return true;
        }
    }
    return false;
}

pub fn menus(c: *ui.Context, a: *App, k: theme.Colors) void {
    const strip = @import("view_tab_strip.zig");
    const v = &a.view;
    if (!v.ref_menu and v.ref_was_open) {
        // Closed: its search hands the keys back to the composer.
        v.ref_was_open = false;
        v.focus_composer = true;
    }
    // Footer triggers retain their own anchor, but use the same retained,
    // keyboard-accessible project search rather than a second flat list.
    if (v.space_menu) if (v.space_anchor) |anchor| {
        v.space_menu = false;
        strip.open(a, .folder, .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 }, anchor);
        v.strip.footer_folder = true;
    };
    strip.menus(c, a, k);
    if (!v.account_menu and !v.space_menu and !v.checkout_menu and !v.ref_menu and !v.star_menu) {
        v.header_menu_rows = 0;
        v.header_menu_cursor = 0;
        v.header_menu_activate = false;
        return;
    }
    v.header_menu_rows = 0;
    var cursor_node: ?u32 = null;
    defer {
        v.header_menu_activate = false;
        if (v.header_menu_rows > 0 and v.header_menu_cursor >= v.header_menu_rows) {
            v.header_menu_cursor = 0;
        }
    }
    {
        // Behind the menu: a click anywhere else closes it.
        const back = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(4);
        defer back.end();
        if (back.clicked()) {
            v.account_menu = false;
            v.space_menu = false;
            v.checkout_menu = false;
            v.ref_menu = false;
            v.star_menu = false;
            v.header_menu_cursor = 0;
            return;
        }
    }
    // Where the new chat runs (`render_checkout_popover`): the project's
    // own checkout, or a fresh worktree made off the base on send. Opens
    // upward when the trigger is docked near the bottom of the window.
    if (v.checkout_menu) if (v.checkout_anchor) |r| {
        const w: f32 = 224;
        const h: f32 = 2 * 32 + 12;
        const x = rules.snapToWindow(r.x, w, c.size.w, 8);
        const y = upwardOrBelow(r, h, c.size.h);
        ui.key(c, "checkout-popover");
        const m = panel(c, k, x, y, w);
        defer m.end();
        const newchat = @import("view_newchat.zig");
        inline for (.{ .{ true, icons.Name.folder }, .{ false, icons.Name.@"folder-with-files" } }) |opt| {
            if (item(c, a, k, opt[1], newchat.checkoutLabel(opt[0]), a.new_checkout_local == opt[0], &cursor_node)) {
                a.new_checkout_local = opt[0];
                v.checkout_menu = false;
            }
        }
    };
    if (v.ref_menu) if (v.ref_anchor) |r| {
        refMenu(c, a, k, r, &cursor_node);
    };
    if (v.account_menu) if (v.account_anchor) |r| accountMenu(c, a, k, r, &cursor_node);
    if (v.star_menu) starBannerMenu(c, a, k, &cursor_node);
}

fn starBannerMenu(c: *ui.Context, a: *App, k: theme.Colors, cursor_node: *?u32) void {
    const sidebar = @import("view_sidebar.zig");
    const mw: f32 = 184;
    const mh: f32 = 72;
    const x = rules.snapToWindow(a.view.star_menu_pos.x, mw, c.size.w, 8);
    const y = rules.snapToWindow(a.view.star_menu_pos.y, mh, c.size.h, 8);
    ui.key(c, "star-banner-menu");
    const m = panel(c, k, x, y, mw);
    defer m.end();
    if (item(c, a, k, .@"arrow-up-right", "Open in browser", false, cursor_node)) {
        a.openExternalUrl(sidebar.star_github_url);
        a.view.star_menu = false;
    }
    if (item(c, a, k, .copy, "Copy link", false, cursor_node)) {
        c.clipboard.write(c.clipboard.ctx, sidebar.star_github_url);
        a.view.star_menu = false;
    }
}

/// Place a compact popover above `anchor` when docked near the bottom edge
/// (6pt gap), falling back below when the anchor is near the top.
pub fn upwardOrBelow(anchor: ui.Rect, h: f32, win_h: f32) f32 {
    const below = @max(0, win_h - (anchor.y + anchor.h) - 10);
    if (below < h and anchor.y > h + 14) {
        return @max(8, anchor.y - h - 6);
    }
    return rules.snapToWindow(anchor.y + anchor.h + 6, h, win_h, 8);
}

pub fn ensureRefs(a: *App, space: @import("workspace.zig").Space) void {
    const v = &a.view;
    if (v.ref_space) |prev| {
        if (!std.mem.eql(u8, prev, space.id)) {
            a.retireSlice(prev);
            v.ref_space = null;
            for (v.refs.items) |r| a.retireSlice(r);
            v.refs.clearRetainingCapacity();
        }
    }
    if (v.ref_space == null) {
        v.ref_space = a.gpa.dupe(u8, space.id) catch null;
    }
    if (v.ref_loading or !a.engine.up()) return;
    v.ref_loading = true;
    const host: ?[]const u8 = if (space.device_id) |dev| (if (a.device_id) |me| (if (std.mem.eql(u8, me, dev)) null else dev) else dev) else null;
    a.request(@import("requests.zig").listRefs(space.path, host), .of(App, a, onRefs));
}

fn onRefs(a: *App, _: u64, reply: @import("rpc.zig").Reply) void {
    const v = &a.view;
    v.ref_loading = false;
    switch (reply) {
        .ok => |val| if (val == .array) {
            for (v.refs.items) |old| a.gpa.free(old);
            v.refs.clearRetainingCapacity();
            for (val.array.items) |entry| {
                if (entry != .object) continue;
                const name_val = entry.object.get("name") orelse continue;
                if (name_val != .string or name_val.string.len == 0) continue;
                const dup = a.gpa.dupe(u8, name_val.string) catch continue;
                v.refs.append(a.gpa, dup) catch a.gpa.free(dup);
            }
        },
        else => {},
    }
    a.redraw();
}

/// The branch menu's rows for `query`: Default branch (null) while it's
/// empty, then the branches it matches, best first (`rules.matchRank`), as
/// indices into `refs`.
pub fn branchRows(gpa: std.mem.Allocator, refs: []const []const u8, query: []const u8) ![]?usize {
    const found = try @import("view_menu_kit.zig").rankedMatches(gpa, refs, query);
    defer gpa.free(found);
    var out: std.ArrayList(?usize) = .empty;
    errdefer out.deinit(gpa);
    if (std.mem.trim(u8, query, " \t").len == 0) try out.append(gpa, null);
    for (found) |i| try out.append(gpa, i);
    return out.toOwnedSlice(gpa);
}

fn refMenu(c: *ui.Context, a: *App, k: theme.Colors, r: ui.Rect, cursor_node: *?u32) void {
    const v = &a.view;
    const w: f32 = 240;
    const row_h: f32 = 32;
    const field_h: f32 = 36;
    // Opened: the search starts empty with the keys, on the branch in use.
    const opening = !v.ref_was_open;
    if (opening) {
        v.ref_was_open = true;
        v.ref_query.clear();
    }
    var rows = branchRows(c.alloc(), v.refs.items, v.ref_query.text()) catch return;
    if (opening) {
        v.header_menu_cursor = 0;
        for (rows, 0..) |row, i| if (row) |ix| if (a.new_ref) |cur| if (std.mem.eql(u8, cur, v.refs.items[ix])) {
            v.header_menu_cursor = i;
            v.ref_reveal = true;
        };
    }
    // The list keeps the tallest height it has had since opening, so the
    // search field doesn't move under the caret as typing shrinks it.
    if (opening) v.ref_list_h = 0;
    const list_h: f32 = @max(v.ref_list_h, @max(row_h, @min(@as(f32, @floatFromInt(rows.len)) * row_h, 256)));
    v.ref_list_h = list_h;
    const h: f32 = list_h + 12 + field_h;
    const x = rules.snapToWindow(r.x, w, c.size.w, 8);
    const y = upwardOrBelow(r, h, c.size.h);
    ui.key(c, "branch-popover");
    const m = panel(c, k, x, y, w);
    defer m.end();
    {
        ui.key(c, "branch-popover-search");
        const field = ui.div(c).row().wFull().px(10).py(6).rounded(7).bg(k.ink(0.04));
        defer field.end();
        const field_id = c.peekId(null);
        if (opening) c.focus = field_id;
        const result = ui.textField(c, &v.ref_query, .{ .placeholder = "Search branches…", .placeholder_color = k.faint, .width = .fill, .bare = true, .size = 13 });
        if (result.changed) {
            // Typing starts the highlight and the scroll over.
            rows = branchRows(c.alloc(), v.refs.items, v.ref_query.text()) catch return;
            v.header_menu_cursor = 0;
            v.ref_reveal = true;
        }
        // Return in the field picks the lit row, as a click would.
        if (result.submitted) v.header_menu_activate = true;
    }
    if (rows.len == 0) {
        const empty = ui.div(c).column().wFull().h(list_h).px(8).pt(8);
        defer empty.end();
        ui.text(c, if (v.refs.items.len == 0 and v.ref_loading) "Loading branches…" else "No branches match", .{ .size = 12, .color = k.faint });
        return;
    }
    const total = rows.len;

    // Windowed scroll list so repos with 1,500+ branches build only the rows in view.
    var list_style: ui.Style = .{ .width = .fill, .height = .{ .px = list_h }, .direction = .column };
    if (@hasField(ui.Style, "scrollbar")) list_style.scrollbar = .{ .overlay = k.faint.alpha(0.5) };
    ui.key(c, "branch-popover-list");
    const scroll_at = c.nodes.items.len;
    ui.scroll(c, list_style);
    defer ui.end(c);
    const scroll_id = c.node(@intCast(scroll_at)).id;
    const max_scroll = @max(0, @as(f32, @floatFromInt(total)) * row_h - list_h);
    var offset = std.math.clamp(c.scroll.get(scroll_id) orelse 0, 0, max_scroll);
    if (v.ref_reveal) {
        // The keys' row brought into view, the folder menu's way.
        v.ref_reveal = false;
        const at = v.header_menu_cursor -| v.header_menu_rows;
        const top = @as(f32, @floatFromInt(@min(at, total - 1))) * row_h;
        const next = if (top < offset) top else if (top + row_h > offset + list_h) top + row_h - list_h else offset;
        if (next != offset) {
            offset = std.math.clamp(next, 0, max_scroll);
            c.scroll.put(c.gpa, scroll_id, offset) catch {};
            c.changed = true;
        }
    }
    const first = @min(total, @as(usize, @intFromFloat(@floor(@max(0, offset - row_h) / row_h))));
    const visible_count = @as(usize, @intFromFloat(@ceil(list_h / row_h))) + 3;
    const last = @min(total, first + visible_count);
    const base_row = v.header_menu_rows;
    v.header_menu_rows += total;
    if (first > 0) _ = c.leaf(.{ .width = .fill, .height = .{ .px = @as(f32, @floatFromInt(first)) * row_h } }, .none, null);
    for (first..last) |idx| {
        if (rows[idx] == null) {
            ui.key(c, "branch-opt-default");
            if (itemAt(c, a, k, .@"git-branch", "Default branch", a.new_ref == null, base_row + idx, cursor_node)) {
                if (a.new_ref) |old| a.gpa.free(old);
                a.new_ref = null;
                v.ref_menu = false;
                a.redraw();
            }
        } else {
            const branch = v.refs.items[rows[idx].?];
            ui.key(c, c.print("branch-opt-{d}", .{rows[idx].?}));
            const selected = if (a.new_ref) |cur| std.mem.eql(u8, cur, branch) else false;
            if (itemAt(c, a, k, .@"git-branch", branch, selected, base_row + idx, cursor_node)) {
                const copy = a.gpa.dupe(u8, branch) catch return;
                if (a.new_ref) |old| a.gpa.free(old);
                a.new_ref = copy;
                v.ref_menu = false;
                a.redraw();
            }
        }
    }
    if (last < total) _ = c.leaf(.{ .width = .fill, .height = .{ .px = @as(f32, @floatFromInt(total - last)) * row_h } }, .none, null);
}

/// The account badge's menu (`render_user_menu`): who this is, the
/// Codegraff sign-in, the workspace's sync action, then Settings. It opens
/// right of the badge, kept 8 points inside the window (`anchored_menu_right`).
fn accountMenu(c: *ui.Context, a: *App, k: theme.Colors, r: ui.Rect, cursor_node: *?u32) void {
    const acc = &a.account;
    const m = account.menu(acc.scope, acc.user, acc.codegraff);
    const w = @import("view_sidebar.zig").width - 2 * 8;
    // Its height as last drawn; a first guess before that.
    const h = a.view.account_h orelse 150;
    const x = rules.snapToWindow(r.x + r.w + 6, w, c.size.w, 8);
    const y = rules.snapToWindow(r.y, h, c.size.h, 8);
    // The inset, and the 1-point border GPUI insets by too.
    ui.key(c, "account-menu-card");
    const enter = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0, .y = -4 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    const card = @import("view_sidebar_menus.zig").held(kit.shadowLg(ui.div(c).fixed().offset(x, y).w(w).layer(5).column().p(card_inset + 1).gap(2)
        .bg(k.composer).border(k.border).borderW(1).rounded(12).motion(enter)));
    defer card.end();
    kit.rememberHeight(c, card, &a.view.account_h);
    {
        const id = ui.div(c).column().wFull().px(8).pt(6).pb(4).gap(2);
        defer id.end();
        kit.ellipsisText(c, m.identity, .{ .size = 11, .line_height = 11 * phi, .color = k.muted }, w - 2 * card_inset - 16 - 2);
    }
    switch (m.codegraff) {
        .account => |who| if (menuRow(c, a, k, cursor_node, .global, k.accent, c.print("Codegraff · {s}", .{who}), 1)) {
            a.settings.setSection(.agents);
            @import("view_settings.zig").open(a);
        },
        .pending => if (menuRow(c, a, k, cursor_node, .global, k.muted, "Waiting for browser… (click to reopen)", 0.7)) account.signIn(a),
        .sign_in => if (menuRow(c, a, k, cursor_node, .global, k.muted, "Sign in with Codegraff", 1)) account.signIn(a),
    }
    separator(c, a, w);
    if (m.action) |act| {
        const clicked = switch (act) {
            .enable_sync => menuRow(c, a, k, cursor_node, .global, k.muted, "Enable sync", 1),
            .sign_out => menuRow(c, a, k, cursor_node, .@"logout-2", k.muted, "Sign out", 1),
        };
        if (clicked) {
            switch (act) {
                .enable_sync => account.enableSync(a),
                .sign_out => account.signOut(a),
            }
        }
        separator(c, a, w);
    }
    var key_buf: [64]u8 = undefined;
    const settings_key = @import("shortcuts.zig").chordBadge(&key_buf, @import("shortcuts.zig").open_settings);
    if (menuRowHint(c, a, k, cursor_node, .@"settings-minimalistic", k.muted, "Settings", 1, settings_key)) @import("view_settings.zig").open(a);
}

/// GPUI's line height, as a multiple of the text's size.
const phi: f32 = 1.618;

/// The popover card's inset (`CARD_INSET`).
const card_inset: f32 = 4;

/// A menu row (`popover::menu_row`): a 16-point icon, 10 points, the label
/// at 13 points; a single active cursor wash follows pointer hover or keys.
fn menuRow(c: *ui.Context, a: *App, k: theme.Colors, cursor_node: *?u32, icon: icons.Name, tint: ui.Color, label: []const u8, opacity: f32) bool {
    return menuRowHint(c, a, k, cursor_node, icon, tint, label, opacity, "");
}

/// `menuRow` with its shortcut's badge at the right end.
fn menuRowHint(c: *ui.Context, a: *App, k: theme.Colors, cursor_node: *?u32, icon: icons.Name, tint: ui.Color, label: []const u8, opacity: f32, badge: []const u8) bool {
    const v = &a.view;
    const idx = v.header_menu_rows;
    v.header_menu_rows += 1;
    var row = ui.div(c).row().wFull().px(8).py(5).gap(10).itemsCenter().rounded(12 - 1 - card_inset);
    if (opacity < 1) row = row.opacity(opacity);
    if (row.hovered() and v.header_menu_cursor != idx) {
        if (cursor_node.*) |previous| c.node(previous).style.background = null;
        v.header_menu_cursor = idx;
        c.changed = true;
    }
    const lit = v.header_menu_cursor == idx;
    if (lit) {
        row = row.bg(k.selected);
        cursor_node.* = row.index;
    }
    defer row.end();
    const activated = @import("control_behavior.zig").activate(c, row.control(), k, label, true, lit);
    icons.icon(c, icon, 16, tint, 0);
    {
        const t = ui.div(c).row().grow().w(0).clip();
        defer t.end();
        ui.text(c, label, .{ .size = 13, .line_height = 13 * phi, .color = if (lit or row.hovered()) k.text else k.text.alpha(0.9) });
    }
    @import("view_menu_kit.zig").hintText(c, k, badge);
    return activated or (v.header_menu_activate and lit);
}

/// A hairline from border to border, through the card's inset
/// (`menu_separator`).
fn separator(c: *ui.Context, a: *App, w: f32) void {
    const dark = a.dark orelse nanoui.isDark();
    const line: ui.Color = if (dark) .{ .r = 1, .g = 1, .b = 1, .a = 0.07 } else .{ .r = 0, .g = 0, .b = 0, .a = @min(0.07 * 1.35, 0.5) };
    const box = ui.div(c).column().wFull().py(2);
    defer box.end();
    _ = c.leaf(.{ .width = .{ .px = w - 2 }, .height = .{ .px = 1 }, .background = line, .offset = .{ .x = -card_inset } }, .none, null);
}

fn panel(c: *ui.Context, k: theme.Colors, x: f32, y: f32, w: f32) ui.Div {
    ui.key(c, "popup-menu-panel");
    const enter = ui.motion.springFrame(c, .fast, .{
        .initial = .{ .opacity = 0, .y = -4 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    return @import("view_sidebar_menus.zig").held(kit.shadowLg(ui.div(c).fixed().offset(x, y).w(w).layer(5).column().p(card_inset + 1).gap(2)
        .bg(k.composer).border(k.border).borderW(1).rounded(12).motion(enter)));
}

fn item(c: *ui.Context, a: *App, k: theme.Colors, icon: icons.Name, label: []const u8, on: bool, cursor_node: *?u32) bool {
    const idx = a.view.header_menu_rows;
    a.view.header_menu_rows += 1;
    return itemAt(c, a, k, icon, label, on, idx, cursor_node);
}

fn itemAt(c: *ui.Context, a: *App, k: theme.Colors, icon: icons.Name, label: []const u8, on: bool, idx: usize, cursor_node: *?u32) bool {
    const v = &a.view;
    var r = ui.div(c).row().wFull().h(30).px(8).gap(8).itemsCenter().rounded(7);
    if (r.hovered() and v.header_menu_cursor != idx) {
        if (cursor_node.*) |previous| c.node(previous).style.background = null;
        v.header_menu_cursor = idx;
        c.changed = true;
    }
    const lit = v.header_menu_cursor == idx;
    if (lit) {
        r = r.bg(k.selected);
        cursor_node.* = r.index;
    }
    defer r.end();
    const activated = @import("control_behavior.zig").activate(c, r.control(), k, label, true, lit);
    icons.icon(c, icon, 15, k.muted, 0);
    ui.text(c, label, .{ .size = 13, .color = k.text });
    ui.spacer(c);
    if (on) icons.icon(c, .check, 12, k.accent, 0);
    return activated or (v.header_menu_activate and lit);
}

fn divider(c: *ui.Context, k: theme.Colors) void {
    const d = ui.div(c).column().wFull().py(3);
    defer d.end();
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
}
