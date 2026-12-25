//! WCAG contrast of colours as drawn on an opaque surface.
const std = @import("std");
const ui = @import("nanoui").ui;
const ux = @import("ux_rules.zig").DesignCanvas;

fn channelLuminance(c: f32) f32 {
    const v = std.math.clamp(c, 0.0, 1.0);
    return if (v <= 0.03928) v / 12.92 else std.math.pow(f32, (v + 0.055) / 1.055, 2.4);
}

/// Relative luminance scaled to `0..10000` for integer Lean-matched WCAG checks.
pub fn relativeLuminance10000(col: ui.Color) u32 {
    const l = 0.2126 * channelLuminance(col.r) +
        0.7152 * channelLuminance(col.g) +
        0.0722 * channelLuminance(col.b);
    return @intFromFloat(std.math.clamp(@round(l * 10000.0), 0.0, 10000.0));
}

/// Composite `top` over the opaque colour beneath it.
pub fn over(top: ui.Color, under: ui.Color) ui.Color {
    const a = std.math.clamp(top.a, 0.0, 1.0);
    return .{
        .r = top.r * a + under.r * (1 - a),
        .g = top.g * a + under.g * (1 - a),
        .b = top.b * a + under.b * (1 - a),
        .a = 1,
    };
}

/// `passed` means at least 4.5:1, WCAG AA for normal text.
pub fn measure(fg: ui.Color, bg: ui.Color) struct { ratio_x100: u32, passed: bool } {
    const l_bg = relativeLuminance10000(bg);
    const l_fg = relativeLuminance10000(over(fg, bg));
    return .{
        .ratio_x100 = ux.contrastRatioX100(l_bg, l_fg),
        .passed = ux.meetsWcagAA(l_bg, l_fg, false),
    };
}

test "contrast accounts for the foreground's opacity" {
    const solid = measure(ui.Color.black, ui.Color.white);
    try std.testing.expectEqual(@as(u32, 2100), solid.ratio_x100);
    try std.testing.expect(solid.passed);
    const clear = measure(ui.Color.black.alpha(0), ui.Color.white);
    try std.testing.expectEqual(@as(u32, 100), clear.ratio_x100);
    try std.testing.expect(!clear.passed);
}
