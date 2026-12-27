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
    const have = part orelse return .fresh;
    if (have == 0) return .fresh;
    if (have < total) return .resume_at;
    if (have == total) return .verify;
    return .discard;
}

/// How much is here, 0 to 1.
pub fn progress(part: u64, total: u64) f32 {
    if (total == 0) return 0;
    return @floatCast(@min(1.0, @as(f64, @floatFromInt(part)) / @as(f64, @floatFromInt(total))));
}

/// The disk the rest of the download and the converted copy need. A part
/// bigger than the file is discarded, so all of it is needed again.
pub fn spaceNeeded(model: models.Model, part: u64) u64 {
    const kept = if (part > model.bytes) 0 else part;
    return model.bytes - kept + model.converted_bytes;
}

pub fn downloadingText(buf: []u8, part: u64, total: u64) []const u8 {
    return std.fmt.bufPrint(buf, "Downloading speech model… {d} of {d} MB", .{ models.mb(part), models.mb(total) }) catch "Downloading speech model…";
}

pub fn pausedText(buf: []u8, part: u64, total: u64) []const u8 {
    return std.fmt.bufPrint(buf, "Download paused at {d} of {d} MB.", .{ models.mb(part), models.mb(total) }) catch "Download paused.";
}

pub fn noSpaceText(buf: []u8, space: Space) []const u8 {
    return std.fmt.bufPrint(buf, "Not enough free space: the speech model needs {d} MB and {d} MB is free.", .{ models.mb(space.need), models.mb(space.free) }) catch "Not enough free space for the speech model.";
}

pub const failed_check_text = "The download failed its check and was deleted.";
pub const not_found_text = "The speech model isn't at its download address any more (HTTP 404). A newer CodeGraff points to a current copy.";
pub const wrong_copy_text = "The speech model in that folder isn't the expected version. Choose a folder with an unchanged copy, or download it.";

pub fn missingText(model: models.Model) []const u8 {
    return switch (model.format) {
        .prebuilt => "Choose a folder containing both " ++ models.weights_name ++ " and " ++ models.config_name ++ " for the selected Cohere model.",
        .gguf => "Choose a folder containing " ++ models.parakeet.file_name ++ " or a converted copy of it.",
    };
}

/// curl's arguments for a fetch into `part`, from `offset` when resuming.
/// HTTPS only, redirects included; a connect timeout and a stall timeout.
/// `out` must hold at least 32 entries.
pub fn curlArgv(out: [][]const u8, offset_buf: []u8, url: []const u8, part: []const u8, offset: u64) [][]const u8 {
    const fixed = [_][]const u8{
        "/usr/bin/curl",
        "--fail",
        "--silent",
        "--location",
        "--user-agent",
        "Harness/1.0",
        "--proto",
        "=https",
        "--proto-redir",
        "=https",
        "--tlsv1.2",
        "--connect-timeout",
        "20",
        // Under 1 KB/s for 30 s is a stall: stop, keep the part.
        "--speed-limit",
        "1024",
        "--speed-time",
        "30",
        "--write-out",
        "%{http_code}",
        "--output",
        part,
    };
    var n: usize = 0;
    for (fixed) |arg| {
        out[n] = arg;
        n += 1;
    }
    if (offset > 0) {
        out[n] = "--continue-at";
        out[n + 1] = std.fmt.bufPrint(offset_buf, "{d}", .{offset}) catch "0";
        n += 2;
    }
    out[n] = url;
    return out[0 .. n + 1];
}

/// What follows one curl run.
pub const Next = enum { verify, restart, paused, not_found };

