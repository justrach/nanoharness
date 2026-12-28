//! Browse-style minimal full-screen chrome over pure #000000 black:
//! - Sidebar and Tabs share the leading edge of the caption when space allows.
//! - Borderless 28pt pane caption strip above each card (Split.swift) showing chat/project/branch/device
//!   or interactive folder/computer pickers on draft panes, plus subtle swap/expand/close & ⌘K controls.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const project_style = @import("view_project_appearance.zig");
const kit = @import("view_kit.zig");
const status_view = @import("view_status.zig");
const tip = @import("view_tooltip.zig");
const chrome = @import("panel_chrome.zig");
const tabs = @import("tabs.zig");
const strip = @import("view_tab_strip.zig");
const shortcuts = @import("shortcuts.zig");
const footer_view = @import("view_session_footer.zig");
const sidebar = @import("view_sidebar.zig");
const palette_view = @import("view_palette.zig");
const App = @import("app.zig").App;

const phi: f32 = 1.618;
pub const left_edge_px: f32 = 8.0;
pub const left_dwell_s: f64 = 0.14;
pub const left_grace_s: f64 = 0.28;

/// Pure #000000 black bezel palette for borderless attached fullscreen
/// sidebars and Settings navigation, preserving the user's accent while
/// keeping opaque neutral foregrounds/fills so `.alpha()` and `.mix()` compose
/// cleanly without light-mode bleed.
pub fn sidebarColors(a: *const App, app_k: theme.Colors) theme.Colors {
    _ = app_k;
    var sk = @import("view_settings_appearance.zig").withAccent(theme.colors(true), a);
    sk.dark = true;
    sk.frosted = false;
    sk.background = ui.Color.black;
    sk.shell = ui.Color.black;
    sk.sidebar = ui.Color.black;
    sk.card = ui.Color.hex(0x111111);
    sk.panel = ui.Color.hex(0x111111);
    sk.raised = ui.Color.hex(0x141414);
    sk.composer = ui.Color.hex(0x141414);
    sk.text = ui.Color.hex(0xEDEDED);
    sk.muted = ui.Color.hex(0x9A9A9A);
    sk.faint = ui.Color.hex(0x636363);
    sk.subline = ui.Color.hex(0x737373);
    sk.border = ui.Color.white.alpha(0.12);
    sk.border_strong = ui.Color.white.alpha(0.20);
    sk.hover = ui.Color.white.alpha(0.09);
    sk.active = ui.Color.white.alpha(0.14);
    sk.selected = ui.Color.white.alpha(0.12);
    sk.tone = ui.Color.white;
    return sk;
}

fn knownDevice(a: *const App, id: ?[]const u8) bool {
    const want = id orelse return false;
    for (a.devices.items) |d| if (std.mem.eql(u8, d.id, want)) return true;
    return false;
}

pub fn clearLeftPeek(a: *App) void {
    a.view.fs_left_peek = false;
    a.view.fs_left_peek_w = 0;
    a.view.fs_left_peek_tween = null;
    a.view.fs_left_edge_at = null;
    a.view.fs_left_leave_at = null;
    a.view.fs_left_need_exit = false;
}

pub fn dismissLeftPeek(a: *App) void {
    a.view.fs_left_peek = false;
    a.view.fs_left_edge_at = null;
    a.view.fs_left_leave_at = null;
    a.view.fs_left_need_exit = true;
}

pub fn updatePeek(c: *ui.Context, a: *App) void {
    // After the shortcuts have read it, before this frame's headers are built.
    a.view.strip.pane_header_anchor = null;
    if (!a.view.full_screen) return;
    if (!a.view.fs_top_peek) {
        a.view.strip.workspace_left_at = null;
        a.view.strip.workspace_wait_for_hover = false;
    } else if (strip.rendering.workspacePeekExpired(c, a, chrome.header_height)) {
        a.view.fs_top_peek = false;
        a.redraw();
    }
    if (a.view.fs_left_need_exit and (c.input.mouse.x > left_edge_px + 4 or a.view.sidebar_open)) {
        a.view.fs_left_need_exit = false;
    }
    // Escape must remain effective even with the pointer still on the edge.
    // The temporary sidebar floats over the chat. Its dock button and
    // the space above it belong to the sidebar, even during its slide.
    const left = if (a.view.fs_left_peek) a.settings.sidebarWidth() else a.view.fs_left_peek_w;
    const at_edge = c.input.mouse.x >= @max(chrome.fsTabsX(a.view.sidebar_width) + tabs_width, left) and
        strip.rendering.atWorkspaceEdge(c, a, c.size.w);
    const entered = at_edge and !a.view.strip.workspace_edge_inside;
    a.view.strip.workspace_edge_inside = at_edge;
    if (entered and !a.view.fs_top_peek and
        c.input.window_active and !c.input.down and
        !c.input.pressed and
        !c.input.released and
        !a.view.palette.open and
        !a.view.settings_open and
        a.view.strip.menu == null)
    {
        a.view.fs_top_peek = true;
        clearLeftPeek(a);
        a.redraw();
        return;
    }

    const blocked = a.view.sidebar_open or a.view.fs_top_peek or a.view.palette.open or a.view.tab_overview.open or a.view.settings_open or a.view.strip.menu != null;
    if (blocked) {
        if (a.view.fs_left_peek or a.view.fs_left_edge_at != null or a.view.fs_left_leave_at != null) {
            a.view.fs_left_peek = false;
            a.view.fs_left_edge_at = null;
            a.view.fs_left_leave_at = null;
        }
        return;
    }

    if (!a.view.fs_left_peek) {
        if (a.view.fs_left_need_exit) {
            a.view.fs_left_edge_at = null;
            return;
        }
        const in_edge = !c.input.pressed and
            !c.input.released and
            c.input.mouse.x >= 0 and
            c.input.mouse.x <= left_edge_px and
            c.input.mouse.y >= chrome.fs_top_inset and
            c.input.mouse.y <= c.size.h - chrome.zen_gutter;
        if (in_edge) {
            if (a.view.fs_left_edge_at) |since| {
                const elapsed = c.time - since;
                if (elapsed >= left_dwell_s) {
                    a.view.fs_left_peek = true;
                    a.view.fs_left_edge_at = null;
                    a.view.fs_left_leave_at = null;
                    a.redraw();
                } else {
                    c.frameIn(@floatCast(@max(0.016, left_dwell_s - elapsed)));
                }
            } else {
                a.view.fs_left_edge_at = c.time;
                c.frameIn(@floatCast(left_dwell_s));
            }
        } else {
            a.view.fs_left_edge_at = null;
        }
        return;
    }

    const holding = a.view.filter_menu or
        a.view.more_menu or
        a.view.chat_menu.open or
        a.view.search.focus or
        a.view.menus.ctx_at != null or
        a.view.dialogs.rename != null or
        a.view.dialogs.delete != null;
    const side_w = a.settings.sidebarWidth();
    const over = holding or (c.input.mouse.x >= 0 and c.input.mouse.x <= side_w + 12 and c.input.mouse.y >= 0 and c.input.mouse.y <= c.size.h);
    if (c.input.pressed and !over) {
        a.view.fs_left_peek = false;
        a.view.fs_left_leave_at = null;
        a.redraw();
    } else if (over) {
        a.view.fs_left_leave_at = null;
    } else if (a.view.fs_left_leave_at) |left_at| {
        const elapsed = c.time - left_at;
        if (elapsed >= left_grace_s) {
            a.view.fs_left_peek = false;
            a.view.fs_left_leave_at = null;
            a.redraw();
        } else {
            c.frameIn(@floatCast(@max(0.016, left_grace_s - elapsed)));
        }
    } else {
        a.view.fs_left_leave_at = c.time;
        c.frameIn(@floatCast(left_grace_s));
    }
}

