//! Top-bar density (docs/test-plans/top-bar-density.md): the rules in
//! top_bar_rules.zig and the motion tokens in motion_rules.zig, then the
//! real view under nanoui's Tester. Synthetic chats only.
const std = @import("std");
const ui = @import("nanoui").ui;
const bar = @import("top_bar_rules.zig");
const mr = @import("motion_rules.zig");
const session_state = @import("session_state.zig");
const chrome = @import("panel_chrome.zig");
const shortcuts = @import("shortcuts.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const underlineCount = @import("tests_ui_tab_strip.zig").underlineCount;
const testing = std.testing;

const all_states = std.enums.values(session_state.State);

// ---------------------------------------------------------------------------
// Rules

test "top bar density TBD-1: a roll-up is as loud as every member and is one of them, over all states" {
    try testing.expectEqual(@as(u8, 0), bar.rollUp(&.{}));
    for (all_states) |x| for (all_states) |y| for (all_states) |z| {
        const ranks = [_]u8{ session_state.rank(x), session_state.rank(y), session_state.rank(z) };
        const r = bar.rollUp(&ranks);
        for (ranks) |m| try testing.expect(r >= m);
        try testing.expect(std.mem.indexOfScalar(u8, &ranks, r) != null);
        // The same as the tab strip's pairwise rule.
        try testing.expectEqual(session_state.rank(session_state.louder(session_state.louder(x, y), z)), r);
    };
    // Needs you outranks every other state.
    for (all_states) |s| try testing.expectEqual(session_state.rank(.needs_you), bar.rollUp(&.{ session_state.rank(s), session_state.rank(.needs_you) }));
}

test "top bar density TBD-2: pane, split tab and +N chip each keep the loudest state below them" {
    // Two panes of tabs inside a split tab, and that tab hidden in a +N chip
    // with an idle one: the chip shows the loudest tab of all.
    for (all_states) |deep| {
        const pane_a = bar.rollUp(&.{ session_state.rank(.idle), session_state.rank(deep) });
        const pane_b = bar.rollUp(&.{session_state.rank(.unread)});
        const split_tab = bar.rollUp(&.{ pane_a, pane_b });
        const chip = bar.rollUp(&.{ split_tab, session_state.rank(.idle) });
        try testing.expect(chip >= session_state.rank(deep));
        try testing.expect(chip >= session_state.rank(.unread));
    }
}

const Config = struct { inactive: u32, project: bool, computer: bool };
const configs = blk: {
    var out: [5 * 4]Config = undefined;
    var n: usize = 0;
    for (0..5) |t| for ([_]bool{ false, true }) |p| for ([_]bool{ false, true }) |cm| {
        out[n] = .{ .inactive = t, .project = p, .computer = cm };
        n += 1;
    };
    break :blk out;
};

test "top bar density TBD-3: a pane header sheds inner tabs, then the project chip, then the computer chip" {
    for (configs) |cfg| {
        var w: u32 = 900;
        while (true) : (w -= 1) {
            const s = bar.paneShed(w, cfg.inactive, cfg.project, cfg.computer, null, false, false);
            try testing.expectEqual(cfg.inactive, s.inner_shown + s.inner_hidden);
            // The project chip goes only once every inner tab is in the chip.
            if (cfg.project and !s.project) try testing.expectEqual(@as(u32, 0), s.inner_shown);
            // The computer chip goes only once the project chip has.
            if (cfg.computer and !s.computer) try testing.expect(!s.project);
            if (!cfg.project) try testing.expect(!s.project);
            if (!cfg.computer) try testing.expect(!s.computer);
            if (w == 0) break;
        }
    }
    // The thresholds the report names, for a focused pane with both chips.
    try testing.expect(bar.paneShed(195, 0, true, true, null, false, false).project);
    try testing.expect(!bar.paneShed(194, 0, true, true, null, false, false).project);
    try testing.expect(bar.paneShed(133, 0, true, true, null, false, false).computer);
    try testing.expect(!bar.paneShed(132, 0, true, true, null, false, false).computer);
    // One inner tab beside both chips at 310; under that it goes to "+1".
    try testing.expectEqual(@as(u32, 1), bar.paneShed(310, 1, true, true, null, false, false).inner_shown);
    try testing.expectEqual(@as(u32, 0), bar.paneShed(309, 1, true, true, null, false, false).inner_shown);
}

test "top bar density TBD-4: nothing is drawn below its normal size and the header adds up to its width" {
    for (configs) |cfg| {
        var w: u32 = 0;
        while (w <= 900) : (w += 1) {
            const s = bar.paneShed(w, cfg.inactive, cfg.project, cfg.computer, null, false, false);
            // A chip is drawn with a readable label or not at all.
            if (s.project or s.computer) try testing.expect(s.title_w >= bar.chipsNeed(s.project, s.computer));
            // The chevron and close keep their hit size in every width.
            try testing.expectEqual(@as(u32, 46), s.controls_reserve);
            try testing.expect(s.controls_reserve >= 2 * bar.control_w);
            // Tabs, chip, slot: never wider than the pane once it holds its core.
            const used = s.inner_shown * (bar.tab_min_w + bar.tab_gap) + (if (s.inner_hidden > 0) bar.more_w + bar.tab_gap else 0);
            if (w >= bar.header_core + bar.more_w + bar.tab_gap) {
                try testing.expectEqual(w, used + s.slot_w);
                try testing.expectEqual(s.slot_w, s.title_w + bar.header_core);
            }
            // A tab beside the slot leaves the slot its title and chips.
            if (s.inner_shown > 0) try testing.expect(s.title_w >= @max(bar.title_min, bar.chipsNeed(s.project, s.computer)));
        }
    }
}

test "top bar density TBD-5: focus and hover never move a pane's title" {
    for (configs) |cfg| {
        var w: u32 = 0;
        while (w <= 900) : (w += 7) {
            const base = bar.paneShed(w, cfg.inactive, cfg.project, cfg.computer, null, false, false);
            try testing.expectEqual(bar.lead_w, base.title_x);
            for ([_]bool{ false, true }) |f| for ([_]bool{ false, true }) |hv| {
                try testing.expectEqual(base, bar.paneShed(w, cfg.inactive, cfg.project, cfg.computer, null, f, hv));
            };
        }
    }
}

fn changes(a: bar.Shed, b: bar.Shed) bool {
    return a.inner_shown != b.inner_shown or a.project != b.project or a.computer != b.computer;
}

test "top bar density TBD-6: a window dragged across a threshold changes the header once, never back and forth" {
    for (configs) |cfg| {
        // Every width where the header changes as the window narrows.
        var w: u32 = 600;
        while (w > 1) : (w -= 1) {
            const wide = bar.paneShed(w, cfg.inactive, cfg.project, cfg.computer, null, false, false);
            const narrow = bar.paneShed(w - 1, cfg.inactive, cfg.project, cfg.computer, null, false, false);
            if (!changes(wide, narrow)) continue;
            // A wobble of a few points either side of it, as a drag makes.
            var prev: ?bar.Shed = wide;
            var flips: usize = 0;
            const wobble = [_]u32{ w, w - 1, w, w + 1, w - 1, w + 2, w, w - 1, w + bar.hysteresis - 1, w - 1, w };
            for (wobble) |x| {
                const s = bar.paneShed(x, cfg.inactive, cfg.project, cfg.computer, prev, false, false);
                if (changes(prev.?, s)) flips += 1;
                // Hysteresis never keeps what doesn't fit.
                if (s.project or s.computer) try testing.expect(s.title_w >= bar.chipsNeed(s.project, s.computer));
                const fresh = bar.paneShed(x, cfg.inactive, cfg.project, cfg.computer, null, false, false);
                try testing.expect(s.inner_shown <= fresh.inner_shown);
                prev = s;
            }
            try testing.expect(flips <= 1);
            // Clear of the margin, it comes back.
            const back = bar.paneShed(w + bar.hysteresis, cfg.inactive, cfg.project, cfg.computer, prev, false, false);
            try testing.expect(!changes(back, bar.paneShed(w + bar.hysteresis, cfg.inactive, cfg.project, cfg.computer, null, false, false)));
        }
    }
}

test "top bar density TBD-7: a split is refused when a pane would fall under the minimum width" {
    try testing.expectEqual(@as(u32, 200), bar.min_pane_w);
    // A 1920 window with the sidebar open (1655 of chat column): 8 panes.
    try testing.expectEqual(@as(usize, 8), bar.maxPanes(1655, chrome.zen_gutter, 8));
    // 1200 with the sidebar open (935): 4. Closed (1188): 5.
    try testing.expectEqual(@as(usize, 4), bar.maxPanes(935, chrome.zen_gutter, 8));
    try testing.expectEqual(@as(usize, 5), bar.maxPanes(1188, chrome.zen_gutter, 8));
    try testing.expect(bar.splitFits(406, 2, 6));
    try testing.expect(!bar.splitFits(405, 2, 6));
    try testing.expect(bar.splitFits(10, 1, 6));
    try testing.expectEqualStrings("Not enough room to split. Widen the window or close a pane.", bar.refused_split_text);
}

test "top bar density TBD-8: every top-bar motion names one of three tokens, none longer than 250 ms" {
    for (std.enums.values(mr.TopBarMotion)) |m| {
        const t = m.token();
        try testing.expect(t == .move or t == .fade or t == .swap);
        try testing.expect(t.seconds() > 0 and t.seconds() <= 0.25);
    }
    try testing.expectEqual(mr.MotionToken.move, mr.TopBarMotion.tab_slide.token());
    try testing.expectEqual(mr.MotionToken.fade, mr.TopBarMotion.pane_controls_fade.token());
    try testing.expectEqual(mr.MotionToken.swap, mr.TopBarMotion.split_title_swap.token());
    // `move` is the ⌘D reveal's own time; `swap` is the text roll's.
    try testing.expectEqual(mr.split_reveal_s, mr.MotionToken.move.seconds());
    try testing.expectEqual(@as(f64, @import("view_kit.zig").roll_total_s), mr.MotionToken.swap.seconds());
}

test "top bar density TBD-9: each token eases out, never overshoots, and rests exactly at its target" {
    for (std.enums.values(mr.MotionToken)) |token| {
        const d = token.seconds();
        var tw: mr.Tween = .at(0, token);
        tw.retarget(1, 10);
        try testing.expectEqual(@as(f32, 0), tw.sample(10));
        // Not linear: half the time is well past half the way.
        try testing.expect(tw.sample(10 + d / 2) > 0.9);
        // Monotone, inside [0, 1].
        var last: f32 = 0;
        var i: usize = 0;
        while (i <= 100) : (i += 1) {
            const v = tw.sample(10 + d * @as(f64, @floatFromInt(i)) / 100);
            try testing.expect(v >= last and v <= 1);
            last = v;
        }
        // Exactly there at the end, and still: no frame asked after.
        try testing.expectEqual(@as(f32, 1), tw.sample(10 + d));
        try testing.expect(tw.settled(10 + d));
        try testing.expect(!tw.settled(10 + d / 2));
        // Interrupted half way: it turns back from where it is, not its start.
        var back: mr.Tween = .at(0, token);
        back.retarget(1, 0);
        const mid = back.sample(d / 3);
        back.retarget(0, d / 3);
        try testing.expectEqual(mid, back.sample(d / 3));
        try testing.expect(back.sample(d / 3 + d / 2) < mid);
        try testing.expectEqual(@as(f32, 0), back.sample(d / 3 + d));
        // The same target again changes nothing.
        const before = back;
        back.retarget(0, d);
        try testing.expectEqual(before, back);
        // Reduced motion and first paint: there at once.
        var snap: mr.Tween = .at(0.3, token);
        snap.jump(1);
        try testing.expectEqual(@as(f32, 1), snap.sample(0));
        try testing.expect(snap.settled(0));
    }
}

test "top bar density TBD-10: the Cmd+D pane reveal keeps its 240 ms ease-out quint" {
    try testing.expectEqual(@as(f64, 0.24), mr.split_reveal_s);
    try testing.expectEqual(@as(f32, 0), mr.splitRevealT(0, false));
    try testing.expectEqual(@as(f32, 1), mr.splitRevealT(1, false));
    try testing.expectApproxEqAbs(@as(f32, 1 - 1.0 / 32.0), mr.splitRevealT(0.5, false), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1 - 0.75 * 0.75 * 0.75 * 0.75 * 0.75), mr.splitRevealT(0.25, false), 1e-6);
    try testing.expectEqual(@as(f32, 1), mr.splitRevealT(0, true));
    // The nanoui curve the slides use is the same polynomial.
    for ([_]f32{ 0, 0.1, 0.25, 0.5, 0.9, 1 }) |u| {
        try testing.expectApproxEqAbs(mr.splitRevealT(u, false), ui.motion.Easing.sample(.quint_out, u)[0], 1e-6);
    }
}

