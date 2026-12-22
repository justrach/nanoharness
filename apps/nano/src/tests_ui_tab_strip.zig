//! Synthetic regressions for the current desktop workspace lane. No engine,
//! account data, builds, private journals or live sessions are involved.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const strip = @import("view_tab_strip.zig");
const chrome = @import("panel_chrome.zig");
const testing = std.testing;

/// Return the writing plane so callers can check the alignment of its tabs.
/// The docked sidebar fill can include the toolbar or start just below it.
pub fn expectDocked(ctx: *const ui.Context, width: f32, top: f32) !ui.Rect {
    var sidebar = false;
    var page: ?ui.Rect = null;
    for (ctx.nodes.items) |node| {
        const r = node.rect;
        if (node.style.background == null or node.style.radius != 0 or node.style.border != null or node.style.shadows.len != 0) continue;
        if (@abs(r.y + r.h - ctx.size.h) > 0.5) continue;
        if (r.x == 0 and @abs(r.w - width) < 0.5 and (r.y == 0 or @abs(r.y - top) < 0.5)) sidebar = true;
        if (@abs(r.x - width) < 0.5 and @abs(r.y - top) < 0.5 and @abs(r.x + r.w - ctx.size.w) < 0.5) page = r;
    }
    if (!sidebar) return error.MissingDockedSidebar;
    return page orelse error.MissingDockedPage;
}

pub const Harness = struct {
    a: App,
    t: ui.Tester,

    pub fn init(h: *Harness, dark: bool) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.device_id = try testing.allocator.dupe(u8, "local");
        try replace(&h.a.devices,
            \\[{"id":"local","name":"Studio"},{"id":"remote","name":"Build box"}]
        );
        try replace(&h.a.spaces,
            \\[{"id":"local-project","deviceId":"local","path":"/synthetic/fieldnotes"},
            \\ {"id":"remote-project","deviceId":"remote","path":"/synthetic/remote-project"}]
        );
        try replace(&h.a.chats,
            \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
            \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false}]
        );
        h.a.openChat("a", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = dark });
        h.t.settle(1);
    }
    pub fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }
    pub fn press(h: *Harness, key: ui.Shortcut) void {
        _ = h.t.shortcut(key);
        h.t.settle(1);
    }
    pub fn revealWorkspaceTabs(h: *Harness) void {
        if (h.a.view.full_screen or !strip.rendering.paneRowShown(&h.a)) return;
        h.t.moveTo((h.t.ctx.size.w + h.a.view.sidebar_width) / 2, 90);
        h.t.moveTo((h.t.ctx.size.w + h.a.view.sidebar_width) / 2, 1);
        // Park inside the title bar, clear of the tabs. Leaving the
        // header entirely now tucks the workspace strip away.
        h.t.moveTo(h.a.view.sidebar_width + 10, 10);
        h.t.settle(1);
    }

    pub fn inWorkspaceStrip(h: *Harness, ix: usize) bool {
        const nodes = h.t.ctx.nodes.items;
        if (!@import("view_tab_strip_render.zig").windowedPeekOpen(&h.a)) return nodes[ix].rect.y < chrome.header_height;
        // The windowed peek is an overlay in the pane-heading band. Its own
        // clip distinguishes its tabs from the pane headings underneath.
        var at: usize = ix;
        while (at != std.math.maxInt(u32)) : (at = nodes[at].parent) {
            const node = nodes[at];
            if (node.style.fixed and node.style.clip and node.style.layer == 3 and node.rect.h == chrome.tab_height and (node.rect.y == chrome.header_height or node.rect.y == chrome.tab_top)) return true;
        }
        return false;
    }

    pub fn topText(h: *Harness, text: []const u8) ?ui.Rect {
        for (h.t.ctx.nodes.items, 0..) |node, ix| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, text) and h.inWorkspaceStrip(ix) and node.rect.x >= h.a.view.sidebar_width) return node.rect,
            else => {},
        };
        return null;
    }
    fn captionControl(h: *Harness) !u32 {
        for (h.t.ctx.nodes.items, 0..) |node, i| {
            if (!node.style.control or node.rect.h != 28) continue;
            var child = node.first_child;
            while (child != std.math.maxInt(u32)) : (child = h.t.ctx.nodes.items[child].next) {
                const dot = h.t.ctx.nodes.items[child];
                if (dot.rect.w == 5 and dot.rect.h == 5) return @intCast(i);
            }
        }
        return error.MissingChatCaptionControl;
    }
    fn button(h: *Harness, comptime name: []const u8) !ui.Rect {
        for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
            .image => |im| if (node.rect.y < chrome.header_height and im.source == .encoded and std.mem.eql(u8, im.source.encoded, @import("icons_svg").get(name))) {
                var at: u32 = @intCast(i);
                while (at != std.math.maxInt(u32)) : (at = h.t.ctx.nodes.items[at].parent) {
                    const parent = h.t.ctx.nodes.items[at];
                    if (parent.style.control and parent.rect.w == 24 and parent.rect.h == 24) return parent.rect;
                }
            },
            else => {},
        };
        return error.MissingTitlebarButton;
    }
    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }
};
fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

/// Count only the workspace header. The matching sidebar entry is navigation.
fn workspaceTitleCount(h: *Harness, label: []const u8) usize {
    var count: usize = 0;
    for (h.t.ctx.nodes.items) |n| {
        if (n.content != .text or n.rect.x < h.a.view.sidebar_width or
            n.rect.y >= chrome.header_height + @import("view_chat_header.zig").bar_height) continue;
        if (std.mem.eql(u8, n.content.text.str, label)) count += 1;
    }
    return count;
}

test "single Zen chat places project and title in the top bar when they fit" {
    const native = @import("window_chrome.zig");
    const header = @import("view_chat_header.zig");
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    for ([_]bool{ true, false }) |sidebar_open| {
        h.a.view.sidebar_open = sidebar_open;
        h.t.settle(1);
        const project = h.topText("fieldnotes") orelse return error.MissingTitlebarProject;
        const title = h.topText("Alpha") orelse return error.MissingTitlebarChat;
        const device = h.a.view.strip.device_anchor orelse return error.MissingDeviceAnchor;
        const start = @max(native.leading, h.a.view.sidebar_width);
        try testing.expect(project.x >= start and project.x < start + 90);
        if (sidebar_open) {
            const more = h.a.view.more_anchor orelse return error.MissingMoreAnchor;
            try testing.expect(more.x + more.w + 8 <= project.x);
        }
        try testing.expect(project.x + project.w < title.x);
        try testing.expect(title.x + title.w + 8 <= device.x);
        for ([_]ui.Rect{ project, title }) |r|
            try testing.expectApproxEqAbs(chrome.header_height / 2, r.y + r.h / 2, 3);
        try testing.expectEqual(@as(usize, 1), workspaceTitleCount(&h, "Alpha"));
        try testing.expectEqual(@as(f32, 0), header.height(&h.a));
        const viewport = h.t.ctx.rects.get(h.a.view.jump_box) orelse return error.MissingTranscript;
        try testing.expectApproxEqAbs(h.a.view.chrome.y, viewport.y, 2);
    }

    // The title stays readable under the controls if the utility lane consumes the bar.
    h.a.view.sidebar_open = true;
    h.t.resize(490 + native.trailing, 640);
    h.t.settle(1);
    try testing.expect(h.topText("Alpha") == null);
    try testing.expectEqual(@as(usize, 1), workspaceTitleCount(&h, "Alpha"));
    try testing.expectEqual(header.bar_height, header.height(&h.a));
    const viewport = h.t.ctx.rects.get(h.a.view.jump_box) orelse return error.MissingTranscript;
    try testing.expectApproxEqAbs(h.a.view.chrome.y + header.bar_height, viewport.y, 2);
}

test "single Zen chat shows its title once and keeps device and sidebar controls aligned" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.items.items.len);

    var sidebar_x: ?f32 = null;
    for ([_]bool{ true, false }) |sidebar_open| {
        h.a.view.sidebar_open = sidebar_open;
        h.t.settle(1);
        h.snap(if (sidebar_open) "caption-sidebar-open" else "caption-sidebar-closed");
        try testing.expectEqual(@as(usize, 1), workspaceTitleCount(&h, "Alpha"));
        try testing.expectError(error.MissingChatCaptionControl, h.captionControl());
        const device = h.topText(@import("strip_device.zig").localLabel()) orelse return error.MissingDeviceLabel;
        const sidebar = try h.button("sidebar-minimalistic-left");
        try testing.expect(device.x + device.w < sidebar.x);
        try testing.expectApproxEqAbs(h.t.ctx.size.w - @import("window_chrome.zig").trailing - 10, sidebar.x + sidebar.w, 1);
        try testing.expectApproxEqAbs(@as(f32, 21), sidebar.y + sidebar.h / 2, 0.01);
        if (sidebar_x) |x| try testing.expectApproxEqAbs(x, sidebar.x, 1) else sidebar_x = sidebar.x;
        if (sidebar_open) {
            try testing.expectError(error.MissingTitlebarButton, h.button("list"));
        } else {
            const history = try h.button("list");
            const mode = try h.button("magic-stick-3");
            try testing.expect(history.x < mode.x and mode.x < sidebar.x);
            try testing.expect(history.x >= device.x + device.w);
            try testing.expectApproxEqAbs(@as(f32, 21), history.y + history.h / 2, 0.01);
            try testing.expectApproxEqAbs(@as(f32, 21), mode.y + mode.h / 2, 0.01);
        }
    }
    h.t.resize(520 + @import("window_chrome.zig").trailing, 640);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), workspaceTitleCount(&h, "Alpha"));
    h.a.view.full_screen = true;
    h.t.settle(1);
    h.snap("caption-fullscreen");
    try testing.expectEqual(@as(usize, 1), workspaceTitleCount(&h, "Alpha"));
    try testing.expectEqualStrings("a", h.a.selected.?);
}

test "single Zen chat leaves no orphan tab in settings and restores its draft" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        h.a.composer.set("Keep this draft");
        h.press(.{ .key = ',', .cmd = true });
        try testing.expect(h.a.view.settings_open);
        h.snap(if (dark) "settings-single-dark" else "settings-single-light");
        try testing.expect(h.t.hasText("Back to chats"));
        try testing.expect(h.topText("Alpha") == null);
        try testing.expect(h.a.view.strip.active_tab_anchor == null);
        h.press(.{ .key = ui.Shortcut.escape });
        try testing.expect(!h.a.view.settings_open);
        try testing.expectEqualStrings("a", h.a.selected.?);
        try testing.expectEqualStrings("Keep this draft", h.a.composer.text());
        try testing.expectEqual(@as(usize, 1), workspaceTitleCount(&h, "Alpha"));

        h.a.newWorkspaceSession();
        h.a.openChat("b", "remote-project");
        h.t.settle(1);
        try testing.expect(h.topText("Alpha") != null);
        try testing.expect(h.topText("Beta") != null);
        const alpha = h.topText("Alpha").?;
        h.t.click(alpha.x + 2, alpha.y + alpha.h / 2);
        h.t.settle(1);
        try testing.expectEqualStrings("a", h.a.selected.?);
        try testing.expectEqualStrings("Keep this draft", h.a.composer.text());
    }
}

test "session navigation parity opens archived history outside a blank split pane" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[ {"id":"a","deviceId":"local","title":"Live session","spaceId":"local-project","archived":false},
        \\  {"id":"history","deviceId":"local","title":"Archived session","spaceId":"local-project","archived":true} ]
    );
    h.a.settings.applyUiMode(.developer);
    h.a.splitPane(.horizontal);
    const live = h.a.tabs.active;
    try testing.expect(h.a.selected == null);
    h.a.openChatInTab("history");
    h.t.settle(2);
    h.snap("archive-split");

    try testing.expectEqualStrings("history", h.a.selected.?);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expect(h.a.tabs.active != live);
    try testing.expect(h.a.tabs.layout() == null);
    const history = h.a.tabs.active;
    h.a.showTab(live);
    h.a.openChatInTab("history");
    try testing.expectEqual(history, h.a.tabs.active);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    h.a.closeTab(history);
    try testing.expectEqual(live, h.a.tabs.active);
    const split = h.a.tabs.layout() orelse return error.MissingSplit;
    try testing.expectEqual(@as(usize, 2), split.panes.items.len);
    try testing.expectEqualStrings("a", split.panes.items[0].?);
    try testing.expectEqual(@as(usize, 1), split.focus);
    try testing.expect(split.panes.items[1] == null and h.a.selected == null);
}

test "session parity followup restores split picks without replacing either chat prompt" {
    for ([_]bool{ false, true }) |new_workspace| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.newTab();
        h.a.showTab(0);
        if (h.a.new_model) |old| h.a.retireSlice(old);
        h.a.new_model = try h.a.gpa.dupe(u8, "alpha-pick");
        h.a.composer.set("Unsent Alpha prompt");
        h.a.splitOpening(.horizontal, "b");
        if (h.a.new_model) |old| h.a.retireSlice(old);
        h.a.new_model = try h.a.gpa.dupe(u8, "beta-pick");
        h.a.composer.set("Unsent Beta prompt");

        if (new_workspace) h.a.newWorkspaceSession() else h.a.showTab(1);
        if (h.a.new_model) |old| h.a.retireSlice(old);
        h.a.new_model = try h.a.gpa.dupe(u8, "other-workspace-pick");
        h.a.openChatInTab("b");
        try testing.expectEqualStrings("b", h.a.selected.?);
        try testing.expectEqualStrings("Unsent Beta prompt", h.a.composer.text());
        try testing.expectEqualStrings("beta-pick", h.a.new_model orelse "");

        h.a.openChatInTab("a");
        try testing.expectEqualStrings("Unsent Alpha prompt", h.a.composer.text());
        try testing.expectEqualStrings("alpha-pick", h.a.new_model orelse "");
        h.a.openChatInTab("b");
        try testing.expectEqualStrings("Unsent Beta prompt", h.a.composer.text());
        try testing.expectEqualStrings("beta-pick", h.a.new_model orelse "");
        try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    }
}

test "session parity followup clicking the selected session returns input from expanded Host and Files" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.a.settings.setText("sidebarOrganization", "inOneList");
    h.a.settings.setText("sidebarLastActivity", "all");
    h.a.splitOpening(.horizontal, "b");
    h.a.composer.set("Unsent Beta prompt");
    const workspace_count = h.a.tabs.items.items.len;
    for ([_]strip.Panel{ .host, .files }) |cover| {
        h.a.view.strip.focused = cover;
        h.a.view.strip.expanded = cover;
        h.t.settle(2);
        try testing.expect(!@import("app_question.zig").ownsActivePane(&h.a));
        var target: ?ui.Rect = null;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, "Beta") and node.rect.x < h.a.view.sidebar_width) {
                if (target == null or node.rect.y > target.?.y) target = node.rect;
            },
            else => {},
        };
        const row = target orelse return error.MissingSelectedSessionRow;
        h.t.click(row.x + row.w / 2, row.y + row.h / 2);
        h.t.settle(2);

        try testing.expectEqualStrings("b", h.a.selected.?);
        try testing.expect(@import("app_question.zig").ownsActivePane(&h.a));
        try testing.expectEqualStrings("Unsent Beta prompt", h.a.composer.text());
        try testing.expectEqual(workspace_count, h.a.tabs.items.items.len);
        const split = h.a.tabs.layout().?;
        try testing.expectEqual(@as(usize, 1), split.focus);
        try testing.expectEqual(@as(usize, 2), split.panes.items.len);
        try testing.expectEqualStrings("a", split.panes.items[0].?);
    }
}

test "session parity followup opening a live chat leaves an archive-only workspace alone" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[ {"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\  {"id":"archive","deviceId":"local","title":"Older session","spaceId":"local-project","archived":true},
        \\  {"id":"next","deviceId":"local","title":"Newer session","spaceId":"local-project","archived":false} ]
    );
    h.a.openChatInTab("archive");
    const archive = h.a.tabs.active;
    try testing.expect(archive != 0);
    try testing.expect(h.a.tabs.layout() == null);
    // Creating a new workspace can give the old archive view a one-pane
    // layout shell. It is still a standalone archive, not a live group.
    h.a.newWorkspaceSession();
    h.a.closeTab(h.a.tabs.active);
    try testing.expectEqual(archive, h.a.tabs.active);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.panes.items.len);
    h.a.openChatInTab("next");
    try testing.expectEqualStrings("next", h.a.selected.?);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expectEqual(archive, h.a.tabs.find("archive").?.tab);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.find("a").?.tab);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    h.a.showTab(archive);
    try testing.expectEqualStrings("archive", h.a.selected.?);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.groups[0].count());
}

test "session parity followup blank pane reuse only checks attachments owned by its composer" {
    const attachments = @import("app_attachments.zig");
    for ([_]bool{ false, true }) |attached_to_blank| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        if (attached_to_blank) h.a.splitPane(.horizontal);
        try attachments.stage(&h.a, "synthetic.txt", "Synthetic attachment");
        if (!attached_to_blank) h.a.splitPane(.horizontal);
        try testing.expect(h.a.selected == null);
        const workspace = h.a.tabs.active;
        h.a.openChatInTab("b");
        try testing.expectEqualStrings("b", h.a.selected.?);
        if (attached_to_blank) {
            try testing.expect(h.a.tabs.active != workspace);
            h.a.showTab(workspace);
            try testing.expect(h.a.selected == null);
        } else {
            try testing.expectEqual(workspace, h.a.tabs.active);
            try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
            h.a.openChatInTab("a");
        }
        try testing.expectEqual(@as(usize, 1), attachments.count(&h.a));
    }
}

test "session parity followup two blank split panes keep their own attachments" {
    const attachments = @import("app_attachments.zig");
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.a.newWorkspaceSession();
    const workspace = h.a.tabs.active;
    try attachments.stage(&h.a, "synthetic.txt", "Synthetic attachment");
    h.a.splitPane(.horizontal);
    try testing.expect(h.a.selected == null);
    const attachments_on_right = attachments.count(&h.a);
    h.a.openChatInTab("b");
    h.t.settle(2);
    h.snap("blank-split-attachment");

    try testing.expectEqual(@as(usize, 0), attachments_on_right);
    try testing.expectEqual(workspace, h.a.tabs.active);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
    try testing.expectEqual(@as(usize, 0), attachments.count(&h.a));
    h.a.focusPane(0);
    try testing.expect(h.a.selected == null);
    try testing.expectEqual(@as(usize, 1), attachments.count(&h.a));
}

