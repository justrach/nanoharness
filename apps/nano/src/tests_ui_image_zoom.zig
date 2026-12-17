//! An inline picture enlarged in place, over the real window (nanoui's
//! Tester and view.zig): a press on a row's thumbnail or on its inline
//! picture grows the picture out of where it sits over a scrim, and every
//! way out shrinks it back. Synthetic wire data, a made-up 240 × 120
//! picture and a scene engine only. Plan: docs/test-plans/inline-image-zoom.md
//! (IZ-U, IZ-F, IZ-S and IZ-T rows).
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const zoom = @import("image_zoom.zig");
const zv = @import("view_image_zoom.zig");
const testing = std.testing;
const none = std.math.maxInt(u32);

const fixture_png = @embedFile("reply-image-fixture.png");

/// A finished turn: two pictures read, a source read and a command.
const doc =
    \\{"reset":[{"id":"prompt","role":"user","parts":[{"id":"text","kind":"text","text":"Check the synthetic diagrams"}]},
    \\{"id":"reply","role":"assistant","status":"complete","durationMs":3000,"parts":[
    \\ {"id":"shot","kind":"tool","call":{"kind":"readFile","path":"assets/synthetic-diagram.png"},"resolved":true,"output":"[synthetic image]"},
    \\ {"id":"flow","kind":"tool","call":{"kind":"readFile","path":"assets/synthetic-flow.png"},"resolved":true,"output":"[synthetic image]"},
    \\ {"id":"source","kind":"tool","call":{"kind":"readFile","path":"src/parser.zig"},"resolved":true,"output":"fn parse() void {}"},
    \\ {"id":"tests","kind":"tool","call":{"kind":"exec","command":"zig build test"},"resolved":true,"output":"48 passed; 0 failed"},
    \\ {"id":"answer","kind":"text","text":"The synthetic diagrams are checked."}]}]}
;
const group_key = "synthetic/reply/shot";
const shot_detail = "detail/synthetic/reply/shot";
const shot_name = "synthetic-diagram.png";
const flow_name = "synthetic-flow.png";

const Reply = enum { fixture, refused };

const Options = struct {
    dark: bool = true,
    reply: Reply = .fixture,
    width: f32 = 1200,
    height: f32 = 800,
};

const Fixture = struct {
    a: App,
    t: ui.Tester,
    dark: bool,

    fn init(f: *Fixture, o: Options) !void {
        theme.registerFonts();
        f.a = .init(testing.allocator, testing.io, 1);
        f.dark = o.dark;
        f.a.offscreen = true;
        f.a.dark = o.dark;
        f.a.settings.set(.transcript_compact_mode, false);
        f.a.device_id = try f.a.gpa.dupe(u8, "synthetic-device");
        try f.reply(o.reply);
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic","deviceId":"synthetic-device","title":"Synthetic diagrams","cwd":"/synthetic","archived":false,"config":{"harness":"graff","model":"synthetic-model"}}]
        , .{});
        defer chats.deinit();
        try f.a.chats.replace(chats.value);
        f.a.openChat("synthetic", null);
        try f.apply();
        try f.t.init(testing.allocator, .init(&f.a, @import("view.zig").view), .{ .width = o.width, .height = o.height, .dark = o.dark });
        f.t.settle(1);
        _ = f.a.engine.pump();
        f.t.settle(1);
        f.a.view.toggleGroup(f.a.gpa, group_key, false);
        f.t.settle(1);
        _ = f.a.engine.pump();
        f.t.settle(1);
    }

    fn deinit(f: *Fixture) void {
        f.t.deinit();
        f.a.deinit();
    }

    fn apply(f: *Fixture) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try f.a.transcript.apply(parsed.value);
    }

    fn reply(f: *Fixture, kind: Reply) !void {
        const gpa = f.a.gpa;
        const text = switch (kind) {
            .refused => try gpa.dupe(u8,
                \\{"ReadAttachmentChunk":{"$err":"Synthetic file is gone"}}
            ),
            .fixture => blk: {
                const encoded = try gpa.alloc(u8, std.base64.standard.Encoder.calcSize(fixture_png.len));
                defer gpa.free(encoded);
                _ = std.base64.standard.Encoder.encode(encoded, fixture_png);
                break :blk try std.json.Stringify.valueAlloc(gpa, .{ .ReadAttachmentChunk = .{ .mimeType = "image/png", .data = encoded, .done = true, .nextOffset = encoded.len } }, .{});
            },
        };
        defer gpa.free(text);
        f.a.engine.scene = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        f.a.engine.state = .connected;
    }

    fn node(f: *Fixture, i: u32) *@typeInfo(@FieldType(@FieldType(ui.Context, "nodes"), "items")).pointer.child {
        return f.t.ctx.node(i);
    }

    fn window(f: *Fixture) ui.Rect {
        return .{ .x = 0, .y = 0, .w = f.t.size.w, .h = f.t.size.h };
    }

    fn state(f: *Fixture) *zv.State {
        return &f.a.view.image_zoom;
    }
};

/// The path of the picture the viewer shows.
fn shownPath(f: *Fixture) ?[]const u8 {
    const im = f.a.attachments.images.preview orelse return null;
    return im.path;
}

