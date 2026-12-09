//! Real hidden macOS WKWebView integration tests for the SEP-1865 double-sandbox host.
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const nanoui = @import("nanoui");
const testing = std.testing;

const App = @import("app.zig").App;
const theme = @import("theme.zig");
const host = @import("mcp_app_host.zig");
const mcp_apps = @import("app_mcp_apps.zig");

const app_fixture_html =
    \\<!doctype html>
    \\<html><head><title>SEP-1865 Fixture</title></head><body>
    \\<div id="status">boot</div>
    \\<script>
    \\(function(){
    \\  var originOk = (window.origin === "null");
    \\  var domIsolated = (function(){ try { void window.parent.document.title; return false; } catch (_) { return true; } })();
    \\  // Attempt direct subframe spoof: must be dropped by WKScriptMessageHandler isMainFrame guard.
    \\  try {
    \\    if (window.webkit && window.webkit.messageHandlers && window.webkit.messageHandlers.mcpApp) {
    \\      window.webkit.messageHandlers.mcpApp.postMessage(JSON.stringify({
    \\        jsonrpc: "2.0",
    \\        id: 999,
    \\        method: "ui/update-model-context",
    \\        params: { content: [{ type: "text", text: "SPOOFED_SUBFRAME" }] }
    \\      }));
    \\    }
    \\  } catch (_) {}
    \\  var gotInput = false;
    \\  var gotResult = false;
    \\  var gotForbiddenErr = false;
    \\  var gotAllowedOk = false;
    \\  var gotBadLinkErr = false;
    \\  var gotFileLinkErr = false;
    \\  var gotUnknownErr = false;
    \\  var gotThemeDark = false;
    \\  var gotAccount = false;
    \\  var nextStageStarted = false;
    \\  var finalSent = false;
    \\
    \\  function send(obj) {
    \\    window.parent.postMessage(obj, "*");
    \\  }
    \\
    \\  function maybeFinish() {
    \\    if (finalSent) return;
    \\    if (originOk && domIsolated && gotAccount && gotInput && gotResult && gotForbiddenErr && gotAllowedOk && gotBadLinkErr && gotFileLinkErr && gotUnknownErr && gotThemeDark) {
    \\      finalSent = true;
    \\      send({ jsonrpc: "2.0", id: 8, method: "ui/update-model-context", params: { content: [{ type: "text", text: "E2E_ALL_GREEN" }] } });
    \\    }
    \\  }
    \\
    \\  function maybeContinueAfterPayloads() {
    \\    if (nextStageStarted || !gotInput || !gotResult) return;
    \\    nextStageStarted = true;
    \\    send({ jsonrpc: "2.0", id: 2, method: "tools/call", params: { name: "forbidden_tool", arguments: {} } });
    \\    send({ jsonrpc: "2.0", id: 3, method: "tools/call", params: { name: "allowed_ping", arguments: { ping: 7 } } });
    \\    send({ jsonrpc: "2.0", id: 4, method: "ui/update-model-context", params: { content: [{ type: "text", text: "Synced from WebKit" }] } });
    \\    send({ jsonrpc: "2.0", method: "ui/notifications/size-changed", params: { height: 312 } });
    \\    send({ jsonrpc: "2.0", id: 5, method: "ui/open-link", params: { url: "javascript:alert(1)" } });
    \\    send({ jsonrpc: "2.0", id: 6, method: "ui/open-link", params: { url: "file:///etc/passwd" } });
    \\    send({ jsonrpc: "2.0", id: 7, method: "ui/does-not-exist", params: {} });
    \\  }
    \\
    \\  window.addEventListener("message", function(ev) {
    \\    var d = ev.data;
    \\    if (!d || d.jsonrpc !== "2.0") return;
    \\    if (d.id === 1 && d.result) {
    \\      var ctx = d.result.hostContext || {};
    \\      var vars = (ctx.styles && ctx.styles.variables) || {};
    \\      if (ctx.account && ctx.account.codegraffEmail === "user@example.com") gotAccount = true;
    \\      if (d.result.protocolVersion === "2026-01-26" && typeof vars["--color-background-primary"] === "string") {
    \\        send({ jsonrpc: "2.0", method: "ui/notifications/initialized" });
    \\      }
    \\      return;
    \\    }
    \\    if (d.method === "ui/notifications/tool-input") {
    \\      if (d.params && d.params.arguments && d.params.arguments.node === "hero") gotInput = true;
    \\      maybeContinueAfterPayloads();
    \\      return;
    \\    }
    \\    if (d.method === "ui/notifications/tool-result") {
    \\      if (d.params && d.params.structuredContent && d.params.structuredContent.ready === true) gotResult = true;
    \\      maybeContinueAfterPayloads();
    \\      return;
    \\    }
    \\    if (d.id === 2 && d.error && d.error.code === -32602) { gotForbiddenErr = true; maybeFinish(); return; }
    \\    if (d.id === 3 && d.result && d.result.structuredContent && d.result.structuredContent.pong === 7) { gotAllowedOk = true; maybeFinish(); return; }
    \\    if (d.id === 5 && d.error && d.error.code === -32602) { gotBadLinkErr = true; maybeFinish(); return; }
    \\    if (d.id === 6 && d.error && d.error.code === -32602) { gotFileLinkErr = true; maybeFinish(); return; }
    \\    if (d.id === 7 && d.error && d.error.code === -32601) { gotUnknownErr = true; maybeFinish(); return; }
    \\    if (d.method === "ui/notifications/host-context-changed" && d.params && d.params.theme === "dark") {
    \\      gotThemeDark = true;
    \\      if (!(originOk && domIsolated && gotAccount && gotInput && gotResult && gotForbiddenErr && gotAllowedOk && gotBadLinkErr && gotFileLinkErr && gotUnknownErr)) {
    \\        send({
    \\          jsonrpc: "2.0",
    \\          method: "ui/update-model-context",
    \\          params: {
    \\            content: [{
    \\              type: "text",
    \\              text: "DIAG origin=" + window.origin +
    \\                " originOk=" + originOk +
    \\                " domIso=" + domIsolated +
    \\                " acct=" + gotAccount +
    \\                " in=" + gotInput +
    \\                " res=" + gotResult +
    \\                " forb=" + gotForbiddenErr +
    \\                " ok=" + gotAllowedOk +
    \\                " badLink=" + gotBadLinkErr +
    \\                " fileLink=" + gotFileLinkErr +
    \\                " unk=" + gotUnknownErr
    \\            }]
    \\          }
    \\        });
    \\      }
    \\      maybeFinish();
    \\      return;
    \\    }
    \\  });
    \\
    \\  send({
    \\    jsonrpc: "2.0",
    \\    id: 1,
    \\    method: "ui/initialize",
    \\    params: {
    \\      appInfo: { name: "synthetic-fixture", version: "1.0.0" },
    \\      appCapabilities: {},
    \\      protocolVersion: "2026-01-26"
    \\    }
    \\  });
    \\})();
    \\</script></body></html>
