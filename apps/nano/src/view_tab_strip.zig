//! One desktop top lane: split panels have slots, one panel has folder tabs.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const status_view = @import("view_status.zig");
const chrome = @import("panel_chrome.zig");
const tabs = @import("tabs.zig");
const workspace = @import("workspace.zig");
const panels = @import("app_panels.zig");
const tip = @import("view_tooltip.zig");
const rules = @import("rules.zig");

pub const Panel = union(enum) { chat: usize, host, files };
pub const DevicePick = struct { panel: Panel, id: [256]u8 = undefined, len: u16 = 0 };
pub const Action = union(enum) {
    focus: Panel,
    new: Panel,
    close: Panel,
    zoom: Panel,
    split_right: Panel,
    split_down: Panel,
    move_left: Panel,
    move_right: Panel,
    global_tab: usize,
    close_global_tab: usize,
    panel_tab: struct { pane: usize, tab: usize },
    close_panel_tab: struct { pane: usize, tab: usize },
    host_tab: usize,
    close_host_tab: usize,
    folder: struct { panel: Panel, index: ?usize },
    device: DevicePick,
    add_folder: Panel,
};
pub const Menu = enum { panel, history, folder, device };
pub const State = struct {
    focused: Panel = .{ .chat = 0 },
    target: Panel = .{ .chat = 0 },
    menu: ?Menu = null,
    /// Composer project picker shares search state, but uses desktop's
    /// wider card and New project → Home folder action ordering.
    footer_folder: bool = false,
    /// A narrow draft's footer has two project chips: the second row's
    /// opened this one, so that is the one it stays above.
    footer_second: bool = false,
    anchor: ?ui.Rect = null,
    /// Active pane's top-strip folder control and active tab rect from the
    /// previous frame, for keyboard project-picker invocation.
    active_folder_anchor: ?ui.Rect = null,
    active_tab_anchor: ?ui.Rect = null,
    /// The focused pane's caption, or its project chip in fullscreen, from
    /// the previous frame. It anchors the picker while workspace tabs hide.
    pane_header_anchor: ?ui.Rect = null,
    /// The windowed side-by-side split whose workspace tabs are revealed.
    workspace_peek: ?usize = null,
    workspace_edge_inside: bool = false,
    /// A keyboard or assistive press need not move the pointer to the bar.
    workspace_wait_for_hover: bool = false,
    workspace_left_at: ?f64 = null,
    /// The computer chip's own anchor, so a folder menu or the footer cannot
    /// move the device popover while it is open.
    device_anchor: ?ui.Rect = null,
    pending: ?Action = null,
    expanded: ?Panel = null,
    /// Last measured GitHub cap, for the body's shared curved contour.
    host_tab_rect: ?ui.Rect = null,
    cursor: usize = 0,
    rows: usize = 0,
    activate: bool = false,
    focus_menu: bool = false,
    query: ui.TextBuffer = .{},
    search_focus: bool = false,
    select_current: bool = false,
    search_scroll: u64 = 0,
    reveal: bool = false,
    pending_folder: ?usize = null,
    /// The "+N" list open on a pane's own tabs (its chip), else the window's.
    history_pane: ?usize = null,
    /// What each pane header drew last frame, by pane: the shed rule's
    /// result (its hysteresis reads it back) and what a test checks.
    panes: [tabs.max_panes]PaneDrawn = @splat(.{}),
    /// A refused split's toast is up until then (`App.now` seconds).
    refused_split_until: f64 = 0,
    /// The pane headers' focus highlight while it slides (null at rest).
    glide: ?ui.Rect = null,
    /// The workspace tab whose panes' border was drawn last: another one
    /// shows its focus at once rather than gliding across tabs.
    body_ws: usize = 0,
    /// Each top-row tab's last focused chat that had a title, by tab: what
    /// a split tab keeps reading while its focused pane is a new chat.
    names: [32]Name = @splat(.{}),
    /// The frame the top row was last drawn: a tab born after it grows in;
    /// the first paint shows every tab at its size at once.
    top_row_frame: u64 = 0,
    /// The active top-row tab's width, its x last frame, and how many tabs
    /// the "+N" holds (tests read them).
    top_pill_w: f32 = 0,
    top_active_x: ?f32 = null,
    top_hidden: usize = 0,
};

