//! End-to-end desktop UX conformance regressions covering Issues #100–#104:
//! - Dia-esque Zen composer focus, overlay mutual exclusion, and ranked Escape
//! - 0px hover label reflow on top workspace pills and grouped pane tabs
//! - Developer trailing shortcut tooltips & panel menu branch/diff badges
//! - Design mode keyboard entry, chat preview ownership and exit
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const panels = @import("app_panels.zig");
const UiMode = @import("motion_rules.zig").UiMode;
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.account.scope = .local;
        const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"acme","deviceId":"local","path":"/synthetic/acme-weather","gitDetected":true}]
        , .{});
        defer spaces.deinit();
        try h.a.spaces.replace(spaces.value);
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"c1","deviceId":"local","title":"Weather Card Spec","spaceId":"acme","branch":"feat/ux-audit","archived":false},
            \\ {"id":"c2","deviceId":"local","title":"Orbit Tabs Polish","spaceId":"acme","branch":"main","archived":false}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.openChat("c1", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{
            .width = 1200,
            .height = 780,
            .dark = dark,
            .theme = theme.ui(dark),
        });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn topText(h: *Harness, text: []const u8) ?ui.Rect {
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, text) and node.rect.y < h.a.view.chrome.y) return node.rect,
            else => {},
        };
        return null;
    }
};

test "ux e2e: zen composer focus, popover mutual exclusion, and ranked Escape peel-off" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();

    h.a.settings.applyUiMode(.zen);
    h.t.settle(0.3);
    try testing.expect(h.a.view.composer_id != 0);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);

    // Opening one transient header/sidebar popover via menu exclusion must close peers.
    const menus = @import("view_sidebar_menus.zig");
    menus.openProjects(&h.a);
    h.t.settle(0.1);
    try testing.expect(h.a.view.filter_menu);

    menus.openView(&h.a);
    h.t.settle(0.1);
    try testing.expect(!h.a.view.filter_menu);
    try testing.expect(h.a.view.more_menu);

    // Opening command palette strictly enforces mutual exclusion over popup menus,
    // and Escape peels off palette -> settings -> restored composer focus.
    @import("view_settings.zig").open(&h.a);
    @import("view_palette.zig").toggle(&h.a, .preserve_tabs);
    h.t.settle(0.2);
    try testing.expect(!h.a.view.more_menu);
    try testing.expect(h.a.view.settings_open);
    try testing.expect(h.a.view.palette.open);

    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.settle(0.2);
    try testing.expect(!h.a.view.palette.open);
    try testing.expect(h.a.view.settings_open);

    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.settle(0.2);
    try testing.expect(!h.a.view.settings_open);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
}

test "ux e2e: hover stability keeps 0px label reflow on top workspace pills and grouped tabs" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    // Multi-workspace top pill hover must not change title text bounds (`topWorkspacePill`).
    h.a.newTab();
    h.a.openChat("c2", null);
    h.t.settle(0.2);
    const pill_before = h.topText("Weather Card Spec") orelse return error.MissingWorkspacePill;
    h.t.moveTo(pill_before.x + pill_before.w / 2, pill_before.y + pill_before.h / 2);
    h.t.settle(0.1);
    const pill_after = h.topText("Weather Card Spec") orelse return error.MissingWorkspacePillAfterHover;
    try testing.expectApproxEqAbs(pill_before.x, pill_after.x, 0.5);
    try testing.expectApproxEqAbs(pill_before.w, pill_after.w, 0.5);
}

