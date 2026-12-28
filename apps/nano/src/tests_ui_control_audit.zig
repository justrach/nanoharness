//! Controls that say what they do, once: every visible control acts as its
//! label says, the same action has one name and one place, and nothing is
//! drawn live that does nothing. Driven headlessly on made-up chats,
//! projects and computers (the shared tab-strip fixture).
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const shortcuts = @import("shortcuts.zig");
const strip = @import("view_tab_strip.zig");
const palette = @import("view_palette.zig");
const pal = @import("palette.zig");
const custom: ui.Shortcut = .{ .key = 'y', .cmd = true, .alt = true };
const mac = @import("builtin").os.tag == .macos;
const none = std.math.maxInt(u32);

fn bind(h: *Harness, key: []const u8, combo: []const u8) !void {
    for (shortcuts.all) |entry| if (entry.slot == null and std.mem.eql(u8, entry.key, key)) {
        h.a.settings.setCombo(entry, combo);
        return;
    };
    return error.ShortcutNotFound;
}

fn center(r: ui.Rect) [2]f32 {
    return .{ r.x + r.w / 2, r.y + r.h / 2 };
}

/// The tooltip shown after resting on `r` past every delay the app uses.
fn tipAt(h: *Harness, r: ui.Rect) ?[]const u8 {
    h.t.moveTo(1, 700);
    h.t.advance(0.1);
    const p = center(r);
    h.t.moveTo(p[0], p[1]);
    h.t.advance(0.8);
    return h.t.tooltipText();
}

/// The first accessible button whose name starts with `prefix`.
fn button(h: *Harness, prefix: []const u8) ?ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.startsWith(u8, item.label, prefix)) return item;
    return null;
}

fn rectOf(h: *Harness, item: ui.A11yItem) ui.Rect {
    return h.t.ctx.nodes.items[item.node_index].rect;
}

fn isIcon(node: anytype, comptime name: []const u8) bool {
    return switch (node.content) {
        .image => |im| im.source == .encoded and std.mem.eql(u8, im.source.encoded, @import("icons_svg").get(name)),
        else => false,
    };
}

/// Icons `name` drawn under the node at `root` (or anywhere, `none`).
fn iconsUnder(h: *Harness, root: u32, comptime name: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (!isIcon(node, name)) continue;
        if (root == none) {
            n += 1;
            continue;
        }
        var at: u32 = @intCast(i);
        while (at != none) : (at = h.t.ctx.nodes.items[at].parent) if (at == root) {
            n += 1;
            break;
        };
    }
    return n;
}

/// The nearest ancestor of icon `name` sized `w`×`h`, below `min_y`.
fn iconBox(h: *Harness, comptime name: []const u8, w: f32, hh: f32, min_y: f32) ?u32 {
    var found: ?u32 = null;
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (!isIcon(node, name)) continue;
        var at: u32 = @intCast(i);
        while (at != none) : (at = h.t.ctx.nodes.items[at].parent) {
            const box = h.t.ctx.nodes.items[at];
            if (box.rect.w == w and box.rect.h == hh and box.rect.y >= min_y) {
                found = at;
                break;
            }
        }
    }
    return found;
}

fn addRun(h: *Harness) !void {
    try h.a.actions.runs.append(testing.allocator, .{
        .name = try testing.allocator.dupe(u8, "Synthetic build"),
        .log = .{ .gpa = testing.allocator, .palette = h.a.ansi },
    });
}

// ---- Chrome and shortcuts ----

test "control audit: Cmd J toggles the terminal and action-runs dock, as its button and palette row do" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try addRun(&h);
    h.press(.{ .key = 'j', .cmd = true });
    try testing.expect(h.a.actions.dock_open);
    try testing.expect(!h.a.panels.host_open);
    h.press(.{ .key = 'j', .cmd = true });
    try testing.expect(!h.a.actions.dock_open);
    // The palette's "Toggle terminal" is the same action.
    palette.activate(&h.a, .toggle_terminal);
    h.t.settle(1);
    try testing.expect(h.a.actions.dock_open);
    try testing.expect(!h.a.panels.host_open);
}

