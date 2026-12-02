//! Fetching on-device dictation's speech model, only when the person asks:
//! curl over HTTPS on a thread of its own, into `<id>.gguf.part`, resumed
//! with a byte range after a pause; then the staged install (hash, convert
//! into `<id>.new`, marker, rename, delete the download). A part is kept on
//! cancel or failure and deleted only when its hash is wrong or on Remove.
//!
//! Download and staged install after nanowhisper's `models.zig` (MIT,
//! Copyright (c) 2026 justrach).
const std = @import("std");
const builtin = @import("builtin");
const models = @import("dictation_models.zig");
const privacy = @import("privacy.zig");
const Allocator = std.mem.Allocator;

pub const Phase = enum(u8) {
    idle,
    downloading,
    /// Hashing the download (or a chosen copy).
    checking,
    /// Converting it into the staging folder.
    installing,
    installed,
    /// Stopped part way, by Cancel or a failure; the part is kept.
    paused,
    /// The download's hash was wrong; it was deleted.
    failed_check,
    /// The server has no file at the pinned address.
    not_found,
    /// Checked, but the conversion failed.
    failed_install,
    /// The copy in a chosen folder isn't the pinned model.
    wrong_copy,
};

/// Why a download or an import didn't start.
pub const Refusal = union(enum) {
    /// DO_NOT_TRACK or HARNESS_OFFLINE: the message to show.
    off: []const u8,
    no_space: Space,
    /// One is already running.
    busy,
    /// "Choose folder…": the folder holds no copy of the model.
    missing,
};

pub const Space = struct { need: u64, free: u64 };

/// What to do with a part already on disk, by its size.
pub const Resume = enum {
    /// Nothing there: from the start.
    fresh,
    /// Part of it: ask for the rest.
    resume_at,
    /// All of it: only the check is left.
    verify,
    /// More than the file: not this download; delete it and start again.
    discard,
};

pub fn resumeFor(part: ?u64, total: u64) Resume {
    _ = part;
    _ = total;
    return .fresh;
}

/// How much is here, 0 to 1.
pub fn progress(part: u64, total: u64) f32 {
    _ = part;
    _ = total;
    return 0;
}

/// The disk the rest of the download and the converted copy need.
pub fn spaceNeeded(model: models.Model, part: u64) u64 {
    _ = model;
    _ = part;
    return 0;
}

pub fn downloadingText(buf: []u8, part: u64, total: u64) []const u8 {
    _ = buf;
    _ = part;
    _ = total;
    return "";
}

pub fn pausedText(buf: []u8, part: u64, total: u64) []const u8 {
    _ = buf;
    _ = part;
    _ = total;
    return "";
}

pub fn noSpaceText(buf: []u8, space: Space) []const u8 {
    _ = buf;
    _ = space;
    return "";
}

pub const failed_check_text = "The download failed its check and was deleted.";
pub const not_found_text = "The speech model isn't at its download address any more (HTTP 404). A newer Harness points to a current copy.";
pub const wrong_copy_text = "The speech model in that folder isn't the expected version. Choose a folder with an unchanged copy, or download it.";
pub const missing_text = "That folder has no copy of the speech model. Choose a folder with parakeet-unified-en-0.6b-Q8_0.gguf, or a converted copy of it.";

/// curl's arguments for a fetch into `part`, from `offset` when resuming.
/// HTTPS only, redirects included; a connect timeout and a stall timeout.
/// `out` must hold at least 32 entries.
pub fn curlArgv(out: [][]const u8, offset_buf: []u8, url: []const u8, part: []const u8, offset: u64) [][]const u8 {
    _ = out;
    _ = offset_buf;
    _ = url;
    _ = part;
    _ = offset;
    return &.{};
}

/// What follows one curl run.
pub const Next = enum { verify, restart, paused, not_found };

/// After curl exits with `exit` (`null`: killed), having reported `http`,
/// for a fetch from `offset`; `restarted` once a fetch already started over.
pub fn after(exit: ?u8, http: u16, offset: u64, restarted: bool, canceled: bool) Next {
    _ = exit;
    _ = http;
    _ = offset;
    _ = restarted;
    _ = canceled;
    return .verify;
}

