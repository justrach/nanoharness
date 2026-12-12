//! One synthetic clangd document per session. Public offsets are UTF-8 bytes.
const std = @import("std");
const testing = std.testing;

const Connection = struct {
    child: std.process.Child,
    buffer: [4096]u8 = undefined,
    output: std.Io.File.Reader = undefined,
    version: i32 = 0,
    uri: []const u8,
    last: Analysis = .{},
};

/// Move-only: the app parks one connection between jobs. Its reader points
/// into the same heap allocation, even when ownership moves to the worker.
pub const Session = struct {
    conn: ?*Connection = null,
    expires: f64 = 0,

    pub fn pid(self: *const Session) ?std.process.Child.Id {
        return if (self.conn) |conn| conn.child.id else null;
    }

    pub fn close(self: *Session, io: std.Io) void {
        const conn = self.conn orelse return;
        self.* = .{};
        @import("worker_process.zig").kill(io, &conn.child);
        std.heap.page_allocator.destroy(conn);
    }

    pub fn run(self: *Session, io: std.Io, gpa: std.mem.Allocator, path: []const u8, text: []const u8, caret: ?usize, analysis: ?*Analysis) !?usize {
        errdefer self.close(io);
        return query(self, io, gpa, path, text, caret, analysis);
    }
};

pub const Analysis = struct {
    count: usize = 0,
    first: ?usize = null,
    diagnostic: [512]u8 = undefined,
    diagnostic_len: usize = 0,
    detail: [2048]u8 = undefined,
    detail_len: usize = 0,

    pub fn message(self: *const Analysis) []const u8 {
        return self.diagnostic[0..self.diagnostic_len];
    }

    pub fn hover(self: *const Analysis) []const u8 {
        return self.detail[0..self.detail_len];
    }
};

fn copyText(dest: []u8, src: []const u8) usize {
    var n = @min(dest.len, src.len);
    while (n > 0 and n < src.len and src[n] & 0xc0 == 0x80) n -= 1;
    @memcpy(dest[0..n], src[0..n]);
    return n;
}

/// A null caret requests diagnostics only. Returned text is owned by the value.
pub fn analyze(io: std.Io, gpa: std.mem.Allocator, path: []const u8, text: []const u8, caret: ?usize) !Analysis {
    var analysis: Analysis = .{};
    var session: Session = .{};
    defer session.close(io);
    _ = try session.run(io, gpa, path, text, caret, &analysis);
    return analysis;
}

pub fn definition(io: std.Io, gpa: std.mem.Allocator, path: []const u8, text: []const u8, caret: usize) !?usize {
    var session: Session = .{};
    defer session.close(io);
    return session.run(io, gpa, path, text, caret, null);
}

fn query(session: *Session, io: std.Io, gpa: std.mem.Allocator, path: []const u8, text: []const u8, caret: ?usize, analysis: ?*Analysis) !?usize {
    if (comptime @import("builtin").os.tag != .macos) return error.UnsupportedPlatform;
    if (text.len > 1024 * 1024) return error.DocumentTooLarge;
    const uri = try virtualUri(path);
    const pos = if (caret) |byte| try position(text, byte) else null;
    const Race = std.Io.Select(union(enum) { result: anyerror!?usize, timeout: std.Io.Cancelable!void });
    var events: [2]Race.Union = undefined;
    var race = Race.init(io, &events);
    defer race.cancelDiscard();
    try race.concurrent(.timeout, std.Io.sleep, .{ io, .fromSeconds(5), .awake });
    try race.concurrent(.result, lookup, .{ session, io, gpa, uri, text, pos, analysis });
    return switch (try race.await()) {
        .result => |result| result,
        .timeout => error.Timeout,
    };
}

const Position = struct { line: usize, character: usize };

pub fn supported(path: []const u8) bool {
    if (@import("builtin").os.tag != .macos) return false;
    _ = virtualUri(path) catch return false;
    return true;
}

// No project configuration, index, inherited shell environment or checkout path.
fn connect(io: std.Io, a: std.mem.Allocator, uri: []const u8) !*Connection {
    const conn = try std.heap.page_allocator.create(Connection);
    errdefer std.heap.page_allocator.destroy(conn);
    var env = std.process.Environ.Map.init(a);
    try env.put("PATH", "/usr/bin:/bin");
    conn.* = .{ .uri = uri, .child = try std.process.spawn(io, .{
        .argv = &.{ "/usr/bin/clangd", "--enable-config=0", "--background-index=0", "--pch-storage=memory", "--sync", "--log=error" },
        .environ_map = &env,
        .cwd = .{ .path = "/" },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .ignore,
    }) };
    errdefer @import("worker_process.zig").kill(io, &conn.child);
    const input = conn.child.stdin.?;
    conn.output = conn.child.stdout.?.readerStreaming(io, &conn.buffer);
    try send(a, io, input, .{ .jsonrpc = "2.0", .id = 1, .method = "initialize", .params = .{ .processId = null, .rootUri = null, .capabilities = .{ .textDocument = .{ .hover = .{ .contentFormat = .{"plaintext"} } } } } });
    _ = try response(a, &conn.output.interface, 1, null);
    try send(a, io, input, .{ .jsonrpc = "2.0", .method = "initialized", .params = .{} });
    return conn;
}

