//! Current desktop task-tree rules (origin/main tool_call_rows.rs). All
//! outcomes derive from actual transcript parts, never invented activity.
const std = @import("std");
const tr = @import("transcript.zig");
const Allocator = std.mem.Allocator;

pub const row_height: f32 = 32;
pub const text_gap: f32 = 8;
pub const row_inset: f32 = 6;
pub const footer_height: f32 = 24;
pub const footer_gap: f32 = 6;

/// Whether opening the row shows anything its header doesn't: what came of
/// the call, or the whole command, path or query when the header had to cut
/// it (`header_fits`, from the actual header width) or flatten it. The call's
/// own JSON is never something to open: Tool access keeps the arguments.
pub fn hasVisibleBody(a: Allocator, p: *const tr.Part, header_fits: bool) bool {
    if (p.kind == .reasoning or hasResult(p)) return true;
    if (p.agent) return p.invocation.len > 0;
    if (!header_fits) return true;
    var arena: std.heap.ArenaAllocator = .init(a);
    defer arena.deinit();
    const call = fullCall(arena.allocator(), p) orelse return false;
    // Headers are plain labels; a URL in the body is a link to follow.
    if (@import("browser_url.zig").findBareUrl(call, 0) != null) return true;
    // File headers show a basename, not the full path.
    const shown = if (p.path.len > 0) @import("file_icons.zig").basename(p.path) else p.text.items;
    return !std.mem.eql(u8, call, shown);
}

/// Whether the call left something to read: output, a diff or its counts.
pub fn hasResult(p: *const tr.Part) bool {
    return p.output.len > 0 or p.output_ref.len > 0 or p.diff_new != null or p.stats.len > 0;
}

/// The command, path, pattern, address or query a call was made with, as it
/// was written. Null for a call that has none of them. Strings go in `a`,
/// an arena.
pub fn fullCall(a: Allocator, p: *const tr.Part) ?[]const u8 {
    const field: []const u8 = switch (p.tool) {
        .exec => "command",
        .readFile, .writeFile, .editFile, .applyPatch => "path",
        .glob, .search => "pattern",
        .webFetch => "url",
        .webSearch => "query",
        .todo, .mcp, .unknown => return null,
    };
    if (p.invocation.len == 0) return null;
    const call = std.json.parseFromSliceLeaky(std.json.Value, a, p.invocation, .{}) catch return null;
    if (call != .object) return null;
    const value = call.object.get(field) orelse return null;
    if (value != .string or value.string.len == 0) return null;
    if (p.tool == .search) if (call.object.get("path")) |path| if (path == .string)
        return std.fmt.allocPrint(a, "{s} in {s}", .{ value.string, path.string }) catch null;
    return value.string;
}

pub const Result = union(enum) {
    running: ?u64,
    settled,
    summary: []const u8,
    diff: struct { additions: u64, deletions: u64 },
    failed: []const u8,
    passed: []const u8,
};

pub fn result(a: Allocator, p: *const tr.Part, elapsed_ms: ?u64) Result {
    if (!p.resolved) return .{ .running = elapsed_ms };
    if (p.stats.len > 1) return .{ .summary = std.fmt.allocPrint(a, "{d} files", .{p.stats.len}) catch "" };
    if (p.stats.len == 1) return .{ .diff = .{ .additions = p.stats[0].additions, .deletions = p.stats[0].deletions } };
    if (p.diff_new != null or p.additions > 0 or p.deletions > 0)
        return .{ .diff = .{ .additions = p.additions, .deletions = p.deletions } };
    if (p.tool == .exec) {
        // Only command output is a test report. A read/search containing
        // "3 failed" isn't a failed test; the exit status must agree.
        if (captureCount(p.output, "failed")) |n| {
            if (n > 0) return if (p.is_error)
                .{ .failed = std.fmt.allocPrint(a, "{d} failed", .{n}) catch "failed" }
            else
                .settled;
        }
        if (!p.is_error) if (captureCount(p.output, "passed")) |n| return .{ .passed = std.fmt.allocPrint(a, "{d} passed", .{n}) catch "passed" };
    }
    if (searchSummary(a, p)) |s| return .{ .summary = s };
    if (p.is_error) return .{ .failed = "failed" };
    return .settled;
}

