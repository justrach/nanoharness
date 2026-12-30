//! Painting for the unified lane; geometry and mutations live separately.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const project_style = @import("view_project_appearance.zig");
const kit = @import("view_kit.zig");
const status_view = @import("view_status.zig");
const chrome = @import("panel_chrome.zig");
const tabs = @import("tabs.zig");
const strip = @import("view_tab_strip.zig");
const tip = @import("view_tooltip.zig");
const shortcuts = @import("shortcuts.zig");
const caption = @import("window_chrome.zig");
const panel_chrome = @import("view_panel_chrome.zig");
const bar = @import("top_bar_rules.zig");
const tbm = @import("top_bar_motion.zig");
const session_state = @import("session_state.zig");
const workspace = @import("workspace.zig");
const accounts = @import("accounts.zig");
const model_picker = @import("model_picker.zig");
const tab_parts = @import("tab_parts.zig");

const tab_gap: f32 = @floatFromInt(bar.tab_gap);

const light_tab_shadow = [_]ui.Shadow{
    .{ .color = .{ .a = 0.08 }, .y = 1, .blur = 2.5 },
};
const dark_tab_shadow = [_]ui.Shadow{
    .{ .color = .{ .a = 0.30 }, .y = 1, .blur = 3.0 },
};

pub const TabVisual = struct {
    bg: ui.Color,
    border: ?ui.Color,
    shadows: []const ui.Shadow,
    fg: ui.Color,
    icon: ui.Color,
    weight: ui.Weight,
};

pub fn tabStyle(k: theme.Colors, active: bool, hovered: bool) TabVisual {
    if (active) {
        const bg = if (!k.dark)
            (if (k.frosted) ui.Color.white.alpha(0.86) else panel_chrome.zenPageBg(k))
        else
            (if (k.frosted) ui.Color.white.alpha(0.14) else @import("themes.zig").over(k.shell.alpha(1), k.text.alpha(0.12)));
        return .{
            .bg = bg,
            .border = k.ink(if (k.dark) 0.16 else 0.14),
            .shadows = if (k.dark) &dark_tab_shadow else &light_tab_shadow,
            .fg = k.text,
            .icon = k.text,
            .weight = .medium,
        };
    }
    return .{
        .bg = .transparent,
        .border = null,
        .shadows = &.{},
        .fg = if (hovered) k.text else k.muted,
        .icon = if (hovered) k.text else k.muted,
        .weight = .regular,
    };
}

fn applyTabBox(div: ui.Div, k: theme.Colors, vis: TabVisual, active: bool) ui.Div {
    var box = div.bg(vis.bg);
    if (vis.border) |b| box = box.border(b).borderW(1);
    if (vis.shadows.len > 0) box = box.shadows(vis.shadows);
    if (!active) box = box.hover(k.hover);
    return box;
}

pub const Layout = struct {
    /// The workspace it is for, and that workspace's panes.
    workspace: usize = 0,
    panes: usize = 0,
    targets: [tabs.max_panes + 2]strip.Panel = undefined,
    widths: [tabs.max_panes + 2]f32 = undefined,
    count: usize = 0,
    left: f32,
    right: f32 = 0,
    columns: bool = false,
    pane_row: bool = false,
    inline_headers: ?HeaderBand = null,
};

// Keep a draggable gap before the workspace switcher. The other end of
// the band starts after the platform caption and navigation buttons.
const HeaderBand = struct { x: f32, width: f32, switcher_x: f32 = 0 };
const switcher_size: f32 = 32;

fn inlineBand(a: *const App, widths: []const f32, left: f32, right: f32) ?HeaderBand {
    if (widths.len < 2) return null;
    const frame = a.view.chrome;
    // The compact rail ends below this row. Its width is already in frame.x.
    const start = @max(0, a.view.sidebar_width + left - frame.x);
    const end = right + switcher_size + 8;
    // The two outside headers also need a usable destination row when
    // drafting. The pane body minimum alone can truncate both labels.
    const min_width: f32 = @floatFromInt(2 * bar.tab_min_w);
    // Keep the grid button fixed beside the window controls. Give up
    // spare drag space before dropping both titles to a second row.
    const gap = @min(24, widths[widths.len - 1] - end - min_width);
    // An Expressive opening briefly travels past the dock. Let the labels
    // give up those few points without moving the whole chat down a row.
    const overshoot: f32 = if (a.view.sidebar_tween) |tw|
        if (tw.from < tw.to) @max(0, a.view.sidebar_width - tw.to) else 0
    else
        0;
    if (widths[0] - start + overshoot < min_width or gap + overshoot < 8) return null;
    return .{
        .x = frame.x + start,
        .width = frame.width - start - end - @max(8, gap),
        .switcher_x = frame.x + frame.width - end,
    };
}

pub fn showSidePanelToggle(a: *const App) bool {
    return !a.view.settings_open and (strip.hasHost(a) or a.panels.tabs.items.len > 0);
}

pub fn trailingModeButtonsWidth(a: *const App) f32 {
    if (a.view.settings_open) return 0;
    const vu = @import("view_updates.zig");
    const ux_m = @import("ux_rules.zig").UiMode3;
    const mode: ux_m.UiMode = switch (a.settings.uiMode()) {
        .zen => .zen,
        .developer => .developer,
        .design => .design,
    };
    const policy = ux_m.profileOf(mode);
    const tm = vu.trailingMetrics(a);
    const eff_cnt = ux_m.effectiveTrailingCount(mode, false, tm.avail, tm.last_slot);
    if (policy.shows_dev_trailing_toggles and eff_cnt >= 3) return 28 + 6 + 28;
    return 0;
}

/// Each 24pt button and its 6pt gap take only space the sidebar has released.
/// The toggle itself stays anchored to the trailing edge.
pub fn captionToolsWidth(a: *const App) f32 {
    return std.math.clamp(a.settings.sidebarWidth() - a.view.sidebar_width, 0, 60);
}

pub fn utilityWidth(a: *const App) f32 {
    const caption_controls = usesWindowedChatCaption(a);
    const widths = [_]f32{
        if (@import("view_sandbox_strip.zig").toolbarVisible(a)) @import("view_sandbox_strip.zig").toolbar_width else 0,
        if (@import("builtin").os.tag == .macos) @import("view_browser.zig").switchPreviewWidth(a) else if (@import("app_previews.zig").topbarVisible(a)) @import("app_previews.zig").topbar_width else 0,
        @import("view_updates.zig").topbarUpdatesWidth(a),
        trailingModeButtonsWidth(a),
        if (showSidePanelToggle(a)) 28 else 0,
        if (caption_controls) 24 + captionToolsWidth(a) else 0,
    };
    var total: f32 = 0;
    for (widths) |w| if (w > 0) {
        total += w + (if (total > 0) @as(f32, 6) else 0);
    };
    return total;
}

fn trailingReserve(a: *const App) f32 {
    const width = utilityWidth(a);
    // In fullscreen the strip shows only in the top peek, whose Exit full
    // screen sits at the bar's trailing edge: the strip stops short of it.
    const exit: f32 = if (a.view.full_screen) chrome.fs_exit_reserve else 0;
    return (if (width > 0) width + 10 else 0) + exit;
}

/// A side-by-side split shows one heading per pane. They share the
/// window's title bar when its controls leave room at both ends.
pub fn paneRowShown(a: *const App) bool {
    if (a.view.settings_open) return false;
    const s = a.tabs.layout() orelse return false;
    return s.axis == .horizontal and !s.zoomed and strip.layoutExpanded(a) == null and s.panes.items.len > 1;
}

pub fn windowedPeekOpen(a: *const App) bool {
    return !a.view.full_screen and paneRowShown(a) and a.view.strip.workspace_peek == a.tabs.active;
}

pub fn dismissWindowedPeek(a: *App) void {
    a.view.strip.workspace_peek = null;
    a.view.strip.workspace_edge_inside = true;
    a.view.strip.workspace_wait_for_hover = false;
    a.view.strip.workspace_left_at = null;
}

/// A maximized window can meet the screen edge at exactly y=0. Ignore
/// the initial (0,0) sample until a pointer actually enters the workspace.
pub fn atWorkspaceEdge(c: *const ui.Context, a: *const App, right: f32) bool {
    const p = c.input.mouse;
    return p.y >= 0 and p.y <= 2.5 and (p.x > 0 or p.y > 0) and
        p.x >= a.view.sidebar_width and p.x < right;
}

/// The pointer can brush past the strip on its way to a control. Schedule
/// a single wake-up and cancel the dismissal on re-entry, menu use or drag.
pub fn workspacePeekExpired(c: *ui.Context, a: *App, bottom: f32) bool {
    const state = &a.view.strip;
    const mouse = c.input.mouse;
    const hover = mouse.y >= 0 and mouse.y <= bottom and mouse.x >= a.view.sidebar_width and mouse.x < c.size.w;
    if (hover) {
        state.workspace_wait_for_hover = false;
        // Leaving a blank part of the title bar needn't change the hot control.
        c.wants_moves = true;
    }
    if (hover or state.workspace_wait_for_hover or c.input.down or @import("view.zig").menuKeepsKeys(a)) {
        state.workspace_left_at = null;
        return false;
    }
    const since = state.workspace_left_at orelse c.time;
    const remaining = @import("view_fullscreen_chrome.zig").left_grace_s - (c.time - since);
    if (remaining <= 0) {
        state.workspace_left_at = null;
        return true;
    }
    state.workspace_left_at = since;
    c.frameIn(@floatCast(@max(0.016, remaining)));
    return false;
}

pub fn updateWindowedPeek(c: *ui.Context, a: *App) void {
    const state = &a.view.strip;
    if (a.view.full_screen or !paneRowShown(a)) {
        state.workspace_peek = null;
        if (!a.view.full_screen or !a.view.fs_top_peek) state.workspace_wait_for_hover = false;
        // Fullscreen owns the edge latch and leave timer in that mode.
        if (!a.view.full_screen) {
            state.workspace_edge_inside = false;
            state.workspace_left_at = null;
        }
        return;
    }
    const mouse = c.input.mouse;
    const at_edge = atWorkspaceEdge(c, a, c.size.w - caption.trailing);
    const entered = at_edge and !state.workspace_edge_inside;
    state.workspace_edge_inside = at_edge;
    if (state.workspace_peek != a.tabs.active) state.workspace_peek = null;
    if (!windowedPeekOpen(a)) {
        state.workspace_wait_for_hover = false;
        state.workspace_left_at = null;
    }
    if (@import("view.zig").menuKeepsKeys(a)) {
        state.workspace_left_at = null;
        return;
    }
    if (windowedPeekOpen(a)) {
        // An editing event or press still reaches the underlying pane.
        const typing = c.focus != 0 and c.focus == a.view.composer_id and (c.input.chars.len > 0 or c.input.ops.len > 0);
        const bottom = a.view.chrome.y;
        const pane_press = c.input.pressed and (mouse.y >= bottom or mouse.x < a.view.sidebar_width);
        if (typing or pane_press or workspacePeekExpired(c, a, bottom)) {
            dismissWindowedPeek(a);
            a.redraw();
        }
    } else if (entered and c.input.window_active and !c.input.down and !c.input.released) {
        state.workspace_peek = a.tabs.active;
        a.redraw();
    }
}

fn windowedPeekHandle(c: *ui.Context, a: *App, k: theme.Colors, open: bool, band: ?HeaderBand) void {
    const begin = a.view.sidebar_width + @max(strip.leftInset(a), a.view.chrome.leading);
    const end = c.size.w - caption.trailing - trailingReserve(a);
    const text = "Workspace tabs";
    const style: ui.TextStyle = .{ .size = 12, .weight = theme.ui_medium_weight, .line_height = 16, .color = k.muted };
    const label_w = @ceil(c.text.width(text, style)) + 15 + 10 + 2 * 6 + 2 * 12;
    const labeled = band == null and end - begin >= label_w;
    const w = if (band != null) switcher_size else if (labeled) label_w else @min(switcher_size, end - begin);
    if (w < 20) return;
    const x = if (band) |b| b.switcher_x else begin;
    const label = if (open) "Hide workspace tabs" else "Show workspace tabs";
    const state = if (open) session_state.State.idle else hiddenWorkspacesState(a, a.tabs.active, a.tabs.active + 1).state;
    const needs_attention = session_state.wantsYou(state);
    const name = if (needs_attention) c.print("{s} · {s}", .{ label, session_state.look(state).label.? }) else label;
    ui.key(c, "windowed-workspace-peek-handle");
    const hit = tip.on(ui.div(c).fixed().offset(x, (chrome.header_height - 32) / 2)
        .size(w, 32).center().rounded(16).layer(3).control(), k, .{ .text = name, .look = .tab, .delay = tip.delayFor(.title_bar) });
    defer hit.end();
    if (@import("control_behavior.zig").activate(c, hit, k, name, true, open) and !@import("view.zig").menuKeepsKeys(a)) {
        if (open) {
            dismissWindowedPeek(a);
        } else {
            a.view.strip.workspace_peek = a.tabs.active;
            a.view.strip.workspace_wait_for_hover = !hit.hovered();
        }
        a.redraw();
    }
    if (hit.hovered() or open) _ = hit.bg(k.hover);
    _ = hit.row().gap(6);
    icons.icon(c, .widget, 15, if (open) k.accent else k.muted, 0);
    if (labeled) {
        ui.text(c, text, style);
        icons.icon(c, if (open) .@"alt-arrow-up" else .@"alt-arrow-down", 10, k.muted, 0);
    }
    attentionDot(c, k, state, w - 8, 3);
}

/// The dot on a button that hides chats, while one of them wants the
/// person. The button's name says it in words.
pub fn attentionDot(c: *ui.Context, k: theme.Colors, state: session_state.State, x: f32, y: f32) void {
    if (!session_state.wantsYou(state)) return;
    ui.div(c).absolute().offset(x, y).size(6, 6).rounded(3)
        .bg(status_view.color(k, session_state.look(state).role)).end();
}

/// A button's name while a chat it hides wants the person, else `base`.
pub fn attentionName(c: *ui.Context, base: []const u8, state: session_state.State) []const u8 {
    return switch (state) {
        .needs_you => c.print("{s}, a chat needs you", .{base}),
        .failed => c.print("{s}, a chat failed", .{base}),
        else => base,
    };
}