test "question tab attention remains visible with hidden sidebar without selecting the question chat" {
    for (0..3) |mode| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.view.sidebar_open = false;
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"reset":[{"id":"synthetic-ask","role":"assistant","parts":[{"kind":"input","requestId":"synthetic-question","resolved":false,"questions":[{"id":"choice","header":"Plan","question":"Choose a synthetic plan","options":["Keep it","Simplify it"]}]}]}]}
        , .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        @import("app_question.zig").syncWizard(&h.a);
        if (mode == 1) h.a.newTab();
        if (mode == 2) h.a.splitPane(.horizontal);
        const selected = if (h.a.selected) |id| try testing.allocator.dupe(u8, id) else null;
        defer if (selected) |id| testing.allocator.free(id);
        const view_status = @import("view_status.zig");
        var drawn: std.ArrayList(view_status.Drawn) = .empty;
        defer drawn.deinit(testing.allocator);
        view_status.test_drawn = &drawn;
        defer view_status.test_drawn = null;
        h.t.settle(1);
        var markers: usize = 0;
        for (drawn.items) |d| {
            if (d.surface == .tab and d.state == .needs_you) markers += 1;
        }
        try testing.expect(markers > 0);
        try testing.expectEqual(@as(f32, 0), h.a.view.sidebar_width);
        if (selected) |id| try testing.expectEqualStrings(id, h.a.selected.?) else try testing.expect(h.a.selected == null);
        if (mode != 0) try testing.expect(!h.t.hasText("Cancel question"));
    }
}

test "workspace tab labels do not cover the conversation with hover tooltips" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        for (0..3) |scene| {
            if (scene == 1) h.a.openChatInTab("b");
            if (scene == 2) @import("app_git.zig").open(&h.a, .github);
            h.t.settle(0.2);
            const title = h.topText(if (scene == 2) "GitHub" else "Alpha") orelse return error.MissingTabTitle;
            h.t.moveTo(title.x + title.w / 2, title.y + title.h / 2);
            h.t.advance(0.8);
            if (std.c.getenv("NANO_TAB_HOVER_SNAP_DIR")) |path| {
                var buf: [1024]u8 = undefined;
                try h.t.screenshot(try std.fmt.bufPrint(&buf, "{s}/tab-{s}-{d}.png", .{ std.mem.span(path), if (dark) "dark" else "light", scene }));
            }
            try testing.expect(h.t.tooltipText() == null);
        }
    }
}

test "workspace chrome hides the unused side panel control and keeps New tab accessible without a bubble" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.view.sidebar_open = false;
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    h.revealWorkspaceTabs();

    var plus: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        const r = h.t.ctx.rects.get(item.id) orelse continue;
        if (r.y < chrome.header_height or h.inWorkspaceStrip(item.node_index)) {
            try testing.expect(!std.mem.eql(u8, item.label, "Toggle side panel"));
        }
        if (std.mem.eql(u8, item.label, "New tab") and h.inWorkspaceStrip(item.node_index)) plus = r;
    }
    const rect = plus orelse return error.MissingNewTabButton;
    h.t.moveTo(rect.x + rect.w / 2, rect.y + rect.h / 2);
    h.t.advance(0.8);
    try testing.expect(h.t.tooltipText() == null);

    h.a.focusPane(0);
    h.t.settle(1);
    h.press(.{ .key = 'r', .cmd = true });
    try testing.expect(h.a.panels.host_open);
    for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, "Toggle side panel")) return;
    }
    return error.MissingSidePanelToggle;
}

test "saved GPUI tabs reopen in order with their active chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.apply(
        \\{"openTabs":["b","missing","a"],"lastChatId":"a","syntheticKeep":17}
    );
    h.a.tabs.setCurrent(null);
    h.a.select(null, null);
    h.a.tabs_ready = false;
    h.a.restoreTabs();
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqualStrings("b", h.a.tabs.items.items[0].?);
    try testing.expectEqualStrings("a", h.a.tabs.items.items[1].?);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.active);
    try testing.expectEqualStrings("a", h.a.selected.?);
    // Publishing mirrors GPUI's keys without replacing unrelated settings.
    h.a.rememberTabs();
    try testing.expectEqual(@as(usize, 2), h.a.settings.open_tabs.items.len);
    try testing.expectEqualStrings("b", h.a.settings.open_tabs.items[0]);
    try testing.expectEqualStrings("a", h.a.settings.open_tabs.items[1]);
    try testing.expectEqualStrings("a", h.a.settings.text("lastChatId").?);
}

test "a legacy saved active chat reopens when openTabs has no rows" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.apply(
        \\{"lastChatId":"b"}
    );
    h.a.tabs.setCurrent(null);
    h.a.select(null, null);
    h.a.tabs_ready = false;
    h.a.restoreTabs();
    try testing.expectEqual(@as(usize, 1), h.a.tabs.items.items.len);
    try testing.expectEqualStrings("b", h.a.tabs.current().?);
    try testing.expectEqualStrings("b", h.a.selected.?);
}

/// A launch with `saved` tabs, before the first sync: the boot tab alone,
/// focused, its composer empty. `parked`: the saved chat "a" has an unsent
/// prompt of its own from the last run.
fn bootWait(h: *Harness, saved: []const u8, parked: ?[]const u8) void {
    if (parked) |text| {
        h.a.select("a", null);
        h.a.composer.set(text);
    }
    h.a.select(null, null);
    h.a.composer.clear();
    h.a.settings.apply(saved);
    h.a.tabs.setCurrent(null);
    h.a.tabs_ready = false;
    h.t.frame();
    h.t.frame();
}

test "perceived speed: during the saved-tabs wait the composer takes typing over an empty pane" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    bootWait(&h,
        \\{"openTabs":["b","a"],"lastChatId":"a"}
    , null);
    // No greeting or starters flash up for a chat about to reopen...
    try testing.expect(!h.t.containsText("What should Graff do?"));
    // ...but the composer is there from the first frame, and takes typing.
    // (`ctx.frame` counts on at the end of each frame.)
    try testing.expectEqual(h.t.ctx.frame, h.a.view.composer_frame + 1);
    h.t.typeText("typed during the wait");
    h.t.frame();
    try testing.expectEqualStrings("typed during the wait", h.a.composer.text());
}

test "perceived speed: a boot draft keeps its own focused tab when the saved tabs restore" {
    for ([_]?[]const u8{ null, "parked for a" }) |parked| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        bootWait(&h,
            \\{"openTabs":["b","a"],"lastChatId":"a"}
        , parked);
        h.t.typeText("typed during the wait");
        h.t.frame();
        // The first sync.
        h.a.restoreTabs();
        h.t.frame();
        // Both saved tabs came back, in order, and the draft kept a tab of
        // its own after them, with the focus and the caret.
        try testing.expect(h.a.tabs_ready);
        try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
        try testing.expectEqualStrings("b", h.a.tabs.items.items[0].?);
        try testing.expectEqualStrings("a", h.a.tabs.items.items[1].?);
        try testing.expect(h.a.tabs.items.items[2] == null);
        try testing.expectEqual(@as(usize, 2), h.a.tabs.active);
        try testing.expect(h.a.selected == null);
        try testing.expectEqualStrings("typed during the wait", h.a.composer.text());
        // The saved chat's own prompt is untouched.
        h.a.showTab(1);
        h.t.frame();
        try testing.expectEqualStrings(parked orelse "", h.a.composer.text());
        // And the boot draft is still there to come back to.
        h.a.showTab(2);
        h.t.frame();
        try testing.expectEqualStrings("typed during the wait", h.a.composer.text());
    }
}

test "perceived speed: a restore that never comes gives way to the new-chat screen and keeps the draft" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    bootWait(&h,
        \\{"openTabs":["b"],"lastChatId":"b"}
    , null);
    h.t.typeText("typed before the give-up");
    h.t.advance(@floatCast(@import("view_newchat.zig").boot_hold_s + 0.5));
    h.t.frame();
    try testing.expect(h.t.containsText("What should Graff do?"));
    try testing.expectEqualStrings("typed before the give-up", h.a.composer.text());
    // A sync that does land late still restores, beside the draft.
    h.a.restoreTabs();
    h.t.frame();
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqualStrings("typed before the give-up", h.a.composer.text());
}

test "unified strip: one panel has top folder tabs and a 42px content boundary" {
    for ([_]bool{ true, false }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        const title = h.topText("Alpha") orelse return error.MissingTopTab;
        try testing.expect(title.y >= 5 and title.y + title.h <= 37);
        try testing.expectEqual(@as(f32, 42), h.a.view.chrome.y);
        try testing.expectEqual(@as(f32, 780 - 42), h.a.view.chrome.height);
        try testing.expect(!h.a.view.chrome.strip);
        const computer = h.topText(@import("strip_device.zig").localLabel()) orelse return error.MissingDeviceLabel;
        try testing.expect(computer.x > 1000 - @import("window_chrome.zig").trailing);
        try testing.expect(computer.x + computer.w <= 1200 - @import("window_chrome.zig").trailing);
        _ = try expectDocked(&h.t.ctx, h.a.view.sidebar_width, 42);
    }
}

test "unified strip: split slots own both titles without a second peer header" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    var alpha: ?ui.Rect = null;
    var draft: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| {
            if (node.rect.x < h.a.view.sidebar_width) continue;
            // With the tabs tucked away, these two pane headings own the title bar.
            if (node.rect.y >= h.a.view.chrome.y) continue;
            if (std.mem.eql(u8, tx.str, "Alpha")) {
                try testing.expect(alpha == null);
                try testing.expect(node.rect.y >= chrome.tab_top and node.rect.y + node.rect.h <= chrome.header_height);
                alpha = node.rect;
            }
            if (std.mem.eql(u8, tx.str, "New tab") and node.rect.y >= chrome.tab_top and node.rect.y + node.rect.h <= chrome.header_height) draft = node.rect;
        },
        else => {},
    };
    try testing.expect((draft orelse return error.MissingSecondSlot).x > (alpha orelse return error.MissingFirstSlot).x);
    try testing.expect(h.a.view.chrome.strip);
}

test "unified strip: Cmd T opens a new top-level tab and restores the split draft on close" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.composer.set("A parked synthetic prompt");
    h.press(.{ .key = 't', .cmd = true });
    try testing.expect(!h.a.view.open_chooser.open);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expect(h.a.tabs.layout() == null);
    try testing.expectEqualStrings("", h.a.composer.text());
    h.a.showTab(0);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqualStrings("A parked synthetic prompt", h.a.composer.text());
    h.a.showTab(1);
    h.a.closeFocused();
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqualStrings("a", h.a.tabs.layout().?.panes.items[0].?);
    try testing.expectEqualStrings("A parked synthetic prompt", h.a.composer.text());
}

test "unified strip: a first split preserves other top-level tabs independently" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    h.a.openChat("b", null);
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.groups[0].count());
    h.a.openChat("a", null);
    h.t.settle(1);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
}

test "unified strip: sidebar new session parks an independent workspace without changing panel tabs" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    h.a.composer.set("Left panel draft");
    h.a.splitPane(.horizontal);
    h.a.pickDraftDevice("remote");
    h.a.composer.set("Right panel draft");
    const original = h.a.tabs.active;
    h.a.newWorkspaceSession();
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expect(h.a.tabs.layout() == null);
    try testing.expectEqualStrings("", h.a.composer.text());
    try testing.expectEqualStrings("remote", h.a.draftDevice().?);
    h.a.composer.set("Independent workspace draft");
    const independent = h.a.tabs.active;
    h.a.showTab(original);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.groups[0].count());
    try testing.expectEqualStrings("Right panel draft", h.a.composer.text());
    h.a.focusPane(0);
    try testing.expectEqualStrings("Left panel draft", h.a.composer.text());
    h.a.showTab(independent);
    try testing.expect(h.a.tabs.layout() == null);
    try testing.expectEqualStrings("Independent workspace draft", h.a.composer.text());
}

test "unified strip: expansion keeps all slots and slot shortcuts change the expanded panel" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.press(.{ .key = ui.Shortcut.enter, .cmd = true, .shift = true });
    try testing.expectEqual(@as(usize, 1), h.a.view.strip.expanded.?.chat);
    try testing.expect(h.topText("Alpha") != null and h.topText("New tab") != null);
    h.press(.{ .key = '1', .cmd = true, .alt = true });
    try testing.expectEqual(@as(usize, 0), h.a.view.strip.expanded.?.chat);
    try testing.expectEqualStrings("a", h.a.selected.?);
    h.press(.{ .key = ui.Shortcut.enter, .cmd = true, .shift = true });
    try testing.expect(h.a.view.strip.expanded == null);
}

test "unified strip: parked draft metadata names its own folder and computer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    h.a.select(null, "remote-project");
    h.a.splitPane(.horizontal);
    h.a.select(null, "local-project");
    h.t.settle(1);
    try testing.expectEqualStrings("Build box", strip.deviceLabel(&h.a, strip.device(&h.a, .{ .chat = 0 })));
    try testing.expectEqualStrings("remote-project", strip.folder(&h.a, .{ .chat = 0 }).?.name);
    try testing.expectEqualStrings("fieldnotes", strip.folder(&h.a, .{ .chat = 1 }).?.name);
    strip.queue(&h.a, .{ .folder = .{ .panel = .{ .chat = 1 }, .index = null } });
    h.t.settle(1);
    try testing.expect(h.a.new_no_project);
    try testing.expectEqualStrings("No project", strip.folder(&h.a, .{ .chat = 1 }).?.name);
}

/// The states the sidebar and the tab strip drew for `chat` this frame.
fn drawnFor(drawn: []const @import("view_status.zig").Drawn, surface: @import("view_status.zig").Surface, chat: []const u8) ?@import("session_state.zig").State {
    var found: ?@import("session_state.zig").State = null;
    for (drawn) |*d| if (d.surface == surface and std.mem.eql(u8, d.chat(), chat)) {
        found = d.state;
    };
    return found;
}

test "unified status: a tab and its sidebar row show the same state for every state" {
    const view_status = @import("view_status.zig");
    const State = @import("session_state.zig").State;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false,"lastMessageAt":"2026-11-30T00:00:00Z"},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false}]
    );
    // "a" sits in an inactive tab; "b" is open and settled.
    h.a.openChatInTab("b");
    h.t.settle(1);
    const now = h.a.nowMs();
    // In order, since the session tracker remembers: a settled run first
    // seen proves nothing (unread), then a run that finishes (finished).
    const cases = [_]struct { State, []const []const u8, i64 }{
        .{
            .unread,
            &.{
                \\[{"chatId":"a","status":"idle","lastCompletedTurn":"turn-1","updatedAt":"2026-11-30T00:00:01Z"}]
            },
            0,
        },
        .{
            .finished,
            &.{
                \\[{"chatId":"a","status":"working","lastCompletedTurn":"turn-1","updatedAt":"2026-11-30T00:00:02Z"}]
                ,
                \\[{"chatId":"a","status":"idle","lastCompletedTurn":"turn-2","updatedAt":"2026-11-30T00:00:03Z"}]
            },
            0,
        },
        .{
            .working,
            &.{
                \\[{"chatId":"a","status":"working","lastCompletedTurn":"turn-2"}]
            },
            1_000,
        },
        .{
            .stale,
            &.{
                \\[{"chatId":"a","status":"working","lastCompletedTurn":"turn-2"}]
            },
            90_000,
        },
        .{
            .needs_you,
            &.{
                \\[{"chatId":"a","status":"awaitingInput","lastCompletedTurn":"turn-2"}]
            },
            3_600_000,
        },
        .{
            .failed,
            &.{
                \\[{"chatId":"a","status":"errored","lastCompletedTurn":"turn-2"}]
            },
            1_000,
        },
    };
    for (cases) |case| {
        for (case[1]) |snapshot| try replace(&h.a.sessions, snapshot);
        // A non-zero age restamps the row relative to the real clock.
        if (case[2] > 0) h.a.sessions.items[0].updated_ms = now - case[2];
        var drawn: std.ArrayList(view_status.Drawn) = .empty;
        defer drawn.deinit(testing.allocator);
        view_status.test_drawn = &drawn;
        defer view_status.test_drawn = null;
        h.t.settle(1);
        const row = drawnFor(drawn.items, .sidebar, "a") orelse {
            std.debug.print("no sidebar glyph for {s}\n", .{@tagName(case[0])});
            return error.MissingSidebarState;
        };
        const tab = drawnFor(drawn.items, .tab, "a") orelse {
            std.debug.print("no tab glyph for {s}\n", .{@tagName(case[0])});
            return error.MissingTabState;
        };
        try testing.expectEqual(case[0], row);
        try testing.expectEqual(row, tab);
    }
}

test "queued follow-ups show on the open session's row in Zen and compact rows" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    for ([_]bool{ false, true }) |compact| {
        if (compact) {
            h.a.settings.applyUiMode(.developer);
            h.a.settings.set(.sidebar_compact, true);
        }
        try replace(&h.a.queue,
            \\[{"id":"q1","text":"first synthetic follow-up"},{"id":"q2","text":"second synthetic follow-up"}]
        );
        h.t.settle(1);
        try testing.expect(h.t.hasText("2 queued"));
        try replace(&h.a.queue, "[]");
        h.t.settle(1);
        try testing.expect(!h.t.hasText("2 queued"));
        try testing.expect(!h.t.hasText("0 queued"));
    }
}

/// The open session's title on its sidebar row, and the texts drawn after
/// it on the same line (the queued chip, the time).
const RowTexts = struct { title: []const u8, title_rect: ui.Rect, title_box: ui.Rect, after: [8][]const u8 = undefined, after_len: usize = 0 };

fn sessionRowTexts(h: *Harness, prefix: []const u8) ?RowTexts {
    const nodes = h.t.ctx.nodes.items;
    var found: ?usize = null;
    // The session list is under the open workspaces: the lowest match.
    for (nodes, 0..) |n, i| switch (n.content) {
        .text => |tx| if (n.rect.x < h.a.view.sidebar_width and std.mem.startsWith(u8, tx.str, prefix)) {
            if (found == null or n.rect.y > nodes[found.?].rect.y) found = i;
        },
        else => {},
    };
    const i = found orelse return null;
    const title = nodes[i];
    // The box that clips the title: the room it is given on the row.
    var box = title.rect;
    var at = title.parent;
    while (at != std.math.maxInt(u32)) : (at = nodes[at].parent) {
        if (nodes[at].style.clip) {
            box = nodes[at].rect;
            break;
        }
    }
    var out: RowTexts = .{ .title = title.content.text.str, .title_rect = title.rect, .title_box = box };
    const mid = title.rect.y + title.rect.h / 2;
    for (nodes) |n| switch (n.content) {
        .text => |tx| if (n.rect.x >= box.x + box.w - 1 and n.rect.x < h.a.view.sidebar_width and n.rect.y <= mid and n.rect.y + n.rect.h >= mid and out.after_len < out.after.len) {
            out.after[out.after_len] = tx.str;
            out.after_len += 1;
        },
        else => {},
    };
    return out;
}