fn lookup(session: *Session, io: std.Io, gpa: std.mem.Allocator, uri: []const u8, text: []const u8, pos: ?Position, analysis: ?*Analysis) anyerror!?usize {
    var arena = std.heap.ArenaAllocator.init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    if (session.conn) |old| {
        if (!std.mem.eql(u8, old.uri, uri) or old.version == std.math.maxInt(i32)) session.close(io);
    }
    if (session.conn == null) session.conn = try connect(io, a, uri);
    const conn = session.conn.?;
    const input = conn.child.stdin.?;
    conn.version += 1;
    if (conn.version == 1) {
        const language: []const u8 = if (std.mem.endsWith(u8, uri, ".c")) "c" else "cpp";
        try send(a, io, input, .{ .jsonrpc = "2.0", .method = "textDocument/didOpen", .params = .{
            .textDocument = .{ .uri = uri, .languageId = language, .version = 1, .text = text },
        } });
    } else {
        try send(a, io, input, .{ .jsonrpc = "2.0", .method = "textDocument/didChange", .params = .{
            .textDocument = .{ .uri = uri, .version = conn.version },
            .contentChanges = .{.{ .text = text }},
        } });
    }
    // --sync publishes changes before the next response. A cheap hover at
    // the document start is the barrier when no symbol was requested.
    const id = @as(i64, conn.version) + 1;
    const method: []const u8 = if (analysis != null) "textDocument/hover" else "textDocument/definition";
    try send(a, io, input, .{ .jsonrpc = "2.0", .id = id, .method = method, .params = .{
        .textDocument = .{ .uri = uri },
        .position = pos orelse Position{ .line = 0, .character = 0 },
    } });
    var diagnostics = Diagnostics{ .uri = uri, .version = conn.version };
    const result = try response(a, &conn.output.interface, id, &diagnostics);
    // clangd omits unchanged diagnostics. An explicit empty list clears them.
    if (diagnostics.published) {
        conn.last = .{};
        try diagnostics.collect(text, &conn.last);
    }
    const out = analysis orelse return resultOffset(text, uri, result);
    out.* = conn.last;
    if (pos != null and result == .object) {
        const contents = result.object.get("contents") orelse return error.BadFrame;
        const value = if (contents == .object) contents.object.get("value") orelse return error.BadFrame else contents;
        if (value == .string) out.detail_len = copyText(&out.detail, value.string);
    }
    return null;
}

fn send(a: std.mem.Allocator, io: std.Io, input: std.Io.File, message: anytype) !void {
    const json = try std.json.Stringify.valueAlloc(a, message, .{});
    var header: [64]u8 = undefined;
    try input.writeStreamingAll(io, try std.fmt.bufPrint(&header, "Content-Length: {d}\r\n\r\n", .{json.len}));
    try input.writeStreamingAll(io, json);
}

const Diagnostics = struct {
    uri: []const u8,
    items: []const std.json.Value = &.{},
    version: i32,
    published: bool = false,

    fn notify(self: *Diagnostics, msg: std.json.Value) !void {
        const method = msg.object.get("method") orelse return;
        if (method != .string or !std.mem.eql(u8, method.string, "textDocument/publishDiagnostics")) return;
        const params = msg.object.get("params") orelse return error.BadFrame;
        if (params != .object) return error.BadFrame;
        const uri = params.object.get("uri") orelse return;
        if (uri != .string or !std.mem.eql(u8, self.uri, uri.string)) return;
        const list = params.object.get("diagnostics") orelse return error.BadFrame;
        if (list != .array) return error.BadFrame;
        if (params.object.get("version")) |v| if (v != .integer or v.integer != self.version) return;
        self.published = true;
        self.items = list.array.items;
    }

    fn collect(self: Diagnostics, text: []const u8, out: *Analysis) !void {
        out.count = self.items.len;
        if (self.items.len == 0) return;
        const item = self.items[0];
        if (item != .object) return error.BadFrame;
        const message = item.object.get("message") orelse return error.BadFrame;
        const span = item.object.get("range") orelse return error.BadFrame;
        if (message != .string or span != .object) return error.BadFrame;
        out.diagnostic_len = copyText(&out.diagnostic, message.string);
        out.first = locationByte(text, span.object.get("start") orelse return error.BadFrame);
    }
};