/// The accessible control named exactly `label`.
fn button(f: *Fixture, label: []const u8) ?ui.A11yItem {
    for (f.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return item;
    return null;
}

fn pressButton(f: *Fixture, label: []const u8) !void {
    const item = button(f, label) orelse {
        std.debug.print("no control named \"{s}\"\n", .{label});
        return error.ControlMissing;
    };
    press(f, f.node(item.node_index).rect);
}

fn centerY(r: ui.Rect) f32 {
    return r.y + r.h / 2;
}

fn center(r: ui.Rect) ui.Point {
    return .{ .x = r.x + r.w / 2, .y = r.y + r.h / 2 };
}

fn near(a: ui.Rect, b: ui.Rect, tol: f32) bool {
    return @abs(a.x - b.x) <= tol and @abs(a.y - b.y) <= tol and @abs(a.w - b.w) <= tol and @abs(a.h - b.h) <= tol;
}

fn inside(outer: ui.Rect, inner: ui.Rect) bool {
    return inner.x >= outer.x - 0.5 and inner.y >= outer.y - 0.5 and
        inner.x + inner.w <= outer.x + outer.w + 0.5 and inner.y + inner.h <= outer.y + outer.h + 0.5;
}

fn over(fg: ui.Color, bg: ui.Color) ui.Color {
    return .{ .r = fg.r * fg.a + bg.r * (1 - fg.a), .g = fg.g * fg.a + bg.g * (1 - fg.a), .b = fg.b * fg.a + bg.b * (1 - fg.a), .a = 1 };
}

/// The text node that starts with `s`.
fn textNode(f: *Fixture, s: []const u8) ?u32 {
    for (f.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, s) and n.rect.w > 0) return @intCast(i),
        else => {},
    };
    return null;
}

/// The text node drawn exactly `s` inside `r`.
fn textInside(f: *Fixture, s: []const u8, r: ui.Rect) ?u32 {
    for (f.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s) and n.rect.w > 0 and inside(r, n.rect)) return @intCast(i),
        else => {},
    };
    return null;
}

/// Raster pictures (not SVG icons) of about `w` × `h`, in drawing order.
fn rasters(f: *Fixture, w: f32, h: f32, out: []u32) []u32 {
    var n: usize = 0;
    for (f.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .image => |img| if (!img.snap and img.source == .encoded and !std.mem.startsWith(u8, img.source.encoded, "<svg") and
            @abs(node.rect.w - w) < 0.6 and @abs(node.rect.h - h) < 0.6 and n < out.len)
        {
            out[n] = @intCast(i);
            n += 1;
        },
        else => {},
    };
    return out[0..n];
}

/// The thumbnail on the row whose file name is `name`.
fn thumbOf(f: *Fixture, name: []const u8) !ui.Rect {
    const label = f.node(textNode(f, name) orelse return error.RowMissing).rect;
    var buf: [8]u32 = undefined;
    for (rasters(f, 44, 28, &buf)) |i| {
        const r = f.node(i).rect;
        if (@abs(centerY(r) - centerY(label)) < 4) return r;
    }
    return error.ThumbnailMissing;
}

/// The row's inline picture (the fixture at 1:1).
fn inlinePicture(f: *Fixture) !ui.Rect {
    var buf: [8]u32 = undefined;
    for (rasters(f, 240, 120, &buf)) |i| {
        const r = f.node(i).rect;
        if (f.state().drawn.image) |d| if (near(d, r, 0.5)) continue;
        return r;
    }
    return error.InlinePictureMissing;
}

/// The innermost interactive box around `r` (the control a press reaches).
fn controlAround(f: *Fixture, r: ui.Rect) ?u32 {
    var best: ?u32 = null;
    for (f.t.ctx.nodes.items, 0..) |n, i| if (n.interactive and inside(n.rect, r)) {
        if (best == null or n.rect.w * n.rect.h < f.node(best.?).rect.w * f.node(best.?).rect.h) best = @intCast(i);
    };
    return best;
}

/// Clicks the verb on the row of `name`: the row's own control.
fn toggleRow(f: *Fixture, name: []const u8) !void {
    const label = f.node(textNode(f, name) orelse return error.RowMissing).rect;
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "Read") and @abs(centerY(n.rect) - centerY(label)) < 3 and n.rect.x < label.x) {
            f.t.click(n.rect.x + n.rect.w / 2, centerY(n.rect));
            f.t.settle(1);
            return;
        },
        else => {},
    };
    return error.VerbMissing;
}

fn press(f: *Fixture, r: ui.Rect) void {
    const p = center(r);
    f.t.click(p.x, p.y);
}

/// Opens the zoom from `name`'s thumbnail and lets it land.
fn openFromThumb(f: *Fixture, name: []const u8) !void {
    press(f, try thumbOf(f, name));
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
    try testing.expectEqual(zoom.Phase.open, f.state().motion.phase);
}

fn expectClosed(f: *Fixture) !void {
    f.t.settle(1);
    try testing.expect(!zv.visible(&f.a));
    try testing.expectEqual(zoom.Phase.closed, f.state().motion.phase);
    try testing.expect(f.state().drawn.image == null);
    try testing.expect(f.state().drawn.scrim == null);
}

/// The rows' rects, to show nothing behind the overlay moved.
fn rowRects(f: *Fixture, out: *[4]ui.Rect) !void {
    for ([_][]const u8{ shot_name, flow_name, "parser.zig", "zig build test" }, 0..) |name, i| {
        out[i] = f.node(textNode(f, name) orelse return error.RowMissing).rect;
    }
}

