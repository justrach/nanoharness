//! The Settings page, as the GPUI app's: its sidebar (shell.rs
//! `render_settings_nav`: Back, search, the sections under their groups)
//! in place of the sessions list, and each section's page built from the
//! same kit (settings/widgets.rs). ⌘, opens it, at the section last shown.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const settings = @import("settings.zig");
const sidebar = @import("view_sidebar.zig");
const App = @import("app.zig").App;
const Section = settings.Section;
const catalog = @import("settings_catalog.zig");

/// GPUI's line height, as a multiple of the text's size.
const phi: f32 = 1.618;

/// Text at `size` on GPUI's line height, exactly: rounded to the point,
/// 21.03 became 22 and a card's rows slipped 1.5 points a row.
pub fn st(c: *ui.Context, size: f32, base: ui.TextStyle) ui.TextStyle {
    _ = c;
    var s = base;
    s.size = size;
    // On the device pixel, as GPUI lays lines out (half a point at 2x).
    s.line_height = @round(size * phi * 2) / 2;
    return s;
}

pub fn open(a: *App) void {
    if (!a.view.settings_open) {
        a.view.settings_search_focus = true;
        if (a.settings.section == .devices) a.view.devices.review();
    }
    a.view.settings_open = true;
    a.view.account_menu = false;
    a.redraw();
}

pub fn openComputerUse(a: *App) void {
    show(a, .harnesses);
    a.view.agents.computer_use = .reveal;
    open(a);
}

pub fn openLocalModels(a: *App, device: ?[]const u8) void {
    show(a, .harnesses);
    @import("view_settings_agents.zig").setTarget(a, device);
    a.view.settings_reveal = @import("native_flint.zig").name;
    a.view.settings_reveal_at = null;
    open(a);
}

/// Leave room for 288 points of controls plus the card and page insets.
/// Only the direct Computer Use destination can replace the settings rail.
pub fn compactComputerUse(a: *const App, width: f32) bool {
    return a.settings.section == .harnesses and a.view.agents.computer_use != .normal and
        width - sidebar.widthOf(a) < 384;
}

pub fn close(a: *App) void {
    a.view.agents.computer_use = .normal;
    a.view.settings_restore_editor = a.view.settings_open;
    a.view.settings_open = false;
    a.view.settings_search_focus = false;
    a.view.settings_search.clear();
    a.view.settings_reveal = null;
    a.view.focus_composer = true;
    a.redraw();
}

/// The editor keeps its own selection and undo stack while Settings replaces
/// the workspace. Remember only its ID per window, even when the pointer takes
/// focus on the way through the account menu. Check the rebuilt tree before
/// overriding the normal composer fallback: a draft may have been cancelled.
pub fn restoreEditor(c: *ui.Context, a: *App) void {
    if (a.view.settings_open) return;
    if (a.view.settings_restore_editor) {
        a.view.settings_restore_editor = false;
        const editor = a.view.settings_editor;
        a.view.settings_editor = 0;
        if (editor != 0 and editor != c.focus and (c.focus == 0 or c.focus == a.view.composer_id) and
            std.mem.indexOfScalar(u64, c.focusable_ids.items, editor) != null)
        {
            c.focus = editor;
            a.view.focus_composer = false;
            c.changed = true;
            return;
        }
    }
    if (c.focused_text) |field| a.view.settings_editor = field.id;
}

pub fn clearSearch(a: *App) void {
    a.view.settings_search.clear();
    a.view.settings_search_focus = true;
    a.redraw();
}

fn show(a: *App, s: Section) void {
    if (s == .devices and a.settings.section != .devices) a.view.devices.review();
    a.view.agents.computer_use = .normal;
    a.settings.setSection(s);
    a.view.settings_search.clear();
    a.view.settings_reveal = null;
    a.view.shortcut_notice.clearRetainingCapacity();
    a.redraw();
}

/// Opens a search result: its page, at the setting it names.
fn openFound(a: *App, f: catalog.Found, computer_use: bool) void {
    if (computer_use) return openComputerUse(a);
    show(a, f.section);
    a.view.settings_reveal = f.title;
    a.view.settings_reveal_at = null;
}

