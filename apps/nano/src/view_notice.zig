//! A transcript notice has one decorative mark and one column for its
//! heading, diagnostic and native controls. Only the column can wrap.
const ui = @import("nanoui").ui;
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const theme = @import("theme.zig");

const Notice = @This();
frame: ui.Div,
body: ui.Div,
width: f32,

pub const Kind = enum { connection, sign_in, key, restart, limit, warning };

const Art = enum { connection, key, restart };

fn picture(c: *ui.Context, art: Art, side: f32) bool {
    switch (art) {
        inline else => |tag| {
            const name = "recovery-" ++ @tagName(tag);
            return @import("art_motion.zig").picture(c, .recovery, .{
                .key = name,
                .source = .{ .encoded = @embedFile("art/" ++ name ++ ".png") },
                .max_width = side,
                .max_height = 52,
                .radius = 0,
            });
        },
    }
}

fn mark(c: *ui.Context, k: theme.Colors, kind: Kind, side: f32) void {
    const art: ?Art = switch (kind) {
        .connection => .connection,
        .key, .sign_in => .key,
        .restart => .restart,
        .limit, .warning => null,
    };
    const slot = ui.div(c).row().size(side, if (side > 24) 52 else 32).center();
    defer slot.end();
    if (art) |a| {
        if (side > 24 and picture(c, a, side)) return;
    }
    const ink = if (kind == .restart) k.muted else k.danger_muted;
    const tile = ui.div(c).row().size(24, 24).center().rounded(6).bg(ink.alpha(0.10));
    defer tile.end();
    icons.icon(c, switch (kind) {
        .connection => .@"wifi-off",
        .sign_in => .@"user-rounded",
        .key => .@"key-minimalistic",
        .restart => .restart,
        .limit => .@"clock-circle",
        .warning => .@"danger-triangle",
    }, 16, ink, 0);
}

pub fn begin(c: *ui.Context, k: theme.Colors, col: f32, kind: Kind) Notice {
    // Use the transcript width, not the window width. A split can be small
    // even in fullscreen. Keep a fixed set of image sizes in the atlas.
    const compact = col < 320 or kind == .limit or kind == .warning;
    const side: f32 = if (compact) 24 else if (col < 440) 40 else 64;
    const gap: f32 = if (compact) 8 else 12;
    const pad = 12;
    const frame = ui.div(c).row().wFull().itemsStart().gap(gap).px(pad).pt(10).pb(12).rounded(12)
        .border(k.border).borderW(1).bg(k.raised.mix(k.background, 0.45));
    mark(c, k, kind, side);
    return .{
        .frame = frame,
        .body = ui.div(c).column().wFull(),
        .width = @max(0, col - 2 * pad - side - gap),
    };
}

pub fn end(n: Notice) void {
    n.body.end();
    n.frame.end();
}

pub fn heading(c: *ui.Context, k: theme.Colors, feedback: *kit.CopyFeedback, label: []const u8, message: []const u8) void {
    const h = ui.div(c).row().wFull().gap(8).itemsCenter().control();
    defer h.end();
    const title = ui.div(c).column().wFull();
    ui.text(c, label, kit.style(c, 13, 20, .{ .wrap = true, .weight = .medium, .color = k.text }));
    title.end();
    if (kit.copyButton(c, k, feedback, .{ .size = 32, .icon = 15, .tip = .{ .text = "Copy" } })) c.clipboard.write(c.clipboard.ctx, message);
}

pub fn diagnostic(c: *ui.Context, k: theme.Colors, message: []const u8) void {
    ui.text(c, message, kit.style(c, 12, 18, .{ .wrap = true, .color = k.muted }));
}
