//! What every popup menu shares: one lit row, which is the row Return
//! picks, whether the pointer or the keys put it there; Up, Down and
//! Return for menus that had only Escape; and a row's shortcut, read from
//! the user's binding, at its right end.
//!
//! The pattern is the panel menu's (`rowImpl` in view_tab_strip_menus.zig):
//! hover writes the keyboard's cursor, only the cursor's row is filled, and
//! the current choice shows a trailing check rather than a fill. Hover is
//! ignored after a keypress until the pointer moves (nanoui's
//! `keyboard_hides_hover`, and `kit.pointerMoved` here).
//!
//! A menu with a submenu beside it keeps an `Aim`: while the pointer heads
//! for the open submenu (the safe triangle, `menu_geometry.decide`), the
//! row that owns it stays lit and the rows it crosses neither light nor
//! open their own. The keys always win: a keypress drops the hold.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const rules = @import("rules.zig");
const shortcuts = @import("shortcuts.zig");
const settings = @import("settings.zig");
const mg = @import("menu_geometry.zig");

/// The row a menu lights: the one under a pointer that moved this frame,
/// else the keyboard's. A still pointer never takes the highlight back from
/// the keys.
pub fn litIndex(cursor: ?usize, hovered: ?usize, pointer_moved: bool) ?usize {
    if (pointer_moved) if (hovered) |h| return h;
    return cursor;
}

/// `litIndex` in a menu whose submenu may be open beside it. While the
/// pointer aims at the submenu (`holding`) the cursor stays on the row that
/// owns it, whatever the pointer crosses. On the frame the hold ends
/// (`released`: a stall, or a step out of the triangle) the row under the
/// pointer takes the cursor even if the pointer has stopped there.
pub fn litIndexAiming(cursor: ?usize, hovered: ?usize, pointer_moved: bool, holding: bool, released: bool) ?usize {
    if (holding) return cursor;
    return litIndex(cursor, hovered, pointer_moved or released);
}

/// The pointer's path toward a menu's open submenu, judged once a frame by
/// the safe-triangle rule (`menu_geometry.shouldHoldSubmenu`).
pub const Aim = struct {
    path: mg.Tracker = .{},
    /// This frame's answer: the pointer is heading for the submenu.
    holding: bool = false,
    /// The hold ended this frame: the row under the pointer takes the
    /// cursor at once, still pointer or not.
    released: bool = false,

    /// Before the parent menu's rows, with the open submenu's card as last
    /// drawn (null when none is open) and the side it hangs on. True while
    /// the pointer aims at it. Asks for a frame when the stall timeout
    /// ends, so a still pointer gets the menu back without moving.
    pub fn update(a: *Aim, c: *ui.Context, submenu: ?ui.Rect, side: mg.Side) bool {
        const p = c.input.mouse;
        a.path.note(p, c.time);
        const was = a.holding;
        a.holding = holds(a.path, p, submenu, side, c.time);
        a.released = was and !a.holding;
        const target = submenu orelse return false;
        if (a.holding and !mg.pointInRect(p, target, mg.default_margin)) {
            const left = mg.default_idle_s - (c.time - a.path.last_move_s);
            if (left > 0) c.frameIn(@floatCast(left + 0.001));
        }
        return a.holding;
    }

    /// The keys moved: they own the cursor until the pointer moves again,
    /// and the next step is judged afresh.
    pub fn keyed(a: *Aim) void {
        a.* = .{};
    }

    fn holds(path: mg.Tracker, p: ui.Point, submenu: ?ui.Rect, side: mg.Side, now: f64) bool {
        const target = submenu orelse return false;
        if (!mg.enabled) return false;
        const prev = path.previous() orelse return false;
        return mg.shouldHoldSubmenu(p, prev, target, side, now, path.last_move_s, mg.default_idle_s);
    }

    /// The debug triangle and trail (`NANO_MENU_AIM_DEBUG=1`, or a test's
    /// `menu_geometry.debug`), over everything.
    pub fn overlay(a: *const Aim, c: *ui.Context, key: []const u8, submenu: ?ui.Rect) void {
        if (!mg.debugOn()) return;
        const sub = submenu orelse return;
        ui.key(c, key);
        const cv = ui.canvas(c, .{
            .absolute = true,
            .fixed = true,
            .width = .{ .px = c.size.w },
            .height = .{ .px = c.size.h },
            .layer = 20,
        });
        const mouse = c.input.mouse;
        var buf: [mg.trail_cap]ui.Point = undefined;
        mg.paintDebug(cv, mg.fromCursor(mouse, sub), a.path.copyTrail(&buf), !sub.contains(mouse));
    }
};