test "queued chip: a narrow row keeps its title and steps the chip down, a wide row shows it whole" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Tidy the synthetic field notes","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false}]
    );
    h.a.settings.applyUiMode(.developer);
    h.a.settings.set(.sidebar_compact, true);
    // A chat without an activity timestamp has more room. Include the
    // project and a real age so the narrow case exercises the count chip.
    h.a.settings.set(.sidebar_show_project_icon, true);
    h.a.settings.set(.sidebar_show_updated, true);
    h.a.chats.items[0].last_message_ms = h.a.nowMs() - 18 * 60 * 1000;
    try replace(&h.a.queue,
        \\[{"id":"q1","text":"first synthetic follow-up"},{"id":"q2","text":"second synthetic follow-up"}]
    );
    // The narrowest sidebar: the title keeps its room and is cut with an
    // ellipsis; the chip gives up its words first.
    h.a.settings.setNumber("sidebarWidth", @import("settings.zig").sidebar_min);
    h.t.settle(2);
    const narrow = sessionRowTexts(&h, "Tidy") orelse return error.MissingSessionRow;
    try testing.expect(narrow.title_box.w >= 80);
    // Cut where its box ends, not clipped mid-glyph past the ellipsis.
    try testing.expect(narrow.title_rect.x + narrow.title_rect.w <= narrow.title_box.x + narrow.title_box.w + 0.5);
    // The head may be just one word; navigation titles preserve a short tail.
    try testing.expect(std.mem.endsWith(u8, narrow.title, "… notes"));
    var has_count = false;
    var has_age = false;
    for (narrow.after[0..narrow.after_len]) |s| {
        try testing.expect(!std.mem.eql(u8, s, "2 queued"));
        if (std.mem.eql(u8, s, "2")) has_count = true;
        if (std.mem.eql(u8, s, "18m")) has_age = true;
    }
    try testing.expect(has_count and has_age);
    // Its words stay on the row's tooltip.
    h.t.moveTo(1, 700);
    h.t.advance(0.1);
    h.t.moveTo(narrow.title_box.x + narrow.title_box.w / 2, narrow.title_box.y + narrow.title_box.h / 2);
    h.t.advance(0.8);
    const tip = h.t.tooltipText() orelse return error.MissingRowTooltip;
    try testing.expectEqualStrings("Tidy the synthetic field notes · 2 queued", tip);
    h.t.moveTo(1, 700);
    h.t.advance(0.1);
    // The widest sidebar: the whole title and the whole chip.
    h.a.settings.setNumber("sidebarWidth", @import("settings.zig").sidebar_max);
    h.t.settle(2);
    const wide = sessionRowTexts(&h, "Tidy") orelse return error.MissingSessionRow;
    try testing.expectEqualStrings("Tidy the synthetic field notes", wide.title);
    const chip = for (wide.after[0..wide.after_len]) |s| {
        if (std.mem.eql(u8, s, "2 queued")) break true;
    } else false;
    try testing.expect(chip);
}

test "queued follow-ups: the row's chip counts the queue an optimistic removal shows" {
    const queue = @import("queue.zig");
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.caps.queue = true;
    h.a.caps.actions = true;
    const rows = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"items":[{"id":"q1","text":"first synthetic follow-up"},{"id":"q2","text":"second synthetic follow-up"}]}
    , .{});
    defer rows.deinit();
    try h.a.queue.replace(queue.items(rows.value));
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"RemoveQueuedMessage":{"removed":true}}
    , .{});
    h.t.settle(1);
    try testing.expect(h.t.hasText("2 queued"));
    // Removed on this frame, before the engine answers: the chip follows
    // the tray, and a stale snapshot of the queue doesn't bring it back.
    h.a.queueRemove("q1");
    try testing.expectEqual(@as(?usize, 1), @import("app_queue.zig").queuedFor(&h.a, "a"));
    try h.a.queue.replace(queue.items(rows.value));
    @import("app_optimistic.zig").reconcileQueue(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText("1 queued"));
    try testing.expect(!h.t.hasText("2 queued"));
}

test "unified status: a stop asked for reads Stopping on the row and the tab alike" {
    const view_status = @import("view_status.zig");
    const State = @import("session_state.zig").State;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    // "a" sits in an inactive tab; "b" is open.
    h.a.openChatInTab("b");
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"working"}]
    );
    h.a.sessions.items[0].updated_ms = h.a.nowMs() - 1_000;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{"ok":true}}
    , .{});
    @import("app_optimistic.zig").interruptChat(&h.a, "a");
    try testing.expect(h.a.optimistic.isStopping("a"));
    var drawn: std.ArrayList(view_status.Drawn) = .empty;
    defer drawn.deinit(testing.allocator);
    view_status.test_drawn = &drawn;
    defer view_status.test_drawn = null;
    h.t.settle(1);
    try testing.expectEqual(@as(?State, .stopping), drawnFor(drawn.items, .sidebar, "a"));
    try testing.expectEqual(@as(?State, .stopping), drawnFor(drawn.items, .tab, "a"));
    // Once the run settles the stop has landed: no glyph is left behind.
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"idle"}]
    );
    @import("app_optimistic.zig").reconcileSessions(&h.a);
    try testing.expect(!h.a.optimistic.isStopping("a"));
    drawn.clearRetainingCapacity();
    h.t.settle(1);
    try testing.expect(drawnFor(drawn.items, .sidebar, "a") != State.stopping);
}

test "unified strip: hidden errors take precedence over streaming without stealing focus" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.focusPane(0);
    h.a.addChatTab(false);
    h.a.openChat("b", null);
    // The failure is unseen: a seen one no longer asks for attention.
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false,"lastMessageAt":"2026-11-30T00:00:00Z"},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false}]
    );
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"errored"},{"chatId":"b","status":"working"}]
    );
    try testing.expectEqual(@import("session_state.zig").State.failed, strip.attention(&h.a, .{ .chat = 0 }).state);
    try testing.expectEqualStrings("b", h.a.selected.?);
    strip.nextAttention(&h.a);
    try testing.expectEqualStrings("a", h.a.selected.?);
}

test "unified strip: panel menus work with keyboard and close without losing the split" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    strip.open(&h.a, .panel, .{ .chat = 1 }, .{ .x = 760, .y = 5, .w = 100, .h = 32 });
    h.t.settle(1);
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(h.a.view.strip.menu == null);
    // New tab from the menu starts in the shared computer/folder sheet.
    try testing.expect(h.a.view.open_chooser.open);
    h.press(.{ .key = ui.Shortcut.enter });
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.groups[1].count());
}

test "closing the only tab moves on to a new chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.set(.archive_on_close_chosen, true);
    h.a.closeTabArchiving(0);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.items.items.len);
    try testing.expect(h.a.selected == null);
    try testing.expect(h.a.tabs.current() == null);
    h.a.composer.set("Keep this draft on repeated close");
    h.a.closeByShortcut();
    h.t.settle(1);
    try testing.expectEqualStrings("Keep this draft on repeated close", h.a.composer.text());
    h.a.closeFocused();
    h.t.settle(1);
    try testing.expectEqualStrings("Keep this draft on repeated close", h.a.composer.text());
}

test "Cmd+Shift+brackets switch flat tabs on the shortcut frame" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.newTab();
    h.a.openChat("b", null);
    h.a.newTab();
    h.a.composer.set("Parked draft");
    h.t.settle(1);

    // Tester.shortcut draws exactly one frame. Never settle between presses:
    // even a single queued frame leaves the old tab visible during rapid cycling.
    const next: ui.Shortcut = .{ .key = ']', .cmd = true, .shift = true };
    const prev: ui.Shortcut = .{ .key = '[', .cmd = true, .shift = true };
    try testing.expect(h.t.shortcut(next));
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expect(h.t.shortcut(next));
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expect(h.t.shortcut(prev));
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expect(h.t.shortcut(prev));
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("Parked draft", h.a.composer.text());
    try testing.expect(h.a.view.strip.pending == null);
}

test "Cmd+Shift+brackets switch grouped tabs on the shortcut frame" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    // Closing the other pane leaves a group in the single-row strip.
    h.a.splitPane(.horizontal);
    h.a.focusPane(0);
    h.a.addChatTab(false);
    h.a.openChat("b", null);
    h.a.focusPane(1);
    h.a.closePanel();
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), strip.rendering.singleSpec(&h.a).group_len);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expect(h.t.shortcut(.{ .key = '[', .cmd = true, .shift = true }));
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expect(h.t.shortcut(.{ .key = ']', .cmd = true, .shift = true }));
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expect(h.a.view.strip.pending == null);
}

test "closing the tab you are on goes back to the one before it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false}]
    );
    h.a.newTab();
    h.a.openChat("b", null);
    h.a.newTab();
    h.a.openChat("c", null);
    // Visit c -> a -> b, then close b: should return to a, not neighbour c.
    h.a.showTab(2);
    h.a.showTab(0);
    h.a.showTab(1);
    h.a.closeTab(1);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    // After a restart (clearShown), closing the active tab falls back to its neighbour.
    h.a.showTab(1);
    h.a.newTab();
    h.a.openChat("b", null);
    // Tabs are now [a, c, b] with b (index 2) active; switch to c (index 1) and clearShown.
    h.a.showTab(1);
    h.a.tabs.clearShown();
    h.a.closeTab(1);
    try testing.expectEqualStrings("b", h.a.selected.?);
}

test "strip slot close button closes a tab and then its panel" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    // Add a second tab in the right pane (pane 1).
    h.a.addChatTab(false);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.groups[1].count());
    for (0..2) |closed| {
        const slot = h.a.view.strip.pane_header_anchor orelse return error.MissingRightSlot;
        try testing.expect(slot.y == chrome.tab_top and slot.y + slot.h <= chrome.header_height);
        h.t.moveTo(slot.x + slot.w / 2, slot.y + slot.h / 2);
        h.t.settle(1);
        var close_rect: ?ui.Rect = null;
        for (h.t.ctx.a11y_items.items) |item| {
            if (!std.mem.eql(u8, item.label, "Close tab")) continue;
            const r = h.t.ctx.rects.get(item.id) orelse continue;
            if (slot.contains(.{ .x = r.x + r.w / 2, .y = r.y + r.h / 2 })) {
                close_rect = r;
                break;
            }
        }
        const r = close_rect orelse return error.MissingSlotCloseButton;
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.t.settle(1);
        // First click closes the active tab; the second removes its pane.
        if (closed == 0) {
            try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
            try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.groups[1].count());
        }
    }
    try testing.expect(h.a.tabs.layout() == null);
    try testing.expectEqualStrings("a", h.a.selected.?);
}

test "Cmd+[ and Cmd+] step single-pane panel tabs and retain loaded transcripts in one pass" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false}]
    );
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic prompt"}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    const entries_ptr = h.a.transcript.entries.items.ptr;
    h.a.openChatInTab("c");
    h.t.settle(1);
    try testing.expectEqualStrings("c", h.a.selected.?);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.groups[0].count());
    _ = h.t.shortcut(.{ .key = '[', .cmd = true });
    try testing.expectEqual(@as(u8, 1), h.t.ctx.stats.passes);
    try testing.expectEqual(@as(usize, 0), h.t.ctx.scroll_moved.count());
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(entries_ptr, h.a.transcript.entries.items.ptr);
    _ = h.t.shortcut(.{ .key = ']', .cmd = true });
    try testing.expectEqual(@as(u8, 1), h.t.ctx.stats.passes);
    try testing.expectEqual(@as(usize, 0), h.t.ctx.scroll_moved.count());
    try testing.expectEqualStrings("c", h.a.selected.?);
    _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
    try testing.expectEqual(@as(u8, 1), h.t.ctx.stats.passes);
}

test "streaming turn with detail lines and mermaid diagram stays visible and updates prompt cache percent" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.openChat("b", "local-project");
    try replace(&h.a.sessions,
        \\[{"chatId":"b","status":"working","startedAt":1700000000000}]
    );
    const apply = struct {
        fn run(t: *@import("transcript.zig").Transcript, s: []const u8) !void {
            var p = try std.json.parseFromSlice(std.json.Value, testing.allocator, s, .{});
            defer p.deinit();
            try t.apply(p.value);
        }
    }.run;
    try apply(&h.a.transcript,
        \\{"reset":[
        \\  {"id":"u1","role":"user","parts":[{"id":"p1","kind":"text","text":"hey there"}]},
        \\  {"id":"a1","role":"assistant","status":"completed","parts":[{"id":"p2","kind":"text","text":"Hey! What can I help you with today?"}]},
        \\  {"id":"u2","role":"user","parts":[{"id":"p3","kind":"text","text":"can you show it as a mermaid diagram"}]},
        \\  {"id":"a2","role":"assistant","status":"streaming","parts":[
        \\    {"id":"r1","kind":"reasoning","text":"Exploring the repository layout and runtime flow before drawing the diagram for the user."},
        \\    {"id":"tc1","kind":"tool_call","tool":"Bash","status":"running","input":"{\"description\":\"Inspect workspace crates and directories across the repository\"}"}
        \\  ]}
        \\],"contextUsage":{"tokens":10000,"window":1000000,"savings":{"handleBytes":0,"compactedTokens":0,"cacheReadTokens":6000}}}
    );
    h.t.settle(2);
    // Detail lines in working-trailer must wrap at pane width, keeping messages visible in the viewport.
    try testing.expect(h.t.hasText("can you show it as a mermaid diagram"));
    const prompt_rect = h.t.findText("can you show it as a mermaid diagram") orelse return error.MissingPrompt;
    try testing.expect(prompt_rect.y >= 0 and prompt_rect.y < 760);
    const cw = @import("context_window.zig");
    try testing.expectEqual(@as(?u64, 60), cw.promptCachePercent(
        h.a.transcript.tokens,
        h.a.transcript.savings,
        h.a.transcript.turn_cache_read_tokens,
        h.a.transcript.turn_input_tokens,
    ));

    // Stream a Mermaid diagram reply and an updated cacheReadTokens delta (14,400 new cached out of 16,000 input = 90%).
    try apply(&h.a.transcript,
        \\{"upsert":[
        \\  {"entry":{"id":"a2","role":"assistant","status":"completed","parts":[
        \\    {"id":"m1","kind":"text","text":"Here is the diagram:\n\n```mermaid\ngraph TD\n  ROOT[\"harness/ (repo root)\"] --> APPS[\"apps/\"]\n  APPS --> NANO[\"nano/ — nanoui desktop\"]\n```"}
        \\  ]}}
        \\],"contextUsage":{"tokens":16000,"window":1000000,"savings":{"handleBytes":0,"compactedTokens":0,"cacheReadTokens":20400}}}
    );
    h.t.settle(2);
    try testing.expect(h.t.hasText("apps/"));
    try testing.expectEqual(@as(?u64, 90), cw.promptCachePercent(
        h.a.transcript.tokens,
        h.a.transcript.savings,
        h.a.transcript.turn_cache_read_tokens,
        h.a.transcript.turn_input_tokens,
    ));
}

/// Exercise the complete tree even when the top strip shows ordinary tabs.
pub fn optInWorkspaceTree(a: *App) void {
    a.settings.setText(@import("motion_rules.zig").MovingPart.open_workspaces_tree.key(), "on");
}

pub fn workspaceTreeBounds(t: *ui.Tester, sidebar_width: f32) !ui.Rect {
    for (t.ctx.nodes.items) |node| {
        if (node.style.scroll and node.style.max_height == 260 and node.rect.x < sidebar_width) return node.rect;
    }
    return error.MissingWorkspaceScroller;
}

test "session hierarchy nests all tabs under the session in sidebar and shows side-by-side tab pills in top strip" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    optInWorkspaceTree(&h.a);
    // Split the first session ("Alpha" | "Beta"), then press Cmd+T to open a brand new canvas ("New tab").
    h.a.splitPane(.horizontal);
    h.a.openChat("b", null);
    h.press(.{ .key = 't', .cmd = true });
    try testing.expect(!h.a.view.open_chooser.open);
    try testing.expect(h.a.tabs.layout() == null);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    // Top strip on the new canvas shows the split session ("Beta" and a "2"
    // pane badge) AND the new tab ("New tab")!
    try testing.expect(h.topText("Beta") != null);
    try testing.expect(h.topText("2") != null);
    try testing.expect(h.topText("2 split panes") == null);
    try testing.expect(h.topText("New tab") != null);
    // Sidebar shows Session 0 with its 2 split panes ("Alpha", "Beta") nested underneath it, plus Session 1 ("New session").
    var side_alpha = false;
    var side_beta = false;
    var side_new = false;
    const bounds = try workspaceTreeBounds(&h.t, h.a.view.sidebar_width);
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (node.rect.x < h.a.view.sidebar_width and node.rect.y >= bounds.y and node.rect.y < bounds.y + bounds.h) {
            if (std.mem.eql(u8, tx.str, "Alpha")) side_alpha = true;
            if (std.mem.eql(u8, tx.str, "Beta")) side_beta = true;
            if (std.mem.eql(u8, tx.str, "New session")) side_new = true;
        },
        else => {},
    };
    try testing.expect(side_alpha and side_beta and side_new);
    // Once the empty workspace becomes an ordinary single-chat workspace for a listed conversation,
    // it must still appear in the open-workspaces list above the project groups.
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false}]
    );
    h.a.openChat("c", "local-project");
    h.t.settle(1);
    const project_group = h.t.findText("fieldnotes") orelse return error.NoProjectGroup;
    var side_gamma_open_ws = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (node.rect.x < h.a.view.sidebar_width and node.rect.y < project_group.y) {
            if (std.mem.eql(u8, tx.str, "Gamma")) side_gamma_open_ws = true;
        },
        else => {},
    };
    try testing.expect(side_gamma_open_ws);
}

