//! `harness mcp` for the agents other than graff
//! (docs/test-plans/mcp-agents.md, docs/test-plans/agent-open-preview.md):
//! with `HARNESS_MCP_PROFILE=propose` it lists and runs only the six
//! chat-scoped tools (`propose_mcp_server`, `open_preview`, `show_image`,
//! `show_visual`, `create_artifact`, `update_artifact`), never reads a token
//! file, and words an add by what the engine says reaches that agent. Over
//! the scripted `World` engine. Synthetic values only.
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

fn containsName(list: []const []const u8, target: []const u8) bool {
    for (list) |name| if (std.mem.eql(u8, name, target)) return true;
    return false;
}

const propose_six = [_][]const u8{
    "propose_mcp_server",
    "open_preview",
    "show_image",
    "show_visual",
    "create_artifact",
    "update_artifact",
};

test "mcp agents: a propose-only server lists the six chat-scoped tools and nothing else; an unknown profile lists nothing" {
    const narrow = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer narrow.destroy();
    const got = try listed(narrow);
    if (got.len != propose_six.len) {
        std.debug.print("listed {d} tools, expected {d}\n", .{ got.len, propose_six.len });
        return error.TestUnexpectedResult;
    }
    for (propose_six) |want| {
        if (!containsName(got, want)) {
            std.debug.print("missing tool {s} in propose profile\n", .{want});
            return error.TestUnexpectedResult;
        }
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
    // An unknown profile runs nothing, not even the proposal or open_preview.
    const none = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .none });
    defer none.destroy();
    none.world.propose_reply = "{\"outcome\":\"declined\"}";
    for ([_][2][]const u8{
        .{ "propose_mcp_server", "{\"text\":\"npx -y @acme/notes-mcp\"}" },
        .{ "open_preview", "{\"url\":\"http://localhost:3000/\"}" },
    }) |case| {
        switch (try none.call(case[0], case[1])) {
            .ok => return error.TestExpectedError,
            .err => {},
        }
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

test "mcp open_preview: schema, chat context, unknown fields, normalization, and propose profile" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer f.destroy();
    const a = f.arena.allocator();

    // Schema check in shared catalog.
    const all = try json.parseFromSliceLeaky(Value, a, tools.catalog_json, .{});
    const entry = for (all.array.items) |t| {
        if (std.mem.eql(u8, u.str(t, "name") orelse "", "open_preview")) break t;
    } else return error.MissingOpenPreviewCatalogEntry;
    const schema = u.get(entry, "inputSchema").?;
    try testing.expect(u.boolean(schema, "additionalProperties").? == false);
    const req = u.array(schema, "required").?;
    try testing.expectEqual(@as(usize, 1), req.len);
    try testing.expectEqualStrings("url", req[0].string);
    try testing.expectEqual(@as(i64, 2048), u.get(u.get(u.get(schema, "properties").?, "url").?, "maxLength").?.integer);
    try testing.expectEqual(@as(i64, 120), u.get(u.get(u.get(schema, "properties").?, "title").?, "maxLength").?.integer);

    // Valid loopback URLs normalize and forward chatId from origin under propose profile.
    const ok_cases = [_][2][]const u8{
        .{ "http://localhost:3000", "http://localhost:3000/" },
        .{ "http://127.0.0.1:5173/a?b=1#c", "http://127.0.0.1:5173/a?b=1#c" },
        .{ "http://[::1]:4321/", "http://[::1]:4321/" },
        .{ "http://app.localhost:7331/", "http://app.localhost:7331/" },
        .{ "HTTP://LOCALHOST:3000/Docs?Tab=1#Top", "http://localhost:3000/Docs?Tab=1#Top" },
        .{ "http://localhost:3000?a=1", "http://localhost:3000/?a=1" },
        .{ "http://localhost:3000#frag", "http://localhost:3000/#frag" },
    };
    for (ok_cases, 0..) |case, idx| {
        const args = try std.fmt.allocPrint(a, "{{\"url\":\"{s}\",\"title\":\"  Demo  \"}}", .{case[0]});
        _ = try unit.ok(try f.call("open_preview", args));
        try testing.expectEqual(idx + 1, f.world.writes.items.len);
        try testing.expectEqualStrings("OpenPreview", f.world.writes.items[idx][0]);
        const sent = try json.parseFromSliceLeaky(Value, a, f.world.writes.items[idx][1], .{});
        try testing.expectEqualStrings("chat-alpha-1", u.str(sent, "chatId").?);
        try testing.expectEqualStrings(case[1], u.str(sent, "url").?);
        try testing.expectEqualStrings("Demo", u.str(sent, "title").?);
    }

    // Blank title is omitted from the engine payload.
    _ = try unit.ok(try f.call("open_preview", "{\"url\":\"http://localhost:3000/blank\",\"title\":\"   \"}"));
    const blank_sent = try json.parseFromSliceLeaky(Value, a, f.world.writes.items[f.world.writes.items.len - 1][1], .{});
    try testing.expect(u.get(blank_sent, "title") == null);

    // Exact 120-char UTF-8 title and 2048-byte URL succeed.
    var title_120: std.ArrayList(u8) = .empty;
    for (0..120) |_| try title_120.appendSlice(a, "é");
    const t120_args = try std.fmt.allocPrint(a, "{{\"url\":\"http://localhost:3000/utf8\",\"title\":\"{s}\"}}", .{title_120.items});
    _ = try unit.ok(try f.call("open_preview", t120_args));

    const prefix = "http://localhost:3000/";
    const pad_2048 = try a.alloc(u8, 2048 - prefix.len);
    @memset(pad_2048, 'a');
    const url_2048_args = try std.fmt.allocPrint(a, "{{\"url\":\"{s}{s}\"}}", .{ prefix, pad_2048 });
    _ = try unit.ok(try f.call("open_preview", url_2048_args));

    // Engine error surfaces cleanly.
    f.world.open_preview_err = "OpenPreview: chat is archived";
    try unit.expectErr(try f.call("open_preview", "{\"url\":\"http://localhost:3000/\"}"), "OpenPreview: chat is archived");
    f.world.open_preview_err = null;

    // Terminal (no origin chat) rejects open_preview without calling engine.
    const term = try unit.WorldFixture.create(.{});
    defer term.destroy();
    switch (try term.call("open_preview", "{\"url\":\"http://localhost:3000/\"}")) {
        .ok => return error.TestExpectedError,
        .err => {},
    }
    try testing.expectEqual(@as(usize, 0), term.world.writes.items.len);
}

