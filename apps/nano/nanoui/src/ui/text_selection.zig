//! Pointer word selection is not word-cursor navigation. Select the word
//! under the pointer, or exactly one extended grapheme for symbols/emoji.
//! UTF-8 byte offsets stay offsets into the original source: no projection,
//! normalization, platform tokenizer or replacement strings reach Copy.
const std = @import("std");
const utf8 = @import("utf8.zig");
const data = @import("text_selection_data.zig");
const Break = data.Break;

const Scalar = struct { cp: u21, end: usize };

fn scalar(s: []const u8, at: usize) Scalar {
    const count = std.unicode.utf8ByteSequenceLength(s[at]) catch 1;
    const end = at + @as(usize, count);
    if (end > s.len) return .{ .cp = 0xfffd, .end = at + 1 };
    const cp = std.unicode.utf8Decode(s[at..end]) catch return .{ .cp = 0xfffd, .end = at + 1 };
    return .{ .cp = cp, .end = end };
}

fn property(cp: u21) Break {
    if (cp >= 0xac00 and cp <= 0xd7a3) return if ((cp - 0xac00) % 28 == 0) .lv else .lvt;
    return data.breakOf(cp);
}

fn control(p: Break) bool {
    return p == .cr or p == .lf or p == .control;
}

/// UAX #29 extended grapheme clusters, Unicode 17 (GB3-GB13/GB999).
/// `start` is a cluster boundary. Each scalar is visited once, including
/// arbitrary combining/ZWJ tails; the property lookups are binary searches.
pub fn graphemeEnd(s: []const u8, start: usize) usize {
    if (start >= s.len) return s.len;
    var prev = scalar(s, start);
    var p = property(prev.cp);
    var ri: usize = if (p == .regional_indicator) 1 else 0;
    var emoji_tail = data.isPictographic(prev.cp);
    var zwj_after_emoji = false;
    var indic_active = data.indicOf(prev.cp) == .consonant;
    var indic_linker = false;
    while (prev.end < s.len) {
        const next = scalar(s, prev.end);
        const q = property(next.cp);
        const indic = data.indicOf(next.cp);
        const join = if (p == .cr and q == .lf)
            true // GB3
        else if (control(p) or control(q))
            false // GB4/5 precede Extend/Prepend handling.
        else if (p == .l and (q == .l or q == .v or q == .lv or q == .lvt))
            true // GB6
        else if ((p == .lv or p == .v) and (q == .v or q == .t))
            true // GB7
        else if ((p == .lvt or p == .t) and q == .t)
            true // GB8
        else if (q == .extend or q == .zwj or q == .spacingmark or p == .prepend)
            true // GB9/9a/9b
        else if (indic == .consonant and indic_active and indic_linker)
            true // GB9c
        else if (p == .zwj and zwj_after_emoji and data.isPictographic(next.cp))
            true // GB11
        else
            p == .regional_indicator and q == .regional_indicator and ri % 2 == 1; // GB12/13
        if (!join) return prev.end;
        if (q == .zwj) {
            zwj_after_emoji = emoji_tail;
            emoji_tail = false;
        } else {
            zwj_after_emoji = false;
            if (q != .extend) emoji_tail = data.isPictographic(next.cp);
        }
        switch (indic) {
            .consonant => {
                indic_active = true;
                indic_linker = false;
            },
            .extend => {},
            .linker => {
                if (indic_active) indic_linker = true;
            },
            .none => {
                indic_active = false;
                indic_linker = false;
            },
        }
        ri = if (q == .regional_indicator) ri + 1 else 0;
        prev = next;
        p = q;
    }
    return s.len;
}

fn scalarStart(s: []const u8, at: usize) usize {
    const lead = utf8.floorBoundary(s, at);
    return if (lead < at and scalar(s, lead).end <= at) at else lead;
}