/// Row `d`, the `index`th of its menu, under a cursor kept in `cursor`
/// (a `*usize` or a `*?usize`): a moved pointer over it moves the cursor
/// here. True when it is the lit row. Rows drawn earlier in this pass with
/// the old cursor are redrawn in the same frame (`c.changed`).
pub fn track(d: ui.Div, index: usize, cursor: anytype) bool {
    return trackAiming(d, index, cursor, null);
}

/// `track` in a menu with a submenu beside it: `aim`, updated this frame,
/// keeps the cursor on the submenu's row while the pointer heads for it.
pub fn trackAiming(d: ui.Div, index: usize, cursor: anytype, aim: ?*const Aim) bool {
    const c = d.c;
    const hovered: ?usize = if (d.hovered()) index else null;
    const moved = kit.pointerMoved();
    const holding = if (aim) |m| m.holding else false;
    const released = if (aim) |m| m.released else false;
    switch (@TypeOf(cursor)) {
        *usize => {
            const next = litIndexAiming(cursor.*, hovered, moved, holding, released).?;
            if (next != cursor.*) {
                cursor.* = next;
                c.changed = true;
            }
            return cursor.* == index;
        },
        *?usize => {
            const next = litIndexAiming(cursor.*, hovered, moved, holding, released);
            if (next != cursor.*) {
                cursor.* = next;
                c.changed = true;
            }
            return cursor.* == index;
        },
        else => @compileError("menu cursor must be *usize or *?usize"),
    }
}

/// `track`, and the lit row filled with `fill`.
pub fn light(d: ui.Div, index: usize, cursor: anytype, fill: ui.Color) bool {
    return lightAiming(d, index, cursor, fill, null);
}

/// `trackAiming`, and the lit row filled with `fill`.
pub fn lightAiming(d: ui.Div, index: usize, cursor: anytype, fill: ui.Color, aim: ?*const Aim) bool {
    const lit = trackAiming(d, index, cursor, aim);
    if (lit) _ = d.bg(fill);
    return lit;
}

/// Where the keys go from `cursor` in a menu of `count` rows: Up and Down
/// step and wrap, Return picks the lit row.
pub const Nav = enum { up, down, enter };
pub const Step = struct { cursor: ?usize, pick: ?usize = null };

pub fn step(cursor: ?usize, count: usize, nav: Nav) Step {
    if (count == 0) return .{ .cursor = null };
    const at: ?usize = if (cursor) |i| (if (i < count) i else null) else null;
    return switch (nav) {
        .down => .{ .cursor = rules.menuStep(at, count, 1) },
        .up => .{ .cursor = rules.menuStep(at, count, -1) },
        .enter => .{ .cursor = at, .pick = at },
    };
}

/// The menus that share `View.popup`, one open at a time: a cursor drawn
/// by another menu than last time starts over.
pub const Owner = enum(u8) { none, space, theme, theme_dark, accounts_device, agents_device, title_harness, title_model, ci_size, diff_scope, actions, drafts, account_usage, artifact_switcher };

