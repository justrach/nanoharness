//! The conversation sidebar from shell.rs/spaces.rs: project filter first,
//! then session lists and a compact 44-point account/create footer. Panel
//! conversation tabs belong to the instrument strip, not this column.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const project_style = @import("view_project_appearance.zig");
const kit = @import("view_kit.zig");
const controls = @import("control_behavior.zig");
const empty_height = 148;
const tip = @import("view_tooltip.zig");
const rules = @import("rules.zig");
const workspace = @import("workspace.zig");
const session_state = @import("session_state.zig");
const status_view = @import("view_status.zig");
const App = @import("app.zig").App;
const settings = @import("settings.zig");
const wf = @import("workflow_sidebar.zig");
const GroupIndex = @import("sidebar_groups.zig").Index;

const builtin = @import("builtin");

pub const star_github_url = "https://github.com/justrach/codegraff";

/// What an empty session list says: nothing until the first chat sync has
/// landed, since before then an empty list only means nothing has arrived.
pub fn emptyListCopy(chats_synced: bool, shown: usize) ?[]const u8 {
    if (!chats_synced or shown != 0) return null;
    return "No sessions yet";
}

test "perceived speed: an empty list says so only after the first sync" {
    try std.testing.expect(emptyListCopy(false, 0) == null);
    try std.testing.expectEqualStrings("No sessions yet", emptyListCopy(true, 0).?);
    try std.testing.expect(emptyListCopy(true, 2) == null);
    try std.testing.expect(emptyListCopy(false, 2) == null);
}

pub const width: f32 = @import("settings.zig").sidebar_default;

pub fn widthOf(a: *const App) f32 {
    return a.settings.sidebarWidth();
}

pub fn cardInnerW(a: *const App) f32 {
    return widthOf(a);
}

pub const titlebar_h: f32 = 38;

pub const rail_width = 52;

/// The collapsed commands use the last strip of the outgoing sidebar.
/// Keep the fullscreen edge peek and yield space before squeezing a split.
pub fn railWidth(a: *const App, w: f32, h: f32, sidebar_w: f32, columns: usize) f32 {
    if (a.view.full_screen or a.view.settings_open or w < 960 or h < 320) return 0;
    if (w - rail_width < @as(f32, @floatFromInt(columns)) * 640) return 0;
    return @max(0, rail_width - sidebar_w);
}

pub fn compactRail(c: *ui.Context, a: *App, k: theme.Colors, room: f32) void {
    // Keep hit targets at their resting x coordinate from the first frame
    // their centers are exposed. Don't build a second hidden navigation tree.
    if (room <= rail_width / 2) return;
    ui.key(c, "compact-sidebar");
    const strip = ui.div(c).absolute().w(room).hFull().clip();
    defer strip.end();
    const rail = ui.div(c).absolute().offset(room - rail_width, 0).column().w(rail_width).hFull().pt(48).pb(10).gap(4).itemsCenter()
        .opacity(2 * room / rail_width - 1);
    defer rail.end();
    const sc = @import("shortcuts.zig");
    ui.key(c, "rail-new-chat");
    if (kit.iconButton(c, k, .plus, .{
        .size = 36,
        .icon = 18,
        .radius = 8,
        .label = "New chat",
        .tip = .{ .text = tip.withKey(c, &a.settings, "New chat", "newSession"), .beside = true },
    })) a.newTab();
    ui.key(c, "rail-search");
    if (kit.iconButton(c, k, .magnifer, .{
        .size = 36,
        .icon = 17,
        .radius = 8,
        .label = "Search sessions",
        .tip = .{ .text = tip.withChord(c, "Search sessions", sc.search_sessions), .beside = true },
    })) @import("view.zig").showSessionSearch(c, a);
    reviewShortcuts(c, a, k, true);
    ui.spacer(c);
    ui.key(c, "rail-settings");
    if (kit.iconButton(c, k, .@"settings-minimalistic", .{
        .size = 36,
        .icon = 17,
        .radius = 8,
        .label = "Settings",
        .tip = .{ .text = tip.withChord(c, "Settings", sc.open_settings), .beside = true },
    })) @import("view_settings.zig").open(a);
}

fn reviewShortcuts(c: *ui.Context, a: *App, k: theme.Colors, compact_mode: bool) void {
    const pins = @import("review_pins.zig");
    if (pins.list(a).len == 0) return;
    ui.key(c, "pinned-reviews");
    const list = ui.div(c).column().wFull().px(8).gap(2).maxH(c.size.h * 0.22).scrollY().hideScrollBar();
    defer list.end();
    for (pins.list(a)) |pin| {
        const chat = a.findChat(pin.chat) orelse continue;
        const label = c.print("{s}/{s} #{d}", .{ pin.owner, pin.repo, pin.number });
        const detail = c.print("{s} · {s}", .{ label, chatLabel(chat) });
        ui.key(c, c.print("review-{s}-{s}", .{ pin.chat, label }));
        const active = pins.active(a, pin);
        const row = tip.on(ui.div(c).row().wFull().h(if (compact_mode) 36 else 30).itemsCenter().rounded(7)
            .hover(k.hover).control(), k, .{ .text = detail, .beside = true });
        defer row.end();
        if (active) _ = row.bg(k.selected);
        const ink = if (active or row.hovered()) k.text else k.muted;
        if (compact_mode) {
            _ = row.center();
            const number = c.print("#{d}", .{pin.number});
            const style: ui.TextStyle = .{ .size = 11, .weight = .medium, .color = ink };
            if (c.text.width(number, style) <= rail_width - 20)
                ui.text(c, number, style)
            else
                icons.icon(c, .@"pull-request", 16, ink, 0);
        } else {
            _ = row.px(8).gap(8);
            icons.icon(c, .pin, 14, ink, 0);
            kit.ellipsisText(c, label, .{ .size = 13, .color = k.text }, cardInnerW(a) - 54);
        }
        if (controls.activate(c, row, k, detail, true, active)) pins.open(a, pin);
    }
}

pub fn sidebar(c: *ui.Context, a: *App, app_k: theme.Colors) void {
    const k = if (a.view.full_screen) @import("view_fullscreen_chrome.zig").sidebarColors(a, app_k) else app_k;
    const zen = a.settings.uiMode() == .zen;
    const fs = a.view.full_screen;
    const chrome = @import("panel_chrome.zig");
    const side = ui.div(c).column().wFull().hFull();
    defer side.end();
    sidebarTitlebar(c, a, k);
    if (!fs) ui.div(c).h(chrome.top_pad).end();
    // The peek already paints its own black backdrop. Match docked geometry
    // so the rows stay where they are when Cmd+B pins it.
    const wrap = ui.div(c).column().wFull().grow().h(0).pb(chrome.zen_gutter);
    defer wrap.end();
    ui.key(c, "zen-sidebar-card");
    const card = ui.div(c).column().wFull().grow().h(0).pt(6).clip();
    defer card.end();
    if (zen) {
        zenNavRows(c, a, k);
        const search = @import("view_sidebar_search.zig");
        search.controls(c, a, k);
        var archived_count = a.view.cached_archived_count;
        if (!search.results(c, a, k)) {
            reviewShortcuts(c, a, k, false);
            openWorkspaces(c, a, k);
            archived_count = lists(c, a, k);
        }
        @import("view_bots.zig").group(c, a, k);
        zenFooter(c, a, k, archived_count, app_k.dark);
        return;
    }
    const search = @import("view_sidebar_search.zig");
    filterRow(c, a, k);
    // The session search's field, and its results in the lists' place
    // while it filters (view_sidebar_search.zig).
    search.controls(c, a, k);
    if (!search.results(c, a, k)) {
        reviewShortcuts(c, a, k, false);
        openWorkspaces(c, a, k);
        _ = lists(c, a, k);
    }
    // Contacts, not chats in a folder: shown on every project filter.
    @import("view_bots.zig").group(c, a, k);
    footer(c, a, k, app_k.dark);
}

pub fn navHistoryControls(c: *ui.Context, a: *App, k: theme.Colors) void {
    {
        ui.key(c, "sidebar-nav-back");
        if (a.canGoBack()) {
            if (kit.iconButton(c, k, .@"arrow-left", .{ .size = 24, .radius = 6, .icon = 15, .color = k.muted, .tip = .{ .text = "Go back", .delay = tip.delayFor(.sidebar) } }))
                a.goBack();
        } else {
            const disabled = tip.on(ui.div(c).row().size(24, 24).center().rounded(6), k, .{ .text = "Go back", .delay = tip.delayFor(.sidebar) });
            icons.icon(c, .@"arrow-left", 15, k.muted.alpha(0.32), 0);
            disabled.end();
        }
    }
    ui.div(c).w(2).end();
    {
        ui.key(c, "sidebar-nav-forward");
        if (a.canGoForward()) {
            if (kit.iconButton(c, k, .@"arrow-right", .{ .size = 24, .radius = 6, .icon = 15, .color = k.muted, .tip = .{ .text = "Go forward", .delay = tip.delayFor(.sidebar) } }))
                a.goForward();
        } else {
            const disabled = tip.on(ui.div(c).row().size(24, 24).center().rounded(6), k, .{ .text = "Go forward", .delay = tip.delayFor(.sidebar) });
            icons.icon(c, .@"arrow-right", 15, k.muted.alpha(0.32), 0);
            disabled.end();
        }
    }
}

fn sidebarTitlebar(c: *ui.Context, a: *App, k: theme.Colors) void {
    const zen = a.settings.uiMode() == .zen;
    const fs = a.view.full_screen;
    const menus = @import("view_sidebar_menus.zig");
    const side_w = widthOf(a);
    const bar_k = k;
    const layout = if (zen) @import("motion_rules.zig").zenSidebarTitlebarLayout(side_w) else @import("motion_rules.zig").sidebarTitlebarLayout(side_w);
    const group_gap: f32 = if (side_w >= 240) 8 else 4;
    const right_margin = side_w - layout.more_end;
    const lead_x: f32 = if (fs) 10 else layout.back_x;
    const bar = ui.div(c).row().wFull().h(titlebar_h).pt(4).pl(lead_x).pr(right_margin).itemsCenter();
    defer bar.end();
    if (fs) {
        const fs_chrome = @import("view_fullscreen_chrome.zig");
        const peeking = a.view.fs_left_peek and !a.view.sidebar_open;
        ui.key(c, "fullscreen-sidebar-toggle");
        if (kit.iconButton(c, bar_k, .@"sidebar-minimalistic-left", .{
            .size = 24,
            .radius = 6,
            .icon = 16,
            .color = bar_k.muted,
            .label = if (peeking) "Dock sidebar" else "Hide sidebar",
            .tip = .{ .text = tip.withKey(c, &a.settings, if (peeking) "Dock sidebar" else "Hide sidebar", "toggleSidebar"), .delay = tip.delayFor(.full_screen) },
        })) {
            fs_chrome.togglingSidebar(a);
            if (peeking) {
                a.view.sidebar_open = true;
            } else {
                a.view.sidebar_open = false;
                @import("view_sidebar_search.zig").close(a);
                a.view.search.focus = false;
                a.view.focus_composer = true;
            }
            a.redraw();
        }
        ui.div(c).w(6).end();
    }
    navHistoryControls(c, a, bar_k);
    ui.div(c).w(group_gap).end();
    if (!zen) {
        ui.key(c, "sidebar-titlebar-new-session");
        if (kit.iconButton(c, bar_k, .plus, .{ .size = 24, .radius = 6, .icon = 16, .color = bar_k.muted, .tip = .{ .text = "New session", .delay = tip.delayFor(.sidebar) } }))
            a.newWorkspaceSession();
    }
    ui.spacer(c);
    {
        ui.key(c, "sidebar-view-options");
        const more = ui.div(c).row();
        defer more.end();
        if (kit.iconButton(c, bar_k, .@"more-horizontal", .{
            .size = 24,
            .radius = 6,
            .icon = 16,
            .color = bar_k.muted,
            .on = a.view.more_menu,
            .label = "Sidebar view options",
            // None over its own open menu.
            .tip = .{ .text = if (a.view.more_menu) "" else "Sidebar view options", .delay = tip.delayFor(.sidebar) },
        }))
            if (a.view.more_menu) menus.close(a) else menus.openView(a);
        if (c.rects.get(c.node(more.index).id)) |r| a.view.more_anchor = r;
    }
}

const SessionTab = struct {
    ws: usize,
    pane: ?usize = null,
    tab: ?usize = null,
    chat_id: ?[]const u8 = null,
    active: bool = false,
    flat: bool = false,
    title: []const u8 = "New tab",
    duplicate: bool = false,

    fn identify(tabs: []SessionTab, a: *const App, alloc: std.mem.Allocator) void {
        var first: std.StringHashMapUnmanaged(usize) = .empty;
        for (tabs, 0..) |*tab, i| {
            if (tab.chat_id) |id| {
                if (a.findChat(id)) |ch| tab.title = chatLabel(ch);
            }
            const entry = first.getOrPut(alloc, tab.title) catch continue;
            if (entry.found_existing) {
                tabs[entry.value_ptr.*].duplicate = true;
                tab.duplicate = true;
            } else entry.value_ptr.* = i;
        }
    }
};

const OpenSession = struct {
    ws: usize,
    title_chat_id: ?[]const u8 = null,
    active: bool = false,
    tabs: []const SessionTab,
};

/// For each title, find the word that distinguishes it from its closest
/// match. In lexical order the longest common prefix is always with a
/// neighbour. Do this once per cached snapshot, never scan per painted row.
const TitleIndex = struct {
    starts: std.StringHashMapUnmanaged(usize) = .empty,

    fn build(gpa: std.mem.Allocator, chats: []const workspace.Chat) !TitleIndex {
        var labels: std.ArrayList([]const u8) = .empty;
        for (chats) |ch| {
            const raw = ch.title orelse ch.preview orelse continue;
            if (raw.len > 512) continue;
            try labels.append(gpa, firstLine(raw));
        }
        std.mem.sortUnstable([]const u8, labels.items, {}, struct {
            fn less(_: void, lhs: []const u8, rhs: []const u8) bool {
                return std.mem.order(u8, lhs, rhs) == .lt;
            }
        }.less);
        var index: TitleIndex = .{};
        var prev: []const u8 = "";
        for (labels.items) |label| {
            const diff = std.mem.findDiff(u8, prev, label) orelse continue;
            for ([_][]const u8{ prev, label }) |s| {
                if (diff == s.len) continue;
                const space = std.mem.lastIndexOfScalar(u8, s[0..diff], ' ') orelse continue;
                const entry = try index.starts.getOrPut(gpa, s);
                entry.value_ptr.* = if (entry.found_existing) @max(entry.value_ptr.*, space + 1) else space + 1;
            }
            prev = label;
        }
        return index;
    }
};

/// Ordinary titles read left to right. Save the tail for identifiers
/// such as #846, macOS, a branch, or a filename.
fn distinguishingTail(word: []const u8) bool {
    const token = std.mem.trimEnd(u8, word, " .!?,:;");
    for (token) |ch| {
        if (std.ascii.isUpper(ch) or std.ascii.isDigit(ch)) return true;
    }
    return std.mem.indexOfAny(u8, token, "/._-#") != null;
}

fn navTitle(c: *ui.Context, label: []const u8, st: ui.TextStyle, room: f32, titles: *const TitleIndex, queued: bool) []const u8 {
    if (room <= 0) return "";
    if (c.text.width(label, st) <= room) return label;
    // A fallback prompt can be thousands of characters; don't shape every
    // character just to find its tail on each frame.
    if (label.len > 512 or room < 64) return kit.ellipsized(c, label, st, room);
    if (std.mem.lastIndexOfScalar(u8, label, ' ')) |space| {
        const tail = label[space..];
        const start = titles.starts.get(label);
        if (start) |at| {
            if (at < space) {
                const phrase = label[at..];
                const end = std.mem.indexOfScalar(u8, phrase, ' ') orelse phrase.len;
                // The opening words are what a person looks for. Keep them
                // whenever the word that tells this title from its closest
                // match still shows, with the final identifier if it fits.
                const ordinary = kit.ellipsized(c, label, st, room);
                if (std.mem.startsWith(u8, ordinary, label[0 .. at + end])) {
                    if (!distinguishingTail(tail)) return ordinary;
                    var cut: usize = space;
                    while (cut >= at + end) {
                        const both = c.print("{s}…{s}", .{ label[0..cut], tail });
                        if (c.text.width(both, st) <= room) return both;
                        cut = std.mem.lastIndexOfScalar(u8, label[0..cut], ' ') orelse break;
                    }
                } else {
                    // A long shared opening hides the contrasting word.
                    const suffix = c.print("… {s}", .{phrase});
                    if (c.text.width(suffix, st) <= room) return suffix;
                }
                // If the full phrase does not fit, keep its key word and
                // final identifier together, with only one ellipsis.
                const pair = c.print("{s}…{s}", .{ phrase[0..end], tail });
                if (c.text.width(pair, st) <= room) return pair;
                return kit.ellipsized(c, phrase, st, room);
            }
        }
        const shared = start == space + 1;
        // Queue counts take their own space. Retain both ends of the
        // title in that compact representation, even on hover.
        if (!queued and !shared and !distinguishingTail(tail)) return kit.ellipsized(c, label, st, room);
        const tail_w = c.text.width(tail, st);
        if (tail.len > 1 and (shared or tail_w <= room * 0.44)) {
            if (shared and tail_w + c.text.width("…", st) > room) {
                return kit.ellipsized(c, label[space + 1 ..], st, room);
            }
            const head = kit.ellipsized(c, label, st, room - tail_w);
            if (std.mem.lastIndexOfScalar(u8, head, ' ')) |end| {
                const words = c.print("{s}…{s}", .{ label[0..end], tail });
                if (end >= 4 and c.text.width(words, st) <= room) return words;
            }
            const cut = c.print("{s}{s}", .{ head, tail });
            if (c.text.width(cut, st) <= room) return cut;
        }
        if (!shared and std.mem.indexOfAny(u8, tail, "/._-#") == null) return kit.ellipsized(c, label, st, room);
    }
    return @import("view_tool_rows.zig").middleEllipsized(c, label, st, room);
}

/// Keep the full title available on focus. Chat rows have their own
/// preview, so the row's hint must not cover their harness and controls.
fn navLabel(c: *ui.Context, k: theme.Colors, row: ui.Div, label: []const u8, st: ui.TextStyle, room: f32, titles: *const TitleIndex, chat: ?Queued) void {
    const shown = navTitle(c, label, st, room, titles, if (chat) |q| q.full.len > 0 else false);
    ui.text(c, shown, st);
    const extra = if (chat) |q| q.tip else null;
    const hint = extra orelse if (!std.mem.eql(u8, shown, label)) label else return;
    if (c.keyboard_modality and c.focus == row.id()) {
        const anchor = rectOf(c, row) orelse return;
        var opts = tip.options(k, .text, 0);
        opts.side = .right;
        c.tooltip.request = .{ .text = c.alloc().dupe(u8, hint) catch return, .anchor = anchor, .at = c.input.mouse, .opts = opts };
    } else if (chat == null) {
        _ = tip.on(row, k, .{ .text = hint, .delay = tip.delayFor(.session_row), .beside = true });
    }
}

/// Open workspace sessions (`⊞`) and all of their corresponding tabs nested
/// underneath each session at the top of the ⌘B sidebar.
fn showWorkspace(tab_count: usize, workspace_count: usize, show_flat: bool) bool {
    return tab_count > 1 or (show_flat and workspace_count > 1);
}