/// Keeps the row a search result named near the page's top, through what
/// loads above it, until the reader scrolls or clicks. Works from where the
/// row and the page's column were last laid out; a row that isn't drawn
/// (yet) leaves the page where it is.
fn holdRow(c: *ui.Context, a: *App, box: u64, column: u64, from: usize) void {
    const title = a.view.settings_reveal orelse return;
    const now = c.scroll.get(box) orelse 0;
    const limit = c.scroll_max.get(box) orelse now;
    if (a.view.settings_reveal_at) |was| {
        // A shorter page pulls the offset back to its end; nobody did that.
        const pulled = now < was and @abs(now - limit) < 0.5;
        const in_page = if (c.rects.get(box)) |r| c.input.mouse.x >= r.x else false;
        if ((c.input.pressed and in_page) or (@abs(now - was) > 0.5 and !pulled)) {
            a.view.settings_reveal = null;
            return;
        }
    }
    a.view.settings_reveal_at = now;
    const id = for (c.nodes.items[from..]) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, title)) break n.id,
        else => {},
    } else return;
    const row_at = c.rects.get(id) orelse {
        c.animating = true;
        return;
    };
    const top = c.rects.get(column) orelse return;
    const to = std.math.clamp(row_at.y - top.y - 64, 0, limit);
    if (@abs(to - now) <= 0.5) return;
    c.scroll.put(c.gpa, box, to) catch return;
    a.view.settings_reveal_at = to;
    c.animating = true;
}

/// Match task words, not just the name of the section that owns them.
pub fn matches(query: []const u8, buf: []Section) []Section {
    var n: usize = 0;
    for (Section.all) |s| {
        if (catalog.matches(s, query)) {
            buf[n] = s;
            n += 1;
        }
    }
    return buf[0..n];
}

/// Space above the next box (the GPUI kit's `mt`).
pub fn space(c: *ui.Context, h: f32) void {
    _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .{ .px = h } }, .none, null);
}

/// The same exit stays above the scroll view when the rail doesn't fit.
fn backButton(c: *ui.Context, a: *App, k: theme.Colors) void {
    const label = if (a.settings.uiMode() == .zen) "Back to chats" else "Back";
    ui.key(c, "settings-top-back");
    const button = kit.pressFeedback(ui.div(c).row().wFull().h(32).px(8).gap(7).itemsCenter().rounded(7).hover(k.hover).control());
    defer button.end();
    const color = if (button.hovered()) k.text else k.muted;
    icons.icon(c, .@"arrow-left", 14, color, 0);
    ui.text(c, label, st(c, 13, .{ .weight = .medium, .color = color }));
    ui.spacer(c);
    kit.kbdHint(c, k, "esc");
    if (@import("control_behavior.zig").activate(c, button, k, label, true, false)) close(a);
}

/// In the sidebar's place: Back, search, and the sections under their groups.
pub fn nav(c: *ui.Context, a: *App, k: theme.Colors) void {
    const chrome = @import("panel_chrome.zig");
    const top_inset: f32 = if (a.view.full_screen) chrome.fs_top_inset else chrome.header_height;
    const side = ui.div(c).column().w(sidebar.widthOf(a)).hFull()
        .pt(top_inset).pb(chrome.zen_gutter);
    defer side.end();
    ui.key(c, "zen-settings-nav-card");
    const nav_card = ui.div(c).column().wFull().grow().h(0).pt(4).clip();
    defer nav_card.end();
    navBody(c, a, if (a.view.full_screen) @import("view_fullscreen_chrome.zig").sidebarColors(a, k) else k);
}

const NavState = struct {
    cursor: usize = 0,
    last: u64 = 0,
    focused_row: u64 = 0,
    reveal_selection: bool = false,
};

/// Capture only unmodified navigation keys meant for the search field.
fn searchKey(c: *ui.Context, key: anytype, shortcut: u21) bool {
    if (c.shortcut(.{ .key = shortcut })) return true;
    if (c.input.key != key or c.input.cmd or c.input.ctrl or c.input.alt or c.input.shift) return false;
    c.input.key = null;
    return true;
}