/// A menu that had no cursor of its own: where the keys are, how many rows
/// it drew last, and a Return waiting for this frame's rows. Fresh, its
/// first draw puts the cursor on the current choice.
pub const MenuCursor = struct {
    at: ?usize = null,
    count: usize = 0,
    pick: bool = false,
    drawn: usize = 0,
    owner: Owner = .none,
    seed: bool = true,
    /// The keys moved the cursor: bring its row into `scroll`'s view.
    reveal: bool = false,
    scroll: u64 = 0,
    /// A menu with a submenu beside it updates this before its rows
    /// (`aim.update`); the rows then keep the submenu's row lit while the
    /// pointer heads for it.
    aim: Aim = .{},

    /// Up, Down and Return (and Space, as the other menus take it); true
    /// when one was taken. Call before the menu's rows are drawn.
    pub fn keys(m: *MenuCursor, c: *ui.Context) bool {
        const S = ui.Shortcut;
        const nav: Nav = if (c.shortcut(.{ .key = S.down }))
            .down
        else if (c.shortcut(.{ .key = S.up }))
            .up
        else if (c.shortcut(.{ .key = S.enter }) or c.shortcut(.{ .key = ' ' }))
            .enter
        else
            return false;
        const s = step(m.at, m.count, nav);
        m.at = s.cursor;
        m.pick = s.pick != null;
        m.reveal = nav != .enter;
        m.aim.keyed();
        return true;
    }

    /// Before the rows, naming the menu drawing them.
    pub fn begin(m: *MenuCursor, owner: Owner) void {
        if (m.owner != owner) m.* = .{ .owner = owner };
        m.drawn = 0;
    }

    /// The next row: lit and filled with `fill` when it's the cursor's.
    /// `picked` when clicked, or when Return was pressed with it lit.
    /// `current` (the menu's choice now) takes the cursor on a fresh draw.
    pub fn row(m: *MenuCursor, d: ui.Div, fill: ui.Color, current: bool) Row {
        const i = m.drawn;
        m.drawn += 1;
        if (m.seed and current) m.at = i;
        const lit = lightAiming(d, i, &m.at, fill, &m.aim);
        if (lit and m.reveal and m.scroll != 0) revealRow(d.c, m.scroll, d);
        return .{ .index = i, .lit = lit, .picked = d.clicked() or (m.pick and lit) };
    }

    /// After the rows (`defer`): the count the arrows use next.
    pub fn end(m: *MenuCursor) void {
        m.count = m.drawn;
        m.pick = false;
        m.seed = false;
        m.reveal = false;
        if (m.at) |i| if (m.count > 0 and i >= m.count) {
            m.at = m.count - 1;
        };
    }
};

/// Scrolls `scroll_id` just far enough to show `d`, from where each was
/// last drawn (the palette's `reveal`).
pub fn revealRow(c: *ui.Context, scroll_id: u64, d: ui.Div) void {
    const r = c.rects.get(c.node(d.index).id) orelse return;
    revealRect(c, scroll_id, r);
}

pub fn revealRect(c: *ui.Context, scroll_id: u64, r: ui.Rect) void {
    const box = c.rects.get(scroll_id) orelse return;
    const now = c.scroll.get(scroll_id) orelse 0;
    var to = now;
    if (r.y < box.y) to = now - (box.y - r.y) else if (r.y + r.h > box.y + box.h) to = now + (r.y + r.h - box.y - box.h);
    if (to != now) {
        c.scroll.put(c.gpa, scroll_id, @max(0, to)) catch {};
        c.changed = true;
    }
}

pub const Row = struct { index: usize, lit: bool, picked: bool };

/// The first row shown of a list `shown` rows tall: unchanged while the
/// cursor is in view, else moved just far enough to show it. A list never
/// scrolls because the pointer lit a row it can already see.
pub fn windowStart(first: usize, cursor: usize, shown: usize, len: usize) usize {
    if (shown == 0 or len <= shown) return 0;
    var start = @min(first, len - shown);
    if (cursor < start) start = cursor else if (cursor >= start + shown) start = cursor + 1 - shown;
    return @min(start, len - shown);
}