test "control audit: with no runs the dock button is disabled and Cmd J says why instead of lighting up" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.t.settle(1);
    const dock = button(&h, "Toggle terminal") orelse return error.MissingDockButton;
    try testing.expect(!dock.enabled);
    const tip = tipAt(&h, rectOf(&h, dock)) orelse return error.MissingDockTooltip;
    try testing.expect(std.mem.indexOf(u8, tip, "No terminal or action runs") != null);
    h.press(.{ .key = 'j', .cmd = true });
    try testing.expect(!h.a.actions.dock_open);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(h.a.noticeText() != null);
    // With a run it is a live toggle again.
    try addRun(&h);
    h.t.settle(1);
    const live = button(&h, "Toggle terminal") orelse return error.MissingDockButton;
    try testing.expect(live.enabled);
}

test "control audit: the title bar's open-tabs control names what it opens and is not the Chat history clock" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = false;
    h.t.settle(1);
    const tabs = button(&h, "Open tabs") orelse return error.MissingOpenTabsControl;
    try testing.expectEqualStrings("Open tabs", tipAt(&h, rectOf(&h, tabs)) orelse return error.MissingTooltip);
    try testing.expectEqual(@as(usize, 0), iconsUnder(&h, tabs.node_index, "clock-circle"));
}

test "control audit: Move panel up points up" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.vertical);
    h.t.settle(1);
    strip.open(&h.a, .panel, .{ .chat = 1 }, .{ .x = 600, .y = 400, .w = 80, .h = 20 });
    h.t.settle(1);
    var row: ?u32 = null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |t| if (std.mem.startsWith(u8, t.str, "Move pan") and std.mem.endsWith(u8, t.str, " up")) {
            row = node.parent;
        },
        else => {},
    };
    const r = row orelse return error.MissingMoveUpRow;
    try testing.expectEqual(@as(usize, 1), iconsUnder(&h, r, "alt-arrow-up"));
    try testing.expectEqual(@as(usize, 0), iconsUnder(&h, r, "alt-arrow-down"));
}

test "control audit: the mode pill describes what a click does now" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = false;
    h.a.settings.applyUiMode(.design);
    h.t.settle(1);
    for (h.t.ctx.a11y_items.items) |item| try testing.expect(std.mem.indexOf(u8, item.label, "Zen / Developer") == null);
    const pill = button(&h, "Switch to Zen mode") orelse return error.MissingModePill;
    const p = center(rectOf(&h, pill));
    h.t.click(p[0], p[1]);
    h.t.settle(1);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());
    _ = button(&h, "Switch to Developer mode") orelse return error.MissingModePill;
}

test "control audit: the side panel, files panel, command palette and pane zoom keep one name" {
    try testing.expectEqualStrings("Toggle side panel", pal.Entry.label(.toggle_side_panel).?);
    try testing.expectEqualStrings("Toggle files panel", pal.Entry.label(.toggle_files).?);
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.t.settle(1);
    _ = button(&h, "Toggle files panel") orelse return error.MissingFilesToggle;
    try testing.expect(button(&h, "Toggle file explorer") == null);
    // The tab overview's palette button.
    @import("view_tab_overview.zig").open(&h.a);
    h.t.settle(1);
    const k = h.t.findText(if (mac) "\u{2318}K" else "Ctrl+K") orelse return error.MissingPaletteButton;
    const tip = tipAt(&h, k) orelse return error.MissingPaletteTooltip;
    try testing.expect(std.mem.startsWith(u8, tip, "Command palette"));
    @import("view_tab_overview.zig").close(&h.a);
    // The pane menu's zoom row.
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    strip.open(&h.a, .panel, .{ .chat = 0 }, .{ .x = 400, .y = 400, .w = 80, .h = 20 });
    h.t.settle(1);
    try testing.expect(h.t.hasText("Zoom pane"));
    try testing.expect(!h.t.hasText("Expand panel"));
}

test "control audit: the tab overview shows the user's split binding and the platform's keys" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try bind(&h, "splitTerminal", "mod-alt-y");
    @import("view_tab_overview.zig").open(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText(if (mac) "⌥⌘Y" else "Ctrl+Alt+Y"));
    try testing.expect(!h.t.hasText("⌘D"));
    try testing.expect(!h.t.hasText("⌘Del"));
}

// ---- Sidebar and palette ----

test "control audit: Developer sidebar has one new-session plus, in its title row" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    const sidebar_w = @import("view_sidebar.zig").widthOf(&h.a);
    var footer_controls: usize = 0;
    var last: ui.Rect = .{};
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.w == 26 and r.h == 26 and r.y >= 736 and r.x < sidebar_w) {
            footer_controls += 1;
            last = r;
        }
    }
    try testing.expectEqual(@as(usize, 1), footer_controls);
    try testing.expectEqualStrings("Chat history", tipAt(&h, last) orelse return error.MissingHistoryTooltip);
    _ = button(&h, "New session") orelse return error.MissingTitlebarPlus;
}

