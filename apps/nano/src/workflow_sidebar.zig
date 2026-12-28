//! Test-author contracts for desktop sidebar workflows.
const std = @import("std");
const Store = @import("settings.zig").Store;
const State = @import("session_state.zig").State;

pub const key = "nanoSidebarWorkflow";
pub const Color = enum { blue, green, orange, purple, red };
pub const Project = struct { icon: @import("icons.zig").Name, color: Color };
pub const Snapshot = struct {
    snoozed: std.json.ArrayHashMap(i64) = .{},
    groups: std.json.ArrayHashMap([]const u8) = .{},
    collapsed: std.json.ArrayHashMap(bool) = .{},
    projects: std.json.ArrayHashMap(Project) = .{},
};
pub const Decision = enum { active, snoozed, wake };

pub fn decision(_: ?i64, _: i64, _: State) Decision {
    return .active;
}

pub fn read(_: std.mem.Allocator, _: *const Store) Snapshot {
    return .{};
}

pub fn setSnooze(_: *Store, _: []const u8, _: ?i64) !void {
    return error.Unimplemented;
}

pub fn setGroup(_: *Store, _: []const u8, _: ?[]const u8) !void {
    return error.Unimplemented;
}

pub fn setCollapsed(_: *Store, _: []const u8, _: bool) !void {
    return error.Unimplemented;
}

pub fn setProject(_: *Store, _: []const u8, _: ?Project) !void {
    return error.Unimplemented;
}