const TweenRow = struct { token: mr.MotionToken, ms: u32, milli: u32, frame: bool };

/// One `density_tween` row of the Lean witness file, or null for another
/// row. A Windows checkout writes the file with CRLF line ends: the line is
/// trimmed as `tests_ux_proofs.zig` trims it, and the frame field is read as
/// exactly "0" or "1", never as "anything but 1".
fn tweenRow(raw: []const u8) !?TweenRow {
    const line = std.mem.trim(u8, raw, "\r\t ");
    if (!std.mem.startsWith(u8, line, "density_tween,")) return null;
    var it = std.mem.splitScalar(u8, line["density_tween,".len..], ',');
    const token: mr.MotionToken = @fromBackingInt(@intCast(try std.fmt.parseInt(u8, it.next() orelse return error.ShortRow, 10)));
    const ms = try std.fmt.parseInt(u32, it.next() orelse return error.ShortRow, 10);
    const milli = try std.fmt.parseInt(u32, it.next() orelse return error.ShortRow, 10);
    const flag = it.next() orelse return error.ShortRow;
    const frame = if (std.mem.eql(u8, flag, "1")) true else if (std.mem.eql(u8, flag, "0")) false else return error.BadFlag;
    return .{ .token = token, .ms = ms, .milli = milli, .frame = frame };
}