const fixture_natural: zoom.Size = .{ .w = 240, .h = 120 };

// ---------------------------------------------------------------- UI tree

test "image zoom ui pressing the inline picture enlarges it over the window, not in the side pane" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .dark = dark });
        defer f.deinit();
        try toggleRow(&f, shot_name);
        try testing.expect(f.a.view.groupOpen(shot_detail, false));
        press(&f, try inlinePicture(&f));
        f.t.settle(1);
        try testing.expect(zv.visible(&f.a));
        try testing.expect(!f.a.panels.host_open);
        const d = f.state().drawn;
        // A small picture at its natural size, centred in the window.
        try testing.expect(near(zoom.targetRect(fixture_natural, f.window()), d.image orelse return error.NoImage, 0.5));
        try testing.expect(near(f.window(), d.scrim orelse return error.NoScrim, 0.5));
        // The row stays open behind it.
        try testing.expect(f.a.view.groupOpen(shot_detail, false));
    }
}

test "image zoom ui pressing a folded row's thumbnail enlarges it and leaves the row folded" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try testing.expect(!f.a.view.groupOpen(shot_detail, false));
    try openFromThumb(&f, shot_name);
    try testing.expect(!f.a.view.groupOpen(shot_detail, false));
    try testing.expect(!f.a.panels.host_open);
    try testing.expectStringEndsWith(shownPath(&f) orelse return error.NoPath, "assets/" ++ shot_name);
    // A click on another row while it is up lands on the scrim: it closes
    // the picture and never reaches the row behind.
    try toggleRow(&f, flow_name);
    try testing.expect(!f.a.view.groupOpen("detail/synthetic/reply/flow", false));
    try expectClosed(&f);
}

test "image zoom ui a press on a row folds it and never enlarges" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try toggleRow(&f, shot_name);
    try testing.expect(f.a.view.groupOpen(shot_detail, false));
    try testing.expect(!zv.visible(&f.a));
}

test "image zoom ui the picture grows out of the thumbnail it was pressed on" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const thumb = try thumbOf(&f, shot_name);
    press(&f, thumb);
    // The frame of the press: exactly where it sat.
    try testing.expect(near(thumb, f.state().drawn.image orelse return error.NoImage, 0.5));
    const target = zoom.targetRect(fixture_natural, f.window());
    // Part way, between the two, and growing.
    f.t.frame();
    f.t.frame();
    const mid = f.state().drawn.image orelse return error.NoImage;
    try testing.expect(mid.w > thumb.w and mid.w < target.w + 0.5);
    try testing.expect(!near(mid, target, 0.5));
    f.t.settle(1);
    try testing.expect(near(target, f.state().drawn.image.?, 0.5));
}

test "image zoom ui the transcript behind neither scrolls nor reflows" {
    var f: Fixture = undefined;
    try f.init(.{ .height = 560 });
    defer f.deinit();
    var before: [4]ui.Rect = undefined;
    try rowRects(&f, &before);
    try openFromThumb(&f, shot_name);
    var during: [4]ui.Rect = undefined;
    try rowRects(&f, &during);
    // A wheel over the scrim, a page key and typing: nothing moves.
    f.t.scroll(f.t.size.w / 2, f.t.size.h / 2, -400);
    f.t.key(.page_down);
    f.t.typeText("zz");
    f.t.settle(1);
    var after: [4]ui.Rect = undefined;
    try rowRects(&f, &after);
    for (before, during, after) |b, d, a| {
        try testing.expect(near(b, d, 0.01));
        try testing.expect(near(b, a, 0.01));
    }
    try testing.expectEqualStrings("", f.a.composer.text());
    try testing.expect(zv.visible(&f.a));
}

const ClosePath = enum { escape, scrim, image, close_button };

fn closeBy(f: *Fixture, path: ClosePath) !void {
    const d = f.state().drawn;
    switch (path) {
        .escape => f.t.key(.escape),
        // A corner of the window, away from the picture, the bar and the close.
        .scrim => f.t.click(24, f.t.size.h - 24),
        .image => press(f, d.image orelse return error.NoImage),
        .close_button => press(f, d.close orelse return error.NoClose),
    }
}

test "image zoom ui Esc, the scrim, the picture and the close control each close it" {
    for (std.enums.values(ClosePath)) |path| {
        var f: Fixture = undefined;
        try f.init(.{});
        defer f.deinit();
        try openFromThumb(&f, shot_name);
        try closeBy(&f, path);
        try testing.expect(f.state().motion.phase == .closing or f.state().motion.phase == .closed);
        try expectClosed(&f);
        // And it can open again.
        try openFromThumb(&f, shot_name);
    }
}

test "image zoom ui it shrinks back into the thumbnail it came from" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const thumb = try thumbOf(&f, shot_name);
    try openFromThumb(&f, shot_name);
    f.t.key(.escape);
    try testing.expect(!f.state().motion.fade);
    // Shrinking, toward the thumbnail, never past the window.
    var last = f.state().drawn.image orelse return error.NoImage;
    var frames: usize = 0;
    while (zv.visible(&f.a) and frames < 120) : (frames += 1) {
        f.t.frame();
        if (f.state().drawn.image) |r| {
            try testing.expect(r.w <= last.w + 0.5);
            try testing.expect(inside(f.window(), r));
            last = r;
        }
    }
    try testing.expect(!zv.visible(&f.a));
    try testing.expect(near(thumb, last, 3));
}

