//! Rules of the in-app weights download as the NanoAttention card reads
//! them (native_flint.zig), written before the behaviour. Synthetic status
//! payloads only. Plan: docs/test-plans/native-model-download.md.
const std = @import("std");
const json = std.json;
const flint = @import("native_flint.zig");
const testing = std.testing;

const protocol_dir = @import("parity_options").protocol_dir;

const total_bytes = 32_945_284_137;
const dest = "/Users/demo/.harness/models/qwen4-35b-a3b-mlx-4bit";

fn download(state: flint.DownloadState, done: u64) flint.Download {
    return .{ .state = state, .bytes_done = done, .bytes_total = total_bytes, .destination = dest };
}

// ND-40
test "native download sizes format as the shared vector says" {
    var ar: std.heap.ArenaAllocator = .init(testing.allocator);
    defer ar.deinit();
    const a = ar.allocator();
    const path = try std.fs.path.join(a, &.{ protocol_dir, "model-download.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 20));
    const v = try json.parseFromSliceLeaky(json.Value, a, text, .{});
    const cases = v.object.get("formatSize").?.array.items;
    try testing.expect(cases.len >= 10);
    for (cases) |c| {
        var buf: [32]u8 = undefined;
        const bytes: u64 = @intCast(c.object.get("bytes").?.integer);
        try testing.expectEqualStrings(c.object.get("text").?.string, flint.formatSize(&buf, bytes));
    }
}

// ND-41
test "native download status reads the engine's entry for Qwen4 only" {
    const raw =
        \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":28,"modelKind":"qwen4","binaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/Users/demo/.harness/models/qwen4-35b-a3b-mlx-4bit","checkpointValid":false,"qwen4CheckpointDir":"/Users/demo/.harness/models/qwen4-35b-a3b-mlx-4bit","qwen4CheckpointValid":false,"state":"stopped","context":65536,"downloads":[{"model":"qwen4","state":"failed","bytesDone":12449000000,"bytesTotal":32945284137,"currentFile":"model-00003-of-00007.safetensors","destination":"/Users/demo/.harness/models/qwen4-35b-a3b-mlx-4bit","error":"Couldn't download model-00003-of-00007.safetensors: the connection dropped.","retryable":true}]}
    ;
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, raw, .{});
    defer parsed.deinit();
    var st: flint.Status = .{};
    defer st.deinit(testing.allocator);
    try st.replaceFromJson(testing.allocator, parsed.value);

    const d = flint.downloadFor(&st, .qwen4) orelse return error.NoQwen4Download;
    try testing.expectEqual(flint.DownloadState.failed, d.state);
    try testing.expectEqual(@as(u64, 12_449_000_000), d.bytes_done);
    try testing.expectEqual(@as(u64, total_bytes), d.bytes_total);
    try testing.expectEqualStrings("model-00003-of-00007.safetensors", d.current_file);
    try testing.expectEqualStrings(dest, d.destination);
    try testing.expectEqualStrings("Couldn't download model-00003-of-00007.safetensors: the connection dropped.", d.err);
    try testing.expect(d.retryable);
    // Flint INT4 and Inkling 2 Mini have no in-app download.
    try testing.expect(flint.downloadFor(&st, .flint) == null);
    try testing.expect(flint.downloadFor(&st, .inkling) == null);

    // Each state by its wire name; one this build doesn't know is no download.
    inline for (.{
        .{ "not_downloaded", flint.DownloadState.not_downloaded },
        .{ "downloading", flint.DownloadState.downloading },
        .{ "paused", flint.DownloadState.paused },
        .{ "verifying", flint.DownloadState.verifying },
        .{ "complete", flint.DownloadState.complete },
    }) |case| {
        const one = "{\"modelKind\":\"qwen4\",\"downloads\":[{\"model\":\"qwen4\",\"state\":\"" ++ case[0] ++ "\",\"bytesDone\":0,\"bytesTotal\":9,\"currentFile\":null,\"destination\":\"/synthetic\",\"error\":null,\"retryable\":false}]}";
        const p = try json.parseFromSlice(json.Value, testing.allocator, one, .{});
        defer p.deinit();
        try st.replaceFromJson(testing.allocator, p.value);
        const got = flint.downloadFor(&st, .qwen4) orelse return error.NoQwen4Download;
        try testing.expectEqual(case[1], got.state);
        try testing.expectEqualStrings("", got.current_file);
        try testing.expectEqualStrings("", got.err);
    }
    const later = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"modelKind":"qwen4","downloads":[{"model":"qwen4","state":"seeding","bytesDone":0,"bytesTotal":9}]}
    , .{});
    defer later.deinit();
    try st.replaceFromJson(testing.allocator, later.value);
    try testing.expect(flint.downloadFor(&st, .qwen4) == null);

    // A status without `downloads` (an engine from before them) clears it.
    const old = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"modelKind":"qwen4","qwen4CheckpointValid":false,"state":"stopped"}
    , .{});
    defer old.deinit();
    try st.replaceFromJson(testing.allocator, old.value);
    try testing.expect(flint.downloadFor(&st, .qwen4) == null);
}