test "top bar density TBD-21b: a witness row reads the same with CRLF line ends" {
    const lf = (try tweenRow("density_tween,0,120,968,1")).?;
    const crlf = (try tweenRow("density_tween,0,120,968,1\r")).?;
    try testing.expectEqual(lf, crlf);
    try testing.expect(crlf.frame);
    try testing.expectEqual(@as(?TweenRow, null), try tweenRow("hover,12,0,0,0\r"));
    try testing.expectError(error.BadFlag, tweenRow("density_tween,0,120,968,yes"));
    // The whole file as a Windows checkout has it.
    var crlf_file: std.ArrayList(u8) = .empty;
    defer crlf_file.deinit(testing.allocator);
    var lines = std.mem.tokenizeScalar(u8, @embedFile("ux_proof_vectors.csv"), '\n');
    while (lines.next()) |line| {
        try crlf_file.appendSlice(testing.allocator, std.mem.trimEnd(u8, line, "\r"));
        try crlf_file.appendSlice(testing.allocator, "\r\n");
    }
    try expectTweenRows(crlf_file.items);
}

/// Every `density_tween` row of `file` against `Tween`: 27 of them.
fn expectTweenRows(file: []const u8) !void {
    var lines = std.mem.tokenizeScalar(u8, file, '\n');
    var rows: usize = 0;
    while (lines.next()) |line| {
        const row = (try tweenRow(line)) orelse continue;
        var tw: mr.Tween = .at(0, row.token);
        tw.retarget(1, 0);
        const now = @as(f64, @floatFromInt(row.ms)) / 1000;
        // Lean rounds down in thousandths; f32 lands a hair either side.
        try testing.expectApproxEqAbs(@as(f32, @floatFromInt(row.milli)), tw.sample(now) * 1000, 1.01);
        try testing.expectEqual(row.frame, !tw.settled(now));
        rows += 1;
    }
    try testing.expectEqual(@as(usize, 27), rows);
}

test "top bar density TBD-21: the tokens' tween matches the Lean witness rows" {
    try expectTweenRows(@embedFile("ux_proof_vectors.csv"));
}

// ---------------------------------------------------------------------------
// The view

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

fn tipAt(h: *Harness, x: f32, y: f32) ?[]const u8 {
    h.t.moveTo(1, 700);
    h.t.advance(0.1);
    h.t.moveTo(x, y);
    h.t.advance(0.8);
    return h.t.tooltipText();
}