test "image zoom ui every way out works mid-open and reverses from where the picture is" {
    for (std.enums.values(ClosePath)) |path| {
        var f: Fixture = undefined;
        try f.init(.{});
        defer f.deinit();
        const thumb = try thumbOf(&f, shot_name);
        const target = zoom.targetRect(fixture_natural, f.window());
        press(&f, thumb);
        // A small picture racing across the window can leave the pointer
        // behind between press and release; press the picture once it is
        // large and slow, still opening.
        for (0..if (path == .image) 5 else 1) |_| f.t.frame();
        try testing.expectEqual(zoom.Phase.opening, f.state().motion.phase);
        // Point and press (a frame), then the release that closes it: the
        // frame before the close and the frame of it, side by side.
        const d = f.state().drawn;
        const point: ?ui.Point = switch (path) {
            .escape => null,
            .scrim => .{ .x = 24, .y = f.t.size.h - 24 },
            .image => center(d.image.?),
            .close_button => center(d.close.?),
        };
        if (point) |pt| {
            f.t.ctx.input.mouse = pt;
            f.t.ctx.updateHot();
            f.t.ctx.input.click_count = 1;
            f.t.ctx.pointerDown();
            f.t.frame();
        }
        try testing.expectEqual(zoom.Phase.opening, f.state().motion.phase);
        const at = f.state().drawn.image orelse return error.NoImage;
        if (point == null) f.t.key(.escape) else {
            f.t.ctx.pointerUp();
            f.t.frame();
        }
        try testing.expectEqual(zoom.Phase.closing, f.state().motion.phase);
        const next = f.state().drawn.image orelse return error.NoImage;
        // No jump to either end: the next frame is close to where it was.
        const span = target.w - thumb.w;
        try testing.expect(@abs(next.w - at.w) < span * 0.35);
        try testing.expect(!near(next, thumb, 0.5));
        try expectClosed(&f);
    }
}

test "image zoom ui focus returns to the thumbnail that opened it, from the keyboard" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const thumb = try thumbOf(&f, shot_name);
    const control = controlAround(&f, thumb) orelse return error.ThumbnailIsNoControl;
    const id = f.node(control).id;
    // The thumbnail is its own 32 px target.
    try testing.expect(f.node(control).rect.h >= 32 - 0.01 and f.node(control).rect.w >= 32 - 0.01);
    var reached = false;
    var steps: usize = 0;
    while (steps < 200 and !reached) : (steps += 1) {
        f.t.key(.tab);
        reached = f.t.ctx.focus == id;
    }
    try testing.expect(reached);
    f.t.key(.enter);
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
    try testing.expect(f.t.ctx.focus != id);
    f.t.key(.escape);
    try expectClosed(&f);
    try testing.expectEqual(id, f.t.ctx.focus);
}

test "image zoom ui Space on the focused inline picture enlarges it" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try toggleRow(&f, shot_name);
    const pic = try inlinePicture(&f);
    const control = controlAround(&f, pic) orelse return error.PictureIsNoControl;
    const id = f.node(control).id;
    var reached = false;
    var steps: usize = 0;
    while (steps < 200 and !reached) : (steps += 1) {
        f.t.key(.tab);
        reached = f.t.ctx.focus == id;
    }
    try testing.expect(reached);
    _ = f.t.shortcut(.{ .key = ' ' });
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
    f.t.key(.escape);
    try expectClosed(&f);
    try testing.expectEqual(id, f.t.ctx.focus);
}

test "image zoom ui Tab stays inside the enlarged view while it is up" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    const d = f.state().drawn;
    const prev = button(&f, "Previous image") orelse return error.NoPreviousImage;
    const prev_id = f.node(prev.node_index).id;
    const close = button(&f, "Close") orelse return error.NoClose;
    const close_id = f.node(close.node_index).id;
    try testing.expectEqual(close_id, f.t.ctx.focus);
    var reached_arrow = false;
    var reached_bar = false;
    for (0..12) |_| {
        f.t.key(.tab);
        const focused = for (f.t.ctx.a11y_items.items) |item| {
            if (f.node(item.node_index).id == f.t.ctx.focus) break item;
        } else return error.NothingFocused;
        try testing.expect(focused.enabled);
        const rect = f.node(focused.node_index).rect;
        if (f.t.ctx.focus == prev_id) {
            reached_arrow = true;
        } else if (f.t.ctx.focus == close_id) {
            try testing.expect(inside(d.close.?, rect));
            try testing.expect(reached_arrow and reached_bar);
            return;
        } else {
            try testing.expect(inside(d.bar.?, rect));
            reached_bar = true;
        }
    }
    return error.FocusDidNotReturnToClose;
}

test "image zoom ui the close control is a labelled 32 px disc in the top right that names Esc" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    const r = f.state().drawn.close orelse return error.NoClose;
    try testing.expectApproxEqAbs(zoom.close_size, r.w, 0.5);
    try testing.expectApproxEqAbs(zoom.close_size, r.h, 0.5);
    // The top right corner, below the platform's own caption buttons.
    try testing.expect(near(zv.closeRect(&f.a, f.window()), r, 0.5));
    try testing.expectApproxEqAbs(f.t.size.w - zoom.close_inset, r.x + r.w, 0.5);
    // Clear of the picture.
    const img = f.state().drawn.image.?;
    try testing.expect(r.y + r.h <= img.y or r.x >= img.x + img.w);
    const p = center(r);
    f.t.moveTo(p.x, p.y);
    f.t.advance(1);
    try testing.expectEqualStrings("Close (Esc)", f.t.tooltipText() orelse return error.NoTooltip);
}

