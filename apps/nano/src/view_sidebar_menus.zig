//! The sidebar header's two menus, as the GPUI app's (shell/spaces.rs):
//! the project filter's (`render_spaces_menu`: a search, All projects and
//! each project with its device, New project pinned under them) and the
//! view options' (`render_sidebar_view_menu`: Organize and Sort submenus,
//! Compact, then the visible detail switches).
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const menu_surface = @import("menu_surface.zig");
const rules = @import("rules.zig");
const settings = @import("settings.zig");
const workspace = @import("workspace.zig");
const sidebar = @import("view_sidebar.zig");
const mg = @import("menu_geometry.zig");
const mk = @import("view_menu_kit.zig");
const App = @import("app.zig").App;
const S = ui.Shortcut;
const identity = @import("view_project_appearance.zig");

const phi: f32 = 1.618;
/// `popover::CARD_INSET`, and the card's 1-point border inside it.
const inset: f32 = menu_surface.padding;

/// What the open menus remember between frames.
pub const State = struct {
    query: ui.TextBuffer = .{},
    /// The project menu's highlighted row: its rows, then New project.
    active: usize = 0,
    focus: bool = false,
    /// The view menu's group under the pointer or keys, and the one whose
    /// menu is open beside it (Organize, Sort; 2 is Compact, then fields).
    group: ?usize = null,
    open: ?usize = null,
    sub_active: ?usize = null,
    /// The open group's menu as last drawn, the side it hangs on, and the
    /// pointer's aim at it (the safe triangle, `mk.Aim`).
    sub_rect: ?ui.Rect = null,
    sub_side: mg.Side = .right,
    aim: mk.Aim = .{},
    /// The project menu's height as last drawn.
    h: ?f32 = null,
    /// A project's own menu (right-clicked in the list): whose, and where.
    ctx_id: std.ArrayList(u8) = .empty,
    ctx_at: ?ui.Point = null,
    ctx_h: ?f32 = null,
    appearance_open: bool = false,
    ctx_cursor: mk.MenuCursor = .{},

    fn projectMenu(m: *State, a: *App, id: []const u8, at: ui.Point) void {
        m.ctx_id.clearRetainingCapacity();
        m.ctx_id.appendSlice(a.gpa, id) catch return;
        m.ctx_at = at;
        m.ctx_cursor = .{};
        m.appearance_open = false;
    }

    fn appearancePage(m: *State, open: bool) void {
        m.appearance_open = open;
        m.ctx_cursor = .{ .owner = .space, .at = 1 };
        m.ctx_h = null;
    }

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        @import("text_buffer.zig").deinit(&s.query);
        s.ctx_id.deinit(gpa);
    }
};

pub fn openProjects(a: *App) void {
    @import("view.zig").closeTransientPopovers(a);
    const v = &a.view;
    v.more_menu = false;
    v.filter_menu = true;
    v.menus.query.clear();
    v.menus.focus = true;
    // The highlight starts on the filter's own row.
    v.menus.active = 0;
    const rows = projectRows(a, a.gpa) catch return;
    defer a.gpa.free(rows);
    for (rows, 0..) |r, i| if (sameFilter(a, r)) {
        v.menus.active = i;
    };
}

pub fn openView(a: *App) void {
    @import("view.zig").closeTransientPopovers(a);
    const v = &a.view;
    v.filter_menu = false;
    v.more_menu = true;
    v.menus.group = null;
    v.menus.open = null;
    v.menus.sub_active = null;
    v.menus.sub_rect = null;
    v.menus.aim = .{};
}

pub fn close(a: *App) void {
    // The search's focus goes with the projects menu, and the composer takes
    // the keys back; the view menu's stays, to no one.
    if (a.view.filter_menu) a.view.focus_composer = true;
    a.view.menus.ctx_at = null;
    a.view.filter_menu = false;
    a.view.more_menu = false;
    a.view.menus.open = null;
    a.view.menus.sub_rect = null;
    a.view.menus.aim = .{};
}

pub fn anyOpen(a: *const App) bool {
    return a.view.filter_menu or a.view.more_menu;
}

/// The keys an open menu takes first: Escape, arrows, Return.
pub fn keys(c: *ui.Context, a: *App) void {
    if (a.view.filter_menu) {
        // A project's own menu over the list takes the keys first; Escape
        // closes it alone.
        const m = &a.view.menus;
        if (m.ctx_at != null) {
            if (c.shortcut(.{ .key = S.escape })) {
                if (m.appearance_open) m.appearancePage(false) else m.ctx_at = null;
            } else if (m.appearance_open) {
                identity.keys(c, &m.ctx_cursor);
            } else if (c.shortcut(.{ .key = S.left })) {
                m.ctx_at = null;
            } else if (m.ctx_cursor.at == 1 and c.shortcut(.{ .key = S.right })) {
                m.appearancePage(true);
            } else {
                _ = m.ctx_cursor.keys(c);
            }
            return;
        }
        if (c.shortcut(.{ .key = S.escape })) return close(a);
        const rows = projectRows(a, c.alloc()) catch return;
        if (m.active < rows.len and rows[m.active] == .space and c.shortcut(.{ .key = S.f(10), .shift = true })) {
            const anchor = a.view.filter_anchor orelse return;
            m.projectMenu(a, rows[m.active].space, .{ .x = anchor.x + anchor.w, .y = anchor.y + anchor.h });
            return;
        }
        if (c.shortcut(.{ .key = S.down })) m.active = rules.menuStep(m.active, rows.len + 1, 1) orelse 0;
        if (c.shortcut(.{ .key = S.up })) m.active = rules.menuStep(m.active, rows.len + 1, -1) orelse 0;
        if (c.shortcut(.{ .key = S.enter }) or c.shortcut(.{ .key = S.enter, .cmd = true }))
            activate(a, if (m.active < rows.len) rows[m.active] else .add);
    } else if (a.view.more_menu) {
        const m = &a.view.menus;
        if (c.shortcut(.{ .key = S.escape })) {
            if (m.open != null) {
                closeSubmenu(m);
                m.aim.keyed();
            } else close(a);
            return;
        }
        if (m.open) |g| {
            const n = groups[g].rows.len;
            // The keys win over a pointer on its way to the submenu.
            if (c.shortcut(.{ .key = S.down })) {
                m.sub_active = rules.menuStep(m.sub_active, n, 1);
                m.aim.keyed();
            }
            if (c.shortcut(.{ .key = S.up })) {
                m.sub_active = rules.menuStep(m.sub_active, n, -1);
                m.aim.keyed();
            }
            if (c.shortcut(.{ .key = S.left })) {
                closeSubmenu(m);
                m.aim.keyed();
            }
            if (c.shortcut(.{ .key = S.enter })) if (m.sub_active) |i| choose(a, groups[g].rows[i]);
            return;
        }
        const zen = a.settings.uiMode() == .zen;
        const compact = a.settings.get(.sidebar_compact);
        const count = viewKeyCount(zen, compact);
        if (c.shortcut(.{ .key = S.down })) {
            m.group = rules.menuStep(m.group, count, 1);
            m.aim.keyed();
        }
        if (c.shortcut(.{ .key = S.up })) {
            m.group = rules.menuStep(m.group, count, -1);
            m.aim.keyed();
        }
        if (m.group) |g| if (viewStop(zen, compact, g)) |stop| switch (stop) {
            .group => |gi| if (c.shortcut(.{ .key = S.right }) or c.shortcut(.{ .key = S.enter })) {
                m.open = gi;
                m.sub_active = 0;
                m.aim.keyed();
            },
            else => if (c.shortcut(.{ .key = S.enter }) or c.shortcut(.{ .key = ' ' })) runStop(a, stop),
        };
    }
}

