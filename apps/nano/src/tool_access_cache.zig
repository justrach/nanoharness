//! One owned summary per chat. A narration append or a scroll frame
//! must not walk the transcript or allocate any tool results.
const std = @import("std");
const access = @import("tool_access.zig");
const tr = @import("transcript.zig");

pub const Cache = struct {
    arena: ?std.heap.ArenaAllocator = null,
    value: ?access.Snapshot = null,
    touched: f64 = 0,
    expanded: ?u64 = null,
    reveal: bool = false,
    rebuilds: usize = 0,

    pub fn deinit(cache: *Cache) void {
        if (cache.arena) |*arena| arena.deinit();
        cache.* = .{};
    }

    pub fn refresh(cache: *Cache, gpa: std.mem.Allocator, chat: []const u8, harness: []const u8, transcript: ?*tr.Transcript) ?access.Snapshot {
        const t = transcript orelse return cache.value;
        if (!t.complete and t.entries.items.len == 0) return cache.value;
        if (!t.tools_dirty) if (cache.value) |last| {
            if (std.mem.eql(u8, last.agents[0].name, harness)) return last;
        };
        var next = std.heap.ArenaAllocator.init(gpa);
        const value = access.snapshot(next.allocator(), chat, harness, t.entries.items) catch {
            next.deinit();
            return null;
        };
        if (cache.arena) |*old| old.deinit();
        cache.arena = next;
        cache.value = value;
        cache.rebuilds += 1;
        t.tools_dirty = false;
        return value;
    }
};

fn apply(t: *tr.Transcript, json: []const u8) !void {
    const doc = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, json, .{});
    defer doc.deinit();
    try t.apply(doc.value);
}

test "tool access summary skips narration, refreshes corrections, and owns results across unload" {
    const a = std.testing.allocator;
    var t: tr.Transcript = .{ .gpa = a };
    defer t.deinit();
    var cache: Cache = .{};
    defer cache.deinit();
    try apply(&t,
        \\{"reset":[{"id":"reply","role":"assistant","status":"streaming","parts":[
        \\{"id":"run","kind":"tool","call":{"kind":"exec","command":"zig test"},"resolved":true,"isError":true,"output":"test failed"},
        \\{"id":"n","kind":"text","text":"Checking"}]}]}
    );
    const first = cache.refresh(a, "a", "graff", &t).?;
    try std.testing.expectEqualStrings("test failed", first.failures.rows.items[0].output);
    for (0..24) |i| {
        var buf: [128]u8 = undefined;
        try apply(&t, try std.fmt.bufPrint(&buf,
            \\{{"append":[{{"entry":"reply","part":"n","text":".","len":{d}}}]}}
        , .{"Checking".len + i + 1}));
        _ = cache.refresh(a, "a", "graff", &t);
    }
    try std.testing.expectEqual(1, cache.rebuilds);
    // Same tool count and error bit, but a different outcome and reason.
    try apply(&t,
        \\{"upsert":[{"entry":{"id":"reply","role":"assistant","status":"complete","parts":[
        \\{"id":"run","kind":"tool","call":{"kind":"exec","command":"zig test"},"resolved":true,"isError":true,"output":"user declined this tool call"}]}}]}
    );
    const corrected = cache.refresh(a, "a", "graff", &t).?;
    try std.testing.expectEqual(0, corrected.failures.total);
    try std.testing.expectEqual(1, corrected.blocked.total);
    t.clear();
    const unloaded = cache.refresh(a, "a", "graff", null).?;
    try std.testing.expectEqualStrings("zig test", unloaded.blocked.rows.items[0].label);
    try std.testing.expectEqualStrings("user declined this tool call", unloaded.blocked.rows.items[0].output);
    try apply(&t,
        \\{"reset":[]}
    );
    try std.testing.expectEqual(0, cache.refresh(a, "a", "graff", &t).?.blocked.total);
}
