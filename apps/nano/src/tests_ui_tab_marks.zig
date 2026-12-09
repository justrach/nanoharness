//! The top tab strip's agent marks, stack count and status slot, read from
//! the drawn UI tree. Synthetic chats and session states only; no engine.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const themes = @import("themes.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const testing = std.testing;

const none = std.math.maxInt(u32);

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

/// A top-row tab found by its title: the control that holds the text.
const Tab = struct {
    index: u32,
    title: ui.Rect,

    fn find(h: *Harness, title: []const u8) !Tab {
        const nodes = h.t.ctx.nodes.items;
        for (nodes, 0..) |node, ix| switch (node.content) {
            .text => |tx| {
                if (!std.mem.startsWith(u8, title, trimEllipsis(tx.str)) or tx.str.len == 0 or node.rect.w <= 0 or
                    !h.inWorkspaceStrip(ix) or node.rect.x < h.a.view.sidebar_width) continue;
                var parent = node.parent;
                while (parent != none) : (parent = nodes[parent].parent) {
                    const style = nodes[parent].style;
                    if (!style.control) continue;
                    // Fullscreen pane captions can show the same title below the peek.
                    if (h.a.view.full_screen and !(style.fixed and style.layer == 2)) {
                        var up = nodes[parent].parent;
                        var in_peek = false;
                        while (up != none) : (up = nodes[up].parent) {
                            if (nodes[up].style.fixed and nodes[up].style.layer == 2) in_peek = true;
                        }
                        if (!in_peek) break;
                    }
                    return .{ .index = parent, .title = node.rect };
                }
            },
            else => {},
        };
        std.debug.print("missing top tab titled \"{s}\"\n", .{title});
        return error.MissingTopTab;
    }

    fn trimEllipsis(s: []const u8) []const u8 {
        return if (std.mem.endsWith(u8, s, "…")) s[0 .. s.len - "…".len] else s;
    }

    fn rect(t: Tab, h: *Harness) ui.Rect {
        return h.t.ctx.nodes.items[t.index].rect;
    }

    /// `ix` is drawn inside this tab and not faded out.
    fn holds(t: Tab, h: *Harness, ix: usize) bool {
        const nodes = h.t.ctx.nodes.items;
        if (nodes[ix].rect.w <= 0 or nodes[ix].rect.h <= 0) return false;
        var at: u32 = @intCast(ix);
        while (at != none) : (at = nodes[at].parent) {
            if (nodes[at].style.opacity <= 0.01) return false;
            if (at == t.index) return true;
        }
        return false;
    }

    /// The agent marks before the title, in paint order.
    fn marks(t: Tab, h: *Harness, out: *[8]u32) []const u32 {
        var n: usize = 0;
        for (h.t.ctx.nodes.items, 0..) |node, ix| switch (node.content) {
            .image => |im| if (im.source == .encoded and node.rect.x + node.rect.w <= t.title.x + 0.1 and t.holds(h, ix) and n < out.len) {
                out[n] = @intCast(ix);
                n += 1;
            },
            else => {},
        };
        return out[0..n];
    }

    /// The working indicator: the bounds of its 2 px cells.
    fn indicator(t: Tab, h: *Harness) ?ui.Rect {
        var out: ?ui.Rect = null;
        for (h.t.ctx.nodes.items, 0..) |node, ix| {
            if (node.rect.w != 2 or node.rect.h != 2 or node.style.background == null or !t.holds(h, ix)) continue;
            const r = node.rect;
            out = if (out) |o| blk: {
                const x0 = @min(o.x, r.x);
                const y0 = @min(o.y, r.y);
                break :blk .{ .x = x0, .y = y0, .w = @max(o.x + o.w, r.x + r.w) - x0, .h = @max(o.y + o.h, r.y + r.h) - y0 };
            } else r;
        }
        return out;
    }

    /// A disc in the tab's ground drawn round the front mark, between it
    /// and the mark behind it: the widest opaque circle there that holds
    /// the front mark with 1.5 px to spare (a stacked mark's own disc is
    /// narrower).
    fn ring(t: Tab, h: *Harness, rear: u32, front: u32) ?u32 {
        const nodes = h.t.ctx.nodes.items;
        const f = nodes[front].rect;
        var best: ?u32 = null;
        for (nodes[rear + 1 .. front], rear + 1..) |node, ix| {
            const bg = node.style.background orelse continue;
            if (bg.a < 0.999 or !t.holds(h, ix)) continue;
            const r = node.rect;
            if (node.style.radius < r.w / 2 - 0.01) continue;
            if (r.x <= f.x - 1.5 + 0.01 and r.y <= f.y - 1.5 + 0.01 and
                r.x + r.w >= f.x + f.w + 1.5 - 0.01 and r.y + r.h >= f.y + f.h + 1.5 - 0.01)
            {
                if (best == null or r.w > nodes[best.?].rect.w) best = @intCast(ix);
            }
        }
        return best;
    }

    /// The circles a stacked mark sits on: opaque fill, edged, `mark_box`
    /// wide, in paint order.
    fn discs(t: Tab, h: *Harness, out: *[8]u32) []const u32 {
        const box = @import("tab_parts.zig").mark_box;
        var n: usize = 0;
        for (h.t.ctx.nodes.items, 0..) |node, ix| {
            const bg = node.style.background orelse continue;
            if (bg.a < 0.999 or node.style.border == null or !t.holds(h, ix) or n == out.len) continue;
            if (node.rect.w != box or node.rect.h != box or node.style.radius < box / 2 - 0.01) continue;
            out[n] = @intCast(ix);
            n += 1;
        }
        return out[0..n];
    }
};

