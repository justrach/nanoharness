//! What `harness mcp computer` stands on: `nanocua mcp` as a child process
//! (the one app does the work; this carries one call at a time to it), and the
//! engine's gate (`ComputerUseRequest`).
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const Io = std.Io;
const Allocator = std.mem.Allocator;
const u = @import("util.zig");
const computer = @import("computer.zig");
const engine_link = @import("engine_link.zig");
const Value = json.Value;

pub const missing_message = "nanocua.app isn't installed. Harness puts it in ~/Applications when it starts on macOS with computer use on; restarting Harness brings it back. Tell the user once and carry on without it.";
pub const stopped_message = "nanocua stopped answering. Ask the user to check nanocua's window; the next call starts it again.";

/// The nanocua program: `NANOCUA_EXECUTABLE`, else the app in
/// `<home>/Applications`, else in `<system_apps>`. Null when there is none.
pub fn executableIn(a: Allocator, io: Io, override: ?[]const u8, home: ?[]const u8, system_apps: []const u8) !?[]const u8 {
    _ = a;
    _ = io;
    _ = override;
    _ = home;
    _ = system_apps;
    return null;
}

/// `nanocua mcp`, started on the first call and again after it exits.
pub const ChildBackend = struct {
    gpa: Allocator,
    io: Io,
    /// The nanocua program, or null when it isn't installed.
    program: ?[]const u8,

    pub fn backend(self: *ChildBackend) computer.Backend {
        return .{ .ptr = self, .call = call };
    }

    pub fn deinit(self: *ChildBackend) void {
        _ = self;
    }

    fn call(ptr: *anyopaque, a: Allocator, tool: []const u8, args: Value) anyerror!computer.Reply {
        _ = ptr;
        _ = tool;
        _ = args;
        return computer.textReply(a, "not implemented", true);
    }
};

/// The engine's gate, speaking for the chat this server was started for.
pub const EngineGate = struct {
    engine: engine_link.Engine,
    chat_id: ?[]const u8,

    pub fn gate(self: *EngineGate) computer.Gate {
        return .{ .ptr = self, .ask = ask };
    }

    fn ask(ptr: *anyopaque, a: Allocator, req: computer.GateRequest) anyerror!computer.Verdict {
        _ = ptr;
        _ = a;
        _ = req;
        return .{ .allowed = true };
    }
};

// ---- tests ---------------------------------------------------------------------

const testing = std.testing;

fn tmpPath(a: Allocator, tmp: *testing.TmpDir, sub: []const u8) ![]const u8 {
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = try tmp.dir.realPath(testing.io, &buf);
    return std.fmt.allocPrint(a, "{s}/{s}", .{ buf[0..n], sub });
}

test "computer use: nanocua is found where Harness puts it, or where it is told" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    const home = try tmpPath(a, &tmp, "home");
    const system = try tmpPath(a, &tmp, "system");
    try testing.expectEqual(@as(?[]const u8, null), try executableIn(a, io, null, home, system));
    try testing.expectEqual(@as(?[]const u8, null), try executableIn(a, io, null, null, system));
    const sys_exe = try std.fmt.allocPrint(a, "{s}/nanocua.app/Contents/MacOS/nanocua", .{system});
    try Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(sys_exe).?);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = sys_exe, .data = "" });
    try testing.expectEqualStrings(sys_exe, (try executableIn(a, io, null, home, system)).?);
    const home_exe = try std.fmt.allocPrint(a, "{s}/Applications/nanocua.app/Contents/MacOS/nanocua", .{home});
    try Io.Dir.cwd().createDirPath(io, std.fs.path.dirname(home_exe).?);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = home_exe, .data = "" });
    try testing.expectEqualStrings(home_exe, (try executableIn(a, io, null, home, system)).?);
    try testing.expectEqualStrings("/opt/fake-nanocua", (try executableIn(a, io, "/opt/fake-nanocua", home, system)).?);
    try testing.expectEqualStrings(home_exe, (try executableIn(a, io, "", home, system)).?);
}

