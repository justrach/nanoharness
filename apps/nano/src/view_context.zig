//! The composer ring opens a context inspector. Capacity and recent changes
//! come from the agent. The proportional map is an estimate from this chat.
//! Pinning the card adds exact counts to the hover summary.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const cw = @import("context_window.zig");
const files = @import("view_context_files.zig");
const App = @import("app.zig").App;

pub const State = struct {
    /// The pill as last laid out, which the card hangs from.
    anchor: ?ui.Rect = null,
    card: ?ui.Rect = null,
    card_id: u64 = 0,
    hover_since: ?f64 = null,
    /// When the pointer left both the ring and the card.
    leave_since: ?f64 = null,
    /// First frame of this opening, for the 120Hz hero ease-out rise.
    opened_at: ?f64 = null,
    /// Where the pointer was when the card opened: it hangs from there.
    at: ui.Point = .{ .x = 0, .y = 0 },
    open: bool = false,
    pinned: bool = false,
    owner: u64 = 0,
    files: files.State = .{},
    /// The savings meter's part under the pointer.
    saved_hover: ?cw.SavedPart = null,
    usage_hover: ?cw.Slot = null,
};

/// Ignore flyovers, then allow a short crossing from the ring to its card.
const open_delay: f64 = 0.220;
const reveal_duration: f64 = 0.120;
const hide_delay: f64 = 0.160;

pub fn hasWindow(a: *const App) bool {
    return a.selected != null and (a.transcript.window orelse 0) > 0;
}

/// The ring and its percentage, muted until 75% (warning) and 90% (danger).
pub fn indicator(c: *ui.Context, a: *App, k: theme.Colors) void {
    indicatorCompact(c, a, k, false);
}

/// Compact ring-only mode omits the percentage label so narrow split footers
/// never clip digits while hovering/clicking still opens the full usage card.
pub fn indicatorCompact(c: *ui.Context, a: *App, k: theme.Colors, compact: bool) void {
    const s = &a.view.context;
    if (!hasWindow(a)) {
        s.* = .{};
        return;
    }
    const f = cw.fraction(a.transcript.tokens, a.transcript.window);
    const color = if (f) |v| (if (v >= 0.9) k.danger else if (v >= 0.75) k.warning else k.muted) else k.faint;
    ui.key(c, "context-usage");
    // A hit target at least 32 wide (24 in compact narrow footers), the row's
    // full height. The footer slop GPUI adds around this chip is checked
    // against the measured pill below, so it widens the pointer target without
    // moving any footer item.
    const hit = ui.div(c).row().minW(if (compact) 24 else 32).hFull().center();
    defer hit.end();
    // GPUI's `HitSlop::RING` reaches 2 points left and 4 right of the pill.
    const near = if (s.anchor) |r| c.input.mouse.x >= r.x - 2 and c.input.mouse.x < r.x + r.w + 4 and c.input.mouse.y >= r.y and c.input.mouse.y < r.y + r.h else false;
    const hot = hit.hovered() or near or s.open;
    var pill = ui.div(c).row().h(24).px(if (compact) 4 else 6).gap(if (compact) 0 else 5).itemsCenter().rounded(6);
    if (hot) pill = pill.bg(k.ink(0.05));
    c.addA11y(pill.index, .button, if (f) |v| c.print("Context, {d:.0}% full", .{v * 100}) else "Context", "", s.open, true);
    defer pill.end();
    if (c.rects.get(c.node(pill.index).id)) |r| s.anchor = r;
    if (pill.clicked() or hit.clicked()) {
        if (s.open and s.pinned) {
            s.* = .{ .anchor = s.anchor };
        } else {
            s.open = true;
            s.pinned = true;
            s.owner = std.hash.Wyhash.hash(0, a.selected.?);
            s.files = .{};
            if (s.opened_at == null) s.opened_at = c.time;
            s.leave_since = null;
            s.at = if (s.anchor) |r| .{ .x = r.x + r.w, .y = r.y } else c.input.mouse;
            a.view.account_usage.open = false;
            a.picker = .none;
            a.view.model_picker.account_submenu = false;
        }
        c.changed = true;
        return;
    }
    drawRing(c, f, color, k.faint.alpha(0.25));
    if (!compact) {
        const pct = if (f) |v| c.print("{d:.0}%", .{v * 100}) else "—";
        ui.text(c, pct, .{ .tabular = true, .size = 12, .line_height = 12 * 1.618, .color = color });
    }
    if (a.view.account_usage.open) {
        s.hover_since = null;
        return;
    }
    // Open after a rest; the card keeps itself open while the pointer is
    // over it (`hoverable`), so its meter's parts can be hovered.
    const over_card = if (s.card) |r| inside(c.input.mouse, r) else false;
    if (hit.hovered() or near) {
        s.leave_since = null;
        if (s.hover_since == null) {
            // Dismissing the card under a still pointer must not reopen it.
            if (!kit.pointerMoved()) return;
            s.hover_since = c.time;
        }
        const waited = c.time - s.hover_since.?;
        if (!s.open and waited >= open_delay) {
            s.open = true;
            s.pinned = false;
            if (s.opened_at == null) s.opened_at = c.time;
            s.at = c.input.mouse;
            c.changed = true;
        } else if (!s.open) c.frameIn(@floatCast(open_delay - waited));
    } else if (over_card and s.open) {
        s.leave_since = null;
    } else {
        s.hover_since = null;
        if (!s.open or s.pinned) return;
        if (s.leave_since == null) s.leave_since = c.time;
        const gone = c.time - s.leave_since.?;
        if (gone < hide_delay and !c.input.pressed and !c.input.secondary) return c.frameIn(@floatCast(hide_delay - gone));
        s.* = .{ .anchor = s.anchor };
        c.changed = true;
    }
}