fn overlaps(a: ui.Rect, b: ui.Rect) bool {
    const i = a.intersect(b);
    return i.w > 0.01 and i.h > 0.01;
}

/// Codegraff Light's shell in an opaque window, under the tab track.
fn lightTrack() ui.Color {
    const k = theme.colors(false);
    return themes.over(k.shell.alpha(1), k.ink(0.045));
}

/// A light opaque window with two top-row tabs: a parked split stacking a
/// Graff chat and a Claude Code chat, and a Codex chat, both working.
fn twoAgentStackWorking(h: *Harness) !void {
    try h.init(false);
    h.a.settings.applyUiMode(.zen);
    h.a.settings.setText("surface", "opaque");
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar notes","config":{"harness":"graff"}},
        \\ {"id":"b","title":"Updating and testing the release notes","config":{"harness":"claude-code"}},
        \\ {"id":"c","title":"Juniper review","config":{"harness":"codex"}}]
    );
    h.a.splitOpening(.horizontal, "b");
    h.a.newTab();
    h.a.openChat("c", null);
    try replace(&h.a.sessions,
        \\[{"chatId":"a","status":"working"},{"chatId":"c","status":"working"}]
    );
    for (h.a.sessions.items) |*s| s.updated_ms = h.a.nowMs();
    h.t.settle(2);
}

test "tab strip agent marks: a two-agent stack is two cut-out discs and the working indicator never covers a mark" {
    var h: Harness = undefined;
    try twoAgentStackWorking(&h);
    defer h.deinit();

    const stack = try Tab.find(&h, "Updating and testing the release notes");
    var buf: [8]u32 = undefined;
    const marks = stack.marks(&h, &buf);
    try testing.expectEqual(@as(usize, 2), marks.len);
    const nodes = h.t.ctx.nodes.items;
    const rear = nodes[marks[0]].rect;
    const front = nodes[marks[1]].rect;

    // Two marks may overlap only on purpose: the front one cut out of the
    // one behind it by a ring in the tab's own ground.
    const ring = stack.ring(&h, marks[0], marks[1]);
    if (overlaps(rear, front) and ring == null) {
        std.debug.print("stack marks overlap by {d:.1} px with no ring between them (rear {any}, front {any})\n", .{ rear.intersect(front).w, rear, front });
    }
    const indicator = stack.indicator(&h) orelse return error.MissingWorkingIndicator;
    const covers = overlaps(indicator, rear) or overlaps(indicator, front);
    if (covers) std.debug.print("working indicator {any} overlaps a mark (rear {any}, front {any})\n", .{ indicator, rear, front });

    const single = try Tab.find(&h, "Juniper review");
    var single_buf: [8]u32 = undefined;
    const single_marks = single.marks(&h, &single_buf);
    try testing.expectEqual(@as(usize, 1), single_marks.len);
    const single_mark = nodes[single_marks[0]].rect;
    const single_indicator = single.indicator(&h) orelse return error.MissingWorkingIndicator;
    const single_covers = overlaps(single_indicator, single_mark);
    if (single_covers) std.debug.print("active tab's working indicator {any} overlaps its mark {any}\n", .{ single_indicator, single_mark });

    try testing.expect(!overlaps(rear, front) or ring != null);
    if (ring) |ix| {
        const want = lightTrack();
        const got = nodes[ix].style.background.?;
        try testing.expectApproxEqAbs(want.r, got.r, 0.004);
        try testing.expectApproxEqAbs(want.g, got.g, 0.004);
        try testing.expectApproxEqAbs(want.b, got.b, 0.004);
    }
    try testing.expect(!covers);
    try testing.expect(!single_covers);
}

