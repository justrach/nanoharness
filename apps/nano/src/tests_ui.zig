//! The window driven as a person would, headlessly (nanoui's Tester), on
//! made-up chats and no engine: the GPUI app's split-pane shortcuts.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;

const testing = std.testing;

const chats =
    \\[{"id":"a","deviceId":"d","title":"Alpha","archived":false,"lastMessageAt":"2026-10-03T00:00:00Z"},
    \\ {"id":"b","deviceId":"d","title":"Beta","archived":false,"lastMessageAt":"2026-10-02T00:00:00Z"}]
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        try h.initTheme(true);
    }

    fn initTheme(h: *Harness, dark: bool) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        // Each step as its own row: these tests are about the detailed transcript.
        h.a.settings.set(.transcript_compact_mode, false);
        h.a.dark = dark;
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, chats, .{});
        defer parsed.deinit();
        try h.a.chats.replace(parsed.value);
        h.a.openChat("a", null);
        // These tests drive the one-list sidebar (its Sessions disclosure,
        // pins dragged to and from it), as GPUI's sidebar tests pick their
        // organization; "By status", the default, has its own test.
        h.a.settings.setText("sidebarOrganization", "inOneList");
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = dark });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn showTab(h: *Harness, i: usize) void {
        h.a.showTab(i);
        h.t.settle(1);
    }

    fn press(h: *Harness, s: ui.Shortcut) void {
        _ = h.t.shortcut(s);
        h.t.settle(1);
    }

    /// `NANO_SNAP_DIR=dir zig build test` saves what the test saw.
    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }
};

test "Cmd+K opens, closes, and reopens the command palette" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.offscreen = true;
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(h.a.view.palette.open);
    try testing.expect(h.t.hasText("Search commands and chats…"));

    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(!h.a.view.palette.open);
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(h.a.view.palette.open);
    try testing.expect(h.t.hasText("Search commands and chats…"));
}

test "restart warning and confirmation render windowed and fullscreen in both appearances" {
    const before = "CodeGraff 0.2.269 is connected to an engine that is still running 0.2.262, so some changes won't apply yet. To update it, run `harness daemon stop`, then quit and reopen CodeGraff. Chats that are running will stop.";
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |full| {
        var h: Harness = undefined;
        try h.initTheme(dark);
        defer h.deinit();
        h.a.offscreen = true;
        h.a.settings.setText("surface", "opaque");
        h.a.settings.setText("appearance", if (dark) "dark" else "light");
        if (full) h.a.setFullScreen(true);
        h.a.view.sidebar_open = true;
        const mode = if (full) "fullscreen" else "window";
        const appearance = if (dark) "dark" else "light";
        var name: [80]u8 = undefined;
        h.a.setSidebarNotice(before, null);
        h.t.settle(1);
        try testing.expect(h.t.hasText(before));
        h.snap(try std.fmt.bufPrint(&name, "before-{s}-{s}", .{ mode, appearance }));

        var notice_buf: [280]u8 = undefined;
        h.a.setSidebarNotice(@import("view_updates.zig").olderEngineNotice(&notice_buf, "0.2.269", "0.2.262").?, null);
        // Connected to the engine that reported the old version (a scene
        // stands in for its socket).
        h.a.engine.state = .connected;
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
        h.a.engine_start.stale_engine = true;
        h.t.settle(1);
        try testing.expect(h.t.hasText("Restart engine…"));
        h.snap(try std.fmt.bufPrint(&name, "after-{s}-{s}", .{ mode, appearance }));

        h.a.engine_start.force_confirm_open = true;
        h.t.settle(1);
        try testing.expect(h.t.hasText("Stop and restart"));
        h.snap(try std.fmt.bufPrint(&name, "confirm-{s}-{s}", .{ mode, appearance }));

        // The engine stopped and nothing has reconnected: nothing to stop,
        // so neither restart control is offered.
        h.a.engine.state = .disconnected;
        const gone = "The engine stopped but hasn't reconnected yet. CodeGraff keeps trying to start it.";
        @memcpy(h.a.engine_start.force_error[0..gone.len], gone);
        h.a.engine_start.force_error_len = gone.len;
        h.t.settle(1);
        try testing.expect(h.t.hasText("Engine restart not finished"));
        try testing.expect(h.t.hasText(gone));
        try testing.expect(h.t.hasText("Close"));
        try testing.expect(!h.t.hasText("Stop and restart"));
        try testing.expect(!h.t.hasText("Restart engine…"));
        try testing.expect(h.t.hasText("Waiting for the engine to reconnect…"));
        h.snap(try std.fmt.bufPrint(&name, "unfinished-{s}-{s}", .{ mode, appearance }));
    };
}

test "restart confirmation traps Cmd+K and Escape cancels without an RPC" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.offscreen = true;
    h.a.engine.state = .connected;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
    h.a.engine_start.stale_engine = true;
    h.a.engine_start.force_confirm_open = true;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Restart the older local engine?"));
    // The connected window loads its own state; count only what the dialog sends.
    const before = h.a.engine.sent.items.len;
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(!h.a.view.palette.open);
    try testing.expect(h.a.engine_start.force_confirm_open);
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.engine_start.force_confirm_open);
    try testing.expectEqual(before, h.a.engine.sent.items.len);
    for (h.a.engine.sent.items) |frame| try testing.expect(std.mem.indexOf(u8, frame, "\"StopEngine\"") == null);

    h.a.engine_start.force_error_len = "The engine rejected the restart.".len;
    @memcpy(h.a.engine_start.force_error[0..h.a.engine_start.force_error_len], "The engine rejected the restart.");
    h.t.settle(1);
    try testing.expect(h.t.hasText("The engine rejected the restart."));
    h.press(.{ .key = 'k', .cmd = true });
    try testing.expect(!h.a.view.palette.open);
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expectEqual(@as(usize, 0), h.a.engine_start.force_error_len);
}

test "the new-chat canvas keeps the project sidebar and its sessions" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.setText("sidebarOrganization", "byProject");
    h.a.offscreen = true;
    h.a.select(null, null);
    h.t.settle(1);
    h.snap("new-chat-sidebar");
    try testing.expect(h.t.hasText("All projects"));
    try testing.expect(h.t.hasText("Alpha"));
    try testing.expect(h.t.hasText("Beta"));
}

fn sidebarChats(h: *Harness, count: usize) !void {
    try sidebarRows(h, count, false, false);
}

fn sidebarRows(h: *Harness, count: usize, branches: bool, grouped: bool) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var rows: std.json.Array = .init(gpa);
    for (0..count) |i| {
        const text = try std.fmt.allocPrint(gpa,
            \\{{"id":"synthetic-{d}","deviceId":"{s}","title":"Synthetic session {d}","cwd":"/synthetic","sourceContext":{{"cwd":"/synthetic","branch":{s}}},"archived":false,"lastMessageAt":"2026-10-03T00:00:00Z"}}
        , .{ i, if (grouped) try std.fmt.allocPrint(gpa, "device-{d}", .{i}) else "d", i, if (branches and i % 2 != 0) "\"feature\"" else "null" });
        try rows.append((try std.json.parseFromSlice(std.json.Value, gpa, text, .{})).value);
    }
    try h.a.chats.replace(.{ .array = rows });
    h.t.settle(1);
}

test "Cmd+L focuses the active composer from the transcript, including a split pane" {
    for ([_]bool{ false, true }) |split| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        if (split) h.press(.{ .key = 'd', .cmd = true });
        h.t.ctx.focus = 0;
        h.press(.{ .key = 'l', .cmd = true });
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        h.t.typeText("Synthetic focused draft");
        try testing.expectEqualStrings("Synthetic focused draft", h.a.composer.text());
    }
}

test "a live ACP thought remains visible before the empty answer receives text" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"assistant","role":"assistant","status":"streaming","parts":[
        \\ {"id":"thought","kind":"reasoning","text":"A synthetic live thought"},
        \\ {"id":"answer","kind":"text","text":""}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Thought process"));
    // macOS deliberately keeps live work behind its disclosure.
    if (@import("builtin").os.tag == .macos) {
        try h.t.clickText("Thought process");
        h.t.settle(1);
    }
    try testing.expect(h.t.hasText("A synthetic live thought"));
}

test "an empty sidebar matches GPUI without a Sessions disclosure" {
    for ([_][]const u8{ "inOneList", "byStatus" }) |organization| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.settings.setText("sidebarOrganization", organization);
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, "[]", .{});
        defer parsed.deinit();
        try h.a.chats.replace(parsed.value);
        h.a.chats_synced = true;
        h.t.settle(1);
        try testing.expect(h.t.hasText("No sessions yet"));
        try testing.expect(!h.t.hasText("Sessions"));
    }
}

test "perceived speed: the sidebar claims no empty list before the first chat sync lands" {
    for ([_][]const u8{ "inOneList", "byStatus" }) |organization| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.settings.setText("sidebarOrganization", organization);
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, "[]", .{});
        defer parsed.deinit();
        try h.a.chats.replace(parsed.value);
        // Launch: nothing listed yet because nothing has arrived yet.
        h.a.chats_synced = false;
        h.t.settle(1);
        try testing.expect(!h.t.hasText("No sessions yet"));
        // The first sync says the list really is empty.
        h.a.chats_synced = true;
        h.t.settle(1);
        try testing.expect(h.t.hasText("No sessions yet"));
    }
}

test "sidebar first sync: a provider login alone explains where to sync" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.chats_synced = true;
    h.a.account.scope = .local;
    h.a.account.codegraff.signed_in = true;
    try sidebarChats(&h, 0);
    try testing.expect(h.t.hasText("Local sessions only"));
    try testing.expect(h.t.hasText("Settings → Profile & sync"));
    try testing.expect(!h.t.hasText("Loading sessions…"));
    h.a.account.scope = .synced;
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Local sessions only"));
    try testing.expect(!h.t.hasText("Settings → Profile & sync"));
}

test "sidebar first sync: reconnect waits for a fresh snapshot after an empty local list" {
    for ([_][]const u8{ "inOneList", "byStatus" }) |organization| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.settings.setText("sidebarOrganization", organization);
        h.a.account.scope = .local;
        h.a.account.codegraff.signed_in = true;
        h.a.chats_synced = true;
        try sidebarChats(&h, 0);
        try testing.expect(h.t.hasText("Local sessions only"));

        // The new engine reports synced scope before WatchChats answers.
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
        h.a.engine.hold = true;
        h.a.engine.state = .connected;
        App.stateChanged(&h.a, .connected);
        h.a.account.scope = .synced;
        h.t.settle(1);
        try testing.expect(h.a.chats_synced);
        try testing.expect(h.t.hasText("Loading sessions…"));
        try testing.expect(!h.t.hasText("Local sessions only"));
        try testing.expect(!h.t.hasText("No sessions yet"));
        try testing.expect(!h.t.hasText("Send a message to start."));

        const watch = h.a.w_chats.id orelse return error.MissingChatWatch;
        var buf: [64]u8 = undefined;
        try h.a.engine.mux.dispatch(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":[]}}", .{watch}));
        h.t.settle(1);
        try testing.expect(!h.t.hasText("Loading sessions…"));
        try testing.expect(h.t.hasText("No sessions yet"));
        try testing.expect(h.t.hasText("Send a message to start."));
    }
}

test "sidebar first sync: only a synced account waiting for rows shows loading" {
    for ([_][]const u8{ "inOneList", "byStatus" }) |organization| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.settings.setText("sidebarOrganization", organization);
        h.a.account.scope = .local;
        h.a.chats_synced = false;
        try sidebarChats(&h, 0);
        try testing.expect(!h.t.hasText("Loading sessions…"));
        try testing.expect(!h.t.hasText("No sessions yet"));
        try testing.expect(!h.t.hasText("Send a message to start."));

        h.a.account.scope = .synced;
        h.t.settle(1);
        const loading = h.t.findText("Loading sessions…") orelse return error.MissingSidebarLoading;
        try testing.expect(loading.x >= 0 and loading.x + loading.w <= h.a.view.sidebar_width);
        try testing.expect(!h.t.hasText("No sessions yet"));
        try testing.expect(!h.t.hasText("Send a message to start."));

        // A real row takes precedence even before the first full snapshot.
        try sidebarChats(&h, 1);
        try testing.expect(h.t.hasText("Synthetic session 0"));
        try testing.expect(!h.t.hasText("Loading sessions…"));
        try testing.expect(!h.t.hasText("No sessions yet"));
        try testing.expect(!h.t.hasText("Send a message to start."));

        h.a.chats_synced = true;
        try sidebarChats(&h, 0);
        try testing.expect(!h.t.hasText("Loading sessions…"));
        try testing.expect(h.t.hasText("No sessions yet"));
        try testing.expect(h.t.hasText("Send a message to start."));
    }
}

test "By status, the default: Needs you above Today above Earlier, under the project filter alone" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.setText("sidebarOrganization", "byStatus");
    const now = h.a.nowMs();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const iso = struct {
        fn of(a: std.mem.Allocator, ms: i64) ![]const u8 {
            const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@divFloor(ms, 1000)) };
            const day = es.getEpochDay().calculateYearDay();
            const md = day.calculateMonthDay();
            const ds = es.getDaySeconds();
            return std.fmt.allocPrint(a, "{d}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ day.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute() });
        }
    }.of;
    const text = try std.fmt.allocPrint(arena.allocator(),
        \\[{{"id":"old","deviceId":"d","title":"Last week's","archived":false,"lastMessageAt":"2026-01-02T00:00:00Z"}},
        \\ {{"id":"new","deviceId":"d","title":"Fresh one","archived":false,"lastMessageAt":"{s}"}},
        \\ {{"id":"ask","deviceId":"d","title":"Has a question","archived":false,"lastMessageAt":"2026-01-01T00:00:00Z"}}]
    , .{try iso(arena.allocator(), now)});
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try h.a.chats.replace(parsed.value);
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator, try std.fmt.allocPrint(arena.allocator(),
        \\[{{"chatId":"ask","status":"awaitingInput","updatedAt":"{s}"}}]
    , .{try iso(arena.allocator(), now)}), .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.resort();
    h.t.settle(1);
    h.snap("by-status");
    const needs = h.t.findText("Needs you") orelse return error.NoNeedsYou;
    const today = h.t.findText("Today") orelse return error.NoToday;
    const earlier = h.t.findText("Earlier") orelse return error.NoEarlier;
    try testing.expect(needs.y < today.y and today.y < earlier.y);
    try testing.expect(needs.y < (h.t.findText("Has a question") orelse return error.NoRow).y);
    try testing.expect(today.y < (h.t.findText("Fresh one") orelse return error.NoRow).y);
    try testing.expect(earlier.y < (h.t.findText("Last week's") orelse return error.NoRow).y);
    // GPUI dropped the full-width New chat and Search chats rows (shell.rs,
    // 78e69e483): the title bar's + and the filter row's search cover both,
    // and the filter sits right under the tabs.
    try testing.expect(!h.t.hasText("New chat"));
    try testing.expect(!h.t.hasText("Search chats"));
    const filter = h.t.findText("All projects") orelse return error.NoFilter;
    try testing.expect(filter.y < needs.y and filter.y < 38 + 26 + 10 + 40);
}

test "file tool badges preserve CodeGraff identity colors and reuse their cached SVGs" {
    // Amended for the activity card (docs/test-plans/activity-card.md
    // AC-U16): rows no longer lead with a tool icon, but a file row keeps
    // its file type's own badge, small and on the same line, right before
    // the file name and after the verb, in the file's identity colours.
    const file_icons = @import("file_icons.zig");
    const paths = [_][]const u8{ "/work/demo/README.md", "/work/demo/Cargo.toml", "/work/demo/src/main.rs" };
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.dark = dark;
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"reset":[{"id":"assistant","role":"assistant","status":"complete","parts":[
            \\ {"id":"read-0","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"/work/demo/README.md"}},
            \\ {"id":"read-1","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"/work/demo/Cargo.toml"}},
            \\ {"id":"read-2","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"/work/demo/src/main.rs"}}]}]}
        , .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        h.t.settle(1);
        try h.t.clickText("Read 3 files");
        h.t.settle(1);
        h.snap(if (dark) "file-icons-dark" else "file-icons-light");
        var ys: [paths.len]f32 = undefined;
        for (paths, 0..) |path, i| {
            const name = file_icons.basename(path);
            const text = h.t.findText(name) orelse return error.FileNameMissing;
            const want = file_icons.svg(file_icons.asset(path, false), dark);
            var badge: ?ui.Rect = null;
            for (h.t.ctx.nodes.items) |node| switch (node.content) {
                .image => |im| if (im.tint == null and im.source == .encoded and std.mem.eql(u8, im.source.encoded, want) and
                    @abs((node.rect.y + node.rect.h / 2) - (text.y + text.h / 2)) < 2 and node.rect.x + node.rect.w <= text.x + 0.5)
                {
                    badge = node.rect;
                },
                else => {},
            };
            const b = badge orelse {
                std.debug.print("no {s} badge beside {s}\n", .{ if (dark) "dark" else "light", name });
                return error.FileBadgeMissing;
            };
            // Small, inside the line, beside the name; the verb comes first.
            try testing.expect(b.w <= 16 and b.h <= 16);
            try testing.expect(text.x - (b.x + b.w) <= 8);
            var verb_left = false;
            for (h.t.ctx.nodes.items) |node| switch (node.content) {
                .text => |tx| if (std.mem.eql(u8, tx.str, "Read") and node.rect.x + node.rect.w <= b.x + 0.5 and
                    @abs((node.rect.y + node.rect.h / 2) - (text.y + text.h / 2)) < 2)
                {
                    verb_left = true;
                },
                else => {},
            };
            try testing.expect(verb_left);
            ys[i] = b.y;
        }
        // One badge a row, a row apart.
        std.mem.sort(f32, &ys, {}, std.sort.asc(f32));
        for (1..ys.len) |i| try testing.expectApproxEqAbs(@import("activity_card.zig").row_height + @import("activity_card.zig").hairline, ys[i] - ys[i - 1], 0.5);
        const cached = h.t.text.images.decoded.count();
        h.t.frame();
        try testing.expectEqual(cached, h.t.text.images.decoded.count());
    }
}

test "ACP tool output is available from its transcript chip" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"assistant","role":"assistant","status":"complete","parts":[
        \\ {"id":"call","kind":"tool","resolved":true,"isError":false,
        \\ "call":{"kind":"exec","command":"printf synthetic"},"output":"Synthetic ACP tool output"}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    try h.t.clickText("Ran 1 command");
    h.t.settle(1);
    try h.t.clickText("printf synthetic");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Synthetic ACP tool output"));
}

fn journeyWorking(h: *Harness, age_ms: i64) !void {
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"working","startedAt":1000,"updatedAt":1000}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.sessions.items[0].started_ms = h.a.nowMs() - age_ms;
    h.a.sessions.items[0].updated_ms = h.a.nowMs() - age_ms;
}

fn journeyAction(t: *ui.Tester, label: []const u8) !u64 {
    var id: ?u64 = null;
    for (t.ctx.a11y_items.items) |item| {
        if (item.role != .button or !std.mem.eql(u8, item.label, label)) continue;
        try testing.expect(id == null and item.enabled and !item.hidden);
        const r = t.ctx.node(item.node_index).rect;
        try testing.expect(r.w > 0 and r.h > 0 and r.x >= 0 and r.x + r.w <= t.size.w and r.y >= 0 and r.y + r.h <= t.size.h);
        id = item.id;
    }
    return id orelse error.MissingComposerAction;
}

test "journey: composer names Send, Queue, Steer and Stop and lets assistive input stop the turn" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.offscreen = true;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{}}
    , .{});
    h.a.engine.state = .connected;
    h.a.device_id = try testing.allocator.dupe(u8, "d");
    h.a.caps.queue = true;
    h.a.caps.actions = true;
    h.a.composer.set("Check the project");
    h.t.settle(0.2);
    _ = try journeyAction(&h.t, "Send message");

    try journeyWorking(&h, 0);
    h.a.settings.setText("followUpBehavior", "queue");
    h.t.settle(0.2);
    _ = try journeyAction(&h.t, "Queue message");
    h.a.settings.setText("followUpBehavior", "steer");
    h.t.settle(0.2);
    _ = try journeyAction(&h.t, "Steer turn");
    try testing.expectEqualStrings("Check the project", h.a.composer.text());

    h.a.composer.clear();
    h.t.settle(0.2);
    const stop = try journeyAction(&h.t, "Stop turn");
    const before = h.a.engine.sent.items.len;
    h.t.ctx.a11yPress(stop);
    h.t.frame();
    h.t.settle(0.2);
    var interrupts: usize = 0;
    for (h.a.engine.sent.items[before..]) |frame| {
        const sent = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer sent.deinit();
        const method = sent.value.object.get("method") orelse continue;
        if (!std.mem.eql(u8, method.string, "QueueCommand")) continue;
        const args = sent.value.object.get("params").?.object;
        try testing.expectEqualStrings("a", args.get("chatId").?.string);
        try testing.expectEqualStrings("interrupt", args.get("command").?.object.get("kind").?.string);
        interrupts += 1;
    }
    try testing.expectEqual(@as(usize, 1), interrupts);
}

test "journey: a quiet turn keeps the wait reason and elapsed time inside a narrow transcript" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.sidebar_open = false;
    h.t.ctx.reduced_motion = true;
    const prompt = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Check the project"}]}]}
    , .{});
    defer prompt.deinit();
    try h.a.transcript.apply(prompt.value);
    try journeyWorking(&h, 90_000);
    h.t.resize(320, 700);
    h.t.settle(0.5);
    h.snap("journey-quiet-narrow");
    // Lead with the actual wait reason once updates stop. A rotating verb
    // would imply that the agent is making progress.
    try testing.expect(h.t.hasText("Waiting for the model"));
    try testing.expect(h.t.containsText("Waiting for the model"));
    try testing.expect(h.t.containsText("no update for 1m"));
    const viewport = h.t.ctx.rects.get(h.a.view.jump_box) orelse return error.MissingTranscript;
    const right = @min(h.t.size.w, viewport.x + viewport.w);
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |v| {
            if (std.mem.indexOf(u8, v.str, "Waiting for the model") == null and std.mem.indexOf(u8, v.str, "no update for") == null) continue;
            try testing.expect(n.rect.y >= viewport.y and n.rect.y + n.rect.h <= viewport.y + viewport.h + 1);
            // A constrained node can be fully on screen even when a single
            // unwrapped line paints outside its right edge.
            if (v.lines.len == 0) {
                try testing.expect(n.rect.x + h.t.ctx.text.width(v.str, v.style) <= right + 1);
            } else for (v.lines) |line| {
                try testing.expect(n.rect.x + h.t.ctx.text.width(v.str[line.start..line.end], v.style) <= right + 1);
            }
        },
        else => {},
    };
}

