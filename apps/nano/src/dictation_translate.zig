//! On-device speak-to-translate catalog and macOS `harness-translate` helper runner.
//! Pure catalog & argument formatting are cross-platform; OS execution uses `std.process.run`.
const std = @import("std");
const builtin = @import("builtin");

pub const Target = enum {
    off,
    en,
    es,
    fr,
    de,
    ja,
    zh_hans,
    ko,
    pt,
    it,
    hi,

    pub const presets = [_]Target{ .es, .fr, .de, .ja };
    pub const selectable = [_]Target{ .en, .es, .fr, .de, .ja, .zh_hans, .ko, .pt, .it, .hi };

    pub fn code(t: Target) []const u8 {
        return switch (t) {
            .off => "",
            .en => "en",
            .es => "es",
            .fr => "fr",
            .de => "de",
            .ja => "ja",
            .zh_hans => "zh-Hans",
            .ko => "ko",
            .pt => "pt",
            .it => "it",
            .hi => "hi",
        };
    }

    pub fn label(t: Target) []const u8 {
        return switch (t) {
            .off => "Off",
            .en => "English",
            .es => "Spanish",
            .fr => "French",
            .de => "German",
            .ja => "Japanese",
            .zh_hans => "Chinese",
            .ko => "Korean",
            .pt => "Portuguese",
            .it => "Italian",
            .hi => "Hindi",
        };
    }

    pub fn shortCode(t: Target) []const u8 {
        return switch (t) {
            .off => "",
            .en => "EN",
            .es => "ES",
            .fr => "FR",
            .de => "DE",
            .ja => "JA",
            .zh_hans => "ZH",
            .ko => "KO",
            .pt => "PT",
            .it => "IT",
            .hi => "HI",
        };
    }

    pub fn badge(t: Target) []const u8 {
        return switch (t) {
            .off => "",
            .en => "-> EN",
            .es => "-> ES",
            .fr => "-> FR",
            .de => "-> DE",
            .ja => "-> JA",
            .zh_hans => "-> ZH",
            .ko => "-> KO",
            .pt => "-> PT",
            .it => "-> IT",
            .hi => "-> HI",
        };
    }

    pub fn nextSelectable(t: Target) Target {
        for (selectable, 0..) |item, i| {
            if (item == t) return selectable[(i + 1) % selectable.len];
        }
        return .es;
    }

    pub fn fromKey(raw: ?[]const u8) Target {
        const k = std.mem.trim(u8, raw orelse return .es, " \t\r\n");
        if (k.len == 0) return .es;
        for (std.enums.values(Target)) |t| {
            if (std.ascii.eqlIgnoreCase(@tagName(t), k) or (t.code().len > 0 and std.ascii.eqlIgnoreCase(t.code(), k))) return t;
        }
        return .es;
    }
};

pub const PackState = enum {
    unknown,
    installed,
    supported,
    unsupported,
    helper_missing,
};

pub const TranslateError = error{
    HelperMissing,
    PackNotInstalled,
    Unsupported,
    TimedOut,
    Failed,
};

/// Resolves the `harness-translate` helper binary next to the current executable, or via `HARNESS_TRANSLATE_BIN`.
pub fn resolveHelperPath(gpa: std.mem.Allocator, io: std.Io) ?[]u8 {
    if (comptime builtin.os.tag != .macos) return null;
    if (builtin.link_libc) {
        if (std.c.getenv("HARNESS_TRANSLATE_BIN")) |raw| {
            const path = std.mem.span(raw);
            if (path.len > 0 and fileExists(io, path)) return gpa.dupe(u8, path) catch null;
        }
    }
    var exe_buf: [std.fs.max_path_bytes]u8 = undefined;
    const n = std.process.executablePath(io, &exe_buf) catch return null;
    const exe_path = exe_buf[0..n];
    const dir = std.fs.path.dirname(exe_path) orelse return null;
    const sibling = std.fs.path.join(gpa, &.{ dir, "harness-translate" }) catch return null;
    if (fileExists(io, sibling)) return sibling;
    gpa.free(sibling);
    return null;
}

fn fileExists(io: std.Io, p: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, p, .{}) catch return false;
    return true;
}

