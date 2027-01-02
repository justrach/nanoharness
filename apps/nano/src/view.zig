//! The window, laid out as Harness's (crates/ui/src/shell.rs): the sidebar
//! on the left, the open chat on the right with its header in the title
//! bar's row, and over both the title bar's buttons: the sidebar toggle,
//! back and forward through the tabs, and a new tab. A split tab shows its
//! panes side by side (⌘D) or stacked via the panel menu.
const std = @import("std");
const nanoui = @import("nanoui");
const haptic = @import("haptic_drags.zig");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const sidebar = @import("view_sidebar.zig");
const transcript_view = @import("view_transcript.zig");
const tabs = @import("tabs.zig");
const settings_view = @import("view_settings.zig");
const App = @import("app.zig").App;
const chrome = @import("panel_chrome.zig");
const strip = @import("view_tab_strip.zig");
const panel_chrome = @import("view_panel_chrome.zig");
const pasted_text = @import("view_pasted_text.zig");

test {
    _ = @import("tests_selection_retention.zig");
    _ = @import("peer_message.zig");
}

test "retention selection fully masked horizontal text cannot capture a gutter drag" {
    const Probe = struct {
        fn draw(_: *@This(), c: *ui.Context) void {
            const root = ui.div(c).column().wFull().hFull();
            c.node(root.index).style.selectable = true;
            defer root.end();
            const masked = ui.div(c).absolute().offset(0, 0).size(20, 24).clip();
            const hidden = ui.div(c).absolute().offset(30, 0).w(100);
            ui.text(c, "Hidden text", .{ .size = 14 });
            hidden.end();
            masked.end();
            const visible = ui.div(c).absolute().offset(100, 0).w(120);
            ui.text(c, "Visible text", .{ .size = 14 });
            visible.end();
        }
    };
    @import("theme.zig").registerFonts();
    var probe: Probe = .{};
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&probe, Probe.draw), .{ .width = 300, .height = 100 });
    defer t.deinit();
    t.settle(0.1);
    const leaf = findNearestSelectableLeaf(&t.ctx, .{ .x = 10, .y = 10 }) orelse return error.NoSelectionCandidate;
    try std.testing.expectEqualStrings("Visible text", t.ctx.nodes.items[leaf.index].content.text.str);
}

/// Where the title bar's buttons start: right of the traffic lights.
fn clusterX() f32 {
    return @import("window_chrome.zig").leading;
}
/// Three 24-point buttons, 8 then 2 points apart.
const cluster_w: f32 = 24 * 3 + 8 + 2;

pub fn view(a: *App, c: *ui.Context) void {
    // Settings › Appearance's Reduce motion before anything reads it.
    @import("view_settings_appearance.zig").applyReduceMotion(c, a);
    // nanoui's switch follows Settings › Appearance › Haptic feedback.
    nanoui.haptics.setEnabled(a.settings.get(.haptics_enabled));
    @import("performance.zig").begin(a, c);
    a.markdown_cache.beginFrame();
    a.markdown_stream.beginFrame();
    @import("frame_profile.zig").beginPass();
    a.view.in_pre_tree = true;
    defer a.view.in_pre_tree = false;
    @import("view_picker.zig").prepare(a);
    // The themes Settings › Appearance picked, for every palette drawn now.
    theme.light_id = a.settings.themeId(false);
    theme.dark_id = a.settings.themeId(true);
    if (!a.offscreen) if (a.window) |w| {
        const native_fs = w.isFullScreen();
        if (native_fs != a.view.full_screen_native) {
            a.view.full_screen_native = native_fs;
            a.applyFullScreenState(native_fs);
        }
    };
    const fs = a.view.full_screen;
    const dark = a.dark orelse nanoui.isDark();
    c.theme = theme.ui(dark);
    @import("view_settings_appearance.zig").applyUiFont(c, a);
    // The accent Settings › Appearance chose, in place of the theme's.
    const base = @import("view_settings_appearance.zig").withAccent(theme.colors(dark), a);
    const surfaces = @import("surface_palette.zig");
    const requested = surfaces.requested(a.settings.text("surface"), base.recommended_frosted);
    const peek_early: []const u8 = if (comptime @hasField(ui.Context, "snapshot_request")) c.snapshot_request else "";
    const setup_opaque = a.view.setup != null and !std.mem.startsWith(u8, peek_early, "settings");
    const k = surfaces.apply(base, @import("app_surface.zig").sync(a, requested and !setup_opaque, dark));
    const canvas_bg: ui.Color = if (fs) ui.Color.black else if (k.frosted) .transparent else k.shell;
    c.theme.background = canvas_bg;
    c.theme.surface = k.composer;
    // Context.begin seeded an implicit root before the view resolved its
    // live theme. It must not leave an opaque sheet under a glass window,
    // and in minimal fullscreen the outer bezel is always pure #000000 black.
    c.node(0).style.background = canvas_bg;
    c.setZoom(a.settings.uiFontSize() / 16.0);
    @import("view_transcript.zig").column_w = @import("view_settings_appearance.zig").transcriptWidth(a);
    a.ansi = k.ansi;
    if (a.tick(c.time)) |wait| c.frameIn(wait);
    sidebar.wakeDue(c, a);
    if (a.transcript.arrival) |r| {
        if (c.reduced_motion or c.reduce_motion or (c.time - r.started) * 1000 >= @import("veil.zig").arrival_ms)
            a.transcript.arrival = null;
    }
    // A loader or a once-a-second clock must not become the display-link
    // rate in the middle of a scroll. The link takes the soonest request.
    if (c.scroll_moved.count() > 0) c.frameIn(1.0 / 120.0);
    if (a.view.last_win_w > 0 and (@abs(c.size.w - a.view.last_win_w) > 0.5 or @abs(c.size.h - a.view.last_win_h) > 0.5)) {
        a.view.resize_until = c.time + 0.16;
    }
    a.view.last_win_w = c.size.w;
    a.view.last_win_h = c.size.h;
    if (!a.offscreen and c.time < a.view.resize_until) c.frameIn(1.0 / 120.0);
    c.title_bar_height = if (fs) 0 else sidebar.titlebar_h;
    @import("view_kit.zig").beginFrame(c, k);
    // Closed, the popups' shared cursor starts over at the next one's choice.
    if (!popupOpen(a)) a.view.popup = .{};
    // Box edges on the device's pixels, a half toward zero, as GPUI's
    // taffy.rs puts them; text keeps the line heights nano gives it.
    if (comptime @hasField(ui.Context, "pixel_snap_text")) {
        c.pixel_snap = true;
        c.pixel_snap_text = false;
    }
    // Hover as GPUI's: none after the keyboard until the pointer moves.
    if (comptime @hasField(ui.Context, "keyboard_hides_hover")) c.keyboard_hides_hover = true;
    // A live snapshot asking for Settings (nanoui's NANOUI_LIVE_SNAPSHOT,
    // "settings" or "settings:<section>"): drawn in that frame alone, which
    // isn't shown; what the window shows is put back after.
    const peek: []const u8 = if (comptime @hasField(ui.Context, "snapshot_request")) c.snapshot_request else "";
    const Shown = struct { open: bool, section: @import("settings.zig").Section };
    var shown: ?Shown = null;
    if (std.mem.startsWith(u8, peek, "settings")) {
        shown = .{ .open = a.view.settings_open, .section = a.settings.section };
        a.view.settings_open = true;
        if (std.mem.indexOfScalar(u8, peek, ':')) |at| if (@import("settings.zig").Section.fromKey(peek[at + 1 ..])) |sec| {
            a.settings.section = sec;
        };
    }
    defer if (shown) |was| {
        a.view.settings_open = was.open;
        a.settings.section = was.section;
    };
    // Settings › Accounts' sign out that asks first doesn't outlive the
    // page: another page, or Settings closed by any route, puts it away.
    if (!a.view.settings_open or a.settings.section != .agents) @import("view_settings_accounts.zig").leave(a);
    // Another client can change the selected Mac's preference while away.
    if (!a.view.settings_open or a.settings.section != .harnesses) {
        a.view.agents.awake.generation = null;
        a.view.agents.device_menu = false;
        a.view.agents.title_menu = null;
    }
    // Text breaks into lines where the GPUI app breaks it, with a nanoui
    // that has its rule (justrach/nanoui gpui-wrap).
    if (comptime @hasField(@TypeOf(c.text.*), "wrap_rule")) c.text.wrap_rule = .glyph_positions;
    // Glyphs land on the device's pixels as GPUI's `paint_glyph` puts them.
    if (comptime @hasField(@TypeOf(c.text.*), "glyph_snap")) c.text.glyph_snap = .half_toward_zero;
    // A line taller than its font's centres its glyphs as GPUI's
    // `ShapedLine::paint` does (justrach/nanoui baseline_rule).
    if (comptime @hasField(@TypeOf(c.text.*), "baseline_rule")) c.text.baseline_rule = .glyph_box;
    // Last frame's let-go transcript, now nothing drawn reads it.
    a.reap();
    @import("app_subagents.zig").settleFrame(a);
    @import("app_browser.zig").settleFrame(a);
    @import("app_mcp_apps.zig").saveTabs(a);
    @import("app_browser.zig").syncPreviewConsumers(a);
    @import("view_settings_theme_import.zig").settleFrame(a);
    @import("view_settings_devices_updates.zig").settleFrame(a);
    @import("view_setup.zig").ensureChecked(a);
    if (a.view.setup != null and shown == null) {
        // Dedicated full-window onboarding screen: nothing from the workspace,
        // sidebar, tab strip, or popovers mounts or receives input underneath.
        a.view.in_pre_tree = false;
        @import("view_setup.zig").settleFocus(c, a);
        _ = @import("view_setup.zig").keys(c, a);
        if (a.view.setup != null) {
            if (!setup_opaque) _ = @import("app_surface.zig").sync(a, false, dark);
            const solid_shell = @import("view_setup.zig").opaqueColor(base.shell);
            c.theme.background = solid_shell;
            c.node(0).style.background = solid_shell;
            @import("view_setup.zig").overlay(c, a, base);
            // The Computer Use host is already accepting requests. Its decision
            // and deadline must remain reachable while the workspace is unmounted.
            @import("view_cua_overlay.zig").overlay(c, a, base);
            @import("window_chrome.zig").draw(c, a, base);
            @import("app_browser.zig").syncNative(a, c);
            @import("frame_profile.zig").frame(a, c);
            return;
        }
    }
    @import("pane_gesture.zig").observe(a, c);
    settleSelectionPreTree(a, c);
    // Capture once, before drawing the search can blur it on a pointer
    // press. An open but unfocused search must not steal another field.
    if (c.input.pressed and a.view.sidebar_press_frame != c.frame) {
        a.view.sidebar_press_frame = c.frame;
        const focused_sidebar = if (c.rects.get(c.focus)) |r| r.x < a.view.sidebar_width else false;
        a.view.sidebar_press_focus = @import("view_sidebar_search.zig").hasFocus(a) or focused_sidebar;
        // A press out of a menu holding the keys closes it and drops them,
        // to no one: its focus handle goes with it (`restore_mounted_focus`).
        a.view.press_kept_keys = a.view.sidebar_press_focus or menuKeepsKeys(a);
    }
    strip.settle(a);
    @import("workflow_side.zig").settle(a);
    @import("view_attachment_drop.zig").prepare(a);
    if (!@import("whats_new.zig").keys(c, a) and !pasted_text.keys(c, a) and !@import("view_image_zoom.zig").keys(c, a)) keys(c, a);
    @import("view_fullscreen_chrome.zig").updatePeek(c, a);
    if (shown == null) strip.rendering.updateWindowedPeek(c, a);
    c.setZoom(a.settings.uiFontSize() / 16.0);
    if (!a.offscreen and c.time < a.view.resize_until) c.frameIn(1.0 / 120.0);
    a.syncPeers();
    // Replies can arrive after select() marked the chat seen. Clear their
    // Done check before drawing the sidebar, including on window activation.
    if (c.input.window_active and selectedChatVisible(a)) {
        if (a.selected) |id| a.markSeen(id);
    }
    @import("app_browser.zig").linkReturnFrame(c, a);
    a.view.in_pre_tree = false;
    if (!a.view.space_menu) a.view.space_anchor = null;
    a.view.strip.active_folder_anchor = null;
    a.view.strip.active_tab_anchor = null;
    var strip_layout: strip.rendering.Layout = undefined;
    var pane_widths: [tabs.max_panes]?f32 = @splat(null);
    {
        const root = ui.div(c).row().sizeFull().bg(if (fs) ui.Color.black else k.shell);
        defer root.end();
        // One retained analytical spring, independent of the sidebar's mount
        // state. Use the faster spring with the scheme's usual damping to
        // keep Expressive's overshoot small on a full-width slide.
        const side_width = a.settings.sidebarWidth();
        const show_side = if (a.view.settings_open) !settings_view.compactComputerUse(a, c.size.w) else a.view.sidebar_open;
        const target_width: f32 = if (show_side) side_width else 0;
        if (!a.view.sidebar_ready or a.view.settings_open or c.reduced_motion or c.reduce_motion) {
            a.view.sidebar_width = target_width;
            a.view.sidebar_ready = true;
            a.view.sidebar_tween = null;
        } else {
            const spring = ui.motion.Spring.fromRatio(
                c.motion_scheme.spatial(.default).dampingRatio(),
                c.motion_scheme.spatial(.fast).stiffness,
            );
            if (@import("app.zig").SidebarTween.step(
                &a.view.sidebar_tween,
                &a.view.sidebar_width,
                target_width,
                c.time,
                a.window != null and !a.offscreen,
                spring,
            )) {
                // Stop at the open edge only when approaching it from below.
                // A narrower dock target still needs frames to move its controls.
                const opening = a.view.sidebar_tween.?.from < target_width;
                if (opening and a.view.sidebar_width >= target_width and c.motion_scheme != .expressive) {
                    a.view.sidebar_width = side_width;
                    a.view.sidebar_tween = null;
                } else {
                    c.frame_in = null;
                    c.animationFrame();
                }
            }
        }
        @import("view_fullscreen_chrome.zig").stepLeftPeek(c, a);
        @import("view_drag.zig").update(c, a);
        const top_inset: f32 = if (fs) chrome.fs_top_inset else chrome.header_height;
        const floating_sidebar = @import("view_fullscreen_chrome.zig").leftPeekCovers(a);
        // The flush sidebar seam belongs to a window. Fullscreen keeps a
        // single black surround behind both pinned and floating navigation.
        const joined = !fs and !floating_sidebar and a.view.sidebar_width >= side_width;
        {
            ui.key(c, "sidebar-slot");
            const slot = ui.div(c).w(a.view.sidebar_width).hFull().clip();
            defer slot.end();
            if (a.view.sidebar_width > 0 and !floating_sidebar) {
                // Shrink only the viewport on close; anchor at x = 0 and expand
                // smoothly during underdamped Expressive overshoot so the
                // divider stays flush without detaching from the left edge.
                const content = ui.div(c).absolute()
                    .offset(@min(@as(f32, 0), a.view.sidebar_width - side_width), 0)
                    .w(@max(side_width, a.view.sidebar_width))
                    .hFull().bg(if (fs) ui.Color.black else panel_chrome.zenSidebarBg(k));
                defer content.end();
                if (a.view.settings_open) settings_view.nav(c, a, k) else sidebar.sidebar(c, a, k);
                if (!fs and !joined) ui.div(c).absolute().offset(side_width - 1, 0).w(1).hFull().bg(panel_chrome.zenEdge(k)).end();
            }
        }
        if (joined) panel_chrome.sidebarSeam(c, k, a.view.sidebar_width, 0);
        a.view.seam_inset = 2;
        const ws_gutter = chrome.zen_gutter;
        const layout = a.tabs.layout();
        const github_host = strip.hasHost(a) and @import("app_github_repository.zig").surface(a);
        const preferred_host = if (github_host) @max(chrome.right_pane_default, a.settings.rightPaneWidth()) else a.settings.rightPaneWidth();
        const across = if (layout) |s| s.axis == .horizontal and !s.zoomed else true;
        const rail = sidebar.railWidth(a, c.size.w, c.size.h, a.view.sidebar_width, if (across) strip.chatCount(a) else 1);
        // A narrow split can fit inline titles only in the middle of the
        // slide. Once wrapped, keep that row until we know the final width.
        const keep_row = a.view.sidebar_tween != null and a.view.chrome.y > top_inset;
        a.view.chrome = workspaceFrame(a, c.size.w - rail, c.size.h, a.view.sidebar_width, side_width, across, github_host, preferred_host);
        a.view.chrome.x += rail;
        transcript_view.slide_chat_width = if (a.view.sidebar_tween) |tw|
            (if (strip.layoutExpanded(a) != null) null else workspaceFrame(a, c.size.w, c.size.h, @max(tw.from, tw.to), side_width, across, github_host, preferred_host).chat_width)
        else
            null;
        strip_layout = strip.rendering.layout(c, a);
        if (keep_row) strip_layout.inline_headers = null;
        const separate_headers = strip_layout.pane_row and strip_layout.inline_headers == null;
        if (fs and (keep_row or @import("view_fullscreen_chrome.zig").needsNavigationRow(a))) {
            const extra = chrome.header_height - chrome.fs_handle_h;
            a.view.chrome.y += extra;
            a.view.chrome.height = @max(0, a.view.chrome.height - extra);
        }
        if (!fs and separate_headers) {
            // Give the split a single continuous header with a hairline
            // below the controls. The column gutter only separates panes.
            const extra = chrome.tab_height + 1;
            a.view.chrome.y += extra;
            a.view.chrome.height = @max(0, a.view.chrome.height - extra);
        }
        ui.key(c, "main-column");
        const main = ui.div(c).column().grow().w(0).hFull();
        defer main.end();
        if (joined) panel_chrome.clipLeadingCorners(main, true, true);
        const inset = a.view.chrome.outer;
        if (!fs) {
            // Let the windowed title bar share the page surface. Fullscreen
            // keeps its black handle and pane headers above the page.
            // Both the inline and the second-row titles need the same
            // backing, including the spaces above the resize targets.
            const opacity = if (strip_layout.pane_row) 1 else 1 - inset / ws_gutter;
            const bar_bottom = if (separate_headers) top_inset + chrome.tab_height else top_inset;
            ui.key(c, "workspace-titlebar-fill");
            // Keep the separator inside the title bar. Wrapping titles during
            // a drag must not change the workspace's child index, but switching
            // to fullscreen still needs fresh geometry for its controls.
            const fill = ui.div(c).absolute().wFull().h(bar_bottom).bg(panel_chrome.zenPageBg(k).alpha(opacity));
            defer fill.end();
            if (separate_headers) {
                ui.div(c).absolute().offset(0, bar_bottom).wFull().h(1).bg(panel_chrome.zenEdge(k)).end();
            }
        }
        if (a.view.settings_open) {
            const wrap = ui.div(c).row().pt(if (fs) chrome.fs_handle_h else top_inset).pl(a.view.chrome.leading).pr(inset).pb(inset).hFull().wFull();
            defer wrap.end();
            const col = ui.div(c).column().grow().w(0).hFull();
            defer col.end();
            if (fs) @import("view_fullscreen_chrome.zig").settingsHeader(c, a);
            ui.key(c, "zen-settings-page-card");
            const card = panel_chrome.workspaceBody(c, k, fs, inset).grow().wFull().h(0).clip();
            defer card.end();
            settings_view.page(c, a, k);
        } else {
            const workspace = ui.div(c).row().pt(if (fs) a.view.chrome.y - chrome.fs_pane_header_h else a.view.chrome.y).pl(rail + a.view.chrome.leading).pr(inset).pb(inset).hFull().wFull();
            defer workspace.end();
            const expanded = strip.layoutExpanded(a);
            if (expanded == null or expanded.? == .chat) {
                const only = expanded != null;
                if (only) a.view.chrome.chat_width = a.view.chrome.width;
                const nested_github = githubChildInSplit(a);
                const chat = ui.div(c).column().w(a.view.chrome.chat_width + (if (nested_github) a.view.chrome.host_width + ws_gutter else 0)).hFull();
                defer chat.end();
                if (a.tabs.layout()) |s| {
                    if (!s.zoomed and !only and s.panes.items.len > 1) panes(c, a, k, s, &pane_widths) else chatPanel(c, a, k);
                } else chatPanel(c, a, k);
            }
            if (strip.hasHost(a) and !githubChildInSplit(a) and (expanded == null or expanded.? == .host)) {
                if (expanded == null) {
                    if (strip.joinedPreview(a)) {
                        previewSeam(c, k, ws_gutter, fs);
                    } else ui.div(c).w(ws_gutter).hFull().end();
                }
                if (expanded != null) a.view.chrome.host_width = a.view.chrome.width;
                hostPanel(c, a, k);
            }
            if (strip.hasFiles(a) and (expanded == null or expanded.? == .files)) {
                if (expanded == null) ui.div(c).w(ws_gutter).hFull().end();
                if (expanded != null) a.view.chrome.files_width = a.view.chrome.width;
                const fcol = ui.div(c).column().w(a.view.chrome.files_width).hFull();
                defer fcol.end();
                if (fs) @import("view_fullscreen_chrome.zig").filesHeader(c, a, a.view.strip.focused == .files);
                const files = panel_chrome.workspaceBody(c, k, fs, inset).grow().wFull().h(0).clip();
                defer files.end();
                if (c.input.pressed and files.interaction().hovered) a.view.strip.focused = .files;
                @import("view_files.zig").explorer(c, a, k);
            }
        }
        sidebar.compactRail(c, a, k, rail);
    }
    if (!fs) {
        strip.draw(c, a, k, strip_layout, &pane_widths);
        titlebar(c, a, k);
        @import("window_chrome.zig").draw(c, a, k);
    } else {
        const fs_chrome = @import("view_fullscreen_chrome.zig");
        fs_chrome.drawTabsButton(c, a);
        fs_chrome.drawLeftHandle(c, a);
        fs_chrome.drawLeftPeek(c, a, k);
        fs_chrome.drawTopPeek(c, a, strip_layout, &pane_widths);
    }
    if (c.input.released) a.view.sidebar_press_focus = false;
    const popup = surfaces.popup(k);
    if (!fs) trailing(c, a, popup);
    @import("view_question.zig").overlay(c, a, k);
    @import("view_diffs.zig").overlays(c, a, popup);
    @import("view_artifact_viewer.zig").overlays(c, a, popup);
    @import("view_actions.zig").overlays(c, a, popup);
    @import("view_workflow_composer.zig").menu(c, a, popup);
    @import("view_menus.zig").menus(c, a, popup);
    @import("view_sidebar_menus.zig").menus(c, a, popup);
    @import("view_picker.zig").popover(c, a, popup);
    @import("view_account_usage.zig").overlay(c, a, popup);
    @import("view_agent_work.zig").overlay(c, a, popup);
    @import("view_context.zig").overlay(c, a, popup);
    @import("view_drag.zig").overlay(c, a, popup);
    @import("view_chat_menu.zig").overlays(c, a, popup);
    @import("view_link_menu.zig").overlay(c, a, popup);
    closeChoice(c, a, popup);
    @import("app_file_editor.zig").dialog(c, a, popup);
    @import("view_updates.zig").overlayCard(c, a, popup);
    @import("view_updates.zig").updatesPopover(c, a, popup);
    undoToast(c, a, popup);
    refusedSplitToast(c, a, popup);
    @import("view_cua_overlay.zig").overlay(c, a, popup);
    // Over everything, as the GPUI app's deferred palette (priority 2).
    @import("view_tab_cycle.zig").overlay(c, a, popup);
    @import("view_palette.zig").overlay(c, a, popup);
    @import("view_tab_overview.zig").overlay(c, a, popup);
    @import("view_custom_theme_studio.zig").overlay(c, a, popup);
    @import("view_updates.zig").forceRestartDialog(c, a, k);
    @import("view_project_setup.zig").overlay(c, a, popup);
    @import("view_open_chooser.zig").overlay(c, a, popup);
    @import("swarm.zig").overlay(c, a, popup);
    @import("whats_new.zig").overlay(c, a, popup);
    @import("view_image_zoom.zig").draw(c, a, k);
    pasted_text.draw(c, a, popup);
    @import("app_browser.zig").syncNative(a, c);
    settleSelectionPostTree(a, c);
    if (shown == null) settings_view.restoreEditor(c, a);
    // After the overlays: a click that opens a menu has opened it.
    if (handsKeysBack(.{
        .released = c.input.released,
        .composer_drawn = a.view.composer_frame == c.frame,
        .nothing_focused = c.focus == 0,
        .kept = a.view.press_kept_keys or menuKeepsKeys(a) or c.selection.moved or c.selection.text.items.len > 0,
    })) {
        // In the next frame, not this one again: what a release leaves for
        // the next frame's start (a drop's split) must not run under this one.
        // A press in Changes leaves its letters to the review instead.
        if (@import("view_diffs.zig").holdsKeys(c, a)) {
            a.panels.keys_held = true;
        } else {
            a.view.focus_composer = true;
            c.frameIn(0);
        }
    }
    @import("frame_profile.zig").frame(a, c);
}

