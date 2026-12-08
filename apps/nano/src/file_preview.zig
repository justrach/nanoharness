//! What the file pane shows for a workspace file that isn't text, and how it
//! lays the path and the picture out. Pure rules, so tests call them directly:
//! which surface a `ReadWorkspaceFile` answer gets (`route`), what a file's
//! bytes are (`classify`, by extension and magic bytes), where a picture goes
//! in the pane (`fitRect`), how a long path is shortened (`crumbPlan`), and
//! the caption's size (`sizeLabel`).
const std = @import("std");
const ui = @import("nanoui").ui;

/// The engine's `MAX_WORKSPACE_IMAGE_BYTES`: `ReadWorkspaceImage` refuses
/// a larger picture, so the pane says so before asking.
pub const max_image_bytes: u64 = 8 * 1024 * 1024;
/// `ReadWorkspaceImage` answers in base64 chunks of at most 384 KiB of
/// bytes each; a picture within `max_image_bytes` takes this many at most.
pub const max_image_chunks: usize = 64;

/// Picture formats the engine's `ReadWorkspaceImage` serves (its extension
/// list, `read_image_blocking`), less SVG, which is text and opens in the
/// editor.
pub const ImageFormat = enum {
    png,
    jpeg,
    gif,
    webp,
    bmp,
    tiff,
    ico,

    pub fn mime(f: ImageFormat) []const u8 {
        return switch (f) {
            .png => "image/png",
            .jpeg => "image/jpeg",
            .gif => "image/gif",
            .webp => "image/webp",
            .bmp => "image/bmp",
            .tiff => "image/tiff",
            .ico => "image/x-icon",
        };
    }
};

/// The picture format a path's extension names, case aside; null for any
/// other file (an SVG included).
pub fn imageFormatOfPath(path: []const u8) ?ImageFormat {
    const ext = std.fs.path.extension(std.fs.path.basename(path));
    if (ext.len < 2) return null;
    const names = [_]struct { []const u8, ImageFormat }{
        .{ "png", .png },   .{ "jpg", .jpeg }, .{ "jpeg", .jpeg }, .{ "gif", .gif },
        .{ "webp", .webp }, .{ "bmp", .bmp },  .{ "tif", .tiff },  .{ "tiff", .tiff },
        .{ "ico", .ico },
    };
    for (names) |n| if (std.ascii.eqlIgnoreCase(ext[1..], n[0])) return n[1];
    return null;
}

