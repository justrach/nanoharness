//! First-launch rename of an installed `Harness.app` to `CodeGraff.app`.
//!
//! Shipped updaters (0.2.262 on) stage only a top-level `Harness.app` from
//! the release tarball and swap it in under the installed bundle's own path,
//! so an update from them always lands as `Harness.app`. The new app renames
//! itself once, on its first launch, then relaunches from the new path.
//!
//! Guards, all required: the running bundle is named `Harness.app`, sits in a
//! folder named `Applications`, and carries the production bundle ID; no
//! marker from an earlier attempt exists; and nothing at all is at
//! `CodeGraff.app` in that folder. An occupant there (another app, a copy of
//! this one, a link) is never renamed onto or touched. The rename itself is
//! `renamex_np(RENAME_EXCL)`, so a racing occupant also wins. The marker is
//! written before the rename, so a failure can never loop.
//!
//! After the rename a hidden `Harness.app -> CodeGraff.app` link stays for
//! Dock tiles, login items, scripts and the LaunchAgent, which is rewritten to
//! the new path too. The bundle ID, `harness` CLI, `~/.harness`, `HARNESS_*`,
//! preferences and update feeds do not change.
const std = @import("std");
const builtin = @import("builtin");
const brand = @import("brand.zig");
const Io = std.Io;
const Allocator = std.mem.Allocator;

pub const marker_name = "bundle-rename-v1";
/// Set to any non-empty value to keep an installed `Harness.app` as it is.
pub const opt_out_env = "HARNESS_NO_BUNDLE_RENAME";
pub const production_bundle_id = "harness.codegraff.app";
pub const launch_agent_label = "harness.codegraff.app";

pub const Outcome = union(enum) {
    /// The bundle is not an installed `Harness.app` this rename applies to.
    not_applicable,
    /// An earlier launch already tried; never twice.
    attempted_before,
    /// Something is already at `CodeGraff.app`; left alone, as is this app.
    occupied,
    /// The marker could not be written, so no attempt was made.
    no_marker,
    /// `rename` failed; the app stays where it is.
    failed: anyerror,
    /// Renamed. `link` tells whether the `Harness.app` link was made.
    renamed: struct { to: []const u8, link: bool },
};

/// Where the one-shot marker lives: `HARNESS_DATA_DIR`, `DATA_DIR`, else
/// `~/.harness` (the same order as the engine's data folder).
pub fn markerPath(gpa: Allocator, env: *const std.process.Environ.Map) !?[]u8 {
    for ([_][]const u8{ "HARNESS_DATA_DIR", "DATA_DIR" }) |key| {
        if (env.get(key)) |dir| if (dir.len > 0) return try std.fs.path.join(gpa, &.{ dir, marker_name });
    }
    const home = env.get("HOME") orelse return null;
    if (home.len == 0) return null;
    return try std.fs.path.join(gpa, &.{ home, ".harness", marker_name });
}

/// The bundle ID in `bundle`'s XML Info.plist, if it has one this can read.
fn bundleIdAt(gpa: Allocator, io: Io, bundle: []const u8) ?[]u8 {
    const plist = std.fs.path.join(gpa, &.{ bundle, "Contents", "Info.plist" }) catch return null;
    defer gpa.free(plist);
    const text = Io.Dir.cwd().readFileAlloc(io, plist, gpa, .limited(1 << 16)) catch return null;
    defer gpa.free(text);
    const id = @import("updates_host.zig").plistBundleId(text) orelse return null;
    return gpa.dupe(u8, id) catch null;
}

fn existsNoFollow(io: Io, path: []const u8) bool {
    var buf: [Io.Dir.max_path_bytes]u8 = undefined;
    if (Io.Dir.cwd().readLink(io, path, &buf)) |_| return true else |_| {}
    _ = Io.Dir.cwd().statFile(io, path, .{}) catch |e| return e != error.FileNotFound;
    return true;
}

