//! An app's main window and discoverable window owners from the window server's
//! list (`CGWindowListCopyWindowInfo`), which needs no permission for PIDs,
//! owner names, layers, and frames.
const std = @import("std");
const cf = @import("cf.zig");
const rules = @import("../rules.zig");

extern "c" fn CGWindowListCopyWindowInfo(option: u32, relative_to: u32) ?cf.CFArrayRef;
extern "c" fn CGRectMakeWithDictionaryRepresentation(dict: cf.CFDictionaryRef, rect: *cf.CGRect) bool;
extern "c" fn CFDictionaryGetValue(dict: cf.CFDictionaryRef, key: *const anyopaque) ?*anyopaque;
extern "c" const kCGWindowNumber: cf.CFStringRef;
extern "c" const kCGWindowOwnerPID: cf.CFStringRef;
extern "c" const kCGWindowOwnerName: cf.CFStringRef;
extern "c" const kCGWindowLayer: cf.CFStringRef;
extern "c" const kCGWindowBounds: cf.CFStringRef;
extern "c" const kCGWindowIsOnscreen: cf.CFStringRef;

const exclude_desktop: u32 = 16;
const number_sint64: cf.CFIndex = 4;

pub const Window = struct {
    id: u32,
    frame: cf.CGRect,
    onscreen: bool = true,
};

/// Which of two windows is the app's main one: what is on screen before what
/// isn't, then the largest (browsers keep toolbars in slim windows of their own).
pub fn better(a: Window, b: Window) bool {
    if (a.onscreen != b.onscreen) return a.onscreen;
    return a.frame.size.width * a.frame.size.height > b.frame.size.width * b.frame.size.height;
}

/// Whether it's big enough to be a window someone works in.
pub fn sizedLikeAWindow(w: Window) bool {
    return w.frame.size.width >= 100 and w.frame.size.height >= 40;
}

fn int(v: ?*anyopaque) ?i64 {
    const x = v orelse return null;
    if (cf.CFGetTypeID(x) != cf.CFNumberGetTypeID()) return null;
    var n: i64 = 0;
    return if (cf.CFNumberGetValue(@ptrCast(x), number_sint64, &n)) n else null;
}

fn read(d: cf.CFDictionaryRef, pid: i32) ?Window {
    if (int(CFDictionaryGetValue(d, kCGWindowOwnerPID)) != pid) return null;
    if (int(CFDictionaryGetValue(d, kCGWindowLayer)) != 0) return null;
    var w: Window = .{ .id = @intCast(int(CFDictionaryGetValue(d, kCGWindowNumber)) orelse return null), .frame = .{} };
    const bounds = CFDictionaryGetValue(d, kCGWindowBounds) orelse return null;
    if (!CGRectMakeWithDictionaryRepresentation(@ptrCast(bounds), &w.frame)) return null;
    if (w.frame.size.width < 2 or w.frame.size.height < 2) return null;
    w.onscreen = cf.boolean(CFDictionaryGetValue(d, kCGWindowIsOnscreen)) orelse false;
    return w;
}

/// Collects window-owning processes from `CGWindowListCopyWindowInfo` for #1610
/// discovery of standalone / non-regular GUI processes (JavaFX, Swing, CLI GUIs).
/// Strings are allocated from `arena`.
pub fn owners(arena: std.mem.Allocator) ![]rules.WindowOwner {
    const list = CGWindowListCopyWindowInfo(exclude_desktop, 0) orelse return &.{};
    defer cf.CFRelease(list);
    var out: std.ArrayList(rules.WindowOwner) = .empty;
    const n: usize = @intCast(cf.CFArrayGetCount(list));
    var name_buf: [256]u8 = undefined;
    for (0..n) |i| {
        const d: cf.CFDictionaryRef = @ptrCast(cf.CFArrayGetValueAtIndex(list, @intCast(i)) orelse continue);
        const raw_pid = int(CFDictionaryGetValue(d, kCGWindowOwnerPID)) orelse continue;
        const pid = rules.validatePid(raw_pid) orelse continue;
        const layer = int(CFDictionaryGetValue(d, kCGWindowLayer)) orelse continue;
        const bounds = CFDictionaryGetValue(d, kCGWindowBounds) orelse continue;
        var rect: cf.CGRect = .{};
        if (!CGRectMakeWithDictionaryRepresentation(@ptrCast(bounds), &rect)) continue;
        const owner_name = cf.text(&name_buf, CFDictionaryGetValue(d, kCGWindowOwnerName));
        if (owner_name.len == 0) continue;
        try out.append(arena, .{
            .pid = pid,
            .name = try arena.dupe(u8, owner_name),
            .width = rect.size.width,
            .height = rect.size.height,
            .layer = layer,
        });
    }
    return try out.toOwnedSlice(arena);
}

