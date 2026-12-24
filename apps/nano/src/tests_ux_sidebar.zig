//! The sidebar, driven as a person would under nanoui's Tester. Made-up
//! chats, projects and computers only.
const std = @import("std");
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const sidebar = @import("view_sidebar.zig");
const search = @import("view_sidebar_search.zig");

const testing = std.testing;

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

/// Zen's one list, one line a row, whatever the dates.
fn zen(h: *Harness) void {
    h.a.settings.applyUiMode(.zen);
    h.a.settings.set(.sidebar_compact, true);
    h.a.settings.setText("sidebarLastActivity", "all");
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    // Where Search is comes from the layout before.
    h.t.frame();
}

/// The sidebar's button called `label`.
fn button(h: *Harness, label: []const u8) ?struct { id: u64, rect: ui.Rect } {
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role != .button or !std.mem.eql(u8, item.label, label)) continue;
        const node = h.t.ctx.node(item.node_index);
        if (node.rect.x < sidebar.widthOf(&h.a)) return .{ .id = node.id, .rect = node.rect };
    }
    return null;
}

/// What the button with the keys is called.
fn focused(h: *Harness) []const u8 {
    for (h.t.ctx.a11y_items.items) |item| {
        if (h.t.ctx.node(item.node_index).id == h.t.ctx.focus) return item.label;
    }
    return "";
}

fn iconIn(h: *Harness, box: ui.Rect, comptime name: []const u8) bool {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .image => |image| if (box.contains(.{ .x = node.rect.x + node.rect.w / 2, .y = node.rect.y + node.rect.h / 2 }) and
            image.source == .encoded and std.mem.eql(u8, image.source.encoded, @import("icons_svg").get(name))) return true,
        else => {},
    };
    return false;
}

/// The text drawn first inside `box`, a row's title.
fn textIn(h: *Harness, box: ui.Rect) ?struct { str: []const u8, rect: ui.Rect } {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (box.contains(.{ .x = node.rect.x + 1, .y = node.rect.y + node.rect.h / 2 })) return .{ .str = text.str, .rect = node.rect },
        else => {},
    };
    return null;
}

test "ux sidebar: a long title keeps its first words beside one that begins the same" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Move color tokens to OKLCH","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Move nightly checks to the spare machine","spaceId":"local-project","archived":false}]
    );
    zen(&h);
    for ([_][]const u8{ "Move color tokens to OKLCH", "Move nightly checks to the spare machine" }, [_][]const u8{ "Move color", "Move nightly" }) |title, start| {
        const row = button(&h, title) orelse return error.MissingRow;
        const shown = textIn(&h, row.rect) orelse return error.MissingTitle;
        try testing.expect(std.mem.startsWith(u8, shown.str, start));
    }
}

test "ux sidebar: two titles with one long beginning are still told apart" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const titles = [_][]const u8{ "Write the quarterly field report for the north coast", "Write the quarterly field report for the south coast" };
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Write the quarterly field report for the north coast","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Write the quarterly field report for the south coast","spaceId":"local-project","archived":false}]
    );
    zen(&h);
    for (titles, [_][]const u8{ "north", "south" }) |title, word| {
        const row = button(&h, title) orelse return error.MissingRow;
        const shown = textIn(&h, row.rect) orelse return error.MissingTitle;
        try testing.expect(std.mem.indexOf(u8, shown.str, word) != null);
    }
}

test "ux sidebar: Back goes to the chat before, not to an empty tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false}]
    );
    // Beta's project has a workspace of its own; Gamma joins Alpha's.
    h.a.openChatInTab("b");
    h.a.openChatInTab("c");
    h.a.goBack();
    try testing.expectEqualStrings("b", h.a.selected orelse return error.EmptyTab);
    h.a.goBack();
    try testing.expectEqualStrings("a", h.a.selected orelse return error.EmptyTab);
    h.a.goForward();
    try testing.expectEqualStrings("b", h.a.selected orelse return error.EmptyTab);
    h.a.goForward();
    try testing.expectEqualStrings("c", h.a.selected orelse return error.EmptyTab);
    try testing.expect(!h.a.canGoForward());
    // One already open is one step too, and the open one is none.
    h.a.openChatInTab("a");
    h.a.openChatInTab("a");
    h.a.goBack();
    try testing.expectEqualStrings("c", h.a.selected orelse return error.EmptyTab);
}

