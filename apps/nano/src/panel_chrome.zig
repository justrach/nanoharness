//! Desktop workspace geometry, from origin/main's workspace_panels.rs and
//! instrument_strip.rs. This module is also the renderer-independent contract
//! for transcript/composer bounds: chrome never guesses their available room.
const std = @import("std");

pub const gutter: f32 = 8;
pub const zen_gutter: f32 = 6;
pub const zen_radius: f32 = 12;
/// Top bezel kept clear of labels under the system menu edge.
pub const fs_handle_h: f32 = 10;
pub const fs_pane_header_h: f32 = 28;
pub const fs_top_inset: f32 = fs_handle_h + fs_pane_header_h;
pub const titlebar_height: f32 = 38;
pub const top_pad: f32 = 4;
pub const header_height: f32 = titlebar_height + top_pad;
pub const tab_height: f32 = 32;
pub const tab_top: f32 = (header_height - tab_height) / 2;
/// The tab strip's trailing lane (the computer picker) ends this far short
/// of the room the strip keeps on its right.
pub const strip_trailing_pad: f32 = 12;

/// Exit full screen in the fullscreen peek: an icon at the bar's trailing
/// edge, its 32 pt target (DESIGN.md design rule 1) inset 8 pt from the
/// window's edge and centred on the bar.
pub const fs_exit_target: f32 = 32;
pub const fs_exit_inset: f32 = 8;
/// Between the exit's target and the strip's trailing lane.
pub const fs_exit_gap: f32 = 4;
/// What the strip keeps clear on its right in fullscreen, on top of its
/// caption and utility room, so its trailing lane stops `fs_exit_gap`
/// short of the exit's target whatever those are.
pub const fs_exit_reserve: f32 = fs_exit_inset + fs_exit_target + fs_exit_gap - strip_trailing_pad;

pub const Box = struct { x: f32, y: f32, w: f32, h: f32 };

/// The first workspace replaces the Tabs button immediately beside the
/// sidebar toggle. Fullscreen never needs space for window traffic lights.
pub fn fsTabsX(sidebar: f32) f32 {
    return @max(fs_exit_inset + fs_exit_target, sidebar + zen_gutter);
}

/// Where the peek's exit target sits in a window `window_w` wide whose
/// bar starts at `bar_x` (after a docked sidebar).
pub fn fsExitTarget(window_w: f32, bar_x: f32) Box {
    return .{
        .x = @max(bar_x + fs_exit_inset, window_w - fs_exit_inset - fs_exit_target),
        .y = (header_height - fs_exit_target) / 2,
        .w = fs_exit_target,
        .h = fs_exit_target,
    };
}

/// The right edge of the strip's trailing lane, given the caption room
/// (`window_chrome.trailing`) and the strip's own reserve.
pub fn stripTrailingEdge(window_w: f32, caption_trailing: f32, reserve: f32) f32 {
    return window_w - caption_trailing - reserve - strip_trailing_pad;
}

test "the fullscreen peek's exit target and the strip's trailing lane never meet" {
    for ([_]f32{ 760, 900, 1000, 1200, 1440, 1920, 2560 }) |w| {
        // macOS' caption room and Windows', with no utilities and with some.
        for ([_]f32{ 0, 46 * 3 }) |caption| for ([_]f32{ 0, 38, 110 }) |utilities| {
            const exit = fsExitTarget(w, 0);
            try std.testing.expect(exit.w >= 32 and exit.h >= 32);
            try std.testing.expect(exit.x + exit.w <= w);
            try std.testing.expect(exit.y >= 0 and exit.y + exit.h <= header_height);
            const edge = stripTrailingEdge(w, caption, utilities + fs_exit_reserve);
            try std.testing.expect(edge + fs_exit_gap <= exit.x);
        };
    }
}
pub const body_radius: f32 = 10;
pub const shoulder: f32 = 8;
pub const slot_min: f32 = 72;
pub const slot_max: f32 = 260;
pub const slot_room_for_add: f32 = 112;
pub const slot_room_for_close: f32 = 136;
pub const device_room: f32 = 120;
pub const panel_min: f32 = 220;
pub const right_pane_default: f32 = 520;
/// Below this, repository controls and readable diffs need a focused outlet.
pub const github_min_width: f32 = 420;
pub const new_tab_room: f32 = 24 + gutter;