/// Where gpui puts a tooltip (`prepaint_tooltip`): a point below and right
/// of the pointer, else left of it, else above it, never off the window.
pub fn tooltipAt(mouse: ui.Point, size: ui.Size, window: ui.Size) ui.Point {
    var x = mouse.x + 1;
    var y = mouse.y + 1;
    if (x + size.w > window.w) x = if (mouse.x - size.w - 1 >= 0) mouse.x - size.w - 1 else @max(0, x - (x + size.w) - window.w);
    if (y + size.h > window.h) y = if (mouse.y - size.h - 1 >= 0) mouse.y - size.h - 1 else @max(0, y - (y + size.h) - window.h);
    return .{ .x = x, .y = y };
}

test "the card hangs from the pointer as gpui's tooltips do, flipping to fit" {
    const win: ui.Size = .{ .w = 1200, .h = 780 };
    const below = tooltipAt(.{ .x = 100, .y = 100 }, .{ .w = 396, .h = 300 }, win);
    try std.testing.expectEqual(@as(f32, 101), below.x);
    try std.testing.expectEqual(@as(f32, 101), below.y);
    const corner = tooltipAt(.{ .x = 1068, .y = 760 }, .{ .w = 396, .h = 300 }, win);
    try std.testing.expectEqual(@as(f32, 1068 - 396 - 1), corner.x);
    try std.testing.expectEqual(@as(f32, 760 - 300 - 1), corner.y);
}

fn inside(p: ui.Point, r: ui.Rect) bool {
    return p.x >= r.x and p.x < r.x + r.w and p.y >= r.y and p.y < r.y + r.h;
}

/// A 16-point ring: the track whole, the fill an arc from twelve o'clock.
pub fn drawRing(c: *ui.Context, fraction: ?f32, color: ui.Color, track: ui.Color) void {
    const cv = ui.canvas(c, .{ .width = .{ .px = 16 }, .height = .{ .px = 16 } });
    const center: ui.Point = .{ .x = 8, .y = 8 };
    cv.ring(center, 6 + 0.9, 1.8, track);
    const f = std.math.clamp(fraction orelse 0, 0, 1);
    if (f <= 0) return;
    const steps: usize = @intFromFloat(@max(2, @ceil(64 * f)));
    const points = c.alloc().alloc(ui.Point, steps + 1) catch return;
    for (points, 0..) |*p, i| {
        const angle = -std.math.pi / 2.0 + std.math.tau * f * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        p.* = .{ .x = center.x + 6 * @cos(angle), .y = center.y + 6 * @sin(angle) };
    }
    cv.polyline(points, .{ .width = 1.8, .color = color });
}