pub const Converter = *const fn (gpa: Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void;
pub const FreeSpace = *const fn (io: std.Io, path: []const u8) ?u64;

/// Called from the download's thread when its phase changed.
pub const Notify = struct {
    ctx: *anyopaque,
    func: *const fn (ctx: *anyopaque) void,
};

pub const Download = struct {
    gpa: Allocator,
    io: std.Io,
    model: models.Model,
    root: []u8,
    paths: models.Paths,
    /// The model's address; tests point it at a loopback server.
    url: []const u8,
    env: privacy.Env = .{},
    convert: Converter = realConvert,
    free_space: FreeSpace = diskFree,
    notify: ?Notify = null,
    phase: std.atomic.Value(Phase) = .init(.idle),
    pid: std.atomic.Value(i32) = .init(0),
    canceled: std.atomic.Value(bool) = .init(false),
    thread: ?std.Thread = null,
    /// A failed conversion's error, for the card.
    failure: [96]u8 = undefined,
    failure_len: usize = 0,

    /// `model_root` is `{data_dir}/models/dictation`.
    pub fn init(gpa: Allocator, io: std.Io, model_root: []const u8, model: models.Model) !Download {
        const r = try gpa.dupe(u8, model_root);
        errdefer gpa.free(r);
        return .{ .gpa = gpa, .io = io, .model = model, .root = r, .paths = try models.Paths.init(gpa, r, model), .url = model.url };
    }

    pub fn deinit(d: *Download) void {
        d.cancel();
        d.join();
        d.paths.deinit(d.gpa);
        d.gpa.free(d.root);
    }

    /// Starts (or resumes) the download; null when it started.
    pub fn start(d: *Download) ?Refusal {
        _ = d;
        return .busy;
    }

    /// Installs the copy in `folder` (the published file, or a converted
    /// copy) through the same check; null when it started.
    pub fn importFrom(d: *Download, folder: []const u8) ?Refusal {
        _ = d;
        _ = folder;
        return .busy;
    }

    /// Stops the download; what came is kept for a resume.
    pub fn cancel(d: *Download) void {
        _ = d;
    }

    /// Waits for the thread to end.
    pub fn join(d: *Download) void {
        if (d.thread) |t| t.join();
        d.thread = null;
    }

    /// Deletes the download, the staging folder and the model.
    pub fn remove(d: *Download) void {
        _ = d;
    }

    pub fn partBytes(d: *const Download) u64 {
        _ = d;
        return 0;
    }

    pub fn installed(d: *const Download) bool {
        return models.installed(d.io, d.paths.folder, d.model);
    }

    pub fn failureText(d: *const Download) []const u8 {
        return d.failure[0..d.failure_len];
    }
};

fn realConvert(gpa: Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void {
    return @import("parakeet").convert(gpa, io, gguf_path, out_dir);
}

/// Free bytes on the disk holding `path` (its nearest existing parent).
pub fn diskFree(io: std.Io, path: []const u8) ?u64 {
    _ = io;
    _ = path;
    return null;
}

/// The SHA-256 of a file, lowercase hex, or null when it can't be read.
pub fn fileSha256(io: std.Io, path: []const u8, out: *[64]u8) ?[]const u8 {
    _ = io;
    _ = path;
    _ = out;
    return null;
}

// Tests: synthetic bytes with their own pin, served from loopback.

const testing = std.testing;
const Io = std.Io;

test "on-device dictation: a part on disk is resumed, checked, or discarded by its size" {
    try testing.expectEqual(Resume.fresh, resumeFor(null, 1000));
    try testing.expectEqual(Resume.fresh, resumeFor(0, 1000));
    try testing.expectEqual(Resume.resume_at, resumeFor(1, 1000));
    try testing.expectEqual(Resume.resume_at, resumeFor(999, 1000));
    try testing.expectEqual(Resume.verify, resumeFor(1000, 1000));
    try testing.expectEqual(Resume.discard, resumeFor(1001, 1000));
}

test "on-device dictation: progress is the part's size over the pinned size" {
    try testing.expectEqual(@as(f32, 0), progress(0, 1000));
    try testing.expectEqual(@as(f32, 0.5), progress(500, 1000));
    try testing.expectEqual(@as(f32, 1), progress(1000, 1000));
    try testing.expectEqual(@as(f32, 1), progress(1500, 1000));
    try testing.expectEqual(@as(f32, 0), progress(10, 0));
}

test "on-device dictation: the space needed is the rest of the download and the converted copy" {
    var m = models.parakeet;
    m.bytes = 1000;
    m.converted_bytes = 1100;
    try testing.expectEqual(@as(u64, 2100), spaceNeeded(m, 0));
    try testing.expectEqual(@as(u64, 1600), spaceNeeded(m, 500));
    try testing.expectEqual(@as(u64, 1100), spaceNeeded(m, 1000));
    // A part bigger than the file is discarded: all of it is needed again.
    try testing.expectEqual(@as(u64, 2100), spaceNeeded(m, 5000));
}

test "on-device dictation: the card's words for a download say where it is" {
    var buf: [160]u8 = undefined;
    try testing.expectEqualStrings("Downloading speech model… 366 of 731 MB", downloadingText(&buf, 365_678_784, 731_357_568));
    try testing.expectEqualStrings("Download paused at 366 of 731 MB.", pausedText(&buf, 365_678_784, 731_357_568));
    try testing.expectEqualStrings("Not enough free space: the speech model needs 1508 MB and 120 MB is free.", noSpaceText(&buf, .{ .need = 1_508_000_000, .free = 120_000_000 }));
}

test "on-device dictation: curl fetches over HTTPS only, with timeouts, resuming at the part's size" {
    var out: [32][]const u8 = undefined;
    var off: [24]u8 = undefined;
    const fresh = curlArgv(&out, &off, "https://example.invalid/m.gguf", "/synthetic/m.gguf.part", 0);
    if (fresh.len < 2) return error.NoArguments;
    try testing.expectEqualStrings("/usr/bin/curl", fresh[0]);
    try testing.expectEqualStrings("https://example.invalid/m.gguf", fresh[fresh.len - 1]);
    try expectPair(fresh, "--proto", "=https");
    try expectPair(fresh, "--proto-redir", "=https");
    try expectPair(fresh, "--connect-timeout", "20");
    try expectPair(fresh, "--speed-limit", "1024");
    try expectPair(fresh, "--speed-time", "30");
    try expectPair(fresh, "--output", "/synthetic/m.gguf.part");
    try expectPair(fresh, "--write-out", "%{http_code}");
    try testing.expect(has(fresh, "--fail"));
    try testing.expect(has(fresh, "--location"));
    try testing.expect(!has(fresh, "--continue-at"));
    var out2: [32][]const u8 = undefined;
    const resumed = curlArgv(&out2, &off, "https://example.invalid/m.gguf", "/synthetic/m.gguf.part", 4096);
    try expectPair(resumed, "--continue-at", "4096");
}

fn has(argv: []const []const u8, flag: []const u8) bool {
    for (argv) |a| if (std.mem.eql(u8, a, flag)) return true;
    return false;
}

fn expectPair(argv: []const []const u8, flag: []const u8, value: []const u8) !void {
    for (argv, 0..) |a, i| if (std.mem.eql(u8, a, flag)) {
        if (i + 1 < argv.len and std.mem.eql(u8, argv[i + 1], value)) return;
    };
    std.debug.print("missing {s} {s}\n", .{ flag, value });
    return error.MissingArgument;
}

test "on-device dictation: after curl, a pause keeps the part and an ignored range starts over once" {
    try testing.expectEqual(Next.verify, after(0, 200, 0, false, false));
    try testing.expectEqual(Next.verify, after(0, 206, 4096, false, false));
    // The connection dropped, timed out or stalled.
    try testing.expectEqual(Next.paused, after(18, 200, 0, false, false));
    try testing.expectEqual(Next.paused, after(28, 0, 0, false, false));
    try testing.expectEqual(Next.paused, after(7, 0, 0, false, false));
    // Cancelled: curl killed.
    try testing.expectEqual(Next.paused, after(null, 0, 4096, false, true));
    try testing.expectEqual(Next.paused, after(0, 206, 4096, false, true));
    // Gone from the server.
    try testing.expectEqual(Next.not_found, after(22, 404, 0, false, false));
    try testing.expectEqual(Next.not_found, after(22, 410, 4096, false, false));
    // Any other HTTP failure is worth a resume later.
    try testing.expectEqual(Next.paused, after(22, 503, 4096, false, false));
    // A range asked for and ignored: from zero, once.
    try testing.expectEqual(Next.restart, after(33, 200, 4096, false, false));
    try testing.expectEqual(Next.restart, after(0, 200, 4096, false, false));
    try testing.expectEqual(Next.paused, after(33, 200, 4096, true, false));
}

/// A loopback server for one test: a reply per request, in order; what it
/// was asked recorded.
const FakeServer = struct {
    const Reply = union(enum) {
        /// 206 from the asked range, or 200 with all of it.
        ranged,
        /// 200 with all of it, whatever was asked.
        ignore_range,
        /// Headers for all of it, then the connection closes after n bytes.
        drop_after: usize,
        not_found,
        /// Headers and n bytes, then nothing until `release`.
        hold_after: usize,
    };

    server: Io.net.Server,
    port: u16 = 0,
    body: []const u8,
    replies: []const Reply,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    exited: Io.Event = .unset,
    released: Io.Event = .unset,
    /// Each request's Range header ("" for none).
    ranges: [8][48]u8 = undefined,
    range_len: [8]usize = @splat(0),
    requests: std.atomic.Value(usize) = .init(0),

    fn start(body: []const u8, replies: []const Reply) !*FakeServer {
        const s = try testing.allocator.create(FakeServer);
        errdefer testing.allocator.destroy(s);
        const addr = try Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        s.* = .{ .server = try addr.listen(testing.io, .{ .reuse_address = true }), .body = body, .replies = replies };
        s.port = s.server.socket.address.getPort();
        s.thread = try std.Thread.spawn(.{}, run, .{s});
        return s;
    }

    fn url(s: *const FakeServer, buf: []u8) []const u8 {
        return std.fmt.bufPrint(buf, "http://127.0.0.1:{d}/synthetic.gguf", .{s.port}) catch unreachable;
    }

    fn range(s: *const FakeServer, i: usize) []const u8 {
        return s.ranges[i][0..s.range_len[i]];
    }

    fn run(s: *FakeServer) void {
        defer s.exited.set(testing.io);
        while (!s.stop.load(.acquire)) {
            var stream = s.server.accept(testing.io) catch return;
            defer stream.close(testing.io);
            if (s.stop.load(.acquire)) return;
            s.serveOne(&stream) catch {};
        }
    }

    fn serveOne(s: *FakeServer, stream: *Io.net.Stream) !void {
        var rbuf: [8192]u8 = undefined;
        var wbuf: [8192]u8 = undefined;
        var rd = Io.net.Stream.Reader.init(stream.*, testing.io, &rbuf);
        var wr = Io.net.Stream.Writer.init(stream.*, testing.io, &wbuf);
        const r = &rd.interface;
        _ = try r.takeDelimiterInclusive('\n');
        const n = s.requests.load(.acquire);
        var from: ?usize = null;
        while (true) {
            const line = std.mem.trim(u8, try r.takeDelimiterInclusive('\n'), "\r\n");
            if (line.len == 0) break;
            if (std.ascii.startsWithIgnoreCase(line, "range:")) {
                const v = std.mem.trim(u8, line["range:".len..], " ");
                if (n < s.ranges.len) {
                    const len = @min(v.len, s.ranges[n].len);
                    @memcpy(s.ranges[n][0..len], v[0..len]);
                    s.range_len[n] = len;
                }
                if (std.mem.startsWith(u8, v, "bytes=")) {
                    const dash = std.mem.indexOfScalar(u8, v, '-') orelse v.len;
                    from = std.fmt.parseInt(usize, v["bytes=".len..dash], 10) catch null;
                }
            }
        }
        _ = s.requests.fetchAdd(1, .acq_rel);
        const reply: Reply = if (n < s.replies.len) s.replies[n] else .not_found;
        const w = &wr.interface;
        switch (reply) {
            .not_found => try w.print("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{}),
            .ranged => if (from) |f| {
                const at = @min(f, s.body.len);
                try w.print("HTTP/1.1 206 Partial Content\r\nContent-Range: bytes {d}-{d}/{d}\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{ at, s.body.len - 1, s.body.len, s.body.len - at });
                try w.writeAll(s.body[at..]);
            } else {
                try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{s.body.len});
                try w.writeAll(s.body);
            },
            .ignore_range => {
                try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{s.body.len});
                try w.writeAll(s.body);
            },
            .drop_after => |k| {
                try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{s.body.len});
                try w.writeAll(s.body[0..@min(k, s.body.len)]);
            },
            .hold_after => |k| {
                try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{s.body.len});
                try w.writeAll(s.body[0..@min(k, s.body.len)]);
                try w.flush();
                s.released.waitUncancelable(testing.io);
                return;
            },
        }
        try w.flush();
    }

    fn shutdown(s: *FakeServer) void {
        s.released.set(testing.io);
        s.stop.store(true, .release);
        if (s.thread) |t| @import("test_server_stop.zig").stopAcceptLoop(testing.io, s.port, &s.exited, t);
        s.server.deinit(testing.io);
        testing.allocator.destroy(s);
    }
};