pub fn menus(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!anyOpen(a)) return;
    {
        // A press anywhere else closes them (`on_mouse_down_out`); their
        // triggers toggle them themselves.
        const trigger = if (a.view.filter_menu) a.view.filter_anchor else if (a.view.more_menu) a.view.more_anchor else null;
        if (kit.pressedOutside(c, trigger)) return close(a);
    }
    if (a.view.filter_menu) if (a.view.filter_anchor) |r| projects(c, a, k, r);
    if (a.view.filter_menu and a.view.menus.ctx_at != null) spaceMenu(c, a, k);
    if (a.view.more_menu) if (a.view.more_anchor) |r| view(c, a, k, r);
    if (a.view.more_menu) {
        const m = &a.view.menus;
        m.aim.overlay(c, "sidebar-view-menu-aim", if (m.open != null) m.sub_rect else null);
    }
}

// The project menu.

pub const Row = union(enum) {
    all,
    space: []const u8,
    add,
};

fn sameFilter(a: *const App, r: Row) bool {
    return switch (r) {
        .all => a.view.filter == null,
        .space => |id| a.view.filter != null and std.mem.eql(u8, a.view.filter.?, id),
        .add => false,
    };
}

/// The rows under the search (`spaces_menu_rows`): All projects while it's
/// empty, then the projects it finds, best first, those on a device that's
/// online before those away.
pub fn projectRows(a: *const App, gpa: std.mem.Allocator) ![]Row {
    const q = a.view.menus.query.text();
    const Ranked = struct { rank: u8, ix: usize, online: bool };
    var found: std.ArrayList(Ranked) = .empty;
    defer found.deinit(gpa);
    const spaces = try sortedSpaces(a, gpa);
    defer gpa.free(spaces);
    const now = a.nowMs();
    for (spaces, 0..) |s, ix| if (rules.matchRank(q, s.name)) |rank|
        try found.append(gpa, .{ .rank = rank, .ix = ix, .online = online(a, s.device_id, now) });
    // Insertion, stable like std.mem.sort: a person's projects are tens, and
    // each std.mem.sort type costs the binary 12-25 KB.
    std.sort.insertion(Ranked, found.items, {}, struct {
        fn lt(_: void, x: Ranked, y: Ranked) bool {
            return if (x.rank != y.rank) x.rank < y.rank else x.ix < y.ix;
        }
    }.lt);
    var rows: std.ArrayList(Row) = .empty;
    if (std.mem.trim(u8, q, " \t").len == 0) try rows.append(gpa, .all);
    for ([_]bool{ true, false }) |want| for (found.items) |f| if (f.online == want)
        try rows.append(gpa, .{ .space = spaces[f.ix].id });
    return rows.toOwnedSlice(gpa);
}

/// By name, case aside, then id (`spaces_sorted`).
fn sortedSpaces(a: *const App, gpa: std.mem.Allocator) ![]workspace.Space {
    const out = try gpa.dupe(workspace.Space, a.spaces.items);
    std.sort.insertion(workspace.Space, out, {}, struct {
        fn lt(_: void, x: workspace.Space, y: workspace.Space) bool {
            const o = std.ascii.orderIgnoreCase(x.name, y.name);
            return if (o != .eq) o == .lt else std.mem.order(u8, x.id, y.id) == .lt;
        }
    }.lt);
    return out;
}

/// This device, one the workspace doesn't list, or one heard from lately
/// (`device_online`).
pub fn online(a: *const App, device: ?[]const u8, now: i64) bool {
    const id = device orelse return true;
    if (a.device_id) |me| if (std.mem.eql(u8, me, id)) return true;
    for (a.devices.items) |d| if (std.mem.eql(u8, d.id, id))
        return @import("view_settings_devices.zig").online(d.last_seen_ms, now);
    return true;
}

fn activate(a: *App, r: Row) void {
    switch (r) {
        .all => a.setSpaceFilter(null),
        .space => |id| a.setSpaceFilter(id),
        .add => {
            close(a);
            a.addFolder();
        },
    }
    close(a);
}

