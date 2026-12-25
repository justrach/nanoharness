//! Side surfaces opened from a transcript, using synthetic engine replies.
// Browser and agent fixtures never connect to the user's engine.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        // Each step as its own row: these tests are about the detailed transcript.
        h.a.settings.set(.transcript_compact_mode, false);
        h.a.dark = true;
        h.a.openChat("synthetic-parent", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1400, .height = 900, .dark = true });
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
};

test "a linked agent stays visible and opens its transcript without changing the parent" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"WatchDocMessages":{"$items":[{"reset":[{"id":"child-answer","role":"assistant","status":"streaming","parts":[{"id":"text","kind":"text","text":"Synthetic child is checking the links"}]}]}]}}
    , .{});
    h.a.engine.state = .connected;
    try h.transcript(
        \\{"reset":[{"id":"parent-answer","role":"assistant","status":"complete","parts":[
        \\ {"id":"read","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"synthetic.zig"}},
        \\ {"id":"spawn","kind":"tool","resolved":true,"subagentRef":"synthetic-parent--sub--spawn","subagentStatus":"running","call":{"kind":"unknown","name":"Agent: Audit synthetic links"}}]}]}
    );
    // The whole subagent row is the link, not only the task-title text.
    // Amended for the activity card (docs/test-plans/activity-card.md): the
    // row reads "Ran subagent Audit synthetic links" with its open
    // affordance (an arrow) at the right; a click in the row's inset, left
    // of the verb, opens it.
    try testing.expect(h.t.hasText("Audit synthetic links"));
    const verb = h.t.findText("Ran subagent") orelse h.t.findText("Running subagent") orelse return error.MissingAgentLabel;
    const title = h.t.findText("Audit synthetic links").?;
    try testing.expect(@abs((verb.y + verb.h / 2) - (title.y + title.h / 2)) < 2 and verb.x < title.x);
    var affordance = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .image => if (node.rect.x > title.x + title.w and @abs((node.rect.y + node.rect.h / 2) - (title.y + title.h / 2)) < 3) {
            affordance = true;
        },
        else => {},
    };
    try testing.expect(affordance);
    h.t.click(verb.x - 6, verb.y + verb.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqualStrings("synthetic-parent", h.a.selected.?);
    try testing.expect(h.t.hasText("Synthetic child is checking the links"));
    if (std.c.getenv("NANO_AGENT_SNAPSHOT")) |path| try h.t.screenshot(std.mem.span(path));
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    try h.t.clickText("Audit synthetic links");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    var watches: usize = 0;
    for (h.a.engine.sent.items) |request| {
        if (std.mem.indexOf(u8, request, "synthetic-parent--sub--spawn") != null) watches += 1;
    }
    try testing.expectEqual(@as(usize, 1), watches);
}

fn countWatches(h: *Harness, doc: []const u8) usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |request| {
        if (std.mem.indexOf(u8, request, "WatchDocMessages") != null and std.mem.indexOf(u8, request, doc) != null) n += 1;
    }
    return n;
}

const running_child =
    \\{"reset":[{"id":"parent-answer","role":"assistant","status":"streaming","parts":[
    \\ {"id":"spawn","kind":"tool","resolved":false,"subagentRef":"synthetic-parent--sub--feed","subagentStatus":"running","call":{"kind":"unknown","name":"Agent: Synthetic feed"}}]}]}
;

test "a subagent feed the engine ended is not re-subscribed" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"WatchDocMessages":{"$items":[{"reset":[{"id":"child","role":"assistant","status":"complete","parts":[{"id":"text","kind":"text","text":"Synthetic child finished"}]}]}]}}
    , .{});
    h.a.engine.state = .connected;
    try h.transcript(running_child);
    const surfaces = @import("app_subagents.zig");
    surfaces.open(&h.a, "synthetic-parent", &h.a.transcript.entries.items[0].parts.items[0]);
    surfaces.settleFrame(&h.a);
    _ = h.a.engine.pump();
    try testing.expectEqual(@as(usize, 1), countWatches(&h, "synthetic-parent--sub--feed"));
    var now: f64 = h.a.now;
    for (0..30) |_| {
        now += 2.5;
        h.a.now = now;
        _ = surfaces.tick(&h.a, now);
        _ = h.a.engine.pump();
    }
    try testing.expectEqual(@as(usize, 1), countWatches(&h, "synthetic-parent--sub--feed"));
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Synthetic child finished"));
}