/// The picture format `bytes` start with, whatever the file is called.
pub fn sniff(bytes: []const u8) ?ImageFormat {
    const starts = std.mem.startsWith;
    if (starts(u8, bytes, "\x89PNG\r\n\x1a\n")) return .png;
    if (starts(u8, bytes, "\xff\xd8\xff")) return .jpeg;
    if (starts(u8, bytes, "GIF87a") or starts(u8, bytes, "GIF89a")) return .gif;
    if (bytes.len >= 12 and starts(u8, bytes, "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) return .webp;
    if (bytes.len >= 14 and starts(u8, bytes, "BM")) return .bmp;
    if (starts(u8, bytes, "II*\x00") or starts(u8, bytes, "MM\x00*")) return .tiff;
    // An icon directory: reserved 0, type 1, and at least one image.
    if (bytes.len >= 6 and starts(u8, bytes, "\x00\x00\x01\x00") and (bytes[4] != 0 or bytes[5] != 0)) return .ico;
    return null;
}

pub const Kind = enum {
    /// Readable text: the editor.
    text,
    /// A picture, by its own bytes.
    image,
    /// Nothing in it.
    empty,
    /// Anything else, a file named as a picture whose bytes aren't one
    /// included.
    binary,
};

/// What a file is, from its name and its bytes. The bytes decide: a PNG
/// called `.jpg` is a picture, and `.png` text isn't one.
pub fn classify(path: []const u8, bytes: []const u8) Kind {
    if (bytes.len == 0) return .empty;
    if (sniff(bytes) != null) return .image;
    // Named as a picture but not one: not text either, whatever it holds.
    if (imageFormatOfPath(path) != null) return .binary;
    if (std.mem.indexOfScalar(u8, bytes, 0) != null or !std.unicode.utf8ValidateSlice(bytes)) return .binary;
    return .text;
}

/// The pane's surface for a file, from what `ReadWorkspaceFile` said.
pub const Route = enum {
    /// The text editor (or Markdown preview).
    text,
    /// Ask `ReadWorkspaceImage` for the picture and draw it.
    image,
    /// A picture file with nothing in it.
    empty,
    /// Not text and not a picture this pane draws: "Can't preview this file".
    binary,
    /// Past the engine's preview limit.
    too_large,
    /// Not a regular file the engine reads (a link, a device, no permission).
    unavailable,
};

/// `has_text`: the read held text. `reason`: its `readOnlyReason`. `size`:
/// the file's bytes.
pub fn route(path: []const u8, has_text: bool, reason: ?[]const u8, size: u64) Route {
    const picture = imageFormatOfPath(path) != null;
    const eq = std.mem.eql;
    const why = reason orelse "";
    if (eq(u8, why, "symlink") or eq(u8, why, "notRegularFile") or eq(u8, why, "permissionDenied")) return .unavailable;
    if (picture and size == 0) return .empty;
    if (has_text) return .text;
    if (picture) return if (size > max_image_bytes) .too_large else .image;
    if (eq(u8, why, "tooLarge")) return .too_large;
    return .binary;
}

/// What the pane says for a file it can't read (`Route.unavailable`).
pub fn unavailableMessage(reason: ?[]const u8) []const u8 {
    const why = reason orelse "";
    if (std.mem.eql(u8, why, "symlink")) return "This path is a symbolic link, so it isn't previewed.";
    if (std.mem.eql(u8, why, "notRegularFile")) return "This path isn't a regular file.";
    if (std.mem.eql(u8, why, "permissionDenied")) return "This file can't be read: permission denied.";
    return "This file can't be shown.";
}

/// The headline for a read the engine refused: a missing file says so.
pub fn readFailureTitle(err: []const u8) []const u8 {
    if (containsIgnoreCase(err, "not found") or containsIgnoreCase(err, "no such file")) return "This file no longer exists";
    return "Couldn't read this file";
}

fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len > haystack.len) return false;
    for (0..haystack.len - needle.len + 1) |i| if (std.ascii.eqlIgnoreCase(haystack[i..][0..needle.len], needle)) return true;
    return false;
}

/// Where a picture of `natural` pixels goes in `box`: as large as fits with
/// its proportions kept, never past one point a pixel, centred, on whole
/// points. A box or picture with no area gets an empty rect at the box's
/// middle.
pub fn fitRect(natural: ui.Size, box: ui.Rect) ui.Rect {
    const mid: ui.Rect = .{ .x = box.x + @max(0, box.w) / 2, .y = box.y + @max(0, box.h) / 2, .w = 0, .h = 0 };
    if (!(natural.w > 0 and natural.h > 0 and box.w >= 1 and box.h >= 1)) return mid;
    const s = @min(1, @min(box.w / natural.w, box.h / natural.h));
    const w = std.math.clamp(@floor(natural.w * s), 1, @floor(box.w));
    const h = std.math.clamp(@floor(natural.h * s), 1, @floor(box.h));
    return .{ .x = box.x + @floor((box.w - w) / 2), .y = box.y + @floor((box.h - h) / 2), .w = w, .h = h };
}

/// Which of a path's segments the header shows: the first `head`, then an
/// ellipsis when `elided`, then the last `tail`. Shortened in the middle by
/// whole segments; the file and its folder always stay. `cut`: even those
/// two don't fit whole, so they are cut to `parent_max` and `file_max`.
pub const CrumbPlan = struct {
    head: usize,
    tail: usize,
    elided: bool,
    cut: bool = false,
    parent_max: f32 = std.math.inf(f32),
    file_max: f32 = std.math.inf(f32),

    /// Whether segment `i` of `n` is drawn.
    pub fn shows(p: CrumbPlan, i: usize, n: usize) bool {
        return i < p.head or i + p.tail >= n;
    }
};

/// The least a cut folder name keeps, so "…" plus a letter or two still
/// reads as a folder.
pub const min_cut_parent: f32 = 28;

