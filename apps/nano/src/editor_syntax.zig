//! Per-editor syntax colors, independent of wrapping and the active palette.
const std = @import("std");
const ui = @import("nanoui").ui;
const highlight = @import("highlight.zig");

// Tokenization runs on the UI thread. Cap the work of a cold scroll as well
// as the cost of the lexer's scans within any one physical line.
const max_source = 256 * 1024;
const max_line = 4 * 1024;
const checkpoint_spacing = 1024;

pub const Cache = struct {
    source: std.ArrayList(u8) = .empty,
    kinds: std.ArrayList(?highlight.Kind) = .empty,
    // Complete lines with no open lexer state. Never retain borrowed quotes.
    checkpoints: std.ArrayList(usize) = .empty,
    lang: ?highlight.Language = null,
    state: highlight.State = .{},
    next_line: usize = 0,
    stopped: bool = false,

    pub fn deinit(self: *Cache, gpa: std.mem.Allocator) void {
        self.source.deinit(gpa);
        self.kinds.deinit(gpa);
        self.checkpoints.deinit(gpa);
        self.* = .{};
    }

    /// Call after editing, before drawing rows. Comparing owned bytes also
    /// catches edits that overwrite the same buffer at the same length.
    pub fn begin(self: *Cache, gpa: std.mem.Allocator, text: []const u8, lang: []const u8) void {
        const l = highlight.language(lang);
        if (l != null and l == self.lang and std.mem.eql(u8, text, self.source.items)) return;
        const prefix = if (l != null and l == self.lang and text.len <= max_source)
            std.mem.findDiff(u8, text, self.source.items) orelse return
        else
            0;
        while ((self.checkpoints.getLastOrNull() orelse 0) > prefix) _ = self.checkpoints.pop();
        self.lang = null;
        self.state = .{};
        self.next_line = self.checkpoints.getLastOrNull() orelse 0;
        self.stopped = false;
        if (l == null or text.len == 0 or text.len > max_source) return;
        self.source.resize(gpa, text.len) catch return;
        self.kinds.resize(gpa, text.len) catch return;
        self.checkpoints.ensureTotalCapacity(gpa, text.len / checkpoint_spacing) catch {};
        @memcpy(self.source.items[prefix..], text[prefix..]);
        self.lang = l;
    }

    /// Paint only as far as the visible rows need. The lexer works on
    /// physical lines, including offscreen ones, so a soft wrap consumes
    /// neither a line nor a state transition. State may borrow quote bytes
    /// from the owned source, never from the edit buffer or frame arena.
    pub fn spans(self: *Cache, arena: std.mem.Allocator, text: []const u8, start: usize, end: usize, pal: highlight.Palette) []const ui.Span {
        const l = self.lang orelse return &.{};
        const source = self.source.items;
        if (start >= end or end > text.len or text.len != source.len) return &.{};
        while (!self.stopped and self.next_line < end) {
            const at = self.next_line;
            const limit = @min(source.len, at + max_line + 1);
            const line_end = std.mem.indexOfScalarPos(u8, source[0..limit], at, '\n') orelse limit;
            if (line_end - at > max_line) {
                // Don't guess the state on the other side of a skipped line.
                self.stopped = true;
                break;
            }
            self.next_line = if (line_end < source.len) line_end + 1 else line_end;
            @memset(self.kinds.items[at..self.next_line], null);
            highlight.paint(.{ .kinds = self.kinds.items[at..line_end] }, source[at..line_end], l, &self.state);
            const last = self.checkpoints.getLastOrNull() orelse 0;
            if (line_end < source.len and self.next_line - last >= checkpoint_spacing and
                self.checkpoints.items.len < self.checkpoints.capacity and std.meta.eql(self.state, highlight.State{}))
            {
                self.checkpoints.appendAssumeCapacity(self.next_line);
            }
        }
        if (end > self.next_line) return &.{};
        const row: highlight.Paint = .{ .kinds = self.kinds.items[start..end] };
        return row.spans(arena, pal);
    }
};

const testing = std.testing;

