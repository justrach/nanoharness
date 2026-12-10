//! On-device dictation's speech model: the one file fetched, pinned by
//! revision, SHA-256 and exact size; where it is kept
//! (`{data_dir}/models/dictation/<id>/`); and when that folder counts as
//! installed. The folder only ever appears whole: it is converted beside its
//! place (`<id>.new`), given its `verified` marker, then renamed.
//!
//! Catalog layout and staged install after nanowhisper's `models.zig`
//! (MIT, Copyright (c) 2026 justrach).
const std = @import("std");

pub const Format = enum {
    gguf,
    prebuilt,
};

pub const Model = struct {
    /// The checkpoint folder's name.
    id: []const u8,
    title: []const u8,
    /// The published file's name: what "Choose folder…" looks for.
    file_name: []const u8,
    /// The published GGUF (or weights), pinned to a revision.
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
    /// How the download is fetched and installed: `.gguf` converts locally,
    /// `.prebuilt` downloads quantized `model.safetensors`, `config.json`,
    /// and Apache-2.0 `LICENSE` / `NOTICE` directly.
    format: Format = .gguf,
    config_url: []const u8 = "",
    config_bytes: u64 = 0,
    license_url: []const u8 = "",
    license_sha256: []const u8 = "",
    license_bytes: u64 = 0,
    notice_url: []const u8 = "",
    notice_sha256: []const u8 = "",
    notice_bytes: u64 = 0,
    engine_tag_override: ?[]const u8 = null,

    pub fn engineTag(m: Model) []const u8 {
        return m.engine_tag_override orelse engine_tag;
    }
};

/// The engine that converts and runs Parakeet. A marker written by another
/// engine version isn't trusted: its conversion may differ.
pub const engine_tag = "nanoattention-0.3.5";
/// Marker engine tag for self-hosted quantized Cohere Transcribe 2.0 Nano.
pub const cohere_engine_tag = "nanoattention-cohere-1";
/// Marker engine tag for self-hosted quantized Cohere Transcribe 2.0 (2B).
pub const cohere_2b_engine_tag = "nanoattention-cohere-2";

pub const parakeet: Model = .{
    .id = "parakeet-unified-en-0.6b",
    .title = "NVIDIA Parakeet Unified English 0.6B",
    .file_name = "parakeet-unified-en-0.6b-Q8_0.gguf",
    .url = "https://codegraff.com/parakeet/files/weights/parakeet-unified-en-0.6b-Q8_0.gguf",
    .sha256 = "4b50b6dd862bf6e346929aaf4f5eaacec003bfa3f56462d6c874b41ef2f38795",
    .bytes = 731_357_568,
    // nanoattention 0.3.5's conversion of that file, measured: weights
    // 765,267,748 bytes, config 11,226.
    .converted_bytes = 765_278_974,
    .weights_sha256 = "6f27fc942a6a642d3035a49e71bd7f67194e2e15b19d7168774613462ca5364e",
    .config_sha256 = "7b9382903ec937f814ca056c65f7829b6d82ed27f6c27bea47792788a69180c0",
};

pub const cohere: Model = .{
    .id = "cohere-transcribe-2.0-nano",
    .title = "Cohere Transcribe 2.0 Nano (14 languages)",
    .file_name = "model.safetensors",
    .url = "https://codegraff.com/cohere-transcribe/files/weights/model.safetensors",
    .sha256 = "32f9d8a6f586f5972cc31357ef2125c3f9e48d97b935bd5c834154883da48c62",
    .bytes = 472_493_568,
    .converted_bytes = 472_661_154,
    .weights_sha256 = "32f9d8a6f586f5972cc31357ef2125c3f9e48d97b935bd5c834154883da48c62",
    .config_sha256 = "f81b6980ce488b6c4be9ffa61f0bb815e4a4bf57cc218a83d9a5b4a822bcda45",
    .format = .prebuilt,
    .config_url = "https://codegraff.com/cohere-transcribe/files/weights/config.json",
    .config_bytes = 154_797,
    .license_url = "https://codegraff.com/cohere-transcribe/files/weights/LICENSE",
    .license_sha256 = "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
    .license_bytes = 11_358,
    .notice_url = "https://codegraff.com/cohere-transcribe/files/weights/NOTICE",
    .notice_sha256 = "cea9330f0bb9d8b550c26f4824740c8a18f7064d3cd7ffb558781ad4cdeff269",
    .notice_bytes = 698,
    .engine_tag_override = cohere_engine_tag,
};