/// After curl exits with `exit` (`null`: killed), having reported `http`,
/// for a fetch from `offset`; `restarted` once a fetch already started over.
pub fn after(exit: ?u8, http: u16, offset: u64, restarted: bool, canceled: bool) Next {
    if (canceled) return .paused;
    if (http == 404 or http == 410) return .not_found;
    // A range asked for and answered with the whole file (curl's 33,
    // "server doesn't seem to support byte ranges", or a 200 it took).
    const code = exit orelse return .paused;
    const range_ignored = offset > 0 and (code == 33 or http == 200);
    if (range_ignored) return if (restarted) .paused else .restart;
    if (code == 0) return .verify;
    return .paused;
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
    /// The model's addresses; tests point them at a loopback server.
    url: []const u8,
    config_url: []const u8,
    license_url: []const u8,
    notice_url: []const u8,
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
        return .{
            .gpa = gpa,
            .io = io,
            .model = model,
            .root = r,
            .paths = try models.Paths.init(gpa, r, model),
            .url = model.url,
            .config_url = model.config_url,
            .license_url = model.license_url,
            .notice_url = model.notice_url,
        };
    }

    pub fn deinit(d: *Download) void {
        d.cancel();
        d.join();
        d.paths.deinit(d.gpa);
        d.gpa.free(d.root);
    }

    /// Starts (or resumes) the download; null when it started.
    pub fn start(d: *Download) ?Refusal {
        // A user-started product download, but still a call out: off
        // under either killswitch, with the reason.
        if (@import("privacy.zig").modelDownloadsOff(d.env)) |why| return .{ .off = why };
        if (d.running()) return .busy;
        const need = spaceNeeded(d.model, d.partBytes());
        if (d.free_space(d.io, d.root)) |free| if (free < need) return .{ .no_space = .{ .need = need, .free = free } };
        return d.spawn(.download, "");
    }

    /// Installs the copy in `folder` (the published file, or a converted
    /// copy) through the same check; null when it started. The person's
    /// own files are only read.
    pub fn importFrom(d: *Download, folder: []const u8) ?Refusal {
        if (d.running()) return .busy;
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const gguf = std.fmt.bufPrint(&buf, "{s}/{s}", .{ folder, d.model.file_name }) catch return .missing;
        const has_gguf = d.model.format == .gguf and isFile(d.io, gguf);
        const has_converted = models.fileSize(d.io, folder, models.weights_name) != null and models.fileSize(d.io, folder, models.config_name) != null;
        if (!has_gguf and !has_converted) return .missing;
        if (d.free_space(d.io, d.root)) |free| if (free < d.model.converted_bytes) return .{ .no_space = .{ .need = d.model.converted_bytes, .free = free } };
        return d.spawn(if (has_gguf) .import_gguf else .import_converted, folder);
    }

    /// Stops the download; what came is kept for a resume.
    pub fn cancel(d: *Download) void {
        if (!d.running()) return;
        d.canceled.store(true, .release);
        const pid = d.pid.load(.acquire);
        if (pid > 0) terminate(pid);
    }

    /// Waits for the thread to end.
    pub fn join(d: *Download) void {
        if (d.thread) |t| t.join();
        d.thread = null;
    }

    /// Deletes the download, the staging folder and the model.
    pub fn remove(d: *Download) void {
        d.cancel();
        d.join();
        const cwd = std.Io.Dir.cwd();
        // A file, or whatever else took its name.
        cwd.deleteTree(d.io, d.paths.part) catch {};
        cwd.deleteTree(d.io, d.paths.staging) catch {};
        cwd.deleteTree(d.io, d.paths.folder) catch {};
        d.failure_len = 0;
        d.phase.store(.idle, .release);
    }

    pub fn partBytes(d: *const Download) u64 {
        const st = std.Io.Dir.cwd().statFile(d.io, d.paths.part, .{}) catch return 0;
        return st.size;
    }

    pub fn installed(d: *const Download) bool {
        return models.installed(d.io, d.paths.folder, d.model);
    }

    pub fn failureText(d: *const Download) []const u8 {
        return d.failure[0..d.failure_len];
    }

    /// Downloading, checking or converting: one at a time.
    pub fn running(d: *const Download) bool {
        return switch (d.phase.load(.acquire)) {
            .downloading, .checking, .installing => true,
            else => false,
        };
    }

    const Job = enum { download, import_gguf, import_converted };

    fn spawn(d: *Download, job: Job, folder: []const u8) ?Refusal {
        // The last run's thread has set its phase; let it go.
        d.join();
        d.canceled.store(false, .release);
        d.failure_len = 0;
        const copy = d.gpa.dupe(u8, folder) catch return .busy;
        d.phase.store(if (job == .download) .downloading else .checking, .release);
        d.thread = std.Thread.spawn(.{}, work, .{ d, job, copy }) catch {
            d.gpa.free(copy);
            d.phase.store(.paused, .release);
            return .busy;
        };
        return null;
    }

    fn work(d: *Download, job: Job, folder: []u8) void {
        defer d.gpa.free(folder);
        const end: Phase = switch (job) {
            .download => d.fetch(),
            .import_gguf => d.importGguf(folder),
            .import_converted => d.importConverted(folder),
        } catch |err| blk: {
            d.setFailure(@errorName(err));
            break :blk if (job == .download) .paused else .failed_install;
        };
        d.pid.store(0, .release);
        d.phase.store(end, .release);
        d.tell();
    }

    fn tell(d: *Download) void {
        if (d.notify) |n| n.func(n.ctx);
    }

    fn enter(d: *Download, phase: Phase) void {
        d.phase.store(phase, .release);
        d.tell();
    }

    fn setFailure(d: *Download, text: []const u8) void {
        const n = @min(text.len, d.failure.len);
        @memcpy(d.failure[0..n], text[0..n]);
        d.failure_len = n;
    }

    /// Fetch, check, convert: the model folder appears only whole.
    fn fetch(d: *Download) !Phase {
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(d.io, d.root);
        // Something other than a file where the download goes (a folder a
        // restore or a sync tool left): curl could never write it.
        if (exists(d.io, d.paths.part) and !isFile(d.io, d.paths.part)) try cwd.deleteTree(d.io, d.paths.part);
        var restarted = false;
        while (true) {
            const have = d.partBytes();
            const offset: u64 = switch (resumeFor(if (isFile(d.io, d.paths.part)) have else null, d.model.bytes)) {
                .verify => break,
                .discard => {
                    try cwd.deleteFile(d.io, d.paths.part);
                    continue;
                },
                .fresh => 0,
                .resume_at => have,
            };
            if (d.canceled.load(.acquire)) return .paused;
            const ran = try d.curl(offset);
            switch (after(ran.exit, ran.http, offset, restarted, d.canceled.load(.acquire))) {
                .verify => {
                    // Whole, or curl was told less than the pinned size.
                    if (d.partBytes() < d.model.bytes) return .paused;
                    break;
                },
                .restart => {
                    restarted = true;
                    cwd.deleteFile(d.io, d.paths.part) catch {};
                },
                .paused => return .paused,
                .not_found => return .not_found,
            }
        }
        d.enter(.checking);
        if (d.partBytes() != d.model.bytes or !sameSha(d.io, d.paths.part, d.model.sha256)) {
            cwd.deleteFile(d.io, d.paths.part) catch {};
            return .failed_check;
        }
        d.enter(.installing);
        switch (d.model.format) {
            .gguf => {
                d.install(d.paths.part) catch |err| {
                    d.setFailure(@errorName(err));
                    return .failed_install;
                };
                cwd.deleteFile(d.io, d.paths.part) catch {};
                return .installed;
            },
            .prebuilt => {
                const outcome = d.installPrebuilt();
                if (outcome != .installed) return outcome;
                cwd.deleteFile(d.io, d.paths.part) catch {};
                return .installed;
            },
        }
    }

    /// The published file from the person's folder: checked, converted.
    fn importGguf(d: *Download, folder: []const u8) !Phase {
        var buf: [std.fs.max_path_bytes]u8 = undefined;
        const gguf = try std.fmt.bufPrint(&buf, "{s}/{s}", .{ folder, d.model.file_name });
        const st = try std.Io.Dir.cwd().statFile(d.io, gguf, .{});
        if (st.size != d.model.bytes or !sameSha(d.io, gguf, d.model.sha256)) return .wrong_copy;
        d.enter(.installing);
        try std.Io.Dir.cwd().createDirPath(d.io, d.root);
        d.install(gguf) catch |err| {
            d.setFailure(@errorName(err));
            return .failed_install;
        };
        std.Io.Dir.cwd().deleteFile(d.io, d.paths.part) catch {};
        return .installed;
    }

    /// A converted copy from the person's folder: both files checked
    /// against their pins, then copied.
    fn importConverted(d: *Download, folder: []const u8) !Phase {
        var wbuf: [std.fs.max_path_bytes]u8 = undefined;
        var cbuf: [std.fs.max_path_bytes]u8 = undefined;
        const weights = try std.fmt.bufPrint(&wbuf, "{s}/" ++ models.weights_name, .{folder});
        const config = try std.fmt.bufPrint(&cbuf, "{s}/" ++ models.config_name, .{folder});
        if (!sameSha(d.io, weights, d.model.weights_sha256) or !sameSha(d.io, config, d.model.config_sha256)) return .wrong_copy;
        d.enter(.installing);
        const cwd = std.Io.Dir.cwd();
        try cwd.createDirPath(d.io, d.root);
        cwd.deleteTree(d.io, d.paths.staging) catch {};
        errdefer cwd.deleteTree(d.io, d.paths.staging) catch {};
        try cwd.createDirPath(d.io, d.paths.staging);
        var out: [std.fs.max_path_bytes]u8 = undefined;
        try std.Io.Dir.copyFile(cwd, weights, cwd, try std.fmt.bufPrint(&out, "{s}/" ++ models.weights_name, .{d.paths.staging}), d.io, .{});
        try std.Io.Dir.copyFile(cwd, config, cwd, try std.fmt.bufPrint(&out, "{s}/" ++ models.config_name, .{d.paths.staging}), d.io, .{});
        d.copyOptionalFile(cwd, folder, models.license_name);
        d.copyOptionalFile(cwd, folder, models.notice_name);
        try d.seal();
        std.Io.Dir.cwd().deleteFile(d.io, d.paths.part) catch {};
        return .installed;
    }

    fn copyOptionalFile(d: *Download, cwd: std.Io.Dir, folder: []const u8, name: []const u8) void {
        var src_buf: [std.fs.max_path_bytes]u8 = undefined;
        var dst_buf: [std.fs.max_path_bytes]u8 = undefined;
        const src = std.fmt.bufPrint(&src_buf, "{s}/{s}", .{ folder, name }) catch return;
        if (!isFile(d.io, src)) return;
        const dst = std.fmt.bufPrint(&dst_buf, "{s}/{s}", .{ d.paths.staging, name }) catch return;
        std.Io.Dir.copyFile(cwd, src, cwd, dst, d.io, .{}) catch {};
    }

    fn installPrebuilt(d: *Download) Phase {
        const cwd = std.Io.Dir.cwd();
        cwd.deleteTree(d.io, d.paths.staging) catch {};
        cwd.createDirPath(d.io, d.paths.staging) catch |err| {
            d.setFailure(@errorName(err));
            return .failed_install;
        };
        var keep_staging = false;
        defer if (!keep_staging) cwd.deleteTree(d.io, d.paths.staging) catch {};

        if (d.config_url.len == 0) {
            d.setFailure("MissingConfigUrl");
            return .failed_install;
        }
        if (d.fetchAuxFile(d.config_url, models.config_name, d.model.config_bytes, d.model.config_sha256)) |phase| return phase;
        if (d.license_url.len > 0) {
            if (d.fetchAuxFile(d.license_url, models.license_name, d.model.license_bytes, d.model.license_sha256)) |phase| return phase;
        }
        if (d.notice_url.len > 0) {
            if (d.fetchAuxFile(d.notice_url, models.notice_name, d.model.notice_bytes, d.model.notice_sha256)) |phase| return phase;
        }

        var wbuf: [std.fs.max_path_bytes]u8 = undefined;
        const dest_weights = std.fmt.bufPrint(&wbuf, "{s}/" ++ models.weights_name, .{d.paths.staging}) catch |err| {
            d.setFailure(@errorName(err));
            return .failed_install;
        };
        std.Io.Dir.renameAbsolute(d.paths.part, dest_weights, d.io) catch {
            std.Io.Dir.copyFile(cwd, d.paths.part, cwd, dest_weights, d.io, .{}) catch |err| {
                d.setFailure(@errorName(err));
                return .failed_install;
            };
        };

        d.seal() catch |err| {
            d.setFailure(@errorName(err));
            return .failed_install;
        };
        keep_staging = true;
        return .installed;
    }

    fn fetchAuxFile(d: *Download, url: []const u8, dest_name: []const u8, expected_bytes: u64, expected_sha: []const u8) ?Phase {
        if (d.canceled.load(.acquire)) return .paused;
        var path_buf: [std.fs.max_path_bytes]u8 = undefined;
        const dest = std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ d.paths.staging, dest_name }) catch |err| {
            d.setFailure(@errorName(err));
            return .failed_install;
        };
        const ran = d.curlUrl(url, dest, 0) catch |err| {
            d.setFailure(@errorName(err));
            return .paused;
        };
        switch (after(ran.exit, ran.http, 0, false, d.canceled.load(.acquire))) {
            .verify => {},
            .paused, .restart => return .paused,
            .not_found => return .not_found,
        }
        if (expected_bytes > 0) {
            const actual = models.fileSize(d.io, d.paths.staging, dest_name) orelse {
                d.setFailure("DownloadedFileMissing");
                return .failed_check;
            };
            if (actual != expected_bytes) {
                d.setFailure("UnexpectedFileSize");
                return .failed_check;
            }
        }
        if (expected_sha.len > 0 and !sameSha(d.io, dest, expected_sha)) {
            d.setFailure("ChecksumMismatch");
            return .failed_check;
        }
        return null;
    }

    /// Converts `gguf` into the staging folder and puts it in place.
    fn install(d: *Download, gguf: []const u8) !void {
        const cwd = std.Io.Dir.cwd();
        cwd.deleteTree(d.io, d.paths.staging) catch {};
        errdefer cwd.deleteTree(d.io, d.paths.staging) catch {};
        try d.convert(d.gpa, d.io, gguf, d.paths.staging);
        try d.seal();
    }

    /// The staging folder's marker, then the rename: the one step that
    /// makes the model appear, whole.
    fn seal(d: *Download) !void {
        const weights = models.fileSize(d.io, d.paths.staging, models.weights_name) orelse return error.ConvertedWeightsMissing;
        const config = models.fileSize(d.io, d.paths.staging, models.config_name) orelse return error.ConvertedConfigMissing;
        var text: [256]u8 = undefined;
        var path: [std.fs.max_path_bytes]u8 = undefined;
        const cwd = std.Io.Dir.cwd();
        try cwd.writeFile(d.io, .{
            .sub_path = try std.fmt.bufPrint(&path, "{s}/" ++ models.marker_name, .{d.paths.staging}),
            .data = try models.formatMarker(&text, .{ .sha256 = d.model.sha256, .weights_bytes = weights, .config_bytes = config, .engine = d.model.engineTag() }),
        });
        cwd.deleteTree(d.io, d.paths.folder) catch {};
        try std.Io.Dir.renameAbsolute(d.paths.staging, d.paths.folder, d.io);
    }

    const Ran = struct { exit: ?u8, http: u16 };

    fn curl(d: *Download, offset: u64) !Ran {
        return d.curlUrl(d.url, d.paths.part, offset);
    }

    fn curlUrl(d: *Download, url: []const u8, dest_path: []const u8, offset: u64) !Ran {
        var argv_buf: [32][]const u8 = undefined;
        var offset_buf: [24]u8 = undefined;
        const argv = curlArgv(&argv_buf, &offset_buf, url, dest_path, offset);
        // Tests serve the model from loopback over plain HTTP; nothing
        // else may.
        if (builtin.is_test and std.mem.startsWith(u8, url, "http://127.0.0.1:")) {
            for (argv) |*arg| if (std.mem.eql(u8, arg.*, "=https")) {
                arg.* = "=http";
            };
        }
        var child = try std.process.spawn(d.io, .{ .argv = argv, .stdin = .ignore, .stdout = .pipe, .stderr = .ignore });
        d.pid.store(if (comptime posix) @intCast(child.id.?) else 0, .release);
        // Cancelled as curl started: it would not have been told.
        if (comptime posix) if (d.canceled.load(.acquire)) terminate(@intCast(child.id.?));
        var out: [16]u8 = undefined;
        var reader = child.stdout.?.readerStreaming(d.io, &.{});
        const n = reader.interface.readSliceShort(&out) catch 0;
        const term = try child.wait(d.io);
        d.pid.store(0, .release);
        const http = std.fmt.parseInt(u16, std.mem.trim(u8, out[0..n], " \r\n"), 10) catch 0;
        return .{ .exit = if (term == .exited) term.exited else null, .http = http };
    }
};

