//! An MCP app's tool row in the transcript: it stays its own row with its
//! "Open app" after the turn, outside the group of calls, and shows the
//! read-only tools the app ran without asking. Synthetic data, scene engine.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, compact: bool) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.settings.set(.transcript_compact_mode, compact);
        h.a.dark = false;
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"seats-chat","deviceId":"synthetic-local","title":"Pick seats for the offsite","archived":false},
            \\ {"id":"other-chat","deviceId":"synthetic-local","title":"Another synthetic chat","archived":false}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.a.device_id = try testing.allocator.dupe(u8, "synthetic-local");
        h.a.openChat("seats-chat", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1400, .height = 900, .dark = false });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn transcript(h: *Harness, text: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        h.t.settle(1);
    }

    fn scene(h: *Harness, text: []const u8) !void {
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
        h.a.engine.state = .connected;
    }

    fn countText(h: *Harness, s: []const u8) usize {
        var n: usize = 0;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, s)) {
                n += 1;
            },
            else => {},
        };
        return n;
    }

    /// The "Open app" control's accessible item ("Open <title>").
    fn launcher(h: *Harness, name: []const u8) ?ui.A11yItem {
        var item: ?ui.A11yItem = null;
        for (h.t.ctx.a11y_items.items) |it| if (std.mem.eql(u8, it.label, name)) {
            item = it;
        };
        return item;
    }
};

/// A finished turn: a read, a command, the Seatmap call that ships its app,
/// another command, then the reply.
const finished_turn =
    \\{"reset":[{"id":"answer","role":"assistant","status":"complete","durationMs":3000,"parts":[
    \\ {"id":"read","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"notes/offsite.md"}},
    \\ {"id":"count","kind":"tool","resolved":true,"output":"12","call":{"kind":"exec","command":"grep -c open notes/seats.txt"}},
    \\ {"id":"seats","kind":"tool","resolved":true,"output":"12 seats left: rows C to F.",
    \\  "call":{"kind":"unknown","name":"mcp__seatmap__list_seats"},
    \\  "mcpApp":{"serverName":"seatmap","resourceUri":"ui://seatmap/board.html","toolName":"list_seats","title":"Seat map"}},
    \\ {"id":"check","kind":"tool","resolved":true,"output":"ok","call":{"kind":"exec","command":"true"}},
    \\ {"id":"say","kind":"text","text":"Twelve seats are left. Open the seat map to pick one."}]}]}
;

test "a finished turn keeps its app call's row and Open app below the group" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try h.transcript(finished_turn);
    // The group, closed, counts only the calls it still holds.
    const group = h.t.findText("Ran 2 commands · read 1 file") orelse return error.MissingGroup;
    try testing.expect(!h.t.containsText("called 1 tool"));
    // The app's row stays out, with its own Open app, without opening anything.
    const open = h.t.findText("Open app") orelse return error.MissingOpenApp;
    try testing.expect(open.y > group.y + group.h - 1);
    try testing.expect(h.launcher("Open Seat map") != null);
    // Opening the group doesn't draw the app's row a second time.
    try h.t.clickText("Ran 2 commands · read 1 file");
    h.t.settle(0.4);
    try testing.expectEqual(@as(usize, 1), h.countText("Open app"));
}

test "mcp app display: an app call graff names mcp__<server>__<tool> reads as its server and tool" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try h.transcript(finished_turn);
    try testing.expect(h.t.hasText("seatmap · list_seats"));
    try testing.expect(!h.t.containsText("mcp__seatmap__list_seats"));
    try testing.expect(h.t.hasText("Called"));
}

test "a turn whose only call is an app call shows just that row" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","status":"complete","parts":[
        \\ {"id":"seats","kind":"tool","resolved":true,"output":"12 seats left.",
        \\  "call":{"kind":"unknown","name":"mcp__seatmap__list_seats"},
        \\  "mcpApp":{"serverName":"seatmap","resourceUri":"ui://seatmap/board.html","toolName":"list_seats","title":"Seat map"}}]}]}
    );
    try testing.expect(!h.t.containsText("Called 1 tool"));
    try testing.expect(h.t.hasText("Open app"));
    try testing.expect(h.launcher("Open Seat map") != null);
}