fn navBody(c: *ui.Context, a: *App, k: theme.Colors) void {
    const panel_chrome = @import("view_panel_chrome.zig");
    const nav_w = sidebar.cardInnerW(a);
    {
        const list = ui.div(c).column().wFull().grow().h(0).px(8).clip();
        defer list.end();
        const state = c.state(NavState, "settings-nav");
        const searching = a.view.settings_search.text().len > 0;
        var move: i8 = 0;
        var submit = false;
        var focused = false;
        {
            const h = ui.div(c).row().wFull().pt(4).pb(8).itemsCenter();
            defer h.end();
            backButton(c, a, k);
        }
        {
            const s = ui.div(c).row().wFull().h(34).px(8).gap(6).itemsCenter().rounded(8)
                .bg(if (k.dark) k.ink(0.04) else ui.Color.white.alpha(0.75)).border(panel_chrome.zenEdge(k)).borderW(1);
            defer s.end();
            icons.icon(c, .magnifer, 14, k.muted, 0);
            {
                const f = ui.div(c).row().grow().w(0);
                defer f.end();
                ui.key(c, "settings-search-field");
                const field_id = c.peekId(null);
                if (a.view.settings_search_focus) {
                    c.focus = field_id;
                    c.changed = true;
                    a.view.settings_search_focus = false;
                }
                var anim_h = std.hash.Wyhash.init(field_id);
                const salt: u32 = 0;
                anim_h.update(std.mem.asBytes(&salt));
                _ = c.anims.remove(anim_h.final());
                if (searching and c.focus == field_id and a.view.settings_search.preedit == null) {
                    if (searchKey(c, .up, ui.Shortcut.up)) move = -1;
                    if (searchKey(c, .down, ui.Shortcut.down)) move = 1;
                    submit = c.shortcut(.{ .key = ui.Shortcut.enter });
                }
                const input = ui.textField(c, &a.view.settings_search, .{ .placeholder = "Search settings", .placeholder_color = k.muted, .width = .fill, .bare = true, .size = 13, .line_height = 21 });
                focused = input.focused;
                submit = (submit or input.submitted) and !input.composing;
                if (focused) _ = s.border(k.accent);
            }
            if (a.view.settings_search.text().len == 0) kit.kbdHint(c, k, if (@import("builtin").os.tag == .macos) "⌘F" else "Ctrl+F");
        }
        space(c, 6);
        const query = std.mem.trim(u8, a.view.settings_search.text(), " \t\r\n");
        const hash = std.hash.Wyhash.hash(0, query);
        const changed = state.last != hash;
        state.last = hash;
        if (changed) state.cursor = 0;
        {
            ui.key(c, "settings-sections");
            const rows = ui.div(c).column().wFull().grow().h(0).gap(1).scrollY();
            defer rows.end();
            const rail = Rail{ .width = nav_w, .scroll_id = rows.id(), .state = state };
            if (changed) {
                _ = c.scroll.remove(rows.id());
                // The old rectangles belong to the filtered list until the next layout.
                state.reveal_selection = query.len == 0;
                if (state.reveal_selection) c.frameIn(0);
            }
            if (query.len > 0) {
                var hits: [catalog.max_found]catalog.Found = undefined;
                const found = catalog.searchForDevice(query, a.view.agents.target == null, &hits);
                const direct = catalog.matchesComputerUse(query);
                const count = found.len;
                if (count > 0) {
                    state.cursor = @min(state.cursor, count - 1);
                    if (move < 0) state.cursor = (state.cursor + count - 1) % count;
                    if (move > 0) state.cursor = (state.cursor + 1) % count;
                }
                {
                    const info = ui.div(c).row().wFull().pl(8).h(32).itemsCenter();
                    defer info.end();
                    if (count > 0) ui.text(c, c.print("{d} {s}", .{ count, if (count == 1) "result" else "results" }), st(c, 12, .{ .color = k.muted, .tabular = true }));
                    ui.spacer(c);
                    const clear = ui.div(c).row().px(8).h(32).itemsCenter().rounded(6).hover(k.hover).control();
                    defer clear.end();
                    ui.text(c, "Clear", st(c, 12, .{ .color = k.text }));
                    if (@import("control_behavior.zig").activate(c, clear, k, "Clear search", true, false)) return clearSearch(a);
                }
                if (count == 0) {
                    const e = ui.div(c).column().wFull().px(8).py(6).gap(4);
                    defer e.end();
                    ui.text(c, "No matching settings", st(c, 13, .{ .weight = .medium, .color = k.text }));
                    ui.text(c, "Try links, updates, privacy or text size.", st(c, 12, .{ .color = k.muted, .wrap = true }));
                }
                for (found, 0..) |hit, i| {
                    const active = focused and i == state.cursor;
                    const cua = direct and hit.section == .harnesses and hit.title == null;
                    if (rail.row(c, k, hit, if (cua) .computer_use else .result, active, active and move != 0) or (active and submit)) {
                        openFound(a, hit, cua);
                        return;
                    }
                }
            } else {
                var group: []const u8 = "";
                for (Section.all) |s| {
                    if (s == .about) continue;
                    if (!std.mem.eql(u8, group, s.group())) {
                        group = s.group();
                        const h = ui.div(c).row().px(8).pt(10).pb(4);
                        defer h.end();
                        ui.text(c, group, st(c, 12, .{ .weight = .medium, .color = k.muted }));
                    }
                    const selected = s == a.settings.section;
                    if (rail.row(c, k, .{ .section = s }, .section, selected, selected and state.reveal_selection and !changed)) show(a, s);
                }
                if (!changed) state.reveal_selection = false;
            }
        }
        if (query.len == 0) {
            space(c, 8);
            const footer = Rail{ .width = nav_w, .scroll_id = 0, .state = state };
            if (footer.row(c, k, .{ .section = .about }, .section, a.settings.section == .about, false)) show(a, .about);
        }
    }
    // A running cloud sandbox stays in view on every settings page too.
    if (!a.offscreen) @import("view_sandbox_strip.zig").strip(c, a, k, 4);
}

