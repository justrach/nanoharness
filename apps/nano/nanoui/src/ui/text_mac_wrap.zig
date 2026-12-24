//! Text on macOS: wrapping (the per-rule cache in `wrapAttributed`) and
//! breaking a paragraph at shaped glyph positions, as GPUI does
//! (`TextSystem.wrap_rule = .glyph_positions`).
const std = @import("std");
const cf = @import("cf.zig");
const objc = @import("../objc.zig");
const types = @import("types.zig");
const utf8 = @import("utf8.zig");
const text_mac = @import("text_mac.zig");
const rich = text_mac.rich;
const TextSystem = text_mac.TextSystem;
const Line = text_mac.Line;

extern "c" fn CTLineGetGlyphRuns(line: cf.CTLineRef) *anyopaque;
extern "c" fn CFArrayGetCount(arr: *anyopaque) cf.CFIndex;
extern "c" fn CFArrayGetValueAtIndex(arr: *anyopaque, i: cf.CFIndex) *anyopaque;
extern "c" fn CTRunGetStatus(run: *anyopaque) u32;
extern "c" fn CTRunGetStringRange(run: *anyopaque) cf.CFRange;

/// `s` with its spans broken into lines no wider than `max_width`.
pub fn wrapAttributed(self: *TextSystem, s: []const u8, style: types.TextStyle, spans: []const types.Span, max_width: f32) []const Line {
    const styled = rich.styled(spans);
    const k = TextSystem.key(s, style, (@as(u64, @intFromFloat(@max(0, @min(max_width, 1e6)))) + 2) ^ (if (styled) rich.spansHash(spans, 0, s.len) else 0) ^ (@as(u64, @backingInt(self.wrap_rule)) << 60));
    if (self.wraps.get(self.gpa, k)) |lines| return lines;
    if (self.oneLine(s, style, spans, max_width)) |line_| {
        const one = self.gpa.alloc(Line, 1) catch return &.{};
        one[0] = line_;
        return self.wraps.put(self.gpa, k, one);
    }
    const lines = switch (self.wrap_rule) {
        .typesetter => self.breakLines(s, style, spans, max_width),
        .glyph_positions => self.breakAtGlyphs(s, style, spans, max_width),
    };
    return self.wraps.put(self.gpa, k, lines catch return &.{});
}

/// `s` broken as GPUI breaks it, each newline-delimited paragraph alone.
pub fn breakAtGlyphs(self: *TextSystem, s: []const u8, style: types.TextStyle, spans: []const types.Span, max_width: f32) ![]Line {
    var lines: std.ArrayList(Line) = .empty;
    defer lines.deinit(self.gpa);
    var a: usize = 0;
    while (true) {
        const b = std.mem.indexOfScalarPos(u8, s, a, '\n') orelse s.len;
        try breakParagraph(self, &lines, s, a, b, style, spans, max_width);
        if (b >= s.len) break;
        a = b + 1;
    }
    return lines.toOwnedSlice(self.gpa);
}

/// Where each character of a line starts, from one pass over it.
/// `CTLineGetOffsetForStringIndex` gives the same, but walks the line from its
/// start for each character: a paragraph of 25 KB took seconds to break.
pub const Carets = struct {
    line: cf.CTLineRef,
    /// By UTF-16 index: a character's leading edge, and its trailing one.
    lead: []f64,
    trail: []f64,

    pub fn init(gpa: std.mem.Allocator, line: cf.CTLineRef, len: usize) !Carets {
        const both = try gpa.alloc(f64, 2 * len);
        @memset(both, std.math.nan(f64));
        var self: Carets = .{ .line = line, .lead = both[0..len], .trail = both[len..] };
        var visit = objc.Block(Carets, &.{ f64, cf.CFIndex, bool, *bool }).init(&self, seen);
        cf.CTLineEnumerateCaretOffsets(line, &visit);
        return self;
    }

    pub fn deinit(self: Carets, gpa: std.mem.Allocator) void {
        gpa.free(self.lead.ptr[0 .. self.lead.len + self.trail.len]);
    }

    fn seen(self: *Carets, x: f64, index: cf.CFIndex, leading: bool, _: *bool) void {
        const at = std.math.cast(usize, index) orelse return;
        if (at < self.lead.len) (if (leading) self.lead else self.trail)[at] = x;
    }

    /// Inside a cluster, and where the writing direction turns, only the call
    /// knows.
    pub fn offset(self: *const Carets, index: cf.CFIndex) f64 {
        const at: usize = @intCast(index);
        if (at < self.lead.len and !std.math.isNan(self.lead[at])) {
            const before = if (at > 0) self.trail[at - 1] else std.math.nan(f64);
            if (std.math.isNan(before) or @abs(before - self.lead[at]) < 1e-6) return self.lead[at];
        }
        return cf.CTLineGetOffsetForStringIndex(self.line, index, null);
    }
};