/// The chat the closed sidebar's button points at: of those it would list,
/// in any project, and that aren't on screen, one that needs the person,
/// else one that failed. Drawn on every frame, so it goes through the
/// session rows and the chats once each, and looks closely only at chats
/// whose run stopped for the person or whose transcript holds a question.
/// `frame` lasts until the frame is drawn.
pub fn sidebarState(frame: std.mem.Allocator, a: *const App) status_view.Loudest {
    var stopped: std.StringHashMapUnmanaged(workspace.Session) = .empty;
    for (a.sessions.items) |s| switch (s.status) {
        .awaiting_input, .errored => stopped.put(frame, s.chat_id, s) catch {},
        else => {},
    };
    var out: status_view.Loudest = .{};
    const now = a.nowMs();
    for (a.chats.items) |ch| {
        if (ch.archived or ch.parent_chat_id != null) continue;
        const row = stopped.get(ch.id);
        const question = @import("app_question.zig").needsInput(a, ch.id);
        if ((row == null and !question) or chatOnScreen(a, ch.id)) continue;
        const state = session_state.of(ch, row, a.sessions.outcomes.evidence(ch.id), question, a.optimistic.isStopping(ch.id), now);
        if (!session_state.wantsYou(state)) continue;
        if (session_state.rank(state) > session_state.rank(out.state)) out = .{ .state = state, .chat = ch.id };
        if (state == .needs_you) break;
    }
    return out;
}

fn chatOnScreen(a: *const App, id: []const u8) bool {
    if (a.selected) |open| if (std.mem.eql(u8, open, id)) return true;
    const s = a.tabs.layout() orelse return false;
    if (s.zoomed) return false;
    for (s.panes.items) |pane| if (pane) |shown| if (std.mem.eql(u8, shown, id)) return true;
    return false;
}

/// The loudest state among the open tabs' chats that aren't on screen:
/// other workspaces', a pane's other tabs', and the panes a zoomed one covers.
pub fn offScreenState(a: *const App) status_view.Loudest {
    var out = hiddenWorkspacesState(a, a.tabs.active, a.tabs.active + 1);
    if (a.tabs.active < a.tabs.splits.items.len) if (a.tabs.splits.items[a.tabs.active]) |s| {
        for (s.panes.items, 0..) |id, pane| {
            if (s.zoomed and pane != s.focus) out.take(a, id);
            const g = &s.groups[pane];
            for (g.items.items, 0..) |tab, ix| if (ix != g.active) out.take(a, tab.chat);
        }
    };
    return out;
}

pub fn layout(c: *ui.Context, a: *const App) Layout {
    const left = @max(strip.leftInset(a), a.view.chrome.leading);
    if (a.view.settings_open or strip.count(a) <= 1) return .{ .workspace = a.tabs.active, .panes = strip.chatCount(a), .left = left };
    const ws_gutter = chrome.zen_gutter;
    var targets: [tabs.max_panes + 2]strip.Panel = undefined;
    var widths: [tabs.max_panes + 2]f32 = undefined;
    var n: usize = 0;
    const split = a.tabs.layout();
    const github = @import("app_github_repository.zig");
    const child_parent = if (strip.hasHost(a) and github.surface(a)) github.parentPane(a) else null;
    for (0..strip.chatCount(a)) |ix| {
        // Every pane keeps its tab, in the focused outlet too: a pane that
        // isn't drawn is still named here, and clicking it brings it back
        // (#396). A pane yielded to GitHub keeps its header over its rail.
        targets[n] = .{ .chat = ix };
        widths[n] = if (split) |s| chrome.paneWidth(a.view.chrome.chat_width, s.shares.items, ix, a.view.chrome.yielded, ws_gutter) else a.view.chrome.chat_width;
        n += 1;
        if (child_parent != null and child_parent.? == ix) {
            targets[n] = .host;
            widths[n] = a.view.chrome.host_width;
            n += 1;
        }
    }
    if (strip.hasHost(a) and child_parent == null) {
        targets[n] = .host;
        widths[n] = a.view.chrome.host_width;
        n += 1;
    }
    if (strip.hasFiles(a)) {
        targets[n] = .files;
        widths[n] = a.view.chrome.files_width;
        n += 1;
    }
    const right = caption.trailing + trailingReserve(a);
    const in_row = (if (split) |s| s.axis == .horizontal and !s.zoomed else true) and strip.layoutExpanded(a) == null;
    var aligned: [tabs.max_panes + 2]f32 = undefined;
    // Columns align to the workspace body, which can start one compact
    // rail beyond the sidebar slide even when the sidebar is at zero.
    const columns = in_row and a.view.chrome.width <= c.size.w - a.view.chrome.x + 0.5 and
        chrome.columns(widths[0..n], a.view.chrome.x - a.view.sidebar_width, left, 8 + right, &aligned);
    return .{
        .workspace = a.tabs.active,
        .panes = strip.chatCount(a),
        .targets = targets,
        .widths = widths,
        .count = n,
        .left = left,
        .right = right,
        .columns = columns,
        .pane_row = paneRowShown(a),
        .inline_headers = if (!a.view.full_screen and paneRowShown(a)) inlineBand(a, widths[0..n], left, right) else null,
    };
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors, planned: Layout, pane_widths: *const [tabs.max_panes]?f32) void {
    // Settings takes over the workspace. Back to chats restores all tabs.
    if (a.view.settings_open) return;
    if (!strip.hasHost(a)) a.view.strip.host_tab_rect = null;
    a.view.strip.glide = null;
    // The body is drawn first, and a press in it can open another workspace.
    const lane = if (planned.workspace == a.tabs.active and planned.panes == strip.chatCount(a)) planned else layout(c, a);
    if (lane.count == 0) return single(c, a, k, lane.left);
    const n = lane.count;
    const columns = lane.columns and !lane.pane_row;
    const left = lane.left;
    const ws_gutter = chrome.zen_gutter;
    var widths = lane.widths;
    for (lane.targets[0..n], 0..) |target, ix| {
        if (target == .chat) widths[ix] = pane_widths[target.chat] orelse widths[ix];
    }
    var aligned: [tabs.max_panes + 2]f32 = undefined;
    if (columns) _ = chrome.columns(widths[0..n], a.view.chrome.x - a.view.sidebar_width, left, 8 + lane.right, &aligned);
    const other_tabs: usize = if (a.tabs.items.items.len > 1) a.tabs.items.items.len - 1 else 0;
    const avail_bar = @max(0, c.size.w - a.view.sidebar_width - left - lane.right - 8 - 32);
    const max_other_budget = if (columns)
        @max(0, @min(aligned[0] * 0.55, aligned[0] - 180))
    else if (lane.pane_row)
        @max(0, avail_bar - 164)
    else
        avail_bar * 0.38;
    // Another tab is drawn only as wide as a readable title (`tab_min_w`).
    const tab_min: f32 = @floatFromInt(bar.tab_min_w);
    const other_shown: usize = if (other_tabs > 0 and max_other_budget >= tab_min + 4) @min(other_tabs, @as(usize, @intFromFloat(@max(1, @floor(max_other_budget / (tab_min + 4)))))) else 0;
    const other_pill_w: f32 = if (other_shown > 0) @min(128, @max(tab_min, max_other_budget / @as(f32, @floatFromInt(other_shown)) - 4)) else 0;
    const other_reserve: f32 = if (other_shown > 0) @as(f32, @floatFromInt(other_shown)) * (other_pill_w + 4) else 0;
    if (lane.pane_row) {
        if (a.view.full_screen) {
            // Fullscreen's pane captions already live on its cards.
            splitWorkspaceRow(c, a, k, left, null);
        } else {
            const peek = windowedPeekOpen(a);
            const progress = std.math.clamp(ui.motion.springNumber(c, "windowed-workspace-peek", if (peek) 1 else 0, .spatial, .fast), 0, 1);
            const frame = a.view.chrome;
            const band = lane.inline_headers orelse HeaderBand{ .x = frame.x, .width = frame.width };
            const y = if (lane.inline_headers != null) chrome.tab_top else chrome.header_height;
            if (progress < 1) {
                widths[0] -= band.x - frame.x;
                widths[n - 1] -= (frame.x + frame.width) - (band.x + band.width);
                paneHeaderRow(c, a, k, lane, widths[0..n], band, y);
            }
            windowedPeekHandle(c, a, k, peek, lane.inline_headers);
            if (progress > 0) {
                ui.key(c, "windowed-workspace-peek-frame");
                const clip = ui.div(c).fixed().offset(band.x, y)
                    .size(band.width, chrome.tab_height).clip().layer(3);
                defer clip.end();
                var fill = k.shell;
                // The overlay covers the heading even on a frosted window.
                fill.a = 1;
                const drawer = ui.div(c).absolute().offset(0, chrome.tab_height * (progress - 1))
                    .size(band.width, chrome.tab_height).bg(fill).control();
                defer drawer.end();
                _ = drawer.interaction();
                splitWorkspaceRow(c, a, k, left, .{ .band = band, .moving = progress < 1 });
            } else if (a.selected != null) {
                // Keep the last titled pane current while its tab is tucked.
                _ = workspaceTitleChat(a, a.tabs.active);
            }
        }
        return;
    }
    const shared = @min(chrome.slot_max, chrome.sharedSlotRoom(@max(0, c.size.w - a.view.sidebar_width - other_reserve - lane.right), left, 8, n));
    ui.key(c, "instrument-strip");
    const row = ui.div(c).fixed().offset(a.view.sidebar_width, 0).w(c.size.w - a.view.sidebar_width - lane.right).h(chrome.titlebar_height).pt(chrome.top_pad).pl(left).pr(8).row().gap(if (columns) ws_gutter else 4).itemsCenter().layer(2);
    defer row.end();
    for (lane.targets[0..n], 0..) |target, ix| {
        if (columns and ix == 0 and other_shown > 0) {
            ui.key(c, "instrument-col-0");
            const col0 = ui.div(c).row().size(aligned[0], chrome.tab_height).gap(4).itemsCenter();
            defer col0.end();
            slot(c, a, k, target, ix, @max(0, aligned[0] - other_reserve));
            otherWorkspaces(c, a, k, other_shown, other_pill_w);
        } else {
            slot(c, a, k, target, ix, @max(0, if (columns) aligned[ix] else shared));
        }
    }
    if (!columns) otherWorkspaces(c, a, k, other_shown, other_pill_w);
    newTab(c, a, k);
}

const Drawer = struct { band: HeaderBand, moving: bool };

fn splitWorkspaceRow(c: *ui.Context, a: *App, k: theme.Colors, left: f32, drawer: ?Drawer) void {
    ui.key(c, "instrument-workspaces");
    const ws_n = a.tabs.items.items.len;
    const active_ws = a.tabs.active;
    // The single row's lane and window (`topRowLane`): opening or
    // closing a split moves no tab and changes no "+N".
    const row_lane = topRowLane(c, a, left, ws_n);
    const ws_avail = if (drawer) |d| @min(row_lane.available, @max(0, d.band.x + d.band.width - row_lane.x)) else row_lane.available;
    const ws_win = singleWindow(ws_avail, ws_n, active_ws, row_lane.add_room);
    a.view.strip.top_hidden = ws_win.hidden_count;
    const actions = if (drawer) |d|
        ui.div(c).absolute().offset(row_lane.x - d.band.x, 0).size(ws_avail, chrome.tab_height).row().gap(tab_gap).itemsCenter()
    else
        ui.div(c).fixed().offset(row_lane.x, 0).size(ws_avail, chrome.tab_height + chrome.tab_top)
            .pt(chrome.top_pad).row().gap(tab_gap).itemsCenter().layer(2);
    defer actions.end();
    // Sizes first: while any tab's width eases, its neighbours follow the
    // layout and don't also slide.
    var sizes: [64]PillSize = undefined;
    // The drawer already moves the whole track. Applying the per-tab
    // layout transition as well drags the labels out of the drawer's clip.
    var any_moving = if (drawer) |d| d.moving else false;
    const shown_n = @min(ws_win.win_end - ws_win.win_start, sizes.len);
    for (0..shown_n) |i| {
        const ws = ws_win.win_start + i;
        const pill_w: f32 = if (ws == active_ws and ws_n == 1)
            @min(ws_win.slot_w, @max(120, workspacePillNatural(c, a, ws)))
        else
            ws_win.slot_w;
        sizes[i] = pillSize(c, a, ws, pill_w, 28);
        any_moving = any_moving or sizes[i].moving;
    }
    {
        const track = if (ws_n > 1) tabTrack(c, k) else null;
        defer if (track) |t| t.end();
        for (0..shown_n) |i| topWorkspacePill(c, a, k, ws_win.win_start + i, sizes[i], ws_win.win_start + i == active_ws, !any_moving, track != null);
        a.view.strip.top_row_frame = c.frame;
        moreChip(c, a, k, .{
            .key = "split-workspace-overflow",
            .hidden = ws_win.hidden_count,
            .state = hiddenWorkspacesState(a, ws_win.win_start, ws_win.win_end),
            .h = 28,
            .radius = 14,
            .target = strip.active(a),
            .pane = null,
        });
    }
    // A split keeps its New tab even as Zen's only tab (the single row
    // then shows a caption instead); one tab never overflows, so the
    // window is the same either way.
    if (row_lane.add_room > 0 or ws_n == 1) newTab(c, a, k);
}

fn paneUnderline(line: ui.Div, k: theme.Colors, x: f32, y: f32, width: f32) void {
    const length = @min(24, width);
    const height: f32 = 2;
    line.offset(x + (width - length) / 2, y + chrome.tab_height - height).size(length, height)
        .rounded(height / 2).circular().bg(k.accent.alpha(0.78)).end();
}

/// A windowed side-by-side split's row of pane headers.
fn paneHeaderRow(c: *ui.Context, a: *App, k: theme.Colors, lane: Layout, widths: []const f32, band: HeaderBand, y: f32) void {
    // Draw the moving underline after the opaque headers. At rest the
    // focused slot draws its own, following its layout during resizes.
    const focus = strip.active(a);
    if (focus == .chat and focus.chat < tabs.max_panes) {
        const was = a.view.strip.panes[focus.chat];
        if (was.slot_rect) |r| {
            const instant = chromeMoving(c, a) or was.ws != a.tabs.active;
            a.view.strip.glide = tbm.glide(c, "pane-header-focus", r, instant);
        }
    }
    ui.key(c, "instrument-strip");
    const row = ui.div(c).fixed().offset(band.x, y)
        .size(band.width, chrome.tab_height).row().itemsCenter().layer(2);
    for (lane.targets[0..widths.len], widths, 0..) |target, width, ix| {
        if (ix > 0) {
            const seam = ui.div(c).w(chrome.zen_gutter).hFull().center();
            if (lane.inline_headers == null) ui.div(c).size(1, 16).bg(panel_chrome.zenEdge(k)).end();
            seam.end();
        }
        slot(c, a, k, target, ix, width);
    }
    row.end();
    if (a.view.strip.glide) |g| {
        ui.key(c, "pane-header-focus");
        paneUnderline(ui.div(c).fixed().layer(2), k, g.x, g.y, g.w);
    }
}

