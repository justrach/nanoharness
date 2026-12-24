//! Wrapping's fast path (text_mac.zig `oneLine`: a line that fits needs no
//! typesetter) gives what CoreText's typesetter gives, wherever it answers:
//! over strings with trailing spaces, tabs, wide characters and emoji,
//! styled spans, at widths from too narrow to roomy.
const std = @import("std");
const ui = @import("ui.zig");
const types = @import("types.zig");

fn nothing(_: *u8, _: *ui.Context) void {}

test "a line that fits wraps to itself, as the typesetter says" {
    var page: u8 = 0;
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&page, nothing), .{ .width = 200, .height = 100 });
    defer t.deinit();
    const ts = t.text;
    const samples = [_][]const u8{
        "",
        "ls -la",
        "drwxr-xr-x   12 root  wheel   384 Oct 19 22:10 bin",
        "trailing spaces   ",
        "a\ttab\tseparated\tline",
        "line 42: the quick brown fox jumps over the lazy dog, again and again",
        "日本語のテキストと English mixed",
        "emoji 🎉 and ✓ marks ✗",
        "averyveryverylongwordwithoutanyspacesatallthatmustbreaksomewhere",
    };
    const bold: [1]types.Span = .{.{ .start = 0, .end = 4, .weight = .bold }};
    const styles = [_]types.TextStyle{ .{ .size = 13 }, .{ .size = 12.5, .mono = true }, .{ .size = 15, .weight = .semibold } };
    var answered: usize = 0;
    for (samples) |s| for (styles) |style| for ([_][]const types.Span{ &.{}, &bold }) |spans| {
        if (spans.len > 0 and s.len < 4) continue;
        var w: f32 = 8;
        while (w < 700) : (w += 7) {
            const fast = ts.oneLine(s, style, spans, w) orelse continue;
            answered += 1;
            const slow = try ts.breakLines(s, style, spans, w);
            defer ts.gpa.free(slow);
            errdefer std.debug.print("\"{s}\" at {d}: {any} vs {any}\n", .{ s, w, fast, slow });
            try std.testing.expectEqual(@as(usize, 1), slow.len);
            try std.testing.expectEqual(slow[0].start, fast.start);
            try std.testing.expectEqual(slow[0].end, fast.end);
            try std.testing.expectApproxEqAbs(slow[0].width, fast.width, 0.001);
        }
    };
    try std.testing.expect(answered > 500);
}

test "one pass over a line puts each character where CoreText does" {
    const cf = @import("cf.zig");
    const Carets = @import("text_mac_wrap.zig").Carets;
    var page: u8 = 0;
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&page, nothing), .{ .width = 200, .height = 100 });
    defer t.deinit();
    const samples = [_][]const u8{
        "echo a synthetic step; office affluent, 3 \u{d7} 4\t\u{2192} done  ",
        "cafe\u{301} e\u{301}\u{327} combining",
        "\u{65e5}\u{672c}\u{8a9e} \u{304b}\u{3099} kana",
        "\u{1f469}\u{200d}\u{1f4bb} \u{1f1f8}\u{1f1ec} \u{1f44d}\u{1f3fd} \u{1f389} end",
        "abc \u{5e9}\u{5dc}\u{5d5}\u{5dd} def",
        "\u{645}\u{631}\u{62d}\u{628}\u{627} \u{628}\u{627}\u{644}\u{639}\u{627}\u{644}\u{645} 123 latin",
        "\u{928}\u{92e}\u{938}\u{94d}\u{924}\u{947} \u{e2a}\u{e27}\u{e31}\u{e2a}\u{e14}\u{e35}",
    };
    for (samples) |s| for ([_]types.TextStyle{ .{ .size = 13 }, .{ .size = 12, .mono = true } }) |style| {
        const attr = cf.attributed(s, t.text.font(style).ref);
        defer cf.CFRelease(attr);
        const line = cf.CTLineCreateWithAttributedString(attr).?;
        defer cf.CFRelease(line);
        const len = cf.CFAttributedStringGetLength(attr);
        const carets: Carets = try .init(std.testing.allocator, line, @intCast(len));
        defer carets.deinit(std.testing.allocator);
        var unit: cf.CFIndex = 0;
        while (unit <= len) : (unit += 1) {
            errdefer std.debug.print("\"{s}\" at {d}\n", .{ s, unit });
            try std.testing.expectApproxEqAbs(cf.CTLineGetOffsetForStringIndex(line, unit, null), carets.offset(unit), 1e-6);
        }
    };
}