pub const Name = struct {
    len: u8 = 0,
    buf: [96]u8 = undefined,

    pub fn get(n: *const Name) ?[]const u8 {
        return if (n.len == 0) null else n.buf[0..n.len];
    }

    pub fn set(n: *Name, id: []const u8) void {
        if (id.len > n.buf.len) return;
        @memcpy(n.buf[0..id.len], id);
        n.len = @intCast(id.len);
    }
};

pub const PaneDrawn = struct {
    shed: ?@import("top_bar_rules.zig").Shed = null,
    /// The workspace tab the shed was for: another tab starts afresh.
    ws: usize = 0,
    /// The title's left edge in the window, and its column's width.
    title_x: f32 = 0,
    title_w: f32 = 0,
    /// The chevron and close are drawn (at any opacity), and at what opacity.
    controls: bool = false,
    controls_opacity: f32 = 0,
    project: bool = false,
    computer: bool = false,
    /// The computer chip's opacity: it fades out in place before its room
    /// collapses.
    computer_opacity: f32 = 0,
    /// How far the title sits below the first line (`top_bar_rules.titleDy`,
    /// eased): 7 over an empty chip row, 0 above chips.
    title_dy: f32 = 0,
    /// The pane's slot box and body last frame: where a focus highlight
    /// slides from and to.
    slot_rect: ?ui.Rect = null,
    body_rect: ?ui.Rect = null,
    /// The "+N" chip's count and the loudest state it holds.
    more: usize = 0,
    more_state: @import("session_state.zig").State = .idle,
};

pub fn chatCount(a: *const App) usize {
    return if (a.tabs.layout()) |s| s.panes.items.len else 1;
}
pub fn hasHost(a: *const App) bool {
    if (!a.panels.host_open) return false;
    const github = @import("app_github_repository.zig");
    return !github.surface(a) or github.parentPane(a) != null;
}
/// Only a live local page beside a conversation shares its surface.
pub fn joinedPreview(a: *const App) bool {
    if (!hasHost(a) or layoutExpanded(a) != null) return false;
    const b = (a.panels.activeTab() orelse return false).browser orelse return false;
    return b.isLocalPreview();
}

pub fn hasFiles(a: *const App) bool {
    return a.panels.files_open;
}
/// An undersized GitHub split temporarily focuses a full-width outlet.
/// Widening restores the split; no saved shares or explicit zoom are changed.
pub fn layoutExpanded(a: *const App) ?Panel {
    if (a.view.strip.expanded) |panel| return panel;
    if (!a.view.chrome.compact_host or !hasHost(a)) return null;
    return if (a.view.strip.focused == .host) .host else .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
}

pub fn count(a: *const App) usize {
    return chatCount(a) + @intFromBool(hasHost(a)) + @intFromBool(hasFiles(a));
}
pub fn same(a: Panel, b: Panel) bool {
    return switch (a) {
        .chat => |ix| switch (b) {
            .chat => |other| ix == other,
            else => false,
        },
        .host => b == .host,
        .files => b == .files,
    };
}
pub fn active(a: *const App) Panel {
    return switch (a.view.strip.focused) {
        .chat => .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 },
        .host => if (hasHost(a)) .host else .{ .chat = 0 },
        .files => if (hasFiles(a)) .files else .{ .chat = 0 },
    };
}
/// The pane whose project the picker changes: the focused chat's, also while
/// a host or Files tab beside it has the workspace's focus (#15).
pub fn pickerPanel(a: *const App) Panel {
    return .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
}
pub fn focus(a: *App, panel: Panel) void {
    const expanded = a.view.strip.expanded != null;
    switch (panel) {
        .chat => |ix| {
            const zoomed = if (a.tabs.layout()) |s| s.zoomed else false;
            a.focusPane(ix);
            if (zoomed) {
                if (a.tabs.layout()) |s| s.zoomed = true;
            }
        },
        .host, .files => {},
    }
    a.view.strip.focused = panel;
    if (expanded) a.view.strip.expanded = panel;
    a.redraw();
}