test "control audit: the palette offers one Design command, with one key" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const list = try palette.entries(&h.a, testing.allocator, "design");
    defer testing.allocator.free(list);
    var design: usize = 0;
    for (list) |e| if (e.label()) |l| {
        if (std.mem.indexOf(u8, l, "Design") != null) design += 1;
    };
    try testing.expectEqual(@as(usize, 1), design);
}

test "control audit: Zen's palette leaves out the filter toggle it can't show" {
    for ([_]@import("motion_rules.zig").UiMode{ .zen, .developer }) |mode| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.settings.applyUiMode(mode);
        const list = try palette.entries(&h.a, testing.allocator, "filters");
        defer testing.allocator.free(list);
        var listed = false;
        for (list) |e| if (e == .toggle_part and e.toggle_part == .multi_axis_filters) {
            listed = true;
        };
        try testing.expectEqual(mode != .zen, listed);
    }
}

test "control audit: Zen's New chat hint shows the rebindable new-session key" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.view.sidebar_open = true;
    try bind(&h, "newSession", "mod-alt-y");
    h.t.settle(1);
    try testing.expect(h.t.hasText("New chat"));
    try testing.expect(h.t.hasText(if (mac) "⌥⌘Y" else "Ctrl+Alt+Y"));
    try testing.expect(!h.t.hasText(if (mac) "⌘N" else "Ctrl+N"));
}

test "control audit: Zen's account row tooltip names its action, account settings, not the mouse" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    const r = h.a.view.account_anchor orelse return error.MissingAccountRow;
    const tip = tipAt(&h, r) orelse return error.MissingAccountTooltip;
    try testing.expect(std.mem.indexOf(u8, tip, "click") == null);
    try testing.expect(std.mem.startsWith(u8, tip, "Account settings"));
    h.t.click(center(r)[0], center(r)[1]);
    h.t.settle(1);
    try testing.expect(h.a.view.settings_open);
}

test "control audit: New project from the palette and Shift Cmd N opens the project form, not the destination sheet" {
    for ([_]bool{ false, true }) |from_palette| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        const tabs = h.a.tabs.items.items.len;
        if (from_palette) {
            palette.activate(&h.a, .new_project);
            h.t.settle(1);
        } else h.press(.{ .key = 'n', .cmd = true, .shift = true });
        try testing.expect(h.a.view.project_setup.open);
        try testing.expect(!h.a.view.open_chooser.open);
        try testing.expect(!h.t.hasText("Open a project"));
        try testing.expectEqual(tabs, h.a.tabs.items.items.len);
    }
}

// ---- Composer ----

fn sendButton(h: *Harness) ?@TypeOf(h.t.ctx.nodes.items[0]) {
    const i = iconBox(h, "arrow-up", 28, 28, 300) orelse return null;
    return h.t.ctx.nodes.items[i];
}

test "control audit: Send is dimmed with nothing to send or no engine, and a send while disconnected says so" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.engine.state = .connected;
    h.a.view.focus_composer = true;
    h.t.settle(1);
    try testing.expect((sendButton(&h) orelse return error.MissingSend).style.opacity < 0.5);
    h.a.composer.set("Synthetic message");
    h.t.settle(1);
    try testing.expect((sendButton(&h) orelse return error.MissingSend).style.opacity > 0.8);
    h.a.engine.state = .disconnected;
    h.t.settle(1);
    const send = sendButton(&h) orelse return error.MissingSend;
    try testing.expect(send.style.opacity < 0.5);
    h.a.clearNotice();
    h.t.click(center(send.rect)[0], center(send.rect)[1]);
    h.t.settle(1);
    const notice = h.a.noticeText() orelse return error.SilentSend;
    try testing.expect(std.mem.indexOf(u8, notice, "engine") != null);
    try testing.expectEqualStrings("Synthetic message", h.a.composer.text());
}

test "control audit: the queue row has no drag handle" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"q0","text":"Synthetic queued message"},{"id":"q1","text":"Another synthetic message"}]
    , .{});
    defer parsed.deinit();
    try h.a.queue.replace(parsed.value);
    h.t.settle(1);
    // (The Steer/Queue chip uses the same glyph; only the queue rows count.)
    for ([_][]const u8{ "Synthetic queued message", "Another synthetic message" }) |text| {
        const row = h.t.findText(text) orelse return error.MissingQueueRow;
        for (h.t.ctx.nodes.items) |node| if (isIcon(node, "queue-drag-handle")) {
            try testing.expect(node.rect.y + node.rect.h < row.y - 4 or node.rect.y > row.y + row.h + 4);
        };
    }
}

