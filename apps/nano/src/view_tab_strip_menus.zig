//! Panel menus live below their slot, including tabs hidden by a split.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const strip = @import("view_tab_strip.zig");
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const icons = @import("icons.zig");
const project_style = @import("view_project_appearance.zig");
const menu_surface = @import("menu_surface.zig");
const rules = @import("rules.zig");
const mk = @import("view_menu_kit.zig");
const tbm = @import("top_bar_motion.zig");
const workspace = @import("workspace.zig");
const status_view = @import("view_status.zig");
const S = ui.Shortcut;

const HistoryItem = struct { title: []const u8, current: bool, state: status_view.Loudest, action: strip.Action };

/// The "+N" list: the window's tabs, or a pane's own when its chip opened
/// it, under a filter that has the keys as it opens (type to find a tab).
/// Up, Down and Return move and pick through the shared menu cursor.
fn historyMenu(c: *ui.Context, a: *App, k: theme.Colors, cursor_node: *?u32) void {
    const render = @import("view_tab_strip_render.zig");
    const state = &a.view.strip;
    var items: std.ArrayList(HistoryItem) = .empty;
    const label = struct {
        fn of(app: *const App, chat: ?[]const u8) []const u8 {
            const id = chat orelse return "New tab";
            return if (app.findChat(id)) |ch| @import("view_sidebar.zig").chatLabel(ch) else "Conversation";
        }
    }.of;
    if (state.history_pane) |pane| {
        if (a.tabs.layout()) |s| if (pane < s.panes.items.len) {
            const group = &s.groups[pane];
            for (0..group.count()) |ix| {
                const chat = if (ix == group.active) strip.chatId(a, pane) else group.items.items[ix].chat;
                items.append(c.alloc(), .{ .title = label(a, chat), .current = ix == group.active, .state = .one(a, chat), .action = .{ .panel_tab = .{ .pane = pane, .tab = ix } } }) catch return;
            }
        };
    } else if (strip.count(a) <= 1) {
        const spec = render.singleSpec(a);
        for (0..spec.n) |ix| {
            const action: strip.Action = switch (spec.itemAt(ix)) {
                .global => |ws| .{ .global_tab = ws },
                .panel => |pt| .{ .panel_tab = .{ .pane = pt.pane, .tab = pt.tab } },
            };
            const chat = render.singleItemChat(a, spec, ix);
            const state_of: status_view.Loudest = switch (action) {
                .global_tab => |ws| render.workspaceState(a, ws),
                else => .one(a, chat),
            };
            items.append(c.alloc(), .{ .title = label(a, chat), .current = ix == spec.selected, .state = state_of, .action = action }) catch return;
        }
    } else {
        for (0..a.tabs.items.items.len) |ix| {
            items.append(c.alloc(), .{ .title = label(a, render.workspaceChatId(a, ix)), .current = ix == a.tabs.active, .state = render.workspaceState(a, ix), .action = .{ .global_tab = ix } }) catch return;
        }
    }
    {
        ui.key(c, "history-search");
        const field = ui.div(c).row().wFull().px(10).py(6).rounded(menu_surface.inner_radius).bg(k.ink(0.04));
        defer field.end();
        const field_id = c.peekId(null);
        if (state.search_focus) {
            c.focus = field_id;
            state.search_focus = false;
        }
        const result = ui.textField(c, &state.query, .{ .placeholder = "Find a tab…", .placeholder_color = k.faint, .width = .fill, .bare = true, .size = 13 });
        if (result.changed) state.cursor = 0;
        if (result.submitted) state.activate = true;
    }
    ui.div(c).h(4).wFull().end();
    const titles = c.alloc().alloc([]const u8, items.items.len) catch return;
    for (items.items, titles) |it, *t| t.* = it.title;
    const matches = mk.rankedMatches(c.alloc(), titles, state.query.text()) catch return;
    if (matches.len == 0) {
        const empty = ui.div(c).row().wFull().px(8).py(6);
        defer empty.end();
        ui.text(c, "No tabs match", .{ .size = 12, .color = k.faint });
    }
    for (matches) |ix| {
        const it = items.items[ix];
        if (rowImpl(c, a, k, .@"chat-round-line", it.title, it.current, "", it.state, null, cursor_node)) strip.queue(a, it.action);
    }
    if (state.query.text().len == 0) {
        separator(c, k);
        if (row(c, a, k, .plus, "New tab", false, cursor_node)) strip.queue(a, .{ .new = strip.active(a) });
    }
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors) void {
    // Kept in step while closed, so the tab list grows in from its chip.
    const list_open = a.view.strip.menu == .history;
    const list_fade = tbm.toward(c, .more_list_fade, "more-list", list_open);
    const list_drop = tbm.value(c, .more_list_grow, "more-list", if (list_open) 0 else -6);
    const menu = a.view.strip.menu orelse return;
    const anchor = (if (menu == .device) a.view.strip.device_anchor orelse a.view.strip.anchor else a.view.strip.anchor) orelse ui.Rect{ .x = a.view.sidebar_width + 16, .y = 5, .w = 100, .h = 32 };
    if (a.view.strip.focus_menu) {
        if (menu != .folder) c.focus = 0;
        a.view.strip.focus_menu = false;
    }
    a.view.strip.rows = 0;
    defer a.view.strip.activate = false;
    const target = a.view.strip.target;
    if (menu == .folder) return folderMenu(c, a, k, anchor);
    var cursor_node: ?u32 = null;
    const width: f32 = @import("strip_folder_search.zig").menu_width;
    const x = rules.snapToWindow(anchor.x, width, c.size.w, 8);
    const est_h: f32 = if (menu == .device)
        @min(220, @as(f32, @floatFromInt(@max(1, 1 + workspace.hostCount(a.devices.items)))) * 34 + 12)
    else
        220;
    const y = if (c.size.h - (anchor.y + anchor.h) < est_h + 14 and anchor.y > est_h + 14)
        @max(8, anchor.y - est_h - 6)
    else
        @min(anchor.y + anchor.h + 4, @max(8, c.size.h - est_h));
    {
        const scrim_top = @import("motion_rules.zig").scrimTop(false, a.view.chrome.y);
        const scrim = ui.div(c).fixed().offset(0, scrim_top).size(c.size.w, @max(0, c.size.h - scrim_top)).layer(4);
        defer scrim.end();
        if (scrim.clicked()) {
            a.view.strip.menu = null;
            return;
        }
    }
    var card = menu_surface.panel(c, k, .{ .x = x, .y = y + (if (list_open) list_drop else 0), .w = width, .max_h = @max(0, c.size.h - y - 8), .bg = k.overlay.alpha(1), .scroll_y = true });
    if (list_open) card = card.opacity(list_fade);
    defer card.end();
    if (menu == .device) {
        const id = strip.device(a, target);
        const editable = target == .chat;
        if (!editable) {
            ui.text(c, strip.deviceLabel(a, id), .{ .size = 13, .color = k.text });
            ui.text(c, "A session's computer can't be changed.", .{ .size = 12, .color = k.muted, .wrap = true });
            return;
        }
        const local = a.device_id orelse "local";
        {
            const selected = if (id) |have| std.mem.eql(u8, have, local) else true;
            if (row(c, a, k, .monitor, @import("strip_device.zig").localLabel(), selected, &cursor_node)) strip.queueDevice(a, target, local);
        }
        for (a.devices.items) |dev| {
            if (!workspace.canHost(dev) or std.mem.eql(u8, local, dev.id)) continue;
            const selected = if (id) |have| std.mem.eql(u8, have, dev.id) else false;
            // This is a real execution target, even with no folders. Its ID
            // is parked with this draft and sent in CreateChat, never swapped
            // into the app's own machine identity or inferred from a folder.
            if (row(c, a, k, .monitor, strip.deviceLabel(a, dev.id), selected, &cursor_node)) strip.queueDevice(a, target, dev.id);
        }
        return;
    }
    if (menu == .history) return historyMenu(c, a, k, &cursor_node);
    switch (target) {
        .chat => |pane| {
            if (a.settings.hierarchyProfile().shows_git_checkout_chrome) {
                const pane_chat_id = strip.chatId(a, pane);
                const pane_chat = if (pane_chat_id) |cid| a.findChat(cid) else null;
                const branch = if (pane_chat) |ch| ch.branch else null;
                const matches_diff = if (pane_chat_id) |cid|
                    (if (a.panels.chat) |pc| std.mem.eql(u8, pc, cid) else false)
                else
                    false;
                const diff_ptr = if (matches_diff) a.panels.diff else null;
                const diff_files: usize = if (diff_ptr) |d| d.files.len else 0;
                if (branch != null or diff_files > 0) {
                    const hdr = ui.div(c).row().wFull().px(8).py(5).gap(6).itemsCenter().clip();
                    if (branch) |br| {
                        icons.icon(c, .@"git-branch", 12, k.muted, 0);
                        kit.ellipsisText(c, br, .{ .size = 11.5, .weight = .medium, .color = k.text }, 118);
                    }
                    if (diff_files > 0) {
                        const d = diff_ptr.?;
                        ui.spacer(c);
                        ui.key(c, "panel-menu-diff-badge");
                        const badge = ui.div(c).row().h(20).px(6).center().rounded(5).bg(k.accent.alpha(0.14)).hover(k.accent.alpha(0.22)).control();
                        ui.text(c, c.print("{d}f +{d}/-{d}", .{ diff_files, d.additions, d.deletions }), .{ .size = 10.5, .weight = .medium, .color = k.accent });
                        if (badge.clicked()) {
                            const panels_mod = @import("app_panels.zig");
                            var found_diff = false;
                            for (a.panels.tabs.items, 0..) |tb, tix| if (tb.kind == .diffs) {
                                a.panels.host_open = true;
                                panels_mod.showTab(a, tix);
                                found_diff = true;
                                break;
                            };
                            if (!found_diff) panels_mod.addDiffsTab(a);
                            a.view.strip.menu = null;
                        }
                        badge.end();
                    }
                    hdr.end();
                    separator(c, k);
                }
            }
            if (a.tabs.layout()) |s| {
                if (pane >= s.panes.items.len) {
                    a.view.strip.menu = null;
                    return;
                }
                const group = &s.groups[pane];
                if (group.count() > 1) {
                    for (group.items.items, 0..) |tab, ix| {
                        const id = if (ix == group.active) strip.chatId(a, pane) else tab.chat;
                        const title = if (id) |chat| (if (a.findChat(chat)) |ch| @import("view_sidebar.zig").chatLabel(ch) else "Conversation") else "New tab";
                        if (row(c, a, k, .@"chat-round-line", title, ix == group.active, &cursor_node)) strip.queue(a, .{ .panel_tab = .{ .pane = pane, .tab = ix } });
                    }
                    separator(c, k);
                }
            } else if (a.tabs.items.items.len > 1) {
                for (a.tabs.items.items, 0..) |id, ix| {
                    const title = if (id) |chat| (if (a.findChat(chat)) |ch| @import("view_sidebar.zig").chatLabel(ch) else "Conversation") else "New tab";
                    if (row(c, a, k, .@"chat-round-line", title, ix == a.tabs.active, &cursor_node)) strip.queue(a, .{ .global_tab = ix });
                }
                separator(c, k);
            }
        },
        .host => {
            for (a.panels.tabs.items, 0..) |tab, ix| {
                if (tab.agent) |agent| if (!agent.belongsTo(a.selected)) continue;
                if (tab.browser) |browser| if (!browser.belongsTo(a.selected)) continue;
                const g_icon: icons.Name = switch (tab.kind) {
                    .browser => .globe,
                    .artifacts => .@"file-code",
                    else => .document,
                };
                if (row(c, a, k, g_icon, strip.hostTitle(a, tab), ix == a.panels.active, &cursor_node)) strip.queue(a, .{ .host_tab = ix });
            }
            if (a.panels.active < a.panels.tabs.items.len) {
                if (row(c, a, k, .close, "Close tab", false, &cursor_node)) strip.queue(a, .{ .close_host_tab = a.panels.active });
            }
            if (a.panels.tabs.items.len > 0) separator(c, k);
        },
        .files => {},
    }
    // The key opens a chat's tab. Beside a side panel this row adds one of
    // the panel's own, so it carries no key.
    if (rowHint(c, a, k, .plus, "New tab", if (target == .chat) binding(c, a, "newSession") else "", &cursor_node)) strip.queue(a, .{ .new = target });
    if (target == .chat) {
        if (rowHint(c, a, k, .@"alt-arrow-right", "Split right", binding(c, a, "splitTerminal"), &cursor_node)) strip.queue(a, .{ .split_right = target });
        if (row(c, a, k, .@"alt-arrow-down", "Split down", false, &cursor_node)) strip.queue(a, .{ .split_down = target });
        if (a.tabs.layout()) |s| {
            const vertical = s.axis == .vertical;
            if (target.chat > 0) if (row(c, a, k, if (vertical) .@"alt-arrow-up" else .@"alt-arrow-left", if (vertical) "Move pane up" else "Move pane left", false, &cursor_node)) strip.queue(a, .{ .move_left = target });
            if (target.chat + 1 < s.panes.items.len) if (row(c, a, k, if (vertical) .@"alt-arrow-down" else .@"alt-arrow-right", if (vertical) "Move pane down" else "Move pane right", false, &cursor_node)) strip.queue(a, .{ .move_right = target });
        }
    }
    if (strip.count(a) > 1) {
        separator(c, k);
        // A chat column is a pane (Settings' "Zoom the pane"); the side and
        // files panels keep "panel".
        const pane = target == .chat;
        // The window's fixed keys for a chat pane (Settings › Shortcuts).
        const zoom_key = if (pane) chord(c, @import("shortcuts.zig").zoom_pane) else "";
        const close_key = if (pane) chord(c, @import("shortcuts.zig").close_pane) else "";
        if (rowHint(c, a, k, .@"split-columns", if (a.view.strip.expanded != null) "Restore panes" else if (pane) "Zoom pane" else "Zoom panel", zoom_key, &cursor_node)) strip.queue(a, .{ .zoom = target });
        if (rowHint(c, a, k, .close, if (pane) "Close pane" else "Close panel", close_key, &cursor_node)) strip.queue(a, .{ .close = target });
    }
}