const Rail = struct {
    width: f32,
    scroll_id: u64,
    state: *NavState,

    fn row(rail: Rail, c: *ui.Context, k: theme.Colors, hit: catalog.Found, kind: enum { section, result, computer_use }, selected: bool, reveal: bool) bool {
        const label = if (kind == .computer_use) "Computer Use" else hit.title orelse hit.section.label();
        const detail: ?[]const u8 = switch (kind) {
            .section => null,
            .computer_use => "Mac permissions and agent input",
            .result => if (hit.title != null) hit.section.label() else catalog.description(hit.section),
        };
        ui.key(c, if (hit.title) |title| c.print("setting-{s}-{s}", .{ hit.section.key(), title }) else hit.section.key());
        const r = kit.pressFeedback(ui.div(c).row().wFull().px(8).py(if (detail != null) 7 else 5).gap(8).itemsCenter().rounded(7).bg(if (selected) k.selected else .transparent).hover(if (selected) k.selected else k.hover).control());
        c.node(r.index).style.min_height = 32;
        defer r.end();
        const activated = @import("control_behavior.zig").activate(c, r, k, if (hit.title != null) c.print("{s}, {s}", .{ label, hit.section.label() }) else label, true, selected);
        const focused = c.focus == r.id() and c.keyboard_modality;
        if (rail.scroll_id != 0 and (reveal or (focused and rail.state.focused_row != r.id()))) @import("view_menu_kit.zig").revealRow(c, rail.scroll_id, r);
        if (focused) rail.state.focused_row = r.id();
        const color = if (selected or r.hovered()) k.text else k.muted;
        icons.icon(c, if (kind == .computer_use) .monitor else hit.section.icon(), 16, color, 0);
        {
            const reserve: f32 = if (detail != null and selected) 84 else 60;
            const text = ui.div(c).column().w(@max(80, rail.width - reserve)).gap(2).pt(kit.capNudge(13));
            defer text.end();
            ui.text(c, label, st(c, 13, .{ .weight = if (selected) .medium else .regular, .color = color, .wrap = true }));
            if (detail) |hint| ui.text(c, hint, st(c, 12, .{ .color = k.muted, .wrap = true }));
        }
        if (detail != null and selected) {
            ui.spacer(c);
            kit.kbdHint(c, k, "↵");
        }
        return activated;
    }
};

