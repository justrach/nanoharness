//! `propose_mcp_server`: an agent proposes an MCP server and a person
//! decides (docs/test-plans/mcp-propose-tool.md). The tool only builds the
//! engine request and words the engine's answer; the engine reads the text,
//! asks the person and writes. These run `protocol/desktop/mcp-propose.json`
//! against the tool over the scripted `World` engine. Synthetic values only.
const std = @import("std");
const json = std.json;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const mcp = @import("../mcp_server.zig");
const tools = @import("tools.zig");
const link = @import("engine_link.zig");
const u = @import("util.zig");
const unit = @import("unit_tests.zig");
const Value = json.Value;

const tool = "propose_mcp_server";

fn vectors(a: Allocator) !Value {
    const protocol_dir = @import("parity_options").protocol_dir;
    const path = try std.fs.path.join(a, &.{ protocol_dir, "mcp-propose.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 20));
    return json.parseFromSliceLeaky(Value, a, text, .{});
}

fn catalogEntry(a: Allocator) !?Value {
    const all = try json.parseFromSliceLeaky(Value, a, tools.catalog_json, .{});
    for (all.array.items) |t| {
        if (std.mem.eql(u8, u.str(t, "name") orelse "", tool)) return t;
    }
    return null;
}

/// The params of every `ProposeMcpServer` the engine was sent.
fn proposals(f: *unit.WorldFixture) ![]const Value {
    const a = f.arena.allocator();
    var out: std.ArrayList(Value) = .empty;
    for (f.world.writes.items) |w| {
        if (!std.mem.eql(u8, w[0], "ProposeMcpServer")) continue;
        try out.append(a, try json.parseFromSliceLeaky(Value, a, w[1], .{}));
    }
    return out.items;
}

fn expectSameJson(a: Allocator, want: Value, got: Value) !void {
    try testing.expectEqualStrings(try u.stringify(a, want), try u.stringify(a, got));
}

/// The vector's params with `$CHAT` and `$ID` filled in.
fn expectedParams(a: Allocator, want: Value, chat: []const u8, id: []const u8) !Value {
    var o = u.obj(a);
    var it = want.object.iterator();
    while (it.next()) |kv| {
        const v = kv.value_ptr.*;
        const filled: Value = if (v == .string and std.mem.eql(u8, v.string, "$CHAT"))
            u.s(chat)
        else if (v == .string and std.mem.eql(u8, v.string, "$ID"))
            u.s(id)
        else
            v;
        try o.put(kv.key_ptr.*, filled);
    }
    return o.value();
}

test "mcp propose: the catalog offers propose_mcp_server to a chat with its schema and what it does" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const entry = (try catalogEntry(a)) orelse return error.ToolNotInCatalog;
    try testing.expect(tools.Tools.has(tool));
    // Not read-only: it can end in a write, so no annotations.
    try testing.expectEqual(@as(usize, 3), entry.object.count());
    const schema = u.get(entry, "inputSchema").?;
    try testing.expectEqualStrings("object", u.str(schema, "type").?);
    try testing.expect(u.boolean(schema, "additionalProperties").? == false);
    const required = u.array(schema, "required").?;
    try testing.expectEqual(@as(usize, 1), required.len);
    try testing.expectEqualStrings("text", required[0].string);
    const props = u.get(schema, "properties").?;
    try testing.expectEqual(@as(usize, 4), props.object.count());
    const text = u.get(props, "text").?;
    try testing.expectEqualStrings("string", u.str(text, "type").?);
    try testing.expectEqual(@as(i64, 1), u.get(text, "minLength").?.integer);
    try testing.expectEqual(@as(i64, 65536), u.get(text, "maxLength").?.integer);
    const name = u.get(props, "name").?;
    try testing.expectEqualStrings("string", u.str(name, "type").?);
    try testing.expectEqual(@as(i64, 64), u.get(name, "maxLength").?.integer);
    const scope = u.get(props, "scope").?;
    const scopes = u.array(scope, "enum").?;
    try testing.expectEqual(@as(usize, 2), scopes.len);
    try testing.expectEqualStrings("project", scopes[0].string);
    try testing.expectEqualStrings("user", scopes[1].string);
    const v = try vectors(a);
    const reason = u.get(props, "reason").?;
    try testing.expectEqualStrings("string", u.str(reason, "type").?);
    try testing.expectEqual(u.get(v, "reasonMaxChars").?.integer, u.get(reason, "maxLength").?.integer);
    // Every property says what it is.
    var it = props.object.iterator();
    while (it.next()) |kv| {
        const said: []const u8 = u.str(kv.value_ptr.*, "description") orelse "";
        try testing.expect(said.len > 10);
    }
    // What the agent must know before calling it.
    const description = u.str(entry, "description").?;
    for ([_][]const u8{ "asks the person", "Only the person", "next step", "never adds" }) |phrase| {
        if (std.mem.indexOf(u8, description, phrase) == null) {
            std.debug.print("the description lacks \"{s}\": {s}\n", .{ phrase, description });
            return error.TestUnexpectedResult;
        }
    }

    // From a terminal (no chat to ask in) it isn't offered.
    const f = try unit.WorldFixture.create(.{});
    defer f.destroy();
    const fa = f.arena.allocator();
    const listed = u.array(u.get(try json.parseFromSliceLeaky(Value, fa, try mcp.handleRequest(&f.t, fa, u.i(1), "tools/list", .null), .{}), "result").?, "tools").?;
    for (listed) |t| try testing.expect(!std.mem.eql(u8, u.str(t, "name").?, tool));
}

test "mcp propose: the tool sends the engine exactly the vector's request, for its own chat, with a fresh id" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1" });
    defer f.destroy();
    const a = f.arena.allocator();
    f.world.propose_reply = "{\"outcome\":\"declined\"}";
    const v = try vectors(a);
    for (u.array(v, "requests").?) |case| {
        const before = (try proposals(f)).len;
        _ = try unit.ok(try f.call(tool, try u.stringify(a, u.get(case, "args").?)));
        const sent = try proposals(f);
        try testing.expectEqual(before + 1, sent.len);
        const got = sent[sent.len - 1];
        const id = u.str(got, "id") orelse return error.NoCallId;
        try testing.expect(id.len > 0);
        try expectSameJson(a, try expectedParams(a, u.get(case, "params").?, "chat-alpha-1", id), got);
    }
    // Each call is its own: the engine joins a resent id to the open one.
    const sent = try proposals(f);
    try testing.expect(!std.mem.eql(u8, u.str(sent[0], "id").?, u.str(sent[1], "id").?));
}