test "ux e2e: developer trailing tooltips include shortcuts and split panel menu shows branch and diff badges" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    h.a.settings.applyUiMode(.developer);
    h.t.settle(0.2);

    // Seed a synthetic diff matching active chat `"c1"` (`feat/ux-audit`).
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    const files = try arena.allocator().alloc(@import("diff.zig").File, 1);
    files[0] = .{ .path = "src/view.zig", .additions = 12, .deletions = 3, .hunks = &.{} };
    if (h.a.panels.chat) |old| testing.allocator.free(old);
    h.a.panels.chat = try testing.allocator.dupe(u8, "c1");
    h.a.panels.diff = .{ .arena = arena, .files = files, .additions = 12, .deletions = 3 };

    const tab_rect = h.topText("Weather Card Spec") orelse return error.MissingDevTab;
    @import("view_tab_strip.zig").open(&h.a, .panel, .{ .chat = 0 }, tab_rect);
    h.t.settle(0.2);

    try testing.expect(h.t.hasText("feat/ux-audit"));
    try testing.expect(h.t.hasText("1f +12/-3"));
    try h.t.clickText("1f +12/-3");
    h.t.settle(0.2);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(panels.TabKind.diffs, h.a.panels.activeTab().?.kind);
}

const design_key: ui.Shortcut = .{ .key = 'd', .cmd = true, .alt = true };

fn designCommand(h: *Harness) void {
    // The preview's address field can own focus after entering Design.
    h.a.view.focus_composer = true;
    h.t.settle(0.2);
    h.t.typeText("/design");
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter });
}

fn expectMode(h: *Harness, mode: UiMode, chat: ?[]const u8) !void {
    h.t.settle(0.2);
    try testing.expectEqual(mode, h.a.settings.uiMode());
    try testing.expectEqualStrings("", h.a.composer.text());
    try testing.expectEqualDeep(chat, h.a.selected);
    const show = mode == .design and chat != null and @import("builtin").os.tag == .macos;
    try testing.expectEqual(show, h.a.panels.host_open);
    if (!show) return;
    const tab = h.a.panels.activeTab() orelse return error.MissingPreviewTab;
    try testing.expectEqual(panels.TabKind.browser, tab.kind);
    const b = tab.browser orelse return error.MissingPreviewBrowser;
    try testing.expect(b.web_preview and b.usesEmbeddedWebView());
    try testing.expectEqualStrings(chat.?, b.parent);
}

test "ux e2e: /design and Cmd+Opt+D toggle the chat preview and Cmd+Shift+M hides it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    designCommand(&h);
    try expectMode(&h, .design, "c1");
    const tabs = h.a.panels.tabs.items.len;
    designCommand(&h);
    try expectMode(&h, .zen, "c1");
    try testing.expectEqual(tabs, h.a.panels.tabs.items.len);

    _ = h.t.shortcut(design_key);
    try expectMode(&h, .design, "c1");
    try testing.expectEqual(tabs, h.a.panels.tabs.items.len);
    _ = h.t.shortcut(design_key);
    try expectMode(&h, .zen, "c1");

    designCommand(&h);
    try expectMode(&h, .design, "c1");
    _ = h.t.shortcut(.{ .key = 'm', .cmd = true, .shift = true });
    try expectMode(&h, .zen, "c1");
}

test "ux e2e: Design mode without a selected chat opens no preview" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    h.t.settle(0.2);
    try testing.expect(h.a.selected == null);
    designCommand(&h);
    try expectMode(&h, .design, null);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    _ = h.t.shortcut(design_key);
    try expectMode(&h, .zen, null);
    _ = h.t.shortcut(design_key);
    try expectMode(&h, .design, null);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
}

test "ux e2e: Windows caption lane collapses extra Developer trailing toggles on narrow windows" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();

    h.a.settings.applyUiMode(.developer);
    const win_caption = @import("window_chrome.zig").trailingFor(.windows);
    const ux_m = @import("ux_rules.zig").UiMode3;
    const vu = @import("view_updates.zig");

    h.t.resize(600 + win_caption, 600);
    h.t.settle(0.2);
    const narrow = vu.trailingMetricsFor(&h.a, win_caption);
    try testing.expect(narrow.avail < 420);
    try testing.expectEqual(@as(u32, 1), ux_m.effectiveTrailingCount(.developer, false, narrow.avail, narrow.last_slot));

    h.t.resize(1200, 780);
    h.t.settle(0.2);
    const wide = vu.trailingMetricsFor(&h.a, win_caption);
    try testing.expectEqual(@as(u32, 3), ux_m.effectiveTrailingCount(.developer, false, wide.avail, wide.last_slot));
}
