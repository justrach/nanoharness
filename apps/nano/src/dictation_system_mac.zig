//! macOS Accessibility check/prompt, synthetic Cmd+V paste, frontmost-app
//! detection, sound cues, and Translation Language Settings navigation.
//! Only imported on Apple Silicon macOS.
//!
//! Ported from nanowhisper's `system_mac.zig` (MIT, Copyright (c) 2026 justrach).
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;

extern "c" fn AXIsProcessTrusted() bool;
extern "c" fn AXIsProcessTrustedWithOptions(options: ?objc.Object) bool;
extern "c" var kAXTrustedCheckOptionPrompt: objc.Object;

extern "c" fn CGEventSourceCreate(state: i32) ?*anyopaque;
extern "c" fn CGEventCreateKeyboardEvent(source: ?*anyopaque, key: u16, down: bool) ?*anyopaque;
extern "c" fn CGEventSetFlags(event: *anyopaque, flags: u64) void;
extern "c" fn CGEventPost(tap: u32, event: *anyopaque) void;
extern "c" fn CFRelease(ref: *anyopaque) void;

pub fn accessibility() bool {
    return AXIsProcessTrusted();
}

pub fn askAccessibility() void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const yes = objc.msg(objc.Object, objc.class("NSNumber"), "numberWithBool:", .{objc.YES});
    const options = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionaryWithObject:forKey:", .{ yes, kAXTrustedCheckOptionPrompt });
    _ = AXIsProcessTrustedWithOptions(options);
}

pub fn openMicrophoneSettings() void {
    _ = nanoui.shell.openUrl("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone");
}

pub fn openAccessibilitySettings() void {
    _ = nanoui.shell.openUrl("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility");
}

pub fn openTranslationSettings() void {
    if (!nanoui.shell.openUrl("x-apple.systempreferences:com.apple.Localization-Settings.extension")) {
        _ = nanoui.shell.openUrl("x-apple.systempreferences:com.apple.preference.general");
    }
}

/// True when CodeGraff itself is currently the active frontmost application.
pub fn frontmostAppIsSelf() bool {
    const pool = objc.Pool.push();
    defer pool.pop();
    const ws = objc.msg(?objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{}) orelse return false;
    const front = objc.msg(?objc.Object, ws, "frontmostApplication", .{}) orelse return false;
    const pid = objc.msg(i32, front, "processIdentifier", .{});
    return pid == std.c.getpid();
}

/// Sends synthetic Cmd+V to the frontmost application. Caller checks `accessibility()`.
pub fn pressPaste() void {
    const v: u16 = 9; // kVK_ANSI_V
    const command: u64 = 0x100000; // kCGEventFlagMaskCommand
    const source = CGEventSourceCreate(1); // kCGEventSourceStateHIDSystemState
    defer if (source) |s| CFRelease(s);
    for ([_]bool{ true, false }) |down| {
        const event = CGEventCreateKeyboardEvent(source, v, down) orelse return;
        defer CFRelease(event);
        CGEventSetFlags(event, command);
        CGEventPost(0, event); // kCGHIDEventTap
    }
}

/// Plays one of macOS's named system sounds ("Tink", "Pop", "Basso").
pub fn playSound(name: []const u8) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    const s = objc.msg(?objc.Object, objc.class("NSSound"), "soundNamed:", .{objc.nsString(name)}) orelse return;
    _ = objc.msg(objc.BOOL, s, "play", .{});
}