/// 256 KiB of made-up bytes and their pin.
const Synthetic = struct {
    bytes: []u8,
    model: models.Model,
    sha: [64]u8,

    fn make() !Synthetic {
        const bytes = try testing.allocator.alloc(u8, 256 * 1024);
        var x: u32 = 0x9e3779b9;
        for (bytes) |*b| {
            x ^= x << 13;
            x ^= x >> 17;
            x ^= x << 5;
            b.* = @truncate(x);
        }
        var s: Synthetic = .{ .bytes = bytes, .model = undefined, .sha = undefined };
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        s.sha = std.fmt.bytesToHex(digest, .lower);
        return s;
    }

    fn pin(s: *const Synthetic) models.Model {
        return .{
            .id = "synthetic-speech",
            .title = "Synthetic speech",
            .file_name = "synthetic-speech.gguf",
            .url = "https://example.invalid/synthetic-speech.gguf",
            .sha256 = &s.sha,
            .bytes = s.bytes.len,
            .converted_bytes = s.bytes.len + 64,
            .weights_sha256 = &s.sha,
            .config_sha256 = &fake_config_sha,
        };
    }

    fn deinit(s: *Synthetic) void {
        testing.allocator.free(s.bytes);
    }
};

const fake_config = "{\"synthetic\":true}";
/// SHA-256 of `fake_config`.
const fake_config_sha = "a8198524f58e72b56283ab71ebddada22840f108b46ef7165bb3fca9919c5558".*;

