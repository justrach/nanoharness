//! Floating HUD pill rendered at the top (or bottom) of the active screen
//! during system-wide dictation and translation.
//!
//! Ported from nanowhisper's `hud.zig` (MIT, Copyright (c) 2026 justrach).
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const machine_mod = @import("dictation_machine.zig");

const has_mac_mic = builtin.os.tag == .macos and builtin.cpu.arch == .aarch64;
const mac_mic = if (has_mac_mic) @import("dictation_mac.zig") else struct {
    pub const meter_len: usize = 3;
    pub const Recorder = opaque {
        pub fn levels(_: *Recorder, out: *[meter_len]f32) void {
            out.* = @splat(0);
        }
    };
};

pub const width = 520;
pub const height = 96;
const pill_top = 15;
const live_chars = 64;

pub const Show = enum { hidden, listening, writing, note };

const plate = ui.Color.hex(0x111114).alpha(0.94);
const rim = ui.Color.white.alpha(0.11);
const pearl = ui.Color.hex(0xDBD4C4);
const blue = ui.Color.hex(0xB3C7E6);
const coral = ui.Color.hex(0xFF614F);
const mint = ui.Color.hex(0x8BE0B0);

const bar_count = 19;
const bar_w: f32 = 3;
const bar_gap: f32 = 2.5;
const bar_tall: f32 = 20;

pub const Hud = struct {
    show: Show = .hidden,
    note: []const u8 = "",
    bad: bool = false,
    recorder: ?*mac_mic.Recorder = null,
    machine: ?*const machine_mod.Machine = null,
    gesture: bool = false,
    /// Optional non-empty badge (e.g. "-> ES") shown when Speak-to-Translate is enabled.
    target_badge: []const u8 = "",
    /// Rolling words heard so far while recording/writing. Not owned.
    live: []const u8 = "",

    level: f32 = 0,
    bars: [bar_count]f32 = @splat(0),
    appear: f32 = 0,
    cool: f32 = 0,
    shown: Show = .hidden,
    held: f32 = 0,
    hint: f32 = 0,
    hint_words: []const u8 = "",

    pub fn view(h: *Hud, c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().itemsCenter().pt(pill_top).gap(6);
        defer root.end();
        if (h.show == .hidden) {
            h.appear = 0;
            h.level = 0;
            h.bars = @splat(0);
            h.shown = .hidden;
            h.held = 0;
            h.hint = 0;
            return;
        }
        if (h.shown == .hidden) h.cool = if (h.show == .writing) 1 else 0;
        if (h.show == .listening and h.shown != .listening) h.held = 0;
        h.shown = h.show;
        h.held += c.dt;
        const dt = @min(c.dt, 0.05);
        h.appear = ease(h.appear, 1, 14, dt);
        h.cool = ease(h.cool, if (h.show == .writing) 1 else 0, 9, dt);

        const moving = h.pill(c, dt);
        if (h.live.len > 0 and (h.show == .listening or h.show == .writing)) {
            const said = ui.div(c).row().h(24).px(12).itemsCenter().roundedFull().bg(plate).border(rim).opacity(h.appear * 0.96);
            defer said.end();
            ui.text(c, c.print("{s}{s}", .{ if (h.live.len > live_chars) "\u{2026}" else "", tail(h.live, live_chars) }), .{
                .size = 12,
                .color = pearl.alpha(if (h.show == .writing) 0.6 else 0.92),
            });
        }
        if (moving or h.appear < 0.995) c.animationFrame();
    }

    fn pill(h: *Hud, c: *ui.Context, dt: f32) bool {
        const box = ui.div(c).row().h(34).px(16).gap(10).itemsCenter().roundedFull().bg(plate).border(rim)
            .opacity(h.appear).scale(0.92 + 0.08 * h.appear);
        defer box.end();
        return switch (h.show) {
            .hidden => false,
            .listening => blk: {
                dot(c, coral, 0.55 + 0.45 * @sin(@as(f32, @floatCast(c.time)) * 4.2));
                h.wave(c, dt);
                if (h.target_badge.len > 0) {
                    const b = ui.div(c).row().px(7).py(2).roundedFull().bg(mint.alpha(0.16)).itemsCenter();
                    defer b.end();
                    ui.text(c, h.target_badge, .{ .size = 10.5, .weight = .medium, .color = mint });
                }
                h.hands(c, dt);
                break :blk true;
            },
            .writing => blk: {
                h.wave(c, dt);
                ui.text(c, if (h.target_badge.len > 0) "Translating" else "Writing", .{ .size = 12.5, .weight = .medium, .color = if (h.target_badge.len > 0) mint else blue });
                break :blk true;
            },
            .note => blk: {
                ui.text(c, h.note, .{ .size = 12.5, .weight = .medium, .color = if (h.bad) coral else pearl });
                break :blk false;
            },
        };
    }

    fn hands(h: *Hud, c: *ui.Context, dt: f32) void {
        const m = h.machine orelse return;
        const words: []const u8 = if (m.locked)
            "Hands-free \u{00B7} press again to finish"
        else if (h.gesture and m.offers(m.began_ms + @as(i64, @intFromFloat(h.held * 1000))))
            "Tap \u{21E7} to go hands-free"
        else
            "";
        if (words.len != 0) h.hint_words = words;
        h.hint = ease(h.hint, if (words.len != 0) 1 else 0, 10, dt);
        if (h.hint < 0.02) return;
        ui.text(c, h.hint_words, .{ .size = 12, .weight = .medium, .color = pearl.alpha(h.hint) });
    }

    fn wave(h: *Hud, c: *ui.Context, dt: f32) void {
        const t: f32 = @floatCast(c.time);
        if (h.show == .listening) {
            var levels: [mac_mic.meter_len]f32 = @splat(0);
            if (h.recorder) |r| r.levels(&levels);
            const heard = levels[mac_mic.meter_len - 1];
            h.level = ease(h.level, heard, if (heard > h.level) 26 else 7, dt);
        } else h.level = ease(h.level, 0, 10, dt);

        const cv = ui.canvas(c, .{ .width = .{ .px = bar_count * (bar_w + bar_gap) - bar_gap }, .height = .{ .px = bar_tall } });
        const color = ui.Color.mix(pearl, blue, h.cool);
        for (&h.bars, 0..) |*bar, i| {
            const x: f32 = @floatFromInt(i);
            const middle = (x - (bar_count - 1) / 2.0) / ((bar_count - 1) / 2.0);
            const target = if (h.show == .writing)
                0.28 + 0.26 * @sin(t * 5.2 - x * 0.62) + 0.08 * @sin(t * 2.1 + x * 0.9)
            else blk: {
                const bell = 0.3 + 0.7 * @exp(-2.6 * middle * middle);
                const breath = 0.72 + 0.28 * @sin(t * (7.0 + x * 0.41) + x * 1.7);
                const idle = 0.06 + 0.035 * @sin(t * 2.4 + x * 0.8);
                break :blk idle + h.level * bell * breath;
            };
            bar.* = ease(bar.*, std.math.clamp(target, 0, 1), 20, dt);
            const bar_h = @max(bar_w, bar_tall * bar.*);
            cv.rect(.{ .x = x * (bar_w + bar_gap), .y = (bar_tall - bar_h) / 2, .w = bar_w, .h = bar_h }, color.alpha(0.55 + 0.45 * bar.*), bar_w / 2);
        }
    }
};