fn hexColor(h: u24) ui.Color {
    return ui.Color.hex(h);
}

fn slotColor(k: theme.Colors, slot: cw.Slot, h: cw.History) ui.Color {
    return if (slot.hex(h)) |x| hexColor(x) else k.faint;
}

const body: f32 = 12;
const caption: f32 = 11;
const title: f32 = 13;
const phi: f32 = 1.618;

const map_height = 96;

pub fn revealProgress(elapsed: f64, reduced: bool) f32 {
    const token = @import("motion_rules.zig").MotionToken.fade;
    return if (reduced) 1 else token.ease(@floatCast(elapsed / reveal_duration));
}

fn estimateCardHeight(a: *const App, b: cw.Breakdown) f32 {
    // Size for this frame's sections. Pinning or a new usage report can
    // change the height even while the card is open.
    var h: f32 = 26 + 21;
    if (a.view.context.pinned) h += 8 + 38;
    if (a.transcript.tokens == null) return h;
    h += 8 + 20 + 8 + cw.segment_h;
    if (b.tokens > 0) {
        var count: usize = 0;
        for (b.items) |tokens| if (tokens > 0) {
            count += 1;
        };
        const legend_h = @as(f32, @floatFromInt((count + 1) / 2)) * 24 - 4;
        h += 8 + 20 + 8 + map_height + 8 + legend_h + 8 + 18;
        if (a.view.context.pinned and b.items[@backingInt(cw.Slot.files)] > 0) h += 12;
    }
    if (cw.fillNote(b) != null) h += 8 + 39;
    if (a.transcript.recent_usage.len > 1) h += 8 + 32;
    if (a.transcript.savings) |sv| {
        if (cw.promptCachePercent(b.tokens, sv, a.transcript.turn_cache_read_tokens, a.transcript.turn_input_tokens) != null) h += 8 + 20;
        if (sv.keptOut() > 0) h += 8 + 59;
    }
    return h;
}

/// Escape dismisses a hover. Pinning also takes navigation and Return
/// before the draft underneath can handle them.
pub fn keys(c: *ui.Context, a: *App) bool {
    const s = &a.view.context;
    if (!s.open) return false;
    const S = ui.Shortcut;
    // A send or queue shortcut must not fall through to the focused draft.
    if (s.pinned and (c.shortcut(.{ .key = S.enter, .cmd = true }) or c.shortcut(.{ .key = S.enter, .cmd = true, .alt = true }))) return true;

    // AppKit can send editing commands instead of key events. Only a
    // standalone command belongs to this card. Leave marked text, commits,
    // mixed edits and deferred events for their original field.
    if (c.edits.get(c.focus)) |edit| if (edit.marked != null) return false;
    const ops = c.input.ops;
    if (c.input.ops_field != 0 or ops.len > 1 or (ops.len == 1 and ops[0] != .command)) return false;
    if (ops.len == 1) switch (ops[0].command) {
        .insert_newline, .insert_tab, .move_left, .move_right, .move_up, .move_down, .cancel => {},
        else => return false,
    };
    if (c.input.cmd or c.input.ctrl or c.input.alt) return false;
    const command = if (ops.len == 1) ops[0].command else null;
    if (!s.pinned) {
        if (c.input.shift or !(c.shortcut(.{ .key = S.escape }) or c.input.key == .escape or command == .cancel)) return false;
        s.* = .{ .anchor = s.anchor };
    } else if (c.shortcut(.{ .key = S.tab, .shift = true })) {
        s.files.nav = .up;
    } else if (c.shortcut(.{ .key = S.tab }) or c.input.key == .tab or command == .insert_tab) {
        s.files.nav = if (c.input.shift) .up else .down;
    } else if (c.input.shift) {
        return false;
    } else if (c.shortcut(.{ .key = S.left }) or c.input.key == .left or command == .move_left) {
        s.files.back();
    } else if (c.shortcut(.{ .key = S.right }) or c.input.key == .right or command == .move_right) {
        if (s.files.page != .detail) s.files.nav = .enter;
    } else if (c.shortcut(.{ .key = ' ' }) or std.mem.eql(u8, c.input.chars, " ")) {
        s.files.nav = .enter;
        c.input.chars = "";
    } else {
        const intent = @import("nanoui").kit.picker.keys(c, .{ .consume = true }) orelse return false;
        switch (intent) {
            .dismiss => if (s.files.page == .overview) {
                s.* = .{ .anchor = s.anchor };
            } else s.files.back(),
            .previous => s.files.nav = .up,
            .next => s.files.nav = .down,
            .activate => s.files.nav = .enter,
        }
    }
    c.input.key = null;
    c.input.ops = &.{};
    c.changed = true;
    return true;
}