fn row(c: *ui.Context, a: *App, k: theme.Colors, glyph: icons.Name, label: []const u8, selected: bool, cursor_node: *?u32) bool {
    return rowImpl(c, a, k, glyph, label, selected, "", .{}, null, cursor_node);
}

/// A row with its shortcut's badge at the right end.
fn rowHint(c: *ui.Context, a: *App, k: theme.Colors, glyph: icons.Name, label: []const u8, badge: []const u8, cursor_node: *?u32) bool {
    return rowImpl(c, a, k, glyph, label, false, badge, .{}, null, cursor_node);
}

fn folderRow(c: *ui.Context, a: *App, k: theme.Colors, glyph: icons.Name, label: []const u8, selected: bool, cursor_node: *?u32) bool {
    return rowImpl(c, a, k, glyph, label, selected, "", .{}, null, cursor_node);
}

/// The user's binding for `key`, as a badge in this frame's memory.
fn binding(c: *ui.Context, a: *App, key: []const u8) []const u8 {
    var buf: [64]u8 = undefined;
    return c.alloc().dupe(u8, mk.bindingBadge(&buf, &a.settings, key)) catch "";
}

/// A fixed key, as a badge in this frame's memory.
fn chord(c: *ui.Context, s: ui.Shortcut) []const u8 {
    var buf: [64]u8 = undefined;
    return c.alloc().dupe(u8, @import("shortcuts.zig").chordBadge(&buf, s)) catch "";
}