fn otherWorkspaces(c: *ui.Context, a: *App, k: theme.Colors, count: usize, width: f32) void {
    if (count == 0) return;
    var rendered: usize = 0;
    for (0..a.tabs.items.items.len) |ws| {
        if (ws == a.tabs.active) continue;
        topWorkspacePill(c, a, k, ws, pillSize(c, a, ws, width, 28), false, true, false);
        rendered += 1;
        if (rendered == count) break;
    }
}

fn newTab(c: *ui.Context, a: *App, k: theme.Colors) void {
    ui.key(c, "instrument-new-tab");
    // Bare by design: tests_ui_tab_strip keeps New tab accessible without a bubble.
    if (kit.iconButton(c, k, .plus, .{ .icon = 14, .label = "New tab", .tip = .{ .text = "" } })) a.newTab();
}

/// The background follows the laid-out tabs and their overflow chip.
fn tabTrack(c: *ui.Context, k: theme.Colors) ui.Div {
    return ui.div(c).row().h(chrome.tab_height).gap(tab_gap).itemsCenter()
        .rounded(chrome.tab_height / 2).bg(trackInk(k));
}

/// The slot's pane menu is open on `target` (its chevron says nothing then).
fn paneMenuOpen(a: *const App, target: strip.Panel) bool {
    const state = &a.view.strip;
    return state.menu == .panel and strip.same(state.target, target);
}

/// The loudest state among a workspace tab's chats: its own, its panes'
/// and their tab groups'.
pub fn workspaceState(a: *const App, ws: usize) status_view.Loudest {
    var out: status_view.Loudest = .one(a, workspaceChatId(a, ws));
    if (ws < a.tabs.splits.items.len) if (a.tabs.splits.items[ws]) |s| {
        for (s.panes.items) |id| out.take(a, id);
        for (&s.groups) |*g| for (g.items.items) |tab| out.take(a, tab.chat);
    };
    return out;
}

/// A tab's state glyph in its leading slot; false for idle.
fn tabState(c: *ui.Context, k: theme.Colors, l: status_view.Loudest, box: f32) bool {
    return status_view.glyph(c, k, l.state, .{ .box = box, .dot = 7, .surface = .tab, .chat = l.chat });
}

pub fn workspaceChatId(a: *const App, ws: usize) ?[]const u8 {
    const primary = if (ws == a.tabs.active) a.selected else a.tabs.items.items[ws];
    if (primary != null) return primary;
    if (ws < a.tabs.splits.items.len) if (a.tabs.splits.items[ws]) |s| {
        for (s.panes.items) |p| if (p) |cid| return cid;
        for (&s.groups) |*g| for (g.items.items) |pt| if (pt.chat) |cid| return cid;
    };
    return null;
}

fn workspacePaneCount(a: *const App, ws: usize) usize {
    if (ws < a.tabs.splits.items.len) if (a.tabs.splits.items[ws]) |s| return @max(1, s.panes.items.len);
    return 1;
}

const pill_title_st: ui.TextStyle = .{ .size = 11.5, .line_height = 14 };

fn chatOf(a: *const App, id: ?[]const u8) ?workspace.Chat {
    return a.findChat(id orelse return null);
}

fn chatTitle(chat: ?workspace.Chat) ?[]const u8 {
    return @import("view_sidebar.zig").chatLabel(chat orelse return null);
}

/// Whether chat `id` is in workspace tab `ws`: a pane's, or a tab's in a
/// pane's group.
fn workspaceHas(a: *const App, ws: usize, id: []const u8) bool {
    const primary = if (ws == a.tabs.active) a.selected else a.tabs.items.items[ws];
    if (primary) |p| if (std.mem.eql(u8, p, id)) return true;
    if (ws < a.tabs.splits.items.len) if (a.tabs.splits.items[ws]) |s| {
        for (s.panes.items) |p| if (p) |cid| if (std.mem.eql(u8, cid, id)) return true;
        for (&s.groups) |*g| for (g.items.items) |t| if (t.chat) |cid| if (std.mem.eql(u8, cid, id)) return true;
    };
    return false;
}

/// The chat that supplies both the title (`bar.splitTabTitle`) and the mark.
fn workspaceTitleChat(a: *App, ws: usize) ?workspace.Chat {
    const focused = if (ws == a.tabs.active) a.selected else a.tabs.items.items[ws];
    const chat = chatOf(a, focused);
    var remembered: ?workspace.Chat = null;
    if (ws < a.view.strip.names.len) {
        const name = &a.view.strip.names[ws];
        if (chat) |ch| {
            name.set(ch.id);
        } else if (name.get()) |id| {
            if (workspaceHas(a, ws, id)) remembered = chatOf(a, id);
        }
    }
    const fallback = if (chat == null and remembered == null) chatOf(a, workspaceChatId(a, ws)) else null;
    return bar.splitTabValue(workspace.Chat, chat, remembered, fallback);
}

/// A lone split tab's width: its marks, count, status box and title, unclipped.
fn workspacePillNatural(c: *ui.Context, a: *App, ws: usize) f32 {
    const chat = workspaceTitleChat(a, ws);
    const p = bar.workspacePill(chatTitle(chat), workspacePaneCount(a, ws));
    const agents = if (chat != null) @max(1, workspaceAgentMarks(a, ws, chat).len) else 1;
    var st = pill_title_st;
    st.weight = .medium;
    return 8 + tab_parts.leadWidth(agents, countWidth(c, p.badge)) + tab_parts.title_space + @ceil(c.text.width(p.title, st)) + 8;
}

/// The chord a state's tooltip names: ⇧⌘J goes to the next session that
/// wants the person (a question or a failure); otherwise `place`, the
/// chord that goes to the surface itself (⌃1…⌃8 for a top-row tab), if any.
fn stateChord(c: *ui.Context, s: session_state.State, place: ?ui.Shortcut) []const u8 {
    const chord = if (session_state.wantsYou(s)) shortcuts.next_needing_you else place orelse return "";
    var buf: [64]u8 = undefined;
    return c.alloc().dupe(u8, shortcuts.chordBadge(&buf, chord)) catch "";
}

/// ⌃1…⌃8 show the first eight top-row tabs (`navigationKeys`).
fn tabChord(ix: usize) ?ui.Shortcut {
    return if (ix < 8) .{ .key = @as(u21, @intCast('1' + ix)), .ctrl = true } else null;
}

fn markTip(c: *ui.Context, k: theme.Colors, mark: ui.Div, state: session_state.State, title: []const u8, place: ?ui.Shortcut) ui.Div {
    var buf: [320]u8 = undefined;
    const label = session_state.look(state).label orelse "Idle";
    const text = c.alloc().dupe(u8, bar.stateTip(&buf, title, label, stateChord(c, state, place))) catch "";
    return tip.on(mark, k, .{ .text = text, .delay = tip.obscure, .look = .tab });
}

/// An icon-only state mark, `box` square, with its tooltip (title, state,
/// chord) in the warm group so a pass along the bar reads each at once; a
/// changed state fades in (`state_mark_swap`). Idle draws `fallback` in the
/// same box, so a dot and an icon start their titles at one x.
fn stateMark(c: *ui.Context, k: theme.Colors, key: []const u8, l: status_view.Loudest, title: []const u8, box: f32, fallback: ?icons.Name, fallback_color: ui.Color, place: ?ui.Shortcut) void {
    const p = tbm.progress(c, .state_mark_swap, key, @floatFromInt(session_state.rank(l.state)));
    const mark = markTip(c, k, ui.div(c).row().size(box, box).center().opacity(p), l.state, title, place);
    defer mark.end();
    if (!tabState(c, k, l, box)) if (fallback) |name| icons.icon(c, name, box, fallback_color, 0);
}

fn chatAgentMark(a: *const App, chat: workspace.Chat) icons.HarnessMark {
    const harness = chat.harness orelse "graff";
    const mark = icons.harnessMark(harness);
    if (!std.mem.eql(u8, harness, "graff")) return mark;
    const id = chat.model orelse return mark;
    const route = accounts.graffRoute(id) orelse "";
    const route_icon = model_picker.providerInfo(route).icon;
    if (route_icon == .@"openai-mark") return .{ .name = route_icon, .brand = null };

    var model = @import("app_agent.zig").modelOfFor(a, harness, id) orelse workspace.Model{ .id = id, .label = id };
    // The maker picker understands slash routes. For a colon route, let it
    // read the model name separately without discarding any catalog maker.
    // `route` is canonical (`codex` reads as `chatgpt-new`), so find the
    // separator in the saved id itself.
    const sep = std.mem.indexOfAny(u8, id, "/:");
    const colon_route = route.len != 0 and sep != null and id[sep.?] == ':';
    if (colon_route) model.id = id[sep.? + 1 ..];
    const maker_icon = model_picker.makerIcon(model) orelse blk: {
        const catalog_maker: []const u8 = model.maker orelse "";
        if (!colon_route or catalog_maker.len != 0) return mark;
        break :blk model_picker.makerIcon(.{ .id = "", .label = "", .maker = route }) orelse route_icon;
    };
    return switch (maker_icon) {
        .@"maker-kimi", .@"maker-qwen" => .{ .name = maker_icon, .brand = null },
        else => mark,
    };
}

/// The distinct agent marks a workspace tab shows: the titled chat's in
/// front, then another pane's (`tab_parts.max_marks`); the pane count names
/// the rest.
const WorkspaceAgentMarks = struct {
    marks: [tab_parts.max_marks]icons.HarnessMark = undefined,
    len: usize = 0,

    fn slice(m: *const WorkspaceAgentMarks) []const icons.HarnessMark {
        return m.marks[0..m.len];
    }

    fn append(m: *WorkspaceAgentMarks, mark: icons.HarnessMark) void {
        m.marks[m.len] = mark;
        m.len += 1;
    }
};

fn workspaceAgentMarks(a: *const App, ws: usize, chat: ?workspace.Chat) WorkspaceAgentMarks {
    var marks: WorkspaceAgentMarks = .{};
    const front = chat orelse return marks;
    marks.append(chatAgentMark(a, front));
    if (ws < a.tabs.splits.items.len) if (a.tabs.splits.items[ws]) |split| {
        // The focused pane is represented by the title. Each other pane
        // stores the one chat it displays, independent of the zoom flag.
        for (split.panes.items, 0..) |id, pane| {
            if (pane == split.focus) continue;
            const sibling = chatOf(a, id) orelse continue;
            const mark = chatAgentMark(a, sibling);
            for (marks.slice()) |existing| {
                if (existing.name == mark.name) break;
            } else {
                marks.append(mark);
                if (marks.len == marks.marks.len) break;
            }
        }
    };
    return marks;
}

/// The tab track's wash (`tabTrack`).
fn trackInk(k: theme.Colors) ui.Color {
    return k.ink(if (k.dark) 0.06 else 0.045);
}

/// What a tab's parts sit on, opaque: the window's shell (the frost's own
/// tint on a frosted window) or fullscreen's black, the tab track where one
/// is drawn, then the tab's own fill (its active fill, or the hover wash).
/// The ring between two marks is painted in it.
fn tabGround(full_screen: bool, k: theme.Colors, in_track: bool, fill: ?ui.Color) ui.Color {
    const themes = @import("themes.zig");
    var ground = if (full_screen) ui.Color.black else k.shell.alpha(1);
    if (in_track) ground = themes.over(ground, trackInk(k));
    if (fill) |f| if (f.a > 0) {
        ground = themes.over(ground, f);
    };
    return ground;
}

/// A tab's fill as `applyTabBox` paints it: its own when active, the hover
/// wash under the pointer, else none.
fn tabFill(k: theme.Colors, vis: TabVisual, active: bool, hovered: bool) ?ui.Color {
    if (active) return vis.bg;
    return if (hovered) k.hover else null;
}

const count_st: ui.TextStyle = .{ .size = 11, .line_height = tab_parts.count_line, .weight = .medium, .tabular = true };

/// A stack's count, as wide as its tabular digits; zero for no count.
fn countWidth(c: *ui.Context, n: ?usize) f32 {
    return @ceil(c.text.width(c.print("{d}", .{n orelse return 0}), count_st));
}

/// A tab's leading group (`tab_parts`): its agent marks, the stack's count
/// and the status box.
const Lead = struct {
    key: []const u8,
    chat: ?workspace.Chat,
    state: status_view.Loudest,
    /// The tab's title, which the marks' tooltip names for a workspace tab.
    title: []const u8,
    /// Drawn in the front box for a tab without a chat.
    fallback: icons.Name,
    tint: ui.Color,
    place: ?ui.Shortcut = null,
    /// A workspace tab's marks; null draws the chat's own mark, whose
    /// tooltip names the chat that supplies the state.
    marks: ?WorkspaceAgentMarks = null,
    /// A split header's permanently visible identity, including compact
    /// headers where the project picker only appears on hover.
    project: ?@import("workflow_sidebar.zig").Project = null,
    count: ?usize = null,
    /// How many chats the tab stands for, each a tab of its own once it is
    /// on screen (`strip.tabsIn`): drawn after the title (`foldedCount`).
    folded: usize = 1,
    ground: ui.Color,
};

/// The room a folded tab's count takes after the title, its gap included.
fn foldedRoom(c: *ui.Context, folded: usize) f32 {
    return if (folded > 1) countWidth(c, folded) + tab_parts.title_space else 0;
}

/// How many chats a tab stands for, after its title.
fn foldedCount(c: *ui.Context, k: theme.Colors, folded: usize) void {
    if (folded < 2) return;
    const box = tip.on(ui.div(c).row().size(countWidth(c, folded), 14).itemsCenter(), k, .{ .text = c.print("{d} chats", .{folded}), .look = .tab });
    defer box.end();
    var st = count_st;
    st.color = k.muted;
    ui.text(c, c.print("{d}", .{folded}), st);
}

/// Over the title of a tab that stands for several chats, a tooltip naming
/// the one that waits; no tooltip while none does.
fn waitingTip(c: *ui.Context, a: *const App, k: theme.Colors, box: ui.Div, l: Lead) ui.Div {
    if (l.folded < 2 or !session_state.wantsYou(l.state.state)) return box;
    return markTip(c, k, box, l.state.state, chatTitle(chatOf(a, l.state.chat)) orelse l.title, l.place);
}

fn leadAgents(l: Lead) usize {
    if (l.chat == null) return 1;
    return if (l.marks) |m| @max(1, m.len) else 1;
}

