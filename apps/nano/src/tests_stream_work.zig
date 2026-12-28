//! Synthetic WatchToolProgress bursts. Old arenas live until the next paint,
//! so their count measures redundant rebuilds without depending on frame rate.
const std = @import("std");
const testing = std.testing;
const App = @import("app.zig").App;
const progress = @import("app_progress.zig");
const chat = "synthetic-stream-work";

fn watch(a: *App) !u64 {
    a.offscreen = true;
    a.openChat(chat, null);
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"WatchToolProgress":{"$items":[]}}
    , .{});
    a.engine.hold = true;
    a.engine.state = .connected;
    _ = progress.tick(a, 0);
    try testing.expectEqual(@as(usize, 1), a.live_progress.feeds.items.len);
    return a.live_progress.feeds.items[0].watch orelse error.MissingProgressWatch;
}

fn send(a: *App, id: u64, items: []const u8) !void {
    var buf: [1024]u8 = undefined;
    try a.engine.mux.dispatch(try std.fmt.bufPrint(&buf, "{{\"id\":{d},\"item\":{{\"items\":{s}}}}}", .{ id, items }));
}

const first =
    \\[{"toolId":"task","output":"step 1","state":"running"},{"toolId":"harness:build-wait","state":"waiting","output":"123"}]
;
const second =
    \\[{"toolId":"task","output":"step 2","state":"running"},{"toolId":"harness:build-wait","state":"waiting","output":"123"}]
;

test "stream work identical live tool snapshots avoid repeated arena replacement" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    const id = try watch(&a);
    try send(&a, id, first);

    const start = a.retired_arenas.items.len;
    for (0..32) |i| {
        const even = i % 2 == 0;
        try send(&a, id, if (even) second else first);
        const tail = progress.forChat(&a, chat).find("task") orelse return error.MissingLiveTail;
        try testing.expectEqualStrings(if (even) "step 2" else "step 1", tail.output);
    }
    const changed = a.retired_arenas.items.len - start;
    const before = a.retired_arenas.items.len;
    for (0..32) |_| try send(&a, id, first);
    const repeated = a.retired_arenas.items.len - before;
    errdefer std.debug.print("Retired tool arenas for 32 frames: changing={d}, repeated={d}\n", .{ changed, repeated });
    try testing.expect((repeated + 1) * 5 <= changed + 1);
    try testing.expectEqualStrings("step 1", progress.forChat(&a, chat).find("task").?.output);
    try testing.expectEqual(@as(?i64, 123), progress.waitingSince(&a, chat));
}

test "stream work equivalent progress preserves state and real lifecycle changes still land" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    const id = try watch(&a);
    try send(&a, id, first);
    const state = progress.forChat(&a, chat);
    const tail = state.find("task") orelse return error.MissingLiveTail;
    const original = tail.output.ptr;
    // Field order, unknown fields and records skipped by the decoder
    // cannot change what a user sees.
    try send(&a, id,
        \\[null,{"toolId":""},{"state":"running","extra":1,"output":"step 1","toolId":"task"},{"toolId":"harness:build-wait","output":"123","state":"waiting"}]
    );
    try testing.expectEqual(original, state.find("task").?.output.ptr);
    try send(&a, id,
        \\[{"toolId":"task","output":"step 1","state":"completed"},{"toolId":"harness:build-wait","state":"waiting","output":"123"}]
    );
    try testing.expectEqualStrings("completed", state.find("task").?.state.?);
    try send(&a, id,
        \\[{"toolId":"harness:build-wait","state":"waiting","output":"123"},{"toolId":"task","output":"step 1","state":"completed"}]
    );
    try testing.expectEqualStrings("harness:build-wait", state.items[0].tool_id);
    try send(&a, id,
        \\[{"toolId":"harness:build-wait","state":"waiting","output":"124"}]
    );
    try testing.expect(state.find("task") == null);
    try testing.expectEqual(@as(?i64, 124), progress.waitingSince(&a, chat));
    try send(&a, id, "[]");
    try testing.expectEqual(@as(usize, 0), state.items.len);
    try testing.expect(progress.waitingSince(&a, chat) == null);
}