/// The open section's page.
pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    // Prevent retain.store from caching a viewport-culled partial scene for
    // Settings pages, so every 120Hz scroll event paints newly revealed cards
    // immediately without torn borders or pop-in.
    if (comptime @hasField(ui.Context, "retain")) {
        c.retain.virtual_list = true;
    } else if (comptime @hasField(ui.Context, "virtual_list")) {
        c.virtual_list = true;
    }
    const compact = a.view.sidebar_width == 0;
    const inset: f32 = if (compact) 12 else 24;
    if (compact) {
        const top = ui.div(c).row().wFull().px(inset).py(8);
        defer top.end();
        backButton(c, a, k);
        if (!a.view.settings_open) return;
    }
    {
        // GPUI's settings rail: shown while the page scrolls (`popover::rail`).
        const page_style: ui.Style = .{ .grow = 1, .width = .fill, .align_items = .center, .scrollbar = .{ .overlay = k.faint.alpha(0.5) } };
        if (a.settings.section == .harnesses and a.view.agents.computer_use != .normal) {
            ui.key(c, "settings-computer-use");
            if (a.view.agents.computer_use == .reveal) {
                _ = c.scroll.remove(c.peekId(null));
                a.view.agents.computer_use = .first;
            }
        }
        if (a.view.agents.computer_use == .normal or a.settings.section != .harnesses)
            ui.key(c, a.settings.section.key());
        ui.scroll(c, page_style);
        defer ui.end(c);
        const scroll_id = c.node(c.stack.items[c.stack.items.len - 1]).id;
        // Keep the 768pt cap. The pinned Back row supplies the top inset in compact mode.
        ui.key(c, c.print("settings-page-{s}", .{@tagName(a.settings.section)}));
        const enter = ui.motion.springFrame(c, .fast, .{
            .initial = .{ .opacity = 0, .y = 4 },
            .target = .{ .opacity = 1, .y = 0 },
        });
        const col = ui.div(c).column().wFull().maxW(768).px(inset).pt(if (compact) 0 else 32).pb(64).motion(enter);
        defer col.end();
        // The column's inside: wrapped text needs its width up front.
        const main_w = if (compact) a.view.chrome.width - 2 else c.size.w - a.view.sidebar_width;
        inner_w = @min(main_w, 768) - 2 * inset;
        if (!compact) {
            // Where this page sits. Closing is the sidebar's Back (or
            // Escape) and searching its field (or ⌘F), not repeated here.
            const context = ui.div(c).row().wFull().pb(16).gap(6).itemsCenter();
            defer context.end();
            ui.text(c, c.print("Settings / {s}", .{a.settings.section.group()}), st(c, 11, .{ .color = k.muted }));
        }
        // Appearance's theme menu doesn't outlive its page.
        if (a.settings.section != .appearance) a.view.theme_menu = null;
        const drawn = c.nodes.items.len;
        defer holdRow(c, a, scroll_id, col.id(), drawn);
        switch (a.settings.section) {
            .account => @import("view_settings_profile.zig").page(c, a, k),
            .notifications => notifications(c, a, k),
            .files => files(c, a, k),
            .browsing => browsing(c, a, k),
            .archived => @import("view_settings_archived.zig").page(c, a, k),
            .devices => @import("view_settings_devices.zig").page(c, a, k),
            .about => @import("view_settings_about.zig").page(c, a, k),
            .shortcuts => @import("view_settings_shortcuts.zig").page(c, a, k),
            .appearance => @import("view_settings_appearance.zig").page(c, a, k),
            .mcp => @import("view_settings_mcp.zig").page(c, a, k),
            .extensions => @import("view_settings_extensions.zig").page(c, a, k),
            .github_ci => @import("view_settings_github_ci.zig").page(c, a, k),
            .harnesses => {
                const first = c.focusable_ids.items.len;
                @import("view_settings_agents.zig").page(c, a, k);
                const last = c.state(struct { id: u64 = 0 }, "agents-focus");
                // Reveal a new keyboard stop (or the chooser opened below it)
                // only once, so scrolling by hand still works with focus held.
                const here = c.keyboard_modality and c.focus != 0 and
                    std.mem.indexOfScalar(u64, c.focusable_ids.items[first..], c.focus) != null;
                const id = if (a.view.agents.title_menu != null) a.view.popup.scroll else c.focus;
                if (!here) {
                    last.id = 0;
                } else if (last.id != id) {
                    if (c.rects.get(id)) |r| {
                        // Leave room for the label above and two lines of help below.
                        const above = 32;
                        const below = 52;
                        @import("view_menu_kit.zig").revealRect(c, scroll_id, .{ .x = r.x, .y = r.y - above, .w = r.w, .h = r.h + above + below });
                        last.id = id;
                    } else c.frameIn(0); // The list's first layout is still ahead.
                }
            },
            .agents => @import("view_settings_accounts.zig").page(c, a, k),
            .usage => @import("view_settings_usage.zig").pageView(c, a, k),
        }
    }
    switch (a.settings.section) {
        .archived => @import("view_settings_archived.zig").dialog(c, a, k),
        .devices => @import("view_settings_devices.zig").dialog(c, a, k),
        .appearance => {
            @import("view_settings_appearance.zig").themeMenu(c, a, k);
            const library = @import("view_settings_theme_import.zig");
            library.dialog(c, a, k);
            library.reviewDialog(c, a, k);
        },
        .github_ci => @import("view_settings_github_ci.zig").overlays(c, a, k),
        .harnesses => @import("view_settings_agents.zig").overlays(c, a, k),
        .agents => @import("view_settings_accounts.zig").overlays(c, a, k),
        else => {},
    }
}