test "compact mode keeps the app call's row after the Worked for line" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try h.transcript(finished_turn);
    const worked = h.t.findText("Worked for 3s") orelse return error.MissingWorkLine;
    const open = h.t.findText("Open app") orelse return error.MissingOpenApp;
    try testing.expect(open.y > worked.y);
    // Opening the work shows the other calls, and the app's row once.
    try h.t.clickText("Worked for 3s");
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("Ran 2 commands · read 1 file"));
    try testing.expectEqual(@as(usize, 1), h.countText("Open app"));
}

test "the app row stays out of the group after the transcript reloads and the chat changes" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try h.transcript(finished_turn);
    try testing.expect(h.t.hasText("Open app"));
    // A restore sends the whole transcript again.
    try h.transcript(finished_turn);
    try testing.expect(h.t.hasText("Open app"));
    try testing.expect(h.t.hasText("Ran 2 commands · read 1 file"));
    h.a.openChat("other-chat", null);
    h.t.settle(0.4);
    h.a.openChat("seats-chat", null);
    try h.transcript(finished_turn);
    try testing.expect(h.t.hasText("Open app"));
    try testing.expect(!h.t.containsText("called 1 tool"));
}

test "the Open app control's target is at least 32 points" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try h.transcript(finished_turn);
    const item = h.launcher("Open Seat map") orelse return error.MissingOpenApp;
    const rect = h.t.ctx.rects.get(item.id) orelse return error.MissingRect;
    try testing.expect(rect.h >= 32);
    try testing.expect(rect.w >= 32);
    // The pill it draws keeps its own height, centred in the target.
    const label = h.t.findText("Open app") orelse return error.MissingOpenApp;
    try testing.expect(label.y >= rect.y and label.y + label.h <= rect.y + rect.h);
}

test "a read-only run shows a quiet line under its tool row, and stays after the app's tab closes" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try h.scene(
        \\{"McpAppFetchResource":{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{},
        \\  "allowedAppTools":["list_seats","reserve_seat"],"readOnlyAppTools":["list_seats"],"appSessionId":"synthetic-seatmap"},
        \\ "McpAppCallTool":{"content":[{"type":"text","text":"Row C: 2, 4 and 7."}]},
        \\ "FocusChat":{},"WatchDocMessages":[]}
    );
    try h.transcript(finished_turn);
    const item = h.launcher("Open Seat map") orelse return error.MissingOpenApp;
    h.t.ctx.focus = item.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.3);
    const s = h.a.panels.tabs.items[0].browser.?.mcp_app orelse return error.NotAnMcpAppTab;
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"list_seats","arguments":{"row":"C"}}}
    );
    h.t.settle(0.3);
    // No question; the panel and the chat both say it ran, read-only.
    try testing.expect(!h.t.containsText("wants to run list_seats"));
    try testing.expectEqual(@as(usize, 2), h.countText("list_seats ran · read-only"));
    const open = h.t.findText("Open app") orelse return error.MissingOpenApp;
    var below = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "list_seats ran · read-only") and node.rect.y > open.y and node.rect.x < open.x) {
            below = true;
        },
        else => {},
    };
    try testing.expect(below);
    // A tool not marked read-only still asks, and leaves no read-only line.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reserve_seat","arguments":{"seat":"C4"}}}
    );
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("seatmap wants to run reserve_seat"));
    try testing.expect(!h.t.containsText("reserve_seat ran"));
    // The app's tab closes; the chat keeps the line, and after a chat switch.
    @import("app_panels.zig").closeTab(&h.a, 0);
    h.t.settle(0.3);
    try testing.expectEqual(@as(usize, 1), h.countText("list_seats ran · read-only"));
    h.a.openChat("other-chat", null);
    h.t.settle(0.3);
    h.a.openChat("seats-chat", null);
    try h.transcript(finished_turn);
    try testing.expectEqual(@as(usize, 1), h.countText("list_seats ran · read-only"));
}