// ND-42
test "native download percent rounds down and keeps 100 for the end" {
    const cases = [_]struct { done: u64, total: u64, want: u8 }{
        .{ .done = 0, .total = 0, .want = 0 },
        .{ .done = 0, .total = 100, .want = 0 },
        .{ .done = 1, .total = 100, .want = 1 },
        .{ .done = 999, .total = 1000, .want = 99 },
        .{ .done = 1000, .total = 1000, .want = 100 },
        .{ .done = 12_449_000_000, .total = total_bytes, .want = 37 },
        .{ .done = total_bytes - 1, .total = total_bytes, .want = 99 },
        .{ .done = total_bytes, .total = total_bytes, .want = 100 },
        // More on disk than the manifest lists never reads past 100.
        .{ .done = 2000, .total = 1000, .want = 100 },
    };
    for (cases) |c| try testing.expectEqual(c.want, flint.downloadPercent(c.done, c.total));
}

// ND-43
test "native download progress line says done of total and percent" {
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("12.4 GB of 32.9 GB · 37%", flint.downloadProgressLine(&buf, download(.downloading, 12_449_000_000)));
    try testing.expectEqualStrings("12.4 GB of 32.9 GB · 37%", flint.downloadProgressLine(&buf, download(.verifying, 12_449_000_000)));
    try testing.expectEqualStrings("Paused at 12.4 GB of 32.9 GB · 37%", flint.downloadProgressLine(&buf, download(.paused, 12_449_000_000)));
    try testing.expectEqualStrings("12.4 GB of 32.9 GB · 37%", flint.downloadProgressLine(&buf, download(.failed, 12_449_000_000)));
    try testing.expectEqualStrings("0 bytes of 32.9 GB · 0%", flint.downloadProgressLine(&buf, download(.downloading, 0)));
    try testing.expectEqualStrings("32.9 GB of 32.9 GB · 99%", flint.downloadProgressLine(&buf, download(.verifying, total_bytes - 1)));
    // Nothing to report before a download, after it, or after a failure
    // that fetched nothing.
    try testing.expectEqualStrings("", flint.downloadProgressLine(&buf, download(.not_downloaded, 0)));
    try testing.expectEqualStrings("", flint.downloadProgressLine(&buf, download(.complete, total_bytes)));
    try testing.expectEqualStrings("", flint.downloadProgressLine(&buf, download(.failed, 0)));
}

// ND-44
test "native download note states the size, the folder and what is kept" {
    var buf: [512]u8 = undefined;
    const fresh = flint.downloadNote(&buf, download(.not_downloaded, 0));
    for ([_][]const u8{ "about 33 GB", "DFlash2 draft", dest, "32 GB of unified memory" }) |want| {
        if (std.mem.indexOf(u8, fresh, want) == null) {
            std.debug.print("the note lacks \"{s}\": \"{s}\"\n", .{ want, fresh });
            return error.NoteIncomplete;
        }
    }
    // It downloads here; it does not open a browser.
    try testing.expect(std.mem.indexOf(u8, fresh, "browser") == null);
    try testing.expect(std.mem.indexOf(u8, fresh, "already downloaded") == null);

    // After a cancel the kept bytes are said, since the download continues
    // from them.
    var buf2: [512]u8 = undefined;
    const kept = flint.downloadNote(&buf2, download(.not_downloaded, 12_449_000_000));
    for ([_][]const u8{ "about 33 GB", dest, "12.4 GB already downloaded" }) |want| {
        if (std.mem.indexOf(u8, kept, want) == null) {
            std.debug.print("the note lacks \"{s}\": \"{s}\"\n", .{ want, kept });
            return error.NoteIncomplete;
        }
    }
}