test "image zoom ui Open in side panel is a named action that opens the file there" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    try testing.expect(!f.a.panels.host_open);
    try pressButton(&f, "Open in side panel");
    f.t.settle(1);
    try testing.expect(f.a.panels.host_open);
    try testing.expectEqualStrings("assets/" ++ shot_name, f.a.panels.selected orelse return error.NoFileSelected);
    try testing.expect(!zv.visible(&f.a));
}

test "image zoom ui Copy image copies the picture's bytes and keeps it open" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    try pressButton(&f, "Copy image");
    f.t.settle(0.2);
    try testing.expectEqualSlices(u8, fixture_png, f.t.clipboard_image.items);
    try testing.expect(zv.visible(&f.a));
    try testing.expect(f.t.hasText("Copied"));
}

test "image zoom ui the bar names the picture with its size" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    const bar = f.state().drawn.bar orelse return error.NoBar;
    const name = textInside(&f, shot_name, bar) orelse return error.NoName;
    const cap = textInside(&f, "240 × 120 · 548 bytes", bar) orelse return error.NoCaption;
    try testing.expect(f.node(cap).content.text.style.tabular);
    try testing.expect(f.node(name).rect.x < f.node(cap).rect.x);
}

test "image gallery arrows switch the opened picture and reset the zoom without leaving the group" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    try testing.expect(button(&f, "Next image") == null);
    try pressButton(&f, "Zoom in");
    f.t.settle(0.2);
    try testing.expect(f.state().scale > 1);
    const left = button(&f, "Previous image") orelse return error.NoPreviousImage;
    const left_rect = f.node(left.node_index).rect;
    try testing.expect(inside(f.window(), left_rect) and center(left_rect).x < f.window().w / 2);
    press(&f, left_rect);
    f.t.settle(1);
    try testing.expectStringEndsWith(shownPath(&f) orelse return error.NoImage, flow_name);
    try testing.expect(f.t.hasText("100%"));
    try testing.expect(button(&f, "Previous image") == null);
    const right = button(&f, "Next image") orelse return error.NoNextImage;
    const right_rect = f.node(right.node_index).rect;
    try testing.expect(inside(f.window(), right_rect) and center(right_rect).x > f.window().w / 2);
    press(&f, right_rect);
    f.t.settle(1);
    try testing.expectStringEndsWith(shownPath(&f) orelse return error.NoImage, shot_name);
    try testing.expect(button(&f, "Next image") == null);
    f.t.key(.escape);
    try expectClosed(&f);
    try testing.expect(button(&f, "Previous image") == null and button(&f, "Next image") == null);
}

test "image zoom ui left and right step through the card's pictures" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    // Rows run newest first: the flow picture is drawn above this one.
    f.t.key(.left);
    f.t.settle(1);
    try testing.expectStringEndsWith(shownPath(&f).?, flow_name);
    try testing.expect(zv.visible(&f.a));
    f.t.key(.right);
    f.t.settle(1);
    try testing.expectStringEndsWith(shownPath(&f).?, shot_name);
    // The last one: Right goes nowhere, and nothing closes.
    f.t.key(.right);
    f.t.settle(1);
    try testing.expectStringEndsWith(shownPath(&f).?, shot_name);
    try testing.expectEqual(zoom.Phase.open, f.state().motion.phase);
    // It closes into the picture now showing.
    const thumb = try thumbOf(&f, shot_name);
    f.t.key(.escape);
    var last = f.state().drawn.image.?;
    while (zv.visible(&f.a)) {
        f.t.frame();
        if (f.state().drawn.image) |r| last = r;
    }
    try testing.expect(near(thumb, last, 3));
}

// ------------------------------------------------------------- motion, sizes

test "image zoom ui reduced motion shows and hides it at once" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    f.a.settings.setText("reduceMotion", "on");
    f.t.settle(1);
    press(&f, try thumbOf(&f, shot_name));
    try testing.expectEqual(zoom.Phase.open, f.state().motion.phase);
    try testing.expect(near(zoom.targetRect(fixture_natural, f.window()), f.state().drawn.image orelse return error.NoImage, 0.5));
    f.t.key(.escape);
    try testing.expect(!zv.visible(&f.a));
    try testing.expect(f.state().drawn.image == null);
}

test "image zoom ui a window resized while it is up refits the picture" {
    var f: Fixture = undefined;
    try f.init(.{ .width = 1200, .height = 800 });
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    f.t.resize(820, 560);
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
    try testing.expect(near(zoom.targetRect(fixture_natural, f.window()), f.state().drawn.image.?, 0.5));
    try testing.expect(near(f.window(), f.state().drawn.scrim.?, 0.5));
    const r = f.state().drawn.close.?;
    try testing.expectApproxEqAbs(@as(f32, 820) - zoom.close_inset, r.x + r.w, 0.5);
}