pub fn checkPack(gpa: std.mem.Allocator, io: std.Io, helper_path: ?[]const u8, target: Target) PackState {
    if (target == .off) return .unknown;
    const hp = helper_path orelse return .helper_missing;
    if (!std.process.can_spawn) return .unsupported;
    const timeout: std.Io.Timeout = .{ .duration = .{ .raw = .fromMilliseconds(2500), .clock = .awake } };
    const res = std.process.run(gpa, io, .{
        .argv = &.{ hp, "--check", target.code() },
        .stdout_limit = .limited(256),
        .stderr_limit = .limited(1024),
        .timeout = timeout.toDeadline(io),
    }) catch return .unknown;
    defer gpa.free(res.stdout);
    defer gpa.free(res.stderr);
    const trimmed = std.mem.trim(u8, res.stdout, " \t\r\n");
    if (std.mem.eql(u8, trimmed, "installed")) return .installed;
    if (std.mem.eql(u8, trimmed, "supported")) return .supported;
    if (std.mem.eql(u8, trimmed, "unsupported")) return .unsupported;
    return .unknown;
}

/// Runs on-device translation via `harness-translate --translate <code>` reading UTF-8 text from stdin.
/// Caller frees returned slice on success.
pub fn translate(gpa: std.mem.Allocator, io: std.Io, helper_path: ?[]const u8, target: Target, text: []const u8) ![]u8 {
    if (target == .off or text.len == 0) return gpa.dupe(u8, text);
    const hp = helper_path orelse return error.HelperMissing;
    if (comptime !std.process.can_spawn) return error.Unsupported;

    var child = std.process.spawn(io, .{
        .argv = &.{ hp, "--translate", target.code(), "--source", "auto" },
        .stdin = .pipe,
        .stdout = .pipe,
        .stderr = .pipe,
    }) catch return error.HelperMissing;
    errdefer child.kill(io);

    if (child.stdin) |stdin_file| {
        stdin_file.writeStreamingAll(io, text) catch {};
        stdin_file.close(io);
        child.stdin = null;
    }

    var stdout_buf: []u8 = &.{};
    defer if (stdout_buf.len > 0) gpa.free(stdout_buf);
    if (child.stdout) |out_file| {
        var rbuf: [4096]u8 = undefined;
        var reader = out_file.readerStreaming(io, &rbuf);
        stdout_buf = reader.interface.allocRemaining(gpa, .limited(256 * 1024)) catch &.{};
    }

    var stderr_buf: []u8 = &.{};
    defer if (stderr_buf.len > 0) gpa.free(stderr_buf);
    if (child.stderr) |err_file| {
        var ebuf: [1024]u8 = undefined;
        var reader = err_file.readerStreaming(io, &ebuf);
        stderr_buf = reader.interface.allocRemaining(gpa, .limited(16 * 1024)) catch &.{};
    }

    const term = child.wait(io) catch return error.Failed;
    switch (term) {
        .exited => |code| {
            if (code == 0) {
                const out = std.mem.trim(u8, stdout_buf, "\r\n");
                return gpa.dupe(u8, if (out.len > 0) out else text);
            }
            if (std.mem.indexOf(u8, stderr_buf, "pack_not_installed") != null) return error.PackNotInstalled;
            if (std.mem.indexOf(u8, stderr_buf, "pack_unsupported") != null) return error.Unsupported;
            return error.Failed;
        },
        else => return error.Failed,
    }
}

test "dictation translate: target catalog parsing and badges" {
    try std.testing.expectEqual(Target.es, Target.fromKey(null));
    try std.testing.expectEqual(Target.zh_hans, Target.fromKey("zh-Hans"));
    try std.testing.expectEqual(Target.zh_hans, Target.fromKey("zh_hans"));
    try std.testing.expectEqual(Target.ja, Target.fromKey("JA"));
    try std.testing.expectEqualStrings("-> ES", Target.es.badge());
    try std.testing.expectEqualStrings("French", Target.fr.label());
    try std.testing.expectEqual(Target.en, Target.hi.nextSelectable());
    try std.testing.expectEqual(Target.es, Target.en.nextSelectable());
}