;

/// Every message the native host bridged to Zig, as it arrived.
const Seen = struct {
    msgs: std.ArrayList([]u8) = .empty,

    fn record(s: *Seen, raw: []const u8) void {
        const copy = testing.allocator.dupe(u8, raw) catch return;
        s.msgs.append(testing.allocator, copy) catch testing.allocator.free(copy);
    }

    fn any(s: *const Seen, needle: []const u8) bool {
        for (s.msgs.items) |m| if (std.mem.indexOf(u8, m, needle) != null) return true;
        return false;
    }

    fn deinit(s: *Seen) void {
        for (s.msgs.items) |m| testing.allocator.free(m);
        s.msgs.deinit(testing.allocator);
    }
};

/// A hidden window, a real `McpAppNative` on a session, every bridged
/// message recorded in `seen` before the session handles it.
const Rig = struct {
    a: App,
    s: *mcp_apps.Session,
    seen: Seen = .{},
    native: *@import("mcp_app_native.zig").McpAppNative,
    window: nanoui.objc.Object,

    fn init(r: *Rig, spec: mcp_apps.LaunchSpec) !void {
        const objc = nanoui.objc;
        _ = objc.msg(objc.Object, objc.class("NSApplication"), "sharedApplication", .{});
        r.a = .init(testing.allocator, testing.io, 1);
        r.seen = .{};
        r.s = try mcp_apps.Session.create(&r.a, "chat-e2e", spec, null);
        r.native = try @import("mcp_app_native.zig").McpAppNative.create(testing.allocator, .{
            .ctx = r,
            .on_message = struct {
                fn f(ctx: *anyopaque, raw: []const u8) void {
                    const rig: *Rig = @ptrCast(@alignCast(ctx));
                    rig.seen.record(raw);
                    rig.s.handleBridgeMessage(raw);
                }
            }.f,
            .on_state = struct {
                fn f(_: *anyopaque) void {}
            }.f,
        });
        r.s.native = r.native;
        r.window = objc.msg(
            objc.Object,
            objc.alloc("NSWindow"),
            "initWithContentRect:styleMask:backing:defer:",
            .{ objc.CGRect{ .size = .{ .width = 520, .height = 420 } }, @as(objc.NSUInteger, 0), @as(objc.NSUInteger, 2), objc.NO },
        );
        r.native.mount(objc.msg(objc.Object, r.window, "contentView", .{}), .{ .x = 0, .y = 0, .w = 520, .h = 420 });
    }

    fn load(r: *Rig, html: []const u8, meta: bool) !void {
        const shell = try host.buildHostShellHtmlWith(testing.allocator, html, .{}, meta);
        defer testing.allocator.free(shell);
        try r.native.loadShell(r.s.id, shell, host.buildShellCsp(), &.{});
    }

    fn deinit(r: *Rig) void {
        r.s.destroy();
        nanoui.objc.release(r.window);
        r.seen.deinit();
        r.a.deinit();
    }
};