test "ux sidebar: an empty page opened on purpose is a place Back returns to" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    h.a.openChatInTab("b");
    h.a.goBack();
    try testing.expect(h.a.selected == null);
    h.a.goBack();
    try testing.expectEqualStrings("a", h.a.selected orelse return error.EmptyTab);
}

test "ux sidebar: search finds a chat by its computer and says where it is" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    zen(&h);
    const at = h.a.view.search_anchor orelse return error.MissingSearch;
    h.t.click(at.x + at.w / 2, at.y + at.h / 2);
    h.t.settle(0.4);
    h.t.typeText("build box");
    h.t.settle(0.4);
    const ids = try search.ids(&h.a, testing.allocator);
    defer testing.allocator.free(ids);
    try testing.expectEqual(@as(usize, 1), ids.len);
    try testing.expectEqualStrings("b", ids[0]);
    try testing.expect(h.t.hasText("1 result"));
    // The name doesn't have the words, so the row shows what does.
    try testing.expect(h.t.hasText("Beta"));
    try testing.expect(h.t.containsText("@ Build box"));
}

test "ux sidebar: search by branch shows the branch" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.chats.items[1].branch = "harbour-survey";
    zen(&h);
    const at = h.a.view.search_anchor orelse return error.MissingSearch;
    h.t.click(at.x + at.w / 2, at.y + at.h / 2);
    h.t.settle(0.4);
    try testing.expect(!h.t.containsText("harbour-survey"));
    h.t.typeText("survey");
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("1 result"));
    try testing.expect(h.t.containsText("harbour-survey"));
}

test "ux sidebar: a match far into a long title keeps the first words" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Compare the harbour sensor readings with last winter tide tables","spaceId":"local-project","archived":false}]
    );
    zen(&h);
    const at = h.a.view.search_anchor orelse return error.MissingSearch;
    h.t.click(at.x + at.w / 2, at.y + at.h / 2);
    h.t.settle(0.4);
    h.t.typeText("tables");
    h.t.settle(0.4);
    const row = button(&h, "Compare the harbour sensor readings with last winter tide tables") orelse return error.MissingResult;
    const shown = textIn(&h, row.rect) orelse return error.MissingTitle;
    try testing.expect(std.mem.startsWith(u8, shown.str, "Compare"));
    try testing.expect(std.mem.endsWith(u8, shown.str, "tables"));
}

test "ux sidebar: a chat with a question comes first until it is answered" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    zen(&h);
    const Order = struct {
        fn betaFirst(t: *Harness) !bool {
            const alpha = button(t, "Alpha") orelse return error.MissingAlpha;
            const beta = button(t, "Beta") orelse return error.MissingBeta;
            return beta.rect.y < alpha.rect.y;
        }
    };
    try testing.expect(!try Order.betaFirst(&h));
    try replace(&h.a.sessions,
        \\[{"chatId":"b","status":"awaitingInput"}]
    );
    h.t.settle(0.5);
    try testing.expect(try Order.betaFirst(&h));
    // The list stays flat: no heading for it.
    try testing.expect(!h.t.hasText("Needs you"));
    // ⌘1 and the rows agree on which chat is first.
    try testing.expectEqualStrings("b", sidebar.visibleSessionIds(&h.t.ctx, &h.a)[0]);
    try replace(&h.a.sessions,
        \\[{"chatId":"b","status":"idle"}]
    );
    h.t.settle(0.5);
    try testing.expect(!try Order.betaFirst(&h));
}

test "ux sidebar: the next chat that needs you is found outside the project shown" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    zen(&h);
    h.a.setSpaceFilter("local-project");
    try replace(&h.a.sessions,
        \\[{"chatId":"b","status":"awaitingInput"}]
    );
    h.t.settle(0.5);
    try testing.expect(button(&h, "Beta") == null);
    h.press(.{ .key = 'j', .cmd = true, .shift = true });
    try testing.expectEqualStrings("b", h.a.selected orelse return error.NoChat);
    // The person's filter is still theirs.
    try testing.expectEqualStrings("local-project", h.a.view.filter orelse return error.FilterLost);
}