/// The card, over everything, above the ring and ending at its right edge.
pub fn overlay(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.view.context;
    if (!s.open or !hasWindow(a) or a.picker != .none or (s.pinned and s.owner != std.hash.Wyhash.hash(0, a.selected.?))) {
        s.card = null;
        if (s.pinned or a.picker != .none) s.* = .{ .anchor = s.anchor };
        return;
    }
    const anchor = s.anchor orelse return;
    const b = cw.breakdown(a.transcript.tokens, a.transcript.window, a.transcript.savings, a.transcript.entries.items) orelse return;
    if (s.pinned) {
        const back = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(5);
        defer back.end();
        if (back.clicked()) {
            s.* = .{ .anchor = s.anchor };
            c.changed = true;
            return;
        }
    }
    if (s.card_id != 0) if (c.rects.get(s.card_id)) |r| {
        s.card = r;
    };
    const budget = b.items[@backingInt(cw.Slot.files)];
    const page = if (s.pinned) s.files.resolve(c.alloc(), a.transcript.entries.items, budget) else null;
    const width = cw.bar_width + 2 * 12 + 2;
    const w = if (page != null) @min(width, c.size.w - 16) else width;
    const max_h = @max(80, c.size.h - 16);
    const h = @min(max_h, if (page) |p| p.height(c, k, w) else estimateCardHeight(a, b));
    var at = tooltipAt(s.at, .{ .w = w, .h = h }, c.size);
    if (at.y < s.at.y) at.y = @min(at.y, @max(8, anchor.y - h - 6));
    at.x = std.math.clamp(at.x, 8, @max(8, c.size.w - w - 8));
    at.y = std.math.clamp(at.y, 8, @max(8, c.size.h - h - 8));
    const eased = revealProgress(c.time - (s.opened_at orelse c.time), c.reduced_motion or c.reduce_motion);
    var hero: ui.motion.Frame = .{};
    if (eased < 1) {
        hero.y = 12 * (1 - eased);
        hero.opacity = 0.35 + 0.65 * eased;
        c.animationFrame();
    }
    ui.key(c, switch (s.files.page) {
        .overview => "context-usage-card",
        .list => "context-file-list",
        .detail => "context-file-detail",
    });
    const card = kit.shadowLg(ui.div(c).fixed().offset(at.x, at.y).motion(hero).w(w).maxH(max_h).layer(6).column().p(13).gap(8).scrollY().scrollbar(.{ .overlay = k.muted.alpha(0.45) })
        .bg(k.composer).border(k.border).borderW(1).rounded(12));
    defer card.end();
    s.card_id = c.node(card.index).id;
    if (c.rects.get(s.card_id)) |r| {
        s.card = r;
    }
    if (page) |p| return p.draw(c, k, &s.files, a.transcript.entries.items, budget, card, w);
    windowCard(c, a, k, b, eased);
    if (!s.pinned) return;
    // The exact numbers, a line each.
    var lines = std.mem.splitScalar(u8, cw.details(c.alloc(), a.transcript.tokens, a.transcript.window), '\n');
    const d = ui.div(c).column().wFull();
    defer d.end();
    while (lines.next()) |l| ui.text(c, l, .{ .tabular = true, .size = body, .line_height = 19, .color = k.muted });
}