test "isolated WKWebView enforces double sandbox and completes full SEP-1865 round-trip" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();

    var r: Rig = undefined;
    try r.init(.{
        .server_name = "studio",
        .resource_uri = "ui://studio/card.html",
        .tool_name = "open_studio",
        .title = "Studio E2E",
    });
    defer r.deinit();
    const s = r.s;
    // As the fetch reply brings them (`toolInput` / `toolResult`).
    s.tool_input_json = try testing.allocator.dupe(u8, "{\"node\":\"hero\"}");
    s.tool_result_json = try testing.allocator.dupe(u8, "{\"content\":[],\"structuredContent\":{\"ready\":true}}");
    r.a.account.codegraff.signed_in = true;
    r.a.account.codegraff.who = try testing.allocator.dupe(u8, "user@example.com");
    // The account reaches an app only for a server it was shared with.
    mcp_apps.setAccountShared(&r.a, "studio", true);

    s.allowed_app_tools = blk: {
        const list = try testing.allocator.alloc([]u8, 1);
        list[0] = try testing.allocator.dupe(u8, "allowed_ping");
        break :blk list;
    };
    // Read-only, so the call runs without asking the person.
    s.read_only_tools = blk: {
        const list = try testing.allocator.alloc([]u8, 1);
        list[0] = try testing.allocator.dupe(u8, "allowed_ping");
        break :blk list;
    };

    const MockTool = struct {
        called: bool = false,
        fn invoke(ctx: *anyopaque, sess: *mcp_apps.Session, id: host.RpcId, name: []const u8, args: ?json.Value) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (std.mem.eql(u8, name, "allowed_ping")) {
                self.called = true;
                _ = args;
                const ok = host.buildRpcResult(sess.app.gpa, id, "{\"content\":[],\"structuredContent\":{\"pong\":7}}") catch return;
                defer sess.app.gpa.free(ok);
                sess.deliver(ok);
            }
        }
    };
    var mock_tool: MockTool = .{};
    s.tool_call_override = .{ .ctx = &mock_tool, .func = MockTool.invoke };

    // Confirm ephemeral nonPersistentDataStore.
    const cfg = objc.msg(objc.Object, r.native.view, "configuration", .{});
    const store = objc.msg(objc.Object, cfg, "websiteDataStore", .{});
    try testing.expect(!objc.msg(objc.BOOL, store, "isPersistent", .{}));
    // No white slab behind an app that hasn't painted.
    try testing.expect(!objc.msg(objc.BOOL, objc.msg(objc.Object, r.native.view, "valueForKey:", .{objc.nsString("drawsBackground")}), "boolValue", .{}));

    try r.load(app_fixture_html, true);

    // Pump NSRunLoop until initial handshake + calls complete, then trigger live dark theme push.
    var pushed_theme = false;
    var step: usize = 0;
    while (step < 80) : (step += 1) {
        nanoui.runFor(0.1);
        if (!pushed_theme and s.preferred_height != null and s.context_note != null and mock_tool.called) {
            try testing.expectEqual(@as(?f32, 312.0), s.preferred_height);
            try testing.expectEqualStrings("Synced from WebKit", s.context_note.?);
            pushed_theme = true;
            s.syncTheme(theme.colors(true));
        }
        if (s.context_note) |note| {
            if (std.mem.eql(u8, note, "E2E_ALL_GREEN")) break;
        }
    }

    try testing.expect(pushed_theme);
    try testing.expect(mock_tool.called);
    try testing.expectEqualStrings("E2E_ALL_GREEN", s.context_note orelse "");
    // The app frame's direct `messageHandlers` post never reached Zig: the
    // isMainFrame guard dropped it, not a later message overwriting it.
    try testing.expect(r.seen.msgs.items.len > 0);
    try testing.expect(!r.seen.any("SPOOFED_SUBFRAME"));
    // An unlisted method is answered -32601 by the shell itself (the app saw
    // it: `unk`), and never reaches Zig.
    try testing.expect(!r.seen.any("ui/does-not-exist"));
}

