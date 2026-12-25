//! Unsent Changes reviews belong to this installation, not to a synced
//! preference, a transcript, or the composer. One complete snapshot per
//! flush, one record per chat so an oversized record can't crowd out others.
const std = @import("std");
const App = @import("app.zig").App;
const panels = @import("app_panels.zig");
const text_buffer = @import("text_buffer.zig");

const file_name = "nano-reviews.jsonl";
const header = "{\"version\":1}\n";
const max_bytes = 4 << 20;
const max_chats = 128;
const max_ticks = 4096;
const max_notes = 512;

const Owner = struct { host: []const u8, cwd: []const u8 };
const Tick = struct { path: []const u8, signature: u64 };
const Note = struct {
    path: []const u8,
    hunk_ix: usize,
    line_ix: ?usize,
    line_no: ?u32,
    anchor: ?panels.Anchor,
    body: []const u8,

    // Only a line number, side and hash from Marks. In particular, never
    // serialize Mark.text, its context rows, or any part of the diff.
    fn from(item: anytype, body: []const u8) Note {
        return .{
            .path = item.path,
            .hunk_ix = item.hunk_ix,
            .line_ix = item.line_ix,
            .line_no = item.line_no,
            .anchor = item.marks.anchor(),
            .body = body,
        };
    }
};
const Record = struct {
    chat: []const u8,
    owner: Owner,
    ticks: []const Tick,
    notes: []const Note,
    draft: ?Note,
};

fn ownerOf(a: *const App, id: []const u8) ?Owner {
    const chat = a.findChat(id) orelse return null;
    if (chat.archived) return null;
    const host = chat.device_id orelse return null;
    const cwd = chat.cwd orelse return null;
    if (id.len == 0 or host.len == 0 or cwd.len == 0) return null;
    return .{ .host = host, .cwd = cwd };
}

fn filePath(a: *const App) ?[]u8 {
    const dir = a.settings.dataDir() orelse return null;
    return std.fs.path.join(a.gpa, &.{ dir, file_name }) catch null;
}

pub fn save(a: *const App) void {
    const path = filePath(a) orelse return;
    defer a.gpa.free(path);
    const p = &a.panels;
    if (p.kept.count() == 0 and p.reviewed.count() == 0 and p.diff_comments.items.len == 0 and p.comment_draft == null) {
        std.Io.Dir.cwd().deleteFile(a.io, path) catch {};
        return;
    }
    const bytes = a.gpa.alloc(u8, max_bytes) catch return;
    defer a.gpa.free(bytes);
    @memcpy(bytes[0..header.len], header);
    var used: usize = header.len;
    // Give the open chat first claim on the budget. This view borrows
    // everything; saving never parks the chat or changes keyboard focus.
    if (p.chat) |id| {
        const active: panels.Review = .{ .origin = p.diff_origin, .reviewed = p.reviewed, .comments = p.diff_comments, .draft = p.comment_draft };
        used += encode(a, id, &active, bytes[used..]) catch return;
    }
    var count: usize = @intFromBool(used > header.len);
    var kept = p.kept.iterator();
    while (kept.next()) |entry| {
        if (count == max_chats) break;
        const id = entry.key_ptr.*;
        if (p.chat != null and std.mem.eql(u8, p.chat.?, id)) continue;
        const n = encode(a, id, entry.value_ptr, bytes[used..]) catch return;
        used += n;
        count += @intFromBool(n != 0);
    }
    // Exclusive 0600 sibling, sync and rename. Replacing rather than
    // merging also forgets discarded comments and closed/deleted reviews.
    @import("auth_host.zig").writePrivate(a.io, path, bytes[0..used]) catch {};
}