var fake_converts: std.atomic.Value(u32) = .init(0);

/// A conversion that copies the download as the weights and writes a small config.
fn fakeConvert(gpa: Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void {
    _ = fake_converts.fetchAdd(1, .acq_rel);
    const data = try std.Io.Dir.cwd().readFileAlloc(io, gguf_path, gpa, .limited(1 << 24));
    defer gpa.free(data);
    try std.Io.Dir.cwd().createDirPath(io, out_dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ models.weights_name, .{out_dir}), .data = data });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ models.config_name, .{out_dir}), .data = fake_config });
}

fn failingConvert(_: Allocator, _: std.Io, _: []const u8, _: []const u8) anyerror!void {
    return error.SyntheticConvertFailure;
}

fn plentyOfSpace(_: std.Io, _: []const u8) ?u64 {
    return 1 << 40;
}

fn littleSpace(_: std.Io, _: []const u8) ?u64 {
    return 1000;
}

/// A download into a temporary folder, pointed at `server`.
const Harness = struct {
    tmp: testing.TmpDir,
    dir: []u8,
    d: Download,
    url_buf: [64]u8 = undefined,

    fn init(h: *Harness, model: models.Model, server: ?*const FakeServer) !void {
        h.tmp = testing.tmpDir(.{});
        h.dir = try h.tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
        h.d = try Download.init(testing.allocator, testing.io, h.dir, model);
        h.d.convert = fakeConvert;
        h.d.free_space = plentyOfSpace;
        if (server) |s| h.d.url = s.url(&h.url_buf);
    }

    fn deinit(h: *Harness) void {
        h.d.deinit();
        testing.allocator.free(h.dir);
        h.tmp.cleanup();
    }

    fn exists(h: *const Harness, path: []const u8) bool {
        _ = h;
        std.Io.Dir.cwd().access(testing.io, path, .{}) catch return false;
        return true;
    }

    fn size(h: *const Harness, path: []const u8) u64 {
        _ = h;
        const st = std.Io.Dir.cwd().statFile(testing.io, path, .{}) catch return 0;
        return st.size;
    }
};