test "a failed subagent feed shows its error and retries with a growing delay" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"WatchDocMessages":{"$err":"synthetic child document is unavailable"}}
    , .{});
    h.a.engine.state = .connected;
    try h.transcript(running_child);
    const surfaces = @import("app_subagents.zig");
    surfaces.open(&h.a, "synthetic-parent", &h.a.transcript.entries.items[0].parts.items[0]);
    surfaces.settleFrame(&h.a);
    _ = h.a.engine.pump();
    h.t.settle(0.1);
    try testing.expect(h.t.containsText("synthetic child document is unavailable"));
    // Ten minutes of ticks: at most a handful of retries, never one per 2 s.
    var now: f64 = h.a.now;
    for (0..300) |_| {
        now += 2;
        h.a.now = now;
        _ = surfaces.tick(&h.a, now);
        _ = h.a.engine.pump();
    }
    const watches = countWatches(&h, "synthetic-parent--sub--feed");
    try testing.expect(watches > 2);
    try testing.expect(watches < 30);
}

test "a failed subagent feed's retry delay doubles from 2 s up to a minute" {
    const delay = @import("app_subagents.zig").retryDelay;
    const want = [_]f64{ 0, 2, 4, 8, 16, 32, 60, 60 };
    for (want, 0..) |w, n| try testing.expectEqual(w, delay(@intCast(n)));
    try testing.expectEqual(@as(f64, 60), delay(std.math.maxInt(u32)));
}

test "finished MCP agents use their frozen transcript and the original Harness bot icon" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"FetchToolBlob":{"text":"[{\"id\":\"answer\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{\"id\":\"text\",\"kind\":\"text\",\"text\":\"Synthetic frozen findings\"}]}]"}}
    , .{});
    h.a.engine.state = .connected;
    try h.transcript(
        \\{"reset":[{"id":"parent-answer","role":"assistant","status":"complete","parts":[
        \\ {"id":"spawn","kind":"tool","resolved":true,"subagentRef":"synthetic-parent--sub--frozen","subagentStatus":"done","call":{"kind":"mcp","server":"synthetic","tool":"Agent","input":{"description":"Review synthetic icons"}}}]}]}
    );
    try h.t.clickText("Review synthetic icons");
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Synthetic frozen findings"));
    var fetches: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const request = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer request.deinit();
        const method = request.value.object.get("method").?.string;
        if (std.mem.eql(u8, method, "FetchToolBlob")) {
            fetches += 1;
            try testing.expect(std.mem.indexOf(u8, frame, "synthetic-parent/synthetic-parent--sub--frozen") != null);
        }
        // The parent can watch live progress, but a finished child must
        // never be reattached as a live transcript stream.
        if (std.mem.eql(u8, method, "WatchDocMessages")) try testing.expect(std.mem.indexOf(u8, frame, "synthetic-parent--sub--frozen") == null);
    }
    try testing.expectEqual(@as(usize, 1), fetches);
    try testing.expect(h.a.panels.tabs.items[0].agent.?.loaded);
}

test "a stray subagent ref on a command does not offer an agent surface" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","parts":[{"id":"command","kind":"tool","resolved":true,
        \\ "subagentRef":"never-created","subagentStatus":"done","call":{"kind":"exec","command":"printf synthetic"},"output":"Synthetic command result"}]}]}
    );
    try h.t.clickText("Ran 1 command");
    h.t.settle(0.1);
    try h.t.clickText("printf synthetic");
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Synthetic command result"));
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
}

test "closing a subagent cancels its pending feed before retiring the rendered rows" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"WatchDocMessages":{"$items":[{"reset":[]}]}}
    , .{});
    h.a.engine.state = .connected;
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","parts":[{"id":"spawn","kind":"tool","subagentRef":"synthetic-child",
        \\ "subagentStatus":"running","call":{"kind":"unknown","name":"Agent: Synthetic pending feed"}}]}]}
    );
    const surfaces = @import("app_subagents.zig");
    surfaces.open(&h.a, "synthetic-parent", &h.a.transcript.entries.items[0].parts.items[0]);
    surfaces.settleFrame(&h.a);
    const id = h.a.panels.tabs.items[0].agent.?.watch.?;
    @import("app_panels.zig").closeTab(&h.a, 0);
    try testing.expect(!h.a.engine.mux.pending.contains(id));
    try testing.expectEqual(@as(usize, 1), h.a.panels.retired.items.len);
    surfaces.settleFrame(&h.a);
    _ = h.a.tick(20); // Late queued replies find no handler or freed context.
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.panels.retired.items.len);
}