test "mcp open_preview: refuses unknown fields, unsafe URLs, oversized inputs, and control titles" {
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer f.destroy();
    const a = f.arena.allocator();

    for ([_][]const u8{
        "{\"url\":\"http://localhost:3000/\",\"chat\":\"chat-beta-2\"}",
        "{\"url\":\"http://localhost:3000/\",\"chatId\":\"chat-beta-2\"}",
        "{\"url\":\"http://localhost:3000/\",\"targetDeviceId\":\"dev-other\"}",
        "{\"url\":\"http://localhost:3000/\",\"seq\":99}",
        "{\"url\":\"http://localhost:3000/\",\"extra\":true}",
        "{\"url\":\"file:///etc/passwd\"}",
        "{\"url\":\"https://example.com/\"}",
        "{\"url\":\"http://127.0.0.2:3000/\"}",
        "{\"url\":\"http://0.0.0.0:3000/\"}",
        "{\"url\":\"http://[::]:3000/\"}",
        "{\"url\":\"http://user:pass@localhost:3000/\"}",
        "{\"url\":\"http://localhost:0/\"}",
        "{\"url\":\"http://localhost.evil.test:3000/\"}",
        "{\"url\":\"http://localhost:65536/\"}",
        "{\"url\":\"javascript:alert(1)\"}",
        "{\"url\":\"localhost:3000\"}",
        "{\"url\":\"http://localhost:3000/\",\"title\":\"bad\\ntitle\"}",
        "{\"url\":\"http://localhost:3000/\",\"title\":\"bad\\u0000title\"}",
        "{\"url\":\"http://localhost:3000/\",\"title\":\"bad\\u007ftitle\"}",
    }) |args| {
        switch (try f.call("open_preview", args)) {
            .ok => {
                std.debug.print("unexpectedly accepted open_preview args: {s}\n", .{args});
                return error.TestExpectedError;
            },
            .err => {},
        }
    }

    var title_121: std.ArrayList(u8) = .empty;
    for (0..121) |_| try title_121.appendSlice(a, "é");
    const t121_args = try std.fmt.allocPrint(a, "{{\"url\":\"http://localhost:3000/\",\"title\":\"{s}\"}}", .{title_121.items});
    switch (try f.call("open_preview", t121_args)) {
        .ok => return error.TestExpectedError,
        .err => {},
    }

    const prefix = "http://localhost:3000/";
    const pad_2049 = try a.alloc(u8, 2049 - prefix.len);
    @memset(pad_2049, 'a');
    const url_2049_args = try std.fmt.allocPrint(a, "{{\"url\":\"{s}{s}\"}}", .{ prefix, pad_2049 });
    switch (try f.call("open_preview", url_2049_args)) {
        .ok => return error.TestExpectedError,
        .err => {},
    }

    try testing.expectEqual(@as(usize, 0), f.world.writes.items.len);
}

