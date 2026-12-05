//! `harness mcp` for the agents other than graff
//! (docs/test-plans/mcp-agents.md): with `HARNESS_MCP_PROFILE=propose` it
//! lists and runs only `propose_mcp_server`, never reads a token file, and
//! words an add by what the engine says reaches that agent. Over the
//! scripted `World` engine. Synthetic values only.
const std = @import("std");
const json = std.json;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const mcp = @import("../mcp_server.zig");
const tools = @import("tools.zig");
const link = @import("engine_link.zig");
const profile = @import("profile.zig");
const u = @import("util.zig");
const unit = @import("unit_tests.zig");
const Value = json.Value;

fn listed(f: *unit.WorldFixture) ![]const []const u8 {
    const a = f.arena.allocator();
    const raw = try mcp.handleRequest(&f.t, a, u.i(1), "tools/list", .null);
    const list = u.array(u.get(try json.parseFromSliceLeaky(Value, a, raw, .{}), "result").?, "tools").?;
    var names: std.ArrayList([]const u8) = .empty;
    for (list) |t| try names.append(a, u.str(t, "name").?);
    return names.items;
}

test "mcp agents: a propose-only server lists propose_mcp_server and nothing else; an unknown profile lists nothing" {
    const narrow = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer narrow.destroy();
    const got = try listed(narrow);
    if (got.len != 1 or !std.mem.eql(u8, got[0], "propose_mcp_server")) {
        std.debug.print("listed {d} tools, the first {s}\n", .{ got.len, if (got.len > 0) got[0] else "none" });
        return error.TestUnexpectedResult;
    }
    const none = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .none });
    defer none.destroy();
    try testing.expectEqual(@as(usize, 0), (try listed(none)).len);
    // graff's (full) is the catalog it always was.
    const full = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1" });
    defer full.destroy();
    const all = try json.parseFromSliceLeaky(Value, full.arena.allocator(), tools.catalog_json, .{});
    try testing.expectEqual(all.array.items.len, (try listed(full)).len);
}

test "mcp agents: a propose-only server refuses every other tool and sends the engine nothing" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer f.destroy();
    for ([_][2][]const u8{
        .{ "whoami", "{}" },
        .{ "list_chats", "{}" },
        .{ "send_message", "{\"chat\":\"chat-beta-2\",\"text\":\"hello\"}" },
        .{ "respond_to_input", "{\"chat\":\"chat-alpha-1\",\"requestId\":\"r-1\",\"answers\":[]}" },
        .{ "show_image", "{\"path\":\"/synthetic/a.png\"}" },
        .{ "create_chat", "{\"title\":\"Synthetic\"}" },
    }) |case| {
        switch (try f.call(case[0], case[1])) {
            .ok => {
                std.debug.print("ran {s} on a propose-only server\n", .{case[0]});
                return error.TestExpectedError;
            },
            .err => {},
        }
    }
    try testing.expectEqual(@as(usize, 0), f.world.writes.items.len);
    // An unknown profile runs nothing, not even the proposal.
    const none = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .none });
    defer none.destroy();
    none.world.propose_reply = "{\"outcome\":\"declined\"}";
    switch (try none.call("propose_mcp_server", "{\"text\":\"npx -y @acme/notes-mcp\"}")) {
        .ok => return error.TestExpectedError,
        .err => {},
    }
    try testing.expectEqual(@as(usize, 0), none.world.writes.items.len);
}

test "mcp agents: the profile comes from HARNESS_MCP_PROFILE, and a value this build doesn't know offers nothing" {
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try testing.expectEqual(profile.Profile.full, mcp.Config.fromEnv(&env).origin.profile);
    try env.put("HARNESS_MCP_PROFILE", "  propose \n");
    try testing.expectEqual(profile.Profile.propose, mcp.Config.fromEnv(&env).origin.profile);
    try env.put("HARNESS_MCP_PROFILE", "everything");
    try testing.expectEqual(profile.Profile.none, mcp.Config.fromEnv(&env).origin.profile);
    try env.put("HARNESS_MCP_PROFILE", "");
    try testing.expectEqual(profile.Profile.full, mcp.Config.fromEnv(&env).origin.profile);
}

test "mcp agents: a narrowed server never reads a token file; graff's still falls back as before" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(dir);
    for ([_][2][]const u8{ .{ "ipc-token-27664", "admin-tok\n" }, .{ "ipc-mcp-token-27664", "mcp-tok\n" } }) |file| {
        const path = try std.fs.path.join(gpa, &.{ dir, file[0] });
        defer gpa.free(path);
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = file[1] });
    }
    // Its environment's token, whatever the profile.
    for ([_]profile.Profile{ .full, .propose, .none }) |p| {
        const t = link.toolServerToken(gpa, testing.io, "run-tok", dir, 27664, p).?;
        defer gpa.free(t);
        try testing.expectEqualStrings("run-tok", t);
    }
    // Without one, a narrowed server has none: never the MCP file, never
    // the admin one.
    for ([_]profile.Profile{ .propose, .none }) |p| {
        if (link.toolServerToken(gpa, testing.io, null, dir, 27664, p)) |t| {
            defer gpa.free(t);
            std.debug.print("{t} read a token file: {s}\n", .{ p, t });
            return error.TestUnexpectedResult;
        }
    }
    // graff's full server is unchanged (A7's recorded gap).
    const full = link.toolServerToken(gpa, testing.io, null, dir, 27664, .full).?;
    defer gpa.free(full);
    try testing.expectEqualStrings("mcp-tok", full);
}

