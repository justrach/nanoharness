//! MCP over newline-delimited JSON-RPC: initialize, ping, tools/list and
//! tools/call. The hub checks each call against the policy, logs it, and
//! hands it to the backend with a Reply, which the backend completes now
//! or later, on the main thread. Zero `nanoui` dependency.
const std = @import("std");
const tools = @import("tools.zig");
const policy = @import("policy.zig");
const turn_input = @import("turn_input.zig");

pub const protocol_version = "2025-06-18";
pub const version = "0.1.0";
pub const stopped_message = "This call was cancelled when the user stopped Computer Use.";

/// Where replies go: the server's connection `conn`, one line each.
pub const Sink = struct {
    ptr: *anyopaque,
    send: *const fn (ptr: *anyopaque, conn: u64, line: []const u8) void,
};

/// What runs the tools. `call` copies what it needs from `args` before
/// returning; it completes `reply` exactly once, now or later.
pub const Backend = struct {
    ptr: *anyopaque,
    call: *const fn (ptr: *anyopaque, tool: tools.Tool, args: tools.Args, reply: *Reply) void,
    /// A connection went away: what it held can go too.
    closed: ?*const fn (ptr: *anyopaque, conn: u64) void = null,
};

/// The switches, for `nanocua/*` calls (control.zig). `id` lasts only the call.
pub const Control = struct {
    ptr: *anyopaque,
    func: *const fn (ptr: *anyopaque, conn: u64, id: []const u8, method: []const u8, params: ?std.json.Value) void,
};

pub const Content = union(enum) {
    text: []const u8,
    /// Base64 already.
    image: struct { data: []const u8, mime: []const u8 },
};

pub const Callback = struct {
    ptr: *anyopaque,
    func: *const fn (ptr: *anyopaque) void,
};