fn initSplit(h: *Harness) !void {
    try h.init(true);
    @import("top_bar_motion.zig").reset();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Delta","spaceId":"local-project","archived":false},
        \\ {"id":"e","deviceId":"local","title":"Epsilon","spaceId":"local-project","archived":false}]
    );
    h.a.splitOpening(.horizontal, "b");
    h.t.settle(1);
}

test "top bar density: split header uses the chat surface and a single 24pt focus underline" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        @import("top_bar_motion.zig").reset();
        h.a.settings.setText("surface", "opaque");
        h.a.splitOpening(.horizontal, "b");
        h.t.settle(1);
        const k = @import("view_settings_appearance.zig").withAccent(@import("theme.zig").colors(dark), &h.a);
        for ([_]usize{ 1, 0 }) |focus| {
            h.a.focusPane(focus);
            h.t.settle(1);
            for (h.a.view.strip.panes[0..2], 0..) |pane, i| {
                const slot = pane.slot_rect orelse return error.MissingPaneHeader;
                var found = false;
                for (h.t.ctx.nodes.items) |node| {
                    if (!node.style.control or !std.meta.eql(node.rect, slot)) continue;
                    try testing.expectEqual(@import("view_panel_chrome.zig").zenPageBg(k), node.style.background.?);
                    try testing.expect(node.style.border == null and node.style.shadows.len == 0);
                    found = true;
                }
                try testing.expect(found);
                try testing.expectEqual(@as(usize, @intFromBool(i == focus)), try underlineCount(&h, slot, k.accent));
                const title = try headerLabel(&h, slot, if (i == 0) "Alpha" else "Beta");
                try testing.expect(title.y + title.h <= slot.y + slot.h - 2);
            }
        }
    }
}

test "top bar density: split header keeps a narrow chat title whole and reveals both pickers on hover" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    const name = "Review onboarding and empty states";
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Review onboarding and empty states","spaceId":"remote-project","archived":false}]
    );
    // Size the title slot to 360pt after reserving the trailing toolbar.
    h.t.resize(1520, 780);
    h.t.settle(1);
    const current = h.a.view.strip.panes[1].slot_rect orelse return error.MissingPaneHeader;
    h.t.resize(1520 - 2 * (current.w - 360), 780);
    h.t.settle(1);
    const pane = &h.a.view.strip.panes[1];
    const slot = pane.slot_rect orelse return error.MissingPaneHeader;
    try testing.expectApproxEqAbs(@as(f32, 360), slot.w, 1);
    try testing.expect(!pane.computer and !pane.project);
    try testing.expectEqual(slot, h.a.view.strip.active_folder_anchor orelse return error.MissingHeaderAnchor);
    try testing.expectApproxEqAbs(slot.x + slot.w - bar.controls_reserve - bar.trail_pad, pane.title_x + pane.title_w, 0.5);
    const width = pane.title_w;
    const x = pane.title_x;
    const title = try headerLabel(&h, slot, name);
    try testing.expectApproxEqAbs(slot.y + slot.h / 2, title.y + title.h / 2, 1);

    h.t.moveTo(x + 6, slot.y + slot.h / 2);
    h.t.settle(1);
    try testing.expect(pane.computer and pane.project and pane.controls);
    try testing.expectEqual(x, pane.title_x);
    try testing.expectEqual(width, pane.title_w);
    _ = try headerLabel(&h, slot, name);
    const computer = try headerLabel(&h, slot, "Build box");
    const project = try headerLabel(&h, slot, "remote-project");
    h.t.click(project.x + project.w / 2, project.y + project.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.menu == .folder);
    h.t.click(computer.x + computer.w / 2, computer.y + computer.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.menu == .device);
    h.press(.{ .key = ui.Shortcut.escape });
    h.t.moveTo(1, 700);
    h.t.settle(1);
    try testing.expect(!pane.computer and !pane.project);
    try testing.expectEqual(width, pane.title_w);

    @import("view_tab_strip.zig").toggleProjectPicker(&h.a);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.menu == .folder);
    try testing.expect(pane.project and pane.computer);
    try testing.expectEqual(width, pane.title_w);
    const anchor = h.a.view.strip.anchor orelse return error.MissingFolderAnchor;
    try testing.expect(anchor.x >= slot.x and anchor.x + anchor.w <= slot.x + slot.w);
}

fn headerLabel(h: *Harness, slot: ui.Rect, name: []const u8) !ui.Rect {
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.x < slot.x or r.x + r.w > slot.x + slot.w or r.y < slot.y or r.y + r.h > slot.y + slot.h) continue;
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, name)) return r;
    }
    return error.MissingHeaderLabel;
}

test "top bar density: horizontal split corners round only the outer sides of the pane group" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    h.a.splitOpening(.horizontal, "c");
    h.a.focusPane(1);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.layout().?.panes.items.len);

    for ([_]bool{ false, true }) |fullscreen| {
        h.a.setFullScreen(fullscreen);
        h.t.settle(1);
        // The pane anchors are read from the preceding frame's layout.
        h.t.frame();
        for ([_]u4{ 0b1001, 0, 0b0110 }, 0..) |mask, i| {
            errdefer std.debug.print("pane {d}, fullscreen={}\n", .{ i, fullscreen });
            const pane = h.a.view.strip.panes[i];
            try expectCornersAt(&h, pane.body_rect orelse return error.MissingPaneBody, chrome.zen_radius, if (fullscreen) mask else mask & 0b1100);
            if (!fullscreen) {
                try expectCornersAt(&h, pane.slot_rect orelse return error.MissingPaneHeading, 6, mask & 0b0011);
            }
        }
    }
}