/// `state`: a chat row's, drawn in its icon's place as a tab draws it.
fn rowImpl(c: *ui.Context, a: *App, k: theme.Colors, glyph: icons.Name, label: []const u8, selected: bool, badge: []const u8, state: status_view.Loudest, appearance: ?@import("workflow_sidebar.zig").Project, cursor_node: ?*?u32) bool {
    const index = a.view.strip.rows;
    a.view.strip.rows += 1;
    var box = ui.div(c).row().wFull().h(32).px(8).gap(10).itemsCenter().rounded(menu_surface.inner_radius).control();
    if (cursor_node) |painted| {
        // Keyboard modality suppresses hover until a real pointer move.
        // Mouse and Enter must then share one pending row, not two fills.
        if (box.hovered() and a.view.strip.cursor != index) {
            if (painted.*) |previous| c.node(previous).style.background = null;
            a.view.strip.cursor = index;
            c.changed = true;
        }
        if (a.view.strip.cursor == index) {
            box = box.bg(k.selected);
            painted.* = box.index;
        }
    } else {
        box = box.hover(k.selected);
        if (a.view.strip.cursor == index) box = box.bg(k.selected);
    }
    defer box.end();
    if (!status_view.glyph(c, k, state.state, .{ .box = 16, .dot = 7, .surface = .tab, .chat = state.chat })) {
        project_style.glyph(c, k, appearance, 16, glyph, k.muted);
    }
    // The tick and the gaps round it come out of the label's room.
    const room: f32 = if (a.view.strip.footer_folder) 216 else 170;
    kit.ellipsisText(c, label, .{ .size = 13, .color = k.text }, if (selected) room - 20 else room);
    ui.spacer(c);
    mk.hintText(c, k, badge);
    if (selected) icons.icon(c, .check, 12, k.muted, 0);
    return box.clicked() or (a.view.strip.activate and a.view.strip.cursor == index);
}
fn separator(c: *ui.Context, k: theme.Colors) void {
    menu_surface.separator(c, k, null);
}