/// A stand-in for `nanocua mcp`: answers the handshake and each tools/call
/// (echoing the call's line back as text, with an image block), logging every
/// line it reads to `<script>.log`. With `<script>.die` present it exits after
/// its next answer.
const stub_script =
    \\#!/bin/sh
    \\test "$1" = mcp || exit 4
    \\log="$0.log"
    \\while IFS= read -r line; do
    \\  printf '%s\n' "$line" >>"$log"
    \\  id=$(printf '%s' "$line" | sed -n 's/^{"jsonrpc":"2.0","id":\([0-9]*\),.*/\1/p')
    \\  [ -z "$id" ] && continue
    \\  case "$line" in
    \\    *'"method":"initialize"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"nanocua","version":"0"}}}\n' "$id" ;;
    \\    *'"name":"fail"'*) printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"text","text":"No element [9]"}],"isError":true}}\n' "$id" ;;
    \\    *'"method":"tools/call"'*)
    \\      printf '{"jsonrpc":"2.0","method":"notifications/progress","params":{}}\n'
    \\      printf '{"jsonrpc":"2.0","id":%s,"result":{"content":[{"type":"image","data":"AAAA","mimeType":"image/jpeg"},{"type":"text","text":"call %s"}],"isError":false}}\n' "$id" "$id" ;;
    \\    *) printf '{"jsonrpc":"2.0","id":%s,"error":{"code":-32601,"message":"no"}}\n' "$id" ;;
    \\  esac
    \\  if [ -e "$0.die" ]; then rm -f "$0.die"; exit 0; fi
    \\done
    \\
;

test "computer use: calls go to a nanocua stand-in, one handshake per start" {
    if (comptime !std.process.can_spawn or builtin.os.tag == .windows) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "nanocua", .data = stub_script, .flags = .{ .permissions = .fromMode(0o755) } });
    const program = try tmpPath(a, &tmp, "nanocua");
    var child: ChildBackend = .{ .gpa = testing.allocator, .io = io, .program = program };
    defer child.deinit();
    const b = child.backend();

    const args = try json.parseFromSliceLeaky(Value, a, "{\"app\":\"Notes\",\"ref\":2}", .{});
    const r1 = try b.call(b.ptr, a, "click", args);
    try testing.expect(!r1.is_error);
    try testing.expectEqualStrings("image", u.str(r1.content.array.items[0], "type").?);
    try testing.expectEqualStrings("AAAA", u.str(r1.content.array.items[0], "data").?);
    try testing.expectEqualStrings("call 1", computer.replyText(r1));
    const r2 = try b.call(b.ptr, a, "fail", args);
    try testing.expect(r2.is_error);
    try testing.expectEqualStrings("No element [9]", computer.replyText(r2));

    // It exits after the next answer: that call still answers; the one after
    // starts it again with a fresh handshake.
    try tmp.dir.writeFile(io, .{ .sub_path = "nanocua.die", .data = "" });
    const r3 = try b.call(b.ptr, a, "scroll", args);
    try testing.expectEqualStrings("call 3", computer.replyText(r3));
    const r4 = try b.call(b.ptr, a, "scroll", args);
    try testing.expect(!r4.is_error);
    try testing.expectEqualStrings("call 1", computer.replyText(r4));

    const log = try tmp.dir.readFileAlloc(io, "nanocua.log", a, .limited(1 << 20));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, log, "\"method\":\"initialize\""));
    try testing.expectEqual(@as(usize, 2), std.mem.count(u8, log, "\"method\":\"notifications/initialized\""));
    try testing.expectEqual(@as(usize, 4), std.mem.count(u8, log, "\"method\":\"tools/call\""));
    try testing.expect(std.mem.indexOf(u8, log, "\"params\":{\"name\":\"click\",\"arguments\":{\"app\":\"Notes\",\"ref\":2}}") != null);
}

