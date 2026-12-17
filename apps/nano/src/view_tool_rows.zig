//! Chrome shared by the activity card's rows (view_tool_tree.zig): the
//! disclosure chevron, result metadata, the group's summary line and
//! one-line text cut at its end or in its middle.
const std = @import("std");
const ui = @import("nanoui").ui;
const rows = @import("tool_rows.zig");
const kit = @import("view_kit.zig");
const theme = @import("theme.zig");
const tr = @import("transcript.zig");
const outcome = @import("tool_outcome.zig");

/// The disclosure rotates over 140ms; both sizes share 17 cached SVGs.
pub fn chevron(c: *ui.Context, k: theme.Colors, open: bool, size: f32) void {
    const target: f32 = if (open) 1 else 0;
    const t = if (c.reduced_motion) target else ui.motion.springNumber(c, "tool-disclosure", target, .spatial, .fast);
    const tick: u32 = @intFromFloat(@round(std.math.clamp(t, 0, 1) * 16));
    const angle = -90 * (1 - @as(f32, @floatFromInt(tick)) / 16);
    _ = ui.svg(c, .{ .key = c.print("tool-disclosure-{d}-{d}", .{ @as(u32, @intFromFloat(size)), tick }), .bytes = c.print("<svg xmlns=\"http://www.w3.org/2000/svg\" viewBox=\"0 0 14 14\"><path fill=\"none\" stroke=\"black\" stroke-width=\"1.1\" stroke-linecap=\"round\" stroke-linejoin=\"round\" transform=\"rotate({d} 7 7)\" d=\"M4 5.5 L7 8.5 L10 5.5\"/></svg>", .{angle}), .size = size, .color = k.muted });
}

pub fn counts(c: *ui.Context, k: theme.Colors, additions: u64, deletions: u64) void {
    countsCompact(c, k, additions, deletions, false);
}

pub fn countsCompact(c: *ui.Context, k: theme.Colors, additions: u64, deletions: u64, compact: bool) void {
    const box = ui.div(c).row().gap(if (compact) 3 else 6).itemsCenter();
    defer box.end();
    if (additions > 0) ui.text(c, c.print("+{d}", .{additions}), kit.style(c, 11, 18, .{ .tabular = true, .color = k.diff_add }));
    if (deletions > 0) ui.text(c, c.print("−{d}", .{deletions}), kit.style(c, 11, 18, .{ .tabular = true, .color = k.diff_del }));
}

pub fn trail(c: *ui.Context, k: theme.Colors, result: rows.Result, opacity: f32) void {
    trailCompact(c, k, result, opacity, false);
}

pub fn trailCompact(c: *ui.Context, k: theme.Colors, result: rows.Result, opacity: f32, compact: bool) void {
    const box = ui.div(c).row().itemsCenter().motion(.{ .opacity = opacity });
    defer box.end();
    switch (result) {
        .settled, .failed => {},
        .running => |ms| if (ms) |elapsed| {
            const buf = c.alloc().alloc(u8, 32) catch return;
            ui.text(c, rows.timer(buf, elapsed), kit.style(c, 11, 18, .{ .tabular = true, .color = k.muted }));
            if (c.reduced_motion) c.frameIn(1) else kit.loaderFrame(c, 0.1);
        },
        .summary => |text| ui.text(c, text, kit.style(c, 11, 18, .{ .color = k.muted })),
        .diff => |d| countsCompact(c, k, d.additions, d.deletions, compact),
        .passed => |text| {
            // A status pill: the success hue's soft tint behind same-hue
            // words (`kit.chipColors`), never a solid saturated fill.
            const tone = kit.chipColors(k, .success);
            const pill = ui.div(c).row().h(if (compact) 16 else 18).px(if (compact) 4 else 6).itemsCenter().rounded(if (compact) 4 else 5).bg(tone.fill);
            defer pill.end();
            ui.text(c, text, kit.style(c, if (compact) 10 else 11, if (compact) 16 else 18, .{ .weight = .medium, .color = tone.ink }));
        },
    }
}