test "the native side-surface picker offers Browser and accepts localhost addresses" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.panels.host_open = true;
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Browser"));
    try h.t.clickText("Browser");
    h.t.settle(0.1);
    try h.t.clickText("Website or localhost");
    h.t.typeText("localhost:31997");
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("http://localhost:31997/"));
    try testing.expectEqualStrings("synthetic-parent", h.a.selected.?);
}

test "a transcript web link opens a new Browser surface in its parent conversation" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","parts":[{"id":"text","kind":"text","text":"[Open synthetic preview](http://localhost:31997/preview)"}]}]}
    );
    const r = h.t.findText("Open synthetic preview") orelse return error.SyntheticLinkMissing;
    h.t.click(r.x + 8, r.y + 8);
    h.t.settle(0.1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    try testing.expect(h.t.hasText("http://localhost:31997/preview"));
}

test "browser activations reject unsafe links and discard stale conversation targets" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const browser = @import("app_browser.zig");
    for ([_][]const u8{ "javascript:alert(1)", "file:///synthetic", "https://user:pass@example.com/", "https://example.com/\\path" }) |url| browser.openLink(&h.a, "synthetic-parent", url);
    try testing.expect(h.a.panels.pending_browser == null);
    browser.openLink(&h.a, "synthetic-parent", "http://localhost:31997/");
    h.a.openChat("another-synthetic-chat", null);
    h.t.settle(0.1);
    try testing.expect(h.a.panels.pending_browser == null);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
}

test "generated-page chips open only their local host's validated page and lock navigation" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-parent","deviceId":"synthetic-local","title":"Synthetic browser fixture","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.device_id = try testing.allocator.dupe(u8, "synthetic-remote");
    h.a.settings.set(.transcript_compact_mode, true);
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","parts":[
        \\ {"id":"work","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"ordinary background step"}},
        \\ {"id":"page","kind":"tool","resolved":true,
        \\ "call":{"kind":"unknown","name":"render_html"},"view":{"kind":"html","id":"0123456789abcdef0123456789abcdef"}}]}]}
    );
    try testing.expect(!h.t.hasText("ordinary background step"));
    try h.t.clickText("Made a page");
    h.t.settle(0.1);
    try testing.expect(h.a.panels.pending_browser == null);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    testing.allocator.free(h.a.device_id.?);
    h.a.device_id = try testing.allocator.dupe(u8, "synthetic-local");
    try h.t.clickText("Made a page");
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    const b = h.a.panels.tabs.items[0].browser.?;
    try testing.expectEqualStrings("graff-view://html/0123456789abcdef0123456789abcdef", b.url);
    b.navigate("https://example.com/");
    try testing.expectEqualStrings("graff-view://html/0123456789abcdef0123456789abcdef", b.url);
    // ui.Tester never starts WebKit, even after opening a Browser tab.
    try testing.expect(b.native == null);
}

test "only a saved MCP App shows the offline browser notice" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const notice = "Saved result. Live tool calls are unavailable.";
    const browser = @import("app_browser.zig");
    browser.openInternalLink(&h.a, "synthetic-parent", "https://example.com/");
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("https://example.com/"));
    try testing.expect(!h.t.hasText(notice));

    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[ {"id":"synthetic-parent","deviceId":"synthetic-local","title":"Synthetic browser fixture","archived":false} ]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.device_id = try testing.allocator.dupe(u8, "synthetic-local");
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","parts":[
        \\ {"id":"page","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"render_html"},"view":{"kind":"html","id":"0123456789abcdef0123456789abcdef"}},
        \\ {"id":"app","kind":"tool","resolved":true,"call":{"kind":"unknown","name":"synthetic_app"},"view":{"kind":"mcpApp","id":"0123456789abcdef0123456789abcdef"}}]}]}
    );
    try h.t.clickText("Made a page");
    h.t.settle(0.1);
    // The generated page is open (in the chat's Artifacts tab, which says it
    // is a page on this computer), and it shows no offline notice.
    try testing.expect(h.t.hasText("Generated page · On this computer"));
    try testing.expect(!h.t.hasText(notice));

    try h.t.clickText("synthetic_app");
    h.t.settle(0.1);
    const b = h.a.panels.tabs.items[2].browser.?;
    try testing.expectEqualStrings("graff-view://mcp-app/0123456789abcdef0123456789abcdef", b.url);
    try testing.expect(b.native == null);
    const label = h.t.findText(notice) orelse return error.MissingSavedResultNotice;
    const body = h.t.ctx.rects.get(b.body_node) orelse return error.MissingBrowserBody;
    try testing.expect(label.y + label.h <= body.y);
}