/// Cluster containing the byte at `at`. Walk back to a boundary that does
/// not depend on earlier context, then use the same forward UAX #29 rules.
pub fn graphemeRange(s: []const u8, at: usize) [2]usize {
    if (at >= s.len) return .{ s.len, s.len };
    var start = scalarStart(s, at);
    while (start > 0) {
        const before = scalarStart(s, start - 1);
        if (s[before] >= ' ' and s[before] <= '~' and s[start] >= ' ' and s[start] <= '~') break;
        const p_cp = scalar(s, before).cp;
        const p = property(p_cp);
        const q = scalar(s, start).cp;
        const qp = property(q);
        if ((control(p) or control(qp)) and !(p == .cr and qp == .lf)) break;
        if (p != .prepend and qp == .other and
            data.indicOf(q) != .consonant and (p != .zwj or !data.isPictographic(q))) break;
        // Hangul and Indic consonants join only after particular scalars
        // (GB6-8, GB9c). Stopping here keeps spaceless runs linear.
        if (hangul(qp) and p != .prepend and (!hangul(p) or !hangulJoins(p, qp))) break;
        if (data.indicOf(q) == .consonant and p != .prepend and p != .zwj and
            (data.indicOf(p_cp) == .none or data.indicOf(p_cp) == .consonant)) break;
        start = before;
    }
    while (true) {
        const end = graphemeEnd(s, start);
        if (at < end) return .{ start, end };
        start = end;
    }
}

fn hangul(p: Break) bool {
    return p == .l or p == .v or p == .t or p == .lv or p == .lvt;
}

fn hangulJoins(p: Break, q: Break) bool {
    return (p == .l and (q == .l or q == .v or q == .lv or q == .lvt)) or
        ((p == .lv or p == .v) and (q == .v or q == .t)) or
        ((p == .lvt or p == .t) and q == .t);
}

/// Where Backspace at `at` starts deleting. An emoji sequence, flag or
/// keycap goes whole; otherwise only the last scalar does, as on Apple
/// platforms, Android and Chromium, so a typo after an accent or inside an
/// Indic conjunct keeps the rest of the cluster. Nothing after `at` is
/// touched, even when `at` is inside a cluster.
pub fn backspaceStart(s: []const u8, at: usize) usize {
    const end = @min(at, s.len);
    if (end == 0) return 0;
    const cluster = graphemeRange(s, end - 1)[0];
    const base = scalar(s, cluster);
    if (data.isPictographic(base.cp) or property(base.cp) == .regional_indicator)
        return cluster;
    if (base.cp == '#' or base.cp == '*' or (base.cp >= '0' and base.cp <= '9')) {
        var suffix = base.end;
        if (suffix < end and scalar(s, suffix).cp == 0xfe0f) suffix = scalar(s, suffix).end;
        if (suffix < end and scalar(s, suffix).cp == 0x20e3) return cluster;
    }
    return scalarStart(s, end - 1);
}

test "backspace keeps the base of non-emoji joined clusters" {
    const indic = "क्‍ष";
    try std.testing.expectEqual([2]usize{ 0, indic.len }, graphemeRange(indic, indic.len - 1));
    try std.testing.expectEqual("क्‍".len, backspaceStart(indic, indic.len));
    try std.testing.expectEqual(@as(usize, 1), backspaceStart("a\u{fe0f}", "a\u{fe0f}".len));
    try std.testing.expectEqual(@as(usize, 0), backspaceStart("1️⃣", "1️⃣".len));
}

test "grapheme editing handles past-end and stray UTF-8 bytes" {
    try std.testing.expectEqual(@as(usize, 0), backspaceStart("", 1));
    try std.testing.expectEqual(@as(usize, 1), backspaceStart("\xc0\x80", 2));
    try std.testing.expectEqual([2]usize{ 1, 2 }, graphemeRange("\xe3\x81", 1));
    const mixed = "a\x80\x80";
    try std.testing.expectEqual([2]usize{ 2, 3 }, graphemeRange(mixed, 2));
    try std.testing.expectEqual(@as(usize, 2), backspaceStart(mixed, mixed.len + 1));
    try std.testing.expectEqual([2]usize{ 1, 3 }, graphemeRange("\n\r\n\n", 2));
}

const Class = enum { word, space, atom };

fn wordCharacter(cp: u21) bool {
    return cp == '_' or data.isWord(cp);
}

fn wordBase(s: []const u8, start: usize, end: usize) Scalar {
    var base = scalar(s, start);
    while (base.end < end and property(base.cp) == .prepend) base = scalar(s, base.end);
    return base;
}