// The kit (settings/widgets.rs).

/// The page column's inside width, this frame.
pub var inner_w: f32 = 720;

/// A value on screen while its reload is in flight: still readable, a
/// little dimmed, never replaced by skeletons.
pub const refreshing_opacity: f32 = 0.6;

/// A card row's words: the row less its insets, tile, gaps and switch.
pub fn wordsWidth(trailing: f32) f32 {
    return @max(inner_w - 2 - 2 * 20 - 36 - 14 - 14 - trailing, 80);
}

pub fn header(c: *ui.Context, k: theme.Colors, title: []const u8, count: ?usize) void {
    const h = ui.div(c).row().gap(10).itemsEnd();
    defer h.end();
    ui.text(c, title, st(c, 16, .{ .weight = .semibold, .color = k.text }));
    if (count) |n| ui.text(c, c.print("{d}", .{n}), st(c, 13, .{ .color = k.muted.alpha(0.7) }));
}

/// `page_subtitle`. Pages that cap it (`max_w(512).line_height(20)`) pass
/// `capped`; the others run it the column's width on GPUI's line height.
pub fn subtitle(c: *ui.Context, k: theme.Colors, copy: []const u8, capped: bool) void {
    space(c, 4);
    const s = ui.div(c).column().w(if (capped) @min(inner_w, 512) else inner_w);
    defer s.end();
    ui.text(c, copy, .{ .size = 13, .line_height = if (capped) 20 else 13 * phi, .wrap = true, .color = k.muted });
}

pub fn fieldLabel(c: *ui.Context, k: theme.Colors, label: []const u8) void {
    ui.text(c, label, st(c, 13, .{ .weight = .medium, .color = k.text }));
}

/// `section_card`: 24 points down, rounded 12, a hairline edge. In GPUI a
/// border insets what's inside it; here it's drawn over the box, so the
/// box pads by its width.
pub fn card(c: *ui.Context, k: theme.Colors) ui.Div {
    space(c, 24);
    return cardBox(c, k);
}

/// The card itself, for a page that spaces its own: every card in Settings
/// has this one fill and edge.
pub fn cardBox(c: *ui.Context, k: theme.Colors) ui.Div {
    const fill = k.ink(if (k.dark) 0.038 else 0.025);
    const edge_col = if (k.dark) k.border else @import("view_panel_chrome.zig").zenEdge(k);
    return ui.div(c).column().wFull().p(1).rounded(12).border(edge_col).borderW(1).bg(fill);
}

/// `card_row`: 20 by 14 inside, a line above all but the first. The line
/// needs something above it in its card: drawn as a card's first child, it
/// ran straight across the card's rounded top edge.
pub fn row(c: *ui.Context, k: theme.Colors, first: bool, dim: bool) ui.Div {
    if (!first and dividerFits(c)) _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    var r = ui.div(c).row().wFull().px(20).py(14).gap(14).itemsCenter().hover(k.hover);
    if (dim) r = r.opacity(0.55);
    return r;
}

/// Whether the box a row opens in already holds something a divider can
/// separate it from.
fn dividerFits(c: *ui.Context) bool {
    const stack = c.stack.items;
    if (stack.len == 0) return true;
    return c.node(stack[stack.len - 1]).first_child != std.math.maxInt(u32);
}

/// `row_tile`: a 36-point tile around a 16-point icon.
pub fn tile(c: *ui.Context, k: theme.Colors, icon: icons.Name) void {
    const t = ui.div(c).row().size(36, 36).center().rounded(10).border(k.border).borderW(1).bg(k.ink(0.03));
    defer t.end();
    icons.icon(c, icon, 16, k.muted, 0);
}

/// The title and the quiet line under it.
pub fn words(c: *ui.Context, k: theme.Colors, title: []const u8, meta: []const u8, trailing: f32) void {
    const w = ui.div(c).column().w(wordsWidth(trailing)).gap(1);
    defer w.end();
    ui.text(c, title, st(c, 13, .{ .weight = .medium, .color = k.text }));
    ui.text(c, meta, st(c, 12, .{ .wrap = true, .color = k.metadata(0.65) }));
}

