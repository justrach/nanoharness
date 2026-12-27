//! Runs `protocol/desktop/mcp-agents.json` against the desktop's words for
//! what each agent gets of a server (mcp_agents.zig) and the narrowed tool
//! server's profile (mcp/profile.zig). The Rust side runs the same file
//! (`crates/proto/tests/mcp_agents_vectors.rs`). See
//! docs/test-plans/mcp-agents.md. Synthetic values only.
const std = @import("std");
const json = std.json;
const testing = std.testing;
const Allocator = std.mem.Allocator;
const agents = @import("mcp_agents.zig");
const profile = @import("mcp/profile.zig");

fn vectors(a: Allocator) !json.Value {
    const protocol_dir = @import("parity_options").protocol_dir;
    const path = try std.fs.path.join(a, &.{ protocol_dir, "mcp-agents.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 22));
    return json.parseFromSliceLeaky(json.Value, a, text, .{});
}

fn str(v: json.Value, key: []const u8) ?[]const u8 {
    const x = v.object.get(key) orelse return null;
    return if (x == .string) x.string else null;
}

fn decisions(a: Allocator, row: json.Value) ![]agents.Decision {
    var out: std.ArrayList(agents.Decision) = .empty;
    for (row.object.get("agents").?.array.items) |d| {
        try out.append(a, .{ .agent = str(d, "agent").?, .decision = str(d, "decision").?, .reason = str(d, "reason") });
    }
    return out.items;
}

/// One row's words against the vector's; prints each difference. The
/// "Used by" line goes through `usedByFor` with the row's name, as the page
/// draws it: the `harness` and `browse` rows differ only in their name, and
/// their lines name it ("a server called harness").
fn rowWrong(a: Allocator, row: json.Value) !usize {
    var wrong: usize = 0;
    const server = row.object.get("server").?;
    const name = str(server, "name").?;
    const ds = try decisions(a, row);
    const want_used = str(row, "usedBy");
    const got_used = try agents.usedByFor(a, name, ds, str(server, "state") orelse "");
    const used_ok = if (want_used) |w| (got_used != null and std.mem.eql(u8, w, got_used.?)) else got_used == null;
    if (!used_ok) {
        std.debug.print("{s}: Used by:\n  want: {?s}\n  got:  {?s}\n", .{ name, want_used, got_used });
        wrong += 1;
    }
    const want_lines = row.object.get("withheld").?.array.items;
    const got_lines = try agents.withheldLines(a, name, ds);
    var same = want_lines.len == got_lines.len;
    if (same) for (want_lines, got_lines) |w, g| {
        if (!std.mem.eql(u8, str(w, "text").?, g.text)) same = false;
        // Third visit (B5): a line's commands, one chip each.
        const wc: []const json.Value = if (w.object.get("commands")) |c| c.array.items else &.{};
        if (wc.len != g.commands.len) {
            same = false;
        } else for (wc, g.commands) |c, gc| {
            if (!std.mem.eql(u8, c.string, gc)) same = false;
        }
    };
    if (!same) {
        std.debug.print("{s}: Not given lines differ: want {d}, got {d}\n", .{ name, want_lines.len, got_lines.len });
        for (want_lines) |w| std.debug.print("  want: {s} | {d} commands\n", .{ str(w, "text").?, if (w.object.get("commands")) |c| c.array.items.len else 0 });
        for (got_lines) |g| std.debug.print("  got:  {s} | {d} commands\n", .{ g.text, g.commands.len });
        wrong += 1;
    }
    return wrong;
}

test "desktop mcp-agents vectors: each row's Used by line and Not given lines are the vector's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try vectors(a);
    var wrong: usize = 0;
    for (v.object.get("rows").?.array.items) |row| wrong += try rowWrong(a, row);
    try testing.expectEqual(@as(usize, 0), wrong);
}

// ZV-4 (design revision S1, S2): rows an engine of another version may
// send: a withhold with no reason or one this build doesn't know ("Harness
// can't tell why"), an enabled server no agent uses ("Used by no agent"),
// and none reported (no line).
test "desktop mcp-agents vectors: a row from another engine's version is worded as the vector's foreign rows" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try vectors(a);
    var wrong: usize = 0;
    const rows = v.object.get("foreignRows").?.array.items;
    try testing.expect(rows.len >= 4);
    for (rows) |row| wrong += try rowWrong(a, row);
    try testing.expectEqual(@as(usize, 0), wrong);
}

test "desktop mcp-agents vectors: the page's two lines are the vector's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try vectors(a);
    const page = v.object.get("page").?.array.items;
    try testing.expectEqual(@as(usize, 2), page.len);
    for (page, agents.page_lines) |want, got| try testing.expectEqualStrings(want.string, got);
    // Third visit (B1): the first line without a project, from an engine
    // that doesn't say what agents get, and Reconnect's tooltip.
    try testing.expectEqualStrings(str(v, "pageEveryProject").?, agents.page_every_project);
    const bare = v.object.get("pageWithoutAgents").?;
    try testing.expectEqualStrings(str(bare, "project").?, agents.page_without_agents[0]);
    try testing.expectEqualStrings(str(bare, "everyProject").?, agents.page_without_agents[1]);
    try testing.expectEqualStrings(str(v, "reconnectTip").?, agents.reconnect_tip);
}

test "desktop mcp-agents vectors: the narrowed tool server's profile is the vector's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try vectors(a);
    const p = v.object.get("profile").?;
    try testing.expectEqualStrings(str(p, "env").?, profile.env_name);
    try testing.expectEqual(profile.Profile.propose, profile.fromEnv(str(p, "value").?));
    // It offers exactly the vector's six chat-scoped tools.
    const tools = p.object.get("tools").?.array.items;
    try testing.expectEqual(@as(usize, 6), tools.len);
    for (tools) |tool| try testing.expect(profile.allows(.propose, tool.string));
    for ([_][]const u8{ "send_message", "whoami", "list_chats", "respond_to_input", "create_chat" }) |blocked| {
        try testing.expect(!profile.allows(.propose, blocked));
    }
}

// ZV-5 (implementer's): with the row's name, as the page draws it
// (`usedByFor`), every row's Used by line is the vector's, the reserved
// names' rows ("a server called harness") included, and the foreign rows'.
test "desktop mcp-agents vectors: with the row's name, each row's Used by line is the vector's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try vectors(a);
    var wrong: usize = 0;
    for ([_][]const u8{ "rows", "foreignRows" }) |set| for (v.object.get(set).?.array.items) |row| {
        const server = row.object.get("server").?;
        const name = str(server, "name").?;
        const want = str(row, "usedBy");
        const got = try agents.usedByFor(a, name, try decisions(a, row), str(server, "state") orelse "");
        const same = if (want) |w| (got != null and std.mem.eql(u8, w, got.?)) else got == null;
        if (!same) {
            std.debug.print("{s}: want {?s}, got {?s}\n", .{ name, want, got });
            wrong += 1;
        }
    };
    try testing.expectEqual(@as(usize, 0), wrong);
}