test "image zoom ui a source gone from the transcript fades out where it is" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    const target = f.state().drawn.image.?;
    // The card folds behind the scrim (as new work or a chat switch would
    // take the row away): the thumbnail is no longer drawn.
    f.a.view.toggleGroup(f.a.gpa, group_key, true);
    f.t.settle(1);
    try testing.expectError(error.ThumbnailMissing, thumbOf(&f, shot_name));
    f.t.key(.escape);
    try testing.expect(f.state().motion.fade);
    while (zv.visible(&f.a)) {
        f.t.frame();
        if (f.state().drawn.image) |r| try testing.expect(near(target, r, 0.5));
    }
}

// ------------------------------------------------------------------ failure

test "image zoom failure a picture that can't be loaded shows its line and never an empty overlay" {
    var f: Fixture = undefined;
    try f.init(.{ .reply = .refused });
    defer f.deinit();
    var buf: [8]u32 = undefined;
    try testing.expectEqual(@as(usize, 0), rasters(&f, 44, 28, &buf).len);
    // Where the thumbnail would be: the row's own control folds it open.
    const label = f.node(textNode(&f, shot_name) orelse return error.RowMissing).rect;
    f.t.click(f.t.size.w - 120, centerY(label));
    f.t.settle(1);
    try testing.expect(!zv.visible(&f.a));
    if (!f.a.view.groupOpen(shot_detail, false)) try toggleRow(&f, shot_name);
    const line = f.node(textNode(&f, "Couldn't load this image") orelse return error.FailureLineMissing).rect;
    press(&f, line);
    f.t.settle(1);
    try testing.expect(!zv.visible(&f.a));
    try testing.expect(f.state().drawn.scrim == null);
}

// ------------------------------------------------------------------- state

test "image zoom state it covers the whole window in a split, from either pane" {
    var f: Fixture = undefined;
    try f.init(.{ .width = 1440 });
    defer f.deinit();
    f.a.splitPane(.horizontal);
    f.t.settle(1);
    f.a.focusPane(0);
    try f.apply();
    f.t.settle(1);
    f.a.view.toggleGroup(f.a.gpa, group_key, false);
    f.t.settle(1);
    // The group's key is per chat, so a closed group here means it was
    // already open; either way its thumbnail is on screen now.
    if (thumbOf(&f, shot_name)) |_| {} else |_| {
        f.a.view.toggleGroup(f.a.gpa, group_key, false);
        f.t.settle(1);
    }
    try openFromThumb(&f, shot_name);
    try testing.expect(near(f.window(), f.state().drawn.scrim.?, 0.5));
    try testing.expect(near(zoom.targetRect(fixture_natural, f.window()), f.state().drawn.image.?, 0.5));
    f.t.key(.escape);
    try expectClosed(&f);
}

test "image zoom state fullscreen is the same design: the whole screen, the same close" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .dark = dark, .width = 1440, .height = 900 });
        defer f.deinit();
        f.a.setFullScreen(true);
        f.t.settle(1);
        try openFromThumb(&f, shot_name);
        try testing.expect(near(f.window(), f.state().drawn.scrim.?, 0.5));
        const r = f.state().drawn.close.?;
        try testing.expectApproxEqAbs(f.t.size.w - zoom.close_inset, r.x + r.w, 0.5);
        // No caption buttons in fullscreen, on any platform.
        try testing.expectApproxEqAbs(zoom.close_inset, r.y, 0.5);
        if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
            var buf: [1024]u8 = undefined;
            const path = try std.fmt.bufPrint(&buf, "{s}/image-zoom-fullscreen-{s}.png", .{ std.mem.span(dir), if (dark) "dark" else "light" });
            try f.t.screenshot(path);
        }
        f.t.key(.escape);
        try expectClosed(&f);
    }
}

// ------------------------------------------------------------------- themes

test "image gallery keeps background text quiet in both appearances" {
    for ([_]bool{ false, true }) |dark| {
        const pal = zv.palette(theme.colors(dark));
        // At most a tenth of the page beneath the viewer should show through.
        try testing.expectApproxEqAbs(@as(f32, 0.90), pal.scrim.a, 0.001);
    }
}

test "image zoom themes the close control and the bar read over any picture in Light and Dark" {
    for ([_]bool{ true, false }) |dark| {
        const k = theme.colors(dark);
        const pal = zv.palette(k);
        // The scrim dims: over a white page and a black one alike, it lands
        // darker than the page in Light and near black in Dark.
        for ([_]ui.Color{ ui.Color.white, ui.Color.hex(0x000000) }) |under| {
            const ground = over(pal.scrim, under);
            // The close disc's edge stands off the dimmed ground at 3:1,
            // and its glyph reads at 4.5:1 on its own opaque fill.
            try testing.expect(theme.contrast(pal.close_edge, ground) >= 3);
        }
        try testing.expect(pal.close_fill.a >= 0.999 and pal.bar_fill.a >= 0.999);
        try testing.expect(theme.contrast(pal.close_glyph, pal.close_fill) >= 4.5);
        try testing.expect(theme.contrast(pal.bar_text, pal.bar_fill) >= 4.5);
        try testing.expect(theme.contrast(pal.bar_muted, pal.bar_fill) >= 4.5);
        try testing.expect(pal.scrim.a > 0.5 and pal.scrim.a < 1);
        // And the drawn close control is painted with them.
        var f: Fixture = undefined;
        try f.init(.{ .dark = dark });
        defer f.deinit();
        try openFromThumb(&f, shot_name);
        const r = f.state().drawn.close.?;
        var painted = false;
        for (f.t.ctx.nodes.items) |n| if (near(n.rect, r, 0.5) and n.style.background != null and std.meta.eql(n.style.background.?, pal.close_fill)) {
            painted = true;
        };
        try testing.expect(painted);
    }
}

