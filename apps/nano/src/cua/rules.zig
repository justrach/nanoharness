//! Pure CUA backend rules: Accessibility gating, type_text ref fallback,
//! and #1610 discoverable app merging / PID validation / bundle path search.
//! Zero `nanoui` dependency.
const std = @import("std");
const tools = @import("tools.zig");

pub const TypeTextRefOutcome = enum {
    /// `ax.focus` succeeded (or no center existed to aim); proceed to typing.
    type_directly,
    /// `ax.focus` failed, center exists, and `aim` succeeded; click then type.
    click_then_type,
    /// `ax.focus` failed and `aim` failed; abort immediately without calling `typeText`.
    abort_error,
};

pub fn decideTypeTextRef(ax_focused: bool, has_center: bool, aim_ok: bool) TypeTextRefOutcome {
    if (ax_focused) return .type_directly;
    if (!has_center) return .type_directly;
    return if (aim_ok) .click_then_type else .abort_error;
}

/// Whether `tool` requires macOS Accessibility permission.
/// `open_app` only uses NSWorkspace and must not require Accessibility.
pub fn requiresAccessibility(tool: tools.Tool) bool {
    return switch (tool) {
        .open_app, .list_apps, .screenshot => false,
        .get_ui_tree, .click, .type_text, .press_key, .scroll, .move_mouse, .set_value => true,
    };
}

pub const ListedApp = struct {
    pid: i32,
    name: []const u8,
    bundle: []const u8 = "",
    active: bool = false,
    regular: bool = true,
};

pub const WindowOwner = struct {
    pid: i32,
    name: []const u8,
    width: f64,
    height: f64,
    layer: i64 = 0,
};

/// Merges regular NSWorkspace apps with window-owning non-regular/standalone
/// GUI processes (`layer == 0`, `width >= 100`, `height >= 40`, `pid > 0`,
/// non-empty name), deduplicated by `pid`.
pub fn mergeDiscoverableApps(
    gpa: std.mem.Allocator,
    regular_apps: []const ListedApp,
    window_owners: []const WindowOwner,
) ![]ListedApp {
    var out: std.ArrayList(ListedApp) = .empty;
    errdefer out.deinit(gpa);
    var seen: std.AutoHashMapUnmanaged(i32, void) = .empty;
    defer seen.deinit(gpa);

    for (regular_apps) |app| {
        if (app.pid <= 0) continue;
        if (seen.contains(app.pid)) continue;
        try seen.put(gpa, app.pid, {});
        try out.append(gpa, app);
    }
    for (window_owners) |owner| {
        if (owner.pid <= 0) continue;
        if (owner.layer != 0) continue;
        if (owner.width < 100 or owner.height < 40) continue;
        if (owner.name.len == 0) continue;
        if (seen.contains(owner.pid)) continue;
        try seen.put(gpa, owner.pid, {});
        try out.append(gpa, .{
            .pid = owner.pid,
            .name = owner.name,
            .bundle = "",
            .active = false,
            .regular = false,
        });
    }
    return try out.toOwnedSlice(gpa);
}

/// Validates an explicit `pid` argument: strictly positive `i32` (`1..maxInt(i32)`).
pub fn validatePid(raw: i64) ?i32 {
    if (raw <= 0 or raw > std.math.maxInt(i32)) return null;
    return @intCast(raw);
}

/// Candidate `.app` bundle paths for `open_app`, including `~/Applications/` when `home` is set.
pub fn appBundleCandidates(gpa: std.mem.Allocator, name: []const u8, home: ?[]const u8) ![][]u8 {
    if (name.len == 0 or name.len > 200 or
        std.mem.indexOfScalar(u8, name, '/') != null or
        std.mem.indexOfScalar(u8, name, '\\') != null or
        std.mem.indexOfScalar(u8, name, 0) != null or
        std.mem.eql(u8, name, ".") or
        std.mem.eql(u8, name, ".."))
    {
        return try gpa.alloc([]u8, 0);
    }

    var out: std.ArrayList([]u8) = .empty;
    errdefer {
        for (out.items) |s| gpa.free(s);
        out.deinit(gpa);
    }

    if (home) |h| {
        const trimmed = std.mem.trimEnd(u8, h, "/");
        if (trimmed.len > 0) {
            try out.append(gpa, try std.fmt.allocPrint(gpa, "{s}/Applications/{s}.app", .{ trimmed, name }));
        }
    }
    for ([_][]const u8{
        "/Applications",
        "/System/Applications",
        "/System/Applications/Utilities",
        "/Applications/Utilities",
    }) |dir| {
        try out.append(gpa, try std.fmt.allocPrint(gpa, "{s}/{s}.app", .{ dir, name }));
    }
    return try out.toOwnedSlice(gpa);
}