pub const FrameMode = enum { windowed, joined_split, fullscreen };

pub const Frame = struct {
    x: f32 = 256,
    y: f32 = header_height,
    width: f32 = 936,
    height: f32 = 730,
    chat_width: f32 = 936,
    host_width: f32 = 0,
    files_width: f32 = 0,
    leading: f32 = 0,
    /// Inset at the trailing and bottom edges of the workspace.
    outer: f32 = 0,
    /// Width reclaimed by the joined chat panes but still reserved by
    /// the workspace tabs so they keep their positions when splitting.
    tab_reserve: f32 = 0,
    strip: bool = false,
    /// Derived each frame, never persisted as the user's expand/zoom choice.
    compact_host: bool = false,
    /// Bit `i` set: split pane `i` has yielded its room to GitHub and is a
    /// rail (`yielded_pane_w`) until the window has room or it takes focus.
    /// Derived each frame like `compact_host`; the split's shares never change.
    yielded: u32 = 0,
};

/// A chat pane beside GitHub keeps at least this width: the narrowest pane a
/// split may make (`top_bar_rules.min_pane_w`).
pub const pane_min_w: f32 = 200;
/// A pane that yields its room to GitHub stays in its place as a rail this
/// wide: its header slot at its narrowest (`slot_min`), and a body that brings
/// the pane back when clicked.
pub const yielded_pane_w: f32 = slot_min;

/// How GitHub shares a row with a split's panes (#396).
pub const GithubRow = struct {
    host_width: f32,
    /// Bit `i` set: pane `i` is a rail.
    yielded: u32 = 0,
    /// Not even GitHub's own pane (and the focused one) fit beside GitHub at
    /// their minimums: one focused outlet, every pane still named in the strip.
    outlet: bool = false,
};

/// `available` is the row's room less the gaps between its columns; `panes`
/// the chats across it; `others` columns that never yield (Files), each kept
/// at `pane_min_w`; `parent` the pane GitHub sits beside; `focus` the pane
/// with the composer; `share_host` what the ordinary side-panel share
/// (`sidePanelShareIn`) gives GitHub; `preferred` its preferred width.
///
/// 1. Every pane at `pane_min_w` or more and GitHub at `github_min_width` or
///    more: all side by side, GitHub at its ordinary share (never under its
///    minimum, never so wide a pane drops under its own).
/// 2. Otherwise the panes farthest from GitHub's pane yield to rails, one at a
///    time, until the rest fit. GitHub's pane and the focused one never yield.
/// 3. When even those two cannot fit: the focused outlet (`outlet`).
pub fn githubRow(available: f32, panes: usize, others: usize, parent: usize, focus: usize, share_host: f32, preferred: f32) GithubRow {
    const n = @max(panes, 1);
    const fixed = @as(f32, @floatFromInt(others)) * pane_min_w;
    const all_min = @as(f32, @floatFromInt(n)) * pane_min_w;
    if (available - github_min_width - fixed >= all_min) {
        return .{ .host_width = std.math.clamp(share_host, github_min_width, available - fixed - all_min) };
    }
    if (n < 2 or n > 32) return .{ .host_width = share_host, .outlet = true };
    const p = @min(parent, n - 1);
    const f = if (focus < n) focus else p;
    // The most panes that fit at `pane_min_w` while the rest are rails.
    var shown: usize = 0;
    while (shown < n) : (shown += 1) {
        const next: f32 = @floatFromInt(shown + 1);
        const rails: f32 = @floatFromInt(n - shown - 1);
        if (github_min_width + fixed + next * pane_min_w + rails * yielded_pane_w > available) break;
    }
    const need: usize = if (f == p) 1 else 2;
    if (shown < need) return .{ .host_width = share_host, .outlet = true };
    var keep: u32 = (@as(u32, 1) << @intCast(p)) | (@as(u32, 1) << @intCast(f));
    // Then the panes nearest GitHub's, the left one first on a tie.
    var distance: usize = 1;
    while (@popCount(keep) < shown and distance < n) : (distance += 1) {
        if (p >= distance and @popCount(keep) < shown) keep |= @as(u32, 1) << @intCast(p - distance);
        if (p + distance < n and @popCount(keep) < shown) keep |= @as(u32, 1) << @intCast(p + distance);
    }
    const all: u32 = if (n == 32) std.math.maxInt(u32) else (@as(u32, 1) << @intCast(n)) - 1;
    const yielded = all & ~keep;
    const rails = @as(f32, @floatFromInt(@popCount(yielded))) * yielded_pane_w;
    const kept = @as(f32, @floatFromInt(@popCount(keep)));
    // GitHub takes what the kept panes can spare above `panel_min`, up to its
    // preferred width; the kept panes share the rest.
    const spare = available - fixed - rails - kept * panel_min;
    return .{ .host_width = std.math.clamp(spare, github_min_width, @max(github_min_width, preferred)), .yielded = yielded };
}