test "editor source tail edits reuse the unchanged prefix without losing multiline state" {
    var cache: Cache = .{};
    defer cache.deinit(testing.allocator);
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const a = frame.allocator();
    const pal = @import("theme.zig").colors(true).syntax;
    const line = "return 7;\n";
    const text = try a.alloc(u8, line.len * 5000);
    for (0..5000) |i| @memcpy(text[i * line.len ..][0..line.len], line);
    const last = text.len - line.len;
    cache.begin(testing.allocator, text, "c");
    _ = cache.spans(a, text, last, text.len, pal);
    const cold = cache.next_line;
    text[last + 7] = '9';
    cache.begin(testing.allocator, text, "c");
    const restart = cache.next_line;
    _ = cache.spans(a, text, last, text.len, pal);
    try testing.expectEqual(text.len, cold);
    try testing.expectEqual(cold, cache.next_line);
    try testing.expect((cache.next_line - restart) * 10 < cold);

    // Opening a comment above the viewport must discard later checkpoints.
    @memcpy(text[40000..40002], "/*");
    cache.begin(testing.allocator, text, "c");
    _ = cache.spans(a, text, last, text.len, pal);
    const shorter = text[0 .. text.len - 2];
    cache.begin(testing.allocator, shorter, "c");
    const spans = cache.spans(a, shorter, last, shorter.len, pal);
    try testing.expectEqual(@as(usize, 1), spans.len);
    try testing.expectEqual(@as(?ui.Color, pal.comment), spans[0].color);
    cache.begin(testing.allocator, shorter, "zig");
    try testing.expectEqual(@as(usize, 0), cache.next_line);
}

test "editor source carries an offscreen multiline string through soft wraps" {
    var cache: Cache = .{};
    defer cache.deinit(testing.allocator);
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const a = frame.allocator();
    const pal = @import("theme.zig").colors(true).syntax;
    const head = "description = \"\"\"\n";
    const line = "boardwalk field notes\n";
    const tail = "\"\"\"  # end";
    const text = head ++ line ++ tail;
    cache.begin(testing.allocator, text, "py");

    // The first visible fragment begins mid-token. Its offset is relative
    // to these five bytes, not to the physical line or document.
    const field = head.len + "boardwalk ".len;
    const wrap = cache.spans(a, text, field, field + 5, pal);
    try testing.expectEqual(@as(usize, 1), wrap.len);
    try testing.expectEqual(ui.Span{ .start = 0, .end = 5, .color = pal.string }, wrap[0]);

    _ = frame.reset(.free_all);
    cache.begin(testing.allocator, text, "python");
    try testing.expectEqual(@as(usize, head.len + line.len), cache.next_line);
    const close = cache.spans(a, text, head.len + line.len, text.len, pal);
    try testing.expectEqual(@as(usize, 2), close.len);
    try testing.expectEqual(ui.Span{ .start = 0, .end = 3, .color = pal.string }, close[0]);
    try testing.expectEqual(ui.Span{ .start = 5, .end = tail.len, .color = pal.comment }, close[1]);
}

test "editor source invalidates a same-length edit above the viewport" {
    var cache: Cache = .{};
    defer cache.deinit(testing.allocator);
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const a = frame.allocator();
    const pal = @import("theme.zig").colors(true).syntax;
    var text = "/*\nreturn 7;".*;
    const start = "/*\n".len;
    cache.begin(testing.allocator, &text, "c");
    const before = cache.spans(a, &text, start, text.len, pal);
    try testing.expectEqual(@as(usize, 1), before.len);
    try testing.expectEqual(@as(?ui.Color, pal.comment), before[0].color);

    text[1] = '/';
    cache.begin(testing.allocator, &text, "c");
    const after = cache.spans(a, &text, start, text.len, pal);
    try testing.expect(after.len >= 2);
    try testing.expectEqual(ui.Span{ .start = 0, .end = 6, .color = pal.keyword }, after[0]);
    try testing.expectEqual(ui.Span{ .start = 7, .end = 8, .color = pal.number }, after[1]);

    cache.begin(testing.allocator, &text, "txt");
    try testing.expectEqual(@as(usize, 0), cache.spans(a, &text, start, text.len, pal).len);
}