fn projects(c: *ui.Context, a: *App, k: theme.Colors, r: ui.Rect) void {
    const m = &a.view.menus;
    // Under the trigger, 6 below, across the header row (`anchored_menu_below`).
    const w = sidebar.widthOf(a) - 2 * 8;
    const h = m.h orelse 160;
    const x = rules.snapToWindow(r.x, w, c.size.w, 8);
    const y = rules.snapToWindow(r.y + r.h + 6, h, c.size.h, 8);
    ui.key(c, "spaces-menu");
    const card = card_(c, k, x, y, w);
    defer card.end();
    if (c.rects.get(c.node(card.index).id)) |cr| m.h = cr.h;
    {
        // `search_input_frame`: no icon, no border.
        // 6 above and below, 2 of them the bare field's own; the composer
        // input's own 22.75-point line (`composer.rs`).
        const f = ui.div(c).row().wFull().px(10).py(4).rounded(menu_surface.inner_radius).bg(k.ink(0.04));
        defer f.end();
        const at = c.nodes.items.len;
        const res = ui.textField(c, &m.query, .{ .placeholder = "Search projects…", .placeholder_color = k.faint, .width = .fill, .bare = true, .size = 13, .line_height = 22.75 });
        if (m.focus) {
            c.focus = c.node(@intCast(at)).id;
            c.changed = true;
            m.focus = false;
        }
        // Typing starts the highlight over.
        if (res.changed) m.active = 0;
    }
    _ = c.leaf(.{ .height = .{ .px = 4 - 2 } }, .none, null);
    const rows = projectRows(a, c.alloc()) catch return;
    var picked: ?Row = null;
    {
        var list_style: ui.Style = .{ .width = .fill, .max_height = 224, .direction = .column, .gap = 2 };
        if (@hasField(ui.Style, "scrollbar")) list_style.scrollbar = .{ .overlay = k.faint.alpha(0.5) };
        ui.key(c, "spaces-menu-list");
        const scroll_at = c.nodes.items.len;
        ui.scroll(c, list_style);
        defer ui.end(c);
        const now = a.nowMs();
        // The away devices' caption, once, unless they start the list.
        var caption_at: ?usize = null;
        for (rows, 0..) |row, i| if (row == .space) if (a.findSpace(row.space)) |s| if (!online(a, s.device_id, now)) {
            if (i > 0) caption_at = i;
            break;
        };
        // Window long project lists so only visible rows are built each frame.
        const row_step: f32 = 34;
        const use_window = rows.len > 24;
        var first: usize = 0;
        var last: usize = rows.len;
        if (use_window) {
            const scroll_id = c.node(@intCast(scroll_at)).id;
            const max_scroll = @max(0, @as(f32, @floatFromInt(rows.len)) * row_step - 224);
            const offset = std.math.clamp(c.scroll.get(scroll_id) orelse 0, 0, max_scroll);
            first = @min(rows.len, @as(usize, @intFromFloat(@floor(@max(0, offset - row_step) / row_step))));
            last = @min(rows.len, first + @as(usize, @intFromFloat(@ceil(224.0 / row_step))) + 3);
            if (first > 0) _ = c.leaf(.{ .width = .fill, .height = .{ .px = @as(f32, @floatFromInt(first)) * row_step - 2 } }, .none, null);
        }
        for (rows[first..last], first..) |row, i| {
            if (caption_at == i) {
                const cap = ui.div(c).row().wFull().px(8).pt(8).pb(2);
                defer cap.end();
                ui.text(c, "Offline", .{ .size = 10, .line_height = 10 * phi, .color = k.muted });
            }
            ui.key(c, c.print("spaces-menu-row-{d}", .{i}));
            const selected = sameFilter(a, row);
            const it = menuRow(c);
            defer it.end();
            // One lit row, the one Return picks; the filter in use is checked.
            const lit = mk.light(it, i, &m.active, k.selected);
            if (it.clicked()) picked = row;
            // A project's own menu, where it's right-clicked.
            if (row == .space and kit.secondaryClicked(it)) {
                m.projectMenu(a, row.space, c.input.mouse);
            }
            switch (row) {
                .all => labelWeight(c, k, "All projects", lit or selected, .medium),
                .space => |id| if (a.findSpace(id)) |s| {
                    const tag = c.print("@ {s}", .{a.deviceName(s.device_id)});
                    const tag_w = @min(c.text.width(tag, .{ .size = 10, .weight = .medium }), (w - 2 * (inset + 1) - 16) / 2);
                    const off = !online(a, s.device_id, now);
                    const style = identity.get(a, id);
                    if (style) |p| identity.draw(c, k, p, 14);
                    const name_w = w - 2 * (inset + 1) - 16 - 10 - tag_w - (if (style != null) @as(f32, 24) else 0) - (if (off) @as(f32, 22) else 0) - (if (selected) @as(f32, 22) else 0);
                    {
                        const t = ui.div(c).row().grow().w(0).clip();
                        defer t.end();
                        kit.ellipsisText(c, s.name, .{ .size = 13, .line_height = 13 * phi, .weight = .medium, .color = if (lit or selected) k.text else k.text.alpha(0.9) }, name_w);
                    }
                    kit.ellipsisText(c, tag, .{ .size = 10, .line_height = 10 * phi, .weight = .medium, .color = k.muted }, tag_w + 1);
                    if (off) icons.icon(c, .@"wifi-off", 12, k.warning.alpha(0.8), 0);
                },
                .add => {},
            }
            if (selected) icons.icon(c, .check, 12, k.muted, 0);
        }
        if (use_window and last < rows.len) {
            _ = c.leaf(.{ .width = .fill, .height = .{ .px = @as(f32, @floatFromInt(rows.len - last)) * row_step - 2 } }, .none, null);
        }
    }
    // Full-bleed through the card's inset.
    menu_surface.separator(c, k, w);
    {
        ui.key(c, "spaces-menu-add");
        const it = menuRow(c);
        defer it.end();
        const lit = mk.light(it, rows.len, &m.active, k.selected);
        if (it.clicked()) picked = .add;
        icons.icon(c, .plus, 12, k.muted, 0);
        labelWeight(c, k, "New project", lit, .medium);
        // The label already grows to the badge: no second spacer to halve it.
        var key_buf: [64]u8 = undefined;
        mk.hintText(c, k, mk.bindingBadge(&key_buf, &a.settings, "newProject"));
    }
    if (picked) |p| activate(a, p);
}