/// `toggle_switch` in its 40-point target: true when clicked.
pub fn toggle(c: *ui.Context, k: theme.Colors, on: bool, enabled: bool) bool {
    var target = ui.div(c).row().size(40, 40).center();
    if (!enabled) target = target.opacity(0.55);
    defer target.end();
    _ = kit.toggleSwitchTrack(c, k, on);
    if (enabled) return target.clicked();
    // An inactive switch still occupies its hit area, not the row's action.
    _ = target.interaction();
    return false;
}

/// A row: tile, title and line, and its switch.
pub fn switchRow(c: *ui.Context, a: *App, k: theme.Colors, comptime flag: settings.Flag, icon: icons.Name, title: []const u8, meta: []const u8, first: bool, enabled: bool) void {
    ui.key(c, @tagName(flag));
    var r = row(c, k, first, !enabled);
    if (enabled) r = r.control();
    defer r.end();
    const activated = @import("control_behavior.zig").activate(c, r, k, title, enabled, a.settings.get(flag));
    tile(c, k, icon);
    words(c, k, title, meta, 40);
    const toggled = toggle(c, k, a.settings.get(flag), enabled);
    if (toggled or activated) {
        a.settings.toggle(flag);
        if (comptime flag == .share_desktop_responsiveness) a.performance.consent(a.performance.available and @import("privacy.zig").productTelemetryAllowed(a.settings.get(flag), a.env), a.nowMs());
        a.redraw();
    }
}

/// A row whose switch uses the same 40-point accessible toggle target as
/// `switchRow` (Settings › Files').
fn bareSwitchRow(c: *ui.Context, a: *App, k: theme.Colors, comptime flag: settings.Flag, icon: icons.Name, title: []const u8, meta: []const u8, first: bool) void {
    ui.key(c, @tagName(flag));
    const r = row(c, k, first, false).control();
    defer r.end();
    const activated = @import("control_behavior.zig").activate(c, r, k, title, true, a.settings.get(flag));
    tile(c, k, icon);
    words(c, k, title, meta, 40);
    const toggled = toggle(c, k, a.settings.get(flag), true);
    if (toggled or activated) {
        a.settings.toggle(flag);
        a.redraw();
    }
}

/// `btn_ghost`: muted text, a wash under the pointer.
pub fn ghost(c: *ui.Context, k: theme.Colors, label: []const u8) bool {
    const b = ui.div(c).row().px(12).py(6).rounded(8).hover(k.ink(0.06));
    defer b.end();
    ui.text(c, label, st(c, 13, .{ .color = if (b.hovered()) k.text else k.muted }));
    return b.clicked();
}

// The pages.

fn notifications(c: *ui.Context, a: *App, k: theme.Colors) void {
    header(c, k, "Notifications", null);
    subtitle(c, k, "Choose which session events can play a sound, and when desktop notifications appear.", true);
    const sound = a.settings.get(.sound_enabled);
    const desktop = a.settings.get(.notifications_enabled);
    {
        const cd = card(c, k);
        defer cd.end();
        switchRow(c, a, k, .sound_enabled, .@"volume-loud", "Session sounds", "Allow sounds for the selected session events below. With desktop notifications on, sounds in the background follow Focus.", true, true);
        switchRow(c, a, k, .sound_completion_enabled, .check, "Task completed", "Play a sound when an agent finishes a run.", false, sound);
        switchRow(c, a, k, .sound_input_enabled, .@"chat-round-line", "Input required", "Play a sound when an agent needs your response.", false, sound);
        switchRow(c, a, k, .sound_attention_enabled, .@"danger-triangle", "Errors and disconnections", "Play a sound when a run fails or the connection remains unavailable.", false, sound);
        // Its own switch, not under Session sounds (`attach_sound_enabled`).
        switchRow(c, a, k, .attach_sound_enabled, .paperclip, "Attaching files", "Play a soft sound when you paste, drop or pick a file or image.", false, true);
        switchRow(c, a, k, .notifications_enabled, .bell, "Desktop notifications", "Show a system banner on the same events, so pings reach you while CodeGraff is in the background.", false, true);
        switchRow(c, a, k, .notifications_background_only, .monitor, "Only when in the background", "Skip the banner while a CodeGraff window is focused.", false, desktop);
    }
    space(c, 24);
    fieldLabel(c, k, "Privacy");
    const cd = card(c, k);
    defer cd.end();
    switchRow(c, a, k, .share_desktop_responsiveness, .@"fast-tier", "Share anonymous responsiveness stats", "Opt in to aggregated CPU frame costs and active scroll/animation intervals, grouped by OS, architecture, app version, renderer and pane-count range. No account, content, paths or installation ID. Off by default; release app only. Honors DO_NOT_TRACK=1 and HARNESS_OFFLINE=1.", true, true);
}