test "control audit: a plain Chat draft's model picker has no Starred or agent tabs" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    h.a.new_chat_mode = true;
    h.t.settle(1);
    h.a.picker = .model;
    @import("view_picker.zig").opened(&h.a);
    h.t.settle(1);
    try testing.expect(!h.a.view.model_picker.starred);
    try testing.expect(!h.t.hasText("Starred"));
    try testing.expect(!h.t.containsText("Ctrl+Tab agents"));
    // A coding draft keeps them.
    h.a.picker = .none;
    h.a.new_chat_mode = false;
    h.t.settle(1);
    h.a.picker = .model;
    @import("view_picker.zig").opened(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Starred"));
}

test "control audit: a narrow new-chat footer draws the Project chip once" {
    // A single draft beside the sidebar: once, moving to a second row when
    // narrow. Split into three, not at all: each pane's header has it.
    for ([_]usize{ 1, 3 }) |panes| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        errdefer std.debug.print("panes={d}\n", .{panes});
        h.a.view.sidebar_open = panes == 1;
        h.a.newTab();
        for (1..panes) |_| h.a.splitPane(.horizontal);
        h.t.settle(1);
        try testing.expectEqual(panes, strip.chatCount(&h.a));
        try testing.expectEqual(panes == 1, try narrowFooterProjects(&h, panes == 1));
    }
}

/// Resizes the window from 360 to 1600 wide, checking the footer's Project
/// chips at each width: at most one (`single`) or none. True when one was
/// ever on a second row under the Chat | Code switch.
fn narrowFooterProjects(h: *Harness, single: bool) !bool {
    var width: f32 = 360;
    var second_row = false;
    while (width <= 1600) : (width += 20) {
        h.t.resize(width, 780);
        h.t.settle(1);
        // Row one holds the Chat | Code switch; a second row only the targets.
        var mode_y: ?f32 = null;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |t| if (node.rect.y > 560 and node.rect.x >= h.a.view.sidebar_width and std.mem.eql(u8, t.str, "Code")) {
                mode_y = node.rect.y + node.rect.h / 2;
            },
            else => {},
        };
        var projects: usize = 0;
        for (h.t.ctx.nodes.items) |node| if (node.rect.y > 560 and node.rect.x >= h.a.view.sidebar_width and isIcon(node, "folder")) {
            projects += 1;
            if (mode_y) |y| if (node.rect.y > y + 8) {
                second_row = true;
            };
        };
        try testing.expect(projects <= @intFromBool(single));
    }
    return second_row;
}

/// The project (folder) and computer (monitor) glyphs in the band under the
/// focused composer's pill: the draft footer's pickers.
fn footerPickers(h: *Harness) [2]usize {
    const pill = h.a.view.composer_anchor orelse return .{ 0, 0 };
    var out: [2]usize = .{ 0, 0 };
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.y < pill.y + pill.h or r.y > pill.y + pill.h + 80 or r.x < pill.x - 1 or r.x > pill.x + pill.w) continue;
        if (isIcon(node, "folder")) out[0] += 1;
        if (isIcon(node, "monitor")) out[1] += 1;
    }
    return out;
}

/// A pane's 28pt header in full screen, in pane order.
fn fullScreenHeader(h: *Harness, pane: usize) !ui.Rect {
    const chrome = @import("panel_chrome.zig");
    var ix: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (@abs(node.rect.h - chrome.fs_pane_header_h) > 0.1 or node.rect.w < 100 or !node.style.clip) continue;
        if (ix == pane) return node.rect;
        ix += 1;
    }
    return error.MissingFullScreenHeader;
}

fn iconsIn(h: *Harness, r: ui.Rect, comptime name: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| if (isIcon(node, name)) {
        const p = center(node.rect);
        if (p[0] >= r.x and p[0] <= r.x + r.w and p[1] >= r.y and p[1] <= r.y + r.h) n += 1;
    };
    return n;
}