fn breakParagraph(self: *TextSystem, lines: *std.ArrayList(Line), s: []const u8, a: usize, b: usize, style: types.TextStyle, spans: []const types.Span, max_width: f32) !void {
    const seg = std.mem.trimEnd(u8, s[a..b], "\r");
    if (seg.len == 0) return lines.append(self.gpa, .{ .start = a, .end = a, .width = 0 });
    const attr = if (rich.styled(spans)) rich.attributed(self, seg, style, spans, a) else cf.attributed(seg, self.font(style).ref);
    defer cf.CFRelease(attr);
    const ln = cf.CTLineCreateWithAttributedString(attr).?;
    defer cf.CFRelease(ln);
    if (turns(ln)) return breakTurning(self, lines, seg, a, attr, style, spans, max_width);
    // Each character's start and x, then the paragraph's end. Decode
    // defensively: a streaming chunk can end inside a UTF-8 sequence.
    var marks: std.ArrayList(struct { at: usize, x: f32, c: u21 }) = .empty;
    defer marks.deinit(self.gpa);
    const carets: Carets = try .init(self.gpa, ln, @intCast(cf.CFAttributedStringGetLength(attr)));
    defer carets.deinit(self.gpa);
    var at: usize = 0;
    var unit: cf.CFIndex = 0;
    while (at < seg.len) {
        const n = @min(utf8.seqLen(seg[at]), seg.len - at);
        const c = std.unicode.utf8Decode(seg[at .. at + n]) catch 0xfffd;
        const x: f32 = @floatCast(carets.offset(unit));
        try marks.append(self.gpa, .{ .at = at, .x = x + @as(f32, @floatFromInt(marks.items.len)) * style.tracking, .c = c });
        at += n;
        unit += if (n == 4) 2 else 1;
    }
    const total = @as(f32, @floatCast(cf.CTLineGetTypographicBounds(ln, null, null, null))) + @as(f32, @floatFromInt(marks.items.len)) * style.tracking;
    var first_non_ws = false;
    var candidate: ?usize = null;
    var line_start: usize = 0;
    var prev: u21 = 0;
    const items = marks.items;
    for (items, 0..) |m, i| {
        if (isWordChar(m.c)) {
            if (prev == ' ' and first_non_ws) candidate = i;
        } else if (m.c != ' ' and !isWordChar(prev) and first_non_ws) candidate = i;
        if (m.c != ' ') first_non_ws = true;
        const x_end = if (i + 1 < items.len) items[i + 1].x else total;
        if (x_end - items[line_start].x > @max(1, max_width) and i > line_start) {
            const cut = if (candidate) |cnd| (if (cnd > line_start) cnd else i) else i;
            candidate = null;
            try appendLine(self, lines, seg, a, items, line_start, cut, total);
            line_start = cut;
        }
        prev = m.c;
    }
    try appendLine(self, lines, seg, a, items, line_start, items.len, total);
}

/// Characters `from` to `to`, without trailing spaces or tabs.
fn appendLine(self: *TextSystem, lines: *std.ArrayList(Line), seg: []const u8, a: usize, items: anytype, from: usize, to: usize, total: f32) !void {
    var end = to;
    while (end > from and (items[end - 1].c == ' ' or items[end - 1].c == '\t')) end -= 1;
    const end_b = if (end < items.len) items[end].at else seg.len;
    const x_end = if (end < items.len) items[end].x else total;
    try lines.append(self.gpa, .{ .start = a + items[from].at, .end = a + end_b, .width = x_end - items[from].x });
}

/// Whether some of a line reads from right to left, or a mark in it puts words
/// in another order than they were written in.
pub fn turns(line: cf.CTLineRef) bool {
    const right_to_left: u32 = 1; // kCTRunStatusRightToLeft
    const runs = CTLineGetGlyphRuns(line);
    var last: cf.CFIndex = 0;
    var i: cf.CFIndex = 0;
    while (i < CFArrayGetCount(runs)) : (i += 1) {
        const run = CFArrayGetValueAtIndex(runs, i);
        const from = CTRunGetStringRange(run).location;
        if (CTRunGetStatus(run) & right_to_left != 0 or from < last) return true;
        last = from;
    }
    return false;
}