fn expectCornersAt(h: *Harness, rect: ui.Rect, radius: f32, mask: u4) !void {
    for (h.t.ctx.nodes.items) |node| {
        if (node.style.clip and node.style.radius == radius and std.meta.eql(node.rect, rect)) {
            try testing.expectEqual(mask, node.style.clip_corners);
            return;
        }
    }
    return error.MissingPaneSurface;
}

test "top bar density TBD-11: a split tab reads as its focused pane's chat, with a pane count" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    h.revealWorkspaceTabs();
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expect(!h.t.containsText("Split · 2 panes"));
    try testing.expect(h.topText("Beta") != null);
    try testing.expect(h.topText("2") != null);
    // Focus moves to the other pane: the tab's title follows.
    h.a.focusPane(0);
    h.t.settle(1);
    try testing.expect(h.topText("Alpha") != null);
    try testing.expect(h.topText("Beta") == null);
    try testing.expect(h.topText("2") != null);
}

test "top bar density TBD-12: an inactive split tab keeps its focused pane's title and count" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    h.a.newTab();
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expect(h.topText("Beta") != null);
    try testing.expect(h.topText("2") != null);
    try testing.expect(!h.t.containsText("2 split panes"));
}

test "top bar density TBD-13: a split tab's state is its loudest pane's, and its mark's tooltip says so" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    h.revealWorkspaceTabs();
    try replace(&h.a.sessions,
        \\[{"chatId":"b","status":"awaitingInput"}]
    );
    h.a.focusPane(0);
    h.t.settle(1);
    const title = h.topText("Alpha") orelse return error.MissingSplitTitle;
    // The mark leads the tab, its pane count right after it
    // (`tab_parts.layout`): one mark's box ends a gap before the count.
    const count = h.topText("2") orelse return error.MissingSplitCount;
    try testing.expect(count.x + count.w < title.x);
    const parts = @import("tab_parts.zig");
    const tip = tipAt(&h, count.x - parts.part_gap - parts.bare_mark / 2, title.y + title.h / 2) orelse return error.MissingStateTooltip;
    var buf: [64]u8 = undefined;
    const chord = shortcuts.chordBadge(&buf, shortcuts.next_needing_you);
    var want_buf: [128]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&want_buf, "Alpha · Needs you ({s})", .{chord}), tip);
}

test "top bar density TBD-14: only the focused pane shows its chevron and close; hover brings them in place" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    const strip = &h.a.view.strip;
    try testing.expectEqual(@as(usize, 1), h.a.tabs.layout().?.focus);
    try testing.expect(strip.panes[1].controls);
    try testing.expect(!strip.panes[0].controls);
    const x0 = strip.panes[0].title_x;
    const w0 = strip.panes[0].title_w;
    const x1 = strip.panes[1].title_x;
    try testing.expect(x0 > 0 and w0 > 0);
    // Hover the unfocused pane's header: its controls fade in, its title stays.
    h.t.moveTo(x0 + 4, strip.panes[0].slot_rect.?.y + chrome.tab_height / 2);
    h.t.settle(1);
    try testing.expect(strip.panes[0].controls);
    try testing.expectEqual(@as(f32, 1), strip.panes[0].controls_opacity);
    try testing.expectEqual(x0, strip.panes[0].title_x);
    try testing.expectEqual(w0, strip.panes[0].title_w);
    h.t.moveTo(1, 700);
    h.t.settle(1);
    try testing.expect(!strip.panes[0].controls);
    try testing.expectEqual(x0, strip.panes[0].title_x);
    // Focus moves: neither title moves.
    h.a.focusPane(0);
    h.t.settle(1);
    try testing.expect(strip.panes[0].controls and !strip.panes[1].controls);
    try testing.expectEqual(x0, strip.panes[0].title_x);
    try testing.expectEqual(w0, strip.panes[0].title_w);
    try testing.expectEqual(x1, strip.panes[1].title_x);
    // At rest, nothing asks for frames.
    try testing.expect(!h.t.ctx.animating);
}

test "top bar density TBD-15: a pane shows its computer only where it differs from the focused pane's" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    // Give both slots room for inline labels after Windows caption controls.
    h.t.resize(1600, 840);
    h.t.settle(1);
    const strip = &h.a.view.strip;
    // Focused: Beta on the remote computer. Alpha's local one differs.
    try testing.expect(strip.panes[1].computer);
    try testing.expect(strip.panes[0].computer);
    try testing.expect(strip.panes[1].project and !strip.panes[0].project);
    // Both on the same computer: only the focused pane names it.
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false}]
    );
    h.t.settle(1);
    try testing.expect(strip.panes[1].computer);
    try testing.expect(!strip.panes[0].computer);
}

test "top bar density TBD-16: a split that would leave a pane too narrow is refused and says why" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    h.t.resize(700, 780);
    h.t.settle(1);
    const before = h.a.selected.?;
    h.press(.{ .key = 'd', .cmd = true });
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expectEqualStrings(before, h.a.selected.?);
    try testing.expect(h.t.containsText(bar.refused_split_text));
    // Dropping a chat on a split target is refused the same way.
    h.a.view.strip.refused_split_until = 0;
    h.t.settle(1);
    h.a.splitOpening(.horizontal, "c");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
    try testing.expect(h.t.containsText(bar.refused_split_text));
    // It times out.
    h.t.advance(3);
    h.t.settle(1);
    try testing.expect(!h.t.containsText(bar.refused_split_text));
    // With room, the same key splits.
    h.t.resize(1200, 780);
    h.t.settle(1);
    h.press(.{ .key = 'd', .cmd = true });
    try testing.expectEqual(@as(usize, 3), h.a.tabs.layout().?.panes.items.len);
    try testing.expect(!h.t.containsText(bar.refused_split_text));
}