/// A window with a parked split stacking `agents` agents (one pane each)
/// beside an active Codex chat, in `surface`; `working` sets the stack's
/// titled chat and the Codex chat working.
fn stackScene(h: *Harness, dark: bool, surface: []const u8, agents: usize, working: bool) !void {
    try h.init(dark);
    h.a.settings.applyUiMode(.zen);
    h.a.settings.setText("surface", surface);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar notes","config":{"harness":"graff"}},
        \\ {"id":"b","title":"Updating and testing the release notes","config":{"harness":"claude-code"}},
        \\ {"id":"d","title":"Willow layout","config":{"harness":"cursor"}},
        \\ {"id":"c","title":"Juniper review","config":{"harness":"codex"}}]
    );
    if (agents >= 3) h.a.splitOpening(.horizontal, "d");
    h.a.splitOpening(.horizontal, "b");
    h.a.newTab();
    h.a.openChat("c", null);
    try setWorking(h, working);
}

fn setWorking(h: *Harness, working: bool) !void {
    try replace(&h.a.sessions, if (working)
        \\[{"chatId":"b","status":"working"},{"chatId":"c","status":"working"}]
    else
        \\[]
    );
    for (h.a.sessions.items) |*s| s.updated_ms = h.a.nowMs();
    h.t.settle(2);
}

const stack_title = "Updating and testing the release notes";

/// What the drawn tree paints under `tab`: the window's own tint (its shell,
/// which a frosted window's glass is tinted with, or fullscreen's black),
/// then every ancestor's fill down to the tab's own, in order.
fn paintedGround(h: *Harness, tab: Tab, dark: bool, frosted: bool) ui.Color {
    const nodes = h.t.ctx.nodes.items;
    var chain: [64]u32 = undefined;
    var n: usize = 0;
    var at: u32 = tab.index;
    while (at != none and n < chain.len) : (at = nodes[at].parent) {
        chain[n] = at;
        n += 1;
    }
    const k = @import("surface_palette.zig").apply(theme.colors(dark), frosted);
    var ground = if (h.a.view.full_screen) ui.Color.black else k.shell.alpha(1);
    while (n > 0) {
        n -= 1;
        if (nodes[chain[n]].style.background) |bg| if (bg.a > 0) {
            ground = themes.over(ground, bg);
        };
    }
    return ground;
}

fn expectRingIsGround(h: *Harness, title: []const u8, dark: bool, frosted: bool) !ui.Color {
    const tab = try Tab.find(h, title);
    var buf: [8]u32 = undefined;
    const marks = tab.marks(h, &buf);
    try testing.expectEqual(@as(usize, 2), marks.len);
    const ring = tab.ring(h, marks[0], marks[1]) orelse return error.MissingMarkRing;
    const got = h.t.ctx.nodes.items[ring].style.background.?;
    const want = paintedGround(h, tab, dark, frosted);
    if (@abs(want.r - got.r) > 0.004 or @abs(want.g - got.g) > 0.004 or @abs(want.b - got.b) > 0.004) {
        std.debug.print("ring {any} is not the tab's ground {any} (dark {}, frosted {}, full screen {})\n", .{ got, want, dark, frosted, h.a.view.full_screen });
        return error.RingIsNotTheGround;
    }
    try expectWholeDiscs(h, tab, marks, ring, want);
    return got;
}