test "on-device dictation: a download is fetched, checked, converted and installed whole" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();

    try testing.expect(!h.d.installed());
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
    // The download is gone once converted; no staging folder is left.
    try testing.expect(!h.exists(h.d.paths.part));
    try testing.expect(!h.exists(h.d.paths.staging));
    try testing.expectEqual(@as(u64, syn.bytes.len), h.size(try std.fmt.bufPrint(&h.url_buf, "{s}/" ++ models.weights_name, .{h.d.paths.folder})));
    try testing.expectEqualStrings("", server.range(0));
}

test "on-device dictation: a download cut off mid-stream is kept and resumed from its size" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{ .{ .drop_after = 100_000 }, .ranged });
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.paused, h.d.phase.load(.acquire));
    try testing.expectEqual(@as(u64, 100_000), h.d.partBytes());
    try testing.expect(!h.d.installed());

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
    try testing.expectEqualStrings("bytes=100000-", server.range(1));
}

test "on-device dictation: a server that ignores the range is fetched again from zero, once" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{ .ignore_range, .ignore_range });
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    // Half of it from an earlier session.
    try std.Io.Dir.cwd().createDirPath(testing.io, h.dir);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = h.d.paths.part, .data = syn.bytes[0 .. syn.bytes.len / 2] });

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expectEqual(@as(usize, 2), server.requests.load(.acquire));
    try testing.expect(std.mem.startsWith(u8, server.range(0), "bytes=131072-"));
    try testing.expectEqualStrings("", server.range(1));
}