test "a working chat shows a trailer even before the agent publishes any parts" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"working","startedAt":"2026-10-26T00:00:00Z","updatedAt":"2026-10-26T00:00:00Z"}]
    , .{});
    defer parsed.deinit();
    try h.a.sessions.replace(parsed.value);
    h.a.sessions.items[0].updated_ms = h.a.nowMs();
    h.a.sessions.items[0].started_ms = h.a.nowMs();
    h.t.settle(1);
    // The session, not the arrival of a reasoning/text part, drives liveness.
    var buf: [64]u8 = undefined;
    const label = try std.fmt.bufPrint(&buf, "{s}…", .{@import("view_working.zig").word("a", 0)});
    try testing.expect(h.t.hasText(label));
    h.a.sessions.items[0].status = .idle;
    h.t.settle(1);
    try testing.expect(!h.t.hasText(label));
}

test "a quiet active turn says it is waiting for the model" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Synthetic slow request"}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    var sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"working","startedAt":"2026-10-26T00:00:00Z","updatedAt":"2026-10-26T00:00:00Z"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.sessions.items[0].started_ms = h.a.nowMs() - 90_000;
    h.a.sessions.items[0].updated_ms = h.a.nowMs() - 90_000;
    h.t.settle(1);
    try testing.expect(h.t.containsText("Waiting for the model"));
    try testing.expect(h.t.containsText("no update for 1m 30s"));

    // A stale row after a finished reply is not a running turn.
    var finished = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"a","role":"assistant","status":"complete","parts":[{"id":"p","kind":"text","text":"Synthetic answer"}]}]}
    , .{});
    defer finished.deinit();
    try h.a.transcript.apply(finished.value);
    h.t.settle(1);
    try testing.expect(!h.t.containsText("Waiting for the model"));
}

test "a working trailer names the current plan step and action" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"live","role":"assistant","status":"streaming","parts":[
        \\ {"id":"plan","kind":"tool","resolved":true,"call":{"kind":"todo","items":[
        \\   {"text":"Inspect the saved choice","done":true},
        \\   {"text":"Verify the project grouping","done":false}]}},
        \\ {"id":"run","kind":"tool","resolved":false,"call":{"kind":"exec","command":"zig build test"}}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    var sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"a","status":"working","startedAt":"2026-10-26T00:00:00Z","updatedAt":"2026-10-26T00:00:00Z"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.sessions.items[0].started_ms = h.a.nowMs();
    h.a.sessions.items[0].updated_ms = h.a.nowMs();
    h.t.settle(1);
    try testing.expect(h.t.hasText("Verify the project grouping"));
    try testing.expect(h.t.hasText("Run · zig build test"));
}

test "an ACP reply with more than 256 runs does not lose its final answer" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    var text: std.ArrayList(u8) = .empty;
    try text.appendSlice(gpa, "{\"reset\":[{\"id\":\"long-turn\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[");
    for (0..130) |i| {
        try text.appendSlice(gpa, try std.fmt.allocPrint(gpa,
            \\{{"id":"tool-{d}","kind":"tool","resolved":true,"call":{{"kind":"readFile","path":"synthetic.zig"}}}},
            \\{{"id":"text-{d}","kind":"text","text":"Synthetic progress"}},
        , .{ i, i }));
    }
    try text.appendSlice(gpa, "{\"id\":\"answer\",\"kind\":\"text\",\"text\":\"The final synthetic answer remains visible\"}]}]}");
    const parsed = try std.json.parseFromSlice(std.json.Value, gpa, text.items, .{});
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    try testing.expect(h.t.hasText("The final synthetic answer remains visible"));
}

test "an ACP chip lazily fetches its full output from the engine" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"FetchToolBlob":{"text":"Full synthetic ACP tool output"}}
    , .{});
    h.a.engine.state = .connected;
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"assistant","role":"assistant","status":"complete","parts":[
        \\ {"id":"call","kind":"tool","resolved":true,"isError":false,
        \\ "call":{"kind":"exec","command":"printf synthetic"},"outputRef":"a/call","outputBytes":4096}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    try h.t.clickText("Ran 1 command");
    h.t.settle(1);
    try h.t.clickText("printf synthetic");
    h.t.settle(1);
    try h.t.clickText("Show full output");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Full synthetic ACP tool output"));
    var fetches: usize = 0;
    for (h.a.engine.sent.items) |request| {
        if (std.mem.indexOf(u8, request, "\"method\":\"FetchToolBlob\"") != null) fetches += 1;
    }
    try testing.expectEqual(@as(usize, 1), fetches);
}

test "composer keystrokes only build the sidebar rows in view" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.focus_composer = true;
    try sidebarChats(&h, 50);
    h.t.textOps(&.{.{ .insert = "a" }});
    const small_nodes = h.t.ctx.stats.nodes;
    const small_ms = h.t.ctx.stats.build_ms + h.t.ctx.stats.layout_ms + h.t.ctx.stats.paint_ms;
    try sidebarChats(&h, 2000);
    h.t.textOps(&.{.{ .insert = "b" }});
    const large_nodes = h.t.ctx.stats.nodes;
    const large_ms = h.t.ctx.stats.build_ms + h.t.ctx.stats.layout_ms + h.t.ctx.stats.paint_ms;
    try testing.expectEqualStrings("ab", h.a.composer.text());
    std.log.info("composer sidebar: 50 sessions {d} nodes / {d:.2} ms; 2000 sessions {d} nodes / {d:.2} ms", .{ small_nodes, small_ms, large_nodes, large_ms });
    // A large offscreen history must not turn each key into thousands of
    // shaped, laid-out and painted rows. Compare the shape, not a tight
    // wall-clock limit that depends on the machine running the test.
    try testing.expect(large_nodes <= small_nodes * 2);
}

test "sidebar culls whole offscreen groups without changing their extent" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // Keep four-digit fixture titles complete; row lookup is not testing fade.
    h.a.settings.setNumber("sidebarWidth", 360);
    h.a.settings.setText("sidebarOrganization", "byDevice");
    try sidebarRows(&h, 50, false, true);
    const small_nodes = h.t.ctx.stats.nodes;
    try sidebarRows(&h, 2000, false, true);
    try testing.expect(h.t.ctx.stats.nodes <= small_nodes * 2);
    const first = h.t.findText("Synthetic session 0") orelse return error.FirstGroupMissing;
    // Each group:14 above,28 header,4 body inset,38 row,2 gap.
    h.t.scroll(100, 300, -86 * 1000);
    const middle = h.t.findText("Synthetic session 1000") orelse return error.JumpGroupMissing;
    try testing.expectApproxEqAbs(first.y, middle.y, 1);
    h.t.scroll(100, 300, -86 * 2000);
    const last = h.t.findText("Synthetic session 1999") orelse return error.LastGroupMissing;
    try testing.expect(last.y >= 0 and last.y < 780);
    try testing.expect(h.t.ctx.stats.nodes <= small_nodes * 2);
}

test "sidebar large wheel jumps and resizes retain mixed-height rows and exact scroll extent" {
    for (0..3) |mode| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        // Isolate row virtualization from grouping and title fading.
        h.a.settings.setNumber("sidebarWidth", 360);
        h.a.settings.setText("sidebarOrganization", "inOneList");
        h.a.settings.set(.sidebar_compact, mode == 0);
        h.a.settings.set(.sidebar_show_project_label, mode == 1);
        h.a.settings.set(.sidebar_show_updated, mode != 2);
        h.a.settings.set(.sidebar_show_harness, mode != 2);
        h.a.settings.set(.sidebar_show_project_icon, false);
        h.a.settings.set(.sidebar_show_branch, true);
        try sidebarRows(&h, 2000, true, false);
        const first = h.t.findText("Synthetic session 0") orelse return error.FirstRowMissing;
        try testing.expect(first.y >= 0 and first.y < 780);
        var rects = h.t.ctx.rects.iterator();
        var body: u64 = 0;
        var extent: f32 = 0;
        while (rects.next()) |entry| {
            const r = entry.value_ptr.*;
            if (r.w == @import("view_sidebar.zig").cardInnerW(&h.a) - 16 and r.h > extent) {
                body = entry.key_ptr.*;
                extent = r.h;
            }
        }
        const stride: f32 = switch (mode) {
            0, 1 => 40, //38px navigation rows plus2px gaps.
            else => 36, // Branch-only context alternates30/38px rows.
        };
        try testing.expectApproxEqAbs(stride * 2000 - 2, extent, 1);
        // No settle: the input frame itself must build the destination rows,
        // even when the toolkit rebuilds before laying out the wheel result.
        h.t.scroll(100, 300, -stride * 1000);
        const middle = h.t.findText("Synthetic session 1000") orelse return error.JumpRowMissing;
        try testing.expectApproxEqAbs(first.y, middle.y, 1);
        try testing.expectApproxEqAbs(extent, h.t.ctx.rects.get(body).?.h, 1);
        try testing.expect(h.t.ctx.stats.nodes < 1000);
        h.t.resize(1200, 980);
        try testing.expectApproxEqAbs(extent, h.t.ctx.rects.get(body).?.h, 1);
        h.t.scroll(100, 300, -stride * 2000);
        const last = h.t.findText("Synthetic session 1999") orelse return error.LastRowMissing;
        try testing.expect(last.y >= 0 and last.y < 980);
        try testing.expectApproxEqAbs(extent, h.t.ctx.rects.get(body).?.h, 1);
        h.t.scroll(100, 300, stride * 4000);
        const again = h.t.findText("Synthetic session 0") orelse return error.ReturnRowMissing;
        try testing.expectApproxEqAbs(first.y, again.y, 1);
        // The keyed destination is still the same chat after it was culled.
        h.t.click(100, again.y + again.h / 2);
        try testing.expectEqualStrings("synthetic-0", h.a.selected.?);
    }
}

test "⌘D splits the chat to the right, the new pane a new chat with focus; ⌘[ goes back; ⌘W closes the pane" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.press(.{ .key = 'd', .cmd = true });
    const s = h.a.tabs.layout().?;
    try testing.expectEqual(@as(usize, 2), s.panes.items.len);
    try testing.expectEqual(@as(f32, 0.5), s.shares.items[0]);
    try testing.expect(h.a.selected == null);
    // Alpha's pane shows nothing when it has nothing (as GPUI's).
    try testing.expect(!h.t.hasText("Nothing here yet."));
    h.snap("split-right");
    h.press(.{ .key = '[', .cmd = true });
    try testing.expectEqualStrings("a", h.a.selected.?);
    h.press(.{ .key = ']', .cmd = true });
    try testing.expect(h.a.selected == null);
    h.press(.{ .key = 'w', .cmd = true });
    try testing.expect(h.a.tabs.layout() == null);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(@as(usize, 1), h.a.tabs.items.items.len);
}

test "a vertical split supports focusing the pane above and zooming the focused pane" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.splitPane(.vertical);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expect(h.a.tabs.layout().?.axis == .vertical);
    // Across the split's axis: nothing.
    h.press(.{ .key = 'd', .cmd = true });
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    h.snap("split-down");
    h.press(.{ .key = ui.Shortcut.up, .cmd = true, .alt = true });
    try testing.expectEqualStrings("a", h.a.selected.?);
    h.press(.{ .key = ui.Shortcut.enter, .cmd = true, .shift = true });
    try testing.expect(h.a.tabs.layout().?.zoomed);
    try testing.expect(!h.t.hasText("Empty pane"));
    h.press(.{ .key = ui.Shortcut.enter, .cmd = true, .shift = true });
    try testing.expect(h.t.hasText("Empty pane"));
}

test "clicking the other pane focuses it" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.press(.{ .key = 'd', .cmd = true });
    // The left pane's middle: Alpha's.
    h.t.click(256 + (1200 - 256) / 4, 300);
    h.t.settle(1);
    try testing.expectEqualStrings("a", h.a.selected.?);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.layout().?.focus);
}

test "a new pane starts with an empty prompt; each pane and tab keeps its own" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // A new chat with a prompt typed, split: the new pane's is empty, on
    // the same agent; going back finds the prompt as it was left.
    h.press(.{ .key = 't', .cmd = true });
    try testing.expect(!h.a.view.open_chooser.open);
    h.a.composer.set("hey there");
    const harness = try testing.allocator.dupe(u8, h.a.new_harness);
    defer testing.allocator.free(harness);
    h.press(.{ .key = 'd', .cmd = true });
    try testing.expectEqualStrings("", h.a.composer.text());
    try testing.expectEqualStrings(harness, h.a.new_harness);
    h.a.composer.set("the right pane's");
    h.press(.{ .key = '[', .cmd = true });
    try testing.expectEqualStrings("hey there", h.a.composer.text());
    h.press(.{ .key = ']', .cmd = true });
    try testing.expectEqualStrings("the right pane's", h.a.composer.text());
    // ⌘W: the left pane's prompt comes back with it.
    h.press(.{ .key = 'w', .cmd = true });
    try testing.expectEqualStrings("hey there", h.a.composer.text());
    // Choosing another top-level tab restores its draft.
    h.a.showTab(0);
    h.t.settle(1);
    try testing.expectEqualStrings("", h.a.composer.text());
    h.a.composer.set("about alpha");
    h.a.showTab(1);
    h.t.settle(1);
    try testing.expectEqualStrings("hey there", h.a.composer.text());
    h.a.showTab(0);
    h.t.settle(1);
    try testing.expectEqualStrings("about alpha", h.a.composer.text());
}

test "in a narrow pane the starter chips stay inside it above the dock, with room for their icons" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1100, 760);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"s","deviceId":"d","path":"/work/fieldnotes"}]
    , .{});
    defer parsed.deinit();
    try h.a.spaces.replace(parsed.value);
    h.a.select(null, "s");
    for (0..3) |_| h.press(.{ .key = 'd', .cmd = true });
    h.snap("narrow-chips");
    // Current starters are28px wrapped chips ABOVE the input. Their
    // truncated titles must still leave11px padding,13px icon,6px gap.
    const titles = [_][]const u8{ "B", "R", "P", "T" };
    const pill = h.a.view.composer_anchor orelse return error.NoComposer;
    for (titles) |title| {
        const r = for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |t| if (std.mem.startsWith(u8, t.str, title) and node.rect.y + node.rect.h <= pill.y and node.rect.x > pill.x) break node.rect,
            else => {},
        } else return error.StarterChipMissing;
        try testing.expect(r.x - 30 >= pill.x);
        try testing.expect(r.x + r.w + 11 <= pill.x + pill.w);
    }
}

/// Types `s` as AppKit's input system hands it over: an insert per key,
/// a frame each.
fn typeKeys(h: *Harness, s: []const u8) void {
    for (0..s.len) |i| h.t.textOps(&.{.{ .insert = s[i .. i + 1] }});
    h.t.settle(1);
}

test "the composer has the keys after ⌘D, ⌘[ and ⌘]: nothing typed is lost" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.press(.{ .key = 't', .cmd = true });
    try testing.expect(!h.a.view.open_chooser.open);
    typeKeys(&h, "hey there");
    try testing.expectEqualStrings("hey there", h.a.composer.text());
    h.press(.{ .key = 'd', .cmd = true });
    typeKeys(&h, "right");
    try testing.expectEqualStrings("right", h.a.composer.text());
    h.press(.{ .key = '[', .cmd = true });
    // Back where it was left, the caret at its end.
    typeKeys(&h, "!");
    try testing.expectEqualStrings("hey there!", h.a.composer.text());
    h.press(.{ .key = ']', .cmd = true });
    typeKeys(&h, "s");
    try testing.expectEqualStrings("rights", h.a.composer.text());
    h.press(.{ .key = '[', .cmd = true });
    h.a.showTab(0);
    h.t.settle(1);
    typeKeys(&h, "on alpha");
    try testing.expectEqualStrings("on alpha", h.a.composer.text());
}

test "native visual renders interactive Luau widgets 1:1 in transcript" {
    // This fixture checks native layout and interaction. Host scheduling is
    // covered by the runtime's real-clock deadline tests, not this UI test.
    const clock = @import("visual_luau.zig").TestClock.init();
    defer clock.deinit();
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1200, 920);
    const demo_script = @embedFile("test_visuals_demo.luau");
    var buf: std.ArrayList(u8) = .empty;
    defer buf.deinit(testing.allocator);
    try buf.appendSlice(testing.allocator, "{\"reset\":[{\"id\":\"vis-turn\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{\"id\":\"v1\",\"kind\":\"visual\",\"title\":\"Capacity planner\",\"script\":");
    try buf.print(testing.allocator, "{f}", .{std.json.fmt(demo_script, .{})});
    try buf.appendSlice(testing.allocator, "}]}]}");
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, buf.items, .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);

    try testing.expect(h.t.hasText("Capacity planner"));
    if (h.a.visuals.find("v1")) |entry| {
        if (entry.err) |err| std.debug.print("Native visual fixture stopped: {s}\n", .{err});
    }
    try testing.expect(h.t.hasText("Native · Interactive"));
    try testing.expect(h.t.hasText("Monthly estimate: $1036"));
    try testing.expect(h.t.hasText("Capacity: 60 units"));
    try testing.expect(h.t.hasText("Projected monthly cost · USD"));
    try testing.expect(h.t.hasText("Saved scenarios: 0"));
    h.snap("native-visual-demo");

    try h.t.clickText("Save scenario");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Saved scenarios: 1"));

    try h.t.clickText("Efficiency mode");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Monthly estimate: $1440"));
    try testing.expect(h.t.hasText("Off"));
    h.snap("native-visual-demo-updated");
}