test "top bar density TBD-17: narrowing the window never closes a pane" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    h.press(.{ .key = 'd', .cmd = true });
    try testing.expectEqual(@as(usize, 3), h.a.tabs.layout().?.panes.items.len);
    for ([_]f32{ 900, 600, 420, 1200 }) |w| {
        h.t.resize(w, 780);
        h.t.settle(1);
        try testing.expectEqual(@as(usize, 3), h.a.tabs.layout().?.panes.items.len);
    }
}

/// Opens chats `ids` as tabs in the focused pane.
fn paneTabs(h: *Harness, ids: []const []const u8) void {
    for (ids) |id| {
        h.a.addChatTab(false);
        h.a.openChat(id, null);
        h.t.settle(1);
    }
}

test "top bar density TBD-18: a pane's extra tabs go in its +N chip, which carries their loudest state and opens a filterable list" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    // Every tab but the one left open waits on the person, so whichever
    // the chip holds, it holds a question.
    try replace(&h.a.sessions,
        \\[{"chatId":"b","status":"awaitingInput"},{"chatId":"c","status":"awaitingInput"},{"chatId":"d","status":"awaitingInput"}]
    );
    paneTabs(&h, &.{ "c", "d", "e" });
    const strip = &h.a.view.strip;
    const pane = h.a.tabs.layout().?.focus;
    const shed = strip.panes[pane].shed.?;
    try testing.expect(shed.inner_hidden > 0);
    try testing.expectEqual(@as(usize, shed.inner_hidden), strip.panes[pane].more);
    // Gamma waits on the person and is hidden: the chip says so.
    try testing.expectEqual(session_state.State.needs_you, strip.panes[pane].more_state);
    const label = h.t.ctx.print("+{d}", .{shed.inner_hidden});
    const chip = h.t.findText(label) orelse return error.MissingPaneMoreChip;
    const tip = tipAt(&h, chip.x + chip.w / 2, chip.y + chip.h / 2) orelse return error.MissingMoreTooltip;
    try testing.expect(std.mem.startsWith(u8, tip, h.t.ctx.print("{d} more open tab", .{shed.inner_hidden})));
    try testing.expect(std.mem.indexOf(u8, tip, "Needs you") != null);
    // It opens the pane's tabs with the filter taking the keys.
    h.t.click(chip.x + chip.w / 2, chip.y + chip.h / 2);
    h.t.settle(1);
    try testing.expectEqual(@as(?@import("view_tab_strip.zig").Menu, .history), strip.menu);
    try testing.expectEqual(@as(?usize, pane), strip.history_pane);
    try testing.expect(h.t.containsText("Epsilon") and h.t.containsText("Gamma"));
    h.t.typeText("gam");
    h.t.settle(1);
    // One row left: Gamma, and no New tab under a filter.
    try testing.expectEqual(@as(usize, 1), strip.rows);
    h.press(.{ .key = ui.Shortcut.enter });
    h.t.settle(1);
    try testing.expect(strip.menu == null);
    try testing.expectEqualStrings("c", h.a.selected.?);
}

test "top bar density TBD-19: the top row's +N chip carries the loudest hidden state" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    @import("top_bar_motion.zig").reset();
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Delta","spaceId":"local-project","archived":false},
        \\ {"id":"e","deviceId":"local","title":"Epsilon","spaceId":"local-project","archived":false},
        \\ {"id":"f","deviceId":"local","title":"Zeta","spaceId":"local-project","archived":false},
        \\ {"id":"g","deviceId":"local","title":"Eta","spaceId":"local-project","archived":false},
        \\ {"id":"i","deviceId":"local","title":"Theta","spaceId":"local-project","archived":false},
        \\ {"id":"j","deviceId":"local","title":"Iota","spaceId":"local-project","archived":false},
        \\ {"id":"k","deviceId":"local","title":"Kappa","spaceId":"local-project","archived":false}]
    );
    try replace(&h.a.sessions,
        \\[{"chatId":"b","status":"awaitingInput"}]
    );
    h.a.settings.applyUiMode(.developer);
    for ([_][]const u8{ "b", "c", "d", "e", "f", "g", "i", "j", "k" }) |id| h.a.openChatInTab(id);
    h.t.settle(1);
    var label_buf: [8]u8 = undefined;
    var chip: ?ui.Rect = null;
    for (1..10) |n| if (h.t.findText(std.fmt.bufPrint(&label_buf, "+{d}", .{n}) catch unreachable)) |r| {
        chip = r;
    };
    const r = chip orelse return error.MissingTopMoreChip;
    // Beta, the second tab, scrolled out of the window: it needs the person.
    try testing.expect(h.topText("Beta") == null);
    const tip = tipAt(&h, r.x + r.w / 2, r.y + r.h / 2) orelse return error.MissingMoreTooltip;
    try testing.expect(std.mem.indexOf(u8, tip, "more open tab") != null);
    try testing.expect(std.mem.indexOf(u8, tip, "Needs you") != null);
}

test "top bar density TBD-20: under reduced motion controls appear at once; on first paint nothing animates" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    const strip = &h.a.view.strip;
    // First paint: the focused pane's controls are already at full strength.
    try testing.expectEqual(@as(f32, 1), strip.panes[1].controls_opacity);
    h.a.settings.setText("reduceMotion", "on");
    h.t.settle(1);
    h.t.moveTo(strip.panes[0].title_x + 4, strip.panes[0].slot_rect.?.y + chrome.tab_height / 2);
    try testing.expectEqual(@as(f32, 1), strip.panes[0].controls_opacity);
    h.a.settings.setText("reduceMotion", "off");
    h.t.frame();
    h.t.moveTo(1, 700);
    h.t.frame();
    // Without reduced motion the fade is under way a frame later, not done.
    const mid = strip.panes[0].controls_opacity;
    try testing.expect(mid < 1 and mid > 0);
    h.t.settle(1);
    try testing.expectEqual(@as(f32, 0), strip.panes[0].controls_opacity);
    try testing.expect(!h.t.ctx.animating);
}