test "overflowing titlebar tabs never slice trailing tab title into fragments (#3)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"t0","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"t1","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false},
        \\ {"id":"t2","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false},
        \\ {"id":"t3","deviceId":"local","title":"Delta","spaceId":"local-project","archived":false},
        \\ {"id":"t4","deviceId":"local","title":"Echo","spaceId":"local-project","archived":false},
        \\ {"id":"t5","deviceId":"local","title":"Foxtrot","spaceId":"local-project","archived":false},
        \\ {"id":"t6","deviceId":"local","title":"Grove","spaceId":"local-project","archived":false},
        \\ {"id":"t7","deviceId":"local","title":"Harbor","spaceId":"local-project","archived":false,"branch":"validation"}]
    );
    const ids = [_][]const u8{ "t0", "t1", "t2", "t3", "t4", "t5", "t6", "t7" };
    h.a.openChat(ids[0], "local-project");
    for (ids[1..]) |id| {
        h.a.newTab();
        h.a.openChat(id, "local-project");
    }
    h.a.view.sidebar_open = false;
    h.a.view.sidebar_width = 0;
    h.a.dark = false;
    h.a.updates.graff_kind = .updated;
    const ver = "0.302.74.74";
    @memcpy(h.a.updates.graff_to[0..ver.len], ver);
    h.a.updates.graff_to_len = ver.len;
    for ([_]usize{ 0, 7 }) |sel| {
        h.a.showTab(sel);
        for ([_]f32{ 1200, 1220, 1240 }) |w| {
            h.t.resize(w, 780);
            h.t.settle(1);
            for (h.t.ctx.nodes.items) |node| {
                if (node.content != .text) continue;
                if (node.rect.y > 40) continue;
                const str = node.content.text.str;
                const is_title = for ([_][]const u8{ "Alpha", "Beta", "Gamma", "Delta", "Echo", "Foxtrot", "Grove", "Harbor" }) |name| {
                    if (std.mem.eql(u8, str, name)) break true;
                } else false;
                if (!is_title) continue;
                var left = node.rect.x;
                var right = node.rect.x + node.rect.w;
                var p = node.parent;
                while (p < h.t.ctx.nodes.items.len) {
                    const anc = h.t.ctx.node(p);
                    if (anc.style.clip) {
                        left = @max(left, anc.rect.x);
                        right = @min(right, anc.rect.x + anc.rect.w);
                    }
                    if (anc.parent == p) break;
                    p = anc.parent;
                }
                const visible = @max(0, right - left);
                try testing.expect(visible == 0 or visible + 0.5 >= node.rect.w);
            }
            const tab_names = [_][]const u8{ "Alpha", "Beta", "Gamma", "Delta", "Echo", "Foxtrot", "Grove", "Harbor" };
            const want = tab_names[sel];
            try testing.expect(h.topText(want) != null);
        }
    }
}

test "github tab identity inactive cap differs from selected cap in compact layout (#4)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.dark = false;
    h.t.resize(750, 850);
    const gh = @import("app_github_repository.zig");
    @import("app_git.zig").open(&h.a, .github);
    h.t.settle(1);
    try testing.expect(gh.surface(&h.a));
    const slotBg = struct {
        fn find(ctx: *ui.Context, label: []const u8) ?ui.Color {
            for (ctx.nodes.items) |node| {
                if (node.content == .text and std.mem.indexOf(u8, node.content.text.str, label) != null and node.rect.y < 42) {
                    var p = node.parent;
                    while (p < ctx.nodes.items.len) {
                        const anc = ctx.node(p);
                        if (anc.style.background != null and anc.rect.h >= 24 and anc.rect.y < 42) return anc.style.background;
                        if (anc.parent == p) break;
                        p = anc.parent;
                    }
                }
            }
            return null;
        }
    }.find;
    const active_bg = slotBg(&h.t.ctx, "GitHub") orelse return error.MissingActiveGitHubTab;
    h.a.view.strip.focused = .{ .chat = 0 };
    h.t.settle(1);
    const inactive_bg = slotBg(&h.t.ctx, "GitHub") orelse return error.MissingInactiveGitHubTab;
    try testing.expect(!std.meta.eql(active_bg, inactive_bg));
}

test "overflow tab window keeps selected tab background aligned with displayed active tab (#36)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.dark = false;
    try replace(&h.a.chats,
        \\[{"id":"t0","deviceId":"local","title":"Cedar Notes","spaceId":"local-project","archived":false},
        \\ {"id":"t1","deviceId":"local","title":"Maple Draft","spaceId":"local-project","archived":false},
        \\ {"id":"t2","deviceId":"local","title":"Birch Plan","spaceId":"local-project","archived":false},
        \\ {"id":"t3","deviceId":"local","title":"Alder Audit","spaceId":"local-project","archived":false},
        \\ {"id":"t4","deviceId":"local","title":"Pine Spec","spaceId":"local-project","archived":false}]
    );

    const checkAlignment = struct {
        fn run(h_ptr: *Harness) !void {
            h_ptr.a.view.strip.active_tab_anchor = null;
            h_ptr.t.frame();
            h_ptr.t.frame();
            const tab = h_ptr.a.view.strip.active_tab_anchor orelse return error.MissingActiveTabAnchor;
            const sel = @import("view_tab_strip_render.zig").selectedBounds(&h_ptr.a) orelse return error.MissingSelectedBounds;
            const body_x = h_ptr.a.view.sidebar_width + h_ptr.a.view.chrome.leading;
            try testing.expectApproxEqAbs(tab.x, body_x + sel.left, 0.5);
            try testing.expectApproxEqAbs(tab.x + tab.w, body_x + sel.right, 0.5);
        }
    }.run;

    // 1. #36 reproduction: 2 tabs in a genuinely overflowing single-slot Developer-mode lane showing "+1".
    h.a.openChat("t0", "local-project");
    h.a.newTab();
    h.a.openChat("t1", "local-project");
    h.a.view.sidebar_open = true;
    h.a.view.sidebar_width = h.a.settings.sidebarWidth();
    h.a.showTab(1);
    h.t.resize(580 + @import("window_chrome.zig").trailing, 520);
    h.t.settle(2);
    if (std.c.getenv("NANO_TAB_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}/overflow-tab-cap-light.png", .{std.mem.span(dir)})) |path| {
            h.t.screenshot(path) catch {};
        } else |_| {}
    }
    try testing.expect(h.topText("+1") != null);
    try checkAlignment(&h);

    // Switch back to first tab in the same narrow single-slot lane.
    h.a.showTab(0);
    h.t.settle(2);
    try checkAlignment(&h);

    // 2. Ultra-narrow single-slot lane where slot_w shrinks below 112pt, with trailing update pill.
    h.a.updates.graff_kind = .updated;
    const ver = "0.302.74.75";
    @memcpy(h.a.updates.graff_to[0..ver.len], ver);
    h.a.updates.graff_to_len = ver.len;
    h.a.showTab(1);
    h.t.resize(560, 520);
    h.t.settle(2);
    try checkAlignment(&h);

    // 3. Multi-tab overflow (5 tabs) across first, middle, and last selection, sidebar closed and open.
    for ([_][]const u8{ "t2", "t3", "t4" }) |id| {
        h.a.newTab();
        h.a.openChat(id, "local-project");
    }
    for ([_]bool{ false, true }) |sidebar_open| {
        h.a.view.sidebar_open = sidebar_open;
        h.a.view.sidebar_width = if (sidebar_open) h.a.settings.sidebarWidth() else 0;
        for ([_]f32{ 760, 920 }) |w| {
            h.t.resize(w, 520);
            for ([_]usize{ 0, 2, 4 }) |sel_ix| {
                h.a.showTab(sel_ix);
                h.t.settle(2);
                try checkAlignment(&h);
            }
        }
    }
}

test "singleWindow pure layout matches visible slot for first, last, and narrow single-slot tabs (#36)" {
    const render = @import("view_tab_strip_render.zig");
    // 350pt lane with 2 tabs fits both at 160pt without false "+1" overflow.
    const fit2 = render.singleWindow(350, 2, 1, 27);
    try testing.expectEqual(@as(usize, 0), fit2.hidden_count);
    try testing.expectApproxEqAbs(@as(f32, 160), fit2.slot_w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 163), fit2.selected_left, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 323), fit2.selected_right, 0.01);

    // 930pt lane with 7 tabs fits all 7 at 126pt without false "+1" overflow; 8 tabs overflows to 7 at 121pt + "+1".
    const fit7 = render.singleWindow(930, 7, 3, 27);
    try testing.expectEqual(@as(usize, 0), fit7.hidden_count);
    try testing.expectApproxEqAbs(@as(f32, 126), fit7.slot_w, 0.01);
    const over8 = render.singleWindow(930, 8, 3, 27);
    try testing.expectEqual(@as(usize, 1), over8.hidden_count);
    try testing.expectEqual(@as(usize, 7), over8.win_end - over8.win_start);
    try testing.expectApproxEqAbs(@as(f32, 121), over8.slot_w, 0.01);

    // Genuine single-slot overflow (#36): 240pt lane, 2 tabs, add_room=27 -> visible_count=1, slot_w=176.
    const w0 = render.singleWindow(240, 2, 0, 27);
    const w1 = render.singleWindow(240, 2, 1, 27);
    try testing.expectEqual(@as(usize, 0), w0.win_start);
    try testing.expectEqual(@as(usize, 1), w0.win_end);
    try testing.expectEqual(@as(usize, 1), w0.hidden_count);
    try testing.expectApproxEqAbs(@as(f32, 0), w0.selected_left, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 176), w0.selected_right, 0.01);

    try testing.expectEqual(@as(usize, 1), w1.win_start);
    try testing.expectEqual(@as(usize, 2), w1.win_end);
    try testing.expectEqual(@as(usize, 1), w1.hidden_count);
    try testing.expectApproxEqAbs(@as(f32, 0), w1.selected_left, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 176), w1.selected_right, 0.01);

    // Narrow single-slot lane where slot_w shrinks below 112pt.
    const narrow = render.singleWindow(154, 2, 1, 27);
    try testing.expectEqual(@as(usize, 1), narrow.win_start);
    try testing.expectEqual(@as(usize, 2), narrow.win_end);
    try testing.expectApproxEqAbs(@as(f32, 90), narrow.slot_w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0), narrow.selected_left, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 90), narrow.selected_right, 0.01);
}

test "compact top tabs cap a roomy run while keeping all tabs visible and aligned" {
    const render = @import("view_tab_strip_render.zig");
    const room: f32 = 27;
    const gap: f32 = @floatFromInt(@import("top_bar_rules.zig").tab_gap);
    const normal = render.singleWindow(720, 2, 0, room);
    const wide = render.singleWindow(1320, 2, 1, room);
    for ([_]render.TabWindow{ normal, wide }) |win| {
        try testing.expectEqual(@as(usize, 0), win.win_start);
        try testing.expectEqual(@as(usize, 2), win.win_end);
        try testing.expectEqual(@as(usize, 0), win.hidden_count);
        // Leave the existing 160 pt two-slot fit alone, while keeping the
        // generous layout tighter than the old 240 pt slots.
        try testing.expect(win.slot_w >= 160 and win.slot_w <= 200);
    }
    try testing.expectEqual(normal.slot_w, wide.slot_w);
    try testing.expectEqual(normal.slot_w, normal.selected_right);
    try testing.expectEqual(wide.slot_w + gap, wide.selected_left);
    try testing.expectEqual(2 * wide.slot_w + gap, wide.selected_right);
}

test "switching into a workspace with local panel tabs keeps all global workspaces reachable (#47)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/p1"},
        \\ {"id":"p2","deviceId":"local","path":"/synthetic/p2"},
        \\ {"id":"p3","deviceId":"local","path":"/synthetic/p3"},
        \\ {"id":"p4","deviceId":"local","path":"/synthetic/p4"}]
    );
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"p1","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"p2","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"p3","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Delta","spaceId":"p4","archived":false},
        \\ {"id":"e","deviceId":"local","title":"Epsilon","spaceId":"p3","archived":false}]
    );
    h.a.settings.setText("sidebarOrganization", "inOneList");
    h.a.settings.setText("sidebarLastActivity", "all");
    h.a.openChat("a", "p1");
    h.a.newWorkspaceSession();
    h.a.openChat("b", "p2");
    h.a.newWorkspaceSession();
    h.a.openChat("c", "p3");
    try h.a.tabs.isolateWorkspace();
    h.a.addChatTab(true);
    h.a.tabs.setCurrent("e");
    h.a.select("e", "p3");
    h.a.newWorkspaceSession();
    h.a.openChat("d", "p4");
    h.a.showTab(0);
    h.t.settle(1);

    try testing.expectEqual(@as(usize, 4), h.a.tabs.items.items.len);
    const ids = @import("view_sidebar.zig").visibleSessionIds(&h.t.ctx, &h.a);
    try testing.expectEqualStrings("c", ids[2]);

    // Cmd-3 navigates to Gamma (workspace 2, which has 2 local panel tabs [Gamma, Epsilon]).
    h.press((ui.Shortcut{ .key = '3', .cmd = true }).native());
    const missing_other = h.topText("Alpha") == null or h.topText("Beta") == null;
    if (missing_other) h.snap("tab-47-switch-before") else h.snap("tab-47-switch-after");

    try testing.expectEqualStrings("c", h.a.selected.?);
    try testing.expectEqual(@as(usize, 4), h.a.tabs.items.items.len);
    try testing.expect(h.topText("Alpha") != null);
    try testing.expect(h.topText("Beta") != null);
    try testing.expect(h.topText("Gamma") != null);
    try testing.expect(h.topText("Epsilon") != null);

    // Widening displays all five workspace + local panel tabs without overflow.
    const caption_trailing = @import("window_chrome.zig").trailing;
    h.t.resize(1800 + caption_trailing, 780);
    h.t.settle(1);
    try testing.expect(h.topText("Delta") != null);

    // Reverse transition: click Alpha in the top bar.
    const alpha = h.topText("Alpha").?;
    h.t.click(alpha.x + alpha.w / 2, alpha.y + alpha.h / 2);
    h.t.settle(1);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);

    // Pointer click back to Gamma keeps all workspaces reachable in narrow overflow too.
    const gamma = h.topText("Gamma").?;
    h.t.click(gamma.x + gamma.w / 2, gamma.y + gamma.h / 2);
    h.t.settle(1);
    h.t.resize(520 + caption_trailing, 640);
    h.t.settle(1);
    const tab = h.a.view.strip.active_tab_anchor orelse return error.MissingActiveTabAnchor;
    const sel = @import("view_tab_strip_render.zig").selectedBounds(&h.a) orelse return error.MissingSelectedBounds;
    const body_x = h.a.view.sidebar_width + h.a.view.chrome.leading;
    try testing.expectApproxEqAbs(tab.x, body_x + sel.left, 0.5);
    try testing.expectApproxEqAbs(tab.x + tab.w, body_x + sel.right, 0.5);
    var overflow: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (tx.str.len >= 2 and tx.str[0] == '+' and node.rect.y < chrome.header_height and node.rect.x >= h.a.view.sidebar_width) {
            overflow = node.rect;
        },
        else => {},
    };
    const more = overflow orelse return error.MissingOverflowPill;
    h.t.click(more.x + more.w / 2, more.y + more.h / 2);
    h.t.settle(1);
    try testing.expectEqual(strip.Menu.history, h.a.view.strip.menu.?);
    try testing.expect(h.t.hasText("Alpha"));
    try testing.expect(h.t.hasText("Beta"));
    try testing.expect(h.t.hasText("Delta"));
}

test "Cmd-3 and openChatInTab keep projectless conversations independent and never hide other workspaces (#47)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/p1"},
        \\ {"id":"p2","deviceId":"local","path":"/synthetic/p2"},
        \\ {"id":"p3","deviceId":"local","path":"/synthetic/p3"}]
    );
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"p1","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"p2","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Delta","spaceId":"p1","archived":false},
        \\ {"id":"e","deviceId":"local","title":"Epsilon","archived":false},
        \\ {"id":"f","deviceId":"local","title":"Zeta","spaceId":"p3","archived":false}]
    );
    h.a.settings.setText("sidebarOrganization", "inOneList");
    h.a.settings.setText("sidebarLastActivity", "all");
    h.a.openChat("a", "p1");
    h.a.newWorkspaceSession();
    h.a.openChat("b", "p2");
    h.a.newWorkspaceSession();
    h.a.openChat("e", null);
    h.a.newWorkspaceSession();
    h.a.openChat("f", "p3");
    h.a.showTab(2); // Active unsplit projectless workspace (Epsilon)
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 4), h.a.tabs.items.items.len);

    // Cmd-3 targets unopened projectless Gamma: must open an independent workspace, not group with Epsilon.
    h.press((ui.Shortcut{ .key = '3', .cmd = true }).native());
    if (h.a.tabs.items.items.len == 4) h.snap("tab-47-group-before") else h.snap("tab-47-group-after");
    try testing.expectEqualStrings("c", h.a.selected.?);
    try testing.expectEqual(@as(usize, 5), h.a.tabs.items.items.len);
    if (h.a.tabs.layout()) |s| {
        try testing.expectEqual(@as(usize, 1), s.panes.items.len);
        try testing.expectEqual(@as(usize, 1), s.groups[0].count());
    }
    try testing.expect(h.topText("Beta") != null);
    try testing.expect(h.topText("Epsilon") != null);
    try testing.expect(h.topText("Zeta") != null);

    // Unopened same-project Delta (p1) reuses p1's workspace while keeping all other workspaces visible.
    h.t.resize(1920 + @import("window_chrome.zig").trailing, 780);
    h.t.settle(1);
    h.a.showTab(3);
    h.t.settle(1);
    h.a.openChatInTab("d");
    h.t.settle(1);
    try testing.expectEqualStrings("d", h.a.selected.?);
    try testing.expectEqual(@as(usize, 5), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.groups[0].count());
    try testing.expect(h.topText("Alpha") != null);
    try testing.expect(h.topText("Delta") != null);
    try testing.expect(h.topText("Beta") != null);
    try testing.expect(h.topText("Epsilon") != null);
    try testing.expect(h.topText("Zeta") != null);
    try testing.expect(h.topText("Gamma") != null);

    // Already-open independent workspace Beta via Cmd-2 switches without adding or grouping.
    h.press((ui.Shortcut{ .key = '2', .cmd = true }).native());
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expectEqual(@as(usize, 5), h.a.tabs.items.items.len);
}

