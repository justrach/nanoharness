//! Synthetic screen coordinates, in points. Y increases down the screen.
const std = @import("std");
const testing = std.testing;
const measure = @import("workflow_scroll.zig").measure;

test "workflow scroll catches a completed reply jumping and settling between pulls" {
    const still: [7]f32 = @splat(612);
    const actual = [_]f32{ 612, 605, 609, 612, 612, 612, 612 };
    const motion = try measure(&actual, &still);
    try testing.expectEqual(@as(f32, 7), motion.peak);
    try testing.expectEqual(@as(f32, 7), motion.reverse);
    try testing.expectEqual(@as(f32, 7), motion.deviation);
    try testing.expectEqual(@as(f32, 0), motion.travel);
}

test "workflow scroll counts repeated subpoint reversals throughout a long stream" {
    const natural = [_]f32{ 574, 569, 569, 564, 564, 559, 559, 554, 554 };
    const actual = [_]f32{ 574, 569, 569.5, 564, 564.5, 559, 559.5, 554, 554 };
    const motion = try measure(&actual, &natural);
    try testing.expectEqual(@as(f32, 5.5), motion.peak);
    try testing.expectEqual(@as(f32, 1.5), motion.reverse);
    try testing.expectEqual(@as(f32, 0.5), motion.deviation);
    try testing.expectEqual(@as(f32, 20), motion.travel);
}

test "workflow scroll accepts a short stream filling the viewport before following" {
    const natural = [_]f32{ 510, 510, 510, 510, 509, 506, 502, 497, 491, 484 };
    const motion = try measure(&natural, &natural);
    try testing.expectEqual(@as(f32, 7), motion.peak);
    try testing.expectEqual(@as(f32, 0), motion.reverse);
    try testing.expectEqual(@as(f32, 0), motion.deviation);
    try testing.expectEqual(@as(f32, 26), motion.travel);
}

test "workflow scroll detects a narrow tool row arriving one frame early" {
    // Both traces glide up 39 points with the same peak and no reversal.
    const natural = [_]f32{ 552, 552, 549, 543, 534, 525, 519, 515, 513 };
    const actual = [_]f32{ 552, 549, 543, 534, 525, 519, 515, 513, 513 };
    const motion = try measure(&actual, &natural);
    try testing.expectEqual(@as(f32, 9), motion.peak);
    try testing.expectEqual(@as(f32, 0), motion.reverse);
    try testing.expectEqual(@as(f32, 9), motion.deviation);
    try testing.expectEqual(@as(f32, 39), motion.travel);
}

test "workflow scroll rejects missing frames instead of reporting no jitter" {
    const pair = [_]f32{ 540, 540 };
    try testing.expectError(error.IncompleteReplay, measure(&.{}, &.{}));
    try testing.expectError(error.IncompleteReplay, measure(pair[0..1], pair[0..1]));
    try testing.expectError(error.IncompleteReplay, measure(&pair, &.{ 540, 540, 540 }));
    try testing.expectError(error.IncompleteReplay, measure(&.{ 540, 540, 540 }, &pair));
}

test "workflow scroll rejects nonfinite positions in either replay" {
    const still = [_]f32{ 500, 500, 500 };
    for ([_]f32{ std.math.nan(f32), std.math.inf(f32), -std.math.inf(f32) }) |invalid| {
        for (0..still.len) |i| {
            var broken = still;
            broken[i] = invalid;
            try testing.expectError(error.InvalidPosition, measure(&broken, &still));
            try testing.expectError(error.InvalidPosition, measure(&still, &broken));
        }
    }
}