const tabs_width: f32 = 58;
const exit_room: f32 = 38;

fn tabsRoom(a: *const App) f32 {
    return chrome.fsTabsX(a.view.sidebar_width) + tabs_width + 4 - a.view.chrome.x;
}

/// Only the outermost captions give up room for the window controls.
/// Below this limit a draft cannot fit two icon pickers and its actions.
pub fn needsNavigationRow(a: *const App) bool {
    if (a.view.settings_open) return false;
    if (strip.hasHost(a) or strip.hasFiles(a)) return true;
    const frame = a.view.chrome;
    if (a.tabs.layout()) |s| {
        if (s.axis == .horizontal and !s.zoomed and strip.layoutExpanded(a) == null and s.panes.items.len > 1) {
            const shares = s.shares.items;
            const first = chrome.paneWidth(frame.chat_width, shares, 0, 0, chrome.zen_gutter);
            const last = chrome.paneWidth(frame.chat_width, shares, shares.len - 1, 0, chrome.zen_gutter);
            return first - tabsRoom(a) < 190 or last - exit_room < 190;
        }
    }
    return frame.chat_width - tabsRoom(a) - exit_room < 252;
}

pub fn drawTabsButton(c: *ui.Context, a: *App) void {
    if (!a.view.full_screen or a.view.fs_top_peek or a.view.settings_open) return;
    const x = a.view.sidebar_width;
    const width = c.size.w - x;
    if (width < 160) return;
    // Preserve clicks on the old bezel shortcut. Use a real hit target
    // so releasing a drag that began in the transcript cannot activate it.
    if (!a.view.palette.open and !a.view.tab_overview.open and a.view.strip.menu == null and !leftPeekCovers(a)) {
        ui.key(c, "fullscreen-top-handle");
        const bezel = ui.div(c).fixed().offset(x + (width - 96) / 2, 0).size(96, chrome.fs_handle_h).layer(3);
        defer bezel.end();
        if (bezel.clicked()) {
            a.view.fs_top_peek = true;
            a.redraw();
            return;
        }
    }
    const dk = theme.colors(true);
    const hidden = strip.rendering.offScreenState(a).state;
    const label = strip.rendering.attentionName(c, "Show tabs and controls", hidden);
    ui.key(c, "fullscreen-tabs");
    const button = tip.on(ui.div(c).fixed().offset(chrome.fsTabsX(x), 8)
        .size(tabs_width, 28).row().gap(5).center().rounded(6).layer(3).control(), dk, .{
        .text = label,
        .look = .tab,
        .delay = tip.delayFor(.full_screen),
    });
    defer button.end();
    const ink = ui.Color.white.alpha(if (button.hovered()) 1 else 0.84);
    if (button.hovered()) _ = button.bg(ui.Color.white.alpha(0.12));
    if (@import("control_behavior.zig").activate(c, button, dk, label, true, false)) {
        clearLeftPeek(a);
        a.view.fs_top_peek = true;
        a.view.strip.workspace_wait_for_hover = !button.hovered();
        a.redraw();
    }
    ui.text(c, "Tabs", .{ .size = 12, .line_height = 16, .weight = .medium, .color = ink });
    icons.icon(c, .@"alt-arrow-down", 11, ink, 0);
    strip.rendering.attentionDot(c, dk, hidden, tabs_width - 8, 3);
}