test "control audit: a split draft shows each picker once, in its pane header" {
    const tabs = @import("tabs.zig");
    for ([_]bool{ false, true }) |full_screen| for ([_]@import("motion_rules.zig").UiMode{ .zen, .developer }) |mode| for ([_]tabs.Axis{ .horizontal, .vertical }) |axis| for ([_]usize{ 2, 3 }) |n| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        errdefer std.debug.print("full_screen={} mode={t} axis={t} n={d}\n", .{ full_screen, mode, axis, n });
        h.a.settings.applyUiMode(mode);
        h.a.view.sidebar_open = false;
        h.t.resize(1600, 900);
        h.a.newTab();
        if (full_screen) h.a.setFullScreen(true);
        h.t.settle(2);
        // A single draft is unchanged: its footer has both pickers.
        const single = footerPickers(&h);
        try testing.expectEqual(@as(usize, 1), single[0]);
        try testing.expectEqual(@as(usize, 1), single[1]);
        for (1..n) |_| h.a.splitPane(axis);
        h.t.settle(2);
        for (0..n) |pane| {
            strip.focus(&h.a, .{ .chat = pane });
            h.t.settle(2);
            // Split, the pane header holds them; the footer none.
            const footer = footerPickers(&h);
            try testing.expectEqual(@as(usize, 0), footer[0]);
            try testing.expectEqual(@as(usize, 0), footer[1]);
            if (full_screen) {
                const header = try fullScreenHeader(&h, pane);
                try testing.expectEqual(@as(usize, 1), iconsIn(&h, header, "folder"));
                try testing.expectEqual(@as(usize, 1), iconsIn(&h, header, "monitor"));
            } else {
                try testing.expect(h.a.view.strip.panes[pane].project);
                try testing.expect(h.a.view.strip.panes[pane].computer);
            }
        }
    };
}

test "control audit: /stop is offered only while a run is active" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.completion.commands_done = true;
    const completion = @import("composer_completion.zig");
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const tok = @import("completion_rules.zig").token("/stop", 5).?;
    const offered = struct {
        fn f(rows: []const completion.Entry) bool {
            for (rows) |e| if (e.action) |act| if (act == .stop) return true;
            return false;
        }
    }.f;
    try testing.expect(!offered(try completion.entries(&h.a, arena.allocator(), tok)));
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"working","updatedAt":"2099-01-01T00:00:00Z"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    try testing.expect(offered(try completion.entries(&h.a, arena.allocator(), tok)));
}

test "control audit: the paperclip and microphone say what they do" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    dictate.setProvider(&h.a, .codex);
    h.a.dictation.probed.store(1, .release);
    h.a.view.focus_composer = true;
    h.t.settle(1);
    const clip = button(&h, "Attach") orelse return error.MissingAttachButton;
    try testing.expect(std.mem.indexOf(u8, tipAt(&h, rectOf(&h, clip)) orelse "", "Attach") != null);
    const mic = iconBox(&h, "microphone", 28, 28, 300) orelse return error.MissingMic;
    try testing.expectEqualStrings("Dictate", tipAt(&h, h.t.ctx.nodes.items[mic].rect) orelse return error.MissingMicTooltip);
}

const dictate = @import("app_dictation.zig");
const voice_title = "Use your voice";
const voice_draft = "Outline the release notes";

fn voiceSetup(h: *Harness, dark: bool) !void {
    if (!@import("dictation_local.zig").supported) return error.SkipZigTest;
    try h.init(dark);
    h.a.dictation.probed.store(1, .release);
    dictate.setProvider(&h.a, .cohere_2b);
    h.a.view.focus_composer = true;
    h.t.settle(1);
    h.t.typeText(voice_draft);
    h.t.settle(0.2);
}

test "voice guidance: mic explains setup and opens it by keyboard without sending or recording" {
    var h: Harness = undefined;
    try voiceSetup(&h, false);
    defer h.deinit();
    try testing.expectEqualStrings(voice_draft, h.a.composer.text());
    try testing.expect(!h.t.hasText(voice_title) and !h.t.containsText("Download ("));
    try testing.expect(h.a.dictation.local.download == null);
    const mic = iconBox(&h, "microphone", 28, 28, 300) orelse return error.MissingMic;
    const tip = tipAt(&h, h.t.ctx.nodes.items[mic].rect) orelse return error.MissingMicTooltip;
    try testing.expect(std.ascii.findIgnoreCase(tip, "set up") != null or std.ascii.findIgnoreCase(tip, "setup") != null);
    const setup = button(&h, tip) orelse return error.MissingAccessibleMic;
    try testing.expect(setup.role == .button and setup.enabled);
    try testing.expectEqual(mic, setup.node_index);
    h.t.ctx.focus = (button(&h, "Attach") orelse return error.MissingAttach).id;
    h.t.frame();
    h.t.key(.tab);
    try testing.expectEqual(setup.id, h.t.ctx.focus);
    const sent = h.a.engine.sent.items.len;
    h.t.key(.enter);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText(voice_title));
    try testing.expectEqual(sent, h.a.engine.sent.items.len);
    try testing.expectEqualStrings(voice_draft, h.a.composer.text());
    try testing.expect(h.a.dictation.local.download == null and h.a.dictation.running == null);
    try testing.expectEqual(dictate.Session.off, h.a.dictation.local.session);
    try testing.expect(!h.a.view.settings_open and h.a.view.last_opened_url == null);

    h.a.clearNotice();
    h.a.dictation.local.installed = true;
    h.t.settle(0.2);
    try testing.expect(button(&h, "Dictate") != null);
    h.a.dictation.local.session = .listening;
    h.t.settle(0.2);
    try testing.expect(button(&h, "Stop dictation") != null);
    h.a.dictation.local.session = .transcribing;
    h.t.settle(0.2);
    try testing.expect(button(&h, "Cancel dictation") != null);
    try testing.expect(!h.t.hasText(voice_title));
}

