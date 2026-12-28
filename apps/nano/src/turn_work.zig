//! What an agent's turn changed, for the quiet line under its finished
//! reply ("3 files changed  +12 −4 · Review", view_turn_work.zig). It
//! counts the turn's own successful edits, never the working tree.
const std = @import("std");
const Allocator = std.mem.Allocator;
const transcript = @import("transcript.zig");

/// Files a turn edited, with summed line counts.
pub const TurnChanges = struct {
    /// Edited paths in first-touch order, each once.
    files: []const []const u8,
    additions: u64,
    deletions: u64,
};

/// Where the turn holding `entries[i]` starts and ends: after the human
/// prompt before it, up to the next one.
pub fn turnBounds(entries: []const transcript.Entry, i: usize) struct { start: usize, end: usize } {
    var start = i;
    while (start > 0 and !entries[start - 1].isHumanPrompt()) start -= 1;
    var end = i + 1;
    while (end < entries.len and !entries[end].isHumanPrompt()) end += 1;
    return .{ .start = start, .end = end };
}

/// A call that edited files: an edit tool's, or any that reports per-file
/// counts. Failed calls and subagents' links are none.
pub fn edits(p: transcript.Part) bool {
    if (p.kind != .tool or p.is_error or p.agent) return false;
    return switch (p.tool) {
        .writeFile, .editFile, .applyPatch => true,
        else => p.stats.len > 0,
    };
}

/// Successful file edits in `turn`, or null when it changed none
/// (`latest_turn_changes`).
fn changesIn(a: Allocator, turn: []const transcript.Entry) ?TurnChanges {
    var files: std.ArrayList([]const u8) = .empty;
    var t: TurnChanges = .{ .files = &.{}, .additions = 0, .deletions = 0 };
    for (turn) |e| {
        if (e.role != .assistant) continue;
        for (e.parts.items) |p| {
            if (!edits(p)) continue;
            t.additions +|= p.additions;
            t.deletions +|= p.deletions;
            // The stats' paths (a patch's files), else the call's own.
            var paths = std.mem.tokenizeScalar(u8, p.stat_paths, '\n');
            var any = false;
            while (paths.next()) |path| {
                any = true;
                add(a, &files, path);
            }
            if (!any and p.path.len > 0) add(a, &files, p.path);
        }
    }
    if (files.items.len == 0) return null;
    t.files = files.items;
    return t;
}

/// The line under a finished turn that changed files: "3 files changed",
/// "+12" and "−4" (each only when it isn't zero), then Review.
pub const Line = struct {
    files: usize,
    additions: u64,
    deletions: u64,
    buf: [80]u8 = undefined,
    title_len: u8 = 0,
    added_len: u8 = 0,
    removed_len: u8 = 0,

    pub const action = "Review";

    /// "1 file changed" / "3 files changed".
    pub fn title(l: *const Line) []const u8 {
        return l.buf[0..l.title_len];
    }

    /// "+12", or "" when nothing was added.
    pub fn added(l: *const Line) []const u8 {
        return l.buf[l.title_len..][0..l.added_len];
    }

    /// "−4", or "" when nothing was removed.
    pub fn removed(l: *const Line) []const u8 {
        return l.buf[@as(usize, l.title_len) + l.added_len ..][0..l.removed_len];
    }

    /// Its accessible name: the words it shows, in order.
    pub fn label(l: *const Line, buf: []u8) []const u8 {
        var w: std.Io.Writer = .fixed(buf);
        w.writeAll(l.title()) catch return l.title();
        for ([_][]const u8{ l.added(), l.removed() }) |count| if (count.len > 0) {
            w.print(" {s}", .{count}) catch return l.title();
        };
        w.writeAll(" · " ++ action) catch return l.title();
        return w.buffered();
    }
};

