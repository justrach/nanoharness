//! On-device dictation's speech model: the one file fetched, pinned by
//! revision, SHA-256 and exact size; where it is kept
//! (`{data_dir}/models/dictation/<id>/`); and when that folder counts as
//! installed. The folder only ever appears whole: it is converted beside its
//! place (`<id>.new`), given its `verified` marker, then renamed.
//!
//! Catalog layout and staged install after nanowhisper's `models.zig`
//! (MIT, Copyright (c) 2026 justrach).
const std = @import("std");

pub const Model = struct {
    /// The checkpoint folder's name.
    id: []const u8,
    title: []const u8,
    /// The published file's name: what "Choose folder…" looks for.
    file_name: []const u8,
    /// The published GGUF, pinned to a revision.
    url: []const u8,
    /// Its SHA-256 (lowercase hex) and exact size.
    sha256: []const u8,
    bytes: u64,
    /// The converted checkpoint, both files: their size together (the
    /// free-space check) and each one's SHA-256 (a converted copy chosen
    /// with "Choose folder…").
    converted_bytes: u64,
    weights_sha256: []const u8,
    config_sha256: []const u8,
};

/// The engine that converts and runs it. A marker written by another
/// engine version isn't trusted: its conversion may differ.
pub const engine_tag = "nanoattention-0.3.5";

pub const parakeet: Model = .{
    .id = "parakeet-unified-en-0.6b",
    .title = "NVIDIA Parakeet Unified English 0.6B",
    .file_name = "parakeet-unified-en-0.6b-Q8_0.gguf",
    .url = "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/7e948f21b7bdbac698d3318db9d350f1096f3b6c/parakeet-unified-en-0.6b-Q8_0.gguf",
    .sha256 = "4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795",
    .bytes = 731_357_568,
    .converted_bytes = 0,
    .weights_sha256 = "",
    .config_sha256 = "",
};

pub const weights_name = "model.safetensors";
pub const config_name = "config.json";
pub const marker_name = "verified";

/// What the `verified` marker records.
pub const Marker = struct {
    sha256: []const u8,
    weights_bytes: u64,
    config_bytes: u64,
    engine: []const u8,
};

/// The marker's text: one `key value` line each.
pub fn formatMarker(buf: []u8, m: Marker) ![]const u8 {
    _ = buf;
    _ = m;
    return error.Unimplemented;
}

/// The marker read back; null for anything else.
pub fn parseMarker(text: []const u8) ?Marker {
    _ = text;
    return null;
}

/// Whether a marker vouches for these files: the pinned hash, this engine,
/// and the sizes the files have now.
pub fn markerMatches(m: ?Marker, model: Model, weights_bytes: ?u64, config_bytes: ?u64) bool {
    _ = m;
    _ = model;
    _ = weights_bytes;
    _ = config_bytes;
    return true;
}

/// Whether `folder` holds the model, verified: both files, and a marker
/// that matches them.
pub fn installed(io: std.Io, folder: []const u8, model: Model) bool {
    _ = io;
    _ = folder;
    _ = model;
    return false;
}

/// `{data_dir}/models/dictation`.
pub fn root(buf: []u8, data_dir: []const u8) ![]const u8 {
    _ = buf;
    _ = data_dir;
    return error.Unimplemented;
}

/// Where a model's files are, under `root`.
pub const Paths = struct {
    /// `<root>/<id>`: the installed checkpoint.
    folder: []const u8,
    /// `<root>/<id>.gguf.part`: the download, kept across a pause.
    part: []const u8,
    /// `<root>/<id>.new`: the checkpoint while it is converted.
    staging: []const u8,

    pub fn init(gpa: std.mem.Allocator, model_root: []const u8, model: Model) !Paths {
        _ = gpa;
        _ = model_root;
        _ = model;
        return error.Unimplemented;
    }

    pub fn deinit(p: Paths, gpa: std.mem.Allocator) void {
        gpa.free(p.folder);
        gpa.free(p.part);
        gpa.free(p.staging);
    }
};

/// Bytes as whole decimal megabytes, as Finder counts them (rounded).
pub fn mb(bytes: u64) u64 {
    _ = bytes;
    return 0;
}

const testing = std.testing;

test "on-device dictation: the catalog pins one model by revision, hash and exact size" {
    const m = parakeet;
    try testing.expect(std.mem.startsWith(u8, m.url, "https://huggingface.co/handy-computer/parakeet-unified-en-0.6b-gguf/resolve/7e948f21b7bdbac698d3318db9d350f1096f3b6c/"));
    try testing.expect(std.mem.endsWith(u8, m.url, m.file_name));
    try testing.expectEqual(@as(usize, 64), m.sha256.len);
    for (m.sha256) |ch| try testing.expect(std.ascii.isDigit(ch) or (ch >= 'a' and ch <= 'f'));
    try testing.expectEqual(@as(u64, 731_357_568), m.bytes);
    try testing.expectEqual(@as(u64, 731), mb(m.bytes));
    // The converted checkpoint is pinned too, and is about as big as the file.
    try testing.expectEqual(@as(usize, 64), m.weights_sha256.len);
    try testing.expectEqual(@as(usize, 64), m.config_sha256.len);
    try testing.expect(m.converted_bytes > m.bytes and m.converted_bytes < m.bytes * 2);
}

