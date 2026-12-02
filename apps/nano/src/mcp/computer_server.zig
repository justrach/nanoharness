//! `harness mcp computer`: the MCP server the engine hands an agent for
//! computer use, under the name `nanocua` (crates/harness/src/computer_use.rs).
//! One call at a time, as nanocua itself runs them. The rules are in
//! computer.zig; this is the protocol around them.
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const u = @import("util.zig");
const computer = @import("computer.zig");
const Value = json.Value;

pub const instructions =
    "Computer use on this Mac, through Harness: nanocua's tools, each asked of the user in the chat " ++
    "before it reaches the app unless they allowed it. Read an app with get_ui_tree (text, refs) before " ++
    "acting; ask for frames or screenshots only when the text doesn't say enough.";

/// One request's answer line.
pub fn handle(s: *computer.Session, a: Allocator, id: Value, method: []const u8, params: Value, os: std.Target.Os.Tag, enabled: bool) ![]u8 {
    _ = s;
    _ = id;
    _ = method;
    _ = params;
    _ = os;
    _ = enabled;
    return a.dupe(u8, "");
}

// ---- tests ---------------------------------------------------------------------

const testing = std.testing;

const Counting = struct {
    gate_calls: usize = 0,
    backend_calls: usize = 0,
    fn ask(ptr: *anyopaque, _: Allocator, _: computer.GateRequest) anyerror!computer.Verdict {
        const c: *Counting = @ptrCast(@alignCast(ptr));
        c.gate_calls += 1;
        return .{ .allowed = true };
    }
    fn call(ptr: *anyopaque, a: Allocator, _: []const u8, _: Value) anyerror!computer.Reply {
        const c: *Counting = @ptrCast(@alignCast(ptr));
        c.backend_calls += 1;
        const v = try json.parseFromSliceLeaky(Value, a, "[{\"type\":\"image\",\"data\":\"AAAA\",\"mimeType\":\"image/jpeg\"},{\"type\":\"text\",\"text\":\"ok\"}]", .{});
        return .{ .content = v, .is_error = false };
    }
    fn session(c: *Counting) computer.Session {
        return .{ .gpa = testing.allocator, .gate = .{ .ptr = c, .ask = ask }, .backend = .{ .ptr = c, .call = call } };
    }
};

fn reply(a: Allocator, line: []const u8) !Value {
    return json.parseFromSliceLeaky(Value, a, line, .{});
}

test "computer use server: a handshake as nanocua, the list only while on" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Counting = .{};
    var s = c.session();
    defer s.deinit();
    const init = try reply(a, try handle(&s, a, .{ .integer = 1 }, "initialize", try reply(a, "{\"protocolVersion\":\"2025-06-18\"}"), .macos, true));
    const result = u.get(init, "result").?;
    try testing.expectEqualStrings("nanocua", u.str(u.get(result, "serverInfo").?, "name").?);
    try testing.expectEqualStrings("2025-06-18", u.str(result, "protocolVersion").?);
    try testing.expect(u.get(u.get(result, "capabilities").?, "tools") != null);

    const on = try reply(a, try handle(&s, a, .{ .integer = 2 }, "tools/list", .null, .macos, true));
    try testing.expectEqual(@as(usize, 10), u.array(u.get(on, "result").?, "tools").?.len);
    for ([_]struct { os: std.Target.Os.Tag, on: bool }{ .{ .os = .macos, .on = false }, .{ .os = .linux, .on = true }, .{ .os = .windows, .on = true } }) |case| {
        const off = try reply(a, try handle(&s, a, .{ .integer = 3 }, "tools/list", .null, case.os, case.on));
        try testing.expectEqual(@as(usize, 0), u.array(u.get(off, "result").?, "tools").?.len);
    }
    const ping = try reply(a, try handle(&s, a, .{ .integer = 4 }, "ping", .null, .macos, true));
    try testing.expect(u.get(ping, "result") != null);
    const unknown = try reply(a, try handle(&s, a, .{ .integer = 5 }, "resources/read", .null, .macos, true));
    try testing.expectEqual(@as(?i64, -32601), u.int(u.get(unknown, "error").?, "code"));
}

test "computer use server: off refuses every call before anyone is asked" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Counting = .{};
    var s = c.session();
    defer s.deinit();
    const params = try reply(a, "{\"name\":\"click\",\"arguments\":{\"app\":\"Notes\",\"ref\":1}}");
    for ([_]struct { os: std.Target.Os.Tag, on: bool }{ .{ .os = .macos, .on = false }, .{ .os = .linux, .on = true } }) |case| {
        const r = try reply(a, try handle(&s, a, .{ .integer = 9 }, "tools/call", params, case.os, case.on));
        const result = u.get(r, "result").?;
        try testing.expect(u.boolean(result, "isError").?);
        try testing.expectEqualStrings(computer.off_message, u.str(u.array(result, "content").?[0], "text").?);
    }
    try testing.expectEqual(@as(usize, 0), c.gate_calls);
    try testing.expectEqual(@as(usize, 0), c.backend_calls);

    const on = try reply(a, try handle(&s, a, .{ .integer = 10 }, "tools/call", params, .macos, true));
    const result = u.get(on, "result").?;
    try testing.expect(!u.boolean(result, "isError").?);
    try testing.expectEqualStrings("image", u.str(u.array(result, "content").?[0], "type").?);
    try testing.expectEqual(@as(usize, 1), c.gate_calls);
    try testing.expectEqual(@as(usize, 1), c.backend_calls);
    const missing = try reply(a, try handle(&s, a, .{ .integer = 11 }, "tools/call", .null, .macos, true));
    try testing.expectEqual(@as(?i64, -32602), u.int(u.get(missing, "error").?, "code"));
}