pub fn openWorkspaces(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!a.settings.hierarchyProfile().shows_open_workspaces_tree) return;
    const part = @import("motion_rules.zig").MovingPart.open_workspaces_tree;
    const show_flat = a.view.full_screen or std.mem.eql(u8, a.settings.text(part.key()) orelse "", "on");
    var sessions: std.ArrayList(OpenSession) = .empty;
    var grouped = false;
    for (a.tabs.items.items, 0..) |id, ws| {
        // The strip already shows a lone pane's tabs. This list says what
        // the strip can't: which panes share the window.
        if (!show_flat) {
            const split = a.tabs.splits.items[ws] orelse continue;
            if (split.panes.items.len < 2) continue;
        }
        if (a.tabs.items.items.len > 1) {
            if (a.view.filter) |filter| if (a.findSpace(filter) != null) {
                const project = a.workspaceProject(ws) orelse continue;
                if (!std.mem.eql(u8, project, filter)) continue;
            };
        }
        var stabs: std.ArrayList(SessionTab) = .empty;
        const active_cid: ?[]const u8 = if (ws == a.tabs.active) a.selected else id;
        var title_cid: ?[]const u8 = active_cid;
        if (a.tabs.splits.items[ws]) |split| {
            for (0..split.panes.items.len) |pane_ix| {
                const g = &split.groups[pane_ix];
                const pane_cid = if (ws == a.tabs.active and pane_ix == split.focus)
                    a.selected
                else if (pane_ix == split.focus)
                    id
                else
                    split.panes.items[pane_ix];
                if (split.panes.items.len > 1 and title_cid == null and pane_cid != null) title_cid = pane_cid;
                if (g.items.items.len > 1) {
                    for (0..g.items.items.len) |pt_ix| {
                        const cid = if (pt_ix == g.active) pane_cid else g.items.items[pt_ix].chat;
                        if (split.panes.items.len > 1 and title_cid == null and cid != null) title_cid = cid;
                        stabs.append(c.alloc(), .{
                            .ws = ws,
                            .pane = pane_ix,
                            .tab = pt_ix,
                            .chat_id = cid,
                            .active = ws == a.tabs.active and pane_ix == split.focus and pt_ix == g.active,
                        }) catch return;
                    }
                } else {
                    stabs.append(c.alloc(), .{
                        .ws = ws,
                        .pane = pane_ix,
                        .chat_id = pane_cid,
                        .active = ws == a.tabs.active and pane_ix == split.focus,
                    }) catch return;
                }
            }
        } else {
            stabs.append(c.alloc(), .{
                .ws = ws,
                .chat_id = active_cid,
                .active = ws == a.tabs.active,
            }) catch return;
        }
        if (!showWorkspace(stabs.items.len, a.tabs.items.items.len, show_flat)) continue;
        if (stabs.items.len > 1) SessionTab.identify(stabs.items, a, c.alloc());
        grouped = grouped or stabs.items.len > 1;
        sessions.append(c.alloc(), .{
            .ws = ws,
            .title_chat_id = title_cid,
            .active = ws == a.tabs.active,
            .tabs = stabs.items,
        }) catch return;
    }
    if (sessions.items.len == 0) return;
    const titles = if (a.sidebar_cache.get(a, c.alloc(), Grouping.of(a))) |prep| &prep.titles else &TitleIndex{};
    // The sole active group already has a row for the focused chat.
    // Keep the parent when it can switch workspaces or group siblings.
    const direct = sessions.items.len == 1 and grouped and sessions.items[0].active;
    const heading_text = if (direct) blk: {
        for (sessions.items[0].tabs) |t| if (t.tab != null) break :blk "Open tabs";
        break :blk "Open panes";
    } else if (grouped) "Open workspaces" else "Open tabs";
    {
        const heading = ui.div(c).row().wFull().h(24).px(16).itemsCenter();
        defer heading.end();
        ui.text(c, heading_text, .{ .size = 12, .weight = .medium, .color = k.muted });
    }
    const list = ui.div(c).column().wFull().maxH(260).px(8).pt(6).gap(2).scrollY();
    c.node(list.index).style.scroll_edge_fade = 12;
    c.node(list.index).style.scroll_bar_idle = 3;
    defer list.end();
    for (sessions.items, 0..) |sess, idx| {
        const title = if (sess.title_chat_id) |chat_id| (if (a.findChat(chat_id)) |chat| chatLabel(chat) else "New session") else "New session";
        const multi_tabs = sess.tabs.len > 1;
        if (!direct) {
            ui.key(c, c.print("workspace-session-{d}", .{idx}));
            const row_mot = ui.motion.springFrame(c, .fast, .{
                .initial = .{ .opacity = 0, .y = 3 },
                .target = .{ .opacity = 1, .y = 0 },
            });
            var row = ui.div(c).row().wFull().h(32).px(8).gap(7).itemsCenter().rounded(7).control().motion(row_mot);
            if (sess.active and !multi_tabs) {
                row = row.bg(k.selected);
            } else if (sess.active and multi_tabs) {
                row = row.bg(k.ink(if (k.dark) 0.07 else 0.04)).hover(k.hover.alpha(0.45));
            } else {
                row = row.hover(k.hover.alpha(0.45));
            }
            defer row.end();
            const hovered = row.hovered();
            var closed = false;
            {
                const mark = ui.div(c).row().size(20, 20).center();
                defer mark.end();
                if (hovered and !multi_tabs and sessions.items.len > 1) {
                    const close_btn = tip.on(ui.div(c).row().size(18, 18).center().rounded(4).hover(k.wash(0.12)), k, .{ .text = "Close tab", .delay = tip.delayFor(.sidebar) });
                    defer close_btn.end();
                    if (close_btn.clicked()) {
                        closed = true;
                        @import("view_tab_strip.zig").queue(a, .{ .close_global_tab = sess.ws });
                    }
                    icons.icon(c, .close, 12, k.muted, 0);
                } else {
                    openChatMark(c, a, k, sess.title_chat_id, sess.active, 14);
                }
            }
            const count = c.print("{d}", .{sess.tabs.len});
            const badge_style: ui.TextStyle = .{ .size = 10.5, .weight = theme.ui_medium_weight, .tabular = true, .color = k.muted };
            const badge_room: f32 = if (multi_tabs) @max(18, @ceil(c.text.width(count, badge_style)) + 10) + 14 else 0;
            navLabel(c, k, row, title, .{ .size = 13, .weight = if (sess.active) theme.ui_medium_weight else .regular, .line_height = kit.measured(13 * 1.618), .color = k.text }, @max(0, cardInnerW(a) - 2 * 8 - 2 * 8 - 20 - 7 - badge_room), titles, null);
            if (multi_tabs) {
                const spacer = ui.div(c).row().grow();
                spacer.end();
                const pill = ui.div(c).row().h(18).minW(18).px(5).center().rounded(9).bg(k.ink(if (k.dark) 0.12 else 0.07));
                defer pill.end();
                ui.text(c, count, badge_style);
            }
            if (!closed and @import("control_behavior.zig").activate(c, row, k, title, true, sess.active)) {
                if (sess.ws != a.tabs.active) a.showTab(sess.ws);
            }
        }
        if (multi_tabs) {
            const indent: f32 = if (direct) 0 else 16;
            const rail_w: f32 = if (direct) 0 else 10;
            const end_pad: f32 = if (direct) 0 else 2;
            const tree = ui.div(c).column().wFull().pl(indent).pr(end_pad).pt(1).pb(3).gap(1);
            defer tree.end();
            // Close replaces the mark in place, so it needs no trailing slot.
            const title_room = @max(0, cardInnerW(a) - 16 - indent - end_pad - rail_w - 14 - 18 - 6);
            for (sess.tabs, 0..) |t, t_ix| {
                const position: ?[]const u8 = if (!t.duplicate) null else if (t.tab == null and t.pane != null)
                    c.print("Pane {d}", .{t.pane.? + 1})
                else
                    c.print("Tab {d}", .{t_ix + 1});
                ui.key(c, c.print("workspace-session-{d}-tab-{d}", .{ idx, t_ix }));
                const tab_mot = ui.motion.springFrame(c, .fast, .{
                    .initial = .{ .opacity = 0, .y = 3 },
                    .target = .{ .opacity = 1, .y = 0 },
                    .delay = ui.motion.stagger(t_ix, 0.02),
                });
                const trow_wrap = ui.div(c).row().wFull().h(32).itemsCenter().motion(tab_mot);
                defer trow_wrap.end();
                if (!direct) {
                    const rail = ui.div(c).row().w(rail_w).hFull().center();
                    ui.div(c).size(1, if (t_ix + 1 == sess.tabs.len) 20 else 32).rounded(1).bg(k.border_strong.alpha(0.65)).end();
                    rail.end();
                }
                var trow = ui.div(c).row().grow().w(0).h(32).px(7).gap(6).itemsCenter().rounded(7).control();
                if (t.active) {
                    trow = trow.bg(k.selected);
                    // Match the active chat marker without shifting the close target.
                    ui.div(c).absolute().offset(-4, 9).size(2.5, 14).rounded(1.25).bg(k.accent).end();
                } else {
                    trow = trow.hover(k.hover.alpha(0.45));
                }
                defer trow.end();
                const thovered = trow.hovered();
                var tclosed = false;
                {
                    const tmark = ui.div(c).row().size(18, 18).center();
                    defer tmark.end();
                    if (thovered) {
                        const close_btn = tip.on(ui.div(c).row().size(16, 16).center().rounded(4).hover(k.wash(0.12)), k, .{ .text = "Close tab", .delay = tip.delayFor(.sidebar) });
                        defer close_btn.end();
                        if (close_btn.clicked()) {
                            tclosed = true;
                            if (t.flat) {
                                @import("view_tab_strip.zig").queue(a, .{ .close_global_tab = t.tab orelse 0 });
                            } else {
                                if (t.ws != a.tabs.active) a.showTab(t.ws);
                                if (t.tab) |pt| {
                                    @import("view_tab_strip.zig").queue(a, .{ .close_panel_tab = .{ .pane = t.pane orelse 0, .tab = pt } });
                                } else if (t.pane) |p| {
                                    @import("view_tab_strip.zig").queue(a, .{ .close = .{ .chat = p } });
                                }
                            }
                        }
                        icons.icon(c, .close, 11, k.muted, 0);
                    } else {
                        openChatMark(c, a, k, t.chat_id, t.active, 14);
                    }
                }
                const caption: ui.TextStyle = .{ .size = 11, .tabular = true, .color = k.muted };
                const reserve = if (position) |p| @ceil(c.text.width(p, caption)) + 12 else 0;
                navLabel(c, k, trow, t.title, .{ .size = 13, .weight = if (t.active) .medium else .regular, .line_height = 18, .color = if (t.active) k.text else k.muted }, title_room - reserve, titles, null);
                if (position) |p| {
                    ui.spacer(c);
                    ui.text(c, p, caption);
                }
                const accessible = if (position) |p| c.print("{s} · {s}", .{ t.title, p }) else t.title;
                if (!tclosed and @import("control_behavior.zig").activate(c, trow, k, accessible, true, t.active)) {
                    if (t.flat) {
                        a.showTab(t.tab orelse 0);
                    } else {
                        if (t.ws != a.tabs.active) a.showTab(t.ws);
                        if (t.pane) |p| {
                            a.focusPane(p);
                            a.view.strip.focused = .{ .chat = p };
                        }
                        if (t.tab) |pt| a.showPaneTab(pt);
                    }
                }
            }
        }
    }
}

/// Open panes identify the agent that owns the chat, not a generic chat or
/// workspace glyph. Keep the ordinary conversation list's status slot separate.
fn openChatMark(c: *ui.Context, a: *const App, k: theme.Colors, chat_id: ?[]const u8, active: bool, size: f32) void {
    const chat = if (chat_id) |id| a.findChat(id) else null;
    const mark = icons.harnessMark(if (chat) |ch| ch.harness orelse "graff" else a.new_harness);
    icons.icon(c, mark.name, size, mark.brand orelse if (active) k.text else k.muted, 0);
}

fn zenNavRows(c: *ui.Context, a: *App, k: theme.Colors) void {
    const box = ui.div(c).column().wFull().px(8).pt(4).pb(6).gap(2);
    defer box.end();

    const space = a.findSpace(a.view.filter);
    const Action = enum { new, search, pulls, projects };
    const Item = struct { action: Action, key: []const u8, title: []const u8, icon: icons.Name, active: bool = false };
    const items = [_]Item{
        .{ .action = .new, .key = "zen-nav-new-chat", .title = "New chat", .icon = .plus },
        .{ .action = .search, .key = "zen-nav-search", .title = "Search", .icon = .magnifer, .active = a.view.search.open },
        .{ .action = .pulls, .key = "zen-nav-pull-requests", .title = "Pull requests", .icon = .@"pull-request" },
        .{ .action = .projects, .key = "zen-nav-projects", .title = if (space) |sp| sp.name else "All projects", .icon = .folder, .active = a.view.filter_menu },
    };
    for (items) |item| {
        ui.key(c, item.key);
        const row = ui.div(c).row().wFull().h(32).px(8).gap(8).itemsCenter().rounded(7).hover(k.hover).control();
        defer row.end();
        if (item.active) _ = row.bg(k.selected);
        if (rectOf(c, row)) |rect| switch (item.action) {
            .search => a.view.search_anchor = rect,
            .projects => a.view.filter_anchor = rect,
            else => {},
        };
        if (item.action == .search) _ = tip.on(row, k, .{ .text = tip.withChord(c, "Search sessions", @import("shortcuts.zig").search_sessions), .delay = tip.delayFor(.sidebar) });
        const hot = item.active or row.hovered();
        const appearance = if (item.action == .projects and space != null) project_style.get(a, space.?.id) else null;
        project_style.glyph(c, k, appearance, 16, item.icon, if (hot) k.text else k.muted);
        const style: ui.TextStyle = .{ .size = 14, .line_height = 18, .color = if (hot) k.text else k.text.alpha(0.92) };
        if (item.action == .projects) {
            // Insets, icon, two gaps and the disclosure arrow.
            const room = cardInnerW(a) - 32 - 16 - 16 - 12;
            const label = ui.div(c).row().grow().w(0).clip();
            kit.ellipsisText(c, item.title, style, room);
            label.end();
            if (c.text.width(item.title, style) > room) _ = tip.on(row, k, .{ .text = item.title });
            icons.icon(c, .@"alt-arrow-down", 12, k.muted, 0);
        } else {
            ui.text(c, item.title, style);
            if (item.action == .new or item.action == .search) {
                ui.spacer(c);
                var buf: [48]u8 = undefined;
                const combo = if (item.action == .new) @import("view_palette.zig").comboFor(a, "newSession") else "mod-f";
                ui.text(c, @import("shortcuts.zig").platformBadge(&buf, combo), .{ .size = 11, .line_height = 14, .color = k.muted });
            }
        }
        if (controls.activate(c, row, k, item.title, true, item.active)) switch (item.action) {
            .new => a.newTab(),
            .search => @import("view_sidebar_search.zig").toggle(a),
            .pulls => @import("app_github_repository.zig").browse(a),
            .projects => {
                const menus = @import("view_sidebar_menus.zig");
                if (a.view.filter_menu) menus.close(a) else menus.openProjects(a);
            },
        };
    }
}

fn filterRow(c: *ui.Context, a: *App, k: theme.Colors) void {
    const profile = a.settings.hierarchyProfile();
    const wrap = ui.div(c).column().wFull().pb(if (a.view.search.open) 4 else 0);
    defer wrap.end();
    {
        const row = ui.div(c).row().wFull().px(8).pt(2).pb(4).gap(6).itemsCenter();
        defer row.end();
        projectSelector(c, a, k, profile.shows_multi_axis_filters);
        ui.key(c, "sidebar-search-trigger");
        const searching = a.view.search.open;
        const search = tip.on(ui.div(c).row().size(32, 32).center().rounded(7).control()
            .bg(if (searching) k.selected else .transparent).hover(k.hover), k, .{ .text = tip.withChord(c, "Search sessions", @import("shortcuts.zig").search_sessions), .delay = tip.delayFor(.sidebar) });
        defer search.end();
        if (rectOf(c, search)) |r| {
            // Anchors come from the previous layout. After sliding or
            // resizing, sample the settled position of both header buttons.
            if (a.view.search_anchor == null or a.view.search_anchor.?.x != r.x) c.animationFrame();
            a.view.search_anchor = r;
        }
        icons.icon(c, .magnifer, 16, if (searching) k.accent else k.muted, 0);
        if (controls.activate(c, search, k, "Search sessions", true, searching)) @import("view_sidebar_search.zig").toggle(a);
    }
    if (!profile.shows_multi_axis_filters) return;
    // Session search spans the entire project. Keep the saved range for
    // the regular list, including while the search field is still blank.
    if (@import("view_sidebar_search.zig").filtering(a)) {
        const scope = ui.div(c).row().wFull().h(32).px(16).gap(6).itemsCenter();
        defer scope.end();
        icons.icon(c, .calendar, 13, k.muted, 0);
        ui.text(c, "Searching all dates", .{ .size = 12, .color = k.muted });
        return;
    }
    const LastAct = @import("settings.zig").LastActivity;
    const act = a.settings.lastActivity();
    // The full Last activity menu also offers 3 and 30 days. Reflect either
    // choice here in place of the week, so the current filter is always visible.
    const middle: LastAct = switch (act) {
        .d3, .d30 => act,
        else => .d7,
    };
    const row = ui.div(c).row().wFull().h(32).pl(16).pr(8).itemsCenter();
    defer row.end();
    ui.text(c, "Last active", .{ .size = 11, .color = k.muted });
    ui.spacer(c);
    const choices = [_]LastAct{ .d1, middle, .all };
    const button_width = 36;
    const inset = 2;
    const track = ui.div(c).row().h(32).px(inset).itemsCenter();
    defer track.end();
    // The three ranges share a shallow well. Keep the full 32pt row
    // clickable, including the space above and below the painted track.
    ui.div(c).absolute().offset(-inset, 3).w(button_width * choices.len + 2 * inset).h(26).rounded(7).bg(k.ink(if (k.dark) 0.08 else 0.055)).end();
    for (choices) |option| {
        const label = option.label();
        const selected = act == option;
        ui.key(c, option.key());
        const hit = ui.div(c).size(button_width, 32).center().control();
        defer hit.end();
        if (controls.activate(c, hit, k, c.print("Last active · {s}", .{label}), true, selected) and !selected) {
            a.settings.setText("sidebarLastActivity", option.key());
            a.redraw();
        }
        const segment = ui.div(c).wFull().h(22).center().rounded(5);
        defer segment.end();
        if (selected) {
            _ = segment.bg(if (k.dark) k.wash(0.13) else k.background);
        } else if (hit.hovered()) _ = segment.bg(k.hover);
        ui.text(c, label, .{ .size = 11, .weight = if (selected) .medium else .regular, .tabular = true, .color = if (selected) k.text else k.muted });
    }
}

fn projectSelector(c: *ui.Context, a: *App, k: theme.Colors, show_device: bool) void {
    const menus = @import("view_sidebar_menus.zig");
    const base = ui.div(c).row().grow().w(0).h(32).px(8).gap(6).itemsCenter().rounded(7).clip().control();
    const lh = kit.listenerHover(&a.view.hovers, base.bg(if (a.view.filter_menu) k.selected else .transparent), k.hover);
    const t = lh.div;
    defer t.end();
    const space = a.findSpace(a.view.filter);
    const title = if (space) |sp| sp.name else "All projects";
    if (controls.activate(c, t, k, title, true, a.view.filter_menu)) {
        if (a.view.filter_menu) menus.close(a) else menus.openProjects(a);
    }
    if (rectOf(c, t)) |r| a.view.filter_anchor = r;
    const lit = lh.hovered or a.view.filter_menu;
    const style: ui.TextStyle = .{ .size = 13, .line_height = 17, .weight = .medium, .color = k.text };
    // Outer insets, search + gutter, inner insets, badge, chevron and two gaps.
    const room = @max(0, cardInnerW(a) - 16 - 38 - 16 - 15 - 12 - 12);
    if (space) |sp| {
        const slot = ui.div(c).row().size(15, 15).center();
        badge(c, a, k, sp.id, lit);
        slot.end();
    } else icons.icon(c, .@"folder-with-files", 15, if (lit) k.text else k.muted, 0);
    {
        const box = ui.div(c).row().grow().w(0).gap(6).itemsCenter().clip();
        defer box.end();
        if (show_device and space != null) {
            const sp = space.?;
            const device = a.deviceName(sp.device_id);
            const tag = c.print("@ {s}", .{device});
            const offline = !menus.online(a, sp.device_id, a.nowMs());
            const available = room - 6 - (if (offline) @as(f32, 18) else 0);
            const tag_w = @min(c.text.width(tag, .{ .size = 11 }), available * 0.46);
            kit.ellipsisText(c, title, style, available - tag_w);
            kit.fadeText(c, tag, .{ .size = 11, .color = k.muted }, tag_w);
            if (offline) icons.icon(c, .@"wifi-off", 12, k.warning, 0);
            _ = tip.project(c, t, k, title, device);
        } else kit.ellipsisText(c, title, style, room);
    }
    icons.icon(c, .@"alt-arrow-down", 12, k.muted, 0);
}