// ------------------------------------------------------------------ viewer

/// The picture point drawn at screen point `p`.
fn pointAt(f: *Fixture, p: ui.Point) ui.Point {
    const d = f.state().drawn;
    const r = d.image.?;
    return .{
        .x = d.part[0] + (p.x - r.x) / r.w * (d.part[2] - d.part[0]),
        .y = d.part[1] + (p.y - r.y) / r.h * (d.part[3] - d.part[1]),
    };
}

test "image zoom viewer the chrome is a close disc and one bar of named icon controls, never a sheet" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .dark = dark });
        defer f.deinit();
        try openFromThumb(&f, shot_name);
        const bar = f.state().drawn.bar orelse return error.NoBar;
        for ([_][]const u8{ "Zoom out", "Actual size", "Zoom in", "Copy image", "Annotate", "Open in side panel" }) |label| {
            const item = button(&f, label) orelse {
                std.debug.print("missing {s}\n", .{label});
                return error.ControlMissing;
            };
            const r = f.node(item.node_index).rect;
            try testing.expect(r.h >= 32 - 0.01 and r.w >= 32 - 0.01);
            try testing.expect(inside(bar, r));
        }
        try testing.expect(button(&f, "Close") != null);
        // The percentage is the picture's own pixels: the fixture at 1:1.
        try testing.expect(f.t.hasText("100%"));
        // None of the old sheet: no title, no words for buttons, no
        // instructions, no opaque panel over the chat.
        for ([_][]const u8{ "Image preview", "Close preview", "Zoom in", "Fit", "Copy image", "Annotate" }) |word| try testing.expect(!f.t.hasText(word));
        try testing.expect(!f.t.containsText("Scroll or pinch"));
        try testing.expect(f.a.view.image_zoom.drawn.scrim != null);
        const pal = zv.palette(theme.colors(dark));
        try testing.expect(pal.scrim.a < 1);
        // A tooltip names each icon.
        const zin = f.node(button(&f, "Zoom in").?.node_index).rect;
        f.t.moveTo(1, 1);
        f.t.advance(0.1);
        f.t.moveTo(zin.x + zin.w / 2, zin.y + zin.h / 2);
        f.t.advance(1);
        try testing.expectEqualStrings("Zoom in", f.t.tooltipText() orelse return error.NoTooltip);
    }
}

test "image zoom viewer Zoom in grows the picture about its centre and the percentage is honest" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    try pressButton(&f, "Zoom in");
    f.t.settle(1);
    try testing.expect(f.t.hasText("150%"));
    const r = f.state().drawn.image.?;
    try testing.expectApproxEqAbs(@as(f32, 360), r.w, 0.5);
    try testing.expectApproxEqAbs(f.t.size.w / 2, r.x + r.w / 2, 0.5);
    // The percentage control goes back to fit, and says it will.
    try pressButton(&f, "Zoom to fit");
    f.t.settle(1);
    try testing.expect(f.t.hasText("100%"));
    try testing.expectApproxEqAbs(@as(f32, 240), f.state().drawn.image.?.w, 0.5);
    // At fit, Zoom out has nothing to do: it is off, and pressing it
    // neither zooms nor closes.
    const out = button(&f, "Zoom out") orelse return error.ControlMissing;
    try testing.expect(!out.enabled);
    try pressButton(&f, "Zoom out");
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
}

test "image zoom viewer the wheel zooms about the pointer, a drag pans and doesn't close" {
    var f: Fixture = undefined;
    try f.init(.{ .width = 700, .height = 500 });
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    const r = f.state().drawn.image.?;
    const at: ui.Point = .{ .x = r.x + r.w * 0.7, .y = r.y + r.h * 0.4 };
    const under = pointAt(&f, at);
    f.t.moveTo(at.x, at.y);
    // Far enough to crop the picture both ways (it can only hold the point
    // under the pointer once it is cropped), and never past four times its
    // pixels.
    f.t.scroll(at.x, at.y, 400);
    f.t.settle(1);
    try testing.expect(f.t.hasText("400%"));
    const now = pointAt(&f, at);
    try testing.expectApproxEqAbs(under.x, now.x, 0.01);
    try testing.expectApproxEqAbs(under.y, now.y, 0.01);
    // A drag pans the picture with the pointer, and it stays up.
    const before = f.state().center;
    const img = f.state().drawn.image.?;
    const c0 = center(img);
    f.t.drag(c0.x, c0.y, c0.x + 60, c0.y);
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
    try testing.expectEqual(zoom.Phase.open, f.state().motion.phase);
    try testing.expect(f.state().center.x < before.x);
    // A wheel over the scrim zooms nothing.
    const scale = f.state().scale;
    f.t.moveTo(8, 8);
    f.t.scroll(8, 8, -400);
    f.t.settle(1);
    try testing.expectEqual(scale, f.state().scale);
}

