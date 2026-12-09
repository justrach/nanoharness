//! A real MCP app's panel (docs/test-plans/mcp-apps-real-apps.md): the
//! question before it loads other sites, a permission it asks for, a tool
//! call's arguments, a Zoom it doesn't offer, two calls of one app, and its
//! tab after a restart. The real view under nanoui's Tester, a scene engine,
//! synthetic data.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const mcp = @import("app_mcp_apps.zig");
const policy = @import("mcp_app_policy.zig");
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.settings.set(.transcript_compact_mode, false);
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

    fn items(h: *Harness, label: []const u8, out: []ui.A11yItem) []ui.A11yItem {
        var n: usize = 0;
        for (h.t.ctx.a11y_items.items) |it| if (std.mem.eql(u8, it.label, label) and n < out.len) {
            out[n] = it;
            n += 1;
        };
        return out[0..n];
    }

    /// Activates the `index`th control labelled `label` from the keyboard.
    fn press(h: *Harness, label: []const u8, index: usize) !void {
        var buf: [8]ui.A11yItem = undefined;
        const found = h.items(label, &buf);
        if (index >= found.len) return error.NoSuchControl;
        h.t.ctx.focus = found[index].id;
        h.t.ctx.keyboard_modality = true;
        h.t.key(.enter);
        h.t.settle(0.4);
    }

    fn sent(h: *Harness, method: []const u8, needle: []const u8) usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| {
            if (std.mem.indexOf(u8, frame, method) == null) continue;
            if (std.mem.indexOf(u8, frame, needle) != null) n += 1;
        }
        return n;
    }

    fn session(h: *Harness, tab: usize) !*mcp.Session {
        if (tab >= h.a.panels.tabs.items.len) return error.NoSuchTab;
        const b = h.a.panels.tabs.items[tab].browser orelse return error.NotABrowserTab;
        return b.mcp_app orelse error.NotAnMcpAppTab;
    }
};

/// One finished turn holding a Seatmap call with its app.
const one_row =
    \\{"reset":[{"id":"answer","role":"assistant","status":"complete","parts":[
    \\ {"id":"seats","kind":"tool","resolved":true,"output":"12 seats left.",
    \\  "call":{"kind":"mcp","server":"seatmap","tool":"list_seats"},
    \\  "mcpApp":{"serverName":"seatmap","resourceUri":"ui://seatmap/board.html","toolName":"list_seats","title":"Seat map"}}]}]}
;

/// Two calls of the same app in one turn (A8).
const two_rows =
    \\{"reset":[{"id":"answer","role":"assistant","status":"complete","parts":[
    \\ {"id":"seats-c","kind":"tool","resolved":true,"output":"Row C: 4 left.",
    \\  "call":{"kind":"mcp","server":"seatmap","tool":"list_seats"},
    \\  "mcpApp":{"serverName":"seatmap","resourceUri":"ui://seatmap/board.html","toolName":"list_seats","title":"Seat map"}},
    \\ {"id":"seats-f","kind":"tool","resolved":true,"output":"Row F: 8 left.",
    \\  "call":{"kind":"mcp","server":"seatmap","tool":"list_seats"},
    \\  "mcpApp":{"serverName":"seatmap","resourceUri":"ui://seatmap/board.html","toolName":"list_seats","title":"Seat map"}}]}]}
;

const scene_domains =
    \\{"McpAppFetchResource":{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app",
    \\  "csp":{"resourceDomains":["https://cdn.synthetic.example","https://xn--pple-43d.com"],"connectDomains":["https://api.synthetic.example"]},
    \\  "allowedAppTools":["list_seats","reserve_seat"],"readOnlyAppTools":["list_seats"],"appSessionId":"synthetic-seatmap",
    \\  "serverKey":"0123456789abcdef0123456789abcdef"},
    \\ "FocusChat":{},"WatchDocMessages":[]}
;

const scene_plain =
    \\{"McpAppFetchResource":{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app","csp":{},
    \\  "allowedAppTools":["list_seats","reserve_seat"],"readOnlyAppTools":["list_seats"],"appSessionId":"synthetic-seatmap",
    \\  "serverKey":"0123456789abcdef0123456789abcdef","permissions":["camera"]},
    \\ "McpAppCallTool":{"content":[{"type":"text","text":"ok"}]},
    \\ "FocusChat":{},"WatchDocMessages":[]}
;