const EmptyState = enum { loading, local, first, filtered, archived };

fn emptyState(a: *const App, filtered: bool, archived: bool) ?EmptyState {
    if (filtered) return .filtered;
    if (archived) return .archived;
    if (a.account.scope == .synced and (!a.chats_synced or a.awaiting_chat_snapshot)) return .loading;
    if (!a.chats_synced) return null;
    // A provider login lets Graff run, but doesn't enable workspace sync.
    if (a.account.scope == .local and a.account.codegraff.signed_in and a.account.user == null and !a.account.lost_session) return .local;
    return .first;
}

fn emptySessions(c: *ui.Context, a: *const App, k: theme.Colors, state: EmptyState) void {
    const title: []const u8 = switch (state) {
        .loading => "Loading sessions…",
        .local => "Local sessions only",
        .filtered => "No recent sessions",
        .archived => "No active sessions",
        .first => "No sessions yet",
    };
    const box = ui.div(c).column().wFull().h(empty_height).center().gap(4);
    defer box.end();
    // Two offset sheets, with a single mark for the current list state.
    {
        const mark = ui.div(c).size(54, 48);
        defer mark.end();
        ui.div(c).absolute().offset(4, 0).size(38, 33).rounded(10).bg(k.accent_wash).border(k.accent.alpha(0.24)).borderW(1).end();
        const front = ui.div(c).absolute().offset(12, 7).size(38, 33).rounded(10).center().bg(k.raised).border(k.border).borderW(1);
        defer front.end();
        if (state == .loading) {
            kit.gradientSpinner(c);
        } else {
            icons.icon(c, switch (state) {
                .local => .laptop,
                .filtered => .@"clock-circle",
                .archived => .@"archive-minimalistic",
                else => .@"chat-round-line",
            }, 20, k.accent, 0);
        }
    }
    ui.text(c, title, .{ .size = 14, .line_height = 19, .weight = .semibold, .color = k.text });
    const hint_style: ui.TextStyle = .{ .size = 12, .line_height = 16, .color = k.muted };
    switch (state) {
        .loading => {},
        .local => {
            ui.text(c, "Sign in to sync chats.", hint_style);
            ui.text(c, "Settings → Account", .{ .size = 12, .line_height = 16, .weight = theme.ui_medium_weight, .color = k.text });
        },
        .filtered => {
            const quick = a.settings.uiMode() != .zen and a.settings.hierarchyProfile().shows_multi_axis_filters;
            ui.text(c, if (quick) "Choose All to see older chats." else "Set Last activity to All.", hint_style);
        },
        .archived, .first => ui.text(c, "Send a message to start.", hint_style),
    }
}

const RowLookup = struct {
    // The same list revision owns the keys and records. Borrow both, so
    // sparse hash buckets only need room for pointers to the records.
    spaces: std.StringHashMapUnmanaged(*const workspace.Space) = .empty,
    use_spaces: bool = false,
    sessions: std.StringHashMapUnmanaged(*const workspace.Session) = .empty,
    use_sessions: bool = false,
    has_questions: bool = false,
    chats: std.StringHashMapUnmanaged(usize) = .empty,
    use_chats: bool = false,

    fn init(gpa: std.mem.Allocator, a: *const App) RowLookup {
        var out: RowLookup = .{};
        if (a.spaces.items.len > 4) if (out.spaces.ensureTotalCapacity(gpa, @intCast(a.spaces.items.len))) |_| {
            out.use_spaces = true;
            for (a.spaces.items) |*sp| out.spaces.putAssumeCapacity(sp.id, sp);
        } else |_| {};
        if (a.sessions.items.len > 4) if (out.sessions.ensureTotalCapacity(gpa, @intCast(a.sessions.items.len))) |_| {
            out.use_sessions = true;
        } else |_| {};
        for (a.sessions.items) |*s| {
            if (out.use_sessions) out.sessions.putAssumeCapacity(s.chat_id, s);
            if (s.status == .awaiting_input) out.has_questions = true;
        }
        if (a.chats.items.len > 4 and (a.settings.pins.items.len > 0 or a.settings.sidebar_workflow.snoozed.map.count() > 0)) if (out.chats.ensureTotalCapacity(gpa, @intCast(a.chats.items.len))) |_| {
            out.use_chats = true;
            for (a.chats.items, 0..) |ch, i| out.chats.putAssumeCapacity(ch.id, i);
        } else |_| {};
        return out;
    }

    fn hasSpace(l: *const RowLookup, a: *const App, id: []const u8) bool {
        return if (l.use_spaces) l.spaces.contains(id) else a.findSpace(id) != null;
    }

    fn findSpace(l: *const RowLookup, a: *const App, id: ?[]const u8) ?workspace.Space {
        const want = id orelse return null;
        if (l.use_spaces) return (l.spaces.get(want) orelse return null).*;
        return a.findSpace(want);
    }

    fn sessionOf(l: *const RowLookup, a: *const App, id: []const u8) ?workspace.Session {
        if (l.use_sessions) return (l.sessions.get(id) orelse return null).*;
        return workspace.sessionOf(a.sessions.items, id);
    }

    fn chatIndex(l: *const RowLookup, a: *const App, id: []const u8) ?usize {
        if (l.use_chats) return l.chats.get(id);
        for (a.chats.items, 0..) |ch, i| if (std.mem.eql(u8, ch.id, id)) return i;
        return null;
    }

    fn markOf(l: *const RowLookup, a: *const App, ch: workspace.Chat, now: i64) session_state.State {
        if (@import("app_question.zig").needsInput(a, ch.id)) return .needs_you;
        const session = l.sessionOf(a, ch.id) orelse return .idle;
        return session_state.of(ch, session, a.sessions.outcomes.evidence(ch.id), false, a.optimistic.isStopping(ch.id), now);
    }
};

fn listedWith(a: *const App, chat: workspace.Chat, lk: *const RowLookup, filter_space: ?[]const u8) bool {
    if (chat.parent_chat_id != null) return false;
    if (a.bots.ofChat(chat.id) != null) return false;
    if (chat.space_id) |sid| if (!lk.hasSpace(a, sid)) return false;
    if (filter_space) |f| if (chat.space_id == null or !std.mem.eql(u8, chat.space_id.?, f)) return false;
    return true;
}

/// The rows the lists show: top-level chats in a project that still
/// exists (or none), narrowed by the project filter. (The session search
/// shows its own results in their place: view_sidebar_search.zig.)
pub fn listed(a: *const App, chat: workspace.Chat) bool {
    if (chat.parent_chat_id != null) return false;
    // A bot's standing chat is its row in the Bots group, not a second one here.
    if (a.bots.ofChat(chat.id) != null) return false;
    if (chat.space_id) |sid| if (a.findSpace(sid) == null) return false;
    // A filter on a project that's gone shows them all, as its label does.
    if (a.view.filter) |f| if (a.findSpace(f) != null) if (chat.space_id == null or !std.mem.eql(u8, chat.space_id.?, f)) return false;
    return true;
}

/// The pins this list shows, in pin order: listed and not archived.
pub fn visiblePins(a: *App, gpa: std.mem.Allocator) []const []const u8 {
    return if (a.sidebar_cache.get(a, gpa, Grouping.of(a))) |prep| prep.pins else &.{};
}

fn visiblePinsWith(a: *const App, gpa: std.mem.Allocator, lk: *const RowLookup, now: i64) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    if (a.settings.pins.items.len == 0) return out.items;
    const filter_space: ?[]const u8 = if (a.view.filter) |f| (if (lk.hasSpace(a, f)) f else null) else null;
    const last_activity = a.settings.lastActivity();
    for (a.settings.pins.items) |id| if (lk.chatIndex(a, id)) |i| {
        const ch = a.chats.items[i];
        if (!ch.archived and !a.settings.sidebar_workflow.snoozed.map.contains(id) and listedWith(a, ch, lk, filter_space) and last_activity.matches(ch.timeMs(), now)) try out.append(gpa, ch.id);
    };
    return out.items;
}

fn pinned(pins: []const []const u8, id: []const u8) ?usize {
    for (pins, 0..) |p, i| if (std.mem.eql(u8, p, id)) return i;
    return null;
}

/// A row's slot: its 29 points and the 2 between rows.
pub const row_slot: f32 = 38 + 2;

const Window = struct {
    top: f32,
    bottom: f32,
    y: f32,
    eager: bool = false,
};

// One leaf per omitted run, including its internal gaps only. The parent
// supplies the boundary gaps just as it does for the original rows.
const Rows = struct {
    height: f32 = 0,
    count: usize = 0,

    fn include(self: *Rows, c: *ui.Context, window: *Window, height: f32) bool {
        const visible = window.eager or (window.y + height >= window.top and window.y <= window.bottom);
        window.y += height + 2;
        if (visible) {
            self.flush(c);
        } else {
            self.height += height + 2;
            self.count += 1;
        }
        return visible;
    }

    fn flush(self: *Rows, c: *ui.Context) void {
        if (self.count == 0) return;
        _ = c.leaf(.{ .height = .{ .px = self.height - 2 } }, .none, null);
        self.* = .{};
    }
};

const ChatItem = struct {
    listed: bool = false,
    outside_activity: bool = false,
    pinned: bool = false,
    /// It has a question for you.
    needs: bool = false,
    row_h: f32 = 30,
    /// A row belongs to either a named task or the automatic grouping.
    group_key: []const u8 = "",
    task: bool = false,
    asleep: bool = false,
};

/// The flat list's rows, as indexes into the chats: those with a question
/// for you first, each part in the chats' own order.
fn flatOrder(gpa: std.mem.Allocator, chats: []const workspace.Chat, items: []const ChatItem) ![]const usize {
    var out: std.ArrayList(usize) = .empty;
    for ([_]bool{ true, false }) |needs| {
        for (chats, items, 0..) |ch, it, i| {
            if (it.listed and !ch.archived and !it.pinned and it.needs == needs) try out.append(gpa, i);
        }
    }
    return out.items;
}

fn prepareItems(
    gpa: std.mem.Allocator,
    a: *const App,
    pins: []const []const u8,
    grouped: bool,
    by: Grouping,
    lk: *const RowLookup,
    next_change: *i64,
) ![]const ChatItem {
    const out = try gpa.alloc(ChatItem, a.chats.items.len);
    const filter_space: ?[]const u8 = if (a.view.filter) |f| (if (lk.hasSpace(a, f)) f else null) else null;
    const last_activity = a.settings.lastActivity();
    const activity_window = last_activity.windowMs();
    // In a flat list with no date filter only questions affect order.
    // Visible rows still compute their full status in sessionRowWith.
    const needs_session = grouped or activity_window != null or lk.has_questions;
    const workflow = &a.settings.sidebar_workflow;
    const has_snoozes = workflow.snoozed.map.count() != 0;
    const has_tasks = workflow.groups.map.count() != 0;
    const l = Look.of(a);
    const show_updated = a.settings.get(.sidebar_show_updated);
    const zen = a.settings.uiMode() == .zen;
    var pin_set: std.StringHashMapUnmanaged(void) = .empty;
    if (pins.len > 4) {
        try pin_set.ensureTotalCapacity(gpa, @intCast(pins.len));
        for (pins) |pid| pin_set.putAssumeCapacity(pid, {});
    }
    for (a.chats.items, 0..) |ch, idx| {
        // A subagent's chat, or a bot's standing chat (its row is in the
        // Bots group): not a session row.
        if (ch.parent_chat_id != null or a.bots.ofChat(ch.id) != null) {
            out[idx] = .{};
            continue;
        }
        if (ch.space_id) |sid| if (!lk.hasSpace(a, sid)) {
            out[idx] = .{};
            continue;
        };
        if (filter_space) |f| if (ch.space_id == null or !std.mem.eql(u8, ch.space_id.?, f)) {
            out[idx] = .{};
            continue;
        };
        const row_h = if (zen) @as(f32, 30) else contextHeight(l.label, l.branch and ch.branch != null, show_updated, l.harness or l.icon);
        if (has_snoozes and !ch.archived and workflow.snoozed.map.contains(ch.id)) {
            out[idx] = .{ .asleep = true, .row_h = row_h };
            continue;
        }
        const is_pinned = pins.len != 0 and !ch.archived and (if (pins.len > 4) pin_set.contains(ch.id) else pinned(pins, ch.id) != null);
        const sess = if (needs_session and !ch.archived) lk.sessionOf(a, ch.id) else null;
        const mark = if (sess == null) session_state.State.idle else session_state.of(ch, sess, a.sessions.outcomes.evidence(ch.id), false, a.optimistic.isStopping(ch.id), by.now);
        if (!ch.archived) {
            if (activity_window) |ms| if (ch.timeMs() > 0) {
                deadline(next_change, by.now, (ch.timeMs() +| ms) +| 1);
            };
            // A working run turns stale when it goes quiet; a question never expires.
            if (!is_pinned and (mark == .working or mark == .stopping) and last_activity != .all) {
                deadline(next_change, by.now, (sess.?.updated_ms +| workspace.stale_ms) +| 1);
            }
        }
        if (!ch.archived and !is_pinned and last_activity != .all) {
            if (mark != .working and mark != .stopping and mark != .needs_you and !last_activity.matches(ch.timeMs(), by.now)) {
                out[idx] = .{ .outside_activity = true };
                continue;
            }
        }
        if (has_tasks and !ch.archived and !is_pinned) {
            if (workflow.groups.map.get(ch.id)) |task| {
                out[idx] = .{ .task = true, .group_key = task, .row_h = row_h };
                continue;
            }
        }
        var gkey: []const u8 = "";
        if (grouped and !ch.archived and !is_pinned) {
            gkey = if (mark == .needs_you or mark == .failed)
                "needs"
            else switch (by.org) {
                .by_status => workspace.statusGroup(.idle, ch.timeMs(), by.now, by.offset).key(),
                .by_project => ch.space_id orelse (try std.fmt.allocPrint(gpa, "home:{s}", .{ch.device_id orelse ""})),
                else => ch.device_id orelse "",
            };
        }
        out[idx] = .{ .listed = true, .pinned = is_pinned, .needs = mark == .needs_you, .row_h = row_h, .group_key = gkey };
    }
    return out;
}

fn deadline(next: *i64, now: i64, at: i64) void {
    if (at > now) next.* = @min(next.*, at);
}

const Stamp = struct {
    ptr: usize,
    len: usize,
    revision: u64,

    fn of(items: anytype, revision: u64) Stamp {
        return .{ .ptr = @intFromPtr(items.ptr), .len = items.len, .revision = revision };
    }
};

const Inputs = struct {
    chats: Stamp,
    spaces: Stamp,
    sessions: Stamp,
    bots: Stamp,
    pins: Stamp,
    workflow: Stamp,
    org: settings.Organization,
    activity: settings.LastActivity,
    look: Look,
    zen: bool,
    show_updated: bool,
    offset: i64,
    day: i64,
    positive_clock: bool,

    fn of(a: *const App, by: Grouping) Inputs {
        return .{
            .chats = .of(a.chats.items, a.chats.revision),
            .spaces = .of(a.spaces.items, a.spaces.revision),
            .sessions = .of(a.sessions.items, a.sessions.revision),
            .bots = .of(a.bots.list.items, a.bots.list.revision),
            // Settings replaces the list in its doc arena; it never edits pins in place.
            .pins = .of(a.settings.pins.items, 0),
            .workflow = .of(a.settings.text(wf.key) orelse "", 0),
            .org = by.org,
            .activity = a.settings.lastActivity(),
            .look = Look.of(a),
            .zen = a.settings.uiMode() == .zen,
            .show_updated = a.settings.get(.sidebar_show_updated),
            .offset = by.offset,
            .day = if (by.org == .by_status) @divFloor(by.now + by.offset * std.time.ms_per_s, std.time.ms_per_day) else 0,
            .positive_clock = by.now > 0,
        };
    }
};

const time_minute = std.time.ms_per_min;
const TimeLabel = struct {
    minute: i64 = std.math.minInt(i64),
    age_minute: i64 = -1,
    len: usize = 0,
    buf: [16]u8 = undefined,

    fn get(label: *TimeLabel, now: i64, then: i64) []const u8 {
        const minute = @divFloor(now, time_minute);
        // A row timestamp needn't align with the wall-clock minute.
        const age_minute = @divFloor(@max(now - then, 0), time_minute);
        if (label.minute != minute or label.age_minute != age_minute) {
            label.len = rules.relativeTime(&label.buf, now, then).len;
            label.minute = minute;
            label.age_minute = age_minute;
        }
        return label.buf[0..label.len];
    }
};

const Task = struct {
    name: []const u8,
    members: std.ArrayList(usize) = .empty,
    height: f32 = 0,

    fn add(t: *Task, alloc: std.mem.Allocator, i: usize, h: f32) !void {
        try t.members.append(alloc, i);
        t.height += h + 2;
    }

    fn expanded(t: Task, a: *const App) bool {
        return !(a.settings.sidebar_workflow.collapsed.map.get(t.name) orelse false);
    }
};