fn wordAt(s: []const u8, at: usize, end: usize) bool {
    const here = wordBase(s, at, end);
    if (wordCharacter(here.cp)) return true;
    if (at == 0 or end == s.len) return false;
    switch (here.cp) {
        '\'', 0x2019, '.', ',' => {},
        else => return false,
    }
    const before = wordBase(s, graphemeRange(s, at - 1)[0], at).cp;
    const after = wordBase(s, end, graphemeEnd(s, end)).cp;
    return switch (here.cp) {
        '\'', 0x2019 => wordCharacter(before) and wordCharacter(after),
        '.', ',' => before >= '0' and before <= '9' and after >= '0' and after <= '9',
        else => unreachable,
    };
}

/// System word navigation skips punctuation and treats internal apostrophes
/// and decimal separators as part of the word.
pub fn previousWord(s: []const u8, at: usize) usize {
    var pos = @min(at, s.len);
    var start: ?usize = null;
    while (pos > 0) {
        const cluster = graphemeRange(s, pos - 1);
        pos = cluster[0];
        if (wordAt(s, pos, cluster[1])) {
            start = pos;
        } else if (start != null) {
            break;
        } else if (property(scalar(s, pos).cp) == .regional_indicator) {
            // All adjacent regional indicators are nonwords. Avoid finding
            // the start of the same flag sequence once per cluster.
            while (pos > 0) {
                const before = scalarStart(s, pos - 1);
                if (property(scalar(s, before).cp) != .regional_indicator) break;
                pos = before;
            }
        }
    }
    return start orelse 0;
}

pub fn nextWord(s: []const u8, at: usize) usize {
    var pos = graphemeRange(s, at)[0];
    var found = false;
    while (pos < s.len) {
        const end = graphemeEnd(s, pos);
        const word = wordAt(s, pos, end);
        if (found and !word) break;
        found = found or word;
        pos = end;
    }
    return pos;
}

fn class(s: []const u8, at: usize, end: usize) Class {
    const here = scalar(s, at);
    if (wordAt(s, at, end)) return .word;
    // Unicode White_Space, independent of the process's locale.
    return switch (here.cp) {
        0x09...0x0d, 0x20, 0x85, 0xa0, 0x1680, 0x2000...0x200a, 0x2028, 0x2029, 0x202f, 0x205f, 0x3000 => .space,
        else => .atom,
    };
}

/// The source-byte word/whitespace run or single symbol grapheme at `at`.
/// Even offsets inside a scalar/cluster are resolved to whole graphemes.
/// Whitespace and symbols are selectable even though navigation skips them.
pub fn wordRange(s: []const u8, at: usize) [2]usize {
    if (s.len == 0) return .{ 0, 0 };
    const hit = @min(at, s.len - 1);
    var start: usize = 0;
    var run: usize = 0;
    var previous: Class = .atom;
    while (start < s.len) {
        const end = graphemeEnd(s, start);
        const current = class(s, start, end);
        if (current == .atom or current != previous) run = start;
        if (hit < end) {
            if (current == .atom) return .{ start, end };
            var tail = end;
            while (tail < s.len) {
                const next = graphemeEnd(s, tail);
                if (class(s, tail, next) != current) break;
                tail = next;
            }
            return .{ run, tail };
        }
        previous = current;
        start = end;
    }
    unreachable;
}

/// `class` of the grapheme starting at `at`.
fn classAt(s: []const u8, at: usize) Class {
    return class(s, at, graphemeEnd(s, at));
}

/// A prose double-click may select two words only when the hit is in a
/// drawn gap and both complete words fit on the hit-tested visual line.
/// Otherwise use ordinary word selection, including for clicks in margins.
pub fn proseWordRange(s: []const u8, at: usize, visible_line: ?[2]usize) [2]usize {
    const hit = wordRange(s, at);
    const line = visible_line orelse return hit;
    if (hit[0] <= line[0] or at >= line[1] or hit[1] >= line[1] or classAt(s, hit[0]) != .space) return hit;

    // Some renderers can leave break characters in the measured line.
    var pos = hit[0];
    while (pos < hit[1]) {
        const ch = scalar(s, pos);
        switch (ch.cp) {
            0x0a...0x0d, 0x85, 0x2028, 0x2029 => return hit,
            else => pos = ch.end,
        }
    }
    const left = wordRange(s, hit[0] - 1);
    const right = wordRange(s, hit[1]);
    if (left[0] < line[0] or right[1] > line[1] or classAt(s, left[0]) != .word or classAt(s, right[0]) != .word) return hit;
    return .{ left[0], right[1] };
}

