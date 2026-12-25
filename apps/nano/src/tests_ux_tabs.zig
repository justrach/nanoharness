//! What the tabs, the fullscreen bars and the title bar's buttons tell a
//! person: which keys reach which tab, which chat waits, and what a press
//! will do. Driven headlessly on made-up chats, projects and computers.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const strip = @import("view_tab_strip.zig");
const panels = @import("app_panels.zig");
const status_view = @import("view_status.zig");
const none = std.math.maxInt(u32);

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

/// Three chats of one project (tabs of one workspace) and one of another.
fn fourChats(h: *Harness) !void {
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false},
        \\ {"id":"d","deviceId":"remote","title":"Delta","spaceId":"remote-project","archived":false}]
    );
    for ([_][]const u8{ "b", "c", "d" }) |id| h.a.openChatInTab(id);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
}

fn waits(h: *Harness, comptime id: []const u8) !void {
    try replace(&h.a.sessions, "[{\"chatId\":\"" ++ id ++ "\",\"status\":\"awaitingInput\"}]");
    h.t.settle(1);
}

fn named(h: *Harness, prefix: []const u8) ?ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.startsWith(u8, item.label, prefix)) return item;
    return null;
}

fn rectOf(h: *Harness, item: ui.A11yItem) ui.Rect {
    return h.t.ctx.nodes.items[item.node_index].rect;
}

fn click(h: *Harness, r: ui.Rect) void {
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
}

/// `text` drawn in the window's top bar, at or right of `x`.
fn barText(h: *Harness, text: []const u8, x: f32) ?ui.Rect {
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (n.rect.y < 44 and n.rect.x >= x and std.mem.eql(u8, tx.str, text)) return n.rect,
        else => {},
    };
    return null;
}

test "ux tabs: Ctrl Tab's cards name the chat you are in, not New tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try fourChats(&h);
    h.a.openChatInTab("a");
    h.t.settle(1);
    try testing.expect(!h.t.hasText("New tab"));
    h.press(.{ .key = ui.Shortcut.tab, .ctrl = true });
    try testing.expect(@import("view_tab_cycle.zig").isOpen(&h.a, h.t.time));
    try testing.expect(!h.t.hasText("New tab"));
}

test "ux tabs: Ctrl and a number open the tab drawn at that place" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try fourChats(&h);
    h.a.openChatInTab("a");
    h.t.settle(1);
    // Drawn: Alpha, Beta, Gamma, Delta.
    h.press(.{ .key = '2', .ctrl = true });
    try testing.expectEqualStrings("b", h.a.selected.?);
    h.press(.{ .key = '3', .ctrl = true });
    try testing.expectEqualStrings("c", h.a.selected.?);
    h.press(.{ .key = '1', .ctrl = true });
    try testing.expectEqualStrings("a", h.a.selected.?);
    h.press(.{ .key = '4', .ctrl = true });
    try testing.expectEqualStrings("d", h.a.selected.?);
    // The first project's tabs are folded into one: Delta is the last.
    h.press(.{ .key = '9', .ctrl = true });
    try testing.expectEqualStrings("d", h.a.selected.?);
    // No tab at that place: nothing changes.
    h.press(.{ .key = '7', .ctrl = true });
    try testing.expectEqualStrings("d", h.a.selected.?);
}

test "ux tabs: the next and previous tab keys go round every open chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try fourChats(&h);
    for ([_][]const u8{ "a", "b", "c", "d", "a" }) |want| {
        h.press(.{ .key = ']', .cmd = true, .shift = true });
        try testing.expectEqualStrings(want, h.a.selected.?);
    }
    for ([_][]const u8{ "d", "c", "b", "a", "d" }) |want| {
        h.press(.{ .key = '[', .cmd = true, .shift = true });
        try testing.expectEqualStrings(want, h.a.selected.?);
    }
}