const Prepared = struct {
    tasks: []const Task,
    asleep: Task,
    inputs: Inputs,
    filter: ?[]const u8,
    local_device: ?[]const u8,
    sampled: i64,
    next_change: i64,
    lookup: RowLookup,
    titles: TitleIndex,
    pins: []const []const u8,
    items: []const ChatItem,
    groups: ?GroupIndex,
    /// The ungrouped list's rows in order; empty with groups.
    order: []const usize,
    collapse_keys: []const []const u8,
    times: []TimeLabel,
    active: usize,
    filtered: bool,
    regular_height: f32,
    archived_heights: []const f32,
    pin_height: f32,

    fn build(gpa: std.mem.Allocator, a: *const App, by: Grouping, inputs: Inputs) !*Prepared {
        const lk = RowLookup.init(gpa, a);
        const filter = if (a.view.filter) |v| try gpa.dupe(u8, v) else null;
        const device = if (a.device_id) |v| try gpa.dupe(u8, v) else null;
        var next_change: i64 = std.math.maxInt(i64);
        const pins = try visiblePinsWith(a, gpa, &lk, by.now);
        const grouped = by.org != .in_one_list;
        const items = try prepareItems(gpa, a, pins, grouped, by, &lk, &next_change);
        var index = if (grouped) try GroupIndex.build(gpa, a.chats.items, items) else null;
        const collapse_keys = if (index) |*ix| keys: {
            ix.order(by.org, a.device_id);
            const keys = try gpa.alloc([]const u8, ix.groups.items.len);
            for (keys, ix.groups.items) |*key, group| key.* = try std.fmt.allocPrint(gpa, "{s}:{s}", .{ by.prefix(), group.key });
            break :keys keys;
        } else &.{};
        const order: []const usize = if (grouped) &.{} else try flatOrder(gpa, a.chats.items, items);
        const times = try gpa.alloc(TimeLabel, items.len);
        @memset(times, .{});
        var active: usize = 0;
        var filtered = false;
        var regular_height: f32 = 0;
        var archived_heights: std.ArrayList(f32) = .empty;
        try archived_heights.append(gpa, 0);
        const titles = try TitleIndex.build(gpa, a.chats.items);
        var tasks: std.StringArrayHashMapUnmanaged(Task) = .empty;
        var asleep = Task{ .name = "Snoozed" };
        for (a.chats.items, items, 0..) |ch, item, i| {
            if (item.asleep) try asleep.add(gpa, i, item.row_h);
            if (item.task) {
                const name = item.group_key;
                const entry = try tasks.getOrPut(gpa, name);
                if (!entry.found_existing) entry.value_ptr.* = .{ .name = name };
                try entry.value_ptr.add(gpa, i, item.row_h);
            }
            if (!item.listed) {
                filtered = filtered or item.outside_activity;
                continue;
            }
            if (ch.archived) {
                try archived_heights.append(gpa, archived_heights.items[archived_heights.items.len - 1] + item.row_h + 2);
            } else if (!item.pinned) {
                active += 1;
                regular_height += item.row_h + 2;
            }
        }
        var pin_height: f32 = 0;
        for (pins) |id| if (lk.chatIndex(a, id)) |i| {
            pin_height += items[i].row_h + 2;
        };
        const prep = try gpa.create(Prepared);
        prep.* = .{
            .inputs = inputs,
            .tasks = tasks.values(),
            .asleep = asleep,
            .filter = filter,
            .local_device = device,
            .sampled = by.now,
            .next_change = next_change,
            .lookup = lk,
            .titles = titles,
            .pins = pins,
            .items = items,
            .groups = index,
            .order = order,
            .collapse_keys = collapse_keys,
            .times = times,
            .active = active,
            .filtered = filtered,
            .regular_height = regular_height,
            .archived_heights = archived_heights.items,
            .pin_height = pin_height,
        };
        return prep;
    }

    fn rowTime(p: *Prepared, frame: std.mem.Allocator, i: usize, now: i64, then: i64) []const u8 {
        // Layout/paint borrows this frame's copy, even if navigation or a
        // later build updates the cached label before the node is painted.
        return frame.dupe(u8, p.times[i].get(now, then)) catch "";
    }
};

fn sameId(x: ?[]const u8, y: ?[]const u8) bool {
    return if (x) |id| std.mem.eql(u8, id, y orelse return false) else y == null;
}

pub const Cache = struct {
    arena: ?std.heap.ArenaAllocator = null,
    prepared: ?*Prepared = null,
    snoozed_open: bool = false,
    retry_wake: i64 = 0,
    /// What had the keys when the list was last drawn, so a new holder is
    /// scrolled into view once.
    focus: u64 = 0,
    /// The row the keys are in: itself, then the buttons it showed.
    keyed: [4]u64 = @splat(0),

    pub fn deinit(self: *Cache) void {
        if (self.arena) |*arena| arena.deinit();
        self.* = .{};
    }

    fn get(self: *Cache, a: *App, frame: std.mem.Allocator, by: Grouping) ?*Prepared {
        const inputs = Inputs.of(a, by);
        if (self.prepared) |p| {
            if (std.meta.eql(p.inputs, inputs) and by.now >= p.sampled and by.now < p.next_change and
                sameId(p.filter, a.view.filter) and sameId(p.local_device, a.device_id)) return p;
        }
        var arena: std.heap.ArenaAllocator = .init(a.gpa);
        if (Prepared.build(arena.allocator(), a, by, inputs)) |p| {
            // Earlier nodes (or pin navigation) can still borrow this snapshot.
            if (self.arena == null or retired: {
                a.retired_arenas.append(a.gpa, self.arena.?) catch break :retired false;
                break :retired true;
            }) {
                self.arena = arena;
                self.prepared = p;
                return p;
            }
        } else |_| {}
        arena.deinit();
        return Prepared.build(frame, a, by, inputs) catch null;
    }
};

const group_top = 10;
const group_header = 32;
const group_inset = 4;

const ListStats = struct {
    placeholder: ?EmptyState,
    total_height: f32,
    active: usize,
    archived: usize,
    regular_full_h: f32,
    archived_full_h: f32,
};

// Disclosure choices are live; membership and full extents are cached.
fn measureList(_: *ui.Context, a: *const App, p: *const Prepared) ListStats {
    var height: f32 = 4;
    const grouped = p.groups != null;
    if (p.pins.len > 0) {
        height += 30;
        if (a.view.pinned_open) height += 6 + p.pin_height;
        if (!grouped) height += 12;
    }
    for (p.tasks) |task| {
        height += 30;
        if (task.expanded(a)) height += task.height;
    }
    if (p.asleep.members.items.len > 0) {
        height += 30;
        if (a.sidebar_cache.snoozed_open) height += p.asleep.height;
    }
    if (p.groups) |index| {
        for (index.groups.items, p.collapse_keys) |g, collapse| {
            const open = a.view.groupOpen(collapse, true);
            height += group_top + group_header + (if (open) group_inset + g.height else 2);
        }
    } else if (a.view.sessions_open) height += p.regular_height;
    const archived = p.archived_heights.len - 1;
    const archived_full_h = p.archived_heights[@min(archived, a.view.archived_limit)];
    const show_more_h: f32 = if (archived > a.view.archived_limit) (if (a.settings.get(.sidebar_compact)) @as(f32, 29) else 36) + 2 else 0;
    const placeholder = if (p.active == 0 and p.pins.len == 0 and p.tasks.len == 0 and p.asleep.members.items.len == 0) emptyState(a, p.filtered, archived > 0) else null;
    if (placeholder != null) height += empty_height + 2;
    if (!grouped and p.active > 0) height += 30 + (if (a.view.sessions_open) @as(f32, 2) else 0);
    const zen = a.settings.uiMode() == .zen;
    const arch_open = if (zen) a.view.zen_archived_open else a.view.archived_open;
    if ((!zen or arch_open) and archived > 0 and a.settings.get(.sidebar_show_archived)) {
        height += 6 + 30;
        if (arch_open) height += 2 + archived_full_h + show_more_h;
    }
    return .{
        .placeholder = placeholder,
        .total_height = height + 6,
        .active = p.active,
        .archived = archived,
        .regular_full_h = @max(0, p.regular_height - 2),
        .archived_full_h = @max(0, archived_full_h - 2) + show_more_h,
    };
}

/// Equal-work indexed Zen preparation pass for sidebar performance benchmarks.
pub fn zenIndexPass(a: *const App, gpa: std.mem.Allocator) struct { listed: usize, archived: usize, active_marks: usize } {
    const lk = RowLookup.init(gpa, a);
    const now = a.nowMs();
    const pins = visiblePinsWith(a, gpa, &lk, now) catch return .{ .listed = 0, .archived = 0, .active_marks = 0 };
    var next_change: i64 = std.math.maxInt(i64);
    const items = prepareItems(gpa, a, pins, false, .{ .org = .in_one_list, .now = now }, &lk, &next_change) catch return .{ .listed = 0, .archived = 0, .active_marks = 0 };
    var listed_n: usize = 0;
    var archived_n: usize = 0;
    var marks_n: usize = 0;
    for (a.chats.items, items) |ch, it| if (it.listed) {
        listed_n += 1;
        if (ch.archived) {
            archived_n += 1;
        } else if (marks_n < 32) {
            if (lk.markOf(a, ch, now) != .idle) marks_n += 1;
        }
    };
    return .{ .listed = listed_n, .archived = archived_n, .active_marks = marks_n };
}

/// A row the keyboard moved to comes into view, clear of the list's fade.
fn revealFocus(c: *ui.Context, a: *App, scroll: u32) void {
    const cache = &a.sidebar_cache;
    if (c.focus == cache.focus) return;
    cache.focus = c.focus;
    if (c.focus == 0 or !c.keyboard_modality) return;
    for (c.nodes.items[scroll + 1 ..]) |*node| {
        if (node.id == c.focus) break;
    } else return;
    const list_id = c.node(scroll).id;
    const box = c.rects.get(list_id) orelse return;
    const r = c.rects.get(c.focus) orelse return;
    const margin = 20;
    const now = c.scroll.get(list_id) orelse 0;
    const above = box.y + margin - r.y;
    const below = r.y + r.h + margin - box.y - box.h;
    const to = @max(0, if (above > 0) now - above else if (below > 0) now + below else now);
    if (to == now) return;
    c.scroll.put(c.gpa, list_id, to) catch return;
    c.changed = true;
}

fn lists(c: *ui.Context, a: *App, k: theme.Colors) usize {
    ui.scroll(c, .{ .grow = 1, .width = .fill, .padding = .{ .left = 8, .right = 8, .top = 4, .bottom = 8 }, .gap = 2, .scroll_bar_idle = 3, .scroll_edge_fade = 16 });
    defer ui.end(c);
    const scroll = c.stack.items[c.stack.items.len - 1];
    defer revealFocus(c, a, scroll);
    // Read the current offset on every rebuild: wheel input can change it
    // between builds before layout. A window-height bound also covers the
    // first layout and a resize without relying on stale viewport rectangles.
    const offset = c.scroll.get(c.node(scroll).id) orelse 0;
    const overscan: f32 = if (a.view.sidebar_tween != null) 0 else 128;
    var window: Window = .{ .top = @max(0, offset - overscan), .bottom = offset + c.size.h + overscan, .y = 4 };
    const drag = @import("view_drag.zig");
    const moving = drag.moving(a);
    window.eager = moving != null;
    const target = drag.sidebarTarget(a);
    const by = Grouping.of(a);
    const prep = a.sidebar_cache.get(a, c.alloc(), by) orelse return 0;
    const pins = prep.pins;
    const grouped = prep.groups != null;
    const items = prep.items;
    const stats = measureList(c, a, prep);
    a.view.cached_archived_count = stats.archived;
    if (!window.eager) {
        const bounded = @min(offset, @max(0, stats.total_height - c.size.h));
        window.top = @max(0, bounded - overscan);
        window.bottom = bounded + c.size.h + overscan;
    }
    const source_pin = if (moving) |id| pinned(pins, id) else null;
    const active = stats.active;
    const archived = stats.archived;
    const regular_full_h = stats.regular_full_h;
    const archived_full_h = stats.archived_full_h;
    // Pinned, while there are pins or a session is being dragged.
    if (pins.len > 0 or moving != null) {
        a.view.pin_header = rectOf(c, sectionAt(c, k, "Pinned", pins.len, &a.view.pinned_open));
        const pin_disc = trackDisclosure(c, a, "pinned", a.view.pinned_open);
        window.y += 30;
        if (pin_disc.visible(a.view.pinned_open)) {
            window.y += 2;
            const pin_full_h: f32 = (if (pins.len > 0) @as(f32, 4) else 6) + prep.pin_height;
            const animating = pin_disc.animating and moving == null;
            const clip_box = if (animating)
                ui.div(c).column().wFull().h(pin_full_h * pin_disc.reveal).clip().opacity(@import("motion_rules.zig").disclosureOpacity(pin_disc.reveal))
            else
                null;
            defer if (clip_box) |cb| cb.end();
            var rows: Rows = .{};
            var body = ui.div(c).column().wFull().pt(2).pb(4).gap(2);
            if (animating) body = body.offset(0, -3 * (1 - pin_disc.reveal));
            defer body.end();
            a.view.pin_rows = if (a.view.pinned_open) rectOf(c, body) else null;
            const gap_at: ?usize = if (target) |t| switch (t) {
                .pinned => |i| if (source_pin == null) i else null,
                .regular => null,
            } else null;
            for (pins, 0..) |id, ix| {
                const i = prep.lookup.chatIndex(a, id) orelse continue;
                const ch = a.chats.items[i];
                // Rows give way: toward the held row's place among them, or
                // apart for one coming from Sessions.
                var dy: f32 = 0;
                if (source_pin) |from| {
                    if (target) |t| if (t == .pinned) {
                        dy = @as(f32, @floatFromInt(@import("pins.zig").slideOffset(ix, from, @min(t.pinned, pins.len - 1)))) * row_slot;
                    };
                    if (target != null and target.? == .regular and ix > from) dy = -row_slot;
                } else if (gap_at) |g| {
                    if (ix >= g) dy = row_slot;
                }
                const held = source_pin != null and source_pin.? == ix;
                if (rows.include(c, &window, items[i].row_h)) slotRow(c, a, k, ch, dy, held, prep, i, by.now);
            }
            rows.flush(c);
            window.y += 4;
            // Room for the row coming in.
            if (gap_at != null) _ = c.leaf(.{ .height = .{ .px = row_slot - 2 } }, .none, null);
            if (pins.len == 0 and gap_at == null) _ = c.leaf(.{ .height = .{ .px = 0 } }, .none, null);
        } else a.view.pin_rows = null;
        // Groups bring their own 12 above them.
        if (!grouped) {
            _ = c.leaf(.{ .height = .{ .px = 12 - 2 } }, .none, null);
            window.y += 12;
        }
    } else {
        a.view.pin_header = null;
        a.view.pin_rows = null;
    }
    for (prep.tasks) |task| taskSection(c, a, k, prep, task, false, by.now, &window);
    // A drag still needs a real Sessions disclosure as its drop target.
    if (active == 0 and moving == null) {
        a.view.sessions_header = null;
        a.view.session_rows = null;
        if (stats.placeholder) |state| {
            emptySessions(c, a, k, state);
            window.y += empty_height + 2;
        }
    } else if (grouped) {
        groups(c, a, k, prep, by, moving, &window);
    } else regular: {
        const sess_title = if (a.settings.uiMode() == .zen) "Activity" else "Sessions";
        a.view.sessions_header = rectOf(c, sectionAt(c, k, sess_title, active, &a.view.sessions_open));
        const sess_disc = trackDisclosure(c, a, "sessions", a.view.sessions_open);
        window.y += 30;
        if (!sess_disc.visible(a.view.sessions_open)) {
            a.view.session_rows = null;
            break :regular;
        }
        // SIDEBAR_DISCLOSURE_BODY_INSET: 4 under the header, the list's 2 twice.
        _ = c.leaf(.{ .height = .{ .px = 0 } }, .none, null);
        const animating = sess_disc.animating and moving == null;
        const clip_box = if (animating)
            ui.div(c).column().wFull().h(regular_full_h * sess_disc.reveal).clip().opacity(@import("motion_rules.zig").disclosureOpacity(sess_disc.reveal))
        else
            null;
        defer if (clip_box) |cb| cb.end();
        var body = ui.div(c).column().wFull().gap(2);
        if (animating) body = body.offset(0, -3 * (1 - sess_disc.reveal));
        defer body.end();
        a.view.session_rows = if (a.view.sessions_open) rectOf(c, body) else null;
        window.y += 2;
        var rows: Rows = .{};
        const unpinning = source_pin != null and target != null and target.? == .regular;
        for (prep.order) |i| {
            const ch = a.chats.items[i];
            const held = moving != null and std.mem.eql(u8, moving.?, ch.id);
            // Dragged to the pins, a session's row leaves the list.
            if (held and target != null and target.? == .pinned) continue;
            if (rows.include(c, &window, items[i].row_h)) slotRow(c, a, k, ch, 0, held, prep, i, by.now);
        }
        rows.flush(c);
        if (active == 0) window.y += 48 + 2;
        if (unpinning) _ = c.leaf(.{ .height = .{ .px = row_slot - 2 } }, .none, null);
        if (active == 0 and moving != null) {
            // While a session is dragged, an empty list takes it back.
            const e = ui.div(c).row().wFull().h(48).px(10).itemsCenter();
            defer e.end();
            ui.text(c, "Drop here to unpin", .{ .size = 12, .line_height = 12 * 1.618, .color = k.muted });
        }
    }
    if (prep.asleep.members.items.len > 0) taskSection(c, a, k, prep, prep.asleep, true, by.now, &window);
    // Show › Archived off, or Zen keeps Archived pinned to the bottom until opened.
    const zen = a.settings.uiMode() == .zen;
    const arch_flag = if (zen) &a.view.zen_archived_open else &a.view.archived_open;
    if (archived == 0 or !a.settings.get(.sidebar_show_archived) or (zen and !arch_flag.*)) return archived;
    // 6 under the list above: its 4, and the gap.
    _ = c.leaf(.{ .height = .{ .px = 4 } }, .none, null);
    window.y += 6 + 30;
    _ = sectionAt(c, k, "Archived", archived, arch_flag);
    const arch_disc = trackDisclosure(c, a, "archived", arch_flag.*);
    if (arch_disc.visible(arch_flag.*)) {
        // SIDEBAR_DISCLOSURE_BODY_INSET: 4 under the header, the list's 2 twice.
        _ = c.leaf(.{ .height = .{ .px = 0 } }, .none, null);
        const animating = arch_disc.animating and moving == null;
        const clip_box = if (animating)
            ui.div(c).column().wFull().h(archived_full_h * arch_disc.reveal).clip().opacity(@import("motion_rules.zig").disclosureOpacity(arch_disc.reveal))
        else
            null;
        defer if (clip_box) |cb| cb.end();
        const body = if (animating)
            ui.div(c).column().wFull().gap(2).offset(0, -3 * (1 - arch_disc.reveal))
        else
            null;
        defer if (body) |b| b.end();
        window.y += 2;
        var rows: Rows = .{};
        var shown: usize = 0;
        for (a.chats.items, items, 0..) |ch, it, i| if (it.listed and ch.archived) {
            if (shown == a.view.archived_limit) break;
            if (rows.include(c, &window, it.row_h)) sessionRowWith(c, a, k, ch, prep, i, by.now);
            shown += 1;
        };
        rows.flush(c);
        if (archived > shown) {
            // A row's height (36, or a compact row's 29), 2 under the last
            // row; 25 more at a time.
            const more = ui.div(c).row().wFull().h(if (a.settings.get(.sidebar_compact)) 29 else 36).px(8).gap(10).itemsCenter().rounded(6).hover(k.hover);
            defer more.end();
            if (more.clicked()) a.view.archived_limit += 25;
            const color = if (more.hovered()) k.text else k.muted.alpha(0.55);
            icons.icon(c, .plus, 14, color, 0);
            ui.text(c, c.print("Show {d} more", .{@min(archived - shown, 25)}), .{ .size = 13, .line_height = 13 * 1.618, .color = color });
        }
    }
    return archived;
}

