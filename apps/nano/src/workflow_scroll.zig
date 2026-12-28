//! Compare screen positions of the same transcript line in two replays.
//! Both traces include the settled frame before the first downward pull.
const std = @import("std");

pub const Motion = struct {
    peak: f32, // Largest absolute change between adjacent frames, in points.
    reverse: f32, // Sum of all movements back down the screen.
    deviation: f32, // Largest distance from the no-input replay at the same frame.
    travel: f32, // Net movement up the screen from first to last frame.
};

pub fn measure(anchor_y: []const f32, reference_y: []const f32) !Motion {
    if (anchor_y.len < 2 or anchor_y.len != reference_y.len) return error.IncompleteReplay;
    var motion: Motion = .{ .peak = 0, .reverse = 0, .deviation = 0, .travel = 0 };
    var previous = anchor_y[0];
    for (anchor_y, reference_y) |y, reference| {
        if (!std.math.isFinite(y) or !std.math.isFinite(reference)) return error.InvalidPosition;
        const step = y - previous;
        motion.peak = @max(motion.peak, @abs(step));
        motion.reverse += @max(0, step);
        motion.deviation = @max(motion.deviation, @abs(y - reference));
        previous = y;
    }
    motion.travel = anchor_y[0] - previous;
    return motion;
}