fn cycleActiveChats(key: u21, first: []const u8, second: []const u8) !void {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    // Only Alpha is open. The shortcuts must visit chats, not just open tabs.
    h.a.settings.setText("sidebarLastActivity", "all");
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"idle","deviceId":"local","title":"Idle","spaceId":"local-project","archived":false},
        \\ {"id":"old","deviceId":"local","title":"Archived","spaceId":"local-project","archived":true},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false},
        \\ {"id":"child","deviceId":"local","title":"Worker","spaceId":"local-project","parentChatId":"a","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false}]
    );
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"working"},{"chatId":"idle","status":"idle"},
        \\ {"chatId":"old","status":"working"},{"chatId":"b","status":"awaitingInput"},
        \\ {"chatId":"child","status":"awaitingInput"},{"chatId":"c","status":"working"}]
    );
    const now = h.a.nowMs();
    for (h.a.sessions.items) |*session| session.updated_ms = now;
    h.t.settle(1);
    const draft = "Keep this in Alpha";
    h.t.typeText(draft);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    const shortcut: ui.Shortcut = .{ .key = key, .cmd = true, .alt = true };
    for ([_][]const u8{ first, second }) |id| {
        h.press(shortcut);
        try testing.expectEqualStrings(id, h.a.selected.?);
        try testing.expectEqualStrings("", h.a.composer.text());
    }
    h.press(shortcut);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqualStrings(draft, h.a.composer.text());

    // Once the others finish, do not fall back to ordinary tab cycling.
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"working"},{"chatId":"b","status":"idle"},{"chatId":"c","status":"idle"}]
    );
    h.a.sessions.items[0].updated_ms = now;
    h.press(shortcut);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqualStrings(draft, h.a.composer.text());
}

test "ux next: next active chat wraps to the draft" {
    try cycleActiveChats(']', "b", "c");
}

test "ux next: previous active chat wraps and skips inactive chats" {
    try cycleActiveChats('[', "c", "b");
}

test "ux tabs: a tab's close takes a click anywhere in its last 32 points" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try fourChats(&h);
    h.a.openChatInTab("b");
    h.t.settle(1);
    const close = rectOf(&h, named(&h, "Close tab") orelse return error.MissingClose);
    try testing.expect(close.w >= 32);
    try testing.expect(close.h >= 28);
    h.t.click(close.x + 3, close.y + 3);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.splits.items[0].?.groups[0].count());
    try testing.expect(!std.mem.eql(u8, "b", h.a.selected.?));
}

/// The visible 5 pt dots in the fullscreen pane bars.
fn focusDots(h: *Harness, coloured: *bool) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (node.rect.w != 5 or node.rect.h != 5 or node.rect.y >= 44) continue;
        const bg = node.style.background orelse continue;
        if (bg.a == 0) continue;
        n += 1;
        if (bg.r != bg.g or bg.g != bg.b) coloured.* = true;
    }
    return n;
}

test "ux tabs: fullscreen marks the focused pane only in a split, in white" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.setFullScreen(true);
    h.t.settle(1);
    var coloured = false;
    try testing.expectEqual(@as(usize, 0), focusDots(&h, &coloured));
    h.a.splitOpening(.horizontal, "b");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), focusDots(&h, &coloured));
    try testing.expect(!coloured);
}

test "ux tabs: fullscreen's Tabs button says when a chat behind it needs you" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try fourChats(&h);
    h.a.openChatInTab("a");
    h.a.setFullScreen(true);
    try waits(&h, "b");
    const beside = named(&h, "Show tabs and controls") orelse return error.MissingTabs;
    try testing.expect(std.mem.indexOf(u8, beside.label, "needs you") != null);
    try waits(&h, "d");
    const parked = named(&h, "Show tabs and controls") orelse return error.MissingTabs;
    try testing.expect(std.mem.indexOf(u8, parked.label, "needs you") != null);
    // The chat on screen says so itself.
    try waits(&h, "a");
    const quiet = named(&h, "Show tabs and controls") orelse return error.MissingTabs;
    try testing.expectEqualStrings("Show tabs and controls", quiet.label);
}

test "ux tabs: the workspace tabs button stays quiet about the panes on screen" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitOpening(.horizontal, "b");
    try waits(&h, "b");
    h.t.moveTo(600, 500);
    h.t.settle(1);
    const button = named(&h, "Show workspace tabs") orelse return error.MissingWorkspaceTabs;
    try testing.expectEqualStrings("Show workspace tabs", button.label);
}

test "ux tabs: the closed sidebar's button says when a chat you can't see needs you" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.sidebar_open = false;
    try waits(&h, "b");
    const waiting = named(&h, "Show sidebar") orelse return error.MissingSidebarButton;
    try testing.expect(std.mem.indexOf(u8, waiting.label, "needs you") != null);
    h.a.view.sidebar_open = true;
    h.t.settle(1);
    try testing.expectEqualStrings("Hide sidebar", (named(&h, "Hide sidebar") orelse return error.MissingSidebarButton).label);
    // The chat on screen needs no pointing at.
    h.a.view.sidebar_open = false;
    try waits(&h, "a");
    try testing.expectEqualStrings("Show sidebar", (named(&h, "Show sidebar") orelse return error.MissingSidebarButton).label);
}

