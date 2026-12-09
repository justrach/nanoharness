//! harness-nano's runner for apps/parity/vectors/attachment-refs.json (#436):
//! how a prompt lists its pictures and other files, which the phone runs in
//! ParityTests.swift. The file is read from the repository at test time,
//! never copied.
const std = @import("std");
const json = std.json;
const testing = std.testing;
const refs = @import("attachment_refs.zig");
const dir = @import("parity_options").vectors_dir;

fn load(arena: std.mem.Allocator) !json.Value {
    const path = try std.fs.path.join(arena, &.{ dir, "attachment-refs.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, arena, .limited(1 << 20));
    return json.parseFromSliceLeaky(json.Value, arena, text, .{});
}

fn strings(arena: std.mem.Allocator, v: json.Value) ![]const []const u8 {
    const out = try arena.alloc([]const u8, v.array.items.len);
    for (v.array.items, out) |item, *s| s.* = item.string;
    return out;
}

fn caseName(case: json.Value) []const u8 {
    return case.object.get("name").?.string;
}

test "attachment-refs.json: headers and picture extensions" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const v = try load(ar.allocator());
    try testing.expectEqualStrings(v.object.get("imageHeader").?.string, refs.marker);
    try testing.expectEqualStrings(v.object.get("fileHeader").?.string, refs.file_marker);
    const legacy = v.object.get("legacyImageHeaders").?.array.items;
    try testing.expectEqual(@as(usize, 1), legacy.len);
    try testing.expectEqualStrings(legacy[0].string, refs.legacy_marker);
    const extensions = v.object.get("imageExtensions").?.array.items;
    try testing.expectEqual(extensions.len, refs.image_extensions.len);
    for (extensions, refs.image_extensions) |want, got| try testing.expectEqualStrings(want.string, got);
}

test "attachment-refs.json: write, and read back what was written" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const arena = ar.allocator();
    const v = try load(arena);
    for (v.object.get("write").?.array.items) |case| {
        errdefer std.debug.print("case: {s}\n", .{caseName(case)});
        const o = case.object;
        const body = o.get("body").?.string;
        const images = try strings(arena, o.get("images").?);
        const files = try strings(arena, o.get("files").?);
        var out: std.Io.Writer.Allocating = .init(arena);
        try refs.write(&out.writer, body, images, files);
        try testing.expectEqualStrings(o.get("expect").?.string, out.written());
        const back = try refs.parse(arena, out.written());
        try testing.expectEqualStrings(body, back.text);
        try testing.expectEqual(files.len + images.len, back.paths.len);
        for (back.paths, back.kinds, 0..) |path, kind, i| {
            const is_file = i < files.len;
            try testing.expectEqualStrings(if (is_file) files[i] else images[i - files.len], path);
            try testing.expectEqual(if (is_file) refs.Kind.file else refs.Kind.image, kind);
        }
    }
}

test "attachment-refs.json: parse" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const arena = ar.allocator();
    const v = try load(arena);
    for (v.object.get("parse").?.array.items) |case| {
        errdefer std.debug.print("case: {s}\n", .{caseName(case)});
        const expect = case.object.get("expect").?.object;
        const got = try refs.parse(arena, case.object.get("text").?.string);
        try testing.expectEqualStrings(expect.get("text").?.string, got.text);
        const want = expect.get("refs").?.array.items;
        try testing.expectEqual(want.len, got.paths.len);
        try testing.expectEqual(want.len, got.kinds.len);
        for (want, got.paths, got.kinds) |w, path, kind| {
            try testing.expectEqualStrings(w.object.get("path").?.string, path);
            try testing.expectEqualStrings(w.object.get("kind").?.string, @tagName(kind));
        }
    }
}