test "native visual shows sanitized error card when Luau script fails" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1200, 920);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"vis-err","role":"assistant","status":"complete","parts":[
        \\ {"id":"v-bad","kind":"visual","title":"Broken visual","script":"return function() return ui.webview{} end"}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Broken visual"));
    try testing.expect(h.t.hasText("Stopped"));
    try testing.expect(h.t.hasText("This visual could not run"));
    h.snap("native-visual-error");
}

test "a second line makes the docked composer taller and keeps the keys" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.focus_composer = true;
    h.t.settle(1);
    typeKeys(&h, "one");
    h.t.textOps(&.{.{ .command = .insert_line_break }});
    h.t.settle(1);
    typeKeys(&h, "two");
    try testing.expectEqualStrings("one\ntwo", h.a.composer.text());
}

test "Settings › Shortcuts: a chip takes the next keys; a clash is refused, as the GPUI app says" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const shortcuts = @import("shortcuts.zig");
    const mac = @import("builtin").os.tag == .macos;
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .shortcuts;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Keyboard shortcuts"));
    try h.t.clickText(if (mac) "⌘S" else "Ctrl+S");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Press keys…"));
    // While it records, ⌘B is the chip's, not the sidebar's.
    h.press(.{ .key = 'b', .cmd = true, .alt = true });
    try testing.expectEqualStrings("mod-alt-b", h.a.settings.combo(shortcuts.all[0]));
    try testing.expect(h.t.hasText(if (mac) "⌥⌘B" else "Ctrl+Alt+B"));
    try testing.expect(h.t.hasText("Reset"));
    // The follow-up card above the groups puts Browser under the fold.
    h.t.scroll(700, 400, -400);
    h.t.settle(1);
    try h.t.clickText(if (mac) "⇧⌘R" else "Ctrl+Shift+R");
    h.t.settle(1);
    h.press(.{ .key = 'b', .cmd = true, .alt = true });
    try testing.expectEqualStrings("mod-shift-r", h.a.settings.combo(shortcuts.all[1]));
    try testing.expect(h.t.hasText(if (mac) "⌥⌘B is already assigned to Save file." else "Ctrl+Alt+B is already assigned to Save file."));
    h.t.scroll(700, 400, 2000);
    h.t.settle(1);
    try h.t.clickText("Restore defaults");
    h.t.settle(1);
    try testing.expectEqualStrings("mod-s", h.a.settings.combo(shortcuts.all[0]));
}

test "with ⌘ Enter chosen, Enter starts a new line and ⌘↩ sends" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.setText("composerSendBehavior", "mod-enter");
    h.a.view.focus_composer = true;
    h.t.settle(1);
    typeKeys(&h, "one");
    h.t.key(.enter);
    h.t.settle(1);
    typeKeys(&h, "two");
    try testing.expectEqualStrings("one\ntwo", h.a.composer.text());
}

test "Settings › Appearance: Light switches the window, an accent recolours it, the width slider moves the column" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const look = @import("view_settings_appearance.zig");
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .appearance;
    h.t.settle(1);
    @import("tests_settings_reveal.zig").reveal(&h.t, "Light");
    try h.t.clickText("Light");
    h.t.settle(1);
    try testing.expectEqual(@as(?bool, false), h.a.dark);
    try testing.expectEqual(look.Mode.light, look.mode(&h.a));
    h.a.settings.setAccent("green");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Green · Controls, glyphs, selections, code, and activity."));
    try testing.expectEqual(@as(u24, 0x15803d), look.presetNamed("green").?.light);
    h.a.settings.setNumber("transcriptWidth", 1008);
    h.t.settle(1);
    try testing.expectEqual(@as(f32, 1008), @import("view_transcript.zig").column_w);
}

test "Settings › Appearance: the dark theme's picker lists the dark themes, and picking one repaints the window" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const theme = @import("theme.zig");
    defer {
        theme.light_id = "codegraff-light";
        theme.dark_id = "codegraff-dark";
    }
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .appearance;
    h.t.settle(1);
    @import("tests_settings_reveal.zig").reveal(&h.t, "Codegraff Dark");
    try h.t.clickText("Codegraff Dark");
    h.t.settle(1);
    try testing.expectEqual(@as(?bool, true), h.a.view.theme_menu);
    try testing.expect(h.t.containsText("D\u{200A}A\u{200A}R\u{200A}K"));
    try testing.expect(h.t.hasText("Dracula"));
    try testing.expect(!h.t.hasText("Graff Moon"));
    try testing.expect(!h.t.hasText("Flame robin"));
    try testing.expect(!h.t.hasText("Indigo Dusk"));
    try testing.expect(!h.t.hasText("Ember OLED"));
    // A light theme isn't among the dark ones.
    try testing.expect(!h.t.hasText("Catppuccin Latte"));
    try h.t.clickText("Dracula");
    h.t.settle(1);
    try testing.expect(h.a.view.theme_menu == null);
    try testing.expectEqualStrings("dracula", h.a.settings.themeId(true));
    try testing.expectEqualStrings("dracula", theme.dark_id);
    const dracula = @import("themes.zig").find("dracula").?;
    try testing.expectEqual(dracula.colors.shell, theme.colors(true).shell);
    // The trigger names it now, and the light theme stays Codegraff's.
    try testing.expect(h.t.hasText("Dracula"));
    try testing.expectEqualStrings("codegraff-light", h.a.settings.themeId(false));
}

test "the default dark theme paints chips as warm chip text on a warm wash" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const theme = @import("theme.zig");
    try testing.expectEqualStrings("codegraff-dark", h.a.settings.themeId(true));
    const dark = @import("themes.zig").find("codegraff-dark").?;
    const pal = @import("view_markdown.zig").inlinePalette(theme.colors(true));
    try testing.expect(std.meta.eql(pal.code, dark.colors.chip));
    try testing.expect(std.meta.eql(pal.code_bg, dark.colors.chip_wash));
    try testing.expect(!std.meta.eql(pal.code, dark.colors.text));
    try testing.expect(!std.meta.eql(pal.code_bg, dark.colors.raised));
    try testing.expect(theme.contrast(pal.code, pal.code_bg) >= 9);
}

test "a saved graff-moon selection aliases to Codegraff Dark" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const theme = @import("theme.zig");
    defer {
        theme.light_id = "codegraff-light";
        theme.dark_id = "codegraff-dark";
    }
    h.a.settings.setTheme(true, "graff-moon");
    try testing.expectEqualStrings("codegraff-dark", h.a.settings.themeId(true));
    theme.dark_id = h.a.settings.themeId(true);
    try testing.expectEqualStrings("codegraff-light", h.a.settings.themeId(false));
    const dark = @import("themes.zig").find("graff-moon").?;
    try testing.expectEqualStrings("codegraff-dark", dark.id);
    try testing.expectEqual(dark.colors.shell, theme.colors(true).shell);
    const pal = @import("view_markdown.zig").inlinePalette(theme.colors(true));
    try testing.expect(std.meta.eql(pal.code, dark.colors.chip));
    try testing.expect(std.meta.eql(pal.code_bg, dark.colors.chip_wash));
    try testing.expect(!std.meta.eql(pal.code, dark.colors.text));
    try testing.expect(!std.meta.eql(pal.code_bg, dark.colors.raised));
    try testing.expect(theme.contrast(pal.code, pal.code_bg) >= 9);
}

test "a session dragged from the sidebar onto the right target opens in a new pane to the right" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const beta = h.t.findText("Beta") orelse return error.NoRow;
    // Press on Beta's row, drag over the chat's right edge: the targets show.
    h.t.moveTo(beta.x + 4, beta.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = 900, .y = 300 };
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = 1100, .y = 400 };
    h.t.frame();
    try testing.expect(h.t.hasText("Open to the right ◨"));
    try testing.expect(h.t.hasText("Open below ⬓"));
    h.snap("drag-to-split");
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Open to the right ◨"));
    const s = h.a.tabs.layout() orelse return error.NoSplit;
    try testing.expectEqual(tabs_axis.horizontal, s.axis);
    try testing.expectEqualStrings("b", h.a.selected.?);
    try testing.expectEqualStrings("a", s.panes.items[0].?);
}

test "the open session dragged onto its own right target: a split with it and a new chat, nothing lost" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // Alpha, the open one, is the row above Beta's (the newest first).
    const beta = h.t.findText("Beta") orelse return error.NoRow;
    h.t.moveTo(beta.x + 4, beta.y + 4 - @import("view_sidebar.zig").row_slot);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = 900, .y = 300 };
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = 1100, .y = 400 };
    h.t.frame();
    try testing.expectEqualStrings("a", h.a.view.drag.id.items);
    try testing.expect(h.t.hasText("Open to the right ◨"));
    h.t.ctx.pointerUp();
    h.t.frame();
    // The release frame's transcript was drawn with Alpha's; opening the
    // split there freed it under the frame's layout (a segfault with a long
    // one). It waits for the next frame's start.
    try testing.expect(h.a.tabs.layout() == null);
    h.t.frame();
    try testing.expect(h.a.tabs.layout() != null);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Open to the right ◨"));
    try testing.expectEqualStrings("a", h.a.selected.?);
}

test "a chat let go of mid-frame keeps its transcript until the next frame starts" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.a.transcript.entries.append(testing.allocator, .{ .id = try testing.allocator.dupe(u8, "e1"), .role = .user, .status = .complete });
    h.a.select("b", null);
    // Drawn this frame, laid out after: still there.
    try testing.expectEqual(@as(usize, 1), h.a.retired.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.retired.items[0].entries.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.transcript.entries.items.len);
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.retired.items.len);
}

test "a drag released off the targets does nothing, and isn't a click" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const beta = h.t.findText("Beta") orelse return error.NoRow;
    h.t.moveTo(beta.x + 4, beta.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = beta.x + 40, .y = beta.y + 4 };
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = beta.x + 4, .y = beta.y + 4 };
    h.t.frame();
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    try testing.expect(h.a.tabs.layout() == null);
    try testing.expectEqualStrings("a", h.a.selected.?);
}

const tabs_axis = @import("tabs.zig").Axis;

const Pattern = @import("haptic_drags.zig").Pattern;

/// The split's divider grip: the point between the panes where the
/// pointer turns to the left-right resize cursor.
fn dividerGrip(h: *Harness, y: f32) !ui.Point {
    var x: f32 = 560;
    while (x < 900) : (x += 2) {
        h.t.moveTo(x, y);
        if (h.t.ctx.cursor == .resize_left_right) return .{ .x = x, .y = y };
    }
    return error.NoDivider;
}

/// Two chats side by side, evenly.
fn splitTwo(h: *Harness) !void {
    h.a.splitOpening(.horizontal, "b");
    h.t.settle(1);
    const s = h.a.tabs.layout() orelse return error.NoSplit;
    try testing.expectApproxEqAbs(@as(f32, 0.5), s.shares.items[0], 1e-4);
}

test "haptic: the Windows divider keeps its drag when pane titles wrap and return" {
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try splitTwo(&h);
    const g = try dividerGrip(&h, 400);
    const w = h.a.view.chrome.chat_width;
    const y = h.a.view.chrome.y;
    h.a.haptic.log.clear();
    h.t.down(g.x, g.y);
    h.t.move(g.x + 0.1 * w, g.y);
    h.t.frame();
    try testing.expect(h.a.view.chrome.y > y);
    try testing.expect(h.a.pane_drag != null);
    h.t.move(g.x + 0.012 * w, g.y);
    h.t.frame();
    try testing.expectEqual(y, h.a.view.chrome.y);
    try testing.expect(h.a.pane_drag != null);
    try testing.expectEqualSlices(Pattern, &.{.alignment}, h.a.haptic.log.slice());
    try testing.expect(h.t.hasText("50% \u{00b7} 50%"));
    h.t.up();
    try testing.expect(h.a.pane_drag == null);
    try testing.expectApproxEqAbs(@as(f32, 0.5), h.a.tabs.layout().?.shares.items[0], 1e-6);
}

test "haptic: dragging a split's divider onto the half clicks once, sits there, and stays there on release" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try splitTwo(&h);
    const g = try dividerGrip(&h, 400);
    const w = h.a.view.chrome.chat_width;
    h.a.haptic.log.clear();
    h.t.down(g.x, g.y);
    // Away from the half, then back within 3% of it.
    h.t.move(g.x + 0.1 * w, g.y);
    try testing.expectEqual(@as(usize, 0), h.a.haptic.log.slice().len);
    h.t.move(g.x + 0.012 * w, g.y);
    try testing.expectEqualSlices(Pattern, &.{.alignment}, h.a.haptic.log.slice());
    // It sits on the half while near it: the pill says so.
    try testing.expect(h.t.hasText("50% \u{00b7} 50%"));
    h.t.move(g.x + 0.02 * w, g.y);
    h.t.move(g.x - 0.01 * w, g.y);
    try testing.expectEqual(@as(usize, 1), h.a.haptic.log.slice().len);
    h.t.up();
    h.t.settle(0.5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), h.a.tabs.layout().?.shares.items[0], 1e-6);
    try testing.expectEqual(@as(usize, 1), h.a.haptic.log.slice().len);
}

test "haptic: a divider dragged to its end clicks once, generic; past it, nothing more" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try splitTwo(&h);
    const g = try dividerGrip(&h, 400);
    h.a.haptic.log.clear();
    h.t.down(g.x, g.y);
    h.t.move(g.x - 200, g.y);
    h.t.move(g.x - 2000, g.y);
    h.t.move(g.x - 2100, g.y);
    try testing.expectEqualSlices(Pattern, &.{.generic}, h.a.haptic.log.slice());
    h.t.up();
}

test "haptic: with Haptic feedback off, a divider landing plays nothing" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.set(.haptics_enabled, false);
    try splitTwo(&h);
    const g = try dividerGrip(&h, 400);
    const w = h.a.view.chrome.chat_width;
    h.a.haptic.log.clear();
    h.t.down(g.x, g.y);
    h.t.move(g.x + 0.1 * w, g.y);
    h.t.move(g.x, g.y);
    h.t.move(g.x - 2000, g.y);
    h.t.up();
    try testing.expectEqual(@as(usize, 0), h.a.haptic.log.slice().len);
}

test "haptic: a session dragged onto a split target clicks once per target, not while moving inside it" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.haptic.log.clear();
    const beta = h.t.findText("Beta") orelse return error.NoRow;
    h.t.moveTo(beta.x + 4, beta.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = 700, .y = 300 };
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.haptic.log.slice().len);
    // Onto "Open to the right", around in it, then onto "Open below".
    for ([_]ui.Point{ .{ .x = 1100, .y = 400 }, .{ .x = 1090, .y = 420 }, .{ .x = 1120, .y = 300 } }) |p| {
        h.t.ctx.input.mouse = p;
        h.t.frame();
    }
    try testing.expectEqualSlices(Pattern, &.{.alignment}, h.a.haptic.log.slice());
    h.t.ctx.input.mouse = .{ .x = 600, .y = 700 };
    h.t.frame();
    try testing.expectEqualSlices(Pattern, &.{ .alignment, .alignment }, h.a.haptic.log.slice());
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.haptic.log.slice().len);
}

/// Below the first pin's middle by more than the slot's band (a point
/// within it keeps the slot above: the hysteresis).
fn wellBelowFirstPinsMiddle(h: *Harness) ui.Point {
    const r = h.a.view.pin_rows.?;
    const slot = @import("view_sidebar.zig").row_slot;
    return .{ .x = r.x + 20, .y = r.y + 4 + (slot - 2) / 2 + 3 * @import("haptic_drags.zig").slot_band };
}

test "haptic: a session dragged into the pins ticks once per slot it takes" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try dragRow(&h, "Beta", pinnedHeader);
    h.a.haptic.log.clear();
    // Alpha: from its own section (quiet), into the pins (a tick), just
    // past the first pin's middle (held: quiet), clearly past it (a tick),
    // back to Sessions (a tick).
    const r = sessionText(&h, "Alpha") orelse return error.NoRow;
    h.t.moveTo(r.x + 4, r.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = r.x + 4, .y = r.y + 14 };
    h.t.frame();
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.haptic.log.slice().len);
    // belowFirstPin is within the band of the first pin's middle: the
    // slot above holds, and it doesn't tick.
    inline for (.{ pinnedHeader, belowFirstPin, wellBelowFirstPinsMiddle, sessionsHeader }) |to| {
        h.t.ctx.input.mouse = to(&h);
        h.t.frame();
        h.t.frame();
    }
    try testing.expectEqualSlices(Pattern, &.{ .level_change, .level_change, .level_change }, h.a.haptic.log.slice());
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
}

test "haptic: let go within the band but past the radius, the divider stays on the stop it showed" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try splitTwo(&h);
    const g = try dividerGrip(&h, 400);
    const w = h.a.view.chrome.chat_width;
    h.t.down(g.x, g.y);
    h.t.move(g.x + 0.1 * w, g.y);
    h.t.move(g.x + 0.01 * w, g.y);
    // 3.6% from the half: past release-snapping's 3%, within the 4% it holds.
    h.t.move(g.x + 0.036 * w, g.y);
    try testing.expect(h.t.hasText("50% \u{00b7} 50%"));
    h.t.up();
    h.t.settle(0.5);
    try testing.expectApproxEqAbs(@as(f32, 0.5), h.a.tabs.layout().?.shares.items[0], 1e-6);
}

test "haptic: a new divider press doesn't click for where the last drag ended" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try splitTwo(&h);
    const g = try dividerGrip(&h, 400);
    const w = h.a.view.chrome.chat_width;
    // Onto the left third, let go; made even again by ⌃⌘= (not a drag).
    h.t.down(g.x, g.y);
    h.t.move(g.x - 0.08 * w, g.y);
    h.t.move(g.x - 0.165 * w, g.y);
    h.t.up();
    h.t.settle(0.5);
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), h.a.tabs.layout().?.shares.items[0], 1e-5);
    h.a.tabs.equalize();
    h.t.settle(0.5);
    h.a.haptic.log.clear();
    const g2 = try dividerGrip(&h, 400);
    h.t.down(g2.x, g2.y);
    h.t.move(g2.x + 1, g2.y);
    try testing.expectEqual(@as(usize, 0), h.a.haptic.log.slice().len);
    h.t.up();
}

test "haptic: a session let go just past a pin's middle drops where the held slot showed" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try dragRow(&h, "Beta", pinnedHeader);
    const r = sessionText(&h, "Alpha") orelse return error.NoRow;
    h.t.moveTo(r.x + 4, r.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = r.x + 4, .y = r.y + 14 };
    h.t.frame();
    h.t.frame();
    // Onto the pins' top, then within the band past Beta's middle: still
    // before Beta, and that's where it lands.
    h.t.ctx.input.mouse = pinnedHeader(&h);
    h.t.frame();
    h.t.frame();
    h.t.ctx.input.mouse = belowFirstPin(&h);
    h.t.frame();
    h.t.frame();
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.settings.pins.items.len);
    try testing.expectEqualStrings("a", h.a.settings.pins.items[0]);
}

test "haptic: a session let go a few points outside a split target it was on opens there" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var buf: [2]@import("view_drag.zig").Zone = undefined;
    const x0 = h.a.view.sidebar_width + h.a.view.seam_inset;
    const zs = @import("view_drag.zig").zones(&h.a, x0, @import("view_transcript.zig").contentWidth(&h.t.ctx, &h.a), h.t.ctx.size.h, &buf);
    const right = zs[0].rect;
    const beta = h.t.findText("Beta") orelse return error.NoRow;
    h.t.moveTo(beta.x + 4, beta.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    for ([_]ui.Point{ .{ .x = 700, .y = 300 }, .{ .x = right.x + 40, .y = 400 }, .{ .x = right.x - 3, .y = 400 } }) |p| {
        h.t.ctx.input.mouse = p;
        h.t.frame();
    }
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    const s = h.a.tabs.layout() orelse return error.NoSplit;
    try testing.expectEqual(tabs_axis.horizontal, s.axis);
}