/// Each stacked logo sits whole inside its own disc; the disc behind is a
/// full circle painted before the ring (a crescent once the ring and the
/// front disc cover its left side), and every disc stands apart from the
/// tab's ground by 3:1 or by an opaque edge at 1.4:1.
fn expectWholeDiscs(h: *Harness, tab: Tab, marks: []const u32, ring: u32, ground: ui.Color) !void {
    const nodes = h.t.ctx.nodes.items;
    var buf: [8]u32 = undefined;
    const discs = tab.discs(h, &buf);
    try testing.expectEqual(@as(usize, 2), discs.len);
    // Paint order: disc behind, its logo, the ring, the front disc, its logo.
    try testing.expect(discs[0] < marks[0] and marks[0] < ring and ring < discs[1] and discs[1] < marks[1]);
    for (discs, marks) |d, m| {
        const disc = nodes[d].rect;
        const logo = nodes[m].rect;
        try testing.expect(logo.x >= disc.x and logo.y >= disc.y and
            logo.x + logo.w <= disc.x + disc.w and logo.y + logo.h <= disc.y + disc.h);
        // Inside the circle itself, corners included, and centred on it.
        try testing.expect(logo.w * std.math.sqrt2 <= disc.w + 0.01);
        try testing.expectApproxEqAbs(disc.x + disc.w / 2, logo.x + logo.w / 2, 0.01);
        try testing.expectApproxEqAbs(disc.y + disc.h / 2, logo.y + logo.h / 2, 0.01);
        const fill = nodes[d].style.background.?;
        const edge = nodes[d].style.border.?;
        if (!(theme.contrast(fill, ground) >= 3 or (edge.a > 0.999 and theme.contrast(edge, ground) >= 1.4))) {
            std.debug.print("disc fill {any} edge {any} blend into ground {any}\n", .{ fill, edge, ground });
            return error.DiscBlendsIntoGround;
        }
    }
    // The ring and the front disc cover less than a third of the disc behind.
    const r = nodes[ring].rect;
    const rear = nodes[discs[0]].rect;
    try testing.expect(rear.x + rear.w - (r.x + r.w) >= rear.w * 2 / 3);
}

/// A one-agent tab: no disc, and one bare mark `bare_mark` wide on the
/// tab's centre line, where a stack's discs sit too.
fn expectNoDisc(h: *Harness, title: []const u8) !void {
    const tab = try Tab.find(h, title);
    var buf: [8]u32 = undefined;
    try testing.expectEqual(@as(usize, 0), tab.discs(h, &buf).len);
    var marks_buf: [8]u32 = undefined;
    const marks = tab.marks(h, &marks_buf);
    try testing.expectEqual(@as(usize, 1), marks.len);
    const mark = h.t.ctx.nodes.items[marks[0]].rect;
    try testing.expectEqual(@import("tab_parts.zig").bare_mark, mark.w);
    const r = tab.rect(h);
    try testing.expectApproxEqAbs(r.y + r.h / 2, mark.y + mark.h / 2, 0.5);
    var stack_buf: [8]u32 = undefined;
    const stack = try Tab.find(h, stack_title);
    const discs = stack.discs(h, &stack_buf);
    if (discs.len > 0) {
        const d = h.t.ctx.nodes.items[discs[0]].rect;
        try testing.expectApproxEqAbs(d.y + d.h / 2, mark.y + mark.h / 2, 0.5);
    }
}

test "tab strip agent marks: stacked marks sit whole on discs that stand off the tab, ringed in its own ground, inactive, hovered and active, light and dark, opaque and frosted; a lone mark has no disc" {
    for ([_]bool{ false, true }) |dark| for ([_][]const u8{ "opaque", "frosted" }) |surface| {
        const frosted = std.mem.eql(u8, surface, "frosted");
        var h: Harness = undefined;
        try stackScene(&h, dark, surface, 2, true);
        defer h.deinit();

        const resting = try expectRingIsGround(&h, stack_title, dark, frosted);
        try expectNoDisc(&h, "Juniper review");

        const r = (try Tab.find(&h, stack_title)).rect(&h);
        h.t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
        h.t.advance(0.5);
        h.t.settle(1);
        const hovered = try expectRingIsGround(&h, stack_title, dark, frosted);
        try testing.expect(!std.meta.eql(resting, hovered));

        // Active: the split's tabs over its pane headings.
        h.t.moveTo(1, 400);
        h.a.showTab(0);
        h.t.settle(2);
        h.revealWorkspaceTabs();
        const active = try expectRingIsGround(&h, stack_title, dark, frosted);
        try testing.expect(!std.meta.eql(resting, active));

        // Fullscreen's revealed tab row, parked and over black.
        h.a.showTab(1);
        h.a.setFullScreen(true);
        h.t.settle(2);
        h.t.moveTo(600, 2);
        h.t.settle(2);
        try testing.expect(h.a.view.fs_top_peek);
        _ = try expectRingIsGround(&h, stack_title, true, false);
        try expectNoDisc(&h, "Juniper review");
    };
}

