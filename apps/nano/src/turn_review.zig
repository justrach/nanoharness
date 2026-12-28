//! A finished turn's edits, in call order. The same file may be edited
//! more than once. Preserve those steps rather than inventing a net patch.
const std = @import("std");
const Allocator = std.mem.Allocator;
const tr = @import("transcript.zig");
const work = @import("turn_work.zig");
const diff = @import("diff.zig");
const tool_diff = @import("tool_diff.zig");

pub const Snapshot = struct {
    arena: std.heap.ArenaAllocator,
    chat_id: ?[]const u8,
    entry_id: []const u8,
    prompt: []const u8,
    edits: []Edit,

    pub fn belongsTo(s: *const Snapshot, chat_id: ?[]const u8) bool {
        const id = s.chat_id orelse return chat_id == null;
        return std.mem.eql(u8, id, chat_id orelse return false);
    }
};

pub const Edit = struct {
    file: diff.File,
    additions: u64,
    deletions: u64,
    folded: bool = false,
    ref: ?[]const u8 = null,
    state: enum { summary, queued, pending, failed, invalid, ready } = .summary,
    truncated: bool = false,

    /// The app caches sidecars by full ref. Never keep a pointer to a
    /// request or to a transcript part while waiting for a reply.
    pub fn resolve(e: *Edit, a: *@import("app.zig").App, ar: Allocator) void {
        const ref = e.ref orelse return;
        if (e.state == .queued) {
            e.state = .pending;
            a.fetchToolBlob(ref);
        }
        if (e.state != .pending) return;
        const blob = a.tool_blobs.get(ref) orelse {
            e.state = .failed;
            return;
        };
        switch (blob.status) {
            .loading => return,
            .failed => e.state = .failed,
            .ready => e.load(a.gpa, ar, blob.text) catch {
                e.state = .invalid;
            },
        }
    }

    fn load(e: *Edit, gpa: Allocator, ar: Allocator, text: []const u8) !void {
        const ToolDiff = struct { path: []const u8, oldText: ?[]const u8 = null, newText: []const u8 };
        const record = try std.json.parseFromSlice(ToolDiff, gpa, text, .{ .ignore_unknown_fields = true });
        defer record.deinit();
        if (!std.mem.eql(u8, record.value.path, e.file.path)) return error.WrongPath;
        try e.fill(gpa, ar, record.value.oldText, record.value.newText);
    }

    /// Keep only the visible hunks. Release the line index, full texts
    /// and temporary LCS table before processing the next edit.
    fn fill(e: *Edit, gpa: Allocator, ar: Allocator, old: ?[]const u8, new: []const u8) !void {
        var scratch: std.heap.ArenaAllocator = .init(gpa);
        defer scratch.deinit();
        const source = try tool_diff.file(scratch.allocator(), e.file.path, old, new);
        const hunks = try ar.alloc(diff.Hunk, source.hunks.len);
        var changes: u64 = 0;
        for (source.hunks, hunks) |h, *kept| {
            const lines = try ar.dupe(diff.Line, h.lines);
            for (lines) |*line| {
                line.text = try ar.dupe(u8, line.text);
                if (line.kind == .add or line.kind == .del) changes += 1;
            }
            kept.* = .{ .header = try ar.dupe(u8, h.header), .lines = lines };
        }
        e.truncated = changes < @as(u64, source.additions) + source.deletions;
        e.file = source;
        e.file.hunks = hunks;
        e.state = .ready;
    }
};

pub fn capture(gpa: Allocator, chat_id: ?[]const u8, entries: []const tr.Entry, index: usize) !Snapshot {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer arena.deinit();
    const ar = arena.allocator();
    var edits: std.ArrayList(Edit) = .empty;
    const b = work.turnBounds(entries, index);
    for (entries[b.start..b.end]) |entry| {
        if (entry.role != .assistant) continue;
        for (entry.parts.items) |*p| {
            if (!work.edits(p.*)) continue;
            // Use the same path precedence as the transcript's counts.
            const fallback = [_]tr.Stat{.{
                .path = std.mem.trimEnd(u8, p.stat_paths, "\n"),
                .additions = p.additions,
                .deletions = p.deletions,
            }};
            const stats: []const tr.Stat = if (p.stats.len > 0) p.stats else &fallback;
            for (stats) |stat| {
                const path = if (stat.path.len != 0) stat.path else p.path;
                if (path.len == 0) continue;
                var edit: Edit = .{
                    .file = .{ .path = try ar.dupe(u8, path), .hunks = &.{} },
                    .additions = stat.additions,
                    .deletions = stat.deletions,
                };
                if (p.diff_new) |new| {
                    if (stats.len == 1) try edit.fill(gpa, ar, p.diff_old, new);
                } else if (p.diff_ref.len > 0) {
                    // apply_sidecar_refs stamps exactly this chat and part.
                    edit.state = .invalid;
                    if (chat_id) |id| {
                        const expected = try std.fmt.allocPrint(ar, "{s}/{s}.diff", .{ id, p.id });
                        if (std.mem.eql(u8, p.diff_ref, expected)) {
                            edit.ref = expected;
                            edit.state = .queued;
                        }
                    }
                }
                try edits.append(ar, edit);
            }
        }
    }
    const owner = if (chat_id) |id| try ar.dupe(u8, id) else null;
    const entry_id = try ar.dupe(u8, entries[index].id);
    var prompt: []const u8 = "";
    if (b.start > 0) for (entries[b.start - 1].parts.items) |part| {
        if (part.kind != .text) continue;
        var lines = std.mem.tokenizeAny(u8, part.text.items, "\r\n");
        const first = lines.next() orelse continue;
        prompt = try ar.dupe(u8, first);
        break;
    };
    return .{ .arena = arena, .chat_id = owner, .entry_id = entry_id, .prompt = prompt, .edits = edits.items };
}
