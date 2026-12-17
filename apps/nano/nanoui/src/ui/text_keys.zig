//! Canonical cache keys for the two text systems. Hash complete words
//! instead of streaming one field at a time through std.hash.autoHash.
const std = @import("std");
const types = @import("types.zig");
const hash = std.hash.Wyhash.hash;

const Flags = packed struct(u32) {
    weight: u4,
    mono: bool,
    italic: bool,
    system: bool,
    tabular: bool,
    rounded: bool,
    serif: bool,
    ligatures: bool,
    has_at: bool,
    reserved: u20 = 0,
};

fn flags(style: types.TextStyle, comptime apple: bool, comptime run: bool) Flags {
    return .{
        .weight = @backingInt(style.weight),
        .mono = style.mono,
        .italic = style.italic,
        .system = style.system_font,
        .tabular = (apple or run) and style.tabular,
        .rounded = apple and (run or !style.mono) and style.rounded,
        .serif = apple and (run or !style.mono) and style.serif,
        .ligatures = apple and run and style.ligatures,
        .has_at = apple and if (style.family) |f| std.mem.indexOfScalar(u8, f, '@') != null else false,
    };
}

pub const Font = struct {
    family: u64,
    size: u32,
    flags: Flags,
    css_weight: u16,
    stretch: u16,
    reserved: u32 = 0,
};

pub fn font(style: types.TextStyle, comptime apple: bool) Font {
    return .{
        .family = if (style.family) |f| hash(0x66, f) else 0,
        .size = @bitCast(style.size),
        .flags = flags(style, apple, false),
        .css_weight = style.css_weight,
        .stretch = style.stretch,
    };
}

// Include the shaping options that don't affect font selection. Keep the
// caller's seed (wrap width, spans, etc.) and the family and text delimited.
pub fn layout(s: []const u8, style: types.TextStyle, extra: u64, comptime apple: bool) u64 {
    const options = flags(style, apple, true);
    const factors = [5]u32{
        @bitCast(style.size),
        @bitCast(style.mono_scale),
        @bitCast(style.tracking),
        @bitCast(options),
        @as(u32, style.css_weight) << 16 | style.stretch,
    };
    const seed = hash(extra, std.mem.asBytes(&factors));
    const id = hash(if (style.family) |f| hash(seed, f) else seed, s);
    // CoreText's evictScopedLayouts recognizes registered families by this bit.
    return if (apple) (id & ~@as(u64, 1)) | @intFromBool(options.has_at) else id;
}

test "harness render font keys have no padding and retain the full weight range" {
    try std.testing.expect(std.meta.hasUniqueRepresentation(Font));
    try std.testing.expect(!std.meta.eql(font(.{ .weight = .black }, true), font(.{}, true)));
    try std.testing.expect(!std.meta.eql(font(.{ .stretch = 125 }, false), font(.{}, false)));
    try std.testing.expect(!std.meta.eql(font(.{ .css_weight = 810 }, true), font(.{ .css_weight = 298 }, true)));
}

test "harness render scoped font eviction uses the same marker for fonts and layouts" {
    for ([_][]const u8{ "Body", "@Body", "System, @Heading" }, 0..) |family, i| {
        const style: types.TextStyle = .{ .family = family };
        try std.testing.expectEqual(i != 0, font(style, true).flags.has_at);
        try std.testing.expectEqual(i != 0, layout("test", style, 0, true) & 1 != 0);
    }
}
