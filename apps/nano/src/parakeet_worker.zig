//! Headless `--parakeet-worker` JSONL stdio handler for `harness-engine`:
//! reuses `dictation_local` (`nanoattention v0.3.5` Parakeet) and `dictation_download`
//! conversion without opening a GUI window.
const std = @import("std");
const builtin = @import("builtin");
const json = std.json;
const local = @import("dictation_local.zig");
const dl = @import("dictation_download.zig");

pub const ConvertFn = *const fn (gpa: std.mem.Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void;

const max_audio_bytes: usize = local.max_take_samples * 2;
const max_line_bytes: usize = 1024 * 1024;

pub const Handler = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    backend: local.Backend,
    convert: ConvertFn = dl.realConvert,
    loaded_dir: ?[]u8 = null,
    last_used: ?f64 = null,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, backend: local.Backend) Handler {
        return .{ .gpa = gpa, .io = io, .backend = backend };
    }

    pub fn deinit(h: *Handler) void {
        h.unloadModel();
    }

    pub fn unloadModel(h: *Handler) void {
        if (h.loaded_dir) |d| {
            h.backend.unload(h.backend.ctx);
            h.gpa.free(d);
            h.loaded_dir = null;
        }
        h.last_used = null;
    }

    pub fn checkIdle(h: *Handler, now: f64) void {
        if (h.loaded_dir != null and local.unloadDue(h.last_used, now)) {
            h.unloadModel();
        }
    }

    /// Processes a single JSONL request line and writes one JSONL response line.
    pub fn handleLine(h: *Handler, line: []const u8, writer: anytype) !void {
        try h.handleLineAt(line, writer, monotonicSeconds(h.io));
    }

    pub fn handleLineAt(h: *Handler, line: []const u8, writer: anytype, now: f64) !void {
        var arena_state = std.heap.ArenaAllocator.init(h.gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const trimmed = std.mem.trim(u8, line, " \t\r\n");
        const parsed = json.parseFromSliceLeaky(json.Value, arena, trimmed, .{}) catch {
            try writeError(writer, 0, "invalid JSON");
            return;
        };
        if (parsed != .object) {
            try writeError(writer, 0, "request must be a JSON object");
            return;
        }
        const obj = parsed.object;
        const id: i64 = if (obj.get("id")) |v| switch (v) {
            .integer => |n| n,
            else => 0,
        } else 0;

        const op_val = obj.get("op") orelse {
            try writeError(writer, id, "missing op");
            return;
        };
        if (op_val != .string) {
            try writeError(writer, id, "op must be a string");
            return;
        }
        const op = op_val.string;

        if (std.mem.eql(u8, op, "ping")) {
            try writer.print("{{\"id\":{d},\"ok\":true}}\n", .{id});
            return;
        }

        if (std.mem.eql(u8, op, "unload")) {
            h.unloadModel();
            try writer.print("{{\"id\":{d},\"ok\":true}}\n", .{id});
            return;
        }

        if (std.mem.eql(u8, op, "convert")) {
            const gguf_path = getString(obj, "ggufPath") orelse {
                try writeError(writer, id, "missing ggufPath");
                return;
            };
            const out_dir = getString(obj, "outDir") orelse {
                try writeError(writer, id, "missing outDir");
                return;
            };
            h.convert(h.gpa, h.io, gguf_path, out_dir) catch |err| {
                try writeError(writer, id, @errorName(err));
                return;
            };
            try writer.print("{{\"id\":{d},\"ok\":true}}\n", .{id});
            return;
        }

        if (std.mem.eql(u8, op, "transcribe")) {
            const model_dir = getString(obj, "modelDir") orelse {
                try writeError(writer, id, "missing modelDir");
                return;
            };
            const audio_path = getString(obj, "audioPath") orelse {
                try writeError(writer, id, "missing audioPath");
                return;
            };
            if (obj.get("format")) |fmt_val| {
                if (fmt_val != .string or !std.mem.eql(u8, fmt_val.string, "pcm_s16le")) {
                    try writeError(writer, id, "unsupported audio format; expected pcm_s16le");
                    return;
                }
            }
            if (obj.get("sampleRate")) |sr| {
                if (sr != .integer or sr.integer != local.sample_rate) {
                    try writeError(writer, id, "unsupported sampleRate; expected 16000");
                    return;
                }
            }

            const pcm_bytes = std.Io.Dir.cwd().readFileAlloc(h.io, audio_path, arena, .limited(max_audio_bytes)) catch |err| {
                try writeError(writer, id, @errorName(err));
                return;
            };
            if (pcm_bytes.len % 2 != 0) {
                try writeError(writer, id, "pcm_s16le byte length must be even");
                return;
            }
            const sample_count = pcm_bytes.len / 2;
            const samples = try arena.alloc(f32, sample_count);
            for (0..sample_count) |i| {
                const raw_s = std.mem.readInt(i16, pcm_bytes[i * 2 ..][0..2], .little);
                samples[i] = @as(f32, @floatFromInt(raw_s)) / 32768.0;
            }

            switch (local.verdict(samples)) {
                .too_short => {
                    try writeTranscribeOk(writer, id, "", "too_short");
                    return;
                },
                .silent => {
                    try writeTranscribeOk(writer, id, "", "silent");
                    return;
                },
                .speech => {},
            }

            const needs_load = if (h.loaded_dir) |loaded| !std.mem.eql(u8, loaded, model_dir) else true;
            if (needs_load) {
                h.unloadModel();
                h.backend.load(h.backend.ctx, model_dir) catch |err| {
                    try writeError(writer, id, @errorName(err));
                    return;
                };
                h.loaded_dir = try h.gpa.dupe(u8, model_dir);
            }
            h.last_used = now;

            const raw_text = h.backend.transcribe(h.backend.ctx, h.gpa, samples) catch |err| {
                try writeError(writer, id, @errorName(err));
                return;
            };
            defer h.gpa.free(raw_text);
            h.last_used = now;

            const trimmed_text = std.mem.trim(u8, raw_text, " \t\r\n");
            if (trimmed_text.len == 0) {
                try writeTranscribeOk(writer, id, "", "silent");
            } else {
                try writeTranscribeOk(writer, id, trimmed_text, "speech");
            }
            return;
        }

        try writeError(writer, id, "unknown op");
    }
};