test "narrow split-pane slot chips never render bare ellipses or clip chevrons" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/fieldnotes"},
        \\ {"id":"p2","deviceId":"local","path":"/synthetic/workshop"},
        \\ {"id":"p3","deviceId":"local","path":"/synthetic/sandbox"},
        \\ {"id":"p4","deviceId":"local","path":"/synthetic/archive"}]
    );
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Cedar Notes","spaceId":"p1","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Maple Draft","spaceId":"p2","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Birch Plan","spaceId":"p3","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Alder Audit","spaceId":"p4","archived":false}]
    );
    // Open 6 horizontal split panes with a collapsed sidebar.
    h.a.openChat("a", "p1");
    h.a.splitPane(.horizontal);
    h.a.select(null, "p1");
    h.a.splitPane(.horizontal);
    h.a.openChat("b", "p2");
    h.a.splitPane(.horizontal);
    h.a.select(null, "p1");
    h.a.splitPane(.horizontal);
    h.a.openChat("d", "p4");
    h.a.splitPane(.horizontal);
    h.a.openChat("c", "p3");
    h.a.focusPane(1);
    h.a.view.sidebar_open = false;
    h.a.view.sidebar_width = 0;

    // Check across narrow panes, with the tab row below the window controls.
    const caption_trailing = @import("window_chrome.zig").trailing;
    for ([_]f32{ 720, 840, 900 }) |win_w| {
        h.t.resize(win_w + caption_trailing, 620);
        h.t.settle(2);

        // Hover the first slot (reproducing hovered + unhovered narrow slots side by side).
        const first_title = for (h.t.ctx.nodes.items) |node| {
            if (node.content == .text and node.rect.y < h.a.view.chrome.y and std.mem.startsWith(u8, node.content.text.str, "Cedar")) break node.rect;
        } else null;
        if (first_title) |r| {
            h.t.moveTo(r.x + 8, r.y + 4);
            h.t.settle(1);
        }
        if (win_w == 840) h.snap("narrow-slot-chips-105pt");
        if (win_w == 900) h.snap("narrow-slot-chips");

        // 1. No top-strip chip may render a bare "…" placeholder label.
        for (h.t.ctx.nodes.items) |node| {
            if (node.content == .text and node.rect.y < h.a.view.chrome.y and node.rect.y >= 18) {
                try testing.expect(!std.mem.eql(u8, node.content.text.str, "…"));
            }
        }

        // 2. Every child inside a clipped 14px chip row (icon, text, chevron) must fit inside its chip box.
        for (h.t.ctx.nodes.items) |node| {
            if (node.rect.y >= h.a.view.chrome.y) continue;
            if (node.parent >= h.t.ctx.nodes.items.len) continue;
            const parent = h.t.ctx.node(node.parent);
            if (!parent.style.clip or @abs(parent.rect.h - 14) > 0.5) continue;
            if (@abs(parent.style.radius - 3) > 0.5) continue;
            try testing.expect(node.rect.x >= parent.rect.x - 0.5);
            try testing.expect(node.rect.x + node.rect.w <= parent.rect.x + parent.rect.w + 0.5);
        }
    }

    // 3. Moving onto an active narrow slot's folder chip and clicking opens `.folder`,
    //    and clicking the compact computer glyph beside it switches directly to `.device`.
    //    Interior pane 3 at 900pt stays un-squeezed by edge controls on both macOS and Windows.
    h.a.focusPane(3);
    h.t.resize(900 + caption_trailing, 620);
    h.t.settle(2);
    const initial_folder = h.a.view.strip.active_folder_anchor orelse return error.MissingActiveFolderAnchor;
    h.t.moveTo(initial_folder.x + 6, initial_folder.y + initial_folder.h / 2);
    h.t.settle(1);
    const hovered_folder = h.a.view.strip.active_folder_anchor orelse return error.MissingHoveredFolderAnchor;
    h.t.click(hovered_folder.x + hovered_folder.w / 2, hovered_folder.y + hovered_folder.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(?strip.Menu, .folder), h.a.view.strip.menu);
    h.snap("narrow-slot-chips-folder-open");

    // The computer chip ends 6pt to the left of the folder chip.
    const dev_x = hovered_folder.x - 6 - 8;
    h.t.click(dev_x, hovered_folder.y + hovered_folder.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(?strip.Menu, .device), h.a.view.strip.menu);
}

test "zen top tab bar avoids false overflow, keeps single-line split badges, and never hard-clips titles" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/fieldnotes"}]
    );
    try replace(&h.a.chats,
        \\[{"id":"c1","deviceId":"local","title":"Cedar Integration Suite","spaceId":"p1","archived":false},
        \\ {"id":"c2","deviceId":"local","title":"Standard Harbor Layout","spaceId":"p1","archived":false},
        \\ {"id":"c3","deviceId":"local","title":"Willow Review Notes","spaceId":"p1","archived":false},
        \\ {"id":"c4","deviceId":"local","title":"Birch Kernel Proofs","spaceId":"p1","archived":false},
        \\ {"id":"c5","deviceId":"local","title":"Alder Storage Spec","spaceId":"p1","archived":false}]
    );
    // Build 7 workspaces matching the reported Zen bar: 5 chats/drafts + a 6-pane split workspace + 7th tab.
    h.a.openChat("c1", "p1");
    h.a.newWorkspaceSession();
    h.a.newWorkspaceSession();
    h.a.openChat("c2", "p1");
    h.a.newWorkspaceSession();
    h.a.openChat("c3", "p1");
    h.a.newWorkspaceSession();
    h.a.newWorkspaceSession();
    h.a.openChat("c4", "p1");
    // Six panes need a window that holds six at the minimum pane width; the
    // split then survives the narrower window below.
    h.t.resize(1700, 620);
    h.t.settle(1);
    for (0..5) |_| h.a.splitPane(.horizontal);
    try testing.expectEqual(@as(usize, 6), h.a.tabs.layout().?.panes.items.len);
    h.a.newWorkspaceSession();
    h.a.openChat("c5", "p1");
    h.a.showTab(3); // Active single-chat tab ("Willow Review Notes")
    h.a.view.sidebar_open = false;
    h.a.view.sidebar_width = 0;
    h.t.resize(1240 + @import("window_chrome.zig").trailing, 620);
    h.t.settle(2);
    h.snap("zen-tab-bar");

    // 1. All 7 tabs fit in ~930pt without a false "+1" overflow pill.
    try testing.expect(h.topText("+1") == null);

    // 2. Every visible tab title text node must fit inside its clipped parent column (no hard-clipped ".").
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .text or node.rect.y >= chrome.header_height) continue;
        if (node.parent >= h.t.ctx.nodes.items.len) continue;
        const parent = h.t.ctx.node(node.parent);
        if (!parent.style.clip) continue;
        try testing.expect(node.rect.x + node.rect.w <= parent.rect.x + parent.rect.w + 1.0);
    }

    // 3. Split-pane workspace tab in Zen mode stays single-line with a compact pane-count badge ("6").
    try testing.expect(h.topText("6 split panes") == null);
    try testing.expect(h.topText("6") != null);
}

test "opening a sidebar chat from a blank New tab replaces it in place instead of opening elsewhere" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/p1"},
        \\ {"id":"p2","deviceId":"local","path":"/synthetic/p2"}]
    );
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"p1","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"p2","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"p1","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Delta","spaceId":"p2","archived":false}]
    );
    h.a.openChat("a", "p1");

    // 1. Top-level blank New tab + clicking a sidebar chat from another project replaces the New tab in place.
    h.a.newTab();
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.active);
    try testing.expect(h.a.selected == null);
    h.a.openChatInTab("b");
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.active);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expectEqualStrings("a", h.a.tabs.items.items[0].?);

    // 2. Top-level blank New tab + clicking a sidebar chat from an already-open project (p1) replaces the New tab in place
    //    rather than jumping back to tab 0 and leaving the New tab abandoned.
    h.a.newTab();
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.active);
    h.a.openChatInTab("c");
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.active);
    try testing.expectEqualStrings("c", h.a.selected.?);

    // 3. Split-pane blank New tab (Cmd+D) + clicking a chat from another project opens it right in that split pane.
    h.a.showTab(0);
    h.a.splitPane(.horizontal);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
    try testing.expect(h.a.selected == null);
    h.a.openChatInTab("d");
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.groups[1].count());
    try testing.expectEqualStrings("d", h.a.selected.?);

    // 4. A New tab with an unsent typed draft is NOT overwritten when opening another chat.
    h.a.newTab();
    h.a.composer.set("Keep this unsent draft");
    const draft_tab = h.a.tabs.active;
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"p1","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"p2","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"p1","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Delta","spaceId":"p2","archived":false},
        \\ {"id":"e","deviceId":"local","title":"Epsilon","archived":false}]
    );
    h.a.openChatInTab("e");
    try testing.expectEqualStrings("e", h.a.selected.?);
    try testing.expect(h.a.tabs.active != draft_tab);
    h.a.showTab(draft_tab);
    try testing.expectEqualStrings("Keep this unsent draft", h.a.composer.text());
}

test "narrow side panel picker cards stay unclipped and topbar plus never overlaps Toggle side panel" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    // Split chats + open the blank side panel ("New tab" surface picker) at a narrow window width
    // so host_width < 280pt and edge controls squeeze pane 0 (macOS) or pane 3 (Windows) below slot_min.
    h.a.splitPane(.horizontal);
    h.a.openChat("b", "remote-project");
    h.a.splitPane(.horizontal);
    @import("app_panels.zig").toggleHost(&h.a);
    h.a.view.sidebar_open = false;
    h.a.view.sidebar_width = 0;
    h.t.resize(780 + @import("window_chrome.zig").trailing, 620);
    h.t.settle(2);
    h.snap("side-panel-narrow");

    // 1. All four surface picker labels and their bordered row cards fit strictly inside the host panel.
    const host_left = h.a.view.chrome.x + h.a.view.chrome.width - h.a.view.chrome.host_width;
    const host_right = h.a.view.chrome.x + h.a.view.chrome.width;
    for ([_][]const u8{ "Browser", "Diffs", "Git history", "GitHub" }) |label| {
        const txt = h.t.findText(label) orelse return error.MissingPickerLabel;
        try testing.expect(txt.x >= host_left + 4);
        try testing.expect(txt.x + txt.w <= host_right - 4);
        // Check the card row containing the label is also inside [host_left, host_right].
        for (h.t.ctx.nodes.items) |node| {
            if (node.content == .text and std.mem.eql(u8, node.content.text.str, label)) {
                const row = h.t.ctx.node(node.parent);
                try testing.expect(row.rect.x >= host_left + 1);
                try testing.expect(row.rect.x + row.rect.w <= host_right - 1);
            }
        }
    }

    // 2. Topbar `+` (`instrument-new-tab`) sits cleanly left of `Toggle side panel` with zero overlap,
    //    and all 4 split tabs stay evenly sized across the top bar.
    h.revealWorkspaceTabs();
    const active_tab = h.a.view.strip.active_tab_anchor orelse return error.MissingActiveTabAnchor;
    try testing.expect(active_tab.w >= 100);
    var plus_rect: ?ui.Rect = null;
    var toggle_rect: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        const r = h.t.ctx.rects.get(item.id) orelse continue;
        if (std.mem.eql(u8, item.label, "New tab") and h.inWorkspaceStrip(item.node_index)) plus_rect = r;
        if (std.mem.eql(u8, item.label, "Toggle side panel") and r.y < chrome.header_height) toggle_rect = r;
    }
    const plus = plus_rect orelse return error.MissingNewTabButton;
    const toggle = toggle_rect orelse return error.MissingSidePanelToggle;
    try testing.expect(plus.x + plus.w <= toggle.x - 2);
}

test "collapsed-sidebar horizontal split keeps tabs aligned to panes" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/fieldnotes"},
        \\ {"id":"p2","deviceId":"local","path":"/synthetic/workshop"}]
    );
    try replace(&h.a.chats,
        \\[{"id":"c1","deviceId":"local","title":"Lean Proofs","spaceId":"p1","archived":false},
        \\ {"id":"c2","deviceId":"local","title":"Debug Layout","spaceId":"p1","archived":false},
        \\ {"id":"c3","deviceId":"local","title":"Review And Test Integration","spaceId":"p2","archived":false},
        \\ {"id":"c4","deviceId":"local","title":"Release Notes","spaceId":"p2","archived":false}]
    );
    h.a.openChat("c1", "p1");
    h.a.splitPane(.horizontal);
    h.a.openChat("c2", "p1");
    h.a.splitPane(.horizontal);
    h.a.openChat("c3", "p2");
    h.a.splitPane(.horizontal);
    h.a.openChat("c4", "p2");
    h.a.focusPane(1);
    h.a.view.sidebar_open = false;
    h.a.view.sidebar_width = 0;

    const caption_trailing = @import("window_chrome.zig").trailing;
    h.t.resize(780 + caption_trailing, 420);
    h.t.settle(2);
    try expectSplitTabsAligned(&h);

    // Uneven shares must not make the strip fall back to equal-width tabs.
    const split = h.a.tabs.layout().?;
    @memcpy(split.shares.items, &[_]f32{ 0.17, 0.28, 0.23, 0.32 });
    h.t.settle(2);
    try expectSplitTabsAligned(&h);
}

fn expectSplitTabsAligned(h: *Harness) !void {
    var tabs_found: usize = 0;
    var panes_found: usize = 0;
    var tab_rects: [4]ui.Rect = undefined;
    var pane_rects: [4]ui.Rect = undefined;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.y < h.a.view.chrome.y and @abs(r.h - chrome.tab_height) < 0.5 and @abs(node.style.radius - 6) < 0.5 and node.style.control and r.w >= 40) {
            try testing.expect(tabs_found < tab_rects.len);
            tab_rects[tabs_found] = r;
            tabs_found += 1;
        }
        if (@abs(r.y - h.a.view.chrome.y) < 0.5 and @abs(r.h - h.a.view.chrome.height) < 0.5 and node.style.radius == chrome.zen_radius) {
            try testing.expect(panes_found < pane_rects.len);
            pane_rects[panes_found] = r;
            panes_found += 1;
        }
    }
    try testing.expectEqual(tab_rects.len, tabs_found);
    try testing.expectEqual(pane_rects.len, panes_found);
    for (tab_rects, pane_rects) |tab, pane| {
        try testing.expectApproxEqAbs(pane.x, tab.x, 0.5);
        try testing.expectApproxEqAbs(pane.w, tab.w, 0.5);
    }
}

test "developer mode uses the same joined sidebar as zen while keeping developer hierarchy" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/fieldnotes","gitDetected":true},
        \\ {"id":"p2","deviceId":"local","path":"/synthetic/workshop","gitDetected":true}]
    );
    try replace(&h.a.chats,
        \\[{"id":"c1","deviceId":"local","title":"Cedar Integration","spaceId":"p1","cwd":"/synthetic/fieldnotes","branch":"feat/cards","archived":false,"config":{"harness":"graff","model":"gpt-5.4"}},
        \\ {"id":"c2","deviceId":"local","title":"Maple Draft","spaceId":"p2","cwd":"/synthetic/workshop","branch":"main","archived":false}]
    );
    h.a.openChat("c1", "p1");
    h.a.view.sidebar_open = true;
    h.a.view.sidebar_width = h.a.settings.sidebarWidth();
    h.t.resize(1100, 680);
    h.t.settle(1);
    if (std.c.getenv("NANO_NARROW_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "{s}/dev-mode-chrome.png", .{std.mem.span(dir)});
        try h.t.screenshot(path);
    }

    _ = try expectDocked(&h.t.ctx, h.a.view.sidebar_width, 42);
    // Developer hierarchy controls remain present.
    try testing.expect(h.t.hasText("Local checkout"));
    try testing.expect(h.t.hasText("Dev"));
}

test "joined sidebar gives a lone New tab a plain caption and insets the first selected tab" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.developer);
        h.a.closeTab(0);
        h.t.settle(1);
        h.t.frame();
        const lone = h.a.view.strip.active_tab_anchor orelse return error.MissingNewTab;
        const title = h.topText("New tab") orelse return error.MissingNewTabTitle;
        try testing.expect(lone.x >= h.a.view.sidebar_width + 6);
        try testing.expect(lone.w <= 112);
        for (h.t.ctx.nodes.items) |node| {
            if (!std.meta.eql(node.rect, lone)) continue;
            try testing.expect(node.style.border == null);
            try testing.expectEqual(@as(usize, 0), node.style.shadows.len);
        }
        var add: ?ui.Rect = null;
        for (h.t.ctx.a11y_items.items) |item| {
            if (!std.mem.eql(u8, item.label, "New tab")) continue;
            const r = h.t.ctx.rects.get(item.id) orelse continue;
            if (r.x >= lone.x + lone.w and r.y < chrome.header_height) add = r;
        }
        const plus = add orelse return error.MissingNewTabButton;
        try testing.expect(plus.x - (title.x + title.w) <= 36);
        h.t.click(plus.x + plus.w / 2, plus.y + plus.h / 2);
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
        h.a.showTab(0);
        h.t.settle(1);
        h.t.frame();
        const first = h.a.view.strip.active_tab_anchor orelse return error.MissingFirstTab;
        try testing.expectApproxEqAbs(lone.x, first.x, 0.5);
        try testing.expect(first.w > lone.w);
    }
}

test "joined sidebar keeps the New tab corner rounded after reopening" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.developer);
        h.a.settings.setText("surface", "opaque");
        h.a.closeTab(0);
        h.press(.{ .key = 't', .cmd = true });
        h.press(.{ .key = 'b', .cmd = true });
        try testing.expect(!h.a.view.sidebar_open);
        h.press(.{ .key = 'b', .cmd = true });
        try testing.expect(h.a.view.sidebar_open);
        try testing.expectEqual(@as(usize, 2), workspaceTitleCount(&h, "New tab"));

        // The strip paints above the page. Its first tab must leave the
        // sidebar tint visible outside the curve, even after the slide.
        const image = try h.t.render(testing.allocator);
        defer image.deinit(testing.allocator);
        const pixels = std.mem.bytesAsSlice([4]u8, image.bytes);
        const x: usize = @intFromFloat(h.a.view.sidebar_width * h.t.scale);
        const reach: usize = @intFromFloat((chrome.zen_radius + 4) * h.t.scale);
        try testing.expect(!std.meta.eql(pixels[x - reach], pixels[x + reach]));
        try testing.expectEqual(pixels[x - reach], pixels[x]);
        try testing.expectEqual(pixels[x + reach], pixels[reach * image.width + x]);
    }
}

test "tabStyle gives only active tabs an elevated surface and keeps inactive tabs transparent" {
    const theme = @import("theme.zig");
    const surfaces = @import("surface_palette.zig");
    const render = @import("view_tab_strip_render.zig");
    for ([_]bool{ false, true }) |dark| {
        for ([_]bool{ false, true }) |frosted| {
            const k = surfaces.apply(theme.colors(dark), frosted);
            const inactive = render.tabStyle(k, false, false);
            try testing.expectEqual(@as(f32, 0), inactive.bg.a);
            try testing.expect(inactive.border == null);
            try testing.expectEqual(@as(usize, 0), inactive.shadows.len);
            try testing.expectEqual(ui.Weight.regular, inactive.weight);
            try testing.expectEqualDeep(k.muted, inactive.fg);

            const hovered = render.tabStyle(k, false, true);
            try testing.expectEqual(@as(f32, 0), hovered.bg.a);
            try testing.expectEqualDeep(k.text, hovered.fg);

            const active = render.tabStyle(k, true, false);
            try testing.expect(active.bg.a > 0);
            try testing.expect(!std.meta.eql(active.bg, k.shell));
            try testing.expect(active.border != null);
            try testing.expect(active.shadows.len > 0);
            try testing.expectEqual(ui.Weight.medium, active.weight);
            try testing.expectEqualDeep(k.text, active.fg);
            if (!frosted) {
                try testing.expect(theme.contrast(active.fg, active.bg) >= 4.5);
            }
        }
    }
}