test "voice guidance: compact and regular cards keep the action and close clear of the draft" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try voiceSetup(&h, dark);
        defer h.deinit();
        if (dark) h.t.resize(600, 560);
        h.t.settle(0.3);
        const field = h.a.view.composer_id;
        const mic = iconBox(&h, "microphone", 28, 28, 300) orelse return error.MissingMic;
        const p = center(h.t.ctx.nodes.items[mic].rect);
        h.t.click(p[0], p[1]);
        h.t.settle(0.3);
        const pill = h.a.view.composer_anchor orelse return error.MissingComposer;
        const title = h.t.findText(voice_title) orelse return error.MissingVoiceTitle;
        const body = h.t.findText(dictate.setupText(&h.a)) orelse return error.MissingVoiceBenefit;
        const close = button(&h, "Dismiss voice setup") orelse return error.MissingDismiss;
        const x = rectOf(&h, close);
        const download = button(&h, "Download (2.4 GB)") orelse return error.MissingDownload;
        const action = rectOf(&h, download);
        try testing.expect(h.t.hasText("Download (2.4 GB)") and download.enabled and close.enabled);
        var actions: usize = 0;
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role == .button and std.mem.startsWith(u8, item.label, "Download (")) actions += 1;
        }
        try testing.expectEqual(@as(usize, 1), actions);
        for ([_]ui.Rect{ title, body, action, x }) |r| {
            try testing.expect(r.w > 0 and r.h > 0);
            try testing.expect(r.x >= pill.x - 1 and r.x + r.w <= pill.x + pill.w + 1);
            try testing.expect(r.y >= 0 and r.y + r.h <= pill.y);
        }
        try testing.expect(title.x + title.w <= x.x + 1 and x.y < title.y + title.h);
        try testing.expect(title.y + title.h <= body.y + 1);
        try testing.expect(body.y + body.h <= action.y + 1);
        try testing.expect(x.y + x.h <= body.y + 1 or body.x + body.w <= x.x + 1);

        const at = center(x);
        h.t.click(at[0], at[1]);
        h.t.settle(0.3);
        try testing.expect(!h.t.hasText(voice_title) and !h.t.containsText("Download ("));
        try testing.expect(h.a.noticeAction() == null and h.a.dictation.local.download == null);
        try testing.expectEqualStrings(voice_draft, h.a.composer.text());
        try testing.expectEqual(field, h.t.ctx.focus);
        h.t.typeText(".");
        try testing.expectEqualStrings(voice_draft ++ ".", h.a.composer.text());
        dictate.toggle(&h.a);
        h.t.settle(0.2);
        try testing.expect(h.t.hasText(voice_title));
    }
}

test "voice guidance: a refused download replaces the offer with the reason" {
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("DO_NOT_TRACK", "1");
    var h: Harness = undefined;
    try voiceSetup(&h, false);
    defer h.deinit();
    h.a.env = &env;
    dictate.toggle(&h.a);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText(voice_title));
    try h.t.clickText("Download (2.4 GB)");
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Speech model downloads are off because DO_NOT_TRACK is on."));
    try testing.expect(!h.t.hasText(voice_title) and !h.t.containsText("Download ("));
    try testing.expect(h.a.noticeAction() == null and h.a.dictation.local.download == null);
    try testing.expectEqualStrings(voice_draft, h.a.composer.text());
}

