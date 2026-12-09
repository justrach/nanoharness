//! `harness://open/folder?path=…` reaching a running app: the link the
//! `codegraff FOLDER` command hands over. Synthetic temporary folders only;
//! no engine (a scene answers), no OS chooser.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const App = @import("app.zig").App;

/// The link the command builds: every byte but [A-Za-z0-9-_.~] escaped.
fn link(arena: std.mem.Allocator, path: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, "harness://open/folder?path=");
    for (path) |b| {
        if (std.ascii.isAlphanumeric(b) or b == '-' or b == '_' or b == '.' or b == '~') {
            try out.append(arena, b);
        } else try out.print(arena, "%{X:0>2}", .{b});
    }
    return out.items;
}

fn count(a: *const App, method: []const u8) !usize {
    var n: usize = 0;
    for (a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, method)) n += 1;
    }
    return n;
}

fn scene(a: *App) !void {
    if (a.engine.scene) |*s| s.deinit();
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"Mutate":{},"ListFolders":{"path":"/unused","entries":[]},"ListDrives":{"drives":[]}}
    , .{});
    a.engine.state = .connected;
}

/// Make `path` the local device's known project "local-project".
fn knownProject(a: *App, path: []const u8) !void {
    const rows = [_]struct { id: []const u8, deviceId: []const u8, path: []const u8, name: []const u8 }{
        .{ .id = "local-project", .deviceId = "local", .path = path, .name = "Synthetic fieldnotes" },
        .{ .id = "remote-project", .deviceId = "remote", .path = "/synthetic/remote-project", .name = "Remote" },
    };
    const text = try std.json.Stringify.valueAlloc(testing.allocator, rows, .{});
    defer testing.allocator.free(text);
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try a.spaces.replace(parsed.value);
}

fn notice(a: *const App) []const u8 {
    return a.view.sidebar_notice[0..a.view.sidebar_notice_len];
}

const Fixture = struct {
    tmp: testing.TmpDir,
    arena: std.heap.ArenaAllocator,
    root: []const u8,

    fn init(f: *Fixture) !void {
        f.tmp = testing.tmpDir(.{});
        f.arena = .init(testing.allocator);
        const io = testing.io;
        try f.tmp.dir.createDirPath(io, "Synthetic fieldnotes");
        try f.tmp.dir.createDirPath(io, "Synthetic notebook");
        try f.tmp.dir.createDirPath(io, "Synthetic café 東京");
        try f.tmp.dir.writeFile(io, .{ .sub_path = "Synthetic notebook/readme.txt", .data = "synthetic" });
        f.root = try f.tmp.dir.realPathFileAlloc(io, ".", f.arena.allocator());
    }
    fn deinit(f: *Fixture) void {
        f.arena.deinit();
        f.tmp.cleanup();
    }
    fn path(f: *Fixture, sub: []const u8) ![]const u8 {
        return std.fs.path.join(f.arena.allocator(), &.{ f.root, sub });
    }
    fn url(f: *Fixture, sub: []const u8) ![]const u8 {
        return link(f.arena.allocator(), try f.path(sub));
    }
};

test "open folder link selects the known project in a new tab without creating anything" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try scene(&h.a);
    try knownProject(&h.a, try f.path("Synthetic fieldnotes"));
    h.a.chats_synced = true;
    const tabs = h.a.tabs.items.items.len;
    h.a.external_navigation.openURL(&h.a, try f.url("Synthetic fieldnotes"));
    h.t.settle(1);
    try testing.expect(!h.a.view.project_setup.open);
    try testing.expectEqual(tabs + 1, h.a.tabs.items.items.len);
    try testing.expect(h.a.selected == null);
    try testing.expectEqualStrings("local-project", h.a.space.?);
    try testing.expectEqual(@as(usize, 0), try count(&h.a, "Mutate"));
    try testing.expectEqual(@as(usize, 0), notice(&h.a).len);
}