test "haptic: a click, a hover and a drag that lands nowhere play nothing" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.haptic.log.clear();
    const beta = h.t.findText("Beta") orelse return error.NoRow;
    h.t.click(beta.x + 4, beta.y + 4);
    h.t.settle(1);
    try splitTwo(&h);
    _ = try dividerGrip(&h, 400);
    // Off the targets and back to where it began.
    const r = sessionText(&h, "Alpha") orelse return error.NoRow;
    h.t.moveTo(r.x + 4, r.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = 700, .y = 300 };
    h.t.frame();
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.haptic.log.slice().len);
}

/// Presses on `from`, moves (past the drag threshold) to what `to` gives
/// once the drag has laid the sidebar out, and lets go.
fn dragRow(h: *Harness, from: []const u8, comptime to: fn (*Harness) ui.Point) !void {
    // The session row: below the Sessions or Pinned header, not the tab's.
    const r = sessionText(h, from) orelse return error.NoRow;
    h.t.moveTo(r.x + 4, r.y + 4);
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.input.mouse = .{ .x = r.x + 4, .y = r.y + 14 };
    h.t.frame();
    h.t.frame();
    h.t.ctx.input.mouse = to(h);
    h.t.frame();
    h.t.frame();
    h.snap(c_name(from));
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
}

fn c_name(from: []const u8) []const u8 {
    return if (std.mem.eql(u8, from, "Alpha")) "pin-drag-alpha" else "pin-drag-beta";
}

fn sessionText(h: *Harness, text: []const u8) ?ui.Rect {
    const head = h.a.view.pin_header orelse h.a.view.sessions_header orelse return null;
    const top = head.y;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |t| if (std.mem.eql(u8, t.str, text) and n.rect.y > top) return n.rect,
        else => {},
    };
    return null;
}

fn pinnedHeader(h: *Harness) ui.Point {
    const r = h.a.view.pin_header.?;
    return .{ .x = r.x + 20, .y = r.y + r.h / 2 };
}

fn belowFirstPin(h: *Harness) ui.Point {
    const r = h.a.view.pin_rows.?;
    return .{ .x = r.x + 20, .y = r.y + 4 + 29 * 0.75 };
}

fn sessionsHeader(h: *Harness) ui.Point {
    const r = h.a.view.sessions_header.?;
    return .{ .x = r.x + 20, .y = r.y + r.h / 2 };
}

test "sessions dragged onto Pinned are pinned in place, and back to Sessions unpinned" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try testing.expect(!h.t.hasText("Pinned"));
    try dragRow(&h, "Beta", pinnedHeader);
    try testing.expectEqual(@as(usize, 1), h.a.settings.pins.items.len);
    try testing.expectEqualStrings("b", h.a.settings.pins.items[0]);
    try testing.expect(h.t.hasText("Pinned"));
    // Below the first pin's middle: after it.
    try dragRow(&h, "Alpha", belowFirstPin);
    try testing.expectEqual(@as(usize, 2), h.a.settings.pins.items.len);
    try testing.expectEqualStrings("a", h.a.settings.pins.items[1]);
    try dragRow(&h, "Beta", sessionsHeader);
    try testing.expectEqual(@as(usize, 1), h.a.settings.pins.items.len);
    try testing.expectEqualStrings("a", h.a.settings.pins.items[0]);
    // A drag that ends outside the sidebar leaves the pins be.
    try testing.expect(h.a.tabs.layout() == null);
}

/// Hovers a session row and clicks its ⋯ (`{row}-menu`).
fn openRowMenu(h: *Harness, title: []const u8) !void {
    const r = sessionText(h, title) orelse return error.NoRow;
    h.t.moveTo(r.x + 4, r.y + 4);
    h.t.frame();
    // The row's last icon, at its right end.
    var best: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .image => if (n.rect.x < 256 and n.rect.y < r.y + r.h and n.rect.y + n.rect.h > r.y and
            (best == null or n.rect.x > best.?.x))
        {
            best = n.rect;
        },
        else => {},
    };
    const b = best orelse return error.NoMenuButton;
    h.t.click(b.x + b.w / 2, b.y + b.h / 2);
    h.t.settle(1);
}

test "ACP Preview is opt-in for one Graff chat and survives config edits and send" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[ {"id":"a","deviceId":"d","title":"Alpha","config":{"harness":"codex"}},
        \\  {"id":"b","deviceId":"d","title":"Beta","config":{"harness":"graff","model":"fixture","reasoning":"medium","sandbox":"read-only","modelOptions":{"orchestrator":"off","serviceTier":"fast"}}} ]
    , .{});
    defer parsed.deinit();
    try h.a.chats.replace(parsed.value);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"Mutate\":{},\"Command\":{}}", .{});
    h.a.engine.state = .connected;
    try openRowMenu(&h, "Alpha");
    try testing.expect(!h.t.hasText("Try ACP v2 Preview"));
    h.press(.{ .key = ui.Shortcut.escape });
    try openRowMenu(&h, "Beta");
    try testing.expect(h.t.hasText("Try ACP v2 Preview"));
    h.snap("acp-preview-available");
    try h.t.clickText("Try ACP v2 Preview");
    h.t.settle(1);
    try testing.expect(h.a.findChat("b").?.acp_v2_preview);
    try testing.expect(!h.a.findChat("a").?.acp_v2_preview);
    try openRowMenu(&h, "Beta");
    try testing.expect(h.t.hasText("Use ACP v1"));
    h.snap("acp-preview-after");
    try h.t.clickText("Use ACP v1");
    h.t.settle(1);
    try testing.expect(!h.a.findChat("b").?.acp_v2_preview);
    try openRowMenu(&h, "Beta");
    try h.t.clickText("Try ACP v2 Preview");
    h.t.settle(1);

    h.a.openChatInTab("b");
    @import("app_agent.zig").pickReasoning(&h.a, "high");
    h.a.composer.set("Synthetic submission");
    h.a.send();
    var config_edit = false;
    var submission = false;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"harnessAcpV2Preview\":true") == null) continue;
        try testing.expect(std.mem.indexOf(u8, frame, "\"sandbox\":\"read-only\"") != null);
        try testing.expect(std.mem.indexOf(u8, frame, "\"serviceTier\":\"fast\"") != null);
        if (std.mem.indexOf(u8, frame, "\"setChatConfig\"") != null and std.mem.indexOf(u8, frame, "\"reasoning\":\"high\"") != null) config_edit = true;
        if (std.mem.indexOf(u8, frame, "\"prompt\":\"Synthetic submission\"") != null) submission = true;
    }
    try testing.expect(config_edit);
    try testing.expect(submission);
}

test "a session's ⋯ menu pins it after the last pin, and unpins it" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openRowMenu(&h, "Beta");
    try testing.expect(h.t.hasText("Rename…"));
    try testing.expect(h.t.hasText("Delete…"));
    h.snap("chat-menu");
    try h.t.clickText("Pin");
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Rename…"));
    try testing.expectEqual(@as(usize, 1), h.a.settings.pins.items.len);
    try testing.expectEqualStrings("b", h.a.settings.pins.items[0]);
    try openRowMenu(&h, "Alpha");
    try h.t.clickText("Pin");
    h.t.settle(1);
    try testing.expectEqualStrings("a", h.a.settings.pins.items[1]);
    try openRowMenu(&h, "Beta");
    try h.t.clickText("Unpin");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), h.a.settings.pins.items.len);
    try testing.expectEqualStrings("a", h.a.settings.pins.items[0]);
}

test "Copy › CodeGraff conversation link copies the GPUI app's link; a press outside closes the menu" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.device_id = try testing.allocator.dupe(u8, "dev");
    h.a.account.scope = .local; // Actual EngineInfo authority, not a guessed workspace.
    try openRowMenu(&h, "Beta");
    try h.t.clickText("Copy");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Back"));
    try testing.expect(!h.t.hasText("CodeGraff session ID"));
    h.snap("chat-menu-copy");
    try h.t.clickText("CodeGraff conversation link");
    h.t.settle(1);
    var buf: [512]u8 = undefined;
    try testing.expectEqualStrings(@import("view_chat_menu.zig").conversationLink(&buf, "b", "dev").?, h.t.clipboard.items);
    try testing.expectEqualStrings("CodeGraff conversation link copied", h.a.noticeText().?);
    try openRowMenu(&h, "Beta");
    h.t.click(700, 400);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Rename…"));
}

test "Rename… opens its dialog holding the title, Escape closes it; Delete… asks first" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try openRowMenu(&h, "Beta");
    try h.t.clickText("Rename…");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Rename session"));
    try testing.expectEqualStrings("Beta", h.a.view.dialogs.name.text());
    // Its field has the keys once the menu under it is gone.
    h.t.typeText(" two");
    h.t.settle(1);
    try testing.expectEqualStrings("Beta two", h.a.view.dialogs.name.text());
    h.snap("rename-dialog");
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.t.hasText("Rename session"));
    try openRowMenu(&h, "Beta");
    try h.t.clickText("Delete…");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Delete session?"));
    try testing.expect(h.t.containsText("\u{201C}Beta\u{201D} will be permanently deleted."));
    h.snap("delete-dialog");
    try h.t.clickText("Cancel");
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Delete session?"));
    try testing.expect(h.a.findChat("b") != null);
}

/// A right-click, with a nanoui that has them; the test is skipped before.
fn rightClick(h: *Harness, x: f32, y: f32) !void {
    if (comptime !@hasDecl(ui.Tester, "secondaryClick")) return error.SkipZigTest;
    h.t.secondaryClick(x, y);
}

/// Projects on this device and on one away since September, with a
/// session in each of two.
fn withProjects(h: *Harness) !void {
    const spaces =
        \\[{"id":"s1","deviceId":"d","path":"/work/fieldnotes"},
        \\ {"id":"s2","deviceId":"d","path":"/work/Ledger"},
        \\ {"id":"s3","deviceId":"far","path":"/work/attic"},
        \\ {"id":"s4","deviceId":"d","path":"/work/atlas"}]
    ;
    const devices =
        \\[{"id":"d","name":"Studio","platform":"macos","lastSeenAt":null},
        \\ {"id":"far","name":"Cabin","platform":"linux","lastSeenAt":"2026-09-01T00:00:00Z"}]
    ;
    const in_spaces =
        \\[{"id":"a","deviceId":"d","title":"Alpha","spaceId":"s1","archived":false,"lastMessageAt":"2026-10-03T00:00:00Z","createdAt":"2026-09-01T00:00:00Z"},
        \\ {"id":"b","deviceId":"d","title":"Beta","spaceId":"s2","archived":false,"lastMessageAt":"2026-10-02T00:00:00Z","createdAt":"2026-10-01T00:00:00Z"}]
    ;
    inline for (.{ .{ spaces, &h.a.spaces }, .{ devices, &h.a.devices }, .{ in_spaces, &h.a.chats } }) |l| {
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, l[0], .{});
        defer parsed.deinit();
        try l[1].replace(parsed.value);
    }
    h.a.resort();
    if (h.a.device_id) |old| testing.allocator.free(old);
    h.a.device_id = try testing.allocator.dupe(u8, "d");
    h.t.settle(1);
}

test "the project menu: All projects, then by name with the away device's last; a search ranks them; ↓ and Return pick one" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try withProjects(&h);
    const menus = @import("view_sidebar_menus.zig");
    try h.t.clickText("All projects");
    h.t.settle(1);
    try testing.expect(h.a.view.filter_menu);
    try testing.expect(h.t.hasText("New project"));
    try testing.expect(h.t.hasText("Offline"));
    try testing.expect(h.t.hasText("@ Cabin"));
    h.snap("project-menu");
    const rows = try menus.projectRows(&h.a, testing.allocator);
    defer testing.allocator.free(rows);
    try testing.expectEqual(menus.Row.all, rows[0]);
    const want = [_][]const u8{ "s4", "s1", "s2", "s3" };
    for (want, rows[1..]) |id, r| try testing.expectEqualStrings(id, r.space);
    // The search takes the keys: "le" puts Ledger first.
    h.t.typeText("le");
    h.t.settle(1);
    // Only the trigger's own label, not the menu's row.
    const trigger = h.a.view.filter_anchor.?;
    try testing.expect(!h.t.hasText("All projects") or h.t.findText("All projects").?.y < trigger.y + trigger.h);
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(!h.a.view.filter_menu);
    try testing.expectEqualStrings("s2", h.a.view.filter.?);
    // Only Ledger's session is listed (Alpha stays on as its tab's title).
    try testing.expect(h.t.hasText("Beta"));
    try testing.expect(h.t.findText("Alpha").?.y < 80);
    try testing.expectEqualStrings("s2", h.a.settings.spaceFilter().?);
    // The narrow sidebar fades the selected name beside its device label.
    // Activate the actual trigger, not an assumed untruncated text node.
    const selected_trigger = h.a.view.filter_anchor.?;
    h.t.click(selected_trigger.x + selected_trigger.w / 2, selected_trigger.y + selected_trigger.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 3), h.a.view.menus.active);
    h.press(.{ .key = ui.Shortcut.up });
    h.press(.{ .key = ui.Shortcut.up });
    h.press(.{ .key = ui.Shortcut.up });
    h.press(.{ .key = ui.Shortcut.enter });
    try testing.expect(h.a.view.filter == null);
    try testing.expect(h.a.settings.spaceFilter() == null);
}

test "the project menu closes on Escape, and on a press outside; New project is last" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try withProjects(&h);
    try h.t.clickText("All projects");
    h.t.settle(1);
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.view.filter_menu);
    try h.t.clickText("All projects");
    h.t.settle(1);
    h.t.click(700, 600);
    h.t.settle(1);
    try testing.expect(!h.a.view.filter_menu);
    try testing.expect(h.t.findText("New project") == null);
}

test "the view menu sorts sessions and keeps flat Archived and Compact display choices" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try withProjects(&h);
    // Alpha was called last: first.
    try testing.expectEqualStrings("a", h.a.chats.items[0].id);
    const more = h.a.view.more_anchor.?;
    h.t.click(more.x + more.w / 2, more.y + more.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.more_menu);
    try testing.expect(h.t.hasText("Last called"));
    h.snap("view-menu");
    const sort = h.t.findText("Sort").?;
    h.t.moveTo(sort.x + 4, sort.y + sort.h / 2);
    h.t.settle(1);
    try testing.expect(h.t.containsText("S\u{200A}O\u{200A}R\u{200A}T"));
    h.snap("view-menu-sort");
    try h.t.clickText("Created");
    h.t.settle(1);
    try testing.expectEqual(@import("settings.zig").Sort.created, h.a.settings.sort());
    // Beta was made last: first now; the menu stays, its value updated.
    try testing.expect(h.a.view.more_menu);
    try testing.expectEqualStrings("b", h.a.chats.items[0].id);
    try testing.expect(!h.t.hasText("Show"));
    try testing.expect(!h.t.hasText("Project icon"));
    try h.t.clickText("Archived");
    h.t.settle(1);
    try testing.expect(!h.a.settings.get(.sidebar_show_archived));
    // Display switches stay open, and expanded mode reveals detail choices.
    try testing.expect(h.a.view.more_menu);
    try h.t.clickText("Compact");
    h.t.settle(1);
    try testing.expect(!h.a.settings.get(.sidebar_compact));
    try testing.expect(h.t.hasText("Project icon"));
    try testing.expect(h.t.hasText("Agent icon"));
    try testing.expect(!h.a.settings.get(.sidebar_show_archived));
    h.press(.{ .key = ui.Shortcut.escape });
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.view.more_menu);
}

test "a right-click on a session's row opens its menu where it's clicked" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try withProjects(&h);
    const beta = h.t.findText("Beta").?;
    try rightClick(&h, beta.x + 4, beta.y + beta.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.chat_menu.open);
    try testing.expectEqualStrings("b", h.a.view.chat_menu.id.items);
    try testing.expect(h.t.hasText("Rename…"));
    // Not a click: Beta isn't opened.
    try testing.expectEqualStrings("a", h.a.selected.?);
}

test "a project right-clicked in the project menu: Rename… and Remove…, each asking first" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try withProjects(&h);
    try h.t.clickText("All projects");
    h.t.settle(1);
    const ledger = h.t.findText("Ledger").?;
    try rightClick(&h, ledger.x + 4, ledger.y + ledger.h / 2);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Rename…"));
    try testing.expect(h.t.hasText("Remove…"));
    h.snap("space-menu");
    try h.t.clickText("Remove…");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Remove project?"));
    try testing.expect(h.t.containsText("permanently deletes its 1 session on Studio"));
    h.snap("remove-project");
    // Escape closes the dialog alone; the project menu is still there.
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.t.hasText("Remove project?"));
    try testing.expect(h.a.view.filter_menu);
    const again = h.t.findText("Ledger").?;
    try rightClick(&h, again.x + 4, again.y + again.h / 2);
    h.t.settle(1);
    try h.t.clickText("Rename…");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Rename project"));
    try testing.expectEqualStrings("Ledger", h.a.view.dialogs.name.text());
    // The field has the keys, the menu under it gone or not.
    h.t.typeText(" books");
    h.t.settle(1);
    try testing.expectEqualStrings("Ledger books", h.a.view.dialogs.name.text());
    // Return in the field is the dialog's, not the menu's.
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Rename project"));
    try testing.expect(h.a.view.filter == null);
}

test "Organize › By project heads each project's sessions; Compact off shows where each runs" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try withProjects(&h);
    h.a.settings.setText("sidebarOrganization", "byProject");
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Sessions"));
    try testing.expect(h.t.hasText("fieldnotes"));
    try testing.expect(h.t.hasText("Ledger"));
    // fieldnotes' session was called last: its group first.
    try testing.expect(h.t.findText("fieldnotes").?.y < h.t.findText("Ledger").?.y);
    h.snap("organize-by-project");
    // A group shut says how many it holds.
    try h.t.clickText("Ledger");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Ledger (1)"));
    h.a.settings.setText("sidebarOrganization", "byDevice");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Studio"));
    h.a.settings.setText("sidebarOrganization", "inOneList");
    h.a.settings.set(.sidebar_compact, false);
    // The current default hides project names independently of Compact.
    h.a.settings.set(.sidebar_show_project_label, true);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Ledger"));
    // A local project's name no longer repeats the local device suffix.
    try testing.expect(!h.t.hasText("Ledger @ Studio"));
    h.snap("expanded-rows");
    h.a.settings.set(.sidebar_show_project_label, false);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Ledger"));
}

/// Settings › GitHub CI open, on no engine.
fn openGithubCi(h: *Harness) void {
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .github_ci;
    h.t.settle(1);
}

/// Shows `reply` as the engine's `CodegraffGithubRunners` answer (the GPUI
/// test's `set_runners`).
fn githubRunners(h: *Harness, reply: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, reply, .{});
    defer parsed.deinit();
    @import("view_settings_github_ci.zig").setRunners(&h.a, parsed.value);
    h.t.settle(1);
}

const github_connected =
    \\{"available": true, "enabled": true,
    \\ "installUrl": "https://github.com/apps/codegraff/installations/new",
    \\ "installations": [{
    \\   "installationId": "4242", "account": "fieldnotes-co", "accountType": "Organization",
    \\   "monthlyBudgetMicroUsd": 50000000, "usedThisMonthMicroUsd": 12500000, "maxConcurrent": 3,
    \\   "repos": [{"fullName": "fieldnotes-co/app", "enabled": true, "defaultSize": "standard", "private": true},
    \\             {"fullName": "fieldnotes-co/docs", "enabled": false}]
    \\ }],
    \\ "recentJobs": [{
    \\   "repo": "fieldnotes-co/app", "workflow": "CI", "jobName": "test",
    \\   "state": "completed", "conclusion": "success", "durationSeconds": 180, "costMicroUsd": 5000,
    \\   "htmlUrl": "https://github.com/fieldnotes-co/app/actions/runs/1/job/2"
    \\ }],
    \\ "sizes": [{"key": "standard", "cpu": 2, "memoryGiB": 4, "pricePerHourMicroUsd": 100000},
    \\           {"key": "large", "cpu": 4, "memoryGiB": 8, "pricePerHourMicroUsd": 200000}]}
