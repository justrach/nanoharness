//! A top-row tab's parts, left to right, as pure geometry the renderer only
//! reads (`view_tab_strip_render.zig`):
//!
//!     [front mark][mark behind] [count] [status] [title…]      [×]
//!
//! - One agent mark per tab, bare, in a 15 px box. A tab that stacks chats
//!   from several agents shows at most two (`max_marks`). Each sits on its
//!   own 16 px disc with the logo inset inside it (`stack_logo`), the second
//!   disc `mark_step` to the right and behind the first. A ring in the
//!   tab's own ground, `ring` wider than the front disc on every side, is
//!   painted between them: the disc behind shows as a clean crescent and
//!   its logo stays whole, never a clipped glyph.
//! - The stack's count follows the marks directly; it stands for the rest
//!   when more than two agents share the tab.
//! - The status glyph (the working spinner, a dot, a check) has its own box
//!   after them, always reserved: nothing moves when it comes or goes.
//! - The title takes what is left and is cut at its end; the close keeps its
//!   own room at the trailing edge.
//!
//! Std only, so a test can call it without drawing anything.
const std = @import("std");

/// A stacked mark's disc, square.
pub const mark_box: f32 = 16;
/// A lone mark's box, square: the bare logo, as wide as the strip drew it
/// before stacks had discs.
pub const bare_mark: f32 = 15;
/// How far right the disc behind the front one starts: they overlap by
/// `mark_box - mark_step`.
pub const mark_step: f32 = 13;
/// A stacked mark's logo, centred on its disc.
pub const stack_logo: f32 = 11;
/// The ground-colour ring that cuts the front mark out of the one behind.
pub const ring: f32 = 2;
/// The most marks a tab shows; its count names the rest.
pub const max_marks: usize = 2;
/// Between the marks, the count and the status box. The status glyphs
/// carry their own side bearing (the spinner is 5 px in its 7 px box), so
/// 3 px reads as the same gap the title's 4 px does.
pub const part_gap: f32 = 3;
/// The title's gap after the status box, and before the close.
pub const title_space: f32 = 4;
/// The most title room the reserved status box (and a second mark's step,
/// which a stack pays for separately) costs a one-agent tab, against the
/// strip before it had one: a 15 px mark, 6 px before the title, 6 px
/// before the close. 8 px, 6 where the tab keeps room for its close.
/// Small enough that a short title that fit before still fits, "New tab"
/// in the narrowest tab of a crowded strip included.
pub const status_cost: f32 = 8;
/// The status glyph's box, square, centred on the marks' centre line: the
/// spinner (5 px) and dots (6 px) with room around them, the check at 7.
pub const status_box: f32 = 7;
/// The count's line box.
pub const count_line: f32 = 12;

pub const Box = struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub fn right(b: Box) f32 {
        return b.x + b.w;
    }

    pub fn bottom(b: Box) f32 {
        return b.y + b.h;
    }

    pub fn centerY(b: Box) f32 {
        return b.y + b.h / 2;
    }

    /// The two share some area (touching edges don't count).
    pub fn intersects(a: Box, b: Box) bool {
        return @min(a.right(), b.right()) - @max(a.x, b.x) > 0.001 and
            @min(a.bottom(), b.bottom()) - @max(a.y, b.y) > 0.001;
    }

    pub fn inside(b: Box, outer: Box) bool {
        return b.x >= outer.x - 0.001 and b.y >= outer.y - 0.001 and
            b.right() <= outer.right() + 0.001 and b.bottom() <= outer.bottom() + 0.001;
    }
};

pub const Spec = struct {
    /// The tab's outer size.
    width: f32,
    height: f32,
    pad_l: f32 = 8,
    pad_r: f32 = 8,
    /// Distinct agents among the tab's chats. Zero (a blank tab) still
    /// shows one box, for its fallback glyph.
    agents: usize,
    /// The count's measured text width; zero for a tab without a count.
    count_w: f32 = 0,
    /// A status glyph shows. Read by nothing: its box is always reserved.
    working: bool = false,
    /// The trailing close's own width; zero when the tab has none.
    close_w: f32 = 0,
    /// Between the leading group and the title, and the title and close.
    title_gap: f32 = title_space,
    /// The title's line box.
    title_line: f32 = 14,
};

