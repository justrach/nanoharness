//! The file pane's image preview and its other non-text states, mounted
//! with synthetic engine replies (`ReadWorkspaceFile`, `ReadWorkspaceImage`)
//! and a synthetic picture from `fixtures/file-pane`.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const files = @import("app_files.zig");

/// 240 × 135, 503 bytes, drawn by a script: bars on a plain card.
const chart_png = @embedFile("fixtures/file-pane/synthetic-chart.png");

fn connect(h: *Harness, source: []const u8) !void {
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, source, .{});
    h.a.engine.state = .connected;
}

/// What the engine answers for a binary file at `path` and its picture.
fn imageReplies(path: []const u8, bytes: []const u8, mime: []const u8) ![]u8 {
    const enc = std.base64.standard.Encoder;
    const data = try testing.allocator.alloc(u8, enc.calcSize(bytes.len));
    defer testing.allocator.free(data);
    _ = enc.encode(data, bytes);
    return std.json.Stringify.valueAlloc(testing.allocator, .{
        .ReadWorkspaceFile = .{ .checkoutId = "checkout-synthetic", .path = path, .contentHash = "hash-synthetic", .size = bytes.len, .encoding = "binary", .readOnlyReason = "binary", .truncated = false },
        .ReadWorkspaceImage = .{ .checkoutId = "checkout-synthetic", .contentHash = "hash-synthetic", .mimeType = mime, .data = data, .nextOffset = bytes.len, .size = bytes.len, .done = true },
    }, .{});
}

fn sentParams(h: *Harness, method: []const u8) !?std.json.Parsed(std.json.Value) {
    var found: ?std.json.Parsed(std.json.Value) = null;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, method)) {
            if (found) |*old| old.deinit();
            found = parsed;
        } else parsed.deinit();
    }
    return found;
}

/// A picture drawn in the file pane (the harness's chats have none); not
/// an SVG icon, which is drawn as an image snapped to the pixel grid.
fn paneImage(h: *Harness) ?ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .image => |img| if (!img.snap and node.rect.x >= h.a.view.chrome.x + h.a.view.chrome.chat_width) return node.rect,
        else => {},
    };
    return null;
}

test "file pane image preview: an image opened from the transcript draws the picture, not a text editor reading binary" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const replies = try imageReplies("assets/07_end_card.png", chart_png, "image/png");
    defer testing.allocator.free(replies);
    try connect(&h, replies);
    files.openFile(&h.a, "assets/07_end_card.png");
    h.t.settle(1);
    _ = h.a.engine.pump();
    h.t.settle(1);

    // Main read the picture as text: the reason "binary" at the top and a
    // one-line gutter under it.
    try testing.expect(!h.t.hasText("binary"));
    const picture = paneImage(&h) orelse return error.NoPictureDrawn;
    // Smaller than the pane: drawn at its own size, never stretched.
    try testing.expectEqual(@as(f32, 240), picture.w);
    try testing.expectEqual(@as(f32, 135), picture.h);
    try testing.expect(h.t.hasText("240 × 135 · 503 bytes"));
    // Nothing to edit: no Save; Reload stays.
    try testing.expect(!h.t.hasText("Save file"));
    try testing.expect(h.t.hasText("Reload file"));

    // The picture comes the way the file did: the same chat, path and checkout.
    var call = (try sentParams(&h, "ReadWorkspaceImage")) orelse return error.NoImageRead;
    defer call.deinit();
    const params = call.value.object.get("params").?.object;
    try testing.expectEqualStrings("a", params.get("chatId").?.string);
    try testing.expectEqualStrings("assets/07_end_card.png", params.get("path").?.string);
    try testing.expectEqualStrings("checkout-synthetic", params.get("expectedCheckoutId").?.string);
    try testing.expectEqual(@as(i64, 0), params.get("offset").?.integer);
}

fn openSettled(h: *Harness, path: []const u8) void {
    files.openFile(&h.a, path);
    h.t.settle(1);
    _ = h.a.engine.pump();
    h.t.settle(1);
}

fn sentCount(h: *Harness, method: []const u8) !usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, method)) n += 1;
    }
    return n;
}

test "file pane binary preview: a file that is neither text nor a picture says it can't be previewed, with its size" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ReadWorkspaceFile":{"checkoutId":"checkout-synthetic","path":"build/archive.bin","contentHash":"hash-bin","size":2048,"encoding":"binary","readOnlyReason":"binary","truncated":false}}
    );
    openSettled(&h, "build/archive.bin");
    try testing.expect(h.t.hasText("Can't preview this file"));
    try testing.expect(h.t.hasText("2 KB"));
    // Not the text editor: no raw reason, no editor placeholder, no Save.
    try testing.expect(!h.t.hasText("binary"));
    try testing.expect(!h.t.hasText("Edit file…"));
    try testing.expect(!h.t.hasText("Save file"));
    try testing.expect(h.t.hasText("Reload file"));
    // Not a picture: its bytes are never asked for.
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "ReadWorkspaceImage"));
    try testing.expect(paneImage(&h) == null);
    const e = h.a.panels.tabs.items[h.a.panels.active].editor.?;
    try testing.expect(!e.editable and !e.save());
}