;

test "Settings › GitHub CI: without an engine it says so, with Retry and Refresh" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openGithubCi(&h);
    try testing.expect(h.t.hasText("GitHub CI"));
    try testing.expect(h.t.hasText("Refresh"));
    try testing.expect(h.t.hasText("Engine not connected"));
    try testing.expect(h.t.hasText("Retry"));
    try testing.expect(!h.t.hasText("Connect GitHub"));
    h.snap("github-ci-no-engine");
}

fn copyLabelIcon(h: *Harness, label: []const u8) !usize {
    const text = h.t.findText(label) orelse return error.CopyLabelNotFound;
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (node.content == .image and node.rect.x < text.x and
            node.rect.x > text.x - 28 and @abs(node.rect.y - text.y) < 12) return i;
    }
    return error.CopyIconNotFound;
}

test "GitHub snippet copy feedback changes its icon and resets" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openGithubCi(&h);
    try githubRunners(&h, "{\"available\": true, \"enabled\": true}");
    const before = h.t.ctx.nodes.items[try copyLabelIcon(&h, "Copy")].content.image;
    try h.t.clickText("Copy");
    h.t.frame();
    try testing.expectEqualStrings(@import("runners.zig").yaml_snippet, h.t.clipboard.items);
    const copied = h.t.ctx.nodes.items[try copyLabelIcon(&h, "Copied")].content.image;
    h.snap("snippet-copy-clicked");
    try testing.expect(!std.meta.eql(before, copied));
    h.t.advance(2);
    try testing.expect(h.t.hasText("Copy"));
    try testing.expect(std.meta.eql(before, h.t.ctx.nodes.items[try copyLabelIcon(&h, "Copy")].content.image));
}

test "Settings › GitHub CI: each answer shows its panel" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openGithubCi(&h);
    try githubRunners(&h, "null");
    try testing.expect(h.t.hasText("Sign in to run GitHub Actions"));
    try testing.expect(h.t.hasText("Sign in"));
    try testing.expect(!h.t.hasText("Engine not connected"));
    try githubRunners(&h, "{}");
    try testing.expect(h.t.hasText("GitHub CI isn't available on Codegraff yet. This page fills in once it is."));
    try testing.expect(h.t.hasText("Coming soon"));
    try githubRunners(&h, "{\"available\": true, \"enabled\": false}");
    try testing.expect(h.t.hasText("GitHub CI is coming soon to your Codegraff account."));
    try githubRunners(&h, "{\"available\": true, \"enabled\": true}");
    try testing.expect(h.t.hasText("Codegraff didn't send an install link. Try Refresh."));
    try githubRunners(&h, "{\"available\": true, \"enabled\": true, \"installUrl\": \"https://github.com/apps/codegraff/installations/new\"}");
    try testing.expect(h.t.hasText("Run GitHub Actions on Codegraff"));
    try testing.expect(h.t.hasText("Connect GitHub"));
    try testing.expect(h.t.hasText("In a workflow, run a job on Codegraff:"));
    try testing.expect(h.t.hasText("    runs-on: codegraff"));
    try testing.expect(!h.t.hasText("Recent jobs"));
    h.snap("github-ci-not-connected");
    // Copy puts the snippet on the clipboard, and says so for a moment.
    try h.t.clickText("Copy");
    h.t.settle(1);
    try testing.expectEqualStrings(@import("runners.zig").yaml_snippet, h.t.clipboard.items);
    try testing.expect(h.t.hasText("Copied"));
    h.t.advance(2);
    try testing.expect(h.t.hasText("Copy"));

    h.t.resize(1200, 1400);
    try githubRunners(&h, github_connected);
    try testing.expect(!h.t.hasText("Connect GitHub"));
    for ([_][]const u8{
        "fieldnotes-co",
        "Organization · 1 of 2 repositories on",
        "Monthly budget",
        "$12.50 of $50 used this month",
        "Fork pull request budget",
        "Jobs from outside contributors stop at this amount each month.",
        "Concurrent jobs",
        "3",
        "fieldnotes-co/app",
        "Private",
        "Standard · $0.10/h",
        "fieldnotes-co/docs",
        "Connect another account",
        "Recent jobs",
        "fieldnotes-co/app · CI · test",
        "Open on GitHub",
    }) |want| {
        if (!h.t.hasText(want)) std.debug.print("missing: {s}\n", .{want});
        try testing.expect(h.t.hasText(want));
    }
    try testing.expect(h.t.hasText("Succeeded · 3m 0s · $0.005"));
    const page = &h.a.view.github_ci;
    try testing.expectEqualStrings("50", page.inputs.items[0].buf.text());
    h.snap("github-ci-connected");
}

test "Settings › GitHub CI: a bad budget is refused in place, and nothing is sent" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openGithubCi(&h);
    try githubRunners(&h, "{\"available\": true, \"enabled\": true, \"installations\": [{\"installationId\": \"1\", \"account\": \"studio\"}]}");
    try testing.expect(h.t.hasText("No repositories yet. Choose them in the Codegraff app's settings on GitHub."));
    try testing.expect(h.t.hasText("$0 used this month · no monthly budget"));
    const page = &h.a.view.github_ci;
    page.inputs.items[0].buf.set("twelve");
    try h.t.clickText("Save");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Enter a dollar amount, like 50 or 12.50."));
    try testing.expect(page.busy == null);
    h.snap("github-ci-bad-budget");
    // Editing it again clears the complaint.
    const field = h.t.findText("twelve") orelse return error.NoField;
    h.t.click(field.x + field.w, field.y + field.h / 2);
    h.t.settle(1);
    h.t.typeText("0");
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Enter a dollar amount, like 50 or 12.50."));
}

test "Settings › GitHub CI: the concurrent-jobs stepper stays within 1…8; Disconnect asks first; a size opens its menu" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openGithubCi(&h);
    h.t.resize(1200, 1400);
    try githubRunners(&h, "{\"available\": true, \"enabled\": true, \"installations\": [{\"installationId\": \"1\", \"account\": \"studio\", \"maxConcurrent\": 40, \"repos\": [{\"fullName\": \"studio/site\", \"enabled\": true}]}], \"sizes\": [{\"key\": \"standard\", \"cpu\": 2, \"memoryGiB\": 4, \"pricePerHourMicroUsd\": 100000}]}");
    try testing.expect(h.t.hasText("8"));
    try testing.expect(!h.t.hasText("40"));
    try githubRunners(&h, "{\"available\": true, \"enabled\": true, \"installations\": [{\"installationId\": \"1\", \"account\": \"studio\", \"maxConcurrent\": 0, \"repos\": [{\"fullName\": \"studio/site\", \"enabled\": true}]}], \"sizes\": [{\"key\": \"standard\", \"cpu\": 2, \"memoryGiB\": 4, \"pricePerHourMicroUsd\": 100000}]}");
    try testing.expect(h.t.hasText("1"));
    // The bare "−" and "+" are 32-point targets that say what they do.
    for ([_][]const u8{ "Fewer concurrent jobs", "More concurrent jobs" }) |label| {
        const item = for (h.t.ctx.a11y_items.items) |it| {
            if (std.mem.eql(u8, it.label, label)) break it;
        } else return error.MissingStepper;
        const r = h.t.ctx.nodes.items[item.node_index].rect;
        try testing.expect(r.w >= 32 and r.h >= 32);
        h.t.moveTo(600, 200);
        h.t.advance(0.5);
        h.t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
        h.t.advance(0.8);
        if (comptime @import("view_tooltip.zig").has) try testing.expectEqualStrings(label, h.t.tooltipText() orelse "");
    }
    try h.t.clickText("Disconnect");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Disconnect for good?"));
    // No size named: the first.
    try h.t.clickText("Standard · $0.10/h");
    h.t.settle(1);
    try testing.expect(h.t.containsText("D\u{200A}E\u{200A}F\u{200A}A\u{200A}U\u{200A}L\u{200A}T"));
    try testing.expect(h.t.hasText("Standard · 2 vCPU · 4 GB · $0.10/h"));
    h.snap("github-ci-size-menu");
    h.t.click(700, 1300);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Standard · 2 vCPU · 4 GB · $0.10/h"));
}

/// The colour of the text drawn as exactly `label`.
fn textColor(h: *Harness, label: []const u8) !ui.Color {
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .text or !std.mem.eql(u8, node.content.text.str, label)) continue;
        return node.content.text.style.color orelse error.MissingTextColor;
    }
    return error.MissingText;
}

test "Settings › GitHub CI: Disconnect is neutral at rest and turns danger only when it asks for good" {
    const theme = @import("theme.zig");
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.initTheme(dark);
        defer h.deinit();
        openGithubCi(&h);
        h.t.resize(1200, 1400);
        try githubRunners(&h, "{\"available\": true, \"enabled\": true, \"installations\": [{\"installationId\": \"1\", \"account\": \"atlas-ci\"}]}");
        const k = theme.colors(dark);
        // At rest: the page's ordinary label colour, like Save and Copy.
        try testing.expectEqualDeep(k.text, try textColor(&h, "Disconnect"));
        // The click that would disconnect: the danger ink, readable on the
        // card in either surface.
        try h.t.clickText("Disconnect");
        h.t.settle(1);
        const ink = @import("view_kit.zig").chipColors(k, .danger).ink;
        try testing.expectEqualDeep(ink, try textColor(&h, "Disconnect for good?"));
        for ([_]ui.Color{ k.card, k.shell }) |surface| try testing.expect(theme.contrast(ink, surface) >= 4.5);
        // Under way: the page's busy button (dimmed, as Saving…), not red.
        const page = &h.a.view.github_ci;
        if (page.confirm) |id| testing.allocator.free(id);
        page.confirm = null;
        page.busy = try testing.allocator.dupe(u8, "1:disconnect");
        h.t.ctx.changed = true;
        h.t.settle(1);
        try testing.expectEqualDeep(k.faint, try textColor(&h, "Disconnecting…"));
    }
}

/// Settings › Agents open, on no engine.
fn openAgents(h: *Harness) void {
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .harnesses;
    h.t.resize(1200, 1400);
    h.t.settle(1);
}

/// Shows `reply` as the engine's `ListHarnesses` answer.
fn agentList(h: *Harness, reply: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, reply, .{});
    defer parsed.deinit();
    @import("view_settings_agents.zig").setList(&h.a, parsed.value);
    h.t.settle(1);
}

/// The switch on the row titled `name`: at the card's right edge, level
/// with the middle of the title and the line under it.
fn agentToggle(h: *Harness, name: []const u8, line: []const u8) !void {
    const t = h.t.findText(name) orelse return error.NoRow;
    const m = h.t.findText(line) orelse return error.NoRow;
    const main_w = 1200 - @import("view_sidebar.zig").width;
    const col_w = @min(main_w, 768);
    const right = @import("view_sidebar.zig").width + (main_w - col_w) / 2 + col_w - 24 - 1 - 20;
    h.t.click(right - 16, (t.y + m.y + m.h) / 2);
    h.t.settle(1);
}

test "Settings › Agents: registry agent names, setup and off-by-default toggles" {
    const agents = @import("agents.zig");
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const path = try std.fs.path.join(ar, &.{ @import("parity_options").protocol_dir, "registry-agent.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, ar, .limited(4096));
    const rows = try std.json.parseFromSliceLeaky(std.json.Value, ar, text, .{});
    try agentList(&h, text);
    for (rows.array.items) |row| {
        const wire = row.object.get("id").?.string;
        const id = agents.Id.parse(wire) orelse return error.MissingRegistryAgent;
        try testing.expectEqualStrings(wire, id.wire());
        try testing.expect(h.t.hasText(row.object.get("name").?.string));
        try testing.expectEqualStrings(row.object.get("executable").?.string, agents.executableOverride(id) orelse return error.MissingOverride);
        const pin = row.object.get("package").?;
        if (pin == .string) {
            const hint = agents.manualCommand(id) orelse return error.MissingPackage;
            try testing.expect(std.mem.indexOf(u8, hint, pin.string) != null);
        } else {
            try testing.expect(agents.manualCommand(id) == null);
        }
    }
    try testing.expect(h.t.hasText("Off by default — turn on to use"));
    try testing.expect(!h.t.hasText("Engine not connected"));
    const local = agents.Id.parse("local-acp") orelse return error.MissingRegistryAgent;
    try agentToggle(&h, "Local ACP", agents.blurb(local));
    try testing.expect(h.t.hasText("Engine not connected"));
}

test "Settings › Agents: with no engine, the GPUI app's waiting page" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    for ([_][]const u8{
        "Agents",
        "This device",
        "Install agents and choose which ones CodeGraff can use.",
        "Experimental Graff ACP child agents",
        "Session titles",
        "Loading title settings…",
    }) |want| try testing.expect(h.t.hasText(want));
    // Nothing asked, nothing failed: the skeleton waits for an engine.
    try testing.expectEqual(.idle, h.a.view.agents.phase);
    try testing.expect(!h.t.hasText("Engine not connected"));
    try testing.expect(!h.t.hasText("Retry"));
    h.snap("agents-no-engine");
}

const agent_catalog =
    \\[{"id":"codex","name":"Codex","installed":true,"enabled":true},
    \\ {"id":"graff","name":"Graff","installed":true,"canInstall":true,"enabled":false},
    \\ {"id":"pi","name":"Pi","installed":false,"canInstall":false},
    \\ {"id":"cursor","name":"Cursor","installed":true,"enabled":false},
    \\ {"id":"antigravity","name":"Antigravity","installed":true,"enabled":false},
    \\ {"id":"mock","name":"Mock","installed":true}]
;

test "Settings › Agents: each row's blurb, hints and actions, as the GPUI app's" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    try agentList(&h, agent_catalog);
    for ([_][]const u8{
        "OpenAI's coding agent, driven through the Codex CLI.",
        "codegraff's graff agent over ACP (graff CLI).",
        "Install beta updates the managed Codegraff CLI for new Graff sessions.",
        "Update",
        "Install beta",
        "The pi coding agent (pi CLI).",
        "Install the pi CLI to enable. Install with `npm install -g --ignore-scripts @earendil-works/pi-coding-agent`",
        "Custom build: set PI_EXECUTABLE to that binary.",
        "Off by default — turn on to use",
        "Sign in",
    }) |want| {
        if (!h.t.hasText(want)) std.debug.print("missing: {s}\n", .{want});
        try testing.expect(h.t.hasText(want));
    }
    // The mock is the dev rig's: hidden.
    try testing.expect(!h.t.hasText("Scripted test harness."));
    // Pi can't be installed from here: no Install.
    try testing.expect(!h.t.hasText("Install"));
    h.snap("agents-rows");
}

test "Settings › Agents: the last enabled agent can't be switched off; another can be switched on" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    try agentList(&h, agent_catalog);
    // Codex is the only one on: its switch does nothing.
    try agentToggle(&h, "Codex", "OpenAI's coding agent, driven through the Codex CLI.");
    try testing.expect(!h.t.hasText("Engine not connected"));
    // Cursor is installed and off: its switch asks the engine (none here).
    try agentToggle(&h, "Cursor", "Cursor's coding agent, driven through the cursor-agent CLI.");
    try testing.expect(h.t.hasText("Engine not connected"));
}

test "Settings › Agents: graff's compact-at pills; a point set elsewhere is named" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    try agentList(&h, agent_catalog);
    try testing.expect(h.t.hasText("Compact context at"));
    for (@import("agents.zig").compact_choices) |ch| try testing.expect(h.t.hasText(ch.label));
    try testing.expect(h.t.hasText("How full the context window gets before Graff compacts. Applies to new Graff chats; /compact-at 70 changes one chat."));
    @import("view_settings_agents.zig").setCompact(&h.a, 65);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Currently 65%, set on this device."));
    @import("view_settings_agents.zig").setCompact(&h.a, 70);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Currently 70%, set on this device."));
    h.snap("agents-compact-at");
    // A pill saves through the engine; with none, the strip says so.
    try h.t.clickText("50%");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Engine not connected"));
    try testing.expect(!h.a.view.agents.compact_saving);
}

test "Settings › Agents: the device switcher lists each device, this one as You, and retargets the page" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"d2","name":"Workbench","platform":"linux","createdAt":"2026-10-02T00:00:00Z"},
        \\ {"id":"d1","name":"Studio","platform":"macos","createdAt":"2026-10-01T00:00:00Z"}]
    , .{});
    defer parsed.deinit();
    try h.a.devices.replace(parsed.value);
    h.a.device_id = try testing.allocator.dupe(u8, "d1");
    openAgents(&h);
    try agentList(&h, agent_catalog);
    try h.t.clickText("Studio");
    h.t.settle(1);
    try testing.expect(h.t.containsText("D\u{200A}E\u{200A}V\u{200A}I\u{200A}C\u{200A}E\u{200A}S"));
    try testing.expect(h.t.hasText("Workbench"));
    try testing.expect(h.t.hasText("You"));
    // Added first, listed first.
    const studio = h.t.findText("You") orelse return error.NoRow;
    const bench = h.t.findText("Workbench") orelse return error.NoRow;
    try testing.expect(studio.y < bench.y);
    h.snap("agents-device-menu");
    try h.t.clickText("Workbench");
    h.t.settle(1);
    const p = &h.a.view.agents;
    try testing.expectEqualStrings("d2", p.target.?);
    try testing.expect(!p.device_menu);
    // Another device: its rows are read again (and wait for an engine).
    try testing.expectEqual(.idle, p.phase);
    try testing.expect(!h.t.hasText("You"));
    try h.t.clickText("Workbench");
    h.t.settle(1);
    try h.t.clickText("Studio");
    h.t.settle(1);
    try testing.expect(p.target == null);
}

test "Settings › Agents: session titles name the agent and model; the agent list offers those that can title" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    try agentList(&h, agent_catalog);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"harness\":\"claude-code\",\"model\":null}", .{});
    defer parsed.deinit();
    @import("view_settings_agents.zig").setTitles(&h.a, parsed.value);
    h.t.settle(1);
    // Setup cards can put title controls below the viewport. Bring them into
    // view before clicking, as a person would, rather than clicking clipped text.
    h.t.scroll(800, 700, -5000);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Title harness"));
    try testing.expect(h.t.hasText("Automatic (cheapest model)"));
    try testing.expect(!h.t.hasText("Automatic"));
    try h.t.clickText("Claude Code");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Automatic"));
    try testing.expectEqual(@as(?bool, false), h.a.view.agents.title_menu);
}

// Agent names also occur in the installed-agent list above this menu.
fn titleAgentRow(h: *Harness, name: []const u8) ?ui.Rect {
    const top = h.t.findText("Title harness") orelse return null;
    const bottom = h.t.findText("Title model") orelse return null;
    for (h.t.ctx.nodes.items) |n| {
        if (n.rect.y <= top.y or n.rect.y >= bottom.y or n.content != .text) continue;
        if (std.mem.eql(u8, n.content.text.str, name)) return n.rect;
    }
    return null;
}