pub fn drawLeftHandle(c: *ui.Context, a: *App) void {
    if (!a.view.full_screen or a.view.sidebar_open or a.view.fs_top_peek or a.view.fs_left_peek or a.view.fs_left_peek_w > 0.5 or a.view.palette.open or a.view.tab_overview.open) return;
    if (c.size.h < 180) return;
    const dk = theme.colors(true);
    const y = @max(chrome.fs_top_inset, (c.size.h - 96) / 2);
    ui.key(c, "fullscreen-left-handle-bar");
    const bar = ui.div(c).fixed().offset(0, y).size(10, 96).row().itemsCenter().layer(3);
    defer bar.end();
    ui.key(c, "fullscreen-left-handle");
    const hit = tip.on(ui.div(c).size(10, 96).center().control(), dk, .{
        .text = tip.withKey(c, &a.settings, "Show sidebar", "toggleSidebar"),
        .look = .tab,
        .delay = tip.delayFor(.full_screen),
        .beside = true,
    });
    defer hit.end();
    const emphasis = std.math.clamp(ui.motion.springNumber(c, "bezel-emphasis", if (hit.hovered()) 1 else 0, .spatial, .fast), 0, 1);
    ui.div(c).size(2.5 + 0.5 * emphasis, 44 + 14 * emphasis).rounded(2)
        .bg(ui.Color.white.alpha(0.24 + 0.31 * emphasis)).end();
    if (hit.clicked()) {
        clearLeftPeek(a);
        a.view.sidebar_open = true;
        a.redraw();
    }
}

/// The peek's own slide, before anything draws it (`view.zig`, after the
/// seam's). A peek that ⌘B docks stays where it is, and finishes coming in,
/// while the canvas slides out from under it.
pub fn stepLeftPeek(c: *ui.Context, a: *App) void {
    const docking = a.view.sidebar_open and a.view.sidebar_tween != null and a.view.fs_left_peek_w > 0.5;
    if (!a.view.full_screen or a.view.settings_open or (a.view.sidebar_open and !docking)) {
        if (a.view.fs_left_peek_w > 0 or a.view.fs_left_peek) clearLeftPeek(a);
        return;
    }
    const side_w = a.settings.sidebarWidth();
    const target_w: f32 = if (a.view.fs_left_peek or docking) side_w else 0;
    if (c.reduced_motion or c.reduce_motion) {
        a.view.fs_left_peek_w = target_w;
        a.view.fs_left_peek_tween = null;
        return;
    }
    if (@import("app.zig").SidebarTween.step(
        &a.view.fs_left_peek_tween,
        &a.view.fs_left_peek_w,
        target_w,
        c.time,
        a.window != null and !a.offscreen,
        c.motion_scheme.spatial(.default),
    )) {
        c.frame_in = null;
        c.animationFrame();
    }
}

/// Whether the peek is what shows the sidebar. It is drawn once: by the
/// peek while that reaches further than the docked slot, else by the slot.
pub fn leftPeekCovers(a: *const App) bool {
    return a.view.full_screen and a.view.fs_left_peek_w > @max(0.5, a.view.sidebar_width);
}

/// The sidebar's toggle (⌘B, or the button in the peek) over a peek: shown
/// whole or partway in, it stays. Hiding one that was docking tucks it away
/// from where it is, and waits for the pointer to leave the edge.
pub fn togglingSidebar(a: *App) void {
    if (!a.view.full_screen or a.view.fs_left_peek_w <= 0.5) return clearLeftPeek(a);
    if (a.view.sidebar_open) return dismissLeftPeek(a);
    a.view.fs_left_edge_at = null;
    a.view.fs_left_leave_at = null;
}

pub fn drawLeftPeek(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!leftPeekCovers(a)) return;
    const side_w = a.settings.sidebarWidth();
    ui.key(c, "fullscreen-left-peek-panel");
    const panel = kit.shadowLg(
        ui.div(c).fixed().offset(0, 0).size(a.view.fs_left_peek_w, c.size.h)
            .bg(ui.Color.black).clip().layer(4),
    );
    defer panel.end();
    {
        const content = ui.div(c).absolute()
            .offset(@min(@as(f32, 0), a.view.fs_left_peek_w - side_w), 0)
            .w(@max(side_w, a.view.fs_left_peek_w))
            .hFull();
        defer content.end();
        sidebar.sidebar(c, a, k);
    }
    ui.div(c).absolute().offset(@max(0, a.view.fs_left_peek_w - 1), 0).size(1, c.size.h)
        .bg(ui.Color.white.alpha(0.10 * std.math.clamp(1 - a.view.sidebar_width / @max(@as(f32, 1), a.view.fs_left_peek_w), 0, 1))).end();
}

pub fn drawTopPeek(c: *ui.Context, a: *App, strip_layout: strip.rendering.Layout, pane_widths: *const [tabs.max_panes]?f32) void {
    if (!a.view.full_screen) return;
    defer navigationEnds(c, a);
    if (!a.view.fs_top_peek) return;
    const dk = theme.colors(true);

    // Click anywhere below the floating peek bar to tuck it back into the bezel.
    ui.key(c, "fullscreen-top-peek-scrim");
    const scrim = ui.div(c).fixed().offset(0, chrome.header_height).size(c.size.w, @max(0, c.size.h - chrome.header_height)).layer(1);
    defer scrim.end();
    if (scrim.clicked()) {
        a.view.fs_top_peek = false;
        a.redraw();
        return;
    }

    const bar_x = a.view.sidebar_width;
    const bar_w = @max(0, c.size.w - bar_x);
    ui.key(c, "fullscreen-top-peek-backdrop");
    {
        const bg = ui.div(c).fixed().offset(bar_x, 0).size(bar_w, chrome.header_height).column().bg(ui.Color.black).layer(2);
        defer bg.end();
        ui.spacer(c);
        ui.div(c).wFull().h(1).bg(ui.Color.white.alpha(0.10)).end();
    }

    strip.draw(c, a, dk, strip_layout, pane_widths);
}

