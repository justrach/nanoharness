//! The speech engine's surface where it isn't linked (anything but an
//! Apple Silicon Mac): the same names as nanoattention's `parakeet`
//! module, every call refused. On-device dictation is compiled out there
//! (`dictation_local.supported`); this only keeps the shared code building.
const std = @import("std");

pub const sample_rate = 16000;

pub const Options = struct {};

pub const Result = struct {
    text: []u8,
    tokens: []u32,

    pub fn deinit(r: Result, gpa: std.mem.Allocator) void {
        gpa.free(r.text);
        gpa.free(r.tokens);
    }
};

pub const Model = struct {
    pub fn load(_: std.mem.Allocator, _: std.Io, _: []const u8) !*Model {
        return error.Unsupported;
    }
    pub fn deinit(_: *Model) void {}
    pub fn transcribe(_: *Model, _: std.mem.Allocator, _: []const f32, _: Options) !Result {
        return error.Unsupported;
    }
};

pub fn convert(_: std.mem.Allocator, _: std.Io, _: []const u8, _: []const u8) !void {
    return error.Unsupported;
}
