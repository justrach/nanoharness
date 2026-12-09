//! The desktop's runner for the phone's host-outcome vectors
//! (apps/parity/vectors/question-outcomes.json, mcp-proposal-phone.json):
//! the parts of each rule the desktop applies too. The iOS runner is
//! apps/ios/HarnessTests/ParityTests+HostOutcomes.swift. The files are read
//! from the repository at test time, never copied.
const std = @import("std");
const json = std.json;
const testing = std.testing;
const outcome = @import("question_outcome.zig");
const tr = @import("transcript.zig");

fn load(arena: std.mem.Allocator, name: []const u8) !json.Value {
    const dir = @import("parity_options").vectors_dir;
    const path = try std.fs.path.join(arena, &.{ dir, name });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(1 << 20));
    return json.parseFromSliceLeaky(json.Value, arena, text, .{});
}

fn str(v: json.Value, key: []const u8) []const u8 {
    return v.object.get(key).?.string;
}

/// What the desktop does with an acknowledged command once the host's
/// frame lists `status` (null: not listed, or a status it doesn't know).
fn desktopAction(status: ?outcome.Status) []const u8 {
    const step = outcome.decide(.{ .phase = .answered, .since = 0, .now = 0, .reports = true, .outcome = status });
    if (step.reopen) return "reopen";
    if (status == .applied) return "applied";
    return "wait";
}

test "host outcomes vector: the desktop waits, keeps or gives back an answer as the phone does" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const v = try load(ar.allocator(), "question-outcomes.json");
    var checked: usize = 0;
    for (v.object.get("outcomes").?.array.items) |c| {
        const want = c.object.get("desktop") orelse continue;
        const command = c.object.get("command").?;
        // A status the desktop doesn't parse is a frame entry it skips: the
        // command reads as not listed yet, so it waits.
        const raw: json.Value = command.object.get("status") orelse .null;
        const status: ?outcome.Status = if (raw == .string) outcome.parseStatus(raw.string) else null;
        testing.expectEqualStrings(want.string, desktopAction(status)) catch |e| {
            std.debug.print("case: {s}\n", .{str(c, "name")});
            return e;
        };
        checked += 1;
    }
    try testing.expect(checked >= 10);
}

test "host outcomes vector: the desktop draws the proposal card on exactly the questions the phone reads as one" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const v = try load(a, "mcp-proposal-phone.json");
    for (v.object.get("card").?.array.items) |c| {
        // The question as an input part of one entry, through the
        // transcript's own parsing.
        var questions: json.Array = .init(a);
        try questions.append(c.object.get("question").?);
        var part: json.ObjectMap = .empty;
        try part.put(a, "kind", .{ .string = "input" });
        try part.put(a, "id", c.object.get("requestId").?);
        try part.put(a, "requestId", c.object.get("requestId").?);
        try part.put(a, "resolved", .{ .bool = false });
        try part.put(a, "questions", .{ .array = questions });
        var parts: json.Array = .init(a);
        try parts.append(.{ .object = part });
        var entry: json.ObjectMap = .empty;
        try entry.put(a, "id", .{ .string = "e" });
        try entry.put(a, "role", .{ .string = "assistant" });
        try entry.put(a, "parts", .{ .array = parts });
        var reset: json.Array = .init(a);
        try reset.append(.{ .object = entry });
        var frame: json.ObjectMap = .empty;
        try frame.put(a, "reset", .{ .array = reset });
        var t: tr.Transcript = .{ .gpa = testing.allocator };
        defer t.deinit();
        try t.apply(.{ .object = frame });
        const p = &t.entries.items[0].parts.items[0];
        const card = p.questions.len > 0 and p.questions[0].mcp_proposal != null;
        testing.expectEqual(c.object.get("card").?.bool, card) catch |e| {
            std.debug.print("case: {s}\n", .{str(c, "name")});
            return e;
        };
    }
}
