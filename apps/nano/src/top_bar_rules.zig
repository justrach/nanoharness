//! The top bar's density rules, as pure functions the views only read.
//!
//! - A pane header sheds what it can't fit in a fixed order (inner inactive
//!   tabs into a "+N" chip, then the project chip, then the computer chip)
//!   and never draws a control below its normal size (`paneShed`).
//! - The space for a pane's chevron and close is always reserved, so its
//!   title's x never moves when focus or hover changes: `paneShed` doesn't
//!   read either. Its y moves only when focus changes what the chip row
//!   under it shows (`titleDy`): centred on its mark over an empty row.
//! - A surface that stands for several sessions shows the loudest of their
//!   states (`rollUp`): pane, split tab and "+N" chip alike.
//! - A split that would leave a pane narrower than `min_pane_w` is refused
//!   (`splitFits`).
//!
//! Std only: `tests_ux_proofs.zig` checks these against the Lean witness rows
//! of `lean-proofs/Nano/TopBarDensity.lean` with plain `zig test`.
const std = @import("std");

/// The narrowest a top-level or inner tab is drawn: room for its state
/// mark, about twelve characters of title and its close glyph.
pub const tab_min_w: u32 = 112;
pub const tab_gap: u32 = 3;
/// The "+N" chip.
pub const more_w: u32 = 34;
/// Before a pane header's title: 7 inset, the 14 state mark, a 6 gap.
pub const lead_w: u32 = 27;
pub const trail_pad: u32 = 4;
/// The chevron and close buttons' normal (hit) size.
pub const control_w: u32 = 18;
/// Always reserved after the title: a 6 gap, the chevron, a 4 gap, close.
pub const controls_reserve: u32 = 6 + control_w + 4 + control_w;
/// A pane header's fixed parts: what is left is its title column.
pub const header_core: u32 = lead_w + controls_reserve + trail_pad;
/// The least title column a pane header keeps before it gives room to tabs.
pub const title_min: u32 = 64;
/// A project or computer chip with a readable label: icon and gap (13),
/// chevron and padding (18), and at least 25 of label. Narrower, it is not
/// drawn at all.
pub const chip_min_w: u32 = 56;
pub const chip_gap: u32 = 6;
/// A dropped control comes back only once there is this much more room than
/// it needs, so a window dragged across a threshold doesn't flicker.
pub const hysteresis: u32 = 6;
/// The narrowest pane a split may make. 8 panes fit a 1920 window with the
/// sidebar open, or a 16-inch MacBook Pro in fullscreen with it closed; each
/// keeps its header (`header_core` + `title_min` + a readable computer
/// chip = 197) and a composer whose send button and model chip stay on one
/// line.
pub const min_pane_w: u32 = 200;

pub const refused_split_text = "Not enough room to split. Widen the window or close a pane.";

/// What a pane header draws at a width.
pub const Shed = struct {
    /// Inactive inner tabs drawn beside the pane's own slot, each `tab_min_w`.
    inner_shown: u32 = 0,
    /// Inactive inner tabs in the "+N" chip.
    inner_hidden: u32 = 0,
    project: bool = false,
    computer: bool = false,
    /// The pane's own slot: everything but its tabs and "+N" chip.
    slot_w: u32 = 0,
    /// Where its title starts in the slot, and its width.
    title_x: u32 = lead_w,
    title_w: u32 = 0,
    controls_reserve: u32 = controls_reserve,
};

fn sat(a: u32, b: u32) u32 {
    return a -| b;
}

/// Whether `need` fits `room`. A control already shown keeps its place
/// until it truly doesn't fit; one not shown waits for `hysteresis` more.
fn fits(room: u32, need: u32, was_shown: ?bool) bool {
    const margin: u32 = if (was_shown orelse true) 0 else hysteresis;
    return room >= need + margin;
}

pub fn chipsNeed(project: bool, computer: bool) u32 {
    const p: u32 = if (project) chip_min_w else 0;
    const c: u32 = if (computer) chip_min_w else 0;
    return p + c + (if (project and computer) chip_gap else 0);
}

/// How many of `inactive` tabs fit `avail` beside the pane's slot: all, or
/// as many as leave room for the "+N" chip.
fn tabsFit(avail: u32, inactive: u32) u32 {
    const step = tab_min_w + tab_gap;
    if (inactive * step <= avail) return inactive;
    return @min(inactive -| 1, sat(avail, more_w + tab_gap) / step);
}

/// The pane header at width `w` with `inactive` other tabs, whether it has a
/// project and a computer to show, and what it drew last frame (`prev`,
/// null on first paint: no hysteresis). `focused` and `hovered` are taken
/// only to show they change nothing: the view decides opacity, not layout.
pub fn paneShed(w: u32, inactive: u32, has_project: bool, has_computer: bool, prev: ?Shed, focused: bool, hovered: bool) Shed {
    _ = focused;
    _ = hovered;
    const more: u32 = if (inactive > 0) more_w + tab_gap else 0;
    // The meta row's room with every inner tab in the chip: the chips get
    // this before any tab gets a pixel, so tabs shed first.
    const room0 = sat(w, header_core + more);
    const computer = has_computer and fits(room0, chip_min_w, if (prev) |p| p.computer else null);
    // The project chip needs the computer's room too, so it sheds first.
    const project = has_project and (!has_computer or computer) and
        fits(room0, chipsNeed(true, computer), if (prev) |p| p.project else null);
    const slot_need = header_core + @max(title_min, chipsNeed(project, computer));
    const avail = sat(w, slot_need);
    const now = tabsFit(avail, inactive);
    const shown = if (prev) |p| std.math.clamp(p.inner_shown, tabsFit(sat(avail, hysteresis), inactive), now) else now;
    const hidden = inactive - shown;
    const used = shown * (tab_min_w + tab_gap) + (if (hidden > 0) more_w + tab_gap else 0);
    const slot_w = sat(w, used);
    return .{
        .inner_shown = shown,
        .inner_hidden = hidden,
        .project = project,
        .computer = computer,
        .slot_w = slot_w,
        .title_w = sat(slot_w, header_core),
    };
}