test "file pane image preview: limits, a damaged picture and a missing file each say what happened" {
    const Case = struct { path: []const u8, scene: []const u8, title: []const u8, detail: []const u8, image_reads: usize };
    const cases = [_]Case{
        // Past the engine's 8 MiB limit: said before anything is read.
        .{ .path = "huge.png", .scene =
        \\{"ReadWorkspaceFile":{"checkoutId":"c","path":"huge.png","size":9437184,"encoding":"unsupported","readOnlyReason":"tooLarge","truncated":true}}
        , .title = "Too large to preview", .detail = "9.4 MB · previews are limited to 8.4 MB", .image_reads = 0 },
        // The engine refuses the picture: its words, under the headline.
        .{ .path = "shot.png", .scene =
        \\{"ReadWorkspaceFile":{"checkoutId":"c","path":"shot.png","size":20,"encoding":"binary","readOnlyReason":"binary","truncated":false},"ReadWorkspaceImage":{"$err":"Image exceeds 8 MiB preview limit"}}
        , .title = "Couldn't load this image", .detail = "Image exceeds 8 MiB preview limit", .image_reads = 1 },
        // Named .png, holding something else.
        .{ .path = "fake.png", .scene =
        \\{"ReadWorkspaceFile":{"checkoutId":"c","path":"fake.png","size":4,"encoding":"binary","readOnlyReason":"binary","truncated":false},"ReadWorkspaceImage":{"checkoutId":"c","contentHash":"h","mimeType":"image/png","data":"AAECAw==","nextOffset":4,"size":4,"done":true}}
        , .title = "Couldn't load this image", .detail = "Its contents aren't an image this pane can draw.", .image_reads = 1 },
        // A zero-byte picture file: empty, not an empty editor.
        .{ .path = "blank.png", .scene =
        \\{"ReadWorkspaceFile":{"checkoutId":"c","path":"blank.png","text":"","contentHash":"h","size":0,"encoding":"utf8","lineEnding":"none","truncated":false}}
        , .title = "This image file is empty", .detail = "0 bytes", .image_reads = 0 },
        // Gone since the transcript named it.
        .{ .path = "gone.png", .scene =
        \\{"ReadWorkspaceFile":{"$err":"not found: file not found"}}
        , .title = "This file no longer exists", .detail = "not found: file not found", .image_reads = 0 },
        // A link the engine won't follow.
        .{ .path = "linked.png", .scene =
        \\{"ReadWorkspaceFile":{"checkoutId":"c","path":"linked.png","size":10,"encoding":"unsupported","readOnlyReason":"symlink","truncated":false}}
        , .title = "Can't preview this file", .detail = "This path is a symbolic link, so it isn't previewed.", .image_reads = 0 },
    };
    for (cases) |case| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        try connect(&h, case.scene);
        openSettled(&h, case.path);
        h.t.settle(0.5);
        if (!h.t.hasText(case.title) or !h.t.hasText(case.detail)) {
            std.debug.print("{s}: expected \"{s}\" / \"{s}\"\n", .{ case.path, case.title, case.detail });
            return error.MissingNotice;
        }
        try testing.expect(!h.t.hasText("Save file"));
        try testing.expect(!h.t.hasText("Edit file…"));
        try testing.expect(paneImage(&h) == null);
        try testing.expectEqual(case.image_reads, try sentCount(&h, "ReadWorkspaceImage"));
    }
}