/// Mutate before labels are built: parked drafts may own the strings that a
/// previous frame used. Never close them while building that frame's nodes.
pub fn settle(a: *App) void {
    const action = a.view.strip.pending orelse return;
    a.view.strip.pending = null;
    switch (action) {
        .focus => |p| focus(a, p),
        .new => |p| newTab(a, p),
        .close => |p| {
            focus(a, p);
            switch (p) {
                .chat => a.closePanel(),
                .host => {
                    a.panels.host_open = false;
                },
                .files => {
                    a.panels.files_open = false;
                },
            }
            a.view.strip.expanded = null;
            a.view.strip.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
        },
        .zoom => |p| {
            if (a.view.strip.expanded) |expanded| {
                if (same(expanded, p)) a.view.strip.expanded = null else a.view.strip.expanded = p;
            } else a.view.strip.expanded = p;
            focus(a, p);
            if (p == .chat) {
                if (a.tabs.layout()) |s| s.zoomed = a.view.strip.expanded != null;
                a.rememberTabs();
            }
        },
        .split_right, .split_down => |p| {
            focus(a, p);
            splitChoosingDestination(a, if (action == .split_right) .horizontal else .vertical);
        },
        .move_left, .move_right => |p| {
            focus(a, p);
            if (p == .chat) {
                a.tabs.movePane(action == .move_right);
                a.rememberTabs();
                const moved: Panel = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
                a.view.strip.focused = moved;
                if (a.view.strip.expanded != null) a.view.strip.expanded = moved;
            }
        },
        .global_tab => |ix| {
            a.showTab(ix);
            a.view.strip.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
        },
        .close_global_tab => |ix| a.closeTabArchiving(ix),
        .panel_tab => |at| {
            focus(a, .{ .chat = at.pane });
            a.showPaneTab(at.tab);
        },
        .close_panel_tab => |at| {
            if (a.tabs.layout()) |s| if (at.pane < s.panes.items.len) {
                const group = &s.groups[at.pane];
                if (at.tab < group.items.items.len and at.tab != group.active) {
                    const closed_id = if (group.items.items[at.tab].chat) |id| a.gpa.dupe(u8, id) catch null else null;
                    defer if (closed_id) |x| a.gpa.free(x);
                    // Capture before removal, including inactive draft and position.
                    if (!a.tabs.closeBackgroundPaneTab(at.pane, at.tab)) return;
                    a.rememberTabs();
                    if (closed_id) |x| a.archiveClosed(x, a.settings.get(.archive_sessions_on_close));
                    a.redraw();
                    return;
                }
            };
            focus(a, .{ .chat = at.pane });
            a.closeArchiving(a.settings.get(.archive_sessions_on_close));
        },
        .host_tab => |ix| {
            focus(a, .host);
            panels.showTab(a, ix);
        },
        .close_host_tab => |ix| panels.closeTab(a, ix),
        .folder => |pick| folder: {
            const space = if (pick.index) |ix| (if (ix < a.spaces.items.len) a.spaces.items[ix].id else return) else null;
            focus(a, pick.panel);
            if (a.selected) |sel| {
                const cur_space = if (a.findChat(sel)) |ch| ch.space_id else null;
                const same_space = if (cur_space) |cs| (if (space) |sp| std.mem.eql(u8, cs, sp) else false) else space == null;
                if (same_space) break :folder;
                // A project pick on an established chat creates a fresh tab,
                // just like Cmd+T. Only a draft can change projects in place.
                const tab_count = a.tabs.items.items.len;
                a.newTab();
                if (a.tabs.items.items.len == tab_count) break :folder;
            }
            if (space == null) a.pickDraftDevice(a.draftDevice());
            a.select(null, space);
            a.new_no_project = space == null;
            if (space == null) {
                if (a.space) |old| a.gpa.free(old);
                a.space = null;
            }
        },
        .device => |pick| {
            if (pick.panel != .chat or pick.panel.chat >= chatCount(a)) return;
            focus(a, pick.panel);
            const wanted = pick.id[0..pick.len];
            if (a.selected) |sel| {
                const cur_dev = (if (a.findChat(sel)) |ch| ch.device_id else null) orelse a.device_id orelse "local";
                if (!std.mem.eql(u8, cur_dev, wanted)) {
                    a.tabs.setCurrent(null);
                    a.select(null, null);
                    a.pickDraftDevice(wanted);
                }
            } else {
                a.pickDraftDevice(wanted);
            }
        },
        .add_folder => |p| {
            focus(a, p);
            @import("app_project_setup.zig").openOnDevice(a, device(a, p));
        },
    }
    const motion = @import("motion_rules.zig");
    const menu_kind: motion.MenuKind = if (a.view.strip.menu) |m| switch (m) {
        .panel => .panel,
        .history => .history,
        .folder => .folder,
        .device => .device,
    } else .none;
    const focus_decision = motion.settleFocus(menu_kind, active(a) == .chat);
    if (focus_decision.focus_menu) {
        a.view.focus_composer = false;
        a.view.strip.focus_menu = true;
        if (focus_decision.search_focus) {
            a.view.strip.search_focus = true;
            a.view.strip.select_current = true;
        }
    } else if (focus_decision.focus_composer) {
        a.view.focus_composer = true;
    }
    a.redraw();
}
pub fn newTab(a: *App, panel: Panel) void {
    focus(a, panel);
    switch (panel) {
        .chat => @import("app_open_chooser.zig").open(a, .new_tab),
        .host => {
            a.panels.active = a.panels.tabs.items.len;
            a.redraw();
        },
        .files => {
            a.panels.host_open = true;
            a.panels.active = a.panels.tabs.items.len;
            a.view.strip.focused = .host;
            a.redraw();
        },
    }
}
/// Queue the stable routing ID, not a device-list index: a device watch can
/// replace/reorder its rows before the next frame applies a pointer action.
pub fn queueDevice(a: *App, panel: Panel, id: []const u8) void {
    var pick: DevicePick = .{ .panel = panel };
    if (id.len > pick.id.len) return a.setNotice("This device identifier is too long to select.");
    @memcpy(pick.id[0..id.len], id);
    pick.len = @intCast(id.len);
    queue(a, .{ .device = pick });
}

