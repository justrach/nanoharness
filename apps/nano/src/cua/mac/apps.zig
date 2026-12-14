//! Running apps through NSWorkspace plus window-owning standalone GUI
//! processes (#1610), finding one by name, and opening one (including
//! `~/Applications/`). Callers hold an autorelease pool.
const std = @import("std");
const objc = @import("nanoui").objc;
const rules = @import("../rules.zig");
const sockpath = @import("../sockpath.zig");
const windows = @import("windows.zig");

pub const App = rules.ListedApp;

fn running() objc.Object {
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    return objc.msg(objc.Object, ws, "runningApplications", .{});
}

/// Returns all discoverable GUI apps: regular NSWorkspace apps merged with
/// window-owning non-regular/standalone GUI processes (deduplicated by pid).
/// Allocates result & strings from `arena`.
pub fn listAll(arena: std.mem.Allocator) ![]rules.ListedApp {
    const list = running();
    const n = objc.msg(usize, list, "count", .{});
    var regular: std.ArrayList(rules.ListedApp) = .empty;
    for (0..n) |i| {
        const a = objc.msg(objc.Object, list, "objectAtIndex:", .{i});
        if (objc.msg(isize, a, "activationPolicy", .{}) != 0) continue;
        const pid = objc.msg(i32, a, "processIdentifier", .{});
        if (pid <= 0) continue;
        try regular.append(arena, .{
            .pid = pid,
            .name = try arena.dupe(u8, objc.fromNSString(objc.msg(?objc.Object, a, "localizedName", .{}))),
            .bundle = try arena.dupe(u8, objc.fromNSString(objc.msg(?objc.Object, a, "bundleIdentifier", .{}))),
            .active = objc.msg(bool, a, "isActive", .{}),
            .regular = true,
        });
    }
    const win_owners = try windows.owners(arena);
    return try rules.mergeDiscoverableApps(arena, regular.items, win_owners);
}

fn find(name: []const u8) ?objc.Object {
    const list = running();
    const n = objc.msg(usize, list, "count", .{});
    for (0..n) |i| {
        const a = objc.msg(objc.Object, list, "objectAtIndex:", .{i});
        const an = objc.fromNSString(objc.msg(?objc.Object, a, "localizedName", .{}));
        const ab = objc.fromNSString(objc.msg(?objc.Object, a, "bundleIdentifier", .{}));
        if (std.ascii.eqlIgnoreCase(an, name) or std.ascii.eqlIgnoreCase(ab, name)) return a;
    }
    return null;
}

/// The pid of the running app named `name` (or with that bundle id), falling
/// back to window-owning standalone GUI processes (#1610).
pub fn pidNamed(name: []const u8) ?i32 {
    if (find(name)) |a| {
        const pid = objc.msg(i32, a, "processIdentifier", .{});
        if (pid > 0) return pid;
    }
    return windows.findPidByName(name);
}

pub const OpenResult = enum { running, activated, launched, not_found };

/// Launches `name` from the usual folders including `~/Applications/` (or by
/// bundle id) if it isn't running. Only with `forward` does it come in front.
pub fn open(gpa: std.mem.Allocator, name: []const u8, forward: bool) OpenResult {
    if (find(name)) |a| {
        if (!forward) return .running;
        // NSApplicationActivateAllWindows
        _ = objc.msg(bool, a, "activateWithOptions:", .{@as(usize, 1)});
        return .activated;
    }
    const ws = objc.msg(objc.Object, objc.class("NSWorkspace"), "sharedWorkspace", .{});
    var url: ?objc.Object = null;
    if (std.mem.indexOfScalar(u8, name, '.') != null)
        url = objc.msg(?objc.Object, ws, "URLForApplicationWithBundleIdentifier:", .{objc.nsString(name)});
    if (url == null) url = byPath(gpa, name);
    const u = url orelse return .not_found;
    const config = objc.msg(objc.Object, objc.class("NSWorkspaceOpenConfiguration"), "configuration", .{});
    objc.msg(void, config, "setActivates:", .{forward});
    objc.msg(void, ws, "openApplicationAtURL:configuration:completionHandler:", .{ u, config, @as(?*anyopaque, null) });
    return .launched;
}

fn byPath(gpa: std.mem.Allocator, name: []const u8) ?objc.Object {
    const candidates = rules.appBundleCandidates(gpa, name, sockpath.realHome()) catch return null;
    defer {
        for (candidates) |p| gpa.free(p);
        gpa.free(candidates);
    }
    const fm = objc.msg(objc.Object, objc.class("NSFileManager"), "defaultManager", .{});
    for (candidates) |path| {
        const ns = objc.nsString(path);
        if (!objc.msg(bool, fm, "fileExistsAtPath:", .{ns})) continue;
        return objc.msg(objc.Object, objc.class("NSURL"), "fileURLWithPath:", .{ns});
    }
    return null;
}