test "tab strip agent marks: the working indicator sits in its own box on the marks' centre line, at 3:1 on the tab" {
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |reduced| {
        var h: Harness = undefined;
        try stackScene(&h, dark, "opaque", 2, true);
        defer h.deinit();
        h.t.ctx.reduced_motion = reduced;
        h.t.advance(0.6);
        h.t.settle(1);
        for ([_][]const u8{ stack_title, "Juniper review" }) |title| {
            const tab = try Tab.find(&h, title);
            const tab_rect = tab.rect(&h);
            var buf: [8]u32 = undefined;
            const marks = tab.marks(&h, &buf);
            const indicator = tab.indicator(&h) orelse return error.MissingWorkingIndicator;
            const nodes = h.t.ctx.nodes.items;
            for (marks) |m| {
                const mark = nodes[m].rect;
                try testing.expect(!overlaps(indicator, mark));
                try testing.expect(indicator.x >= mark.x + mark.w);
                try testing.expectApproxEqAbs(mark.y + mark.h / 2, indicator.y + indicator.h / 2, 0.5);
            }
            try testing.expect(indicator.x + indicator.w <= tab.title.x);
            try testing.expect(indicator.y >= tab_rect.y and indicator.y + indicator.h <= tab_rect.y + tab_rect.h);
            // Its brightest cell, the head of the wave, reads at 3:1 on the
            // tab's own ground.
            const ground = paintedGround(&h, tab, dark, false);
            var head: ?ui.Color = null;
            for (nodes, 0..) |node, ix| {
                if (node.rect.w != 2 or node.rect.h != 2 or !tab.holds(&h, ix)) continue;
                const bg = node.style.background orelse continue;
                if (head == null or bg.a > head.?.a) head = bg;
            }
            try testing.expect(head.?.a > 0.99);
            try testing.expect(theme.contrast(head.?, ground) >= 3);
        }
        if (reduced) {
            // Reduced motion: the wave holds still.
            const before = (try Tab.find(&h, "Juniper review")).indicator(&h).?;
            var cells: [6]ui.Color = undefined;
            collectCells(&h, try Tab.find(&h, "Juniper review"), &cells);
            h.t.advance(1.3);
            h.t.settle(1);
            var later: [6]ui.Color = undefined;
            collectCells(&h, try Tab.find(&h, "Juniper review"), &later);
            try testing.expectEqual(before, (try Tab.find(&h, "Juniper review")).indicator(&h).?);
            for (cells, later) |x, y| try testing.expect(std.meta.eql(x, y));
        }
    };
}

fn collectCells(h: *Harness, tab: Tab, out: *[6]ui.Color) void {
    var n: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, ix| {
        if (node.rect.w != 2 or node.rect.h != 2 or !tab.holds(h, ix) or n == out.len) continue;
        out[n] = node.style.background orelse continue;
        n += 1;
    }
}