pub fn summary(c: *ui.Context, k: theme.Colors, stats: []const tr.Stat) void {
    const line = ui.div(c).row().h(22).gap(12).itemsCenter().clip();
    defer line.end();
    if (stats.len > 3) {
        var additions: u64 = 0;
        var deletions: u64 = 0;
        for (stats) |s| {
            additions +|= s.additions;
            deletions +|= s.deletions;
        }
        ui.text(c, c.print("{d} files", .{stats.len}), theme.roleStyle(.numeric, .{ .size = 11, .color = k.muted }));
        counts(c, k, additions, deletions);
    } else for (stats) |s| {
        const item = ui.div(c).row().gap(6).itemsCenter();
        defer item.end();
        const path = std.mem.trimEnd(u8, s.path, "/\\");
        const slash = std.mem.lastIndexOfAny(u8, path, "/\\");
        ui.text(c, if (slash) |at| path[at + 1 ..] else path, .{ .size = 11, .mono = true, .color = k.muted });
        counts(c, k, s.additions, s.deletions);
    }
}

/// A group's one quiet summary line (DESIGN.md quiet list, rule 5): 13 px
/// in `muted`, `text` while pointed at, with a slow 3.4 s shimmer while its
/// calls run.
pub fn title(c: *ui.Context, k: theme.Colors, full: []const u8, parts: []const tr.Part, active: bool, hot: bool, max_w: f32) void {
    const st = kit.style(c, kit.type_body, 18, .{ .color = if (hot) k.text else k.muted });
    const overflow = c.text.width(full, st) > max_w;
    // A half-visible count ("read 5…") is ambiguous. Use a complete shorter
    // summary at split widths and keep the full breakdown on hover.
    var text = full;
    var box = ui.div(c).row().maxW(max_w).clip();
    defer box.end();
    if (overflow) {
        // Blocked calls and empty searches are named apart from failures
        // (#380); when they don't all fit, the failures are kept.
        const n = outcome.count(parts);
        if (n.calls > 0) {
            text = "Tools";
            const buf = c.alloc().alloc(u8, 128) catch return;
            for ([_]outcome.Detail{ .all, .issues, .priority, .none }) |detail| {
                // The jump button can leave room for the outcome alone.
                // Keep its meaning in words, even beside the icon.
                const short = if (detail == .none and n.failed > 0)
                    c.print("{d} failed", .{n.failed})
                else if (detail == .none and n.blocked > 0)
                    c.print("{d} blocked", .{n.blocked})
                else
                    outcome.shortLabel(buf, n, detail);
                if (c.text.width(short, st) <= max_w) {
                    text = short;
                    break;
                }
            }
        }
        box = @import("view_tooltip.zig").on(box, k, .{ .text = full });
    }
    if (c.text.width(text, st) > max_w) return kit.ellipsisText(c, text, st, max_w);
    if (!active or c.reduced_motion) {
        // Keep a single disclosure label. Only a genuine failure gets red;
        // a blocked call deserves emphasis but did not run and fail.
        var segments = std.mem.splitSequence(u8, text, " · ");
        var marks: std.ArrayList(ui.Span) = .empty;
        while (segments.next()) |segment| {
            const color = if (std.mem.endsWith(u8, segment, " failed")) k.danger else if (std.mem.endsWith(u8, segment, " blocked")) k.text else continue;
            const start = @intFromPtr(segment.ptr) - @intFromPtr(text.ptr);
            marks.append(c.alloc(), .{ .start = @intCast(start), .end = @intCast(start + segment.len), .color = color }) catch break;
        }
        if (marks.items.len == 0) return ui.text(c, text, st);
        return ui.richText(c, text, marks.items, st);
    }
    const phase: f32 = @floatCast(@mod(c.time / 3.4, 1));
    var spans: std.ArrayList(ui.Span) = .empty;
    var it = std.unicode.Utf8View.initUnchecked(text).iterator();
    var at: usize = 0;
    while (it.nextCodepointSlice()) |cp| {
        const x = @as(f32, @floatFromInt(at)) / @as(f32, @floatFromInt(@max(text.len, 1)));
        const wave = @max(0, 1 - @abs(x - (phase * 1.72 - 0.36)) / 0.36);
        spans.append(c.alloc(), .{ .start = @intCast(at), .end = @intCast(at + cp.len), .color = k.muted.mix(k.text, wave * 0.65) }) catch break;
        at += cp.len;
    }
    ui.richText(c, text, spans.items, st);
    kit.loaderFrame(c, 1.0 / 15.0);
}

