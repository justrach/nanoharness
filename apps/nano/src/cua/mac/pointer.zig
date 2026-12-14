//! Whether the click Harness is handling came from a person's mouse or trackpad.
//! Turning a CUA switch ON only counts for a real hardware click, so a program
//! posting mouse events can't press Allow. Consumes & resets state on each check
//! via `cua/pointer.zig`'s `Tracker.consumeReal()`.
const std = @import("std");
const objc = @import("nanoui").objc;
const tracker_mod = @import("../pointer.zig");

extern "c" fn CGEventGetIntegerValueField(ev: *anyopaque, field: u32) i64;

const field_source_pid: u32 = 41;
const field_source_state: u32 = 45;

const left_down: usize = 1 << 1;
const left_up: usize = 1 << 2;
const type_left_down: usize = 1;

var tracker: tracker_mod.Tracker = .{};
var watching = false;

pub fn isHardware(source_pid: i64, source_state: i64) bool {
    return tracker_mod.Tracker.isHardware(source_pid, source_state);
}

/// Whether the press and release just handled were both from real hardware.
/// Resets tracker flags so stale hardware state never lingers. Main thread only.
pub fn real() bool {
    return tracker.consumeReal();
}

fn note(event: objc.Object) void {
    const cg = objc.msg(?*anyopaque, event, "CGEvent", .{});
    const source_pid: i64 = if (cg) |e| CGEventGetIntegerValueField(e, field_source_pid) else -1;
    const source_state: i64 = if (cg) |e| CGEventGetIntegerValueField(e, field_source_state) else 0;
    if (objc.msg(usize, event, "type", .{}) == type_left_down) {
        tracker.noteDown(source_pid, source_state);
    } else {
        tracker.noteUp(source_pid, source_state);
    }
}

const Descriptor = extern struct { reserved: usize = 0, size: usize };

const Monitor = extern struct {
    isa: *anyopaque,
    flags: i32 = 0,
    reserved: i32 = 0,
    invoke: *const fn (*const Monitor, objc.Object) callconv(.c) objc.Object,
    descriptor: *const Descriptor,
};

const descriptor: Descriptor = .{ .size = @sizeOf(Monitor) };
extern "c" var _NSConcreteStackBlock: opaque {};

fn seen(_: *const Monitor, event: objc.Object) callconv(.c) objc.Object {
    note(event);
    return event;
}

/// Starts watching this process's clicks before its windows handle them.
pub fn watch() void {
    if (watching) return;
    watching = true;
    var block: Monitor = .{ .isa = @ptrCast(&_NSConcreteStackBlock), .invoke = seen, .descriptor = &descriptor };
    const monitor = objc.msg(?objc.Object, objc.class("NSEvent"), "addLocalMonitorForEventsMatchingMask:handler:", .{ left_down | left_up, @as(*anyopaque, @ptrCast(&block)) });
    if (monitor) |m| _ = objc.retain(m);
}