fn getString(obj: json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = obj.get(key) orelse return null;
    return if (v == .string) v.string else null;
}

fn writeError(writer: anytype, id: i64, msg: []const u8) !void {
    try writer.print("{{\"id\":{d},\"ok\":false,\"error\":{f}}}\n", .{ id, json.fmt(msg, .{}) });
}

fn writeTranscribeOk(writer: anytype, id: i64, text: []const u8, verdict: []const u8) !void {
    try writer.print("{{\"id\":{d},\"ok\":true,\"text\":{f},\"verdict\":{f}}}\n", .{ id, json.fmt(text, .{}), json.fmt(verdict, .{}) });
}

fn monotonicSeconds(io: std.Io) f64 {
    const ns = std.Io.Clock.awake.now(io).nanoseconds;
    return @as(f64, @floatFromInt(ns)) / 1e9;
}

const WorkerArgs = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    err: ?anyerror = null,
};

/// Entry point when `harness-nano --parakeet-worker` is invoked by `harness-engine`.
/// Runs on a dedicated 16 MB stack thread matching `dictation_local.Engine` so
/// Metal/GPU objects stay bound to one thread and never touch Cocoa/AppKit.
pub fn run(init: std.process.Init) !void {
    var ctx: WorkerArgs = .{ .gpa = init.gpa, .io = init.io };
    const thread = try std.Thread.spawn(.{ .stack_size = 16 << 20 }, workerMain, .{&ctx});
    thread.join();
    if (ctx.err) |e| return e;
}

fn workerMain(ctx: *WorkerArgs) void {
    runLoop(ctx.gpa, ctx.io) catch |err| {
        ctx.err = err;
    };
}

fn runLoop(gpa: std.mem.Allocator, io: std.Io) !void {
    var parakeet: local.Parakeet = .{ .gpa = gpa, .io = io };
    var handler = Handler.init(gpa, io, parakeet.backend());
    defer handler.deinit();

    var in_buf: [65536]u8 = undefined;
    var out_buf: [65536]u8 = undefined;
    var reader = std.Io.File.stdin().readerStreaming(io, &in_buf);
    var writer = std.Io.File.stdout().writerStreaming(io, &out_buf);

    var line_buf: std.Io.Writer.Allocating = .init(gpa);
    defer line_buf.deinit();

    while (true) {
        if (reader.interface.bufferedLen() == 0 and handler.loaded_dir != null) {
            if (!waitReadableOrUnload(io, &handler)) continue;
        }
        line_buf.clearRetainingCapacity();
        const n = reader.interface.streamDelimiterLimit(&line_buf.writer, '\n', .limited(max_line_bytes + 1)) catch |err| switch (err) {
            error.StreamTooLong => {
                _ = reader.interface.discardDelimiterInclusive('\n') catch {};
                try writeError(&writer.interface, 0, "request line too long");
                try writer.interface.flush();
                continue;
            },
            else => |e| return e,
        };
        var eof = false;
        _ = reader.interface.takeByte() catch |err| switch (err) {
            error.EndOfStream => {
                if (n == 0) break;
                eof = true;
            },
            else => |e| return e,
        };
        const raw = std.mem.trim(u8, line_buf.written(), " \t\r");
        if (raw.len > 0) {
            try handler.handleLine(raw, &writer.interface);
            try writer.interface.flush();
        }
        if (eof) break;
    }
}

fn waitReadableOrUnload(io: std.Io, handler: *Handler) bool {
    const used = handler.last_used orelse return true;
    const now = monotonicSeconds(io);
    if (local.unloadDue(used, now)) {
        handler.unloadModel();
        return false;
    }
    if (comptime builtin.os.tag == .windows) return true;
    const remaining_s = local.unloadAt(used) - now;
    const timeout_ms: c_int = @intFromFloat(@ceil(@max(1.0, @min(remaining_s * 1000.0, 60_000.0))));
    var fds = [1]std.posix.pollfd{.{
        .fd = std.Io.File.stdin().handle,
        .events = std.posix.POLL.IN,
        .revents = 0,
    }};
    const rc = std.posix.poll(&fds, timeout_ms) catch return true;
    if (rc == 0) {
        handler.checkIdle(monotonicSeconds(io));
        return false;
    }
    return true;
}