fn captureCount(text: []const u8, word: []const u8) ?u64 {
    var i: usize = 0;
    while (i + word.len <= text.len) : (i += 1) {
        if (!std.ascii.eqlIgnoreCase(text[i .. i + word.len], word)) continue;
        if (i > 0 and text[i - 1] == ' ') {
            var start = i - 1;
            while (start > 0 and std.ascii.isDigit(text[start - 1])) start -= 1;
            if (start < i - 1) return std.fmt.parseInt(u64, text[start .. i - 1], 10) catch null;
        }
        const end = i + word.len;
        if (end < text.len and text[end] == ':') {
            var start = end + 1;
            while (start < text.len and std.ascii.isWhitespace(text[start])) start += 1;
            var stop = start;
            while (stop < text.len and std.ascii.isDigit(text[stop])) stop += 1;
            if (stop > start) return std.fmt.parseInt(u64, text[start..stop], 10) catch null;
        }
    }
    return null;
}

fn searchSummary(a: Allocator, p: *const tr.Part) ?[]const u8 {
    if (p.tool != .search and p.tool != .glob) return null;
    // The decoder retains a sidecar ref for outputs whose total cannot be
    // recovered from the summary. Do not mislabel a truncated result.
    if (p.output_ref.len > 0) return null;
    var n: usize = 0;
    var lines = std.mem.tokenizeAny(u8, p.output, "\r\n");
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \t");
        if (line.len == 0) continue;
        if (std.mem.endsWith(u8, line, "…") or std.mem.endsWith(u8, line, "...")) return null;
        if (p.tool == .search) {
            const colon = std.mem.indexOfScalar(u8, line, ':') orelse return null;
            const tail = line[colon + 1 ..];
            const stop = std.mem.indexOfScalar(u8, tail, ':') orelse tail.len;
            if (stop == 0) return null;
            for (tail[0..stop]) |b| if (!std.ascii.isDigit(b)) return null;
        } else if (std.mem.indexOfScalar(u8, line, ' ') != null) return null;
        n += 1;
    }
    if (n == 0) return null;
    return std.fmt.allocPrint(a, "{d} {s}", .{ n, if (p.tool == .glob) (if (n == 1) "file" else "files") else (if (n == 1) "match" else "matches") }) catch null;
}

/// Per-path totals, in first-touch order. Failed edits still carry the
/// engine's structured diff when one was actually supplied, as desktop does.
pub fn diffs(a: Allocator, parts: []const tr.Part) []const tr.Stat {
    var out: std.ArrayList(tr.Stat) = .empty;
    for (parts) |p| {
        if (p.kind != .tool or p.agent) continue;
        if (p.stats.len > 0) {
            for (p.stats) |s| merge(a, &out, s);
        } else if (p.diff_new != null or p.additions > 0 or p.deletions > 0) {
            if (p.path.len > 0) merge(a, &out, .{ .path = p.path, .additions = p.additions, .deletions = p.deletions });
        }
    }
    return out.items;
}

fn merge(a: Allocator, out: *std.ArrayList(tr.Stat), s: tr.Stat) void {
    for (out.items) |*old| if (std.mem.eql(u8, old.path, s.path)) {
        old.additions +|= s.additions;
        old.deletions +|= s.deletions;
        return;
    };
    out.append(a, s) catch {};
}

pub fn live(parts: []const tr.Part) bool {
    for (parts) |p| if (p.kind == .tool and !p.agent and !p.resolved) return true;
    return false;
}