/// A menu that takes the keys for itself (`window.focus` as it opens): the
/// composer's border and caret go quiet while it's up. The account menu has
/// no focus of its own, so it isn't one.
pub fn menuKeepsKeys(a: *const App) bool {
    const v = &a.view;
    return pasted_text.visible(a) or @import("view_image_zoom.zig").visible(a) or v.setup != null or v.whats_new_open or v.project_setup.open or a.swarm.open or v.open_chooser.open or v.strip.menu != null or v.more_menu or v.filter_menu or v.space_menu or v.checkout_menu or v.ref_menu or v.chat_menu.open or v.link_menu.open or
        v.updates_popover or v.star_menu or v.account_menu or v.theme_menu != null or v.account_usage.open or a.panels.scope_menu or a.artifact_viewer.switcher_open or v.agent_work.pinned or v.context.pinned or v.menus.ctx_at != null or v.palette.open or v.tab_overview.open or v.custom_theme_open or v.theme_import != null or v.dialogs.rename != null or v.dialogs.delete != null or v.search.focus or a.picker != .none or a.prompt_stash.menu != null or a.actions.menu or a.actions.editor != null or a.actions.command_review != null;
}

/// Enforces `Nano.OverlayMutex`: clears all Tier-1 popovers before opening a
/// new popover, palette, or modal sheet so simultaneous menus never stack.
pub fn closeTransientPopovers(a: *App) void {
    const v = &a.view;
    v.account_menu = false;
    v.updates_popover = false;
    v.star_menu = false;
    v.filter_menu = false;
    v.more_menu = false;
    v.space_menu = false;
    v.checkout_menu = false;
    v.ref_menu = false;
    v.chat_menu.open = false;
    v.link_menu.open = false;
    v.strip.menu = null;
    v.menus.open = null;
    v.menus.ctx_at = null;
    v.account_usage.open = false;
    v.agent_work.pinned = false;
    v.context = .{ .anchor = v.context.anchor };
    v.theme_menu = null;
    a.actions.menu = false;
    a.prompt_stash.menu = null;
    a.panels.scope_menu = false;
    a.artifact_viewer.switcher_open = false;
    a.picker = .none;
}

/// One of the small popup menus that share `View.popup` for their keys is
/// open.
pub fn popupOpen(a: *const App) bool {
    const v = &a.view;
    return v.theme_menu != null or v.accounts.menu or v.agents.device_menu or v.agents.title_menu != null or v.github_ci.size_menu != null or
        a.panels.scope_menu or a.artifact_viewer.switcher_open or a.prompt_stash.menu != null or a.actions.menu or v.account_usage.open;
}

/// Escape on one of them: it closes, nothing else does.
fn closePopup(a: *App) void {
    const v = &a.view;
    v.theme_menu = null;
    v.accounts.menu = false;
    v.agents.device_menu = false;
    v.agents.title_menu = null;
    if (v.github_ci.size_menu) |m| a.gpa.free(m);
    v.github_ci.size_menu = null;
    v.github_ci.size_anchor = null;
    a.panels.scope_menu = false;
    a.artifact_viewer.switcher_open = false;
    a.actions.menu = false;
    a.prompt_stash.menu = null;
    v.account_usage.open = false;
    v.account_usage.card = null;
}

/// A press lands on the window's root unless something nearer takes focus,
/// and the root passes the keys to the composer on the next frame
/// (`restore_mounted_focus`). Escape's blur isn't a press, so it stays. The
/// keys go at the release, once the click has opened whatever it opens.
pub fn handsKeysBack(s: struct { released: bool, composer_drawn: bool, nothing_focused: bool, kept: bool }) bool {
    return s.released and s.composer_drawn and s.nothing_focused and !s.kept;
}

/// The focused pane: its chat's transcript over the composer, or a new
/// chat's page.
fn chatPanel(c: *ui.Context, a: *App, k: theme.Colors) void {
    const fs = a.view.full_screen;
    if (fs) {
        const pane_ix = if (a.tabs.layout()) |s| s.focus else 0;
        const pane_w = @max(0, a.view.chrome.chat_width);
        @import("view_fullscreen_chrome.zig").chatHeader(c, a, k, pane_ix, a.selected, pane_w, true, false);
    }
    const panel = panel_chrome.workspaceBody(c, k, fs, a.view.chrome.outer).grow().wFull().h(0);
    if (strip.joinedPreview(a)) _ = panel.roundedCorners(c.node(panel.index).style.radius, 0b1001);
    defer panel.end();
    @import("view_attachment_drop.zig").target(c, a, panel.index, if (a.tabs.layout()) |s| s.focus else null);
    @import("view_attachment_drop.zig").shade(c, a, k, panel.index);
    // Asked on every frame: a press only finds a box that was already asking.
    // The panel is no button, so the pointer over it stays an arrow.
    const hit = panel.interaction();
    if (c.hot == hit.id) c.cursor_hand = false;
    if (c.input.pressed and hit.hovered) a.view.strip.focused = .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 };
    // Decorative shoulders change node count as the sidebar slides; the
    // writing subtree must keep its identity and keyboard focus.
    ui.key(c, "chat-panel-content");
    const content = ui.div(c).column().grow().wFull().h(0).rounded(@max(0, c.node(panel.index).style.radius - 1)).clip();
    if (strip.joinedPreview(a)) _ = content.roundedCorners(c.node(content.index).style.radius, 0b1001);
    defer content.end();
    focused(c, a, k);
}