pub fn queue(a: *App, action: Action) void {
    a.view.strip.pending = action;
    a.view.strip.menu = null;
    a.redraw();
}
pub fn open(a: *App, menu: Menu, target: Panel, anchor: ?ui.Rect) void {
    @import("frame_profile.zig").note(a, switch (menu) {
        .panel => "strip-menu-panel",
        .history => "strip-menu-history",
        .folder => "strip-menu-folder",
        .device => "strip-menu-device",
    });
    a.view.focus_composer = false;
    a.view.strip.menu = menu;
    a.view.strip.footer_folder = false;
    a.view.strip.cursor = 0;
    a.view.strip.rows = 0;
    a.view.strip.focus_menu = true;
    a.view.strip.query.clear();
    // The project picker and the "+N" tab list open typing into their filter.
    a.view.strip.search_focus = menu == .folder or menu == .history;
    a.view.strip.history_pane = null;
    a.view.strip.select_current = menu == .folder;
    a.view.strip.search_scroll = 0;
    a.view.strip.reveal = true;
    a.view.strip.target = target;
    if (menu == .device) a.view.strip.device_anchor = anchor else a.view.strip.anchor = anchor;
    a.redraw();
}

pub fn toggleProjectPicker(a: *App) void {
    const state = &a.view.strip;
    if (state.menu == .folder) {
        state.menu = null;
        a.view.focus_composer = true;
        a.redraw();
        return;
    }
    a.view.filter_menu = false;
    a.view.more_menu = false;
    a.view.account_menu = false;
    a.view.space_menu = false;
    a.view.checkout_menu = false;
    a.view.ref_menu = false;
    a.view.star_menu = false;
    const target = pickerPanel(a);
    if (state.active_folder_anchor) |anchor| {
        open(a, .folder, target, anchor);
        state.footer_folder = false;
        return;
    }
    if (a.view.space_anchor) |anchor| {
        open(a, .folder, target, anchor);
        state.footer_folder = true;
        state.footer_second = false;
        return;
    }
    open(a, .folder, target, state.pane_header_anchor orelse state.active_tab_anchor);
    state.footer_folder = false;
}

