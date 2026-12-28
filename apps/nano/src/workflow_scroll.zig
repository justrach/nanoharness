//! Compare screen positions of the same transcript line in two replays.
//! Both traces include the settled frame before the first downward pull.
pub const Motion = struct {
    peak: f32, // Largest absolute change between adjacent frames, in points.
    reverse: f32, // Sum of all movements back down the screen.
    deviation: f32, // Largest distance from the no-input replay at the same frame.
    travel: f32, // Net movement up the screen from first to last frame.
};

pub fn measure(anchor_y: []const f32, reference_y: []const f32) !Motion {
    _ = anchor_y;
    _ = reference_y;
    return error.Unimplemented;
}