test "Settings › Agents: session titles offer enabled Graff and save its default model" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    try agentList(&h,
        \\[{"id":"graff","name":"Graff","installed":true,"enabled":true},
        \\ {"id":"codex","name":"Codex","installed":true,"enabled":false},
        \\ {"id":"claude-code","name":"Claude Code","installed":false,"enabled":true},
        \\ {"id":"cursor","name":"Cursor","installed":true,"enabled":true}]
    );
    @import("view_settings_agents.zig").setTitles(&h.a, .null);
    h.t.settle(0.3);
    h.t.scroll(800, 700, -5000);
    h.t.settle(0.5);
    try h.t.clickText("Automatic (session agent when supported)");
    h.t.settle(0.5);
    if (std.c.getenv("NANO_SNAP_DIR") != null) {
        inline for (.{ false, true }) |full| {
            h.a.setFullScreen(full);
            h.t.resize(if (full) 1440 else 1160, if (full) 960 else 786);
            inline for (.{ false, true }) |dark| {
                h.a.dark = dark;
                h.t.settle(0.5);
                h.t.scroll(800, 600, -5000);
                h.t.settle(0.5);
                h.snap("title-picker-" ++ (if (dark) "dark" else "light") ++ (if (full) "-full" else "-window"));
            }
        }
    }
    try testing.expect(titleAgentRow(&h, "Automatic") != null);
    for ([_][]const u8{ "Codex", "Claude Code", "Cursor" }) |name| {
        try testing.expect(titleAgentRow(&h, name) == null);
    }
    const graff = titleAgentRow(&h, "Graff") orelse return error.MissingGraffTitleChoice;
    try testing.expect(graff.y >= 0 and graff.y + graff.h <= h.t.size.h);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"SetTitleSettings":{"harness":"graff","model":null},"ListModels":[]}
    , .{});
    h.t.click(graff.x + graff.w / 2, graff.y + graff.h / 2);
    h.t.settle(0.3);
    var saves: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "SetTitleSettings") == null) continue;
        const request = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer request.deinit();
        const params = request.value.object.get("params").?.object;
        try testing.expectEqualStrings("graff", params.get("harness").?.string);
        try testing.expect(params.get("model") == null);
        saves += 1;
    }
    try testing.expectEqual(1, saves);
    while (h.a.engine.pump()) {}
    h.t.settle(0.3);
    try testing.expect(h.a.view.agents.title_menu == null);
    try testing.expect(h.a.view.agents.title_harness == .graff);
    try testing.expect(titleAgentRow(&h, "Graff") != null);
    try testing.expect(!h.t.hasText("Automatic (cheapest model)"));
    try testing.expect(h.t.containsText("Graff default"));
}

test "Settings › Agents: session titles preserve the chosen model when reselecting Graff" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAgents(&h);
    try agentList(&h,
        \\[{"id":"graff","name":"Graff","installed":true,"enabled":true}]
    );
    var settings = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"harness":"graff","model":"chosen-title-model"}
    , .{});
    defer settings.deinit();
    @import("view_settings_agents.zig").setTitles(&h.a, settings.value);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"SetTitleSettings":{"harness":"graff","model":null},"ListModels":[]}
    , .{});
    h.t.settle(0.3);
    h.t.scroll(800, 700, -5000);
    h.t.settle(0.5);
    const label = titleAgentRow(&h, "Graff") orelse return error.MissingGraffTitleLabel;
    h.t.click(label.x + label.w / 2, label.y + label.h / 2);
    h.t.settle(0.5);
    const automatic = titleAgentRow(&h, "Automatic") orelse return error.MissingTitleMenu;
    const bottom = h.t.findText("Title model") orelse return error.MissingTitleModel;
    const option = for (h.t.ctx.nodes.items) |n| {
        if (n.rect.y <= automatic.y or n.rect.y >= bottom.y or n.content != .text) continue;
        if (std.mem.eql(u8, n.content.text.str, "Graff")) break n.rect;
    } else return error.MissingGraffTitleChoice;
    h.t.click(option.x + option.w / 2, option.y + option.h / 2);
    h.t.settle(0.3);
    while (h.a.engine.pump()) {}
    h.t.settle(0.3);
    try testing.expect(h.a.view.agents.title_menu == null);
    for (h.a.engine.sent.items) |frame| {
        try testing.expect(std.mem.indexOf(u8, frame, "SetTitleSettings") == null);
    }
    try testing.expectEqualStrings("chosen-title-model", h.a.view.agents.title_model orelse return error.LostTitleModel);
    try testing.expect(h.t.hasText("chosen-title-model"));
}

/// Settings › Accounts open, on no engine.
fn openAccounts(h: *Harness) void {
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .agents;
    h.t.settle(1);
}

/// Shows `reply` as the engine's answer to `which`'s call.
fn accountsReply(h: *Harness, comptime which: []const u8, reply: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, reply, .{});
    defer parsed.deinit();
    @field(@import("view_settings_accounts.zig"), which)(&h.a, parsed.value);
    h.t.settle(1);
}

test "Settings › Accounts: without an engine, as the GPUI app's: loading cards, ChatGPT unknown, the failure with Click to retry" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAccounts(&h);
    // accounts-by-agent AB-U10: graff's group says it couldn't check, and
    // offers no sign-in that can't work without an engine.
    for ([_][]const u8{ "Provider accounts", "Refresh", "CodeGraff", "View usage", "graff", "Couldn't check: Engine not connected", "Engine not connected", "Click to retry" }) |want| {
        if (!h.t.hasText(want)) std.debug.print("missing: {s}\n", .{want});
        try testing.expect(h.t.hasText(want));
    }
    try testing.expect(!h.t.hasText("Continue with ChatGPT"));
    try testing.expect(!h.t.containsText("graff login chatgpt-new"));
    try testing.expect(!h.t.hasText("graff providers"));
    try testing.expect(h.t.containsText("Switching rewrites the CLI"));
    try testing.expect(!h.t.containsText("Sign out"));
    try testing.expect(!h.t.hasText("Add account"));
    try testing.expect(!h.t.hasText("Claude Code"));
    // Retrying without an engine fails again, in place.
    try h.t.clickText("Click to retry");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Engine not connected"));
    // No sign-in was offered, so none started.
    try testing.expect(h.a.view.accounts.login.flow == null);
    h.snap("accounts-no-engine");
}

const accounts_snapshot =
    \\{"accounts": [
    \\  {"id": "c1", "harness": "claude-code", "email": "ada@example.com", "planLabel": "Max", "active": true, "switchable": true,
    \\   "usageWindows": [{"label": "5h", "usedFraction": 0.42, "resetsAt": null}, {"label": "Weekly", "usedFraction": 0.86, "resetsAt": null}]},
    \\  {"id": "c2", "harness": "claude-code", "email": "bea@example.com", "planLabel": "Pro", "active": false, "switchable": true},
    \\  {"id": "c3", "harness": "claude-code", "email": null, "displayName": "Kit", "planLabel": null, "active": false, "switchable": false}],
    \\ "warnings": [{"harness": "codex", "message": "Keychain didn't let CodeGraff read the Codex login."}]}
;

test "Settings › Accounts: accounts with plans, Active, meters; empty providers; CodeGraff usage; graff's sign-ins" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1200, 2200);
    openAccounts(&h);
    try accountsReply(&h, "setSnapshot", accounts_snapshot);
    try accountsReply(&h, "setUsage",
        \\{"email": "cg@example.com", "tier": "Team", "credits_micro_usd": 12340000, "spend_30d_micro_usd": 2500000,
        \\ "requests_30d": 31, "key_budget_monthly_micro_usd": 20000000, "key_spend_monthly_micro_usd": 5000000, "key_budget_resets_at": ""}
    );
    try accountsReply(&h, "setGraffLogins",
        \\[{"id": "xai", "name": "xAI", "signedIn": true, "account": "x@example.com"},
        \\ {"id": "kimi", "name": "Kimi", "signedIn": false},
        \\ {"id": "chatgpt-new", "name": "ChatGPT", "signedIn": true, "account": "g@example.com", "planUsage": true}]
    );
    for ([_][]const u8{
        // Three accounts and the CodeGraff sign-in.
        "4",
        "Sign out of CodeGraff",
        "cg@example.com",
        "Graff CLI account on this device",
        "$12.34 credits available",
        "$2.50 spent · 31 requests in 30 days",
        // "Key budget", cut at the meter's 48-point label as GPUI's.
        "25% used",
        "Team",
        // accounts-by-agent: the plan chip says the plan; the line, who.
        "Signed in as g@example.com",
        "Manage usage",
        "xAI",
        "Signed in as x@example.com",
        "Kimi",
        "Sign in",
        "Claude Code",
        "ada@example.com",
        "In use",
        "Max",
        "5h",
        "42% used",
        "Weekly",
        "86% used",
        "bea@example.com",
        "Pro",
        "Usage unavailable",
        "Switch",
        "Kit",
        "Credentials unavailable",
        "Keychain didn't let CodeGraff read the Codex login.",
        "Not signed in",
        "Cursor isn't connected on this device. Connect it to run Cursor sessions.",
        "Add account",
    }) |want| {
        if (!h.t.hasText(want)) std.debug.print("missing: {s}\n", .{want});
        try testing.expect(h.t.hasText(want));
    }
    try testing.expect(!h.t.hasText("Engine not connected"));
    // accounts-by-agent: nothing is wrong with xAI's sign-in, so no Sign in again.
    try testing.expect(!h.t.hasText("Sign in again"));
    // graff's `codex` is only an alias of the ChatGPT sign-in: no row of its
    // own, and graff's providers follow the listing's order.
    try testing.expect(!h.t.containsText("old Codex"));
    try testing.expect(!h.t.containsText("Separate from Codex"));
    try testing.expect(!h.t.containsText("legacy Codex login"));
    try testing.expect(h.t.findText("xAI").?.y < h.t.findText("Kimi").?.y);
    // The engine's order holds: the active account isn't moved first.
    try testing.expect(h.t.findText("ada@example.com").?.y < h.t.findText("bea@example.com").?.y);
    h.snap("accounts-ready");
    // Switch without an engine leaves the row be.
    try h.t.clickText("Switch");
    h.t.settle(1);
    try testing.expect(h.a.view.accounts.busy_account == null);
}

test "Settings › Accounts: the add-account dialog's paste-code and browser bodies; Copy, then Escape closes it" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    openAccounts(&h);
    const p = &h.a.view.accounts;
    // As StartAgentLogin answers for Claude: open the page, paste the code.
    p.login.flow = .{ .stage = .paste, .harness = .claude_code, .start = .{ .login_id = "l1", .url = "https://example.com/oauth/authorize?state=demo", .mode = .paste_code } };
    p.login.focus_code = true;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Add Claude account"));
    try testing.expect(h.t.hasText("Reopen the authorization page"));
    try testing.expect(h.t.hasText("Or copy this link into any browser"));
    try testing.expect(h.t.hasText("Add account"));
    try testing.expect(h.t.hasText("Cancel"));
    // The field has the keys.
    h.t.typeText("abc123");
    h.t.settle(1);
    try testing.expectEqualStrings("abc123", p.login.code.text());
    h.snap("accounts-paste-code");
    try h.t.clickText("Copy");
    h.t.settle(1);
    try testing.expectEqualStrings("https://example.com/oauth/authorize?state=demo", h.t.clipboard.items);
    try testing.expect(h.t.hasText("Copied"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(p.login.flow == null);
    try testing.expect(!h.t.hasText("Add Claude account"));
    // A graff device-code sign-in: the code to confirm, then the wait.
    p.login.flow = .{ .stage = .browser, .harness = .graff, .provider = try testing.allocator.dupe(u8, "xai"), .start = .{ .login_id = "l2", .url = "https://example.com/device", .mode = .browser, .code = "WXYZ-1234" } };
    h.t.settle(1);
    try testing.expect(h.t.hasText("Sign in to xAI"));
    try testing.expect(h.t.hasText("Finish signing in to xAI in your browser. graff saves the login itself, so nothing is copied into CodeGraff."));
    try testing.expect(h.t.hasText("Confirm this code on the page"));
    try testing.expect(h.t.hasText("WXYZ-1234"));
    try testing.expect(h.t.hasText("Waiting for the browser…"));
    h.snap("accounts-browser");
    try h.t.clickText("Cancel");
    h.t.settle(1);
    try testing.expect(p.login.flow == null);
}

const sandboxes_reply =
    \\{"enabled": true,
    \\ "sandboxes": [
    \\  {"id": "sbx-run", "provider": "fleet", "name": "Field cloud", "state": "running", "harness": true, "keepRunning": false,
    \\   "cpu": 2, "memoryGiB": 4, "pricePerHourMicroUsd": 100000},
    \\  {"id": "sbx-bare", "provider": "fleet", "name": "Half set up", "state": "running", "harness": false},
    \\  {"id": "sbx-nap", "provider": "fleet", "name": "Napping box", "state": "paused", "harness": true},
    \\  {"id": "tmp-7", "provider": "daytona", "state": "paused", "tier": "ephemeral"}],
    \\ "sizes": [
    \\  {"id": "standard", "cpu": 2, "memoryGiB": 4, "diskGiB": 40, "pricePerHourMicroUsd": 100000, "default": true},
    \\  {"id": "large", "cpu": 4, "memoryGiB": 8, "diskGiB": 80, "pricePerHourMicroUsd": 200000}]}
;

test "Settings › Accounts: cloud sandboxes with each one's buttons, Delete asking first, the size choice, and the running strip" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1200, 2400);
    openAccounts(&h);
    try testing.expect(!h.t.hasText("Cloud sandboxes"));
    try accountsReply(&h, "feedSandboxes", sandboxes_reply);
    for ([_][]const u8{
        "Cloud sandboxes",
        "Field cloud",
        "Running · 2 vCPU · 4 GB · $0.10/h",
        "Keep running",
        "Half set up",
        "Running · CodeGraff not set up",
        "Set up CodeGraff",
        "Napping box",
        "Paused — memory and files kept",
        "Start",
        "Temporary sandbox",
        "Paused",
        "Copy ID",
        "CodeGraff cloud",
        "Standard",
        "2 vCPU · 4 GB · 40 GB · $0.10/h",
        "Large",
        "4 vCPU · 8 GB · 80 GB · $0.20/h",
        "Create",
        "Create temporary",
        // The strip in the settings sidebar: two running, so Turn off all.
        "Turn off all",
    }) |want| {
        if (!h.t.hasText(want)) std.debug.print("missing: {s}\n", .{want});
        try testing.expect(h.t.hasText(want));
    }
    try testing.expect(h.t.containsText("Cloud sandbox"));
    // Cut to the strip's width: "Billed per second until you turn it off".
    try testing.expect(h.t.containsText("Billed per"));
    h.snap("accounts-sandboxes");
    const cl = &h.a.view.accounts.cloud;
    // Delete asks first; nothing is sent.
    var deletes: usize = 0;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |t| if (std.mem.eql(u8, t.str, "Delete")) {
            deletes += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 4), deletes);
    try h.t.clickText("Delete");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Delete for good?"));
    try testing.expectEqualStrings("sbx-run", cl.confirm_delete.?);
    try testing.expect(cl.busy == null);
    // Copy ID puts the temporary one's id on the clipboard.
    try h.t.clickText("Copy ID");
    h.t.settle(1);
    try testing.expectEqualStrings("tmp-7", h.t.clipboard.items);
    // The size choice: Standard by default, Large once picked.
    try testing.expect(cl.size == null);
    try h.t.clickText("Large");
    h.t.settle(1);
    try testing.expectEqualStrings("large", cl.size.?);
    // Without an engine, Create starts nothing.
    try h.t.clickText("Create");
    h.t.settle(1);
    try testing.expect(!cl.creating);
    // A Turn off under way reads so, and dims its row's buttons.
    cl.busy = try testing.allocator.dupe(u8, "sbx-run");
    cl.busy_action = "stop";
    h.t.settle(1);
    try testing.expect(h.t.hasText("Turning off…"));
    // Where the feature is off, no card and no strip.
    try accountsReply(&h, "feedSandboxes", "{\"enabled\": false, \"sandboxes\": []}");
    try testing.expect(!h.t.hasText("Cloud sandboxes"));
    try testing.expect(!h.t.hasText("Turn off all"));
}

fn copyActionRect(h: *Harness, label: []const u8) !ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, label)) return h.t.ctx.node(node.parent).rect,
        else => {},
    };
    return error.CopyActionMissing;
}

test "sandbox copy feedback confirms only the copied ID and resets" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1200, 2400);
    openAccounts(&h);
    try accountsReply(&h, "feedSandboxes",
        \\{"enabled":true,"sandboxes":[
        \\ {"id":"temporary-one","provider":"daytona","state":"paused","tier":"ephemeral"},
        \\ {"id":"temporary-two","provider":"daytona","state":"paused","tier":"ephemeral"}]}
    );
    const copy_target = try copyActionRect(&h, "Copy ID");
    const delete_target = try copyActionRect(&h, "Delete");
    try h.t.clickText("Copy ID");
    h.t.frame();
    try testing.expectEqualStrings("temporary-one", h.t.clipboard.items);
    h.snap("sandbox-copy-clicked");
    try testing.expect(h.t.hasText("Copied"));
    try testing.expectEqual(copy_target, try copyActionRect(&h, "Copied"));
    try testing.expectEqual(delete_target, try copyActionRect(&h, "Delete"));
    // The other row has not acquired a tick/label merely by being a copy button.
    try testing.expect(h.t.hasText("Copy ID"));
    h.t.advance(0.8);
    try h.t.clickText("Copied");
    h.t.advance(0.5);
    try testing.expect(h.t.hasText("Copied"));
    h.t.advance(0.8);
    try testing.expect(!h.t.hasText("Copied"));
    try h.t.clickText("Copy ID");
    h.t.frame();
    try h.t.clickText("Copy ID");
    h.t.frame();
    try testing.expectEqualStrings("temporary-two", h.t.clipboard.items);
    try testing.expect(h.t.hasText("Copied"));
}

test "a failed MCP server's problem line keeps its row the height of its text" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const v = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"name":"alpha-tools","source":"global","transport":"stdio","origin":"alpha","enabled":true,"state":"failed","error":"the server exited during startup","toolCount":0,"tools":[]},
        \\ {"name":"beta-tools","source":"global","transport":"stdio","origin":"beta","enabled":true,"state":"on_demand","toolCount":2,"tools":[]}]
    , .{});
    defer v.deinit();
    try h.a.mcp.servers.replace(v.value);
    h.a.mcp.phase = .loaded;
    h.a.settings.section = .mcp;
    @import("view_settings.zig").open(&h.a);
    h.t.settle(1);
    const problem = h.t.findText("the server exited during startup").?;
    const next = h.t.findText("beta-tools").?;
    // One line of problem, the row's 14 below, the divider, 14 above the
    // next name: well under 60 (at a word a line it was ~150).
    try testing.expect(next.y - (problem.y + problem.h) < 60);
    h.snap("mcp-failed-row");
}

test "opening a chat marks it seen here at once: its Done gives way to its time (mark_chat_seen)" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats_ =
        \\[{"id":"a","deviceId":"d","title":"Alpha","archived":false,"lastMessageAt":"2026-10-03T00:00:00Z","lastSeenAt":"2026-10-04T00:00:00Z"},
        \\ {"id":"b","deviceId":"d","title":"Beta","archived":false,"lastMessageAt":"2026-10-02T00:00:00Z"}]
    ;
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, chats_, .{});
    defer parsed.deinit();
    try h.a.chats.replace(parsed.value);
    h.t.settle(1);
    const ws = @import("workspace.zig");
    try testing.expect(ws.unseen(h.a.findChat("b").?));
    h.a.openChat("b", null);
    h.t.settle(1);
    try testing.expect(!ws.unseen(h.a.findChat("b").?));
}

test "next session that needs you: Cmd+Shift+J goes there without a split" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try testing.expectEqualStrings("a", h.a.selected.?);
    // Nothing wants you: the shortcut leaves the open chat alone.
    h.press(.{ .key = 'j', .cmd = true, .shift = true });
    try testing.expectEqualStrings("a", h.a.selected.?);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"b","status":"awaitingInput"}]
    , .{});
    defer parsed.deinit();
    try h.a.sessions.replace(parsed.value);
    h.press(.{ .key = 'j', .cmd = true, .shift = true });
    try testing.expectEqualStrings("b", h.a.selected.?);
    // It is the only one: pressing again stays put.
    h.press(.{ .key = 'j', .cmd = true, .shift = true });
    try testing.expectEqualStrings("b", h.a.selected.?);
    // Settings lists it with the window's fixed keys.
    var listed = false;
    for (@import("shortcuts.zig").fixed) |f| if (f.chord) |chord| {
        if (std.meta.eql(chord, ui.Shortcut{ .key = 'j', .cmd = true, .shift = true })) listed = true;
    };
    try testing.expect(listed);
}