/// By status, by project or by device (`sidebar_organization`): a
/// disclosure for each, in the order their newest sessions come; this
/// device's first, and "Needs you" above "Today" above "Earlier".
fn groups(c: *ui.Context, a: *App, k: theme.Colors, prep: *Prepared, by: Grouping, moving: ?[]const u8, window: *Window) void {
    const by_project = by.org == .by_project;
    const index = prep.groups.?;
    a.view.sessions_header = null;
    a.view.session_rows = null;
    var omitted: Rows = .{};
    for (index.groups.items, prep.collapse_keys) |group, collapse| {
        const key = group.key;
        const count = group.count;
        const height = group.height;
        var open = a.view.groupOpen(collapse, true);
        const extent: f32 = group_top + group_header + (if (open) group_inset + @max(0, height - 2) else @as(f32, 0));
        const start = window.y;
        if (!omitted.include(c, window, extent)) continue;
        ui.key(c, c.print("group-{s}", .{key}));
        // Keep the existing group/body hierarchy and ID-based keys.
        const box = ui.div(c).column().wFull().pt(group_top);
        defer box.end();
        const label = if (std.mem.eql(u8, key, "needs"))
            "Needs you"
        else if (by.org == .by_status)
            workspace.StatusGroup.fromKey(key).?.label()
        else if (by_project)
            (if (std.mem.startsWith(u8, key, "home:")) rules.home_folder else if (prep.lookup.findSpace(a, key)) |sp| sp.name else "?")
        else
            a.deviceName(key);
        {
            const h = ui.div(c).row().wFull().h(group_header).px(8).itemsCenter().rounded(7).hover(k.hover.alpha(0.4)).control();
            defer h.end();
            const needs = std.mem.eql(u8, key, "needs");
            const can_create = by_project and !std.mem.startsWith(u8, key, "home:") and !needs;
            const glyph: icons.Name = if (needs) .bell else if (by_project) .folder else if (by.org == .by_device) .monitor else .calendar;
            project_style.glyph(c, k, if (can_create) project_style.get(a, key) else null, 14, glyph, if (needs) k.accent else k.muted);
            ui.div(c).w(6).end();
            // Keep the name still when the pointer reveals the project action.
            const room = cardInnerW(a) - 16 - 16 - 20 - 12 - (if (can_create) @as(f32, 32) else 4);
            const caption = if (open) label else c.print("{s} ({d})", .{ label, count });
            const style: ui.TextStyle = .{ .size = 12, .line_height = 16, .weight = .medium, .tabular = true, .color = k.muted };
            kit.ellipsisText(c, caption, style, room);
            if (c.text.width(caption, style) > room) _ = tip.on(h, k, .{ .text = caption });
            ui.spacer(c);
            var create = false;
            if (can_create) {
                ui.key(c, "project-group-new-session");
                const action = "New session in this project";
                const add = tip.on(ui.div(c).size(32, 32).center().rounded(7).hover(k.hover).control(), k, .{ .text = action, .delay = tip.delayFor(.sidebar) });
                defer add.end();
                create = controls.activate(c, add, k, action, true, false);
                if (h.hovered() or c.focus == c.node(add.index).id) icons.icon(c, .plus, 15, k.text, 0);
            }
            icons.icon(c, if (open) .@"alt-arrow-down" else .@"alt-arrow-right", 12, k.muted, 0);
            if (create) {
                a.newWorkspaceSession();
                a.select(null, key);
                a.new_no_project = false;
            } else if (controls.activate(c, h, k, label, true, open)) {
                a.view.toggleGroup(a.gpa, collapse, true);
                open = a.view.groupOpen(collapse, true);
            }
        }
        const grp_disc = trackDisclosure(c, a, collapse, open);
        if (!grp_disc.visible(open)) continue;
        const full_grp_h = group_inset + @max(0, height - 2);
        const grp_anim = grp_disc.animating and moving == null;
        const clip_box = if (grp_anim)
            ui.div(c).column().wFull().h(full_grp_h * grp_disc.reveal).clip().opacity(@import("motion_rules.zig").disclosureOpacity(grp_disc.reveal))
        else
            null;
        defer if (clip_box) |cb| cb.end();
        var body = ui.div(c).column().wFull().pt(group_inset).gap(2);
        if (grp_anim) body = body.offset(0, -3 * (1 - grp_disc.reveal));
        defer body.end();
        var inside = window.*;
        inside.y = start + group_top + group_header + group_inset;
        var rows: Rows = .{};
        var member: ?usize = group.first;
        while (member) |i| : (member = index.next[i]) {
            const ch = a.chats.items[i];
            const held = moving != null and std.mem.eql(u8, moving.?, ch.id);
            if (rows.include(c, &inside, prep.items[i].row_h)) slotRow(c, a, k, ch, 0, held, prep, i, by.now);
        }
        rows.flush(c);
    }
    omitted.flush(c);
}

/// Active sessions in the exact order the sidebar renders them (Pinned, then
/// grouped or regular non-archived sessions). Used by Jump to session 1..9
/// and Next/Previous session when fewer than two tabs are open.
pub fn visibleSessionIds(c: *ui.Context, a: *App) []const []const u8 {
    const gpa = c.alloc();
    var out: std.ArrayList([]const u8) = .empty;
    const by = Grouping.of(a);
    const prep = a.sidebar_cache.get(a, gpa, by) orelse return &.{};
    if (a.view.pinned_open) out.appendSlice(gpa, prep.pins) catch {};
    for (prep.tasks) |task| {
        if (task.expanded(a)) for (task.members.items) |i| {
            out.append(gpa, a.chats.items[i].id) catch {};
        };
    }
    if (prep.groups) |index| {
        for (index.groups.items, prep.collapse_keys) |group, collapse| {
            if (!a.view.groupOpen(collapse, true)) continue;
            var member: ?usize = group.first;
            while (member) |i| : (member = index.next[i]) out.append(gpa, a.chats.items[i].id) catch {};
        }
    } else if (a.view.sessions_open) {
        for (prep.order) |i| out.append(gpa, a.chats.items[i].id) catch {};
    }
    return out.items;
}

/// Every session in the order the sidebar shows them, pins first, whether
/// or not its group is collapsed or its project filtered out: a question
/// waits whatever the list shows. Archived sessions are left out.
fn displayOrder(c: *ui.Context, a: *App) []const []const u8 {
    const gpa = c.alloc();
    var out: std.ArrayList([]const u8) = .empty;
    const filter = a.view.filter;
    a.view.filter = null;
    defer a.view.filter = filter;
    const by = Grouping.of(a);
    // The cached list keeps the filter the sidebar is drawn with.
    const prep = (if (filter == null) a.sidebar_cache.get(a, gpa, by) else Prepared.build(gpa, a, by, Inputs.of(a, by)) catch null) orelse return &.{};
    out.appendSlice(gpa, prep.pins) catch {};
    for (prep.tasks) |task| {
        for (task.members.items) |i| out.append(gpa, a.chats.items[i].id) catch {};
    }
    if (prep.groups) |index| {
        for (index.groups.items) |group| {
            var member: ?usize = group.first;
            while (member) |i| : (member = index.next[i]) out.append(gpa, a.chats.items[i].id) catch {};
        }
    } else for (prep.order) |i| out.append(gpa, a.chats.items[i].id) catch {};
    return out.items;
}

/// Step through all projects in chat order, not tab order or the sidebar's
/// attention groups: asking a question shouldn't move a run in the cycle.
pub fn adjacentActiveChat(c: *ui.Context, a: *const App, forward: bool) ?[]const u8 {
    const n = a.chats.items.len;
    if (n == 0) return null;
    const lk = RowLookup.init(c.alloc(), a);
    const current = if (a.selected) |id| lk.chatIndex(a, id) else null;
    var i = current orelse if (forward) n - 1 else 0;
    const span = if (current != null) n - 1 else n;
    const now = a.nowMs();
    for (0..span) |_| {
        i = if (forward) (i + 1) % n else (i + n - 1) % n;
        const chat = a.chats.items[i];
        if (chat.archived or a.settings.sidebar_workflow.snoozed.map.contains(chat.id) or !listedWith(a, chat, &lk, null)) continue;
        const state = lk.markOf(a, chat, now);
        if (state == .working or state == .needs_you) return chat.id;
    }
    return null;
}

/// ⇧⌘J: open the next session after the open one, in the sidebar's order
/// and wrapping, that needs you (session_state.nextNeedingYou). False
/// when no other listed session does.
pub fn goNextNeedingYou(c: *ui.Context, a: *App) bool {
    const ids = displayOrder(c, a);
    const states = c.alloc().alloc(session_state.State, ids.len) catch return false;
    var current: ?usize = null;
    for (ids, states, 0..) |id, *s, i| {
        s.* = status_view.ofId(a, id);
        if (a.selected) |sel| if (std.mem.eql(u8, sel, id)) {
            current = i;
        };
    }
    const next = session_state.nextNeedingYou(states, current) orelse return false;
    a.openChatInTab(ids[next]);
    return true;
}

/// How the lists group this frame: the organization, and for "By status"
/// the clock and the local zone it reads "Today" by.
const Grouping = struct {
    org: @import("settings.zig").Organization,
    now: i64 = 0,
    offset: i64 = 0,

    fn of(a: *const App) Grouping {
        const profile = a.settings.hierarchyProfile();
        const org = if (profile.flat_session_list) .in_one_list else a.settings.organization();
        const now = a.nowMs();
        if (org != .by_status) return .{ .org = org, .now = now };
        return .{ .org = org, .now = now, .offset = workspace.utcOffsetSeconds(now) };
    }

    /// The collapse key's prefix, as GPUI saves it.
    fn prefix(g: Grouping) []const u8 {
        return switch (g.org) {
            .by_status => "status",
            .by_project => "project",
            .by_device => "device",
            .in_one_list => "list",
        };
    }
};

/// A row, moved `dy` while rows give way; the held one keeps its place
/// empty, drawn instead under the pointer.
fn slotRow(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, dy: f32, held: bool, prep: *Prepared, i: usize, now: i64) void {
    ui.key(c, c.print("slot-{s}", .{ch.id}));
    var w = ui.div(c).column().wFull().offset(0, dy);
    if (held) w = w.opacity(0);
    defer w.end();
    sessionRowWith(c, a, k, ch, prep, i, now);
}

fn rectOf(c: *ui.Context, d: ui.Div) ?ui.Rect {
    return c.rects.get(c.node(d.index).id);
}

const disclosure_duration: f64 = 0.18;

const DisclosureState = struct {
    reveal: f32,
    animating: bool,

    fn visible(d: DisclosureState, open: bool) bool {
        return open or d.reveal > 0.005;
    }
};

fn trackDisclosure(c: *ui.Context, a: *App, key: []const u8, open: bool) DisclosureState {
    const target: f32 = if (open) 1 else 0;
    if (a.view.disclosures.getPtr(key)) |tw| {
        if (@abs(tw.to - target) > 0.001) {
            const cur = tw.sample(c.time, c.reduced_motion);
            tw.* = .{ .from = cur, .to = target, .start = c.time, .duration = disclosure_duration };
        }
        const anim = tw.animating(c.time, c.reduced_motion);
        if (anim) c.animationFrame();
        return .{ .reveal = tw.sample(c.time, c.reduced_motion), .animating = anim };
    }
    if (a.gpa.dupe(u8, key)) |owned| {
        a.view.disclosures.put(a.gpa, owned, .{
            .from = target,
            .to = target,
            .start = c.time - 1.0,
            .duration = disclosure_duration,
        }) catch a.gpa.free(owned);
    } else |_| {}
    return .{ .reveal = target, .animating = false };
}

/// `section` that hands back its header, for its place as a drop target.
fn sectionAt(c: *ui.Context, k: theme.Colors, label: []const u8, count: usize, open: *bool) ui.Div {
    ui.key(c, label);
    const h = ui.div(c).row().wFull().h(28).px(8).gap(6).itemsCenter().rounded(7).hover(k.hover.alpha(0.4)).control();
    defer h.end();
    if (controls.activate(c, h, k, label, true, open.*)) open.* = !open.*;
    ui.text(c, if (open.*) label else c.print("{s} ({d})", .{ label, count }), .{ .size = 12, .weight = .medium, .tabular = true, .color = k.muted });
    ui.spacer(c);
    icons.icon(c, if (open.*) .@"alt-arrow-down" else .@"alt-arrow-right", 12, k.muted, 0);
    return h;
}

/// What the ⋯ menu's Show and Compact ask of every row.
const Look = struct {
    compact: bool,
    harness: bool,
    icon: bool,
    label: bool,
    branch: bool,

    fn of(a: *const App) Look {
        const s = &a.settings;
        const tech = s.hierarchyProfile().shows_row_tech_badges;
        return .{
            .compact = s.get(.sidebar_compact),
            .harness = s.get(.sidebar_show_harness),
            .icon = s.get(.sidebar_show_project_icon),
            .label = tech and s.get(.sidebar_show_project_label),
            .branch = tech and s.get(.sidebar_show_branch),
        };
    }
};

/// Desktop reserves a 38pt slot when context is enabled, even though its
/// compact renderer keeps the marks, title and timestamp on one line.
pub fn rowHeight(a: *const App, ch: workspace.Chat) f32 {
    if (a.settings.uiMode() == .zen) return 30;
    const l = Look.of(a);
    return contextHeight(l.label, l.branch and ch.branch != null, a.settings.get(.sidebar_show_updated), l.harness or l.icon);
}

pub fn contextHeight(project: bool, branch: bool, updated: bool, identity: bool) f32 {
    return if (project or branch or updated or identity) 38 else 30;
}

pub fn rowPreview(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat) void {
    const l = Look.of(a);
    const compact = l.compact or a.settings.uiMode() == .zen;
    const r = ui.div(c).column().wFull().h(rowHeight(a, ch)).px(8).py(if (compact) 2 else 6).gap(2).justifyCenter();
    defer r.end();
    if (!compact) return expandedLines(c, a, k, ch, l, false, false);
    _ = chatLine(c, a, k, ch, .{ .space = a.findSpace(ch.space_id), .mark = rowMark(a, ch) });
}

/// The harness's mark and the optional project monogram.
fn marksWith(c: *ui.Context, a: *const App, k: theme.Colors, ch: workspace.Chat, l: Look, lit: bool, space: ?workspace.Space, size: f32) void {
    const muted = ch.archived and !lit;
    if (l.harness) {
        const mark = icons.harnessMark(ch.harness orelse "graff");
        const color = if (lit) mark.brand orelse k.accent else k.muted;
        const slot = ui.div(c).size(size, size).center();
        defer slot.end();
        _ = tip.on(slot, k, .{ .text = @import("app_agent.zig").harnessName(a, ch.harness orelse "graff"), .delay = tip.delayFor(.sidebar) });
        icons.icon(c, mark.name, size, if (muted) color.alpha(0.5) else color, 0);
    }
    if (l.icon) {
        // `project_icon_frame`: the project and its device on hover.
        const b = tip.project(c, ui.div(c).row().opacity(if (muted) 0.4 else 1), k, if (space) |sp| sp.name else "Home", a.deviceName(ch.device_id));
        defer b.end();
        badgeWith(c, a, k, space, lit);
    }
}

/// On another device: the compact row's corner says so.
fn remote(a: *const App, ch: workspace.Chat) bool {
    const mine = a.device_id orelse return false;
    const dev = ch.device_id orelse return false;
    return !std.mem.eql(u8, mine, dev);
}

/// "project @ device" (`sidebar_chat_data`): its folder for no project, and no
/// device when it isn't known.
fn folderLabelWith(c: *ui.Context, a: *const App, ch: workspace.Chat, space: ?workspace.Space) []const u8 {
    const project = if (space) |s| s.name else if (ch.space_id == null) rules.projectLabel(ch.cwd) else "?";
    const dev = ch.device_id orelse return project;
    if (a.device_id) |local| if (std.mem.eql(u8, local, dev)) return project;
    for (a.devices.items) |d| if (std.mem.eql(u8, d.id, dev)) return c.print("{s} @ {s}", .{ project, d.name });
    return project;
}

/// The expanded row's lines: "project @ device" with the status or time,
/// the marks and title, then the branch.
fn expandedLines(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, l: Look, lit: bool, hovered: bool) void {
    expandedLinesWith(c, a, k, ch, l, lit, hovered, rowMark(a, ch), a.findSpace(ch.space_id), null);
}

fn expandedLinesWith(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, l: Look, lit: bool, hovered: bool, mark_state: session_state.State, space: ?workspace.Space, time: ?[]const u8) void {
    const inner = cardInnerW(a) - 16 - 16;
    const subline = sublineInk(k, lit);
    var archive = false;
    if (l.label) {
        const line = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer line.end();
        const corner_w = cornerWidthWith(c, a, ch, hovered, mark_state, time);
        {
            const t = ui.div(c).row().grow().w(0).clip();
            defer t.end();
            kit.fadeText(c, folderLabelWith(c, a, ch, space), .{ .size = 11, .line_height = 14, .color = subline }, inner - 8 - corner_w);
        }
        archive = cornerWith(c, a, k, ch, hovered, subline, mark_state, time);
    }
    {
        const line = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer line.end();
        marksWith(c, a, k, ch, l, lit, space, 13);
        const marks_w = (if (l.harness) @as(f32, 21) else 0) + (if (l.icon) @as(f32, 21) else 0);
        const corner_w = if (l.label) 0 else cornerWidthWith(c, a, ch, hovered, mark_state, time) + 8;
        const tc = if (lit) k.text else if (ch.archived) k.text.alpha(0.55) else k.text.alpha(0.8);
        {
            const t = ui.div(c).row().grow().w(0).clip();
            defer t.end();
            kit.fadeText(c, chatLabel(ch), kit.style(c, 13, 17, .{ .color = tc }), inner - marks_w - corner_w);
        }
        if (!l.label) archive = cornerWith(c, a, k, ch, hovered, subline, mark_state, time);
    }
    if (l.branch) if (ch.branch) |b| {
        const line = ui.div(c).row().wFull().gap(4).itemsCenter();
        defer line.end();
        icons.icon(c, .@"git-branch", 11, subline, 0);
        kit.fadeText(c, b, .{ .size = 11, .line_height = 14, .color = subline }, inner - 15);
    };
    if (archive) a.setArchived(ch.id, !ch.archived);
}

fn cornerWidth(c: *ui.Context, a: *const App, ch: workspace.Chat, hovered: bool) f32 {
    return cornerWidthWith(c, a, ch, hovered, rowMark(a, ch), null);
}

fn cornerWidthWith(c: *ui.Context, a: *const App, ch: workspace.Chat, hovered: bool, mark_state: session_state.State, time: ?[]const u8) f32 {
    const st: ui.TextStyle = .{ .size = 10, .weight = theme.ui_medium_weight };
    if (hovered) return 4 + 11 + 4 + c.text.width(if (ch.archived) "Unarchive" else "Archive", st);
    if (session_state.look(mark_state).label) |w| return corner_glyph + 4 + c.text.width(w, st);
    return c.text.width(time orelse rules.relativeTime(c.alloc().alloc(u8, 16) catch &.{}, a.nowMs(), ch.timeMs()), st);
}

/// A transcript-owned question remains visible after the live session's
/// 45-second status expires, including while a different pane is active.
pub fn rowMark(a: *const App, ch: workspace.Chat) session_state.State {
    return session_state.of(ch, workspace.sessionOf(a.sessions.items, ch.id), a.sessions.outcomes.evidence(ch.id), @import("app_question.zig").needsInput(a, ch.id), a.optimistic.isStopping(ch.id), a.nowMs());
}

/// A row's secondary words (how long ago, the project, the branch).
/// Codegraff uses solid secondary ink even at rest. Other themes may
/// bake their subline into the shell, so use faint on a lit row.
pub fn sublineInk(k: theme.Colors, lit: bool) ui.Color {
    return if (lit) k.faint else k.subline;
}

/// The expanded row's corner glyph slot.
const corner_glyph: f32 = 11;

/// The expanded row's corner: its status in words, or how long ago;
/// Archive under the pointer (true when clicked).
fn corner(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, hovered: bool) bool {
    return cornerIn(c, a, k, ch, hovered, k.subline);
}

/// `corner` with the time in `subline`: a search result's is the muted
/// text itself, the sidebar's half of it.
fn cornerIn(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, hovered: bool, subline: ui.Color) bool {
    return cornerWith(c, a, k, ch, hovered, subline, rowMark(a, ch), null);
}

fn cornerWith(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, hovered: bool, subline: ui.Color, mark: session_state.State, time: ?[]const u8) bool {
    const box = ui.div(c).row().h(14).itemsCenter();
    defer box.end();
    if (hovered) {
        const b = ui.div(c).row().h(18).px(4).gap(4).itemsCenter().rounded(5).bg(k.wash(0.10)).hover(k.wash(0.18)).offset(4, 0);
        defer b.end();
        icons.icon(c, if (ch.archived) .@"archive-up-minimalistic" else .@"archive-minimalistic", 11, k.muted, 0);
        ui.text(c, if (ch.archived) "Unarchive" else "Archive", .{ .size = 10, .color = k.muted });
        return controls.activate(c, b, k, if (ch.archived) "Unarchive chat" else "Archive chat", true, false);
    }
    const look = session_state.look(mark);
    if (look.label) |word| {
        const color = status_view.color(k, look.role);
        const g = ui.div(c).row().gap(4).itemsCenter();
        defer g.end();
        _ = status_view.glyph(c, k, mark, .{ .box = corner_glyph, .dot = 6, .surface = .sidebar, .chat = ch.id });
        ui.text(c, word, .{ .size = 10, .weight = theme.ui_medium_weight, .color = color });
        return false;
    }
    ui.text(c, time orelse rules.relativeTime(c.alloc().alloc(u8, 16) catch &.{}, a.nowMs(), ch.timeMs()), .{ .size = 10, .weight = theme.ui_medium_weight, .color = subline });
    return false;
}

