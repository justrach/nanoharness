//! Clear, borderless, non-activating HUD panel above all Spaces and full-screen
//! apps during system-wide dictation.
//!
//! Ported from nanowhisper's `windows_mac.zig` (MIT, Copyright (c) 2026 justrach).
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const hud = @import("dictation_hud.zig");

pub fn makeHud(app: *nanoui.App, h: *hud.Hud) !*nanoui.Window {
    const w = try app.newWindow(.{
        .width = hud.width,
        .height = hud.height,
        .min_width = hud.width,
        .min_height = hud.height,
        .visible = false,
        .resizable = false,
        .decorations = false,
        .kind = .panel,
        .non_activating = true,
        .level = .status,
        .all_spaces = true,
        .stationary = true,
        .ignores_mouse = true,
        .skip_taskbar = true,
        .hides_on_deactivate = false,
        .theme = .dark_theme,
        .content = .{ .view = .init(h, hud.Hud.view) },
    });
    const pool = objc.Pool.push();
    defer pool.pop();
    objc.msg(void, w.nswindow, "setOpaque:", .{objc.NO});
    objc.msg(void, w.nswindow, "setBackgroundColor:", .{objc.msg(objc.Object, objc.class("NSColor"), "clearColor", .{})});
    objc.msg(void, w.nswindow, "setHasShadow:", .{objc.NO});
    if (w.surface) |s| s.setTransparent(true);
    return w;
}

pub fn placeHud(w: *nanoui.Window, bottom: bool) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const screen = objc.msg(?objc.Object, objc.class("NSScreen"), "mainScreen", .{}) orelse return;
    const frame = objc.msg(objc.CGRect, screen, "frame", .{});
    const visible = objc.msg(objc.CGRect, screen, "visibleFrame", .{});
    const screens = objc.msg(objc.Object, objc.class("NSScreen"), "screens", .{});
    const primary = objc.msg(objc.Object, screens, "objectAtIndex:", .{@as(objc.NSUInteger, 0)});
    const primary_h = objc.msg(objc.CGRect, primary, "frame", .{}).size.height;
    const at = place(frame, visible, primary_h, bottom);
    w.setPosition(at[0], at[1]);
}

pub fn place(frame: objc.CGRect, visible: objc.CGRect, primary_height: f64, bottom: bool) [2]f64 {
    const x = frame.origin.x + (frame.size.width - hud.width) / 2;
    const top = primary_height - (visible.origin.y + visible.size.height);
    const low = primary_height - visible.origin.y;
    return .{ x, if (bottom) low - hud.height - 12 else top - 8 };
}

pub fn showHud(w: *nanoui.Window) void {
    objc.msg(void, w.nswindow, "orderFrontRegardless", .{});
    if (w.surface) |s| s.occlusionChanged();
}

test "dictation hud mac: centered under menu bar or above Dock" {
    const frame: objc.CGRect = .{ .size = .{ .width = 1512, .height = 982 } };
    const visible: objc.CGRect = .{ .origin = .{ .y = 70 }, .size = .{ .width = 1512, .height = 874 } };
    const top = place(frame, visible, 982, false);
    try std.testing.expectEqual(@as(f64, (1512 - hud.width) / 2), top[0]);
    try std.testing.expectEqual(@as(f64, 30), top[1]);
    const low = place(frame, visible, 982, true);
    try std.testing.expectEqual(@as(f64, 982 - 70 - hud.height - 12), low[1]);
}