test "mcp app real: B2-2 the panel asks before an app loads other sites, naming each and what it is for" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_domains);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    try testing.expect(h.t.containsText("seatmap wants to load content from other sites"));
    try testing.expect(h.t.containsText("Scripts, styles, images, fonts and media"));
    try testing.expect(h.t.containsText("Network requests"));
    try testing.expect(h.t.containsText("https://cdn.synthetic.example"));
    // Punycode is shown as it is, never as the look-alike it spells.
    try testing.expect(h.t.containsText("https://xn--pple-43d.com"));
    try testing.expect(h.t.containsText("https://api.synthetic.example"));
    // The same three answers as a tool call.
    for ([_][]const u8{ "Allow once", "Always for this app", "Deny" }) |label| try testing.expect(h.t.hasText(label));
    try h.t.clickText("Deny");
    h.t.settle(0.4);
    try testing.expect(!h.t.containsText("wants to load content from other sites"));
    const s = try h.session(0);
    try testing.expect(s.shell_html != null);
}

test "mcp app real: B2-7 without a serverKey the prompt doesn't offer Always" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(
        \\{"McpAppFetchResource":{"html":"<p>seats</p>","mimeType":"text/html;profile=mcp-app",
        \\  "csp":{"resourceDomains":["https://cdn.synthetic.example"]},"allowedAppTools":[],"appSessionId":"synthetic-seatmap"},
        \\ "FocusChat":{},"WatchDocMessages":[]}
    );
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    try testing.expect(h.t.containsText("seatmap wants to load content from other sites"));
    try testing.expect(h.t.hasText("Allow once"));
    try testing.expect(!h.t.hasText("Always for this app"));
}

test "mcp app real: B3-5 a permission prompt names it and says what it gives" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_plain);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    const s = try h.session(0);
    const Sink = struct {
        fn take(_: *anyopaque, _: bool) void {}
    };
    var dummy: u8 = 0;
    s.requestPermission(.camera, .{ .ctx = &dummy, .func = Sink.take });
    h.t.settle(0.4);
    try testing.expect(h.t.containsText("seatmap wants to use your camera"));
    try testing.expect(h.t.containsText(policy.permissionText(.camera).gives));
    try testing.expect(policy.permissionText(.camera).gives.len > 0);
    for ([_][]const u8{ "Allow once", "Always for this app", "Deny" }) |label| try testing.expect(h.t.hasText(label));
}

test "mcp app real: B4-1 B4-3 a tool prompt shows the call's arguments as plain, harmless text" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_plain);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    const s = try h.session(0);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reserve_seat","arguments":{"seat":"C4","note":"<b>front</b> **row**","to":"alice\u202Egpj.exe"}}}
    );
    h.t.settle(0.4);
    try testing.expect(h.t.containsText("seatmap wants to run reserve_seat"));
    try testing.expect(h.t.containsText("\"seat\":\"C4\""));
    try testing.expect(h.t.containsText("<b>front</b> **row**"));
    try testing.expect(h.t.containsText("\\u{202E}"));
    try testing.expect(!h.t.containsText("\u{202E}"));
}

test "mcp app real: A3-4 the panel's Zoom is off, with a reason, for an app that doesn't offer fullscreen" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_plain);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    const s = try h.session(0);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":1,"method":"ui/initialize","params":{"appCapabilities":{"availableDisplayModes":["inline"]}}}
    );
    h.t.settle(0.4);
    var buf: [4]ui.A11yItem = undefined;
    const zoom = h.items("Zoom panel", &buf);
    try testing.expect(zoom.len == 1);
    try testing.expect(!zoom[0].enabled);
    // Its tooltip says why.
    const r = h.t.ctx.rects.get(zoom[0].id) orelse return error.NoRect;
    h.t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
    // Corrected by the breaker: `settle` runs frames only while something
    // animates, so a tooltip's delay never passed; `advance` lets it.
    h.t.advance(1.5);
    try testing.expect(h.t.containsText(policy.no_fullscreen_reason));
}

test "mcp app real: A8-1 A8-2 two calls of one app open two tabs, each with its own call, and Open app finds its own" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_plain);
    try h.transcript(two_rows);
    try h.press("Open Seat map", 0);
    try h.press("Open Seat map", 1);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    const first = try h.session(0);
    const second = try h.session(1);
    try testing.expect(first != second);
    try testing.expectEqualStrings("seats-c", first.tool_call_id.?);
    try testing.expectEqualStrings("seats-f", second.tool_call_id.?);
    // Each fetch named its own call, so each app gets its own input and result.
    try testing.expectEqual(@as(usize, 1), h.sent("McpAppFetchResource", "\"toolCallId\":\"seats-c\""));
    try testing.expectEqual(@as(usize, 1), h.sent("McpAppFetchResource", "\"toolCallId\":\"seats-f\""));
    // Open app on the first row again selects the first row's tab.
    try testing.expectEqual(@as(usize, 1), h.a.panels.active);
    try h.press("Open Seat map", 0);
    try testing.expectEqual(@as(usize, 0), h.a.panels.active);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
}

