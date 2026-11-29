//! Nano's offscreen renderer paints the chrome, not its AppKit subviews.
//! Only the standalone preview can add its own bundled artboard to that PNG.
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const Native = @import("browser_native.zig").Native;

// WKWebView delivers its completion on the main thread. The request owns a
// reference too: a late completion must not touch the timed-out caller's stack.
const Capture = struct {
    refs: u8 = 2,
    done: bool = false,
    image: ?objc.Object = null,

    fn release(self: *Capture) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        if (self.image) |image| objc.release(image);
        std.heap.page_allocator.destroy(self);
    }

    fn complete(self: *Capture, image: ?objc.Object, err: ?objc.Object) void {
        if (err == null) if (image) |i| {
            self.image = objc.retain(i);
        };
        self.done = true;
        self.release();
    }
};

pub fn includeStarter(n: *const Native, path: []const u8, window_w: f64, window_h: f64) !void {
    if (!n.starter or !n.visible or !n.attached) return error.ArtboardNotMounted;
    const r = n.rect orelse return error.ArtboardNotMounted;
    if (window_w <= 0 or window_h <= 0 or r.w <= 0 or r.h <= 0) return error.EmptyArtboard;
    const pool = objc.Pool.push();
    defer pool.pop();
    const view = objc.retain(n.view);
    defer objc.release(view);
    // The hidden screenshot command can run before the first navigation commits.
    for (0..500) |_| {
        const title = objc.fromNSString(objc.msg(?objc.Object, view, "title", .{}));
        if (title.len != 0 and !objc.msg(objc.BOOL, view, "isLoading", .{})) break;
        nanoui.runFor(0.01);
    } else return error.ArtboardLoadTimeout;

    const state = try std.heap.page_allocator.create(Capture);
    state.* = .{};
    defer state.release();
    const block = objc.Block(Capture, &.{ ?objc.Object, ?objc.Object }).init(state, Capture.complete);
    objc.msg(void, view, "takeSnapshotWithConfiguration:completionHandler:", .{ @as(?objc.Object, null), &block });
    for (0..500) |_| {
        if (state.done) break;
        nanoui.runFor(0.01);
    } else return error.ArtboardSnapshotTimeout;
    const page = state.image orelse return error.ArtboardSnapshotFailed;

    const file = objc.nsString(path);
    const data = objc.msg(?objc.Object, objc.class("NSData"), "dataWithContentsOfFile:", .{file}) orelse return error.ChromeReadFailed;
    const bitmap = objc.class("NSBitmapImageRep");
    const decoded = objc.msg(?objc.Object, bitmap, "imageRepWithData:", .{data}) orelse return error.ChromeDecodeFailed;
    const w = objc.msg(objc.NSInteger, decoded, "pixelsWide", .{});
    const h = objc.msg(objc.NSInteger, decoded, "pixelsHigh", .{});
    if (w <= 0 or h <= 0 or w > @divTrunc(@as(isize, 64 * 1024 * 1024), h)) return error.InvalidChromeSize;
    const pw: f64 = @floatFromInt(w);
    const ph: f64 = @floatFromInt(h);
    const chrome = objc.msg(?objc.Object, objc.alloc("NSImage"), "initWithData:", .{data}) orelse return error.ChromeDecodeFailed;
    defer objc.release(chrome);
    // ImageIO may decode this PNG into non-premultiplied pixels. AppKit can
    // read that representation, but cannot use it as a drawing destination.
    const rep = objc.msg(?objc.Object, objc.alloc("NSBitmapImageRep"), "initWithBitmapDataPlanes:pixelsWide:pixelsHigh:bitsPerSample:samplesPerPixel:hasAlpha:isPlanar:colorSpaceName:bytesPerRow:bitsPerPixel:", .{
        @as(?*anyopaque, null), w, h, @as(isize, 8), @as(isize, 4), objc.YES, objc.NO, objc.nsString("NSDeviceRGBColorSpace"), @as(isize, 0), @as(isize, 0),
    }) orelse return error.ChromeBitmapAllocationFailed;
    defer objc.release(rep);
    objc.msg(void, rep, "setSize:", .{objc.CGSize{ .width = pw, .height = ph }});
    const ctx = objc.msg(?objc.Object, objc.class("NSGraphicsContext"), "graphicsContextWithBitmapImageRep:", .{rep}) orelse return error.ChromeContextUnavailable;
    const sx = pw / window_w;
    const sy = ph / window_h;
    const dst = objc.CGRect{ .origin = .{ .x = r.x * sx, .y = (window_h - r.y - r.h) * sy }, .size = .{ .width = r.w * sx, .height = r.h * sy } };
    const src = objc.CGRect{ .size = objc.msg(objc.CGSize, page, "size", .{}) };
    {
        objc.msg(void, objc.class("NSGraphicsContext"), "saveGraphicsState", .{});
        defer objc.msg(void, objc.class("NSGraphicsContext"), "restoreGraphicsState", .{});
        objc.msg(void, objc.class("NSGraphicsContext"), "setCurrentContext:", .{ctx});
        const canvas = objc.CGRect{ .size = .{ .width = pw, .height = ph } };
        objc.msg(void, chrome, "drawInRect:", .{canvas});
        objc.msg(void, page, "drawInRect:fromRect:operation:fraction:", .{ dst, src, @as(objc.NSUInteger, 1), @as(f64, 1) });
    }
    const props = objc.msg(objc.Object, objc.class("NSDictionary"), "dictionary", .{});
    const png = objc.msg(?objc.Object, rep, "representationUsingType:properties:", .{ @as(objc.NSUInteger, 4), props }) orelse return error.ArtboardSnapshotFailed;
    if (!objc.msg(objc.BOOL, png, "writeToFile:atomically:", .{ file, objc.YES })) return error.WriteFailed;
}
