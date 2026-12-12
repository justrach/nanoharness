//! A key combination: which key, held with what, and how it reads
//! ("⌃⌥Space"). Kept in settings as "code:mods:char"; made from a key
//! press when one is recorded in Settings.
//!
//! Ported from nanowhisper's `shortcut.zig` (MIT, Copyright (c) 2026 justrach).
const std = @import("std");

/// Carbon modifier bits (matching EventModifiers in Carbon).
pub const mod_cmd: u32 = 1 << 8;
pub const mod_shift: u32 = 1 << 9;
pub const mod_option: u32 = 1 << 11;
pub const mod_control: u32 = 1 << 12;

pub const Choice = struct {
    /// The Mac's virtual key code.
    code: u32,
    /// Carbon modifier bits.
    mods: u32,
    /// What the key types, for its name; 0 names it by its code.
    ch: u21 = 0,

    /// No key at all: the modifiers held by themselves (dictation_tap_mac.zig).
    pub const no_key: u32 = 0xFFFF;

    /// Dictation: Option held alone.
    pub const dictate: Choice = .{ .code = no_key, .mods = mod_option };
    /// Fallback when macOS won't let the app watch a lone modifier yet: Control-Option-Space.
    pub const fallback: Choice = .{ .code = 49, .mods = mod_control | mod_option };
    /// Paste the last dictation again: Option-Shift-V.
    pub const paste_last: Choice = .{ .code = 9, .mods = mod_option | mod_shift, .ch = 'v' };

    /// A modifier by itself: watched by the event tap, not a Carbon hot key.
    pub fn alone(c: Choice) bool {
        return c.code == no_key;
    }

    pub fn eql(a: Choice, b: Choice) bool {
        return a.code == b.code and a.mods == b.mods;
    }

    /// Whether the system would hand it over without getting in the way of
    /// typing: a key with ⌘, ⌥ or ⌃, or a function key on its own.
    pub fn usable(c: Choice) bool {
        if (c.mods & (mod_cmd | mod_option | mod_control) != 0) return true;
        return functionKey(c.code);
    }

    /// As settings keep it.
    pub fn encode(c: Choice, buf: *[32]u8) []const u8 {
        return std.fmt.bufPrint(buf, "{d}:{d}:{d}", .{ c.code, c.mods, c.ch }) catch "";
    }

    pub fn decode(s: []const u8) ?Choice {
        var it = std.mem.splitScalar(u8, s, ':');
        const code = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
        const mods = std.fmt.parseInt(u32, it.next() orelse return null, 10) catch return null;
        const ch = std.fmt.parseInt(u21, it.next() orelse "0", 10) catch 0;
        const c: Choice = .{ .code = code, .mods = mods, .ch = ch };
        // Alone, only Option is watched for.
        if (c.alone() and c.mods != mod_option) return null;
        return if (c.usable()) c else null;
    }

    /// "⌃⌥Space": the modifiers in the system's order, then the key.
    pub fn format(c: Choice, w: *std.Io.Writer) std.Io.Writer.Error!void {
        for (glyphs) |g| if (c.mods & g[0] != 0) try w.writeAll(g[1]);
        if (c.alone()) return;
        for (named) |n| if (n[0] == c.code) return w.writeAll(n[1]);
        if (c.ch > 0x20 and c.ch < 0x7f) return w.writeByte(std.ascii.toUpper(@intCast(c.ch)));
        if (c.ch >= 0x80) {
            var utf8: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(c.ch, &utf8) catch 0;
            if (n > 0) return w.writeAll(utf8[0..n]);
        }
        try w.print("Key {d}", .{c.code});
    }
};

const glyphs = [_]struct { u32, []const u8 }{
    .{ mod_control, "⌃" },
    .{ mod_option, "⌥" },
    .{ mod_shift, "⇧" },
    .{ mod_cmd, "⌘" },
};

