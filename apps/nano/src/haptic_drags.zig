//! Where a drag in the app lands, and the click it plays: a split's
//! divider reaching a third or a half (or its end), a session dragged onto
//! a split target or across the sidebar's slots, the conversation-width
//! slider reaching an end. nanoui's `haptics.Detents`, `Steps` and `Zones`
//! decide when (once per landing, with hysteresis, never for input that
//! isn't a drag); this file holds the app's numbers and the state of each
//! drag. On the Mac the click is the Force Touch trackpad's; elsewhere
//! nanoui plays nothing. Settings › Appearance › Motion › "Haptic
//! feedback" turns them off (`haptics_enabled`).
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");
const haptics = nanoui.haptics;
const ui = nanoui.ui;

pub const Pattern = haptics.Pattern;

/// Where something can play a click: the Mac (its Force Touch trackpad).
/// Elsewhere Settings shows no switch for one.
pub const offered = builtin.os.tag == .macos;
pub const Input = haptics.detents.Input;

/// A divider's magnetic stops, as shares of its two panes (`Tabs.snap_stops`).
pub const divider_stops = [_]f32{ 1.0 / 3.0, 0.5, 2.0 / 3.0 };
/// Within this of a stop the divider sits on it (`Tabs.snap_tolerance`).
pub const divider_radius: f32 = 0.03;
/// And it stays until this much farther away.
pub const divider_band: f32 = 0.01;
/// A divider at its clamp is at an end (the shares are computed, not typed).
pub const end_radius: f32 = 1e-4;
/// The conversation-width slider's ends, and one step past them to leave.
pub const width_ends = [_]f32{ 560, 1200 };
pub const width_band: f32 = 16;
/// Points a split target or a sidebar slot holds the pointer past its edge.
pub const zone_band: f32 = 6;
pub const slot_band: f32 = 4;

/// What a divider's frame comes to: the click to play, and the stop the
/// divider sits on while it's near one.
pub const DividerStep = struct { play: ?Pattern = null, stop: ?f32 = null };

/// Each drag's landings, kept across its frames.
pub const Feel = struct {
    divider_stop: haptics.Detents = .{},
    divider_end: haptics.Detents = .{},
    width_end: haptics.Detents = .{},
    split_zone: haptics.Zones = .{},
    slot: Landing(SlotId) = .{},
    /// What would have played, under test (nothing touches the trackpad).
    log: Log = .{},
};

/// A sidebar drop target as a value (`pins.Target`, without the import).
pub const SlotId = union(enum) { pinned: usize, regular };

pub const Log = struct {
    items: [32]Pattern = undefined,
    len: usize = 0,

    pub fn slice(l: *const Log) []const Pattern {
        return l.items[0..@min(l.len, l.items.len)];
    }

    pub fn clear(l: *Log) void {
        l.len = 0;
    }

    fn push(l: *Log, p: Pattern) void {
        if (l.len < l.items.len) l.items[l.len] = p;
        l.len += 1;
    }
};

/// A press on a divider: a new drag.
pub fn beginDivider(f: *Feel) void {
    f.divider_stop.reset();
    f.divider_end.reset();
    haptics.prepare();
}

/// A divider's frame: `fraction` is the first pane's share of the two,
/// `lo` and `hi` its clamps.
pub fn divider(f: *Feel, fraction: f32, lo: f32, hi: f32, input: Input) DividerStep {
    const stop = f.divider_stop.update(fraction, &divider_stops, .{ .radius = divider_radius, .hysteresis = divider_band }, input);
    const end = f.divider_end.update(fraction, &.{ lo, hi }, .{ .radius = end_radius, .hysteresis = divider_band }, input);
    return .{
        .play = if (stop != null) .alignment else if (end != null) .generic else null,
        .stop = if (f.divider_stop.at) |i| divider_stops[i] else null,
    };
}

pub fn beginWidth(f: *Feel) void {
    f.width_end.reset();
    haptics.prepare();
}

/// The width slider's frame: a click at either end.
pub fn width(f: *Feel, w: f32, input: Input) ?Pattern {
    return if (f.width_end.update(w, &width_ends, .{ .radius = 0, .hysteresis = width_band }, input) != null) .generic else null;
}

/// A session row became a drag.
pub fn beginSessionDrag(f: *Feel) void {
    f.split_zone.reset();
    f.slot.reset();
    haptics.prepare();
}

/// The split targets under the pointer: which one it's over (held by
/// `zone_band` at its edges), and the click as it enters one.
pub fn splitZone(f: *Feel, p: ui.Point, rects: []const ui.Rect, input: Input) struct { over: ?usize, play: ?Pattern } {
    const entered = f.split_zone.update(p, rects, zone_band, input);
    return .{ .over = f.split_zone.at, .play = if (entered != null) .alignment else null };
}

/// The sidebar slot a drop would take: kept while the pointer is within
/// `slot_band` of it (`around` are the slots at the pointer moved that far
/// each way), else the one under the pointer.
pub fn holdSlot(current: ?SlotId, here: ?SlotId, around: []const ?SlotId) ?SlotId {
    const cur = current orelse return here;
    if (same(here, cur)) return cur;
    for (around) |n| if (same(n, cur)) return cur;
    return here;
}

fn same(a: ?SlotId, b: SlotId) bool {
    const x = a orelse return false;
    return std.meta.eql(x, b);
}

/// The click as the held slot changes.
pub fn slot(f: *Feel, held: ?SlotId, input: Input) ?Pattern {
    return if (f.slot.update(held, input)) .level_change else null;
}

/// Identity landings: a change to a new, non-null value during a drag,
/// the first value after `reset` aside.
pub fn Landing(comptime T: type) type {
    return struct {
        last: ?T = null,
        seen: bool = false,

        pub fn reset(l: *@This()) void {
            l.* = .{};
        }

        pub fn update(l: *@This(), now: ?T, input: Input) bool {
            const was = l.last;
            l.last = now;
            const first = !l.seen;
            l.seen = true;
            if (first or input != .drag) return false;
            const n = now orelse return false;
            if (was) |w| if (std.meta.eql(w, n)) return false;
            return true;
        }
    };
}

/// Plays `p` unless the setting is off. Under test, it is only logged.
pub fn play(f: *Feel, enabled: bool, p: Pattern) void {
    if (!enabled) return;
    if (builtin.is_test) return f.log.push(p);
    haptics.perform(p, .{});
}

/// The app's call: its setting, and an offscreen scene only logs.
pub fn fire(a: anytype, p: Pattern) void {
    const on = a.settings.get(.haptics_enabled);
    if (a.offscreen) {
        if (on) a.haptic.log.push(p);
        return;
    }
    play(&a.haptic, on, p);
}

test {
    _ = @import("tests_haptic_drags.zig");
}