/// Workspace focus shortcuts remain available while a folder search owns
/// text input. Dismiss it before transferring focus, so typing cannot land
/// in a hidden field or be swallowed by its former menu.
pub fn navigationKeys(c: *ui.Context, a: *App) bool {
    const state = &a.view.strip;
    var handled = true;
    if (c.shortcut(.{ .key = '[', .cmd = true })) {
        @import("frame_profile.zig").note(a, "cmd-[");
        a.stepPane(false);
        state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    } else if (c.shortcut(.{ .key = ']', .cmd = true })) {
        @import("frame_profile.zig").note(a, "cmd-]");
        a.stepPane(true);
        state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    } else if (c.shortcut(.{ .key = '[', .cmd = true, .shift = true })) {
        cycleFlatTab(a, false);
        state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    } else if (c.shortcut(.{ .key = ']', .cmd = true, .shift = true })) {
        cycleFlatTab(a, true);
        state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    } else if (c.shortcut(.{ .key = 'l', .cmd = true })) {
        state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    } else handled = false;
    if (!handled) {
        for (0..8) |slot| {
            if (c.shortcut(.{ .key = @as(u21, @intCast('1' + slot)), .ctrl = true })) {
                showTabAt(a, slot);
                state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
                handled = true;
                break;
            }
        }
        if (!handled and c.shortcut(.{ .key = '9', .ctrl = true })) {
            showTabAt(a, null);
            state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
            handled = true;
        }
    }
    if (!handled) {
        const arrows = [_]struct { u21, tabs.Direction }{ .{ ui.Shortcut.left, .left }, .{ ui.Shortcut.right, .right }, .{ ui.Shortcut.up, .up }, .{ ui.Shortcut.down, .down } };
        for (arrows) |arrow| if (c.shortcut(.{ .key = arrow[0], .cmd = true, .alt = true })) {
            a.focusToward(arrow[1]);
            state.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
            handled = true;
            break;
        };
    }
    if (!handled) return false;
    finishNavigation(c, a);
    return true;
}

/// ⌃1…⌃8: the tab at `slot` of the top row as it is drawn; null (⌃9) the
/// last one.
fn showTabAt(a: *App, slot: ?usize) void {
    const spec = @import("view_tab_strip_render.zig").rowSpec(a);
    const ix = slot orelse spec.n -| 1;
    if (ix >= spec.n) return;
    switch (spec.itemAt(ix)) {
        .global => |ws| a.showTab(ws),
        .panel => |pt| {
            focus(a, .{ .chat = pt.pane });
            a.showPaneTab(pt.tab);
        },
    }
}

/// How many tabs workspace tab `ws` has once it is on screen: a split is
/// one, else each of its chats has its own.
pub fn tabsIn(a: *const App, ws: usize) usize {
    if (ws >= a.tabs.splits.items.len) return 1;
    const s = a.tabs.splits.items[ws] orelse return 1;
    return if (s.panes.items.len > 1) 1 else s.groups[s.focus].count();
}

/// ⇧⌘] and ⇧⌘[ step round every tab (`Nano.TabNavModel.stepFlatTab`),
/// those a project folds away while another is on screen included: entering
/// it lands on its first chat going forward, its last going back.
fn cycleFlatTab(a: *App, forward: bool) void {
    const active_ws = a.tabs.active;
    var total: usize = 0;
    var cur: usize = 0;
    for (0..a.tabs.items.items.len) |ws| {
        const n = tabsIn(a, ws);
        if (ws == active_ws) cur = total + (if (n > 1) a.tabs.layout().?.groups[a.tabs.layout().?.focus].active else 0);
        total += n;
    }
    if (total < 2) return;
    var left: usize = @import("ux_rules.zig").TabNavModel.stepFlatTab(@intCast(total), @intCast(cur), forward);
    for (0..a.tabs.items.items.len) |ws| {
        const n = tabsIn(a, ws);
        if (left >= n) {
            left -= n;
            continue;
        }
        if (n > 1) return showTabIn(a, ws, left);
        return a.showTab(ws);
    }
}

/// Shows tab `ix` of the unsplit workspace tab `ws`.
fn showTabIn(a: *App, ws: usize, ix: usize) void {
    if (ws != a.tabs.active) {
        const s = a.tabs.splits.items[ws] orelse return a.showTab(ws);
        const group = s.groups[s.focus];
        const own = ix == group.active;
        const chat = if (own) a.tabs.items.items[ws] else group.items.items[ix].chat;
        // Opened by its chat, the way there is one step of the history.
        if (chat) |id| if (a.tabs.find(id)) |at| if (at.tab == ws and (if (at.panel_tab) |tab| tab == ix else own)) {
            const target = a.gpa.dupe(u8, id) catch return;
            defer a.gpa.free(target);
            return a.openChatInTab(target);
        };
        a.showTab(ws);
    }
    if (a.tabs.layout()) |s| focus(a, .{ .chat = s.focus });
    a.showPaneTab(ix);
}