/// Breaks a paragraph that `turns`: a place along it says nothing about how
/// wide the words before it are. The typesetter knows where to break, and each
/// line is measured as it is drawn, alone.
fn breakTurning(self: *TextSystem, lines: *std.ArrayList(Line), seg: []const u8, a: usize, attr: cf.CFAttributedStringRef, style: types.TextStyle, spans: []const types.Span, max_width: f32) !void {
    const ts = cf.CTTypesetterCreateWithAttributedString(attr).?;
    defer cf.CFRelease(ts);
    const widest = @max(1, max_width);
    var at: usize = 0;
    var unit: cf.CFIndex = 0;
    while (at < seg.len) {
        var room = widest;
        while (true) {
            const next = at + cf.byteOffset(seg[at..], @max(1, cf.CTTypesetterSuggestLineBreak(ts, unit, room)));
            const words = std.mem.trimEnd(u8, seg[at..next], " \t");
            const w = if (rich.styled(spans)) rich.layout(self, words, style, spans, a + at).width else self.width(words, style);
            // Letter spacing, and a letter cut from the one it joins, take more room.
            if (w > widest and room > 1) {
                room = @max(1, room - @max(1, w - widest));
                continue;
            }
            try lines.append(self.gpa, .{ .start = a + at, .end = a + at + words.len, .width = w });
            unit += cf.utf16Offset(seg[at..next], next - at);
            at = next;
            break;
        }
    }
}

/// A character GPUI's `LineWrapper::is_word_char` holds in a word.
pub fn isWordChar(c: u21) bool {
    return switch (c) {
        'a'...'z', 'A'...'Z', '0'...'9' => true,
        0xC0...0xFF, 0x100...0x17F, 0x180...0x24F, 0x400...0x4FF, 0x1E00...0x1EFF, 0x300...0x36F, 0x980...0x9FF => true,
        '-', '_', '.', '\'', 0x2019, 0x2018, '$', '%', '@', '#', '^', '~', ',', '=', ':', ';' => true,
        0x22EF, 0x202F, 0xA0, 0x2011 => true,
        else => false,
    };
}

/// `s` as one line, when it has no line breaks and fits.
pub fn oneLine(self: *TextSystem, s: []const u8, style: types.TextStyle, spans: []const types.Span, max_width: f32) ?Line {
    if (std.mem.indexOfAny(u8, s, "\n\r\x0b\x0c") != null) return null;
    if (std.mem.indexOf(u8, s, "\u{85}") != null or std.mem.indexOf(u8, s, "\u{2028}") != null or std.mem.indexOf(u8, s, "\u{2029}") != null) return null;
    const styled = rich.styled(spans);
    const full = if (styled) rich.layout(self, s, style, spans, 0).width else self.width(s, style);
    if (full > @max(1, max_width)) return null;
    const trimmed = std.mem.trimEnd(u8, s, " \t");
    const w = if (styled) rich.layout(self, trimmed, style, spans, 0).width else self.width(trimmed, style);
    return .{ .start = 0, .end = trimmed.len, .width = w };
}

/// `s` broken where CoreText's typesetter suggests.
pub fn breakLines(self: *TextSystem, s: []const u8, style: types.TextStyle, spans: []const types.Span, max_width: f32) ![]Line {
    const styled = rich.styled(spans);
    var lines: std.ArrayList(Line) = .empty;
    defer lines.deinit(self.gpa);
    const attr = if (styled) rich.attributed(self, s, style, spans, 0) else self.attributedOf(s, style);
    defer cf.CFRelease(attr);
    const ts = cf.CTTypesetterCreateWithAttributedString(attr).?;
    defer cf.CFRelease(ts);
    const total = @min(cf.utf16Offset(s, s.len), cf.CFAttributedStringGetLength(attr));
    var start16: cf.CFIndex = 0;
    while (start16 < total) {
        var n = cf.CTTypesetterSuggestLineBreak(ts, start16, @max(1, max_width));
        if (n <= 0) n = 1;
        const a = cf.byteOffset(s, start16);
        const b = cf.byteOffset(s, start16 + n);
        const trimmed = std.mem.trimEnd(u8, s[a..b], " \n\r\t");
        const w = if (styled) rich.layout(self, s[a .. a + trimmed.len], style, spans, a).width else self.width(trimmed, style);
        lines.append(self.gpa, .{ .start = a, .end = a + trimmed.len, .width = w }) catch break;
        start16 += n;
    }
    if (lines.items.len == 0) lines.append(self.gpa, .{ .start = 0, .end = 0, .width = 0 }) catch {};
    return lines.toOwnedSlice(self.gpa);
}