test "top bar density TBD-23: a split tab keeps a titled pane's name while its focused pane is a new chat" {
    try testing.expectEqualStrings("Beta", bar.splitTabTitle("Beta", "Alpha", "Alpha"));
    // ⌘D focuses a new, untitled pane: the tab keeps the last titled one.
    try testing.expectEqualStrings("Alpha", bar.splitTabTitle(null, "Alpha", "Gamma"));
    // That pane closed: any pane with a title.
    try testing.expectEqualStrings("Gamma", bar.splitTabTitle(null, null, "Gamma"));
    try testing.expectEqualStrings("New tab", bar.splitTabTitle(null, null, null));
    // A title sits centred on its mark over an empty chip row, on the first
    // line above chips, never outside the header's two lines.
    try testing.expectEqual(@as(u32, 7), bar.titleDy(true));
    try testing.expectEqual(@as(u32, 0), bar.titleDy(false));
}

test "top bar density TBD-24: Cmd+D never renames the split tab; its count ticks; New tab only when no pane has a title" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    @import("top_bar_motion.zig").reset();
    h.t.settle(1);
    for ([_]usize{ 2, 3 }) |n| {
        h.press(.{ .key = 'd', .cmd = true });
        h.revealWorkspaceTabs();
        try testing.expectEqual(n, h.a.tabs.layout().?.panes.items.len);
        try testing.expect(h.a.selected == null);
        try testing.expect(h.topText("Alpha") != null);
        try testing.expect(h.topText("New tab") == null);
        var buf: [4]u8 = undefined;
        try testing.expect(h.topText(std.fmt.bufPrint(&buf, "{d}", .{n}) catch unreachable) != null);
    }
    // A tab of new chats alone reads New tab.
    h.a.newTab();
    h.t.settle(1);
    h.press(.{ .key = 'd', .cmd = true });
    h.revealWorkspaceTabs();
    try testing.expect(h.topText("New tab") != null);
}

test "top bar density TBD-25: focus slides one highlight from pane to pane and retargets mid-way" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    const strip = &h.a.view.strip;
    try testing.expect(strip.glide == null);
    const from = strip.panes[1].slot_rect.?;
    const to = strip.panes[0].slot_rect.?;
    h.a.focusPane(0);
    h.t.frame();
    h.t.frame();
    const mid = strip.glide orelse return error.FocusDidNotGlide;
    try testing.expect(mid.x < from.x and mid.x > to.x);
    const k = @import("view_settings_appearance.zig").withAccent(@import("theme.zig").colors(true), &h.a);
    try testing.expectEqual(@as(usize, 1), try underlineCount(&h, mid, k.accent));
    // Back before it lands: it turns from where it is (it is still on its
    // way left in the frame focus returns), never from either end.
    h.a.focusPane(1);
    h.t.frame();
    const turn = strip.glide orelse return error.FocusDidNotGlide;
    h.t.frame();
    const back = strip.glide orelse return error.FocusDidNotGlide;
    try testing.expectEqual(@as(usize, 1), try underlineCount(&h, back, k.accent));
    try testing.expect(turn.x < mid.x and turn.x > to.x);
    try testing.expect(back.x > turn.x and back.x < from.x);
    h.t.settle(1);
    try testing.expect(strip.glide == null);
    try testing.expect(!h.t.ctx.animating);
}

test "top bar density TBD-26: a narrow title sits centred on its mark and rises as hover brings its chips" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    // Narrow panes put the pickers below the title on demand.
    h.t.resize(700, 780);
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false}]
    );
    h.t.settle(1);
    const strip = &h.a.view.strip;
    try testing.expectEqual(@as(f32, 7), strip.panes[0].title_dy);
    try testing.expectEqual(@as(f32, 7), strip.panes[1].title_dy);
    const x0 = strip.panes[0].title_x;
    h.t.moveTo(x0 + 4, strip.panes[0].slot_rect.?.y + chrome.tab_height / 2);
    h.t.frame();
    h.t.frame();
    try testing.expect(strip.panes[0].title_dy > 0 and strip.panes[0].title_dy < 7);
    h.t.settle(1);
    try testing.expectEqual(@as(f32, 0), strip.panes[0].title_dy);
    try testing.expectEqual(@as(f32, 7), strip.panes[1].title_dy);
    try testing.expectEqual(x0, strip.panes[0].title_x);
}

test "top bar density TBD-27: a chip that goes fades in place before its room collapses" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    const strip = &h.a.view.strip;
    // Alpha's computer differs from the focused Beta's: shown.
    try testing.expectEqual(@as(f32, 1), strip.panes[0].computer_opacity);
    try replace(&h.a.chats,
        \\[{"id":"a","deviceId":"remote","title":"Alpha","spaceId":"remote-project","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Beta","spaceId":"remote-project","archived":false}]
    );
    h.t.frame();
    h.t.frame();
    try testing.expect(!strip.panes[0].computer);
    try testing.expect(strip.panes[0].computer_opacity > 0 and strip.panes[0].computer_opacity < 1);
    h.t.settle(1);
    try testing.expectEqual(@as(f32, 0), strip.panes[0].computer_opacity);
}

