//! Rules for a top-row tab's parts (`tab_parts.zig`), across widths, agent
//! counts, working on and off, with and without a stack count.
const std = @import("std");
const parts = @import("tab_parts.zig");
const bar = @import("top_bar_rules.zig");
const testing = std.testing;

const Box = parts.Box;

const widths = [_]f32{ @floatFromInt(bar.tab_min_w), 140, 192, 240, 320 };
const agent_counts = [_]usize{ 0, 1, 2, 3, 5 };
const count_widths = [_]f32{ 0, 7, 13 };
const close_widths = [_]f32{ 0, 16 };

fn each(comptime check: fn (parts.Spec, parts.Parts) anyerror!void) !void {
    for (widths) |w| for (agent_counts) |agents| for (count_widths) |count_w| for (close_widths) |close_w| for ([_]bool{ false, true }) |working| {
        const spec: parts.Spec = .{ .width = w, .height = 28, .agents = agents, .count_w = count_w, .close_w = close_w, .working = working };
        try check(spec, parts.layout(spec));
    };
}

fn named(p: parts.Parts, out: *[8]Box) []const Box {
    var n: usize = 0;
    for (p.marks) |m| if (m) |b| {
        out[n] = b;
        n += 1;
    };
    if (p.count) |b| {
        out[n] = b;
        n += 1;
    }
    out[n] = p.status;
    n += 1;
    out[n] = p.title;
    n += 1;
    if (p.close) |b| {
        out[n] = b;
        n += 1;
    }
    return out[0..n];
}

test "tab parts: no two parts overlap except the front mark over the one behind it" {
    try each(struct {
        fn check(_: parts.Spec, p: parts.Parts) !void {
            var buf: [8]Box = undefined;
            const all = named(p, &buf);
            for (all, 0..) |a, i| for (all[i + 1 ..], i + 1..) |b, j| {
                const deliberate = i == 0 and j == 1 and p.marks[1] != null;
                if (deliberate) {
                    try testing.expect(a.intersects(b));
                    continue;
                }
                if (a.intersects(b)) {
                    std.debug.print("parts {d} and {d} overlap: {any} {any}\n", .{ i, j, a, b });
                    return error.PartsOverlap;
                }
            };
        }
    }.check);
}

test "tab parts: a stack shows at most two marks and rings the front one in its ground" {
    try testing.expectEqual(@as(usize, 1), parts.shownMarks(0));
    try testing.expectEqual(@as(usize, 1), parts.shownMarks(1));
    try testing.expectEqual(@as(usize, 2), parts.shownMarks(2));
    try testing.expectEqual(@as(usize, 2), parts.shownMarks(3));
    try testing.expectEqual(@as(usize, 2), parts.shownMarks(9));
    try each(struct {
        fn check(s: parts.Spec, p: parts.Parts) !void {
            try testing.expectEqual(parts.shownMarks(s.agents), p.markCount());
            const front = p.marks[0].?;
            // A lone mark is bare at 15 px; a stack's marks are 16 px discs.
            const front_w = if (p.marks[1] != null) parts.mark_box else parts.bare_mark;
            try testing.expectEqual(front_w, front.w);
            try testing.expectEqual(front_w, front.h);
            try testing.expectApproxEqAbs(s.height / 2, front.centerY(), 0.001);
            if (p.marks[1]) |rear| {
                try testing.expectEqual(parts.mark_box, rear.w);
                // A fixed step, on one centre line: two discs, not a stagger.
                try testing.expectEqual(parts.mark_step, rear.x - front.x);
                try testing.expectEqual(front.centerY(), rear.centerY());
                const r = p.ring.?;
                try testing.expect(parts.ring >= 1.5 and parts.ring <= 2);
                try testing.expectEqual(front.x - parts.ring, r.x);
                try testing.expectEqual(front.y - parts.ring, r.y);
                try testing.expectEqual(front.w + 2 * parts.ring, r.w);
                try testing.expectEqual(r.w, r.h);
                // The mark behind still shows more than it hides.
                try testing.expect(rear.right() - r.right() > rear.w / 2);
            } else try testing.expect(p.ring == null);
        }
    }.check);
}

