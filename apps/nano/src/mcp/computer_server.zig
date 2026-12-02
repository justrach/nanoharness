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
const build_info = @import("build_info");

pub const instructions =
    "Computer use on this Mac, through Harness: nanocua's tools, each asked of the user in the chat " ++
    "before it reaches the app unless they allowed it. Read an app with get_ui_tree (text, refs) before " ++
    "acting; ask for frames or screenshots only when the text doesn't say enough.";

const protocol_versions = [_][]const u8{ "2025-06-18", "2025-03-26", "2024-11-05" };

fn respond(a: Allocator, id: Value, key: []const u8, body: Value) ![]u8 {
    var o = u.obj(a);
    try o.put("jsonrpc", u.s("2.0"));
    try o.put("id", id);
    try o.put(key, body);
    return u.stringify(a, o.value());
}

fn failure(a: Allocator, id: Value, code: i64, message: []const u8) ![]u8 {
    var e = u.obj(a);
    try e.put("code", u.i(code));
    try e.put("message", u.s(message));
    return respond(a, id, "error", e.value());
}

fn toolResult(a: Allocator, id: Value, r: computer.Reply) ![]u8 {
    var o = u.obj(a);
    try o.put("content", r.content);
    try o.put("isError", u.b(r.is_error));
    return respond(a, id, "result", o.value());
}

/// One request's answer line.
pub fn handle(s: *computer.Session, a: Allocator, id: Value, method: []const u8, params: Value, os: std.Target.Os.Tag, enabled: bool) ![]u8 {
    const eq = std.mem.eql;
    if (eq(u8, method, "initialize")) {
        const requested = u.str(params, "protocolVersion") orelse protocol_versions[0];
        const version = for (protocol_versions) |v| {
            if (eq(u8, v, requested)) break v;
        } else protocol_versions[0];
        var tools = u.obj(a);
        try tools.put("listChanged", u.b(false));
        var caps = u.obj(a);
        try caps.put("tools", tools.value());
        var info = u.obj(a);
        try info.put("name", u.s(computer.server_name));
        try info.put("version", u.s(build_info.version));
        var r = u.obj(a);
        try r.put("protocolVersion", u.s(version));
        try r.put("capabilities", caps.value());
        try r.put("serverInfo", info.value());
        try r.put("instructions", u.s(instructions));
        return respond(a, id, "result", r.value());
    }
    if (eq(u8, method, "ping")) return respond(a, id, "result", u.obj(a).value());
    if (eq(u8, method, "tools/list")) {
        var r = u.obj(a);
        try r.put("tools", try computer.list(a, os, enabled));
        return respond(a, id, "result", r.value());
    }
    if (eq(u8, method, "tools/call")) {
        const name = u.str(params, "name") orelse return failure(a, id, -32602, "tools/call needs a tool name");
        if (!computer.listed(os, enabled)) return toolResult(a, id, try computer.textReply(a, computer.off_message, true));
        const args = u.get(params, "arguments") orelse u.obj(a).value();
        return toolResult(a, id, try s.call(a, name, args));
    }
    return failure(a, id, -32601, try std.fmt.allocPrint(a, "unknown method: {s}", .{method}));
}

/// `harness mcp computer`: serve on stdin/stdout until stdin closes.
pub fn serveStdio(gpa: Allocator, io: Io, env: *const std.process.Environ.Map) !void {
    const mcp_server = @import("../mcp_server.zig");
    const backend_mod = @import("computer_backend.zig");
    const config = mcp_server.Config.fromEnv(env);
    const enabled = computer.enabledFrom(env.get("HARNESS_COMPUTER_USE"));
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    var ws_link = @import("engine_link.zig").WsEngine.init(gpa, io, config.ipc_port);
    defer ws_link.deinit();
    const data_dir = @import("../engine_cli.zig").resolveDataDir(gpa, io, env) catch null;
    defer if (data_dir) |d| gpa.free(d);
    try ws_link.setAuth(data_dir, config.ipc_token);
    var gate: backend_mod.EngineGate = .{ .engine = ws_link.engine(), .chat_id = config.origin.chat_id };
    var child: backend_mod.ChildBackend = .{
        .gpa = gpa,
        .io = io,
        .program = try backend_mod.executableIn(arena, io, env.get("NANOCUA_EXECUTABLE"), config.home, "/Applications"),
    };
    defer child.deinit();
    var session: computer.Session = .{ .gpa = gpa, .gate = gate.gate(), .backend = child.backend() };
    defer session.deinit();

    var in_buf: [65536]u8 = undefined;
    var out_buf: [65536]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &in_buf);
    var writer = Io.File.stdout().writerStreaming(io, &out_buf);
    var line: std.Io.Writer.Allocating = .init(gpa);
    defer line.deinit();
    while (true) {
        const next = mcp_server.nextLine(&reader.interface, &line, mcp_server.max_line_bytes) catch break;
        var req_arena = std.heap.ArenaAllocator.init(gpa);
        defer req_arena.deinit();
        const a = req_arena.allocator();
        const out: ?[]const u8 = switch (next) {
            .end => break,
            .too_long => try failure(a, .null, -32600, "request line too long"),
            .line => |text| switch (try mcp_server.route(a, text)) {
                .reply => |r| r,
                .none => null,
                .request => |r| try handle(&session, a, r.id, r.method, r.params, builtin.os.tag, enabled),
            },
        };
        if (out) |o| {
            try writer.interface.writeAll(o);
            try writer.interface.writeByte('\n');
            try writer.interface.flush();
        }
    }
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