fn browsing(c: *ui.Context, a: *App, k: theme.Colors) void {
    header(c, k, "Links & browsing", null);
    subtitle(c, k, "Choose where GitHub links in your conversations open.", true);
    {
        const cd = card(c, k);
        defer cd.end();
        switchRow(c, a, k, .open_github_links_in_harness, .@"pull-request", "Open GitHub links in CodeGraff", "Show pull requests and issues in the native GitHub panel beside your chat. Turn off to use your default browser.", true, true);
    }
    space(c, 20);
    fieldLabel(c, k, "You stay in control");
    subtitle(c, k, "Right-click a link for Open in CodeGraff or Open in browser, regardless of this preference. Open on GitHub always uses your browser. Other websites keep their existing behavior.", true);
    space(c, 16);
    fieldLabel(c, k, "Repository access");
    subtitle(c, k, "Native GitHub browsing uses the session host's signed-in gh installation and repository permissions. Opening a PR does not switch your branch or change working files.", true);
}

fn files(c: *ui.Context, a: *App, k: theme.Colors) void {
    header(c, k, "Files", null);
    subtitle(c, k, "Control how workspace files are displayed and saved while you edit.", true);
    const cd = card(c, k);
    defer cd.end();
    bareSwitchRow(c, a, k, .files_autosave_enabled, .folder, "Autosave", "Save edited workspace files to disk automatically.", true);
    bareSwitchRow(c, a, k, .files_word_wrap, .list, "Word wrap", "Wrap long lines in the workspace file editor and plain-text previews.", false);
    bareSwitchRow(c, a, k, .files_show_all, .eye, "Show all files", "Include hidden and ignored files in every file tree.", false);
    const r = row(c, k, false, false);
    defer r.end();
    tile(c, k, .folder);
    // Edit's own width: 12 a side and its words.
    const device = a.device_id orelse a.draftDevice();
    const override = if (device) |id| a.settings.projectFolderOverride(id) else null;
    const inferred = if (device) |id| @import("project_paths.zig").starting(c.alloc(), a.settings.doc.get("projectFoldersByDevice"), id, a.spaces.items) catch null else null;
    words(c, k, "New project starting folder", c.print("{s} · {s}", .{ if (override != null) "Custom" else "Automatic", override orelse inferred orelse "Home" }), 24 + @ceil(c.text.width("Edit", .{ .size = 13 })));
    if (ghost(c, k, "Edit")) @import("app_project_setup.zig").openStartingFolder(a);
}

/// The folder new projects start in, with none chosen: the folder most of
/// this device's projects sit in (`ProjectFolderPreference::starting_folder`;
/// ties go to the path first in order).
pub fn startingFolder(a: *const App) ?[]const u8 {
    var best: ?[]const u8 = null;
    var best_n: usize = 0;
    for (a.spaces.items) |s| {
        if (a.device_id) |d| if (s.device_id) |sd| if (!std.mem.eql(u8, d, sd)) continue;
        const parent = projectParent(s.path) orelse continue;
        var n: usize = 0;
        for (a.spaces.items) |o| if (projectParent(o.path)) |p| if (std.mem.eql(u8, p, parent)) {
            n += 1;
        };
        if (n > best_n or (n == best_n and best != null and std.mem.order(u8, parent, best.?) == .lt)) {
            best = parent;
            best_n = n;
        }
    }
    return best;
}

/// The folder a project's folder is in (`project_parent`).
pub fn projectParent(path: []const u8) ?[]const u8 {
    const t = std.mem.trimEnd(u8, path, "/");
    if (t.len == 0) return null;
    const at = std.mem.lastIndexOfScalar(u8, t, '/') orelse return null;
    return if (at == 0) "/" else t[0..at];
}

const testing = std.testing;

test "a search finds sections by name; the starting folder's parent rule" {
    var buf: [Section.all.len]Section = undefined;
    const found = matches("notif", &buf);
    try testing.expectEqual(@as(usize, 1), found.len);
    try testing.expectEqual(Section.notifications, found[0]);
    try testing.expectEqual(@as(usize, 0), matches("zzz", &buf).len);
    try testing.expectEqualStrings("/work", projectParent("/work/fieldnotes/").?);
    try testing.expectEqualStrings("/", projectParent("/tmp").?);
    try testing.expect(projectParent("relative") == null);
}