/// The line for `changes`, or null when the turn changed nothing.
pub fn turnChangesLine(changes: ?TurnChanges) ?Line {
    const t = changes orelse return null;
    if (t.files.len == 0) return null;
    var l: Line = .{ .files = t.files.len, .additions = t.additions, .deletions = t.deletions };
    const title = if (t.files.len == 1)
        std.fmt.bufPrint(&l.buf, "1 file changed", .{}) catch return null
    else
        std.fmt.bufPrint(&l.buf, "{d} files changed", .{t.files.len}) catch return null;
    l.title_len = @intCast(title.len);
    if (t.additions > 0) {
        const s = std.fmt.bufPrint(l.buf[l.title_len..], "+{d}", .{t.additions}) catch return null;
        l.added_len = @intCast(s.len);
    }
    if (t.deletions > 0) {
        const s = std.fmt.bufPrint(l.buf[@as(usize, l.title_len) + l.added_len ..], "−{d}", .{t.deletions}) catch return null;
        l.removed_len = @intCast(s.len);
    }
    return l;
}

/// The changes the line under `entries[i]` reports: null unless it is the
/// last reply of its turn, nothing in the turn is still streaming, and the
/// turn changed a file.
pub fn turnChanges(a: Allocator, entries: []const transcript.Entry, i: usize) ?TurnChanges {
    if (i >= entries.len or entries[i].role != .assistant) return null;
    const b = turnBounds(entries, i);
    for (entries[i + 1 .. b.end]) |e| if (e.role == .assistant) return null;
    for (entries[b.start..b.end]) |e| if (e.role == .assistant and e.status == .streaming) return null;
    return changesIn(a, entries[b.start..b.end]);
}

/// Whether `entries[i]` is in the transcript's latest turn: no human
/// prompt comes after it.
pub fn isLatestTurn(entries: []const transcript.Entry, i: usize) bool {
    if (i >= entries.len) return false;
    for (entries[i + 1 ..]) |*e| if (e.isHumanPrompt()) return false;
    return true;
}

/// Whether a turn after `entries[i]`'s changed a file: the line under it is
/// then no longer the one that says where the chat's work stands.
pub fn changedSince(entries: []const transcript.Entry, i: usize) bool {
    if (i >= entries.len) return false;
    for (entries[turnBounds(entries, i).end..]) |e| {
        if (e.role != .assistant) continue;
        for (e.parts.items) |p| if (edits(p) and (p.path.len > 0 or std.mem.trim(u8, p.stat_paths, "\n").len > 0)) return true;
    }
    return false;
}

fn add(a: Allocator, files: *std.ArrayList([]const u8), path: []const u8) void {
    for (files.items) |f| if (std.mem.eql(u8, f, path)) return;
    files.append(a, path) catch {};
}

/// A `diff`'s lines added and removed (`harness_doc::diff_stat`): every
/// line of a new file, else the shortest edit between the two texts.
pub fn diffStat(gpa: Allocator, old: ?[]const u8, new: []const u8) struct { additions: u64, deletions: u64 } {
    const before = old orelse return .{ .additions = lineCount(new), .deletions = 0 };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const a = arena.allocator();
    const xs = lines(a, before) catch return .{ .additions = 0, .deletions = 0 };
    const ys = lines(a, new) catch return .{ .additions = 0, .deletions = 0 };
    // Common head and tail first: an edit's lines are usually few.
    var lo: usize = 0;
    while (lo < xs.len and lo < ys.len and std.mem.eql(u8, xs[lo], ys[lo])) lo += 1;
    var hx = xs.len;
    var hy = ys.len;
    while (hx > lo and hy > lo and std.mem.eql(u8, xs[hx - 1], ys[hy - 1])) {
        hx -= 1;
        hy -= 1;
    }
    const mx = xs[lo..hx];
    const my = ys[lo..hy];
    // The longest common subsequence of what's left, one row at a time; a
    // huge middle counts as all removed and all added.
    var common: usize = 0;
    if (mx.len > 0 and my.len > 0 and mx.len * my.len <= 4_000_000) {
        const prev = a.alloc(u32, my.len + 1) catch return .{ .additions = my.len, .deletions = mx.len };
        const row = a.alloc(u32, my.len + 1) catch return .{ .additions = my.len, .deletions = mx.len };
        @memset(prev, 0);
        for (mx) |x| {
            row[0] = 0;
            for (my, 1..) |y, j| row[j] = if (std.mem.eql(u8, x, y)) prev[j - 1] + 1 else @max(prev[j], row[j - 1]);
            @memcpy(prev, row);
        }
        common = prev[my.len];
    }
    return .{ .additions = my.len - common, .deletions = mx.len - common };
}