pub const undo_toast_h: f32 = 36;

/// Where the Undo toast sits: centred across the window, 8 below
/// the top of the panes, in a normal window and in fullscreen alike, and
/// never wider than the window less 16.
pub fn undoToastRect(window_w: f32, panes_top: f32, content_w: f32) ui.Rect {
    const w = @min(content_w, @max(0, window_w - 16));
    return .{ .x = @round((window_w - w) / 2), .y = panes_top + 8, .w = w, .h = undo_toast_h };
}

test "perceived speed: the Undo toast is centred under the top of the panes and fits the window" {
    const r = undoToastRect(1200, 42, 240);
    try std.testing.expectEqual(@as(f32, 480), r.x);
    try std.testing.expectEqual(@as(f32, 50), r.y);
    const narrow = undoToastRect(200, 42, 240);
    try std.testing.expectEqual(@as(f32, 184), narrow.w);
    try std.testing.expectEqual(@as(f32, 8), narrow.x);
}

/// Which Undo the window's toast offers: the archive's or the queue
/// removal's (app_optimistic.zig). There is one toast; a newer Undo
/// replaces an older one (`State.setUndo`, `State.setQueueUndo`), and if
/// both were ever set the one that expires last, the newer, wins.
pub const UndoToastKind = enum { archive, queue_remove };

pub fn undoToastKind(archive_expires: ?f64, queue_expires: ?f64) ?UndoToastKind {
    const q = queue_expires orelse return if (archive_expires != null) .archive else null;
    const ar = archive_expires orelse return .queue_remove;
    return if (q >= ar) .queue_remove else .archive;
}

test "perceived speed: one Undo toast, the newer of an archive and a queue removal" {
    try std.testing.expectEqual(@as(?UndoToastKind, null), undoToastKind(null, null));
    try std.testing.expectEqual(@as(?UndoToastKind, .archive), undoToastKind(5, null));
    try std.testing.expectEqual(@as(?UndoToastKind, .queue_remove), undoToastKind(null, 5));
    try std.testing.expectEqual(@as(?UndoToastKind, .queue_remove), undoToastKind(5, 6));
    try std.testing.expectEqual(@as(?UndoToastKind, .archive), undoToastKind(7, 6));
}

/// The Undo toast, over every layout: an archive from the palette or a
/// shortcut, or a queued prompt's removal, offers Undo with the sidebar
/// closed or in fullscreen too.
fn undoToast(c: *ui.Context, a: *App, k: theme.Colors) void {
    const opt = @import("app_optimistic.zig");
    const o = &a.optimistic;
    if (o.undo) |u| if (c.time >= u.expires_at) o.clearUndo(a.gpa);
    if (o.queue_undo) |u| if (c.time >= u.expires_at) o.clearQueueUndo(a.gpa);
    const kind = undoToastKind(if (o.undo) |u| u.expires_at else null, if (o.queue_undo) |u| u.expires_at else null) orelse return;
    const expires_at, const label = switch (kind) {
        .archive => .{ o.undo.?.expires_at, o.undo.?.label[0..o.undo.?.label_len] },
        .queue_remove => .{ o.queue_undo.?.expires_at, o.queue_undo.?.label[0..o.queue_undo.?.label_len] },
    };
    c.frameIn(@floatCast(expires_at - c.time));
    const text_st: ui.TextStyle = .{ .size = 11.5, .color = k.text.alpha(0.9) };
    const undo_st: ui.TextStyle = .{ .size = 11.5, .weight = theme.ui_medium_weight, .color = k.accent };
    const content_w = 1 + 10 + @ceil(c.text.width(label, text_st)) + 8 + 8 + @ceil(c.text.width("Undo", undo_st)) + 8 + 8 + 20 + 10 + 1;
    const r = undoToastRect(c.size.w, a.view.chrome.y, content_w);
    ui.key(c, "undo-toast");
    const card = kit.shadowLg(ui.div(c).fixed().offset(r.x, r.y).size(r.w, r.h).row().px(10).gap(8).itemsCenter().rounded(8)
        .bg(k.composer).border(k.border).borderW(1).layer(4));
    defer card.end();
    {
        const tbox = ui.div(c).row().grow().w(0).clip();
        defer tbox.end();
        ui.text(c, label, text_st);
    }
    var action: enum { none, undo, dismiss } = .none;
    {
        ui.key(c, "undo-toast-btn");
        const btn = ui.div(c).row().px(8).py(3).rounded(6).bg(k.ink(if (k.dark) 0.10 else 0.07)).hover(k.selected);
        defer btn.end();
        ui.text(c, "Undo", undo_st);
        if (@import("control_behavior.zig").activate(c, btn.control(), k, "Undo", true, false)) action = .undo;
    }
    {
        ui.key(c, "undo-toast-dismiss");
        const rm = ui.div(c).row().w(20).h(20).center().rounded(5).hover(k.ink(0.08));
        defer rm.end();
        if (@import("control_behavior.zig").activate(c, rm.control(), k, "Dismiss", true, false)) action = .dismiss;
        ui.text(c, "×", .{ .size = 12, .color = k.muted });
    }
    switch (action) {
        .none => {},
        .undo => switch (kind) {
            .archive => opt.undoArchive(a),
            .queue_remove => opt.undoQueueRemove(a),
        },
        .dismiss => switch (kind) {
            .archive => {
                o.clearUndo(a.gpa);
                a.redraw();
            },
            .queue_remove => opt.dismissQueueUndo(a),
        },
    }
}

/// A split refused for room (⌘D, ⇧⌘D, Split right, a drop on a split
/// target) says why, in the Undo toast's place and card, until it times
/// out or the Undo toast takes the place.
fn refusedSplitToast(c: *ui.Context, a: *App, k: theme.Colors) void {
    const until = a.view.strip.refused_split_until;
    if (until <= a.now) return;
    if (a.optimistic.undo != null or a.optimistic.queue_undo != null) return;
    c.frameIn(@floatCast(until - a.now));
    const label = @import("top_bar_rules.zig").refused_split_text;
    const text_st: ui.TextStyle = .{ .size = 11.5, .color = k.text.alpha(0.9) };
    const content_w = 1 + 10 + @ceil(c.text.width(label, text_st)) + 8 + 20 + 10 + 1;
    const r = undoToastRect(c.size.w, a.view.chrome.y, content_w);
    ui.key(c, "refused-split-toast");
    const card = kit.shadowLg(ui.div(c).fixed().offset(r.x, r.y).size(r.w, r.h).row().px(10).gap(8).itemsCenter().rounded(8)
        .bg(k.composer).border(k.border).borderW(1).layer(4));
    defer card.end();
    {
        const tbox = ui.div(c).row().grow().w(0).clip();
        defer tbox.end();
        ui.text(c, label, text_st);
    }
    ui.key(c, "refused-split-dismiss");
    const rm = ui.div(c).row().w(20).h(20).center().rounded(5).hover(k.ink(0.08));
    defer rm.end();
    if (@import("control_behavior.zig").activate(c, rm.control(), k, "Dismiss", true, false)) {
        a.view.strip.refused_split_until = 0;
        a.redraw();
    }
    ui.text(c, "×", .{ .size = 12, .color = k.muted });
}

fn selectedChatVisible(a: *const App) bool {
    return !a.view.settings_open and !a.view.write_open and
        a.bots.page == .none and a.view.setup == null and
        (a.view.strip.expanded == null or a.view.strip.expanded.? == .chat);
}

fn focused(c: *ui.Context, a: *App, k: theme.Colors) void {
    // The Write page takes the pane: the transcript and composer step aside.
    if (a.view.write_open) return @import("view_write.zig").page(c, a, k, transcript_view.paneWidth(c, a));
    // The catch-up, a bot's details or the new-bot form take it the same way.
    if (a.bots.page != .none) return @import("view_bots_page.zig").page(c, a, k, transcript_view.paneWidth(c, a));
    @import("view_backdrop.zig").draw(c, a, k);
    if (a.selected == null) {
        @import("view_newchat.zig").canvas(c, a, k);
    } else {
        @import("view_chat_header.zig").draw(c, a, k, a.selected.?, transcript_view.paneWidth(c, a), true);
        if (a.settings.hierarchyProfile().shows_action_toolbar) @import("view_actions.zig").toolbar(c, a, k);
        @import("view_bots.zig").strip(c, a, k, @min(transcript_view.paneWidth(c, a), transcript_view.column_w));
        const scroll = transcript_view.transcript(c, a, k);
        @import("view_composer.zig").dockedForTranscript(c, a, k, scroll);
        @import("view_actions.zig").dock(c, a, k);
    }
}

/// The workspace's geometry. GitHub beside a split keeps the split's panes
/// beside it while they fit, yields the farthest to rails when they don't,
/// and only falls back to one focused outlet when not even its own pane fits
/// (`panel_chrome.githubRow`, #396).
fn workspaceFrame(a: *const App, w: f32, h: f32, side_open: f32, side_width: f32, across: bool, github_host: bool, preferred: f32) chrome.Frame {
    const mode: chrome.FrameMode = if (a.view.full_screen)
        .fullscreen
    else if (!strip.hasHost(a) and !strip.hasFiles(a) and strip.rendering.paneRowShown(a))
        .joined_split
    else
        .windowed;
    if (!github_host) return chrome.zenFrameFor(w, h, side_open, side_width, mode, strip.chatCount(a), across, strip.hasHost(a), strip.hasFiles(a), preferred);
    const parent = @import("app_github_repository.zig").parentPane(a) orelse 0;
    const focus = if (a.tabs.layout()) |s| s.focus else 0;
    return chrome.zenGithubFrame(w, h, side_open, side_width, mode, strip.chatCount(a), across, strip.hasFiles(a), preferred, parent, focus);
}

// Keep the layout shares and the WebKit mount rect stable. In fullscreen
// both captions sit on the black window above the joined page.
fn previewSeam(c: *ui.Context, k: theme.Colors, gap: f32, fs: bool) void {
    const slot = ui.div(c).column().w(gap).hFull().pt(if (fs) chrome.fs_pane_header_h else 0);
    defer slot.end();
    const seam = ui.div(c).wFull().grow().bg(panel_chrome.zenPageBg(k));
    defer seam.end();
    ui.div(c).absolute().offset((gap - 1) / 2, 0).w(1).hFull().bg(panel_chrome.zenEdge(k)).end();
    // Mask the two facing strokes, ending at the native content inset.
    for ([_]f32{ -1, gap }) |x| {
        ui.div(c).absolute().offset(x, 0).w(1).hFull().bg(panel_chrome.zenPageBg(k)).layer(1).end();
    }
}

fn githubChildInSplit(a: *const App) bool {
    const s = a.tabs.layout() orelse return false;
    return s.panes.items.len > 1 and !s.zoomed and strip.layoutExpanded(a) == null and strip.hasHost(a) and @import("app_github_repository.zig").surface(a);
}

fn hostPanel(c: *ui.Context, a: *App, k: theme.Colors) void {
    const zen = a.settings.uiMode() == .zen;
    const fs = a.view.full_screen;
    const hcol = ui.div(c).column().w(a.view.chrome.host_width).hFull();
    defer hcol.end();
    if (fs) @import("view_fullscreen_chrome.zig").hostHeader(c, a, a.view.strip.focused == .host);
    ui.key(c, "workspace-host-body");
    const host = panel_chrome.workspaceBody(c, k, fs, a.view.chrome.outer).grow().wFull().h(0);
    if (strip.joinedPreview(a)) _ = host.roundedCorners(c.node(host.index).style.radius, 0b0110);
    defer host.end();
    const host_hit = host.interaction();
    if (c.input.pressed and host_hit.hovered) a.view.strip.focused = .host;
    if (c.input.pressed) {
        a.panels.pressed = host_hit.hovered;
        a.panels.keys_held = false;
    }
    if (!a.view.full_screen and !zen and @import("app_github_repository.zig").surface(a)) {
        if (a.view.strip.host_tab_rect) |tab| if (c.rects.get(c.node(host.index).id)) |body| {
            panel_chrome.join(c, k, a.view.chrome.host_width, @max(0, tab.x - body.x), @min(a.view.chrome.host_width, tab.x + tab.w - body.x));
        };
    }
    // Clip content, not the cap/shoulders extending above the body.
    ui.key(c, "workspace-host-content");
    const content = ui.div(c).column().wFull().hFull().rounded(@max(0, c.node(host.index).style.radius - 1)).clip();
    if (strip.joinedPreview(a)) _ = content.roundedCorners(c.node(content.index).style.radius, 0b0110);
    defer content.end();
    @import("view_host.zig").host(c, a, k);
}