pub const cohere_2b: Model = .{
    .id = "cohere-transcribe-2.0",
    .title = "Cohere Transcribe 2.0 (2B, 14 languages)",
    .file_name = "model.safetensors",
    .url = "https://codegraff.com/cohere-transcribe/files/weights-2b/model.safetensors",
    .sha256 = "a63681352815930f00908af476b94e99c1813e0f9067be6f131626bc30c364f9",
    .bytes = 2_398_041_920,
    .converted_bytes = 2_398_209_519,
    .weights_sha256 = "a63681352815930f00908af476b94e99c1813e0f9067be6f131626bc30c364f9",
    .config_sha256 = "c8f2a71ecacd588349db0a4fa97bb012e2a63b09d3943cff812ecbe26b8eb8ca",
    .format = .prebuilt,
    .config_url = "https://codegraff.com/cohere-transcribe/files/weights-2b/config.json",
    .config_bytes = 154_794,
    .license_url = "https://codegraff.com/cohere-transcribe/files/weights-2b/LICENSE",
    .license_sha256 = "cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30",
    .license_bytes = 11_358,
    .notice_url = "https://codegraff.com/cohere-transcribe/files/weights-2b/NOTICE",
    .notice_sha256 = "32686ea3adf7d81bc05fdc4c92e6f6aa8bd7e2ec711faf74de2775ea08149e84",
    .notice_bytes = 692,
    .engine_tag_override = cohere_2b_engine_tag,
};

pub fn forId(id: []const u8) ?Model {
    if (std.mem.eql(u8, id, parakeet.id)) return parakeet;
    if (std.mem.eql(u8, id, cohere.id)) return cohere;
    if (std.mem.eql(u8, id, cohere_2b.id)) return cohere_2b;
    return null;
}

pub const weights_name = "model.safetensors";
pub const config_name = "config.json";
pub const license_name = "LICENSE";
pub const notice_name = "NOTICE";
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
    return std.fmt.bufPrint(buf, "sha256 {s}\nweights {d}\nconfig {d}\nengine {s}\n", .{ m.sha256, m.weights_bytes, m.config_bytes, m.engine });
}

/// The marker read back; null for anything else. Its strings point into `text`.
pub fn parseMarker(text: []const u8) ?Marker {
    var sha: ?[]const u8 = null;
    var weights: ?u64 = null;
    var config: ?u64 = null;
    var engine: ?[]const u8 = null;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |raw| {
        const line = std.mem.trim(u8, raw, " \r\t");
        if (line.len == 0) continue;
        const space = std.mem.indexOfScalar(u8, line, ' ') orelse return null;
        const key = line[0..space];
        const value = std.mem.trim(u8, line[space + 1 ..], " ");
        if (std.mem.eql(u8, key, "sha256")) {
            sha = value;
        } else if (std.mem.eql(u8, key, "weights")) {
            weights = std.fmt.parseInt(u64, value, 10) catch return null;
        } else if (std.mem.eql(u8, key, "config")) {
            config = std.fmt.parseInt(u64, value, 10) catch return null;
        } else if (std.mem.eql(u8, key, "engine")) {
            engine = value;
        } else return null;
    }
    return .{
        .sha256 = sha orelse return null,
        .weights_bytes = weights orelse return null,
        .config_bytes = config orelse return null,
        .engine = engine orelse return null,
    };
}

