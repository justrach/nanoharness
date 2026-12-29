//! Local sidebar preferences keyed by chat and space ID.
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

pub fn decision(until: ?i64, now: i64, state: State) Decision {
    const at = until orelse return .active;
    return if (now >= at or @import("session_state.zig").wantsYou(state)) .wake else .snoozed;
}

fn parse(arena: std.mem.Allocator, s: *const Store) !Snapshot {
    const raw = s.text(key) orelse return .{};
    return std.json.parseFromSliceLeaky(Snapshot, arena, raw, .{});
}

pub fn read(arena: std.mem.Allocator, s: *const Store) Snapshot {
    return parse(arena, s) catch .{};
}

/// Other windows share one serialized preference. Start each edit from
/// the current file, while leaving frame-time lookups on the cached copy.
fn latest(arena: std.mem.Allocator, s: *const Store) !Snapshot {
    const path = s.path orelse return parse(arena, s);
    const body = std.Io.Dir.cwd().readFileAlloc(s.io, path, arena, .limited(8 << 20)) catch |err| switch (err) {
        error.FileNotFound => return parse(arena, s),
        else => return err,
    };
    const doc = try std.json.parseFromSliceLeaky(std.json.Value, arena, body, .{});
    if (doc != .object) return error.InvalidSettings;
    const raw = doc.object.get(key) orelse return .{};
    if (raw == .null) return .{};
    if (raw != .string) return error.InvalidSettings;
    return std.json.parseFromSliceLeaky(Snapshot, arena, raw.string, .{});
}

fn save(arena: std.mem.Allocator, s: *Store, next: Snapshot) !void {
    const raw = try std.json.Stringify.valueAlloc(arena, next, .{});
    try s.setTextChecked(key, raw);
}

/// Edits happen on a private copy. A malformed preference or failed disk
/// write leaves the previous snapshot and borrowed names intact.
fn set(s: *Store, comptime field: []const u8, id: []const u8, value: anytype) !void {
    var arena = std.heap.ArenaAllocator.init(s.gpa);
    defer arena.deinit();
    const alloc = arena.allocator();
    var next = try latest(alloc, s);
    const map = &@field(next, field).map;
    const old = map.get(id);
    if (value) |v| {
        if (old) |prev| {
            if (comptime @TypeOf(v) == []const u8) {
                if (std.mem.eql(u8, prev, v)) return;
            } else if (std.meta.eql(prev, v)) return;
        }
        try map.put(alloc, id, v);
    } else if (!map.orderedRemove(id)) return;
    if (comptime std.mem.eql(u8, field, "groups")) {
        if (old) |name| {
            for (map.values()) |other| {
                if (std.mem.eql(u8, name, other)) break;
            } else _ = next.collapsed.map.orderedRemove(name);
        }
    }
    try save(alloc, s, next);
}

pub fn setSnooze(s: *Store, id: []const u8, until: ?i64) !void {
    try set(s, "snoozed", id, until);
}

/// A resume from sleep may wake several sessions in one pass.
pub fn wakeAll(s: *Store, ids: []const []const u8) !void {
    var arena = std.heap.ArenaAllocator.init(s.gpa);
    defer arena.deinit();
    const alloc = arena.allocator();
    var next = try latest(alloc, s);
    for (ids) |id| {
        // Another window may have extended the deadline since this frame.
        if (next.snoozed.map.get(id) == s.sidebar_workflow.snoozed.map.get(id)) {
            _ = next.snoozed.map.swapRemove(id);
        }
    }
    try save(alloc, s, next);
}

pub fn groupName(raw: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, raw, " \t");
    if (trimmed.len == 0 or !std.unicode.utf8ValidateSlice(trimmed)) return null;
    for (trimmed) |b| if (std.ascii.isControl(b)) return null;
    return trimmed;
}

pub fn setGroup(s: *Store, id: []const u8, group: ?[]const u8) !void {
    const name = if (group) |raw| groupName(raw) orelse return error.InvalidGroupName else null;
    try set(s, "groups", id, name);
}

pub fn setCollapsed(s: *Store, name: []const u8, collapsed: bool) !void {
    try set(s, "collapsed", name, if (collapsed) @as(?bool, true) else null);
}

pub fn setProject(s: *Store, id: []const u8, project: ?Project) !void {
    try set(s, "projects", id, project);
}