/// A split's panes along its axis, each its share of the column; the
/// focused one is the tab's chat, the others its neighbors, read only
/// (`render_chat_split`, shell/chat_split.rs).
fn panes(c: *ui.Context, a: *App, k: theme.Colors, s: *tabs.Split, widths: *[tabs.max_panes]?f32) void {
    const across = s.axis == .horizontal;
    var box = ui.div(c).grow().wFull().h(0);
    box = if (across) box.row() else box.column();
    defer box.end();
    const total: f32 = if (across) a.view.chrome.chat_width else (a.view.chrome.height + (if (a.view.full_screen) chrome.fs_pane_header_h else 0));
    var focus: ?usize = null;
    const press = a.view.pane_press;
    if (c.input.pressed or c.input.released) a.view.pane_press = null;

    // A new split grows from the geometry it replaced. Copy the reveal so
    // clearing it at the end cannot pull the widths out from under this frame.
    var reveal: ?@import("app.zig").SplitReveal = null;
    var reveal_t: f32 = 1;
    if (a.view.split_reveal) |saved| {
        var r = saved;
        if (r.tab != a.tabs.active or r.new_index >= s.panes.items.len) {
            a.view.split_reveal = null;
        } else {
            if (r.started == null) {
                r.started = c.time;
                a.view.split_reveal = r;
            }
            const duration: f64 = @import("motion_rules.zig").split_reveal_s;
            const raw: f32 = if (c.reduced_motion) 1 else @floatCast(std.math.clamp((c.time - (r.started orelse c.time)) / duration, 0, 1));
            reveal_t = @import("motion_rules.zig").splitRevealT(raw, c.reduced_motion);
            reveal = r;
            if (raw >= 1) {
                a.view.split_reveal = null;
            } else {
                c.frame_in = null;
                c.animationFrame();
            }
        }
    }

    const ws_gutter = chrome.zen_gutter;
    const child_parent = if (githubChildInSplit(a)) @import("app_github_repository.zig").parentPane(a) else null;
    // Horizontal windowed panes mark focus in the header. Keep the body
    // ring for stacked panes and fullscreen, where there is no underline.
    const header_focus = across and !a.view.full_screen;
    const body_glide: ?ui.Rect = blk: {
        if (header_focus or s.panes.items.len < 2 or s.focus >= tabs.max_panes) break :blk null;
        const was = a.view.strip.panes[s.focus];
        const r = was.body_rect orelse break :blk null;
        const instant = @import("view_tab_strip_render.zig").chromeMoving(c, a) or
            @import("top_bar_motion.zig").windowResizing(c) or a.view.strip.body_ws != a.tabs.active;
        break :blk @import("top_bar_motion.zig").glide(c, "pane-body-focus", r, instant);
    };
    a.view.strip.body_ws = a.tabs.active;
    if (body_glide) |g| {
        const corners = if (across) panel_chrome.paneCorners(s.focus, s.panes.items.len) else 0b1111;
        ui.key(c, "pane-body-focus");
        ui.div(c).fixed().offset(g.x, g.y).size(g.w, g.h).roundedCorners(chrome.zen_radius, corners).border(k.accent.alpha(0.45)).borderW(1).layer(1).end();
    }
    // Panes that yielded their room to GitHub (#396): rails until it fits.
    const yielded: u32 = if (across) a.view.chrome.yielded else 0;
    const count = s.panes.items.len;
    for (s.panes.items, s.shares.items, 0..) |chat, share, ix| {
        ui.key(c, c.print("pane-{d}", .{ix}));
        // While panes yield, the shares stay as the person left them: no
        // divider to drag, only the gap.
        if (ix > 0) {
            if (yielded == 0) divider(c, a, k, ix, across, total, ws_gutter) else ui.div(c).w(ws_gutter).hFull().end();
        }
        const target = if (across) chrome.paneWidth(total, s.shares.items, ix, yielded, ws_gutter) else chrome.paneSpanIn(total, share, s.panes.items.len, across, ws_gutter);
        const size = if (reveal != null and yielded == 0) revealSpan(total, across, reveal.?, ix, target, reveal_t) else target;
        if (across) widths[ix] = size;
        if (chrome.yields(yielded, ix)) {
            yieldedPane(c, a, k, ix, chat, size, &focus);
            continue;
        }
        const owns_child = child_parent != null and child_parent.? == ix;
        const extra = if (owns_child) a.view.chrome.host_width + ws_gutter else 0;
        var group = ui.div(c).row();
        group = if (across) group.w(size + extra).hFull() else group.h(size).wFull();
        defer group.end();
        {
            const saved_width = a.view.chrome.chat_width;
            // In a vertical split only the parent's row shares its width.
            if (!across and child_parent != null and !owns_child) a.view.chrome.chat_width += a.view.chrome.host_width + ws_gutter;
            defer a.view.chrome.chat_width = saved_width;
            const slot_w = if (across) size else a.view.chrome.chat_width;
            const slot_box = if (across)
                ui.div(c).column().w(slot_w).hFull()
            else
                ui.div(c).column().h(size).w(slot_w);
            defer slot_box.end();
            if (a.view.full_screen) {
                const pane_chat = if (ix == s.focus) a.selected else chat;
                @import("view_fullscreen_chrome.zig").chatHeader(c, a, k, ix, pane_chat, slot_w, ix == s.focus, true);
            }
            const bpct = @import("ux_rules.zig").FocusAndClose.splitPaneBorderPct(@intCast(s.panes.items.len), ix == s.focus);
            // Keyed, so its rectangle is found again next frame (the border's glide).
            ui.key(c, c.print("pane-body-{d}", .{ix}));
            var pane = panel_chrome.workspaceBody(c, k, a.view.full_screen, a.view.chrome.outer).clip().grow().wFull().h(0);
            if (across) pane = pane.roundedCorners(chrome.zen_radius, panel_chrome.paneBodyCorners(ix, s.panes.items.len, a.view.full_screen));
            if (strip.joinedPreview(a) and (!across or ix + 1 == s.panes.items.len)) {
                const corners: u4 = if (across) 0 else 0b1001;
                pane = pane.roundedCorners(c.node(pane.index).style.radius, corners);
            }
            if (ix < tabs.max_panes) a.view.strip.panes[ix].body_rect = c.rects.get(c.node(pane.index).id);
            // While focus moves, one border glides between the panes (below);
            // at rest the focused pane draws its own.
            if (!header_focus and bpct == 100 and body_glide == null) {
                pane = pane.border(k.accent.alpha(0.45));
            } else if (!header_focus and bpct > 0) {
                pane = pane.border(if (a.view.full_screen) ui.Color.white.alpha(0.12) else k.border.alpha(0.55));
            }
            defer pane.end();
            @import("view_attachment_drop.zig").target(c, a, pane.index, ix);
            @import("view_attachment_drop.zig").shade(c, a, k, pane.index);
            if (ix == s.focus) {
                const hit = pane.interaction();
                if (c.hot == hit.id) c.cursor_hand = false;
                if (c.input.pressed and hit.hovered) a.view.strip.focused = .{ .chat = ix };
                focused(c, a, k);
            } else {
                // Capture the whole subtree before focus moves the transcript.
                const it = pane.interaction();
                if (c.input.pressed and it.hovered and c.window_focused) a.view.pane_press = .{ .tab = @import("pane_gesture.zig").context(a, c), .pane = ix };
                if (c.input.released and it.hovered and c.window_focused) if (press) |p| {
                    if (p.tab == @import("pane_gesture.zig").context(a, c) and p.pane == ix) focus = ix;
                };
                const neighbor_w = @max(0, slot_w - a.view.seam_inset);
                if (neighbor(c, a, k, ix, chat, neighbor_w)) focus = ix;
            }
        }
        if (owns_child) {
            ui.div(c).w(ws_gutter).hFull().end();
            hostPanel(c, a, k);
        }
        // A press in there can open another workspace, and a new one may
        // move the list `s` is in. The frame is built again after a press.
        const shown = a.tabs.layout() orelse return;
        if (shown != s or shown.panes.items.len != count) return;
    }
    if (focus) |ix| {
        if (s.panes.items[ix]) |id| {
            if (c.selection.anchor != null) @import("selection_owner.zig").state(c).promoted_chat = std.hash.Wyhash.hash(0, id);
        }
        strip.queue(a, .{ .focus = .{ .chat = ix } });
        c.changed = true;
    }
}

/// A pane that yielded its room to GitHub (#396): a rail in its own place,
/// named by its header above it as every pane is, whose body brings it back.
/// Clicking it focuses the pane, and the focused pane never yields.
fn yieldedPane(c: *ui.Context, a: *App, k: theme.Colors, ix: usize, chat: ?[]const u8, w: f32, focus: *?usize) void {
    const zen = a.settings.uiMode() == .zen;
    const col = ui.div(c).column().w(w).hFull();
    defer col.end();
    if (a.view.full_screen) @import("view_fullscreen_chrome.zig").chatHeader(c, a, k, ix, chat, w, false, true);
    ui.key(c, c.print("pane-body-{d}", .{ix}));
    const title = if (chat) |id| (if (a.findChat(id)) |ch| @import("view_sidebar.zig").chatLabel(ch) else "Conversation") else "New chat";
    const label = c.print("Show {s}", .{title});
    var body = panel_chrome.bodyForOn(c, k, zen, a.view.full_screen).clip().grow().wFull().h(0).column().itemsCenter()
        .roundedCorners(chrome.zen_radius, panel_chrome.paneBodyCorners(ix, strip.chatCount(a), a.view.full_screen))
        .border(if (a.view.full_screen) ui.Color.white.alpha(0.12) else k.border.alpha(0.55)).hover(k.hover).control();
    body = @import("view_tooltip.zig").on(body, k, .{ .text = label, .look = .tab });
    defer body.end();
    if (ix < tabs.max_panes) a.view.strip.panes[ix].body_rect = c.rects.get(c.node(body.index).id);
    if (@import("control_behavior.zig").activate(c, body, k, label, true, false)) focus.* = ix;
    ui.div(c).h(14).end();
    const icon_box = ui.div(c).size(32, 32).center();
    defer icon_box.end();
    @import("icons.zig").icon(c, .@"expand-arrows", 14, k.muted, 14);
}

/// One pane's width on the split insertion curve: old panes dissolve their
/// previous spans into the even split while the inserted pane opens from 0.
pub fn revealSpan(total: f32, across: bool, r: @import("app.zig").SplitReveal, ix: usize, target: f32, t: f32) f32 {
    if (ix == r.new_index) return target * t;
    const old_ix = if (ix < r.new_index) ix else ix - 1;
    if (old_ix >= r.old_count) return target;
    const old = chrome.paneSpan(total, r.from_shares[old_ix], r.old_count, across);
    return old + (target - old) * t;
}

/// The line between two panes, and a 9-point grip on it: drag to share
/// the room differently, double-click to make them even
/// (`render_split_divider`).
fn divider(c: *ui.Context, a: *App, k: theme.Colors, ix: usize, across: bool, total: f32, across_gap: f32) void {
    var dragging_now = false;
    {
        const dragging = if (a.pane_drag) |d| d.divider == ix else false;
        const gap = if (across) across_gap else chrome.tab_top;
        const hairline = across and !a.view.full_screen;
        var line = ui.div(c).center();
        if (hairline) line = line.bg(panel_chrome.zenPageBg(k));
        if (dragging) line = line.bg(k.accent.alpha(0.2));
        line = if (across) line.w(gap).hFull() else line.h(gap).wFull();
        defer line.end();
        var show_pill = dragging;
        {
            var grip = ui.div(c).absolute();
            grip = if (across) grip.offset((gap - 9) / 2, 0).w(9).hFull() else grip.offset(0, (gap - 9) / 2).h(9).wFull();
            defer grip.end();
            const it = grip.interaction();
            if (it.hovered or it.pressed) c.cursor = if (across) .resize_left_right else .resize_up_down;
            if (it.hovered) show_pill = true;
            const at = if (across) c.input.mouse.x else c.input.mouse.y;
            if (it.double_clicked) {
                a.pane_drag = null;
                a.tabs.equalize();
                a.rememberTabs();
                return;
            }
            if (it.pressed) {
                if (a.pane_drag == null) {
                    var d: tabs.Drag = .{ .divider = ix, .origin = at, .start = @splat(0) };
                    const sh = a.tabs.layout().?.shares.items;
                    @memcpy(d.start[0..sh.len], sh);
                    a.pane_drag = d;
                    haptic.beginDivider(&a.haptic);
                }
                if (a.pane_drag) |d| if (d.divider == ix) {
                    a.tabs.dragDivider(d, (at - d.origin) / @max(total, 1));
                    // Near a third or the half it sits there, and the
                    // trackpad clicks as it arrives (`haptic_drags.zig`).
                    if (a.tabs.dividerFraction(ix)) |fr| {
                        const step = haptic.divider(&a.haptic, fr.at, fr.lo, fr.hi, .drag);
                        if (step.stop) |stop| a.tabs.setDividerFraction(ix, stop);
                        if (step.play) |p| haptic.fire(a, p);
                    }
                    c.frameIn(0);
                };
                dragging_now = true;
            } else if (dragging) {
                // A stop it sat on while dragged is where its shares are now.
                a.tabs.snapDivider(ix);
                a.pane_drag = null;
                a.rememberTabs();
            }
        }
        if (hairline) {
            ui.div(c).absolute().offset((gap - 1) / 2, 0).w(1).hFull().bg(panel_chrome.zenEdge(k)).end();
            // When the sidebar retracts, both cards gain a border. Cover
            // only their facing edges so the divider stays a single line.
            if (a.view.chrome.outer > 0) for ([_]f32{ -1, gap }) |x| {
                ui.div(c).absolute().offset(x, 0).w(1).hFull().bg(panel_chrome.zenPageBg(k)).layer(1).end();
            };
        }
        if (show_pill) {
            const pill_c = if (dragging_now or dragging) k.accent.alpha(0.9) else if (a.view.full_screen) ui.Color.white.alpha(0.38) else k.muted.alpha(0.42);
            ui.div(c).size(if (across) @as(f32, 3) else 32, if (across) @as(f32, 32) else 3).rounded(1.5).bg(pill_c).end();
        }
    }
    if (dragging_now) if (a.tabs.layout()) |s| if (ix > 0 and ix < s.shares.items.len) {
        const sh = s.shares.items;
        const gap = if (across) across_gap else chrome.tab_top;
        var span_before: f32 = 0;
        for (0..ix) |p_i| {
            span_before += chrome.paneSpanIn(total, sh[p_i], sh.len, across, gap);
            if (p_i > 0) span_before += gap;
        }
        const center_x = if (across) a.view.chrome.x + span_before + gap / 2 else a.view.chrome.x + a.view.chrome.chat_width / 2;
        const center_y = if (across) a.view.chrome.y + a.view.chrome.height / 2 else a.view.chrome.y + span_before + gap / 2;
        const left_pct: u32 = if (sh.len == 2) @intFromFloat(@round(sh[0] * 100.0)) else @intFromFloat(@round(sh[ix - 1] * 100.0));
        const right_pct: u32 = if (sh.len == 2) 100 -| left_pct else @intFromFloat(@round(sh[ix] * 100.0));
        const label = c.print("{d}% \u{00b7} {d}%", .{ left_pct, right_pct });
        const st: ui.TextStyle = .{ .size = 11, .line_height = 14, .weight = theme.ui_medium_weight, .color = if (a.view.full_screen) ui.Color.white.alpha(0.92) else k.text };
        const pill_w = @max(62, @ceil(c.text.width(label, st)) + 16);
        const px_x = std.math.clamp(center_x - pill_w / 2, 8, @max(8, c.size.w - pill_w - 8));
        const px_y = std.math.clamp(center_y - 11, 8, @max(8, c.size.h - 30));
        const pill_bg: ui.Color = if (k.dark or a.view.full_screen) .{ .r = 0.11, .g = 0.11, .b = 0.12, .a = 0.94 } else k.composer.alpha(0.96);
        ui.key(c, c.print("split-ratio-pill-{d}", .{ix}));
        const pill = ui.div(c).fixed().offset(px_x, px_y).h(22).w(pill_w).center().rounded(11).bg(pill_bg).border(k.border).borderW(1).layer(5);
        defer pill.end();
        ui.text(c, label, st);
    };
}