fn windowCard(c: *ui.Context, a: *App, k: theme.Colors, b: cw.Breakdown, progress: f32) void {
    const box = ui.div(c).column().w(cw.bar_width).gap(8);
    defer box.end();
    const fraction = cw.fraction(a.transcript.tokens, a.transcript.window);
    {
        const head = ui.div(c).row().wFull().h(21).itemsCenter().gap(4);
        defer head.end();
        ui.text(c, "Context", .{ .size = title, .weight = .medium, .color = k.text });
        if (fraction == null) {
            ui.spacer(c);
            ui.text(c, if (a.view.context.pinned) "Usage unavailable" else "Waiting for context usage", .{ .size = body, .color = k.muted });
            return;
        }
        ui.text(c, if (b.compacting) "compacting" else "reading", .{ .size = title, .color = k.muted });
        ui.spacer(c);
        var x: [24]u8 = undefined;
        var y: [24]u8 = undefined;
        counter(c, k, cw.compactCount(&x, b.tokens));
        ui.text(c, c.print("of {s}", .{cw.compactCount(&y, b.window)}), .{ .tabular = true, .size = title, .color = k.muted });
    }
    const f = fraction.?;
    const ink = if (f >= 0.9) k.danger else if (f >= 0.75) k.warning else k.text;
    {
        const row = ui.div(c).row().wFull().h(20).itemsCenter();
        defer row.end();
        ui.text(c, c.print("{d:.0}% used", .{f * 100}), .{ .tabular = true, .size = title, .weight = .medium, .color = ink });
        ui.spacer(c);
        const status = cw.statusLine(c.alloc(), b);
        if (status.len > 0) ui.text(c, status, .{ .tabular = true, .size = body, .color = k.muted });
    }
    // This rail measures the reported fraction, even if a category is
    // smaller than one tick. The map below magnifies only the used part.
    const cv = ui.canvas(c, .{ .width = .{ .px = cw.bar_width }, .height = .{ .px = cw.segment_h } });
    const filled = std.math.clamp(f, 0, 1) * cw.segments * progress;
    for (0..cw.segments) |i| {
        const pos: f32 = @floatFromInt(i);
        const tick: ui.Rect = .{ .x = pos * (cw.segment_w + cw.segment_gap), .y = 0, .w = cw.segment_w, .h = cw.segment_h };
        cv.rect(tick, k.faint.alpha(0.22), 1.5);
        if (filled > pos) {
            const amount = @min(1, filled - pos);
            var end: u64 = 0;
            for (b.items, cw.Slot.all) |tokens, slot| {
                end += tokens;
                if (@as(f32, @floatFromInt(end)) * cw.segments / @as(f32, @floatFromInt(b.window)) >= pos + amount * 0.5) {
                    cv.rect(tick, slotColor(k, slot, b.history).alpha(amount), 1.5);
                    break;
                }
            }
        }
    }
    if (b.tokens > 0) {
        usageMap(c, a, k, b, progress);
        legend(c, a, k, b);
    }
    if (cw.fillNote(b)) |note| ui.text(c, note, .{ .size = body, .line_height = body * phi, .wrap = true, .color = k.muted });
    const samples = a.transcript.recent_usage.samples();
    if (samples.len > 1) recentUsage(c, k, samples, progress);
    if (a.transcript.savings) |sv| {
        // Never place a cumulative cache count next to a turn percentage.
        const read = a.transcript.turn_cache_read_tokens;
        const input = a.transcript.turn_input_tokens;
        const current = read != null and (input orelse 0) > 0;
        if (cw.promptCachePercent(b.tokens, sv, read, input)) |pct| {
            ui.key(c, "context-prompt-cache");
            const row = ui.div(c).row().wFull().h(20).itemsCenter();
            defer row.end();
            ui.text(c, if (current) "Prompt cache · latest turn" else "Prompt cache", .{ .size = body, .color = k.muted });
            ui.spacer(c);
            var buf: [24]u8 = undefined;
            const cached = cw.compactCount(&buf, if (current) read.? else sv.cache_read_tokens);
            const value = if (current) c.print("{d}% · {s} cached", .{ pct, cached }) else c.print("{s} cached", .{cached});
            ui.text(c, value, .{ .tabular = true, .size = body, .color = k.text });
        }
        savingsMeter(c, a, k, sv, b);
    }
    if (b.tokens > 0) ui.text(c, if (b.history == .sealed) "The provider reports only the size of sealed context." else "The agent reports the total. Categories are estimates.", .{ .size = caption, .line_height = 18, .color = k.muted });
}