/// A project's menu (`space_menu`): Rename, appearance and removal at the
/// pointer, over the project menu; a press outside it closes it alone.
fn spaceMenu(c: *ui.Context, a: *App, k: theme.Colors) void {
    const m = &a.view.menus;
    const at = m.ctx_at orelse return;
    const space = a.findSpace(m.ctx_id.items) orelse {
        m.ctx_at = null;
        return;
    };
    {
        const back = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(6);
        defer back.end();
        if (back.clicked() or kit.secondaryClicked(back)) {
            m.ctx_at = null;
            return;
        }
    }
    const w: f32 = identity.width;
    const h = m.ctx_h orelse if (m.appearance_open) identity.max_height else 114;
    const x = rules.snapToWindow(at.x, w, c.size.w, 8);
    const y = rules.snapToWindow(at.y, h, c.size.h, 8);
    // No gap between its rows (`.flex_col()` only).
    const card = menu_surface.panel(c, k, .{ .x = x, .y = y, .w = w, .layer = 7, .gap = 0, .max_h = c.size.h - 16, .scroll_y = c.size.h < identity.max_height + 16 });
    defer card.end();
    kit.rememberHeight(c, card, &m.ctx_h);
    const chat_menu = @import("view_chat_menu.zig");
    const cur = &m.ctx_cursor;
    cur.begin(.space);
    defer cur.end();
    cur.scroll = c.node(card.index).id;
    if (m.appearance_open) {
        if (identity.picker(c, a, k, space.id, cur)) m.appearancePage(false);
        return;
    }
    {
        ui.key(c, "space-menu-rename");
        const it = menuRow(c);
        defer it.end();
        const r = cur.row(it, k.selected, false);
        icons.icon(c, .pen, 16, k.muted, 0);
        label(c, k, "Rename…", r.lit);
        if (r.picked) {
            m.ctx_at = null;
            return chat_menu.renameSpace(a, space);
        }
    }
    {
        ui.key(c, "space-menu-appearance");
        const it = menuRow(c).control();
        defer it.end();
        c.addA11y(it.index, .button, identity.title, "", false, true);
        const r = cur.row(it, k.selected, false);
        identity.glyph(c, k, identity.get(a, space.id), 16, .@"palette-search", k.muted);
        label(c, k, identity.title, r.lit);
        icons.icon(c, .@"alt-arrow-right", 12, k.muted, 0);
        if (r.picked) {
            m.appearancePage(true);
            return;
        }
    }
    separator(c, k, w);
    {
        ui.key(c, "space-menu-delete");
        const it = menuRow(c);
        defer it.end();
        const r = cur.row(it, k.selected, false);
        icons.icon(c, .@"trash-bin-minimalistic", 16, k.danger, 0);
        {
            const t = ui.div(c).row().grow().w(0).clip();
            defer t.end();
            ui.text(c, "Remove…", .{ .size = 13, .line_height = 13 * phi, .color = k.danger });
        }
        if (r.picked) {
            m.ctx_at = null;
            return chat_menu.removeSpace(a, space.id);
        }
    }
}

/// `popover_card`: bordered, unified radius, the inset all round, 2 between rows.
fn card_(c: *ui.Context, k: theme.Colors, x: f32, y: f32, w: f32) ui.Div {
    return menu_surface.panel(c, k, .{ .x = x, .y = y, .w = w });
}

/// A press on a card (its inset, a separator) stays in it: only one
/// outside closes the menu (`on_mouse_down_out`).
pub const held = menu_surface.held;

/// `menu_row_nav`, unlit: `mk.light` fills the one row the keys and the
/// pointer share; the current choice shows a check instead.
fn menuRow(c: *ui.Context) ui.Div {
    return ui.div(c).row().wFull().px(8).py(6).gap(10).itemsCenter().rounded(menu_surface.inner_radius);
}

fn label(c: *ui.Context, k: theme.Colors, text: []const u8, lit: bool) void {
    labelWeight(c, k, text, lit, .regular);
}

/// The project menu's: it hangs from the filter, whose medium weight GPUI's
/// rows inherit.
fn labelWeight(c: *ui.Context, k: theme.Colors, text: []const u8, lit: bool, weight: @FieldType(ui.TextStyle, "weight")) void {
    const t = ui.div(c).row().grow().w(0).clip();
    defer t.end();
    ui.text(c, text, .{ .size = 13, .line_height = 13 * phi, .weight = weight, .color = if (lit) k.text else k.text.alpha(0.9) });
}

// The view options.

pub const Choice = enum {
    by_status,
    by_device,
    by_project,
    in_one_list,
    last_called,
    created,
    activity_1d,
    activity_3d,
    activity_7d,
    activity_30d,
    activity_all,
    branch,
    harness,
    updated,
    project_icon,
    location,
    archived,

    fn label(ch: Choice) []const u8 {
        return switch (ch) {
            .by_status => "By status",
            .by_device => "By device",
            .by_project => "By project",
            .in_one_list => "None",
            .last_called => "Last called",
            .created => "Created",
            .activity_1d => "1d",
            .activity_3d => "3d",
            .activity_7d => "7d",
            .activity_30d => "30d",
            .activity_all => "All",
            .branch => "Branch",
            .harness => "Agent icon",
            .updated => "Last updated",
            .project_icon => "Project icon",
            .location => "Project name",
            .archived => "Archived",
        };
    }

    fn activity(ch: Choice) ?settings.LastActivity {
        return switch (ch) {
            .activity_1d => .d1,
            .activity_3d => .d3,
            .activity_7d => .d7,
            .activity_30d => .d30,
            .activity_all => .all,
            else => null,
        };
    }

    fn icon(ch: Choice) icons.Name {
        return switch (ch) {
            .by_status => .bell,
            .by_device => .laptop,
            .by_project, .location => .folder,
            .in_one_list => .list,
            .last_called, .activity_1d, .activity_3d, .activity_7d, .activity_30d, .activity_all => .@"clock-circle",
            .created => .calendar,
            .branch => .@"git-branch",
            .harness => .bot,
            .updated => .@"clock-circle",
            .project_icon => .@"project-default",
            .archived => .@"archive-minimalistic",
        };
    }
};

