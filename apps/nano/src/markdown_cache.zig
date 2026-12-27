//! Owned, bounded parse/highlight results. Width does not affect these results;
//! palette, source bytes and language do. Never evict during a frame: UI text
//! nodes borrow these slices until layout/paint has finished.
const std = @import("std");
const ui = @import("nanoui").ui;
const md = @import("markdown.zig");
const hl = @import("highlight.zig");

pub const Line = struct { text: []const u8, spans: []const ui.Span };
const Result = union(enum) {
    parsed: struct { palette: md.Palette, blocks: []const md.Block },
    code: struct { palette: hl.Palette, language: []const u8, lines: []const Line },
};
const Entry = struct {
    arena: std.heap.ArenaAllocator,
    used: u64,
    hash: u64,
    source: []const u8,
    result: Result,
};

pub const Cache = struct {
    gpa: ?std.mem.Allocator = null,
    entries: std.ArrayList(Entry) = .empty,
    bytes: usize = 0,
    byte_limit: usize = max_bytes,
    clock: u64 = 0,
    want_slots: usize = 0,
    want_bytes: usize = 0,
    const limit = 256;
    const max_bytes = 16 * 1024 * 1024;
    const max_source = 256 * 1024;
    const max_evictions = 8;

    pub fn deinit(self: *Cache) void {
        for (self.entries.items) |*entry| entry.arena.deinit();
        if (self.gpa) |gpa| self.entries.deinit(gpa);
        self.* = .{};
    }

    /// Relieve pressure from the last frame, oldest use first. A full cache
    /// with no misses can keep serving the same working set indefinitely.
    /// Never free a result during tree construction: UI nodes borrow it.
    pub fn beginFrame(self: *Cache) void {
        var evicted: usize = 0;
        while (evicted < max_evictions and self.entries.items.len != 0 and
            (self.entries.items.len + self.want_slots > limit or self.bytes + self.want_bytes > self.byte_limit)) : (evicted += 1)
        {
            var oldest: usize = 0;
            for (self.entries.items, 0..) |entry, i| {
                if (entry.used < self.entries.items[oldest].used) oldest = i;
            }
            var entry = self.entries.swapRemove(oldest);
            self.bytes -= entry.arena.queryCapacity();
            entry.arena.deinit();
        }
        self.want_slots = 0;
        self.want_bytes = 0;
    }

    fn touch(self: *Cache, entry: *Entry) void {
        self.clock += 1;
        entry.used = self.clock;
    }

    fn canTry(self: *Cache, len: usize) bool {
        if (len > max_source) return false;
        if (self.entries.items.len == limit) {
            self.want_slots = @min(self.want_slots + 1, max_evictions);
            return false;
        }
        if (len > self.byte_limit -| self.bytes) {
            self.want_bytes = @max(self.want_bytes, len);
            return false;
        }
        return true;
    }

    /// Ownership of the arena passes to the cache only on admission.
    fn add(self: *Cache, gpa: std.mem.Allocator, entry: Entry) bool {
        const size = entry.arena.queryCapacity();
        if (size > self.byte_limit) return false;
        if (size > self.byte_limit -| self.bytes) {
            self.want_bytes = @max(self.want_bytes, size);
            return false;
        }
        const list_alloc = self.gpa orelse gpa;
        self.entries.append(list_alloc, entry) catch return false;
        self.gpa = list_alloc;
        self.bytes += size;
        self.touch(&self.entries.items[self.entries.items.len - 1]);
        return true;
    }

    pub fn parse(self: *Cache, gpa: std.mem.Allocator, frame: std.mem.Allocator, source: []const u8, palette: md.Palette) []const md.Block {
        if (source.len > max_source) return md.parse(frame, source, palette);
        const hash = std.hash.Wyhash.hash(0, source);
        for (self.entries.items) |*entry| {
            if (entry.hash == hash and entry.result == .parsed and std.meta.eql(entry.result.parsed.palette, palette) and
                std.mem.eql(u8, entry.source, source))
            {
                self.touch(entry);
                return entry.result.parsed.blocks;
            }
        }
        if (!self.canTry(source.len)) return md.parse(frame, source, palette);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        const a = arena.allocator();
        if (a.dupe(u8, source)) |owned| {
            const blocks = md.parse(a, owned, palette);
            if (self.add(gpa, .{ .arena = arena, .used = 0, .hash = hash, .source = owned, .result = .{ .parsed = .{ .palette = palette, .blocks = blocks } } })) return blocks;
        } else |_| {}
        arena.deinit();
        return md.parse(frame, source, palette);
    }

    pub fn highlight(self: *Cache, gpa: std.mem.Allocator, frame: std.mem.Allocator, source: []const u8, language: []const u8, palette: hl.Palette) []const Line {
        if (source.len > max_source or language.len > max_source - source.len) return highlightLines(frame, source, language, palette);
        const hash = std.hash.Wyhash.hash(0, source);
        for (self.entries.items) |*entry| {
            if (entry.hash == hash and entry.result == .code and std.meta.eql(entry.result.code.palette, palette) and
                std.mem.eql(u8, entry.result.code.language, language) and std.mem.eql(u8, entry.source, source))
            {
                self.touch(entry);
                return entry.result.code.lines;
            }
        }
        if (!self.canTry(source.len + language.len)) return highlightLines(frame, source, language, palette);
        var arena: std.heap.ArenaAllocator = .init(gpa);
        const a = arena.allocator();
        build: {
            const owned = a.dupe(u8, source) catch break :build;
            const lang = a.dupe(u8, language) catch break :build;
            const lines = highlightLines(a, owned, lang, palette);
            if (self.add(gpa, .{ .arena = arena, .used = 0, .hash = hash, .source = owned, .result = .{ .code = .{ .palette = palette, .language = lang, .lines = lines } } })) return lines;
        }
        arena.deinit();
        return highlightLines(frame, source, language, palette);
    }

    /// Whether `blocks` is a parse this cache owns (rather than a frame copy
    /// it could not admit).
    pub fn holds(self: *const Cache, blocks: []const md.Block) bool {
        for (self.entries.items) |entry| {
            if (entry.result == .parsed and entry.result.parsed.blocks.ptr == blocks.ptr) return true;
        }
        return false;
    }
};