/// The indices of `labels` that `query` matches, best rank first, in list
/// order within a rank (`rules.matchRank`); every index for an empty query.
pub fn rankedMatches(gpa: std.mem.Allocator, labels: []const []const u8, query: []const u8) ![]usize {
    var out: std.ArrayList(usize) = .empty;
    errdefer out.deinit(gpa);
    const q = std.mem.trim(u8, query, " \t");
    if (q.len == 0) {
        try out.ensureTotalCapacity(gpa, labels.len);
        for (labels, 0..) |_, i| out.appendAssumeCapacity(i);
        return out.toOwnedSlice(gpa);
    }
    var ranks: std.ArrayList(u8) = .empty;
    defer ranks.deinit(gpa);
    for (labels, 0..) |l, i| if (rules.matchRank(q, l)) |r| {
        try out.append(gpa, i);
        try ranks.append(gpa, r);
    };
    // Stable by rank: a counting pass per rank keeps list order within one.
    var sorted: std.ArrayList(usize) = .empty;
    errdefer sorted.deinit(gpa);
    try sorted.ensureTotalCapacity(gpa, out.items.len);
    var rank: u16 = 0;
    while (rank <= 255 and sorted.items.len < out.items.len) : (rank += 1) {
        for (out.items, ranks.items) |i, r| if (r == rank) sorted.appendAssumeCapacity(i);
    }
    out.deinit(gpa);
    return sorted.toOwnedSlice(gpa);
}

/// The badge for a rebindable shortcut (`shortcuts.all`, by its keymap
/// key) as the user has bound it, for this platform; empty when unbound.
pub fn bindingBadge(buf: []u8, store: *const settings.Store, key: []const u8) []const u8 {
    for (shortcuts.all) |sc| if (sc.slot == null and std.mem.eql(u8, sc.key, key)) {
        const combo = store.combo(sc);
        if (combo.len == 0) return "";
        return shortcuts.platformBadge(buf, combo);
    };
    return "";
}

/// The current choice's check at a row's right end.
pub fn check(c: *ui.Context, k: theme.Colors) void {
    ui.spacer(c);
    @import("icons.zig").icon(c, .check, 12, k.muted, 0);
}

/// A row's shortcut, in the muted text, after a label (or spacer) that
/// grows to push it to the row's right end. A spacer of its own would
/// split the room with a growing label and clip it.
pub fn hintText(c: *ui.Context, k: theme.Colors, badge: []const u8) void {
    if (badge.len == 0) return;
    kit.glyphText(c, c.alloc().dupe(u8, badge) catch return, .{ .size = 11, .line_height = 14, .color = k.muted });
}

const testing = std.testing;

test "menu kit: a moved pointer lights the row under it, else the keys' row stays lit" {
    try testing.expectEqual(@as(?usize, 4), litIndex(1, 4, true));
    // After a keypress the pointer hasn't moved: the keys keep the light.
    try testing.expectEqual(@as(?usize, 1), litIndex(1, 4, false));
    // Off every row: the cursor stays where it was, never cleared.
    try testing.expectEqual(@as(?usize, 1), litIndex(1, null, true));
    try testing.expectEqual(@as(?usize, null), litIndex(null, null, true));
    try testing.expectEqual(@as(?usize, 2), litIndex(null, 2, true));
}

test "menu kit: while the pointer aims at a submenu, no row it crosses takes the cursor" {
    // Row 0 owns the open submenu; the pointer, moving, crosses rows 1 and 2.
    try testing.expectEqual(@as(?usize, 0), litIndexAiming(0, 1, true, true, false));
    try testing.expectEqual(@as(?usize, 0), litIndexAiming(0, 2, true, true, false));
    // The hold ends (a stall, or a step out of the triangle): the row under
    // the pointer takes the cursor at once, even with the pointer still.
    try testing.expectEqual(@as(?usize, 2), litIndexAiming(0, 2, false, false, true));
    try testing.expectEqual(@as(?usize, 2), litIndexAiming(0, 2, true, false, false));
    // A still pointer after the keys moved: the keys keep the light.
    try testing.expectEqual(@as(?usize, 3), litIndexAiming(3, 2, false, false, false));
    // Without a submenu it is `litIndex`.
    for ([_]?usize{ null, 0, 4 }) |cur| for ([_]?usize{ null, 1 }) |hov| for ([_]bool{ false, true }) |moved| {
        try testing.expectEqual(litIndex(cur, hov, moved), litIndexAiming(cur, hov, moved, false, false));
    };
}