test "tab strip agent marks: a stack's count follows its marks, and more than two agents still show two marks" {
    for ([_]usize{ 2, 3 }) |agents| {
        var h: Harness = undefined;
        try stackScene(&h, false, "opaque", agents, false);
        defer h.deinit();
        const tab = try Tab.find(&h, stack_title);
        var buf: [8]u32 = undefined;
        const marks = tab.marks(&h, &buf);
        try testing.expectEqual(@as(usize, 2), marks.len);
        const nodes = h.t.ctx.nodes.items;
        // A stack's marks end where the disc behind ends.
        var disc_buf: [8]u32 = undefined;
        const discs = tab.discs(&h, &disc_buf);
        try testing.expectEqual(@as(usize, 2), discs.len);
        var marks_end: f32 = 0;
        var mark_mid: f32 = 0;
        for (discs) |d| {
            marks_end = @max(marks_end, nodes[d].rect.x + nodes[d].rect.w);
            mark_mid = nodes[d].rect.y + nodes[d].rect.h / 2;
        }
        const label = if (agents == 3) "3" else "2";
        var count: ?ui.Rect = null;
        for (nodes, 0..) |node, ix| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, label) and tab.holds(&h, ix)) {
                count = node.rect;
            },
            else => {},
        };
        const c = count orelse return error.MissingStackCount;
        const parts = @import("tab_parts.zig");
        // Directly after the marks, on their line, before the title.
        try testing.expectApproxEqAbs(marks_end + parts.part_gap, c.x, 0.5);
        try testing.expectApproxEqAbs(mark_mid, c.y + c.h / 2, 1);
        try testing.expect(c.x + c.w < tab.title.x);
        // Its name says what it counts.
        h.t.moveTo(c.x + c.w / 2, c.y + c.h / 2);
        h.t.advance(0.8);
        const tip = h.t.tooltipText() orelse return error.MissingCountTooltip;
        var want: [32]u8 = undefined;
        try testing.expectEqualStrings(try std.fmt.bufPrint(&want, "{d} panes", .{agents}), tip);
    }
}

test "tab strip agent marks: the title keeps its place and width as work starts and stops, clear of the marks, count and close" {
    var h: Harness = undefined;
    try stackScene(&h, false, "opaque", 3, false);
    defer h.deinit();
    const titles = [_][]const u8{ stack_title, "Juniper review" };
    var idle: [2]struct { title: ui.Rect, tab: ui.Rect } = undefined;
    for (titles, &idle) |title, *out| {
        const tab = try Tab.find(&h, title);
        out.* = .{ .title = tab.title, .tab = tab.rect(&h) };
    }
    for ([_]bool{ true, false, true }) |working| {
        try setWorking(&h, working);
        for (titles, idle) |title, was| {
            const now = try Tab.find(&h, title);
            try testing.expectApproxEqAbs(was.title.x, now.title.x, 0.01);
            try testing.expectApproxEqAbs(was.title.w, now.title.w, 0.01);
            try testing.expectApproxEqAbs(was.tab.x, now.rect(&h).x, 0.01);
            try testing.expectApproxEqAbs(was.tab.w, now.rect(&h).w, 0.01);
        }
    }
    // The long title is cut at its end, inside the room the parts leave.
    const stack = try Tab.find(&h, stack_title);
    const nodes = h.t.ctx.nodes.items;
    const text = for (nodes, 0..) |node, ix| switch (node.content) {
        .text => |tx| if (std.mem.endsWith(u8, tx.str, "…") and stack.holds(&h, ix)) break tx.str,
        else => {},
    } else return error.TitleNotCut;
    try testing.expect(std.mem.startsWith(u8, stack_title, text[0 .. text.len - "…".len]));
    const r = stack.rect(&h);
    try testing.expect(stack.title.x + stack.title.w <= r.x + r.w - 8 + 0.01);
    var buf: [8]u32 = undefined;
    for (stack.marks(&h, &buf)) |m| try testing.expect(nodes[m].rect.x + nodes[m].rect.w <= stack.title.x);

    // The active tab's close keeps its own room after the title.
    const single = try Tab.find(&h, "Juniper review");
    const close = for (nodes, 0..) |node, ix| switch (node.content) {
        .image => |im| if (im.source == .encoded and std.mem.eql(u8, im.source.encoded, @import("icons_svg").get("close")) and single.holds(&h, ix)) break node.rect,
        else => {},
    } else return error.MissingClose;
    try testing.expect(single.title.x + single.title.w <= close.x);
}