fn folderMenu(c: *ui.Context, a: *App, k: theme.Colors, opened_at: ui.Rect) void {
    const search = @import("strip_folder_search.zig");
    const state = &a.view.strip;
    // Only the focused draft draws a footer chip. Follow it while the window
    // resizes, as the tab strip's chip does.
    const anchor = if (state.footer_folder and strip.same(state.target, strip.pickerPanel(a))) a.view.space_anchor orelse opened_at else opened_at;
    const target = state.target;
    var cursor_node: ?u32 = null;
    const device = strip.device(a, target);
    var matches = search.indices(c.alloc(), a.spaces.items, device, state.query.text()) catch return;
    const footer = state.footer_folder;
    const width: f32 = if (footer) 280 else search.menu_width;
    const above = @max(0, anchor.y - 14);
    const below = @max(0, c.size.h - anchor.y - anchor.h - 14);
    const flip = footer and above < 180 and below > above;
    const budget = if (footer) @min(640, if (flip) below else above) else c.size.h - 16;
    const list_budget = if (footer) std.math.clamp(budget - 152, 0, search.list_height) else search.list_height;
    const height = @min(search.height(matches.len), budget);
    const x = rules.snapToWindow(anchor.x, width, c.size.w, 8);
    const y = rules.snapToWindow(if (footer and !flip) anchor.y - height - 4 else anchor.y + anchor.h + (if (footer) @as(f32, 4) else 0), height, c.size.h, 8);
    {
        const scrim_top = @import("motion_rules.zig").scrimTop(footer, a.view.chrome.y);
        const scrim = ui.div(c).fixed().offset(0, scrim_top).size(c.size.w, @max(0, c.size.h - scrim_top)).layer(4);
        defer scrim.end();
        const scrim_hit = scrim.interaction();
        const trigger = if (!footer) state.active_folder_anchor else null;
        if (scrim_hit.pressed or scrim_hit.right_pressed or scrim_hit.clicked or kit.pressedOutside(c, trigger)) {
            state.menu = null;
            c.focus = 0;
            a.view.focus_composer = true;
            return;
        }
    }
    const card = menu_surface.panel(c, k, .{ .x = x, .y = y, .w = width, .max_h = @max(32, budget), .bg = k.overlay.alpha(1), .clip = true });
    defer card.end();
    {
        ui.key(c, "panel-menu-search");
        const field = ui.div(c).row().wFull().px(10).py(6).rounded(menu_surface.inner_radius).bg(k.ink(0.04));
        defer field.end();
        const field_id = c.peekId(null);
        if (state.search_focus) {
            c.focus = field_id;
            state.search_focus = false;
        }
        const result = ui.textField(c, &state.query, .{ .placeholder = if (footer) "Search projects…" else "Search folders…", .placeholder_color = k.faint, .width = .fill, .bare = true, .size = 13 });
        if (result.changed) {
            matches = search.indices(c.alloc(), a.spaces.items, device, state.query.text()) catch return;
            state.cursor = if (footer) 0 else search.afterEdit(matches.len);
            state.select_current = false;
            state.reveal = true;
            if (state.search_scroll != 0) c.scroll.put(c.gpa, state.search_scroll, 0) catch {};
        }
        // Plain Return arrives through NSTextInputClient as a field submission,
        // not a shortcut. Activate the same row and deferred action as a click.
        if (result.submitted) state.activate = true;
    }
    ui.div(c).h(4).wFull().end();
    const current = if (strip.folder(a, target)) |f| f.space_id else null;
    if (state.select_current) {
        state.select_current = false;
        state.cursor = if (footer and a.new_no_project) matches.len + 1 else 0;
        for (matches, 0..) |space, ix| if (current) |id| {
            if (std.mem.eql(u8, id, a.spaces.items[space].id)) {
                state.cursor = ix;
                break;
            }
        };
    }
    if (matches.len == 0) {
        const empty = ui.div(c).row().wFull().px(8).py(6);
        defer empty.end();
        ui.text(c, if (footer) (if (state.query.text().len == 0) "No projects on this device." else "No projects match.") else "No folders match", .{ .size = 12, .color = k.faint });
    }
    {
        ui.key(c, "panel-menu-list");
        const visible = @min(list_budget, @as(f32, @floatFromInt(matches.len)) * 32);
        const list = ui.div(c).column().wFull().h(visible).scrollY();
        defer list.end();
        state.search_scroll = c.node(list.index).id;
        if (state.reveal and state.cursor < matches.len) {
            const was = c.scroll.get(state.search_scroll) orelse 0;
            const top = @as(f32, @floatFromInt(state.cursor)) * 32;
            const next = if (top < was) top else if (top + 32 > was + visible) top + 32 - visible else was;
            if (next != was) {
                c.scroll.put(c.gpa, state.search_scroll, @max(0, next)) catch {};
                c.changed = true;
            }
        }
        state.reveal = false;
        for (matches) |ix| {
            const space = a.spaces.items[ix];
            const selected = if (current) |id| std.mem.eql(u8, id, space.id) else false;
            const custom = project_style.get(a, space.id);
            if (rowImpl(c, a, k, if (selected) .check else .folder, space.name, selected and custom != null, "", .{}, custom, &cursor_node)) strip.queue(a, .{ .folder = .{ .panel = target, .index = ix } });
        }
    }
    separator(c, k);
    const new_project_key = binding(c, a, "newProject");
    if (footer) {
        if (rowHint(c, a, k, .plus, "New project…", new_project_key, &cursor_node)) strip.queue(a, .{ .add_folder = target });
        if (folderRow(c, a, k, .folder, rules.home_folder, a.new_no_project, &cursor_node)) strip.queue(a, .{ .folder = .{ .panel = target, .index = null } });
    } else {
        if (folderRow(c, a, k, .folder, rules.home_folder, false, &cursor_node)) strip.queue(a, .{ .folder = .{ .panel = target, .index = null } });
        if (rowHint(c, a, k, .plus, "New project…", new_project_key, &cursor_node)) strip.queue(a, .{ .add_folder = target });
    }
}