pub const Parts = struct {
    /// `[0]` is the front mark (the titled chat's), `[1]` the one behind:
    /// a lone mark's logo box, or a stacked mark's disc.
    marks: [max_marks]?Box,
    /// Each mark's logo: the mark's own box when it stands alone, inset
    /// on its disc (`stack_logo`) in a stack.
    logos: [max_marks]?Box,
    /// The marks sit on discs: two of them show.
    discs: bool,
    /// The ground-colour disc round the front mark, when two marks show.
    ring: ?Box,
    count: ?Box,
    status: Box,
    /// Everything before the title: marks, count and status.
    lead: Box,
    title: Box,
    close: ?Box,

    pub fn markCount(p: Parts) usize {
        return @as(usize, @intFromBool(p.marks[0] != null)) + @intFromBool(p.marks[1] != null);
    }
};

/// How many marks a tab with `agents` distinct agents shows.
pub fn shownMarks(agents: usize) usize {
    return std.math.clamp(agents, 1, max_marks);
}

/// The leading group's width: marks, count and status box.
pub fn leadWidth(agents: usize, count_w: f32) f32 {
    const marks_w = if (shownMarks(agents) == 1) bare_mark else mark_box + @as(f32, @floatFromInt(shownMarks(agents) - 1)) * mark_step;
    const count_room = if (count_w > 0) count_w + part_gap else 0;
    return marks_w + part_gap + count_room + status_box;
}

/// A stacked mark's logo, centred on its disc.
fn inset(disc: Box) Box {
    const d = (disc.w - stack_logo) / 2;
    return .{ .x = disc.x + d, .y = disc.y + d, .w = stack_logo, .h = stack_logo };
}

pub fn layout(s: Spec) Parts {
    const mid = s.height / 2;
    const x0 = s.pad_l;
    const n = shownMarks(s.agents);
    // A lone mark is bare at `bare_mark`; a stack's marks are discs.
    const front_w = if (n == 2) mark_box else bare_mark;
    const front: Box = .{ .x = x0, .y = mid - front_w / 2, .w = front_w, .h = front_w };
    var marks: [max_marks]?Box = .{ front, null };
    var logos: [max_marks]?Box = .{ front, null };
    var ring_box: ?Box = null;
    var end = front.right();
    if (n == 2) {
        const rear: Box = .{ .x = x0 + mark_step, .y = front.y, .w = mark_box, .h = mark_box };
        marks[1] = rear;
        logos = .{ inset(front), inset(rear) };
        ring_box = .{ .x = front.x - ring, .y = front.y - ring, .w = mark_box + 2 * ring, .h = mark_box + 2 * ring };
        end = rear.right();
    }
    var count: ?Box = null;
    if (s.count_w > 0) {
        count = .{ .x = end + part_gap, .y = mid - count_line / 2, .w = s.count_w, .h = count_line };
        end = count.?.right();
    }
    const status: Box = .{ .x = end + part_gap, .y = mid - status_box / 2, .w = status_box, .h = status_box };
    const lead: Box = .{ .x = x0, .y = mid - mark_box / 2, .w = status.right() - x0, .h = mark_box };
    var close: ?Box = null;
    var title_end = s.width - s.pad_r;
    if (s.close_w > 0) {
        close = .{ .x = s.width - s.pad_r - s.close_w, .y = mid - s.close_w / 2, .w = s.close_w, .h = s.close_w };
        title_end = close.?.x - s.title_gap;
    }
    const title_x = lead.right() + s.title_gap;
    return .{
        .marks = marks,
        .logos = logos,
        .discs = n == 2,
        .ring = ring_box,
        .count = count,
        .status = status,
        .lead = lead,
        .title = .{ .x = title_x, .y = mid - s.title_line / 2, .w = @max(0, title_end - title_x), .h = s.title_line },
        .close = close,
    };
}