pub fn realConvert(gpa: Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void {
    return @import("parakeet").convert(gpa, io, gguf_path, out_dir);
}

/// curl is a child process with a pid (macOS, where the feature is).
const posix = builtin.os.tag != .windows;

fn terminate(pid: i32) void {
    if (comptime !posix) return;
    _ = std.c.kill(pid, .TERM);
}

fn exists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

fn isFile(io: std.Io, path: []const u8) bool {
    const st = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return st.kind == .file;
}

const mac = if (builtin.os.tag == .macos) struct {
    pub const StatVfs = extern struct {
        f_bsize: c_ulong,
        f_frsize: c_ulong,
        f_blocks: c_uint,
        f_bfree: c_uint,
        f_bavail: c_uint,
        f_files: c_uint,
        f_ffree: c_uint,
        f_favail: c_uint,
        f_fsid: c_ulong,
        f_flag: c_ulong,
        f_namemax: c_ulong,
    };
    pub extern "c" fn statvfs(path: [*:0]const u8, buf: *StatVfs) c_int;
} else struct {};

/// Free bytes on the disk holding `path` (its nearest existing parent).
pub fn diskFree(io: std.Io, path: []const u8) ?u64 {
    _ = io;
    if (comptime builtin.os.tag != .macos) return null;
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    var at: []const u8 = path;
    while (true) {
        if (at.len >= buf.len) return null;
        @memcpy(buf[0..at.len], at);
        buf[at.len] = 0;
        var sv: mac.StatVfs = undefined;
        if (mac.statvfs(buf[0..at.len :0], &sv) == 0) {
            const block: u64 = if (sv.f_frsize > 0) @intCast(sv.f_frsize) else @intCast(sv.f_bsize);
            return block * @as(u64, sv.f_bavail);
        }
        at = std.fs.path.dirname(at) orelse return null;
    }
}

/// The SHA-256 of a file, lowercase hex, or null when it can't be read.
pub fn fileSha256(io: std.Io, path: []const u8, out: *[64]u8) ?[]const u8 {
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return null;
    defer file.close(io);
    var hasher = std.crypto.hash.sha2.Sha256.init(.{});
    var buf: [1 << 16]u8 = undefined;
    var reader = file.readerStreaming(io, &.{});
    while (true) {
        const n = reader.interface.readSliceShort(&buf) catch return null;
        if (n == 0) break;
        hasher.update(buf[0..n]);
        if (n < buf.len) break;
    }
    var digest: [32]u8 = undefined;
    hasher.final(&digest);
    out.* = std.fmt.bytesToHex(digest, .lower);
    return out;
}

fn sameSha(io: std.Io, path: []const u8, want: []const u8) bool {
    var out: [64]u8 = undefined;
    const got = fileSha256(io, path, &out) orelse return false;
    return want.len == 64 and std.mem.eql(u8, got, want);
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
    try expectPair(fresh, "--user-agent", "Harness/1.0");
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
        /// A whole reply that is only the first n bytes (its length says n).
        short: usize,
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
        // The download runs only where the feature is (curl, Apple Silicon).
        if (comptime !@import("dictation_local.zig").supported) return error.SkipZigTest;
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
            .short => |k| {
                const m = @min(k, s.body.len);
                try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{m});
                try w.writeAll(s.body[0..m]);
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
    dir: [:0]u8,
    d: Download,
    url_buf: [64]u8 = undefined,
    path_buf: [std.fs.max_path_bytes]u8 = undefined,

    fn init(h: *Harness, model: models.Model, server: ?*const FakeServer) !void {
        if (comptime !@import("dictation_local.zig").supported) return error.SkipZigTest;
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
    try testing.expectEqual(@as(u64, syn.bytes.len), h.size(try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.weights_name, .{h.d.paths.folder})));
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
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&h.path_buf, "{s}/stale", .{h.d.paths.staging}), .data = "left by a crash" });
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

