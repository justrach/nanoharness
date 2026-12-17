const std = @import("std");
const ui = @import("nanoui").ui;
const tracks = @import("art/tracks.zig");
const kit = @import("view_kit.zig");

pub const Scene = enum { welcome, flight, recovery };

pub fn frameAt(elapsed_seconds: f64, reduced: bool) ?u8 {
    if (reduced or !std.math.isFinite(elapsed_seconds) or elapsed_seconds < 0 or elapsed_seconds >= 1.2) return null;
    return @intFromFloat(elapsed_seconds * 30);
}

const Playback = struct {
    last: ?u64 = null,
    start: ?f64 = null,
    artwork: u64 = 0,

    fn sample(s: *Playback, frame: u64, now: f64, artwork: u64, reduced: bool) ?u8 {
        if (s.last == null or frame -% s.last.? > 1 or s.artwork != artwork) {
            s.artwork = artwork;
            s.start = now;
        }
        s.last = frame;
        const sample_frame = frameAt(now - (s.start orelse return null), reduced);
        if (sample_frame == null) s.start = null;
        return sample_frame;
    }
};

/// The image alone sizes the box. Its cache entry, semantics and hit area
/// stay constant while the decorative canvas comes and goes.
pub fn picture(c: *ui.Context, scene: Scene, opts: ui.ImageOptions) bool {
    const box = ui.div(c).clip();
    defer box.end();
    if (!ui.image(c, opts)) return false;
    const state = c.state(Playback, "paper-motion");
    const im = c.node(c.node(box.index).first_child);
    const frame = state.sample(c.frame, c.time, im.content.image.key, c.reduced_motion or c.reduce_motion) orelse return true;
    if (!kit.loaderOnScreen(c)) return true;
    const w = im.style.width.px;
    const h = im.style.height.px;
    const overlay = ui.canvas(c, .{ .absolute = true, .width = .fill, .height = .fill });
    const layers: []const tracks.Track = switch (scene) {
        .welcome => &tracks.welcome,
        .flight => &tracks.flight,
        .recovery => &tracks.recovery,
    };
    const width: f32 = if (scene == .recovery) 200 else 300;
    for (layers) |layer| draw(overlay, layer, @floatFromInt(frame), w / width, h / 200);
    c.frameIn(1.0 / 30.0);
    return true;
}

fn draw(canvas: *ui.Canvas, layer: tracks.Track, t: f32, sx: f32, sy: f32) void {
    // [frame, x, y, scale, opacity] in the source composition's coordinates.
    for (layer.keys[1..], layer.keys[0 .. layer.keys.len - 1]) |b, a| {
        if (t < a[0] or t >= b[0]) continue;
        const f = (t - a[0]) / (b[0] - a[0]);
        const scale = std.math.lerp(a[3], b[3], f);
        const opacity = std.math.lerp(a[4], b[4], f);
        if (opacity <= 0 or scale <= 0) return;
        const x = std.math.lerp(a[1], b[1], f);
        const y = std.math.lerp(a[2], b[2], f);
        var points: [8]ui.Point = undefined;
        for (layer.vertices, 0..) |v, i| points[i] = .{
            .x = sx * (x + v[0] * scale),
            .y = sy * (y + v[1] * scale),
        };
        canvas.fill(points[0..layer.vertices.len], ui.Color.hex(layer.rgb).alpha(opacity));
        return;
    }
}

test "art motion stays settled across refreshes and restarts only for a new appearance" {
    var run: Playback = .{};
    try std.testing.expectEqual(@as(?u8, 0), run.sample(1, 0, 10, false));
    try std.testing.expectEqual(@as(?u8, 15), run.sample(2, 0.5, 10, false));
    try std.testing.expectEqual(@as(?u8, 15), run.sample(2, 0.5, 10, false));
    try std.testing.expectEqual(@as(?u8, null), run.sample(3, 0.6, 10, true));
    try std.testing.expectEqual(@as(?u8, null), run.sample(4, 0.7, 10, false));
    try std.testing.expectEqual(@as(?u8, 0), run.sample(5, 1, 11, false));
    try std.testing.expectEqual(@as(?u8, null), run.sample(6, 2.5, 11, false));
    try std.testing.expectEqual(@as(?u8, 0), run.sample(8, 3, 11, false));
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
