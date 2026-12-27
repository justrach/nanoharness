//! The chat's successful file edits and exceptional calls. Normal call
//! history stays inline. The returned slices belong to the snapshot arena.
const std = @import("std");
const tr = @import("transcript.zig");
const outcome = @import("tool_outcome.zig");
const Allocator = std.mem.Allocator;
const rowKey = @import("tool_ui_state.zig").key;

pub const Agent = struct { id: []const u8, name: []const u8, model: []const u8 };
pub const File = struct { id: u64, path: []const u8, additions: u64 = 0, deletions: u64 = 0, edits: usize = 0 };
pub const Issue = struct { id: u64, label: []const u8, output: []const u8 };
pub const history_limit = 100;
pub const Issues = struct {
    total: usize = 0,
    rows: std.ArrayList(Issue) = .empty,

    fn add(list: *Issues, a: Allocator, id: u64, p: *const tr.Part) !void {
        list.total += 1;
        if (list.rows.items.len == history_limit) return;
        const detail = if (p.path.len != 0) p.path else p.text.items;
        const label = if (detail.len == 0) p.chip else if (p.tool == .exec) detail else try std.fmt.allocPrint(a, "{s} {s}", .{ p.chip, detail });
        const message = std.mem.trim(u8, p.output, " \r\n\t");
        try list.rows.append(a, .{
            .id = id,
            .label = try excerpt(a, label),
            .output = if (message.len == 0) "No diagnostic was recorded." else try excerpt(a, message),
        });
    }
};

// Don't retain another copy of an unbounded tool log for an inactive tab.
fn excerpt(a: Allocator, s: []const u8) ![]const u8 {
    if (s.len <= 4096) return a.dupe(u8, s);
    var n: usize = 4096;
    while (s[n] & 0xc0 == 0x80) n -= 1;
    return std.fmt.allocPrint(a, "{s}…", .{s[0..n]});
}

pub const Snapshot = struct {
    agents: []const Agent,
    files: []const File = &.{},
    failures: Issues = .{},
    blocked: Issues = .{},
};

const Files = struct {
    index: std.StringHashMapUnmanaged(usize) = .empty,
    rows: std.ArrayList(File) = .empty,

    fn add(files: *Files, a: Allocator, chat: []const u8, path: []const u8, plus: u64, minus: u64) !void {
        if (path.len == 0) return;
        const slot = try files.index.getOrPut(a, path);
        if (!slot.found_existing) {
            const owned = try a.dupe(u8, path);
            slot.key_ptr.* = owned;
            slot.value_ptr.* = files.rows.items.len;
            try files.rows.append(a, .{ .path = owned, .id = rowKey(chat, "changed-path", path) });
        }
        const file = &files.rows.items[slot.value_ptr.*];
        file.additions +|= plus;
        file.deletions +|= minus;
        file.edits += 1;
    }

    fn record(files: *Files, a: Allocator, chat: []const u8, p: *const tr.Part) !void {
        if (!@import("turn_work.zig").edits(p.*)) return;
        if (!p.resolved and !@import("tool_rows.zig").hasResult(p)) return;
        if (p.stats.len > 0) {
            for (p.stats) |stat| try files.add(a, chat, stat.path, stat.additions, stat.deletions);
        } else {
            // Older inline diffs name their own path, sometimes different
            // from the invocation's. A plain write can lack line counts.
            var paths = std.mem.tokenizeScalar(u8, p.stat_paths, '\n');
            try files.add(a, chat, paths.next() orelse p.path, p.additions, p.deletions);
        }
    }
};

pub fn snapshot(a: Allocator, chat: []const u8, harness: []const u8, entries: []const tr.Entry) !Snapshot {
    var agents: std.ArrayList(Agent) = .empty;
    try agents.append(a, .{ .id = "main", .name = try a.dupe(u8, harness), .model = "" });
    var result: Snapshot = .{ .agents = &.{} };
    var files: Files = .{};
    for (entries) |e| {
        if (e.role != .assistant) continue;
        for (e.parts.items) |*p| {
            if (p.kind != .tool) continue;
            if (p.agent) {
                const name = if (p.subagent_title.len > 0) p.subagent_title else if (p.text.items.len > 0) p.text.items else "Subagent";
                try agents.append(a, .{ .id = try a.dupe(u8, p.id), .name = try a.dupe(u8, name), .model = agentModel(a, p) });
            } else try files.record(a, chat, p);
        }
    }
    result.agents = agents.items;
    result.files = files.rows.items;
    // Count the whole chat, keeping the newest diagnostics per section.
    // Successful commands never displace a failure.
    var ei = entries.len;
    while (ei > 0) {
        ei -= 1;
        const e = &entries[ei];
        if (e.role != .assistant) continue;
        var pi = e.parts.items.len;
        while (pi > 0) {
            pi -= 1;
            const p = &e.parts.items[pi];
            if (p.kind != .tool or p.agent or !p.is_error) continue;
            const list = switch (outcome.of(p)) {
                .failed => &result.failures,
                .blocked => &result.blocked,
                .ok, .no_match => continue,
            };
            try list.add(a, rowKey(chat, e.id, p.id), p);
        }
    }
    return result;
}