/// The tab's parts (`tab_parts.layout`) for this lead in a tab `spec`
/// describes.
fn leadParts(c: *ui.Context, l: Lead, spec: tab_parts.Spec) tab_parts.Parts {
    var s = spec;
    s.agents = leadAgents(l);
    s.count_w = countWidth(c, l.count);
    s.working = l.state.state != .idle;
    return tab_parts.layout(s);
}

/// A mark's logo in `box`, its ink read against `on` (the tab's ground, or
/// its disc in a stack).
fn leadMark(c: *ui.Context, k: theme.Colors, l: Lead, mark: icons.HarnessMark, box: tab_parts.Box, origin: tab_parts.Box, on: ui.Color) void {
    const glyph = ui.div(c).absolute().offset(box.x - origin.x, box.y - origin.y).size(box.w, box.h).center();
    defer glyph.end();
    // A workspace tab's marks keep their own ink where it reads as a
    // graphic (3:1, WCAG 1.4.11) on what is under them; a pane tab's follow
    // its text, as they always have.
    const ink = if (l.marks == null) mark.brand orelse l.tint else switch (mark.name) {
        .@"claude-mark" => ui.Color.hex(if (k.dark) 0xffa482 else 0xa3452a),
        else => k.text,
    };
    const logo = if (l.marks == null or theme.contrast(ink, on) >= status_view.ground_contrast) ink else k.text;
    tabAgentLogo(c, k, mark.name, box.w, logo);
}

/// A stacked mark's disc: a quiet step off the tab's ground, and a
/// hairline edge that keeps the disc's whole outline visible on any
/// ground, the active tab's white included. Both opaque.
pub const StackDisc = struct { fill: ui.Color, edge: ui.Color };

pub fn stackDisc(k: theme.Colors, ground: ui.Color) StackDisc {
    const themes = @import("themes.zig");
    return .{
        .fill = themes.over(ground, k.ink(if (k.dark) 0.10 else 0.06)),
        .edge = themes.over(ground, k.ink(if (k.dark) 0.24 else 0.20)),
    };
}

fn markDisc(c: *ui.Context, box: tab_parts.Box, origin: tab_parts.Box, disc: StackDisc) void {
    ui.div(c).absolute().offset(box.x - origin.x, box.y - origin.y).size(box.w, box.h).rounded(box.w / 2)
        .bg(disc.fill).border(disc.edge).borderW(1).end();
}

/// Paints the leading group where `p` puts it: the mark behind, the ring
/// in the tab's ground, the front mark, the count, then the status box.
/// Pointer actions stay with the tab; the marks and the status box each
/// carry a tooltip (the tab's state, and the chat that supplied it).
fn tabLead(c: *ui.Context, a: *const App, k: theme.Colors, l: Lead, p: tab_parts.Parts) void {
    const source_title = chatTitle(chatOf(a, l.state.chat)) orelse l.title;
    const origin = p.lead;
    const lead = ui.div(c).row().size(origin.w, origin.h);
    defer lead.end();
    {
        const front = p.marks[0].?;
        const marks_end = (p.marks[1] orelse front).right();
        const folded_wait = l.folded > 1 and session_state.wantsYou(l.state.state);
        const name = if ((l.marks != null or l.chat == null) and !folded_wait) l.title else source_title;
        const hit = markTip(c, k, ui.div(c).absolute().offset(0, 0).size(marks_end - origin.x, origin.h), l.state.state, name, l.place);
        defer hit.end();
        if (l.project) |style| {
            const glyph = ui.div(c).absolute().offset(front.x - origin.x, front.y - origin.y).size(front.w, front.h).center();
            defer glyph.end();
            project_style.draw(c, k, style, front.w);
        } else if (l.chat) |ch| {
            const marks = l.marks orelse blk: {
                var own: WorkspaceAgentMarks = .{};
                own.append(chatAgentMark(a, ch));
                break :blk own;
            };
            if (p.discs and marks.len > 1) {
                // Each on its own disc, the one behind first; the ring in
                // the tab's ground leaves it a clean crescent, its logo whole.
                const disc = stackDisc(k, l.ground);
                markDisc(c, p.marks[1].?, origin, disc);
                leadMark(c, k, l, marks.marks[1], p.logos[1].?, origin, disc.fill);
                const r = p.ring.?;
                ui.div(c).absolute().offset(r.x - origin.x, r.y - origin.y).size(r.w, r.h).rounded(r.w / 2).bg(l.ground).end();
                markDisc(c, front, origin, disc);
                leadMark(c, k, l, marks.marks[0], p.logos[0].?, origin, disc.fill);
            } else {
                leadMark(c, k, l, marks.marks[0], p.logos[0].?, origin, l.ground);
            }
        } else {
            const glyph = ui.div(c).absolute().offset(front.x - origin.x, front.y - origin.y).size(front.w, front.h).center();
            defer glyph.end();
            icons.icon(c, l.fallback, 14, l.tint, 0);
        }
    }
    if (p.count) |box| if (l.count) |n| {
        var count = ui.div(c).absolute().offset(box.x - origin.x, box.y - origin.y).size(box.w, box.h).row().itemsCenter();
        count = tip.on(count, k, .{ .text = c.print("{d} panes", .{n}), .look = .tab });
        defer count.end();
        var st = count_st;
        st.color = k.muted;
        _ = kit.rollTextWhen(c, c.print("{s}-count", .{l.key}), c.print("{d}", .{n}), st, true);
    };
    const shown = tbm.progress(c, .state_mark_swap, l.key, @floatFromInt(session_state.rank(l.state.state)));
    if (l.state.state != .idle) {
        const s = p.status;
        const slot_div = markTip(c, k, ui.div(c).absolute().offset(s.x - origin.x, s.y - origin.y).size(s.w, s.h).center().opacity(shown), l.state.state, source_title, l.place);
        defer slot_div.end();
        _ = status_view.glyph(c, k, l.state.state, .{ .box = s.w, .dot = 6, .surface = .tab, .chat = l.state.chat, .ground = l.ground });
    }
}

fn tabAgentLogo(c: *ui.Context, k: theme.Colors, name: icons.Name, size: f32, foreground: ui.Color) void {
    switch (name) {
        .@"maker-kimi" => icons.iconWithOriginalColors(c, name, size, if (k.dark) .white else .black),
        // The Qwen model mark's purple, and a lighter purple from its
        // artwork for dark surfaces.
        .@"maker-qwen" => icons.icon(c, name, size, .hex(if (k.dark) 0x8e8af3 else 0x5945d0), 0),
        else => icons.icon(c, name, size, foreground, 0),
    }
}

/// A tab's second line in the single row (branch and model): also drawn,
/// fading out, while the first ⌘D turns that tab into a split pill.
fn subline(c: *ui.Context, a: *const App, k: theme.Colors, ch: workspace.Chat, label_w: f32) void {
    const meta = ui.div(c).row().gap(6).h(12).itemsCenter();
    defer meta.end();
    if (ch.branch) |branch| kit.ellipsisText(c, branch, .{ .size = 10, .line_height = 12, .color = k.muted }, @max(0, label_w * 0.45));
    const agent = @import("app_agent.zig");
    const words = if (ch.model) |id|
        (if (agent.modelOfFor(a, ch.harness orelse "graff", id)) |m| m.label else id)
    else if (ch.harness) |id| agent.harnessName(a, id) else "Graff";
    kit.ellipsisText(c, words, .{ .size = 10, .line_height = 12, .color = k.muted }, label_w * 0.5);
}

/// A top-row tab's size, shared by the single row and the split row (one key
/// per tab), so the first ⌘D morphs the two-line tab into the split pill and
/// the last pane's close morphs it back (`pill_resize`). A tab opened after
/// the row was drawn grows from nothing; on first paint every tab is at its
/// size at once.
const PillSize = struct {
    w: f32,
    h: f32,
    moving: bool,
    /// Where `w` is headed: titles are cut to it, not to every width on the
    /// way, so a growing tab reveals its title instead of re-cutting it.
    target_w: f32,
};

fn pillSize(c: *ui.Context, a: *App, ws: usize, w: f32, h: f32) PillSize {
    // The ⌘D reveal is not a reason to snap: the morph runs alongside it.
    const instant = sidebarMoving(c, a) or tbm.windowResizing(c);
    const born: ?f32 = if (a.view.strip.top_row_frame + 1 >= c.frame and c.frame > 2) 0 else null;
    const sw = tbm.step(c, .pill_resize, c.print("top-pill-w-{d}", .{ws}), w, .{ .instant = instant, .from = born });
    const sh = tbm.step(c, .pill_resize, c.print("top-pill-h-{d}", .{ws}), h, .{ .instant = instant });
    return .{ .w = sw.value, .h = sh.value, .moving = sw.moving or sh.moving, .target_w = w };
}

/// A workspace tab in the top row: its focused pane's title (rolling when
/// it changes, `bar.splitTabTitle`), a pane count for a split, and the
/// loudest state among all its chats. The active one has no close of its own
/// (⌘W).
fn topWorkspacePill(c: *ui.Context, a: *App, k: theme.Colors, ws: usize, size: PillSize, active: bool, slide_on: bool, in_track: bool) void {
    const chat = workspaceTitleChat(a, ws);
    const p = bar.workspacePill(chatTitle(chat), workspacePaneCount(a, ws));
    const pill_w = size.w;
    if (active) a.view.strip.top_pill_w = pill_w;
    ui.key(c, c.print("top-workspace-tab-{d}", .{ws}));
    if (active) {
        const rect = c.rects.get(c.peekId(null));
        a.view.strip.top_active_x = if (rect) |r| r.x else null;
        if (windowedPeekOpen(a)) a.view.strip.active_tab_anchor = rect;
    }
    const slide = tbm.slide(c, chromeMoving(c, a) or !slide_on);
    var pill = ui.div(c).row().size(pill_w, size.h).px(8).gap(tab_parts.title_space).itemsCenter().rounded(size.h / 2).clip().control().motion(slide);
    pill = applyTabBox(pill, k, tabStyle(k, active, false), active);
    defer pill.end();
    // The active pill still owns this part of the peek over the pane header.
    const hovered = pill.hovered();
    const pill_hot = !active and hovered;
    const vis = tabStyle(k, active, pill_hot);
    const hover_rules = @import("ux_rules.zig").HoverStability;
    const pill_wu: u32 = @intFromFloat(@round(@max(0, size.target_w)));
    const reserve_close = if (active) 0 else hover_rules.tabControlsReserve(pill_wu, false, true);
    const lead: Lead = .{
        .key = c.print("ws-mark-{d}", .{ws}),
        .chat = chat,
        .state = workspaceState(a, ws),
        .title = p.title,
        .fallback = if (p.badge != null) .widget else .@"chat-round-line",
        .tint = vis.icon,
        .place = tabChord(rowSpec(a).indexOf(.{ .global = ws })),
        .marks = workspaceAgentMarks(a, ws, chat),
        .count = p.badge,
        .folded = if (active) 1 else strip.tabsIn(a, ws),
        .ground = tabGround(a.view.full_screen, k, in_track, tabFill(k, vis, active, pill_hot)),
    };
    // Cut to the width the tab is headed for, not each width on the way.
    const parts = leadParts(c, lead, .{ .width = size.target_w, .height = size.h, .agents = 1, .close_w = @floatFromInt(reserve_close) });
    const label_budget = @max(0, parts.title.w - foldedRoom(c, lead.folded));
    tabLead(c, a, k, lead, parts);
    // The single row's second line, fading out as this tab becomes a pill.
    const sub = tbm.toward(c, .subline_fade, c.print("top-pill-sub-{d}", .{ws}), false);
    const sub_h = tbm.value(c, .subline_size, c.print("top-pill-sub-{d}", .{ws}), 0);
    {
        const text = waitingTip(c, a, k, ui.div(c).column().w(label_budget).clip(), lead);
        defer text.end();
        {
            const title_box = ui.div(c).row().w(label_budget).h(14).clip();
            defer title_box.end();
            var st = pill_title_st;
            st.weight = vis.weight;
            st.color = vis.fg;
            _ = kit.rollTextWhen(c, c.print("ws-title-{d}", .{ws}), kit.ellipsized(c, p.title, st, label_budget), st, true);
        }
        if (chat != null and sub > 0.001 and sub_h > 0.5) {
            const line = ui.div(c).column().w(label_budget).h(sub_h).clip().opacity(sub);
            defer line.end();
            // The line the single tab showed: its chat's, which a new pane
            // doesn't replace (`bar.splitTabTitle`).
            subline(c, a, k, chat.?, label_budget);
        }
    }
    foldedCount(c, k, lead.folded);
    var closed = false;
    if (reserve_close > 0) {
        const op: f32 = @as(f32, @floatFromInt(hover_rules.tabCloseGlyphOpacityPct(false, pill_hot, true))) / 100.0;
        if (tabClose(c, k, pill_w, size.h, 8, 10, op)) {
            closed = true;
            strip.queue(a, .{ .close_global_tab = ws });
        }
    }
    if (!active and !closed and pill.clicked()) strip.queue(a, .{ .global_tab = ws });
}

/// A tab's close: the mark at its right end, pressed anywhere in the last
/// `kit.hit_target` of the tab, top to bottom. It lies over the tab, whose
/// title keeps the room beside the mark. A faded one shows while it has the
/// keys' focus. `pad` is the tab's own.
fn tabClose(c: *ui.Context, k: theme.Colors, tab_w: f32, tab_h: f32, pad: f32, icon: f32, opacity: f32) bool {
    ui.key(c, "tab-close");
    var hit = ui.div(c).absolute().offset(tab_w - kit.hit_target - pad, 0).row().size(kit.hit_target, tab_h)
        .pr(pad).itemsCenter().justifyEnd().rounded(tab_h / 2).control();
    const focused = c.focus != 0 and c.focus == c.node(hit.index).id;
    hit = tip.on(hit.opacity(if (focused) 1 else opacity), k, .{ .text = if (opacity > 0) tip.withChord(c, "Close tab", shortcuts.close_pane) else "" });
    defer hit.end();
    const clicked = @import("control_behavior.zig").activate(c, hit, k, "Close tab", true, false);
    var mark = ui.div(c).row().size(16, 16).center().rounded(4);
    if (hit.hovered()) mark = mark.bg(k.hover);
    defer mark.end();
    icons.icon(c, .close, icon, k.muted, 0);
    return clicked;
}

/// The window, the sidebar or a new split moving every tab at once: tabs
/// follow at once rather than slide behind.
pub fn chromeMoving(c: *ui.Context, a: *const App) bool {
    return a.view.split_reveal != null or sidebarMoving(c, a) or tbm.windowResizing(c);
}