fn lineCount(s: []const u8) u64 {
    if (s.len == 0) return 0;
    var n: u64 = std.mem.count(u8, s, "\n");
    if (s[s.len - 1] != '\n') n += 1;
    return n;
}

fn lines(a: Allocator, s: []const u8) ![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitScalar(u8, s, '\n');
    while (it.next()) |l| try out.append(a, l);
    // A final newline doesn't start another line (`str::lines`).
    if (out.items.len > 0 and out.items[out.items.len - 1].len == 0) _ = out.pop();
    return out.items;
}

const testing = std.testing;

fn part(gpa: Allocator, tool: transcript.ToolKind, path: []const u8, is_error: bool) !transcript.Part {
    return .{ .id = try gpa.dupe(u8, "p"), .kind = .tool, .tool = tool, .path = try gpa.dupe(u8, path), .resolved = true, .is_error = is_error };
}

fn entry(gpa: Allocator, role: transcript.Role, parts: []const transcript.Part) !transcript.Entry {
    var e: transcript.Entry = .{ .id = try gpa.dupe(u8, "e"), .role = role, .status = .complete };
    try e.parts.appendSlice(gpa, parts);
    return e;
}

test "counts only the latest turn and skips failed edits (counts_only_the_latest_turn_and_skips_failed_edits)" {
    const gpa = testing.allocator;
    var entries = [_]transcript.Entry{
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{try part(gpa, .editFile, "old.rs", false)}),
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{
            try part(gpa, .editFile, "src/a.rs", false),
            try part(gpa, .editFile, "src/a.rs", false),
            try part(gpa, .editFile, "src/b.rs", true),
            try part(gpa, .exec, "", false),
        }),
    };
    defer for (&entries) |*e| e.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const t = turnChanges(arena.allocator(), &entries, entries.len - 1) orelse return error.NoChanges;
    try testing.expectEqual(@as(usize, 1), t.files.len);
    try testing.expectEqualStrings("src/a.rs", t.files[0]);
    const l = turnChangesLine(t) orelse return error.NoLine;
    try testing.expectEqualStrings("1 file changed", l.title());
}

test "no edits means no line (no_edits_means_no_card)" {
    const gpa = testing.allocator;
    var entries = [_]transcript.Entry{
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{try part(gpa, .exec, "", false)}),
    };
    defer for (&entries) |*e| e.deinit(gpa);
    try testing.expect(turnChanges(testing.allocator, &entries, 1) == null);
}

fn editPart(gpa: Allocator, id: []const u8, tool: transcript.ToolKind, path: []const u8, additions: u64, deletions: u64, is_error: bool) !transcript.Part {
    var p = try part(gpa, tool, path, is_error);
    gpa.free(p.id);
    p.id = try gpa.dupe(u8, id);
    p.additions = additions;
    p.deletions = deletions;
    return p;
}

fn changed(files: usize, additions: u64, deletions: u64) TurnChanges {
    const S = struct {
        const names: [12][]const u8 = @splat("synthetic.txt");
    };
    return .{ .files = S.names[0..files], .additions = additions, .deletions = deletions };
}

test "turn changes line says file or files by count" {
    const one = turnChangesLine(changed(1, 3, 1)) orelse return error.NoLine;
    try testing.expectEqualStrings("1 file changed", one.title());
    const two = turnChangesLine(changed(2, 3, 1)) orelse return error.NoLine;
    try testing.expectEqualStrings("2 files changed", two.title());
    const twelve = turnChangesLine(changed(12, 3, 1)) orelse return error.NoLine;
    try testing.expectEqualStrings("12 files changed", twelve.title());
    try testing.expectEqualStrings("Review", Line.action);
}