fn agentModel(a: Allocator, p: *const tr.Part) []const u8 {
    if (!p.agent or p.invocation.len == 0) return "";
    const call = std.json.parseFromSliceLeaky(std.json.Value, a, p.invocation, .{}) catch return "";
    if (call != .object) return "";
    const arguments = call.object.get("input") orelse return "";
    if (arguments != .object) return "";
    for ([_][]const u8{ "model", "modelId", "model_id", "subagent_model" }) |key| if (arguments.object.get(key)) |value| {
        if (value == .string) {
            const model = std.mem.trim(u8, value.string, " \t\r\n");
            if (model.len > 0) return a.dupe(u8, model) catch "";
        }
    };
    return "";
}

test "tool access summary counts repeated edits and filters unsuccessful writes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var e: tr.Entry = .{ .id = @constCast("reply"), .role = .assistant, .status = .complete };
    var stats = [_]tr.Stat{
        .{ .path = "src/a.zig", .additions = 2, .deletions = 1 },
        .{ .path = "tests/a.zig", .additions = 4, .deletions = 3 },
    };
    try e.parts.appendSlice(a, &.{
        .{ .id = @constCast("patch"), .kind = .tool, .tool = .applyPatch, .resolved = true, .stats = &stats },
        .{ .id = @constCast("legacy"), .kind = .tool, .tool = .editFile, .resolved = true, .stat_paths = @constCast("src/a.zig\n"), .additions = 3, .deletions = 2 },
        .{ .id = @constCast("denied"), .kind = .tool, .tool = .editFile, .resolved = true, .is_error = true, .path = @constCast("never"), .output = @constCast("plan mode is on") },
        .{ .id = @constCast("failed"), .kind = .tool, .tool = .writeFile, .resolved = true, .is_error = true, .path = @constCast("fail"), .stats = &stats },
        .{ .id = @constCast("child"), .kind = .tool, .agent = true, .resolved = true, .is_error = true, .stats = &stats },
    });
    const s = try snapshot(a, "synthetic", "graff", &.{e});
    try std.testing.expectEqual(2, s.agents.len);
    try std.testing.expectEqual(2, s.files.len);
    try std.testing.expectEqualStrings("src/a.zig", s.files[0].path);
    try std.testing.expectEqual(5, s.files[0].additions);
    try std.testing.expectEqual(3, s.files[0].deletions);
    try std.testing.expectEqual(2, s.files[0].edits);
    try std.testing.expectEqualStrings("tests/a.zig", s.files[1].path);
    try std.testing.expectEqual(4, s.files[1].additions);
    try std.testing.expectEqual(1, s.blocked.total);
    try std.testing.expectEqual(1, s.failures.total);
}

test "tool access summary retains the latest 100 diagnostics per section and counts the whole chat" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var e: tr.Entry = .{ .id = @constCast("reply"), .role = .assistant, .status = .complete };
    for (0..125) |i| {
        const id = try std.fmt.allocPrint(a, "call-{d}", .{i});
        try e.parts.append(a, .{ .id = id, .kind = .tool, .tool = .exec, .resolved = true, .is_error = true, .output = id });
    }
    try e.parts.append(a, .{ .id = @constCast("denied"), .kind = .tool, .tool = .exec, .resolved = true, .is_error = true, .output = @constCast("tool denied (test)") });
    const s = try snapshot(a, "synthetic", "graff", &.{e});
    try std.testing.expectEqual(125, s.failures.total);
    try std.testing.expectEqual(100, s.failures.rows.items.len);
    try std.testing.expectEqualStrings("call-124", s.failures.rows.items[0].output);
    try std.testing.expectEqualStrings("call-25", s.failures.rows.items[99].output);
    try std.testing.expectEqual(1, s.blocked.rows.items.len);
}