// Breaker: mutants that survived the tests above, and defects found by attack.

test "on-device dictation: a cancel reads as paused whatever the server said" {
    try testing.expectEqual(Next.paused, after(22, 404, 0, false, true));
    try testing.expectEqual(Next.paused, after(22, 410, 4096, false, true));
    try testing.expectEqual(Next.paused, after(33, 200, 4096, false, true));
}

var exact_free: u64 = 0;
fn exactSpace(_: std.Io, _: []const u8) ?u64 {
    return exact_free;
}

test "on-device dictation: free space exactly enough for the rest of a part starts the download" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    const half = syn.bytes.len / 2;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = h.d.paths.part, .data = syn.bytes[0..half] });
    // Less than a fresh download needs; exactly what the rest needs.
    exact_free = spaceNeeded(h.d.model, half);
    try testing.expect(exact_free < spaceNeeded(h.d.model, 0));
    h.d.free_space = exactSpace;
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
}

test "on-device dictation: a reply that ends short of the pinned size pauses and keeps what came" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.{ .short = 50_000 }});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.paused, h.d.phase.load(.acquire));
    try testing.expectEqual(@as(u64, 50_000), h.d.partBytes());
}

test "on-device dictation: an install replaces a model folder an older engine left" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    // The folder as an earlier engine version left it: its marker no longer counts.
    const cwd = std.Io.Dir.cwd();
    try cwd.createDirPath(testing.io, h.d.paths.folder);
    try cwd.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.weights_name, .{h.d.paths.folder}), .data = "older weights" });
    try cwd.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.config_name, .{h.d.paths.folder}), .data = "{}" });
    var text: [256]u8 = undefined;
    try cwd.writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.marker_name, .{h.d.paths.folder}), .data = try models.formatMarker(&text, .{ .sha256 = &syn.sha, .weights_bytes = 13, .config_bytes = 2, .engine = "nanoattention-0.3.4" }) });
    try testing.expect(!h.d.installed());

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
}