test "tab parts: stacked marks sit on discs with their whole logo inside, and a lone mark stays bare" {
    try each(struct {
        fn check(_: parts.Spec, p: parts.Parts) !void {
            try testing.expectEqual(p.marks[1] != null, p.discs);
            if (!p.discs) {
                // One mark: its logo is its box, no disc.
                try testing.expectEqual(p.marks[0].?, p.logos[0].?);
                try testing.expect(p.logos[1] == null);
                return;
            }
            for (p.marks, p.logos) |disc, logo| {
                const d = disc.?;
                const l = logo.?;
                try testing.expectEqual(parts.stack_logo, l.w);
                try testing.expectEqual(l.w, l.h);
                // Centred, and wholly inside the circle, corners included.
                try testing.expectApproxEqAbs(d.x + d.w / 2, l.x + l.w / 2, 0.001);
                try testing.expectApproxEqAbs(d.centerY(), l.centerY(), 0.001);
                try testing.expect(l.w * std.math.sqrt2 <= d.w + 0.001);
            }
            // At least three quarters of the logo behind clears the ring, so
            // the agent can be told at a glance.
            try testing.expect(p.logos[1].?.right() - @max(p.logos[1].?.x, p.ring.?.right()) >= 0.75 * parts.stack_logo);
            // The ring hides less than a third of the disc behind: a crescent,
            // not a sliver.
            try testing.expect(p.marks[1].?.right() - p.ring.?.right() >= parts.mark_box * 2 / 3);
        }
    }.check);
}

test "tab parts: everything sits inside the tab on the marks' centre line, and the title never goes negative" {
    try each(struct {
        fn check(s: parts.Spec, p: parts.Parts) !void {
            const tab: Box = .{ .x = 0, .y = 0, .w = s.width, .h = s.height };
            var buf: [8]Box = undefined;
            for (named(p, &buf)) |b| {
                try testing.expect(b.inside(tab));
                try testing.expectApproxEqAbs(s.height / 2, b.centerY(), 0.001);
            }
            if (p.ring) |r| try testing.expect(r.inside(tab));
            try testing.expect(p.title.w >= 0);
            try testing.expectEqual(s.pad_l, p.lead.x);
            if (p.close) |c| try testing.expectEqual(s.width - s.pad_r, c.right());
        }
    }.check);
    // Narrower than any tab the strip lays out: nothing goes negative.
    var w: f32 = 0;
    while (w < 120) : (w += 1) {
        const p = parts.layout(.{ .width = w, .height = 28, .agents = 3, .count_w = 13, .close_w = 16 });
        try testing.expect(p.title.w >= 0);
    }
}

test "tab parts: the count follows the marks, the status box follows the count, the title follows both" {
    try each(struct {
        fn check(s: parts.Spec, p: parts.Parts) !void {
            const marks_end = (p.marks[1] orelse p.marks[0].?).right();
            if (p.count) |c| {
                try testing.expectEqual(marks_end + parts.part_gap, c.x);
                try testing.expectEqual(s.count_w, c.w);
                try testing.expectEqual(c.right() + parts.part_gap, p.status.x);
            } else {
                try testing.expect(s.count_w == 0);
                try testing.expectEqual(marks_end + parts.part_gap, p.status.x);
            }
            try testing.expectEqual(parts.status_box, p.status.w);
            try testing.expectEqual(p.status.right(), p.lead.right());
            try testing.expectEqual(p.lead.right() + s.title_gap, p.title.x);
            try testing.expectApproxEqAbs(parts.leadWidth(s.agents, s.count_w), p.lead.w, 0.001);
        }
    }.check);
}