fn sidebarMoving(c: *ui.Context, a: *const App) bool {
    return tbm.sidebarSliding(c, a.view.sidebar_width);
}

/// The loudest state among the workspace tabs outside the visible range.
fn hiddenWorkspacesState(a: *const App, start: usize, end: usize) status_view.Loudest {
    var out: status_view.Loudest = .{};
    for (0..a.tabs.items.items.len) |ws| if (ws < start or ws >= end) {
        const l = workspaceState(a, ws);
        if (l.state == .needs_you) return l;
        if (session_state.rank(l.state) > session_state.rank(out.state)) out = l;
    };
    return out;
}

const MoreSpec = struct {
    key: []const u8,
    hidden: usize,
    state: status_view.Loudest,
    h: f32,
    radius: f32,
    /// Where the list opens, and for a pane's chip, the pane whose tabs it lists.
    target: strip.Panel,
    pane: ?usize,
};

/// One overflow rule for the top row and every pane: a "+N" chip that
/// carries the loudest state it hides in its corner, names its count in its
/// tooltip, and opens the tab list from itself. Its room grows in and
/// collapses (`more_chip_slot`) with the chip clipped to it as it fades
/// (`more_chip_fade`); its number ticks (`more_count_tick`).
fn moreChip(c: *ui.Context, a: *App, k: theme.Colors, spec: MoreSpec) void {
    const shown = spec.hidden > 0;
    // A leaving chip still says what it held while it fades.
    const count = tbm.lastCount(spec.key, spec.hidden);
    const fade = tbm.toward(c, .more_chip_fade, spec.key, shown);
    const room = tbm.step(c, .more_chip_slot, spec.key, if (shown) overflow_pill_w else 0, .{}).value;
    if (count == 0 or (room < 0.5 and fade < 0.001)) return;
    ui.key(c, spec.key);
    const slot_box = ui.div(c).row().size(room, spec.h).clip();
    defer slot_box.end();
    const in_pane_row = spec.pane != null and paneRowShown(a);
    const wash = k.ink(if (k.dark) 0.06 else 0.04);
    var more = ui.div(c).row().size(overflow_pill_w, spec.h).center()
        .rounded(if (in_pane_row) spec.h / 2 else spec.radius)
        .bg(if (in_pane_row) .transparent else wash).opacity(fade);
    if (shown) more = more.hover(k.hover).control();
    var tip_buf: [64]u8 = undefined;
    const count_tip = bar.moreTip(&tip_buf, count);
    const look = session_state.look(spec.state.state);
    var buf: [320]u8 = undefined;
    const tip_text = if (look.label) |label| bar.stateTip(&buf, count_tip, label, stateChord(c, spec.state.state, null)) else count_tip;
    if (shown) more = tip.on(more, k, .{ .text = c.alloc().dupe(u8, tip_text) catch "", .look = .tab });
    defer more.end();
    if (in_pane_row) {
        // The compact badge keeps the full overflow button's hit area.
        const badge_w = 26;
        const badge_h = 18;
        ui.div(c).absolute().offset((overflow_pill_w - badge_w) / 2, (spec.h - badge_h) / 2)
            .size(badge_w, badge_h).rounded(badge_h / 2).bg(wash).end();
    }
    if (look.glyph != .none) {
        const corner = ui.div(c).absolute().offset(overflow_pill_w - 10, 1).size(9, 9).center();
        defer corner.end();
        const p = tbm.progress(c, .state_mark_swap, spec.key, @floatFromInt(session_state.rank(spec.state.state)));
        const mark = ui.div(c).row().size(9, 9).center().opacity(p);
        defer mark.end();
        _ = status_view.glyph(c, k, spec.state.state, .{ .box = 9, .dot = 6, .surface = .tab, .chat = spec.state.chat });
    }
    _ = kit.rollTextWhen(c, spec.key, c.print("+{d}", .{count}), .{ .size = 11, .weight = .medium, .color = k.muted }, true);
    if (!shown) return;
    if (spec.pane) |pane| {
        a.view.strip.panes[pane].more = spec.hidden;
        a.view.strip.panes[pane].more_state = spec.state.state;
    }
    if (more.clicked()) {
        strip.open(a, .history, spec.target, c.rects.get(c.node(more.index).id));
        a.view.strip.history_pane = spec.pane;
    }
}

/// A pane's header: its own slot, the inner tabs that fit beside it, and a
/// "+N" chip for the rest, as `bar.paneShed` lays them out. The shed rule
/// reads neither focus nor hover, so nothing moves when either changes.
fn slot(c: *ui.Context, a: *App, k: theme.Colors, target: strip.Panel, ix: usize, width: f32) void {
    if (target == .host and @import("app_github_repository.zig").surface(a)) {
        // A narrower centered cap leaves room for both outward shoulders
        // as the child tab flows into its wider reading surface.
        const lane = ui.div(c).row().size(width, chrome.tab_height).center();
        defer lane.end();
        const w = @max(0, @min(chrome.slot_max, width - 2 * chrome.shoulder));
        slotBox(c, a, k, target, ix, w, false, bar.paneShed(@intFromFloat(@round(w)), 0, false, true, null, false, false));
        return;
    }
    const ws = a.tabs.active;
    const split = a.tabs.layout();
    var inactive: u32 = 0;
    if (target == .chat) if (split) |s| {
        if (target.chat < s.panes.items.len) inactive = @intCast(s.groups[target.chat].count() - 1);
    };
    const pane: ?usize = if (target == .chat) target.chat else null;
    const prev: ?bar.Shed = if (pane) |p| (if (a.view.strip.panes[p].ws == ws) a.view.strip.panes[p].shed else null) else null;
    const w: u32 = @intFromFloat(@round(@max(0, width)));
    const shed = bar.paneShed(w, inactive, strip.folder(a, target) != null, true, prev, false, false);
    if (pane) |p| {
        a.view.strip.panes[p].shed = shed;
        a.view.strip.panes[p].ws = ws;
        a.view.strip.panes[p].more = 0;
        a.view.strip.panes[p].more_state = .idle;
    }
    const more_key = c.print("pane-more-{d}-{d}", .{ ws, ix });
    if (inactive == 0) {
        slotBox(c, a, k, target, ix, width, false, shed);
        // Kept in step while hidden, so the chip fades in when tabs overflow.
        moreChip(c, a, k, .{ .key = more_key, .hidden = 0, .state = .{}, .h = 28, .radius = 6, .target = target, .pane = pane });
        return;
    }
    const s = split.?;
    const g = &s.groups[target.chat];
    ui.key(c, c.print("instrument-slot-group-{d}", .{ix}));
    const group_row = ui.div(c).row().size(width, chrome.tab_height).gap(bar.tab_gap).itemsCenter().clip();
    defer group_row.end();
    const group_hot = group_row.hovered();
    // The window of tabs that fit holds the active one, as the top row's does.
    const n = g.count();
    const visible = shed.inner_shown + 1;
    const start: usize = if (g.active < visible) 0 else @min(n - visible, g.active + 1 - visible);
    var hidden: status_view.Loudest = .{};
    for (0..n) |t_ix| {
        const chat = if (t_ix == g.active) strip.chatId(a, target.chat) else g.items.items[t_ix].chat;
        if (t_ix < start or t_ix >= start + visible) {
            hidden.take(a, chat);
        } else if (t_ix == g.active) {
            slotBox(c, a, k, target, ix, @floatFromInt(shed.slot_w), group_hot, shed);
        } else {
            inactiveTabPill(c, a, k, ix, target.chat, t_ix, chat, @floatFromInt(bar.tab_min_w));
        }
    }
    moreChip(c, a, k, .{ .key = more_key, .hidden = shed.inner_hidden, .state = hidden, .h = 28, .radius = 6, .target = target, .pane = pane });
}

fn inactiveTabPill(c: *ui.Context, a: *App, k: theme.Colors, slot_ix: usize, pane: usize, tab_ix: usize, chat_id: ?[]const u8, pill_w: f32) void {
    ui.key(c, c.print("instrument-slot-{d}-tab-{d}", .{ slot_ix, tab_ix }));
    const ch = chatOf(a, chat_id);
    const t_name = chatTitle(ch) orelse "New tab";
    const slide = tbm.slide(c, chromeMoving(c, a));
    var pill = ui.div(c).row().size(pill_w, chrome.tab_height).px(7).gap(5).itemsCenter().rounded(6).clip().control().motion(slide);
    pill = applyTabBox(pill, k, tabStyle(k, false, false), false);
    defer pill.end();
    const pill_hot = pill.hovered();
    const vis = tabStyle(k, false, pill_hot);
    const hover_rules = @import("ux_rules.zig").HoverStability;
    const pill_wu: u32 = @intFromFloat(@round(@max(0, pill_w)));
    const reserve_close = hover_rules.tabControlsReserve(pill_wu, false, true);
    const lead: Lead = .{
        .key = c.print("tab-mark-{d}-{d}-{d}", .{ a.tabs.active, pane, tab_ix }),
        .chat = ch,
        .state = .one(a, chat_id),
        .title = t_name,
        .fallback = .@"chat-round-line",
        .tint = vis.icon,
        // In a split only the top row's tabs are numbered.
        .place = if (strip.chatCount(a) > 1) null else tabChord(rowSpec(a).indexOf(.{ .panel = .{ .pane = pane, .tab = tab_ix } })),
        .ground = tabGround(a.view.full_screen, k, false, tabFill(k, vis, false, pill_hot)),
    };
    const parts = leadParts(c, lead, .{ .width = pill_w, .height = chrome.tab_height, .pad_l = 7, .pad_r = 7, .title_gap = 5, .agents = 1, .close_w = @floatFromInt(reserve_close) });
    tabLead(c, a, k, lead, parts);
    kit.ellipsisText(c, t_name, .{ .size = 11.5, .line_height = 14, .weight = vis.weight, .color = vis.fg }, parts.title.w);
    var pill_closed = false;
    if (reserve_close > 0) {
        const op: f32 = @as(f32, @floatFromInt(hover_rules.tabCloseGlyphOpacityPct(false, pill_hot, true))) / 100.0;
        if (tabClose(c, k, pill_w, chrome.tab_height, 7, 10, op)) {
            pill_closed = true;
            strip.queue(a, .{ .close_panel_tab = .{ .pane = pane, .tab = tab_ix } });
        }
    }
    if (!pill_closed and pill.clicked()) {
        strip.queue(a, .{ .panel_tab = .{ .pane = pane, .tab = tab_ix } });
    }
}

/// In a wide pane the title and both pickers share a baseline. Budget for
/// the full set even while a pane is unfocused, so its title never jumps.
/// Keep the compact stacked layout when a second line is needed.
fn inlinePickerWidth(room: f32, title: f32, computer: f32, project: ?f32) f32 {
    const chip_min: f32 = @floatFromInt(bar.chip_min_w);
    const gap: f32 = @floatFromInt(bar.chip_gap);
    const limit = room - title - picker_gap;
    const desired = @max(chip_min, computer) + if (project) |width| gap + @max(chip_min, width) else 0;
    // If squeezing the pickers onto the title line would truncate the
    // destination, use the full row beneath it in the same 32pt header.
    return if (desired <= limit) desired else 0;
}

const picker_gap: f32 = 8;

/// A chip's width for a label `text_w` wide: icon and gap, and its chevron
/// and padding when it can be changed (`motion_rules.icon_and_gap`,
/// `editable_extra`).
fn chipChrome(editable: bool) f32 {
    const mr = @import("motion_rules.zig");
    return mr.icon_and_gap + (if (editable) mr.editable_extra else 0);
}