test "on-device dictation: cancel stops curl at once, not at its stall timeout" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.{ .hold_after = 65_536 }});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    var spins: usize = 0;
    while (h.d.partBytes() == 0 and spins < 5_000_000) : (spins += 1) std.Thread.yield() catch {};
    try testing.expect(h.d.partBytes() > 0);
    const started = std.Io.Clock.awake.now(testing.io);
    h.d.cancel();
    h.d.join();
    const ms = started.durationTo(std.Io.Clock.awake.now(testing.io)).toMilliseconds();
    try testing.expectEqual(Phase.paused, h.d.phase.load(.acquire));
    // curl's stall timeout is 30 s; a cancel that waits for it isn't one.
    if (ms > 10_000) {
        std.debug.print("cancel took {d} ms\n", .{ms});
        return error.CancelWaitedForCurl;
    }
}

test "on-device dictation: Choose folder with too little free space refuses before anything is read" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    var h: Harness = undefined;
    try h.init(syn.pin(), null);
    defer h.deinit();
    h.d.free_space = littleSpace;
    var own = testing.tmpDir(.{});
    defer own.cleanup();
    const folder = try own.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(folder);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&buf, "{s}/synthetic-speech.gguf", .{folder}), .data = syn.bytes });
    const refusal = h.d.importFrom(folder) orelse return error.NotRefused;
    try testing.expectEqual(h.d.model.converted_bytes, refusal.no_space.need);
    try testing.expectEqual(@as(u64, 1000), refusal.no_space.free);
    try testing.expectEqual(Phase.idle, h.d.phase.load(.acquire));
    try testing.expect(!h.exists(h.d.paths.folder));
}