test "tab parts: the working state moves nothing" {
    for (widths) |w| for (agent_counts) |agents| for (count_widths) |count_w| {
        const idle = parts.layout(.{ .width = w, .height = 28, .agents = agents, .count_w = count_w, .close_w = 16 });
        const working = parts.layout(.{ .width = w, .height = 28, .agents = agents, .count_w = count_w, .close_w = 16, .working = true });
        try testing.expectEqual(idle, working);
    };
}

test "tab parts: the title gets the room left between the lead and the close" {
    for (widths) |w| {
        const with_close = parts.layout(.{ .width = w, .height = 28, .agents = 2, .count_w = 7, .close_w = 16 });
        const without = parts.layout(.{ .width = w, .height = 28, .agents = 2, .count_w = 7 });
        try testing.expectEqual(with_close.title.x, without.title.x);
        try testing.expectApproxEqAbs(with_close.close.?.x - parts.title_space, with_close.title.right(), 0.001);
        try testing.expectApproxEqAbs(w - 8, without.title.right(), 0.001);
        // Wider tabs only widen the title.
        const wider = parts.layout(.{ .width = w + 40, .height = 28, .agents = 2, .count_w = 7, .close_w = 16 });
        try testing.expectEqual(with_close.lead, wider.lead);
        try testing.expectApproxEqAbs(with_close.title.w + 40, wider.title.w, 0.001);
    }
}

/// A one-agent tab's title room before the status box had a place of its
/// own: a 15 px mark 6 px before the title, and 6 px before a close.
fn roomBefore(w: f32, close_w: f32) f32 {
    return w - 16 - 15 - 6 - (if (close_w > 0) 6 + close_w else 0);
}

test "tab parts: the status box costs a one-agent tab's title at most status_cost, so titles that fit before still fit" {
    for (widths) |w| for (close_widths) |close_w| {
        const p = parts.layout(.{ .width = w, .height = 28, .agents = 1, .close_w = close_w });
        try testing.expect(roomBefore(w, close_w) - p.title.w <= parts.status_cost + 0.001);
        if (close_w > 0) try testing.expect(roomBefore(w, close_w) - p.title.w <= parts.status_cost - 2 + 0.001);
    };
    // The two tabs a Windows strip cut (caption buttons narrow the lane):
    // "New tab", about 48 px at the Developer tab's 12 px, in the 118 px
    // tab five tabs get; and "Rowan palette review", 122 px in Windows'
    // text, in a 192 px tab. Both close-carrying, both with room to spare.
    try testing.expect(parts.layout(.{ .width = 118, .height = 30, .agents = 1, .close_w = 16 }).title.w >= 53);
    try testing.expect(parts.layout(.{ .width = 192, .height = 30, .agents = 1, .close_w = 16 }).title.w >= 127);
}

test "tab parts: a lone bare mark and a stack's discs share one centre line, and the status box is 7 px" {
    for (widths) |w| for (count_widths) |count_w| {
        const lone = parts.layout(.{ .width = w, .height = 28, .agents = 1, .count_w = count_w });
        const stack = parts.layout(.{ .width = w, .height = 28, .agents = 2, .count_w = count_w });
        try testing.expectEqual(parts.bare_mark, lone.marks[0].?.w);
        try testing.expectEqual(parts.mark_box, stack.marks[0].?.w);
        try testing.expect(!lone.discs and stack.discs);
        try testing.expectEqual(lone.marks[0].?.centerY(), stack.marks[0].?.centerY());
        try testing.expectEqual(lone.status.centerY(), stack.status.centerY());
        try testing.expectEqual(parts.status_box, lone.status.w);
        try testing.expectEqual(lone.lead, parts.Box{ .x = lone.lead.x, .y = stack.lead.y, .w = lone.lead.w, .h = stack.lead.h });
        // A lone tab's lead is a disc step and a pixel narrower than a stack's.
        try testing.expectApproxEqAbs(stack.lead.w - (parts.mark_step + parts.mark_box - parts.bare_mark), lone.lead.w, 0.001);
    };
}