/// `widths`: each segment's drawn width. `sep`: what goes between two
/// pieces (the gaps and "›"). `ellipsis`: the "…" piece. `avail`: the room.
pub fn crumbPlan(widths: []const f32, sep: f32, ellipsis: f32, avail: f32) CrumbPlan {
    const n = widths.len;
    if (n == 0) return .{ .head = 0, .tail = 0, .elided = false };
    if (span(widths, n, 0, sep, ellipsis) <= avail) return .{ .head = n, .tail = 0, .elided = false };
    const keep = @min(n, 2);
    var plan: CrumbPlan = .{ .head = 0, .tail = keep, .elided = n > keep };
    if (span(widths, plan.head, plan.tail, sep, ellipsis) > avail) {
        // The folder and the file alone are too wide: the file keeps what
        // it can, the folder (when there is one) the rest, at least a little.
        plan.cut = true;
        var room = avail;
        if (plan.elided) room -= ellipsis + sep;
        if (keep == 2) {
            room -= sep;
            const file = widths[n - 1];
            const parent_room = @max(min_cut_parent, room - file);
            plan.parent_max = @max(0, @min(widths[n - 2], parent_room));
            plan.file_max = @max(0, room - plan.parent_max);
        } else plan.file_max = @max(0, room);
        return plan;
    }
    // The root first, for where the path starts; then folders nearest the
    // file, then more from the root, while they fit.
    if (fits(widths, plan.head + 1, plan.tail, sep, ellipsis, avail)) plan.head += 1;
    while (plan.head + plan.tail < n and fits(widths, plan.head, plan.tail + 1, sep, ellipsis, avail)) plan.tail += 1;
    while (plan.head + plan.tail < n and fits(widths, plan.head + 1, plan.tail, sep, ellipsis, avail)) plan.head += 1;
    plan.elided = plan.head + plan.tail < n;
    return plan;
}

fn fits(widths: []const f32, head: usize, tail: usize, sep: f32, ellipsis: f32, avail: f32) bool {
    if (head + tail > widths.len) return false;
    return span(widths, head, tail, sep, ellipsis) <= avail;
}

/// The width of `head` segments, "…" when some are left out, and `tail`.
fn span(widths: []const f32, head: usize, tail: usize, sep: f32, ellipsis: f32) f32 {
    const n = widths.len;
    var w: f32 = 0;
    var pieces: usize = 0;
    for (widths, 0..) |x, i| if (i < head or i + tail >= n) {
        w += x;
        pieces += 1;
    };
    if (pieces < n) {
        w += ellipsis;
        pieces += 1;
    }
    if (pieces > 1) w += sep * @as(f32, @floatFromInt(pieces - 1));
    return w;
}

/// A file's size as Finder says it: "1 byte", "503 bytes", "284 KB", "1.2 MB".
pub fn sizeLabel(buf: []u8, bytes: u64) []const u8 {
    if (bytes == 1) return "1 byte";
    if (bytes < 1000) return std.fmt.bufPrint(buf, "{d} bytes", .{bytes}) catch "";
    if (bytes < 999_500) return std.fmt.bufPrint(buf, "{d} KB", .{(bytes + 500) / 1000}) catch "";
    const mb = @as(f64, @floatFromInt(bytes)) / 1_000_000;
    if (mb < 999.95) return std.fmt.bufPrint(buf, "{d:.1} MB", .{mb}) catch "";
    return std.fmt.bufPrint(buf, "{d:.1} GB", .{mb / 1000}) catch "";
}

/// The caption under a picture: "1920 × 1080 · 284 KB".
pub fn caption(buf: []u8, width: u32, height: u32, bytes: u64) []const u8 {
    var size_buf: [32]u8 = undefined;
    return std.fmt.bufPrint(buf, "{d} × {d} · {s}", .{ width, height, sizeLabel(&size_buf, bytes) }) catch "";
}

/// A picture's size in pixels from its header alone, without decoding:
/// PNG, JPEG, GIF, WebP and BMP. Null for anything else or a header that
/// doesn't say.
/// A picture's pixel size, as its header gives it.
pub const PixelSize = struct { w: u32, h: u32 };

