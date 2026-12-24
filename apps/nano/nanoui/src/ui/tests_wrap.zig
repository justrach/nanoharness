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