/// The rename itself, on the file system only (no processes): see the file
/// comment for the guards. `bundle` is the running app's real bundle path.
pub fn migrate(gpa: Allocator, io: Io, bundle: []const u8, marker: []const u8) !Outcome {
    if (!std.mem.eql(u8, std.fs.path.basename(bundle), brand.legacy_bundle_folder)) return .not_applicable;
    const parent = std.fs.path.dirname(bundle) orelse return .not_applicable;
    if (!std.mem.eql(u8, std.fs.path.basename(parent), "Applications")) return .not_applicable;
    {
        const id = bundleIdAt(gpa, io, bundle) orelse return .not_applicable;
        defer gpa.free(id);
        if (!std.mem.eql(u8, id, production_bundle_id)) return .not_applicable;
    }
    if (existsNoFollow(io, marker)) return .attempted_before;
    const target = try std.fs.path.join(gpa, &.{ parent, brand.bundle_folder });
    errdefer gpa.free(target);
    if (existsNoFollow(io, target)) {
        gpa.free(target);
        return .occupied;
    }
    if (std.fs.path.dirname(marker)) |dir| Io.Dir.cwd().createDirPath(io, dir) catch {};
    Io.Dir.cwd().writeFile(io, .{ .sub_path = marker, .data = "renaming Harness.app to CodeGraff.app\n" }) catch {
        gpa.free(target);
        return .no_marker;
    };
    Io.Dir.renamePreserve(Io.Dir.cwd(), bundle, Io.Dir.cwd(), target, io) catch |e| {
        gpa.free(target);
        const note = std.fmt.allocPrint(gpa, "rename failed: {t}\n", .{e}) catch null;
        if (note) |n| {
            defer gpa.free(n);
            Io.Dir.cwd().writeFile(io, .{ .sub_path = marker, .data = n }) catch {};
        }
        return if (e == error.PathAlreadyExists) .occupied else .{ .failed = e };
    };
    Io.Dir.cwd().writeFile(io, .{ .sub_path = marker, .data = "renamed Harness.app to CodeGraff.app\n" }) catch {};
    // A relative link: it keeps working if the folder itself moves.
    const link = if (Io.Dir.cwd().symLink(io, brand.bundle_folder, bundle, .{ .is_directory = true })) true else |_| false;
    return .{ .renamed = .{ .to = target, .link = link } };
}

fn appendEscaped(gpa: Allocator, list: *std.ArrayList(u8), s: []const u8) !void {
    var aw: Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    try @import("engine_daemon.zig").writeXmlEscaped(&aw.writer, s);
    try list.appendSlice(gpa, aw.written());
}

/// Point the engine LaunchAgent (`harness-engine daemon install`) at the new
/// bundle. Only `<old>/Contents/` paths change; returns whether it did. The
/// running job keeps going; launchd reads the new path at its next load, and
/// the `Harness.app` link covers it until then.
pub fn rewriteLaunchAgent(gpa: Allocator, io: Io, plist: []const u8, old_bundle: []const u8, new_bundle: []const u8) !bool {
    const text = Io.Dir.cwd().readFileAlloc(io, plist, gpa, .limited(1 << 20)) catch return false;
    defer gpa.free(text);
    var old_prefix: std.ArrayList(u8) = .empty;
    defer old_prefix.deinit(gpa);
    try appendEscaped(gpa, &old_prefix, old_bundle);
    try old_prefix.appendSlice(gpa, "/Contents/");
    var new_prefix: std.ArrayList(u8) = .empty;
    defer new_prefix.deinit(gpa);
    try appendEscaped(gpa, &new_prefix, new_bundle);
    try new_prefix.appendSlice(gpa, "/Contents/");
    if (std.mem.indexOf(u8, text, old_prefix.items) == null) return false;
    const updated = try std.mem.replaceOwned(u8, gpa, text, old_prefix.items, new_prefix.items);
    defer gpa.free(updated);
    const tmp = try std.fmt.allocPrint(gpa, "{s}.codegraff-rename", .{plist});
    defer gpa.free(tmp);
    try Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp, .data = updated });
    Io.Dir.rename(Io.Dir.cwd(), tmp, Io.Dir.cwd(), plist, io) catch |e| {
        Io.Dir.cwd().deleteFile(io, tmp) catch {};
        return e;
    };
    return true;
}