/// A session as a search shows it (`render_chat_row` with `search_query`):
/// never compact, "project @ device" over the agent's mark and the title,
/// both with the query's words washed, everything at full strength, 10
/// round; the branch (and the pull request's badge) on a third line when
/// given. `inner` is the room inside its 8-point sides. What the pointer
/// did to it comes back.
pub const SearchRow = struct {
    folder: []const u8,
    lit: bool,
    query: []const u8,
    inner: f32,
    branch: ?[]const u8 = null,
    pr: ?struct { @import("change_requests.zig").Summary, @import("change_requests.zig").Provenance } = null,
    /// The sidebar search follows the lists' compact setting; the command
    /// palette always shows the two-line row.
    follow_compact: bool = false,
    /// The title doesn't have the query: its project, computer or branch
    /// does. The two-line row says which, whatever the lists look like.
    elsewhere: bool = false,
    /// A wash under the pointer. The command palette's pointer moves its
    /// keyboard row instead, so only `lit` fills a row there.
    hover_fill: bool = true,
    /// An archived chat's corner says so in place of its state or age.
    say_archived: bool = false,
};

pub const SearchHit = struct { clicked: bool = false, pressed: bool = false, pr_clicked: bool = false };

/// A long title with its opening words, then the first match: "Import
/// notes… Reading list". Null when even one opening word leaves no room.
const Excerpt = struct {
    text: []const u8,
    /// Where the opening words end, and where the title goes on.
    cut: usize,
    from: usize,

    const joint = "… ";

    fn of(c: *ui.Context, title: []const u8, match: @import("palette.zig").Range, st: ui.TextStyle, room: f32) ?Excerpt {
        const from = if (std.mem.lastIndexOfScalar(u8, title[0..match.start], ' ')) |space| space + 1 else return null;
        // The whole ending if it fits, else the matched word clear of the fade.
        for ([_]usize{ title.len, match.end }, [_]f32{ room, room - 20 }) |end, limit| {
            // No sidebar shows more than this of a title's opening.
            var cut = std.mem.lastIndexOfScalar(u8, title[0..@min(from, 160)], ' ');
            while (cut) |at| : (cut = std.mem.lastIndexOfScalar(u8, title[0..at], ' ')) {
                if (at == 0) break;
                if (c.text.width(c.print("{s}" ++ joint ++ "{s}", .{ title[0..at], title[from..end] }), st) <= limit)
                    return .{ .text = c.print("{s}" ++ joint ++ "{s}", .{ title[0..at], title[from..] }), .cut = at, .from = from };
            }
        }
        return null;
    }
};

/// Keep the first matched word out of the trailing fade. Match offsets
/// refer to complete UTF-8 characters in the original, case-preserved title.
fn searchTitle(c: *ui.Context, k: theme.Colors, box: ?ui.Div, title: []const u8, st: ui.TextStyle, room: f32, query: []const u8) void {
    if (room <= 0) return;
    if (c.text.width(title, st) <= room) return kit.highlightText(c, k, title, st, room, query);
    if (box) |t| _ = tip.on(t, k, .{ .text = title });
    const matches = @import("palette.zig").matchRanges(c.alloc(), title, query) catch return kit.fadeText(c, title, st, room);
    if (matches.len != 0) {
        const first = matches[0];
        const prefix = "…";
        if (first.start > prefix.len and c.text.width(title[0..first.end], st) > room - 20) {
            if (Excerpt.of(c, title, first, st, room)) |e| {
                const at = e.cut + Excerpt.joint.len;
                for (matches) |*match| {
                    match.start = match.start - e.from + at;
                    match.end = match.end - e.from + at;
                }
                return kit.highlightRanges(c, k, e.text, st, room, matches);
            }
            const excerpt = c.print("{s}{s}", .{ prefix, title[first.start..] });
            for (matches) |*match| {
                match.start -= first.start - prefix.len;
                match.end -= first.start - prefix.len;
            }
            return kit.highlightRanges(c, k, excerpt, st, room, matches);
        }
    }
    kit.highlightRanges(c, k, title, st, room, matches);
}

pub fn searchRow(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, o: SearchRow) SearchHit {
    // The sidebar's own row (`render_chat_row`): compact, a result is one
    // line like the lists', its title lit where it matches.
    if (o.follow_compact and !o.elsewhere and (a.settings.get(.sidebar_compact) or a.settings.uiMode() == .zen)) return compactSearchRow(c, a, k, ch, o);
    const meta: f32 = if (o.pr != null) 16 else if (o.branch != null) 14 else 0;
    const h: f32 = if (meta == 0) 45 else 47 + meta;
    var r = ui.div(c).column().wFull().h(h).px(8).py(6).gap(2).rounded(10).clip();
    if (o.follow_compact) c.addA11y(r.index, .button, chatLabel(ch), o.folder, o.lit, true);
    r = if (o.lit) r.bg(k.selected) else if (o.hover_fill) r.hover(k.hover) else r;
    defer r.end();
    const hovered = r.hovered() and !@import("view_drag.zig").dragging(a);
    const subline = k.muted;
    var archive = false;
    {
        const line = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer line.end();
        const put_away = o.say_archived and ch.archived;
        const mark: session_state.State = if (put_away) .idle else rowMark(a, ch);
        const said: ?[]const u8 = if (put_away) "Archived" else null;
        const corner_w = cornerWidthWith(c, a, ch, hovered, mark, said);
        {
            const t = ui.div(c).row().grow().w(0).clip();
            defer t.end();
            kit.highlightText(c, k, o.folder, .{ .size = 11, .line_height = 14, .color = subline }, o.inner - 8 - corner_w, o.query);
        }
        archive = cornerWith(c, a, k, ch, hovered, subline, mark, said);
    }
    {
        const line = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer line.end();
        var marks_w: f32 = 0;
        if (a.settings.get(.sidebar_show_harness)) {
            const mark = icons.harnessMark(ch.harness orelse "graff");
            icons.icon(c, mark.name, 13, (mark.brand orelse subline).alpha(0.8), 13);
            marks_w = 13 + 8;
        }
        const t = ui.div(c).row().grow().w(0).clip();
        defer t.end();
        searchTitle(c, k, t, chatLabel(ch), kit.style(c, 13, 17, .{ .color = k.text }), o.inner - marks_w, if (o.elsewhere) "" else o.query);
    }
    if (meta > 0) {
        const line = ui.div(c).row().wFull().gap(4).itemsCenter();
        defer line.end();
        var room = o.inner;
        if (o.pr) |pr| room -= c.text.width(@import("change_requests.zig").model(c.alloc(), pr[0]).number, .{ .size = 10, .weight = .medium, .mono = true }) + 8 + 4;
        if (o.branch) |b| {
            icons.icon(c, .@"git-branch", 11, subline, 0);
            const t = ui.div(c).row().grow().w(0).clip();
            defer t.end();
            kit.highlightText(c, k, b, .{ .size = 11, .line_height = 14, .color = subline }, room - 15, o.query);
        } else ui.spacer(c);
        if (o.pr) |pr| {
            if (@import("view_change_requests.zig").badgeQuery(c, a, k, pr[0], pr[1], .sidebar, o.query)) return .{ .pr_clicked = true };
        }
    }
    if (archive) {
        a.setArchived(ch.id, !ch.archived);
        return .{};
    }
    const it = r.interaction();
    return .{ .clicked = r.clicked(), .pressed = it.pressed and c.input.pressed };
}

/// A compact result: the status, the marks, the title with the query lit,
/// and how long ago (the archive control and menu under the pointer).
fn compactSearchRow(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, o: SearchRow) SearchHit {
    const r = ui.div(c).column().wFull().h(rowHeight(a, ch)).px(8).justifyCenter().rounded(8).clip();
    c.addA11y(r.index, .button, chatLabel(ch), o.folder, o.lit, true);
    _ = if (o.lit) r.bg(k.selected) else if (o.hover_fill) r.hover(k.hover) else r;
    defer r.end();
    const action = chatLine(c, a, k, ch, .{
        .space = a.findSpace(ch.space_id),
        .mark = rowMark(a, ch),
        .selected = o.lit,
        .hovered = r.hovered() and !@import("view_drag.zig").dragging(a),
        .query = o.query,
    });
    if (action == .archive) {
        a.setArchived(ch.id, !ch.archived);
        return .{};
    }
    const it = r.interaction();
    return .{ .clicked = r.clicked(), .pressed = it.pressed and c.input.pressed };
}

/// The inline danger note (`sidebar-notice`). The archive Undo toast is the
/// window's (`undoToast` in view.zig), so it shows with the sidebar closed.
fn notice(c: *ui.Context, a: *App, k: theme.Colors) void {
    const v = &a.view;
    if (a.engine_start.stale_engine) {
        const wrap = ui.div(c).column().wFull().px(8).pb(8);
        defer wrap.end();
        const box = ui.div(c).column().wFull().px(10).py(8).gap(6).rounded(7).border(k.danger).borderW(1);
        defer box.end();
        const message = if (v.sidebar_notice_len > 0) v.sidebar_notice[0..v.sidebar_notice_len] else "This CodeGraff version is connected to an older local engine. Some changes may not apply.";
        ui.text(c, message, .{ .size = 11, .wrap = true, .color = k.danger });
        if (a.engine_start.force_pending or a.engine_start.update_stop != null) {
            ui.text(c, "Restarting engine…", .{ .size = 11.5, .weight = theme.ui_medium_weight, .color = k.accent });
        } else if (!@import("engine_start.zig").canConfirmForceRestart(a)) {
            // No connection to the engine that reported the old version: a
            // restart button here couldn't do anything.
            const waiting = if (a.engine.up()) "Checking the engine version…" else "Waiting for the engine to reconnect…";
            ui.text(c, waiting, .{ .size = 11.5, .wrap = true, .color = k.text.alpha(0.7) });
        } else {
            const button = ui.div(c).row().px(9).py(5).rounded(6).bg(k.ink(if (k.dark) 0.12 else 0.07));
            defer button.end();
            ui.text(c, "Restart engine…", .{ .size = 11.5, .weight = theme.ui_medium_weight, .color = k.accent });
            if (@import("control_behavior.zig").activate(c, button.control(), k, "Restart engine", true, false)) {
                _ = @import("engine_start.zig").openForceRestart(a);
            }
        }
        return;
    }
    if (v.sidebar_notice_len == 0) return;
    if (v.sidebar_notice_until) |t| {
        if (c.time >= t) {
            v.sidebar_notice_len = 0;
            v.sidebar_notice_until = null;
            return;
        }
        c.frameIn(@floatCast(t - c.time));
    }
    const box = ui.div(c).column().wFull().px(8).pb(8);
    defer box.end();
    ui.key(c, "sidebar-notice");
    const s = ui.div(c).column().wFull().px(8).py(4).rounded(6).border(k.danger).borderW(1);
    defer s.end();
    const w = ui.div(c).column().w(cardInnerW(a) - 16 - 16 - 2);
    defer w.end();
    ui.text(c, v.sidebar_notice[0..v.sidebar_notice_len], .{ .size = 11, .wrap = true, .color = k.danger });
    if (s.clicked()) {
        v.sidebar_notice_len = 0;
        v.sidebar_notice_until = null;
    }
}

fn sessionRowWith(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, prep: *Prepared, i: usize, now: i64) void {
    ui.key(c, c.print("row-{s}", .{ch.id}));
    const zen = a.settings.uiMode() == .zen;
    const current = a.selected != null and std.mem.eql(u8, a.selected.?, ch.id);
    // In a single split, Open panes already marks the focused conversation.
    // Keep the history row actionable and selected for assistive technology.
    const pane_focus = current and a.tabs.items.items.len == 1 and a.settings.hierarchyProfile().shows_open_workspaces_tree and
        if (a.tabs.layout()) |split| split.panes.items.len > 1 else false;
    const selected = current and !pane_focus;
    const l = Look.of(a);
    const row_radius: f32 = if (zen) @as(f32, 7) else 8;
    var r = ui.div(c).column().wFull().h(rowHeight(a, ch)).px(8).py(if (zen or l.compact) 2 else 6).gap(2).rounded(row_radius).clip();
    // Compact rows reserve extra context height; center their single line
    // inside the whole box rather than leaving that space below the title.
    if (zen or l.compact) r = r.justifyCenter();
    // Hovered as GPUI's row is (its `hover_listener`): by the pointer's
    // moves, so its menu opening under a still pointer leaves it hovered.
    const mark_state = prep.lookup.markOf(a, ch, now);
    const sp = prep.lookup.findSpace(a, ch.space_id);
    const time = if (ch.timeMs() > 0 and (zen or l.compact or mark_state == .idle)) prep.rowTime(c.alloc(), i, now, ch.timeMs()) else "";
    const waiting = mark_state == .needs_you;
    if (waiting) r = r.border(k.accent.alpha(0.5)).borderW(1).bg(k.accent.alpha(0.08));
    const lh = kit.listenerHover(&a.view.hovers, if (selected) r.bg(k.selected) else r, if (selected) k.selected else if (waiting) k.accent.alpha(0.13) else k.hover);
    r = lh.div;
    defer r.end();
    // No hover while a session is dragged over the rows. With the keys on
    // the row or on one of its buttons, it shows them as it does hovered.
    const cache = &a.sidebar_cache;
    const keyed = c.keyboard_modality and (c.focus == r.id() or
        (cache.keyed[0] == r.id() and std.mem.indexOfScalar(u64, cache.keyed[1..], c.focus) != null and c.focus != 0));
    const hovered = (lh.hovered or keyed) and !@import("view_drag.zig").dragging(a);
    const first_stop = c.focusable_ids.items.len;

    // The "…" pressed: its rect, so the menu it opened doesn't close at its
    // press and reopen at its release; a second click closes it.
    var menu_button: ?ui.Rect = null;

    const action = if (zen or l.compact) chatLine(c, a, k, ch, .{
        .selected = selected,
        .hovered = hovered,
        .space = sp,
        .mark = mark_state,
        .time = time,
        .menu_button = &menu_button,
        .titles = &prep.titles,
        .row = r,
    }) else blk: {
        expandedLinesWith(c, a, k, ch, l, selected or hovered, hovered, mark_state, sp, time);
        break :blk LineAction.none;
    };
    if (action == .archive) return a.setArchived(ch.id, !ch.archived);
    if (action == .menu or kit.secondaryClicked(r)) {
        const chat_menu = @import("view_chat_menu.zig");
        if (menu_button) |b| return chat_menu.toggleFrom(a, ch.id, b);
        return chat_menu.open(a, ch.id, c.input.mouse);
    }
    // Pressed, it may be dragged onto the chat to split it; a release that
    // ends a drag isn't a click.
    const drag = @import("view_drag.zig");
    const it = r.interaction();
    if (it.pressed and c.input.pressed) drag.press(c, a, ch.id, it.rect);
    const pressed = controls.activate(c, r, k, chatLabel(ch), true, current);
    // Tab goes to the row first, then to the buttons it shows.
    const stops = c.focusable_ids.items[@min(first_stop, c.focusable_ids.items.len)..];
    if (stops.len > 1) std.mem.rotate(u64, stops, stops.len - 1);
    if (c.focus != 0 and std.mem.indexOfScalar(u64, stops, c.focus) != null) {
        cache.keyed = @splat(0);
        const n = @min(stops.len, cache.keyed.len);
        @memcpy(cache.keyed[0..n], stops[0..n]);
    }
    if (pressed and !drag.dragging(a)) a.openChatInTab(ch.id);
}

/// "2 queued" when follow-ups wait in a chat whose queue this client
/// watches (app_queue.zig `queuedFor`); null otherwise.
fn queuedLabel(c: *ui.Context, a: *const App, chat: []const u8) ?[]const u8 {
    const n = @import("app_queue.zig").queuedFor(a, chat) orelse return null;
    return @import("queue.zig").countLabel(c.alloc().alloc(u8, 24) catch return null, n);
}

const queue_chip_text: ui.TextStyle = .{ .size = 10, .line_height = 12, .weight = .medium, .tabular = true };

/// A row's queued chip as it fits beside the title
/// (session_state.zig `queueFit`): "2 queued", "2" or nothing, and the
/// row's tooltip with the words whenever the chip doesn't show them.
const Queued = struct {
    fit: session_state.QueueFit,
    full: []const u8 = "",
    count: []const u8 = "",
    tip: ?[]const u8 = null,
};

/// `room`: what the title and chip share; `gap`: the line's gap before the
/// chip; `chip`: false while something else takes the chip's place.
fn queuedFit(c: *ui.Context, a: *const App, ch: workspace.Chat, title_st: ui.TextStyle, room: f32, gap: f32, chip: bool) Queued {
    const full = queuedLabel(c, a, ch.id) orelse return .{ .fit = .{ .chip = .hidden, .title_w = @max(0, room) } };
    // "2 queued" → "2".
    const count = full[0 .. std.mem.indexOfScalar(u8, full, ' ') orelse full.len];
    const label = chatLabel(ch);
    const fit = if (chip)
        session_state.queueFit(room, c.text.width(label, title_st), queueChipW(c, full, gap), queueChipW(c, count, gap))
    else
        session_state.QueueFit{ .chip = .hidden, .title_w = @max(0, room) };
    return .{ .fit = fit, .full = full, .count = count, .tip = if (fit.chip == .full) null else c.print("{s} · {s}", .{ label, full }) };
}

/// A chip's width with `text` and the line's gap before it.
fn queueChipW(c: *ui.Context, text: []const u8, gap: f32) f32 {
    return c.text.width(text, queue_chip_text) + 10 + gap;
}

/// Queued follow-ups as a quiet chip: a soft neutral tint behind muted
/// text, never louder than the state glyph.
fn queueChip(c: *ui.Context, k: theme.Colors, q: Queued) void {
    const text = switch (q.fit.chip) {
        .full => q.full,
        .count => q.count,
        .hidden => return,
    };
    const chip = ui.div(c).row().h(16).px(5).center().rounded(4).bg(k.ink(if (k.dark) 0.10 else 0.07));
    defer chip.end();
    var st = queue_chip_text;
    st.color = k.muted;
    ui.text(c, text, st);
}

const LineAction = enum { none, archive, menu };
const LineOptions = struct {
    titles: *const TitleIndex = &.{},
    selected: bool = false,
    hovered: bool = false,
    query: ?[]const u8 = null,
    space: ?workspace.Space,
    mark: session_state.State,
    row: ?ui.Div = null,
    time: ?[]const u8 = null,
    menu_button: ?*?ui.Rect = null,
};