test "image zoom viewer annotate drops pins on the picture and sends them to the composer" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    try pressButton(&f, "Annotate");
    f.t.settle(1);
    try testing.expect(f.a.attachments.images.annotate.active);
    const r = f.state().drawn.image.?;
    f.t.click(r.x + r.w * 0.3, r.y + r.h * 0.5);
    f.t.settle(1);
    // A click in annotate mode drops a pin; it doesn't close.
    try testing.expect(zv.visible(&f.a));
    try testing.expectEqual(@as(usize, 1), f.a.attachments.images.annotate.count);
    f.a.attachments.images.annotate.pins[0].note.set("Synthetic note");
    f.t.settle(1);
    try f.t.clickText("Send feedback (1)");
    f.t.settle(1);
    try testing.expect(!zv.visible(&f.a));
    try testing.expect(std.mem.indexOf(u8, f.a.composer.text(), "Synthetic note") != null);
    try testing.expect(std.mem.indexOf(u8, f.a.composer.text(), shot_name) != null);
}

// ----------------------------------------------------------------- breaker

/// Puts the transcript at its top again (its scroll box, as a person would
/// leave it), so a later move can be told from none.
fn transcriptTop(f: *Fixture) !ui.Rect {
    return f.node(textNode(f, "Check the synthetic diagrams") orelse return error.PromptMissing).rect;
}

test "image zoom breaker a wheel over the scrim never scrolls the transcript behind" {
    var f: Fixture = undefined;
    try f.init(.{ .height = 360 });
    defer f.deinit();
    // Over the transcript, right of where the picture lands and above the bar.
    const at: ui.Point = .{ .x = f.t.size.w - 140, .y = f.t.size.h / 2 };
    // The same wheel moves it when nothing is over it: the test can tell.
    const start = try transcriptTop(&f);
    f.t.moveTo(at.x, at.y);
    f.t.scroll(at.x, at.y, 160);
    f.t.settle(1);
    const moved = try transcriptTop(&f);
    try testing.expect(@abs(moved.y - start.y) > 1);
    try openFromThumb(&f, flow_name);
    const before = try transcriptTop(&f);
    f.t.moveTo(at.x, at.y);
    f.t.scroll(at.x, at.y, -160);
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
    try testing.expect(near(before, try transcriptTop(&f), 0.01));
}

test "image zoom breaker focus returns to a thumbnail opened by the pointer" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const thumb = try thumbOf(&f, shot_name);
    const id = f.node(controlAround(&f, thumb) orelse return error.ThumbnailIsNoControl).id;
    // Focus starts somewhere else entirely.
    f.t.ctx.focus = 0;
    try openFromThumb(&f, shot_name);
    f.t.key(.escape);
    try expectClosed(&f);
    try testing.expectEqual(id, f.t.ctx.focus);
}

test "image zoom breaker a click on the bar between its controls doesn't close it" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    const bar = f.state().drawn.bar.?;
    f.t.click(bar.x + 4, bar.y + bar.h / 2);
    f.t.settle(1);
    try testing.expect(zv.visible(&f.a));
    try testing.expectEqual(zoom.Phase.open, f.state().motion.phase);
}

test "image zoom breaker a window resized mid-open lands on the new target" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    press(&f, try thumbOf(&f, shot_name));
    f.t.frame();
    try testing.expectEqual(zoom.Phase.opening, f.state().motion.phase);
    f.t.resize(700, 520);
    f.t.settle(1);
    try testing.expect(near(zoom.targetRect(fixture_natural, f.window()), f.state().drawn.image.?, 0.5));
    try testing.expect(inside(f.window(), f.state().drawn.image.?));
}

test "image zoom breaker the thumbnail pressed again while it closes opens it again from where it is" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    f.t.key(.escape);
    f.t.frame();
    try testing.expectEqual(zoom.Phase.closing, f.state().motion.phase);
    // A closing picture takes no input: the press reaches the thumbnail.
    const pt = center(try thumbOf(&f, shot_name));
    f.t.ctx.input.mouse = pt;
    f.t.ctx.updateHot();
    f.t.ctx.input.click_count = 1;
    f.t.ctx.pointerDown();
    f.t.frame();
    try testing.expectEqual(zoom.Phase.closing, f.state().motion.phase);
    const at = f.state().drawn.image.?;
    f.t.ctx.pointerUp();
    f.t.frame();
    try testing.expectEqual(zoom.Phase.opening, f.state().motion.phase);
    // From where it was, not from the thumbnail or the target.
    const now = f.state().drawn.image.?;
    try testing.expect(@abs(now.w - at.w) < 60);
    f.t.settle(1);
    try testing.expectEqual(zoom.Phase.open, f.state().motion.phase);
    try testing.expect(near(zoom.targetRect(fixture_natural, f.window()), f.state().drawn.image.?, 0.5));
}

test "image zoom state with Windows' caption buttons, Close sits below them and still closes" {
    const chrome = @import("window_chrome.zig");
    chrome.useMetricsOf(.windows);
    defer chrome.useMetricsOf(@import("builtin").os.tag);
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    try openFromThumb(&f, shot_name);
    const r = f.state().drawn.close.?;
    // Windows' minimize, maximize and close: 138 × 38 pt in the top right.
    try testing.expect(r.y >= 38);
    try testing.expectApproxEqAbs(f.t.size.w - zoom.close_inset, r.x + r.w, 0.5);
    try closeBy(&f, .close_button);
    try expectClosed(&f);
}
