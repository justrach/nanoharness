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

test "desktop mcp-agents vectors: each row's Used by line and Not given lines are the vector's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try vectors(a);
    var wrong: usize = 0;
    for (v.object.get("rows").?.array.items) |row| {
        const name = str(row.object.get("server").?, "name").?;
        const ds = try decisions(a, row);
        const want_used = str(row, "usedBy");
        const got_used = try agents.usedBy(a, ds);
        const used_ok = if (want_used) |w| (got_used != null and std.mem.eql(u8, w, got_used.?)) else got_used == null;
        if (!used_ok) {
            std.debug.print("{s}: Used by: want {?s}, got {?s}\n", .{ name, want_used, got_used });
            wrong += 1;
        }
        const want_lines = row.object.get("withheld").?.array.items;
        const got_lines = try agents.withheldLines(a, name, ds);
        var same = want_lines.len == got_lines.len;
        if (same) for (want_lines, got_lines) |w, g| {
            if (!std.mem.eql(u8, w.string, g)) same = false;
        };
        if (!same) {
            std.debug.print("{s}: Not given lines differ: want {d}, got {d}\n", .{ name, want_lines.len, got_lines.len });
            for (want_lines) |w| std.debug.print("  want: {s}\n", .{w.string});
            for (got_lines) |g| std.debug.print("  got:  {s}\n", .{g});
            wrong += 1;
        }
    }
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
}

test "desktop mcp-agents vectors: the narrowed tool server's profile is the vector's" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const v = try vectors(a);
    const p = v.object.get("profile").?;
    try testing.expectEqualStrings(str(p, "env").?, profile.env_name);
    try testing.expectEqual(profile.Profile.propose, profile.fromEnv(str(p, "value").?));
    // It offers exactly the vector's tools.
    const tools = p.object.get("tools").?.array.items;
    try testing.expectEqual(@as(usize, 1), tools.len);
    try testing.expect(profile.allows(.propose, tools[0].string));
    try testing.expect(!profile.allows(.propose, "send_message"));
}
