//! Local byte-mode QR encoding. Keep the same symbol across status polls.
const std = @import("std");
const ui = @import("nanoui").ui;

extern fn qrcodegen_encodeBinary(scratch: [*]u8, len: usize, result: [*]u8, ecc: c_int, min: c_int, max: c_int, mask: c_int, boost: bool) bool;
extern fn qrcodegen_getSize(qr: [*]const u8) c_int;
extern fn qrcodegen_getModule(qr: [*]const u8, x: c_int, y: c_int) bool;

// Version 9 fits 180 bytes at medium correction. The longest link is 156.
const max_version = 9;
const side = max_version * 4 + 17;
const Buffer = [1 + (side * side + 7) / 8]u8;

pub const Symbol = struct {
    data: Buffer = undefined,
    link: [160]u8 = undefined,
    len: usize = 0,
    copied_until: f64 = 0,

    pub fn prepare(q: *Symbol, link: []const u8) bool {
        if (link.len == 0 or link.len > q.link.len) return false;
        if (std.mem.eql(u8, link, q.link[0..q.len])) return true;
        q.* = .{};
        var scratch: Buffer = undefined;
        @memcpy(scratch[0..link.len], link);
        const medium = 1;
        const auto_mask = -1;
        if (!qrcodegen_encodeBinary(&scratch, link.len, &q.data, medium, 1, max_version, auto_mask, true)) return false;
        @memcpy(q.link[0..link.len], link);
        q.len = link.len;
        return true;
    }

    pub fn draw(q: *const Symbol, c: *ui.Context) f32 {
        const n = qrcodegen_getSize(&q.data);
        // Four white modules on every edge, even in dark mode. Use whole
        // points and draw runs so the renderer never blends adjacent cells.
        const unit: f32 = if (n <= 37) 4 else 3;
        const size = unit * @as(f32, @floatFromInt(n + 8));
        const cv = ui.canvas(c, .{ .width = .{ .px = size }, .height = .{ .px = size } });
        cv.rect(.{ .x = 0, .y = 0, .w = size, .h = size }, ui.Color.hex(0xffffff), 6);
        var y: c_int = 0;
        while (y < n) : (y += 1) {
            var x: c_int = 0;
            while (x < n) {
                while (x < n and !qrcodegen_getModule(&q.data, x, y)) x += 1;
                const start = x;
                while (x < n and qrcodegen_getModule(&q.data, x, y)) x += 1;
                if (x > start) cv.rect(.{
                    .x = unit * @as(f32, @floatFromInt(start + 4)),
                    .y = unit * @as(f32, @floatFromInt(y + 4)),
                    .w = unit * @as(f32, @floatFromInt(x - start)),
                    .h = unit,
                }, ui.Color.hex(0x000000), 0);
            }
        }
        return size;
    }
};