test "mcp agents: harness mcp's engine link, set up from its environment, gives a narrowed server no token file" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer gpa.free(dir);
    for ([_][2][]const u8{ .{ "ipc-token-27664", "admin-tok\n" }, .{ "ipc-mcp-token-27664", "mcp-tok\n" } }) |file| {
        const path = try std.fs.path.join(gpa, &.{ dir, file[0] });
        defer gpa.free(path);
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = path, .data = file[1] });
    }
    const Case = struct { profile: ?[]const u8, token: ?[]const u8, want: ?[]const u8 };
    for ([_]Case{
        // A narrowed server: its run's token, or nothing at all.
        .{ .profile = "propose", .token = null, .want = null },
        .{ .profile = "everything", .token = null, .want = null },
        .{ .profile = "propose", .token = "run-tok", .want = "run-tok" },
        // graff's: unchanged, the MCP file (A7's recorded gap).
        .{ .profile = null, .token = null, .want = "mcp-tok" },
    }) |case| {
        var env = std.process.Environ.Map.init(gpa);
        defer env.deinit();
        try env.put("HARNESS_IPC_PORT", "27664");
        try env.put("HARNESS_CHAT_ID", "chat-alpha-1");
        if (case.profile) |p| try env.put("HARNESS_MCP_PROFILE", p);
        if (case.token) |t| try env.put("HARNESS_IPC_TOKEN", t);
        var engine = try mcp.engineLink(gpa, testing.io, mcp.Config.fromEnv(&env), dir);
        defer engine.deinit();
        const got = engine.bearer();
        defer if (got) |t| gpa.free(t);
        if (case.want) |want| {
            try testing.expectEqualStrings(want, got orelse "none");
        } else if (got) |t| {
            std.debug.print("profile {s} dials with a token file's {s}\n", .{ case.profile.?, t });
            return error.TestUnexpectedResult;
        }
    }
}

fn reachCase(a: Allocator) ![]const u8 {
    const protocol_dir = @import("parity_options").protocol_dir;
    const path = try std.fs.path.join(a, &.{ protocol_dir, "mcp-agents.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 22));
    const v = try json.parseFromSliceLeaky(Value, a, text, .{});
    for (u.array(v, "reach").?) |case| {
        if (std.mem.eql(u8, u.str(case, "agent").?, "grok") and u.array(case, "servers").?.len == 1) return u.str(case, "words").?;
    }
    return error.NoReachCase;
}

test "mcp agents: an add is worded by what the engine says reaches this agent, not from your next step" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer f.destroy();
    const a = f.arena.allocator();
    const reach = try reachCase(a);
    f.world.propose_reply = try std.fmt.allocPrint(a, "{{\"outcome\":\"added\",\"scope\":\"user\",\"savedTo\":\"~/.codegraff/mcp.json\",\"servers\":[{{\"name\":\"notes-mcp\",\"state\":\"on_demand\"}}],\"reach\":\"{s}\"}}", .{reach});
    const text = (try unit.ok(try f.call("propose_mcp_server", "{\"text\":\"npx -y @acme/notes-mcp\"}"))).string;
    const want = try std.fmt.allocPrint(a, "The person added notes-mcp. It is saved in ~/.codegraff/mcp.json, for all projects. notes-mcp: Starts on first use. {s}", .{reach});
    try testing.expectEqualStrings(want, text);

    // graff's add (no `reach`) reads as before.
    const g = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1" });
    defer g.destroy();
    g.world.propose_reply = "{\"outcome\":\"added\",\"scope\":\"user\",\"savedTo\":\"~/.codegraff/mcp.json\",\"servers\":[{\"name\":\"notes-mcp\",\"state\":\"on_demand\"}]}";
    const before = (try unit.ok(try g.call("propose_mcp_server", "{\"text\":\"npx -y @acme/notes-mcp\"}"))).string;
    try testing.expect(std.mem.endsWith(u8, before, " Its tools reach you once it connects, from your next step."));
}

test "mcp agents: a narrowed server's initialize describes only what it offers" {
    const Case = struct { p: profile.Profile, want: []const u8 };
    for ([_]Case{
        .{ .p = .propose, .want = mcp.propose_instructions },
        .{ .p = .none, .want = mcp.none_instructions },
        .{ .p = .full, .want = mcp.instructions },
    }) |case| {
        const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = case.p });
        defer f.destroy();
        const a = f.arena.allocator();
        const params = try json.parseFromSliceLeaky(Value, a, "{\"protocolVersion\":\"2025-06-18\",\"capabilities\":{},\"clientInfo\":{\"name\":\"synthetic-agent\",\"version\":\"1\"}}", .{});
        const raw = try mcp.handleRequest(&f.t, a, u.i(1), "initialize", params);
        const result = u.get(try json.parseFromSliceLeaky(Value, a, raw, .{}), "result").?;
        try testing.expectEqualStrings(case.want, u.str(result, "instructions").?);
    }
}