test "mcp propose: the destination, the folder and the wait are never the caller's" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1" });
    defer f.destroy();
    f.world.propose_reply = "{\"outcome\":\"declined\"}";
    for ([_][]const u8{
        "{\"text\":\"https://mcp.example.test/sse\",\"chat\":\"chat-beta-2\"}",
        "{\"text\":\"https://mcp.example.test/sse\",\"chatId\":\"chat-beta-2\"}",
        "{\"text\":\"https://mcp.example.test/sse\",\"cwd\":\"/synthetic/elsewhere\"}",
        "{\"text\":\"https://mcp.example.test/sse\",\"previewId\":\"p-1\"}",
        "{\"text\":\"https://mcp.example.test/sse\",\"waitMs\":1}",
        "{\"text\":\"https://mcp.example.test/sse\",\"targetDeviceId\":\"dev-other\"}",
        "{\"text\":\"https://mcp.example.test/sse\",\"scope\":\"everywhere\"}",
        "{\"name\":\"example\"}",
    }) |args| {
        switch (try f.call(tool, args)) {
            .ok => {
                std.debug.print("accepted: {s}\n", .{args});
                return error.TestExpectedError;
            },
            .err => {},
        }
    }
    try testing.expectEqual(@as(usize, 0), (try proposals(f)).len);

    // With no chat there is nobody to ask.
    const t = try unit.WorldFixture.create(.{});
    defer t.destroy();
    try unit.expectErr(try t.call(tool, "{\"text\":\"https://mcp.example.test/sse\"}"), "propose_mcp_server needs a chat context: this server is not running inside a chat");
    try testing.expectEqual(@as(usize, 0), (try proposals(t)).len);
}

test "mcp propose: each engine answer becomes the vector's tool result, and no secret is in any" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1" });
    defer f.destroy();
    const a = f.arena.allocator();
    const v = try vectors(a);
    const args = "{\"text\":\"ACME_TOKEN=synthetic-env-secret npx -y @acme/notes-mcp --api-key synthetic-arg-secret\",\"reason\":\"To keep synthetic notes.\"}";
    for (u.array(v, "replies").?) |case| {
        const name = u.str(case, "name").?;
        f.world.propose_reply = try u.stringify(a, u.get(case, "reply").?);
        const want = u.str(case, "toolText").?;
        const is_error = u.boolean(case, "isError").?;
        // Through the MCP server, as the agent sees it.
        const raw = try mcp.handleRequest(&f.t, a, u.i(7), "tools/call", try json.parseFromSliceLeaky(Value, a, try std.fmt.allocPrint(a, "{{\"name\":\"{s}\",\"arguments\":{s}}}", .{ tool, args }), .{}));
        const result = u.get(try json.parseFromSliceLeaky(Value, a, raw, .{}), "result") orelse {
            std.debug.print("{s}: not a tool result: {s}\n", .{ name, raw });
            return error.TestUnexpectedResult;
        };
        const content = u.array(result, "content").?;
        try testing.expectEqual(@as(usize, 1), content.len);
        const text = u.str(content[0], "text").?;
        if (!std.mem.eql(u8, want, text) or u.boolean(result, "isError").? != is_error) {
            std.debug.print("{s}:\n  want ({}) {s}\n  got  ({}) {s}\n", .{ name, is_error, want, u.boolean(result, "isError").?, text });
            return error.TestUnexpectedResult;
        }
        for ([_][]const u8{ "synthetic-env-secret", "synthetic-arg-secret" }) |secret| {
            try testing.expect(std.mem.indexOf(u8, raw, secret) == null);
        }
    }
}

test "mcp propose: an engine error is the tool's error, and the call outlasts the engine's wait for the person" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1" });
    defer f.destroy();
    const a = f.arena.allocator();
    const v = try vectors(a);
    const wait = u.get(v, "waitMs").?.integer;
    // The link would give up on the call while the person is still reading.
    try testing.expect(link.callTimeoutMs("ProposeMcpServer") >= wait + 30_000);
    try testing.expectEqual(link.call_timeout_ms, link.callTimeoutMs("ShowImage"));
    f.world.propose_reply = null;
    try unit.expectErr(try f.call(tool, "{\"text\":\"https://mcp.example.test/sse\"}"), "ProposeMcpServer: method ProposeMcpServer is not permitted on MCP token");
}