test "selection prose gap only joins complete words on the same visual line" {
    const text = "Try café\u{a0}  maple today.";
    const gap = "\u{a0}  ";
    const at = "Try café".len;
    for (at..at + gap.len) |offset| {
        const joined = proseWordRange(text, offset, .{ 0, text.len });
        try std.testing.expectEqualStrings("café" ++ gap ++ "maple", text[joined[0]..joined[1]]);
        for ([_]?[2]usize{ null, .{ 0, at + gap.len }, .{ at, text.len }, .{ "Try ca".len, text.len }, .{ 0, "Try café".len + gap.len + "ma".len } }) |line| {
            const unjoined = proseWordRange(text, offset, line);
            try std.testing.expectEqualStrings(gap, text[unjoined[0]..unjoined[1]]);
        }
    }
    for ([_][]const u8{ "\n", "\r\n", "\n\n", "\u{85}", "\u{2028}", "\u{2029}" }) |separator| {
        var buf: [32]u8 = undefined;
        const broken = try std.fmt.bufPrint(&buf, "amber{s}maple", .{separator});
        const range = proseWordRange(broken, "amber".len, .{ 0, broken.len });
        try std.testing.expectEqualStrings(separator, broken[range[0]..range[1]]);
    }
}

/// A logical paragraph, independent of its visual wrapping. Markdown
/// paragraphs already have separate text nodes; literal newlines delimit
/// paragraphs in text that has not been parsed as Markdown.
pub fn paragraphRange(s: []const u8, at: usize) [2]usize {
    if (s.len == 0) return .{ 0, 0 };
    const hit = @min(at, s.len - 1);
    var start = hit;
    var end = hit;
    while (start > 0 and s[start - 1] != '\n' and s[start - 1] != '\r') start -= 1;
    while (end < s.len and s[end] != '\n' and s[end] != '\r') end += 1;
    return .{ start, end };
}

fn sentenceStop(cp: u21) bool {
    return switch (cp) {
        '.', '!', '?', 0x3002, 0xff01, 0xff1f => true,
        else => false,
    };
}

fn sentenceClose(cp: u21) bool {
    return switch (cp) {
        '\"', '\'', ')', ']', '}', 0x2019, 0x201d, 0x3009, 0x300b, 0x300d, 0x300f => true,
        else => false,
    };
}

/// Sentence punctuation followed by whitespace (or a paragraph end) ends
/// a prose selection. Keep closing quotes/brackets with their sentence,
/// and never split decimal/version numbers or punctuation inside a URL.
/// Offsets and the selected text remain the original UTF-8 source bytes.
pub fn sentenceRange(s: []const u8, at: usize) [2]usize {
    const paragraph = paragraphRange(s, at);
    const hit = @min(at, s.len);
    var start = paragraph[0];
    while (start < paragraph[1] and classAt(s, start) == .space) start = scalar(s, start).end;
    var pos = start;
    while (pos < paragraph[1]) {
        const ch = scalar(s, pos);
        pos = ch.end;
        if (!sentenceStop(ch.cp)) continue;
        var end = pos;
        while (end < paragraph[1]) {
            const next = scalar(s, end);
            if (!sentenceStop(next.cp) and !sentenceClose(next.cp)) break;
            end = next.end;
        }
        const cjk = ch.cp == 0x3002 or ch.cp == 0xff01 or ch.cp == 0xff1f;
        if (end < paragraph[1] and classAt(s, end) != .space and !cjk) continue;
        var next = end;
        while (next < paragraph[1] and classAt(s, next) == .space) next = scalar(s, next).end;
        if (hit < next or next == paragraph[1]) return .{ start, end };
        start = next;
        pos = next;
    }
    var end = paragraph[1];
    while (end > start and std.ascii.isWhitespace(s[end - 1])) end -= 1;
    return .{ start, end };
}

/// Shared prompt/output gesture policy. Four or more clicks stay at the
/// paragraph; selecting the complete document is a keyboard command only.
pub fn proseRange(s: []const u8, at: usize, clicks: u32) [2]usize {
    return switch (clicks) {
        0, 1 => .{ @min(at, s.len), @min(at, s.len) },
        2 => wordRange(s, at),
        3 => sentenceRange(s, at),
        else => paragraphRange(s, at),
    };
}