/// `zenFrameFor` with GitHub as the side panel beside pane `parent` of a
/// split focused on pane `focus` (`githubRow` decides who yields).
pub fn zenGithubFrame(width: f32, height: f32, sidebar: f32, expanded_sidebar: f32, mode: FrameMode, chat_panels: usize, horizontal: bool, files: bool, preferred: f32, parent: usize, focus: usize) Frame {
    var f = zenFrameFor(width, height, sidebar, expanded_sidebar, mode, chat_panels, horizontal, true, files, preferred);
    const chats = if (horizontal) @max(chat_panels, 1) else 1;
    const count = chats + 1 + @intFromBool(files);
    const room = @max(0, width - sidebar - f.leading - f.outer);
    const available = @max(0, room - zen_gutter * @as(f32, @floatFromInt(count - 1)));
    const row = githubRow(available, chats, @intFromBool(files), if (horizontal) parent else 0, if (horizontal) focus else 0, f.host_width, preferred);
    if (row.outlet) {
        f.compact_host = true;
        return f;
    }
    const rails: usize = @popCount(row.yielded);
    const shown = chats - rails;
    const each = @max(0, available - row.host_width - @as(f32, @floatFromInt(rails)) * yielded_pane_w) / @as(f32, @floatFromInt(shown + @intFromBool(files)));
    f.host_width = row.host_width;
    f.files_width = if (files) each else 0;
    f.chat_width = each * @as(f32, @floatFromInt(shown)) + @as(f32, @floatFromInt(rails)) * yielded_pane_w + zen_gutter * @as(f32, @floatFromInt(chats - 1));
    f.width = @min(room, f.chat_width + f.host_width + f.files_width + zen_gutter * @as(f32, @floatFromInt(count - 1 - (chats - 1))));
    f.yielded = row.yielded;
    return f;
}

/// Each pane's width across a horizontal split `chat_width` wide: its share
/// (`paneSpanIn`), or with panes yielded to GitHub, a rail for each of them
/// and the rest shared by the others in their shares' proportion.
pub fn paneWidth(chat_width: f32, shares: []const f32, ix: usize, yielded: u32, gap: f32) f32 {
    const n = shares.len;
    if (yielded == 0 or n > 32) return paneSpanIn(chat_width, shares[ix], n, true, gap);
    if (yielded & (@as(u32, 1) << @intCast(ix)) != 0) return yielded_pane_w;
    var sum: f32 = 0;
    for (shares, 0..) |s, i| {
        if (yielded & (@as(u32, 1) << @intCast(i)) == 0) sum += s;
    }
    const rails = @as(f32, @floatFromInt(@popCount(yielded))) * yielded_pane_w;
    const room = @max(0, chat_width - gap * @as(f32, @floatFromInt(n -| 1)) - rails);
    return if (sum > 0) room * shares[ix] / sum else 0;
}