/// Both buttons stay put when the tabs open. While the sidebar is on
/// screen its own toggle occupies the upper left corner.
fn navigationEnds(c: *ui.Context, a: *App) void {
    const dk = theme.colors(true);
    const bar_x = a.view.sidebar_width;
    if (!a.view.sidebar_open and !a.view.settings_open and !a.view.fs_left_peek and a.view.fs_left_peek_w < 0.5 and bar_x < 0.5) {
        ui.key(c, "fullscreen-sidebar-toggle");
        const hidden = strip.rendering.sidebarState(c.alloc(), a).state;
        const name = strip.rendering.attentionName(c, "Show sidebar", hidden);
        const button = tip.on(ui.div(c).fixed().offset(8, 5).size(32, 32).center().rounded(6)
            .hover(ui.Color.white.alpha(0.14)).layer(3).control(), dk, .{
            .text = tip.withKey(c, &a.settings, name, "toggleSidebar"),
            .look = .tab,
            .delay = tip.delayFor(.full_screen),
        });
        defer button.end();
        if (@import("control_behavior.zig").activate(c, button, dk, name, true, false)) {
            clearLeftPeek(a);
            a.view.sidebar_open = true;
            a.view.fs_top_peek = false;
            a.redraw();
        }
        icons.icon(c, .@"sidebar-minimalistic-left", 16, ui.Color.white.alpha(0.80), 0);
        strip.rendering.attentionDot(c, dk, hidden, 22, 4);
    }

    const exit = chrome.fsExitTarget(c.size.w, bar_x);
    ui.key(c, "fullscreen-peek-exit");
    var exit_btn = tip.on(
        ui.div(c).fixed().offset(exit.x, exit.y).size(exit.w, exit.h).center().layer(3).control(),
        dk,
        .{ .text = tip.withChord(c, exit_label, shortcuts.full_screen), .look = .tab, .delay = tip.delayFor(.full_screen) },
    );
    const clicked = @import("control_behavior.zig").activate(c, exit_btn, dk, exit_label, true, false);
    defer exit_btn.end();
    const hot = exit_btn.hovered();
    {
        // The visible chip, 24 pt as the sidebar toggle opposite; its 32 pt
        // target is the box around it.
        const chip = ui.div(c).size(24, 24).center().rounded(6).bg(ui.Color.white.alpha(if (hot) 0.16 else 0.08));
        defer chip.end();
        icons.icon(c, exit_icon, 13, ui.Color.white.alpha(if (hot) 0.92 else 0.75), 0);
    }
    if (clicked) a.setFullScreen(false);
}

/// The same control stays available while switching tabs.
const exit_label = "Exit full screen";
const exit_icon: icons.Name = .@"collapse-arrows";

/// The project picker is open on this pane's header (not a footer chip's).
fn pickerOpenAt(a: *const App, pane_ix: usize) bool {
    const state = &a.view.strip;
    return state.menu == .folder and !state.footer_folder and strip.same(state.target, .{ .chat = pane_ix });
}

/// Where the project picker opens for the focused chat in full screen. An
/// open picker follows it through a resize.
fn projectAnchor(c: *ui.Context, a: *App, pane_ix: usize, id: u64) void {
    const r = c.rects.get(id) orelse return;
    a.view.strip.pane_header_anchor = r;
    if (pickerOpenAt(a, pane_ix)) a.view.strip.anchor = r;
}

const focus_space: f32 = 5 + 6;

/// Which of a split's panes has the keys. White, as its title is: a
/// coloured dot in these bars means a chat wants the person.
fn focusDot(c: *ui.Context, shown: bool) void {
    // Preserve the gap and the following controls' hit targets on focus.
    ui.div(c).size(5, 5).rounded(2.5).bg(if (shown) ui.Color.white.alpha(0.78) else .transparent).end();
}

// A folder alone cannot identify two chats in the same checkout, or two
// different checkouts that happen to have the same last path component.
fn repeatedFolder(a: *const App, pane_ix: usize, name: []const u8) bool {
    for (0..strip.chatCount(a)) |ix| {
        if (ix == pane_ix or strip.chatId(a, ix) == null) continue;
        const peer = strip.folder(a, .{ .chat = ix }) orelse continue;
        if (std.mem.eql(u8, peer.name, name)) return true;
    }
    return false;
}