test "selection prose clicks select word sentence paragraph but never all" {
    const text = "First sentence. Café 👩‍💻 works! Last sentence.\nAnother paragraph.";
    const at = std.mem.indexOf(u8, text, "Café").?;
    for (0..32) |clicks| {
        const range = proseRange(text, at, @intCast(clicks));
        const expected = switch (clicks) {
            0, 1 => "",
            2 => "Café",
            3 => "Café 👩‍💻 works!",
            else => "First sentence. Café 👩‍💻 works! Last sentence.",
        };
        try std.testing.expectEqualStrings(expected, text[range[0]..range[1]]);
    }
}

/// A word click uses the glyph cell under the pointer, not its nearest
/// insertion caret (the latter jumps across half a glyph/emoji). Shared by
/// native and reference shaping; their glyph indices remain source bytes.
pub fn glyphClusterAt(glyphs: anytype, width: f32, x: f32) usize {
    var best: usize = 0;
    var distance = std.math.inf(f32);
    for (glyphs, 0..) |g, i| {
        const edge = if (i + 1 < glyphs.len) glyphs[i + 1].x else width;
        const left = @min(g.x, edge);
        const right = @max(g.x, edge);
        if (right <= left) continue; // Zero-advance glyphs do not own cells.
        if (x >= left and x < right) return g.index;
        const d = if (x < left) left - x else x - right;
        if (d < distance) {
            distance = d;
            best = g.index;
        }
    }
    return best;
}

fn checkGraphemeVectors(source: []const u8) !usize {
    var lines = std.mem.splitScalar(u8, source, '\n');
    var cases: usize = 0;
    while (lines.next()) |line| {
        const body = line[0 .. std.mem.indexOfScalar(u8, line, '#') orelse line.len];
        var tokens = std.mem.tokenizeAny(u8, body, " \t\r");
        var bytes: [1024]u8 = undefined;
        var length: usize = 0;
        var boundaries: [256]usize = undefined;
        var count: usize = 0;
        while (tokens.next()) |token| {
            if (std.mem.eql(u8, token, "÷")) {
                boundaries[count] = length;
                count += 1;
            } else if (!std.mem.eql(u8, token, "×")) {
                const cp = try std.fmt.parseInt(u21, token, 16);
                var encoded: [4]u8 = undefined;
                const n = try std.unicode.utf8Encode(cp, &encoded);
                @memcpy(bytes[length..][0..n], encoded[0..n]);
                length += n;
            }
        }
        if (count == 0) continue;
        const text = bytes[0..length];
        var at: usize = 0;
        for (boundaries[1..count]) |end| {
            try std.testing.expectEqual(end, graphemeEnd(text, at));
            for (at..end) |byte| try std.testing.expectEqual([2]usize{ at, end }, graphemeRange(text, byte));
            at = end;
        }
        try std.testing.expectEqual(length, at);
        cases += 1;
    }
    return cases;
}

test "selection Unicode grapheme clusters conform to Unicode 17 break vectors" {
    var cases: usize = 0;
    cases += try checkGraphemeVectors(@embedFile("grapheme_break_test_1.txt"));
    cases += try checkGraphemeVectors(@embedFile("grapheme_break_test_2.txt"));
    try std.testing.expect(cases > 700);
}

test "selection word hit preserves identifiers punctuation and every cluster byte" {
    const t = std.testing;
    for ([_][]const u8{ "a\u{301}", "👍🏽", "🇸🇬", "👩‍💻", "👨‍👩‍👧‍👦", "क्\u{200d}ष" }) |cluster| {
        var buf: [200]u8 = undefined;
        const s = try std.fmt.bufPrint(&buf, "Start {s} end", .{cluster});
        for (6..6 + cluster.len) |at| {
            const r = wordRange(s, at);
            try t.expectEqualStrings(cluster, s[r[0]..r[1]]);
        }
    }
    const s = "alpha_beta42,中文 café!  tail";
    for ([_]struct { at: usize, expected: []const u8 }{
        .{ .at = 0, .expected = "alpha_beta42" },
        .{ .at = 11, .expected = "alpha_beta42" },
        .{ .at = 12, .expected = "," },
        .{ .at = 13, .expected = "中文" },
        .{ .at = 20, .expected = "café" },
        .{ .at = 25, .expected = "!" },
        .{ .at = 26, .expected = "  " },
        .{ .at = s.len, .expected = "tail" },
    }) |vector| {
        const r = wordRange(s, vector.at);
        try t.expectEqualStrings(vector.expected, s[r[0]..r[1]]);
    }
}