/// Replies that are still streaming. Each live part keeps its last parse
/// (and its code fences' highlighting) while its text is unchanged, so the
/// frames between chunks, the veil's fade among them, reuse it. A chunk
/// replaces that part's results; no streaming prefix enters the settled
/// `Cache`. Replaced results stay alive until the next `beginFrame`, since
/// nodes built this frame may borrow them.
pub const Stream = struct {
    slots: [slot_count]Slot = @splat(.{}),
    retired: std.ArrayList(Cache) = .empty,
    retired_bytes: usize = 0,
    gpa: ?std.mem.Allocator = null,
    frame: u64 = 0,
    // Each narration between tool calls needs a slot, even between chunks.
    // Keep the old four caches' combined ceiling, including borrowed parses.
    pub const slot_count = 32;
    const max_bytes = 4 * Cache.max_bytes;

    pub const Slot = struct {
        key: u64 = 0,
        live: bool = false,
        used: u64 = 0,
        /// The text last parsed, to tell an unchanged part from a new chunk.
        source: []const u8 = "",
        blocks: ?[]const md.Block = null,
        palette: md.Palette = undefined,
        cache: Cache = .{},
    };

    pub fn deinit(self: *Stream) void {
        for (&self.slots) |*s| {
            s.cache.deinit();
            if (self.gpa) |gpa| gpa.free(s.source);
        }
        for (self.retired.items) |*c| c.deinit();
        if (self.gpa) |gpa| self.retired.deinit(gpa);
        self.* = .{};
    }

    /// Between frames: free what earlier frames replaced, and let go of
    /// parts that were not drawn in the last frame.
    pub fn beginFrame(self: *Stream) void {
        for (self.retired.items) |*c| c.deinit();
        self.retired.clearRetainingCapacity();
        self.retired_bytes = 0;
        self.frame +%= 1;
        for (&self.slots) |*s| if (s.live and s.used + 1 < self.frame) {
            s.cache.deinit();
            if (self.gpa) |gpa| gpa.free(s.source);
            s.* = .{};
        };
    }

    /// The slot for live part `key` now showing `source`. Its `blocks` are
    /// still good when the text is the one it last parsed; otherwise they are
    /// null and its cache is fresh. Finish drawing this part before asking
    /// for the next slot. Null falls back to the frame allocator.
    pub fn slot(self: *Stream, gpa: std.mem.Allocator, key: u64, source: []const u8) ?*Slot {
        if (source.len > Cache.max_source) return null;
        if (self.gpa == null) self.gpa = gpa;
        const alloc = self.gpa.?;
        var found: ?*Slot = null;
        for (&self.slots) |*s| if (s.live and s.key == key) {
            found = s;
            break;
        };
        if (found == null) {
            var pick = &self.slots[0];
            for (&self.slots) |*s| {
                if (!s.live) {
                    pick = s;
                    break;
                }
                if (s.used < pick.used) pick = s;
            }
            // Don't evict another visible part just to miss again next frame.
            if (pick.live and pick.used == self.frame) return null;
            if (!self.retire(pick)) return null;
            alloc.free(pick.source);
            pick.* = .{ .key = key, .live = true };
            found = pick;
        }
        const s = found.?;
        s.used = self.frame;
        const hit = s.blocks != null and std.mem.eql(u8, s.source, source);
        if (!hit and !self.retire(s)) return null;
        var room: usize = max_bytes -| self.retired_bytes;
        for (&self.slots) |*other| {
            if (other != s) room -|= other.source.len + other.cache.bytes;
        }
        if (source.len > room) return null;
        s.cache.byte_limit = @min(Cache.max_bytes, room - source.len);
        if (!hit) {
            const copy = alloc.dupe(u8, source) catch return null;
            alloc.free(s.source);
            s.source = copy;
        }
        return s;
    }

    /// Keeps `s`'s results alive until the next frame and empties it.
    fn retire(self: *Stream, s: *Slot) bool {
        if (s.cache.gpa != null or s.cache.entries.items.len != 0) {
            self.retired.append(self.gpa.?, s.cache) catch return false;
            self.retired_bytes += s.cache.bytes;
        }
        s.cache = .{};
        s.blocks = null;
        return true;
    }
};