fn usageMap(c: *ui.Context, a: *App, k: theme.Colors, b: cw.Breakdown, progress: f32) void {
    const state = &a.view.context;
    const tiles = cw.usageMap(&b, cw.bar_width, map_height);
    {
        const row = ui.div(c).row().wFull().h(20).itemsCenter();
        defer row.end();
        ui.text(c, "Context used", .{ .size = body, .weight = .medium, .color = k.text });
        ui.spacer(c);
        var digits: [32]u8 = undefined;
        const detail = if (state.usage_hover) |slot| c.print("{s} · {s} tokens", .{ slot.label(b.history), cw.withSeparators(&digits, b.items[@backingInt(slot)]) }) else "Estimated by category";
        ui.text(c, detail, .{ .size = caption, .tabular = true, .color = k.muted });
    }
    const map = ui.div(c).size(cw.bar_width, map_height).clip();
    defer map.end();
    var hovered: ?cw.Slot = null;
    for (tiles, cw.Slot.all) |tile, slot| {
        if (tile.w < 3 or tile.h < 3) continue;
        const w = tile.w - 2;
        const h = tile.h - 2;
        ui.key(c, c.print("usage-map-{s}", .{@tagName(slot)}));
        const color = slotColor(k, slot, b.history);
        const hot = state.usage_hover == slot;
        const dim = state.usage_hover != null and !hot;
        const amount = ui.motion.springNumber(c, c.print("usage-tint-{s}", .{@tagName(slot)}), if (hot) 1 else if (dim) 0.36 else 0.68, .effects, .fast);
        const roomy = w >= 94 and h >= 58 and w >= c.text.width(slot.label(b.history), .{ .size = body, .weight = .medium }) + 16;
        var pane = ui.div(c).absolute().offset(tile.x + 1, tile.y + 1).size(w, h).rounded(4).clip().column()
            .bg(color.alpha(amount * (if (k.dark) @as(f32, 0.34) else 0.29))).border(color.alpha(amount * 0.5)).borderW(0.75)
            .motion(.{ .opacity = progress, .y = 5 * (1 - progress) });
        pane = if (roomy) pane.p(8) else pane.center();
        defer pane.end();
        if (pane.hovered()) hovered = slot;
        if (state.pinned and slot == .files and w >= 32 and h >= 32) {
            _ = pane.control();
            if (pane.clicked()) state.files = .{ .page = .list };
        }
        const count = b.items[@backingInt(slot)];
        const share = @as(f32, @floatFromInt(count)) * 100 / @as(f32, @floatFromInt(b.tokens));
        const percentage = if (share < 1) "<1%" else c.print("{d:.0}%", .{share});
        const label = slot.label(b.history);
        const style: ui.TextStyle = .{ .size = body, .line_height = 17, .weight = .medium, .color = k.text };
        const fits = w >= c.text.width(label, style) + (if (roomy) @as(f32, 16) else 10) and h >= 19;
        if (fits) ui.text(c, label, style);
        if (roomy) {
            ui.spacer(c);
            const line = ui.div(c).row().itemsCenter().gap(5);
            defer line.end();
            ui.text(c, percentage, .{ .size = title, .weight = .medium, .tabular = true, .color = k.text });
            var buf: [24]u8 = undefined;
            const tokens = cw.compactCount(&buf, count);
            const st: ui.TextStyle = .{ .size = caption, .tabular = true, .color = k.muted };
            if (c.text.width(tokens, st) <= w - 58) ui.text(c, c.print("{s}", .{tokens}), st);
        } else if (w >= 44 and h >= (if (fits) @as(f32, 38) else 16))
            ui.text(c, percentage, .{ .size = caption, .line_height = 16, .tabular = true, .color = k.text });
    }
    if (hovered != state.usage_hover) {
        state.usage_hover = hovered;
        c.changed = true;
    }
}