test "ux sidebar: Pull requests with no chat open says what it needs and leaves the message box alone" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    zen(&h);
    try testing.expect(h.a.selected == null);
    try h.t.clickText("Pull requests");
    h.t.settle(1);
    try testing.expect(h.t.containsText("Open a repository session to browse GitHub."));
    h.t.typeText("tide tables");
    h.t.settle(0.2);
    try testing.expectEqualStrings("tide tables", h.a.composer.text());
    // The first chat opened after it is the one it shows.
    h.a.composer.set("");
    h.a.openChatInTab("a");
    h.t.settle(0.5);
    try testing.expectEqualStrings("a", h.a.panels.github_repository.owner orelse return error.NoOwner);
    try testing.expect(!h.t.containsText("Open a repository session to browse GitHub."));
}

test "ux sidebar: a chat on a computer that is offline says so" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    for (h.a.devices.items) |*device| device.last_seen_ms = h.a.nowMs() - 5 * std.time.ms_per_min - 20 * std.time.ms_per_s;
    zen(&h);
    const row = button(&h, "Beta") orelse return error.MissingRow;
    try testing.expect(iconIn(&h, row.rect, "wifi-off"));
    try testing.expect(!iconIn(&h, row.rect, "remote-server"));
    // This computer never is, whatever its last report says.
    const here = button(&h, "Alpha") orelse return error.MissingRow;
    try testing.expect(!iconIn(&h, here.rect, "wifi-off"));
    const title = textIn(&h, row.rect) orelse return error.MissingTitle;
    h.t.moveTo(title.rect.x + 5, title.rect.y + title.rect.h / 2);
    h.t.advance(0.9);
    try testing.expect(h.t.containsText("Build box is offline, last seen 5m ago"));
    h.t.moveTo(700, 300);
    for (h.a.devices.items) |*device| device.last_seen_ms = h.a.nowMs();
    h.t.settle(1);
    const back = button(&h, "Beta") orelse return error.MissingRow;
    try testing.expect(iconIn(&h, back.rect, "remote-server"));
    try testing.expect(!h.t.containsText("is offline"));
}

test "ux sidebar: opening a second chat of a project doesn't add a list above the projects" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false}]
    );
    h.a.settings.applyUiMode(.developer);
    h.a.settings.setText("sidebarLastActivity", "all");
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    const before = button(&h, "Beta") orelse return error.MissingRow;
    h.a.openChatInTab("b");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.panes.items.len);
    try testing.expect(!h.t.hasText("Open tabs"));
    const after = button(&h, "Beta") orelse return error.MissingRow;
    try testing.expectApproxEqAbs(before.rect.y, after.rect.y, 0.5);
    // Asked for, or in fullscreen, where no strip shows the tabs, it is there.
    h.a.view.full_screen = true;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Open tabs"));
    h.a.view.full_screen = false;
    @import("tests_ui_tab_strip.zig").optInWorkspaceTree(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Open tabs"));
}

test "ux sidebar: a row the keys are on shows its buttons, in Tab's order, without moving its title" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    zen(&h);
    h.t.moveTo(700, 300);
    h.t.settle(0.2);
    const alpha = button(&h, "Alpha") orelse return error.MissingRow;
    const beta = button(&h, "Beta") orelse return error.MissingRow;
    const title = textIn(&h, beta.rect) orelse return error.MissingTitle;
    try testing.expect(button(&h, "Archive chat") == null);
    h.t.ctx.focus = alpha.id;
    h.t.frame();
    for (0..4) |_| {
        h.t.key(.tab);
        if (h.t.ctx.focus == beta.id) break;
    } else return error.MissingFocusedRow;
    h.t.settle(0.3);
    const archive = button(&h, "Archive chat") orelse return error.MissingArchive;
    const more = button(&h, "Chat options") orelse return error.MissingOptions;
    for ([_]ui.Rect{ archive.rect, more.rect }) |r| {
        try testing.expect(r.y >= beta.rect.y - 0.5 and r.y + r.h <= beta.rect.y + beta.rect.h + 0.5);
    }
    const still = textIn(&h, beta.rect) orelse return error.MissingTitle;
    try testing.expectApproxEqAbs(title.rect.x, still.rect.x, 0.01);
    try testing.expectApproxEqAbs(title.rect.y, still.rect.y, 0.01);
    h.t.key(.tab);
    try testing.expectEqualStrings("Archive chat", focused(&h));
    h.t.key(.tab);
    try testing.expectEqualStrings("Chat options", focused(&h));
    h.t.key(.enter);
    h.t.settle(0.3);
    try testing.expect(h.a.view.chat_menu.open);
    try testing.expectEqualStrings("b", h.a.view.chat_menu.id.items);
}