pub fn chatHeader(
    c: *ui.Context,
    a: *App,
    k: theme.Colors,
    pane_ix: usize,
    chat_id: ?[]const u8,
    width: f32,
    focused: bool,
    is_split: bool,
) void {
    const dk = theme.colors(true);
    const across = if (a.tabs.layout()) |s| s.axis == .horizontal else true;
    const inline_nav = a.view.chrome.y == chrome.fs_top_inset;
    const left = if (inline_nav and (!is_split or pane_ix == 0)) tabsRoom(a) else 0;
    const right = if (inline_nav and (!is_split or (if (across) pane_ix + 1 == strip.chatCount(a) else pane_ix == 0))) exit_room else 0;
    const browser = @import("view_browser.zig");
    const available = @max(0, width - left - right);
    const launcher = if (chat_id != null and (!is_split or focused)) browser.launcherWidth(a) else 0;
    // Keep room for the caption before reserving a website label or port.
    const icon_only = launcher > 0 and available - launcher - 6 < 300;
    const preview_w = if (icon_only) kit.hit_target else launcher;
    const pane_w = @max(0, available - (if (preview_w > 0) preview_w + 6 else 0));
    ui.key(c, c.print("fs-caption-{d}", .{pane_ix}));
    const caption = ui.div(c).row().wFull().h(chrome.fs_pane_header_h).pl(left).pr(right).itemsCenter();
    defer caption.end();
    ui.key(c, c.print("fs-pane-header-{d}", .{pane_ix}));
    const bar = ui.div(c).row().grow().w(0).h(chrome.fs_pane_header_h).px(6).gap(6).itemsCenter().clip();
    defer bar.end();
    const row_hot = bar.hovered();

    if (chat_id) |cid| {
        const chat = a.findChat(cid);
        const space = if (chat) |ch| a.findSpace(ch.space_id) else null;

        var proj_icon: icons.Name = if (chat != null) .folder else .@"chat-round-line";
        var proj_name: ?[]const u8 = null;
        var proj_tip: ?[]const u8 = null;
        var checkout: footer_view.Checkout = .local;
        if (space) |sp| {
            if (chat) |ch| checkout = if (sp.git) footer_view.checkoutOf(ch, sp) else .local;
            if (sp.git and checkout != .local) proj_icon = .@"folder-with-files";
            proj_name = sp.name;
            const path = if (chat) |ch| (ch.cwd orelse sp.path) else sp.path;
            proj_tip = if (sp.git) c.print("{s} \u{00b7} {s}", .{ checkout.label(), path }) else path;
        } else if (chat) |ch| if (ch.cwd) |cwd| if (cwd.len > 0) {
            proj_name = @import("rules.zig").projectLabel(cwd);
            proj_tip = cwd;
        };

        const branch: ?[]const u8 = if (space) |sp|
            (if (sp.git and chat != null) (chat.?.row_branch orelse chat.?.branch) else null)
        else
            null;
        const dev_id: ?[]const u8 = if (chat) |ch| ch.device_id else null;
        const is_remote = if (dev_id) |did| (if (a.device_id) |local| !std.mem.eql(u8, did, local) else true) else false;
        const device_name: ?[]const u8 = if ((is_remote or pane_w >= 620) and knownDevice(a, dev_id)) strip.deviceLabel(a, dev_id) else null;
        const title: []const u8 = if (chat) |ch| sidebar.chatLabel(ch) else "Conversation";

        const trailing_w: f32 = if (is_split) 74 else 128;
        const proj_style: ui.TextStyle = .{ .size = 11, .line_height = 14, .weight = .medium };
        const meta_style: ui.TextStyle = .{ .size = 10.5, .line_height = 14 };
        // Keep the project visible in every split. Only secondary context
        // (branch and computer) depends on which pane has focus.
        const focus_chips = focused or !is_split;
        const focused_dev: ?[]const u8 = if (a.selected) |sel| (if (a.findChat(sel)) |fc| fc.device_id else null) else null;
        const dev_differs = if (dev_id) |d| (if (focused_dev) |f| !std.mem.eql(u8, d, f) else true) else false;
        // One baseline in the 28-point strip. In tight splits the folder
        // takes the title slot and the complete context stays on hover.
        const compact = is_split and available < 400 and proj_name != null;
        const caption_label = if (compact) proj_name.? else title;
        const shared = compact and repeatedFolder(a, pane_ix, caption_label);
        const show_proj = !compact and proj_name != null and pane_w >= 240;
        const proj_max: f32 = if (show_proj) @min(@min(130, pane_w * 0.24), @ceil(c.text.width(proj_name.?, proj_style))) else 0;
        const proj_w: f32 = if (proj_max > 0) proj_max + 20 else 0;
        const show_branch = !compact and branch != null and pane_w >= 390 and focus_chips;
        const branch_max: f32 = if (show_branch) @min(@min(135, pane_w * 0.22), @ceil(c.text.width(branch.?, meta_style))) else 0;
        const branch_w: f32 = if (branch_max > 0) branch_max + 26 else 0;
        const show_device = (!compact or (pane_w >= 300 and !shared)) and device_name != null and (is_remote or pane_w >= 620) and (focus_chips or dev_differs);
        const device_max: f32 = if (show_device) @min(@min(120, pane_w * 0.18), @ceil(c.text.width(device_name.?, meta_style))) else 0;
        const device_w: f32 = if (device_max > 0) device_max + 24 else 0;
        // The session's state after its title, as a tab and its row show it;
        // apart from the focus dot, so the two never read as one.
        const state = status_view.ofId(a, cid);
        const state_w: f32 = if (state == .idle) 0 else 13 + 6;
        const title_style: ui.TextStyle = .{
            .size = if (compact) 12 else 11.5,
            .line_height = 15,
            .weight = if (focused) .semibold else if (compact) .medium else .regular,
            .color = ui.Color.white.alpha(if (focused) 0.95 else if (compact) 0.74 else 0.55),
        };
        const fixed = 12 + trailing_w + focus_space + state_w + proj_w + branch_w + device_w;
        const room = @max(0, pane_w - fixed - (if (is_split) @as(f32, 2) else 12));
        const label_w = @ceil(c.text.width(caption_label, title_style));
        // Give the words and the session state priority over the folder
        // icon. If the folder repeats, share one line with the chat title.
        const appearance = if (space) |sp| project_style.get(a, sp.id) else null;
        const show_icon = !compact or (!shared and label_w + 19 <= room) or (appearance != null and room >= 64);
        const words = if (show_icon) @max(0, room - 19) else room;
        const title_max = if (shared) @min(label_w, @floor(words * 0.5)) else words;

        {
            const lead = ui.div(c).row().grow().w(0).gap(6).itemsCenter().clip().control();
            defer lead.end();
            if (focused) projectAnchor(c, a, pane_ix, c.node(lead.index).id);
            focusDot(c, focused and is_split);
            if (show_icon) project_style.glyph(c, dk, appearance, 12.5, proj_icon, ui.Color.white.alpha(if (focused) 0.78 else 0.45));
            var title_wrap = ui.div(c).row().grow().w(0).itemsCenter().clip();
            if (compact) {
                const path = proj_tip orelse caption_label;
                const hint = if (device_name) |dn|
                    c.print("{s} · {s} · {s}", .{ title, dn, path })
                else
                    c.print("{s} · {s}", .{ title, path });
                title_wrap = tip.on(title_wrap, dk, .{ .text = hint, .look = .tab });
            } else if (label_w > title_max) title_wrap = tip.on(title_wrap, dk, .{ .text = title, .look = .tab });
            {
                defer title_wrap.end();
                kit.ellipsisText(c, caption_label, title_style, title_max);
                if (shared) {
                    ui.div(c).w(6).end();
                    kit.ellipsisText(c, title, .{
                        .size = 11.5,
                        .line_height = 15,
                        .color = ui.Color.white.alpha(if (focused) 0.8 else 0.62),
                    }, words - title_max - 6);
                }
                if (state != .idle) ui.div(c).w(6).end();
                _ = status_view.glyph(c, k, state, .{ .box = 13, .dot = 6, .surface = .caption, .chat = cid });
            }
            if (proj_max > 0) if (proj_name) |pn| {
                var pchip = ui.div(c).row().h(18).px(5).gap(4).itemsCenter().rounded(4)
                    .bg(ui.Color.white.alpha(if (focused) 0.085 else 0.05)).clip();
                if (proj_tip) |pt| pchip = tip.on(pchip, dk, .{ .text = pt, .look = .tab });
                defer pchip.end();
                if (focused) projectAnchor(c, a, pane_ix, c.node(pchip.index).id);
                kit.ellipsisText(c, pn, .{
                    .size = 11,
                    .line_height = 14,
                    .weight = .medium,
                    .color = ui.Color.white.alpha(if (focused) 0.78 else 0.48),
                }, proj_max);
            };
            if (branch_max > 0) if (branch) |br| {
                var bchip = ui.div(c).row().h(18).px(5).gap(3).itemsCenter().rounded(4)
                    .bg(ui.Color.white.alpha(if (focused) 0.08 else 0.045)).clip();
                if (proj_tip) |pt| bchip = tip.on(bchip, dk, .{ .text = pt, .look = .tab });
                defer bchip.end();
                icons.icon(c, .@"git-branch", 10.5, ui.Color.white.alpha(if (focused) 0.68 else 0.42), 0);
                kit.ellipsisText(c, br, .{
                    .size = 10.5,
                    .line_height = 14,
                    .color = ui.Color.white.alpha(if (focused) 0.72 else 0.45),
                }, branch_max);
            };
            if (device_max > 0) if (device_name) |dn| {
                const dchip = ui.div(c).row().h(18).px(4).gap(3).itemsCenter().clip();
                defer dchip.end();
                icons.icon(c, .monitor, 10.5, ui.Color.white.alpha(if (focused) 0.65 else 0.42), 0);
                kit.ellipsisText(c, dn, .{
                    .size = 10.5,
                    .line_height = 14,
                    .color = ui.Color.white.alpha(if (focused) 0.72 else 0.45),
                }, device_max);
            };
            if (!focused and lead.clicked()) strip.queue(a, .{ .focus = .{ .chat = pane_ix } });
        }
    } else {
        // Draft pane: explicit clickable project & computer pills on the black bezel strip.
        const target: strip.Panel = .{ .chat = pane_ix };
        const proj = strip.folder(a, target);
        const proj_name = if (proj) |f| f.name else @import("rules.zig").home_folder;
        const computer = strip.deviceLabel(a, strip.device(a, target));
        // Leave both controls and all three split actions reachable after
        // docking. Each pill has 12 pt padding, a 10 pt arrow and 4 pt gap.
        const trailing_w: f32 = if (is_split) 3 * 22 + 2 * 2 else 128;
        const pill_room = @floor((pane_w - 12 - focus_space - 3 * 6 - trailing_w) / 2);
        const labels = pill_room >= 60;
        const icons_visible = pill_room >= 92 or !labels;
        const pill_chrome: f32 = 12 + 10 + 4 + (if (icons_visible) @as(f32, 11 + 4) else 0);
        const chip_cap = if (labels) pill_room - pill_chrome else 0;

        focusDot(c, focused and is_split);
        {
            ui.key(c, c.print("fs-draft-folder-{d}", .{pane_ix}));
            var fpill = tip.on(
                ui.div(c).row().h(20).px(6).gap(4).itemsCenter().rounded(5)
                    .bg(ui.Color.white.alpha(if (focused) 0.12 else 0.06))
                    .hover(ui.Color.white.alpha(0.18)).control(),
                dk,
                .{ .text = if (labels) "Choose project / folder" else c.print("Choose project · {s}", .{proj_name}), .look = .tab },
            );
            defer fpill.end();
            const frect = c.rects.get(c.node(fpill.index).id);
            if (focused) if (frect) |r| {
                a.view.strip.active_folder_anchor = r;
                if (pickerOpenAt(a, pane_ix)) a.view.strip.anchor = r;
            };
            if (icons_visible) project_style.glyph(c, dk, if (proj) |f| project_style.get(a, f.space_id) else null, 11, .folder, ui.Color.white.alpha(if (focused) 0.85 else 0.55));
            kit.ellipsisText(c, proj_name, .{
                .size = 11.5,
                .line_height = 14,
                .weight = .medium,
                .color = ui.Color.white.alpha(if (focused) 0.92 else 0.62),
            }, chip_cap);
            icons.icon(c, .@"alt-arrow-down", 10, ui.Color.white.alpha(0.55), 0);
            if (fpill.clicked()) {
                const state = &a.view.strip;
                if (state.menu == .folder and !state.footer_folder and strip.same(state.target, target)) {
                    state.menu = null;
                } else {
                    if (!focused) strip.queue(a, .{ .focus = target });
                    strip.open(a, .folder, target, frect);
                }
            }
        }
        {
            ui.key(c, c.print("fs-draft-device-{d}", .{pane_ix}));
            var dpill = tip.on(
                ui.div(c).row().h(20).px(6).gap(4).itemsCenter().rounded(5)
                    .bg(ui.Color.white.alpha(if (focused) 0.10 else 0.05))
                    .hover(ui.Color.white.alpha(0.16)).control(),
                dk,
                .{ .text = if (labels) "Choose computer / runtime host" else c.print("Choose computer · {s}", .{computer}), .look = .tab },
            );
            defer dpill.end();
            const drect = c.rects.get(c.node(dpill.index).id);
            if (focused and a.view.strip.menu != .device) if (drect) |r| {
                a.view.strip.device_anchor = r;
            };
            if (icons_visible) icons.icon(c, .monitor, 11, ui.Color.white.alpha(if (focused) 0.80 else 0.52), 0);
            kit.ellipsisText(c, computer, .{
                .size = 11,
                .line_height = 14,
                .color = ui.Color.white.alpha(if (focused) 0.84 else 0.55),
            }, chip_cap);
            icons.icon(c, .@"alt-arrow-down", 10, ui.Color.white.alpha(0.50), 0);
            if (dpill.clicked()) {
                const state = &a.view.strip;
                if (state.menu == .device and strip.same(state.target, target)) {
                    state.menu = null;
                } else {
                    if (!focused) strip.queue(a, .{ .focus = target });
                    strip.open(a, .device, target, drect);
                }
            }
        }
        const gap_fill = ui.div(c).row().grow().w(0).hFull().control();
        gap_fill.end();
        if (!focused and gap_fill.clicked()) strip.queue(a, .{ .focus = target });
    }

    if (preview_w > 0) {
        browser.drawLauncher(c, a, dk, icon_only, chrome.fs_pane_header_h);
    }
    trailingControls(c, a, dk, pane_ix, focused, is_split, row_hot);
}