/// Launch-time entry: rename, tidy up, relaunch from `CodeGraff.app` and
/// exit. Returns normally whenever nothing was renamed or the relaunch
/// can't start; the app then keeps running from where it is.
pub fn run(gpa: Allocator, io: Io, env: *const std.process.Environ.Map, extra_args: bool) void {
    if (comptime builtin.os.tag != .macos or builtin.is_test) return;
    if (env.get(opt_out_env)) |v| if (v.len > 0) return;
    // Scripted and hidden runs pass flags a relaunch would drop.
    if (extra_args) return;
    const exe = std.process.executablePathAlloc(io, gpa) catch return;
    defer gpa.free(exe);
    const bundle = @import("mac_bundle.zig").ancestor(exe) orelse return;
    const marker = (markerPath(gpa, env) catch return) orelse return;
    defer gpa.free(marker);
    const outcome = migrate(gpa, io, bundle, marker) catch return;
    const renamed = switch (outcome) {
        .renamed => |r| r,
        .failed => |e| {
            std.log.warn("bundle rename: {s} stays as it is: {t}", .{ bundle, e });
            return;
        },
        else => return,
    };
    defer gpa.free(renamed.to);
    if (renamed.link) {
        // Hidden in Finder; still followed by the Dock, login items and scripts.
        if (std.process.spawn(io, .{ .argv = &.{ "/usr/bin/chflags", "-h", "hidden", bundle }, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore })) |child| {
            var c = child;
            _ = c.wait(io) catch {};
        } else |_| {}
    }
    if (env.get("HOME")) |home| if (home.len > 0) {
        const plist = std.fs.path.join(gpa, &.{ home, "Library", "LaunchAgents", launch_agent_label ++ ".plist" }) catch return;
        defer gpa.free(plist);
        _ = rewriteLaunchAgent(gpa, io, plist, bundle, renamed.to) catch |e| std.log.warn("bundle rename: LaunchAgent: {t}", .{e});
    };
    relaunch(gpa, io, env, renamed.to);
}

/// Variables a relaunch carries over: `open` starts the app from launchd's
/// environment, so a launch route (`harness <folder>`) or a separate data
/// folder, home or engine port would otherwise be lost.
pub const carried_env = [_][]const u8{ "HARNESS_OPEN_ROUTE", "HOME", "HARNESS_DATA_DIR", "DATA_DIR", "HARNESS_IPC_PORT", "HARNESS_NANO_NO_ENGINE_START" };

/// `open` arguments for the relaunch, `--env K=V` for each carried variable
/// that is set, then the bundle.
pub fn openArgs(arena: Allocator, env: *const std.process.Environ.Map, bundle: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    try out.appendSlice(arena, &.{ "/usr/bin/open", "-n" });
    for (carried_env) |key| if (env.get(key)) |v| if (v.len > 0) {
        try out.appendSlice(arena, &.{ "--env", try std.fmt.allocPrint(arena, "{s}={s}", .{ key, v }) });
    };
    try out.append(arena, bundle);
    return out.toOwnedSlice(arena);
}