/// Runs the app from its row in `h1` with `answer` to its domains question,
/// then starts `h2` as the app would after a restart, with `h1`'s settings.
fn restart(h1: *Harness, h2: *Harness, answer: []const u8) !void {
    try h1.scene(scene_domains);
    try h1.transcript(one_row);
    try h1.press("Open Seat map", 0);
    // An answer that allows something waits a moment after the prompt
    // shows (X-2); Deny wouldn't.
    h1.t.advance(@floatCast(policy.prompt_arm_s + 0.1));
    try h1.t.clickText(answer);
    h1.t.settle(0.4);
    try h2.init();
    errdefer h2.deinit();
    for ([_][]const u8{ policy.app_tabs_settings_key, policy.domain_consent_settings_key }) |key| {
        if (h1.a.settings.text(key)) |v| h2.a.settings.setText(key, v);
    }
    try h2.scene(scene_domains);
    try h2.transcript(one_row);
    mcp.restoreTabs(&h2.a);
    h2.t.settle(0.4);
}

test "mcp app real: A5-2 A5-3 an app tab comes back after a restart, fetches on first show, runs no tool, and keeps Always" {
    var h1: Harness = undefined;
    try h1.init();
    defer h1.deinit();
    var h2: Harness = undefined;
    try restart(&h1, &h2, "Always for this app");
    defer h2.deinit();
    try testing.expect(h1.a.settings.text(policy.app_tabs_settings_key) != null);
    try testing.expectEqual(@as(usize, 1), h2.a.panels.tabs.items.len);
    const s = try h2.session(0);
    try testing.expectEqualStrings("seats", s.tool_call_id.?);
    try testing.expectEqualStrings("seats-chat", s.chat_id.?);
    // Nothing is fetched until the tab shows; then once, from the row's call.
    try testing.expectEqual(@as(usize, 0), h2.sent("McpAppFetchResource", ""));
    h2.a.panels.active = 0;
    h2.a.panels.host_open = true;
    h2.t.settle(0.6);
    try testing.expectEqual(@as(usize, 1), h2.sent("McpAppFetchResource", "\"toolCallId\":\"seats\""));
    try testing.expectEqual(@as(usize, 0), h2.sent("McpAppCallTool", ""));
    // "Always" was remembered: no question this time.
    try testing.expect(!h2.t.containsText("wants to load content from other sites"));
    try testing.expect(s.grants.count() == 0);
}

test "mcp app real: A5-3 an Allow once doesn't survive a restart" {
    var h1: Harness = undefined;
    try h1.init();
    defer h1.deinit();
    var h2: Harness = undefined;
    try restart(&h1, &h2, "Allow once");
    defer h2.deinit();
    try testing.expectEqual(@as(usize, 1), h2.a.panels.tabs.items.len);
    h2.a.panels.active = 0;
    h2.a.panels.host_open = true;
    h2.t.settle(0.6);
    try testing.expect(h2.t.containsText("seatmap wants to load content from other sites"));
}

// ── Found by the breaker ─────────────────────────────────────────────────

/// A few frames (0.1 s, well inside `policy.prompt_arm_s`): a new prompt's
/// text wraps to its box's width on its second frame, so its buttons move
/// once before they hold still under the pointer.
fn settleLayout(h: *Harness) void {
    h.t.advance(0.1);
}

test "mcp app real: X-1 an app opened before the chats arrive keeps the last run's saved tabs" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // What the last run saved, not read yet: the chats haven't arrived.
    h.a.settings.setText(policy.app_tabs_settings_key,
        \\[{"chat":"seats-chat","serverName":"board","resourceUri":"ui://board/main.html","title":"Board"}]
    );
    try h.scene(scene_plain);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    h.t.settle(0.4);
    // The chats arrive: the last run's tab comes back beside the new one.
    mcp.restoreTabs(&h.a);
    h.t.settle(0.4);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    const saved = h.a.settings.text(policy.app_tabs_settings_key) orelse return error.NothingSaved;
    try testing.expect(std.mem.indexOf(u8, saved, "ui://board/main.html") != null);
    try testing.expect(std.mem.indexOf(u8, saved, "ui://seatmap/board.html") != null);
}