test "a tool row with an mcp app keeps its output and opens the app from its own control" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-parent","deviceId":"synthetic-local","title":"Synthetic browser fixture","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.device_id = try testing.allocator.dupe(u8, "synthetic-local");
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","parts":[
        \\ {"id":"board","kind":"tool","resolved":true,"isError":true,"output":"synthetic board error: lane not found",
        \\  "call":{"kind":"unknown","name":"mcp__demo-board__show_board"},
        \\  "mcpApp":{"serverName":"demo-board","resourceUri":"ui://demo-board/board.html","toolName":"show_board","title":"Demo board","toolInput":{"lane":"from-the-doc"}}}]}]}
    );
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"McpAppFetchResource":{"html":"<p>board</p>","mimeType":"text/html;profile=mcp-app","csp":{},"allowedAppTools":[],
        \\  "appSessionId":"synthetic-session","toolInput":{"lane":"from-the-journal"},"toolResult":{"content":[]}},
        \\ "FocusChat":{},"WatchDocMessages":[]}
    , .{});
    h.a.engine.state = .connected;
    // A finished turn folds its tools into a group, but not the call that
    // ships an app: it stays its own row, so there is no group to open.
    try testing.expect(!h.t.containsText("Called 1 tool"));
    var item: ?ui.A11yItem = null;
    for (h.t.ctx.a11y_items.items) |it| if (std.mem.eql(u8, it.label, "Open Demo board")) {
        item = it;
    };
    const launcher = item orelse return error.MissingOpenAppControl;
    // The row stays ordinary: a press on it, left of the launcher, opens
    // its failed result's output, and opens no app.
    const at = h.t.ctx.rects.get(launcher.id) orelse return error.MissingLauncherRect;
    try testing.expect(!h.t.containsText("lane not found"));
    h.t.click(at.x - 120, at.y + at.h / 2);
    h.t.settle(0.3);
    try testing.expect(h.t.containsText("lane not found"));
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(h.t.hasText("Open app"));
    if (@import("view_tooltip.zig").has) {
        const rect = h.t.ctx.rects.get(launcher.id) orelse return error.MissingLauncherRect;
        h.t.moveTo(rect.x + rect.w / 2, rect.y + rect.h / 2);
        h.t.advance(0.75);
        try testing.expectEqualStrings("Open Demo board from demo-board", h.t.tooltipText() orelse return error.MissingLauncherTooltip);
        h.t.moveTo(10, 10);
    }
    h.t.ctx.focus = launcher.id;
    h.t.ctx.keyboard_modality = true;
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    const s = h.a.panels.tabs.items[0].browser.?.mcp_app orelse return error.NotAnMcpAppTab;
    try testing.expectEqualStrings("Demo board", s.title);
    // The fetch names the row, and the app's input is the reply's, not the doc's.
    var named = false;
    for (h.a.engine.sent.items) |frame| if (std.mem.indexOf(u8, frame, "McpAppFetchResource") != null) {
        named = std.mem.indexOf(u8, frame, "\"chatId\":\"synthetic-parent\"") != null and std.mem.indexOf(u8, frame, "\"toolCallId\":\"board\"") != null;
    };
    try testing.expect(named);
    h.t.settle(0.2);
    try testing.expect(std.mem.indexOf(u8, s.tool_input_json orelse "", "from-the-journal") != null);
    try testing.expectEqualStrings("synthetic-session", s.app_session_id.?);
}