pub fn pixelSize(bytes: []const u8) ?PixelSize {
    const fmt = sniff(bytes) orelse return null;
    const be = std.mem.readInt;
    switch (fmt) {
        .png => {
            if (bytes.len < 24 or !std.mem.eql(u8, bytes[12..16], "IHDR")) return null;
            return nonzero(be(u32, bytes[16..20], .big), be(u32, bytes[20..24], .big));
        },
        .gif => {
            if (bytes.len < 10) return null;
            return nonzero(be(u16, bytes[6..8], .little), be(u16, bytes[8..10], .little));
        },
        .bmp => {
            if (bytes.len < 26) return null;
            const w = be(i32, bytes[18..22], .little);
            const h = be(i32, bytes[22..26], .little);
            return nonzero(@abs(w), @abs(h));
        },
        .webp => {
            if (bytes.len < 30) return null;
            const chunk = bytes[12..16];
            if (std.mem.eql(u8, chunk, "VP8X")) {
                const w = @as(u32, be(u24, bytes[24..27], .little)) + 1;
                const h = @as(u32, be(u24, bytes[27..30], .little)) + 1;
                return nonzero(w, h);
            }
            if (std.mem.eql(u8, chunk, "VP8L")) {
                if (bytes[20] != 0x2f) return null;
                const v = be(u32, bytes[21..25], .little);
                return nonzero((v & 0x3fff) + 1, ((v >> 14) & 0x3fff) + 1);
            }
            if (std.mem.eql(u8, chunk, "VP8 ")) {
                if (!std.mem.eql(u8, bytes[23..26], "\x9d\x01\x2a")) return null;
                return nonzero(be(u16, bytes[26..28], .little) & 0x3fff, be(u16, bytes[28..30], .little) & 0x3fff);
            }
            return null;
        },
        .jpeg => {
            // Walk the markers to the first start-of-frame.
            var i: usize = 2;
            while (i + 4 <= bytes.len) {
                if (bytes[i] != 0xff) return null;
                const marker = bytes[i + 1];
                if (marker == 0xff) {
                    i += 1;
                    continue;
                }
                if (marker == 0xd8 or marker == 0x01 or (marker >= 0xd0 and marker <= 0xd7)) {
                    i += 2;
                    continue;
                }
                const len = be(u16, bytes[i + 2 ..][0..2], .big);
                const sof = marker >= 0xc0 and marker <= 0xcf and marker != 0xc4 and marker != 0xc8 and marker != 0xcc;
                if (sof) {
                    if (i + 9 > bytes.len) return null;
                    return nonzero(be(u16, bytes[i + 7 ..][0..2], .big), be(u16, bytes[i + 5 ..][0..2], .big));
                }
                if (len < 2) return null;
                i += 2 + len;
            }
            return null;
        },
        .tiff, .ico => return null,
    }
}

fn nonzero(w: u32, h: u32) ?PixelSize {
    return if (w > 0 and h > 0) .{ .w = w, .h = h } else null;
}

const t = std.testing;

test "file preview classify: by magic bytes first, the extension only when the bytes aren't a picture" {
    const png = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR";
    const jpeg = "\xff\xd8\xff\xe0\x00\x10JFIF\x00";
    const gif = "GIF89a\x01\x00\x01\x00";
    const webp = "RIFF\x24\x00\x00\x00WEBPVP8 ";
    try t.expectEqual(Kind.image, classify("a/chart.png", png));
    try t.expectEqual(Kind.image, classify("photo.JPG", jpeg));
    try t.expectEqual(Kind.image, classify("anim.gif", gif));
    try t.expectEqual(Kind.image, classify("still.webp", webp));
    // Wrong extension: the bytes win both ways.
    try t.expectEqual(Kind.image, classify("misnamed.jpg", png));
    try t.expectEqual(Kind.image, classify("export.dat", png));
    try t.expectEqual(ImageFormat.png, sniff(png).?);
    try t.expectEqual(ImageFormat.jpeg, sniff(jpeg).?);
    try t.expectEqual(ImageFormat.webp, sniff(webp).?);
    try t.expectEqual(ImageFormat.tiff, sniff("II*\x00\x08\x00").?);
    try t.expectEqual(ImageFormat.ico, sniff("\x00\x00\x01\x00\x01\x00").?);
    // Named as a picture, holding something else: not a picture, not text.
    try t.expectEqual(Kind.binary, classify("fake.png", "just some text"));
    try t.expectEqual(Kind.binary, classify("fake.png", "\x00\x01\x02\x03"));
    // RIFF that isn't WebP (a WAV) is no picture.
    try t.expect(sniff("RIFF\x24\x00\x00\x00WAVEfmt ") == null);
    try t.expectEqual(Kind.binary, classify("sound.wav", "RIFF\x24\x00\x00\x00WAVEfmt \x00"));
    // Zero bytes is empty, whatever it's called.
    try t.expectEqual(Kind.empty, classify("blank.png", ""));
    try t.expectEqual(Kind.empty, classify("blank.txt", ""));
    try t.expectEqual(Kind.text, classify("notes.txt", "plain words\n"));
    try t.expectEqual(Kind.binary, classify("archive.bin", "PK\x03\x04\x00\x00"));
    try t.expectEqual(Kind.binary, classify("latin1.txt", "caf\xe9"));
}