// ---- Breaker: status entries the plan did not list.

// ND-107
test "native download status ignores entries it cannot read and takes wild numbers as none" {
    var st: flint.Status = .{};
    defer st.deinit(testing.allocator);
    // An unknown model is nobody's download (not Flint's, which is what an
    // unknown model kind otherwise reads as); neither is an entry without
    // a model, or one that isn't an object.
    const strangers = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"modelKind":"qwen4","downloads":[{"model":"mystery","state":"downloading","bytesDone":1,"bytesTotal":2},{"model":"","state":"downloading"},{"state":"downloading"},{"model":7,"state":"downloading"},"text",7,null,[]]}
    , .{});
    defer strangers.deinit();
    try st.replaceFromJson(testing.allocator, strangers.value);
    for (flint.ModelKind.all) |kind| try testing.expect(flint.downloadFor(&st, kind) == null);

    // Fields of the wrong type, negative and absurd numbers: read as none.
    const wild = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"modelKind":"qwen4","downloads":[{"model":"qwen4","state":"downloading","bytesDone":-5,"bytesTotal":1e30,"currentFile":7,"destination":null,"error":{},"retryable":"yes"}]}
    , .{});
    defer wild.deinit();
    try st.replaceFromJson(testing.allocator, wild.value);
    const d = flint.downloadFor(&st, .qwen4) orelse return error.NoQwen4Download;
    try testing.expectEqual(flint.DownloadState.downloading, d.state);
    try testing.expectEqual(@as(u64, 0), d.bytes_done);
    try testing.expectEqual(@as(u64, 0), d.bytes_total);
    try testing.expectEqualStrings("", d.current_file);
    try testing.expectEqualStrings("", d.destination);
    try testing.expectEqualStrings("", d.err);
    try testing.expect(!d.retryable);
    try testing.expectEqual(@as(f32, 0), flint.downloadFraction(d));
    var buf: [128]u8 = undefined;
    try testing.expectEqualStrings("0 bytes of 0 bytes · 0%", flint.downloadProgressLine(&buf, d));

    // A number past what 64 bits hold, beside the largest total JSON carries
    // as an integer.
    const huge = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"modelKind":"qwen4","downloads":[{"model":"qwen4","state":"paused","bytesDone":99999999999999999999999999,"bytesTotal":9223372036854775807}]}
    , .{});
    defer huge.deinit();
    try st.replaceFromJson(testing.allocator, huge.value);
    const h = flint.downloadFor(&st, .qwen4) orelse return error.NoQwen4Download;
    try testing.expectEqual(flint.DownloadState.paused, h.state);
    try testing.expect(flint.downloadFraction(h) >= 0 and flint.downloadFraction(h) <= 1);
    try testing.expect(flint.downloadPercent(h.bytes_done, h.bytes_total) <= 100);
    try testing.expect(flint.downloadProgressLine(&buf, h).len > 0);
    var note_buf: [512]u8 = undefined;
    _ = flint.downloadNote(&note_buf, h);

    // More done than there is in all never fills past the bar or 100%.
    const over: flint.Download = .{ .state = .downloading, .bytes_done = 40_000_000_000, .bytes_total = total_bytes, .destination = dest };
    try testing.expectEqual(@as(f32, 1), flint.downloadFraction(over));
    try testing.expectEqual(@as(u8, 100), flint.downloadPercent(over.bytes_done, over.bytes_total));
}