/// Unicode-safe, same glyph set, head/tail lengths and phase as desktop.
pub fn scramble(a: Allocator, text: []const u8, phase: f32) []const u8 {
    const view = std.unicode.Utf8View.init(text) catch return text;
    var it = view.iterator();
    var n: usize = 0;
    while (it.nextCodepointSlice() != null) n += 1;
    if (n < 6) return text;
    const head = std.math.clamp(n / 4, 2, 8);
    const tail = std.math.clamp(n / 4, 2, 10);
    if (head + tail >= n) return text;
    const glyphs = [_][]const u8{ "a", "c", "e", "k", "m", "n", "o", "r", "s", "u", "v", "x", "z", "·", "-", "_", "=", "+" };
    const seed = @as(usize, @intFromFloat(@floor(@max(phase, 0) * 97))) *% 31 +% n;
    var out: std.ArrayList(u8) = .empty;
    it = view.iterator();
    var i: usize = 0;
    while (it.nextCodepointSlice()) |cp| : (i += 1) {
        out.appendSlice(a, if (i < head or i >= n - tail or std.mem.eql(u8, cp, "/") or std.mem.eql(u8, cp, "\\") or std.mem.eql(u8, cp, " ")) cp else glyphs[(seed +% (i *% 17)) % glyphs.len]) catch return text;
    }
    return out.items;
}

/// Completed steps can be shorter than a tick of the live timer.
pub fn workTime(buf: []u8, ms: u64) []const u8 {
    if (ms < 1000) return std.fmt.bufPrint(buf, "{d} ms", .{ms}) catch "";
    return timer(buf, ms);
}

pub fn timer(buf: []u8, ms: u64) []const u8 {
    const seconds = @as(f64, @floatFromInt(ms)) / 1000;
    return if (ms < 10_000) std.fmt.bufPrint(buf, "{d:.1}s", .{seconds}) catch "" else std.fmt.bufPrint(buf, "{d:.0}s", .{seconds}) catch "";
}

pub fn easeOutQuint(raw: f32) f32 {
    const t = 1 - std.math.clamp(raw, 0, 1);
    return 1 - t * t * t * t * t;
}

pub fn rowProgress(start: ?f64, now: f64, reduce: bool) f32 {
    const s = start orelse return 1;
    if (reduce) return 1;
    const t: f32 = @floatCast(std.math.clamp((now - s) / 0.360, 0, 1));
    return if (t >= 1) 1 else if (t <= 0) 0 else 1 - std.math.pow(f32, 2, -10 * t);
}

/// A tool badge is a link only within its chat's checkout. Absolute paths
/// must share a component boundary; relative traversal cannot escape it.
pub fn workspacePath(a: Allocator, root: []const u8, path: []const u8) ?[]const u8 {
    if (root.len == 0 or path.len == 0 or path.len > 4096 or std.mem.indexOfAny(u8, path, "\r\n\x00") != null) return null;
    const windows = (root.len >= 2 and root[1] == ':') or std.mem.startsWith(u8, root, "\\\\");
    const normalized_root = if (windows) a.dupe(u8, root) catch return null else root;
    const normalized_path = if (windows) a.dupe(u8, path) catch return null else path;
    if (windows) {
        for (@constCast(normalized_root)) |*b| if (b.* == '\\') {
            b.* = '/';
        };
        for (@constCast(normalized_path)) |*b| if (b.* == '\\') {
            b.* = '/';
        };
    }
    var relative = normalized_path;
    const absolute = std.mem.startsWith(u8, relative, "/") or (relative.len >= 2 and relative[1] == ':');
    if (absolute) {
        const base = std.mem.trimEnd(u8, normalized_root, "/");
        if (relative.len <= base.len or relative[base.len] != '/') return null;
        const prefix = relative[0..base.len];
        if (if (windows) !std.ascii.eqlIgnoreCase(prefix, base) else !std.mem.eql(u8, prefix, base)) return null;
        relative = relative[base.len + 1 ..];
    }
    var components: std.ArrayList([]const u8) = .empty;
    var it = std.mem.tokenizeScalar(u8, relative, '/');
    while (it.next()) |part| {
        if (std.mem.eql(u8, part, ".")) continue;
        if (std.mem.eql(u8, part, "..")) {
            if (components.items.len == 0) return null;
            _ = components.pop();
        } else components.append(a, part) catch return null;
    }
    if (components.items.len == 0) return null;
    return std.mem.join(a, "/", components.items) catch null;
}