/// A pane's title keeps its leading edge through hover and focus. The
/// chevron and close fade in on hover or keyboard focus. In a separate
/// row, compact titles can use their space while both are hidden.
/// Wide panes show
/// the focused project and any computer that differs from the focused one.
/// Compact chat headers reveal the computer on hover, plus the project
/// in the focused pane.
fn slotBox(c: *ui.Context, a: *App, k: theme.Colors, target: strip.Panel, ix: usize, width: f32, group_hot: bool, shed: bar.Shed) void {
    const ws = a.tabs.active;
    const on = strip.same(strip.active(a), target);
    // The pane a split's keys and pickers act on: its focused chat pane, also
    // while a side panel or Files beside it has the workspace's focus.
    const focused_pane = if (target == .chat) strip.same(strip.pickerPanel(a), target) else on;
    const in_split = target == .chat and strip.chatCount(a) > 1;
    const pane_row = paneRowShown(a);
    const name = strip.title(a, target);
    const preview_header = target == .host and !a.view.full_screen and strip.joinedPreview(a);
    const github_child = target == .host and @import("app_github_repository.zig").surface(a);
    // Changes and Git history show the focused chat's project, so that is
    // what their second line says; the other surfaces name the computer.
    const checkout = if (target == .host and !github_child) checkoutName(a) else null;
    const computer = if (github_child) c.print("↳ {s}", .{@import("app_github_repository.zig").ownerTitle(a)}) else checkout orelse strip.deviceLabel(a, strip.device(a, target));
    const project = strip.folder(a, target);
    const menu_count = strip.tabCount(a, target);
    // A side panel's chevron counts its tabs: that count has room of its own.
    // A side panel's "+" opens its surface picker, an action of its own (a
    // chat pane's would only repeat the top row's New tab): its room too.
    const add_room: f32 = if (target != .chat and width >= 220) 24 else 0;
    const count_room: f32 = (if (target != .chat and menu_count > 1) @as(f32, 8) else 0) + add_room;
    ui.key(c, c.print("instrument-slot-{d}", .{ix}));
    const pane_header = pane_row and target == .chat and !a.view.full_screen;
    const radius: f32 = if (target == .chat and !pane_row) chrome.tab_height / 2 else 6;
    const inset = 7;
    var box = ui.div(c).row().size(width, chrome.tab_height).pl(inset).pr(bar.trail_pad).gap(6).itemsCenter().clip().control();
    if (pane_header) {
        const corners = panel_chrome.paneCorners(target.chat, strip.chatCount(a)) & 0b0011;
        box = box.roundedCorners(radius, corners).bg(panel_chrome.zenPageBg(k));
    } else if (preview_header) {
        box = box.rounded(radius).hover(k.hover);
    } else {
        box = box.rounded(radius);
        box = if (github_child and on) box.bg(k.background) else applyTabBox(box, k, tabStyle(k, on, false), on);
    }
    if (target == .chat and target.chat < tabs.max_panes) a.view.strip.panes[target.chat].slot_rect = c.rects.get(c.node(box.index).id);
    if (github_child) {
        const measured = c.rects.get(c.node(box.index).id);
        if (!std.meta.eql(measured, a.view.strip.host_tab_rect)) {
            a.view.strip.host_tab_rect = measured;
            // The body is drawn before the strip. Give its contour the new
            // cap bounds after a resize instead of leaving a stale shoulder.
            c.animationFrame();
        }
    }
    defer box.end();
    // Keep the title and pickers in the same child slots across focus changes.
    defer if (on and (preview_header or (pane_header and a.view.strip.glide == null))) paneUnderline(ui.div(c).absolute(), k, -inset, 0, width);
    if (strip.same(strip.pickerPanel(a), target)) {
        if (c.rects.get(c.node(box.index).id)) |r| {
            if (pane_row) a.view.strip.pane_header_anchor = r else a.view.strip.active_tab_anchor = r;
        }
    }
    // A picker open on this tab follows it; its folder chip, below, wins.
    if (a.view.strip.menu == .folder and !a.view.strip.footer_folder and strip.same(a.view.strip.target, target)) {
        if (c.rects.get(c.node(box.index).id)) |r| a.view.strip.anchor = r;
    }
    const hot = box.hovered() or group_hot;
    const vis = tabStyle(k, on, hot);
    const controls_visible = focused_pane or hot or c.focus == c.node(box.index).id or paneMenuOpen(a, target) or
        (target != .chat and menu_count > 1);
    const op = tbm.toward(c, .pane_controls_fade, c.print("controls-{d}-{d}", .{ ws, ix }), controls_visible);
    var handled = false;
    // A question stays dormant: the glyph never requests focus.
    const mark_key = c.print("pane-mark-{d}-{d}", .{ ws, ix });
    const attention = strip.attention(a, target);
    const fallback = strip.glyph(a, target);
    var lead_w: f32 = 14;
    if (target == .chat) {
        const chat = chatOf(a, strip.chatId(a, target.chat));
        // When panes share the top row, the workspace's titled chat carries
        // the fan in its own slot. The separate pane row uses single marks.
        const workspace_chat = if (in_split and !pane_row) workspaceTitleChat(a, ws) else null;
        const show_fan = if (chat) |shown|
            if (workspace_chat) |named| std.mem.eql(u8, shown.id, named.id) else false
        else
            false;
        const lead: Lead = .{
            .key = mark_key,
            .chat = chat,
            .state = attention,
            .title = name,
            .fallback = fallback,
            .tint = vis.icon,
            .marks = if (show_fan) workspaceAgentMarks(a, ws, chat) else null,
            .project = if (pane_header and project != null) project_style.get(a, project.?.space_id) else null,
            .ground = if (pane_header) panel_chrome.zenPageBg(k) else tabGround(a.view.full_screen, k, false, tabFill(k, vis, on, hot)),
        };
        const parts = leadParts(c, lead, .{ .width = width, .height = chrome.tab_height, .pad_l = inset, .agents = 1 });
        lead_w = parts.lead.w;
        tabLead(c, a, k, lead, parts);
    } else {
        stateMark(c, k, mark_key, attention, name, 14, fallback, if (github_child) k.accent else vis.icon, null);
    }
    const room = @max(0, @as(f32, @floatFromInt(shed.title_w)) - count_room - (lead_w - 14));
    // In a split the focused pane's computer is the one the others compare to.
    const differs = in_split and !focused_pane and !std.mem.eql(u8, computer, strip.deviceLabel(a, strip.device(a, strip.pickerPanel(a))));
    const device_editable = target == .chat;
    const chip_min: f32 = @floatFromInt(bar.chip_min_w);
    const gap: f32 = @floatFromInt(bar.chip_gap);
    const pick_changeable = if (project) |f| f.changeable else false;
    const wide_chip: ui.TextStyle = .{ .size = 11, .line_height = 14, .color = k.muted };
    const reserved = if (pane_header)
        inlinePickerWidth(
            room,
            @ceil(c.text.width(name, .{ .size = 12, .line_height = 14, .weight = .medium })),
            @ceil(c.text.width(computer, wide_chip)) + chipChrome(true),
            if (project) |f| @ceil(c.text.width(f.name, wide_chip)) + chipChrome(f.changeable) else null,
        )
    else
        0;
    // Drafts always show where the first message will go. Established
    // chats get the full title width until hover when the pickers don't fit.
    const compact = pane_header and strip.chatId(a, target.chat) != null and reserved == 0;
    // Reveal the compact pane's pickers below the title without changing
    // its width. Keep them mounted while the pointer moves into a picker.
    const reveal = compact and (hot or c.focus == c.node(box.index).id or
        (a.view.strip.menu != null and strip.same(a.view.strip.target, target)));
    // Until its chip appears, the header is the project picker's anchor.
    if (compact and focused_pane and pick_changeable) a.view.strip.active_folder_anchor = a.view.strip.pane_header_anchor;
    // Keep a click in the middle of an inactive header available to focus
    // the pane. A project chip there would open on that same click.
    const project_drawn = shed.project and project != null and (!in_split or focused_pane) and (!compact or reveal);
    const computer_drawn = !preview_header and shed.computer and (if (compact) reveal else !in_split or focused_pane or differs);
    const one_line = reserved > 0 and !compact;
    const chip_st: ui.TextStyle = if (one_line) wide_chip else .{ .size = 10, .line_height = 12, .color = k.muted };
    const chip_h: f32 = if (one_line) 26 else 14;
    const picker_w = if (one_line) reserved else room;
    // In the dedicated header row a quiet chat can use the blank end of
    // its title. Return the space before a button becomes clickable.
    const dense = compact and a.view.chrome.y > chrome.header_height;
    const extend = dense and !controls_visible and op <= 0.001;
    const text_room = if (extend) room + bar.controls_reserve - 6 else room;
    const title_w = if (one_line) room - reserved - picker_gap else text_room;
    const emph = tbm.toward(c, .title_emphasis, c.print("title-{d}-{d}", .{ ws, ix }), on);
    const lift = tbm.value(c, .title_lift, c.print("title-{d}-{d}", .{ ws, ix }), @floatFromInt(bar.titleDy(!project_drawn and !computer_drawn)));
    const dy = if (one_line) 0 else lift;
    if (target == .chat) a.view.strip.panes[target.chat].title_dy = dy;
    {
        var text = ui.div(c).w(text_room).clip();
        text = if (one_line) text.row().gap(picker_gap).itemsCenter() else text.column();
        defer text.end();
        if (target == .chat) {
            if (c.rects.get(c.node(text.index).id)) |r| {
                a.view.strip.panes[target.chat].title_x = r.x;
                a.view.strip.panes[target.chat].title_w = title_w;
            }
        }
        {
            const title_box = ui.div(c).row().w(title_w).h(14).offset(0, dy);
            defer title_box.end();
            const strong: ui.TextStyle = .{ .size = 12, .line_height = 14, .weight = .medium, .color = k.text };
            const plain: ui.TextStyle = .{ .size = 12, .line_height = 14, .weight = .regular, .color = if (hot) k.text else k.muted };
            if (emph > 0.001) {
                const layer_on = ui.div(c).absolute().offset(0, 0).opacity(emph);
                defer layer_on.end();
                if (dense) kit.fadeText(c, name, strong, title_w) else kit.ellipsisText(c, name, strong, title_w);
            }
            if (emph < 0.999) {
                const layer_off = ui.div(c).absolute().offset(0, 0).opacity(1 - emph);
                defer layer_off.end();
                if (dense) kit.fadeText(c, name, plain, title_w) else kit.ellipsisText(c, name, plain, title_w);
            }
        }
        const meta = ui.div(c).row().h(chip_h).w(picker_w).itemsCenter().clip();
        defer meta.end();
        const dev_text_w = @ceil(c.text.width(computer, chip_st));
        const pick_text_w: f32 = if (project) |f| @ceil(c.text.width(f.name, chip_st)) else 0;
        // A narrow pair of menus can lose the leading icons before it
        // loses the destinations. Keep both chevrons and full hit areas.
        const condensed = pane_header and project_drawn and computer_drawn and pick_changeable and
            dev_text_w + pick_text_w + 2 * chipChrome(true) + gap > picker_w;
        const pad: f32 = if (condensed) 2 else 3;
        const arrow_and_padding = 9 + 3 * pad;
        const dev_chrome = if (condensed) arrow_and_padding else chipChrome(device_editable);
        const pick_chrome = if (condensed) arrow_and_padding else chipChrome(pick_changeable);
        const project_width = pick_text_w + pick_chrome;
        const project_reserve = if (pane_header) @max(chip_min, project_width) else chip_min;
        const dev_cap = picker_w - (if (project_drawn) project_reserve + gap else 0);
        const dev_w = std.math.clamp(dev_text_w + dev_chrome, chip_min, @max(chip_min, dev_cap));
        // A chip's room grows in and collapses (`chip_slot`) while the chip,
        // clipped to it, fades (`chip_fade`): shed by width or by focus alike.
        const dev_fade = tbm.toward(c, .chip_fade, c.print("dev-{d}-{d}", .{ ws, ix }), computer_drawn);
        const dev_room = tbm.value(c, .chip_slot, c.print("dev-{d}-{d}", .{ ws, ix }), if (computer_drawn) dev_w + gap else 0);
        if (target == .chat) {
            a.view.strip.panes[target.chat].computer = computer_drawn;
            a.view.strip.panes[target.chat].computer_opacity = dev_fade;
        }
        if (dev_room > 0.5 or dev_fade > 0.001) {
            const dev_slot = ui.div(c).row().w(dev_room).h(chip_h).itemsCenter().clip();
            defer dev_slot.end();
            ui.key(c, "slot-device");
            var dev = ui.div(c).row().w(dev_w).h(chip_h).gap(pad).itemsCenter().rounded(3).clip().opacity(dev_fade);
            if (device_editable and computer_drawn) dev = dev.px(pad).hover(k.ink(0.10)).control() else if (device_editable) dev = dev.px(pad);
            if (computer_drawn and dev_text_w + dev_chrome > dev_w) dev = tip.on(dev, k, .{ .text = computer, .look = .tab });
            defer dev.end();
            const dev_rect = c.rects.get(c.node(dev.index).id) orelse c.rects.get(c.node(box.index).id);
            if (device_editable and a.view.strip.menu == .device and strip.same(a.view.strip.target, target)) {
                if (dev_rect) |r| a.view.strip.device_anchor = r;
            }
            if (!condensed) icons.icon(c, if (github_child) .@"split-columns" else if (checkout != null) .folder else .monitor, 10, k.muted, 0);
            kit.ellipsisText(c, computer, chip_st, @max(0, dev_w - dev_chrome));
            if (device_editable) {
                icons.icon(c, .@"alt-arrow-down", 9, k.muted, 0);
                if (computer_drawn and dev.clicked()) {
                    handled = true;
                    const state = &a.view.strip;
                    if (state.menu == .device and strip.same(state.target, target)) {
                        state.menu = null;
                    } else {
                        strip.queue(a, .{ .focus = target });
                        strip.open(a, .device, target, dev_rect);
                    }
                }
            }
        }
        const pick_fade = tbm.toward(c, .chip_fade, c.print("pick-{d}-{d}", .{ ws, ix }), project_drawn);
        const pick_room = picker_w - (if (computer_drawn) dev_w + gap else 0);
        const pick_w = std.math.clamp(project_width, chip_min, @max(chip_min, pick_room));
        const pick_slot_w = tbm.value(c, .chip_slot, c.print("pick-{d}-{d}", .{ ws, ix }), if (project_drawn) pick_w else 0);
        if (target == .chat) a.view.strip.panes[target.chat].project = project_drawn;
        if (project) |f| if (pick_slot_w > 0.5 or pick_fade > 0.001) {
            const pick_slot = ui.div(c).row().w(pick_slot_w).h(chip_h).itemsCenter().clip();
            defer pick_slot.end();
            ui.key(c, "slot-folder");
            var pick = ui.div(c).row().w(pick_w).h(chip_h).gap(pad).itemsCenter().rounded(3).clip().opacity(pick_fade);
            if (f.changeable and project_drawn) pick = pick.px(pad).hover(k.ink(0.10)).control() else if (f.changeable) pick = pick.px(pad);
            if (project_drawn and pick_text_w + pick_chrome > pick_w) pick = tip.on(pick, k, .{ .text = f.name, .look = .tab });
            defer pick.end();
            const pick_rect = c.rects.get(c.node(pick.index).id) orelse c.rects.get(c.node(box.index).id);
            if (f.changeable and strip.same(strip.pickerPanel(a), target)) {
                if (pick_rect) |r| a.view.strip.active_folder_anchor = r;
            }
            if (f.changeable and a.view.strip.menu == .folder and !a.view.strip.footer_folder and strip.same(a.view.strip.target, target)) {
                if (pick_rect) |r| a.view.strip.anchor = r;
            }
            if (!condensed) project_style.glyph(c, k, if (pane_header) null else project_style.get(a, f.space_id), 10, .folder, k.muted);
            kit.ellipsisText(c, f.name, chip_st, @max(0, pick_w - pick_chrome));
            if (f.changeable) {
                icons.icon(c, .@"alt-arrow-down", 9, k.muted, 0);
                if (project_drawn) strip.offerSplitFolder(c, a, target, c.rects.get(c.node(pick.index).id));
                if (project_drawn and pick.clicked()) {
                    handled = true;
                    const state = &a.view.strip;
                    if (state.menu == .folder and !state.footer_folder and strip.same(state.target, target)) {
                        state.menu = null;
                    } else {
                        // Focus is queued; the menu's rows read the target's draft.
                        strip.queue(a, .{ .focus = target });
                        strip.open(a, .folder, target, pick_rect);
                    }
                }
            }
        };
    }
    // Keep both targets in place through the last frame of the fade.
    const controls_w: f32 = @as(f32, @floatFromInt(bar.controls_reserve - 6)) + count_room;
    if (target == .chat) {
        a.view.strip.panes[target.chat].controls = controls_visible or op > 0.001;
        a.view.strip.panes[target.chat].controls_opacity = op;
    }
    ui.key(c, "slot-controls");
    const controls = ui.div(c).row().size(if (extend) 0 else controls_w, 18).gap(4).itemsCenter().justifyEnd();
    defer controls.end();
    if (!controls_visible and op <= 0.001) return finish(c, a, target, box, handled);
    const fade = ui.div(c).row().gap(4).itemsCenter().opacity(op);
    defer fade.end();
    if (add_room > 0) {
        ui.key(c, "slot-add");
        if (kit.iconButton(c, k, .plus, .{ .size = 18, .radius = 4, .icon = 11, .label = "New surface", .tip = .{ .text = "New surface" } })) {
            handled = true;
            strip.queue(a, .{ .new = target });
        }
    }
    {
        ui.key(c, "slot-menu");
        const button = tip.on(ui.div(c).row().h(18).minW(18).px(3).gap(2).center().rounded(4).hover(k.ink(0.10)).control(), k, .{ .text = if (paneMenuOpen(a, target)) "" else "Pane options" });
        defer button.end();
        if (target != .chat and menu_count > 1) ui.text(c, c.print("{d}", .{menu_count}), .{ .size = 11, .color = k.muted });
        icons.icon(c, .@"alt-arrow-down", 11, k.muted, 0);
        if (button.clicked()) {
            handled = true;
            const state = &a.view.strip;
            if (state.menu == .panel and strip.same(state.target, target)) {
                state.menu = null;
            } else {
                strip.open(a, .panel, target, c.rects.get(c.node(button.index).id) orelse c.rects.get(c.node(box.index).id));
            }
        }
    }
    if (width >= chrome.slot_room_for_close) {
        ui.key(c, "slot-close");
        if (kit.iconButton(c, k, .close, .{ .size = 18, .radius = 4, .icon = 11, .label = "Close tab", .tip = .{ .text = tip.withChord(c, "Close tab", shortcuts.close_pane) } })) {
            handled = true;
            switch (target) {
                .chat => |pane| strip.queue(a, .{ .close_panel_tab = .{ .pane = pane, .tab = if (a.tabs.layout()) |s| s.groups[pane].active else 0 } }),
                .host => if (a.panels.active < a.panels.tabs.items.len) strip.queue(a, .{ .close_host_tab = a.panels.active }) else strip.queue(a, .{ .close = .host }),
                .files => strip.queue(a, .{ .close = .files }),
            }
        }
    }
    finish(c, a, target, box, handled);
}