fn trailingControls(
    c: *ui.Context,
    a: *App,
    dk: theme.Colors,
    pane_ix: usize,
    focused: bool,
    is_split: bool,
    row_hot: bool,
) void {
    if (is_split) {
        const op: f32 = if (focused or row_hot) 1.0 else 0.35;
        const actions = ui.div(c).row().gap(2).itemsCenter().opacity(op);
        defer actions.end();
        const target: strip.Panel = .{ .chat = pane_ix };
        ui.key(c, c.print("fs-pane-swap-{d}", .{pane_ix}));
        if (darkIconButton(
            c,
            dk,
            if (pane_ix == 0) .@"alt-arrow-right" else .@"alt-arrow-left",
            22,
            11,
            "Swap split sides",
            false,
        )) {
            strip.queue(a, if (pane_ix == 0) .{ .move_right = target } else .{ .move_left = target });
        }
        ui.key(c, c.print("fs-pane-zoom-{d}", .{pane_ix}));
        if (darkIconButton(
            c,
            dk,
            .@"expand-arrows",
            22,
            10.5,
            tip.withChord(c, if (a.view.strip.expanded != null) "Restore panes" else "Just this pane", shortcuts.zoom_pane),
            a.view.strip.expanded != null,
        )) {
            strip.queue(a, .{ .zoom = target });
        }
        ui.key(c, c.print("fs-pane-close-{d}", .{pane_ix}));
        if (darkIconButton(c, dk, .close, 22, 10.5, tip.withChord(c, "Close this pane", shortcuts.close_pane), false)) {
            strip.queue(a, .{ .close = target });
        }
        return;
    }

    const actions = ui.div(c).row().gap(4).itemsCenter();
    defer actions.end();
    {
        ui.key(c, "fullscreen-header-palette-trigger");
        var kbd_buf: [32]u8 = undefined;
        const kbd = shortcuts.chordBadge(&kbd_buf, shortcuts.command_palette);
        var btn = tip.on(
            ui.div(c).row().h(20).px(6).center().rounded(5).bg(ui.Color.white.alpha(0.10)).hover(ui.Color.white.alpha(0.18)).control(),
            dk,
            .{ .text = "Command switcher (tabs, sessions, commands)", .look = .tab },
        );
        defer btn.end();
        ui.text(c, kbd, .{ .size = 11, .line_height = 11 * phi, .weight = .medium, .color = ui.Color.white.alpha(0.80) });
        if (btn.clicked()) palette_view.toggle(a, .preserve_tabs);
    }
    ui.key(c, "fullscreen-header-overview");
    if (darkIconButton(c, dk, .widget, 22, 11.5, tip.withChord(c, "Tab overview", shortcuts.tab_overview), false)) {
        @import("view_tab_overview.zig").toggle(a);
    }
    ui.key(c, "fullscreen-header-split");
    if (darkIconButton(c, dk, .@"split-columns", 22, 11.5, tip.withKey(c, &a.settings, "Split pane right", "splitTerminal"), false)) {
        strip.splitChoosingFolder(a, .horizontal);
    }
}

