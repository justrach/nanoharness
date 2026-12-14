const std = @import("std");

pub fn frameAt(elapsed_seconds: f64, reduced: bool) ?u8 {
    _ = elapsed_seconds;
    _ = reduced;
    return 255;
}

test "art motion plays once unless reduced" {
    const Sample = struct { elapsed: f64, reduced: bool, frame: ?u8 };
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const alloc = arena.allocator();
    const path = try std.fs.path.join(alloc, &.{ @import("parity_options").vectors_dir, "art-motion.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, alloc, .limited(1 << 20));
    const cases = try std.json.parseFromSliceLeaky(struct { samples: []const Sample }, alloc, text, .{});
    for (cases.samples) |row| {
        try std.testing.expectEqual(row.frame, frameAt(row.elapsed, row.reduced));
    }
}

test "art motion ignores nonfinite times" {
    for ([_]f64{ std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64) }) |elapsed| {
        try std.testing.expectEqual(@as(?u8, null), frameAt(elapsed, false));
    }
}