/// Open `bundle` once this process has exited, then exit.
fn relaunch(gpa: Allocator, io: Io, env: *const std.process.Environ.Map, bundle: []const u8) void {
    var arena_state = std.heap.ArenaAllocator.init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const pid = std.fmt.allocPrint(arena, "{d}", .{std.c.getpid()}) catch return;
    const open_args = openArgs(arena, env, bundle) catch return;
    // Everything rides as arguments, never interpolated into the script.
    var argv: std.ArrayList([]const u8) = .empty;
    argv.appendSlice(arena, &.{ "/bin/sh", "-c", "pid=$1; shift; while /bin/kill -0 \"$pid\" 2>/dev/null; do /bin/sleep 0.1; done; exec \"$@\"", "harness-relaunch", pid }) catch return;
    argv.appendSlice(arena, open_args) catch return;
    _ = std.process.spawn(io, .{ .argv = argv.items, .stdin = .ignore, .stdout = .ignore, .stderr = .ignore }) catch return;
    std.process.exit(0);
}

// ---------------------------------------------------------------- tests

const testing = std.testing;

const Fixture = struct {
    tmp: testing.TmpDir,
    root: [:0]u8,

    fn init() !Fixture {
        var tmp = testing.tmpDir(.{});
        errdefer tmp.cleanup();
        const root = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        return .{ .tmp = tmp, .root = root };
    }

    fn deinit(self: *Fixture) void {
        testing.allocator.free(self.root);
        self.tmp.cleanup();
    }

    fn path(self: *Fixture, sub: []const u8) ![]u8 {
        return std.fs.path.join(testing.allocator, &.{ self.root, sub });
    }

    fn app(self: *Fixture, sub: []const u8, id: []const u8, body: []const u8) !void {
        var buf: [256]u8 = undefined;
        try self.tmp.dir.createDirPath(testing.io, try std.fmt.bufPrint(&buf, "{s}/Contents/MacOS", .{sub}));
        const plist = try std.fmt.allocPrint(testing.allocator, "<plist><dict><key>CFBundleIdentifier</key><string>{s}</string></dict></plist>", .{id});
        defer testing.allocator.free(plist);
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/Contents/Info.plist", .{sub}), .data = plist });
        try self.tmp.dir.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/Contents/MacOS/harness-nano", .{sub}), .data = body });
    }

    fn read(self: *Fixture, sub: []const u8) ![]u8 {
        return self.tmp.dir.readFileAlloc(testing.io, sub, testing.allocator, .limited(4096));
    }

    fn has(self: *Fixture, sub: []const u8) bool {
        const p = self.path(sub) catch return false;
        defer testing.allocator.free(p);
        return existsNoFollow(testing.io, p);
    }
};

fn expectRead(f: *Fixture, sub: []const u8, want: []const u8) !void {
    const got = try f.read(sub);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

fn migrateIn(f: *Fixture, bundle_sub: []const u8) !Outcome {
    const bundle = try f.path(bundle_sub);
    defer testing.allocator.free(bundle);
    const marker = try f.path("data/" ++ marker_name);
    defer testing.allocator.free(marker);
    return migrate(testing.allocator, testing.io, bundle, marker);
}

fn freeOutcome(o: Outcome) void {
    if (o == .renamed) testing.allocator.free(o.renamed.to);
}

test "bundle rename: Harness.app becomes CodeGraff.app with a Harness.app link, once" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init();
    defer f.deinit();
    try f.app("Applications/Harness.app", production_bundle_id, "0.2.268\n");
    const first = try migrateIn(&f, "Applications/Harness.app");
    defer freeOutcome(first);
    try testing.expect(first == .renamed);
    try testing.expect(first.renamed.link);
    try testing.expect(std.mem.endsWith(u8, first.renamed.to, "/Applications/CodeGraff.app"));
    try expectRead(&f, "Applications/CodeGraff.app/Contents/MacOS/harness-nano", "0.2.268\n");
    var buf: [256]u8 = undefined;
    const n = try f.tmp.dir.readLink(testing.io, "Applications/Harness.app", &buf);
    try testing.expectEqualStrings("CodeGraff.app", buf[0..n]);
    // Through the link, the old path still reaches the app.
    try expectRead(&f, "Applications/Harness.app/Contents/MacOS/harness-nano", "0.2.268\n");
    try expectRead(&f, "data/" ++ marker_name, "renamed Harness.app to CodeGraff.app\n");
    // The relaunch runs from CodeGraff.app: nothing to do.
    try testing.expect(try migrateIn(&f, "Applications/CodeGraff.app") == .not_applicable);
    // Even reached through the link's own path: never twice.
    try testing.expect(try migrateIn(&f, "Applications/Harness.app") == .attempted_before);
}