pub const Hub = struct {
    gpa: std.mem.Allocator,
    sink: Sink,
    backend: Backend,
    policy: policy.Policy = .{},
    // The worker can observe Stop even if the user already pressed Resume.
    stop_generation: std.atomic.Value(u64) = .init(0),
    turn_input_grants: turn_input.Grants = .{},
    log: policy.Log = .{},
    /// Seconds, for the log.
    clock: *const fn () f64,
    /// Something changed for the UI (a call came or finished).
    changed: ?Callback = null,
    /// Calls not yet answered.
    pending: usize = 0,
    /// Null where nothing can answer them (`harness cua mcp`'s own local hub):
    /// agents reach control switches only via the app's socket.
    control: ?Control = null,
    /// Who may act (Policy.actor) where the backend's queue reads it.
    actor_flag: ?*std.atomic.Value(u64) = null,

    pub fn deinit(h: *Hub) void {
        h.turn_input_grants.deinit(h.gpa);
    }

    /// A connection went away: input its work held ends with it, and the
    /// backend drops what it kept for it.
    pub fn closed(h: *Hub, conn: u64) void {
        h.turn_input_grants.close(h.gpa, conn);
        if (h.policy.closed(conn)) {
            h.syncActor();
            h.notify();
        }
        if (h.backend.closed) |f| f(h.backend.ptr, conn);
    }

    /// The input switch, from the panel or `nanocua/off`.
    pub fn setInput(h: *Hub, on: bool) void {
        h.policy.setInput(on);
        h.syncActor();
    }

    pub fn setStopped(h: *Hub, stopped: bool) void {
        h.policy.stopped = stopped;
        if (stopped) {
            _ = h.stop_generation.fetchAdd(1, .release);
            h.turn_input_grants.revoke(h.gpa);
        }
    }

    fn syncActor(h: *Hub) void {
        if (h.actor_flag) |f| f.store(h.policy.actor(), .release);
    }

    /// Handles one line from connection `conn`.
    pub fn handle(h: *Hub, conn: u64, line: []const u8) void {
        h.handleScoped(conn, line, false);
    }

    pub fn handleScoped(h: *Hub, conn: u64, line: []const u8, scoped: bool) void {
        if (std.mem.trim(u8, line, " \t\r\n").len == 0) return;
        var arena: std.heap.ArenaAllocator = .init(h.gpa);
        defer arena.deinit();
        const a = arena.allocator();
        const msg = std.json.parseFromSliceLeaky(std.json.Value, a, line, .{}) catch
            return h.sendError(conn, "null", -32700, "Parse error");
        if (msg != .object) return h.sendError(conn, "null", -32600, "Invalid request");
        const id_v = msg.object.get("id");
        const method_v = msg.object.get("method") orelse return; // a response: nothing asked
        if (method_v != .string) return h.sendError(conn, "null", -32600, "Invalid request");
        // Notifications (initialized, cancelled) need no answer.
        const id_val = id_v orelse return;
        const id = std.json.Stringify.valueAlloc(a, id_val, .{}) catch return;
        const method = method_v.string;
        const params = msg.object.get("params");
        if (std.mem.eql(u8, method, "initialize")) {
            h.sendResult(conn, id, initResult(a, params) catch return);
        } else if (std.mem.eql(u8, method, "ping")) {
            h.sendResult(conn, id, "{}");
        } else if (std.mem.eql(u8, method, "tools/list")) {
            var aw: std.Io.Writer.Allocating = .init(a);
            tools.writeList(&aw.writer) catch return;
            h.sendResult(conn, id, aw.written());
        } else if (std.mem.eql(u8, method, "tools/call")) {
            h.call(conn, id, params, scoped);
        } else if (std.mem.startsWith(u8, method, "nanocua/") and h.control != null) {
            h.control.?.func(h.control.?.ptr, conn, id, method, params);
        } else {
            h.sendError(conn, id, -32601, "Method not found");
        }
    }

    fn call(h: *Hub, conn: u64, id: []const u8, params: ?std.json.Value, scoped: bool) void {
        const p = tools.Args.of(params);
        const name = p.string("name") orelse return h.sendError(conn, id, -32602, "tools/call needs a name");
        const tool = tools.Tool.parse(name) orelse return h.sendError(conn, id, -32602, "Unknown tool");
        const args_v: ?std.json.Value = if (p.obj) |o| o.get("arguments") else null;
        var sum_buf: [256]u8 = undefined;
        const sum = summarize(&sum_buf, args_v);
        const seq = h.log.add(tool, sum, h.clock());
        const reply = h.gpa.create(Reply) catch return;
        reply.* = .{
            .hub = h,
            .conn = conn,
            .seq = seq,
            .generation = h.stop_generation.load(.monotonic),
            .id = h.gpa.dupe(u8, id) catch {
                h.gpa.destroy(reply);
                return;
            },
        };
        h.pending += 1;
        h.notify();
        const whole_screen = tools.Args.of(args_v).boolean("whole_screen") orelse false;
        if (h.inputDenial(reply, tool, whole_screen, scoped)) |why| return reply.finish(&.{.{ .text = why }}, true, .denied);
        h.backend.call(h.backend.ptr, tool, tools.Args.of(args_v), reply);
    }

    fn inputDenial(h: *Hub, reply: *Reply, tool: tools.Tool, whole_screen: bool, scoped: bool) ?[]const u8 {
        var effective = h.policy;
        if (scoped) {
            effective.allow_input = true;
            effective.input_holder = null;
        }
        if (effective.denial(tool, whole_screen, reply.conn)) |why| return why;
        if (!scoped) {
            h.policy.admit(tool, reply.conn);
            h.syncActor();
        } else if (tool.kind() == .act) {
            reply.turn_input_token = h.turn_input_grants.claim(h.gpa, reply.conn) orelse
                return "Input for this turn is off. Ask the user to allow input for the next Graff turn in Harness.";
            h.notify();
        }
        return null;
    }

    fn notify(h: *Hub) void {
        if (h.changed) |c| c.func(c.ptr);
    }

    pub fn sendResult(h: *Hub, conn: u64, id: []const u8, result: []const u8) void {
        var aw: std.Io.Writer.Allocating = .init(h.gpa);
        defer aw.deinit();
        aw.writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{s}}}", .{ id, result }) catch return;
        h.sink.send(h.sink.ptr, conn, aw.written());
    }

    pub fn sendError(h: *Hub, conn: u64, id: []const u8, code: i32, message: []const u8) void {
        var aw: std.Io.Writer.Allocating = .init(h.gpa);
        defer aw.deinit();
        aw.writer.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"error\":{{\"code\":{d},\"message\":", .{ id, code }) catch return;
        std.json.Stringify.encodeJsonString(message, .{}, &aw.writer) catch return;
        aw.writer.writeAll("}}") catch return;
        h.sink.send(h.sink.ptr, conn, aw.written());
    }
};