test "a tool row whose mcp app names another server than its call offers no app" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.transcript(
        \\{"reset":[{"id":"answer","role":"assistant","parts":[
        \\ {"id":"board","kind":"tool","resolved":true,"output":"ok",
        \\  "call":{"kind":"unknown","name":"mcp__other-server__show_board"},
        \\  "mcpApp":{"serverName":"demo-board","resourceUri":"ui://demo-board/board.html","toolName":"show_board","title":"Demo board"}}]}]}
    );
    try h.t.clickText("Called 1 tool");
    h.t.settle(0.3);
    try testing.expect(!h.t.hasText("Open app"));
}

test "a link opens beside the chat at the side pane's width" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.newTab();
    h.a.openChat("peer-a", null);
    h.a.showTab(0);
    h.t.settle(0.1);
    @import("app_browser.zig").openLink(&h.a, "synthetic-parent", "http://localhost:31997/one");
    h.t.settle(0.1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expectEqualStrings("synthetic-parent", h.a.selected.?);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
}

test "a second link joins the panel already holding a page" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const browser = @import("app_browser.zig");
    browser.openLink(&h.a, "synthetic-parent", "http://localhost:31997/first");
    h.t.settle(0.1);
    browser.openLink(&h.a, "synthetic-parent", "http://localhost:31997/second");
    h.t.settle(0.1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.panels.active);
    try testing.expectEqualStrings("synthetic-parent", h.a.selected.?);
}

test "closing a linked page once gives the chat its room back" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const full = h.a.view.chrome.chat_width;
    @import("app_browser.zig").openLink(&h.a, "synthetic-parent", "http://localhost:31997/one");
    h.t.settle(0.1);
    try testing.expect(h.a.panels.host_open);
    try testing.expect(h.a.view.chrome.chat_width < full);
    @import("app_panels.zig").closeTab(&h.a, 0);
    h.t.settle(0.1);
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expectEqual(full, h.a.view.chrome.chat_width);
    try testing.expectEqualStrings("synthetic-parent", h.a.selected.?);
}

test "command w closes the page beside the chat before the chat" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.newTab();
    h.a.openChat("peer-a", null);
    h.a.showTab(0);
    h.t.settle(0.1);
    @import("app_browser.zig").openLink(&h.a, "synthetic-parent", "http://localhost:31997/one");
    h.t.settle(0.1);
    // Focus back on the chat panel, as after clicking the transcript to keep reading.
    @import("view_tab_strip.zig").focus(&h.a, .{ .chat = 0 });
    h.t.settle(0.1);
    h.a.closeByShortcut();
    h.t.settle(0.1);
    try testing.expect(!h.a.panels.host_open);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqualStrings("synthetic-parent", h.a.selected.?);
}

test "in-app browser routes loopback previews locally and public http/https URLs to justrach/browse with external handoff" {
    const browser = @import("app_browser.zig");
    const Capture = struct {
        var last_url: [256]u8 = undefined;
        var last_len: usize = 0;
        fn record(url: []const u8) bool {
            last_len = @min(url.len, last_url.len);
            @memcpy(last_url[0..last_len], url[0..last_len]);
            return true;
        }
    };
    const prev_opener = browser.open_external_url;
    browser.open_external_url = Capture.record;
    defer browser.open_external_url = prev_opener;
    Capture.last_len = 0;

    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    browser.openInternalLink(&h.a, "synthetic-parent", "http://localhost:31997/preview");
    h.t.settle(0.2);
    const b = h.a.panels.tabs.items[0].browser.?;
    const embedded_label = if (@import("builtin").os.tag == .macos)
        "Integrated browser"
    else
        "The integrated browser is available on macOS.";
    try testing.expect(b.usesEmbeddedWebView());
    try testing.expect(h.t.hasText(embedded_label));

    b.navigate("https://auth.openai.com/log-in?synthetic=1");
    h.t.settle(0.2);
    try testing.expect(!b.usesEmbeddedWebView());
    try testing.expect(b.native == null);
    h.a.ensureBrowseClient().state = .waiting_browse_launch;
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("browse.app is installed — launch it to pair"));

    h.a.ensureBrowseClient().state = .needs_browse_install;
    h.t.settle(0.1);
    try testing.expect(h.t.hasText("Keep your logins & passkeys with browse.app"));
    try h.t.clickText("Open externally");
    h.t.settle(0.1);
    try testing.expectEqualStrings("https://auth.openai.com/log-in?synthetic=1", Capture.last_url[0..Capture.last_len]);
}