test "file preview imageFormatOfPath: the engine's picture extensions, SVG left to the editor" {
    try t.expectEqual(ImageFormat.png, imageFormatOfPath("assets/07_end_card.png").?);
    try t.expectEqual(ImageFormat.jpeg, imageFormatOfPath("a/b/photo.JPEG").?);
    try t.expectEqual(ImageFormat.tiff, imageFormatOfPath("scan.tif").?);
    try t.expectEqual(ImageFormat.ico, imageFormatOfPath("favicon.ico").?);
    try t.expect(imageFormatOfPath("logo.svg") == null);
    try t.expect(imageFormatOfPath("png") == null);
    try t.expect(imageFormatOfPath(".png") == null);
    try t.expect(imageFormatOfPath("folder.png/notes.txt") == null);
    try t.expectEqualStrings("image/webp", ImageFormat.webp.mime());
}

test "file preview route: a ReadWorkspaceFile answer picks the pane's surface" {
    // The bug: a PNG read as binary went to the text editor.
    try t.expectEqual(Route.image, route("assets/07_end_card.png", false, "binary", 503));
    try t.expectEqual(Route.image, route("photo.jpg", false, "unsupportedEncoding", 4096));
    try t.expectEqual(Route.too_large, route("huge.png", false, "tooLarge", max_image_bytes + 1));
    try t.expectEqual(Route.image, route("edge.png", false, "binary", max_image_bytes));
    // A zero-byte picture file: empty, not an empty editor.
    try t.expectEqual(Route.empty, route("blank.png", true, null, 0));
    // A zero-byte text file stays an editable text file.
    try t.expectEqual(Route.text, route("blank.txt", true, null, 0));
    try t.expectEqual(Route.text, route("notes.txt", true, null, 12));
    try t.expectEqual(Route.text, route("notes.txt", true, "mixedLineEndings", 12));
    try t.expectEqual(Route.binary, route("archive.bin", false, "binary", 2048));
    try t.expectEqual(Route.binary, route("latin1.txt", false, "unsupportedEncoding", 10));
    try t.expectEqual(Route.too_large, route("dump.log", false, "tooLarge", 9 << 20));
    try t.expectEqual(Route.unavailable, route("link.png", false, "symlink", 10));
    try t.expectEqual(Route.unavailable, route("fifo", false, "notRegularFile", 0));
    try t.expectEqual(Route.unavailable, route("secret.png", false, "permissionDenied", 10));
    try t.expectEqualStrings("This path is a symbolic link, so it isn't previewed.", unavailableMessage("symlink"));
    try t.expectEqualStrings("This file no longer exists", readFailureTitle("file not found"));
    try t.expectEqualStrings("Couldn't read this file", readFailureTitle("Workspace changed before image read"));
}