test "voice guidance: assistive Download keeps the selected model even on refusal" {
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try env.put("DO_NOT_TRACK", "1");
    var h: Harness = undefined;
    try voiceSetup(&h, true);
    defer h.deinit();
    h.a.env = &env;
    const Provider = @import("dictation_local.zig").Provider;
    for ([_]Provider{ .parakeet, .cohere, .cohere_2b }) |provider| {
        dictate.setProvider(&h.a, provider);
        h.t.settle(0.2);
        const mic = button(&h, "Set up dictation") orelse return error.MissingAccessibleMic;
        h.t.ctx.a11yPress(mic.id);
        h.t.settle(0.2);
        try testing.expect(h.t.hasText(dictate.setupText(&h.a)));
        const action = button(&h, dictate.downloadButtonLabel(&h.a)) orelse return error.MissingDownload;
        h.t.ctx.a11yPress(action.id);
        h.t.settle(0.2);
        try testing.expectEqual(provider, dictate.currentProvider(&h.a));
        try testing.expectEqual(provider, h.a.dictation.local.provider);
        try testing.expectEqualStrings(provider.model().?.id, h.a.dictation.local.model.id);
        try testing.expect(h.t.hasText("Speech model downloads are off because DO_NOT_TRACK is on."));
        try testing.expect(h.a.noticeAction() == null and h.a.dictation.local.download == null);
    }
    try testing.expectEqualStrings(voice_draft, h.a.composer.text());
}

test "voice guidance: mic announces preparation and cannot interrupt global dictation" {
    var h: Harness = undefined;
    try voiceSetup(&h, false);
    defer h.deinit();
    h.a.dictation.global.translation_in_flight = true;
    h.t.settle(0.2);
    const disabled = button(&h, "Set up dictation") orelse return error.MissingAccessibleMic;
    try testing.expect(!disabled.enabled);
    h.t.ctx.a11yPress(disabled.id);
    h.t.settle(0.2);
    try testing.expect(h.a.noticeText() == null);
    h.a.dictation.global.translation_in_flight = false;

    const Phase = @import("dictation_download.zig").Phase;
    for ([_]Phase{ .downloading, .checking, .installing }) |phase| {
        h.a.dictation.local.phase = phase;
        h.t.settle(0.2);
        const caption = dictate.caption(&h.a) orelse return error.MissingProgress;
        const mic = button(&h, caption) orelse return error.MissingAccessibleProgress;
        try testing.expect(mic.role == .button and mic.enabled);
        try testing.expectEqualStrings(caption, tipAt(&h, rectOf(&h, mic)) orelse return error.MissingMicTooltip);
        h.t.ctx.a11yPress(mic.id);
        h.t.settle(0.2);
        try testing.expect(!h.t.hasText(voice_title) and !h.t.containsText("Download ("));
        try testing.expectEqual(phase, h.a.dictation.local.phase);
        try testing.expect(h.a.dictation.local.download == null and h.a.dictation.running == null);
        try testing.expectEqual(dictate.Session.off, h.a.dictation.local.session);
    }
    try testing.expectEqualStrings(voice_draft, h.a.composer.text());
}

test "voice guidance: repeated assistive setup and dismissal preserve empty and multilingual drafts offline" {
    var h: Harness = undefined;
    try voiceSetup(&h, true);
    defer h.deinit();
    h.a.engine.state = .disconnected;
    h.t.resize(600, 560);
    const phrase = "你好, café. ";
    const long: [256][phrase.len]u8 = @splat(phrase.*);
    for ([_][]const u8{ "", "מחר נבדוק את הגרסה", std.mem.asBytes(&long) }) |draft| {
        h.a.composer.set(draft);
        h.t.settle(0.2);
        for (0..2) |_| {
            const mic = button(&h, "Set up dictation") orelse return error.MissingAccessibleMic;
            h.t.ctx.a11yPress(mic.id);
            h.t.settle(0.2);
            try testing.expect(h.t.hasText(voice_title));
            try testing.expect(h.a.dictation.local.download == null and h.a.dictation.running == null);
        }
        const close = button(&h, "Dismiss voice setup") orelse return error.MissingDismiss;
        h.t.ctx.a11yPress(close.id);
        h.t.settle(0.2);
        try testing.expect(h.a.noticeText() == null and h.a.noticeAction() == null);
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        try testing.expectEqualStrings(draft, h.a.composer.text());
    }
}

// ---- Side panels ----

