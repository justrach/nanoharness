//! A browser tool reports its own activity, independently of the app's
//! WebKit pane. Match an entire leading paragraph, never inline prose.
const std = @import("std");

pub const Caption = struct { label: []const u8, rest: []const u8 };

pub fn leading(text: []const u8) ?Caption {
    const input = std.mem.trimStart(u8, text, "\r\n");
    if (!std.mem.startsWith(u8, input, "::browser-complete")) return null;
    const end = std.mem.indexOfScalar(u8, input, '\n') orelse input.len;
    const next = if (end < input.len) input[end + 1 ..] else "";
    const blank = std.mem.trimStart(u8, next, " \t\r");
    if (blank.len != 0 and blank[0] != '\n') return null;
    return .{ .label = title(input[0..end]) orelse return null, .rest = std.mem.trimStart(u8, blank, "\r\n") };
}

pub fn title(text: []const u8) ?[]const u8 {
    const prefix = "::browser-complete{title=\"";
    const suffix = "\"}";
    const line = std.mem.trim(u8, text, " \r\n\t");
    if (!std.mem.startsWith(u8, line, prefix) or !std.mem.endsWith(u8, line, suffix) or
        line.len <= prefix.len + suffix.len) return null;
    const label = std.mem.trim(u8, line[prefix.len .. line.len - suffix.len], " ");
    if (label.len == 0 or std.mem.indexOfAny(u8, label, "\"\n\r") != null) return null;
    return label;
}
