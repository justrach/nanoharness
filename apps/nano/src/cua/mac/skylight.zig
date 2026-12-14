//! Runtime-resolved SkyLight helpers for routing mouse events to background
//! windows and making a window key without raising it.
const std = @import("std");
const cf = @import("cf.zig");

extern "c" fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;
extern "c" fn dlsym(handle: ?*anyopaque, name: [*:0]const u8) ?*anyopaque;
extern "c" fn CGEventPostToPid(pid: i32, ev: *anyopaque) void;
extern "c" fn CGEventSetIntegerValueField(ev: *anyopaque, field: u32, value: i64) void;

const rtld_default: ?*anyopaque = @ptrFromInt(@as(usize, @bitCast(@as(isize, -2))));
const rtld_lazy: c_int = 1;

const Api = struct {
    post_to_pid: ?*const fn (pid: i32, ev: *anyopaque) callconv(.c) void = null,
    set_window_location: ?*const fn (ev: *anyopaque, at: cf.CGPoint) callconv(.c) void = null,
    post_record: ?*const fn (psn: *const [8]u8, record: *const [record_size]u8) callconv(.c) i32 = null,
    process_for_pid: ?*const fn (pid: i32, psn: *[8]u8) callconv(.c) i32 = null,
};

var api: Api = .{};
var loaded = false;

fn get() *const Api {
    if (loaded) return &api;
    loaded = true;
    _ = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", rtld_lazy);
    api = .{
        .post_to_pid = @ptrCast(@alignCast(dlsym(rtld_default, "SLEventPostToPid"))),
        .set_window_location = @ptrCast(@alignCast(dlsym(rtld_default, "CGEventSetWindowLocation"))),
        .post_record = @ptrCast(@alignCast(dlsym(rtld_default, "SLPSPostEventRecordTo"))),
        .process_for_pid = @ptrCast(@alignCast(dlsym(rtld_default, "GetProcessForPID"))),
    };
    return &api;
}

pub fn post(pid: i32, ev: *anyopaque) void {
    if (get().post_to_pid) |f| return f(pid, ev);
    CGEventPostToPid(pid, ev);
}

pub fn setWindowLocation(ev: *anyopaque, x: f64, y: f64) void {
    if (get().set_window_location) |f| f(ev, .{ .x = x, .y = y });
}

pub fn setField(ev: *anyopaque, field: u32, value: i64) void {
    CGEventSetIntegerValueField(ev, field, value);
}

const record_size = 0xF8;

pub fn focusRecord(window: u32) [record_size]u8 {
    var r: [record_size]u8 = @splat(0);
    r[0x04] = record_size;
    r[0x08] = 0x0D;
    std.mem.writeInt(u32, r[0x3C..0x40], window, .little);
    r[0x8A] = 0x01;
    return r;
}

pub fn focusWindow(pid: i32, window: u32) bool {
    const a = get();
    const send = a.post_record orelse return false;
    const psn_of = a.process_for_pid orelse return false;
    var psn: [8]u8 = undefined;
    if (psn_of(pid, &psn) != 0) return false;
    const record = focusRecord(window);
    return send(&psn, &record) == 0;
}