pub fn tail(words: []const u8, most: usize) []const u8 {
    if (words.len <= most) return words;
    var at = words.len - most;
    while (at < words.len and words[at] & 0xC0 == 0x80) at += 1;
    if (std.mem.indexOfScalarPos(u8, words, at, ' ')) |space| {
        if (space - at < 16 and space + 1 < words.len) at = space + 1;
    }
    return words[at..];
}

pub fn ease(from: f32, to: f32, rate: f32, dt: f32) f32 {
    return from + (to - from) * (1 - @exp(-rate * dt));
}

fn dot(c: *ui.Context, color: ui.Color, glow: f32) void {
    const d = ui.div(c).size(7, 7).roundedFull().bg(color.alpha(glow));
    d.end();
}

test "dictation hud: tail starts on word boundary and UTF-8 safe" {
    try std.testing.expectEqualStrings("short", tail("short", 64));
    try std.testing.expectEqualStrings("jumps over the lazy dog", tail("the quick brown fox jumps over the lazy dog", 25));
    try std.testing.expectEqualStrings("\u{00e9}\u{00e9}", tail("\u{00e9}\u{00e9}\u{00e9}", 5));
}

test "dictation hud: exponential smoothing advances with dt" {
    try std.testing.expectApproxEqAbs(@as(f32, 0), ease(0, 1, 10, 0), 1e-6);
    try std.testing.expect(ease(0, 1, 10, 0.032) > ease(0, 1, 10, 0.016));
    var v: f32 = 0;
    for (0..120) |_| v = ease(v, 1, 14, 1.0 / 120.0);
    try std.testing.expectApproxEqAbs(@as(f32, 1), v, 1e-4);
}