test "mcp open_preview: breaker C1 controls, huge inputs, IDN, trailing dot, and authority attacks" {
    // Kills surviving mutant M29 (dropping C1 control check 0x80..0x9f in tools.zig).
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer f.destroy();
    const a = f.arena.allocator();

    for ([_][]const u8{
        "{\"url\":\"http://localhost:3000/\",\"title\":\"\\u0085\"}",
        "{\"url\":\"http://localhost:3000/\",\"title\":\"hi\\u0085there\"}",
        "{\"url\":\"http://localhost:3000/\",\"title\":\"\\u009b31mred\"}",
        "{\"url\":\"http://localhost:3000/\",\"title\":\"Demo\\r\\nInjected\"}",
        "{\"url\":\"http://bücher.localhost:3000/\"}",
        "{\"url\":\"http://é.localhost:3000/\"}",
        "{\"url\":\"http://localhost.:3000/\"}",
        "{\"url\":\"http://-a.localhost:3000/\"}",
        "{\"url\":\"http://.a.localhost:3000/\"}",
        "{\"url\":\"http://a..b.localhost:3000/\"}",
        "{\"url\":\"http://[::1]evil:3000/\"}",
        "{\"url\":\"  localhost:3000  \"}",
        "{\"url\":\"\\u000bhttp://localhost:3000/\"}",
        "{\"url\":\"\\u00a0http://localhost:3000/\"}",
    }) |args| {
        switch (try f.call("open_preview", args)) {
            .ok => {
                std.debug.print("unexpectedly accepted open_preview args: {s}\n", .{args});
                return error.TestExpectedError;
            },
            .err => {},
        }
    }

    const huge_pad = try a.alloc(u8, 65536);
    @memset(huge_pad, 'a');
    const huge_url = try std.fmt.allocPrint(a, "{{\"url\":\"http://localhost:3000/{s}\"}}", .{huge_pad});
    switch (try f.call("open_preview", huge_url)) {
        .ok => return error.TestExpectedError,
        .err => {},
    }
    const huge_title = try std.fmt.allocPrint(a, "{{\"url\":\"http://localhost:3000/\",\"title\":\"{s}\"}}", .{huge_pad});
    switch (try f.call("open_preview", huge_title)) {
        .ok => return error.TestExpectedError,
        .err => {},
    }
    try testing.expectEqual(@as(usize, 0), f.world.writes.items.len);
}

test "mcp open_preview: omits NBSP-only title to match clean_preview_title" {
    // Defect D3b (breaker): Rust clean_preview_title(Some("\u{00a0}")) returns
    // Ok(None), while Zig mcp/tools.zig trims only ASCII " \t\r\n" and forwards
    // title="\u{00a0}".
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer f.destroy();
    const a = f.arena.allocator();
    _ = try unit.ok(try f.call("open_preview", "{\"url\":\"http://localhost:3000/nbsp\",\"title\":\"\\u00a0\"}"));
    const sent = try json.parseFromSliceLeaky(Value, a, f.world.writes.items[0][1], .{});
    try testing.expect(u.get(sent, "title") == null);
}

test "mcp open_preview: rejects trailing-hyphen localhost labels" {
    // Defect D1b (breaker): Zig browser_url.zig rejects leading-hyphen
    // -a.localhost, but both Rust and Zig accept invalid DNS labels a-.localhost
    // and a.-b.localhost.
    const f = try unit.WorldFixture.create(.{ .chat_id = "chat-alpha-1", .profile = .propose });
    defer f.destroy();
    for ([_][]const u8{
        "{\"url\":\"http://a-.localhost:3000/\"}",
        "{\"url\":\"http://a.-b.localhost:3000/\"}",
    }) |args| {
        switch (try f.call("open_preview", args)) {
            .ok => {
                std.debug.print("unexpectedly accepted invalid DNS label: {s}\n", .{args});
                return error.TestExpectedError;
            },
            .err => {},
        }
    }
}