/// Whether a marker vouches for these files: the pinned hash, this engine,
/// and the sizes the files have now.
pub fn markerMatches(m: ?Marker, model: Model, weights_bytes: ?u64, config_bytes: ?u64) bool {
    const marker = m orelse return false;
    const w = weights_bytes orelse return false;
    const c = config_bytes orelse return false;
    return std.mem.eql(u8, marker.sha256, model.sha256) and
        std.mem.eql(u8, marker.engine, model.engineTag()) and
        marker.weights_bytes == w and marker.config_bytes == c;
}

/// Whether `folder` holds the model, verified: both files, and a marker
/// that matches them.
pub fn installed(io: std.Io, folder: []const u8, model: Model) bool {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const marker_path = std.fmt.bufPrint(&path, "{s}/" ++ marker_name, .{folder}) catch return false;
    var text: [512]u8 = undefined;
    const marker = readSmall(io, marker_path, &text) orelse return false;
    return markerMatches(parseMarker(marker), model, fileSize(io, folder, weights_name), fileSize(io, folder, config_name));
}

/// A regular file's size, `folder/name`; null when it isn't one.
pub fn fileSize(io: std.Io, folder: []const u8, name: []const u8) ?u64 {
    var path: [std.fs.max_path_bytes]u8 = undefined;
    const p = std.fmt.bufPrint(&path, "{s}/{s}", .{ folder, name }) catch return null;
    const st = std.Io.Dir.cwd().statFile(io, p, .{}) catch return null;
    if (st.kind != .file) return null;
    return st.size;
}

fn readSmall(io: std.Io, path: []const u8, buf: []u8) ?[]const u8 {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer file.close(io);
    var reader = file.readerStreaming(io, &.{});
    const n = reader.interface.readSliceShort(buf) catch return null;
    return buf[0..n];
}

/// `{data_dir}/models/dictation`.
pub fn root(buf: []u8, data_dir: []const u8) ![]const u8 {
    const dir = if (data_dir.len > 1) std.mem.trimEnd(u8, data_dir, "/") else data_dir;
    return std.fmt.bufPrint(buf, "{s}/models/dictation", .{dir});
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
        const folder = try std.fmt.allocPrint(gpa, "{s}/{s}", .{ model_root, model.id });
        errdefer gpa.free(folder);
        const suffix = switch (model.format) {
            .gguf => ".gguf.part",
            .prebuilt => ".safetensors.part",
        };
        const part = try std.fmt.allocPrint(gpa, "{s}{s}", .{ folder, suffix });
        errdefer gpa.free(part);
        return .{ .folder = folder, .part = part, .staging = try std.fmt.allocPrint(gpa, "{s}.new", .{folder}) };
    }

    pub fn deinit(p: Paths, gpa: std.mem.Allocator) void {
        gpa.free(p.folder);
        gpa.free(p.part);
        gpa.free(p.staging);
    }
};

/// Bytes as whole decimal megabytes, as Finder counts them (rounded).
pub fn mb(bytes: u64) u64 {
    return (bytes + 500_000) / 1_000_000;
}

const testing = std.testing;

test "on-device dictation: the catalog pins one model by revision, hash and exact size" {
    const m = parakeet;
    try testing.expectEqualStrings("https://codegraff.com/parakeet/files/weights/parakeet-unified-en-0.6b-Q8_0.gguf", m.url);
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

test "on-device dictation: a marker with a line it doesn't know isn't a marker; spacing and line ends don't matter" {
    const sha = synthetic.sha256;
    var buf: [512]u8 = undefined;
    // Every key it needs, and one more.
    const extra = try std.fmt.bufPrint(&buf, "sha256 {s}\nweights 17\nconfig 2\nengine " ++ engine_tag ++ "\nsigned yes\n", .{sha});
    try testing.expect(parseMarker(extra) == null);
    // Extra spaces, tabs, CRLF and blank lines around the same four keys.
    const loose = try std.fmt.bufPrint(&buf, "\r\n  sha256   {s}  \r\n\tweights 17\r\n\nconfig 2\r\nengine " ++ engine_tag ++ "\t\r\n", .{sha});
    const m = parseMarker(loose) orelse return error.MarkerUnreadable;
    try testing.expect(markerMatches(m, synthetic, 17, 2));
}

test "on-device dictation: weights that are a folder never count as installed" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);
    const p = try Paths.init(gpa, dir, synthetic);
    defer p.deinit(gpa);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const weights = try std.fmt.bufPrint(&buf, "{s}/" ++ weights_name, .{p.folder});
    try std.Io.Dir.cwd().createDirPath(io, weights);
    const st = try std.Io.Dir.cwd().statFile(io, weights, .{});
    var cbuf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&cbuf, "{s}/" ++ config_name, .{p.folder}), .data = "{}" });
    // A marker whose weights size is the folder's own.
    var text: [256]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&cbuf, "{s}/" ++ marker_name, .{p.folder}), .data = try formatMarker(&text, .{ .sha256 = synthetic.sha256, .weights_bytes = st.size, .config_bytes = 2, .engine = engine_tag }) });
    try testing.expect(!installed(io, p.folder, synthetic));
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