test "file preview fitRect: scaled down to fit, proportions kept, never past 1:1, centred" {
    const pane: ui.Rect = .{ .x = 100, .y = 50, .w = 400, .h = 300 };
    // Wide: the width decides.
    const wide = fitRect(.{ .w = 1920, .h = 1080 }, pane);
    try t.expectEqual(@as(f32, 400), wide.w);
    try t.expectEqual(@as(f32, 225), wide.h);
    try t.expectEqual(@as(f32, 100), wide.x);
    try t.expectEqual(@as(f32, 50 + 37), wide.y);
    // Tall: the height decides.
    const tall = fitRect(.{ .w = 1000, .h = 3000 }, pane);
    try t.expectEqual(@as(f32, 100), tall.w);
    try t.expectEqual(@as(f32, 300), tall.h);
    try t.expectEqual(@as(f32, 100 + 150), tall.x);
    try t.expectEqual(@as(f32, 50), tall.y);
    // Tiny: its own size, in the middle, not blown up.
    const tiny = fitRect(.{ .w = 16, .h = 16 }, pane);
    try t.expectEqual(@as(f32, 16), tiny.w);
    try t.expectEqual(@as(f32, 16), tiny.h);
    try t.expectEqual(@as(f32, 100 + 192), tiny.x);
    try t.expectEqual(@as(f32, 50 + 142), tiny.y);
    // Exactly the pane: 1:1.
    const exact = fitRect(.{ .w = 400, .h = 300 }, pane);
    try t.expectEqual(pane, exact);
    // A one-pixel-tall strip keeps at least a point.
    const strip = fitRect(.{ .w = 8000, .h = 1 }, pane);
    try t.expectEqual(@as(f32, 400), strip.w);
    try t.expectEqual(@as(f32, 1), strip.h);
    // No room, or no picture: nothing drawn, no division by zero.
    const none = fitRect(.{ .w = 1920, .h = 1080 }, .{ .x = 10, .y = 20, .w = 0, .h = 0 });
    try t.expectEqual(@as(f32, 0), none.w);
    try t.expectEqual(@as(f32, 0), none.h);
    try t.expectEqual(@as(f32, 10), none.x);
    const negative = fitRect(.{ .w = 10, .h = 10 }, .{ .x = 0, .y = 0, .w = -5, .h = 40 });
    try t.expectEqual(@as(f32, 0), negative.w);
    const empty = fitRect(.{ .w = 0, .h = 0 }, pane);
    try t.expectEqual(@as(f32, 0), empty.w);
}

test "file preview crumbPlan: shortened in the middle by whole segments, the folder and file always kept" {
    // "video_x › work › exports › renders › 07_end_card.png" as widths.
    const w = [_]f32{ 50, 30, 50, 55, 100 };
    const sep: f32 = 16; // gap, "›", gap
    const ell: f32 = 10;
    const all = 50 + 30 + 50 + 55 + 100 + 4 * sep;
    // Room for everything: everything.
    const full = crumbPlan(&w, sep, ell, all);
    try t.expectEqual(@as(usize, 5), full.head);
    try t.expect(!full.elided and !full.cut);
    for (0..5) |i| try t.expect(full.shows(i, 5));
    // A little less: one folder goes, from the middle, never half of one.
    const one_less = crumbPlan(&w, sep, ell, all - 1);
    try t.expect(one_less.elided and !one_less.cut);
    try t.expectEqual(@as(usize, 1), one_less.head);
    try t.expectEqual(@as(usize, 3), one_less.tail);
    try t.expect(one_less.shows(0, 5) and !one_less.shows(1, 5) and one_less.shows(2, 5));
    // Narrower: root, "…", folder, file.
    const narrow = crumbPlan(&w, sep, ell, 50 + ell + 55 + 100 + 3 * sep);
    try t.expectEqual(@as(usize, 1), narrow.head);
    try t.expectEqual(@as(usize, 2), narrow.tail);
    try t.expect(narrow.elided and !narrow.cut);
    // Narrower still: "…", folder, file; the root goes before the folder.
    const tight = crumbPlan(&w, sep, ell, ell + 55 + 100 + 2 * sep);
    try t.expectEqual(@as(usize, 0), tight.head);
    try t.expectEqual(@as(usize, 2), tight.tail);
    try t.expect(tight.elided and !tight.cut);
    try t.expect(tight.shows(3, 5) and tight.shows(4, 5) and !tight.shows(0, 5));
    // Too narrow for the folder and file whole: both kept, cut, the file
    // keeping its name first and the folder at least a little.
    const cut = crumbPlan(&w, sep, ell, 150);
    try t.expect(cut.cut and cut.elided);
    try t.expectEqual(@as(usize, 2), cut.tail);
    try t.expect(cut.parent_max >= min_cut_parent - 0.001);
    try t.expectApproxEqAbs(@as(f32, 150 - ell - 2 * sep), cut.parent_max + cut.file_max, 0.001);
    try t.expect(cut.file_max <= 100);
    // A file at the root alone, too long: only then is it cut.
    const lone = crumbPlan(&[_]f32{300}, sep, ell, 120);
    try t.expect(lone.cut and !lone.elided);
    try t.expectEqual(@as(f32, 120), lone.file_max);
    // Two segments never elide: nothing between them to leave out.
    const pair = crumbPlan(&[_]f32{ 40, 60 }, sep, ell, 200);
    try t.expectEqual(@as(usize, 2), pair.head);
    try t.expect(!pair.elided);
    try t.expectEqual(@as(usize, 0), crumbPlan(&.{}, sep, ell, 100).head);
}