test "on-device dictation: a cancelled download resumes and installs" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{ .{ .hold_after = 65_536 }, .ranged });
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    var spins: usize = 0;
    while (h.d.partBytes() == 0 and spins < 5_000_000) : (spins += 1) std.Thread.yield() catch {};
    h.d.cancel();
    h.d.join();
    try testing.expectEqual(Phase.paused, h.d.phase.load(.acquire));
    // Let the held reply go, so the server takes the next request.
    server.released.set(testing.io);
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
}

fn chmod(path: []const u8, mode: std.c.mode_t) !void {
    var buf: [std.fs.max_path_bytes:0]u8 = undefined;
    if (path.len >= buf.len) return error.NameTooLong;
    @memcpy(buf[0..path.len], path);
    buf[path.len] = 0;
    if (std.c.chmod(buf[0..path.len :0], mode) != 0) return error.ChmodFailed;
}

test "on-device dictation: a range ignored twice pauses, even where the part can't be deleted" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{ .ignore_range, .ignore_range });
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = h.d.paths.part, .data = syn.bytes[0 .. syn.bytes.len / 2] });
    // A folder the part can be appended to but not deleted from.
    try chmod(h.dir, 0o555);
    defer chmod(h.dir, 0o755) catch {};
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.paused, h.d.phase.load(.acquire));
    try testing.expectEqual(@as(usize, 2), server.requests.load(.acquire));
}

