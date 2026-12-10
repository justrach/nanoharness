//! Listen-only CGEventTap for lone Option hold/double-tap and mid-hold
//! Option+Shift lock on macOS. Pure `Lone` state machine is cross-platform and
//! unit-tested everywhere; `Tap` gates CGEventTap calls behind macOS aarch64.
//!
//! Ported from nanowhisper's `tap_mac.zig` (MIT, Copyright (c) 2026 justrach).
const std = @import("std");
const builtin = @import("builtin");

pub const flag_shift: u64 = 1 << 17;
pub const flag_control: u64 = 1 << 18;
pub const flag_option: u64 = 1 << 19;
pub const flag_command: u64 = 1 << 20;
const modifiers = flag_shift | flag_control | flag_option | flag_command;

pub const chord_ms = 300;
pub const lock_ms = 1000;

pub const Event = enum {
    none,
    down,
    up,
    chord,
    lock,
};

pub const Lone = struct {
    flag: u64 = flag_option,
    held: bool = false,
    held_since: i64 = 0,
    dirty: bool = false,

    pub fn flags(l: *Lone, now: u64, now_ms: i64) Event {
        const mods = now & modifiers;
        if (l.dirty) {
            if (mods == 0) l.dirty = false;
            return .none;
        }
        if (!l.held) {
            if (mods != l.flag) return .none;
            l.held = true;
            l.held_since = now_ms;
            return .down;
        }
        if (mods & l.flag == 0) {
            l.held = false;
            l.dirty = mods != 0;
            return .up;
        }
        if (mods == l.flag | flag_shift and l.flag != flag_shift and now_ms - l.held_since >= lock_ms) return .lock;
        if (mods != l.flag) return l.broken(mods);
        return .none;
    }

    pub fn key(l: *Lone, code: u16, now_ms: i64) Event {
        if (!l.held) return .none;
        if ((code == 36 or code == 76) and now_ms - l.held_since >= chord_ms) return .none;
        return l.broken(l.flag);
    }

    pub fn click(l: *Lone, now_ms: i64) Event {
        if (!l.held or now_ms - l.held_since >= chord_ms) return .none;
        return l.broken(l.flag);
    }

    fn broken(l: *Lone, mods: u64) Event {
        l.held = false;
        l.dirty = mods != 0;
        return .chord;
    }
};

pub const Listener = struct {
    ctx: *anyopaque,
    event: *const fn (ctx: *anyopaque, e: Event) void,
    touched: *const fn (ctx: *anyopaque) void,
    now_ms: *const fn (ctx: *anyopaque) i64,
};

const mac_tap = builtin.os.tag == .macos and builtin.cpu.arch == .aarch64;

const mac_c = if (mac_tap) struct {
    const Callback = *const fn (proxy: ?*anyopaque, kind: u32, event: ?*anyopaque, user: ?*anyopaque) callconv(.c) ?*anyopaque;
    extern "c" fn CGEventTapCreate(tap: u32, place: u32, options: u32, mask: u64, callback: Callback, user: ?*anyopaque) ?*anyopaque;
    extern "c" fn CGEventTapEnable(tap: *anyopaque, enable: bool) void;
    extern "c" fn CGEventGetFlags(event: *anyopaque) u64;
    extern "c" fn CGEventGetIntegerValueField(event: *anyopaque, field: u32) i64;
    extern "c" fn CFMachPortCreateRunLoopSource(allocator: ?*anyopaque, port: *anyopaque, order: isize) ?*anyopaque;
    extern "c" fn CFMachPortInvalidate(port: *anyopaque) void;
    extern "c" fn CFRunLoopGetMain() *anyopaque;
    extern "c" fn CFRunLoopAddSource(loop: *anyopaque, source: *anyopaque, mode: *anyopaque) void;
    extern "c" fn CFRunLoopRemoveSource(loop: *anyopaque, source: *anyopaque, mode: *anyopaque) void;
    extern "c" fn CFRelease(ref: *anyopaque) void;
    extern "c" var kCFRunLoopCommonModes: *anyopaque;
} else struct {};

const key_down: u32 = 10;
const flags_changed: u32 = 12;
const left_down: u32 = 1;
const right_down: u32 = 3;
const other_down: u32 = 25;
const disabled_by_timeout: u32 = 0xFFFFFFFE;
const disabled_by_user: u32 = 0xFFFFFFFF;