test "browse-style top tab bar highlights only the active tab in stable index order across split and single workspaces" {
    try browseTabBar();
}

test "browse-style top tab bar keeps its order and highlight with Windows caption buttons" {
    // Windows keeps 138 pt of caption buttons on the right and no traffic
    // lights on the left: the same rules, checked on any host.
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    try browseTabBar();
}

pub fn underlineCount(h: *Harness, slot: ui.Rect, accent: ui.Color) !usize {
    var count: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.h < 1 or r.h > 2 or @abs(r.y + r.h - slot.y - slot.h) > 0.5) continue;
        if (@abs(r.x + r.w / 2 - slot.x - slot.w / 2) > 1) continue;
        const fill = node.style.background orelse continue;
        if (fill.r != accent.r or fill.g != accent.g or fill.b != accent.b or fill.a == 0) continue;
        try testing.expectEqual(@as(f32, 24), r.w);
        try testing.expectEqual(@as(f32, 2), r.h);
        try testing.expectEqual(@as(f32, 1), node.style.radius);
        count += 1;
    }
    return count;
}

fn browseTabBar() !void {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    const topPrefix = struct {
        fn find(harness: *Harness, prefix: []const u8) ?ui.Rect {
            for (harness.t.ctx.nodes.items, 0..) |node, ix| switch (node.content) {
                .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix) and harness.inWorkspaceStrip(ix) and node.rect.x >= harness.a.view.sidebar_width) return node.rect,
                else => {},
            };
            return null;
        }
    }.find;

    try replace(&h.a.spaces,
        \\[{"id":"p1","deviceId":"local","path":"/synthetic/fieldnotes"},
        \\ {"id":"p2","deviceId":"local","path":"/synthetic/harbor"}]
    );
    try replace(&h.a.chats,
        \\[{"id":"c0","deviceId":"local","title":"Cedar Layout Notes","spaceId":"p1","archived":false},
        \\ {"id":"c1","deviceId":"local","title":"Maple Cache Plan","spaceId":"p1","archived":false},
        \\ {"id":"c2","deviceId":"local","title":"Birch Query Pass","spaceId":"p1","archived":false},
        \\ {"id":"c3","deviceId":"local","title":"Alder Stream Spec","spaceId":"p1","archived":false},
        \\ {"id":"c4","deviceId":"local","title":"Willow Table Review","spaceId":"p1","archived":false},
        \\ {"id":"c5","deviceId":"local","title":"Spruce Build Guide","spaceId":"p2","archived":false},
        \\ {"id":"c6","deviceId":"local","title":"Juniper Design Notes","spaceId":"p2","archived":false},
        \\ {"id":"c7","deviceId":"local","title":"Linden Sync Audit","spaceId":"p2","archived":false}]
    );

    // 6 workspaces in order: [0: split, 1: split, 2: split (c4 | New tab), 3: single, 4: single, 5: single]
    h.a.openChat("c0", "p1");
    h.a.splitPane(.horizontal);
    h.a.openChat("c1", "p1");

    h.a.newWorkspaceSession();
    h.a.openChat("c2", "p1");
    h.a.splitPane(.horizontal);
    h.a.openChat("c3", "p1");

    h.a.newWorkspaceSession();
    h.a.openChat("c4", "p1");
    h.a.splitPane(.horizontal); // Pane 0: Willow Table Review, Pane 1 (focused): New tab

    for ([_][]const u8{ "c5", "c6", "c7" }) |cid| {
        h.a.newWorkspaceSession();
        h.a.openChat(cid, "p2");
    }

    h.a.showTab(2);
    h.a.focusPane(1);
    h.a.view.sidebar_open = false;
    h.a.view.sidebar_width = 0;
    h.t.resize(1280, 680);
    h.t.settle(2);
    // With the peek tucked away the two headers share a flat surface.
    // Only the focused pane (the draft on the right) has an underline.
    const k = @import("view_settings_appearance.zig").withAccent(@import("theme.zig").colors(false), &h.a);
    var pane_count: usize = 0;
    var last_x: f32 = -1;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (!node.style.control) continue;
        if (@abs(r.y - chrome.tab_top) < 0.5 and r.y < h.a.view.chrome.y and @abs(r.h - chrome.tab_height) < 0.5 and @abs(node.style.radius - 6) < 0.5) {
            const bg = node.style.background orelse return error.MissingPaneHeaderBackground;
            try testing.expectEqual(@import("view_panel_chrome.zig").zenPageBg(k), bg);
            try testing.expectEqual(@as(usize, 0), node.style.shadows.len);
            try testing.expect(node.style.border == null);
            try testing.expect(r.x > last_x);
            try testing.expectEqual(@as(usize, @intFromBool(pane_count == 1)), try underlineCount(&h, r, k.accent));
            last_x = r.x;
            pane_count += 1;
        }
    }
    try testing.expectEqual(@as(usize, 2), pane_count);

    h.revealWorkspaceTabs();
    if (std.c.getenv("NANO_TAB_POLISH_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}/after-tab-bar-split.png", .{std.mem.span(dir)})) |path| {
            h.t.screenshot(path) catch {};
        } else |_| {}
    }

    // 1. Active split workspace stays in its true slot (index 2) rather than jumping to slot 0.
    // Tabs are found by their titles' first word, as the single row's are
    // below: the split row has the single row's room (`topRowLane`), and with
    // Windows' caption buttons a 6-tab row cuts titles near nine characters.
    const t0 = topPrefix(&h, "Maple") orelse return error.MissingWorkspace0;
    const t1 = topPrefix(&h, "Alder") orelse return error.MissingWorkspace1;
    // The active split tab keeps a titled pane's name while its focused pane
    // is a new chat.
    const t2 = topPrefix(&h, "Willow") orelse return error.MissingActiveSplitTab;
    const t3 = topPrefix(&h, "Spruce") orelse return error.MissingWorkspace3;
    const t4 = topPrefix(&h, "Juniper") orelse return error.MissingWorkspace4;
    const t5 = topPrefix(&h, "Linden") orelse return error.MissingWorkspace5;
    try testing.expect(t0.x < t1.x and t1.x < t2.x and t2.x < t3.x and t3.x < t4.x and t4.x < t5.x);

    // 2. Only the active top workspace tab has a filled surface + border + shadow; the other 5 stay transparent.
    var top_active: usize = 0;
    var top_inactive: usize = 0;
    var active_x: f32 = 0;
    var rightmost_tab_right: f32 = 0;
    for (h.t.ctx.nodes.items, 0..) |node, ix| {
        const r = node.rect;
        if (!node.style.control) continue;
        if (h.inWorkspaceStrip(ix) and @abs(r.h - 28) < 0.5 and r.w >= 72) {
            rightmost_tab_right = @max(rightmost_tab_right, r.x + r.w);
            const bg = node.style.background orelse return error.MissingTabBackground;
            if (bg.a > 0.5) {
                try testing.expect(node.style.border != null);
                try testing.expect(node.style.shadows.len > 0);
                top_active += 1;
                active_x = r.x;
            } else {
                try testing.expectEqual(@as(f32, 0), bg.a);
                try testing.expect(node.style.border == null);
                try testing.expectEqual(@as(usize, 0), node.style.shadows.len);
                top_inactive += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 1), top_active);
    try testing.expectEqual(@as(usize, 5), top_inactive);
    try testing.expect(active_x > t1.x and active_x < t3.x);

    // 3. New-tab (+) button sits immediately after the tab run instead of pinned far right.
    var plus_rect: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        const r = h.t.ctx.rects.get(item.id) orelse continue;
        if (h.inWorkspaceStrip(item.node_index) and std.mem.eql(u8, item.label, "New tab")) {
            plus_rect = r;
            break;
        }
    }
    const plus = plus_rect orelse return error.MissingNewTabButton;
    try testing.expect(plus.x >= rightmost_tab_right - 1);
    try testing.expect(plus.x - rightmost_tab_right <= 40);

    // 4. Switching to a single-pane workspace highlights only its tab in place too.
    h.a.showTab(4);
    h.t.settle(2);
    if (std.c.getenv("NANO_TAB_POLISH_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}/after-tab-bar-single.png", .{std.mem.span(dir)})) |path| {
            h.t.screenshot(path) catch {};
        } else |_| {}
    }
    const juniper = topPrefix(&h, "Juniper") orelse return error.MissingActiveSingleTab;
    const linden = topPrefix(&h, "Linden") orelse return error.MissingTrailingSingleTab;
    var single_active: usize = 0;
    var single_inactive: usize = 0;
    var single_active_r: ui.Rect = .{};
    for (h.t.ctx.nodes.items, 0..) |node, ix| {
        const r = node.rect;
        if (!node.style.control) continue;
        if (h.inWorkspaceStrip(ix) and @abs(r.h - 28) < 0.5 and r.w >= 72) {
            const bg = node.style.background orelse return error.MissingSingleTabBackground;
            if (bg.a > 0.5) {
                try testing.expect(node.style.border != null);
                single_active += 1;
                single_active_r = r;
            } else {
                try testing.expectEqual(@as(f32, 0), bg.a);
                try testing.expect(node.style.border == null);
                single_inactive += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 1), single_active);
    try testing.expectEqual(@as(usize, 5), single_inactive);
    try testing.expect(juniper.x >= single_active_r.x and juniper.x < single_active_r.x + single_active_r.w);
    try testing.expect(linden.x >= single_active_r.x + single_active_r.w);
}

fn initCompactTabBar(h: *Harness) !void {
    try h.init(false);
    h.a.settings.applyUiMode(.zen);
    h.a.newTab();
    h.a.openChat("b", null);
    h.a.showTab(0);
    h.t.resize(1320, 620);
    h.t.settle(2);
}

fn topBarButton(h: *Harness, label: []const u8) !ui.A11yItem {
    var found: ?ui.A11yItem = null;
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, label)) continue;
        if (!h.inWorkspaceStrip(item.node_index)) continue;
        if (h.t.ctx.rects.get(item.id) == null) continue;
        try testing.expect(found == null);
        try testing.expectEqual(ui.A11yRole.button, item.role);
        try testing.expect(item.enabled and !item.hidden);
        found = item;
    }
    return found orelse error.MissingTitlebarButton;
}

fn topNewTabControl(h: *Harness) !ui.Rect {
    return h.t.ctx.rects.get((try topBarButton(h, "New tab")).id).?;
}

test "compact top tabs keep New tab with the run across selection split and overflow" {
    var h: Harness = undefined;
    try initCompactTabBar(&h);
    defer h.deinit();

    const wide = try topNewTabControl(&h);
    const alpha = h.topText("Alpha") orelse return error.MissingAlphaTab;
    try testing.expect(h.topText("Beta") != null);
    h.a.splitPane(.horizontal);
    h.t.settle(2);
    h.revealWorkspaceTabs();
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectApproxEqAbs(wide.x, (try topNewTabControl(&h)).x, 1);
    h.a.showTab(1);
    h.t.settle(2);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expectApproxEqAbs(wide.x, (try topNewTabControl(&h)).x, 1);

    // Keep the sidebar and the remote computer picker present so two tabs
    // genuinely overflow. New Tab should follow the overflow chip in either
    // selection, while the current tab remains visible.
    const caption = @import("window_chrome.zig");
    h.t.resize(540 + caption.trailing, 620);
    h.t.settle(2);
    const narrow = try topNewTabControl(&h);
    try testing.expect(h.topText("Beta") != null);
    const more = h.topText("+1") orelse return error.MissingTabOverflow;
    try testing.expect(narrow.x >= more.x + more.w);
    try testing.expect(narrow.x + narrow.w <= h.t.ctx.size.w - caption.trailing);

    h.a.showTab(0);
    h.t.settle(2);
    h.revealWorkspaceTabs();
    try testing.expect(h.topText("+1") != null);
    const after_switch = try topNewTabControl(&h);
    try testing.expectApproxEqAbs(narrow.x, after_switch.x, 1);
    h.t.click(after_switch.x + after_switch.w / 2, after_switch.y + after_switch.h / 2);
    h.t.settle(2);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expect(h.a.selected == null);

    h.a.closeTab(h.a.tabs.active);
    h.t.resize(1320, 620);
    h.t.settle(2);
    h.revealWorkspaceTabs();
    const restored = try topNewTabControl(&h);
    try testing.expectApproxEqAbs(wide.x, restored.x, 1);
    h.t.click(restored.x + restored.w / 2, restored.y + restored.h / 2);
    h.t.settle(2);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expect(h.a.selected == null);

    // The independent New Tab hit target follows the compact run, leaving
    // open space before the trailing titlebar controls at a generous width.
    try testing.expect(wide.x - alpha.x <= 420);
}

fn expectCompactTrack(h: *Harness, first: ui.Rect, last: ui.Rect) !void {
    const plus = try topNewTabControl(h);
    var tracks: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, ix| {
        const r = node.rect;
        const bg = node.style.background orelse continue;
        if (bg.a <= 0 or node.style.radius <= 0) continue;
        if (!h.inWorkspaceStrip(ix) or r.h > chrome.header_height) continue;
        if (r.x > first.x or r.y > @min(first.y, last.y)) continue;
        if (r.y + r.h < @max(first.y + first.h, last.y + last.h)) continue;
        if (r.x + r.w < last.x + last.w) continue;
        try testing.expect(!node.style.control);
        try testing.expect(r.x + r.w <= plus.x);
        tracks += 1;
    }
    try testing.expectEqual(@as(usize, 1), tracks);
}

test "compact top tabs share one passive track under the workspace tabs" {
    var h: Harness = undefined;
    try initCompactTabBar(&h);
    defer h.deinit();

    for ([_]bool{ false, true }) |split| {
        if (split) {
            h.a.splitPane(.horizontal);
            h.t.settle(2);
            try testing.expect(strip.rendering.paneRowShown(&h.a));
            h.revealWorkspaceTabs();
        }
        const alpha = h.topText("Alpha") orelse return error.MissingAlphaTab;
        const beta = h.topText("Beta") orelse return error.MissingBetaTab;
        try expectCompactTrack(&h, alpha, beta);
    }
}

test "compact top tabs stay actionable in the fullscreen peek" {
    var h: Harness = undefined;
    try initCompactTabBar(&h);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.setFullScreen(true);
    h.t.moveTo(650, 2);
    h.t.settle(2);
    try testing.expect(h.a.view.fs_top_peek);
    try testing.expect(strip.rendering.paneRowShown(&h.a));

    const beta = h.topText("Beta") orelse return error.MissingBetaTab;
    h.t.click(beta.x + beta.w / 2, beta.y + beta.h / 2);
    h.t.settle(2);
    try testing.expectEqualStrings("b", h.a.selected.?);

    // A wide docked sidebar and the exit target leave room for one tab at
    // the small window size. Selecting a tab dismisses the peek each time.
    h.a.settings.setNumber("sidebarWidth", 380);
    h.a.view.sidebar_open = true;
    const caption = @import("window_chrome.zig");
    h.t.resize(760 + caption.trailing, 620);
    h.t.moveTo(650, 2);
    h.t.settle(2);
    const current = h.topText("Beta") orelse return error.MissingBetaTab;
    const more = h.topText("+1") orelse return error.MissingTabOverflow;
    try expectCompactTrack(&h, current, more);

    h.t.click(more.x + more.w / 2, more.y + more.h / 2);
    h.t.settle(2);
    try testing.expectEqual(strip.Menu.history, h.a.view.strip.menu.?);
    h.t.typeText("Alpha");
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expect(strip.rendering.paneRowShown(&h.a));
    h.t.moveTo(650, 2);
    h.t.settle(2);
    const alpha = h.topText("Alpha") orelse return error.MissingAlphaTab;
    try expectCompactTrack(&h, alpha, h.topText("+1") orelse return error.MissingTabOverflow);

    const plus = try topBarButton(&h, "New tab");
    const exit = try topBarButton(&h, "Exit full screen");
    const plus_rect = h.t.ctx.rects.get(plus.id).?;
    const exit_rect = h.t.ctx.rects.get(exit.id).?;
    try testing.expect(plus_rect.x + plus_rect.w <= exit_rect.x);
    h.t.ctx.a11yPress(plus.id);
    h.t.settle(2);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
    try testing.expect(h.a.selected == null);
}

const BrandedTopTab = struct {
    index: u32,
    title: ui.Rect,

    fn find(h: *Harness, title: []const u8) !BrandedTopTab {
        const nodes = h.t.ctx.nodes.items;
        for (nodes, 0..) |node, ix| switch (node.content) {
            .text => |tx| {
                if (!std.mem.eql(u8, tx.str, title) or node.rect.w <= 0 or
                    !h.inWorkspaceStrip(ix) or node.rect.x < h.a.view.sidebar_width) continue;
                var parent = node.parent;
                var control: ?u32 = null;
                while (parent != std.math.maxInt(u32)) : (parent = nodes[parent].parent) {
                    const style = nodes[parent].style;
                    if (control == null and style.control) control = parent;
                    // Fullscreen pane captions can show the same title below the peek.
                    if (control) |index| if (!h.a.view.full_screen or (style.fixed and style.layer == 2)) {
                        return .{ .index = index, .title = node.rect };
                    };
                }
            },
            else => {},
        };
        std.debug.print("missing top tab titled \"{s}\"\n", .{title});
        return error.MissingTopTab;
    }

    fn shows(t: BrandedTopTab, h: *Harness, ix: usize) bool {
        const nodes = h.t.ctx.nodes.items;
        const rect = nodes[ix].rect;
        const bounds = nodes[t.index].rect;
        if (rect.w <= 0 or rect.h <= 0 or rect.x < bounds.x - 0.1 or rect.y < bounds.y - 0.1 or
            rect.x + rect.w > bounds.x + bounds.w + 0.1 or rect.y + rect.h > bounds.y + bounds.h + 0.1) return false;
        var at: u32 = @intCast(ix);
        while (at != std.math.maxInt(u32)) : (at = nodes[at].parent) {
            if (nodes[at].style.opacity <= 0.01) return false;
            if (at == t.index) return true;
        }
        return false;
    }

    fn expectMark(t: BrandedTopTab, h: *Harness, comptime name: []const u8) !void {
        const bytes = @import("icons_svg").get(name);
        var count: usize = 0;
        for (h.t.ctx.nodes.items, 0..) |node, ix| switch (node.content) {
            .image => |im| if (im.source == .encoded and std.mem.eql(u8, im.source.encoded, bytes) and
                node.rect.x + node.rect.w <= t.title.x + 0.1 and t.shows(h, ix))
            {
                try t.expectBareMark(h, ix);
                count += 1;
            },
            else => {},
        };
        if (count != 1) std.debug.print("expected one leading {s} SVG in the top tab, found {d}\n", .{ name, count });
        try testing.expectEqual(@as(usize, 1), count);
    }

    fn expectBareMark(t: BrandedTopTab, h: *Harness, ix: usize) !void {
        const nodes = h.t.ctx.nodes.items;
        var at = ix;
        while (at != t.index) : (at = nodes[at].parent) {
            const style = nodes[at].style;
            try testing.expect(style.background == null);
            try testing.expect(style.border == null);
        }
    }

    fn attentionDot(t: BrandedTopTab, h: *Harness) !ui.Rect {
        for (h.t.ctx.nodes.items, 0..) |node, ix| {
            if (node.rect.h > 10 or node.rect.w != node.rect.h or node.style.radius < node.rect.w / 2) continue;
            const bg = node.style.background orelse continue;
            if (bg.a > 0 and t.shows(h, ix)) return node.rect;
        }
        return error.MissingTopTabAttentionDot;
    }
};