pub fn hostHeader(c: *ui.Context, a: *App, focused: bool) void {
    const dk = theme.colors(true);
    ui.key(c, "fs-host-header");
    const bar = ui.div(c).row().wFull().h(chrome.fs_pane_header_h).px(6).gap(6).itemsCenter().clip();
    defer bar.end();
    {
        const lead = ui.div(c).row().grow().w(0).gap(6).itemsCenter().clip().control();
        defer lead.end();
        focusDot(c, focused and strip.chatCount(a) > 1);
        icons.icon(c, strip.glyph(a, .host), 12.5, ui.Color.white.alpha(if (focused) 0.78 else 0.45), 0);
        ui.text(c, strip.title(a, .host), .{
            .size = 11.5,
            .line_height = 15,
            .weight = if (focused) .semibold else .regular,
            .color = ui.Color.white.alpha(if (focused) 0.90 else 0.55),
        });
        if (!focused and lead.clicked()) strip.queue(a, .{ .focus = .host });
    }
    // Several tabs: their count opens the window's own panel menu, and the
    // close takes the one on screen, as the panel's tab does in a window.
    const count = strip.tabCount(a, .host);
    if (count > 1 and a.panels.active < a.panels.tabs.items.len) {
        const control = @import("control_behavior.zig");
        {
            ui.key(c, "fs-host-tabs");
            const open = a.view.strip.menu == .panel and strip.same(a.view.strip.target, .host);
            const name = c.print("{d} open tabs", .{count});
            const button = tip.on(ui.div(c).row().h(chrome.fs_pane_header_h).minW(32).px(6).gap(3).center().rounded(5)
                .hover(ui.Color.white.alpha(0.12)).control(), dk, .{ .text = if (open) "" else name, .look = .tab, .delay = tip.delayFor(.full_screen) });
            defer button.end();
            const ink = ui.Color.white.alpha(if (button.hovered() or open) 0.92 else 0.58);
            ui.text(c, c.print("{d}", .{count}), .{ .size = 11, .line_height = 14, .weight = .medium, .tabular = true, .color = ink });
            icons.icon(c, .@"alt-arrow-down", 10, ink, 0);
            if (control.activate(c, button, dk, name, true, open)) {
                if (open) a.view.strip.menu = null else strip.open(a, .panel, .host, c.rects.get(c.node(button.index).id));
            }
        }
        ui.key(c, "fs-host-close-tab");
        const close = tip.on(ui.div(c).row().size(32, chrome.fs_pane_header_h).center().rounded(5)
            .hover(ui.Color.white.alpha(0.12)).control(), dk, .{ .text = tip.withChord(c, "Close tab", shortcuts.close_pane), .look = .tab, .delay = tip.delayFor(.full_screen) });
        defer close.end();
        icons.icon(c, .close, 10.5, ui.Color.white.alpha(if (close.hovered()) 0.92 else 0.58), 0);
        if (control.activate(c, close, dk, "Close tab", true, false)) strip.queue(a, .{ .close_host_tab = a.panels.active });
        return;
    }
    ui.key(c, "fs-host-close");
    if (darkIconButton(c, dk, .close, 22, 10.5, tip.withKey(c, &a.settings, "Close panel", "toggleChanges"), false)) {
        strip.queue(a, .{ .close = .host });
    }
}