test "turn changes line shows only the counts that are not zero" {
    const both = turnChangesLine(changed(3, 12, 4)) orelse return error.NoLine;
    try testing.expectEqualStrings("+12", both.added());
    try testing.expectEqualStrings("−4", both.removed());
    var b: [96]u8 = undefined;
    try testing.expectEqualStrings("3 files changed +12 −4 · Review", both.label(&b));
    // A copy keeps its words: the slices are taken from the copy's buffer.
    const copy = both;
    try testing.expectEqualStrings("3 files changed", copy.title());
    const added_only = turnChangesLine(changed(1, 3, 0)) orelse return error.NoLine;
    try testing.expectEqualStrings("+3", added_only.added());
    try testing.expectEqualStrings("", added_only.removed());
    try testing.expectEqualStrings("1 file changed +3 · Review", added_only.label(&b));
    const removed_only = turnChangesLine(changed(1, 0, 7)) orelse return error.NoLine;
    try testing.expectEqualStrings("", removed_only.added());
    try testing.expectEqualStrings("−7", removed_only.removed());
    const neither = turnChangesLine(changed(2, 0, 0)) orelse return error.NoLine;
    try testing.expectEqualStrings("", neither.added());
    try testing.expectEqualStrings("", neither.removed());
    try testing.expectEqualStrings("2 files changed · Review", neither.label(&b));
    const huge = turnChangesLine(changed(1, std.math.maxInt(u64), std.math.maxInt(u64))) orelse return error.NoLine;
    try testing.expectEqualStrings("+18446744073709551615", huge.added());
    try testing.expectEqualStrings("−18446744073709551615", huge.removed());
}

test "turn changes line is absent for a turn that changed nothing" {
    try testing.expect(turnChangesLine(null) == null);
    try testing.expect(turnChangesLine(changed(0, 0, 0)) == null);
    try testing.expect(turnChangesLine(changed(0, 5, 2)) == null);
}

test "turn changes count each turn's own successful edits" {
    const gpa = testing.allocator;
    var entries = [_]transcript.Entry{
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{
            try editPart(gpa, "a", .editFile, "src/old.rs", 2, 1, false),
            try editPart(gpa, "b", .exec, "", 0, 0, false),
        }),
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{
            try editPart(gpa, "c", .editFile, "src/a.rs", 3, 1, false),
            try editPart(gpa, "d", .editFile, "src/a.rs", 2, 2, false),
            try editPart(gpa, "e", .writeFile, "notes/new.md", 5, 0, false),
            try editPart(gpa, "f", .editFile, "src/b.rs", 9, 9, true),
            try editPart(gpa, "g", .exec, "", 0, 0, false),
            try editPart(gpa, "h", .readFile, "src/c.rs", 0, 0, false),
        }),
    };
    defer for (&entries) |*e| e.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const first = turnChanges(arena.allocator(), &entries, 1) orelse return error.NoChanges;
    try testing.expectEqual(@as(usize, 1), first.files.len);
    try testing.expectEqualStrings("src/old.rs", first.files[0]);
    try testing.expectEqual(@as(u64, 2), first.additions);
    try testing.expectEqual(@as(u64, 1), first.deletions);
    const second = turnChanges(arena.allocator(), &entries, 3) orelse return error.NoChanges;
    try testing.expectEqual(@as(usize, 2), second.files.len);
    try testing.expectEqualStrings("src/a.rs", second.files[0]);
    try testing.expectEqualStrings("notes/new.md", second.files[1]);
    try testing.expectEqual(@as(u64, 10), second.additions);
    try testing.expectEqual(@as(u64, 3), second.deletions);
    // A prompt has no line of its own.
    try testing.expect(turnChanges(arena.allocator(), &entries, 0) == null);
    try testing.expect(turnChanges(arena.allocator(), &entries, 2) == null);
    try testing.expect(turnChanges(arena.allocator(), &entries, entries.len) == null);
}