pub fn highlightLines(a: std.mem.Allocator, source: []const u8, language: []const u8, palette: hl.Palette) []const Line {
    var lines: std.ArrayList(Line) = .empty;
    var state: hl.State = .{};
    var it = std.mem.splitScalar(u8, source, '\n');
    while (it.next()) |text| lines.append(a, .{ .text = text, .spans = hl.line(a, text, language, palette, &state) }) catch break;
    return lines.items;
}

test "perceived speed: a streaming slot keeps its parse while the text is unchanged and frees it between frames" {
    const testing = std.testing;
    var stream: Stream = .{};
    defer stream.deinit();
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const colors = @import("theme.zig").colors(true);
    const palette: md.Palette = .{ .code = colors.accent, .code_bg = colors.accent_wash, .link = colors.text, .muted = colors.muted };
    const first = stream.slot(testing.allocator, 1, "Streaming **text**").?;
    try testing.expect(first.blocks == null);
    const blocks = first.cache.parse(testing.allocator, frame.allocator(), "Streaming **text**", palette);
    try testing.expect(first.cache.holds(blocks));
    first.blocks = blocks;
    first.palette = palette;
    stream.beginFrame();
    const again = stream.slot(testing.allocator, 1, "Streaming **text**").?;
    try testing.expect(again.blocks.?.ptr == blocks.ptr);
    // A new chunk empties the slot; the old parse lives until the next frame.
    const next = stream.slot(testing.allocator, 1, "Streaming **text** more").?;
    try testing.expect(next.blocks == null);
    try testing.expectEqual(@as(usize, 1), stream.retired.items.len);
    try testing.expect(stream.retired_bytes > 0);
    try testing.expectEqualStrings("Streaming ", blocks[0].paragraph.text[0..10]);
    stream.beginFrame();
    try testing.expectEqual(@as(usize, 0), stream.retired.items.len);
    try testing.expectEqual(@as(usize, 0), stream.retired_bytes);
    // A part no longer drawn lets go of its slot.
    stream.beginFrame();
    stream.beginFrame();
    for (stream.slots) |s| try testing.expect(!s.live);
}