pub fn filesHeader(c: *ui.Context, a: *App, focused: bool) void {
    const dk = theme.colors(true);
    ui.key(c, "fs-files-header");
    const bar = ui.div(c).row().wFull().h(chrome.fs_pane_header_h).px(6).gap(6).itemsCenter().clip();
    defer bar.end();
    {
        const lead = ui.div(c).row().grow().w(0).gap(6).itemsCenter().clip().control();
        defer lead.end();
        focusDot(c, focused and strip.chatCount(a) > 1);
        icons.icon(c, .folder, 12.5, ui.Color.white.alpha(if (focused) 0.78 else 0.45), 0);
        ui.text(c, "Files", .{
            .size = 11.5,
            .line_height = 15,
            .weight = if (focused) .semibold else .regular,
            .color = ui.Color.white.alpha(if (focused) 0.90 else 0.55),
        });
        if (!focused and lead.clicked()) strip.queue(a, .{ .focus = .files });
    }
    ui.key(c, "fs-files-close");
    if (darkIconButton(c, dk, .close, 22, 10.5, tip.withKey(c, &a.settings, "Close files panel", "toggleFiles"), false)) {
        strip.queue(a, .{ .close = .files });
    }
}

pub fn settingsHeader(c: *ui.Context, a: *App) void {
    _ = a;
    ui.key(c, "fs-settings-header");
    const bar = ui.div(c).row().wFull().h(chrome.fs_pane_header_h).px(6).gap(6).itemsCenter().clip();
    defer bar.end();
    icons.icon(c, .@"settings-minimalistic", 12.5, ui.Color.white.alpha(0.75), 0);
    ui.text(c, "Settings", .{ .size = 11.5, .line_height = 15, .weight = .semibold, .color = ui.Color.white.alpha(0.90) });
    // No close button here: the Settings sidebar's Back (or Escape) is the
    // one way out in every layout, full screen included.
}

fn darkIconButton(
    c: *ui.Context,
    dk: theme.Colors,
    icon_name: icons.Name,
    box_size: f32,
    icon_size: f32,
    help: []const u8,
    on: bool,
) bool {
    var b = tip.on(
        ui.div(c).row().size(box_size, box_size).center().rounded(5)
            .bg(if (on) ui.Color.white.alpha(0.14) else .transparent)
            .hover(ui.Color.white.alpha(0.12))
            .control(),
        dk,
        .{ .text = help, .look = .tab, .delay = tip.delayFor(.full_screen) },
    );
    defer b.end();
    const hot = b.hovered();
    icons.icon(c, icon_name, icon_size, ui.Color.white.alpha(if (on or hot) 0.92 else 0.58), 0);
    return b.clicked();
}