test "computer use: no nanocua, or one that dies at once, is an error that says so" {
    if (comptime !std.process.can_spawn or builtin.os.tag == .windows) return error.SkipZigTest;
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const io = testing.io;
    var none: ChildBackend = .{ .gpa = testing.allocator, .io = io, .program = null };
    defer none.deinit();
    const r = try none.backend().call(&none, a, "list_apps", .{ .object = .empty });
    try testing.expect(r.is_error);
    try testing.expectEqualStrings(missing_message, computer.replyText(r));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(io, .{ .sub_path = "dead", .data = "#!/bin/sh\nexit 3\n", .flags = .{ .permissions = .fromMode(0o755) } });
    var dead: ChildBackend = .{ .gpa = testing.allocator, .io = io, .program = try tmpPath(a, &tmp, "dead") };
    defer dead.deinit();
    const d = try dead.backend().call(&dead, a, "list_apps", .{ .object = .empty });
    try testing.expect(d.is_error);
    try testing.expectEqualStrings(stopped_message, computer.replyText(d));
}

const FakeEngine = struct {
    a: Allocator,
    calls: std.ArrayList([]const u8) = .empty,
    reply: engine_link.Result,

    fn call(ptr: *anyopaque, _: Allocator, method: []const u8, params_json: []const u8) anyerror!engine_link.Result {
        const f: *FakeEngine = @ptrCast(@alignCast(ptr));
        try f.calls.append(f.a, try std.fmt.allocPrint(f.a, "{s} {s}", .{ method, params_json }));
        return f.reply;
    }
    fn subscribe(_: *anyopaque, _: Allocator, _: []const u8, _: []const u8) anyerror!engine_link.Subscribed {
        return .{ .err = "no" };
    }
    const vtable: engine_link.Engine.VTable = .{ .call = call, .subscribe = subscribe };
    fn engine(f: *FakeEngine) engine_link.Engine {
        return .{ .ptr = f, .vtable = &vtable };
    }
};

test "computer use: the gate asks the engine for this chat, and a failure is a no" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var fe: FakeEngine = .{ .a = a, .reply = .{ .ok = try json.parseFromSliceLeaky(Value, a, "{\"allowed\":false,\"message\":\"The user denied this.\"}", .{}) } };
    var g: EngineGate = .{ .engine = fe.engine(), .chat_id = "chat-7" };
    const v = try g.gate().ask(&g, a, .{ .tool = "type_text", .app = "Notes", .whole_screen = false, .text = "milk" });
    try testing.expect(!v.allowed);
    try testing.expectEqualStrings("The user denied this.", v.message);
    try testing.expectEqual(@as(usize, 1), fe.calls.items.len);
    try testing.expectEqualStrings(
        "ComputerUseRequest {\"chatId\":\"chat-7\",\"tool\":\"type_text\",\"app\":\"Notes\",\"wholeScreen\":false,\"text\":\"milk\"}",
        fe.calls.items[0],
    );

    fe.reply = .{ .ok = try json.parseFromSliceLeaky(Value, a, "{\"allowed\":true}", .{}) };
    const yes = try g.gate().ask(&g, a, .{ .tool = "list_apps", .app = null, .whole_screen = true, .text = null });
    try testing.expect(yes.allowed);
    try testing.expectEqualStrings(
        "ComputerUseRequest {\"chatId\":\"chat-7\",\"tool\":\"list_apps\",\"wholeScreen\":true}",
        fe.calls.items[1],
    );

    // An engine error, or a reply without `allowed: true`, is a refusal.
    fe.reply = .{ .err = "ComputerUseRequest: method ComputerUseRequest is not permitted on MCP token" };
    try testing.expectError(error.GateFailed, g.gate().ask(&g, a, .{ .tool = "click", .app = "Notes", .whole_screen = false, .text = null }));
    fe.reply = .{ .ok = try json.parseFromSliceLeaky(Value, a, "{\"allowed\":\"yes\"}", .{}) };
    try testing.expect(!(try g.gate().ask(&g, a, .{ .tool = "click", .app = "Notes", .whole_screen = false, .text = null })).allowed);

    // No chat to ask in: refused without a call.
    var nochat: EngineGate = .{ .engine = fe.engine(), .chat_id = null };
    const n = fe.calls.items.len;
    const r = try nochat.gate().ask(&nochat, a, .{ .tool = "click", .app = "Notes", .whole_screen = false, .text = null });
    try testing.expect(!r.allowed);
    try testing.expectEqualStrings(computer.cant_ask_message, r.message);
    try testing.expectEqual(n, fe.calls.items.len);
}