fn response(a: std.mem.Allocator, reader: *std.Io.Reader, id: i64, diagnostics: ?*Diagnostics) !std.json.Value {
    var remaining: usize = 1024 * 1024;
    // Diagnostics may arrive between a request and its response.
    for (0..32) |_| {
        var length: ?usize = null;
        for (0..16) |_| {
            const line = try reader.takeDelimiter('\n') orelse return error.ServerExited;
            if (std.mem.eql(u8, line, "\r")) break;
            const key = "Content-Length:";
            if (std.ascii.startsWithIgnoreCase(line, key)) {
                if (length != null) return error.BadFrame;
                length = try std.fmt.parseInt(usize, std.mem.trim(u8, line[key.len..], " \t\r"), 10);
            }
        } else return error.BadFrame;
        const n = length orelse return error.BadFrame;
        if (n == 0 or n > remaining) return error.BadFrame;
        remaining -= n;
        const body = try a.alloc(u8, n);
        try reader.readSliceAll(body);
        const msg = try std.json.parseFromSliceLeaky(std.json.Value, a, body, .{});
        if (msg != .object) return error.BadFrame;
        const got = msg.object.get("id") orelse {
            if (diagnostics) |sink| try sink.notify(msg);
            continue;
        };
        if (got != .integer or got.integer != id) return error.BadFrame;
        return msg.object.get("result") orelse error.ServerRejected;
    }
    return error.BadFrame;
}

fn position(text: []const u8, caret: usize) !Position {
    if (caret > text.len) return error.InvalidPosition;
    const prefix = text[0..caret];
    const start = if (std.mem.lastIndexOfScalar(u8, prefix, '\n')) |i| i + 1 else 0;
    if (!std.unicode.utf8ValidateSlice(prefix[start..])) return error.InvalidPosition;
    const col = std.unicode.calcUtf16LeLen(prefix[start..]) catch return error.InvalidPosition;
    return .{ .line = std.mem.count(u8, prefix, "\n"), .character = col };
}

fn offset(text: []const u8, pos: Position) !usize {
    var lines = std.mem.splitScalar(u8, text, '\n');
    for (0..pos.line) |_| _ = lines.next() orelse return error.InvalidPosition;
    const start = text.len - lines.rest().len;
    const line = lines.next() orelse return error.InvalidPosition;
    const view = std.unicode.Utf8View.init(line) catch return error.InvalidPosition;
    var it = view.iterator();
    var col: usize = 0;
    while (col < pos.character) {
        const cp = it.nextCodepoint() orelse return error.InvalidPosition;
        col += if (cp > 0xffff) @as(usize, 2) else 1;
    }
    if (col != pos.character) return error.InvalidPosition;
    return start + it.i;
}

fn virtualUri(path: []const u8) ![]const u8 {
    const ext = std.fs.path.extension(path);
    if (std.mem.eql(u8, ext, ".c")) return "file:///codegraff-buffer.c";
    for ([_][]const u8{ ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".hxx", ".h" }) |suffix| {
        if (std.mem.eql(u8, ext, suffix)) return "file:///codegraff-buffer.cpp";
    }
    return error.UnsupportedLanguage;
}

fn resultOffset(text: []const u8, uri: []const u8, result: std.json.Value) !?usize {
    const locations = if (result == .array) result.array.items else &[_]std.json.Value{result};
    // Only convert the first matching range: each conversion may walk the file.
    for (locations) |item| {
        if (item != .object) continue;
        const target = item.object.get("uri") orelse continue;
        if (target != .string or !std.mem.eql(u8, uri, target.string)) continue;
        const span = item.object.get("range") orelse return null;
        if (span != .object) return null;
        const start = locationByte(text, span.object.get("start") orelse return null) orelse return null;
        const end = locationByte(text, span.object.get("end") orelse return null) orelse return null;
        return if (end >= start) start else null;
    }
    return null;
}

fn locationByte(text: []const u8, value: std.json.Value) ?usize {
    if (value != .object) return null;
    const line = value.object.get("line") orelse return null;
    const col = value.object.get("character") orelse return null;
    if (line != .integer or col != .integer or line.integer < 0 or col.integer < 0) return null;
    return offset(text, .{ .line = @intCast(line.integer), .character = @intCast(col.integer) }) catch null;
}

test "editor LSP converts byte offsets and zero-based UTF-16 positions" {
    const text = "a\né😀x\n";
    for ([_]struct { byte: usize, line: usize, col: usize }{
        .{ .byte = 0, .line = 0, .col = 0 },
        .{ .byte = 1, .line = 0, .col = 1 },
        .{ .byte = 4, .line = 1, .col = 1 },
        .{ .byte = 8, .line = 1, .col = 3 },
        .{ .byte = text.len, .line = 2, .col = 0 },
    }) |case| {
        const pos = Position{ .line = case.line, .character = case.col };
        try testing.expectEqual(pos, try position(text, case.byte));
        try testing.expectEqual(case.byte, try offset(text, pos));
    }
}