test "file preview caption: pixel size and Finder-style bytes" {
    var buf: [64]u8 = undefined;
    try t.expectEqualStrings("1 byte", sizeLabel(&buf, 1));
    try t.expectEqualStrings("0 bytes", sizeLabel(&buf, 0));
    try t.expectEqualStrings("503 bytes", sizeLabel(&buf, 503));
    try t.expectEqualStrings("284 KB", sizeLabel(&buf, 284_123));
    try t.expectEqualStrings("1.0 MB", sizeLabel(&buf, 999_600));
    try t.expectEqualStrings("8.4 MB", sizeLabel(&buf, max_image_bytes));
    try t.expectEqualStrings("1920 × 1080 · 284 KB", caption(&buf, 1920, 1080, 284_000));
}

test "file preview pixelSize: a header's own size, without decoding" {
    // The repository's synthetic pictures.
    const fixture = @embedFile("reply-image-fixture.png");
    const s1 = pixelSize(fixture).?;
    try t.expectEqual(@as(u32, 240), s1.w);
    try t.expectEqual(@as(u32, 120), s1.h);
    const huge = @embedFile("huge-dimension-fixture.png");
    const s2 = pixelSize(huge).?;
    try t.expectEqual(@as(u32, 8192), s2.w);
    try t.expectEqual(@as(u32, 8192), s2.h);
    // Hand-made headers.
    const gif = "GIF89a\x40\x01\xf0\x00";
    try t.expectEqual(@as(u32, 320), pixelSize(gif).?.w);
    try t.expectEqual(@as(u32, 240), pixelSize(gif).?.h);
    var bmp: [26]u8 = @splat(0);
    bmp[0] = 'B';
    bmp[1] = 'M';
    std.mem.writeInt(i32, bmp[18..22], 5000, .little);
    std.mem.writeInt(i32, bmp[22..26], -300, .little); // top-down
    try t.expectEqual(@as(u32, 5000), pixelSize(&bmp).?.w);
    try t.expectEqual(@as(u32, 300), pixelSize(&bmp).?.h);
    // A JPEG with an APP0 segment before its baseline frame.
    const jpeg = "\xff\xd8\xff\xe0\x00\x04ab\xff\xc0\x00\x11\x08\x10\x00\x20\x00\x03";
    try t.expectEqual(@as(u32, 8192), pixelSize(jpeg).?.w);
    try t.expectEqual(@as(u32, 4096), pixelSize(jpeg).?.h);
    var webp: [30]u8 = @splat(0);
    @memcpy(webp[0..4], "RIFF");
    @memcpy(webp[8..16], "WEBPVP8X");
    std.mem.writeInt(u24, webp[24..27], 4999, .little);
    std.mem.writeInt(u24, webp[27..30], 99, .little);
    try t.expectEqual(@as(u32, 5000), pixelSize(&webp).?.w);
    try t.expectEqual(@as(u32, 100), pixelSize(&webp).?.h);
    // Not a picture, a cut header, a zero size: nothing.
    try t.expect(pixelSize("synthetic bytes that are not a picture") == null);
    try t.expect(pixelSize(fixture[0..20]) == null);
    try t.expect(pixelSize("GIF89a\x00\x00\x10\x00") == null);
    try t.expect(pixelSize("\xff\xd8\xff\xe0\x00") == null);
}