test "ux tabs: a tab that stands for three chats counts them and names the one that waits" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try fourChats(&h);
    try waits(&h, "b");
    const title = h.topText("Gamma") orelse return error.MissingFoldedTab;
    const count = h.topText("3") orelse return error.MissingChatCount;
    try testing.expect(count.x >= title.x + title.w);
    h.t.moveTo(1, 700);
    h.t.advance(0.1);
    h.t.moveTo(title.x + title.w / 2, title.y + title.h / 2);
    h.t.advance(0.8);
    const tip = h.t.tooltipText() orelse return error.MissingWaitingTooltip;
    try testing.expect(std.mem.startsWith(u8, tip, "Beta"));
    try testing.expect(std.mem.indexOf(u8, tip, "Needs you") != null);
}

/// How many tabs or rows drew `chat` as needing the person.
fn drawnWaiting(h: *Harness, chat: []const u8) usize {
    var list: std.ArrayList(status_view.Drawn) = .empty;
    defer list.deinit(testing.allocator);
    status_view.test_drawn = &list;
    h.t.frame();
    status_view.test_drawn = null;
    var n: usize = 0;
    for (list.items) |*d| if (d.surface == .tab and d.state == .needs_you and std.mem.eql(u8, d.chat(), chat)) {
        n += 1;
    };
    return n / @max(1, h.t.ctx.stats.passes);
}

test "ux tabs: the list of tabs keeps its tick whole and marks the chat that waits" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try fourChats(&h);
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha notes on a very long synthetic planning title","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false},
        \\ {"id":"d","deviceId":"remote","title":"Delta","spaceId":"remote-project","archived":false}]
    );
    h.a.openChatInTab("a");
    try waits(&h, "b");
    const before = drawnWaiting(&h, "b");
    strip.open(&h.a, .history, strip.active(&h.a), .{ .x = 500, .y = 6, .w = 34, .h = 28 });
    h.t.settle(1);
    try testing.expectEqual(before + 1, drawnWaiting(&h, "b"));
    var ticks: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .image => |im| if (im.source == .encoded and std.mem.eql(u8, im.source.encoded, @import("icons_svg").get("check"))) {
            var at = node.parent;
            while (at != none) : (at = h.t.ctx.nodes.items[at].parent) {
                const row = h.t.ctx.nodes.items[at];
                if (!row.style.control or row.rect.h != 32) continue;
                ticks += 1;
                try testing.expect(node.rect.x + node.rect.w <= row.rect.x + row.rect.w - 7.5);
                break;
            }
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), ticks);
}

test "ux tabs: a tab's second line uses the model's name" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false,"config":{"harness":"graff","model":"openai/synthetic-fast"}}]
    );
    if (h.a.models_for.len > 0) testing.allocator.free(h.a.models_for);
    h.a.models_for = try testing.allocator.dupe(u8, "graff");
    try replace(&h.a.models,
        \\[{"id":"openai/synthetic-fast","label":"Cedar 4"}]
    );
    h.t.settle(1);
    try testing.expect(h.topText("Cedar 4") != null);
    try testing.expect(h.topText("openai/synthetic-fast") == null);
}

test "ux tabs: fullscreen calls this computer what the title bar calls it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.setFullScreen(true);
    h.t.settle(1);
    try testing.expect(barText(&h, strip.deviceLabel(&h.a, "local"), 0) != null);
    try testing.expect(barText(&h, "Studio", 0) == null);
}

test "ux tabs: opening diffs again shows the open Changes tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    panels.addDiffsTab(&h.a);
    @import("app_browser.zig").openBlank(&h.a);
    @import("app_browser.zig").settleFrame(&h.a);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    panels.addDiffsTab(&h.a);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.panels.active);
    try testing.expect(h.a.panels.host_open);
}

test "ux tabs: the side panel's menu prints no key beside its New tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    panels.addDiffsTab(&h.a);
    strip.open(&h.a, .panel, .host, .{ .x = 800, .y = 6, .w = 40, .h = 28 });
    h.t.settle(1);
    var label: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (n.rect.y > 44 and std.mem.eql(u8, tx.str, "New tab")) {
            label = n.rect;
        },
        else => {},
    };
    const row = label orelse return error.MissingNewTabRow;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => {
            const beside = n.rect.x >= row.x + row.w and n.rect.x < row.x + 200 and @abs(n.rect.y + n.rect.h / 2 - row.y - row.h / 2) < 4;
            // The page under the menu may have words at that height too.
            if (beside and inMenu(&h, n.parent)) return error.KeyBesideNewTab;
        },
        else => {},
    };
}

fn inMenu(h: *Harness, from: u32) bool {
    var at = from;
    while (at != none) : (at = h.t.ctx.nodes.items[at].parent) if (h.t.ctx.nodes.items[at].style.layer == 5) return true;
    return false;
}