test "bundle rename: a CodeGraff.app of another bundle ID is never renamed onto or touched" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init();
    defer f.deinit();
    try f.app("Applications/Harness.app", production_bundle_id, "ours\n");
    try f.app("Applications/CodeGraff.app", "com.codegraff.app", "theirs\n");
    try testing.expect(try migrateIn(&f, "Applications/Harness.app") == .occupied);
    try expectRead(&f, "Applications/CodeGraff.app/Contents/MacOS/harness-nano", "theirs\n");
    try expectRead(&f, "Applications/Harness.app/Contents/MacOS/harness-nano", "ours\n");
    // No attempt, so no marker: nothing was tried.
    try testing.expect(!f.has("data/" ++ marker_name));
}

test "bundle rename: a second copy of this app at CodeGraff.app is left alone too" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init();
    defer f.deinit();
    try f.app("Applications/Harness.app", production_bundle_id, "old copy\n");
    try f.app("Applications/CodeGraff.app", production_bundle_id, "new copy\n");
    try testing.expect(try migrateIn(&f, "Applications/Harness.app") == .occupied);
    try expectRead(&f, "Applications/CodeGraff.app/Contents/MacOS/harness-nano", "new copy\n");
    try expectRead(&f, "Applications/Harness.app/Contents/MacOS/harness-nano", "old copy\n");
}

test "bundle rename: a dangling CodeGraff.app link still counts as occupied" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init();
    defer f.deinit();
    try f.app("Applications/Harness.app", production_bundle_id, "ours\n");
    try f.tmp.dir.symLink(testing.io, "Nowhere.app", "Applications/CodeGraff.app", .{ .is_directory = true });
    try testing.expect(try migrateIn(&f, "Applications/Harness.app") == .occupied);
    try expectRead(&f, "Applications/Harness.app/Contents/MacOS/harness-nano", "ours\n");
}

test "bundle rename: only a production Harness.app in an Applications folder, and only without a marker" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init();
    defer f.deinit();
    try f.app("Applications/Dev/Harness.app", "harness.codegraff.app.dev", "dev\n");
    try testing.expect(try migrateIn(&f, "Applications/Dev/Harness.app") == .not_applicable);
    try f.app("Downloads/Harness.app", production_bundle_id, "dl\n");
    try testing.expect(try migrateIn(&f, "Downloads/Harness.app") == .not_applicable);
    try f.app("Applications/Other.app", production_bundle_id, "other\n");
    try testing.expect(try migrateIn(&f, "Applications/Other.app") == .not_applicable);
    try f.app("Applications/Harness.app", "harness.codegraff.app.dev", "dev\n");
    try testing.expect(try migrateIn(&f, "Applications/Harness.app") == .not_applicable);
    try f.tmp.dir.deleteTree(testing.io, "Applications/Harness.app");
    try f.app("Applications/Harness.app", production_bundle_id, "ours\n");
    try f.tmp.dir.createDirPath(testing.io, "data");
    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "data/" ++ marker_name, .data = "rename failed: AccessDenied\n" });
    try testing.expect(try migrateIn(&f, "Applications/Harness.app") == .attempted_before);
    try testing.expect(!f.has("Applications/CodeGraff.app"));
}