test "turn changes belong to the turn's last reply" {
    const gpa = testing.allocator;
    var entries = [_]transcript.Entry{
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{try editPart(gpa, "a", .editFile, "src/a.rs", 1, 0, false)}),
        try entry(gpa, .assistant, &.{try editPart(gpa, "b", .applyPatch, "src/b.rs", 0, 2, false)}),
    };
    defer for (&entries) |*e| e.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try testing.expect(turnChanges(arena.allocator(), &entries, 1) == null);
    const t = turnChanges(arena.allocator(), &entries, 2) orelse return error.NoChanges;
    try testing.expectEqual(@as(usize, 2), t.files.len);
    try testing.expectEqual(@as(u64, 1), t.additions);
    try testing.expectEqual(@as(u64, 2), t.deletions);
}

test "turn changes wait for the turn to finish" {
    const gpa = testing.allocator;
    var entries = [_]transcript.Entry{
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{try editPart(gpa, "a", .editFile, "src/a.rs", 1, 0, false)}),
        try entry(gpa, .assistant, &.{try editPart(gpa, "b", .editFile, "src/b.rs", 1, 0, false)}),
    };
    defer for (&entries) |*e| e.deinit(gpa);
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    try testing.expect(turnChanges(arena.allocator(), &entries, 2) != null);
    entries[2].status = .streaming;
    try testing.expect(turnChanges(arena.allocator(), &entries, 2) == null);
    entries[2].status = .complete;
    entries[1].status = .streaming;
    try testing.expect(turnChanges(arena.allocator(), &entries, 2) == null);
    entries[1].status = .aborted;
    try testing.expect(turnChanges(arena.allocator(), &entries, 2) != null);
}

test "turn changes know the latest turn" {
    const gpa = testing.allocator;
    var entries = [_]transcript.Entry{
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{}),
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{}),
    };
    defer for (&entries) |*e| e.deinit(gpa);
    try testing.expect(!isLatestTurn(&entries, 1));
    try testing.expect(isLatestTurn(&entries, 3));
    try testing.expect(isLatestTurn(entries[0..2], 1));
}

test "ux run: work stands under the newest turn that changed a file, whatever was asked since" {
    const gpa = testing.allocator;
    var entries = [_]transcript.Entry{
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{try part(gpa, .editFile, "src/a.rs", false)}),
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{ try part(gpa, .exec, "", false), try part(gpa, .editFile, "src/b.rs", true), try part(gpa, .editFile, "", false) }),
        try entry(gpa, .user, &.{}),
        try entry(gpa, .assistant, &.{try part(gpa, .writeFile, "src/c.rs", false)}),
    };
    defer for (&entries) |*e| e.deinit(gpa);
    // A command, an edit that failed and one that names no file change nothing.
    try testing.expect(!changedSince(entries[0..4], 1));
    try testing.expect(changedSince(&entries, 1));
    try testing.expect(changedSince(&entries, 3));
    try testing.expect(!changedSince(&entries, 5));
    try testing.expect(!changedSince(&entries, entries.len));
}

test "a diff's lines added and removed are the shortest edit's" {
    const new_file = diffStat(testing.allocator, null, "a\nb\nc\n");
    try testing.expectEqual(@as(u64, 3), new_file.additions);
    try testing.expectEqual(@as(u64, 0), new_file.deletions);
    const edit = diffStat(testing.allocator, "a\nb\nc\nd\n", "a\nB\nc\nd\ne\n");
    try testing.expectEqual(@as(u64, 2), edit.additions);
    try testing.expectEqual(@as(u64, 1), edit.deletions);
    const same = diffStat(testing.allocator, "x\n", "x\n");
    try testing.expectEqual(@as(u64, 0), same.additions + same.deletions);
}