pub const Tap = struct {
    lone: Lone = .{},
    listener: ?Listener = null,
    port: ?*anyopaque = null,
    source: ?*anyopaque = null,

    pub fn start(t: *Tap, listener: Listener) bool {
        t.listener = listener;
        if (comptime !mac_tap) return false;
        if (t.port != null) return true;
        const mask: u64 = (1 << key_down) | (1 << flags_changed) | (1 << left_down) | (1 << right_down) | (1 << other_down);
        const port = mac_c.CGEventTapCreate(1, 0, 1, mask, &seen, t) orelse return false;
        const source = mac_c.CFMachPortCreateRunLoopSource(null, port, 0) orelse {
            mac_c.CFRelease(port);
            return false;
        };
        mac_c.CFRunLoopAddSource(mac_c.CFRunLoopGetMain(), source, mac_c.kCFRunLoopCommonModes);
        mac_c.CGEventTapEnable(port, true);
        t.port = port;
        t.source = source;
        t.lone = .{ .flag = t.lone.flag };
        return true;
    }

    pub fn stop(t: *Tap) void {
        if (comptime !mac_tap) {
            t.port = null;
            t.source = null;
            return;
        }
        if (t.source) |s| {
            mac_c.CFRunLoopRemoveSource(mac_c.CFRunLoopGetMain(), s, mac_c.kCFRunLoopCommonModes);
            mac_c.CFRelease(s);
        }
        if (t.port) |p| {
            mac_c.CFMachPortInvalidate(p);
            mac_c.CFRelease(p);
        }
        t.port = null;
        t.source = null;
    }

    pub fn running(t: *const Tap) bool {
        return t.port != null;
    }

    fn seen(_: ?*anyopaque, kind: u32, event: ?*anyopaque, user: ?*anyopaque) callconv(.c) ?*anyopaque {
        const t: *Tap = @ptrCast(@alignCast(user.?));
        if (kind == disabled_by_timeout or kind == disabled_by_user) {
            if (t.port) |p| mac_c.CGEventTapEnable(p, true);
            return event;
        }
        const l = t.listener orelse return event;
        const ev = event orelse return event;
        const now = l.now_ms(l.ctx);
        const result: Event = switch (kind) {
            flags_changed => t.lone.flags(mac_c.CGEventGetFlags(ev), now),
            key_down => t.lone.key(@truncate(@as(u64, @bitCast(mac_c.CGEventGetIntegerValueField(ev, 9)))), now),
            else => t.lone.click(now),
        };
        if (kind != flags_changed) l.touched(l.ctx);
        if (result != .none) l.event(l.ctx, result);
        return event;
    }
};

const expectEqual = std.testing.expectEqual;

test "dictation tap: Option alone goes down and up" {
    var l: Lone = .{};
    try expectEqual(Event.down, l.flags(flag_option, 0));
    try expectEqual(Event.none, l.flags(flag_option, 50));
    try expectEqual(Event.up, l.flags(0, 900));
    try expectEqual(Event.down, l.flags(flag_option | (1 << 16), 1000));
    try expectEqual(Event.up, l.flags(1 << 16, 2000));
}

test "dictation tap: Option chords and late Return/click rules" {
    var l: Lone = .{};
    try expectEqual(Event.down, l.flags(flag_option, 0));
    try expectEqual(Event.chord, l.key(123, 80));
    try expectEqual(Event.none, l.flags(0, 200));

    try expectEqual(Event.none, l.flags(flag_shift, 300));
    try expectEqual(Event.none, l.flags(flag_shift | flag_option, 350));
    try expectEqual(Event.none, l.flags(0, 400));

    try expectEqual(Event.down, l.flags(flag_option, 500));
    try expectEqual(Event.chord, l.flags(flag_option | flag_command, 560));
    try expectEqual(Event.none, l.flags(flag_option, 600));
    try expectEqual(Event.none, l.flags(0, 650));

    try expectEqual(Event.down, l.flags(flag_option, 700));
    try expectEqual(Event.chord, l.click(760));
    _ = l.flags(0, 800);
    try expectEqual(Event.down, l.flags(flag_option, 1000));
    try expectEqual(Event.none, l.click(1500));
    try expectEqual(Event.none, l.key(36, 1600));
    try expectEqual(Event.chord, l.key(0, 1700));
}

test "dictation tap: Shift well into hold triggers lock" {
    var l: Lone = .{};
    try expectEqual(Event.down, l.flags(flag_option, 0));
    try expectEqual(Event.lock, l.flags(flag_option | flag_shift, 4000));
    try expectEqual(Event.none, l.flags(flag_option, 4200));
    try expectEqual(Event.up, l.flags(0, 5000));

    try expectEqual(Event.down, l.flags(flag_option, 6000));
    try expectEqual(Event.lock, l.flags(flag_option | flag_shift, 8000));
    try expectEqual(Event.up, l.flags(flag_shift, 8300));
    try expectEqual(Event.none, l.flags(0, 8400));

    try expectEqual(Event.down, l.flags(flag_option, 9000));
    try expectEqual(Event.chord, l.flags(flag_option | flag_shift, 9200));
}