test "control audit: the empty Session pull requests pane has one repository button" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    @import("app_git.zig").open(&h.a, .github);
    h.t.settle(1);
    try testing.expect(h.t.hasText("No session-linked pull requests"));
    try testing.expect(h.t.hasText("Browse repository"));
    try testing.expect(!h.t.hasText("Repository"));
}

test "control audit: the diffs toolbar's discard and fold icons are named" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const panels = @import("app_panels.zig");
    panels.addDiffsTab(&h.a);
    var d: panels.Diff = .{ .arena = .init(testing.allocator), .additions = 1, .deletions = 1 };
    d.files = try @import("diff.zig").parse(d.arena.allocator(),
        \\diff --git a/src/synthetic.rs b/src/synthetic.rs
        \\--- a/src/synthetic.rs
        \\+++ b/src/synthetic.rs
        \\@@ -1,2 +1,2 @@
        \\ fn parse() {
        \\-    old();
        \\+    new();
        \\
    );
    if (h.a.panels.diff) |*old| old.arena.deinit();
    h.a.panels.diff = d;
    h.a.panels.diff_loading = false;
    h.t.settle(1);
    const trash = button(&h, "Discard all changes") orelse return error.MissingDiscardName;
    try testing.expectEqual(@as(usize, 1), iconsUnder(&h, trash.node_index, "trash-bin-minimalistic"));
    try testing.expectEqualStrings("Discard all changes", tipAt(&h, rectOf(&h, trash)) orelse return error.MissingDiscardTooltip);
    const fold = button(&h, "Collapse all files") orelse return error.MissingFoldName;
    try testing.expectEqualStrings("Collapse all files", tipAt(&h, rectOf(&h, fold)) orelse return error.MissingFoldTooltip);
}

test "control audit: a generated visual button with no handler is not drawn as a live button" {
    const clock = @import("visual_luau.zig").TestClock.init();
    defer clock.deinit();
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"vis-inert","role":"assistant","status":"complete","parts":[
        \\ {"id":"v-inert","kind":"visual","title":"Synthetic controls","script":"return function() return ui.row { ui.button { label = \"Inert action\" }, ui.button { label = \"Live action\", onClick = function() end } } end"}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    var inert: ?bool = null;
    var live: ?bool = null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |t| {
            const is_inert = std.mem.eql(u8, t.str, "Inert action");
            if (!is_inert and !std.mem.eql(u8, t.str, "Live action")) continue;
            var at = node.parent;
            while (at != none) : (at = h.t.ctx.nodes.items[at].parent) {
                const box = h.t.ctx.nodes.items[at];
                if (box.style.min_height == 38) {
                    if (is_inert) inert = box.style.control else live = box.style.control;
                    break;
                }
            }
        },
        else => {},
    };
    try testing.expectEqual(@as(?bool, true), live);
    try testing.expectEqual(@as(?bool, false), inert);
}

// ---- Tooltips ----

/// Whether any text is drawn under the node at `root`.
fn textUnder(h: *Harness, root: u32) bool {
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (node.content != .text) continue;
        var at: u32 = @intCast(i);
        while (at != none) : (at = h.t.ctx.nodes.items[at].parent) if (at == root) return true;
    }
    return false;
}

test "control audit: every icon-only button in the title bar and sidebar names itself in a tooltip" {
    for ([_]bool{ false, true }) |dev| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        if (dev) h.a.settings.applyUiMode(.developer);
        h.a.view.sidebar_open = true;
        h.t.settle(1);
        const header_h = @import("panel_chrome.zig").header_height;
        const side = h.a.view.sidebar_width;
        var rects: [64]ui.Rect = undefined;
        var n: usize = 0;
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.hidden or !item.enabled or item.role != .button) continue;
            const r = rectOf(&h, item);
            if (r.w == 0 or r.w > 40 or r.h > 40) continue;
            if (!(r.y < header_h or r.x < side)) continue;
            if (textUnder(&h, item.node_index)) continue;
            // The tab strip's "+" stays bare by design (see the tab strip's
            // "keeps New tab accessible without a bubble").
            if (std.mem.eql(u8, item.label, "New tab")) continue;
            if (n < rects.len) rects[n] = r;
            n += 1;
        }
        try testing.expect(n >= 3);
        for (rects[0..@min(n, rects.len)]) |r| {
            const text = tipAt(&h, r) orelse {
                std.debug.print("no tooltip on the icon button at {d},{d} ({s})\n", .{ r.x, r.y, if (dev) "developer" else "zen" });
                return error.IconButtonWithoutTooltip;
            };
            try testing.expect(text.len > 0);
        }
    }
}