test "top bar density TBD-28: the first Cmd+D morphs the tab into the split pill, and back when the split closes" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    @import("top_bar_motion.zig").reset();
    h.a.settings.applyUiMode(.developer);
    h.t.settle(1);
    const single_w = h.a.view.strip.top_pill_w;
    try testing.expect(single_w > 0);
    // Enter the reveal edge on the split frame to watch the pill morph.
    h.t.ctx.input.mouse = .{ .x = (h.t.ctx.size.w + h.a.view.sidebar_width) / 2, .y = 1 };
    _ = h.t.shortcut(.{ .key = 'd', .cmd = true });
    h.t.frame();
    h.t.frame();
    const mid = h.a.view.strip.top_pill_w;
    h.t.settle(1);
    const split_w = h.a.view.strip.top_pill_w;
    try testing.expect(split_w != single_w);
    try testing.expect((mid - single_w) * (mid - split_w) < 0);
    // ⌘W closes the new pane: back to the single tab, eased the other way.
    _ = h.t.shortcut(.{ .key = 'w', .cmd = true });
    h.t.frame();
    h.t.frame();
    const back = h.a.view.strip.top_pill_w;
    h.t.settle(1);
    try testing.expect(h.a.tabs.layout() == null or h.a.tabs.layout().?.panes.items.len == 1);
    try testing.expectApproxEqAbs(single_w, h.a.view.strip.top_pill_w, 0.5);
    try testing.expect((back - split_w) * (back - single_w) < 0);
}

test "top bar density TBD-32: an idle mark's tooltip names the chat and Idle" {
    var h: Harness = undefined;
    try initSplit(&h);
    defer h.deinit();
    h.revealWorkspaceTabs();
    const title = h.topText("Beta") orelse return error.MissingSplitTitle;
    // The mark's box ends a gap before the pane count (`tab_parts.layout`).
    const count = h.topText("2") orelse return error.MissingSplitCount;
    const parts = @import("tab_parts.zig");
    const text = tipAt(&h, count.x - parts.part_gap - parts.bare_mark / 2, title.y + title.h / 2) orelse return error.MissingStateTooltip;
    try testing.expect(std.mem.startsWith(u8, text, "Beta · Idle"));
}

const Row = struct { x: f32, hidden: usize };

/// The active top-row tab's x and the "+N" count, read after two more
/// frames: an x is the one the previous frame laid out.
fn topRow(h: *Harness) !Row {
    h.t.frame();
    h.t.frame();
    return .{ .x = h.a.view.strip.top_active_x orelse return error.NoActiveTab, .hidden = h.a.view.strip.top_hidden };
}

test "top bar density TBD-31: opening or closing a split moves no top-row tab and changes no +N" {
    try splitKeepsTopRow();
}

test "top bar density TBD-31w: with Windows caption buttons too, a split moves no top-row tab and changes no +N" {
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    try splitKeepsTopRow();
}

fn splitKeepsTopRow() !void {
    const many =
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":false},
        \\ {"id":"b","deviceId":"local","title":"Beta","spaceId":"local-project","archived":false},
        \\ {"id":"c","deviceId":"local","title":"Gamma","spaceId":"local-project","archived":false},
        \\ {"id":"d","deviceId":"local","title":"Delta","spaceId":"local-project","archived":false},
        \\ {"id":"e","deviceId":"local","title":"Epsilon","spaceId":"local-project","archived":false},
        \\ {"id":"f","deviceId":"local","title":"Zeta","spaceId":"local-project","archived":false},
        \\ {"id":"g","deviceId":"local","title":"Eta","spaceId":"local-project","archived":false},
        \\ {"id":"i","deviceId":"local","title":"Theta","spaceId":"local-project","archived":false},
        \\ {"id":"j","deviceId":"local","title":"Iota","spaceId":"local-project","archived":false},
        \\ {"id":"k","deviceId":"local","title":"Kappa","spaceId":"local-project","archived":false},
        \\ {"id":"l","deviceId":"local","title":"Lambda","spaceId":"local-project","archived":false},
        \\ {"id":"m","deviceId":"local","title":"Mu","spaceId":"local-project","archived":false}]
    ;
    const ids = "abcdefgijklm";
    for ([_]bool{ false, true }) |zen| for ([_]bool{ true, false }) |sidebar| for ([_]usize{ 1, 3, 6, 12 }) |n| {
        // One Zen chat reads as a caption, not a tab: another design.
        if (zen and n == 1) continue;
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        @import("top_bar_motion.zig").reset();
        h.a.settings.applyUiMode(if (zen) .zen else .developer);
        try replace(&h.a.chats, many);
        for (1..n) |i| {
            h.a.newTab();
            h.a.openChat(ids[i .. i + 1], null);
        }
        h.a.view.sidebar_open = sidebar;
        if (!sidebar) h.a.view.sidebar_width = 0;
        h.t.settle(2);
        errdefer std.debug.print("zen={} sidebar={} n={d}\n", .{ zen, sidebar, n });
        const one = try topRow(&h);
        // 1 → 2 panes.
        h.press(.{ .key = 'd', .cmd = true });
        h.t.settle(2);
        try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
        h.revealWorkspaceTabs();
        const two = try topRow(&h);
        try testing.expectApproxEqAbs(one.x, two.x, 0.5);
        try testing.expectEqual(one.hidden, two.hidden);
        // 2 → 1.
        h.press(.{ .key = 'w', .cmd = true });
        h.t.settle(2);
        try testing.expect(h.a.tabs.layout() == null or h.a.tabs.layout().?.panes.items.len == 1);
        const back = try topRow(&h);
        try testing.expectApproxEqAbs(one.x, back.x, 0.5);
        try testing.expectEqual(one.hidden, back.hidden);
    };
}