test "mcp app real: X-2 a prompt's answers that allow something wait a moment after it appears; Deny works at once" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_plain);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    const s = try h.session(0);
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"reserve_seat","arguments":{"seat":"C4"}}}
    );
    settleLayout(&h);
    try testing.expect(s.prompt != null);
    // A click meant for the app lands where the prompt now is: nothing.
    try h.t.clickText("Allow once");
    h.t.settle(0.1);
    try testing.expect(s.prompt != null);
    try h.t.clickText("Always for this app");
    h.t.settle(0.1);
    try testing.expect(s.prompt != null);
    // Nor from the keyboard.
    try h.press("Allow once", 0);
    try testing.expect(s.prompt != null);
    try testing.expectEqual(@as(usize, 0), h.sent("McpAppCallTool", "reserve_seat"));
    // A moment later it answers.
    h.t.advance(@floatCast(policy.prompt_arm_s + 0.1));
    try h.t.clickText("Allow once");
    h.t.settle(0.4);
    try testing.expect(s.prompt == null);
    try testing.expectEqual(@as(usize, 1), h.sent("McpAppCallTool", "reserve_seat"));
    // Deny needs no wait.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"reserve_seat","arguments":{"seat":"C5"}}}
    );
    settleLayout(&h);
    try testing.expect(s.prompt != null);
    try h.t.clickText("Deny");
    h.t.settle(0.4);
    try testing.expect(s.prompt == null);
    try testing.expectEqual(@as(usize, 1), h.sent("McpAppCallTool", "reserve_seat"));
}

test "mcp app real: X-3 text from an app or its server is shown, never applied, everywhere in the panel" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_plain);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    const s = try h.session(0);
    // A suggested message.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":3,"method":"ui/message","params":{"role":"user","content":[{"type":"text","text":"Book C4\u202Eexe.gpj\u200B"}]}}
    );
    settleLayout(&h);
    try testing.expect(h.t.containsText("Book C4\\u{202E}exe.gpj\\u{200B}"));
    try testing.expect(!h.t.containsText("\u{202E}"));
    try h.t.clickText("Dismiss");
    h.t.settle(0.4);
    // A link.
    s.noteGesture();
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":4,"method":"ui/open-link","params":{"url":"https://seats.synthetic.example/\u202Egpj.exe"}}
    );
    settleLayout(&h);
    // A link spelled with one is refused before any question (only
    // printable ASCII opens).
    try testing.expect(s.prompt == null);
    try testing.expect(!h.t.containsText("\u{202E}"));
    // A tool name the app made up, in the activity line.
    s.handleBridgeMessage(
        \\{"jsonrpc":"2.0","id":5,"method":"tools/call","params":{"name":"drop\u202Etables","arguments":{}}}
    );
    h.t.settle(0.4);
    try testing.expect(h.t.containsText("drop\\u{202E}tables"));
    try testing.expect(!h.t.containsText("\u{202E}"));
    // A title from the server: the tab, the header, the loading line.
    mcp.open(&h.a, "seats-chat", .{ .server_name = "seatmap", .resource_uri = "ui://seatmap/other.html", .title = "Seat\u{202E}map\u{0007}" });
    h.t.settle(0.4);
    try testing.expect(h.t.containsText("Seat\\u{202E}map\\u{0007}"));
    try testing.expect(!h.t.containsText("\u{202E}"));
    try testing.expect(!h.t.containsText("\u{0007}"));
}

test "mcp app real: X-8 open app tabs are written when they change, not every frame" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.scene(scene_plain);
    try h.transcript(one_row);
    try h.press("Open Seat map", 0);
    h.t.settle(0.4);
    try testing.expect(h.a.settings.text(policy.app_tabs_settings_key) != null);
    // Half a second of frames with nothing changed: nothing is written.
    h.a.settings.setText(policy.app_tabs_settings_key, "[]");
    h.t.advance(0.5);
    try testing.expectEqualStrings("[]", h.a.settings.text(policy.app_tabs_settings_key).?);
    // A tab closes: written.
    @import("app_panels.zig").closeTab(&h.a, 0);
    h.t.settle(0.4);
    try testing.expectEqualStrings("[]", h.a.settings.text(policy.app_tabs_settings_key).?);
    try h.press("Open Seat map", 0);
    h.t.settle(0.4);
    try testing.expect(std.mem.indexOf(u8, h.a.settings.text(policy.app_tabs_settings_key).?, "ui://seatmap/board.html") != null);
}