/// A pane other than the focused one (`render_peer_chat_pane`): its title
/// over its chat's transcript, dimmed; or, empty, where a click starts a
/// chat. True when its approval was answered from here, which brings it
/// forward as a click does: only the open chat hears how an answer went.
fn neighbor(c: *ui.Context, a: *App, k: theme.Colors, ix: usize, chat_id: ?[]const u8, w: f32) bool {
    if (chat_id) |id| {
        const header_view = @import("view_chat_header.zig");
        header_view.draw(c, a, k, id, w, false);
        const peer_top: f32 = if (header_view.shownInMode(a)) 16 else 8;
        if (a.peer(id)) |p| _ = transcript_view.entries(c, a, k, &p.transcript, w, p.watch != null, peer_top);
        _ = @import("view_quotes.zig").draftPreview(c, a, k, ix, id, w);
        // Looked up again: a press in there can bring this pane forward,
        // and its transcript moves to the open chat's place at once.
        if (a.peer(id)) |p| {
            // Its own approval can be answered from here too.
            ui.key(c, "pane-approval");
            const dock = ui.div(c).column().wFull().px(16).itemsCenter();
            defer dock.end();
            return @import("view_approval.zig").card(c, a, k, .{
                .chat = id,
                .transcript = &p.transcript,
                .pane = ix,
                .width = @import("view_composer.zig").dockedWidth(w, transcript_view.column_w),
                .dock = dock.index,
                .bars = header_view.height(a),
                .gap = 16,
            });
        }
        return false;
    }
    const body = ui.div(c).column().grow().wFull();
    defer body.end();
    if (@import("view_quotes.zig").draftPreview(c, a, k, ix, null, w)) return false;
    const empty = ui.div(c).column().grow().wFull().px(16).gap(4).center();
    defer empty.end();
    ui.text(c, "Empty pane", .{ .size = 13, .color = k.muted.alpha(0.8) });
    const space = a.newChatSpace();
    ui.text(c, if (space) |sp| c.print("Click to start a session in {s}", .{sp.name}) else "Click to start a session", .{ .size = 11.5, .color = k.muted.alpha(0.55) });
    return false;
}

/// ⌘B the sidebar, ⌘T or ⌘N a new tab; ⌘D splits the chat, ⌘[ and
/// ⌘] step through its panes (through tabs with none), ⌥⌘ and ⌃⌘ with an
/// arrow focus and resize them, ⌃⌘= evens them, ⌘⇧↩ zooms one; ⌘W closes
/// the pane, then the tab; Escape closes what is open
/// (protocol/keymap-macos.json, the GPUI app's `shell::` bindings).
fn keys(c: *ui.Context, a: *App) void {
    const S = ui.Shortcut;
    if (a.engine_start.force_confirm_open or a.engine_start.force_pending or a.engine_start.force_error_len > 0) {
        if (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape) {
            if (!a.engine_start.force_pending) @import("engine_start.zig").cancelForceRestart(a);
            c.input.key = null;
        }
        // The confirmation/status dialog owns every key, including Cmd+K and navigation.
        return;
    }
    if (a.actions.command_review != null) {
        if (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape) {
            @import("app_actions.zig").dismissCommand(a);
            c.input.key = null;
        }
        return;
    }
    // A shortcut being rebound takes the keys first.
    const rebinding = @import("view_settings_shortcuts.zig");
    if (rebinding.recording(a)) return rebinding.capture(c, a);
    if (@import("view_context.zig").keys(c, a)) return;
    if (@import("app_file_editor.zig").keys(c, a)) return;
    // First-run setup covers the window and has every key.
    if (@import("view_setup.zig").keys(c, a)) return;
    if (@import("view_project_setup.zig").keys(c, a)) return;
    if (@import("swarm.zig").keys(c, a)) return;
    if (@import("view_open_chooser.zig").keys(c, a)) return;
    // ⌘K command palette & ⇧⌘\ visual tab overview (fixed, as the GPUI/browse
    // bindings); open, they take navigation, split, close and Escape before anything else.
    const palette = @import("view_palette.zig");
    const tab_overview = @import("view_tab_overview.zig");
    if (c.shortcut(@import("shortcuts.zig").command_palette)) palette.toggle(a, .preserve_tabs);
    if (c.shortcut(@import("shortcuts.zig").tab_overview)) tab_overview.toggle(a);
    const chat_menu = @import("view_chat_menu.zig");
    if (chat_menu.anyDialog(a)) {
        if (c.shortcut(.{ .key = S.escape })) chat_menu.dismiss(a);
        return;
    }
    const palette_had_keys = a.view.palette.open;
    const overview_had_keys = a.view.tab_overview.open;
    const picker_had_keys = a.picker != .none;
    palette.keys(c, a);
    tab_overview.keys(c, a);
    if (a.picker != .none) @import("view_picker.zig").keys(c, a);
    // Modal searches own the event even when it is not one of their editing
    // keys. Never navigate or open a second picker underneath them.
    if (palette_had_keys or a.view.palette.open or overview_had_keys or a.view.tab_overview.open or picker_had_keys or a.picker != .none) return;
    if (@import("view_tab_cycle.zig").isOpen(a, c.time) and c.shortcut(.{ .key = S.escape })) {
        @import("view_tab_cycle.zig").hide(a);
        return;
    }
    if (chat_menu.keys(c, a)) return;
    if (@import("view_menus.zig").keys(c, a)) return;
    // A dialog has the keys; else an open header menu takes Escape, the
    // arrows and Return.
    const header_menus = @import("view_sidebar_menus.zig");
    // Settings › Accounts' sign-in dialog or device list, Archived's Delete
    // all or Devices' Rename takes Escape first; otherwise Escape exits
    // Settings back to the workspace (`#settings-back [esc]`).
    if (a.view.settings_open and !palette_had_keys and !a.view.palette.open) {
        if (@import("view_settings_accounts.zig").escape(c, a) or
            @import("view_settings_archived.zig").escape(c, a) or
            @import("view_settings_devices.zig").escape(c, a) or
            @import("view_settings_theme_import.zig").escape(c, a))
        {
            return;
        }
        if (a.view.theme_menu != null and c.shortcut(.{ .key = S.escape })) {
            a.view.theme_menu = null;
            a.redraw();
            return;
        }
        if (c.shortcut(.{ .key = 'f', .cmd = true })) {
            // Search must own the arrow keys and Return as well as typing.
            if (popupOpen(a)) closePopup(a);
            if (settings_view.compactComputerUse(a, c.size.w)) a.view.agents.computer_use = .normal;
            a.view.settings_search_focus = true;
            a.redraw();
            return;
        }
        if ((a.view.agents.device_menu or a.view.agents.title_menu != null) and (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape)) {
            c.input.key = null;
            a.view.agents.title_menu = null;
            a.view.agents.device_menu = false;
            a.redraw();
            return;
        }
        if (a.view.github_ci.size_menu != null and c.shortcut(.{ .key = S.escape })) {
            if (a.view.github_ci.size_menu) |m| a.gpa.free(m);
            a.view.github_ci.size_menu = null;
            a.view.github_ci.size_anchor = null;
            a.redraw();
            return;
        }
        if (a.view.updates_popover and (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape)) {
            a.view.updates_popover = false;
            a.redraw();
            return;
        }
        if (a.view.account_usage.open and (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape)) {
            a.view.account_usage.open = false;
            a.view.account_usage.card = null;
            a.redraw();
            return;
        }
        if (a.view.star_menu and (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape)) {
            a.view.star_menu = false;
            a.redraw();
            return;
        }
        if (!chat_menu.anyOpen(a) and !header_menus.anyOpen(a) and a.view.strip.menu == null and
            (c.shortcut(.{ .key = S.escape }) or c.input.key == .escape))
        {
            c.input.key = null;
            if (a.view.settings_search.text().len != 0) return settings_view.clearSearch(a);
            c.focus = 0;
            settings_view.close(a);
            return;
        }
    }
    // The small popup menus: Escape closes them, the arrows and Return move
    // and pick their one lit row.
    if (popupOpen(a)) {
        if (c.shortcut(.{ .key = S.escape })) {
            closePopup(a);
            a.redraw();
            return;
        }
        if (a.view.popup.keys(c)) {
            a.redraw();
            return;
        }
    }
    if (@import("view_composer_completion.zig").keys(c, a)) return;
    // Configured commands win over fixed aliases: on Linux/Windows both
    // mod-1 (session jump) and Ctrl+1 (tab focus) use the native Control key.
    if (sessionNavigationKeys(c, a)) {
        strip.finishNavigation(c, a);
        return;
    }
    const next_active = c.shortcut(@import("shortcuts.zig").next_active_chat);
    if (next_active or c.shortcut(@import("shortcuts.zig").previous_active_chat)) {
        const id = sidebar.adjacentActiveChat(c, a, next_active) orelse return;
        a.openChatInTab(id);
        strip.focus(a, .{ .chat = if (a.tabs.layout()) |s| s.focus else 0 });
        strip.finishNavigation(c, a);
        return;
    }
    if (strip.navigationKeys(c, a)) return;
    if (boundShortcut(c, a, "reopenClosedTab")) {
        strip.finishNavigation(c, a);
        a.reopenClosedTab();
        return;
    }
    if (closeOnlyPressed(c, a)) {
        strip.finishNavigation(c, a);
        a.closeArchiving(false);
        return;
    }
    if (a.view.strip.menu != null) {
        strip.keys(c, a);
        return;
    }
    if (chat_menu.anyDialog(a)) {
        if (c.shortcut(.{ .key = S.escape })) chat_menu.dismiss(a);
    } else if (header_menus.anyOpen(a)) {
        if (a.view.filter_menu and boundShortcut(c, a, "openProjectPicker")) {
            header_menus.close(a);
            c.focus = 0;
            return;
        }
        header_menus.keys(c, a);
    } else if (!a.view.palette.open) {
        // The session search, while it holds the keys.
        @import("view_sidebar_search.zig").keys(c, a);
        if (@import("view_diffs.zig").keys(c, a)) return;
    }
    if (boundShortcut(c, a, "toggleSidebar")) {
        @import("frame_profile.zig").note(a, "cmd-b");
        c.changed = false;
        toggleSidebar(c, a, false);
    }
    const is_macos_native = @import("builtin").os.tag == .macos and a.window != null and !a.offscreen;
    if ((!is_macos_native and c.shortcut(.{ .key = 'f', .cmd = true, .ctrl = true })) or
        (@import("builtin").os.tag != .macos and c.shortcut(.{ .key = S.f(11) })))
    {
        a.toggleFullScreen();
        return;
    }
    if (c.shortcut(.{ .key = '=', .cmd = true }) or
        c.shortcut(.{ .key = '=', .cmd = true, .shift = true }) or
        c.shortcut(.{ .key = '+', .cmd = true }) or
        c.shortcut(.{ .key = '+', .cmd = true, .shift = true }))
    {
        a.stepZoom(1);
    }
    if (c.shortcut(.{ .key = '-', .cmd = true }) or
        c.shortcut(.{ .key = '-', .cmd = true, .shift = true }) or
        c.shortcut(.{ .key = '_', .cmd = true }) or
        c.shortcut(.{ .key = '_', .cmd = true, .shift = true }))
    {
        a.stepZoom(-1);
    }
    if (c.shortcut(.{ .key = '0', .cmd = true })) {
        a.resetZoom();
    }
    if (c.shortcut(@import("shortcuts.zig").open_settings)) settings_view.open(a);
    if (boundShortcut(c, a, "newProject")) {
        a.addFolder();
        return;
    }
    if (!a.view.settings_open and boundShortcut(c, a, "openProjectPicker")) {
        strip.toggleProjectPicker(a);
        return;
    }
    if (!a.view.settings_open and !picker_had_keys and boundShortcut(c, a, "openModelPicker")) {
        a.picker = .model;
        @import("view_picker.zig").opened(a);
        a.redraw();
        return;
    }
    if (boundShortcut(c, a, "saveFile")) {
        if (!@import("app_file_editor.zig").saveFocused(a)) {
            if (a.view.write_open) @import("view_write.zig").close(a);
        }
    }
    if (boundShortcut(c, a, "browserReload")) {
        if (a.panels.host_open) if (a.panels.activeTab()) |tab| {
            // A hosted artifact loads again from a fresh address, not its old one.
            if (tab.kind == .artifacts) @import("app_artifact_viewer.zig").refreshInPlace(a) else if (tab.browser) |b| b.reload();
        };
    }
    // The Write page, from the composer's place (`ToggleWriteDocument`); the
    // page takes the same keys back itself.
    if (!a.view.write_open and !a.view.settings_open and a.picker == .none and c.shortcut(@import("view_write.zig").toggle)) @import("view_write.zig").open(a);
    // ⌘F (`open_sidebar_search`): the sidebar, then its search, focused.
    if (!a.view.settings_open and a.picker == .none and c.shortcut(@import("shortcuts.zig").search_sessions)) {
        showSessionSearch(c, a);
    }
    if (a.selected != null and boundShortcut(c, a, "toggleFiles")) @import("app_files.zig").toggle(a);
    if (a.selected != null and boundShortcut(c, a, "toggleChanges")) @import("app_panels.zig").toggleHost(a);
    if (a.selected != null and boundShortcut(c, a, "showArtifacts")) @import("app_artifact_viewer.zig").showLatest(a);
    // ⌘J is the title bar's terminal & action-runs button, not a second ⌘R.
    if (boundShortcut(c, a, "toggleTerminal")) @import("app_actions.zig").toggleDock(a);
    if (boundShortcut(c, a, "newSession") or c.shortcut(@import("shortcuts.zig").new_chat_fallback)) a.newTab();
    if (boundShortcut(c, a, "archiveSession")) {
        if (a.selected) |sel| a.setArchived(sel, true);
    }
    // ⇧⌘J: the sidebar's next session that needs you, split or not; a tab
    // whose chat the list doesn't show (filtered out) is still reached.
    if (c.shortcut(@import("shortcuts.zig").next_needing_you)) {
        if (!sidebar.goNextNeedingYou(c, a)) strip.nextAttention(a);
    }
    if (c.shortcut(@import("shortcuts.zig").cycle_ui_mode)) {
        const was_design = a.settings.uiMode() == .design;
        a.settings.toggleUiMode();
        if (was_design and a.settings.uiMode() != .design) @import("app_browser.zig").hideWebPreview(a);
        a.redraw();
    }
    for (0..@min(strip.count(a), 6)) |ix| {
        if (c.shortcut(.{ .key = @as(u21, '1') + @as(u21, @intCast(ix)), .cmd = true, .alt = true })) {
            const chats = strip.chatCount(a);
            strip.focus(a, if (ix < chats) .{ .chat = ix } else if (strip.hasHost(a) and ix == chats) .host else .files);
        }
    }
    if (a.view.strip.menu != null and c.shortcut(.{ .key = S.escape })) {
        a.view.strip.menu = null;
        a.redraw();
    }
    // The first ⌘W question handles Return after its focused controls.
    if (a.view.close_choice and c.shortcut(.{ .key = S.escape })) {
        a.view.close_choice = false;
        a.redraw();
    }
    if (c.shortcut(@import("shortcuts.zig").close_pane)) a.closeByShortcut();
    if (boundShortcut(c, a, "splitTerminal")) strip.splitChoosingFolder(a, .horizontal);
    if (boundShortcut(c, a, "splitTerminalDown")) strip.splitChoosingFolder(a, .vertical);
    if (c.shortcut(@import("shortcuts.zig").zoom_pane)) strip.queue(a, .{ .zoom = strip.active(a) });
    if (c.shortcut(.{ .key = '=', .cmd = true, .ctrl = true })) {
        a.tabs.equalize();
        a.rememberTabs();
    }
    const arrows = [_]struct { u21, tabs.Direction }{ .{ S.left, .left }, .{ S.right, .right }, .{ S.up, .up }, .{ S.down, .down } };
    for (arrows) |x| {
        if (c.shortcut(@import("shortcuts.zig").resizePane(x[0]))) {
            a.tabs.resize(x[1]);
            a.rememberTabs();
        }
    }
    if (c.shortcut(@import("shortcuts.zig").toggle_design_mode)) {
        a.applyUiMode(if (a.settings.uiMode() == .design) .zen else .design);
        return;
    }
    if (transcriptKeys(c, a)) return;
    // A session menu or its dialog, over everything, takes Escape first.
    // An unobscured question owns Escape (Back); the no-menu fallback
    // must not consume it before the question's surface can see it.
    if (strip.rendering.windowedPeekOpen(a) and !menuKeepsKeys(a) and c.shortcut(.{ .key = S.escape })) {
        strip.rendering.dismissWindowedPeek(a);
        return a.redraw();
    }
    if (a.view.full_screen and a.view.fs_top_peek and !menuKeepsKeys(a) and c.shortcut(.{ .key = S.escape })) {
        a.view.fs_top_peek = false;
        return a.redraw();
    }
    if (a.view.full_screen and a.view.fs_left_peek and !menuKeepsKeys(a) and c.shortcut(.{ .key = S.escape })) {
        @import("view_fullscreen_chrome.zig").dismissLeftPeek(a);
        return a.redraw();
    }
    if (a.view.link_menu.open and c.shortcut(.{ .key = S.escape })) {
        a.view.link_menu.open = false;
    } else if (@import("view_chat_menu.zig").anyOpen(a) and c.shortcut(.{ .key = S.escape })) {
        @import("view_chat_menu.zig").dismiss(a);
    } else if (a.view.write_open and !a.view.palette.open and a.picker == .none and c.shortcut(.{ .key = S.escape })) {
        // The global fallback must not swallow Write's Save/back gesture.
        @import("view_write.zig").close(a);
    } else if ((a.wizard == null or menuKeepsKeys(a) or a.view.account_menu) and c.shortcut(.{ .key = S.escape }) and a.queue_edit == null) {
        const esc_rules = @import("ux_rules.zig").EscapeTermination;
        const esc_state: esc_rules.EscState = .{
            .setup_open = a.view.setup != null,
            .project_setup_open = a.view.project_setup.open,
            .open_chooser_open = a.view.open_chooser.open,
            .palette_open = a.view.palette.open,
            .picker_open = a.picker != .none,
            .settings_recording = a.view.recording != null,
            .close_choice_open = a.view.close_choice,
            .dialog_open = a.view.custom_theme_open or a.view.theme_import != null or a.view.dialogs.rename != null or a.view.dialogs.delete != null or a.actions.editor != null or a.actions.command_review != null,
            .popup_menu_open = menuKeepsKeys(a),
            .write_open = a.view.write_open,
            .queue_edit_open = a.queue_edit != null,
            .settings_open = a.view.settings_open,
            .agent_busy = a.settings.get(.escape_stops_active_agent) and a.selected != null and @import("workspace.zig").statusOf(a.sessions.items, a.selected.?) == .working,
        };
        const action = esc_rules.escAction(esc_state);
        if ((action == .noop or action == .interrupt_agent) and a.previews.request != null)
            return @import("view_inline_preview.zig").cancel(a);
        // WebKit handles Escape while editing a note or drawing. When
        // the toolbar has focus, leave its tool before interrupting a turn.
        if ((action == .noop or action == .interrupt_agent) and strip.hasHost(a) and (strip.layoutExpanded(a) orelse .host) == .host) {
            if (a.panels.activeTab()) |tab| if (tab.browser) |b| {
                if (b.inspecting and b.isLocalPreview()) return @import("dom_inspector.zig").toggle(a, b);
                if (b.annotating and b.isLocalPreview()) return @import("preview_feedback.zig").setAnnotating(a, b, false);
            };
        }
        switch (action) {
            .dismiss_popup_menu => closeTransientPopovers(a),
            .dismiss_dialog => {
                if (a.view.custom_theme_open) @import("view_custom_theme_studio.zig").close(a) else if (a.view.theme_import != null) _ = @import("view_settings_theme_import.zig").escape(c, a) else if (a.view.dialogs.rename != null or a.view.dialogs.delete != null) @import("view_chat_menu.zig").dismiss(a) else if (a.actions.editor != null) @import("app_actions.zig").closeEditor(a) else if (a.actions.command_review != null) @import("app_actions.zig").dismissCommand(a);
            },
            .close_settings => settings_view.close(a),
            .interrupt_agent => a.interrupt(),
            else => closeTransientPopovers(a),
        }
    }
}