test "editor LSP rejects invalid caret and target positions" {
    try testing.expectError(error.InvalidPosition, position("é", 1));
    try testing.expectError(error.InvalidPosition, position("é", 3));
    try testing.expectError(error.InvalidPosition, offset("😀", .{ .line = 0, .character = 1 }));
    try testing.expectError(error.InvalidPosition, offset("x", .{ .line = 1, .character = 0 }));
}

test "editor LSP virtual documents depend only on source language" {
    const c = try virtualUri("private/secret.c");
    try testing.expectEqualStrings(c, try virtualUri("other.c"));
    try testing.expect(std.mem.endsWith(u8, c, ".c"));
    const cpp = try virtualUri("src/sample.cpp");
    try testing.expectEqualStrings(cpp, try virtualUri("other.cpp"));
    try testing.expect(!std.mem.eql(u8, c, cpp));
    try testing.expectError(error.UnsupportedLanguage, virtualUri("src/sample.c.txt"));
}

fn expectResult(expected: ?usize, json: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    try testing.expectEqual(expected, try resultOffset("😀foo", "file:///buffer.c", parsed.value));
}

const range =
    \\"range":{"start":{"line":0,"character":2},"end":{"line":0,"character":5}}
;

test "editor LSP reads the start of a local definition" {
    const local = "{\"uri\":\"file:///buffer.c\"," ++ range ++ "}";
    try expectResult(4, local);
    try expectResult(4, "[" ++ local ++ "]");
}

test "editor LSP ignores foreign and unusable results" {
    try expectResult(null, "[{\"uri\":\"file:///elsewhere/buffer.c\"," ++ range ++ "}]");
    try expectResult(null, "{\"uri\":\"file:///buffer.c\",\"range\":{}}");
    try expectResult(null, "{\"uri\":\"file:///buffer.c\",\"range\":{\"start\":{\"line\":0,\"character\":2}}}");
    try expectResult(null, "{\"uri\":\"file:///buffer.c\",\"range\":{\"start\":{\"line\":0,\"character\":2},\"end\":{\"line\":0,\"character\":0}}}");
    try expectResult(null, "[]");
    try expectResult(null, "null");
}

test "editor LSP system clangd finds an unsaved C definition" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    const prefix = "/*😀*/ static int ";
    const before_call = prefix ++ "f(void) { return 7; }\nint main(void) { /*😀*/ return ";
    const text = before_call ++ "f(); }\n";
    try testing.expectEqual(@as(?usize, prefix.len), try definition(testing.io, testing.allocator, "synthetic/unsaved.c", text, before_call.len));
}

test "editor LSP system clangd reports and clears unsaved C diagnostics" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    const path = "synthetic/unsaved.c";
    const prefix = "int main(void) {\n  /*😀*/ return ";
    const broken = try analyze(testing.io, testing.allocator, path, prefix ++ "missing_total;\n}\n", null);
    try testing.expectEqual(1, broken.count);
    try testing.expectEqual(@as(?usize, prefix.len), broken.first);
    try testing.expect(std.mem.indexOf(u8, broken.message(), "missing_total") != null);
    try testing.expectEqualStrings("", broken.hover());

    const fixed = try analyze(testing.io, testing.allocator, path, prefix ++ "0;\n}\n", null);
    try testing.expectEqual(0, fixed.count);
    try testing.expectEqual(null, fixed.first);
    try testing.expectEqualStrings("", fixed.message());
    try testing.expectEqualStrings("", fixed.hover());
}

test "editor LSP system clangd returns hover alongside diagnostics" {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    std.Io.Dir.accessAbsolute(testing.io, "/usr/bin/clangd", .{ .execute = true }) catch return error.SkipZigTest;
    const call = "long rate(void) { return 7; }\nint main(void) { /*😀😀😀*/ return ";
    const problem = call ++ "rate(); }\nint other(void) { return ";
    const result = try analyze(testing.io, testing.allocator, "synthetic/unsaved.c", problem ++ "missing_value; }\n", call.len + 1);
    try testing.expect(std.mem.indexOf(u8, result.hover(), "rate") != null);
    try testing.expect(std.mem.indexOf(u8, result.hover(), "long") != null);
    try testing.expectEqual(1, result.count);
    try testing.expectEqual(@as(?usize, problem.len), result.first);
    try testing.expect(std.mem.indexOf(u8, result.message(), "missing_value") != null);
}
