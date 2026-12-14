//! Global kill-switch hot key: ⌃⌥⌘. (period), heard wherever focus is.
//! Uses Carbon's event dispatcher (needs no Accessibility permission and
//! arrives on the main thread). Cleans up both the hot key and event handler
//! in `deinit`.
const std = @import("std");

const EventTypeSpec = extern struct { class: u32, kind: u32 };
const HotKeyID = extern struct { signature: u32, id: u32 };
const Handler = *const fn (next: ?*anyopaque, event: ?*anyopaque, user: ?*anyopaque) callconv(.c) i32;

extern "c" fn GetEventDispatcherTarget() *anyopaque;
extern "c" fn InstallEventHandler(target: *anyopaque, handler: Handler, n: usize, list: [*]const EventTypeSpec, user: ?*anyopaque, out: ?*?*anyopaque) i32;
extern "c" fn RemoveEventHandler(ref: *anyopaque) i32;
extern "c" fn RegisterEventHotKey(code: u32, modifiers: u32, id: HotKeyID, target: *anyopaque, options: u32, out: *?*anyopaque) i32;
extern "c" fn UnregisterEventHotKey(ref: *anyopaque) i32;

const keyboard_class: u32 = 0x6b657962; // 'keyb'
const hot_key_pressed: u32 = 5;
const cmd: u32 = 0x100;
const option: u32 = 0x800;
const control: u32 = 0x1000;
const period: u32 = 47;

pub const label = "⌃⌥⌘.";

pub const HotKey = struct {
    ref: ?*anyopaque = null,
    handler_ref: ?*anyopaque = null,
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque) void,

    /// Registers the global stop hot key; `hk` must stay pinned in memory.
    pub fn register(hk: *HotKey) bool {
        const target = GetEventDispatcherTarget();
        const spec = [_]EventTypeSpec{.{ .class = keyboard_class, .kind = hot_key_pressed }};
        if (InstallEventHandler(target, pressed, 1, &spec, hk, &hk.handler_ref) != 0) {
            hk.handler_ref = null;
            return false;
        }
        if (RegisterEventHotKey(period, cmd | option | control, .{ .signature = 0x6e637561, .id = 1 }, target, 0, &hk.ref) != 0) {
            if (hk.handler_ref) |h| _ = RemoveEventHandler(h);
            hk.handler_ref = null;
            hk.ref = null;
            return false;
        }
        return true;
    }

    pub fn deinit(hk: *HotKey) void {
        if (hk.ref) |r| _ = UnregisterEventHotKey(r);
        hk.ref = null;
        if (hk.handler_ref) |h| _ = RemoveEventHandler(h);
        hk.handler_ref = null;
    }

    fn pressed(_: ?*anyopaque, _: ?*anyopaque, user: ?*anyopaque) callconv(.c) i32 {
        const hk: *HotKey = @ptrCast(@alignCast(user orelse return 0));
        hk.func(hk.ctx);
        return 0;
    }
};