/// Page Up and Page Down read the open chat a screenful at a time, and ⌘↑ and
/// ⌘↓ go to its first and newest message. Only while the message box or
/// nothing has the keyboard, and ⌘'s only while the box is empty: in text
/// they move the caret.
fn transcriptKeys(c: *ui.Context, a: *App) bool {
    const S = ui.Shortcut;
    if (menuKeepsKeys(a) or popupOpen(a) or !@import("app_question.zig").ownsActivePane(a)) return false;
    if (c.focus != 0 and c.focus != a.view.composer_id) return false;
    const box = a.view.jump_box;
    const shown = c.rects.get(box) orelse return false;
    const at = c.scroll.get(box) orelse return false;
    const max = c.scroll_max.get(box) orelse return false;
    const empty = a.composer.text().len == 0;
    // Some of what was read stays in sight, clear of the fade at the end.
    const page = @max(40, shown.h * 0.85);
    const to: f32 = if (c.shortcut(.{ .key = S.page_up }))
        @max(0, at - page)
    else if (c.shortcut(.{ .key = S.page_down }))
        @min(max, at + page)
    else if (empty and c.shortcut(.{ .key = S.up, .cmd = true }))
        0
    else if (empty and c.shortcut(.{ .key = S.down, .cmd = true })) {
        // As "Scroll to bottom" does.
        a.view.rail.glide = null;
        c.scroll.put(c.gpa, box, std.math.floatMax(f32)) catch {};
        c.scroll_follow.put(c.gpa, box, true) catch {};
        return true;
    } else return false;
    a.view.rail.glide = null;
    c.scroll.put(c.gpa, box, to) catch {};
    return true;
}

/// Session navigation is shared by the normal workspace and a focused strip
/// search. The focused panel's tabs take precedence, then workspaces, then
/// the visible sidebar; every sidebar destination uses the preserving opener.
fn sessionNavigationKeys(c: *ui.Context, a: *App) bool {
    const next = boundShortcut(c, a, "nextSession");
    const prev = !next and boundShortcut(c, a, "prevSession");
    if (next or prev) {
        if (a.tabs.layout()) |layout| {
            const group = &layout.groups[layout.focus];
            const count = group.count();
            if (count > 1) {
                a.showPaneTab(if (next) (group.active + 1) % count else (group.active + count - 1) % count);
                @import("view_tab_cycle.zig").show(a, c.time, true);
                return true;
            }
        }
        const n = a.tabs.items.items.len;
        if (n >= 2) {
            a.showTab(if (next) (a.tabs.active + 1) % n else (a.tabs.active + n - 1) % n);
            @import("view_tab_cycle.zig").show(a, c.time, false);
        } else {
            const visible = sidebar.visibleSessionIds(c, a);
            if (visible.len > 0) {
                var at: ?usize = null;
                if (a.selected) |sel| {
                    for (visible, 0..) |id, ix| if (std.mem.eql(u8, id, sel)) {
                        at = ix;
                        break;
                    };
                }
                const to = if (at) |cur| (if (next) (cur + 1) % visible.len else (cur + visible.len - 1) % visible.len) else if (next) 0 else visible.len - 1;
                a.openChatInTab(visible[to]);
            }
        }
        return true;
    }
    for (0..9) |slot| if (boundShortcutSlot(c, a, "jumpSession", @intCast(slot))) {
        const visible = sidebar.visibleSessionIds(c, a);
        if (slot < visible.len) a.openChatInTab(visible[slot]);
        return true;
    };
    return false;
}

pub fn showSessionSearch(c: *ui.Context, a: *App) void {
    if (!a.view.sidebar_open) toggleSidebar(c, a, false);
    const search = @import("view_sidebar_search.zig");
    if (!a.view.search.open) search.toggle(a) else a.view.search.focus = true;
}

/// Mouse and keyboard share search cleanup and return hidden controls' focus
/// to the composer. Motion is owned entirely by nanoui on the next layout.
fn toggleSidebar(c: *ui.Context, a: *App, pointer: bool) void {
    @import("view_fullscreen_chrome.zig").togglingSidebar(a);
    a.view.sidebar_open = !a.view.sidebar_open;
    if (!a.view.sidebar_open) {
        // A pointer press on the toggle may already have blurred the search
        // before its release invokes this helper.
        const search_focused = @import("view_sidebar_search.zig").hasFocus(a) or (pointer and a.view.sidebar_press_focus);
        const in_sidebar = if (c.rects.get(c.focus)) |r| r.x < a.view.sidebar_width else false;
        @import("view_sidebar_search.zig").close(a);
        a.view.search.focus = false;
        if (!a.view.settings_open and (search_focused or in_sidebar)) {
            c.focus = 0;
            a.view.focus_composer = true;
        }
    }
    a.redraw();
}

/// The close badges as the keys read (`close_shortcut_badges`): ⌘W, and
/// the close-without-archiving shortcut as bound.
pub fn closeBadges(c: *ui.Context, a: *App) [2][]const u8 {
    const sc = @import("shortcuts.zig");
    const close = c.alloc().alloc(u8, 32) catch return .{ "", "" };
    const only = c.alloc().alloc(u8, 32) catch return .{ "", "" };
    var combo: []const u8 = "mod-alt-w";
    for (sc.all) |entry| if (std.mem.eql(u8, entry.key, "closeTabWithoutArchiving")) {
        combo = a.settings.combo(entry);
    };
    return .{ sc.badge(close, "mod-w"), sc.badge(only, combo) };
}

/// The first ⌘W's question (`render_archive_choice_dialog`): ✕ dismisses,
/// "Archive it" or "Just close it" saves the default and closes.
fn closeChoice(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!a.view.close_choice) return;
    const ac = @import("archive_close.zig");
    const menu = @import("dialog_surface.zig");
    const b = closeBadges(c, a);
    const back = menu.scrim(c, k);
    defer back.end();
    const card = menu.dialog(c, k);
    defer card.end();
    {
        ui.key(c, "archive-choice-dismiss");
        const pad = menu.inset(c) + 1;
        const x = ui.div(c).row().absolute().offset(menu.width(c) - pad - 8 - 32, 8 - pad).size(32, 32).center().rounded(8).hover(k.ink(0.08)).control();
        defer x.end();
        icons.icon(c, .close, 12, k.muted, 0);
        if (@import("control_behavior.zig").activate(c, x, k, "Cancel", true, false)) {
            a.view.close_choice = false;
            return a.redraw();
        }
    }
    _ = c.leaf(.{ .height = .{ .px = 12 } }, .none, null);
    const title = c.alloc().alloc(u8, 96) catch return;
    menu.heading(c, k, ac.choiceTitle(title, b[0]));
    _ = c.leaf(.{ .height = .{ .px = 6 } }, .none, null);
    const body = c.alloc().alloc(u8, 480) catch return;
    ui.text(c, ac.choiceBody(body, b[1]), .{ .size = 13, .line_height = 19, .wrap = true, .color = k.muted });
    _ = c.leaf(.{ .height = .{ .px = 16 } }, .none, null);
    const r = ui.div(c).row().wFull().gap(8).justifyEnd();
    defer r.end();
    var pick: ?bool = null;
    ui.key(c, "archive-choice-archive");
    if (menu.action(c, k, "Archive it", .quiet, true)) pick = true;
    ui.key(c, "archive-choice-close");
    if (menu.action(c, k, "Just close it", .primary, true)) pick = false;
    if (pick == null and c.shortcut(.{ .key = ui.Shortcut.enter })) pick = false;
    if (pick) |archive| a.chooseCloseArchiving(archive);
}

/// A rebindable command, matched exactly as Settings › Shortcuts stores it.
pub fn boundShortcut(c: *ui.Context, a: *App, key: []const u8) bool {
    const sc = @import("shortcuts.zig");
    const pressed = c.input.shortcut orelse return false;
    for (sc.all) |entry| if (entry.slot == null and std.mem.eql(u8, entry.key, key)) {
        if (!sc.matches(a.settings.combo(entry), pressed)) return false;
        return c.shortcut(pressed);
    };
    return false;
}

pub fn boundShortcutSlot(c: *ui.Context, a: *App, key: []const u8, slot: u8) bool {
    const sc = @import("shortcuts.zig");
    const pressed = c.input.shortcut orelse return false;
    for (sc.all) |entry| if (entry.slot == slot and std.mem.eql(u8, entry.key, key)) {
        if (!sc.matches(a.settings.combo(entry), pressed)) return false;
        return c.shortcut(pressed);
    };
    return false;
}

/// The close-without-archiving shortcut as Settings › Shortcuts binds it.
fn closeOnlyPressed(c: *ui.Context, a: *App) bool {
    const sc = @import("shortcuts.zig");
    const s = c.input.shortcut orelse return false;
    for (sc.all) |entry| if (std.mem.eql(u8, entry.key, "closeTabWithoutArchiving")) {
        if (!sc.matches(a.settings.combo(entry), s)) return false;
        return c.shortcut(s);
    };
    return false;
}

fn titlebar(c: *ui.Context, a: *App, k: theme.Colors) void {
    // In Settings the navigation column sits in a non-collapsible card under
    // traffic lights, so avoid floating an orphaned sidebar toggle above it.
    if (a.view.settings_open or strip.rendering.usesWindowedChatCaption(a)) return;
    const bar = ui.div(c).fixed().offset(clusterX(), 4 + (34 - 24) / 2).row().itemsCenter().layer(3);
    defer bar.end();
    sidebarToggle(c, a, k);
    // The compact rail clears the controls before the spring comes to rest.
    if (a.view.sidebar_width <= sidebar.rail_width / 2) historyAndMode(c, a, k, true);
}