/// An unanswered tools/call; frees itself once finished.
pub const Reply = struct {
    hub: *Hub,
    conn: u64,
    seq: u64,
    generation: u64,
    id: []u8,
    turn_input_token: ?*turn_input.Token = null,

    pub fn cancelledByStop(r: *const Reply) bool {
        return r.generation != r.hub.stop_generation.load(.acquire);
    }

    pub fn inputExpired(r: *const Reply) bool {
        const token = r.turn_input_token orelse return false;
        return !token.live.load(.acquire);
    }

    pub fn text(r: *Reply, s: []const u8) void {
        r.finish(&.{.{ .text = s }}, false, .ok);
    }

    /// A failure the model should read (no permission, no such element).
    pub fn fail(r: *Reply, s: []const u8) void {
        r.finish(&.{.{ .text = s }}, true, .failed);
    }

    pub fn failf(r: *Reply, comptime fmt: []const u8, args: anytype) void {
        var buf: [512]u8 = undefined;
        r.fail(std.fmt.bufPrint(&buf, fmt, args) catch fmt);
    }

    pub fn textf(r: *Reply, comptime fmt: []const u8, args: anytype) void {
        var buf: [512]u8 = undefined;
        r.text(std.fmt.bufPrint(&buf, fmt, args) catch fmt);
    }

    pub fn finish(r: *Reply, result: []const Content, is_error: bool, status: policy.Status) void {
        const h = r.hub;
        defer {
            if (r.turn_input_token) |token| token.release(h.gpa);
            h.pending -= 1;
            h.gpa.free(r.id);
            h.gpa.destroy(r);
            h.notify();
        }
        // Stop can also arrive between a platform read and delivery on the
        // main thread. Discard the old result before logging or encoding it.
        const cancelled = r.cancelledByStop();
        const content: []const Content = if (cancelled) &.{.{ .text = stopped_message }} else result;
        var detail: []const u8 = "";
        for (content) |c| if (c == .text) {
            detail = c.text;
            break;
        } else {
            detail = "image";
        };
        h.log.finish(r.seq, if (cancelled) .denied else status, detail, h.clock());
        var aw: std.Io.Writer.Allocating = .init(h.gpa);
        defer aw.deinit();
        writeResult(&aw.writer, r.id, content, cancelled or is_error) catch return;
        h.sink.send(h.sink.ptr, r.conn, aw.written());
    }
};

/// One tools/call result as a JSON-RPC line, without a Reply.
pub fn writeResult(w: *std.Io.Writer, id: []const u8, content: []const Content, is_error: bool) !void {
    try w.print("{{\"jsonrpc\":\"2.0\",\"id\":{s},\"result\":{{\"content\":[", .{id});
    for (content, 0..) |c, i| {
        if (i > 0) try w.writeByte(',');
        switch (c) {
            .text => |t| {
                try w.writeAll("{\"type\":\"text\",\"text\":");
                try std.json.Stringify.encodeJsonString(t, .{}, w);
                try w.writeByte('}');
            },
            .image => |img| try w.print("{{\"type\":\"image\",\"data\":\"{s}\",\"mimeType\":\"{s}\"}}", .{ img.data, img.mime }),
        }
    }
    try w.print("],\"isError\":{}}}}}", .{is_error});
}

fn initResult(a: std.mem.Allocator, params: ?std.json.Value) ![]const u8 {
    // Answer in the client's version when it asks for one we know.
    const known = [_][]const u8{ "2024-11-05", "2025-03-26", "2025-06-18" };
    var ver: []const u8 = protocol_version;
    if (tools.Args.of(params).string("protocolVersion")) |v| for (known) |k| {
        if (std.mem.eql(u8, v, k)) ver = k;
    };
    var aw: std.Io.Writer.Allocating = .init(a);
    try aw.writer.print("{{\"protocolVersion\":\"{s}\",\"capabilities\":{{\"tools\":{{\"listChanged\":false}}}},\"serverInfo\":{{\"name\":\"nanocua\",\"version\":\"{s}\"}},\"instructions\":", .{ ver, version });
    try std.json.Stringify.encodeJsonString(instructions, .{}, &aw.writer);
    try aw.writer.writeByte('}');
    return aw.written();
}

pub const instructions =
    \\Harness Computer Use lets you use apps on this computer, within what its user allows in Harness.
    \\Use it for another app's real UI; to show or test your own work, prefer the project's own commands.
    \\You work inside one app in the background: the user's pointer and keyboard stay theirs. Look first:
    \\get_ui_tree gives exact elements with refs and makes that app the one you act in; act on refs (click,
    \\type_text, set_value). Use screenshot when the tree is not enough. Coordinates are screen points from
    \\the top-left. If a call says Computer Use is stopped, or input or the whole screen is off, tell the user
    \\once and carry on without it; do not retry in a loop, and permissions are the user's to give.
;

/// The arguments as one short line for the log.
fn summarize(buf: []u8, args: ?std.json.Value) []const u8 {
    const v = args orelse return "";
    var w: std.Io.Writer = .fixed(buf);
    std.json.Stringify.value(v, .{}, &w) catch {};
    const s = w.buffered();
    if (std.mem.eql(u8, s, "{}")) return "";
    return s;
}
