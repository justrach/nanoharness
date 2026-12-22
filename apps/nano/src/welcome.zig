//! Artwork and draft starters for first-run setup and the new conversation canvas.
const ui = @import("nanoui").ui;
const motion = @import("art_motion.zig");

pub const Motif = enum { crane, fox, bridge, bell, voice, boat, plane };

/// A fixed set of sizes keeps the image cache bounded during window resizes.
pub fn illustration(c: *ui.Context, motif: Motif, size: enum { compact, thumbnail, small, medium, large }) bool {
    const width: f32 = switch (size) {
        .compact => 48,
        .thumbnail => 84,
        .small => 180,
        .medium => 228,
        .large => 300,
    };
    // Tie the cache key to the asset so going Back restores the right scene.
    switch (motif) {
        // The Option key shortcut uses the square origami key at its native scale.
        .voice => {
            const side: f32 = @min(width, if (size == .thumbnail) @as(f32, 68) else 128);
            return motion.picture(c, .recovery, .{
                .key = "welcome-voice",
                .source = .{ .encoded = @embedFile("art/recovery-key.png") },
                .max_width = side,
                .max_height = side,
                .radius = 0,
                .scale = 1,
            });
        },
        inline else => |tag| {
            const name = "welcome-" ++ @tagName(tag);
            return motion.picture(c, if (tag == .plane) .flight else .welcome, .{
                .key = name,
                .source = .{ .encoded = @embedFile("art/" ++ name ++ ".png") },
                .max_width = width,
                .max_height = width * 2 / 3,
                .radius = 0,
                .scale = 2,
            });
        },
    }
}

/// A starter replaces the composer, so only offer it on a blank draft.
pub fn canStartDraft(a: *const @import("app.zig").App) bool {
    return a.composer.text().len == 0 and @import("app_attachments.zig").count(a) == 0;
}