const Group = struct { label: []const u8, rows: []const Choice };

const groups = [_]Group{
    .{ .label = "Organize", .rows = &.{ .by_device, .by_project, .in_one_list, .by_status } },
    .{ .label = "Sort", .rows = &.{ .last_called, .created } },
    .{ .label = "Last activity", .rows = &.{ .activity_1d, .activity_3d, .activity_7d, .activity_30d, .activity_all } },
};

const display_rows = [_]Choice{ .branch, .harness, .updated, .project_icon, .location, .archived };

/// Keyboard positions follow only controls currently visible, like desktop.
pub fn displayRows(compact: bool) []const Choice {
    return if (compact) display_rows[display_rows.len - 1 ..] else &display_rows;
}

/// Zen mode keeps a minimal single-line layout where Compact & tech badges
/// would be no-ops, exposing only the Archived section toggle.
pub fn displayRowsFor(zen: bool, compact: bool) []const Choice {
    return if (zen) display_rows[display_rows.len - 1 ..] else displayRows(compact);
}

pub fn viewItemCount(compact: bool) usize {
    return groups.len + 1 + displayRows(compact).len;
}

pub fn viewItemCountFor(zen: bool, compact: bool) usize {
    return if (zen) groups.len + displayRowsFor(true, compact).len else viewItemCount(compact);
}

const modes = [_]@import("motion_rules.zig").UiMode{ .zen, .developer, .design };
const parts = [_]@import("motion_rules.zig").MovingPart{ .open_workspaces_tree, .git_checkout_chrome, .prompt_rail, .action_toolbar };
/// The stops above Sessions: the three mode pills, then the Workspace switches.
const head_stops = modes.len + parts.len;

/// What the view menu's keyboard row `index` is, top to bottom as drawn.
pub const Stop = union(enum) {
    mode: @import("motion_rules.zig").UiMode,
    part: @import("motion_rules.zig").MovingPart,
    group: usize,
    compact,
    display: Choice,
    appearance,
};

/// Every row the keys reach, in the order drawn: Mode, Workspace,
/// Sessions, Rows, then "Appearance & themes…".
pub fn viewKeyCount(zen: bool, compact: bool) usize {
    return head_stops + viewItemCountFor(zen, compact) + 1;
}

pub fn viewStop(zen: bool, compact: bool, index: usize) ?Stop {
    if (index < modes.len) return .{ .mode = modes[index] };
    if (index < head_stops) return .{ .part = parts[index - modes.len] };
    const i = index - head_stops;
    if (i < groups.len) return .{ .group = i };
    const fields = displayRowsFor(zen, compact);
    const j = i - groups.len;
    if (!zen and j == 0) return .compact;
    const f = if (zen) j else j - 1;
    if (f < fields.len) return .{ .display = fields[f] };
    if (f == fields.len) return .appearance;
    return null;
}

/// Return on a stop: what a click on its row does.
fn runStop(a: *App, stop: Stop) void {
    switch (stop) {
        .mode => |md| applyMode(a, md),
        .part => |p| {
            a.view.menus.open = null;
            a.settings.toggleMovingPart(p);
            a.redraw();
        },
        .group => |g| {
            a.view.menus.open = g;
            a.view.menus.sub_active = 0;
        },
        .compact => a.settings.toggle(.sidebar_compact),
        .display => |ch| choose(a, ch),
        .appearance => {
            close(a);
            a.settings.setSection(.appearance);
            @import("view_settings.zig").open(a);
        },
    }
}

fn applyMode(a: *App, mode: @import("motion_rules.zig").UiMode) void {
    a.view.menus.open = null;
    a.applyUiMode(mode);
}

pub fn activityCounts(gpa: std.mem.Allocator, a: *const App) [5]usize {
    const now = a.nowMs();
    const filter_space: ?[]const u8 = if (a.view.filter) |f| (if (a.findSpace(f) != null) f else null) else null;
    var spaces: std.StringHashMapUnmanaged(void) = .empty;
    if (a.spaces.items.len > 4) {
        spaces.ensureTotalCapacity(gpa, @intCast(a.spaces.items.len)) catch {};
        for (a.spaces.items) |sp| spaces.put(gpa, sp.id, {}) catch {};
    }
    var sessions: std.StringHashMapUnmanaged(workspace.Session) = .empty;
    if (a.sessions.items.len > 4) {
        sessions.ensureTotalCapacity(gpa, @intCast(a.sessions.items.len)) catch {};
        for (a.sessions.items) |s| sessions.put(gpa, s.chat_id, s) catch {};
    }
    const windows = [_]settings.LastActivity{ .d1, .d3, .d7, .d30, .all };
    var counts: [5]usize = .{ 0, 0, 0, 0, 0 };
    for (a.chats.items) |ch| {
        if (ch.archived or ch.parent_chat_id != null) continue;
        if (ch.space_id) |sid| if (if (a.spaces.items.len > 4) !spaces.contains(sid) else a.findSpace(sid) == null) continue;
        if (filter_space) |f| if (ch.space_id == null or !std.mem.eql(u8, ch.space_id.?, f)) continue;
        const sess = if (a.sessions.items.len > 4) sessions.get(ch.id) else workspace.sessionOf(a.sessions.items, ch.id);
        const mark = workspace.markOf(ch, sess, now);
        const active_mark = mark == .working or mark == .awaiting_input;
        for (windows, 0..) |win, wi| {
            if (active_mark or win.matches(ch.timeMs(), now)) counts[wi] += 1;
        }
    }
    return counts;
}

pub fn activityCount(a: *const App, window: settings.LastActivity) usize {
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const counts = activityCounts(arena.allocator(), a);
    return switch (window) {
        .d1 => counts[0],
        .d3 => counts[1],
        .d7 => counts[2],
        .d30 => counts[3],
        .all => counts[4],
    };
}