/// A menu's field must release keyboard ownership before another workspace
/// destination is shown, including navigation through a saved custom chord.
pub fn finishNavigation(c: *ui.Context, a: *App) void {
    a.view.strip.menu = null;
    a.view.strip.pending_folder = null;
    c.changed = false;
    a.view.focus_composer = true;
    a.redraw();
}

pub fn keys(c: *ui.Context, a: *App) void {
    const state = &a.view.strip;
    if (state.menu == null) return;
    const view_mod = @import("view.zig");
    if (c.shortcut(.{ .key = ui.Shortcut.escape }) or (state.menu == .folder and view_mod.boundShortcut(c, a, "openProjectPicker"))) {
        state.menu = null;
        c.focus = 0;
        a.view.focus_composer = true;
        a.redraw();
    } else if (view_mod.boundShortcut(c, a, "openProjectPicker")) {
        toggleProjectPicker(a);
    } else if (view_mod.boundShortcut(c, a, "newSession") or c.shortcut(@import("shortcuts.zig").new_chat_fallback)) {
        state.menu = null;
        state.pending_folder = null;
        a.newTab();
    } else if (c.shortcut(.{ .key = 'w', .cmd = true })) {
        state.menu = null;
        state.pending_folder = null;
        a.closeByShortcut();
    } else if (view_mod.boundShortcut(c, a, "splitTerminal")) {
        if (!a.tabs.canSplit(.horizontal)) return;
        state.menu = null;
        splitChoosingFolder(a, .horizontal);
    } else if (view_mod.boundShortcut(c, a, "splitTerminalDown")) {
        if (!a.tabs.canSplit(.vertical)) return;
        state.menu = null;
        splitChoosingFolder(a, .vertical);
    } else if (state.rows > 0) {
        // Both current project-picker layouts pin two actions after the
        // projects. Shift+Down jumps to that first action, not the next row.
        if (state.menu == .folder and c.shortcut(.{ .key = ui.Shortcut.down, .shift = true })) {
            state.cursor = state.rows -| 2;
            state.reveal = true;
        }
        // The shared menu cursor's steps (view_menu_kit.zig), as every menu's.
        const mk = @import("view_menu_kit.zig");
        if (c.shortcut(.{ .key = ui.Shortcut.down })) {
            state.cursor = mk.step(state.cursor, state.rows, .down).cursor orelse 0;
            state.reveal = true;
        }
        if (c.shortcut(.{ .key = ui.Shortcut.up })) {
            state.cursor = mk.step(state.cursor, state.rows, .up).cursor orelse 0;
            state.reveal = true;
        }
        if (c.shortcut(.{ .key = ui.Shortcut.enter })) state.activate = true;
    }
}

/// ⌘D inherits the source pane's destination and is ready for typing.
/// Choosing a project belongs to the new-tab flow, not a split.
pub fn splitChoosingFolder(a: *App, axis: tabs.Axis) void {
    @import("frame_profile.zig").note(a, if (axis == .horizontal) "cmd-d" else "cmd-shift-d");
    const before = chatCount(a);
    a.splitPane(axis);
    if (chatCount(a) <= before) return;
    const pane = a.tabs.layout().?.focus;
    a.view.strip.focused = .{ .chat = pane };
    a.view.strip.pending_folder = null;
    a.view.strip.menu = null;
    a.view.strip.expanded = null;
    a.view.focus_composer = true;
    a.redraw();
}

/// An explicit "Split right/down" in the panel menu asks for the destination
/// first; the pane is created with that computer and folder already selected.
pub fn splitChoosingDestination(a: *App, axis: tabs.Axis) void {
    focus(a, active(a));
    if (a.tabs.canSplit(axis) and !a.splitHasRoom(axis)) return a.refuseSplit();
    @import("app_open_chooser.zig").open(a, if (axis == .horizontal) .split_right else .split_down);
}