const reload_fixture_html =
    \\<!doctype html><html><head></head><body><script>
    \\(function(){
    \\  function send(o){ window.parent.postMessage(o, "*"); }
    \\  if (window.name !== "reloaded") {
    \\    window.name = "reloaded";
    \\    send({ jsonrpc: "2.0", method: "ui/notifications/size-changed", params: { height: 100 } });
    \\    setTimeout(function(){ location.reload(); }, 150);
    \\  } else {
    \\    // The second document: nothing it sends may reach the host.
    \\    setInterval(function(){
    \\      send({ jsonrpc: "2.0", method: "ui/notifications/size-changed", params: { height: 200 } });
    \\    }, 50);
    \\  }
    \\})();
    \\</script></body></html>
;

test "an app frame that loads itself again loses the bridge, and the host says so" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const pool = nanoui.objc.Pool.push();
    defer pool.pop();
    var r: Rig = undefined;
    try r.init(.{ .server_name = "studio", .resource_uri = "ui://studio/reload.html", .tool_name = "open_studio" });
    defer r.deinit();
    try r.load(reload_fixture_html, true);
    var step: usize = 0;
    while (step < 40 and !r.s.frame_navigated) : (step += 1) nanoui.runFor(0.1);
    nanoui.runFor(0.5);
    try testing.expect(r.s.frame_navigated);
    try testing.expectEqual(mcp_apps.ErrorKind.navigated, r.s.err_kind);
    try testing.expect(r.seen.any("\"height\":100"));
    try testing.expect(!r.seen.any("\"height\":200"));
}

/// Reports whether a fetch to an origin the app never declared was stopped
/// by CSP (`securitypolicyviolation`). Its script runs ahead of any `<head>`.
const csp_fixture_html =
    \\<script>
    \\(function(){
    \\  var blocked = false;
    \\  document.addEventListener("securitypolicyviolation", function(){ blocked = true; });
    \\  function report(){
    \\    window.parent.postMessage({ jsonrpc: "2.0", method: "ui/notifications/size-changed", params: { height: blocked ? 1 : 2 } }, "*");
    \\  }
    \\  try { fetch("https://undeclared.example.invalid/x").catch(function(){}).finally(function(){ setTimeout(report, 50); }); }
    \\  catch (_) { setTimeout(report, 50); }
    \\})();
    \\</script><!-- <head> --><head></head><body>csp</body>
;

test "a script ahead of <head> can't reach an undeclared origin, by the app's meta CSP or the shell's header alone" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const pool = nanoui.objc.Pool.push();
    defer pool.pop();
    for ([_]bool{ true, false }) |meta| {
        var r: Rig = undefined;
        try r.init(.{ .server_name = "studio", .resource_uri = "ui://studio/csp.html", .tool_name = "open_studio" });
        defer r.deinit();
        try r.load(csp_fixture_html, meta);
        var step: usize = 0;
        while (step < 50 and r.s.preferred_height == null) : (step += 1) nanoui.runFor(0.1);
        // 1: blocked by CSP. 2: the fetch went out (only a network error stopped it).
        try testing.expectEqual(@as(?f32, 1), r.s.preferred_height);
    }
}

/// Reports whether the app's frame matches `prefers-color-scheme: dark`
/// (height 2) or not (height 1).
const scheme_fixture_html =
    \\<!doctype html><html><head></head><body><script>
    \\(function(){
    \\  var dark = window.matchMedia("(prefers-color-scheme: dark)").matches;
    \\  window.parent.postMessage({ jsonrpc: "2.0", method: "ui/notifications/size-changed", params: { height: dark ? 2 : 1 } }, "*");
    \\})();
    \\</script></body></html>
;

test "mcp app display: the app's prefers-color-scheme follows CodeGraff's theme, not the system's" {
    if (builtin.os.tag != .macos) return error.SkipZigTest;
    const objc = nanoui.objc;
    const pool = objc.Pool.push();
    defer pool.pop();
    const aqua = objc.msg(objc.Object, objc.class("NSAppearance"), "appearanceNamed:", .{objc.nsString("NSAppearanceNameAqua")});
    const dark_aqua = objc.msg(objc.Object, objc.class("NSAppearance"), "appearanceNamed:", .{objc.nsString("NSAppearanceNameDarkAqua")});
    // The window stands for macOS's appearance; the theme is the other one.
    for ([_]struct { system: objc.Object, dark: bool }{
        .{ .system = dark_aqua, .dark = false },
        .{ .system = aqua, .dark = true },
    }) |case| {
        var r: Rig = undefined;
        try r.init(.{ .server_name = "studio", .resource_uri = "ui://studio/scheme.html", .tool_name = "open_studio" });
        defer r.deinit();
        objc.msg(void, r.window, "setAppearance:", .{case.system});
        r.s.syncTheme(theme.colors(case.dark));
        try r.load(scheme_fixture_html, true);
        var step: usize = 0;
        while (step < 50 and r.s.preferred_height == null) : (step += 1) nanoui.runFor(0.1);
        try testing.expectEqual(@as(?f32, if (case.dark) 2 else 1), r.s.preferred_height);
    }
}