test "on-device dictation: wrong bytes fail the check and are deleted, nothing installed" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const wrong = try testing.allocator.dupe(u8, syn.bytes);
    defer testing.allocator.free(wrong);
    wrong[1234] ^= 0xff;
    const server = try FakeServer.start(wrong, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    const converts = fake_converts.load(.acquire);

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.failed_check, h.d.phase.load(.acquire));
    try testing.expect(!h.exists(h.d.paths.part));
    try testing.expect(!h.exists(h.d.paths.folder));
    try testing.expect(!h.exists(h.d.paths.staging));
    try testing.expectEqual(converts, fake_converts.load(.acquire));
}

test "on-device dictation: a model gone from its address says so and installs nothing" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.not_found});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.not_found, h.d.phase.load(.acquire));
    try testing.expect(!h.d.installed());
    try testing.expect(!h.exists(h.d.paths.folder));
}

test "on-device dictation: the killswitch refuses the download before anything is asked" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    for ([_]privacy.Env{ .fromGet("1", null), .fromGet(null, "1"), .fromGet("true", "yes") }, [_][]const u8{
        "Speech model downloads are off because DO_NOT_TRACK is on.",
        "Speech model downloads are off because HARNESS_OFFLINE is on.",
        "Speech model downloads are off because HARNESS_OFFLINE is on.",
    }) |env, want| {
        var h: Harness = undefined;
        try h.init(syn.pin(), server);
        defer h.deinit();
        h.d.env = env;
        const refusal = h.d.start() orelse return error.NotRefused;
        try testing.expectEqualStrings(want, refusal.off);
        try testing.expectEqual(Phase.idle, h.d.phase.load(.acquire));
        try testing.expect(!h.exists(h.d.paths.part));
    }
    try testing.expectEqual(@as(usize, 0), server.requests.load(.acquire));
}

test "on-device dictation: too little free space refuses with what is needed and what is free" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    h.d.free_space = littleSpace;
    const refusal = h.d.start() orelse return error.NotRefused;
    try testing.expectEqual(spaceNeeded(h.d.model, 0), refusal.no_space.need);
    try testing.expectEqual(@as(u64, 1000), refusal.no_space.free);
    try testing.expectEqual(@as(usize, 0), server.requests.load(.acquire));
    try testing.expect(!h.exists(h.d.paths.part));
}

test "on-device dictation: cancel stops curl and keeps what came" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{ .{ .hold_after = 65_536 }, .ranged });
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    // Until the first bytes are on disk (bounded: curl writes as they come).
    var spins: usize = 0;
    while (h.d.partBytes() == 0 and spins < 5_000_000) : (spins += 1) std.Thread.yield() catch {};
    try testing.expect(h.d.partBytes() > 0);
    try testing.expectEqual(Phase.downloading, h.d.phase.load(.acquire));
    try testing.expectEqual(@as(?Refusal, .busy), h.d.start());
    h.d.cancel();
    h.d.join();
    try testing.expectEqual(Phase.paused, h.d.phase.load(.acquire));
    try testing.expect(h.d.partBytes() > 0);
    try testing.expectEqual(@as(i32, 0), h.d.pid.load(.acquire));
    try testing.expect(!h.d.installed());
}