pub fn offerSplitFolder(c: *ui.Context, a: *App, panel: Panel, anchor: ?ui.Rect) void {
    const pane = a.view.strip.pending_folder orelse return;
    if (panel != .chat or panel.chat != pane) return;
    const layout = a.tabs.layout() orelse {
        a.view.strip.pending_folder = null;
        return;
    };
    if (layout.focus != pane or a.view.strip.menu != null) {
        a.view.strip.pending_folder = null;
        return;
    }
    const host = device(a, panel);
    var any = false;
    for (a.spaces.items) |space| {
        if (host) |id| {
            const dev = space.device_id orelse continue;
            if (!std.mem.eql(u8, dev, id)) continue;
        }
        any = true;
        break;
    }
    if (!any) {
        a.view.strip.pending_folder = null;
        a.view.focus_composer = true;
        return;
    }
    const at = anchor orelse {
        c.frameIn(0);
        return;
    };
    a.view.strip.pending_folder = null;
    open(a, .folder, panel, at);
}

pub fn chatId(a: *const App, pane: usize) ?[]const u8 {
    if (a.tabs.layout()) |s| return if (pane == s.focus) a.selected else if (pane < s.panes.items.len) s.panes.items[pane] else null;
    return a.selected;
}
pub fn title(a: *const App, panel: Panel) []const u8 {
    return switch (panel) {
        .chat => |ix| if (chatId(a, ix)) |id| (if (a.findChat(id)) |chat| @import("view_sidebar.zig").chatLabel(chat) else "Conversation") else "New tab",
        .host => blk: {
            const tab = a.panels.activeTab() orelse break :blk "New tab";
            const label = hostTitle(a, tab);
            // The source button already names the file. Use the document
            // title as soon as WebKit provides one. Menu rows keep the name.
            if (tab.browser) |b| if (b.design_path) |path| {
                if (std.mem.eql(u8, label, std.fs.path.basename(path))) break :blk "Preview";
            };
            break :blk label;
        },
        .files => "Files",
    };
}
pub fn hostTitle(a: *const App, owned: panels.Tab) []const u8 {
    const tab = owned.surface();
    return if (tab.kind == .git) "Git history" else if (tab.kind == .github) "GitHub" else if (tab.kind == .tool_access) "Tool access" else if (tab.kind == .artifacts) "Artifacts" else if (tab.agent) |agent| agent.title else if (tab.browser) |browser| browser.title.text() else if (tab.kind == .diffs) a.panels.diffTabTitle() else std.fs.path.basename(tab.path);
}
pub fn glyph(a: *const App, panel: Panel) icons.Name {
    return switch (panel) {
        .chat => .@"chat-round-line",
        .files => .folder,
        .host => if (a.panels.activeTab()) |tab| switch (tab.kind) {
            .browser => .globe,
            .file => .document,
            .diffs => .list,
            .git => .@"git-branch",
            .github => .@"github-mark",
            .subagent => .bot,
            .tool_access => .widget,
            .artifacts => .@"file-code",
        } else .plus,
    };
}
pub fn device(a: *const App, panel: Panel) ?[]const u8 {
    const id = switch (panel) {
        .chat => |ix| chatId(a, ix),
        .host => if (@import("app_github_repository.zig").surface(a)) a.panels.github_repository.owner else a.selected,
        .files => a.selected,
    };
    if (id) |chat| if (a.findChat(chat)) |ch| return ch.device_id;
    if (panel == .chat) if (a.tabs.layout()) |s| {
        if (panel.chat != s.focus and panel.chat < s.drafts.items.len) {
            if (s.drafts.items[panel.chat]) |draft| {
                if (!draft.no_project) {
                    if (parkedSpace(a, draft)) |space| if (space.device_id) |host| return host;
                }
                return draft.device orelse a.device_id;
            }
            return a.device_id;
        }
    };
    return a.draftDevice();
}
pub fn deviceLabel(a: *const App, id: ?[]const u8) []const u8 {
    return @import("strip_device.zig").label(id, a.device_id, a.devices.items, a.cloud_sandboxes.list);
}
pub const Folder = struct { name: []const u8, changeable: bool, space_id: ?[]const u8 = null };
pub fn folder(a: *const App, panel: Panel) ?Folder {
    const pane = switch (panel) {
        .chat => |ix| ix,
        else => return null,
    };
    if (chatId(a, pane)) |id| {
        const ch = a.findChat(id) orelse return null;
        const space = a.findSpace(ch.space_id) orelse return .{ .name = rules.projectLabel(ch.cwd), .changeable = true };
        return .{ .name = space.name, .changeable = true, .space_id = space.id };
    }
    if (a.tabs.layout()) |s| if (pane != s.focus and pane < s.drafts.items.len) {
        const draft = s.drafts.items[pane] orelse return .{ .name = rules.home_folder, .changeable = true };
        const space = parkedSpace(a, draft);
        return .{ .name = if (space) |sp| sp.name else rules.home_folder, .changeable = true, .space_id = if (space) |sp| sp.id else null };
    };
    const agent = @import("app_agent.zig");
    if (agent.newChatSpace(a)) |sp| return .{ .name = sp.name, .changeable = true, .space_id = sp.id };
    return .{ .name = agent.draftFolder(a), .changeable = true };
}
fn parkedSpace(a: *const App, draft: tabs.Draft) ?workspace.Space {
    if (draft.no_project) return null;
    if (a.findSpace(draft.space)) |space| return space;
    for (a.spaces.items) |space| {
        if (draft.device) |id| {
            const host = space.device_id orelse continue;
            if (!std.mem.eql(u8, host, id)) continue;
        }
        return space;
    }
    return null;
}