test "on-device dictation: Cohere catalog pins prebuilt Q8_0 weights, config and Apache-2.0 files" {
    const gpa = testing.allocator;
    const io = testing.io;
    const m = cohere;
    try testing.expectEqualStrings("cohere-transcribe-2.0-nano", m.id);
    try testing.expectEqual(Format.prebuilt, m.format);
    try testing.expectEqualStrings(cohere_engine_tag, m.engineTag());
    try testing.expectEqual(@as(u64, 472_493_568), m.bytes);
    try testing.expectEqual(@as(u64, 472), mb(m.bytes));
    try testing.expectEqual(@as(u64, 472_661_154), m.converted_bytes);
    try testing.expectEqual(@as(u64, 473), mb(m.converted_bytes));
    for ([_][]const u8{ m.sha256, m.weights_sha256, m.config_sha256, m.license_sha256, m.notice_sha256 }) |sha| {
        try testing.expectEqual(@as(usize, 64), sha.len);
        for (sha) |ch| try testing.expect(std.ascii.isDigit(ch) or (ch >= 'a' and ch <= 'f'));
    }
    try testing.expect(forId(m.id) != null);
    try testing.expect(forId(parakeet.id) != null);
    try testing.expect(forId("unknown-model") == null);

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(io, ".", gpa);
    defer gpa.free(dir);
    const p = try Paths.init(gpa, dir, m);
    defer p.deinit(gpa);
    try testing.expect(std.mem.endsWith(u8, p.part, "/cohere-transcribe-2.0-nano.safetensors.part"));

    // Parakeet's engine_tag must not validate Cohere's prebuilt checkpoint.
    try writeCheckpoint(io, p.folder, "cohere weights", "{}", .{ .sha256 = m.sha256, .weights_bytes = 14, .config_bytes = 2, .engine = engine_tag });
    try testing.expect(!installed(io, p.folder, m));
    try writeCheckpoint(io, p.folder, "cohere weights", "{}", .{ .sha256 = m.sha256, .weights_bytes = 14, .config_bytes = 2, .engine = cohere_engine_tag });
    try testing.expect(installed(io, p.folder, m));

    const m2 = cohere_2b;
    try testing.expectEqualStrings("cohere-transcribe-2.0", m2.id);
    try testing.expectEqual(Format.prebuilt, m2.format);
    try testing.expectEqualStrings(cohere_2b_engine_tag, m2.engineTag());
    try testing.expectEqual(@as(u64, 2_398_041_920), m2.bytes);
    try testing.expectEqual(@as(u64, 2_398_209_519), m2.converted_bytes);
    for ([_][]const u8{ m2.sha256, m2.weights_sha256, m2.config_sha256, m2.license_sha256, m2.notice_sha256 }) |sha| {
        try testing.expectEqual(@as(usize, 64), sha.len);
        for (sha) |ch| try testing.expect(std.ascii.isDigit(ch) or (ch >= 'a' and ch <= 'f'));
    }
    try testing.expect(forId(m2.id) != null);
}