pub fn chosen(a: *const App, ch: Choice) bool {
    const s = &a.settings;
    const flat = s.hierarchyProfile().flat_session_list;
    if (ch.activity()) |win| return s.lastActivity() == win;
    return switch (ch) {
        .by_status => !flat and s.organization() == .by_status,
        .by_device => !flat and s.organization() == .by_device,
        .by_project => !flat and s.organization() == .by_project,
        .in_one_list => flat or s.organization() == .in_one_list,
        .last_called => s.sort() == .last_updated,
        .created => s.sort() == .created,
        .activity_1d, .activity_3d, .activity_7d, .activity_30d, .activity_all => unreachable,
        .branch => s.get(.sidebar_show_branch),
        .harness => s.get(.sidebar_show_harness),
        .updated => s.get(.sidebar_show_updated),
        .project_icon => s.get(.sidebar_show_project_icon),
        .location => s.get(.sidebar_show_project_label),
        .archived => s.get(.sidebar_show_archived),
    };
}

/// Organize, Sort, and Last activity pick one and close their menu; Show's switch.
pub fn choose(a: *App, ch: Choice) void {
    const s = &a.settings;
    const motion = @import("motion_rules.zig");
    if (ch.activity()) |win| {
        s.setText("sidebarLastActivity", win.key());
        closeSubmenu(&a.view.menus);
        a.redraw();
        return;
    }
    switch (ch) {
        .by_status => {
            s.setText(motion.MovingPart.grouped_sections.key(), "on");
            s.setText("sidebarOrganization", settings.Organization.by_status.key());
        },
        .by_device => {
            s.setText(motion.MovingPart.grouped_sections.key(), "on");
            s.setText("sidebarOrganization", settings.Organization.by_device.key());
        },
        .by_project => {
            s.setText(motion.MovingPart.grouped_sections.key(), "on");
            s.setText("sidebarOrganization", settings.Organization.by_project.key());
        },
        .in_one_list => {
            s.setText(motion.MovingPart.grouped_sections.key(), "off");
            s.setText("sidebarOrganization", settings.Organization.in_one_list.key());
        },
        .last_called => s.setText("sidebarSort", settings.Sort.last_updated.key()),
        .created => s.setText("sidebarSort", settings.Sort.created.key()),
        .activity_1d, .activity_3d, .activity_7d, .activity_30d, .activity_all => unreachable,
        .branch => s.toggle(.sidebar_show_branch),
        .harness => s.toggle(.sidebar_show_harness),
        .updated => s.toggle(.sidebar_show_updated),
        .project_icon => s.toggle(.sidebar_show_project_icon),
        .location => s.toggle(.sidebar_show_project_label),
        .archived => s.toggle(.sidebar_show_archived),
    }
    switch (ch) {
        .by_status, .by_device, .by_project, .in_one_list, .last_called, .created => closeSubmenu(&a.view.menus),
        else => {},
    }
    if (ch == .last_called or ch == .created) a.resort();
    a.redraw();
}

fn groupIcon(gi: usize) icons.Name {
    return switch (gi) {
        0 => .folder,
        1 => .@"sort-vertical",
        else => .@"clock-circle",
    };
}

fn sectionHeading(c: *ui.Context, k: theme.Colors, title: []const u8) void {
    const hd = ui.div(c).row().wFull().px(8).pt(4).pb(2).itemsCenter();
    defer hd.end();
    ui.text(c, tracked(c, title), .{ .size = 10, .line_height = 10 * phi, .weight = .medium, .color = k.muted });
}