/// The loudest of several states, by rank (`session_state.rank`): what a
/// pane, a split tab or a "+N" chip shows for the sessions it stands for.
/// Zero (idle) for none.
pub fn rollUp(ranks: []const u8) u8 {
    var out: u8 = 0;
    for (ranks) |r| out = @max(out, r);
    return out;
}

/// Whether splitting `extent` (the room the panes share along the split,
/// gaps included) into `panes` leaves each at least `min_pane_w`.
pub fn splitFits(extent: f32, panes: usize, gap: f32) bool {
    if (panes <= 1) return true;
    const n: f32 = @floatFromInt(panes);
    return (extent - gap * (n - 1)) / n >= @as(f32, @floatFromInt(min_pane_w));
}

/// The most panes `extent` holds at `min_pane_w` each.
pub fn maxPanes(extent: f32, gap: f32, cap: usize) usize {
    var n: usize = 1;
    while (n < cap and splitFits(extent, n + 1, gap)) n += 1;
    return n;
}

/// A workspace tab's label: the focused pane's chat title ("New tab" for a
/// new chat) and, for a split, the pane count in a badge.
pub const Pill = struct { title: []const u8, badge: ?usize };

pub fn workspacePill(focused_title: ?[]const u8, panes: usize) Pill {
    return .{ .title = focused_title orelse "New tab", .badge = if (panes > 1) panes else null };
}

/// The focused pane's chat; while that pane is blank, the last focused chat
/// still in the split; else any pane's. The title and agent mark use this
/// same chat so ⌘D, which focuses a new empty pane, keeps both.
pub fn splitTabValue(comptime T: type, focused: ?T, remembered: ?T, any_pane: ?T) ?T {
    return focused orelse remembered orelse any_pane;
}

pub fn splitTabTitle(focused: ?[]const u8, remembered: ?[]const u8, any_pane: ?[]const u8) []const u8 {
    return splitTabValue([]const u8, focused, remembered, any_pane) orelse "New tab";
}

/// How far a pane's title sits below the header's first line: centred on
/// its state mark (half a 14 line) while its chip row is empty, on the
/// first line once chips show under it. Only `y`: the title's `x` is
/// `lead_w` always.
pub const title_line: u32 = 14;

pub fn titleDy(chip_row_empty: bool) u32 {
    return if (chip_row_empty) title_line / 2 else 0;
}

/// An icon-only state's tooltip: "Title · State", and its chord's badge in
/// parentheses ("Fix sync · Needs you (⇧⌘J)").
pub fn stateTip(buf: []u8, title: []const u8, state: ?[]const u8, badge: []const u8) []const u8 {
    const s = state orelse return title;
    if (badge.len == 0) return std.fmt.bufPrint(buf, "{s} · {s}", .{ title, s }) catch title;
    return std.fmt.bufPrint(buf, "{s} · {s} ({s})", .{ title, s, badge }) catch title;
}

/// A pane names itself in one header, the same in a window and in
/// fullscreen. A Zen chat card carries its own context header
/// (`view_chat_header.zig`) only where nothing above the card names the
/// pane: not in fullscreen, which captions every pane above its card, and
/// not under a split's row of pane headers. Developer names its panes in the
/// title bar.
pub fn cardHeader(zen: bool, full_screen: bool, pane_row: bool) bool {
    return zen and !full_screen and !pane_row;
}

/// The "+N" chip's tooltip: how many tabs it holds.
pub fn moreTip(buf: []u8, hidden: usize) []const u8 {
    return std.fmt.bufPrint(buf, "{d} more open tab{s}", .{ hidden, if (hidden == 1) "" else "s" }) catch "";
}

test "windowed chrome WC-1: a chat card carries its own header only where nothing above it names the pane" {
    // A windowed Zen chat with no pane row: its card's header names it.
    try std.testing.expect(cardHeader(true, false, false));
    // A split's pane row already names each pane; fullscreen captions every
    // pane above its card; Developer names panes in the title bar.
    try std.testing.expect(!cardHeader(true, false, true));
    try std.testing.expect(!cardHeader(true, true, false));
    try std.testing.expect(!cardHeader(true, true, true));
    for ([_]bool{ false, true }) |fs| for ([_]bool{ false, true }) |row| {
        try std.testing.expect(!cardHeader(false, fs, row));
    };
}

test "top bar density TBD-6b: a computer chip that returns never lets the project chip stay without it" {
    // Last frame: the project chip shown while the pane had no computer to
    // name. Now it has one, with too little room to bring it in: the project
    // chip goes too, so the computer chip is never shed before it.
    const prev: Shed = .{ .project = true, .computer = false };
    var w: u32 = header_core;
    while (w < header_core + 3 * chip_min_w) : (w += 1) {
        const s = paneShed(w, 0, true, true, prev, false, false);
        if (!s.computer) try std.testing.expect(!s.project);
    }
}