pub fn yields(yielded: u32, ix: usize) bool {
    return ix < 32 and yielded & (@as(u32, 1) << @intCast(ix)) != 0;
}

/// How much of `width` a new side panel gets (`side_panel_share` in
/// `workspace_panels.rs`): its `preferred` width (`right_pane_width`,
/// 520 by default) while every other panel keeps `panel_min`, or an
/// equal share when the window is narrower than that.
pub fn sidePanelShare(width: f32, others: usize, preferred: f32) f32 {
    return sidePanelShareIn(width, others, preferred, gutter);
}

pub fn sidePanelShareIn(width: f32, others: usize, preferred: f32, gap: f32) f32 {
    const o: f32 = @floatFromInt(others);
    const equal = 1.0 / (o + 1.0);
    const available = width - gap * o;
    if (available <= 0) return equal;
    const room = available - o * panel_min;
    return std.math.clamp(@min(preferred, room) / available, equal, 1.0);
}

pub fn frame(width: f32, height: f32, sidebar: f32, expanded_sidebar: f32, chat_panels: usize, horizontal: bool, host: bool, files: bool) Frame {
    return frameWithSide(width, height, sidebar, expanded_sidebar, chat_panels, horizontal, host, files, right_pane_default);
}

pub fn frameWithSide(width: f32, height: f32, sidebar: f32, expanded_sidebar: f32, chat_panels: usize, horizontal: bool, host: bool, files: bool, preferred: f32) Frame {
    const leading = gutter * (1 - std.math.clamp(sidebar / @max(1, expanded_sidebar), 0, 1));
    const chats = if (horizontal) @max(chat_panels, 1) else 1;
    const count = chats + @intFromBool(host) + @intFromBool(files);
    const room = @max(0, width - sidebar - leading - gutter);
    const gaps = gutter * @as(f32, @floatFromInt(count - 1));
    const available = @max(0, room - gaps);
    // A side panel (`host`) in a horizontal row gets its preferred width
    // (`sidePanelShare`), while the other panels share the rest equally.
    const host_width: f32 = if (host and horizontal)
        available * sidePanelShare(room, count - 1, preferred)
    else if (host)
        available / @as(f32, @floatFromInt(count))
    else
        0;
    const other_count = count - @intFromBool(host and horizontal);
    const other_room = if (host and horizontal) @max(0, available - host_width) else available;
    const each = if (other_count > 0) other_room / @as(f32, @floatFromInt(other_count)) else 0;
    const files_width = if (files) each else 0;
    const chat_width = each * @as(f32, @floatFromInt(chats)) + gutter * @as(f32, @floatFromInt(chats - 1));
    return .{
        .x = sidebar + leading,
        .y = header_height,
        .width = @min(room, each * @as(f32, @floatFromInt(chats + @intFromBool(files))) + host_width + gaps),
        .height = @max(0, height - header_height - gutter),
        .chat_width = chat_width,
        .host_width = host_width,
        .files_width = files_width,
        .leading = leading,
        .strip = chat_panels > 1 or host or files,
    };
}

/// The docked workspace fills the window. As the sidebar slides away the
/// page regains its outer insets. Split panes keep their own gutters.
pub fn zenFrameWithSide(width: f32, height: f32, sidebar: f32, expanded_sidebar: f32, chat_panels: usize, horizontal: bool, host: bool, files: bool, preferred: f32) Frame {
    return zenFrameFor(width, height, sidebar, expanded_sidebar, .windowed, chat_panels, horizontal, host, files, preferred);
}

