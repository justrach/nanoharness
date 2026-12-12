const std = @import("std");
const testing = std.testing;

pub fn find(text: []const u8, query: []const u8, from: usize, backwards: bool) ?usize {
    if (query.len == 0 or query.len > text.len) return null;
    const cursor = @min(from, text.len);
    // A wrapped match can straddle the cursor. Include the overlap on each side.
    const overlap = query.len - 1;
    if (backwards) {
        if (std.mem.findLast(u8, text[0..cursor], query)) |pos| return pos;
        const start = cursor -| overlap;
        return start + (std.mem.findLast(u8, text[start..], query) orelse return null);
    }
    if (std.mem.findPos(u8, text, cursor, query)) |pos| return pos;
    return std.mem.find(u8, text[0..@min(text.len, cursor +| overlap)], query);
}

pub fn replaceAll(gpa: std.mem.Allocator, text: []const u8, query: []const u8, replacement: []const u8, limit: usize) ![]u8 {
    if (query.len == 0) return error.EmptyQuery;
    const matches = std.mem.count(u8, text, query);
    const retained = text.len - matches * query.len;
    // Check the remaining budget before multiplying, even for a maximal limit.
    if (retained > limit or (matches != 0 and replacement.len > (limit - retained) / matches))
        return error.TooLarge;
    if (matches == 0) return gpa.dupe(u8, text);

    const output = try gpa.alloc(u8, retained + matches * replacement.len);
    var rest = text;
    var dest = output;
    while (std.mem.find(u8, rest, query)) |pos| {
        @memcpy(dest[0..pos], rest[0..pos]);
        @memcpy(dest[pos..][0..replacement.len], replacement);
        dest = dest[pos + replacement.len ..];
        rest = rest[pos + query.len ..];
    }
    @memcpy(dest, rest);
    return output;
}

pub fn lineOffset(text: []const u8, line: usize) ?usize {
    if (line == 0) return null;
    var offset: usize = 0;
    for (1..line) |_| {
        offset = (std.mem.findScalarPos(u8, text, offset, '\n') orelse return null) + 1;
    }
    return offset;
}

test "editor find forward includes start and wraps" {
    const text = "ab ab ab";
    try testing.expectEqual(@as(?usize, 3), find(text, "ab", 3, false));
    try testing.expectEqual(@as(?usize, 3), find(text, "ab", 1, false));
    try testing.expectEqual(@as(?usize, 0), find(text, "ab", text.len, false));
}

test "editor find backward requires a complete match and wraps" {
    const text = "ab ab ab";
    try testing.expectEqual(@as(?usize, 3), find(text, "ab", 5, true));
    try testing.expectEqual(@as(?usize, 0), find(text, "ab", 4, true));
    try testing.expectEqual(@as(?usize, 6), find(text, "ab", 0, true));
}

test "editor find is literal and byte indexed" {
    const text = "éX.\n猫";
    for ([_]bool{ false, true }) |backwards| {
        const from = if (backwards) text.len else 0;
        try testing.expectEqual(@as(?usize, 3), find(text, ".", from, backwards));
        try testing.expectEqual(@as(?usize, 4), find(text, "\n猫", from, backwards));
        try testing.expectEqual(null, find(text, "x", from, backwards));
        try testing.expectEqual(null, find(text, "", from, backwards));
        try testing.expectEqual(null, find("", "x", 0, backwards));
    }
}

fn expectReplacement(text: []const u8, query: []const u8, replacement: []const u8, expected: []const u8) !void {
    const result = try replaceAll(testing.allocator, text, query, replacement, expected.len);
    defer testing.allocator.free(result);
    try testing.expectEqualStrings(expected, result);
}

test "editor find replaces original matches once" {
    try expectReplacement("aaaaa", "aa", "X", "XXa");
    try expectReplacement("é..X.", ".", "$.", "é$.$.X$.");
}

test "editor find owns unchanged output" {
    var text = "abc".*;
    const result = try replaceAll(testing.allocator, &text, "A", "x", text.len);
    try testing.expect(result.ptr != text[0..].ptr);
    defer testing.allocator.free(result);
    try testing.expectEqualStrings("abc", result);
    result[0] = 'z';
    try testing.expectEqualStrings("abc", &text);
}

test "editor find limits output not input" {
    try expectReplacement("x猫x", "x", "", "猫");
    try expectReplacement("xxx", "x", "", "");
    try expectReplacement("xx", "x", "é", "éé");
}

test "editor find rejects empty replacement query" {
    try testing.expectError(error.EmptyQuery, replaceAll(testing.allocator, "abc", "", "x", 16));
}

test "editor find rejects oversized output" {
    try testing.expectError(error.TooLarge, replaceAll(testing.allocator, "xx", "x", "é", 3));
    try testing.expectError(error.TooLarge, replaceAll(testing.allocator, "xy", "x", "zz", 2));
    try testing.expectError(error.TooLarge, replaceAll(testing.allocator, "abc", "z", "", 2));
}

test "editor find maps physical lines to byte offsets" {
    const text = "é\r\n\n猫\n";
    for ([_]?usize{ null, 0, 4, 5, 9, null }, 0..) |expected, line| {
        try testing.expectEqual(expected, lineOffset(text, line));
    }
    try testing.expectEqual(@as(?usize, 0), lineOffset("", 1));
    try testing.expectEqual(null, lineOffset("", 2));
    try testing.expectEqual(null, lineOffset("abc", 2));
}