/// A conversion whose output has a folder where the marker goes.
fn markerBlockedConvert(gpa: Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void {
    try fakeConvert(gpa, io, gguf_path, out_dir);
    var buf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().createDirPath(io, try std.fmt.bufPrint(&buf, "{s}/" ++ models.marker_name, .{out_dir}));
}

test "on-device dictation: a converted copy that can't be marked verified never takes the model's place" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{.ranged});
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    h.d.convert = markerBlockedConvert;
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.failed_install, h.d.phase.load(.acquire));
    try testing.expect(!h.exists(h.d.paths.folder));
    try testing.expect(!h.exists(h.d.paths.staging));
}

test "on-device dictation: a part that is a folder is cleared and the download starts fresh" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    const server = try FakeServer.start(syn.bytes, &.{ .ranged, .ranged });
    defer server.shutdown();
    var h: Harness = undefined;
    try h.init(syn.pin(), server);
    defer h.deinit();
    // Left by a restore, a sync tool or a hand: a folder where the part goes.
    try std.Io.Dir.cwd().createDirPath(testing.io, h.d.paths.part);
    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
}

test "on-device dictation: Remove deletes a part that is a folder" {
    var syn = try Synthetic.make();
    defer syn.deinit();
    var h: Harness = undefined;
    try h.init(syn.pin(), null);
    defer h.deinit();
    try std.Io.Dir.cwd().createDirPath(testing.io, h.d.paths.part);
    h.d.remove();
    try testing.expect(!h.exists(h.d.paths.part));
}

const PrebuiltServer = struct {
    server: Io.net.Server,
    port: u16 = 0,
    weights: []const u8,
    config: []const u8,
    license: []const u8,
    notice: []const u8,
    thread: ?std.Thread = null,
    stop: std.atomic.Value(bool) = .init(false),
    exited: Io.Event = .unset,

    fn start(weights: []const u8, config: []const u8, license: []const u8, notice: []const u8) !*PrebuiltServer {
        if (comptime !@import("dictation_local.zig").supported) return error.SkipZigTest;
        const s = try testing.allocator.create(PrebuiltServer);
        errdefer testing.allocator.destroy(s);
        const addr = try Io.net.IpAddress.parseIp4("127.0.0.1", 0);
        s.* = .{
            .server = try addr.listen(testing.io, .{ .reuse_address = true }),
            .weights = weights,
            .config = config,
            .license = license,
            .notice = notice,
        };
        s.port = s.server.socket.address.getPort();
        s.thread = try std.Thread.spawn(.{}, run, .{s});
        return s;
    }

    fn run(s: *PrebuiltServer) void {
        defer s.exited.set(testing.io);
        while (!s.stop.load(.acquire)) {
            var stream = s.server.accept(testing.io) catch return;
            defer stream.close(testing.io);
            if (s.stop.load(.acquire)) return;
            s.serveOne(&stream) catch {};
        }
    }

    fn serveOne(s: *PrebuiltServer, stream: *Io.net.Stream) !void {
        var rbuf: [4096]u8 = undefined;
        var wbuf: [4096]u8 = undefined;
        var rd = Io.net.Stream.Reader.init(stream.*, testing.io, &rbuf);
        var wr = Io.net.Stream.Writer.init(stream.*, testing.io, &wbuf);
        const r = &rd.interface;
        const req_line = try r.takeDelimiterInclusive('\n');
        while (true) {
            const line = std.mem.trim(u8, try r.takeDelimiterInclusive('\n'), "\r\n");
            if (line.len == 0) break;
        }
        var it = std.mem.splitScalar(u8, std.mem.trim(u8, req_line, "\r\n"), ' ');
        _ = it.next();
        const path = it.next() orelse "/";
        const w = &wr.interface;
        const body: ?[]const u8 = if (std.mem.eql(u8, path, "/model.safetensors"))
            s.weights
        else if (std.mem.eql(u8, path, "/config.json"))
            s.config
        else if (std.mem.eql(u8, path, "/LICENSE"))
            s.license
        else if (std.mem.eql(u8, path, "/NOTICE"))
            s.notice
        else
            null;
        if (body) |b| {
            try w.print("HTTP/1.1 200 OK\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{b.len});
            try w.writeAll(b);
        } else {
            try w.print("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", .{});
        }
        try w.flush();
    }

    fn shutdown(s: *PrebuiltServer) void {
        s.stop.store(true, .release);
        if (s.thread) |t| @import("test_server_stop.zig").stopAcceptLoop(testing.io, s.port, &s.exited, t);
        s.server.deinit(testing.io);
        testing.allocator.destroy(s);
    }
};

test "on-device dictation: prebuilt Cohere download fetches weights, config, LICENSE and NOTICE without conversion" {
    if (comptime !@import("dictation_local.zig").supported) return error.SkipZigTest;
    const weights = "synthetic cohere q8 weights payload";
    const config = "{\"model_type\":\"cohere_asr_v2\"}";
    const license = "Apache License 2.0";
    const notice = "Cohere NOTICE";

    var w_sha: [64]u8 = undefined;
    var c_sha: [64]u8 = undefined;
    var l_sha: [64]u8 = undefined;
    var n_sha: [64]u8 = undefined;
    inline for (.{ weights, config, license, notice }, .{ &w_sha, &c_sha, &l_sha, &n_sha }) |bytes, out| {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        out.* = std.fmt.bytesToHex(digest, .lower);
    }

    const server = try PrebuiltServer.start(weights, config, license, notice);
    defer server.shutdown();

    var w_url_buf: [64]u8 = undefined;
    var c_url_buf: [64]u8 = undefined;
    var l_url_buf: [64]u8 = undefined;
    var n_url_buf: [64]u8 = undefined;

    const pin: models.Model = .{
        .id = "cohere-transcribe-2.0-nano",
        .title = "Cohere Transcribe 2.0 Nano (14 languages)",
        .file_name = "model.safetensors",
        .url = try std.fmt.bufPrint(&w_url_buf, "http://127.0.0.1:{d}/model.safetensors", .{server.port}),
        .sha256 = &w_sha,
        .bytes = weights.len,
        .converted_bytes = weights.len + config.len + license.len + notice.len,
        .weights_sha256 = &w_sha,
        .config_sha256 = &c_sha,
        .format = .prebuilt,
        .config_url = try std.fmt.bufPrint(&c_url_buf, "http://127.0.0.1:{d}/config.json", .{server.port}),
        .config_bytes = config.len,
        .license_url = try std.fmt.bufPrint(&l_url_buf, "http://127.0.0.1:{d}/LICENSE", .{server.port}),
        .license_sha256 = &l_sha,
        .license_bytes = license.len,
        .notice_url = try std.fmt.bufPrint(&n_url_buf, "http://127.0.0.1:{d}/NOTICE", .{server.port}),
        .notice_sha256 = &n_sha,
        .notice_bytes = notice.len,
        .engine_tag_override = models.cohere_engine_tag,
    };

    var h: Harness = undefined;
    try h.init(pin, null);
    defer h.deinit();
    h.d.convert = failingConvert;

    try testing.expectEqual(@as(?Refusal, null), h.d.start());
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
    try testing.expectEqual(@as(u64, weights.len), h.size(try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.weights_name, .{h.d.paths.folder})));
    try testing.expectEqual(@as(u64, config.len), h.size(try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.config_name, .{h.d.paths.folder})));
    try testing.expectEqual(@as(u64, license.len), h.size(try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.license_name, .{h.d.paths.folder})));
    try testing.expectEqual(@as(u64, notice.len), h.size(try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.notice_name, .{h.d.paths.folder})));
}