test "text from right to left breaks into lines that are drawn inside the width" {
    const rich = @import("rich.zig");
    var page: u8 = 0;
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&page, nothing), .{ .width = 200, .height = 100 });
    defer t.deinit();
    const ts = t.text;
    const joined = "\u{628}\u{627}\u{644}\u{639}\u{627}\u{644}\u{645}\u{628}\u{627}\u{644}\u{639}\u{627}\u{644}\u{645}\u{628}\u{627}\u{644}\u{639}\u{627}\u{644}\u{645}";
    const samples = [_][]const u8{
        // Words, one word with nowhere to break, a command with names in it,
        // and letters turned by a mark or put after what follows them.
        "\u{5e9}\u{5dc}\u{5d5}\u{5dd} \u{5dc}\u{5db}\u{5d5}\u{5dc}\u{5dd}, \u{5d6}\u{5d5} \u{5d4}\u{5e2}\u{5e8}\u{5d4} \u{5d0}\u{5e8}\u{5d5}\u{5db}\u{5d4} \u{5e2}\u{5dc} \u{5e7}\u{5d5}\u{5d1}\u{5e5} \u{5e9}\u{5dc} \u{5d1}\u{5d3}\u{5d9}\u{5e7}\u{5d4}",
        joined ++ joined ++ joined,
        "rm -rf /made-up/\u{5e9}\u{5dc}\u{5d5}\u{5dd}/one /made-up/\u{645}\u{631}\u{62d}\u{628}\u{627} --force && echo \u{5e1}\u{5d5}\u{5e3} 123",
        "echo \u{202e}these words are turned around by a mark\u{202c} and these are not",
        "\u{200f}a mark, then a line of plain words that is longer than a few of the widths",
        "\u{5d0}\n\u{5e9}\u{5dc}\u{5d5}\u{5dd} then words after it, in the second paragraph\n\n\u{5d1}",
    };
    const styles = [_]types.TextStyle{ .{ .size = 13 }, .{ .size = 12.5, .mono = true }, .{ .size = 13, .tracking = 1.5 } };
    var wrapped: usize = 0;
    for (samples) |s| for (styles) |style| for ([_]bool{ false, true }) |bold| {
        var half: u32 = @intCast(s.len / 2);
        while (s[half] & 0xc0 == 0x80) half += 1;
        const span: [1]types.Span = .{.{ .start = half, .end = @intCast(s.len), .weight = .bold, .mono = true }};
        const spans: []const types.Span = if (bold) &span else &.{};
        var w: f32 = 90;
        while (w < 500) : (w += 13) {
            const lines = try ts.breakAtGlyphs(s, style, spans, w);
            defer ts.gpa.free(lines);
            var end: usize = 0;
            for (lines) |line| {
                errdefer std.debug.print("\"{s}\" at {d}: {any}\n", .{ s, w, line });
                try std.testing.expectEqualStrings("", std.mem.trim(u8, s[end..line.start], " \n"));
                end = line.end;
                // As a line is drawn: alone, with the letters it has.
                const words = s[line.start..line.end];
                const drawn = if (rich.styled(spans)) rich.layout(ts, words, style, spans, line.start).width else ts.layout(words, style).width;
                try std.testing.expectApproxEqAbs(drawn, line.width, 0.01);
                try std.testing.expect(drawn <= w + 0.01);
            }
            try std.testing.expectEqual(s.len, end);
            wrapped += @intFromBool(lines.len > 1);
        }
    };
    try std.testing.expect(wrapped > 500);
}

test "only a line that turns is broken by the typesetter" {
    const cf = @import("cf.zig");
    const turns = @import("text_mac_wrap.zig").turns;
    var page: u8 = 0;
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&page, nothing), .{ .width = 200, .height = 100 });
    defer t.deinit();
    const Case = struct { []const u8, bool };
    for ([_]Case{
        .{ "rm -rf /made-up/notes && echo done => 3 \u{d7} 4\t\u{2192}  ", false },
        .{ "caf\u{e9} e\u{301}\u{327} \u{ad}soft \u{200b}\u{200d}\u{200e}joined", false },
        .{ "\u{65e5}\u{672c}\u{8a9e} \u{304b}\u{3099} \u{d55c}\u{ae00}", false },
        .{ "\u{928}\u{92e}\u{938}\u{94d}\u{924}\u{947} \u{915}\u{93f} \u{e2a}\u{e27}\u{e31} \u{1019}\u{103c}\u{1014}\u{103a}", false },
        .{ "\u{1f469}\u{200d}\u{1f4bb} \u{1f1f8}\u{1f1ec} \u{1f44d}\u{1f3fd} \u{1f389} end", false },
        .{ "a \u{5e9} b", true },
        .{ "\u{645}\u{631}\u{62d}\u{628}\u{627}", true },
        .{ "a \u{202e}turned", true },
        .{ "\u{200f}ab, cd", true },
        .{ "\u{2067}ab\u{2066}\u{1f389}", true },
    }) |case| for ([_]types.TextStyle{ .{ .size = 13 }, .{ .size = 12, .mono = true } }) |style| {
        const attr = cf.attributed(case[0], t.text.font(style).ref);
        defer cf.CFRelease(attr);
        const line = cf.CTLineCreateWithAttributedString(attr).?;
        defer cf.CFRelease(line);
        errdefer std.debug.print("\"{s}\"\n", .{case[0]});
        try std.testing.expectEqual(case[1], turns(line));
    };
}