test "ux sidebar: a row the keys reach past the fold scrolls into view" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    try text.appendSlice(testing.allocator, "[{\"id\":\"a\",\"deviceId\":\"local\",\"title\":\"Alpha\",\"spaceId\":\"local-project\",\"archived\":false}");
    for (0..60) |i| try text.print(testing.allocator, ",{{\"id\":\"n{d}\",\"deviceId\":\"local\",\"title\":\"Note {d}\",\"spaceId\":\"local-project\",\"archived\":false}}", .{ i, i });
    try text.append(testing.allocator, ']');
    try replace(&h.a.chats, text.items);
    zen(&h);
    const first = button(&h, "Note 0") orelse return error.MissingRow;
    h.t.ctx.focus = first.id;
    h.t.frame();
    for (0..160) |_| {
        h.t.key(.tab);
        if (std.mem.eql(u8, focused(&h), "Note 40")) break;
    } else return error.NeverReached;
    h.t.settle(0.3);
    const row = button(&h, "Note 40") orelse return error.MissingRow;
    try testing.expectEqual(row.id, h.t.ctx.focus);
    const list = for (h.t.ctx.nodes.items) |node| {
        if (node.style.scroll and node.style.scroll_edge_fade == 16 and node.rect.x < sidebar.widthOf(&h.a)) break node.rect;
    } else return error.MissingList;
    try testing.expect(row.rect.y >= list.y and row.rect.y + row.rect.h <= list.y + list.h);
}

test "ux sidebar: the theme button is a sun or a moon while the theme follows the system" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    zen(&h);
    @import("view_settings_appearance.zig").applySystemDefault(&h.a);
    h.t.settle(0.5);
    const theme_button = button(&h, "Switch theme") orelse return error.MissingThemeButton;
    try testing.expect(!iconIn(&h, theme_button.rect, "monitor"));
    try testing.expect(iconIn(&h, theme_button.rect, "sun") or iconIn(&h, theme_button.rect, "moon"));
}

test "ux sidebar: a chat's menu prints the archive key only for the open chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    zen(&h);
    const menu = @import("view_chat_menu.zig");
    var badge_buf: [64]u8 = undefined;
    const badge = @import("view_menu_kit.zig").bindingBadge(&badge_buf, &h.a.settings, "archiveSession");
    try testing.expect(badge.len > 0);
    for ([_][]const u8{ "a", "b" }, [_]bool{ true, false }) |id, prints| {
        menu.open(&h.a, id, .{ .x = 400, .y = 200 });
        h.t.settle(0.3);
        const archive = h.t.findText("Archive") orelse return error.MissingArchive;
        var key = false;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or node.rect.x <= archive.x + archive.w or node.rect.x > 400 + 216) continue;
            if (std.mem.indexOf(u8, badge, node.content.text.str) == null) continue;
            if (@abs(node.rect.y + node.rect.h / 2 - archive.y - archive.h / 2) < 3) key = true;
        }
        try testing.expectEqual(prints, key);
        h.press(.{ .key = ui.Shortcut.escape });
        try testing.expect(!h.a.view.chat_menu.open);
    }
}

test "ux sidebar: deleting a chat with its own copy of the project says its work is there" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","cwd":"/synthetic/fieldnotes","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","cwd":"/synthetic/fieldnotes/.graff/worktrees/amber-fern","archived":false}]
    );
    const menu = @import("view_chat_menu.zig");
    menu.deleteChat(&h.a, "b");
    h.t.settle(0.5);
    try testing.expect(h.t.containsText("will be permanently deleted."));
    try testing.expect(h.t.containsText("Anything not merged back stays only there."));
    menu.deleteChat(&h.a, "a");
    h.t.settle(0.5);
    try testing.expect(h.t.containsText("will be permanently deleted."));
    try testing.expect(!h.t.containsText("merged back"));
}