// ND-115
test "native download cancel note says what stays on disk" {
    var buf: [256]u8 = undefined;
    try testing.expectEqualStrings("Stops the download.", flint.downloadCancelNote(&buf, download(.downloading, 0)));
    const kept = flint.downloadCancelNote(&buf, download(.downloading, 12_449_000_000));
    for ([_][]const u8{ "Stops the download.", "12.4 GB already downloaded stays on disk", "continues from it" }) |want| {
        if (std.mem.indexOf(u8, kept, want) == null) {
            std.debug.print("the Cancel note lacks \"{s}\": \"{s}\"\n", .{ want, kept });
            return error.NoteIncomplete;
        }
    }
}

test "native download slots and notes handle Qwen4, Glimmer INT4, and Glimmer INT8 independently" {
    // Verify ModelKind.all matches enum declaration order so downloadFor indexes match replaceFromJson.
    for (flint.ModelKind.all, 0..) |kind, i| {
        try testing.expectEqual(i, @intFromEnum(kind));
    }

    const raw =
        \\{"modelKind":"glimmer_int8","downloads":[
        \\  {"model":"qwen4","state":"not_downloaded","bytesDone":0,"bytesTotal":32969470993,"destination":"/Users/demo/.harness/models/qwen4-35b-a3b-mlx-4bit"},
        \\  {"model":"glimmer","state":"complete","bytesDone":17799248684,"bytesTotal":17799248684,"destination":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-int4"},
        \\  {"model":"glimmer_int8","state":"downloading","bytesDone":19500000000,"bytesTotal":39013826034,"currentFile":"model-00004-of-00007.safetensors","destination":"/Users/demo/.harness/models/muse-glimmer-1.5-30b-mlx-8bit"}
        \\]}
    ;
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, raw, .{});
    defer parsed.deinit();
    var st: flint.Status = .{};
    defer st.deinit(testing.allocator);
    try st.replaceFromJson(testing.allocator, parsed.value);

    try testing.expect(flint.downloadFor(&st, .flint) == null);
    try testing.expect(flint.downloadFor(&st, .inkling) == null);
    try testing.expect(flint.downloadFor(&st, .spark) == null);

    const dq = flint.downloadFor(&st, .qwen4) orelse return error.MissingQwen4;
    const dg4 = flint.downloadFor(&st, .glimmer) orelse return error.MissingGlimmer;
    const dg8 = flint.downloadFor(&st, .glimmer_int8) orelse return error.MissingGlimmerInt8;
    try testing.expectEqual(flint.DownloadState.not_downloaded, dq.state);
    try testing.expectEqual(flint.DownloadState.complete, dg4.state);
    try testing.expectEqual(flint.DownloadState.downloading, dg8.state);
    try testing.expectEqualStrings("model-00004-of-00007.safetensors", dg8.current_file);

    var buf_q: [512]u8 = undefined;
    const note_q = flint.downloadNoteFor(&buf_q, .qwen4, dq);
    try testing.expect(std.mem.indexOf(u8, note_q, "4-bit weights and the DFlash2 draft") != null);
    try testing.expect(std.mem.indexOf(u8, note_q, "32 GB of unified memory") != null);

    var buf_4: [512]u8 = undefined;
    const note_4 = flint.downloadNoteFor(&buf_4, .glimmer, dg4);
    try testing.expect(std.mem.indexOf(u8, note_4, "4-bit weights and the INT4 DFlash2 draft") != null);
    try testing.expect(std.mem.indexOf(u8, note_4, "about 18 GB") != null);
    try testing.expect(std.mem.indexOf(u8, note_4, "32 GB of unified memory") != null);

    var buf_8: [512]u8 = undefined;
    const note_8 = flint.downloadNoteFor(&buf_8, .glimmer_int8, .{
        .state = .not_downloaded,
        .bytes_done = 0,
        .bytes_total = 39_013_826_034,
        .destination = "/Users/demo/.harness/models/muse-glimmer-1.5-30b-mlx-8bit",
    });
    try testing.expect(std.mem.indexOf(u8, note_8, "8-bit weights and the BF16 DFlash2 draft") != null);
    try testing.expect(std.mem.indexOf(u8, note_8, "about 39 GB") != null);
    try testing.expect(std.mem.indexOf(u8, note_8, "48 GB of unified memory") != null);
}