test "perceived speed: a streaming turn reuses narrations between tools across frames" {
    const testing = std.testing;
    var stream: Stream = .{};
    defer stream.deinit();
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const colors = @import("theme.zig").colors(true);
    const palette: md.Palette = .{ .code = colors.accent, .code_bg = colors.accent_wash, .link = colors.text, .muted = colors.muted };
    // The transcript draws every text part of a live turn on each spinner
    // frame. Only the last part changes when the next chunk arrives.
    const parts = 12;
    const before = md.test_parse_calls;
    for (0..11) |tick| {
        stream.beginFrame();
        _ = frame.reset(.retain_capacity);
        for (0..parts) |i| {
            const suffix: []const u8 = if (tick == 10 and i == parts - 1) " done" else "";
            const text = try std.fmt.allocPrint(frame.allocator(), "Checking `synthetic_task_{d}`{s}", .{ i, suffix });
            const s = stream.slot(testing.allocator, i, text) orelse return error.NoSlot;
            if (s.blocks == null) {
                const blocks = s.cache.parse(testing.allocator, frame.allocator(), text, palette);
                try testing.expect(s.cache.holds(blocks));
                s.blocks = blocks;
                s.palette = palette;
            }
        }
        if (tick == 0) try testing.expectEqual(@as(usize, parts), md.test_parse_calls - before);
    }
    const reparses = md.test_parse_calls - before - parts;
    try testing.expectEqual(@as(usize, 1), reparses);
}

test "perceived speed: a streaming turn under pressure preserves visible slots and bounds retained bytes" {
    const testing = std.testing;
    var stream: Stream = .{};
    defer stream.deinit();
    stream.beginFrame();
    // Model the last few bytes of the budget without allocating 64 MiB.
    stream.retired_bytes = Stream.max_bytes - 10;
    const first = stream.slot(testing.allocator, 1, "first").?;
    try testing.expectEqual(@as(usize, 5), first.cache.byte_limit);
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const colors = @import("theme.zig").colors(true);
    const blocks = first.cache.parse(testing.allocator, frame.allocator(), "first", .{
        .code = colors.accent,
        .code_bg = colors.accent_wash,
        .link = colors.text,
        .muted = colors.muted,
    });
    try testing.expectEqualStrings("first", blocks[0].paragraph.text);
    try testing.expect(!first.cache.holds(blocks));
    try testing.expect(stream.slot(testing.allocator, 2, "second") == null);
    stream.beginFrame();
    for (0..Stream.slot_count) |i| {
        const s = stream.slot(testing.allocator, i, "synthetic").?;
        try testing.expectEqual(Cache.max_bytes, s.cache.byte_limit);
    }
    try testing.expect(stream.slot(testing.allocator, Stream.slot_count, "overflow") == null);
    try testing.expectEqual(@as(u64, 1), first.key);
    stream.beginFrame();
    try testing.expect(stream.slot(testing.allocator, Stream.slot_count, "overflow") != null);
}