fn view(c: *ui.Context, a: *App, k: theme.Colors, r: ui.Rect) void {
    const m = &a.view.menus;
    const w: f32 = @max(252, sidebar.widthOf(a) - 2 * 8);
    // Topbar triggers drop cleanly below `[⋯]` without covering it; footer
    // triggers open upward. Always clamped to the window bounds.
    const raw_x = if (r.y < 80) @max(8, r.x + r.w - w) else r.x + r.w - 1 + 6;
    const x = rules.snapToWindow(raw_x, w, c.size.w, 8);
    const zen = a.settings.uiMode() == .zen;
    const compact = a.settings.get(.sidebar_compact);
    const est_h: f32 = if (zen) 380 else if (compact) 430 else 580;
    const raw_y = if (r.y < 80) r.y + r.h + 6 else r.y - 280;
    const y = rules.snapToWindow(raw_y, est_h, c.size.h, 8);
    ui.key(c, "sidebar-view-menu");
    const card = card_(c, k, x, y, w);
    defer card.end();
    // The pointer aiming at an open group's menu (the safe triangle) moves
    // no row and opens no other group.
    const holding = m.aim.update(c, if (m.open != null) m.sub_rect else null, m.sub_side);
    {
        const motion = @import("motion_rules.zig");
        const mode = a.settings.uiMode();
        const dev = mode == .developer;
        const des = mode == .design;
        const profile = a.settings.hierarchyProfile();
        const customized = !std.meta.eql(profile, motion.HierarchyProfile.ofMode(mode));
        {
            const hdr = ui.div(c).row().wFull().px(8).pt(4).pb(3).gap(6).itemsCenter();
            defer hdr.end();
            ui.text(c, tracked(c, "Mode"), .{ .size = 10, .line_height = 10 * phi, .weight = .semibold, .color = k.muted });
            {
                var buf: [64]u8 = undefined;
                const badge = @import("shortcuts.zig").chordBadge(&buf, @import("shortcuts.zig").cycle_ui_mode);
                ui.spacer(c);
                kit.glyphText(c, c.alloc().dupe(u8, badge) catch "", .{ .size = 10, .line_height = 13, .color = k.faint });
            }
            if (customized) {
                ui.key(c, "sidebar-mode-reset");
                const reset = ui.div(c).row().h(18).px(6).center().rounded(5).bg(k.ink(0.06)).hover(k.selected).control();
                defer reset.end();
                ui.text(c, "Reset", .{ .size = 10, .line_height = 13, .weight = .medium, .color = k.text.alpha(0.85) });
                if (reset.clicked()) {
                    closeSubmenu(m);
                    a.settings.applyUiMode(mode);
                    a.redraw();
                }
            }
        }
        {
            const seg = ui.div(c).row().wFull().p(3).gap(3).rounded(8).bg(k.ink(if (k.dark) 0.08 else 0.055));
            defer seg.end();
            inline for (.{
                .{ motion.UiMode.zen, "sidebar-preset-zen", icons.Name.@"magic-stick-3", "Zen", !dev and !des, 0 },
                .{ motion.UiMode.developer, "sidebar-view-developer-mode", icons.Name.terminal, "Dev", dev, 1 },
                .{ motion.UiMode.design, "sidebar-preset-design", icons.Name.@"palette-search", "Design", des, 2 },
            }) |item| {
                ui.key(c, item[1]);
                var pill = ui.div(c).row().grow().w(0).h(28).gap(4).center().rounded(6).control();
                if (item[4]) pill = pill.bg(if (k.frosted) k.card else k.background).border(k.border_strong).borderW(1);
                defer pill.end();
                // In the keys' order too; the chosen mode keeps its raised pill,
                // ringed when the keys are on it.
                if (stopHover(c, m, pill, item[5], x, w)) {
                    if (item[4]) _ = pill.border(k.accent.alpha(0.6)) else _ = pill.bg(k.selected);
                }
                icons.icon(c, item[2], 12, if (item[4]) k.text else k.muted, 0);
                ui.text(c, item[3], .{ .size = 11.5, .line_height = 14, .weight = if (item[4]) .semibold else .regular, .color = if (item[4]) k.text else k.muted });
                if (pill.clicked()) applyMode(a, item[0]);
            }
        }
        const desc_box = ui.div(c).row().wFull().px(8).pt(2).pb(4);
        defer desc_box.end();
        const desc = if (customized)
            (if (dev) "Customized Developer layout" else if (des) "Customized Design layout" else "Customized Zen layout")
        else if (des)
            "Artboard canvas, DESIGN.md audit & pins"
        else if (dev)
            "Grouped projects, git controls & rail"
        else
            "Minimal single-list workspace";
        ui.text(c, desc, .{ .size = 11, .line_height = 14, .wrap = true, .color = k.muted });
    }
    separator(c, k, w);
    sectionHeading(c, k, "Workspace");
    {
        const motion = @import("motion_rules.zig");
        const profile = a.settings.hierarchyProfile();
        const entries = [_]struct { part: motion.MovingPart, text: []const u8, icon: icons.Name }{
            .{ .part = .open_workspaces_tree, .text = "Open workspaces", .icon = .widget },
            .{ .part = .git_checkout_chrome, .text = "Git & branch footer", .icon = .@"git-branch" },
            .{ .part = .prompt_rail, .text = "Prompt rail", .icon = .list },
            .{ .part = .action_toolbar, .text = "Actions bar", .icon = .@"action-play" },
        };
        for (entries, 0..) |entry, pi| {
            ui.key(c, c.print("sidebar-part-{s}", .{@tagName(entry.part)}));
            const on = profile.partEnabled(entry.part);
            var row = ui.div(c).row().wFull().h(29).px(8).gap(8).itemsCenter().rounded(menu_surface.inner_radius).control();
            defer row.end();
            const lit = stopHover(c, m, row, modes.len + pi, x, w);
            if (lit) _ = row.bg(k.selected);
            if (row.clicked()) runStop(a, .{ .part = entry.part });
            icons.icon(c, entry.icon, 14, k.muted, 0);
            label(c, k, entry.text, lit or on);
            toggle(c, k, on);
        }
    }
    separator(c, k, w);
    sectionHeading(c, k, "Sessions");
    for (groups, 0..) |g, gi| {
        ui.key(c, c.print("sidebar-view-group-{d}", .{gi}));
        const open = m.open == gi;
        const at = head_stops + gi;
        var row = ui.div(c).row().wFull().h(30).px(8).gap(8).itemsCenter().rounded(menu_surface.inner_radius);
        // The open group stays lit as the path to its menu.
        if (open or m.group == at) row = row.bg(k.selected);
        defer row.end();
        // Coming onto a group opens its menu, unless the pointer is on its
        // way to the open one (or hasn't moved since the keys did); a click
        // on the group toggles it.
        const hover_at = mk.litIndexAiming(m.group, if (row.hovered()) at else null, kit.pointerMoved(), holding, m.aim.released);
        if (hover_at == at and m.group != at) {
            m.group = at;
            m.open = gi;
            m.sub_active = null;
            m.sub_rect = null;
        }
        if (row.clicked()) {
            m.group = at;
            if (m.open == gi) closeSubmenu(m) else {
                m.open = gi;
                m.sub_rect = null;
            }
        }
        icons.icon(c, groupIcon(gi), 14, k.muted, 0);
        label(c, k, g.label, m.group == at or open);
        if (gi < groups.len) {
            var value: []const u8 = g.rows[0].label();
            for (g.rows) |ch| if (chosen(a, ch)) {
                value = ch.label();
                break;
            };
            ui.text(c, value, .{ .size = 12.5, .line_height = 12.5 * phi, .color = k.muted });
        }
        icons.icon(c, .@"alt-arrow-right", 12, k.muted, 0);
        if (open) if (c.rects.get(c.node(row.index).id)) |rr| submenu(c, a, k, g, rr);
    }
    separator(c, k, w);
    sectionHeading(c, k, "Rows");
    if (!zen) {
        ui.key(c, "sidebar-view-compact");
        const at = head_stops + groups.len;
        var row = ui.div(c).row().wFull().h(29).px(8).gap(8).itemsCenter().rounded(menu_surface.inner_radius);
        defer row.end();
        const lit = stopHover(c, m, row, at, x, w);
        if (lit) _ = row.bg(k.selected);
        if (row.clicked()) {
            m.group = at;
            closeSubmenu(m);
            a.settings.toggle(.sidebar_compact);
        }
        icons.icon(c, .@"fold-vertical", 14, k.muted, 0);
        label(c, k, "Compact", lit);
        toggle(c, k, compact);
    }
    const row_base: usize = head_stops + (if (zen) groups.len else groups.len + 1);
    for (displayRowsFor(zen, compact), 0..) |ch, ix| {
        const index = row_base + ix;
        ui.key(c, c.print("sidebar-display-{s}", .{@tagName(ch)}));
        const on = chosen(a, ch);
        var row = ui.div(c).row().wFull().h(29).px(8).gap(8).itemsCenter().rounded(menu_surface.inner_radius);
        defer row.end();
        const lit = stopHover(c, m, row, index, x, w);
        if (lit) _ = row.bg(k.selected);
        if (row.clicked()) {
            m.group = index;
            closeSubmenu(m);
            choose(a, ch);
        }
        icons.icon(c, ch.icon(), 14, k.muted, 0);
        label(c, k, ch.label(), lit or on);
        toggle(c, k, on);
    }
    separator(c, k, w);
    {
        ui.key(c, "sidebar-open-appearance");
        const row = ui.div(c).row().wFull().h(29).px(8).gap(8).itemsCenter().rounded(menu_surface.inner_radius).control();
        defer row.end();
        const hot = stopHover(c, m, row, viewKeyCount(zen, compact) - 1, x, w);
        if (hot) _ = row.bg(k.selected);
        icons.icon(c, .tuning, 14, if (hot) k.text else k.muted, 0);
        const t = ui.div(c).row().grow().w(0).clip();
        ui.text(c, "Appearance & themes…", .{ .size = 12.5, .line_height = 12.5 * phi, .color = if (hot) k.text else k.muted });
        t.end();
        icons.icon(c, .@"arrow-up-right", 12, if (hot) k.text else k.muted, 0);
        if (row.clicked()) runStop(a, .appearance);
    }
}