test "ux run: a row opens onto what its header cut or what came of it, never onto the call's JSON" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p: tr.Part = .{ .id = @constCast("synthetic"), .kind = .tool, .tool = .exec, .is_error = true, .invocation = @constCast("{\"kind\":\"exec\",\"command\":\"make\\n  check\",\"cwd\":\"/synthetic\"}") };
    p.text.items = @constCast("make check");
    try std.testing.expectEqualStrings("make\n  check", fullCall(a, &p).?);
    // A failure that left no word of why has nothing to open.
    p.invocation = @constCast("{\"kind\":\"exec\",\"command\":\"make check\"}");
    try std.testing.expect(!hasVisibleBody(a, &p, true));
    try std.testing.expect(!hasResult(&p));
    p.tool = .readFile;
    p.path = @constCast("notes/synthetic.md");
    p.invocation = @constCast("{\"kind\":\"readFile\",\"path\":\"notes/synthetic.md\"}");
    try std.testing.expect(hasVisibleBody(a, &p, true));
    try std.testing.expectEqualStrings("notes/synthetic.md", fullCall(a, &p).?);
    p.path = &.{};
    p.tool = .mcp;
    p.invocation = @constCast("{\"kind\":\"mcp\",\"server\":\"notes\",\"tool\":\"find\"}");
    try std.testing.expect(!hasVisibleBody(a, &p, true));
    try std.testing.expect(hasVisibleBody(a, &p, false));
    try std.testing.expect(fullCall(a, &p) == null);
}

test "retention 309 body suppression is semantic and never discards arguments or results" {
    var p: tr.Part = .{ .id = @constCast("synthetic"), .kind = .tool, .tool = .exec, .text = .empty, .invocation = @constCast("{\"kind\":\"exec\",\"command\":\"echo synthetic\"}") };
    p.text.items = @constCast("echo synthetic");
    const a = std.testing.allocator;
    try std.testing.expect(!hasVisibleBody(a, &p, true));
    try std.testing.expect(hasVisibleBody(a, &p, false));
    // Pretty JSON is multiline, but its argument is still one short line.
    p.invocation = @constCast("{\n  \"command\": \"echo synthetic\",\n  \"kind\": \"exec\"\n}");
    try std.testing.expect(!hasVisibleBody(a, &p, true));
    p.invocation = @constCast("{\"kind\":\"exec\",\"command\":\"echo synthetic\",\"cwd\":\"/synthetic\"}");
    try std.testing.expect(!hasVisibleBody(a, &p, true));
    p.invocation = @constCast("{\"kind\":\"exec\",\"command\":\"echo\\nsynthetic\"}");
    try std.testing.expect(hasVisibleBody(a, &p, true));
    p.invocation = @constCast("{\"kind\":\"exec\",\"command\":\"echo synthetic\"}");
    p.output = @constCast("<script>synthetic()</script> https://example.invalid/synthetic");
    try std.testing.expect(hasVisibleBody(a, &p, true));
    p.output = &.{};
    p.output_ref = @constCast("synthetic-sidecar");
    try std.testing.expect(hasVisibleBody(a, &p, true));
    p.output_ref = &.{};
    p.diff_new = @constCast("synthetic diff");
    try std.testing.expect(hasVisibleBody(a, &p, true));
    p.diff_new = null;
    p.stats = @constCast(&[_]tr.Stat{.{ .path = "synthetic.zig", .additions = 1, .deletions = 0 }});
    try std.testing.expect(hasVisibleBody(a, &p, true));
    p.stats = &.{};
    p.text.items = @constCast("echo https://example.invalid");
    p.invocation = @constCast("{\"kind\":\"exec\",\"command\":\"echo https://example.invalid\"}");
    try std.testing.expect(hasVisibleBody(a, &p, true));
    p.tool = .search;
    p.text.items = @constCast("synthetic in src");
    p.invocation = @constCast("{\"kind\":\"search\",\"pattern\":\"synthetic\",\"path\":\"src\"}");
    try std.testing.expect(!hasVisibleBody(a, &p, true));
    p.invocation = @constCast("{\"kind\":\"search\",\"pattern\":\"synthetic\",\"path\":\"src\",\"maxResults\":10}");
    try std.testing.expect(!hasVisibleBody(a, &p, true));
    p.tool = .webFetch;
    p.invocation = @constCast("{\"kind\":\"webFetch\",\"url\":\"https://example.invalid\"}");
    try std.testing.expect(hasVisibleBody(a, &p, true));
}