test "file pane image preview: a picture in chunks names the first chunk's hash, and Reload reads it again" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const enc = std.base64.standard.Encoder;
    // Two chunks on a 3-byte boundary, so each is whole base64.
    const split = 300;
    var first: [enc.calcSize(split)]u8 = undefined;
    var rest: [enc.calcSize(chart_png.len - split)]u8 = undefined;
    _ = enc.encode(&first, chart_png[0..split]);
    _ = enc.encode(&rest, chart_png[split..]);
    const Chunk = struct { checkoutId: []const u8 = "checkout-synthetic", contentHash: []const u8 = "hash-picture", mimeType: []const u8 = "image/png", data: []const u8, nextOffset: usize, size: usize = chart_png.len, done: bool };
    const scene = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .ReadWorkspaceFile = .{ .checkoutId = "checkout-synthetic", .path = "art/chart.png", .contentHash = "hash-file", .size = chart_png.len, .encoding = "binary", .readOnlyReason = "binary", .truncated = false },
        .ReadWorkspaceImage = .{ .@"$seq" = [_]Chunk{
            .{ .data = &first, .nextOffset = split, .done = false },
            .{ .data = &rest, .nextOffset = chart_png.len, .done = true },
            // Reload starts again from the first chunk.
            .{ .data = &first, .nextOffset = split, .done = false },
            .{ .data = &rest, .nextOffset = chart_png.len, .done = true },
        } },
    }, .{});
    defer testing.allocator.free(scene);
    try connect(&h, scene);
    openSettled(&h, "art/chart.png");
    h.t.settle(0.5);
    try testing.expect(paneImage(&h) != null);
    try testing.expect(h.t.hasText("240 × 135 · 503 bytes"));
    try testing.expectEqual(@as(usize, 2), try sentCount(&h, "ReadWorkspaceImage"));
    {
        var call = (try sentParams(&h, "ReadWorkspaceImage")).?;
        defer call.deinit();
        const params = call.value.object.get("params").?.object;
        try testing.expectEqual(@as(i64, split), params.get("offset").?.integer);
        try testing.expectEqualStrings("hash-picture", params.get("expectedContentHash").?.string);
        try testing.expectEqualStrings("checkout-synthetic", params.get("expectedCheckoutId").?.string);
    }
    const e = h.a.panels.tabs.items[h.a.panels.active].editor.?;
    const generation = e.picture.generation;
    const reads = try sentCount(&h, "ReadWorkspaceFile");
    try h.t.clickText("Reload file");
    h.t.settle(0.5);
    _ = h.a.engine.pump();
    h.t.settle(0.5);
    try testing.expectEqual(reads + 1, try sentCount(&h, "ReadWorkspaceFile"));
    try testing.expectEqual(@as(usize, 4), try sentCount(&h, "ReadWorkspaceImage"));
    try testing.expect(e.picture.generation != generation);
    try testing.expect(paneImage(&h) != null);
    try testing.expect(h.t.hasText("240 × 135 · 503 bytes"));
}

test "file pane image preview: a picture larger than the pane is scaled down to fit with its proportions" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.t.resize(560, 520);
    const replies = try imageReplies("assets/chart.png", chart_png, "image/png");
    defer testing.allocator.free(replies);
    try connect(&h, replies);
    openSettled(&h, "assets/chart.png");
    h.t.settle(0.5);
    const r = paneImage(&h) orelse return error.NoPictureDrawn;
    try testing.expect(r.w < 240 and r.h < 135);
    try testing.expectApproxEqAbs(@as(f32, 240.0 / 135.0), r.w / r.h, 0.03);
    try testing.expect(h.t.hasText("240 × 135 · 503 bytes"));
}

test "file pane breadcrumb: a long path is shortened by whole segments, keeps its folder, and only then has a tooltip" {
    const short = "src/notes.png";
    const long = "video_x/work/exports/renders/final-cut/scenes/assets/07_end_card.png";
    for ([_][]const u8{ short, long }) |path| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.t.resize(1000, 700);
        const replies = try imageReplies(path, chart_png, "image/png");
        defer testing.allocator.free(replies);
        try connect(&h, replies);
        openSettled(&h, path);
        h.t.settle(0.5);
        // The file and its folder are always drawn whole, in the header row.
        const name = h.t.findText(std.fs.path.basename(path)) orelse return error.NoFileName;
        try testing.expect(h.t.hasText(std.fs.path.basename(std.fs.path.dirname(path).?)));
        // Rest on the path: the whole path shows only when some of it isn't drawn.
        h.t.moveTo(name.x + 2, name.y + name.h / 2);
        h.t.advance(1);
        h.t.settle(0.2);
        if (std.mem.eql(u8, path, short)) {
            try testing.expect(!h.t.hasText("…"));
            try testing.expect(h.t.tooltipText() == null);
            continue;
        }
        const ell = h.t.findText("…") orelse return error.NotShortened;
        try testing.expect(h.t.hasText("video_x"));
        // Every piece in the header row is a whole segment, "›" or "…".
        var pieces: usize = 0;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (@abs(node.rect.y - ell.y) < 2 and node.rect.x >= h.a.view.chrome.x + h.a.view.chrome.chat_width) {
                if (std.mem.eql(u8, tx.str, "›") or std.mem.eql(u8, tx.str, "…") or std.mem.eql(u8, tx.str, "Reload file")) continue;
                var whole = false;
                var it = std.mem.splitScalar(u8, path, '/');
                while (it.next()) |seg| whole = whole or std.mem.eql(u8, seg, tx.str);
                if (!whole) {
                    std.debug.print("header piece is not a whole segment: {s}\n", .{tx.str});
                    return error.SegmentCut;
                }
                pieces += 1;
            },
            else => {},
        };
        try testing.expect(pieces >= 3 and pieces < 8);
        try testing.expectEqualStrings(path, h.t.tooltipText() orelse return error.NoTooltip);
        // Hung below the header, clear of it.
        const tip_rect = h.t.tooltipRect() orelse return error.NoTooltip;
        try testing.expect(tip_rect.y >= name.y + name.h);
    }
}