fn recentUsage(c: *ui.Context, k: theme.Colors, samples: []const u64, progress: f32) void {
    const row = ui.div(c).row().h(32).wFull().itemsCenter().gap(12);
    defer row.end();
    ui.text(c, "Recent usage", .{ .size = body, .color = k.muted });
    const cv = ui.canvas(c, .{ .width = .{ .px = 144 }, .height = .{ .px = 32 } });
    const low = std.mem.min(u64, samples);
    const high = std.mem.max(u64, samples);
    var previous: ?ui.Point = null;
    for (samples, 0..) |n, i| {
        const x = 3 + 138 * @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(samples.len - 1));
        const y = 28 - 24 * progress * @as(f32, @floatFromInt(n - low)) / @as(f32, @floatFromInt(@max(high - low, 1)));
        const point: ui.Point = .{ .x = x, .y = y };
        if (previous) |last| cv.line(last, point, .{ .color = k.accent, .width = 1.5 });
        cv.circle(point, if (i == samples.len - 1) 2.5 else 1.5, k.accent);
        previous = point;
    }
    ui.spacer(c);
    var left: [24]u8 = undefined;
    var right: [24]u8 = undefined;
    ui.text(c, c.print("{s} → {s}", .{ cw.compactCount(&left, samples[0]), cw.compactCount(&right, samples[samples.len - 1]) }), .{ .size = body, .color = k.text, .tabular = true });
}

/// One box per character, with its width on a device pixel.
fn counter(c: *ui.Context, k: theme.Colors, count: []const u8) void {
    const st: ui.TextStyle = .{ .tabular = true, .size = title, .line_height = 16, .color = k.text };
    const row = ui.div(c).row().h(16).clip();
    defer row.end();
    for (count, 0..) |_, i| {
        const ch = c.alloc().dupe(u8, count[i .. i + 1]) catch return;
        const w = @ceil(c.text.width(ch, st) * c.scale) / c.scale;
        const box = ui.div(c).row().w(w).h(16);
        defer box.end();
        ui.text(c, ch, st);
    }
}

fn segment(c: *ui.Context, color: ui.Color, h: f32) void {
    _ = c.leaf(.{ .width = .{ .px = cw.segment_w }, .height = .{ .px = h }, .radius = 1.5, .background = color }, .none, null);
}

/// Two columns of what fills the context: a marker, the label, the count.
fn legend(c: *ui.Context, a: *App, k: theme.Colors, b: cw.Breakdown) void {
    const col = @floor((cw.bar_width - 12) / 2);
    const box = ui.div(c).column().gap(4);
    defer box.end();
    var row: ?ui.Div = null;
    var n: usize = 0;
    for (cw.Slot.all) |slot| {
        const tokens = b.items[@backingInt(slot)];
        if (tokens == 0) continue;
        if (n % 2 == 0) {
            if (row) |r| r.end();
            row = ui.div(c).row().gap(12).itemsCenter();
        }
        n += 1;
        const inspect = a.view.context.pinned and slot == .files;
        const e = ui.div(c).row().w(col).h(if (inspect) 32 else 20).gap(6).itemsCenter().clip();
        if (inspect) {
            _ = e.control().rounded(6).hover(k.hover);
            c.addA11y(e.index, .button, "Files", "Show estimated tokens by file", false, true);
            if (e.clicked()) a.view.context.files = .{ .page = .list };
        }
        const active = a.view.context.usage_hover == slot;
        defer e.end();
        marker(c, if (slot == .history) b.history else .chat, slotColor(k, slot, b.history));

        ui.text(c, slot.label(b.history), .{ .size = body, .weight = if (active) .medium else .regular, .color = k.text });
        if (inspect) @import("icons.zig").icon(c, .@"alt-arrow-right", 13, k.muted, 0);
        ui.spacer(c);
        var buf: [16]u8 = undefined;
        ui.text(c, c.print("{s}", .{cw.compactCount(&buf, tokens)}), .{ .tabular = true, .size = body, .color = if (active) k.text else k.muted });
    }
    if (row) |r| r.end();
}