test "bundle rename: the marker follows HARNESS_DATA_DIR, else ~/.harness" {
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    try testing.expect(try markerPath(testing.allocator, &env) == null);
    try env.put("HOME", "/Users/synthetic");
    const home = (try markerPath(testing.allocator, &env)).?;
    defer testing.allocator.free(home);
    // path.join uses the host separator, so this assertion holds on Windows too.
    const want_home = try std.fs.path.join(testing.allocator, &.{ "/Users/synthetic", ".harness", marker_name });
    defer testing.allocator.free(want_home);
    try testing.expectEqualStrings(want_home, home);
    try env.put("HARNESS_DATA_DIR", "/tmp/synthetic-data");
    const data = (try markerPath(testing.allocator, &env)).?;
    defer testing.allocator.free(data);
    const want_data = try std.fs.path.join(testing.allocator, &.{ "/tmp/synthetic-data", marker_name });
    defer testing.allocator.free(want_data);
    try testing.expectEqualStrings(want_data, data);
}

test "bundle rename: the relaunch opens the new bundle and keeps the launch's route, data and port" {
    var arena_state = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena_state.deinit();
    var env = std.process.Environ.Map.init(testing.allocator);
    defer env.deinit();
    const plain = try openArgs(arena_state.allocator(), &env, "/Applications/CodeGraff.app");
    try testing.expectEqual(@as(usize, 3), plain.len);
    try testing.expectEqualStrings("/Applications/CodeGraff.app", plain[2]);
    try env.put("HARNESS_OPEN_ROUTE", "harness://open/folder?path=%2Ftmp");
    try env.put("HARNESS_IPC_PORT", "49801");
    try env.put("HARNESS_DATA_DIR", "");
    try env.put("PATH", "/usr/bin");
    const args = try openArgs(arena_state.allocator(), &env, "/Applications/CodeGraff.app");
    const want = [_][]const u8{ "/usr/bin/open", "-n", "--env", "HARNESS_OPEN_ROUTE=harness://open/folder?path=%2Ftmp", "--env", "HARNESS_IPC_PORT=49801", "/Applications/CodeGraff.app" };
    try testing.expectEqual(want.len, args.len);
    for (want, args) |w, g| try testing.expectEqualStrings(w, g);
}

test "bundle rename: the engine LaunchAgent moves to the new bundle path" {
    if (builtin.os.tag == .windows) return error.SkipZigTest;
    var f = try Fixture.init();
    defer f.deinit();
    const plist_text =
        \\<plist><dict>
        \\  <key>ProgramArguments</key><array>
        \\    <string>/Users/s/Applications/Harness.app/Contents/MacOS/harness-engine</string>
        \\    <string>headless</string>
        \\  </array>
        \\  <key>StandardOutPath</key><string>/Users/s/.harness/logs/Harness.app.log</string>
        \\</dict></plist>
        \\
    ;
    try f.tmp.dir.writeFile(testing.io, .{ .sub_path = "agent.plist", .data = plist_text });
    const plist = try f.path("agent.plist");
    defer testing.allocator.free(plist);
    try testing.expect(try rewriteLaunchAgent(testing.allocator, testing.io, plist, "/Users/s/Applications/Harness.app", "/Users/s/Applications/CodeGraff.app"));
    const got = try f.read("agent.plist");
    defer testing.allocator.free(got);
    try testing.expect(std.mem.indexOf(u8, got, "<string>/Users/s/Applications/CodeGraff.app/Contents/MacOS/harness-engine</string>") != null);
    try testing.expect(std.mem.indexOf(u8, got, "Harness.app/Contents") == null);
    // Unrelated text keeps its words.
    try testing.expect(std.mem.indexOf(u8, got, "logs/Harness.app.log") != null);
    // Already moved, or another install's agent: unchanged.
    try testing.expect(!try rewriteLaunchAgent(testing.allocator, testing.io, plist, "/Users/s/Applications/Harness.app", "/Users/s/Applications/CodeGraff.app"));
    const missing = try f.path("none.plist");
    defer testing.allocator.free(missing);
    try testing.expect(!try rewriteLaunchAgent(testing.allocator, testing.io, missing, "/a/Harness.app", "/a/CodeGraff.app"));
}