test "open folder link prefills the new project form and creates only on confirm" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    for ([_][]const u8{ "Synthetic notebook", "Synthetic café 東京" }) |name| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        try scene(&h.a);
        h.a.chats_synced = true;
        const want = try f.path(name);
        h.a.external_navigation.openURL(&h.a, try f.url(name));
        h.t.settle(1);
        const s = &h.a.view.project_setup;
        try testing.expect(s.open);
        try testing.expect(s.purpose == .new_project);
        try testing.expect(s.step == .details);
        try testing.expectEqualStrings(want, s.folder.?.path);
        try testing.expectEqualStrings("local", s.folder.?.device);
        try testing.expectEqualStrings(name, s.name.text());
        try testing.expect(h.t.hasText("Create project"));
        // Opening the form creates nothing and browses nothing.
        try testing.expectEqual(@as(usize, 0), try count(&h.a, "Mutate"));
        try testing.expectEqual(@as(usize, 0), try count(&h.a, "ListFolders"));
        try testing.expectEqualStrings("a", h.a.selected.?);
        // The person confirms with Return in the name field; only then is the
        // project created, for that path.
        h.t.key(.enter);
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 1), try count(&h.a, "Mutate"));
        var checked = false;
        for (h.a.engine.sent.items) |frame| {
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
            defer parsed.deinit();
            if (!std.mem.eql(u8, parsed.value.object.get("method").?.string, "Mutate")) continue;
            checked = true;
            const params = parsed.value.object.get("params").?.object;
            try testing.expectEqualStrings("createSpace", params.get("op").?.string);
            try testing.expectEqualStrings(want, params.get("path").?.string);
            try testing.expectEqualStrings("local", params.get("deviceId").?.string);
            try testing.expectEqualStrings(name, params.get("name").?.string);
        }
        try testing.expect(checked);
    }
}

test "open folder link refuses a missing folder, a file, a symlink and hostile links and changes nothing" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const io = testing.io;
    try f.tmp.dir.symLink(io, "Synthetic notebook", "notebook link", .{ .is_directory = true });
    const arena = f.arena.allocator();
    const notebook = try f.path("Synthetic notebook");
    const urls = [_][]const u8{
        try f.url("No such folder"),
        try f.url("Synthetic notebook/readme.txt"),
        try f.url("notebook link"),
        try link(arena, try std.fmt.allocPrint(arena, "{s}/../Synthetic notebook", .{f.root})),
        try link(arena, try std.fmt.allocPrint(arena, "{s}/", .{notebook})),
        try link(arena, "Synthetic notebook"),
        try std.fmt.allocPrint(arena, "{s}%00", .{try link(arena, notebook)}),
        try std.fmt.allocPrint(arena, "{s}&run=1", .{try link(arena, notebook)}),
        "harness://open/folder?path=%GG",
        "harness://open/folder?",
        "harness://open/folder?path=",
    };
    for (urls) |url| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try scene(&h.a);
        h.a.chats_synced = true;
        // The connected window's own reads go out on its first frame; the
        // link must add nothing to them.
        h.t.settle(1);
        const tabs = h.a.tabs.items.items.len;
        const sent = h.a.engine.sent.items.len;
        h.a.external_navigation.openURL(&h.a, url);
        h.t.settle(1);
        h.a.external_navigation.settle(&h.a);
        h.t.settle(1);
        try testing.expect(!h.a.view.project_setup.open);
        try testing.expectEqual(tabs, h.a.tabs.items.items.len);
        try testing.expectEqualStrings("a", h.a.selected.?);
        try testing.expectEqual(sent, h.a.engine.sent.items.len);
        // Says what failed, not that a conversation link is broken.
        try testing.expect(std.mem.indexOf(u8, notice(&h.a), "folder") != null);
    }
}

test "open folder link waits for the engine then opens once, the latest link winning" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try scene(&h.a);
    // A cold start: no device yet and the sidebar watches have not answered.
    const device = h.a.device_id.?;
    h.a.device_id = null;
    h.a.chats_synced = false;
    h.a.external_navigation.openURL(&h.a, try f.url("Synthetic fieldnotes"));
    h.a.external_navigation.openURL(&h.a, try f.url("Synthetic notebook"));
    h.t.settle(1);
    try testing.expect(!h.a.view.project_setup.open);
    h.a.device_id = device;
    h.a.external_navigation.settle(&h.a);
    try testing.expect(!h.a.view.project_setup.open);
    h.a.chats_synced = true;
    h.a.external_navigation.settle(&h.a);
    h.t.settle(1);
    try testing.expect(h.a.view.project_setup.open);
    try testing.expectEqualStrings(try f.path("Synthetic notebook"), h.a.view.project_setup.folder.?.path);
    // Dismissed, it stays dismissed: the link was consumed.
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.a.view.project_setup.open);
    h.a.external_navigation.settle(&h.a);
    h.t.settle(1);
    try testing.expect(!h.a.view.project_setup.open);
    try testing.expectEqual(@as(usize, 0), try count(&h.a, "Mutate"));
}