test "on-device dictation: remove deletes the download, the staging folder and the model" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    var h: Harness = undefined;
    try h.init(syn.pin(), null);
    defer h.deinit();
    try std.Io.Dir.cwd().createDirPath(testing.io, h.d.paths.folder);
    try std.Io.Dir.cwd().createDirPath(testing.io, h.d.paths.staging);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = h.d.paths.part, .data = "partial" });
    h.d.remove();
    try testing.expect(!h.exists(h.d.paths.part));
    try testing.expect(!h.exists(h.d.paths.folder));
    try testing.expect(!h.exists(h.d.paths.staging));
    try testing.expectEqual(Phase.idle, h.d.phase.load(.acquire));
}

test "on-device dictation: a stale staging folder and an oversized part don't survive an install" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    try std.Io.Dir.cwd().createDirPath(testing.io, h.d.paths.staging);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&h.url_buf, "{s}/stale", .{h.d.paths.staging}), .data = "left by a crash" });
    const big = try testing.allocator.alloc(u8, syn.bytes.len + 10);
    defer testing.allocator.free(big);
    @memset(big, 7);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = h.d.paths.part, .data = big });
    h.d.url = server.url(&h.url_buf);

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expectEqualStrings("", server.range(0));
    try testing.expect(!h.exists(h.d.paths.staging));
}

test "on-device dictation: a failed conversion keeps the checked download and installs nothing" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    h.d.convert = failingConvert;
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.failed_install, h.d.phase.load(.acquire));
    try testing.expectEqualStrings("SyntheticConvertFailure", h.d.failureText());
    try testing.expect(!h.exists(h.d.paths.folder));
    try testing.expect(!h.exists(h.d.paths.staging));
    try testing.expectEqual(@as(u64, syn.bytes.len), h.d.partBytes());
}

test "on-device dictation: Choose folder installs the published file through the same check and leaves it" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    var h: Harness = undefined;
    try h.init(syn.pin(), null);
    defer h.deinit();
    var own = testing.tmpDir(.{});
    defer own.cleanup();
    const folder = try own.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const file = try std.fmt.bufPrint(&buf, "{s}/synthetic-speech.gguf", .{folder});

    // An empty folder: refused at once.
    try testing.expectEqual(@as(?Refusal, .missing), h.d.importFrom(folder));
    // Another copy under the right name: checked, refused, and left alone.
    const wrong = try testing.allocator.dupe(u8, syn.bytes);
    defer testing.allocator.free(wrong);
    wrong[0] ^= 1;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = wrong });
    try testing.expectEqual(@as(?Refusal, null), h.d.importFrom(folder));
    h.d.join();
    try testing.expectEqual(Phase.wrong_copy, h.d.phase.load(.acquire));
    try testing.expect(h.exists(file));
    try testing.expect(!h.d.installed());
    // The pinned file.
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = syn.bytes });
    try testing.expectEqual(@as(?Refusal, null), h.d.importFrom(folder));
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
    try testing.expect(h.exists(file));
    try testing.expect(!h.exists(h.d.paths.part));
}

test "on-device dictation: Choose folder takes a converted copy whose files match their pins" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    var h: Harness = undefined;
    try h.init(syn.pin(), null);
    defer h.deinit();
    var own = testing.tmpDir(.{});
    defer own.cleanup();
    const folder = try own.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    try fakeConvert(testing.allocator, testing.io, "/dev/null", folder);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/" ++ models.weights_name, .{folder}), .data = syn.bytes });
    const converts = fake_converts.load(.acquire);

    try testing.expectEqual(@as(?Refusal, null), h.d.importFrom(folder));
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
    // Copied as it is, not converted again.
    try testing.expectEqual(converts, fake_converts.load(.acquire));
}

test "on-device dictation: a file's SHA-256 is read in full" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const file = try std.fmt.bufPrint(&buf, "{s}/abc", .{dir});
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = "abc" });
    var out: [64]u8 = undefined;
    try testing.expectEqualStrings("ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", fileSha256(testing.io, file, &out) orelse return error.Unread);
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = file, .data = fake_config });
    try testing.expectEqualStrings(&fake_config_sha, fileSha256(testing.io, file, &out) orelse return error.Unread);
    try testing.expect(fileSha256(testing.io, "/nonexistent/synthetic", &out) == null);
}

test "on-device dictation: free space is read for a folder that doesn't exist yet" {
    if (comptime builtin.os.tag != .macos) return error.SkipZigTest;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    const missing = try std.fmt.bufPrint(&buf, "{s}/models/dictation", .{dir});
    const free = diskFree(testing.io, missing) orelse return error.NoFreeSpace;
    try testing.expect(free > 0);
}