/// The same title column in the list, a drag preview and search. A change
/// in activity affects only the end of the row, never the harness mark.
fn chatLine(c: *ui.Context, a: *App, k: theme.Colors, ch: workspace.Chat, o: LineOptions) LineAction {
    const zen = a.settings.uiMode() == .zen;
    var l = Look.of(a);
    const simple = zen and l.compact;
    if (simple) {
        l.harness = true;
        l.icon = false;
    }
    const hot = o.selected or o.hovered;
    const line = ui.div(c).row().wFull().h(26).gap(8).itemsCenter();
    defer line.end();
    marksWith(c, a, k, ch, l, hot, o.space, 16);

    const searching = o.query != null;
    const far = remote(a, ch);
    const show_time = !simple and o.mark == .idle and a.settings.get(.sidebar_show_updated);
    const time_style: ui.TextStyle = .{ .size = 11, .tabular = true, .color = k.muted };
    const time = if ((show_time or o.hovered) and ch.timeMs() > 0) o.time orelse rules.relativeTime(c.alloc().alloc(u8, 16) catch &.{}, a.nowMs(), ch.timeMs()) else "";
    const status_w: f32 = if (o.mark != .idle) 16 else if (show_time) c.text.width(time, time_style) else 0;
    const info_w: f32 = (if (far) @as(f32, 24) else 0) + (if (status_w > 0) status_w + 8 else 0);
    // Keep the matched excerpt still when the archive action appears.
    const trail_w: f32 = if (searching) @max(34, info_w) else if (o.hovered) 60 else info_w;
    const marks_w: f32 = (if (l.harness) @as(f32, 24) else 0) + (if (l.icon) @as(f32, 21) else 0);
    const room = @max(0, cardInnerW(a) - 32 - marks_w - trail_w);
    var queued: ?Queued = null;
    {
        const title = ui.div(c).row().grow().w(0).clip();
        defer title.end();
        const color = if (hot) k.text else if (ch.archived) k.text.alpha(0.6) else k.text.alpha(0.90);
        const style = kit.style(c, if (zen) 14 else 13, 18, .{ .weight = if (o.selected) .medium else .regular, .color = color });
        if (o.query) |query| {
            searchTitle(c, k, null, chatLabel(ch), style, room, query);
        } else if (o.row) |row| {
            const q = queuedFit(c, a, ch, style, room, 8, !o.hovered);
            navLabel(c, k, row, chatLabel(ch), style, q.fit.title_w, o.titles, q);
            queued = q;
        } else kit.fadeText(c, chatLabel(ch), style, room);
        if (o.hovered) chatTip(c, a, k, title, ch, o, time);
    }
    if (queued) |q| queueChip(c, k, q);
    if (trail_w == 0) return .none;
    const trail = ui.div(c).row().w(trail_w - 8).itemsCenter().justifyEnd();
    defer trail.end();
    if (o.hovered) {
        const label = if (ch.archived) "Unarchive chat" else "Archive chat";
        const archive = tip.on(ui.div(c).size(26, 26).center().rounded(6).hover(k.wash(0.10)).control(), k, .{ .text = rowArchiveTip(c, a, ch), .delay = tip.delayFor(.sidebar) });
        const archive_clicked = controls.activate(c, archive, k, label, true, false);
        icons.icon(c, if (ch.archived) .@"archive-up-minimalistic" else .@"archive-minimalistic", 14, k.muted, 18);
        archive.end();
        if (archive_clicked) return .archive;
        if (!searching) {
            const more = tip.on(ui.div(c).size(26, 26).center().rounded(6).hover(k.wash(0.10)).control(), k, .{ .text = "More actions", .delay = tip.delayFor(.sidebar) });
            defer more.end();
            icons.icon(c, .@"more-horizontal", 15, k.muted, 18);
            if (controls.activate(c, more, k, "Chat options", true, false)) {
                if (o.menu_button) |b| b.* = rectOf(c, more);
                return .menu;
            }
        }
    } else {
        if (far) {
            const online = @import("view_sidebar_menus.zig").online(a, ch.device_id, a.nowMs());
            icons.icon(c, if (online) .@"remote-server" else .@"wifi-off", 13, k.muted, 16);
            if (status_w > 0) ui.div(c).w(8).end();
        }
        if (o.mark != .idle) {
            _ = status_view.glyph(c, k, o.mark, .{ .box = 16, .dot = 7, .surface = .sidebar, .chat = ch.id });
        } else if (show_time) ui.text(c, time, time_style);
    }
    return .none;
}

const ChatPreview = struct {
    name: []const u8,
    detail: []const u8,
    /// Its computer can't be reached: a line of its own.
    offline: ?[]const u8 = null,
    title_style: ui.TextStyle,
    detail_style: ui.TextStyle,
    width: f32,

    const pad = ui.Edges.xy(12, 9);
    const gap = 3;

    fn draw(p: *ChatPreview, c: *ui.Context) void {
        const col = ui.div(c).column().w(p.width).gap(gap);
        defer col.end();
        ui.text(c, p.name, p.title_style);
        ui.text(c, p.detail, p.detail_style);
        if (p.offline) |line| ui.text(c, line, p.detail_style);
    }

    fn height(p: ChatPreview, c: *ui.Context) f32 {
        var h: f32 = pad.vertical() + 2 + gap;
        for ([_][]const u8{ p.name, p.detail, p.offline orelse "" }, [_]ui.TextStyle{ p.title_style, p.detail_style, p.detail_style }, 0..) |s, style, i| {
            if (i == 2) {
                if (p.offline == null) break;
                h += gap;
            }
            const lines = c.text.wrapAttributed(s, style, &.{}, p.width);
            h += style.line_height * @as(f32, @floatFromInt(std.math.clamp(lines.len, 1, style.max_lines)));
        }
        return h;
    }
};

/// "Build box is offline, last seen 5m ago", while the chat's computer
/// can't be reached.
fn offlineLine(c: *ui.Context, a: *const App, device: ?[]const u8) ?[]const u8 {
    const now = a.nowMs();
    const id = device orelse return null;
    if (@import("view_sidebar_menus.zig").online(a, id, now)) return null;
    for (a.devices.items) |d| if (std.mem.eql(u8, d.id, id)) {
        if (d.last_seen_ms == 0) return c.print("{s} is offline", .{d.name});
        var buf: [32]u8 = undefined;
        return c.print("{s} is offline, last seen {s}", .{ d.name, @import("view_settings_devices.zig").lastSeen(&buf, d.last_seen_ms, now) });
    };
    return null;
}

/// Only the title requests a preview. The harness, archive and menu
/// targets retain their own short hints as the pointer crosses the row.
fn chatTip(c: *ui.Context, a: *App, k: theme.Colors, title: ui.Div, ch: workspace.Chat, o: LineOptions, time: []const u8) void {
    const preview = c.alloc().create(ChatPreview) catch return;
    const right = widthOf(a) + 8;
    const beside = c.size.w - right >= 228;
    const max_w = @min(320, c.size.w - (if (beside) right else 8) - 8);
    _ = title.tooltipWith(preview, ChatPreview.draw, .{
        .delay = tip.delayFor(.session_row),
        .background = k.background,
        .border = k.border,
        .padding = ChatPreview.pad,
        .max_width = max_w,
        .radius = 10,
    });
    // Measure only once the hover delay has elapsed.
    const req = if (c.tooltip.request) |*r| r else return;
    if (req.draw == null or req.draw.?.ptr != @as(*const anyopaque, @ptrCast(preview))) return;
    const harness = @import("app_agent.zig").harnessName(a, ch.harness orelse "graff");
    const project = if (o.space != null or remote(a, ch)) folderLabelWith(c, a, ch, o.space) else "Home";
    const state = session_state.look(o.mark).label;
    const meta = c.print("{s} · {s}{s}{s}{s}{s}{s}", .{
        harness,         project,
        if (state != null) " · " else "",
        state orelse "",
        if (time.len != 0) " · " else "",
        time,
        if (ch.archived) " · Archived" else "",
    });
    const name = chatLabel(ch);
    req.text = name;
    const detail = if (queuedLabel(c, a, ch.id)) |queue| blk: {
        req.text = c.print("{s} · {s}", .{ name, queue });
        break :blk c.print("{s} · {s}", .{ meta, queue });
    } else meta;
    const ts = kit.style(c, 13, 18, .{ .color = k.text, .weight = .medium, .wrap = true, .max_lines = 5 });
    const ds = kit.style(c, 12, 16, .{ .color = k.muted, .wrap = true, .max_lines = 2 });
    const offline = offlineLine(c, a, ch.device_id);
    const natural = @ceil(@max(c.text.width(name, ts), c.text.width(detail, ds), if (offline) |line| c.text.width(line, ds) else 0));
    preview.* = .{
        .name = name,
        .detail = detail,
        .offline = offline,
        .title_style = ts,
        .detail_style = ds,
        .width = @max(1, @min(max_w - ChatPreview.pad.horizontal() - 2, natural)),
    };
    const r = rectOf(c, title) orelse return;
    // NanoUI adds one point on each axis. Anchor the first line beside
    // the row, or use the clearer side vertically in a narrow window.
    const h = preview.height(c);
    const below = r.y + r.h + 10;
    const y = if (beside) r.y - 10 else if (below + h <= c.size.h - 8) below else r.y - h - 10;
    req.anchor = null;
    req.at = .{ .x = if (beside) right - 1 else 7, .y = @max(7, @min(y, c.size.h - h - 8) - 1) };
}

pub fn zenMonogram(c: *ui.Context, a: *const App, k: theme.Colors, ch: workspace.Chat, size: f32) void {
    if (project_style.get(a, ch.space_id)) |style| return project_style.draw(c, k, style, size);
    zenMonogramWith(c, k, ch, a.findSpace(ch.space_id), size);
}

fn zenMonogramWith(c: *ui.Context, k: theme.Colors, ch: workspace.Chat, space: ?workspace.Space, size: f32) void {
    const seed = if (space) |s| s.name else chatLabel(ch);
    const path = if (space) |s| s.path else ch.cwd;
    const m = rules.monogram(seed, path, true);
    const bg = m.color.alpha(if (k.dark) 0.88 else 0.92);
    const tile = ui.div(c).row().size(size, size).center().rounded(4).bg(bg);
    defer tile.end();
    ui.text(c, c.print("{c}", .{m.letter}), .{
        .size = @max(8.5, size * 0.58),
        .line_height = size,
        .weight = .bold,
        .mono = true,
        .color = ui.Color.white,
    });
}

/// The project's monogram tile (`project_icon.rs`).
pub fn badge(c: *ui.Context, a: *const App, k: theme.Colors, space_id: ?[]const u8, lit: bool) void {
    badgeWith(c, a, k, a.findSpace(space_id), lit);
}

fn badgeWith(c: *ui.Context, a: *const App, k: theme.Colors, space: ?workspace.Space, lit: bool) void {
    if (space) |sp| if (project_style.get(a, sp.id)) |style| return project_style.draw(c, k, style, 13);
    const m = rules.monogram(if (space) |s| s.name else "Home", if (space) |s| s.path else null, k.dark);
    // The project's own tone (`project_icon::monogram`), its letter's
    // lightness raised (lowered, in light) when the row is lit.
    const tile = ui.div(c).row().size(13, 13).center().rounded(3).bg(m.color.alpha(if (lit) 0.24 else 0.08));
    defer tile.end();
    const letter = if (lit) rules.shiftLightness(m.color, if (k.dark) 0.12 else -0.10, 0.15, 0.95) else m.color.alpha(0.85);
    ui.text(c, c.print("{c}", .{m.letter}), .{ .size = 9, .weight = .medium, .mono = true, .color = letter });
}

/// A chat's name: its title, else its first prompt, else "New session".
pub fn chatLabel(ch: workspace.Chat) []const u8 {
    if (ch.title) |t| if (t.len > 0) return firstLine(t);
    if (ch.preview) |p| if (p.len > 0) return firstLine(p);
    return "New session";
}

fn firstLine(s: []const u8) []const u8 {
    return s[0 .. std.mem.indexOfScalar(u8, s, '\n') orelse s.len];
}

/// Keep the local permission controls in one place even when the composer
/// switches from a shortcut to live status and Stop.
fn computerUseSettings(c: *ui.Context, a: *App, k: theme.Colors) void {
    const chip = @import("view_cua_chip.zig");
    if (!chip.localGraffDraft(a) and !chip.localGraffSession(a)) return;
    const wrap = ui.div(c).column().wFull().px(8).pt(4);
    defer wrap.end();
    ui.key(c, "sidebar-computer-use");
    const row = kit.pressFeedback(tip.on(
        ui.div(c).row().wFull().h(32).px(8).gap(8).itemsCenter().rounded(7).hover(k.hover).control(),
        k,
        .{ .text = "Review permissions for clicking and typing on this Mac", .delay = tip.delayFor(.sidebar) },
    ));
    defer row.end();
    const icon_color = if (row.hovered()) k.text else k.muted;
    icons.icon(c, .monitor, 16, icon_color, 0);
    ui.text(c, "Computer Use", kit.style(c, 13, 18, .{ .weight = theme.ui_medium_weight, .color = k.text }));
    ui.spacer(c);
    icons.icon(c, .@"alt-arrow-right", 12, icon_color, 0);
    if (controls.activate(c, row, k, "Computer Use settings", true, false))
        @import("view_settings.zig").openComputerUse(a);
}

fn zenFooter(c: *ui.Context, a: *App, k: theme.Colors, archived_count: usize, app_dark: bool) void {
    @import("whats_new.zig").invite(c, a, k);
    notice(c, a, k);
    if (a.offscreen or a.window != null)
        @import("view_sandbox_strip.zig").computers(c, a, k)
    else
        @import("view_sandbox_strip.zig").strip(c, a, k, 0);

    if (a.settings.get(.sidebar_show_archived) and !a.view.zen_archived_open and archived_count > 0) {
        const wrap = ui.div(c).column().wFull().px(8).pt(2).pb(2);
        defer wrap.end();
        ui.key(c, "zen-archived-footer");
        const ar = ui.div(c).row().wFull().h(32).px(8).itemsCenter().rounded(7).hover(k.hover).control();
        const clicked = @import("control_behavior.zig").activate(c, ar, k, "Archived", true, a.view.zen_archived_open);
        {
            defer ar.end();
            ui.text(c, "Archived", .{ .size = 12, .line_height = 16, .color = k.muted });
            ui.spacer(c);
            ui.text(c, c.print("{d}", .{archived_count}), theme.roleStyle(.numeric, .{ .size = 11.5, .line_height = 16, .color = k.faint }));
        }
        if (clicked) {
            a.view.zen_archived_open = true;
            a.redraw();
        }
    }

    computerUseSettings(c, a, k);
    @import("view_account_notice.zig").strip(c, a, k);

    if (!a.settings.get(.star_banner_dismissed)) {
        const wrap = ui.div(c).column().wFull().px(8).pt(4).pb(2);
        defer wrap.end();
        ui.key(c, "star-banner");
        const banner = ui.div(c).row().wFull().h(32).pl(8).gap(8).itemsCenter().rounded(7).hover(k.hover);
        const star_fg = if (banner.hovered()) k.text else k.muted;
        const rclick = kit.secondaryClicked(banner);
        var open_clicked = false;
        var dismiss_clicked = false;
        {
            defer banner.end();
            {
                ui.key(c, "star-banner-open");
                const open_btn = tip.on(ui.div(c).row().grow().w(0).hFull().gap(7).itemsCenter().control(), k, .{
                    .text = "Star justrach/codegraff on GitHub",
                    .delay = tip.delayFor(.sidebar),
                });
                open_clicked = controls.activate(c, open_btn, k, "Star on GitHub", true, false);
                defer open_btn.end();
                icons.icon(c, .@"star-bold", 13, star_fg, 0);
                ui.text(c, "Star on GitHub", .{ .size = 12, .line_height = 16, .weight = theme.ui_medium_weight, .color = star_fg });
            }
            {
                ui.key(c, "star-banner-dismiss");
                const close_btn = tip.on(ui.div(c).row().size(32, 32).center().rounded(7).hover(k.hover).control(), k, .{
                    .text = "Dismiss",
                    .delay = tip.delayFor(.sidebar),
                });
                dismiss_clicked = controls.activate(c, close_btn, k, "Dismiss", true, false);
                defer close_btn.end();
                icons.icon(c, .close, 10, star_fg.alpha(0.75), 0);
            }
        }
        if (rclick) {
            a.view.star_menu = true;
            a.view.star_menu_pos = c.input.mouse;
            a.redraw();
        } else if (dismiss_clicked) {
            a.settings.set(.star_banner_dismissed, true);
            a.view.star_menu = false;
            a.redraw();
        } else if (open_clicked) {
            a.openExternalUrl(star_github_url);
            a.settings.set(.star_banner_dismissed, true);
            a.view.star_menu = false;
            a.redraw();
        }
    }

    const row = ui.div(c).row().wFull().h(38).px(7).pt(2).pb(4).gap(3).itemsCenter();
    defer row.end();
    {
        const account = @import("app_account.zig");
        const m = account.menu(a.account.scope, a.account.user, a.account.codegraff);
        const signed_in = a.account.user != null;
        const has_identity = signed_in or a.account.codegraff.signed_in;
        const label = if (m.name) |n|
            n
        else if (signed_in)
            m.line
        else if (a.account.codegraff.signed_in)
            (a.account.codegraff.who orelse "Codegraff")
        else if (a.account.scope == .development)
            "Development"
        else
            "Sign in";
        ui.key(c, "sidebar-account-row");
        const btn = tip.on(
            ui.div(c).row().grow().w(0).h(32).px(5).gap(8).itemsCenter().rounded(7).hover(k.hover).control(),
            k,
            .{ .text = c.print("Account settings: {s}", .{label}), .delay = tip.delayFor(.sidebar) },
        );
        const clicked = controls.activate(c, btn, k, label, true, a.view.account_menu);
        const rclick = kit.secondaryClicked(btn);
        if (c.rects.get(c.node(btn.index).id)) |r| a.view.account_anchor = r;
        {
            defer btn.end();
            const drew_avatar = if (a.account.avatar_bytes) |bytes|
                bytes.len > 0 and ui.image(c, .{
                    .key = "sidebar-account-avatar",
                    .source = .{ .encoded = bytes },
                    .box = .{ .w = 20, .h = 20 },
                    .radius = 10,
                })
            else
                false;
            if (!drew_avatar) renderFallbackAvatar(c, k, label, has_identity);
            // Account row padding, inter-button gaps, avatar and its
            // padding, then the theme, mode and settings controls.
            const label_room = @max(0, cardInnerW(a) - 14 - 9 - 38 - 24 - 36 - 26);
            kit.ellipsisText(c, label, .{
                .size = 12.5,
                .line_height = 17,
                .weight = theme.ui_medium_weight,
                .color = k.text.alpha(0.92),
            }, label_room);
        }
        if (clicked) {
            a.settings.setSection(.account);
            @import("view_settings.zig").open(a);
        } else if (rclick) {
            const was_open = a.view.account_menu;
            if (!was_open) @import("view.zig").closeTransientPopovers(a);
            a.view.account_menu = !was_open;
            if (a.view.account_menu) account.refresh(a);
            a.redraw();
        }
    }
    sidebarThemeButton(c, a, k, app_dark);
    {
        ui.key(c, "sidebar-ui-mode-pill");
        const pill = tip.on(
            ui.div(c).size(36, 32).center().rounded(7).hover(k.hover).control(),
            k,
            .{ .text = modeTip(c, a.settings.uiMode()), .delay = tip.delayFor(.sidebar) },
        );
        const pill_clicked = controls.activate(c, pill, k, "Switch to Developer mode", true, false);
        const pill_rclick = kit.secondaryClicked(pill);
        ui.text(c, "Zen", .{ .size = 12, .line_height = 16, .weight = .medium, .color = if (pill.hovered()) k.text else k.muted });
        pill.end();
        if (pill_clicked) {
            a.settings.toggleUiMode();
            a.redraw();
        } else if (pill_rclick) {
            @import("view_sidebar_menus.zig").openView(a);
            a.redraw();
        }
    }
    {
        ui.key(c, "sidebar-settings-button");
        const gear = tip.on(
            ui.div(c).row().size(26, 26).center().rounded(7).hover(k.hover).control(),
            k,
            .{ .text = tip.withChord(c, "Settings", @import("shortcuts.zig").open_settings), .delay = tip.delayFor(.sidebar) },
        );
        const clicked = controls.activate(c, gear, k, "Settings", true, false);
        const rclick = kit.secondaryClicked(gear);
        const hot = gear.hovered();
        if (c.rects.get(c.node(gear.index).id)) |r| a.view.more_anchor = a.view.more_anchor orelse r;
        {
            defer gear.end();
            icons.icon(c, .@"settings-minimalistic", 16, if (hot) k.text else k.muted, 0);
        }
        if (clicked) {
            @import("view_settings.zig").open(a);
        } else if (rclick) {
            @import("view_sidebar_menus.zig").openView(a);
            a.redraw();
        }
    }
}