test "ux tabs: fullscreen's side panel counts its tabs and closes only the one on screen" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    panels.addDiffsTab(&h.a);
    @import("app_browser.zig").openBlank(&h.a);
    @import("app_browser.zig").settleFrame(&h.a);
    h.a.setFullScreen(true);
    h.t.settle(1);
    const list = named(&h, "2 open tabs") orelse return error.MissingTabCount;
    click(&h, rectOf(&h, list));
    try testing.expectEqual(@as(?strip.Menu, .panel), h.a.view.strip.menu);
    h.a.view.strip.menu = null;
    h.t.settle(1);
    const close = named(&h, "Close tab") orelse return error.MissingCloseTab;
    try testing.expect(rectOf(&h, close).w >= 32);
    click(&h, rectOf(&h, close));
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    try testing.expect(h.a.panels.host_open);
    try testing.expect(named(&h, "2 open tabs") == null);
}

test "ux tabs: the side panel's button stays put when the panel closes" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    panels.addDiffsTab(&h.a);
    h.t.settle(1);
    const open = rectOf(&h, named(&h, "Toggle side panel") orelse return error.MissingPanelButton);
    click(&h, open);
    try testing.expect(!h.a.panels.host_open);
    const closed = rectOf(&h, named(&h, "Toggle side panel") orelse return error.MissingPanelButton);
    try testing.expectApproxEqAbs(open.x, closed.x, 0.5);
    // A second press in the same spot brings it back.
    click(&h, open);
    try testing.expect(h.a.panels.host_open);
}

test "ux tabs: the Changes tab says which project it shows" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    panels.addDiffsTab(&h.a);
    h.t.settle(1);
    const title = barText(&h, strip.title(&h.a, .host), 0) orelse return error.MissingChangesTab;
    try testing.expect(barText(&h, "fieldnotes", title.x - 2) != null);
}

test "ux tabs: the closed sidebar's button costs the same few looks however many chats there are" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    // A made-up history: every chat has a finished run, one a question.
    const many = 1500;
    var chats: std.ArrayList(u8) = .empty;
    var sessions: std.ArrayList(u8) = .empty;
    for (0..many) |i| {
        const lead: []const u8 = if (i == 0) "[" else ",";
        try chats.print(ar, "{s}{{\"id\":\"made-up-chat-{d:0>6}\",\"deviceId\":\"local\",\"title\":\"Chat {d}\",\"spaceId\":\"local-project\",\"archived\":false}}", .{ lead, i, i });
        try sessions.print(ar, "{s}{{\"chatId\":\"made-up-chat-{d:0>6}\",\"status\":\"{s}\"}}", .{ lead, i, if (i + 1 == many) "awaitingInput" else "idle" });
    }
    try chats.append(ar, ']');
    try sessions.append(ar, ']');
    try replace(&h.a.chats, chats.items);
    try replace(&h.a.sessions, sessions.items);
    const clock = std.Io.Clock.awake;
    // Looking each chat's run up, one after another.
    var slow: status_view.Loudest = .{};
    const start = clock.now(testing.io).toNanoseconds();
    for (h.a.chats.items) |ch| slow.take(&h.a, ch.id);
    const between = clock.now(testing.io).toNanoseconds();
    const fast = strip.rendering.sidebarState(ar, &h.a);
    const end = clock.now(testing.io).toNanoseconds();
    try testing.expectEqual(slow.state, fast.state);
    try testing.expectEqualStrings(slow.chat.?, fast.chat.?);
    try testing.expect(between - start > 5 * (end - between));
}

test "ux tabs: a chat opened in a split has the keyboard at once, and its question shows" {
    for ([_]bool{ true, false }) |from_palette| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        if (from_palette) {
            h.press(.{ .key = 'k', .cmd = true });
            h.t.typeText("Beta");
            h.t.settle(0.3);
            h.press(.{ .key = 'd', .cmd = true });
        } else h.a.splitOpening(.horizontal, "b");
        h.t.settle(1);
        try testing.expectEqualStrings("b", h.a.selected.?);
        try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
        const asked = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"reset":[{"id":"ask","role":"assistant","parts":[{"kind":"input","requestId":"tides","resolved":false,"questions":[
            \\{"id":"table","header":"Tides","question":"Which synthetic tide table should it read?","options":["Winter","Summer"]}]}]}]}
        , .{});
        defer asked.deinit();
        try h.a.transcript.apply(asked.value);
        h.t.settle(1);
        try testing.expect(h.t.containsText("Which synthetic tide table should it read?"));
        try testing.expect(h.t.hasText("Winter"));
    }
}