test "render cache keys include text, language and theme, and evict only cold entries between frames" {
    const testing = std.testing;
    var cache: Cache = .{};
    defer cache.deinit();
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const a = frame.allocator();
    const colors = @import("theme.zig").colors(true);
    var palette: md.Palette = .{ .code = colors.accent, .code_bg = colors.accent_wash, .link = colors.text, .muted = colors.muted };
    const first = cache.parse(testing.allocator, a, "hello", palette);
    const again = cache.parse(testing.allocator, a, "hello", palette);
    try testing.expect(first.ptr == again.ptr);
    const changed = cache.parse(testing.allocator, a, "world", palette);
    try testing.expectEqualStrings("world", changed[0].paragraph.text);
    palette.code = colors.text;
    _ = cache.parse(testing.allocator, a, "hello", palette);
    try testing.expectEqual(@as(usize, 3), cache.entries.items.len);
    _ = cache.highlight(testing.allocator, a, "/* comment\nstill comment */", "zig", colors.syntax);
    _ = cache.highlight(testing.allocator, a, "/* comment\nstill comment */", "json", colors.syntax);
    var syntax = colors.syntax;
    syntax.comment = colors.text;
    _ = cache.highlight(testing.allocator, a, "/* comment\nstill comment */", "zig", syntax);
    try testing.expectEqual(@as(usize, 6), cache.entries.items.len);
    for (0..Cache.limit) |i| {
        const source = try std.fmt.allocPrint(a, "synthetic {d}", .{i});
        _ = cache.parse(testing.allocator, a, source, palette);
    }
    try testing.expectEqual(Cache.limit, cache.entries.items.len);
    // The first node's text must still be alive after overflowing the cache.
    try testing.expectEqualStrings("hello", first[0].paragraph.text);
    // A hit just before the frame ends must survive pressure from the cold tail.
    const hot = cache.parse(testing.allocator, a, "hello", .{ .code = colors.accent, .code_bg = colors.accent_wash, .link = colors.text, .muted = colors.muted });
    const hot_code = cache.highlight(testing.allocator, a, "/* comment\nstill comment */", "zig", colors.syntax);
    cache.beginFrame();
    try testing.expect(cache.entries.items.len < Cache.limit);
    try testing.expect(cache.entries.items.len >= Cache.limit - Cache.max_evictions);
    for (cache.entries.items) |entry| try testing.expect(!std.mem.eql(u8, entry.source, "world"));
    const next = cache.parse(testing.allocator, a, "hello", .{ .code = colors.accent, .code_bg = colors.accent_wash, .link = colors.text, .muted = colors.muted });
    try testing.expect(hot.ptr == next.ptr);
    try testing.expect(hot_code.ptr == cache.highlight(testing.allocator, a, "/* comment\nstill comment */", "zig", colors.syntax).ptr);
    try testing.expectEqualStrings("still comment */", hot_code[1].text);
}

test "render cache bounds settled bytes and admits a missed code block without retiring hot prose" {
    const testing = std.testing;
    var cache: Cache = .{};
    defer cache.deinit();
    var frame: std.heap.ArenaAllocator = .init(testing.allocator);
    defer frame.deinit();
    const a = frame.allocator();
    const colors = @import("theme.zig").colors(true);
    const palette: md.Palette = .{ .code = colors.accent, .code_bg = colors.accent_wash, .link = colors.text, .muted = colors.muted };
    const hot = cache.parse(testing.allocator, a, "**Settled** prose", palette);
    const template = "const synthetic_value = 1;\n";
    const source = try a.alloc(u8, template.len * 3072);
    for (0..3072) |i| @memcpy(source[i * template.len ..][0..template.len], template);
    for (0..Cache.limit) |i| {
        _ = try std.fmt.bufPrint(source[0..6], "//{d:0>4}", .{i});
        _ = cache.highlight(testing.allocator, a, source, "zig", colors.syntax);
        if (cache.want_bytes != 0) break;
    }
    try testing.expect(cache.want_bytes != 0);
    try testing.expect(cache.entries.items.len < Cache.limit);
    try testing.expect(cache.bytes <= Cache.max_bytes);
    const before = cache.entries.items.len;
    try testing.expectEqualStrings("Settled prose", hot[0].paragraph.text);
    try testing.expect(hot.ptr == cache.parse(testing.allocator, a, "**Settled** prose", palette).ptr);
    cache.beginFrame();
    try testing.expect(cache.entries.items.len < before);
    try testing.expect(cache.entries.items.len >= before -| Cache.max_evictions);
    try testing.expect(hot.ptr == cache.parse(testing.allocator, a, "**Settled** prose", palette).ptr);
    const lines = cache.highlight(testing.allocator, a, source, "zig", colors.syntax);
    try testing.expectEqualStrings("const synthetic_value = 1;", lines[1].text);
    try testing.expectEqual(@as(usize, 0), cache.want_bytes);
    try testing.expect(cache.bytes <= Cache.max_bytes);
}