pub fn zenFrameFor(width: f32, height: f32, sidebar: f32, expanded_sidebar: f32, mode: FrameMode, chat_panels: usize, horizontal: bool, host: bool, files: bool, preferred: f32) Frame {
    const t = std.math.clamp(sidebar / @max(1, expanded_sidebar), 0, 1);
    // Pinning in fullscreen only narrows the gap to the sidebar. The
    // remaining bezel and the page radius stay fixed throughout the slide.
    const top_inset = if (mode == .fullscreen) fs_top_inset else header_height;
    const window_inset = zen_gutter * (1 - t);
    const outer = switch (mode) {
        .fullscreen => zen_gutter,
        .windowed => window_inset,
        // Side-by-side chats share the window's outer edge. Drawing a
        // border per chat would double the rule under the shared header.
        .joined_split => 0,
    };
    const leading = if (mode == .fullscreen) zen_gutter * (1 - t / 2) else outer;
    const chats = if (horizontal) @max(chat_panels, 1) else 1;
    const count = chats + @intFromBool(host) + @intFromBool(files);
    const room = @max(0, width - sidebar - leading - outer);
    const gaps = zen_gutter * @as(f32, @floatFromInt(count - 1));
    const available = @max(0, room - gaps);
    const host_width: f32 = if (host and horizontal)
        available * sidePanelShareIn(room, count - 1, preferred, zen_gutter)
    else if (host)
        available / @as(f32, @floatFromInt(count))
    else
        0;
    const other_count = count - @intFromBool(host and horizontal);
    const other_room = if (host and horizontal) @max(0, available - host_width) else available;
    const each = if (other_count > 0) other_room / @as(f32, @floatFromInt(other_count)) else 0;
    const files_width = if (files) each else 0;
    const chat_width = each * @as(f32, @floatFromInt(chats)) + zen_gutter * @as(f32, @floatFromInt(chats - 1));
    return .{
        .x = sidebar + leading,
        .y = top_inset,
        .width = @min(room, each * @as(f32, @floatFromInt(chats + @intFromBool(files))) + host_width + gaps),
        .height = @max(0, height - top_inset - outer),
        .chat_width = chat_width,
        .host_width = host_width,
        .files_width = files_width,
        .leading = leading,
        .outer = outer,
        .tab_reserve = if (mode == .joined_split) 2 * window_inset else 0,
        .strip = chat_panels > 1 or host or files,
    };
}

pub fn paneSpanIn(total: f32, share: f32, count: usize, horizontal: bool, gap_across: f32) f32 {
    // Stacked clearance is 5; across-split gap matches the active workspace gutter.
    const gap = if (horizontal) gap_across else tab_top;
    return @max(0, (total - gap * @as(f32, @floatFromInt(count -| 1))) * share);
}

pub fn paneSpan(total: f32, share: f32, count: usize, horizontal: bool) f32 {
    return paneSpanIn(total, share, count, horizontal, gutter);
}

pub fn tabWidth(width: f32, count: usize) f32 {
    const n: f32 = @floatFromInt(@max(count, 1));
    return std.math.clamp(@max(0, width - 4 - shoulder - 3 * (n - 1)) / n, 112, 240);
}

pub fn sharedSlotRoom(width: f32, left: f32, right: f32, count: usize) f32 {
    const n: f32 = @floatFromInt(@max(count, 1));
    return @max(0, (width - left - right - 24 - n * 4) / n);
}

/// Slot widths align to columns only when every slot keeps at least `slot_min`
/// without leading/trailing titlebar controls heavily squeezing an edge slot
/// (which would otherwise leave neighboring split tabs visibly uneven). When an
/// edge cannot align cleanly, return false so the strip falls back to uniform
/// equal-width shared tabs.
pub fn columns(widths: []const f32, leading: f32, left: f32, right: f32, out: []f32) bool {
    if (widths.len == 0 or out.len < widths.len) return false;
    const n = widths.len;
    @memcpy(out[0..n], widths);
    out[0] -= left - leading;
    out[n - 1] -= new_tab_room + @max(0, right - gutter);

    if (n > 1 and left - leading > 24 and out[0] < widths[0] * 0.72) return false;
    for (out[0..n]) |w| if (w < slot_min) return false;
    return true;
}