test "visible chat completion clears Done without reopening the chat" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const ws = @import("workspace.zig");
    const state = "[" ++ chats ++ ",[{\"chatId\":\"a\",\"status\":\"idle\",\"lastCompletedTurn\":\"reply\"}]]";
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, state, .{});
    defer parsed.deinit();
    try h.a.chats.replace(parsed.value.array.items[0]);
    try h.a.sessions.replace(parsed.value.array.items[1]);
    const settled = ws.sessionOf(h.a.sessions.items, "a").?;
    try testing.expectEqual(ws.Mark.completed, ws.markOf(h.a.findChat("a").?, settled, h.a.nowMs()));
    h.t.ctx.input.window_active = true;
    h.t.settle(1);
    h.snap("active-chat-done");
    try testing.expect(!ws.unseen(h.a.findChat("a").?));
    try testing.expectEqual(ws.Mark.idle, ws.markOf(h.a.findChat("a").?, settled, h.a.nowMs()));
    try testing.expect(ws.unseen(h.a.findChat("b").?));
    h.press(.{ .key = 'b', .cmd = true });
    h.press(.{ .key = 'b', .cmd = true });
    try testing.expect(!ws.unseen(h.a.findChat("a").?));
}
test "visible chat completion stays unread while inactive or hidden" {
    for (0..5) |hidden| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, chats, .{});
        defer parsed.deinit();
        try h.a.chats.replace(parsed.value);
        h.t.ctx.input.window_active = hidden != 0;
        h.a.view.settings_open = hidden == 1;
        h.a.view.write_open = hidden == 2;
        if (hidden == 3) h.a.bots.page = .inbox;
        if (hidden == 4) h.a.view.strip.expanded = .host;
        h.t.settle(1);
        try testing.expect(@import("workspace.zig").unseen(h.a.findChat("a").?));
        h.t.ctx.input.window_active = true;
        h.a.view.settings_open = false;
        h.a.view.write_open = false;
        h.a.bots.page = .none;
        h.a.view.strip.expanded = null;
        h.t.settle(1);
        try testing.expect(!@import("workspace.zig").unseen(h.a.findChat("a").?));
    }
}

test "a live snapshot asking for Settings draws it in that frame alone: the window is left as it was" {
    if (comptime !@hasField(ui.Context, "snapshot_request")) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const section = h.a.settings.section;
    h.t.ctx.snapshot_request = "settings:archived";
    h.t.frame();
    try testing.expect(h.t.hasText("Archived sessions"));
    h.t.ctx.snapshot_request = "";
    h.t.settle(1);
    try testing.expect(!h.a.view.settings_open);
    try testing.expectEqual(section, h.a.settings.section);
    try testing.expect(!h.t.hasText("Search settings"));
}

test "a finished turn keeps edit results in its tree while Changes retains review actions" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"t","kind":"text","text":"Tidy it"}]},
        \\ {"id":"r","role":"assistant","parts":[
        \\  {"id":"e1","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/parser.rs"},"diffStats":[{"path":"src/parser.rs","additions":3,"deletions":1}]},
        \\  {"id":"e2","kind":"tool","resolved":true,"call":{"kind":"writeFile","path":"notes/CHANGELOG.md"},"diff":{"path":"notes/CHANGELOG.md","newText":"a\nb\n"}},
        \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"ls"}},
        \\  {"id":"d","kind":"text","text":"Done."}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    h.snap("turn-edit-summary");
    // The turn's changes are one quiet line under the reply, in the
    // transcript's flow: never the retired card over the composer.
    try expectOneChangesLine(&h, "Done.");
    try h.t.clickText("Ran 1 command · edited 2 files");
    h.t.settle(1);
    try testing.expect(h.t.hasText("parser.rs"));
    try testing.expect(h.t.hasText("CHANGELOG.md"));
    try testing.expect(h.t.hasText("+3"));
    try testing.expect(h.t.hasText("−1"));
    // Changes is still independently available; the removed composer card
    // must not be restored merely to reach its existing review actions.
    @import("app_panels.zig").addDiffsTab(&h.a);
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    try testing.expect(h.a.panels.activeTab().?.kind == .diffs);
    try testing.expect(!h.t.hasText("Showing"));
    // The working tree's diff ends on a footer that throws the changes away
    // and asks first. Nothing there claims to keep them: they are on disk.
    var d: @import("app_panels.zig").Diff = .{ .arena = .init(testing.allocator), .additions = 1, .deletions = 1 };
    d.files = try @import("diff.zig").parse(d.arena.allocator(),
        \\diff --git a/src/parser.rs b/src/parser.rs
        \\--- a/src/parser.rs
        \\+++ b/src/parser.rs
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
    h.snap("changes-review-footer");
    testing.expect(h.t.containsText("new();")) catch |err| {
        std.debug.print("assertion at {s}:{d}\n", .{ @src().file, @src().line });
        return err;
    };
    try testing.expect(!h.t.containsText("Undo reverts"));
    try h.t.clickText("Discard all changes");
    h.t.settle(1);
    try testing.expect(h.a.panels.discard_confirm);
    try testing.expect(h.t.hasText("Discard working tree changes?"));
    try h.t.clickText("Cancel");
    h.t.settle(1);
    try testing.expect(!h.a.panels.discard_confirm);
    try testing.expect(!h.t.hasText("Keep changes"));
    h.press(.{ .key = 'r', .cmd = true });
    try testing.expect(!h.a.panels.host_open);
    // Closing Changes leaves the line where it was, still the only one.
    try expectOneChangesLine(&h, "Done.");
    try testing.expect(h.t.hasText("Ran 1 command · edited 2 files"));
}

/// One "2 files changed … · Review" line, under `answer` and above the
/// composer: in the transcript, not floating over the dock.
fn expectOneChangesLine(h: *Harness, answer_text: []const u8) !void {
    var titles: usize = 0;
    var reviews: usize = 0;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| {
            if (std.mem.eql(u8, tx.str, "2 files changed")) titles += 1;
            if (std.mem.eql(u8, tx.str, "Review")) reviews += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), titles);
    try testing.expectEqual(@as(usize, 1), reviews);
    try testing.expect(!h.t.hasText("Showing"));
    const review = h.t.findText("Review").?;
    const answer = h.t.findText(answer_text) orelse return error.AnswerMissing;
    const composer = h.a.view.composer_anchor orelse return error.ComposerMissing;
    try testing.expect(review.y > answer.y + answer.h);
    try testing.expect(review.y + review.h < composer.y);
}

test "an opened edit step shows its code as a diff, and a thinned one its files" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"t","kind":"text","text":"Tidy it"}]},
        \\ {"id":"r","role":"assistant","parts":[
        \\  {"id":"e1","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/lexer.rs"},"diff":{"path":"src/lexer.rs","oldText":"fn lex() {\n    old_token();\n}\n","newText":"fn lex() {\n    new_token();\n}\n"}},
        \\  {"id":"e2","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"src/parser.rs"},"diffStats":[{"path":"src/parser.rs","additions":3,"deletions":1}]},
        \\  {"id":"d","kind":"text","text":"Done."}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.a.settings.set(.transcript_compact_mode, false);
    // The run of steps open, the steps themselves closed: no code yet.
    h.a.view.toggleGroup(h.a.gpa, "r/e1", false);
    // Tool folds schedule bounded 30Hz frames rather than a continuous
    // animation. Advance that clock before clicking the moving row.
    h.t.advance(0.3);
    h.t.settle(1);
    try testing.expect(h.t.hasText("lexer.rs"));
    testing.expect(!h.t.containsText("new_token();")) catch |err| {
        std.debug.print("assertion at {s}:{d}\n", .{ @src().file, @src().line });
        return err;
    };
    try h.t.clickText("lexer.rs");
    h.t.settle(1);
    h.snap("edit-step-diff");
    try testing.expect(h.t.hasText("@@ -1,3 +1,3 @@"));
    testing.expect(h.t.containsText("old_token();")) catch |err| {
        std.debug.print("assertion at {s}:{d}\n", .{ @src().file, @src().line });
        return err;
    };
    testing.expect(h.t.containsText("new_token();")) catch |err| {
        std.debug.print("assertion at {s}:{d}\n", .{ @src().file, @src().line });
        return err;
    };
    try h.t.clickText("parser.rs");
    h.t.settle(1);
    try testing.expect(h.t.hasText("src/parser.rs"));
}

test "the context ring sits at the footer's right; resting on it opens the card of what fills the context" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try testing.expect(!h.t.hasText("23%"));
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"t","kind":"text","text":"Read the parser"}]},
        \\ {"id":"r","role":"assistant","parts":[
        \\  {"id":"f","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"src/parser.rs"},"outputBytes":36000},
        \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"cargo test"},"outputBytes":8000},
        \\  {"id":"d","kind":"text","text":"Done."}]}],
        \\ "contextUsage":{"tokens":46200,"window":200000,"savings":{"handleBytes":96000,"compactedTokens":0,"cacheReadTokens":9000}}}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    const pct = h.t.findText("23%") orelse return error.NoRing;
    const pill = h.a.view.composer_anchor.?;
    try testing.expect(pct.x > pill.x + pill.w / 2 and pct.y > pill.y + pill.h);
    try testing.expect(!h.t.hasText("Context"));
    const entered = h.t.time;
    h.t.moveTo(pct.x + 2, pct.y + 4);
    h.t.time = entered + 0.219;
    h.t.frame();
    try testing.expect(!h.t.hasText("Context"));
    h.t.time = entered + 0.221;
    h.t.frame();
    try testing.expect(h.t.hasText("Context"));
    h.t.advance(0.14);
    h.snap("context-card");
    // The counter rolls a character at a time, so each is its own text.
    for ([_][]const u8{ "Context", "reading", "4", "6", "k", "of 200k", "Files", "9.0k", "Commands", "2.0k", "System & other", "24k", "saved by graff" }) |t|
        if (!h.t.hasText(t)) {
            std.debug.print("missing {s}\n", .{t});
            return error.MissingText;
        };
    // The count is said once, at the top.
    for ([_][]const u8{ "153k free of 200k", "46,200 / 200,000 tokens", "153,800 tokens remaining" }) |t|
        try testing.expect(!h.t.hasText(t));
    // Crossing the gap does not restart the reveal or keep a pending hide.
    const card = h.a.view.context.card orelse return error.NoCard;
    const opened = h.a.view.context.opened_at;
    h.t.moveTo(card.x + card.w + 2, card.y + card.h / 2);
    h.t.advance(0.12);
    h.t.moveTo(card.x + card.w / 2, card.y + card.h / 2);
    h.t.advance(0.7);
    try testing.expect(h.t.hasText("saved by graff"));
    try testing.expectEqual(opened, h.a.view.context.opened_at);
    const left = h.t.time;
    h.t.moveTo(20, 400);
    h.t.time = left + 0.159;
    h.t.frame();
    try testing.expect(h.t.hasText("saved by graff"));
    h.t.time = left + 0.161;
    h.t.frame();
    try testing.expect(!h.t.hasText("saved by graff"));
    // GPUI's footer hit area reaches 4 points past the pill's right edge.
    const ring = h.a.view.context.anchor orelse return error.NoRing;
    h.t.moveTo(ring.x + ring.w + 3, ring.y + ring.h / 2);
    h.t.advance(0.7);
    try testing.expect(h.t.hasText("Context"));
}

test "the context ring finishes its reveal in 120 ms and skips it with reduced motion" {
    const reveal = @import("view_context.zig").revealProgress;
    try testing.expectEqual(@as(f32, 0), reveal(0, false));
    try testing.expectApproxEqAbs(@as(f32, 0.96875), reveal(0.060, false), 0.00001);
    try testing.expectEqual(@as(f32, 1), reveal(0.120, false));
    try testing.expectEqual(@as(f32, 1), reveal(0, true));
}

test "the context ring appears by 350 ms in both themes and window modes" {
    var visible: usize = 0;
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |full| {
        var h: Harness = undefined;
        try h.initTheme(dark);
        defer h.deinit();
        h.a.offscreen = true;
        h.a.settings.setText("surface", "opaque");
        if (full) h.a.setFullScreen(true);
        h.a.transcript.window = 200_000;
        h.a.transcript.tokens = 46_200;
        h.t.settle(1);
        const pct = h.t.findText("23%") orelse return error.NoRing;
        const entered = h.t.time;
        h.t.moveTo(pct.x + 2, pct.y + 4);
        h.t.time = entered + 0.221;
        h.t.frame();
        h.t.time = entered + 0.350;
        h.t.frame();
        var name: [80]u8 = undefined;
        h.snap(try std.fmt.bufPrint(&name, "context-350ms-{s}-{s}", .{
            if (full) @as([]const u8, "fullscreen") else "window",
            if (dark) @as([]const u8, "dark") else "light",
        }));
        if (h.t.hasText("23% used")) visible += 1;
    };
    try testing.expectEqual(@as(usize, 4), visible);
}

test "the context ring ignores a flyover and dismisses on Escape or an outside click" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.transcript.window = 200_000;
    h.a.transcript.tokens = 46_200;
    h.t.settle(1);
    const pct = h.t.findText("23%") orelse return error.NoRing;
    h.t.moveTo(pct.x + 2, pct.y + 4);
    h.t.advance(0.10);
    h.t.moveTo(20, 400);
    h.t.advance(0.35);
    try testing.expect(!h.a.view.context.open);
    h.t.moveTo(pct.x + 2, pct.y + 4);
    h.t.advance(0.55);
    try testing.expect(h.a.view.context.open and !h.a.view.context.pinned);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.view.context.open);
    h.t.advance(0.6);
    try testing.expect(!h.a.view.context.open);
    h.t.click(pct.x + 2, pct.y + 4);
    try testing.expect(h.a.view.context.pinned and h.t.hasText("23% used"));
    h.t.click(20, 400);
    try testing.expect(!h.a.view.context.open);
    // Clicking outside an unpinned card skips the pointer crossing grace.
    h.t.moveTo(pct.x + 2, pct.y + 4);
    h.t.advance(0.35);
    try testing.expect(h.a.view.context.open and !h.a.view.context.pinned);
    h.t.click(20, 400);
    try testing.expect(!h.a.view.context.open);
}

test "answering a question keeps its text alive through the frame that drew it" {
    // Submit and Cancel run mid-build, after the question and its options
    // were handed to the frame; layout and paint read them next.
    for ([_][]const u8{ "Stop turn", "Submit" }) |button| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        // This lifetime probe exercises successful completion; failed requests
        // intentionally restore their question and draft for retry (#479).
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"QueueCommand":{}}
        , .{});
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"reset":[{"id":"ask","role":"assistant","status":"complete","parts":[{"kind":"input","id":"r1","requestId":"r1","resolved":false,
            \\  "questions":[{"id":"q1","header":"Approach","question":"A synthetic question that wraps","options":["First option","Second option"],"multiSelect":true}]}]}]}
        , .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        h.t.settle(1);
        if (std.mem.eql(u8, button, "Submit")) try h.t.clickText("First option");
        h.t.settle(1);
        const r = h.t.findText(button) orelse return error.TextNotFound;
        h.t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
        h.t.ctx.input.click_count = 1;
        h.t.ctx.pointerDown();
        h.t.frame();
        h.t.ctx.pointerUp();
        h.t.frame();
        try testing.expect(h.a.wizard == null);
        // Debug fills freed memory with 0xaa; four in a row is never UTF-8.
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| try testing.expect(std.mem.indexOf(u8, tx.str, "\xaa\xaa\xaa\xaa") == null),
            else => {},
        };
        h.t.settle(1);
        try testing.expect(!h.t.hasText("Stop turn"));
    }
}

test "an agent's question shows its Markdown, not its markup" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"ask","role":"assistant","status":"complete","parts":[{"kind":"input","id":"r1","requestId":"r1","resolved":false,
        \\  "questions":[{"id":"q1","header":"Plan","question":"**What happens now** (checked in code):\n\n- `stage.tsx:72` sets `original = active`.\n- The slide loads the **original**.","options":["Go"]}]}]}]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    h.t.settle(1);
    // The panel's paragraphs, without their markup (the transcript's chip
    // keeps the question's first line as written, as GPUI's does).
    try testing.expect(h.t.hasText("What happens now (checked in code):"));
    try testing.expect(h.t.hasText("stage.tsx:72 sets original = active."));
    try testing.expect(h.t.hasText("The slide loads the original."));
}

test "bottom-docked checkout and ref popovers open upward above the composer footer" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var ws_parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"ws-1","name":"demo","path":"/work/demo","gitDetected":true}]
    , .{});
    defer ws_parsed.deinit();
    try h.a.spaces.replace(ws_parsed.value);
    if (h.a.space) |old| h.a.gpa.free(old);
    h.a.space = try h.a.gpa.dupe(u8, "ws-1");
    h.a.select(null, null);
    h.t.settle(1);

    try h.t.clickText("New worktree");
    h.t.settle(1);
    const checkout_anchor = h.a.view.checkout_anchor orelse return error.MissingCheckoutAnchor;
    const current_checkout = h.t.findText("Current checkout") orelse return error.MissingCheckoutMenu;
    try testing.expect(current_checkout.y < checkout_anchor.y);

    // Close checkout menu and open Select ref menu with synthetic branches.
    h.a.view.checkout_menu = false;
    try h.a.view.refs.append(h.a.gpa, try h.a.gpa.dupe(u8, "main"));
    try h.a.view.refs.append(h.a.gpa, try h.a.gpa.dupe(u8, "feature/popover-upward"));
    h.a.view.ref_space = try h.a.gpa.dupe(u8, "ws-1");
    h.t.settle(1);
    try h.t.clickText("Select ref");
    h.t.settle(1);
    const ref_anchor = h.a.view.ref_anchor orelse return error.MissingRefAnchor;
    const branch_row = h.t.findText("feature/popover-upward") orelse return error.MissingBranchRow;
    try testing.expect(branch_row.y < ref_anchor.y);
    try h.t.clickText("feature/popover-upward");
    h.t.settle(1);
    try testing.expectEqualStrings("feature/popover-upward", h.a.new_ref.?);
    // A long ref can be ellipsized in the default column. Hovering the
    // resized chip must still reveal its complete label.
    const selected = h.a.view.ref_anchor orelse return error.MissingRefAnchor;
    h.t.moveTo(selected.x + selected.w / 2, selected.y + selected.h / 2);
    h.t.advance(0.8);
    try testing.expectEqualStrings("From feature/popover-upward", h.t.tooltipText() orelse return error.MissingRefTooltip);
    // With room to spare the label is visible without hovering.
    h.t.moveTo(20, 400);
    h.a.settings.setNumber("transcriptWidth", 1008);
    h.t.settle(1);
    try testing.expect(h.t.hasText("From feature/popover-upward"));

    // Populate 400 synthetic branches and confirm refMenu virtualizes rows in view
    // instead of capping at 8 or building all 400 rows at once.
    for (0..400) |bi| {
        var bbuf: [48]u8 = undefined;
        const bname = try std.fmt.bufPrint(&bbuf, "feature/branch-{d:0>3}", .{bi});
        try h.a.view.refs.append(h.a.gpa, try h.a.gpa.dupe(u8, bname));
    }
    h.a.view.ref_menu = true;
    h.t.settle(0.5);
    var branch_nodes: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (node.content == .text and std.mem.startsWith(u8, node.content.text.str, "feature/branch-")) {
            branch_nodes += 1;
        }
    }
    try testing.expect(branch_nodes > 0 and branch_nodes < 24);
}