test "tool file links stay within the containing checkout" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings("src/a.zig", workspacePath(a, "/synthetic", "/synthetic/src/a.zig").?);
    try std.testing.expectEqualStrings("src/a.zig", workspacePath(a, "/synthetic", "./src/x/../a.zig").?);
    try std.testing.expect(workspacePath(a, "/synthetic", "/synthetic-other/a.zig") == null);
    try std.testing.expect(workspacePath(a, "/synthetic", "../a.zig") == null);
    try std.testing.expectEqualStrings("src/a.zig", workspacePath(a, "C:\\synthetic", "c:\\synthetic\\src\\a.zig").?);
    try std.testing.expect(workspacePath(a, "C:\\synthetic", "C:\\outside\\a.zig") == null);
}

test "tree results require real output and matching command exit status" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var p: tr.Part = .{ .id = @constCast("synthetic"), .kind = .tool, .tool = .exec, .resolved = true, .output = @constCast("48 passed; 0 failed") };
    try std.testing.expectEqualStrings("48 passed", result(a, &p, null).passed);
    p.is_error = true;
    try std.testing.expectEqualStrings("failed", result(a, &p, null).failed);
    p.output = @constCast("2 failed");
    try std.testing.expectEqualStrings("2 failed", result(a, &p, null).failed);
    p.is_error = false;
    try std.testing.expect(result(a, &p, null) == .settled);
    p.tool = .readFile;
    try std.testing.expect(result(a, &p, null) == .settled);
    p.resolved = false;
    try std.testing.expectEqual(@as(?u64, null), result(a, &p, null).running);
}

test "search counts only complete real match lines, not summary prose" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    var p: tr.Part = .{ .id = @constCast("synthetic"), .kind = .tool, .tool = .search, .resolved = true, .output = @constCast("src/a.zig:2:one\nsrc/b.zig:4:two") };
    try std.testing.expectEqualStrings("2 matches", result(arena.allocator(), &p, null).summary);
    p.output = @constCast("No matches found");
    try std.testing.expect(result(arena.allocator(), &p, null) == .settled);
    p.output = @constCast("src/a.zig:2:one\n…");
    try std.testing.expect(result(arena.allocator(), &p, null) == .settled);
}

test "scramble preserves unicode ends and separators and reduced motion snaps" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const s = scramble(arena.allocator(), "src/synthetic/路径.zig", 0.3);
    try std.testing.expect(std.mem.startsWith(u8, s, "src/"));
    try std.testing.expect(std.mem.endsWith(u8, s, ".zig"));
    try std.testing.expect(std.unicode.utf8ValidateSlice(s));
    try std.testing.expectEqual(@as(f32, 1), rowProgress(1, 0, true));
}

test "aggregate diffs merge a path once and saturate counts" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const ps = [_]tr.Part{
        .{ .id = @constCast("a"), .kind = .tool, .stats = @constCast(&[_]tr.Stat{.{ .path = "src/a.zig", .additions = 3, .deletions = 1 }}) },
        .{ .id = @constCast("b"), .kind = .tool, .path = @constCast("src/a.zig"), .additions = 2 },
    };
    const stats = diffs(arena.allocator(), &ps);
    try std.testing.expectEqual(@as(usize, 1), stats.len);
    try std.testing.expectEqual(@as(u64, 5), stats[0].additions);
    try std.testing.expectEqual(@as(u64, 1), stats[0].deletions);
}