test "on-device dictation: Choose folder imports prebuilt Cohere checkpoint and copies LICENSE and NOTICE" {
    if (comptime !@import("dictation_local.zig").supported) return error.SkipZigTest;
    const weights = "synthetic cohere imported weights";
    const config = "{\"model_type\":\"cohere_asr_v2\"}";
    const license = "Apache License 2.0";
    const notice = "Cohere NOTICE";

    var w_sha: [64]u8 = undefined;
    var c_sha: [64]u8 = undefined;
    inline for (.{ weights, config }, .{ &w_sha, &c_sha }) |bytes, out| {
        var digest: [32]u8 = undefined;
        std.crypto.hash.sha2.Sha256.hash(bytes, &digest, .{});
        out.* = std.fmt.bytesToHex(digest, .lower);
    }

    const pin: models.Model = .{
        .id = "cohere-transcribe-2.0-nano",
        .title = "Cohere Transcribe 2.0 Nano (14 languages)",
        .file_name = "model.safetensors",
        .url = "https://example.invalid/model.safetensors",
        .sha256 = &w_sha,
        .bytes = weights.len,
        .converted_bytes = weights.len + config.len,
        .weights_sha256 = &w_sha,
        .config_sha256 = &c_sha,
        .format = .prebuilt,
        .engine_tag_override = models.cohere_engine_tag,
    };

    var src = testing.tmpDir(.{});
    defer src.cleanup();
    const src_dir = try src.dir.realPathFileAlloc(testing.io, ".", testing.allocator);
    defer testing.allocator.free(src_dir);
    var pbuf: [std.fs.max_path_bytes]u8 = undefined;
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&pbuf, "{s}/" ++ models.weights_name, .{src_dir}), .data = weights });
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&pbuf, "{s}/" ++ models.config_name, .{src_dir}), .data = config });
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&pbuf, "{s}/" ++ models.license_name, .{src_dir}), .data = license });
    try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = try std.fmt.bufPrint(&pbuf, "{s}/" ++ models.notice_name, .{src_dir}), .data = notice });

    var h: Harness = undefined;
    try h.init(pin, null);
    defer h.deinit();
    h.d.convert = failingConvert;

    try testing.expectEqual(@as(?Refusal, null), h.d.importFrom(src_dir));
    h.d.join();
    try testing.expectEqual(Phase.installed, h.d.phase.load(.acquire));
    try testing.expect(h.d.installed());
    try testing.expectEqual(@as(u64, license.len), h.size(try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.license_name, .{h.d.paths.folder})));
    try testing.expectEqual(@as(u64, notice.len), h.size(try std.fmt.bufPrint(&h.path_buf, "{s}/" ++ models.notice_name, .{h.d.paths.folder})));
}
