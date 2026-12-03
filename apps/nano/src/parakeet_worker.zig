//! Headless `--parakeet-worker` JSONL stdio handler for `harness-engine`:
//! reuses `dictation_local` (`nanoattention v0.3.5` Parakeet) and `dictation_download`
//! conversion without opening a GUI window.
const std = @import("std");
const local = @import("dictation_local.zig");
const dl = @import("dictation_download.zig");

pub const ConvertFn = *const fn (gpa: std.mem.Allocator, io: std.Io, gguf_path: []const u8, out_dir: []const u8) anyerror!void;

pub const Handler = struct {
    gpa: std.mem.Allocator,
    io: std.Io,
    backend: local.Backend,
    convert: ConvertFn = dl.realConvert,
    loaded_dir: ?[]u8 = null,

    pub fn init(gpa: std.mem.Allocator, io: std.Io, backend: local.Backend) Handler {
        return .{ .gpa = gpa, .io = io, .backend = backend };
    }

    pub fn deinit(h: *Handler) void {
        if (h.loaded_dir) |d| {
            h.backend.unload(h.backend.ctx);
            h.gpa.free(d);
            h.loaded_dir = null;
        }
    }

    /// Processes a single JSONL request line and writes one JSONL response line.
    /// Stub: writes an unimplemented error response until implemented.
    pub fn handleLine(h: *Handler, line: []const u8, writer: anytype) !void {
        _ = h;
        _ = line;
        try writer.writeAll("{\"id\":0,\"ok\":false,\"error\":\"unimplemented\"}\n");
    }
};

/// Entry point when `harness-nano --parakeet-worker` is invoked by `harness-engine`.
/// Stub: returns `error.Unimplemented` until implemented.
pub fn run(init: std.process.Init) !void {
    _ = init;
    return error.Unimplemented;
}