/// The project the side panel's Changes or Git history tab shows; null for
/// its other tabs.
fn checkoutName(a: *const App) ?[]const u8 {
    const tab = a.panels.activeTab() orelse return null;
    return switch (tab.kind) {
        .diffs, .git => (strip.folder(a, strip.pickerPanel(a)) orelse return null).name,
        else => null,
    };
}

/// A click on the slot itself focuses it; a secondary click opens its menu.
fn finish(c: *ui.Context, a: *App, target: strip.Panel, box: ui.Div, handled: bool) void {
    if (!handled and box.clicked()) strip.queue(a, .{ .focus = target });
    if (kit.secondaryClicked(box)) strip.open(a, .panel, target, c.rects.get(c.node(box.index).id));
}

fn showDevicePicker(a: *const App) bool {
    if (a.settings.uiMode() == .zen and @import("workspace.zig").hostCount(a.devices.items) <= 1) return false;
    return true;
}

pub const Selected = struct { left: f32, right: f32 };

pub const overflow_pill_w: f32 = 34;

/// Shared pure geometry for the top row and the selected tab's bounds.
pub const TabWindow = struct {
    slot_w: f32,
    win_start: usize,
    win_end: usize,
    hidden_count: usize,
    selected_left: f32,
    selected_right: f32,
};

pub fn singleWindow(available: f32, n: usize, selected: usize, add_room: f32) TabWindow {
    if (n == 0) return .{
        .slot_w = 0,
        .win_start = 0,
        .win_end = 0,
        .hidden_count = 0,
        .selected_left = 0,
        .selected_right = 0,
    };
    const min_w: f32 = @floatFromInt(bar.tab_min_w);
    const single_slot_max: f32 = 240;
    const run_slot_max: f32 = 192;
    const fit_budget = @max(0, available - add_room);
    const min_needed = @as(f32, @floatFromInt(n)) * min_w + @as(f32, @floatFromInt(n -| 1)) * tab_gap;
    const overflowing = n > 1 and min_needed > fit_budget;
    const visible_budget = @max(0, fit_budget - (if (overflowing) overflow_pill_w + tab_gap else 0));
    const visible_count: usize = if (!overflowing)
        n
    else
        @max(@as(usize, 1), @min(n, @as(usize, @intFromFloat(@floor((visible_budget + tab_gap) / (min_w + tab_gap))))));
    const clamped_sel = @min(selected, n - 1);
    const win_start: usize = if (clamped_sel < visible_count) 0 else @min(n - visible_count, clamped_sel + 1 - visible_count);
    const win_end: usize = @min(n, win_start + visible_count);
    const hidden_count: usize = n -| (win_end - win_start);
    const slot_w: f32 = if (visible_count == 1)
        @min(single_slot_max, @max(48, @floor(visible_budget)))
    else
        std.math.clamp(
            @floor((visible_budget - @as(f32, @floatFromInt(visible_count - 1)) * tab_gap) / @as(f32, @floatFromInt(visible_count))),
            min_w,
            run_slot_max,
        );
    const rel_ix = clamped_sel -| win_start;
    const sel_left = @as(f32, @floatFromInt(rel_ix)) * (slot_w + tab_gap);
    return .{
        .slot_w = slot_w,
        .win_start = win_start,
        .win_end = win_end,
        .hidden_count = hidden_count,
        .selected_left = sel_left,
        .selected_right = sel_left + slot_w,
    };
}

pub const SingleItem = union(enum) {
    global: usize,
    panel: struct { pane: usize, tab: usize },
};

pub const SingleSpec = struct {
    n: usize,
    selected: usize,
    active_ws: usize,
    pane: usize,
    group_len: usize,
    group_active: usize,

    pub fn itemAt(spec: SingleSpec, ix: usize) SingleItem {
        if (spec.group_len <= 1) return .{ .global = ix };
        if (ix < spec.active_ws) return .{ .global = ix };
        if (ix < spec.active_ws + spec.group_len) {
            return .{ .panel = .{ .pane = spec.pane, .tab = ix - spec.active_ws } };
        }
        return .{ .global = ix - (spec.group_len - 1) };
    }

    /// Where `item` is in the row: `itemAt`'s inverse.
    pub fn indexOf(spec: SingleSpec, item: SingleItem) usize {
        return switch (item) {
            .global => |ws| if (spec.group_len <= 1 or ws < spec.active_ws) ws else if (ws == spec.active_ws) spec.selected else ws + spec.group_len - 1,
            .panel => |pt| spec.active_ws + pt.tab,
        };
    }
};

test "a top-row tab's number and the tab at that number agree" {
    const spec: SingleSpec = .{ .n = 5, .selected = 2, .active_ws = 1, .pane = 0, .group_len = 3, .group_active = 1 };
    for (0..spec.n) |ix| try std.testing.expectEqual(ix, spec.indexOf(spec.itemAt(ix)));
    const plain: SingleSpec = .{ .n = 3, .selected = 1, .active_ws = 1, .pane = 0, .group_len = 0, .group_active = 0 };
    for (0..plain.n) |ix| try std.testing.expectEqual(ix, plain.indexOf(plain.itemAt(ix)));
}

/// The tabs the top row numbers: in a split its workspaces, whose panes keep
/// their own tabs; else every tab of the single row.
pub fn rowSpec(a: *const App) SingleSpec {
    if (strip.chatCount(a) <= 1) return singleSpec(a);
    const n = a.tabs.items.items.len;
    return .{ .n = n, .selected = a.tabs.active, .active_ws = a.tabs.active, .pane = 0, .group_len = 0, .group_active = 0 };
}

pub fn singleSpec(a: *const App) SingleSpec {
    const ws_n = a.tabs.items.items.len;
    const active_ws = a.tabs.active;
    if (a.tabs.layout()) |s| {
        const g = &s.groups[s.focus];
        if (g.count() > 1) {
            return .{
                .n = ws_n + g.count() - 1,
                .selected = active_ws + g.active,
                .active_ws = active_ws,
                .pane = s.focus,
                .group_len = g.count(),
                .group_active = g.active,
            };
        }
    }
    return .{
        .n = ws_n,
        .selected = active_ws,
        .active_ws = active_ws,
        .pane = 0,
        .group_len = 0,
        .group_active = 0,
    };
}

/// A single-row tab's display identity, also when it holds a parked split.
fn singleTitleChat(a: *App, spec: SingleSpec, ix: usize) ?workspace.Chat {
    return switch (spec.itemAt(ix)) {
        .global => |ws| workspaceTitleChat(a, ws),
        .panel => chatOf(a, singleItemChat(a, spec, ix)),
    };
}

pub fn usesWindowedChatCaption(a: *const App) bool {
    return a.settings.uiMode() == .zen and !a.view.full_screen and !a.view.settings_open and
        a.selected != null and strip.count(a) == 1 and singleSpec(a).n == 1;
}

/// Keep the same project, title and branch in a single row. On a narrow
/// window the in-pane header gets the full width below the window controls.
pub fn chatTitleSlot(a: *const App) ?ui.Rect {
    if (!usesWindowedChatCaption(a) or a.view.write_open or a.bots.page != .none) return null;
    const frame = a.view.chrome;
    const x = @max(frame.x, caption.leading);
    const device: f32 = if (showDevicePicker(a)) chrome.device_room else 0;
    const w = frame.x + frame.width - x - caption.trailing - trailingReserve(a) - device - 12;
    if (w < 240) return null;
    return .{ .x = x, .y = 0, .w = w, .h = chrome.header_height };
}

pub fn singleItemChat(a: *const App, spec: SingleSpec, ix: usize) ?[]const u8 {
    return switch (spec.itemAt(ix)) {
        .global => |ws| workspaceChatId(a, ws),
        .panel => |pt| if (ix == spec.selected) a.selected else a.tabs.layout().?.groups[pt.pane].items.items[pt.tab].chat,
    };
}

// A sole blank tab is a caption. Keep the add button beside the label
// and use the same geometry for the drawn tab and its menu anchor.
fn visibleTabs(a: *const App, available: f32, spec: SingleSpec, add_room: f32) TabWindow {
    const width = if (a.isOnlyNewChat()) @min(available, 96 + add_room) else available;
    return singleWindow(width, spec.n, spec.selected, add_room);
}

pub fn selectedBounds(a: *const App) ?Selected {
    if (a.settings.uiMode() == .zen) return null;
    if (a.view.settings_open) return null;
    if (strip.count(a) != 1) return null;
    const spec = singleSpec(a);
    const n = spec.n;
    if (n == 0) return null;
    const left = @max(strip.leftInset(a), a.view.chrome.leading);
    const dev_room: f32 = if (showDevicePicker(a)) chrome.device_room else 0;
    const right_extra = trailingReserve(a);
    const available = @max(0, a.view.chrome.width - left - dev_room - caption.trailing - right_extra - 4);
    const win = visibleTabs(a, available, spec, 27);
    const lane_offset = left - a.view.chrome.leading;
    const start = lane_offset + win.selected_left;
    const end = lane_offset + win.selected_right;
    return .{ .left = @max(0, start), .right = @min(a.view.chrome.width, end) };
}

fn zenTabStartX(a: *const App) f32 {
    const open_x = @max(@max(a.settings.sidebarWidth(), a.view.sidebar_width) + chrome.zen_gutter, caption.leading + 24 + 14);
    const closed_x = caption.leading + 24 + (if (a.view.settings_open) @as(f32, 0) else 56) + 14;
    const t = std.math.clamp(a.view.sidebar_width / @max(1, a.settings.sidebarWidth()), 0, 1);
    return closed_x + (open_x - closed_x) * t;
}

/// Where the top row's tabs go and how much room they have: one rule for
/// the single row and the split row, so opening or closing a split leaves
/// every tab, the "+N" and the "+" where they were (only the active tab
/// morphs). A split keeps the device picker's room, empty.
pub const TopRowLane = struct { x: f32, available: f32, add_room: f32 };

pub fn topRowLane(c: *ui.Context, a: *const App, left: f32, n: usize) TopRowLane {
    const zen = a.settings.uiMode() == .zen;
    const settings_open = a.view.settings_open;
    const dev_room: f32 = if (!settings_open and showDevicePicker(a)) chrome.device_room else 0;
    const right_extra = trailingReserve(a);
    const x = if (a.view.full_screen) chrome.fsTabsX(a.view.sidebar_width) else if (zen) zenTabStartX(a) else a.view.sidebar_width + left;
    // The compact rail sits below the title bar. A split may reclaim that
    // space for its panes, but the window's tab row has it in either case.
    const rail = @max(0, a.view.chrome.x - a.view.chrome.leading - a.view.sidebar_width);
    const available = if (a.view.full_screen or zen)
        @max(0, c.size.w - x - dev_room - caption.trailing - right_extra - 12)
    else
        @max(0, a.view.chrome.width + rail - a.view.chrome.tab_reserve - left - dev_room - caption.trailing - right_extra - 4);
    const show_add = !settings_open and (!zen or n > 1);
    return .{ .x = x, .available = available, .add_room = if (show_add) 27 else 0 };
}

const max_single_slots = 64;

fn singlePillSize(c: *ui.Context, a: *App, item: SingleItem, w: f32, zen: bool) PillSize {
    const key_ix = switch (item) {
        .global => |ws| ws,
        .panel => |pt| 1000 + pt.tab,
    };
    return pillSize(c, a, key_ix, w, if (zen) 28 else 30);
}

fn zenLabelStyle(vis: TabVisual) ui.TextStyle {
    return .{ .size = 12.5, .line_height = 16, .weight = vis.weight, .color = vis.fg };
}

fn singleParts(c: *ui.Context, w: f32, h: f32, lead: ?Lead, trailing: bool) tab_parts.Parts {
    const spec: tab_parts.Spec = .{ .width = w, .height = h, .agents = 1, .close_w = if (trailing) 16 else 0 };
    return if (lead) |l| leadParts(c, l, spec) else tab_parts.layout(spec);
}

/// The card draws before the tab strip. Measure its selected tab in this
/// frame, including any reveal, rather than reading last frame's anchor.
pub fn activeTabNamesChat(c: *ui.Context, a: *App, k: theme.Colors, chat: workspace.Chat) bool {
    if (a.settings.uiMode() != .zen or a.view.full_screen or a.view.settings_open or strip.count(a) != 1) return false;
    const spec = singleSpec(a);
    const ix = spec.selected;
    if (spec.n < 2 or ix >= spec.n or !std.mem.eql(u8, singleItemChat(a, spec, ix) orelse return false, chat.id)) return false;
    const lane = topRowLane(c, a, 0, spec.n);
    const win = visibleTabs(a, lane.available, spec, lane.add_room);
    if (ix < win.win_start or ix >= win.win_end or ix - win.win_start >= max_single_slots or win.selected_right > lane.available) return false;
    // One pane has one agent and no stack count. Its active tab always
    // reserves the close. Both the full text and the reveal must fit.
    const size = singlePillSize(c, a, spec.itemAt(ix), win.slot_w, true);
    const parts = singleParts(c, @min(size.w, size.target_w), size.h, null, true);
    return c.text.width(chatTitle(chat).?, zenLabelStyle(tabStyle(k, true, false))) <= parts.title.w;
}