test "tab strip agent marks: a finished tab's check sits whole in its 7 px status box at 3:1 on the tab" {
    const parts = @import("tab_parts.zig");
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        h.a.settings.setText("surface", "opaque");
        try replace(&h.a.chats,
            \\[{"id":"a","title":"Cedar notes","config":{"harness":"graff"},"lastMessageAt":"2026-11-30T00:00:00Z"},
            \\ {"id":"b","title":"Juniper review","config":{"harness":"codex"}}]
        );
        // "a" sits in an inactive tab while a run of it finishes.
        h.a.openChatInTab("b");
        h.t.settle(1);
        for ([_][]const u8{
            \\[{"chatId":"a","status":"working","lastCompletedTurn":"turn-1","updatedAt":"2026-11-30T00:00:02Z"}]
            ,
            \\[{"chatId":"a","status":"idle","lastCompletedTurn":"turn-2","updatedAt":"2026-11-30T00:00:03Z"}]
        }) |rows| {
            try replace(&h.a.sessions, rows);
            h.t.settle(1);
        }
        try testing.expectEqual(@import("session_state.zig").State.finished, @import("view_status.zig").ofId(&h.a, "a"));
        if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
            var buf: [1024]u8 = undefined;
            const path = try std.fmt.bufPrint(&buf, "{s}/finished-check-{s}.png", .{ std.mem.span(dir), if (dark) "dark" else "light" });
            h.t.screenshot(path) catch {};
        }
        const tab = try Tab.find(&h, "Cedar notes");
        const nodes = h.t.ctx.nodes.items;
        const check = for (nodes, 0..) |node, ix| switch (node.content) {
            .image => |im| if (im.source == .encoded and std.mem.eql(u8, im.source.encoded, @import("icons_svg").get("check")) and tab.holds(&h, ix)) break ix,
            else => {},
        } else return error.MissingCheck;
        const r = nodes[check].rect;
        try testing.expectEqual(parts.status_box, r.w);
        try testing.expect(r.x + r.w <= tab.title.x);
        const tint = nodes[check].content.image.tint orelse return error.UntintedCheck;
        const ground = paintedGround(&h, tab, dark, false);
        if (theme.contrast(tint, ground) < 3) {
            std.debug.print("check {any} on {any}: {d:.2}:1\n", .{ tint, ground, theme.contrast(tint, ground) });
            return error.CheckBelowThreeToOne;
        }
    }
}

/// Windows draws the same text a little wider than other hosts: "Rowan
/// palette review" measures 120 px on macOS and 122 px on Windows CI, about
/// 1/60 more. Off Windows a title must still fit at that width, so a layout
/// that fits only macOS text fails here first; on Windows its own measured
/// text is already the wider one and must simply fit.
const windows_text_scale: f32 = if (@import("builtin").os.tag == .windows) 1 else 122.0 / 120.0;

test "tab strip agent marks: under Windows caption buttons a title that fit before is never cut, in a window and in fullscreen" {
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    try replace(&h.a.chats,
        \\[{"id":"a","title":"Cedar layout audit","config":{"harness":"graff"}},
        \\ {"id":"b","title":"Rowan palette review","config":{"harness":"graff"}}]
    );
    h.a.newTab();
    h.a.openChat("b", null);
    h.a.showTab(0);
    h.t.settle(2);
    // Every frame and title is checked before the test fails, so one run
    // reports the window and fullscreen alike.
    var cut: usize = 0;
    for ([_]bool{ false, true }) |full| {
        if (full) {
            h.a.setFullScreen(true);
            h.t.settle(2);
            h.t.moveTo(600, 2);
            h.t.settle(2);
            try testing.expect(h.a.view.fs_top_peek);
        }
        const frame = if (full) "fullscreen" else "window";
        for ([_][]const u8{ "Cedar layout audit", "Rowan palette review" }) |title| {
            const tab = try Tab.find(&h, title);
            const nodes = h.t.ctx.nodes.items;
            const text = for (nodes, 0..) |node, ix| switch (node.content) {
                .text => |tx| if (std.mem.eql(u8, tx.str, title) and tab.holds(&h, ix)) break ix,
                else => {},
            } else {
                std.debug.print("\"{s}\" is cut ({s})\n", .{ title, frame });
                cut += 1;
                continue;
            };
            const room = nodes[nodes[text].parent].rect.w;
            const needs = nodes[text].rect.w * windows_text_scale;
            if (needs > room + 0.01) {
                std.debug.print("\"{s}\" needs {d:.1} px (drawn {d} px) in {d} px ({s})\n", .{ title, needs, nodes[text].rect.w, room, frame });
                cut += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 0), cut);
}