test "word clicks and navigation agree on internal joiners" {
    const s = "cafe\u{301}’s 3.14 — end";
    const contraction = "cafe\u{301}’s";
    const range = wordRange(s, "cafe\u{301}".len);
    try std.testing.expectEqualStrings(contraction, s[range[0]..range[1]]);
    try std.testing.expectEqual(contraction.len, nextWord(s, 0));
    try std.testing.expectEqual(@as(usize, 0), previousWord(s, contraction.len));
    const decimal = wordRange(s, contraction.len + 2);
    try std.testing.expectEqualStrings("3.14", s[decimal[0]..decimal[1]]);
}

test "selection pointer cell chooses its cluster on both sides of caret midpoint" {
    const Glyph = struct { x: f32, index: usize };
    const glyphs = [_]Glyph{ .{ .x = 0, .index = 0 }, .{ .x = 10, .index = 1 }, .{ .x = 30, .index = 9 }, .{ .x = 30, .index = 10 }, .{ .x = 40, .index = 11 } };
    for ([_]f32{ 10, 10.001, 19, 20, 29.999 }) |x| try std.testing.expectEqual(@as(usize, 1), glyphClusterAt(&glyphs, 50, x));
    try std.testing.expectEqual(@as(usize, 10), glyphClusterAt(&glyphs, 50, 30));
    try std.testing.expectEqual(@as(usize, 0), glyphClusterAt(&glyphs, 50, -5));
    try std.testing.expectEqual(@as(usize, 11), glyphClusterAt(&glyphs, 50, 55));
}

test "word boundaries agree for a numeral with a prepended character" {
    const number = "\u{0600}\u{0661}";
    const text = number ++ " next";
    try std.testing.expectEqual(number.len, nextWord(text, 0));
    try std.testing.expectEqual(@as(usize, 0), previousWord(text, number.len));
    try std.testing.expectEqual([2]usize{ 0, number.len }, wordRange(text, 0));
}

test "selection prose boundaries preserve sentences paragraphs and UTF-8 source bytes" {
    const t = std.testing;
    for ([_]struct { text: []const u8, hit: []const u8, expected: []const u8 }{
        .{ .text = "First sentence. Second sentence! Last?", .hit = "Second", .expected = "Second sentence!" },
        .{ .text = "First sentence. Second sentence! Last?", .hit = "First", .expected = "First sentence." },
        .{ .text = "First sentence. Second sentence! Last?", .hit = "Last", .expected = "Last?" },
        .{ .text = "Use v0.2.190 and https://example.com/path. Next sentence.", .hit = "190", .expected = "Use v0.2.190 and https://example.com/path." },
        .{ .text = "She said \"Done!\" Next sentence.", .hit = "Done", .expected = "She said \"Done!\"" },
        .{ .text = "Café 👩‍💻 works! Another sentence.", .hit = "👩‍💻", .expected = "Café 👩‍💻 works!" },
        .{ .text = "你好。下一句！最后？", .hit = "下一", .expected = "下一句！" },
        .{ .text = "First paragraph.\nSecond paragraph without punctuation", .hit = "Second", .expected = "Second paragraph without punctuation" },
        .{ .text = "  Unpunctuated text  ", .hit = "text", .expected = "Unpunctuated text" },
    }) |vector| {
        const at = std.mem.indexOf(u8, vector.text, vector.hit).?;
        const r = sentenceRange(vector.text, at);
        try t.expectEqualStrings(vector.expected, vector.text[r[0]..r[1]]);
    }
    try t.expectEqual([2]usize{ 0, 0 }, sentenceRange("", 0));
    const paragraphs = "First paragraph.\r\nSecond paragraph.\nThird paragraph.";
    const at = std.mem.indexOf(u8, paragraphs, "Second").?;
    const r = paragraphRange(paragraphs, at);
    try t.expectEqualStrings("Second paragraph.", paragraphs[r[0]..r[1]]);
}