test "Settings About & Updates and the sidebar show local updates while Devices keeps the remote badge" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const ver = "99.0.0";
    @memcpy(h.a.release.latest[0..ver.len], ver);
    h.a.release.latest_len = ver.len;
    if (h.a.device_id) |old| h.a.gpa.free(old);
    h.a.device_id = try h.a.gpa.dupe(u8, "dev-local");
    var dev_parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"dev-remote","name":"Synthetic Linux Box","platform":"linux","version":"0.2.100","lastSeenAt":"2026-10-03T00:00:00Z"},
        \\ {"id":"dev-local","name":"Synthetic Mac","platform":"macos","version":"0.2.176","lastSeenAt":"2026-10-03T00:00:00Z"}]
    , .{});
    defer dev_parsed.deinit();
    try h.a.devices.replace(dev_parsed.value);
    h.t.settle(1);

    // Sidebar footer surfaces the update row immediately when a newer release is known.
    try testing.expect(h.t.hasText("Update to v99.0.0"));

    // Devices still offers details for an older remote host.
    h.a.settings.setSection(.devices);
    @import("view_settings.zig").open(&h.a);
    h.t.settle(1);
    h.snap("settings-devices-remote-update");
    try testing.expect(h.t.hasText("Update available · Details"));
    try testing.expect(!h.t.hasText("CodeGraff v99.0.0 is available."));
    const automatic = if (@import("builtin").os.tag == .windows) "Download updates automatically" else "Install updates automatically";
    try testing.expect(!h.t.hasText(automatic));

    h.a.settings.setSection(.about);
    h.t.settle(1);
    h.snap("settings-about-update-card");
    try testing.expect(h.t.hasText("CodeGraff v99.0.0 is available."));
    try testing.expect(h.t.hasText("Update to v99.0.0"));
    // How often it checks is in the switch's own line, not a row with
    // nothing to press.
    try testing.expect(!h.t.hasText("Automatic update checks"));
    try testing.expect(h.t.containsText("checks for updates every hour") or h.t.containsText("checks hourly"));
    try testing.expect(!h.t.hasText("Restart automatically to install updates"));
    try testing.expect(h.t.hasText(automatic));
    try testing.expect(!h.t.hasText("Update available · Details"));
}

test "model picker row context badges stay valid through paint and clicking Models back button with reasoning slider never panics" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();

    h.a.gpa.free(h.a.new_harness);
    h.a.new_harness = try h.a.gpa.dupe(u8, "codex");
    h.a.gpa.free(h.a.models_for);
    h.a.models_for = try h.a.gpa.dupe(u8, "codex");
    var models_parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"chatgpt-new/gpt-5.6-sol","label":"gpt-5.6-sol","context":200000,"maker":"openai","billing":"plan","reasoningLevels":["low","medium","high","xhigh"],"defaultReasoningLevel":"high"},
        \\ {"id":"chatgpt-new/gpt-6.1-sol","label":"gpt-6.1-sol","context":1048576,"maker":"openai","billing":"plan","reasoningLevels":["low","medium","high"],"defaultReasoningLevel":"medium"}]
    , .{});
    defer models_parsed.deinit();
    try h.a.models.replace(models_parsed.value);
    h.a.select(null, null);
    h.t.settle(1);
    h.a.togglePicker();
    h.t.settle(1);

    // Context badges ("200k", "1M") are allocated in the frame arena `c.alloc()`,
    // never on a stack buffer that corrupts into `?` before paint.
    try testing.expect(h.t.hasText("200k"));
    try testing.expect(h.t.hasText("1M"));
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| {
            try testing.expect(std.unicode.utf8ValidateSlice(tx.str));
            try testing.expect(std.mem.indexOf(u8, tx.str, "\xaa") == null);
        },
        else => {},
    };

    // Click `gpt-6.1-sol` in the picker list to open the Reasoning page (`levels.len == 3 > 1`).
    try h.t.clickText("gpt-6.1-sol");
    h.t.frame();
    const initial_page_h = h.a.view.model_picker.height;
    h.t.settle(1);
    try testing.expect(h.a.view.model_picker.stage != null);
    // Page height opens at its exact natural height without a 2-frame bounce.
    try testing.expect(@abs(h.a.view.model_picker.height - initial_page_h) <= 1.0);

    // Click the slider track to move reasoning from `medium` (1) to `low` (0),
    // release the mouse, and verify the thumb never snaps backward on release.
    const track = h.a.view.model_picker.track orelse return error.MissingSliderTrack;
    h.t.moveTo(track.x + 2, track.y + track.h / 2);
    h.t.ctx.input.click_count = 1;
    h.t.ctx.pointerDown();
    h.t.frame();
    try testing.expectEqual(@as(?usize, 0), h.a.view.model_picker.stage.?.level);
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    try testing.expectEqual(@as(?usize, 0), h.a.view.model_picker.stage.?.level);

    // Click `<- Models` (`model-page-back`): `back(c, a)` clears `p.stage = null`
    // mid-frame before `slider()` runs; verify it never unwraps `p.stage.?` or
    // leaves freed memory in any text node.
    const back_btn = h.t.findText("Models") orelse return error.MissingBackButton;
    h.t.moveTo(back_btn.x + back_btn.w / 2, back_btn.y + back_btn.h / 2);
    h.t.ctx.input.click_count = 1;
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.pointerUp();
    h.t.frame();
    try testing.expect(h.a.view.model_picker.stage == null);
    try testing.expectEqual(@as(f32, 480), h.a.view.model_picker.height);
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| try testing.expect(std.mem.indexOf(u8, tx.str, "\xaa\xaa\xaa\xaa") == null),
        else => {},
    };
}

test "Cmd+W closes an open file tab before closing a chat tab even when multiple chat tabs are open" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.set(.archive_on_close_chosen, true);
    h.a.settings.set(.archive_sessions_on_close, false);
    // File access requires an authoritative owner, not only a selected ID.
    const owners = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"c1","spaceId":"s1","deviceId":"dev"},{"id":"c2","spaceId":"s1","deviceId":"dev"}]
    , .{});
    defer owners.deinit();
    try h.a.chats.replace(owners.value);
    h.a.select("c1", "s1");
    h.a.newTab();
    h.a.select("c2", "s1");
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);

    // Open a file tab in the workbench host pane, then click back into the chat
    // composer so `.chat` is the focused surface while the file tab remains open.
    @import("app_files.zig").openFile(&h.a, "src/main.rs");
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    h.a.view.strip.focused = .{ .chat = 0 };
    h.t.settle(1);

    // First Cmd+W closes the open file tab (`src/main.rs`), NOT the chat tab `c2`.
    try testing.expect(h.t.shortcut(.{ .key = 'w', .cmd = true }));
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqualStrings("c2", h.a.selected.?);
}

test "Nanosans: both families ship all four weights with their own italics" {
    // Check the embedded files themselves. Installed fonts or the system
    // fallback can otherwise make a missing face look fine on one Mac.
    const fonts = @import("fonts").all;
    var used: [fonts.len]bool = @splat(false);
    inline for (.{ "Nanosans-", "NanosansMono-" }) |family| {
        // The TrueType PostScript names are UTF-16BE. Match italic first
        // because Medium is a prefix of MediumItalic (and likewise for Bold).
        inline for (.{ "Italic", "Regular", "MediumItalic", "Medium", "SemiBoldItalic", "SemiBold", "BoldItalic", "Bold" }) |style| {
            const name = family ++ style;
            var encoded: [name.len * 2]u8 = @splat(0);
            for (name, 0..) |ch, i| encoded[2 * i + 1] = ch;
            for (fonts, 0..) |font, i| {
                if (used[i] or std.mem.indexOf(u8, font, &encoded) == null) continue;
                used[i] = true;
                break;
            } else return error.MissingNanosansFace;
        }
    }
}

test "Nanosans: interface and code stay distinct across themes and text sizes" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    for ([_]bool{ false, true }) |dark| {
        h.a.dark = dark;
        // NanoUI selects the text families before constructing the view.
        h.t.theme = @import("theme.zig").ui(dark);
        for ([_]f32{ 12, 16, 20 }) |size| {
            h.a.settings.setUiFontSize(size);
            h.t.settle(0.3);
            const c = &h.t.ctx;
            try testing.expectEqualStrings("Nanosans", c.theme.font orelse "");
            try testing.expectEqualStrings("Nanosans Mono", c.theme.mono_font orelse "");
            try testing.expectApproxEqAbs(size / 16, c.access.zoom, 0.001);
            for ([_]ui.Weight{ .regular, .medium, .semibold, .bold }) |weight| {
                var style: ui.TextStyle = .{ .size = size, .weight = weight };
                var family: [64]u8 = undefined;
                try testing.expectEqualStrings("Nanosans", c.text.familyName(style, &family));
                try testing.expect(c.text.width("WWWW", style) > c.text.width("iiii", style));
                style.mono = true;
                try testing.expectEqualStrings("Nanosans Mono", c.text.familyName(style, &family));
                try testing.expectApproxEqAbs(c.text.width("WWWW", style), c.text.width("i1lI", style), 0.01);
            }
        }
    }
}

test "Cmd+=, Cmd+-, and Cmd+0 step and reset interface zoom at 120Hz" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.settle(1);
    try testing.expectEqual(@as(f32, 16), h.a.settings.uiFontSize());
    try testing.expectApproxEqAbs(@as(f32, 1.0), h.t.ctx.access.zoom, 0.001);

    try testing.expect(h.t.shortcut(.{ .key = '=', .cmd = true }));
    try testing.expectEqual(@as(f32, 18), h.a.settings.uiFontSize());
    try testing.expectApproxEqAbs(@as(f32, 18.0 / 16.0), h.t.ctx.access.zoom, 0.001);

    try testing.expect(h.t.shortcut(.{ .key = '=', .cmd = true, .shift = true }));
    try testing.expectEqual(@as(f32, 20), h.a.settings.uiFontSize());
    try testing.expectApproxEqAbs(@as(f32, 20.0 / 16.0), h.t.ctx.access.zoom, 0.001);

    try testing.expect(h.t.shortcut(.{ .key = '-', .cmd = true }));
    try testing.expectEqual(@as(f32, 18), h.a.settings.uiFontSize());
    try testing.expectApproxEqAbs(@as(f32, 18.0 / 16.0), h.t.ctx.access.zoom, 0.001);

    try testing.expect(h.t.shortcut(.{ .key = '0', .cmd = true }));
    try testing.expectEqual(@as(f32, 16), h.a.settings.uiFontSize());
    try testing.expectApproxEqAbs(@as(f32, 1.0), h.t.ctx.access.zoom, 0.001);
}

test "clicking the composer model chip opens the Zeron-style compact thinking tier panel and clicking the model subtitle expands upwards into the model list" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();

    h.a.gpa.free(h.a.new_harness);
    h.a.new_harness = try h.a.gpa.dupe(u8, "codex");
    h.a.gpa.free(h.a.models_for);
    h.a.models_for = try h.a.gpa.dupe(u8, "codex");
    var models_parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"chatgpt-new/gpt-6.1-sol","label":"GPT-6.1-Sol","context":1048576,"maker":"openai","billing":"plan","reasoningLevels":["low","medium","high"],"defaultReasoningLevel":"high"},
        \\ {"id":"chatgpt-new/gpt-5.6-sol","label":"GPT-5.6-Sol","context":200000,"maker":"openai","billing":"plan","reasoningLevels":["low","medium","high","xhigh"],"defaultReasoningLevel":"high"}]
    , .{});
    defer models_parsed.deinit();
    try h.a.models.replace(models_parsed.value);
    h.a.setModel("chatgpt-new/gpt-6.1-sol");
    h.a.select(null, null);
    h.t.settle(1);

    // Open the compact thinking tier panel directly from the composer chip action.
    h.a.togglePickerCompact();
    h.t.settle(1);
    try testing.expect(h.a.view.model_picker.stage != null);
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    try testing.expectEqual(@as(?usize, 2), h.a.view.model_picker.stage.?.level);
    try testing.expect(h.t.hasText("High"));
    try testing.expect(h.t.hasText("GPT-6.1-Sol"));

    // Drag/click the capsule slider to the first stop (`low`) and verify live update.
    const track = h.a.view.model_picker.track orelse return error.MissingSliderTrack;
    h.t.moveTo(track.x + 2, track.y + track.h / 2);
    h.t.ctx.input.click_count = 1;
    h.t.ctx.pointerDown();
    h.t.frame();
    h.t.ctx.pointerUp();
    h.t.frame();
    h.t.settle(1);
    try testing.expectEqual(@as(?usize, 0), h.a.view.model_picker.stage.?.level);
    try testing.expectEqualStrings("low", h.a.new_reasoning.?);

    // Click the model subtitle (`GPT-6.1-Sol`) in the compact header (distinct from the composer chip)
    // to expand upwards into the model list.
    const chip = h.a.view.chip_anchor orelse return error.MissingChip;
    var model_btn: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |t| if (std.mem.eql(u8, t.str, "GPT-6.1-Sol") and (n.rect.y + n.rect.h < chip.y or n.rect.y > chip.y + chip.h)) {
            model_btn = n.rect;
        },
        else => {},
    };
    const btn_rect = model_btn orelse return error.MissingCompactModelButton;
    h.t.click(btn_rect.x + 12, btn_rect.y + 4);
    h.t.settle(1);
    try testing.expect(h.a.view.model_picker.stage == null);
    try testing.expect(h.a.view.model_picker.can_return_compact);
    try testing.expect(h.t.hasText("GPT-5.6-Sol"));

    // Pick `GPT-5.6-Sol` from the expanded list and verify it returns to the compact panel with the new model live.
    try h.t.clickText("GPT-5.6-Sol");
    h.t.settle(1);
    try testing.expect(h.a.view.model_picker.stage != null);
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    try testing.expectEqualStrings("chatgpt-new/gpt-5.6-sol", h.a.new_model.?);
}

test "Settings Back button and Escape key close Settings and return to the workspace even when search has focus" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();

    @import("view_settings.zig").open(&h.a);
    h.t.settle(1);
    try testing.expect(h.a.view.settings_open);

    // Pressing Escape while `settings-search-field` is focused closes Settings immediately.
    try testing.expect(h.t.shortcut(.{ .key = @import("nanoui").ui.Shortcut.escape }));
    h.t.settle(1);
    try testing.expect(!h.a.view.settings_open);

    // Re-open Settings and click the sidebar `← Back` button.
    @import("view_settings.zig").open(&h.a);
    h.t.settle(1);
    try testing.expect(h.a.view.settings_open);
    try h.t.clickText("Back");
    h.t.settle(1);
    try testing.expect(!h.a.view.settings_open);
}

test "older engine version triggers automatic daemon replacement and mid-frame catalog replacement retires arenas until next frame" {
    const updates = @import("view_updates.zig");
    try testing.expectEqual(updates.EngineVersionAction.replace_old_session, updates.decideEngineVersionAction("0.2.180", "0.2.178", true, false));
    try testing.expectEqual(updates.EngineVersionAction.up_to_date, updates.decideEngineVersionAction("0.2.180", "0.2.180", true, false));
    try testing.expectEqual(updates.EngineVersionAction.up_to_date, updates.decideEngineVersionAction("0.2.180", "0.2.181", true, false));

    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var p1 = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"m1","label":"Model One"}]
    , .{});
    defer p1.deinit();
    var p2 = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"m2","label":"Model Two"}]
    , .{});
    defer p2.deinit();
    try h.a.models.replace(p1.value);
    try h.a.models.replace(p2.value);
    try testing.expect(h.a.models.retired.items.len >= 1);
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.models.retired.items.len);

    // Clicking the composer model chip when `models_for` is unsynced and the
    // engine is connected triggers `ensureModels` -> `copyModels` mid-frame
    // between `modelChip`'s pre-click width measurement and post-click `rollText`.
    h.a.engine.state = .connected;
    const cat = @import("model_picker.zig").ensureCatalog(&h.a, h.a.target().harness, false).?;
    try cat.models.replace(p1.value);
    cat.loaded = true;
    h.a.retireSlice(h.a.models_for);
    h.a.models_for = &.{};
    h.t.frame();
    const chip = h.a.view.chip_anchor.?;
    h.t.click(chip.x + chip.w * 0.5, chip.y + chip.h * 0.5);
    try testing.expect(h.a.picker == .model);
    try testing.expectEqualStrings("Model One", h.a.modelLabel(h.a.target().model));
    h.t.frame();
    try testing.expectEqual(@as(usize, 0), h.a.models.retired.items.len);
}

test "MCP page renders URL logos, monogram fallbacks, filter pills, and expanding tools drawer" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(1200, 900);
    const linear_svg =
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
        \\  <rect x="2" y="2" width="20" height="20" rx="6" fill="#5e6ad2"/>
        \\  <path d="M5 14L10 19M4 10L14 20M8 4L20 16" stroke="#ffffff" stroke-width="2" stroke-linecap="round"/>
        \\</svg>
    ;
    const notion_svg =
        \\<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">
        \\  <rect x="3" y="3" width="18" height="18" rx="4" fill="#f4f4f5"/>
        \\  <path d="M8 17V7h2.2l3.8 6.2V7H16v10h-2.1L10 10.6V17H8z" fill="#18181b"/>
        \\</svg>
    ;
    try h.a.mcp.logos.seed("https://mcp.linear.app/sse", linear_svg);
    try h.a.mcp.logos.seed("https://mcp.notion.com/mcp", notion_svg);

    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"ListMcpServers":[
        \\  {"name":"linear","source":"global","transport":"http","origin":"https://mcp.linear.app/sse","enabled":true,"state":"ready","toolCount":4,"tools":[
        \\    {"name":"list_issues","description":"List issues matching filters"},
        \\    {"name":"create_issue","description":"Create a new issue in a team"},
        \\    {"name":"update_issue","description":"Update status, assignee, or priority"},
        \\    {"name":"search_docs","description":"Search workspace documentation"}]},
        \\  {"name":"notion","source":"workspace","transport":"http","origin":"https://mcp.notion.com/mcp","enabled":true,"state":"needs_login","toolCount":0,"detail":"Sign in required"},
        \\  {"name":"codedb","source":"global","transport":"stdio","origin":"codedb","enabled":true,"state":"on_demand","toolCount":2,"tools":[
        \\    {"name":"search_code","description":"Search indexed repositories"},
        \\    {"name":"read_symbol","description":"Inspect symbol definition"}]},
        \\  {"name":"analytics","source":"workspace","transport":"http","origin":"https://mcp.example.com/rpc","enabled":true,"state":"failed","toolCount":0,"error":"Connection timed out after 5s"},
        \\  {"name":"archive","source":"global","transport":"stdio","origin":"archive-mcp","enabled":false,"state":"off","toolCount":0}
        \\]}
    , .{});
    h.a.engine.state = .connected;
    h.a.settings.section = .mcp;
    @import("view_settings.zig").open(&h.a);
    h.t.settle(1);

    try testing.expect(h.t.hasText("linear"));
    try testing.expect(h.t.hasText("mcp.linear.app"));
    try testing.expect(h.t.hasText("notion"));
    try testing.expect(h.t.hasText("codedb"));
    try testing.expect(h.t.hasText("analytics"));
    try testing.expect(h.t.hasText("archive"));
    try testing.expect(h.t.hasText("Needs attention"));
    try testing.expect(h.t.hasText("6 tools"));

    try h.t.clickText("linear");
    h.t.advance(0.4);
    try testing.expect(h.t.hasText("list_issues"));
    try testing.expect(h.t.hasText("Available tools"));
    h.snap("mcp-after");

    try h.t.clickText("list_issues");
    h.t.frame();
    try testing.expectEqualStrings("list_issues", h.t.clipboard.items);

    try h.t.clickText("Needs attention");
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("notion"));
    try testing.expect(h.t.hasText("analytics"));
    try testing.expect(!h.t.hasText("codedb"));

    try h.t.clickText("All");
    h.t.advance(0.2);
    try testing.expect(h.t.hasText("codedb"));
}

test {
    _ = @import("tests_ui_cua_shortcut.zig");
}