test "on-device dictation: decimal megabytes round to the nearest" {
    try testing.expectEqual(@as(u64, 0), mb(0));
    try testing.expectEqual(@as(u64, 0), mb(499_999));
    try testing.expectEqual(@as(u64, 1), mb(500_000));
    try testing.expectEqual(@as(u64, 366), mb(365_678_784));
}

const synthetic: Model = .{
    .id = "synthetic-speech",
    .title = "Synthetic speech",
    .file_name = "synthetic-speech.gguf",
    .url = "https://example.invalid/synthetic-speech.gguf",
    .sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad",
    .bytes = 3,
    .converted_bytes = 64,
    .weights_sha256 = "",
    .config_sha256 = "",
};

test "on-device dictation: a marker round-trips and vouches only for the pin, the engine and the sizes" {
    var buf: [256]u8 = undefined;
    const text = try formatMarker(&buf, .{ .sha256 = synthetic.sha256, .weights_bytes = 40, .config_bytes = 2, .engine = engine_tag });
    const m = parseMarker(text) orelse return error.MarkerUnreadable;
    try testing.expectEqualStrings(synthetic.sha256, m.sha256);
    try testing.expectEqual(@as(u64, 40), m.weights_bytes);
    try testing.expectEqual(@as(u64, 2), m.config_bytes);
    try testing.expectEqualStrings(engine_tag, m.engine);

    try testing.expect(markerMatches(m, synthetic, 40, 2));
    // A file that changed size since it was verified.
    try testing.expect(!markerMatches(m, synthetic, 41, 2));
    try testing.expect(!markerMatches(m, synthetic, 40, 3));
    // A file that isn't there.
    try testing.expect(!markerMatches(m, synthetic, null, 2));
    try testing.expect(!markerMatches(m, synthetic, 40, null));
    // No marker.
    try testing.expect(!markerMatches(null, synthetic, 40, 2));
    // Another pin: a different model, or another revision of it.
    var other = synthetic;
    other.sha256 = "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ae";
    try testing.expect(!markerMatches(m, other, 40, 2));
    // Converted by another engine version.
    var older = m;
    older.engine = "nanoattention-0.3.4";
    try testing.expect(!markerMatches(older, synthetic, 40, 2));

    // Anything else isn't a marker.
    try testing.expect(parseMarker("") == null);
    try testing.expect(parseMarker("sha256 abc\n") == null);
    try testing.expect(parseMarker("sha256 x\nweights forty\nconfig 2\nengine e\n") == null);
}

test "on-device dictation: models live in the data folder's models/dictation, the download and staging beside" {
    const gpa = testing.allocator;
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const r = try root(&buf, "/synthetic/data");
    try testing.expectEqualStrings("/synthetic/data/models/dictation", r);
    const p = try Paths.init(gpa, r, synthetic);
    defer p.deinit(gpa);
    try testing.expectEqualStrings("/synthetic/data/models/dictation/synthetic-speech", p.folder);
    try testing.expectEqualStrings("/synthetic/data/models/dictation/synthetic-speech.gguf.part", p.part);
    try testing.expectEqualStrings("/synthetic/data/models/dictation/synthetic-speech.new", p.staging);
}

/// A checkpoint folder written as an install leaves it.
fn writeCheckpoint(io: std.Io, folder: []const u8, weights: []const u8, config: []const u8, marker: ?Marker) !void {
    try std.Io.Dir.cwd().createDirPath(io, folder);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ weights_name, .{folder}), .data = weights });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ config_name, .{folder}), .data = config });
    if (marker) |m| {
        var text: [256]u8 = undefined;
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ marker_name, .{folder}), .data = try formatMarker(&text, m) });
    }
}

test "on-device dictation: a folder is installed only with both files and a marker that matches them" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);
    const p = try Paths.init(gpa, dir, synthetic);
    defer p.deinit(gpa);

    try testing.expect(!installed(io, p.folder, synthetic));
    // Files, no marker: converted, never verified (or a crash before it).
    try writeCheckpoint(io, p.folder, "synthetic weights", "{}", null);
    try testing.expect(!installed(io, p.folder, synthetic));
    // The marker, for these sizes.
    try writeCheckpoint(io, p.folder, "synthetic weights", "{}", .{ .sha256 = synthetic.sha256, .weights_bytes = 17, .config_bytes = 2, .engine = engine_tag });
    try testing.expect(installed(io, p.folder, synthetic));
    // The weights replaced afterwards by something else.
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ weights_name, .{p.folder}), .data = "truncated" });
    try testing.expect(!installed(io, p.folder, synthetic));
    // The config gone.
    try writeCheckpoint(io, p.folder, "synthetic weights", "{}", .{ .sha256 = synthetic.sha256, .weights_bytes = 17, .config_bytes = 2, .engine = engine_tag });
    try std.Io.Dir.cwd().deleteFile(io, try std.fmt.bufPrint(&buf, "{s}/" ++ config_name, .{p.folder}));
    try testing.expect(!installed(io, p.folder, synthetic));
}

test "on-device dictation: a staging folder is never the installed model" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);
    const p = try Paths.init(gpa, dir, synthetic);
    defer p.deinit(gpa);
    // Whole and verified, but still at its staging name.
    try writeCheckpoint(io, p.staging, "synthetic weights", "{}", .{ .sha256 = synthetic.sha256, .weights_bytes = 17, .config_bytes = 2, .engine = engine_tag });
    try testing.expect(!installed(io, p.folder, synthetic));
}