fn openBrandedTopTab(h: *Harness, id: []const u8) void {
    h.a.newTab();
    h.a.openChat(id, null);
}

test "top tab agent marks follow the configured harness in each tab" {
    try configuredHarnessMarks();
}

test "top tab agent marks follow the configured harness in each tab with Windows caption buttons" {
    // Windows' 138 pt of caption buttons narrow the lane: five tabs are
    // 118 px wide in Developer, and "New tab" must still show whole.
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    try configuredHarnessMarks();
}

fn configuredHarnessMarks() !void {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar","config":{"harness":"graff","model":"codegraff/gpt-synthetic"}},
        \\ {"id":"b","title":"Maple","config":{"harness":"codex"}},
        \\ {"id":"c","title":"Juniper","config":{"harness":"claude-code","model":"openai/synthetic"}},
        \\ {"id":"d","title":"Willow","config":{"harness":"cursor"}}]
    );
    for ([_][]const u8{ "b", "c", "d" }) |id| openBrandedTopTab(&h, id);
    h.a.newTab();

    const UiMode = @import("motion_rules.zig").UiMode;
    for ([_]UiMode{ .zen, .developer }) |mode| {
        h.a.settings.applyUiMode(mode);
        h.t.settle(1);
        try (try BrandedTopTab.find(&h, "Cedar")).expectMark(&h, "graff-mark");
        try (try BrandedTopTab.find(&h, "Maple")).expectMark(&h, "openai-mark");
        try (try BrandedTopTab.find(&h, "Juniper")).expectMark(&h, "claude-mark");
        try (try BrandedTopTab.find(&h, "Willow")).expectMark(&h, "cursor-mark");
        try (try BrandedTopTab.find(&h, "New tab")).expectMark(&h, "chat-round-line");
    }
}

test "top tab agent marks use OpenAI only for an explicit Graff route" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.t.resize(1440, 680);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar","config":{"harness":"graff","model":"chatgpt-new/synthetic"}},
        \\ {"id":"b","title":"Maple","config":{"harness":"graff","model":"codex:synthetic"}},
        \\ {"id":"c","title":"Juniper","config":{"harness":"graff","model":"openai/synthetic"}},
        \\ {"id":"d","title":"Willow","config":{"harness":"graff","model":"gpt-synthetic"}},
        \\ {"id":"e","title":"Fir","config":{"harness":"graff","model":"relay/openai/synthetic"}},
        \\ {"id":"f","title":"Spruce"}]
    );
    for ([_][]const u8{ "b", "c", "d", "e", "f" }) |id| openBrandedTopTab(&h, id);
    h.t.settle(1);
    for ([_][]const u8{ "Cedar", "Maple", "Juniper" }) |title| {
        try (try BrandedTopTab.find(&h, title)).expectMark(&h, "openai-mark");
    }
    for ([_][]const u8{ "Willow", "Fir", "Spruce" }) |title| {
        try (try BrandedTopTab.find(&h, title)).expectMark(&h, "graff-mark");
    }
}

test "top tab agent marks stay visible during work and while awaiting input" {
    const view_status = @import("view_status.zig");
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar","config":{"harness":"graff"}},
        \\ {"id":"b","title":"Maple","config":{"harness":"graff","model":"chatgpt-new/synthetic"}}]
    );
    openBrandedTopTab(&h, "b");
    h.a.showTab(0);
    h.t.settle(1);
    const idle = try BrandedTopTab.find(&h, "Maple");
    const idle_tab = h.t.ctx.nodes.items[idle.index].rect;
    var drawn: std.ArrayList(view_status.Drawn) = .empty;
    defer drawn.deinit(testing.allocator);
    view_status.test_drawn = &drawn;
    defer view_status.test_drawn = null;
    for ([_]struct { view_status.State, []const u8 }{
        .{
            .working,
            \\[{"chatId":"b","status":"working"}]
        },
        .{
            .needs_you,
            \\[{"chatId":"b","status":"awaitingInput"}]
        },
    }) |case| {
        try replace(&h.a.sessions, case[1]);
        h.a.sessions.items[0].updated_ms = h.a.nowMs();
        drawn.clearRetainingCapacity();
        h.t.settle(1);
        const tab = try BrandedTopTab.find(&h, "Maple");
        try testing.expectEqual(@as(?view_status.State, case[0]), drawnFor(drawn.items, .tab, "b"));
        if (case[0] == .needs_you) _ = try tab.attentionDot(&h);
        try tab.expectMark(&h, "openai-mark");
        const bounds = h.t.ctx.nodes.items[tab.index].rect;
        try testing.expectApproxEqAbs(idle_tab.w, bounds.w, 1);
        try testing.expectApproxEqAbs(idle.title.x - idle_tab.x, tab.title.x - bounds.x, 1);
    }
}

test "top tab agent marks follow the split title while attention names its source chat" {
    const view_status = @import("view_status.zig");
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar","config":{"harness":"graff"}},
        \\ {"id":"b","title":"Maple","config":{"harness":"claude-code"}},
        \\ {"id":"c","title":"Juniper","config":{"harness":"codex"}}]
    );
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"awaitingInput"}]
    );
    openBrandedTopTab(&h, "c");
    h.a.showTab(0);
    h.a.splitOpening(.horizontal, "b");
    var drawn: std.ArrayList(view_status.Drawn) = .empty;
    defer drawn.deinit(testing.allocator);
    view_status.test_drawn = &drawn;
    defer view_status.test_drawn = null;
    h.t.settle(1);

    h.revealWorkspaceTabs();

    const focused = try BrandedTopTab.find(&h, "Maple");
    const dot = try focused.attentionDot(&h);
    try testing.expectEqual(@as(?view_status.State, .needs_you), drawnFor(drawn.items, .tab, "a"));
    try testing.expect(drawnFor(drawn.items, .tab, "b") == null);
    try focused.expectMark(&h, "claude-mark");
    h.t.moveTo(dot.x + dot.w / 2, dot.y + dot.h / 2);
    h.t.advance(0.8);
    const tip = h.t.tooltipText() orelse return error.MissingTopTabAttentionTooltip;
    try testing.expect(std.mem.startsWith(u8, tip, "Cedar · Needs you"));

    h.a.focusPane(0);
    h.t.settle(1);
    try (try BrandedTopTab.find(&h, "Cedar")).expectMark(&h, "graff-mark");
    h.a.focusPane(1);
    h.t.settle(1);
    h.a.splitPane(.horizontal);
    h.t.settle(1);
    try testing.expect(h.a.selected == null);
    try (try BrandedTopTab.find(&h, "Maple")).expectMark(&h, "claude-mark");

    h.a.showTab(1);
    h.t.settle(1);
    const parked = try BrandedTopTab.find(&h, "Maple");
    try parked.expectMark(&h, "claude-mark");
    _ = try parked.attentionDot(&h);
    try (try BrandedTopTab.find(&h, "Juniper")).expectMark(&h, "openai-mark");
}

test "top tab agent marks refresh Graff routes in the narrow fullscreen peek" {
    const workspace = @import("workspace.zig");
    const view_status = @import("view_status.zig");
    const caption = @import("window_chrome.zig");
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar","config":{"harness":"graff"}},
        \\ {"id":"b","title":"Maple","config":{"harness":"codex"}},
        \\ {"id":"c","title":"Juniper","config":{"harness":"graff","model":"chatgpt-new/synthetic"}}]
    );
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"awaitingInput"}]
    );
    openBrandedTopTab(&h, "b");
    h.a.showTab(0);
    h.a.splitOpening(.horizontal, "c");
    h.a.setFullScreen(true);
    h.a.settings.setNumber("sidebarWidth", 380);
    h.a.view.sidebar_open = true;
    h.t.resize(760 + caption.trailing, 620);
    h.t.moveTo(650, 2);
    h.t.settle(2);
    try testing.expect(h.a.view.fs_top_peek);
    try testing.expectEqual(@as(usize, 1), h.a.view.strip.top_hidden);

    const initial = try BrandedTopTab.find(&h, "Juniper");
    try initial.expectMark(&h, "openai-mark");
    _ = try initial.attentionDot(&h);

    var drawn: std.ArrayList(view_status.Drawn) = .empty;
    defer drawn.deinit(testing.allocator);
    view_status.test_drawn = &drawn;
    defer view_status.test_drawn = null;
    try testing.expect(workspace.setChatConfig(&h.a.chats, "c", "claude-agent/synthetic", null, null, null));
    h.t.settle(1);
    const changed = try BrandedTopTab.find(&h, "Juniper");
    try changed.expectMark(&h, "graff-mark");
    _ = try changed.attentionDot(&h);
    try testing.expectEqual(@as(?view_status.State, .needs_you), drawnFor(drawn.items, .tab, "a"));
}

const StackMark = struct {
    name: @import("icons.zig").Name,
    index: usize,

    const candidates = [_][]const u8{
        "graff-mark",    "openai-mark", "claude-mark",     "cursor-mark", "devin-mark",
        "opencode-mark", "widget",      "chat-round-line", "maker-kimi",  "maker-qwen",
    };

    fn fromBytes(bytes: []const u8) ?@import("icons.zig").Name {
        inline for (candidates) |name| {
            if (std.mem.eql(u8, bytes, @import("icons_svg").get(name))) return @field(@import("icons.zig").Name, name);
        }
        return null;
    }
};

fn expectAgentTabStack(h: *Harness, tab: BrandedTopTab, front: @import("icons.zig").Name, rear_count: usize) !std.ArrayList(StackMark) {
    // Children in a tab paint in tree order. Gather only the leading images
    // in this tab, including the fallback glyphs an empty pane might add.
    var marks: std.ArrayList(StackMark) = .empty;
    errdefer marks.deinit(testing.allocator);
    for (h.t.ctx.nodes.items, 0..) |node, ix| switch (node.content) {
        .image => |im| {
            if (im.source != .encoded or node.rect.x + node.rect.w > tab.title.x + 0.1 or !tab.shows(h, ix)) continue;
            const name = StackMark.fromBytes(im.source.encoded) orelse continue;
            try marks.append(testing.allocator, .{ .name = name, .index = ix });
        },
        else => {},
    };

    try testing.expectEqual(rear_count + 1, marks.items.len);
    try testing.expectEqual(front, marks.items[rear_count].name);
    for (marks.items, 0..) |mark, i| {
        try testing.expect(mark.name != .widget and mark.name != .@"chat-round-line");
        try tab.expectBareMark(h, mark.index);
        for (marks.items[0..i]) |earlier| try testing.expect(earlier.name != mark.name);
    }
    return marks;
}

fn expectStackContains(marks: []const StackMark, name: @import("icons.zig").Name) !void {
    for (marks) |mark| if (mark.name == name) return;
    std.debug.print("missing {s} in the workspace tab stack\n", .{@tagName(name)});
    return error.MissingStackMark;
}

test "workspace agent logo stack overlaps two bare marks on one line and keeps its attention dot" {
    const view_status = @import("view_status.zig");
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    // Use an opaque tab fill for the contrast check below.
    h.a.settings.setText("surface", "opaque");
    try replace(&h.a.chats,
        \\[{ "id":"a", "title":"Cedar", "config":{"harness":"graff"} },
        \\ { "id":"b", "title":"Maple", "config":{"harness":"claude-code"} }]
    );
    h.a.splitOpening(.horizontal, "b");
    try replace(&h.a.sessions,
        \\[{ "chatId":"a", "status":"awaitingInput" }]
    );
    h.a.sessions.items[0].updated_ms = h.a.nowMs();
    var drawn: std.ArrayList(view_status.Drawn) = .empty;
    defer drawn.deinit(testing.allocator);
    view_status.test_drawn = &drawn;
    defer view_status.test_drawn = null;
    h.t.settle(2);

    h.revealWorkspaceTabs();

    const tab = try BrandedTopTab.find(&h, "Maple");
    const dot = try tab.attentionDot(&h);
    try testing.expectEqual(@as(?view_status.State, .needs_you), drawnFor(drawn.items, .tab, "a"));
    try testing.expect(drawnFor(drawn.items, .tab, "b") == null);
    var marks = try expectAgentTabStack(&h, tab, .@"claude-mark", 1);
    defer marks.deinit(testing.allocator);
    try testing.expectEqual(@import("icons.zig").Name.@"graff-mark", marks.items[0].name);
    try testing.expect(dot.x + dot.w <= tab.title.x + 0.1);

    const nodes = h.t.ctx.nodes.items;
    const rear_glyph = nodes[marks.items[0].index];
    const front_glyph = nodes[marks.items[1].index];
    // Two logos of one size on one centre line, the front one leading, each
    // inset on its own disc: the discs overlap, the logos never do.
    const tab_parts = @import("tab_parts.zig");
    try testing.expectEqual(tab_parts.stack_logo, front_glyph.rect.w);
    try testing.expectEqual(front_glyph.rect.w, rear_glyph.rect.w);
    try testing.expect(front_glyph.rect.x < rear_glyph.rect.x);
    try testing.expectApproxEqAbs(tab_parts.mark_step, rear_glyph.rect.x - front_glyph.rect.x, 0.01);
    try testing.expectEqual(@as(f32, 0), rear_glyph.rect.intersect(front_glyph.rect).w);
    try testing.expectApproxEqAbs(rear_glyph.rect.y + rear_glyph.rect.h / 2, front_glyph.rect.y + front_glyph.rect.h / 2, 0.01);
    // The attention dot has its own box after both marks.
    try testing.expect(dot.x >= rear_glyph.rect.x + rear_glyph.rect.w);
    const rear_ink = rear_glyph.content.image.tint.?;
    const front_ink = front_glyph.content.image.tint.?;
    try testing.expect(@max(rear_ink.r, rear_ink.g, rear_ink.b) - @min(rear_ink.r, rear_ink.g, rear_ink.b) <= 0.10);
    try testing.expect(front_ink.r - front_ink.b >= 0.35);
    const tab_surface = nodes[tab.index].style.background.?;
    const contrast = @import("theme.zig").contrast;
    try testing.expect(contrast(rear_ink, tab_surface) >= 4.5);
    try testing.expect(contrast(front_ink, tab_surface) >= 4.5);
}

test "workspace agent logo stack uses Kimi and Qwen for saved Graff models" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar","config":{"harness":"graff"}},
        \\ {"id":"b","title":"Maple","config":{"harness":"graff","model":"kimi/kimi-synthetic"}},
        \\ {"id":"c","title":"Juniper","config":{"harness":"graff","model":"codegraff/qwen-synthetic"}}]
    );
    h.a.splitOpening(.vertical, "b");
    h.a.splitOpening(.vertical, "c");
    h.t.settle(2);
    try testing.expectEqual(@as(usize, 0), h.a.models.items.len);

    // Three agents show two marks: the titled chat's and the first other
    // pane's.
    var qwen = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Juniper"), .@"maker-qwen", 1);
    defer qwen.deinit(testing.allocator);
    try expectStackContains(qwen.items, .@"graff-mark");
    for (qwen.items) |mark| {
        const image = h.t.ctx.nodes.items[mark.index].content.image;
        switch (mark.name) {
            .@"maker-kimi" => {
                try testing.expect(image.tint == null);
                try testing.expect(std.mem.indexOf(u8, image.source.encoded, "#1783FF") != null);
            },
            .@"maker-qwen" => try testing.expectEqual(ui.Color.hex(0x5945d0), image.tint.?),
            else => {},
        }
    }

    h.a.focusPane(1);
    h.t.settle(2);
    const kimi_tab = try BrandedTopTab.find(&h, "Maple");
    var kimi = try expectAgentTabStack(&h, kimi_tab, .@"maker-kimi", 1);
    defer kimi.deinit(testing.allocator);
    try expectStackContains(kimi.items, .@"graff-mark");
    const nodes = h.t.ctx.nodes.items;
    const kimi_image = nodes[kimi.items[1].index].content.image;
    try testing.expect(kimi_image.tint == null);
    try testing.expect(std.mem.indexOf(u8, kimi_image.source.encoded, "#1783FF") != null);
    const active_pill = nodes[kimi_tab.index];
    try testing.expectApproxEqAbs(active_pill.rect.h / 2, active_pill.style.radius, 0.1);
    // Kimi's blue dot sits at its artwork's right edge, where the mark
    // behind starts: the front mark is painted last, over the ring that
    // cuts it out, so the dot stays whole.
    const front = nodes[kimi.items[1].index].rect;
    const behind = nodes[kimi.items[0].index].rect;
    try testing.expect(front.x < behind.x);
    try testing.expect(kimi.items[1].index > kimi.items[0].index);
}

test "workspace agent logo stack uses the catalog maker after a Graff model switch" {
    const workspace = @import("workspace.zig");
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\ [{"id":"a","title":"Cedar","config":{"harness":"graff"}},
        \\  {"id":"b","title":"Maple","config":{"harness":"graff","model":"codegraff/kimi-synthetic"}}]
    );
    openBrandedTopTab(&h, "b");
    h.a.models_for = try testing.allocator.dupe(u8, "graff");
    try replace(&h.a.models,
        \\ [{"id":"codegraff/studio-balanced","label":"Studio Balanced","maker":"alibaba"}]
    );
    h.t.settle(2);

    const fallback = try BrandedTopTab.find(&h, "Maple");
    try testing.expect(workspace.setChatConfig(&h.a.chats, "b", "codegraff/studio-balanced", null, null, null));
    h.t.settle(2);
    const switched = try BrandedTopTab.find(&h, "Maple");
    try switched.expectMark(&h, "maker-qwen");
    try testing.expectApproxEqAbs(fallback.title.x, switched.title.x, 0.1);

    try testing.expect(workspace.setChatConfig(&h.a.chats, "b", "codegraff/kimi-synthetic", null, null, null));
    h.t.settle(2);
    try (try BrandedTopTab.find(&h, "Maple")).expectMark(&h, "maker-kimi");
}