/// A dot for live content, a block with three lines for a readable
/// summary, a padlock for a sealed item (`legend_marker`).
fn marker(c: *ui.Context, shape: cw.History, color: ui.Color) void {
    const slot = ui.div(c).row().size(10, 10).center().offset(0, 1);
    defer slot.end();
    switch (shape) {
        .chat => _ = c.leaf(.{ .width = .{ .px = 8 }, .height = .{ .px = 8 }, .radius = 4, .background = color }, .none, null),
        .summary => {
            const blk = ui.div(c).column().size(10, 10).rounded(2).bg(color).px(2).gap(1).justifyCenter();
            defer blk.end();
            for ([_]f32{ 6, 6, 4 }) |lw| _ = c.leaf(.{ .width = .{ .px = lw }, .height = .{ .px = 1 }, .background = ui.Color.white.alpha(0.9) }, .none, null);
        },
        .sealed => {
            const lock = ui.div(c).column().itemsCenter();
            defer lock.end();
            ui.div(c).w(6).h(5).border(color).borderW(1.5).rounded(3).end();
            _ = c.leaf(.{ .width = .{ .px = 9 }, .height = .{ .px = 6 }, .radius = 1.5, .background = color, .offset = .{ .y = -2 } }, .none, null);
        },
    }
}

/// graff's savings: one number, then a meter of what's in context and
/// what graff kept out; hovering a part names its count (`savings_meter`).
fn savingsMeter(c: *ui.Context, a: *App, k: theme.Colors, sv: @import("transcript.zig").Savings, b: cw.Breakdown) void {
    const kept = sv.keptOut();
    if (kept == 0) return;
    const s = &a.view.context;
    const parts = cw.savedSegments(.{ .{ .in_context, a.transcript.tokens orelse 0 }, .{ .files, sv.handleTokens() }, .{ .compaction, sv.compacted_tokens } });
    const box = ui.div(c).column().gap(6).pt(2);
    defer box.end();
    {
        const head = ui.div(c).row().gap(4).itemsEnd();
        defer head.end();
        var buf: [16]u8 = undefined;
        ui.text(c, c.print("{s}", .{cw.compactCount(&buf, kept)}), .{ .tabular = true, .size = title, .line_height = title * phi, .color = k.text });
        ui.text(c, "saved by graff", .{ .tabular = true, .size = body, .line_height = title * phi, .color = k.muted });
    }
    var hovered: ?cw.SavedPart = null;
    {
        const meter = ui.div(c).row().h(8).gap(cw.segment_gap);
        defer meter.end();
        for (parts.slice()) |p| {
            const color = partColor(k, p.part, b.history);
            const dim = s.saved_hover != null and s.saved_hover.? != p.part;
            // A thin meter, a full-height target: 12 above and below.
            ui.key(c, c.print("context-saved-{s}", .{@tagName(p.part)}));
            const g = ui.div(c).row().gap(cw.segment_gap).py(12).offset(0, -12);
            defer g.end();
            if (g.hovered()) hovered = p.part;
            for (0..p.count) |_| segment(c, if (dim) color.alpha(0.35) else color, 8);
        }
    }
    if (hovered != s.saved_hover) {
        s.saved_hover = hovered;
        c.changed = true;
    }
    const line = ui.div(c).row().h(16).gap(10).itemsCenter();
    defer line.end();
    const found = if (s.saved_hover) |h| for (parts.slice()) |p| {
        if (p.part == h) break p;
    } else null else null;
    if (found) |p| {
        ui.text(c, p.part.detail(c.alloc(), p.tokens), .{ .tabular = true, .size = caption, .color = k.muted });
        return;
    }
    for (parts.slice()) |p| {
        const e = ui.div(c).row().gap(5).itemsCenter();
        defer e.end();
        _ = c.leaf(.{ .width = .{ .px = 6 }, .height = .{ .px = 6 }, .radius = 1.5, .background = partColor(k, p.part, b.history) }, .none, null);
        ui.text(c, p.part.label(), .{ .tabular = true, .size = caption, .color = k.faint });
    }
}

/// Calm tones: neutral for what's in context, the legend's own colours for
/// files and compaction (the summary blue even when sealed).
fn partColor(k: theme.Colors, p: cw.SavedPart, h: cw.History) ui.Color {
    return switch (p) {
        .in_context => k.muted.alpha(0.75),
        .files => slotColor(k, .files, h),
        .compaction => slotColor(k, .history, .summary),
    };
}