test "desktop strip columns keep their panels' widths and reserve the trailing plus" {
    var out: [4]f32 = undefined;
    try std.testing.expect(columns(&.{ 468, 468 }, 0, 0, 8, &out));
    try std.testing.expectEqual(@as(f32, 468), out[0]);
    try std.testing.expectEqual(@as(f32, 436), out[1]);
    try std.testing.expect(!columns(&.{ 95, 95 }, 8, 44, 8, &out));
    // Collapsed sidebar squeezing pane 0 falls back to even shared tabs instead
    // of producing lopsided 99 | 99 | 187 | 119 slot widths.
    try std.testing.expect(!columns(&.{ 187, 187, 187, 189 }, 6, 182, 46, &out));
    try std.testing.expectEqual(@as(f32, 240), tabWidth(1000, 2));
    try std.testing.expectEqual(@as(f32, 112), tabWidth(200, 4));
}

test "desktop panel geometry preserves content top across split and sidebar collapse" {
    const one = frame(1200, 780, 256, 256, 1, true, false, false);
    const split = frame(1200, 780, 256, 256, 2, true, false, false);
    const closed = frame(1200, 780, 0, 256, 1, true, false, false);
    try std.testing.expectEqual(one.y, split.y);
    try std.testing.expectEqual(@as(f32, 42), one.y);
    try std.testing.expectEqual(@as(f32, 730), one.height);
    try std.testing.expectEqual(@as(f32, 8), closed.x);
    try std.testing.expectEqual(@as(f32, 464), paneSpan(split.chat_width, 0.5, 2, true));
    try std.testing.expectEqual(@as(f32, 362.5), paneSpan(split.height, 0.5, 2, false));
    try std.testing.expect(!one.strip and split.strip);
}

test "a side panel gets the old width when the others can spare it" {
    // Beside one chat it never drops under half.
    try std.testing.expectEqual(@as(f32, 0.5), sidePanelShare(1200, 1, 520));
    try std.testing.expectApproxEqAbs(@as(f32, 520), sidePanelShare(900, 1, 520) * (900 - 8), 0.01);
    // Beside three, 520 wide while each of them keeps its minimum.
    const available = 2000.0 - 8.0 * 3.0;
    try std.testing.expectApproxEqAbs(@as(f32, 520.0 / available), sidePanelShare(2000, 3, 520), 0.001);
    // No room to spare: what the others can give, down to an equal share.
    const tight = 1136.0 - 8.0 * 3.0;
    try std.testing.expectApproxEqAbs(@as(f32, (tight - 660.0) / tight), sidePanelShare(1136, 3, 520), 0.001);
    try std.testing.expectEqual(@as(f32, 0.25), sidePanelShare(600, 3, 520));
}

test "zen frame geometry: joined sidebar fills the window below the 42pt header" {
    const open = zenFrameWithSide(1200, 780, 256, 256, 1, true, false, false, right_pane_default);
    const half = zenFrameWithSide(1200, 780, 128, 256, 1, true, false, false, right_pane_default);
    const closed = zenFrameWithSide(1200, 780, 0, 256, 1, true, false, false, right_pane_default);
    const fullscreen = zenFrameFor(1200, 780, 0, 256, .fullscreen, 1, true, false, false, right_pane_default);
    try std.testing.expectEqual(@as(f32, 42), open.y);
    try std.testing.expectEqual(@as(f32, 780 - 42), open.height);
    try std.testing.expectEqual(@as(f32, 0), open.leading);
    try std.testing.expectEqual(@as(f32, 256), open.x);
    try std.testing.expectEqual(@as(f32, 1200 - 256), open.width);
    try std.testing.expectEqual(@as(f32, 3), half.leading);
    try std.testing.expectEqual(@as(f32, 131), half.x);
    try std.testing.expectEqual(@as(f32, 780 - 42 - 3), half.height);
    try std.testing.expectEqual(@as(f32, 1200 - 131 - 3), half.width);
    try std.testing.expectEqual(@as(f32, 6), closed.leading);
    try std.testing.expectEqual(@as(f32, 6), closed.x);
    try std.testing.expectEqual(@as(f32, 1200 - 12), closed.width);
    try std.testing.expectEqual(fs_top_inset, fullscreen.y);
    try std.testing.expectEqual(780 - fs_top_inset - zen_gutter, fullscreen.height);
}