test "workspace agent logo stack resolves Graff route separators and keeps native harness marks" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.t.resize(1440, 680);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Colon route","config":{"harness":"graff","model":"codegraff:qwen3-coder"}},
        \\ {"id":"b","title":"Slash variant","config":{"harness":"graff","model":"openrouter/moonshotai/kimi-synthetic:free"}},
        \\ {"id":"c","title":"Native harness","config":{"harness":"cursor","model":"kimi-synthetic"}},
        \\ {"id":"d","title":"Opaque route","config":{"harness":"graff","model":"alibaba:preview-synthetic"}}]
    );
    for ([_][]const u8{ "b", "c", "d" }) |id| openBrandedTopTab(&h, id);
    h.t.settle(1);

    try (try BrandedTopTab.find(&h, "Colon route")).expectMark(&h, "maker-qwen");
    try (try BrandedTopTab.find(&h, "Slash variant")).expectMark(&h, "maker-kimi");
    try (try BrandedTopTab.find(&h, "Native harness")).expectMark(&h, "cursor-mark");
    try (try BrandedTopTab.find(&h, "Opaque route")).expectMark(&h, "maker-qwen");
}

test "workspace agent logo stack follows the focused title and caps the marks at two" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\[{ "id":"a", "title":"Cedar", "config":{"harness":"graff"} },
        \\ { "id":"b", "title":"Maple", "config":{"harness":"claude-code"} },
        \\ { "id":"c", "title":"Juniper", "config":{"harness":"codex"} },
        \\ { "id":"d", "title":"Willow", "config":{"harness":"cursor"} },
        \\ { "id":"e", "title":"Fir", "config":{"harness":"devin"} }]
    );
    openBrandedTopTab(&h, "e");
    h.a.showTab(0);
    h.a.splitOpening(.vertical, "b");
    h.a.splitOpening(.vertical, "c");
    h.t.settle(2);

    // Three agents, two marks: the titled chat's and the first other
    // pane's (each pane keeps its own slot in this row).
    var three = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Juniper"), .@"openai-mark", 1);
    defer three.deinit(testing.allocator);
    try testing.expectEqual(@import("icons.zig").Name.@"graff-mark", three.items[0].name);

    h.a.splitOpening(.vertical, "d");
    h.t.settle(2);
    try testing.expectEqual(@as(usize, 4), h.a.tabs.layout().?.panes.items.len);
    var four = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Willow"), .@"cursor-mark", 1);
    defer four.deinit(testing.allocator);
    try testing.expectEqual(@import("icons.zig").Name.@"graff-mark", four.items[0].name);

    h.a.focusPane(0);
    h.t.settle(2);
    var active = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Cedar"), .@"graff-mark", 1);
    defer active.deinit(testing.allocator);
    h.press(@import("shortcuts.zig").zoom_pane);
    h.t.settle(2);
    try testing.expect(h.a.tabs.layout().?.zoomed);
    var zoomed = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Cedar"), .@"graff-mark", 1);
    defer zoomed.deinit(testing.allocator);
    for (zoomed.items, active.items) |mark, previous| try testing.expectEqual(previous.name, mark.name);
    h.press(@import("shortcuts.zig").zoom_pane);
    h.t.settle(2);
    try testing.expect(!h.a.tabs.layout().?.zoomed);
    h.a.showTab(1);
    h.t.settle(2);
    var parked = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Cedar"), .@"graff-mark", 1);
    defer parked.deinit(testing.allocator);
    for (parked.items, active.items) |mark, previous| try testing.expectEqual(previous.name, mark.name);
}

test "workspace agent logo stack ignores blank panes, duplicate brands, and parked pane tabs" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\[{ "id":"a", "title":"Cedar", "config":{"harness":"graff","model":"chatgpt-new/synthetic"} },
        \\ { "id":"b", "title":"Maple", "config":{"harness":"codex"} },
        \\ { "id":"c", "title":"Juniper", "config":{"harness":"claude-code"} },
        \\ { "id":"d", "title":"Willow", "config":{"harness":"cursor"} }]
    );
    h.a.splitOpening(.vertical, "b");
    h.a.splitOpening(.vertical, "c");
    h.a.addChatTab(false);
    h.a.openChat("d", null);
    h.t.settle(2);
    try testing.expectEqualStrings("c", h.a.tabs.layout().?.groups[2].items.items[0].chat.?);
    h.a.splitPane(.vertical);
    h.t.settle(2);
    try testing.expect(h.a.selected == null);

    var blank = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Willow"), .@"cursor-mark", 1);
    defer blank.deinit(testing.allocator);
    try expectStackContains(blank.items, .@"openai-mark");

    h.a.focusPane(2);
    h.a.showPaneTab(0);
    h.t.settle(2);
    var switched = try expectAgentTabStack(&h, try BrandedTopTab.find(&h, "Juniper"), .@"claude-mark", 1);
    defer switched.deinit(testing.allocator);
    try expectStackContains(switched.items, .@"openai-mark");
}

test "workspace agent logo stack shows the aggregate tooltip over the rear logo in fullscreen" {
    const caption = @import("window_chrome.zig");
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try replace(&h.a.chats,
        \\[{ "id":"a", "title":"Cedar", "config":{"harness":"graff"} },
        \\ { "id":"b", "title":"Maple", "config":{"harness":"codex"} },
        \\ { "id":"c", "title":"Juniper", "config":{"harness":"claude-code"} },
        \\ { "id":"d", "title":"Willow", "config":{"harness":"cursor"} }]
    );
    try replace(&h.a.sessions,
        \\[{ "chatId":"a", "status":"awaitingInput" }]
    );
    h.a.sessions.items[0].updated_ms = h.a.nowMs();
    openBrandedTopTab(&h, "d");
    h.a.showTab(0);
    h.a.splitOpening(.horizontal, "b");
    h.a.splitOpening(.horizontal, "c");
    h.a.setFullScreen(true);
    h.a.settings.setNumber("sidebarWidth", 380);
    h.a.view.sidebar_open = true;
    h.t.resize(760 + caption.trailing, 620);
    h.t.moveTo(650, 2);
    h.t.settle(2);
    try testing.expect(h.a.view.fs_top_peek);
    try testing.expectEqual(@as(usize, 1), h.a.view.strip.top_hidden);

    const tab = try BrandedTopTab.find(&h, "Juniper");
    var marks = try expectAgentTabStack(&h, tab, .@"claude-mark", 1);
    defer marks.deinit(testing.allocator);
    const front = h.t.ctx.nodes.items[marks.items[1].index].rect;
    const rear = h.t.ctx.nodes.items[marks.items[0].index].rect;
    const dot = try tab.attentionDot(&h);

    h.t.moveTo(front.x + front.w / 2, front.y + front.h / 2);
    h.t.advance(0.8);
    const front_tip = h.t.tooltipText() orelse return error.MissingFrontTileTooltip;
    try testing.expect(std.mem.startsWith(u8, front_tip, "Juniper · Needs you"));

    h.t.moveTo(dot.x + dot.w / 2, dot.y + dot.h / 2);
    h.t.advance(0.8);
    const dot_tip = h.t.tooltipText() orelse return error.MissingTopTabAttentionTooltip;
    try testing.expect(std.mem.startsWith(u8, dot_tip, "Cedar · Needs you"));

    const point: ui.Point = .{ .x = rear.x + rear.w / 2, .y = rear.y + rear.h / 2 };
    try testing.expect(h.t.ctx.nodes.items[tab.index].rect.contains(point));
    try testing.expect(!front.contains(point) and !dot.contains(point));
    h.t.moveTo(point.x, point.y);
    h.t.advance(0.8);
    const rear_tip = h.t.tooltipText() orelse return error.MissingRearTileTooltip;
    try testing.expect(std.mem.startsWith(u8, rear_tip, "Juniper · Needs you"));
}

fn workspaceSidebarFixture(h: *Harness) !void {
    h.a.settings.applyUiMode(.developer);
    h.a.settings.setText("sidebarLastActivity", "all");
    h.a.view.sidebar_open = true;
    h.a.view.sidebar_width = h.a.settings.sidebarWidth();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false}]
    );
    h.a.openChat("a", "local-project");
}

fn workspaceSidebarText(h: *Harness, label: []const u8) struct { count: usize, first: ?ui.Rect } {
    var count: usize = 0;
    var first: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| {
        if (node.rect.x >= h.a.view.sidebar_width or node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
        count += 1;
        if (first == null or first.?.y > node.rect.y) first = node.rect;
    }
    return .{ .count = count, .first = first };
}

fn openSidebarHeading(h: *Harness) ?ui.Rect {
    return workspaceSidebarText(h, "Open workspaces").first orelse workspaceSidebarText(h, "Open tabs").first orelse workspaceSidebarText(h, "Open panes").first;
}

test "sidebar workspace tree leaves ordinary tabs in the strip and preserves drafts" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try workspaceSidebarFixture(&h);
        h.a.newWorkspaceSession();
        h.a.openChat("b", "local-project");
        h.a.newWorkspaceSession();
        h.a.composer.set("Review the field notes");
        h.t.settle(1);
        h.snap(if (dark) "ordinary-tabs-dark-window" else "ordinary-tabs-light-window");
        try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);
        const alpha = h.topText("Alpha") orelse return error.MissingFirstTab;
        try testing.expect(h.topText("Beta") != null);
        try testing.expect(h.topText("New tab") != null);
        try testing.expectEqual(@as(usize, 1), workspaceSidebarText(&h, "Alpha").count);
        try testing.expectEqual(@as(usize, 1), workspaceSidebarText(&h, "Beta").count);
        try testing.expectEqual(@as(usize, 0), workspaceSidebarText(&h, "New session").count);
        try testing.expect(openSidebarHeading(&h) == null);
        h.t.click(alpha.x + 3, alpha.y + alpha.h / 2);
        h.t.settle(1);
        try testing.expectEqualStrings("a", h.a.selected orelse return error.MissingSelection);
        const draft = h.topText("New tab") orelse return error.MissingDraftTab;
        h.t.click(draft.x + 3, draft.y + draft.h / 2);
        h.t.settle(1);
        try testing.expectEqualStrings("Review the field notes", h.a.composer.text());
    }
}

test "workspace polish: one active split has one aligned row per pane" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try workspaceSidebarFixture(&h);
        h.a.splitOpening(.horizontal, "b");
        for ([_]bool{ false, true }) |fullscreen| {
            h.a.setFullScreen(fullscreen);
            h.a.view.sidebar_open = true;
            h.t.settle(1);
            const tree = try workspaceTreeBounds(&h.t, h.a.view.sidebar_width);
            try testing.expectEqual(@as(usize, 1), workspaceSidebarText(&h, "Open panes").count);
            for ([_][]const u8{ "Alpha", "Beta" }, 0..) |label, pane| {
                var count: usize = 0;
                var title: ui.Rect = undefined;
                for (h.t.ctx.nodes.items) |node| {
                    if (node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
                    if (!tree.contains(.{ .x = node.rect.x, .y = node.rect.y })) continue;
                    count += 1;
                    title = node.rect;
                }
                try testing.expectEqual(@as(usize, 1), count);
                try testing.expect(title.x <= tree.x + 44);
                h.t.click(title.x + 2, title.y + title.h / 2);
                h.t.settle(1);
                try testing.expectEqual(pane, h.a.tabs.layout().?.focus);
            }
        }
    }
}

test "workspace polish: shared title beginnings keep different endings in panes and history" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try workspaceSidebarFixture(&h);
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Review the new release notes for desktop","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Review the new release notes for mobile","spaceId":"local-project","archived":false}]
    );
    h.a.splitOpening(.horizontal, "b");
    h.t.settle(1);
    for ([_][]const u8{ "… desktop", "… mobile" }) |ending| {
        var matches: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or node.rect.x >= h.a.view.sidebar_width) continue;
            if (std.mem.endsWith(u8, node.content.text.str, ending)) matches += 1;
        }
        try testing.expectEqual(@as(usize, 2), matches);
    }
}

test "adaptive title keeps the different middle word in open panes and history" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try workspaceSidebarFixture(&h);
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Review the latest draft of desktop release notes","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Review the latest draft of mobile release notes","spaceId":"local-project","archived":false}]
    );
    h.a.settings.set(.sidebar_show_updated, true);
    for (h.a.chats.items) |*ch| ch.last_message_ms = h.a.nowMs() - 21 * std.time.ms_per_day;
    h.a.splitOpening(.horizontal, "b");
    for ([_]bool{ false, true }) |fullscreen| {
        h.a.setFullScreen(fullscreen);
        h.a.view.sidebar_open = true;
        h.t.settle(1);
        const tree = try workspaceTreeBounds(&h.t, h.a.view.sidebar_width);
        for ([_][]const u8{ "desktop", "mobile" }, [_][]const u8{ "a", "b" }, 0..) |word, id, pane| {
            var open: ?ui.Rect = null;
            var history: usize = 0;
            for (h.t.ctx.nodes.items) |node| {
                if (node.content != .text or node.rect.x >= h.a.view.sidebar_width) continue;
                const label = node.content.text.str;
                if (std.mem.indexOf(u8, label, word) == null) continue;
                // Both ends clipped makes the row look like a fragment.
                try testing.expectEqual(@as(usize, 1), std.mem.count(u8, label, "…"));
                try testing.expect(node.rect.x + node.rect.w <= h.a.view.sidebar_width + 0.5);
                if (tree.contains(.{ .x = node.rect.x, .y = node.rect.y })) {
                    try testing.expect(open == null);
                    open = node.rect;
                } else if (node.rect.y >= tree.y + tree.h) {
                    history += 1;
                }
            }
            const row = open orelse return error.MissingDistinctPaneTitle;
            try testing.expectEqual(@as(usize, 1), history);
            h.t.click(row.x + 2, row.y + row.h / 2);
            h.t.settle(1);
            try testing.expectEqual(pane, h.a.tabs.layout().?.focus);
            try testing.expectEqualStrings(id, h.a.selected orelse return error.MissingSelection);
        }
    }
}

test "adaptive title marks identical open panes by position without renaming chats" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try workspaceSidebarFixture(&h);
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Release notes","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Release notes","spaceId":"local-project","archived":false}]
    );
    h.a.splitOpening(.horizontal, "b");
    h.t.settle(1);
    const tree = try workspaceTreeBounds(&h.t, h.a.view.sidebar_width);
    for ([_][]const u8{ "Pane 1", "Pane 2" }, [_][]const u8{ "a", "b" }, 0..) |caption, id, pane| {
        const marks = workspaceSidebarText(&h, caption);
        try testing.expectEqual(@as(usize, 1), marks.count);
        const mark = marks.first.?;
        try testing.expect(tree.contains(.{ .x = mark.x, .y = mark.y }));
        try testing.expect(mark.x + mark.w <= tree.x + tree.w);
        for (h.t.ctx.a11y_items.items) |item| {
            if (item.role != .button or item.hidden or !item.enabled) continue;
            const row = h.t.ctx.rects.get(item.id) orelse continue;
            if (!row.contains(.{ .x = mark.x, .y = mark.y })) continue;
            if (std.mem.indexOf(u8, item.label, "Release notes") == null) continue;
            try testing.expect(std.mem.indexOf(u8, item.label, caption) != null);
            break;
        } else return error.MissingAccessiblePaneTitle;
        h.t.click(mark.x + 2, mark.y + mark.h / 2);
        h.t.settle(1);
        try testing.expectEqual(pane, h.a.tabs.layout().?.focus);
        try testing.expectEqualStrings(id, h.a.selected orelse return error.MissingSelection);
        try testing.expectEqualStrings("Release notes", h.a.findChat(id).?.title.?);
        // Both original titles still appear once in Open panes and once in history.
        try testing.expectEqual(@as(usize, 4), workspaceSidebarText(&h, "Release notes").count);
    }
}

test "sidebar workspace tree labels split panes without copying ordinary tabs" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try workspaceSidebarFixture(&h);
    h.a.splitPane(.horizontal);
    h.a.openChat("b", "local-project");
    h.a.newWorkspaceSession();
    h.t.settle(1);
    h.snap("open-workspaces-split");
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    const heading = workspaceSidebarText(&h, "Open workspaces").first orelse return error.MissingWorkspaceHeading;
    try testing.expectEqual(@as(usize, 0), workspaceSidebarText(&h, "New session").count);
    for ([_][]const u8{ "Alpha", "Beta" }) |label| {
        const rows = workspaceSidebarText(&h, label);
        try testing.expect(rows.count >= 2);
        try testing.expect(heading.y + heading.h <= rows.first.?.y);
    }
}

test "sidebar workspace tree labels fullscreen navigation and respects opt-out" {
    for ([_]bool{ true, false }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try workspaceSidebarFixture(&h);
        h.a.newWorkspaceSession();
        h.a.openChat("b", "local-project");
        h.a.newWorkspaceSession();
        h.a.view.full_screen = true;
        h.t.settle(1);
        h.snap(if (dark) "ordinary-tabs-dark-full" else "ordinary-tabs-light-full");
        const heading = openSidebarHeading(&h) orelse return error.MissingOpenTabsHeading;
        const alpha = workspaceSidebarText(&h, "Alpha");
        try testing.expectEqual(@as(usize, 2), alpha.count);
        try testing.expect(heading.y + heading.h <= alpha.first.?.y);
        h.t.click(alpha.first.?.x + 3, alpha.first.?.y + alpha.first.?.h / 2);
        h.t.settle(1);
        try testing.expectEqualStrings("a", h.a.selected orelse return error.MissingSelection);
        h.a.settings.toggleMovingPart(.open_workspaces_tree);
        h.t.settle(1);
        try testing.expect(openSidebarHeading(&h) == null);
        try testing.expectEqual(@as(usize, 1), workspaceSidebarText(&h, "Alpha").count);
    }
}

test "sidebar workspace tree honors explicit opt-in without changing Zen defaults" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try workspaceSidebarFixture(&h);
    h.a.newWorkspaceSession();
    h.a.openChat("b", "local-project");
    h.a.settings.applyUiMode(.zen);
    h.t.settle(1);
    try testing.expect(openSidebarHeading(&h) == null);
    try testing.expectEqual(@as(usize, 1), workspaceSidebarText(&h, "Beta").count);
    h.a.settings.toggleMovingPart(.open_workspaces_tree);
    h.t.settle(1);
    try testing.expect(openSidebarHeading(&h) != null);
    try testing.expectEqual(@as(usize, 2), workspaceSidebarText(&h, "Beta").count);
    h.a.settings.toggleMovingPart(.open_workspaces_tree);
    h.t.settle(1);
    try testing.expect(openSidebarHeading(&h) == null);
    try testing.expectEqual(@as(usize, 1), workspaceSidebarText(&h, "Beta").count);
}