/// `s` on one line at most `max_w` wide, cut in the middle so both ends
/// show ("synthetic-onb…diagram-v2.png"). The start keeps the larger share
/// and at least its first three characters; the end keeps a short file
/// extension whole when there is room for it.
pub fn middleEllipsized(c: *ui.Context, s: []const u8, st: ui.TextStyle, max_w: f32) []const u8 {
    if (max_w <= 0) return "";
    if (c.text.width(s, st) <= max_w) return s;
    const view = std.unicode.Utf8View.init(s) catch return kit.ellipsized(c, s, st, max_w);
    // Character boundaries and their running widths. A code point that
    // belongs to the one before it (an accent, a joiner and what it joins, a
    // variation selector, a skin tone, a flag's second letter) adds no
    // boundary, so a cut never splits a character.
    var bounds: std.ArrayList(usize) = .empty;
    var widths: std.ArrayList(f32) = .empty;
    bounds.append(c.alloc(), 0) catch return kit.ellipsized(c, s, st, max_w);
    widths.append(c.alloc(), 0) catch return kit.ellipsized(c, s, st, max_w);
    var it = view.iterator();
    var at: usize = 0;
    var total: f32 = 0;
    var prev: u21 = 0;
    var flag_letters: usize = 0;
    while (it.nextCodepointSlice()) |cp| {
        at += cp.len;
        total += c.text.width(cp, st);
        const code = std.unicode.utf8Decode(cp) catch 0;
        const flag_letter = code >= 0x1F1E6 and code <= 0x1F1FF;
        const attached = at > cp.len and (extendsCharacter(code) or prev == 0x200D or (flag_letter and flag_letters % 2 == 1));
        flag_letters = if (flag_letter) flag_letters + 1 else 0;
        prev = code;
        if (attached) {
            bounds.items[bounds.items.len - 1] = at;
            widths.items[widths.items.len - 1] = total;
            continue;
        }
        bounds.append(c.alloc(), at) catch return kit.ellipsized(c, s, st, max_w);
        widths.append(c.alloc(), total) catch return kit.ellipsized(c, s, st, max_w);
    }
    const n_all = bounds.items.len - 1;
    const budget = max_w - c.text.width("…", st);
    const ext = extensionLen(s, bounds.items);
    var n = n_all;
    while (n > 0) {
        n -= 1;
        const plan = middlePlan(n, ext);
        const w = widths.items[plan.head] + (total - widths.items[n_all - plan.tail]);
        if (w > budget) continue;
        const out = c.print("{s}…{s}", .{ s[0..bounds.items[plan.head]], s[bounds.items[n_all - plan.tail]..] });
        // Shaping can differ from summed widths; step down until it fits.
        if (c.text.width(out, st) <= max_w) return out;
    }
    return "…";
}

/// Whether code point `cp` is drawn as part of the character before it.
fn extendsCharacter(cp: u21) bool {
    return (cp >= 0x300 and cp <= 0x36F) or (cp >= 0x1AB0 and cp <= 0x1AFF) or (cp >= 0x1DC0 and cp <= 0x1DFF) or
        (cp >= 0x20D0 and cp <= 0x20FF) or (cp >= 0xFE20 and cp <= 0xFE2F) or (cp >= 0xFE00 and cp <= 0xFE0F) or
        cp == 0x200D or (cp >= 0x1F3FB and cp <= 0x1F3FF) or (cp >= 0xE0020 and cp <= 0xE007F);
}

/// How `n` kept characters split around the cut: the start keeps the larger
/// share (at least three when there are three), the end a short extension
/// of `ext` characters whole when the start can still keep three.
pub fn middlePlan(n: usize, ext: usize) struct { head: usize, tail: usize } {
    var head = @max((n * 3 + 4) / 5, @min(n, 3));
    var tail = n - head;
    if (ext > 0 and tail < ext and n >= ext + 3) {
        tail = ext;
        head = n - ext;
    }
    return .{ .head = head, .tail = tail };
}

/// Characters in a short extension at the end of `s` (".png" is 4), or 0.
fn extensionLen(s: []const u8, bounds: []const usize) usize {
    const dot = std.mem.lastIndexOfScalar(u8, s, '.') orelse return 0;
    if (dot == 0 or s.len - dot > 8 or std.mem.indexOfAny(u8, s[dot..], "/\\ ") != null) return 0;
    var n: usize = 0;
    for (bounds) |b| {
        if (b > dot) n += 1;
    }
    return n;
}