fn sidebarToggle(c: *ui.Context, a: *App, k: theme.Colors) void {
    const tip = @import("view_tooltip.zig");
    ui.key(c, "workspace-sidebar-toggle");
    var badge_buf: [64]u8 = undefined;
    const badge = tip.boundBadge(&badge_buf, &a.settings, "toggleSidebar");
    // Closed, it stands for the chats it hides: it says when one waits.
    const hidden: @import("session_state.zig").State = if (a.view.sidebar_open) .idle else strip.rendering.sidebarState(c.alloc(), a).state;
    const name = strip.rendering.attentionName(c, tip.sidebarToggleTip(&.{}, a.view.sidebar_open, ""), hidden);
    const box = ui.div(c).row().size(24, 24);
    defer box.end();
    if (kit.iconButton(c, k, .@"sidebar-minimalistic-left", .{
        .size = 24,
        .label = name,
        .tip = .{ .text = tip.labelWithBadge(c.alloc().alloc(u8, 96) catch &.{}, name, badge), .delay = tip.delayFor(.title_bar) },
    })) toggleSidebar(c, a, true);
    strip.rendering.attentionDot(c, k, hidden, 17, 1);
}

fn historyAndMode(c: *ui.Context, a: *App, k: theme.Colors, left_cluster: bool) void {
    if (left_cluster) ui.div(c).w(4).end();
    // The open tabs' list (`strip.open(.history)`), not the palette's
    // Chat history: its own name and glyph, not the history clock.
    ui.key(c, "titlebar-open-tabs");
    const tabs_label = "Open tabs";
    const history = @import("view_tooltip.zig").on(ui.div(c).row().size(24, 24).center().rounded(6).hover(k.hover).control(), k, .{ .text = tabs_label, .delay = @import("view_tooltip.zig").delayFor(.title_bar) });
    const open_tabs = @import("control_behavior.zig").activate(c, history, k, tabs_label, true, false);
    icons.icon(c, .list, 16, k.muted, 0);
    if (open_tabs) strip.open(a, .history, strip.active(a), c.rects.get(c.node(history.index).id));
    history.end();
    if (left_cluster) ui.div(c).w(4).end();
    const mode = a.settings.uiMode();
    const dev = mode == .developer;
    const shortcuts = @import("shortcuts.zig");
    var shortcut_buf: [64]u8 = undefined;
    ui.key(c, "titlebar-ui-mode-pill");
    if (kit.iconButton(c, k, if (dev) .terminal else .@"magic-stick-3", .{
        .size = 24,
        .on = dev,
        .tip = .{ .text = c.print("{s} ({s})", .{ modePillTip(mode), shortcuts.chordBadge(&shortcut_buf, shortcuts.cycle_ui_mode) }), .delay = @import("view_tooltip.zig").delayFor(.title_bar) },
    })) {
        const was_design = a.settings.uiMode() == .design;
        a.settings.toggleUiMode();
        if (was_design and a.settings.uiMode() != .design) @import("app_browser.zig").hideWebPreview(a);
        a.redraw();
    }
}

/// What the mode pill's click (and ⇧⌘M) does from `mode`: Zen and
/// Developer swap, and Design returns to Zen (`UiMode.flip`).
pub fn modePillTip(mode: @import("motion_rules.zig").UiMode) []const u8 {
    return switch (mode.flip()) {
        .zen => "Switch to Zen mode",
        .developer => "Switch to Developer mode",
        .design => "Switch to Design mode",
    };
}

/// The reserved right end of the title bar: live utilities and mode toggles (`Nano.UiMode3`).
fn trailing(c: *ui.Context, a: *App, k: theme.Colors) void {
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
    const uw = vu.topbarUpdatesWidth(a);
    if (uw == 0) {
        a.view.updates_anchor = null;
        a.view.updates_popover = false;
    }
    const w = strip.rendering.utilityWidth(a);
    if (w == 0) return;
    const bar = ui.div(c).fixed().offset(c.size.w - @import("window_chrome.zig").trailing - 10 - w, 4 + (34 - 28) / 2).row().itemsCenter().gap(6).layer(3);
    defer bar.end();
    const sandbox = @import("view_sandbox_strip.zig");
    if (sandbox.toolbarVisible(a)) sandbox.toolbar(c, a, k);
    const previews = @import("app_previews.zig");
    if (@import("view_browser.zig").switchPreviewWidth(a) > 0) {
        @import("view_browser.zig").launcher(c, a, k);
    } else if (previews.topbarVisible(a) and @import("builtin").os.tag != .macos) {
        const svc = a.previews.services[0];
        var lbl_buf: [160]u8 = undefined;
        const tip_lbl = c.print("Open live preview ({s})", .{previews.formatLabel(&lbl_buf, svc)});
        ui.key(c, "topbar-live-preview");
        const pill = @import("view_tooltip.zig").on(
            ui.div(c).row().size(previews.topbar_width, 28).px(8).gap(5).itemsCenter().center().rounded(7)
                .bg(k.accent.alpha(0.10)).border(k.accent.alpha(0.32)).borderW(1).hover(k.accent.alpha(0.18)).control(),
            k,
            .{ .text = tip_lbl, .delay = @import("view_tooltip.zig").delayFor(.title_bar) },
        );
        c.addA11y(pill.index, .button, "Open live preview", tip_lbl, false, false);
        ui.div(c).size(6, 6).roundedFull().bg(k.success).end();
        ui.text(c, c.print(":{d}", .{svc.port}), .{ .size = 11.5, .weight = .medium, .tabular = true, .color = k.text });
        if (pill.clicked()) _ = previews.openFirst(a);
        pill.end();
    }
    if (uw > 0) vu.topbarUpdatesButton(c, a, k);

    const tip = @import("view_tooltip.zig");
    const glyph_delay = tip.delayFor(.title_bar);
    if (!a.view.settings_open) {
        if (policy.shows_dev_trailing_toggles and eff_cnt >= 3) {
            ui.key(c, "topbar-actions-dock-toggle");
            const app_actions = @import("app_actions.zig");
            // Nothing to show: disabled, saying why, rather than lit over nothing.
            const runs = app_actions.hasVisibleRun(&a.actions, a.selected);
            if (kit.iconButton(c, k, .terminal, .{
                .size = 28,
                .on = runs and a.actions.dock_open,
                .disabled = !runs,
                .label = "Toggle terminal & action runs",
                .tip = .{ .text = if (runs) tip.withKey(c, &a.settings, "Toggle terminal & action runs", "toggleTerminal") else app_actions.no_runs_tip, .delay = glyph_delay },
            })) app_actions.toggleDock(a);
            ui.key(c, "topbar-files-toggle");
            if (kit.iconButton(c, k, .folder, .{
                .size = 28,
                .on = a.panels.files_open,
                .label = "Toggle files panel",
                .tip = .{ .text = tip.withKey(c, &a.settings, "Toggle files panel", "toggleFiles"), .delay = glyph_delay },
            })) @import("app_panels.zig").toggleFiles(a);
        }
    }

    if (strip.rendering.usesWindowedChatCaption(a)) {
        const controls = ui.div(c).row().h(28).itemsCenter();
        const room = strip.rendering.captionToolsWidth(a);
        if (room > 0) {
            ui.key(c, "caption-tools");
            const clip = ui.div(c).size(room, 24).clip();
            const tools = ui.div(c).absolute().offset(room - 60, 0).row().gap(6).itemsCenter().opacity(room / 60);
            historyAndMode(c, a, k, false);
            tools.end();
            clip.end();
        }
        sidebarToggle(c, a, k);
        controls.end();
    }
    // Last, so its spot stays its own as the panel opens and closes.
    if (strip.rendering.showSidePanelToggle(a)) {
        ui.key(c, "topbar-right-panel-toggle");
        if (kit.iconButton(c, k, .@"sidebar-minimalistic", .{
            .size = 28,
            .on = strip.hasHost(a),
            .label = "Toggle side panel",
            .tip = .{ .text = tip.withKey(c, &a.settings, "Toggle side panel", "toggleChanges"), .delay = glyph_delay },
        })) @import("app_panels.zig").toggleHost(a);
    }
}

/// The chat's identity in the title bar's row: its agent's mark, its title,
/// and "project @ device" (`shell/tabs.rs`).
fn header(c: *ui.Context, a: *App, k: theme.Colors) void {
    const side = a.view.sidebar_width;
    // Clear of the title bar's buttons, and 16 points into the main column.
    // The header is the title bar's (GPUI draws it there), not inside the
    // seam's border the column's content is.
    const left = @max(side + 16, clusterX() + cluster_w + 12 + 32) - side - a.view.seam_inset;
    const bar = ui.div(c).row().wFull().h(sidebar.titlebar_h).pt(4).pl(left).pr(6).gap(6).itemsCenter().clip();
    defer bar.end();
    const id = a.selected orelse return;
    const chat = a.findChat(id) orelse return;
    const mark = icons.harnessMark(chat.harness orelse "graff");
    icons.icon(c, mark.name, 14, mark.brand orelse k.muted, 0);
    const room = @import("view_transcript.zig").contentWidth(c, a) - left - 6 - 70;
    const title = sidebar.chatLabel(chat);
    const title_st: ui.TextStyle = .{ .size = 12, .weight = .medium, .color = k.text.alpha(0.85) };
    const title_w = @min(c.text.width(title, title_st), room * 0.6);
    kit.fadeText(c, title, title_st, title_w);
    const space = a.findSpace(chat.space_id);
    const where = c.print("{s} @ {s}", .{ if (space) |s| s.name else @import("rules.zig").projectLabel(chat.cwd), a.deviceName(chat.device_id) });
    kit.fadeText(c, where, .{ .size = 12, .color = k.muted.alpha(0.5) }, room - title_w - 20 - 12);
}

fn selectionScope(a: *const App) u64 {
    var h = std.hash.Wyhash.init(0x5345_4c5f_5343_4f50);
    h.update(std.mem.asBytes(&a.tabs.active));
    if (a.selected) |sel| {
        h.update(&.{1});
        h.update(sel);
    } else {
        h.update(&.{0});
    }
    h.update(&.{ @intFromBool(a.view.settings_open), @intFromBool(a.view.write_open) });
    if (a.wizard) |*wz| {
        h.update(&.{1});
        h.update(wz.request_id);
        h.update(std.mem.asBytes(&wz.page));
        const q = wz.question();
        h.update(q.question);
    } else {
        h.update(&.{0});
    }
    return h.final();
}

fn settleSelectionPreTree(a: *App, c: *ui.Context) void {
    // nanoui's field-selection block is sticky; each new press gets a
    // fresh hit decision. Otherwise selecting the draft once disables all
    // later output/question selections in this native context.
    if (c.input.pressed) c.selection.blocked = false;
    const owner = @import("selection_owner.zig").state(c);
    if (c.input.pressed and c.input.button == .left) owner.return_focus = if (c.focus == a.view.composer_id) c.focus else 0;
    if (c.right_press or c.input.button != .left or c.input.secondary) {
        c.selection.pressed = false;
        c.selection.dragging = false;
    }
    const scope = selectionScope(a);
    const promotion = owner.promoted_chat != 0 and a.selected != null and owner.promoted_chat == std.hash.Wyhash.hash(0, a.selected.?);
    var clear_pin = c.selection.anchor == null;
    if (!c.window_focused or (a.view.selection_scope != 0 and a.view.selection_scope != scope and !promotion)) {
        c.selection.clear();
        a.view.selection_had_text = false;
        a.view.whitespace_drag = .{};
        owner.* = .{};
        clear_pin = true;
    }
    if (a.view.selection_scope != scope and promotion) owner.promoted_chat = 0;
    if (clear_pin) @import("selection_owner.zig").pin(c).* = .{};
    a.view.selection_scope = scope;
    // An empty paint cache is not an empty selection: both endpoints can
    // be offscreen. Post-tree validation checks the actual source nodes.
    a.view.selection_had_text = c.selection.text.items.len > 0;
}

fn settleSelectionPostTree(a: *App, c: *ui.Context) void {
    const owner = @import("selection_owner.zig").state(c);
    if (c.selection.pressed and !c.selection.blocked) {
        owner.surface = 0;
        if (findNearestSelectableLeaf(c, c.input.mouse)) |leaf| {
            var ix = leaf.index;
            while (ix != 0) : (ix = c.nodes.items[ix].parent) {
                if (c.nodes.items[ix].style.scroll) {
                    owner.surface = c.nodes.items[ix].id;
                    break;
                }
            }
        }
    }
    if (owner.surface != 0 and (c.selection.pressed or c.selection.anchor != null)) {
        // The dependency's selection registry is window-wide. Restrict its
        // painted candidates to the scroll surface that owns this gesture.
        // Ownership survives paragraphs and culled anchors; another pane or
        // the question's separate scroller cannot extend or steal it.
        for (c.nodes.items, 0..) |*n, index| {
            var ix: u32 = @intCast(index);
            var inside = false;
            while (true) {
                if (c.nodes.items[ix].id == owner.surface) {
                    inside = true;
                    break;
                }
                if (ix == 0) break;
                ix = c.nodes.items[ix].parent;
            }
            if (!inside) n.style.selectable = false;
        }
    }
    if (c.right_press or c.input.button != .left or c.input.secondary) {
        c.selection.pressed = false;
        c.selection.dragging = false;
    }
    if (c.selection.pressed) {
        if (!c.selection.blocked and !a.view.settings_open and !menuKeepsKeys(a) and c.input.mouse.x >= a.view.sidebar_width and !anySelectableLeafContains(c, c.input.mouse) and findWhitespaceStartLeaf(c, c.input.mouse) != null) {
            a.view.whitespace_drag = .{ .active = true, .origin = c.input.mouse };
        } else {
            a.view.whitespace_drag = .{};
        }
    }
    if (!c.input.down or c.input.released or c.selection.blocked) {
        a.view.whitespace_drag.active = false;
    }
    if (c.input.down and c.input.button == .left and !c.input.secondary and !c.right_press and !c.selection.blocked) {
        if (a.view.whitespace_drag.active and c.selection.anchor == null) {
            const origin = a.view.whitespace_drag.origin;
            const p = c.input.mouse;
            if (@abs(p.x - origin.x) > 1 or @abs(p.y - origin.y) > 1) {
                if (findWhitespaceStartLeaf(c, origin)) |leaf| {
                    const at = hitLeafIndex(c, leaf.index, leaf.rect, leaf.visible, origin);
                    c.selection.anchor = .{ .id = c.nodes.items[leaf.index].id, .at = at };
                    c.selection.focus = .{ .id = c.nodes.items[leaf.index].id, .at = at };
                    c.selection.dragging = true;
                    c.selection.pressed = false;
                }
            }
        }
        advanceSelectionScroll(a, c, owner);
        if (c.selection.dragging and c.selection.anchor != null and !anySelectableLeafContains(c, c.input.mouse)) {
            if (findNearestSelectableLeaf(c, c.input.mouse)) |leaf| {
                c.selection.focus = .{
                    .id = c.nodes.items[leaf.index].id,
                    .at = hitLeafIndex(c, leaf.index, leaf.rect, leaf.visible, c.input.mouse),
                };
                c.selection.moved = c.selection.moved or !std.meta.eql(c.selection.anchor, c.selection.focus);
                c.selection.pressed = false;
                // Gaps between paragraphs are still part of the same drag.
                // Stopping here freezes its end at the first paragraph.
                c.changed = true;
            }
        }
    }
    const left_press_blurred = c.input.pressed and c.input.button == .left and !c.input.secondary and !c.right_press and c.focus == 0;
    const page_selection_active = c.selection.anchor != null and (c.selection.moved or c.selection.text.items.len > 0);
    if (left_press_blurred or page_selection_active) {
        var it = c.edits.valueIterator();
        while (it.next()) |e| e.anchor = e.caret;
        if (c.focused_text) |*ft| ft.anchor = ft.caret;
        // Do not repeatedly erase a newly acquired editor/control focus
        // merely because the last completed page gesture moved.
        if (page_selection_active and c.focus == 0 and owner.return_focus == a.view.composer_id) c.focus = owner.return_focus;
    }
    c.selection.order.clearRetainingCapacity();
    registerSelectionOrder(c, 0, false);
    validateSelectionSnapshot(c, owner);
    gatherSelection(c);
    if (!c.copy_done and c.shortcut(.{ .key = 'c', .cmd = true })) {
        if (c.focus == a.view.composer_id and a.view.composer_id != 0) {
            if (c.edits.get(c.focus)) |e| if (e.anchor != e.caret) {
                const txt = a.composer.text();
                const lo = @min(e.caret, e.anchor);
                const hi = @min(@max(e.caret, e.anchor), txt.len);
                if (hi > lo) {
                    c.clipboard.write(c.clipboard.ctx, txt[lo..hi]);
                    c.copy_done = true;
                }
            };
        }
        if (!c.copy_done and c.selection.text.items.len > 0) {
            c.clipboard.write(c.clipboard.ctx, c.selection.text.items);
            c.copy_done = true;
        }
    }
}

