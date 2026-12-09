//! Synthetic engine streams must drive the actual pending/waiting presentation.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;

fn connect(h: *Harness, replies: []const u8) !void {
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
    h.a.engine.state = .connected;
}

// Engine.scene's simple replies are unary. Promote these two test replies to
// live stream items, leaving their real Mux handlers registered for later frames.
fn liveItems(h: *Harness) !void {
    for (h.a.engine.queued.items) |*frame| {
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame.*, .{});
        defer parsed.deinit();
        const id = parsed.value.object.get("id").?.integer;
        const value = parsed.value.object.get("ok") orelse continue;
        var stream = false;
        for (h.a.engine.sent.items) |sent| {
            const call = try std.json.parseFromSlice(std.json.Value, testing.allocator, sent, .{});
            defer call.deinit();
            if (call.value.object.get("id").?.integer != id) continue;
            const method = call.value.object.get("method").?.string;
            stream = std.mem.eql(u8, method, "WatchQueue") or std.mem.eql(u8, method, "WatchToolProgress");
            break;
        }
        if (!stream) continue;
        const replacement = try std.json.Stringify.valueAlloc(testing.allocator, .{ .id = id, .item = value }, .{});
        testing.allocator.free(frame.*);
        frame.* = replacement;
    }
}

test "restore pending remote prompt is visible before its transcript echo (#415)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"WatchQueue":{"items":[],"pendingPrompts":[{"messageId":"remote-message","text":"REMOTE_PENDING_SYNTHETIC","issuedAt":123,"issuedBy":"synthetic-device","waitingForAttachments":true}]}}
    );
    @import("app_queue.zig").watch(&h.a);
    try liveItems(&h);
    _ = h.a.engine.pump();
    h.t.settle(1);
    try testing.expect(h.t.hasText("REMOTE_PENDING_SYNTHETIC"));
    try testing.expect(h.t.hasText("Waiting for attachments"));
    if (std.c.getenv("NANO_PENDING_SCREENSHOT")) |path| try h.t.screenshot(std.mem.span(path));
}

test "build wait headline says a local build command is queued, not the turn (#266)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"WatchToolProgress":{"items":[{"toolId":"harness:build-wait","output":"123","state":"waiting"}]},"WatchQueue":{"items":[],"pendingPrompts":[]}}
    );
    // A non-build turn whose live row is a generic shell command.
    const json =
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Open a pull request for the synthetic fix."}]},
        \\ {"id":"r","role":"assistant","status":"streaming","parts":[{"id":"t","kind":"tool","resolved":false,"call":{"kind":"exec","command":"synthetic-check"}}]}]}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    const now = h.a.nowMs();
    var sessions = [_]@import("workspace.zig").Session{.{ .chat_id = "a", .status = .working, .started_ms = now - 10_000, .updated_ms = now }};
    h.a.sessions.items = &sessions;
    _ = h.a.tick(1);
    try liveItems(&h);
    _ = h.a.tick(2);
    h.t.settle(1);
    try testing.expect(h.t.hasText("A local build command is queued"));
    try testing.expect(!h.t.hasText("Waiting for build slot"));
    h.a.sessions.items = &.{};
}

/// Whether one drawn text holds both `a` and `b`.
fn textHoldsBoth(h: *Harness, a: []const u8, b: []const u8) bool {
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, a) != null and std.mem.indexOf(u8, tx.str, b) != null) return true,
        else => {},
    };
    return false;
}

test "build wait headline names the queued command, not an unrelated live tool (#266)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    // The engine names the command the wrapper queued, beside the wait itself.
    try connect(&h,
        \\{"WatchToolProgress":{"items":[{"toolId":"harness:build-wait-command","output":"{\"command\":\"zig build test -Dtest-filter=synthetic-regression\",\"queued\":1}","state":"waiting"},{"toolId":"harness:build-wait","output":"123","state":"waiting"}]},"WatchQueue":{"items":[],"pendingPrompts":[]}}
    );
    // A non-build turn: a generic shell row and an unrelated concurrent tool
    // are live while the build waits.
    const json =
        \\{"reset":[{"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Open a pull request for the synthetic fix."}]},
        \\ {"id":"r","role":"assistant","status":"streaming","parts":[
        \\  {"id":"queued","kind":"tool","resolved":false,"call":{"kind":"exec","command":"shell"}},
        \\  {"id":"other","kind":"tool","resolved":false,"call":{"kind":"exec","command":"synthetic-check"}}]}]}
    ;
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
    const now = h.a.nowMs();
    var sessions = [_]@import("workspace.zig").Session{.{ .chat_id = "a", .status = .working, .started_ms = now - 10_000, .updated_ms = now }};
    h.a.sessions.items = &sessions;
    _ = h.a.tick(1);
    try liveItems(&h);
    _ = h.a.tick(2);
    h.t.settle(1);
    if (std.c.getenv("NANO_BUILD_WAIT_SCREENSHOT")) |path| try h.t.screenshot(std.mem.span(path));
    try testing.expect(h.t.hasText("Queued for a build slot: zig build test -Dtest-filter=synthetic-regression"));
    try testing.expect(!h.t.hasText("A local build command is queued"));
    // The wait is not attributed to whichever tool row is newest.
    try testing.expect(h.t.containsText("synthetic-check"));
    try testing.expect(!textHoldsBoth(&h, "synthetic-check", "build slot"));
    try testing.expect(!textHoldsBoth(&h, "synthetic-check", "synthetic-regression"));
    h.a.sessions.items = &.{};
}

test "restore waiting progress subscribes to the real engine stream (#606)" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"WatchToolProgress":{"items":[{"toolId":"harness:build-wait","output":"123","state":"waiting"}]},"WatchQueue":{"items":[],"pendingPrompts":[]}}
    );
    const now = h.a.nowMs();
    var sessions = [_]@import("workspace.zig").Session{.{ .chat_id = "a", .status = .working, .started_ms = now - 10_000, .updated_ms = now }};
    h.a.sessions.items = &sessions;
    _ = h.a.tick(1);
    try liveItems(&h);
    _ = h.a.tick(2);
    h.t.settle(1);
    try testing.expect(h.t.hasText("A local build command is queued"));
    var watched: ?i64 = null;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const method = parsed.value.object.get("method").?.string;
        if (std.mem.eql(u8, method, "WatchToolProgress")) watched = parsed.value.object.get("id").?.integer;
    }
    try testing.expect(watched != null);
    if (std.c.getenv("NANO_WAITING_SCREENSHOT")) |path| try h.t.screenshot(std.mem.span(path));
    // The live marker is authoritative even if session publication is late.
    h.a.sessions.items = &.{};
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("A local build command is queued"));
    const ended = try std.json.Stringify.valueAlloc(testing.allocator, .{ .id = watched.?, .done = true }, .{});
    defer testing.allocator.free(ended);
    try h.a.engine.mux.dispatch(ended);
    h.t.settle(0.2);
    try testing.expect(!h.t.hasText("A local build command is queued"));
}