fn single(c: *ui.Context, a: *App, k: theme.Colors, left: f32) void {
    const zen = a.settings.uiMode() == .zen;
    const settings_open = a.view.settings_open;
    const show_dev = !settings_open and showDevicePicker(a);
    const dev_room: f32 = if (show_dev) chrome.device_room else 0;
    const right_extra = trailingReserve(a);
    const spec = singleSpec(a);
    const n = spec.n;
    const selected = spec.selected;
    // One windowed Zen conversation reads as a caption, not a selected tab in an empty strip.
    const lone_caption = usesWindowedChatCaption(a);
    const caption_text: ui.TextStyle = .{ .size = 11.5, .line_height = 15, .weight = .semibold, .color = k.text };
    const caption_dot_w: f32 = 5;
    const row_lane = topRowLane(c, a, left, n);
    const lane_x = if (lone_caption) @max(caption.leading, a.view.chrome.x + 16) - 8 else row_lane.x;
    const available = if (lone_caption and zen)
        @max(0, c.size.w - lane_x - dev_room - caption.trailing - right_extra - 12)
    else
        row_lane.available;
    const add_room = row_lane.add_room;
    const show_add = add_room > 0;
    const blank_caption = a.isOnlyNewChat();
    const win = visibleTabs(a, available, spec, add_room);
    a.view.strip.top_hidden = win.hidden_count;
    const win_start = win.win_start;
    const win_end = win.win_end;
    const hidden_count = win.hidden_count;
    const slot_w = win.slot_w;
    if (zen and n == 1) {
        const only_chat = singleItemChat(a, spec, 0);
        if (only_chat == null or (lone_caption and !a.view.write_open and a.bots.page == .none and a.findChat(only_chat.?) != null)) {
            if (chatTitleSlot(a)) |area| {
                const header = @import("view_chat_header.zig");
                // A preview belongs to the chat, not the global strip. Use
                // spare caption space without displacing tabs or devices.
                const preview = @import("view_browser.zig");
                const launch_w = preview.launcherWidth(a);
                const show = launch_w > 0 and area.w >= 240 + launch_w + 6;
                const title_w = if (show) area.w - launch_w - 6 else area.w;
                const title_area = ui.div(c).fixed().offset(area.x, area.y).size(title_w, area.h).column().justifyCenter().clip().layer(2);
                header.drawTitlebar(c, a, k, a.selected.?, title_w);
                title_area.end();
                if (show) {
                    const launch = ui.div(c).fixed().offset(area.x + title_w + 6, area.y).size(launch_w, area.h).center().layer(2);
                    preview.launcher(c, a, k);
                    launch.end();
                }
                if (a.view.chrome.leading == 0) {
                    ui.div(c).fixed().offset(area.x, area.h - 1).size(a.view.chrome.width, 1).bg(k.border.alpha(0.45)).end();
                }
            }
            if (show_dev) devicePicker(c, a, k);
            return;
        }
    }
    // A tab run may leave room to its right. Never shrink its tabs to
    // make the preview button fit, or duplicate the fullscreen launcher.
    const preview = @import("view_browser.zig");
    const launch_w = if (a.view.full_screen) 0 else preview.launcherWidth(a);
    const tabs_w = slot_w * @as(f32, @floatFromInt(n)) + tab_gap * @as(f32, @floatFromInt(n -| 1)) + add_room;
    if (launch_w > 0 and hidden_count == 0 and available >= tabs_w + launch_w + 12) {
        const launch = ui.div(c).fixed().offset(lane_x + available - launch_w, 0).size(launch_w, chrome.header_height).center().layer(3);
        preview.launcher(c, a, k);
        launch.end();
    }
    ui.key(c, "panel-tabs");
    const lane = ui.div(c).fixed().offset(lane_x, chrome.tab_top).size(available, chrome.tab_height + chrome.tab_top).clip().layer(2);
    defer lane.end();
    var row = ui.div(c).absolute().offset(0, 0).row().h(chrome.tab_height).gap(tab_gap).itemsCenter();
    if (lone_caption) row = row.wFull().justifyEnd();
    defer row.end();
    // Sizes first (`pillSize`, one key per top-row tab, shared with the split
    // row): while any tab's width eases, its neighbours follow the layout and
    // don't also slide.
    var sizes: [max_single_slots]PillSize = undefined;
    var any_moving = false;
    const shown_n = @min(win_end - win_start, sizes.len);
    for (0..shown_n) |i| {
        const ix = win_start + i;
        const chat = singleTitleChat(a, spec, ix);
        const label = chatTitle(chat) orelse "New tab";
        const w: f32 = if (lone_caption)
            @min(slot_w, @ceil(c.text.width(label, caption_text)) + 16 + caption_dot_w + 6 + 14 + 6 + 22)
        else if (zen and n == 1) blk: {
            // Padding, the leading group, its gap, the title and the close.
            const lead_w = switch (spec.itemAt(ix)) {
                .global => |ws| tab_parts.leadWidth(
                    if (chat != null) @max(1, workspaceAgentMarks(a, ws, chat).len) else 1,
                    countWidth(c, bar.workspacePill(label, workspacePaneCount(a, ws)).badge),
                ),
                .panel => tab_parts.leadWidth(1, 0),
            };
            break :blk @min(slot_w, @max(140, c.text.width(label, .{ .size = 12.5, .weight = .medium }) + 16 + lead_w + 2 * tab_parts.title_space + 16));
        } else slot_w;
        sizes[i] = singlePillSize(c, a, spec.itemAt(ix), w, zen);
        any_moving = any_moving or sizes[i].moving;
    }
    a.view.strip.top_row_frame = c.frame;
    const track = if (n > 1) tabTrack(c, k) else null;
    for (win_start..win_start + shown_n) |ix| {
        const item = spec.itemAt(ix);
        const chat = singleItemChat(a, spec, ix);
        const panes_n = switch (item) {
            .global => |ws| workspacePaneCount(a, ws),
            .panel => @as(usize, 1),
        };
        const ch = singleTitleChat(a, spec, ix);
        const label = chatTitle(ch) orelse "New tab";
        const size = sizes[ix - win_start];
        const pill_w = size.w;
        ui.key(c, c.print("panel-tab-{d}", .{ix}));
        const active = ix == selected;
        if (active) a.view.strip.top_pill_w = pill_w;
        if (active) a.view.strip.top_active_x = if (c.rects.get(c.peekId(null))) |r| r.x else null;
        const slide = tbm.slide(c, chromeMoving(c, a) or any_moving);
        const radius: f32 = if (lone_caption) 7 else size.h / 2;
        // The lone caption keeps its own spacing; a tab's parts are 4 px
        // apart from the title (`tab_parts.title_space`).
        var cap = ui.div(c).row().size(pill_w, size.h).px(8).gap(if (lone_caption) 6 else tab_parts.title_space).itemsCenter().rounded(radius).clip().control().motion(slide);
        if (!lone_caption and !blank_caption) cap = applyTabBox(cap, k, tabStyle(k, active, false), active);
        defer cap.end();
        if (active) {
            if (c.rects.get(c.node(cap.index).id)) |r| a.view.strip.active_tab_anchor = r;
        }
        const hot = cap.hovered();
        const vis = tabStyle(k, active and !blank_caption, hot);
        const state: status_view.Loudest = switch (item) {
            .global => |ws| workspaceState(a, ws),
            .panel => .one(a, chat),
        };
        const show_close = !blank_caption and !settings_open and (hot or (n > 1 and active));
        const show_spacer = !blank_caption and !show_close and (!zen or lone_caption);
        const has_trailing = show_close or show_spacer;
        const chord = tabChord(ix);
        const mark_key = c.print("panel-tab-mark-{d}", .{ix});
        // A split tab counts its panes, after its marks, in every mode.
        const lead: Lead = .{
            .key = mark_key,
            .chat = ch,
            .state = state,
            .title = label,
            .fallback = if (panes_n > 1) .widget else .@"chat-round-line",
            .tint = vis.icon,
            .place = chord,
            .marks = switch (item) {
                .global => |ws| workspaceAgentMarks(a, ws, ch),
                .panel => null,
            },
            .count = if (panes_n > 1) panes_n else null,
            .folded = switch (item) {
                .global => |ws| if (active) 1 else strip.tabsIn(a, ws),
                .panel => 1,
            },
            .ground = tabGround(a.view.full_screen, k, track != null, tabFill(k, vis, active, hot)),
        };
        // Cut to the width the tab is headed for, not each width on the way.
        const parts = singleParts(c, size.target_w, size.h, lead, has_trailing);
        const label_w: f32 = if (lone_caption)
            @max(0, size.target_w - (16 + caption_dot_w + 6 + 14 + 6 + (if (has_trailing) @as(f32, 22) else 0)))
        else
            @max(0, parts.title.w - foldedRoom(c, lead.folded));
        if (lone_caption) {
            ui.div(c).size(caption_dot_w, caption_dot_w).rounded(caption_dot_w / 2).bg(k.accent.alpha(0.92)).end();
            if (state.state == .idle) {
                project_style.glyph(c, k, if (ch) |chat_row| project_style.get(a, chat_row.space_id) else null, 14, if (ch != null) .folder else .@"chat-round-line", k.muted);
            } else {
                stateMark(c, k, mark_key, state, label, 14, null, vis.icon, chord);
            }
        } else {
            tabLead(c, a, k, lead, parts);
        }
        {
            const labels = waitingTip(c, a, k, ui.div(c).column().grow().w(0).clip(), lead);
            defer labels.end();
            if (lone_caption) {
                kit.ellipsisText(c, label, caption_text, label_w);
            } else if (zen) {
                kit.ellipsisText(c, label, zenLabelStyle(vis), label_w);
            } else {
                kit.ellipsisText(c, label, .{ .size = 12, .line_height = 14, .weight = vis.weight, .color = vis.fg }, label_w);
                // The second line, fading in as a split pill turns back into
                // this tab (and out on the first ⌘D, in `topWorkspacePill`).
                const sub_key = switch (item) {
                    .global => |ws| c.print("top-pill-sub-{d}", .{ws}),
                    .panel => |pt| c.print("top-pill-sub-p{d}", .{pt.tab}),
                };
                const sub = tbm.toward(c, .subline_fade, sub_key, ch != null);
                const sub_h = tbm.value(c, .subline_size, sub_key, if (ch != null) 12 else 0);
                if (ch != null and sub > 0.001 and sub_h > 0.5) {
                    const line = ui.div(c).column().h(sub_h).clip().opacity(sub);
                    defer line.end();
                    subline(c, a, k, ch.?, label_w);
                }
            }
        }
        foldedCount(c, k, lead.folded);
        var handled = false;
        if (show_close) {
            ui.div(c).size(16, 16).end();
            if (tabClose(c, k, pill_w, size.h, 8, 11, 1)) {
                handled = true;
                switch (item) {
                    .panel => |pt| strip.queue(a, .{ .close_panel_tab = .{ .pane = pt.pane, .tab = pt.tab } }),
                    .global => |ws| strip.queue(a, .{ .close_global_tab = ws }),
                }
            }
        } else if (show_spacer) ui.div(c).size(16, 16).end();
        if (!handled and cap.clicked() and ix != selected) {
            if (ix != selected) switch (item) {
                .panel => |pt| strip.queue(a, .{ .panel_tab = .{ .pane = pt.pane, .tab = pt.tab } }),
                .global => |ws| strip.queue(a, .{ .global_tab = ws }),
            };
        }
        if (kit.secondaryClicked(cap)) strip.open(a, .panel, .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 }, c.rects.get(c.node(cap.index).id));
    }
    {
        var hidden: status_view.Loudest = .{};
        for (0..n) |ix| if (ix < win_start or ix >= win_end) {
            const l: status_view.Loudest = switch (spec.itemAt(ix)) {
                .global => |ws| workspaceState(a, ws),
                .panel => .one(a, singleItemChat(a, spec, ix)),
            };
            if (session_state.rank(l.state) > session_state.rank(hidden.state)) hidden = l;
        };
        moreChip(c, a, k, .{
            .key = "panel-tabs-overflow",
            .hidden = hidden_count,
            .state = hidden,
            .h = if (zen) 28 else 26,
            .radius = if (zen) 14 else 13,
            .target = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 },
            .pane = null,
        });
    }
    if (track) |t| t.end();
    if (show_add) newTab(c, a, k);
    // Device is its own fixed trailing lane, never a tab's suffix.
    if (show_dev) devicePicker(c, a, k);
}

fn devicePicker(c: *ui.Context, a: *App, k: theme.Colors) void {
    const target = strip.active(a);
    const editable = target == .chat;
    const right_extra = trailingReserve(a);
    const lane = ui.div(c).fixed().offset(chrome.stripTrailingEdge(c.size.w, caption.trailing, right_extra) - chrome.device_room, chrome.tab_top).size(chrome.device_room, chrome.tab_height).pl(8).row().itemsCenter().justifyEnd().layer(3);
    defer lane.end();
    ui.key(c, "panel-device-trigger");
    var box = ui.div(c).row().h(18).px(if (editable) 4 else 0).gap(3).itemsCenter().rounded(4).clip();
    if (editable) box = box.hover(k.ink(0.10)).control();
    defer box.end();
    // Once a menu opens, retain the anchor of the control actually clicked
    // (the draft footer also offers this picker).
    if (editable and a.view.strip.menu != .device) {
        if (c.rects.get(c.node(box.index).id)) |r| a.view.strip.device_anchor = r;
    }
    icons.icon(c, .monitor, 10, k.muted, 0);
    kit.ellipsisText(c, strip.deviceLabel(a, strip.device(a, target)), .{ .size = 10, .line_height = 12, .color = k.muted }, chrome.device_room - 21 - (if (editable) @as(f32, 17) else 0));
    if (editable) {
        icons.icon(c, .@"alt-arrow-down", 9, k.muted, 0);
        if (box.clicked()) {
            const state = &a.view.strip;
            if (state.menu == .device and strip.same(state.target, target)) {
                state.menu = null;
            } else {
                strip.queue(a, .{ .focus = target });
                strip.open(a, .device, target, c.rects.get(c.node(box.index).id));
            }
        }
    }
}