test "menu kit: a pointer's path through the triangle holds the cursor, its stall or turn releases it" {
    // The same sequence `Aim.update` runs, without a window: a submenu to
    // the right, then one that opened left near the window's right edge.
    const cases = [_]struct { sub: ui.Rect, side: mg.Side, from: ui.Point, to: ui.Point, away: ui.Point }{
        .{ .sub = .{ .x = 260, .y = 90, .w = 220, .h = 300 }, .side = .right, .from = .{ .x = 120, .y = 100 }, .to = .{ .x = 160, .y = 130 }, .away = .{ .x = 140, .y = 132 } },
        .{ .sub = .{ .x = 40, .y = 90, .w = 220, .h = 300 }, .side = .left, .from = .{ .x = 420, .y = 100 }, .to = .{ .x = 380, .y = 130 }, .away = .{ .x = 400, .y = 132 } },
    };
    for (cases) |k| {
        var path: mg.Tracker = .{};
        path.note(k.from, 1.00);
        path.note(k.to, 1.02);
        const held = mg.shouldHoldSubmenu(k.to, path.previous().?, k.sub, k.side, 1.02, path.last_move_s, mg.default_idle_s);
        try testing.expect(held);
        try testing.expectEqual(@as(?usize, 0), litIndexAiming(0, 1, true, held, false));
        // Stalled past the timeout.
        try testing.expect(!mg.shouldHoldSubmenu(k.to, path.previous().?, k.sub, k.side, 1.02 + mg.default_idle_s, path.last_move_s, mg.default_idle_s));
        // A step back, away from the submenu.
        path.note(k.away, 1.04);
        try testing.expect(!mg.shouldHoldSubmenu(k.away, path.previous().?, k.sub, k.side, 1.04, path.last_move_s, mg.default_idle_s));
    }
}

test "menu kit: the keys step, wrap and pick the lit row" {
    try testing.expectEqual(@as(?usize, 0), step(null, 3, .down).cursor);
    try testing.expectEqual(@as(?usize, 2), step(null, 3, .up).cursor);
    try testing.expectEqual(@as(?usize, 0), step(2, 3, .down).cursor);
    try testing.expectEqual(@as(?usize, 2), step(0, 3, .up).cursor);
    try testing.expectEqual(@as(?usize, 1), step(1, 3, .enter).pick);
    try testing.expectEqual(@as(?usize, null), step(null, 3, .enter).pick);
    // A cursor left past a shorter list picks nothing.
    try testing.expectEqual(@as(?usize, null), step(7, 3, .enter).pick);
    try testing.expectEqual(@as(?usize, null), step(1, 0, .down).cursor);
}

test "menu kit: a windowed list scrolls only to keep the cursor in view" {
    // Lighting a visible row never moves the window.
    try testing.expectEqual(@as(usize, 3), windowStart(3, 3, 6, 20));
    try testing.expectEqual(@as(usize, 3), windowStart(3, 8, 6, 20));
    // Past either end, just far enough.
    try testing.expectEqual(@as(usize, 4), windowStart(3, 9, 6, 20));
    try testing.expectEqual(@as(usize, 1), windowStart(3, 1, 6, 20));
    // Short lists never scroll; a shrunk list pulls the window back.
    try testing.expectEqual(@as(usize, 0), windowStart(5, 4, 6, 5));
    try testing.expectEqual(@as(usize, 4), windowStart(9, 9, 6, 10));
}

test "menu kit: matches rank best first and keep list order within a rank" {
    const labels = [_][]const u8{ "release/v2", "main", "feature/remain", "fix-main-menu", "develop" };
    const all = try rankedMatches(testing.allocator, &labels, "");
    defer testing.allocator.free(all);
    try testing.expectEqualSlices(usize, &.{ 0, 1, 2, 3, 4 }, all);
    const main = try rankedMatches(testing.allocator, &labels, "main");
    defer testing.allocator.free(main);
    try testing.expect(main.len >= 2);
    // The exact name leads; "develop" doesn't match at all.
    try testing.expectEqual(@as(usize, 1), main[0]);
    for (main) |i| try testing.expect(i != 4);
    const none = try rankedMatches(testing.allocator, &labels, "zzz");
    defer testing.allocator.free(none);
    try testing.expectEqual(@as(usize, 0), none.len);
}