fn encode(a: *const App, id: []const u8, review: *const panels.Review, dest: []u8) !usize {
    if (review.leaving or review.reviewed.count() > max_ticks or review.comments.items.len > max_notes) return 0;
    if (review.origin != panels.checkoutOrigin(a, id)) return 0;
    const owner = ownerOf(a, id) orelse return 0;
    var draft: ?Note = null;
    if (review.draft) |*d| {
        if (!panels.blankDraft(d)) draft = Note.from(d, d.text.text());
    }
    if (review.reviewed.count() == 0 and review.comments.items.len == 0 and draft == null) return 0;
    const ticks = try a.gpa.alloc(Tick, review.reviewed.count());
    defer a.gpa.free(ticks);
    var paths = review.reviewed.iterator();
    for (ticks) |*tick| {
        const entry = paths.next().?;
        tick.* = .{ .path = entry.key_ptr.*, .signature = entry.value_ptr.* };
    }
    const notes = try a.gpa.alloc(Note, review.comments.items.len);
    defer a.gpa.free(notes);
    for (notes, review.comments.items) |*note, *cm| note.* = Note.from(cm, cm.body);
    const record: Record = .{ .chat = id, .owner = owner, .ticks = ticks, .notes = notes, .draft = draft };
    var w: std.Io.Writer = .fixed(dest);
    std.json.Stringify.value(record, .{}, &w) catch return 0;
    w.writeByte('\n') catch return 0;
    return w.buffered().len;
}

pub fn restore(a: *App) void {
    const path = filePath(a) orelse return;
    defer a.gpa.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(a.io, path, a.gpa, .limited(max_bytes)) catch return;
    defer a.gpa.free(bytes);
    if (!std.mem.startsWith(u8, bytes, header)) return;
    var lines = std.mem.splitScalar(u8, bytes[header.len..], '\n');
    for (0..max_chats) |_| {
        const line = lines.next() orelse break;
        if (line.len == 0) continue;
        const parsed = std.json.parseFromSlice(Record, a.gpa, line, .{}) catch continue;
        defer parsed.deinit();
        recover(a, parsed.value) catch continue;
    }
}

fn recover(a: *App, record: Record) !void {
    const owner = ownerOf(a, record.chat) orelse return;
    if (!std.mem.eql(u8, owner.host, record.owner.host) or !std.mem.eql(u8, owner.cwd, record.owner.cwd)) return;
    if (record.ticks.len > max_ticks or record.notes.len > max_notes) return;
    const p = &a.panels;
    const gpa = p.gpa;
    var review: panels.Review = .{ .origin = panels.checkoutOrigin(a, record.chat) };
    defer review.deinit(gpa);
    try review.reviewed.ensureTotalCapacity(gpa, @intCast(record.ticks.len));
    for (record.ticks) |tick| {
        if (tick.path.len == 0 or review.reviewed.contains(tick.path)) return;
        review.reviewed.putAssumeCapacityNoClobber(try gpa.dupe(u8, tick.path), tick.signature);
    }
    // Widget/undo ids are process-local. Allocate fresh ones from the same
    // sequence as newly opened drafts, including for still-parked reviews.
    try review.comments.ensureTotalCapacity(gpa, record.notes.len);
    for (record.notes) |note| {
        if (note.path.len == 0 or std.mem.trim(u8, note.body, " \t\r\n").len == 0) return;
        const path = try gpa.dupe(u8, note.path);
        errdefer gpa.free(path);
        review.comments.appendAssumeCapacity(.{
            .id = p.nextCommentId(),
            .path = path,
            .hunk_ix = note.hunk_ix,
            .line_ix = note.line_ix,
            .line_no = note.line_no,
            .marks = .{ .recovered = note.anchor },
            .body = try gpa.dupe(u8, note.body),
        });
    }
    if (record.draft) |note| {
        if (note.path.len == 0 or std.mem.trim(u8, note.body, " \t\r\n").len == 0) return;
        review.draft = .{
            .id = p.nextCommentId(),
            .path = try gpa.dupe(u8, note.path),
            .hunk_ix = note.hunk_ix,
            .line_ix = note.line_ix,
            .line_no = note.line_no,
            .marks = .{ .recovered = note.anchor },
            .needs_focus = false,
        };
        const text = &review.draft.?.text;
        if (!text_buffer.reserveInline(text, note.body.len)) return;
        text.set(note.body);
    }
    if (review.reviewed.count() == 0 and review.comments.items.len == 0 and review.draft == null) return;
    try panels.recoverReview(p, record.chat, &review);
}