/// A view-menu row the keys reach at `index`: a moved pointer over it
/// takes the keyboard row there and closes an open group's menu, unless the
/// pointer is aiming at that menu (`mk.litIndexAiming`); true when it's the
/// lit row.
fn stopHover(c: *ui.Context, m: *State, row: ui.Div, index: usize, x: f32, w: f32) bool {
    const over = row.hovered() and (m.open == null or c.input.mouse.x <= x + w - 28);
    const next = mk.litIndexAiming(m.group, if (over) index else null, kit.pointerMoved(), m.aim.holding, m.aim.released);
    if (next != m.group) {
        m.group = next;
        closeSubmenu(m);
        c.changed = true;
    }
    return m.group == index;
}

/// The open group's menu closes; the pointer's path stays.
fn closeSubmenu(m: *State) void {
    m.open = null;
    m.sub_active = null;
    m.sub_rect = null;
}

/// A group's menu beside its row, 10 right of it (`nested_menu`), or left
/// when there isn't room.
fn submenu(c: *ui.Context, a: *App, k: theme.Colors, g: Group, row: ui.Rect) void {
    const m = &a.view.menus;
    const is_activity = std.mem.eql(u8, g.label, "Last activity");
    const counts = if (is_activity) activityCounts(c.alloc(), a) else [_]usize{ 0, 0, 0, 0, 0 };
    const w: f32 = if (is_activity) 164 else 232;
    const left = row.x + row.w + w + 12 > c.size.w;
    const x = if (left) row.x - inset - 6 - w else row.x + row.w + inset + 6;
    const est: f32 = (if (is_activity) @as(f32, 12) else 30) + @as(f32, @floatFromInt(g.rows.len)) * 35;
    const y = rules.snapToWindow(row.y, est, c.size.h, 8);
    const card = menu_surface.panel(c, k, .{ .x = x, .y = y, .w = w, .layer = 6 });
    defer card.end();
    m.sub_side = if (left) .left else .right;
    m.sub_rect = if (c.rects.get(c.node(card.index).id)) |sr| sr else .{ .x = x, .y = y, .w = w, .h = est };
    if (!is_activity) {
        // `menu_heading`: small capitals, spaced.
        const hd = ui.div(c).row().wFull().px(8).pt(6).pb(4);
        defer hd.end();
        ui.text(c, tracked(c, g.label), .{ .size = 10, .line_height = 10 * phi, .weight = .medium, .color = k.muted });
    }
    for (g.rows, 0..) |ch, i| {
        ui.key(c, c.print("sidebar-view-row-{s}", .{@tagName(ch)}));
        const on = chosen(a, ch);
        const it = menuRow(c);
        defer it.end();
        // Hover moves the submenu's keyboard row; the current choice is
        // checked, not lit.
        const lit = mk.light(it, i, &m.sub_active, k.selected);
        if (it.clicked()) choose(a, ch);
        if (!is_activity) icons.icon(c, ch.icon(), 15, k.muted, 0);
        label(c, k, ch.label(), lit or on);
        if (ch.activity() != null) {
            ui.text(c, c.print("{d}", .{counts[i]}), .{ .size = 12, .line_height = 12 * phi, .tabular = true, .color = k.muted.alpha(0.75) });
        }
        const slot = ui.div(c).row().w(14);
        defer slot.end();
        if (on) icons.icon(c, .check, 14, if (is_activity) k.accent else k.muted, 0);
    }
}

/// Upper case with a hair space between letters (`tracked_upper`).
fn tracked(c: *ui.Context, s: []const u8) []const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s, 0..) |ch, i| {
        if (i > 0) out.appendSlice(c.alloc(), "\u{200A}") catch {};
        out.append(c.alloc(), std.ascii.toUpper(ch)) catch {};
    }
    return out.items;
}

fn separator(c: *ui.Context, k: theme.Colors, w: f32) void {
    menu_surface.separator(c, k, w);
}

/// `toggle_switch`, without its own hit box: the row takes the click.
fn toggle(c: *ui.Context, k: theme.Colors, on: bool) void {
    _ = kit.toggleSwitchTrack(c, k, on);
}