/// Finds a window-owning process by case-insensitive owner name (layer 0,
/// window-sized, positive pid), as fallback for standalone GUI processes.
pub fn findPidByName(name: []const u8) ?i32 {
    const list = CGWindowListCopyWindowInfo(exclude_desktop, 0) orelse return null;
    defer cf.CFRelease(list);
    const n: usize = @intCast(cf.CFArrayGetCount(list));
    var name_buf: [256]u8 = undefined;
    for (0..n) |i| {
        const d: cf.CFDictionaryRef = @ptrCast(cf.CFArrayGetValueAtIndex(list, @intCast(i)) orelse continue);
        const raw_pid = int(CFDictionaryGetValue(d, kCGWindowOwnerPID)) orelse continue;
        const pid = rules.validatePid(raw_pid) orelse continue;
        if ((int(CFDictionaryGetValue(d, kCGWindowLayer)) orelse -1) != 0) continue;
        const bounds = CFDictionaryGetValue(d, kCGWindowBounds) orelse continue;
        var rect: cf.CGRect = .{};
        if (!CGRectMakeWithDictionaryRepresentation(@ptrCast(bounds), &rect)) continue;
        if (rect.size.width < 100 or rect.size.height < 40) continue;
        const owner_name = cf.text(&name_buf, CFDictionaryGetValue(d, kCGWindowOwnerName));
        if (std.ascii.eqlIgnoreCase(owner_name, name)) return pid;
    }
    return null;
}

/// App `pid`'s main window, if it has one.
pub fn main(pid: i32) ?Window {
    const list = CGWindowListCopyWindowInfo(exclude_desktop, 0) orelse return null;
    defer cf.CFRelease(list);
    var best: ?Window = null;
    const n: usize = @intCast(cf.CFArrayGetCount(list));
    for (0..n) |i| {
        const d: cf.CFDictionaryRef = @ptrCast(cf.CFArrayGetValueAtIndex(list, @intCast(i)) orelse continue);
        const w = read(d, pid) orelse continue;
        if (!sizedLikeAWindow(w)) continue;
        if (best == null or better(w, best.?)) best = w;
    }
    return best;
}

pub fn contains(w: Window, x: f64, y: f64) bool {
    const f = w.frame;
    return x >= f.origin.x and y >= f.origin.y and x < f.origin.x + f.size.width and y < f.origin.y + f.size.height;
}

/// App `pid`'s window at x, y: the frontmost that shows there, as the list runs
/// front to back. Else one that isn't on screen just now (another Space).
pub fn at(pid: i32, x: f64, y: f64) ?Window {
    const list = CGWindowListCopyWindowInfo(exclude_desktop, 0) orelse return null;
    defer cf.CFRelease(list);
    var hidden: ?Window = null;
    const n: usize = @intCast(cf.CFArrayGetCount(list));
    for (0..n) |i| {
        const d: cf.CFDictionaryRef = @ptrCast(cf.CFArrayGetValueAtIndex(list, @intCast(i)) orelse continue);
        const w = read(d, pid) orelse continue;
        if (!contains(w, x, y)) continue;
        if (w.onscreen) return w;
        if (hidden == null) hidden = w;
    }
    return hidden;
}

/// A window's frame as x, y, width, height.
pub fn box(w: Window) [4]f64 {
    return .{ w.frame.origin.x, w.frame.origin.y, w.frame.size.width, w.frame.size.height };
}
