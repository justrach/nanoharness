//! The speech engine's surface where it isn't linked (anything but an
//! Apple Silicon Mac): the same names as nanoattention's `cohere`
//! module, every call refused. On-device dictation is compiled out there
//! (`dictation_local.supported`); this only keeps the shared code building.
const std = @import("std");

pub const sample_rate = 16000;

pub const Language = enum {
    auto,
    ar,
    de,
    el,
    en,
    es,
    fr,
    it,
    ja,
    ko,
    nl,
    pl,
    pt,
    vi,
    zh,
};

pub const TranscriptMode = enum { clean, verbatim };

pub const Options = struct {
    language: Language = .auto,
    mode: TranscriptMode = .clean,
    punctuation: bool = true,
};

pub const Result = struct {
    text: []u8,
    tokens: []u32,

    pub fn deinit(r: Result, gpa: std.mem.Allocator) void {
        gpa.free(r.text);
        gpa.free(r.tokens);
    }
};

pub const Model = struct {
    pub fn load(_: std.mem.Allocator, _: []const u8) !*Model {
        return error.Unsupported;
    }
    pub fn deinit(_: *Model) void {}
    pub fn transcribe(_: *Model, _: std.mem.Allocator, _: []const f32, _: Options) !Result {
        return error.Unsupported;
    }
};
