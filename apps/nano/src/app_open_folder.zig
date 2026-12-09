//! `harness://open/folder?path=…`: open a folder on this computer as a
//! project. The link comes from another process (the `codegraff` command,
//! or anything else that can open a URL), so it is untrusted input: it names
//! one existing folder by its real path, and all it can do is select that
//! folder's project or fill in the New project form. Creating a project
//! still takes the person's confirmation.
const std = @import("std");
const builtin = @import("builtin");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

pub const prefix = "harness://open/folder?";
const max_path = std.fs.max_path_bytes;

pub const Rejection = enum { not_folder_link, malformed, not_absolute, not_normalized, too_long, unsafe_character };
pub const Parsed = union(enum) { ok: []u8, rejected: Rejection };

pub fn isFolderLink(url: []const u8) bool {
    return std.mem.startsWith(u8, url, prefix);
}

/// The one path a folder link names (the caller frees it), or why not.
/// Exactly one `path` parameter, nothing else; percent escapes decoded; an
/// absolute, normalized, UTF-8 path without control characters.
pub fn parse(gpa: Allocator, url: []const u8) Parsed {
    if (!isFolderLink(url)) return .{ .rejected = .not_folder_link };
    const query = url[prefix.len..];
    if (!std.mem.startsWith(u8, query, "path=")) return .{ .rejected = .malformed };
    const encoded = query["path=".len..];
    if (encoded.len == 0 or std.mem.indexOfAny(u8, encoded, "&#?") != null) return .{ .rejected = .malformed };
    if (encoded.len > max_path * 3) return .{ .rejected = .too_long };
    var buf: [max_path * 3]u8 = undefined;
    var n: usize = 0;
    var i: usize = 0;
    while (i < encoded.len) : (i += 1) {
        var byte = encoded[i];
        if (byte == '%') {
            if (i + 2 >= encoded.len) return .{ .rejected = .malformed };
            byte = std.fmt.parseInt(u8, encoded[i + 1 .. i + 3], 16) catch return .{ .rejected = .malformed };
            i += 2;
        }
        buf[n] = byte;
        n += 1;
    }
    const path = buf[0..n];
    if (path.len > max_path) return .{ .rejected = .too_long };
    if (!std.unicode.utf8ValidateSlice(path)) return .{ .rejected = .malformed };
    for (path) |b| if (b < 0x20 or b == 0x7F) return .{ .rejected = .unsafe_character };
    if (!std.fs.path.isAbsolute(path)) return .{ .rejected = .not_absolute };
    if (!normalized(path)) return .{ .rejected = .not_normalized };
    return .{ .ok = gpa.dupe(u8, path) catch return .{ .rejected = .too_long } };
}

/// No `.`, `..` or empty component and no trailing separator: the form a
/// real path takes, so the folder checked is the folder named.
fn normalized(path: []const u8) bool {
    if (builtin.os.tag != .windows and std.mem.eql(u8, path, "/")) return true;
    const root = if (builtin.os.tag == .windows) std.fs.path.diskDesignator(path).len + 1 else 1;
    if (root > path.len) return true;
    var parts = std.mem.splitAny(u8, path[root..], if (builtin.os.tag == .windows) "/\\" else "/");
    while (parts.next()) |part| {
        if (part.len == 0 or std.mem.eql(u8, part, ".") or std.mem.eql(u8, part, "..")) return false;
    }
    return true;
}

pub const Kind = enum { directory, missing, not_directory, not_canonical };

/// Whether `path` is an existing folder named by its real path.
pub fn check(io: std.Io, gpa: Allocator, path: []const u8) Kind {
    const cwd = std.Io.Dir.cwd();
    const stat = cwd.statFile(io, path, .{}) catch return .missing;
    if (stat.kind != .directory) return .not_directory;
    const real = cwd.realPathFileAlloc(io, path, gpa) catch return .missing;
    defer gpa.free(real);
    return if (std.mem.eql(u8, real, path)) .directory else .not_canonical;
}

/// The link waiting for the engine to name this computer and list the
/// sidebar; the latest link wins and is used once.
pub const State = struct {
    pending: ?[]u8 = null,

    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.pending) |p| gpa.free(p);
        s.* = .{};
    }
};

pub fn request(s: *State, a: *App, url: []const u8) void {
    const path = switch (parse(a.gpa, url)) {
        .ok => |p| p,
        .rejected => return a.setSidebarNotice("Not a valid CodeGraff folder link", null),
    };
    const kind = check(a.io, a.gpa, path);
    if (kind != .directory) {
        defer a.gpa.free(path);
        var buf: [280]u8 = undefined;
        const text = switch (kind) {
            .missing => std.fmt.bufPrint(&buf, "No folder at {s}", .{path}),
            .not_directory => std.fmt.bufPrint(&buf, "Not a folder: {s}", .{path}),
            .not_canonical => std.fmt.bufPrint(&buf, "Open the folder itself, not a link to it: {s}", .{path}),
            .directory => unreachable,
        } catch "Couldn't open that folder";
        return a.setSidebarNotice(text, null);
    }
    if (s.pending) |old| a.gpa.free(old);
    s.pending = path;
}

pub const Presenter = @import("app_external_navigation.zig").Presenter;

/// Called with the conversation links' settle, after engine replies and
/// before the tree. Opens the pending folder once this computer is known.
pub fn settle(s: *State, a: *App, presenter: ?Presenter) void {
    const path = s.pending orelse return;
    const device = a.device_id orelse return;
    if (!a.chats_synced or a.view.project_setup.busy) return;
    s.pending = null;
    defer a.gpa.free(path);
    const setup = @import("app_project_setup.zig");
    const was = a.view.in_pre_tree;
    a.view.in_pre_tree = true;
    a.view.palette.open = false;
    a.picker = .none;
    a.view.strip.menu = null;
    a.view.write_open = false;
    const known = for (a.spaces.items) |space| {
        if (std.mem.eql(u8, space.device_id orelse "", device) and std.mem.eql(u8, space.path, path)) break space.id;
    } else null;
    if (known) |id| setup.openProject(a, id) else setup.openFolder(a, device, path, isRepository(a, path));
    a.view.in_pre_tree = was;
    if (presenter) |p| p.show(p.ctx);
    a.redraw();
}

fn isRepository(a: *App, path: []const u8) bool {
    const git = std.fs.path.join(a.gpa, &.{ path, ".git" }) catch return false;
    defer a.gpa.free(git);
    _ = std.Io.Dir.cwd().statFile(a.io, git, .{}) catch return false;
    return true;
}