/// Move only the scroll surface that accepted this selection. Pointer
/// capture can carry the drag below the composer or above the window;
/// scheduling frames keeps it moving without more mouse-move events.
fn advanceSelectionScroll(a: *App, c: *ui.Context, owner: *@import("selection_owner.zig").State) void {
    if (!c.window_focused or !c.selection.dragging or c.selection.anchor == null or owner.surface == 0) return;
    const dx = c.input.mouse.x - c.selection.drag_press.x;
    const dy = c.input.mouse.y - c.selection.drag_press.y;
    if (!c.selection.moved and dx * dx + dy * dy < 9) return;
    if (owner.scroll_time != null and owner.scroll_time.? == c.time) return;
    const viewport = for (c.nodes.items, 0..) |n, index| {
        if (n.id != owner.surface or !n.style.scroll) continue;
        var visible = c.rects.get(n.id) orelse return;
        var ix: u32 = @intCast(index);
        while (ix != 0) {
            ix = c.nodes.items[ix].parent;
            const parent = c.nodes.items[ix];
            if (parent.style.scroll or parent.style.clip or ix == 0) {
                if (c.rects.get(parent.id)) |clip| visible = intersectRect(visible, clip);
            }
        }
        break visible;
    } else return;
    const at = c.scroll.get(owner.surface) orelse 0;
    const maximum = c.scroll_max.get(owner.surface) orelse return;
    const next = @import("selection_owner.zig").nextScroll(viewport, c.input.mouse, at, maximum, c.frame_time);
    if (next == at) return;
    owner.scroll_time = c.time;
    c.scroll.put(c.gpa, owner.surface, next) catch return;
    c.scroll_follow.put(c.gpa, owner.surface, false) catch {};
    // Selection must not re-enable follow-end when it reaches the bottom,
    // or race a rail/streaming glide that was targeting the same surface.
    c.scroll_seen.put(c.gpa, owner.surface, next) catch {};
    _ = c.scroll_cap.remove(owner.surface);
    if (a.view.rail.glide) |glide| if (glide.box == owner.surface) {
        a.view.rail.glide = null;
    };
    c.selection.moved = true;
    c.changed = true;
    c.frameIn(1.0 / 60.0);
}

/// Paint intentionally skips offscreen lines. Keep the gesture's reading
/// order and Copy source independent of visibility, using the same native
/// selectability inheritance as paint. Transcript rows remain mounted while
/// a selection owns them, even when their glyphs are culled.
fn registerSelectionOrder(c: *ui.Context, ix: u32, inherited: bool) void {
    const n = c.nodes.items[ix];
    const selectable = (inherited or n.style.selectable) and !n.style.control;
    if (selectable and n.content == .text and n.content.text.str.len > 0) {
        const order: u32 = @intCast(c.selection.order.count());
        c.selection.order.put(c.gpa, n.id, order) catch {};
    }
    var child = n.first_child;
    while (child != no_child) : (child = c.nodes.items[child].next) registerSelectionOrder(c, child, selectable);
}

fn gatherSelection(c: *ui.Context) void {
    const ends = c.selection.ordered() orelse return;
    const lo = c.selection.order.get(ends[0].id) orelse return;
    const hi = c.selection.order.get(ends[1].id) orelse return;
    c.selection.text.clearRetainingCapacity();
    for (c.nodes.items) |n| {
        if (n.content != .text) continue;
        const order = c.selection.order.get(n.id) orelse continue;
        if (order < lo or order > hi) continue;
        const str = n.content.text.str;
        const start = if (n.id == ends[0].id) @min(ends[0].at, str.len) else 0;
        const end = if (n.id == ends[1].id) @min(ends[1].at, str.len) else str.len;
        if (end <= start) continue;
        if (c.selection.text.items.len > 0) c.selection.text.append(c.gpa, '\n') catch {};
        c.selection.text.appendSlice(c.gpa, str[start..end]) catch {};
    }
}

/// Copy is offered before this frame's paint. Do not let last paint's
/// clipboard cache outlive a removed/collapsed/replaced selection. Hash
/// only selected bytes, so streaming beyond the selected range is harmless.
fn validateSelectionSnapshot(c: *ui.Context, owner: *@import("selection_owner.zig").State) void {
    if (c.selection.anchor == null or c.selection.dragging or c.selection.pressed) {
        owner.snapshot = 0;
        if (c.selection.anchor == null) @import("selection_owner.zig").pin(c).* = .{};
        return;
    }
    const ends = c.selection.ordered() orelse return;
    const lo = c.selection.order.get(ends[0].id) orelse {
        c.selection.clear();
        owner.snapshot = 0;
        @import("selection_owner.zig").pin(c).* = .{};
        return;
    };
    const hi = c.selection.order.get(ends[1].id) orelse {
        c.selection.clear();
        owner.snapshot = 0;
        @import("selection_owner.zig").pin(c).* = .{};
        return;
    };
    var found_start = false;
    var found_end = false;
    var h = std.hash.Wyhash.init(0x5345_4c45_4354_4544);
    for (c.nodes.items) |n| {
        if (n.content != .text) continue;
        const order = c.selection.order.get(n.id) orelse continue;
        if (order < lo or order > hi) continue;
        if (n.id == ends[0].id) found_start = true;
        if (n.id == ends[1].id) found_end = true;
        const str = n.content.text.str;
        const start = if (n.id == ends[0].id) @min(ends[0].at, str.len) else 0;
        const end = if (n.id == ends[1].id) @min(ends[1].at, str.len) else str.len;
        h.update(std.mem.asBytes(&n.id));
        if (end > start) h.update(str[start..end]);
    }
    const snapshot = h.final();
    if (!found_start or !found_end or (owner.snapshot != 0 and owner.snapshot != snapshot)) {
        c.selection.clear();
        owner.snapshot = 0;
        @import("selection_owner.zig").pin(c).* = .{};
    } else owner.snapshot = snapshot;
}

const no_child = std.math.maxInt(u32);

const SelectableLeaf = struct {
    index: u32,
    rect: ui.Rect,
    visible: ui.Rect,
    score: f32,
};

fn anySelectableLeafContains(c: *const ui.Context, p: ui.Point) bool {
    if (c.nodes.items.len == 0) return false;
    return walkContains(c, 0, false, null, p);
}

fn walkContains(c: *const ui.Context, ix: u32, sel_in: bool, clip_in: ?ui.Rect, p: ui.Point) bool {
    const n = c.nodes.items[ix];
    const block_select = n.style.control or (n.interactive and n.first_child == no_child);
    if (block_select) return false;
    const selectable = sel_in or n.style.selectable;
    const r = c.rects.get(n.id);
    const clip = if ((n.style.clip or n.style.scroll) and r != null)
        if (clip_in) |prev| intersectRect(prev, r.?) else r.?
    else
        clip_in;
    if (n.first_child == no_child) {
        const text_len = switch (n.content) {
            .text => |tx| tx.str.len,
            else => 0,
        };
        if (!selectable or text_len == 0 or r == null) return false;
        if (clip) |cl| if (!cl.contains(p)) return false;
        return r.?.contains(p);
    }
    var ch = n.first_child;
    while (ch != no_child) : (ch = c.nodes.items[ch].next) {
        if (walkContains(c, ch, selectable, clip, p)) return true;
    }
    return false;
}

fn findNearestSelectableLeaf(c: *const ui.Context, p: ui.Point) ?SelectableLeaf {
    if (c.nodes.items.len == 0) return null;
    var best: ?SelectableLeaf = null;
    walkNearest(c, 0, false, null, p, &best);
    return best;
}

/// A new gutter gesture belongs to a visible text band in its own scroll
/// viewport. The unrestricted nearest-leaf search is only for extending an
/// already-owned drag through paragraph gaps or beyond its visible ends.
fn findWhitespaceStartLeaf(c: *const ui.Context, p: ui.Point) ?SelectableLeaf {
    const leaf = findNearestSelectableLeaf(c, p) orelse return null;
    if (p.y < leaf.visible.y or p.y >= leaf.visible.y + leaf.visible.h) return null;
    var ix = leaf.index;
    while (ix != 0) : (ix = c.nodes.items[ix].parent) {
        const n = c.nodes.items[ix];
        if (n.style.scroll) {
            const viewport = c.rects.get(n.id) orelse return null;
            return if (viewport.contains(p)) leaf else null;
        }
    }
    return null;
}

fn walkNearest(c: *const ui.Context, ix: u32, sel_in: bool, clip_in: ?ui.Rect, p: ui.Point, best: *?SelectableLeaf) void {
    const n = c.nodes.items[ix];
    const block_select = n.style.control or (n.interactive and n.first_child == no_child);
    if (block_select) return;
    const selectable = sel_in or n.style.selectable;
    const r = c.rects.get(n.id);
    const clip = if ((n.style.clip or n.style.scroll) and r != null)
        if (clip_in) |prev| intersectRect(prev, r.?) else r.?
    else
        clip_in;
    if (n.first_child == no_child) {
        const text_len = switch (n.content) {
            .text => |tx| tx.str.len,
            else => 0,
        };
        if (!selectable or text_len == 0 or r == null) return;
        const rect = r.?;
        if (rect.w <= 0 or rect.h <= 0) return;
        const visible = if (clip) |cl| intersectRect(rect, cl) else rect;
        // Fully masked lines/columns are not candidates, including nested
        // horizontal clips and exact zero-width/height boundaries.
        if (visible.w <= 0 or visible.h <= 0) return;
        const dy: f32 = if (p.y < visible.y) visible.y - p.y else if (p.y > visible.y + visible.h) p.y - (visible.y + visible.h) else 0;
        const dx: f32 = if (p.x < visible.x) visible.x - p.x else if (p.x > visible.x + visible.w) p.x - (visible.x + visible.w) else 0;
        const clip_penalty: f32 = if (clip) |cl| (if (cl.contains(p)) @as(f32, 0) else 100_000) else 0;
        const score = clip_penalty + dy * 1000.0 + dx;
        if (best.* == null or score < best.*.?.score) {
            best.* = .{ .index = ix, .rect = rect, .visible = visible, .score = score };
        }
        return;
    }
    var ch = n.first_child;
    while (ch != no_child) : (ch = c.nodes.items[ch].next) {
        walkNearest(c, ch, selectable, clip, p, best);
    }
}

fn intersectRect(a: ui.Rect, b: ui.Rect) ui.Rect {
    const x1 = @max(a.x, b.x);
    const y1 = @max(a.y, b.y);
    const x2 = @min(a.x + a.w, b.x + b.w);
    const y2 = @min(a.y + a.h, b.y + b.h);
    return .{ .x = x1, .y = y1, .w = @max(0, x2 - x1), .h = @max(0, y2 - y1) };
}

fn hitLeafIndex(c: *ui.Context, ix: u32, r: ui.Rect, visible: ui.Rect, pointer: ui.Point) usize {
    // Resolve against the original wrapping geometry, but inside the
    // paint-time mask. A collapsed/partially scrolled leaf must never map
    // an out-of-band drag to a hidden continuation line.
    const eps = @min(@as(f32, 0.001), visible.h / 4);
    var p = pointer;
    if (p.y < visible.y) {
        p.y = visible.y + eps;
        p.x = visible.x;
    } else if (p.y >= visible.y + visible.h) {
        p.y = visible.y + visible.h - eps;
        p.x = visible.x + visible.w;
    }
    const n = c.nodes.items[ix];
    const tx = switch (n.content) {
        .text => |t| t,
        else => return 0,
    };
    if (tx.positioned_lines.len > 0) {
        for (tx.positioned_lines) |line| {
            if (p.y < r.y + line.y + line.height) return line.byteAt(p.x - r.x);
        }
        return tx.positioned_lines[tx.positioned_lines.len - 1].end;
    }
    const lh = c.text.lineHeight(tx.style);
    const lines = if (tx.lines.len > 0)
        tx.lines
    else if (tx.spans.len > 0)
        c.text.wrapAttributed(tx.str, tx.style, tx.spans, r.w)
    else if (tx.style.wrap)
        c.text.wrap(tx.str, tx.style, r.w)
    else
        null;
    if (lines) |ls| {
        if (ls.len == 0) return 0;
        if (p.y < r.y) return 0;
        if (p.y > r.y + r.h) return tx.str.len;
        const raw = @floor((p.y - r.y) / @max(lh, 1));
        const row: usize = @intFromFloat(std.math.clamp(raw, 0, @as(f32, @floatFromInt(ls.len - 1))));
        const line = ls[row];
        const col = hitSliceAt(c, tx.str[line.start..line.end], tx.style, p.x - r.x);
        return line.start + col;
    }
    if (p.y < r.y and p.x <= r.x) return 0;
    if (p.y > r.y + r.h and p.x >= r.x) return tx.str.len;
    return hitSliceAt(c, tx.str, tx.style, p.x - r.x);
}

fn hitSliceAt(c: *ui.Context, slice: []const u8, style: ui.TextStyle, x: f32) usize {
    if (x <= 0 or slice.len == 0) return 0;
    var best: usize = 0;
    var best_d: f32 = x;
    var i: usize = 0;
    while (i < slice.len) {
        const step = std.unicode.utf8ByteSequenceLength(slice[i]) catch 1;
        i = @min(i + step, slice.len);
        const w = c.text.width(slice[0..i], style);
        const d = @abs(x - w);
        if (d < best_d) {
            best_d = d;
            best = i;
        }
    }
    return best;
}