/// The loudest session state among a pane's tabs (session_state.zig), so a
/// tab says what the sidebar row of its session says.
pub fn attention(a: *const App, panel: Panel) status_view.Loudest {
    const pane = switch (panel) {
        .chat => |ix| ix,
        else => return .{},
    };
    var out: status_view.Loudest = .one(a, chatId(a, pane));
    if (a.tabs.layout()) |s| {
        if (pane < s.panes.items.len) for (s.groups[pane].items.items) |tab| out.take(a, tab.chat);
    }
    return out;
}
/// The explicit attention shortcut visits requesting tabs in panel order;
/// streaming alone never changes focus or creates an attention marker.
pub fn nextAttention(a: *App) void {
    const s = a.tabs.layout() orelse return;
    const total = s.panes.items.len;
    const start = s.focus + 1;
    for (0..total) |offset| {
        const pane = (start + offset) % total;
        const group = &s.groups[pane];
        for (0..group.count()) |ix| {
            const chat = if (ix == group.active) chatId(a, pane) else group.items.items[ix].chat;
            const id = chat orelse continue;
            if (!@import("session_state.zig").wantsYou(status_view.ofId(a, id))) continue;
            focus(a, .{ .chat = pane });
            if (ix != group.active) a.showPaneTab(ix);
            return;
        }
    }
}

pub fn tabCount(a: *const App, panel: Panel) usize {
    return switch (panel) {
        .chat => |ix| if (a.tabs.layout()) |s| s.groups[ix].count() else a.tabs.items.items.len,
        .host => blk: {
            var visible: usize = 0;
            for (a.panels.tabs.items) |tab| {
                if (tab.agent) |agent| if (!agent.belongsTo(a.selected)) continue;
                if (tab.browser) |browser| if (!browser.belongsTo(a.selected)) continue;
                visible += 1;
            }
            break :blk visible;
        },
        .files => 1,
    };
}
/// Desktop's toggle + history + mode, then 10+4px control clearance. The two
/// collapsed controls' 56 points ride the seam tween instead of
/// flipping on `sidebar_open` at the ⌘B press, so opening the sidebar can
/// never teleport the lane backwards before the first tween frame.
pub fn leftInset(a: *const App) f32 {
    const controls = @import("motion_rules.zig").stripLeftInset(
        a.view.sidebar_width,
        a.settings.sidebarWidth(),
        a.view.settings_open,
        false, // Updates use the trailing toolbar, never the navigation cluster.
    );
    // Match the clearance above the selected tab at the rounded sidebar edge.
    return @max(chrome.zen_gutter, controls);
}

pub const rendering = @import("view_tab_strip_render.zig");
pub const draw = rendering.draw;
pub const menus = @import("view_tab_strip_menus.zig").draw;

test {
    _ = @import("panel_chrome.zig");
    _ = @import("strip_device.zig");
    _ = @import("strip_folder_search.zig");
    _ = @import("tests_ui_tab_strip.zig");
    _ = @import("tests_ui_strip_folder_search.zig");
    _ = @import("tests_ui_strip_devices.zig");
}