const named = [_]struct { u32, []const u8 }{
    .{ 122, "F1" },   .{ 120, "F2" },  .{ 99, "F3" },   .{ 118, "F4" },  .{ 96, "F5" },
    .{ 97, "F6" },    .{ 98, "F7" },   .{ 100, "F8" },  .{ 101, "F9" },  .{ 109, "F10" },
    .{ 103, "F11" },  .{ 111, "F12" }, .{ 105, "F13" }, .{ 107, "F14" }, .{ 113, "F15" },
    .{ 106, "F16" },  .{ 64, "F17" },  .{ 79, "F18" },  .{ 80, "F19" },  .{ 90, "F20" },
    .{ 49, "Space" },
    .{ 36, "↩" },
    .{ 76, "⌤" },
    .{ 48, "⇥" },
    .{ 51, "⌫" },
    .{ 117, "⌦" },
    .{ 53, "⎋" },
    .{ 123, "←" },
    .{ 124, "→" },
    .{ 125, "↓" },
    .{ 126, "↑" },
    .{ 115, "↖" },
    .{ 119, "↘" },
    .{ 116, "⇞" },
    .{ 121, "⇟" },
};

fn functionKey(code: u32) bool {
    for (named[0..20]) |n| if (n[0] == code) return true;
    return false;
}

// AppKit's modifier flags, as a key event carries them.
const ns_shift: u64 = 1 << 17;
const ns_ctrl: u64 = 1 << 18;
const ns_opt: u64 = 1 << 19;
const ns_cmd: u64 = 1 << 20;

/// What a key pressed while recording means.
pub const Recorded = union(enum) {
    key: Choice,
    /// Escape alone: stop recording, keep the old key.
    cancel,
    /// A key the system would not hand over (a letter on its own).
    unusable,
};

/// A key press as AppKit reports it (`keyCode`, `modifierFlags`, and the
/// character the key types without modifiers), as a choice.
pub fn recorded(code: u16, flags: u64, ch: u21) Recorded {
    var mods: u32 = 0;
    if (flags & ns_cmd != 0) mods |= mod_cmd;
    if (flags & ns_opt != 0) mods |= mod_option;
    if (flags & ns_ctrl != 0) mods |= mod_control;
    if (flags & ns_shift != 0) mods |= mod_shift;
    if (code == 53 and mods == 0) return .cancel;
    const c: Choice = .{ .code = code, .mods = mods, .ch = if (ch > 0x20 and ch != 0x7f and ch < 0xF700) ch else 0 };
    return if (c.usable()) .{ .key = c } else .unusable;
}

const testing = std.testing;

fn expectName(want: []const u8, c: Choice) !void {
    var buf: [48]u8 = undefined;
    try testing.expectEqualStrings(want, try std.fmt.bufPrint(&buf, "{f}", .{c}));
}

test "dictation shortcut: formats like macOS shortcuts" {
    try expectName("⌥", .dictate);
    try expectName("⌃⌥Space", .fallback);
    try expectName("⌥⇧V", .paste_last);
    try expectName("F5", .{ .code = 96, .mods = 0 });
    try expectName("⌘Key 200", .{ .code = 200, .mods = mod_cmd });
}

test "dictation shortcut: settings round-trip and safety filter" {
    var buf: [32]u8 = undefined;
    const s = Choice.paste_last.encode(&buf);
    const back = Choice.decode(s).?;
    try testing.expect(back.eql(.paste_last));
    try testing.expectEqual(@as(u21, 'v'), back.ch);
    try testing.expectEqual(@as(?Choice, null), Choice.decode("nonsense"));
    // A bare letter would swallow typing: never accepted from settings.
    try testing.expectEqual(@as(?Choice, null), Choice.decode("0:0:97"));
    const alone = Choice.decode(Choice.dictate.encode(&buf)).?;
    try testing.expect(alone.alone() and alone.eql(.dictate));
    try testing.expectEqual(@as(?Choice, null), Choice.decode("65535:256:0"));
}

test "dictation shortcut: recording modifiers and Escape cancel" {
    try testing.expectEqual(Recorded.cancel, recorded(53, 0, 0x1b));
    try testing.expectEqual(Recorded.unusable, recorded(0, 0, 'a'));
    const got = recorded(7, ns_opt, 'x');
    try testing.expect(got.key.eql(.{ .code = 7, .mods = mod_option }));
    try expectName("⌥X", got.key);
    try testing.expect(recorded(96, 0, 0xF708).key.eql(.{ .code = 96, .mods = 0 }));
}