fn sidebarThemeButton(c: *ui.Context, a: *App, k: theme.Colors, app_dark: bool) void {
    const appearance = @import("view_settings_appearance.zig");
    const glyph: icons.Name = if (app_dark) .moon else .sun;
    const hit: f32 = if (a.settings.uiMode() == .zen) 24 else 32;
    ui.key(c, "sidebar-theme-button");
    const btn = tip.on(
        ui.div(c).row().size(hit, hit).center().rounded(6).hover(k.hover).control(),
        k,
        .{ .text = themeTip(app_dark), .delay = tip.delayFor(.sidebar) },
    );
    const clicked = controls.activate(c, btn, k, "Switch theme", true, false);
    const rclick = kit.secondaryClicked(btn);
    const hot = btn.hovered();
    {
        defer btn.end();
        icons.icon(c, glyph, 14, if (hot) k.text else k.muted, 0);
    }
    if (clicked) {
        appearance.toggleLightDark(a);
    } else if (rclick) {
        appearance.applySystemDefault(a);
    }
}

/// The footer's mode pill does what the title bar's does: the same words
/// (`view.modePillTip`) and the same fixed key.
fn modeTip(c: *ui.Context, mode: @import("motion_rules.zig").UiMode) []const u8 {
    return tip.withChord(c, @import("view.zig").modePillTip(mode), @import("shortcuts.zig").cycle_ui_mode);
}

/// The theme button names what a click does, as the palette does.
pub fn themeTip(app_dark: bool) []const u8 {
    return if (app_dark) "Switch to light theme" else "Switch to dark theme";
}

/// A row's archive button: Archive or Unarchive, with the archive key
/// only on the open chat's row, the one chat that key acts on.
pub fn archiveTip(buf: []u8, archived: bool, open: bool, key_badge: []const u8) []const u8 {
    if (archived) return "Unarchive";
    return tip.labelWithBadge(buf, "Archive", if (open) key_badge else "");
}

fn rowArchiveTip(c: *ui.Context, a: *const App, ch: workspace.Chat) []const u8 {
    var badge_buf: [64]u8 = undefined;
    const open = a.selected != null and std.mem.eql(u8, a.selected.?, ch.id);
    const key_badge = tip.boundBadge(&badge_buf, &a.settings, "archiveSession");
    return archiveTip(c.alloc().alloc(u8, 96) catch &.{}, ch.archived, open, key_badge);
}

test "sidebar tooltips name the action: theme, archive" {
    var buf: [64]u8 = undefined;
    try std.testing.expectEqualStrings("Switch to light theme", themeTip(true));
    try std.testing.expectEqualStrings("Switch to dark theme", themeTip(false));
    try std.testing.expectEqualStrings("Archive (⇧⌘A)", archiveTip(&buf, false, true, "⇧⌘A"));
    try std.testing.expectEqualStrings("Archive", archiveTip(&buf, false, false, "⇧⌘A"));
    try std.testing.expectEqualStrings("Unarchive", archiveTip(&buf, true, true, "⇧⌘A"));
}

fn renderFallbackAvatar(c: *ui.Context, k: theme.Colors, label: []const u8, has_identity: bool) void {
    const account = @import("app_account.zig");
    if (has_identity) {
        const av = ui.div(c).row().size(20, 20).center().roundedFull().bg(k.accent);
        defer av.end();
        ui.text(c, c.print("{c}", .{account.initial(label)}), .{
            .size = 10.5,
            .line_height = 14,
            .weight = .semibold,
            .mono = true,
            .color = k.onAccent(),
        });
    } else {
        const badge_box = ui.div(c).row().size(20, 20).center().roundedFull().bg(k.accent_wash).border(k.accent.alpha(0.35)).borderW(1);
        defer badge_box.end();
        icons.icon(c, .@"user-rounded", 12, k.accent, 0);
    }
}

fn footer(c: *ui.Context, a: *App, k: theme.Colors, app_dark: bool) void {
    @import("whats_new.zig").invite(c, a, k);
    notice(c, a, k);
    if (a.offscreen or a.window != null)
        @import("view_sandbox_strip.zig").computers(c, a, k)
    else
        @import("view_sandbox_strip.zig").strip(c, a, k, 0);
    @import("view_updates.zig").sidebarFooterRows(c, a, k);
    computerUseSettings(c, a, k);
    @import("view_account_notice.zig").strip(c, a, k);
    {
        const rule = ui.div(c).wFull().px(12);
        defer rule.end();
        ui.div(c).wFull().h(1).bg(k.border.alpha(0.65)).end();
    }
    const f = ui.div(c).row().wFull().h(44).px(8).gap(2).itemsCenter();
    defer f.end();
    {
        const account = @import("app_account.zig");
        const m = account.menu(a.account.scope, a.account.user, a.account.codegraff);
        const signed_in = a.account.user != null;
        const has_identity = signed_in or a.account.codegraff.signed_in;
        const display = m.name orelse m.line;
        ui.key(c, "user-menu");
        var b = ui.div(c).row().size(32, 32).center().rounded(7).control();
        b = if (a.view.account_menu) b.bg(k.hover) else b.hover(k.hover);
        b = tip.on(b, k, .{ .text = c.print("Account menu: {s}", .{display}), .delay = tip.delayFor(.sidebar) });
        defer b.end();
        if (controls.activate(c, b, k, "Account menu", true, a.view.account_menu)) {
            const was_open = a.view.account_menu;
            if (!was_open) @import("view.zig").closeTransientPopovers(a);
            a.view.account_menu = !was_open;
            if (a.view.account_menu) account.refresh(a);
        }
        if (c.rects.get(c.node(b.index).id)) |r| a.view.account_anchor = r;
        const drew_avatar = if (a.account.avatar_bytes) |bytes|
            bytes.len > 0 and ui.image(c, .{
                .key = "sidebar-account-avatar",
                .source = .{ .encoded = bytes },
                .box = .{ .w = 20, .h = 20 },
                .radius = 10,
            })
        else
            false;
        if (!drew_avatar) renderFallbackAvatar(c, k, display, has_identity);
    }
    sidebarThemeButton(c, a, k, app_dark);
    ui.spacer(c);
    {
        const mode = a.settings.uiMode();
        const dev = mode == .developer;
        const des = mode == .design;
        const label = if (dev) "Dev" else if (des) "Design" else "Zen";
        const icon_name: icons.Name = if (dev) .terminal else if (des) .@"palette-search" else .@"magic-stick-3";
        ui.key(c, "sidebar-ui-mode-pill");
        var pill = tip.on(
            ui.div(c).row().h(32).px(8).gap(6).itemsCenter().rounded(7).control()
                .bg(if (dev or des) k.ink(0.065) else .transparent)
                .border(k.border.alpha(0.55)).borderW(1)
                .hover(k.hover),
            k,
            .{ .text = modeTip(c, mode), .delay = tip.delayFor(.sidebar) },
        );
        defer pill.end();
        icons.icon(c, icon_name, 12, if (dev or des) k.text else k.muted, 0);
        ui.text(c, label, .{ .size = 11, .line_height = 14, .weight = .medium, .color = if (dev or des) k.text else k.muted });
        if (controls.activate(c, pill, k, "Toggle workspace mode", true, false)) {
            a.settings.toggleUiMode();
            a.redraw();
        } else if (kit.secondaryClicked(pill)) {
            @import("view_sidebar_menus.zig").openView(a);
            a.redraw();
        }
    }
    {
        ui.key(c, "chat-history");
        const history = tip.on(ui.div(c).row().size(32, 32).center().rounded(7).hover(k.hover).control(), k, .{ .text = "Chat history", .delay = tip.delayFor(.sidebar) });
        defer history.end();
        icons.icon(c, .@"clock-circle", 16, k.muted, 26);
        if (controls.activate(c, history, k, "Chat history", true, false)) @import("view_palette.zig").toggle(a, .chat_history);
    }
    // No second "+" here: the title row's "New session" is the same action.
}

test "render cache reuses sidebar preparation across 120 Hz frames for 1024 synthetic sessions" {
    const testing = std.testing;
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const tmp = frame.allocator();
    const chats = try a.chats.arena.allocator().alloc(workspace.Chat, 1024);
    const sessions = try a.sessions.arena.allocator().alloc(workspace.Session, chats.len);
    const spaces = try a.spaces.arena.allocator().alloc(workspace.Space, 128);
    for (spaces, 0..) |*space, n| {
        const id = try std.fmt.allocPrint(a.spaces.arena.allocator(), "project-{d}", .{n});
        space.* = .{ .id = id, .name = id, .path = "/synthetic" };
    }
    const now = 2 * std.time.ms_per_day + 2000;
    for (chats, sessions, 0..) |*chat, *session, n| {
        const id = try std.fmt.allocPrint(a.chats.arena.allocator(), "chat-{d}", .{n});
        chat.* = .{ .id = id, .space_id = spaces[n % spaces.len].id, .title = null, .archived = n % 4 == 0, .preview = null, .harness = null, .model = null, .cwd = null, .created_ms = now - 1234 };
        session.* = .{ .chat_id = id, .status = .idle };
    }
    a.chats.items = chats;
    a.spaces.items = spaces;
    a.sessions.items = sessions;
    a.settings.setPins(&.{ "chat-1", "chat-2" });
    const by: Grouping = .{ .org = .by_project, .now = now };
    const first = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqual(@as(usize, 256), first.archived_heights.len - 1);
    try testing.expectEqual(@as(usize, 766), first.active);
    try testing.expectEqual(@as(usize, 96), first.groups.?.groups.items.len);
    try testing.expectEqualStrings("chat-1", first.pins[0]);
    try testing.expectEqual(@as(?usize, 1), first.lookup.chatIndex(&a, "chat-1"));
    const cap = a.sidebar_cache.arena.?.queryCapacity();
    const warm_start = std.Io.Clock.awake.now(testing.io).toNanoseconds();
    for (0..64) |n| {
        const tick: Grouping = .{ .org = by.org, .now = now + @as(i64, @intCast(n * 8)) };
        const warm = a.sidebar_cache.get(&a, tmp, tick) orelse return error.MissingSnapshot;
        try testing.expect(warm == first);
        std.mem.doNotOptimizeAway(warm.groups.?.groups.items.len);
    }
    const warm_ns = std.Io.Clock.awake.now(testing.io).toNanoseconds() - warm_start;
    const cold_start = std.Io.Clock.awake.now(testing.io).toNanoseconds();
    for (0..64) |n| {
        var cold_arena: std.heap.ArenaAllocator = .init(testing.allocator);
        defer cold_arena.deinit();
        const tick: Grouping = .{ .org = by.org, .now = now + @as(i64, @intCast(n * 8)) };
        const cold = try Prepared.build(cold_arena.allocator(), &a, tick, Inputs.of(&a, tick));
        try testing.expectEqual(first.groups.?.groups.items.len, cold.groups.?.groups.items.len);
        std.mem.doNotOptimizeAway(cold.groups.?.groups.items.len);
    }
    const cold_ns = std.Io.Clock.awake.now(testing.io).toNanoseconds() - cold_start;
    std.debug.print("\nSynthetic sidebar preparation, 64 frames: cached={d}us, rebuilt={d}us\n", .{ @divTrunc(warm_ns, 1000), @divTrunc(cold_ns, 1000) });
    try testing.expect(warm_ns * 5 < cold_ns);
    try testing.expectEqual(cap, a.sidebar_cache.arena.?.queryCapacity());
    try testing.expectEqual(@as(usize, 0), a.retired_arenas.items.len);
}

test "render cache refreshes sidebar membership, ordering, settings and exact clock transitions" {
    const testing = std.testing;
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const tmp = frame.allocator();
    const day = std.time.ms_per_day;
    var by: Grouping = .{ .org = .by_status, .now = 2 * day + 10_001 };
    const chat: workspace.Chat = .{ .id = "a", .title = null, .space_id = "p", .device_id = "remote", .archived = false, .preview = null, .harness = null, .model = null, .cwd = null, .created_ms = 2 * day + 1 };
    var chats = [_]workspace.Chat{ chat, chat };
    chats[1].id = "b";
    chats[1].device_id = "local";
    chats[1].created_ms -= day - 10_000;
    var spaces = [_]workspace.Space{.{ .id = "p", .name = "Synthetic", .path = "/synthetic" }};
    var sessions = [_]workspace.Session{.{ .chat_id = "a", .status = .awaiting_input, .updated_ms = by.now - workspace.stale_ms - 1 }};
    a.chats.items = &chats;
    a.spaces.items = &spaces;
    a.sessions.items = &sessions;
    a.settings.setText("sidebarLastActivity", "1d");
    a.settings.setPins(&.{"b"});
    const first = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("needs", first.groups.?.groups.items[0].key);
    try testing.expectEqualStrings("b", first.pins[0]);
    try testing.expectEqual(by.now + 1, first.next_change);
    const earlier_node = first.rowTime(tmp, 0, by.now, chats[0].timeMs());
    try testing.expectEqualStrings("now", earlier_node);
    try testing.expectEqualStrings("now", first.rowTime(tmp, 0, 2 * day + time_minute, chats[0].timeMs()));
    try testing.expectEqualStrings("1m", first.rowTime(tmp, 0, 2 * day + time_minute + 1, chats[0].timeMs()));
    try testing.expectEqualStrings("now", earlier_node);
    by.now += 1;
    const expired = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expect(expired != first); // within the very same wall-clock minute
    // The question still waits: it never expires into "Today".
    try testing.expectEqualStrings("needs", expired.groups.?.groups.items[0].key);
    try testing.expectEqual(@as(usize, 0), expired.pins.len);
    try testing.expect(!expired.items[1].listed);
    try testing.expectEqualStrings("needs", first.groups.?.groups.items[0].key);
    try testing.expectEqualStrings("b", first.pins[0]);
    a.reap();
    try testing.expectEqual(@as(usize, 0), a.retired_arenas.items.len);

    a.settings.setText("sidebarLastActivity", "all");
    a.settings.setPins(&.{});
    // Answered: the session settles and leaves "Needs you".
    sessions[0].status = .idle;
    a.sessions.revision +%= 1;
    by.org = .by_device;
    const devices = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("remote", devices.groups.?.groups.items[0].key);
    a.device_id = try a.gpa.dupe(u8, "local");
    const local = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("local", local.groups.?.groups.items[0].key);
    a.settings.setPins(&.{"b"});
    const pinned_view = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("b", pinned_view.pins[0]);
    try testing.expectEqualStrings("remote", pinned_view.groups.?.groups.items[0].key);
    a.settings.setPins(&.{});
    const bot_doc = try std.json.parseFromSliceLeaky(std.json.Value, tmp, "[{\"name\":\"Synthetic\",\"chat\":\"b\"}]", .{});
    try a.bots.list.replace(bot_doc);
    const bots = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqual(@as(usize, 1), bots.active);
    try testing.expect(!bots.items[1].listed);
    const session_doc = try std.json.parseFromSliceLeaky(std.json.Value, tmp, "[{\"chatId\":\"a\",\"status\":\"errored\"}]", .{});
    chats[0].last_message_ms = by.now;
    try a.sessions.replace(session_doc);
    const failure = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("needs", failure.groups.?.groups.items[0].key);
    a.markSeen("a");
    const seen = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("remote", seen.groups.?.groups.items[0].key);
    a.resort();
    const sorted = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expect(sorted != seen);
    a.view.setFilter(a.gpa, "p");
    const filtered = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expect(filtered != sorted);
    by.org = .by_status;
    by.now = 3 * day - 1;
    const today = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("today", today.groups.?.groups.items[0].key);
    by.now += 1;
    const midnight = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqualStrings("earlier", midnight.groups.?.groups.items[0].key);
    const empty_spaces = try std.json.parseFromSliceLeaky(std.json.Value, tmp, "[]", .{});
    try a.spaces.replace(empty_spaces);
    const gone = a.sidebar_cache.get(&a, tmp, by) orelse return error.MissingSnapshot;
    try testing.expectEqual(@as(usize, 0), gone.active);
    try testing.expectEqual(@as(usize, 0), gone.groups.?.groups.items.len);
}

/// Evaluate snoozes even while a search, settings or fullscreen hides the
/// list. No selection or navigation changes. Only sleeping IDs are visited.
pub fn wakeDue(c: *ui.Context, a: *App) void {
    const snoozed = &a.settings.sidebar_workflow.snoozed.map;
    if (snoozed.count() == 0) return;
    const by = Grouping.of(a);
    const cache = &a.sidebar_cache;
    if (cache.retry_wake > by.now) {
        c.frameIn(@as(f32, @floatFromInt(cache.retry_wake - by.now)) / 1000);
        return;
    }
    const prep = cache.get(a, c.alloc(), by) orelse return;
    var wake: std.ArrayList([]const u8) = .empty;
    var next: i64 = std.math.maxInt(i64);
    for (snoozed.keys(), snoozed.values()) |id, at| {
        const mark = if (prep.lookup.chatIndex(a, id)) |i| prep.lookup.markOf(a, a.chats.items[i], by.now) else .idle;
        if (wf.decision(at, by.now, mark) == .wake) {
            wake.append(c.alloc(), id) catch return;
        } else next = @min(next, at);
    }
    if (next != std.math.maxInt(i64)) c.frameIn(@as(f32, @floatFromInt(next - by.now)) / 1000);
    if (wake.items.len == 0) return;
    wf.wakeAll(&a.settings, wake.items) catch {
        cache.retry_wake = by.now + 30_000;
        c.frameIn(30);
        a.setNotice("Couldn't wake snoozed sessions. Check that settings are writable.");
    };
}

fn taskSection(c: *ui.Context, a: *App, k: theme.Colors, prep: *Prepared, task: Task, snoozed: bool, now: i64, window: *Window) void {
    var open = if (snoozed) a.sidebar_cache.snoozed_open else task.expanded(a);
    ui.key(c, if (snoozed) "snoozed" else c.print("task:{s}", .{task.name}));
    {
        const h = ui.div(c).row().wFull().h(28).px(8).gap(6).itemsCenter().rounded(7).hover(k.hover.alpha(0.4)).control();
        defer h.end();
        var urgent: session_state.State = .idle;
        if (!open and !snoozed) {
            for (task.members.items) |i| {
                urgent = session_state.louder(urgent, prep.lookup.markOf(a, a.chats.items[i], now));
                if (urgent == .needs_you) break;
            }
        }
        const attention = session_state.wantsYou(urgent);
        const caption = if (open) task.name else c.print("{s} ({d})", .{ task.name, task.members.items.len });
        const st: ui.TextStyle = .{ .size = 12, .weight = .medium, .tabular = true, .color = k.muted };
        const room = cardInnerW(a) - 80 - (if (attention) @as(f32, 72) else 0);
        icons.icon(c, if (snoozed) .@"clock-circle" else .tag, 14, k.muted, 0);
        kit.ellipsisText(c, caption, st, room);
        if (c.text.width(caption, st) > room) _ = tip.on(h, k, .{ .text = caption });
        ui.spacer(c);
        if (attention) ui.text(c, session_state.look(urgent).label.?, .{ .size = 11, .weight = .medium, .color = if (urgent == .failed) k.danger else k.accent });
        icons.icon(c, if (open) .@"alt-arrow-down" else .@"alt-arrow-right", 12, k.muted, 0);
        if (controls.activate(c, h, k, caption, true, open)) {
            if (snoozed) {
                a.sidebar_cache.snoozed_open = !open;
            } else {
                wf.setCollapsed(&a.settings, task.name, open) catch {
                    a.setNotice("Couldn't save the task group. Check that settings are writable.");
                };
            }
            open = if (snoozed) a.sidebar_cache.snoozed_open else task.expanded(a);
            c.changed = true;
        }
    }
    window.y += 30;
    if (!open) return;
    var rows: Rows = .{};
    for (task.members.items) |i| {
        if (rows.include(c, window, prep.items[i].row_h)) sessionRowWith(c, a, k, a.chats.items[i], prep, i, now);
    }
    rows.flush(c);
}
