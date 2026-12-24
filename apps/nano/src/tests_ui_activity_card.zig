//! The activity card and the checklist card over the real views (nanoui's
//! Tester): one bordered container per group, hairlines between one-line
//! rows, thumbnails for loadable images, a live checklist. Synthetic wire
//! data and a scene engine only. Plan: docs/test-plans/activity-card.md
//! (AC-U, AC-G, AC-F, AC-S, AC-P and AC-T rows).
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const card = @import("activity_card.zig");
const images = @import("app_attachment_images.zig");
const testing = std.testing;
const none = std.math.maxInt(u32);
/// nanoui's layout node, as the Tester holds it.
const Node = @typeInfo(@FieldType(@FieldType(ui.Context, "nodes"), "items")).pointer.child;

const fixture_png = @embedFile("reply-image-fixture.png");

pub const long_name = "synthetic-onboarding-flow-annotated-screenshot-with-a-very-long-descriptive-file-name-for-the-activity-card-regression-v2.png";
const image_path = "/synthetic/assets/" ++ long_name;

/// A finished turn: a read of an image with a very long name, a source read,
/// a passing and a failing command, an edit and a two-file patch, then a
/// stopped subagent and the reply.
const mixed =
    \\{"reset":[{"id":"prompt","role":"user","parts":[{"id":"text","kind":"text","text":"Check the synthetic onboarding flow"}]},
    \\{"id":"reply","role":"assistant","status":"complete","durationMs":4000,"parts":[
    \\ {"id":"shot","kind":"tool","call":{"kind":"readFile","path":"assets/
++ long_name ++
    \\"},"resolved":true,"output":"[synthetic image]"},
    \\ {"id":"source","kind":"tool","call":{"kind":"readFile","path":"src/parser.zig"},"resolved":true,"output":"fn parse() void {}"},
    \\ {"id":"tests","kind":"tool","call":{"kind":"exec","command":"zig build test"},"resolved":true,"output":"48 passed; 0 failed"},
    \\ {"id":"probe","kind":"tool","call":{"kind":"exec","command":"zig build check"},"resolved":true,"isError":true,"output":"error: synthetic check failed at src/parser.zig:12"},
    \\ {"id":"edit","kind":"tool","call":{"kind":"editFile","path":"src/parser.zig"},"resolved":true,"diffStats":[{"path":"src/parser.zig","additions":8,"deletions":3}]},
    \\ {"id":"pair","kind":"tool","call":{"kind":"applyPatch","path":"src/lexer.zig"},"resolved":true,"diffStats":[{"path":"src/lexer.zig","additions":2,"deletions":1},{"path":"src/token.zig","additions":4,"deletions":0}]},
    \\ {"id":"worker","kind":"tool","resolved":true,"subagentRef":"synthetic-child","subagentStatus":"cancelled","call":{"kind":"unknown","name":"Agent: Synthetic worker","input":{"description":"Audit synthetic icons"}}},
    \\ {"id":"answer","kind":"text","text":"The synthetic flow is checked."}]}]}
;
const mixed_label = "Ran 2 commands · edited 2 files · read 2 files · 1 failed";

/// The mixed group's rows: verb, the start of the object, and the part id.
const RowSpec = struct { verb: []const u8, object: []const u8, part: []const u8 };
const mixed_rows = [_]RowSpec{
    .{ .verb = "Read", .object = "synthetic-onb", .part = "shot" },
    .{ .verb = "Read", .object = "parser.zig", .part = "source" },
    .{ .verb = "Ran", .object = "zig build test", .part = "tests" },
    .{ .verb = "Ran", .object = "zig build check", .part = "probe" },
    .{ .verb = "Edited", .object = "parser.zig", .part = "edit" },
    .{ .verb = "Patched", .object = "lexer.zig", .part = "pair" },
};

const ImageReply = enum { none, fixture, refused, undecodable, large, huge };

const Options = struct {
    doc: []const u8 = mixed,
    dark: bool = true,
    /// The whole window (view.zig) rather than the transcript alone.
    full: bool = false,
    compact: bool = false,
    image: ImageReply = .none,
    width: f32 = 900,
    height: f32 = 1000,
};

const Fixture = struct {
    a: App,
    t: ui.Tester,
    dark: bool,

    fn init(f: *Fixture, o: Options) !void {
        theme.registerFonts();
        f.a = .init(testing.allocator, testing.io, 1);
        f.dark = o.dark;
        f.a.offscreen = true;
        f.a.dark = o.dark;
        f.a.settings.set(.transcript_compact_mode, o.compact);
        f.a.device_id = try f.a.gpa.dupe(u8, "synthetic-device");
        if (o.image != .none) try f.reply(o.image);
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic","deviceId":"synthetic-device","title":"Synthetic onboarding","cwd":"/synthetic","archived":false,"config":{"harness":"graff","model":"synthetic-model"}},
            \\ {"id":"synthetic-other","deviceId":"synthetic-device","title":"Synthetic other","cwd":"/synthetic","archived":false,"config":{"harness":"graff","model":"synthetic-model"}}]
        , .{});
        defer chats.deinit();
        try f.a.chats.replace(chats.value);
        f.a.openChat("synthetic", null);
        try f.apply(o.doc);
        if (o.full) {
            try f.t.init(testing.allocator, .init(&f.a, @import("view.zig").view), .{ .width = o.width, .height = o.height, .dark = o.dark });
        } else {
            try f.t.init(testing.allocator, .init(f, Fixture.view), .{ .width = o.width, .height = o.height, .dark = o.dark });
        }
        f.t.settle(1);
    }

    fn deinit(f: *Fixture) void {
        f.t.deinit();
        f.a.deinit();
    }

    fn view(f: *Fixture, c: *ui.Context) void {
        const k = theme.colors(f.dark);
        const root = ui.div(c).column().wFull().hFull().bg(k.background);
        defer root.end();
        _ = @import("view_transcript.zig").entries(c, &f.a, k, &f.a.transcript, c.size.w, false, 0);
    }

    fn apply(f: *Fixture, doc: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc, .{});
        defer parsed.deinit();
        try f.a.transcript.apply(parsed.value);
    }

    /// The scene engine's answer to every `ReadAttachmentChunk`.
    fn reply(f: *Fixture, kind: ImageReply) !void {
        const gpa = f.a.gpa;
        const text = switch (kind) {
            .none => unreachable,
            .refused => try gpa.dupe(u8,
                \\{"ReadAttachmentChunk":{"$err":"Synthetic resource unavailable"}}
            ),
            .fixture, .undecodable, .large, .huge => blk: {
                var bytes: std.ArrayList(u8) = .empty;
                defer bytes.deinit(gpa);
                switch (kind) {
                    .undecodable => try bytes.appendSlice(gpa, "synthetic bytes that are not a picture"),
                    // 8 KB on disk, 8192 × 8192 in its header (a blank 1-bit PNG).
                    .huge => try bytes.appendSlice(gpa, @embedFile("huge-dimension-fixture.png")),
                    .large => {
                        // A real header, then padding past the inline limit:
                        // the original must never reach ui.image.
                        try bytes.appendSlice(gpa, fixture_png);
                        try bytes.appendNTimes(gpa, 0, card.thumb_inline_max + 4096);
                    },
                    else => try bytes.appendSlice(gpa, fixture_png),
                }
                const encoded = try gpa.alloc(u8, std.base64.standard.Encoder.calcSize(bytes.items.len));
                defer gpa.free(encoded);
                _ = std.base64.standard.Encoder.encode(encoded, bytes.items);
                break :blk try std.json.Stringify.valueAlloc(gpa, .{ .ReadAttachmentChunk = .{ .mimeType = "image/png", .data = encoded, .done = true, .nextOffset = encoded.len } }, .{});
            },
        };
        defer gpa.free(text);
        f.a.engine.scene = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        f.a.engine.state = .connected;
    }

    fn click(f: *Fixture, text: []const u8) !void {
        try f.t.clickText(text);
        f.t.settle(1);
    }

    fn colors(f: *const Fixture) theme.Colors {
        return theme.colors(f.dark);
    }

    fn node(f: *Fixture, i: u32) *Node {
        return f.t.ctx.node(i);
    }

    fn reads(f: *Fixture) usize {
        var n: usize = 0;
        for (f.a.engine.sent.items) |frame| {
            if (std.mem.indexOf(u8, frame, "\"ReadAttachmentChunk\"") != null) n += 1;
        }
        return n;
    }
};

fn eqColor(a: ?ui.Color, b: ui.Color) bool {
    return if (a) |x| std.meta.eql(x, b) else false;
}

fn inside(outer: ui.Rect, inner: ui.Rect) bool {
    return inner.x >= outer.x - 0.5 and inner.y >= outer.y - 0.5 and
        inner.x + inner.w <= outer.x + outer.w + 0.5 and inner.y + inner.h <= outer.y + outer.h + 0.5;
}

fn centerY(r: ui.Rect) f32 {
    return r.y + r.h / 2;
}

/// The first text node drawn exactly `s`, or starting with it.
fn textAt(t: *ui.Tester, s: []const u8, prefix: bool) ?u32 {
    for (t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (if (prefix) std.mem.startsWith(u8, tx.str, s) else std.mem.eql(u8, tx.str, s)) return @intCast(i),
        else => {},
    };
    return null;
}

/// Boxes drawn as an activity or checklist card: a hairline border in the
/// theme's `border` role at the card radius.
fn isCard(n: Node, k: theme.Colors) bool {
    const b = n.style.border orelse return false;
    return std.meta.eql(b, k.border) and @abs(n.style.radius - card.radius) < 0.01 and n.style.border_width <= 1.01;
}

fn cardCount(t: *ui.Tester, k: theme.Colors) usize {
    var n: usize = 0;
    for (t.ctx.nodes.items) |node| n += @intFromBool(isCard(node, k));
    return n;
}

/// The smallest card that holds `r`.
fn cardAround(t: *ui.Tester, k: theme.Colors, r: ui.Rect) ?u32 {
    var best: ?u32 = null;
    for (t.ctx.nodes.items, 0..) |n, i| if (isCard(n, k) and inside(n.rect, r)) {
        if (best == null or n.rect.h < t.ctx.nodes.items[best.?].rect.h) best = @intCast(i);
    };
    return best;
}

/// A row: the innermost box around text `index` that spans the card's
/// inside (its width less the two border pixels) and isn't the card.
fn rowRect(t: *ui.Tester, index: u32, c: ui.Rect) ?ui.Rect {
    var i = t.ctx.nodes.items[index].parent;
    while (i != none) : (i = t.ctx.nodes.items[i].parent) {
        const r = t.ctx.nodes.items[i].rect;
        if (r.w >= c.w - 2.5 and r.w <= c.w + 0.5 and r.h < c.h - 0.5) return r;
    }
    return null;
}

const RowHit = struct { verb: u32, object: u32, row: ui.Rect };

/// The row in card `c` whose verb is `verb` and whose object starts with
/// `object`, on the same line.
fn findRow(t: *ui.Tester, c: ui.Rect, verb: []const u8, object: []const u8) !RowHit {
    for (t.ctx.nodes.items, 0..) |o, oi| switch (o.content) {
        .text => |ot| if (std.mem.startsWith(u8, ot.str, object) and inside(c, o.rect)) {
            for (t.ctx.nodes.items, 0..) |v, vi| switch (v.content) {
                .text => |vt| if (std.mem.eql(u8, vt.str, verb) and inside(c, v.rect) and
                    @abs(centerY(v.rect) - centerY(o.rect)) < 3 and v.rect.x < o.rect.x)
                {
                    const row = rowRect(t, @intCast(oi), c) orelse return error.RowBoxMissing;
                    return .{ .verb = @intCast(vi), .object = @intCast(oi), .row = row };
                },
                else => {},
            };
        },
        else => {},
    };
    std.debug.print("no row \"{s} {s}…\"\n", .{ verb, object });
    return error.RowMissing;
}

/// The mixed group's card, opened.
fn openMixed(f: *Fixture) !ui.Rect {
    // By its summary where the whole line fits; in a narrow pane the line
    // shortens ("7 tool calls · 1 failed"), so open it by its group key
    // (`view_tool_tree.group`: chat/entry/first part), as a click would.
    if (f.t.findText(mixed_label) != null) {
        try f.click(mixed_label);
    } else {
        f.a.view.toggleGroup(f.a.gpa, "synthetic/reply/shot", false);
        f.t.settle(1);
    }
    const first = textAt(&f.t, "parser.zig", false) orelse return error.RowsMissing;
    const at = cardAround(&f.t, f.colors(), f.node(first).rect) orelse return error.ActivityCardMissing;
    return f.node(at).rect;
}

/// Raster pictures (not SVG icons) inside `r`.
fn rastersIn(t: *ui.Tester, r: ui.Rect, out: []u32) []u32 {
    var n: usize = 0;
    for (t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .image => |img| if (!img.snap and img.source == .encoded and !std.mem.startsWith(u8, img.source.encoded, "<svg") and
            node.rect.w > 0 and inside(r, node.rect) and n < out.len)
        {
            out[n] = @intCast(i);
            n += 1;
        },
        else => {},
    };
    return out[0..n];
}

fn imageItem(a: *App, path: []const u8) ?*images.Image {
    for (a.attachments.images.items.items) |item| if (std.mem.eql(u8, item.path, path)) return item;
    return null;
}

// ---------------------------------------------------------------- UI tree

test "activity card ui an expanded group is one bordered container with hairlines between rows" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .dark = dark });
        defer f.deinit();
        const k = f.colors();
        const c = try openMixed(&f);
        // One container: every row of the group in the same card, and no
        // box drawn as a card inside it.
        for (mixed_rows) |spec| _ = try findRow(&f.t, c, spec.verb, spec.object);
        var nested: usize = 0;
        for (f.t.ctx.nodes.items) |n| if (isCard(n, k) and inside(c, n.rect) and !std.meta.eql(n.rect, c)) {
            nested += 1;
        };
        try testing.expectEqual(@as(usize, 0), nested);
        const at = cardAround(&f.t, k, f.node(textAt(&f.t, "parser.zig", false).?).rect).?;
        const box = f.node(at).style;
        // Flat: no fill beyond the page ground, no shadow.
        if (box.background) |bg| try testing.expect(std.meta.eql(bg, k.background) or bg.a == 0);
        try testing.expect(box.shadow == null and box.shadows.len == 0);
        // Hairlines, not fills: one fewer than the rows, each across the
        // card's whole inside, in the border role.
        var lines: usize = 0;
        for (f.t.ctx.nodes.items) |n| if (inside(c, n.rect) and n.rect.h <= card.hairline + 0.01 and n.rect.h > 0 and n.rect.w > 8) {
            try testing.expect(eqColor(n.style.background, k.border));
            try testing.expect(n.rect.w >= c.w - 2.5);
            lines += 1;
        };
        try testing.expectEqual(@as(usize, mixed_rows.len - 1), lines);
    }
}

test "activity card ui no connector rail, elbows, leading icons, wash or other decoration" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const c = try openMixed(&f);
    for (f.t.ctx.nodes.items) |n| if (inside(c, n.rect)) {
        // No vertical rail segment.
        if (n.content == .none and n.style.background != null) try testing.expect(!(n.rect.w <= 1.01 and n.rect.h >= 6));
        // No shadows, glows or sheen anywhere inside.
        try testing.expect(n.style.shadow == null and n.style.shadows.len == 0);
        switch (n.content) {
            .image => |img| if (img.source == .encoded) {
                const svg = img.source.encoded;
                try testing.expect(std.mem.indexOf(u8, svg, "d=\"M0.5 0") == null); // the tree elbow
                try testing.expect(std.mem.indexOf(u8, svg, "viewBox=\"0 0 112 112\"") == null); // the result wash
                try testing.expect(std.mem.indexOf(u8, svg, "Gradient") == null);
            },
            else => {},
        }
    };
    // Nothing leads a row: no icon or picture left of its verb.
    for (mixed_rows) |spec| {
        const hit = try findRow(&f.t, c, spec.verb, spec.object);
        const verb = f.node(hit.verb).rect;
        for (f.t.ctx.nodes.items) |n| switch (n.content) {
            .image, .icon, .canvas => if (inside(hit.row, n.rect)) try testing.expect(n.rect.x + n.rect.w > verb.x + 0.5),
            else => {},
        };
    }
}

test "activity card ui every row is one line 36 to 40 px tall with a 32 px target" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const k = f.colors();
    const c = try openMixed(&f);
    var height: ?f32 = null;
    for (mixed_rows) |spec| {
        const hit = try findRow(&f.t, c, spec.verb, spec.object);
        try testing.expect(hit.row.h >= 36 and hit.row.h <= 40);
        if (height) |h| try testing.expectApproxEqAbs(h, hit.row.h, 0.5) else height = hit.row.h;
        // A muted verb, then the object in the primary text colour.
        const verb = f.node(hit.verb).content.text;
        const object = f.node(hit.object).content.text;
        try testing.expect(eqColor(verb.style.color, k.muted));
        try testing.expect(eqColor(object.style.color, k.text));
        try testing.expectApproxEqAbs(card.verb_size, verb.style.size, 0.01);
        // Code objects in the code face; every text on the row one line.
        try testing.expect(object.style.mono);
        for (f.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (inside(hit.row, n.rect)) {
                try testing.expect(tx.lines.len <= 1);
                try testing.expect(n.rect.h <= hit.row.h);
            },
            else => {},
        };
        // The row's control: at least 32 px tall around the words.
        var target = false;
        for (f.t.ctx.nodes.items) |n| if (n.interactive and inside(n.rect, f.node(hit.object).rect) and inside(c, n.rect) and n.rect.h >= card.hit_target) {
            target = true;
        };
        try testing.expect(target);
    }
}

test "activity card ui a long image file name stays on one line, cut in the middle" {
    for ([_]f32{ 900, 360 }) |width| {
        var f: Fixture = undefined;
        try f.init(.{ .width = width });
        defer f.deinit();
        const c = try openMixed(&f);
        const shot = try findRow(&f.t, c, "Read", "synthetic-");
        const short = try findRow(&f.t, c, "Read", "parser.zig");
        // The row never grows to two lines, at any width.
        try testing.expectApproxEqAbs(short.row.h, shot.row.h, 0.5);
        const object = f.node(shot.object).content.text;
        try testing.expect(object.lines.len <= 1);
        // Cut through the middle: both ends stay, so the extension shows.
        try testing.expect(std.mem.indexOf(u8, object.str, "…") != null);
        try testing.expect(std.mem.endsWith(u8, object.str, ".png"));
        try testing.expect(object.str.len < long_name.len);
        try testing.expect(f.node(shot.object).rect.x + f.node(shot.object).rect.w <= shot.row.x + shot.row.w);
    }
}

test "activity card ui metadata sits at the right: diff counts, file count, passed chip, failure word" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const k = f.colors();
    const c = try openMixed(&f);
    const Meta = struct { verb: []const u8, object: []const u8, text: []const u8, ink: ui.Color, tabular: bool };
    const chip = kit.chipColors(k, .success);
    const metas = [_]Meta{
        .{ .verb = "Edited", .object = "parser.zig", .text = "+8", .ink = k.diff_add, .tabular = true },
        .{ .verb = "Edited", .object = "parser.zig", .text = "−3", .ink = k.diff_del, .tabular = true },
        .{ .verb = "Patched", .object = "lexer.zig", .text = "2 files", .ink = k.muted, .tabular = true },
        .{ .verb = "Ran", .object = "zig build test", .text = "48 passed", .ink = chip.ink, .tabular = false },
        .{ .verb = "Ran", .object = "zig build check", .text = "Failed", .ink = k.danger, .tabular = false },
    };
    for (metas) |m| {
        const hit = try findRow(&f.t, c, m.verb, m.object);
        const object = f.node(hit.object).rect;
        var found = false;
        for (f.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, m.text) and inside(hit.row, n.rect)) {
                found = true;
                try testing.expect(n.rect.x >= object.x + object.w);
                try testing.expect(@abs(centerY(n.rect) - centerY(object)) < 2);
                try testing.expect(eqColor(tx.style.color, m.ink));
                if (m.tabular) try testing.expect(tx.style.tabular);
                try testing.expectApproxEqAbs(card.meta_size, tx.style.size, 0.01);
                if (std.mem.eql(u8, m.text, "48 passed")) {
                    // The soft tint, not a solid fill (DESIGN.md "Status and tag chips").
                    try testing.expect(eqColor(f.node(f.node(@intCast(i)).parent).style.background, chip.fill));
                }
            },
            else => {},
        };
        if (!found) {
            std.debug.print("no \"{s}\" on the {s} {s} row\n", .{ m.text, m.verb, m.object });
            return error.MetadataMissing;
        }
    }
    // The failure is said once, in words, not as the old "1 failed" trail.
    try testing.expect(!f.t.hasText("1 failed"));
}

test "activity card ui expanding a row shows its detail inside the card under that row" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    var c = try openMixed(&f);
    try f.click("zig build check");
    try testing.expect(f.a.view.groupOpen("detail/synthetic/reply/probe", false));
    const detail_at = textAt(&f.t, "error: synthetic check failed at src/parser.zig:12", false) orelse return error.DetailMissing;
    const detail = f.node(detail_at).rect;
    c = f.node(cardAround(&f.t, f.colors(), f.node(textAt(&f.t, "lexer.zig", false).?).rect) orelse return error.ActivityCardMissing).rect;
    try testing.expect(inside(c, detail));
    const hit = try findRow(&f.t, c, "Ran", "zig build check");
    try testing.expect(detail.y >= hit.row.y + hit.row.h - 0.5);
    // Every row below the opened one starts under its detail.
    for (mixed_rows) |spec| {
        const other = try findRow(&f.t, c, spec.verb, spec.object);
        if (other.row.y > hit.row.y) try testing.expect(other.row.y >= detail.y + detail.h - 0.5);
    }
    // The row keeps its height while open.
    try testing.expect(hit.row.h >= 36 and hit.row.h <= 40);
    try f.click("zig build check");
    try testing.expect(!f.a.view.groupOpen("detail/synthetic/reply/probe", false));
    try testing.expect(textAt(&f.t, "error: synthetic check failed at src/parser.zig:12", false) == null);
}

test "activity card ui rows are reached and toggled from the keyboard in visual order" {
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const c = try openMixed(&f);
    var order: [mixed_rows.len]?usize = @splat(null);
    var step: usize = 0;
    var seen: usize = 0;
    while (step < 80 and seen < mixed_rows.len) : (step += 1) {
        f.t.key(.tab);
        var found: ?u32 = null;
        for (f.t.ctx.nodes.items, 0..) |n, i| {
            if (found == null and n.id == f.t.ctx.focus) found = @intCast(i);
        }
        const focused = found orelse continue;
        const r = f.node(focused).rect;
        for (mixed_rows, 0..) |spec, ri| {
            const hit = findRow(&f.t, c, spec.verb, spec.object) catch continue;
            if (order[ri] == null and inside(r, f.node(hit.object).rect) and inside(r, f.node(hit.verb).rect) and r.h <= hit.row.h + 0.5) {
                order[ri] = seen;
                seen += 1;
                // A visible focus ring while it has the keyboard.
                try testing.expect(f.node(focused).style.border != null);
            }
        }
    }
    try testing.expectEqual(mixed_rows.len, seen);
    // Focus moves down the card in the order the rows are drawn.
    for (mixed_rows, 0..) |a_spec, ai| for (mixed_rows, 0..) |b_spec, bi| {
        const a_row = (try findRow(&f.t, c, a_spec.verb, a_spec.object)).row;
        const b_row = (try findRow(&f.t, c, b_spec.verb, b_spec.object)).row;
        if (a_row.y < b_row.y) try testing.expect(order[ai].? < order[bi].?);
    };
    // Enter on the focused row opens its detail, and again closes it.
    const last = for (mixed_rows, 0..) |spec, ri| {
        if (order[ri].? == seen - 1) break spec;
    } else unreachable;
    const key = try std.fmt.allocPrint(testing.allocator, "detail/synthetic/reply/{s}", .{last.part});
    defer testing.allocator.free(key);
    try testing.expect(!f.a.view.groupOpen(key, false));
    f.t.key(.enter);
    f.t.settle(1);
    try testing.expect(f.a.view.groupOpen(key, false));
    f.t.key(.enter);
    f.t.settle(1);
    try testing.expect(!f.a.view.groupOpen(key, false));
}

test "activity card ui a readable image shows a 44 by 28 thumbnail at the row's right edge" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .image = .fixture, .dark = dark });
        defer f.deinit();
        _ = try openMixed(&f);
        try testing.expectEqual(@as(usize, 1), f.reads());
        _ = f.a.engine.pump();
        f.t.settle(1);
        const k = f.colors();
        const c = f.node(cardAround(&f.t, k, f.node(textAt(&f.t, "lexer.zig", false).?).rect).?).rect;
        const shot = try findRow(&f.t, c, "Read", "synthetic-");
        var buf: [4]u32 = undefined;
        const pics = rastersIn(&f.t, shot.row, &buf);
        try testing.expectEqual(@as(usize, 1), pics.len);
        const pic = f.node(pics[0]);
        // The visible box: the picture itself, or the clip it fills.
        const own = pic.rect;
        const exact = @abs(own.w - card.thumb_w) < 0.5 and @abs(own.h - card.thumb_h) < 0.5;
        const holder = if (exact) pic else f.node(pic.parent);
        try testing.expectApproxEqAbs(card.thumb_w, holder.rect.w, 0.5);
        try testing.expectApproxEqAbs(card.thumb_h, holder.rect.h, 0.5);
        // Aspect fill: the 2:1 picture covers the box, cropped, never letterboxed.
        try testing.expect(inside(own, holder.rect));
        if (exact) try testing.expect(pic.content.image.part[2] - pic.content.image.part[0] < 0.99);
        // 4 px corners and a hairline edge in the border role.
        var rounded = @abs(pic.style.radius - card.thumb_radius) < 0.01 or @abs(holder.style.radius - card.thumb_radius) < 0.01;
        var edged = eqColor(pic.style.border, k.border) or eqColor(holder.style.border, k.border);
        if (!edged) edged = eqColor(f.node(holder.parent).style.border, k.border) and @abs(f.node(holder.parent).style.radius - card.thumb_radius) < 0.01;
        if (!rounded) rounded = @abs(f.node(holder.parent).style.radius - card.thumb_radius) < 0.01;
        try testing.expect(rounded and edged);
        // At the right edge, after the object, on the row's centre line.
        try testing.expect(holder.rect.x >= f.node(shot.object).rect.x + f.node(shot.object).rect.w);
        try testing.expect(holder.rect.x + holder.rect.w <= shot.row.x + shot.row.w - card.pad_x + 0.5);
        // Only the row's chevron slot may follow it.
        try testing.expect(holder.rect.x + holder.rect.w >= shot.row.x + shot.row.w - card.pad_x - 32);
        try testing.expect(@abs(centerY(holder.rect) - centerY(shot.row)) < 1);
        for (f.t.ctx.nodes.items) |n| switch (n.content) {
            .text => if (inside(shot.row, n.rect)) try testing.expect(n.rect.x < holder.rect.x),
            else => {},
        };
        // Through the shared attachment cache, as its tiles draw.
        const item = imageItem(&f.a, image_path) orelse return error.ThumbnailNotCached;
        try testing.expectEqual(images.tileBytes(item).ptr, pic.content.image.source.encoded.ptr);
        try testing.expect(shot.row.h >= 36 and shot.row.h <= 40);
    }
}

test "activity card ui a late thumbnail moves no text and no row" {
    var f: Fixture = undefined;
    try f.init(.{ .image = .fixture });
    defer f.deinit();
    var c = try openMixed(&f);
    // Loading: nothing in its place, not even a placeholder.
    try testing.expect(!f.t.containsText("Loading image"));
    var before: [mixed_rows.len][3]ui.Rect = undefined;
    for (mixed_rows, 0..) |spec, i| {
        const hit = try findRow(&f.t, c, spec.verb, spec.object);
        before[i] = .{ hit.row, f.node(hit.verb).rect, f.node(hit.object).rect };
    }
    _ = f.a.engine.pump();
    f.t.settle(1);
    c = f.node(cardAround(&f.t, f.colors(), f.node(textAt(&f.t, "lexer.zig", false).?).rect).?).rect;
    var buf: [4]u32 = undefined;
    try testing.expectEqual(@as(usize, 1), rastersIn(&f.t, c, &buf).len);
    for (mixed_rows, 0..) |spec, i| {
        const hit = try findRow(&f.t, c, spec.verb, spec.object);
        try testing.expect(std.meta.eql(before[i][0], hit.row));
        try testing.expect(std.meta.eql(before[i][1], f.node(hit.verb).rect));
        // The object may be cut shorter for the thumbnail, never moved.
        try testing.expectEqual(before[i][2].x, f.node(hit.object).rect.x);
        try testing.expectEqual(before[i][2].y, f.node(hit.object).rect.y);
    }
}

test "activity card ui a checklist is one card, one line per item, no hairlines, with stated glyphs" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .dark = dark, .doc = checklist_finished });
        defer f.deinit();
        const k = f.colors();
        // The live card shows without opening anything.
        const items = [_]struct { text: []const u8, label: []const u8, ink: ui.Color }{
            .{ .text = "Outline the synthetic guide", .label = "Done", .ink = k.muted },
            .{ .text = "Draft the synthetic guide", .label = "In progress", .ink = k.text },
            .{ .text = "Review the synthetic guide", .label = "Not started", .ink = k.muted },
        };
        var rects: [items.len]ui.Rect = undefined;
        for (items, 0..) |it, i| {
            const at = textAt(&f.t, it.text, false) orelse return error.ChecklistItemMissing;
            const tx = f.node(at).content.text;
            rects[i] = f.node(at).rect;
            try testing.expect(eqColor(tx.style.color, it.ink));
            try testing.expect(tx.lines.len <= 1);
        }
        const c = f.node(cardAround(&f.t, k, rects[0]) orelse return error.ChecklistCardMissing).rect;
        for (rects) |r| try testing.expect(inside(c, r));
        // One line per item, evenly spaced; no hairlines between them.
        for (1..rects.len) |i| try testing.expectApproxEqAbs(card.checklist_row_height, centerY(rects[i]) - centerY(rects[i - 1]), 0.5);
        for (f.t.ctx.nodes.items) |n| if (inside(c, n.rect) and n.rect.h > 0 and n.rect.h <= 1.01 and n.rect.w > 8) return error.HairlineInChecklist;
        // Each glyph says its state to assistive technology, left of its item.
        for (items, rects) |it, r| {
            var glyph: ?ui.A11yItem = null;
            for (f.t.ctx.a11y_items.items) |a11y| {
                const g = f.node(a11y.node_index).rect;
                if (a11y.role == .image and std.mem.eql(u8, a11y.label, it.label) and @abs(centerY(g) - centerY(r)) < 2) glyph = a11y;
            }
            const g = glyph orelse {
                std.debug.print("no \"{s}\" glyph beside \"{s}\"\n", .{ it.label, it.text });
                return error.ChecklistGlyphMissing;
            };
            const gr = f.node(g.node_index).rect;
            try testing.expect(gr.x + gr.w <= r.x);
            try testing.expectApproxEqAbs(card.glyph_size, gr.w, 0.5);
            // Not started: a dashed empty circle; the others aren't dashed.
            var dashed = false;
            for (f.t.ctx.nodes.items) |n| if (inside(gr, n.rect) and n.style.border_dashed) {
                dashed = true;
            };
            try testing.expectEqual(std.mem.eql(u8, it.label, "Not started"), dashed);
        }
    }
}

test "activity card ui the in-progress ring turns only while the turn runs" {
    const Cases = [_]struct { doc: []const u8, reduced: bool, turns: bool }{
        .{ .doc = checklist_running, .reduced = false, .turns = true },
        .{ .doc = checklist_running, .reduced = true, .turns = false },
        .{ .doc = checklist_finished, .reduced = false, .turns = false },
    };
    const Only = struct {
        a: App,
        fn view(o: *@This(), c: *ui.Context) void {
            const k = theme.colors(true);
            const box = ui.div(c).column().sizeFull().bg(k.background).p(16);
            defer box.end();
            const e = &o.a.transcript.entries.items[0];
            @import("view_tool_tree.zig").checklistCard(c, &o.a, k, e, &e.parts.items[0], "synthetic");
        }
    };
    theme.registerFonts();
    for (Cases) |case| {
        var o: Only = .{ .a = .init(testing.allocator, testing.io, 1) };
        defer o.a.deinit();
        o.a.offscreen = true;
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, case.doc, .{});
        defer parsed.deinit();
        try o.a.transcript.apply(parsed.value);
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&o, Only.view), .{ .width = 480, .height = 200, .dark = true });
        defer t.deinit();
        t.ctx.reduced_motion = case.reduced;
        t.settle(1);
        t.frame();
        // Drawn in every case, so a quiet frame means a still ring.
        try testing.expect(t.hasText("Draft the synthetic guide"));
        const asks = t.ctx.animating or t.ctx.frame_in != null;
        try testing.expectEqual(case.turns, asks);
    }
}

test "activity card ui only the latest todo is the live card, earlier ones fold into the group" {
    var f: Fixture = undefined;
    try f.init(.{ .doc = two_todos });
    defer f.deinit();
    // The live card: the second plan's items, once, without opening anything.
    const draft = textAt(&f.t, "Draft the synthetic guide", false) orelse return error.LiveChecklistMissing;
    var count: usize = 0;
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| count += @intFromBool(std.mem.eql(u8, tx.str, "Draft the synthetic guide")),
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), count);
    // The group's line counts only what the group holds (as an app call's does).
    const header = f.t.findText("Ran 1 command · updated todos") orelse return error.GroupLabelMissing;
    try testing.expect(f.node(draft).rect.y > header.y);
    try f.click("Ran 1 command · updated todos");
    // The earlier plan is a row in the activity card; the live one isn't.
    const c = f.node(cardAround(&f.t, f.colors(), (f.t.findText("zig build") orelse return error.RowsMissing)) orelse return error.ActivityCardMissing).rect;
    _ = try findRow(&f.t, c, "Updated todos", "0/1 done");
    try testing.expect(f.t.findText("1/2 done") == null);
}

test "activity card ui a subagent row reads Stopped or Failed on one line" {
    var f: Fixture = undefined;
    try f.init(.{ .doc = subagents });
    defer f.deinit();
    const k = f.colors();
    const Case = struct { object: []const u8, word: []const u8, ink: ui.Color };
    for ([_]Case{
        .{ .object = "Audit synthetic icons", .word = "Stopped", .ink = k.muted },
        .{ .object = "Draft synthetic copy", .word = "Failed", .ink = k.danger },
    }) |case| {
        const object = textAt(&f.t, case.object, false) orelse return error.SubagentRowMissing;
        const c = f.node(cardAround(&f.t, k, f.node(object).rect) orelse return error.SubagentCardMissing).rect;
        const hit = try findRow(&f.t, c, "Ran subagent", case.object);
        try testing.expect(hit.row.h >= 36 and hit.row.h <= 40);
        try testing.expect(eqColor(f.node(hit.verb).content.text.style.color, k.muted));
        try testing.expect(eqColor(f.node(hit.object).content.text.style.color, k.text));
        try testing.expect(!f.node(hit.object).content.text.style.mono);
        var said = false;
        for (f.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, case.word) and inside(hit.row, n.rect)) {
                said = true;
                try testing.expect(eqColor(tx.style.color, case.ink));
                try testing.expect(n.rect.x > f.node(hit.object).rect.x);
            },
            else => {},
        };
        try testing.expect(said);
    }
}

test "activity card ui a running call shows its running state in the status slot" {
    var f: Fixture = undefined;
    try f.init(.{ .doc = running });
    defer f.deinit();
    // A live tail group opens itself on some platforms; open it if not.
    if (f.t.findText("zig build test --summary all") == null) try f.click("Running 1 command");
    const c = f.node(cardAround(&f.t, f.colors(), f.t.findText("zig build test --summary all") orelse return error.RowsMissing) orelse return error.ActivityCardMissing).rect;
    const hit = try findRow(&f.t, c, "Running", "zig build test --summary all");
    try testing.expect(hit.row.h >= 36 and hit.row.h <= 40);
    // Its elapsed time, in tabular figures, right of the command.
    var timer = false;
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (inside(hit.row, n.rect) and n.rect.x > f.node(hit.object).rect.x and tx.str.len > 1 and
            std.ascii.isDigit(tx.str[0]) and tx.str[tx.str.len - 1] == 's')
        {
            timer = true;
            try testing.expect(tx.style.tabular);
        },
        else => {},
    };
    try testing.expect(timer);
}

test "activity card ui the collapsed summary is one quiet muted line with a chevron" {
    var f: Fixture = undefined;
    try f.init(.{ .doc = no_agent });
    defer f.deinit();
    const k = f.colors();
    const at = textAt(&f.t, mixed_label, false) orelse return error.SummaryMissing;
    const tx = f.node(at).content.text;
    const r = f.node(at).rect;
    try testing.expect(eqColor(tx.style.color, k.muted));
    try testing.expectApproxEqAbs(@as(f32, kit.type_body), tx.style.size, 0.01);
    try testing.expect(tx.lines.len <= 1);
    var chevron = false;
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .image => if (n.rect.x + n.rect.w <= r.x + 0.5 and @abs(centerY(n.rect) - centerY(r)) < 2) {
            chevron = true;
        },
        else => {},
    };
    try testing.expect(chevron);
    // Collapsed: no card, no rows.
    try testing.expectEqual(@as(usize, 0), cardCount(&f.t, k));
    try testing.expect(f.t.findText("zig build check") == null);
}

// ---------------------------------------------------------- failure paths

test "activity card failure an image the engine refuses leaves no thumbnail and no glyph" {
    var f: Fixture = undefined;
    try f.init(.{ .image = .refused });
    defer f.deinit();
    var c = try openMixed(&f);
    const short_h = (try findRow(&f.t, c, "Read", "parser.zig")).row.h;
    _ = f.a.engine.pump();
    f.t.settle(1);
    for (0..3) |_| f.t.settle(0.2);
    // Asked once (the chat's folder and uploads are the engine's to allow),
    // refused, and not asked again.
    try testing.expectEqual(@as(usize, 1), f.reads());
    c = f.node(cardAround(&f.t, f.colors(), f.node(textAt(&f.t, "lexer.zig", false).?).rect).?).rect;
    var buf: [4]u32 = undefined;
    try testing.expectEqual(@as(usize, 0), rastersIn(&f.t, c, &buf).len);
    try testing.expect(!f.t.containsText("Image unavailable"));
    try testing.expect(!f.t.containsText("Loading image"));
    try testing.expectApproxEqAbs(short_h, (try findRow(&f.t, c, "Read", "synthetic-")).row.h, 0.5);
}

test "activity card failure undecodable image bytes leave no thumbnail" {
    var f: Fixture = undefined;
    try f.init(.{ .image = .undecodable });
    defer f.deinit();
    var c = try openMixed(&f);
    _ = f.a.engine.pump();
    f.t.settle(1);
    try testing.expectEqual(@as(usize, 1), f.reads());
    c = f.node(cardAround(&f.t, f.colors(), f.node(textAt(&f.t, "lexer.zig", false).?).rect).?).rect;
    var buf: [4]u32 = undefined;
    try testing.expectEqual(@as(usize, 0), rastersIn(&f.t, c, &buf).len);
    try testing.expect(!f.t.containsText("Image unavailable"));
    const shot = try findRow(&f.t, c, "Read", "synthetic-");
    try testing.expect(shot.row.h >= 36 and shot.row.h <= 40);
}

test "activity card failure a path outside the transcript's image rule never asks the engine" {
    var f: Fixture = undefined;
    try f.init(.{ .image = .fixture, .doc = outside_rule });
    defer f.deinit();
    try f.click("Read 4 files");
    _ = f.a.engine.pump();
    f.t.settle(1);
    // Only the allowed picture is asked for; the escape, the SVG and the
    // URL never reach the engine, and draw no picture.
    try testing.expectEqual(@as(usize, 1), f.reads());
    for (f.a.engine.sent.items) |frame| if (std.mem.indexOf(u8, frame, "\"ReadAttachmentChunk\"") != null) {
        try testing.expect(std.mem.indexOf(u8, frame, "/synthetic/assets/allowed.png") != null);
    };
    const c = f.node(cardAround(&f.t, f.colors(), f.t.findText("allowed.png") orelse return error.RowsMissing) orelse return error.ActivityCardMissing).rect;
    var buf: [8]u32 = undefined;
    const pics = rastersIn(&f.t, c, &buf);
    try testing.expectEqual(@as(usize, 1), pics.len);
    const allowed = try findRow(&f.t, c, "Read", "allowed.png");
    try testing.expect(inside(allowed.row, f.node(pics[0]).rect));
}

test "activity card failure a large original draws only its off-thread preview" {
    var f: Fixture = undefined;
    try f.init(.{ .image = .large });
    defer f.deinit();
    _ = try openMixed(&f);
    try testing.expectEqual(@as(usize, 1), f.reads());
    // No worker in a test: the shrink is the cache's, not this view's.
    const item = imageItem(&f.a, image_path) orelse return error.ThumbnailNotCached;
    item.shrink_attempted = true;
    _ = f.a.engine.pump();
    f.t.settle(1);
    try testing.expect(item.status == .ready and item.bytes.items.len > card.thumb_inline_max);
    // The large original is never handed to the UI to decode.
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .image => |img| if (img.source == .encoded) try testing.expect(img.source.encoded.ptr != item.bytes.items.ptr),
        else => {},
    };
    var c = f.node(cardAround(&f.t, f.colors(), f.node(textAt(&f.t, "lexer.zig", false).?).rect).?).rect;
    var buf: [4]u32 = undefined;
    try testing.expectEqual(@as(usize, 0), rastersIn(&f.t, c, &buf).len);
    // The worker's preview arrives: that, and only that, is drawn.
    try item.preview.appendSlice(f.a.gpa, fixture_png);
    f.t.settle(1);
    c = f.node(cardAround(&f.t, f.colors(), f.node(textAt(&f.t, "lexer.zig", false).?).rect).?).rect;
    const pics = rastersIn(&f.t, c, &buf);
    try testing.expectEqual(@as(usize, 1), pics.len);
    try testing.expectEqual(item.preview.items.ptr, f.node(pics[0]).content.image.source.encoded.ptr);
}

// ------------------------------------------------------------------- state

test "activity card state group and row expansion survive chats, tabs and panes" {
    var f: Fixture = undefined;
    try f.init(.{ .full = true, .width = 1440 });
    defer f.deinit();
    _ = try openMixed(&f);
    try f.click("zig build check");
    const expectOpen = struct {
        fn check(fx: *Fixture) !void {
            try testing.expect(fx.a.view.groupOpen("detail/synthetic/reply/probe", false));
            const detail = fx.t.findText("error: synthetic check failed at src/parser.zig:12") orelse return error.DetailMissing;
            const c = cardAround(&fx.t, fx.colors(), detail) orelse return error.DetailOutsideCard;
            _ = c;
        }
    }.check;
    try expectOpen(&f);
    // Another chat: its own groups, closed.
    f.a.select("synthetic-other", null);
    try f.apply(mixed);
    f.t.settle(1);
    try testing.expect(f.t.findText("zig build check") == null);
    f.a.select("synthetic", null);
    try f.apply(mixed);
    f.t.settle(1);
    try expectOpen(&f);
    // Another tab and back.
    f.a.openChatInTab("synthetic-other");
    f.t.settle(1);
    f.a.openChatInTab("synthetic");
    try f.apply(mixed);
    f.t.settle(1);
    try expectOpen(&f);
    // A split, then focus back on this pane.
    f.a.splitPane(.horizontal);
    f.t.settle(1);
    f.a.focusPane(0);
    try f.apply(mixed);
    f.t.settle(1);
    try expectOpen(&f);
}

test "activity card state compact mode opens the same card" {
    var f: Fixture = undefined;
    try f.init(.{ .full = true, .compact = true, .doc = no_agent, .width = 1440 });
    defer f.deinit();
    try f.click("Worked for 4s");
    try f.click(mixed_label);
    const c = f.node(cardAround(&f.t, f.colors(), f.t.findText("lexer.zig") orelse return error.RowsMissing) orelse return error.ActivityCardMissing).rect;
    for (mixed_rows) |spec| _ = try findRow(&f.t, c, spec.verb, spec.object);
}

test "activity card state the Open app row and Tool access stay outside the card" {
    var f: Fixture = undefined;
    try f.init(.{ .full = true, .doc = app_turn, .width = 1440 });
    defer f.deinit();
    try f.click("Ran 2 commands · read 1 file");
    const c = f.node(cardAround(&f.t, f.colors(), f.t.findText("offsite.md") orelse return error.RowsMissing) orelse return error.ActivityCardMissing).rect;
    const open_app = f.t.findText("Open app") orelse return error.OpenAppMissing;
    try testing.expect(!inside(c, open_app));
    try testing.expect(open_app.y >= c.y + c.h);
    const access = f.t.findText("Tool access") orelse return error.ToolAccessMissing;
    try testing.expect(!inside(c, access));
    try testing.expect(access.y >= c.y + c.h);
    try f.click("Tool access");
    try testing.expect(f.a.panels.host_open);
}

// ------------------------------------------------------ themes, fullscreen

test "activity card themes both Codegraff appearances and fullscreen draw the same card from theme roles" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .full = true, .dark = dark, .width = 1440 });
        defer f.deinit();
        const k = f.colors();
        var c = try openMixed(&f);
        const windowed = (try findRow(&f.t, c, "Ran", "zig build check")).row.h;
        const failed = try findRow(&f.t, c, "Ran", "zig build check");
        try testing.expect(eqColor(f.node(failed.verb).content.text.style.color, k.muted));
        try testing.expect(eqColor(f.node(failed.object).content.text.style.color, k.text));
        f.a.setFullScreen(true);
        f.t.settle(1);
        // One design: the same card, rows and heights in fullscreen.
        c = f.node(cardAround(&f.t, k, f.t.findText("lexer.zig") orelse return error.RowsMissing) orelse return error.ActivityCardMissing).rect;
        for (mixed_rows) |spec| _ = try findRow(&f.t, c, spec.verb, spec.object);
        try testing.expectApproxEqAbs(windowed, (try findRow(&f.t, c, "Ran", "zig build check")).row.h, 0.5);
        if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
            var buf: [1024]u8 = undefined;
            const path = try std.fmt.bufPrint(&buf, "{s}/activity-card-fullscreen-{s}.png", .{ std.mem.span(dir), if (dark) "dark" else "light" });
            try f.t.screenshot(path);
        }
    }
}

// ------------------------------------------------------------- performance

test "activity card perf a 500-row group lays out within a generous ratio of a 50-row one" {
    const Many = struct {
        a: App,
        fn view(m: *@This(), c: *ui.Context) void {
            m.a.view.chrome.width = c.size.w;
            m.a.view.chrome.chat_width = c.size.w;
            const k = theme.colors(true);
            const box = ui.div(c).column().wFull().bg(k.background).px(16);
            defer box.end();
            const e = &m.a.transcript.entries.items[0];
            @import("view_tool_tree.zig").group(c, &m.a, k, e, e.parts.items, false, "synthetic");
        }
    };
    theme.registerFonts();
    var costs: [2]u64 = undefined;
    for ([_]usize{ 50, 500 }, 0..) |n, which| {
        var m: Many = .{ .a = .init(testing.allocator, testing.io, 1) };
        defer m.a.deinit();
        m.a.offscreen = true;
        var doc: std.ArrayList(u8) = .empty;
        defer doc.deinit(testing.allocator);
        try doc.appendSlice(testing.allocator, "{\"reset\":[{\"id\":\"reply\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[");
        for (0..n) |i| {
            if (i > 0) try doc.append(testing.allocator, ',');
            try doc.print(testing.allocator, "{{\"id\":\"p{d}\",\"kind\":\"tool\",\"resolved\":true,\"call\":{{\"kind\":\"exec\",\"command\":\"zig build test --step {d}\"}},\"output\":\"{d} passed\"}}", .{ i, i, i + 1 });
        }
        try doc.appendSlice(testing.allocator, "]}]}");
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, doc.items, .{});
        defer parsed.deinit();
        try m.a.transcript.apply(parsed.value);
        m.a.view.toggleGroup(m.a.gpa, "synthetic/reply/p0", false);
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&m, Many.view), .{ .width = 900, .height = 1000, .dark = true });
        defer t.deinit();
        t.settle(2);
        // It is the card being timed.
        try testing.expectEqual(@as(usize, 1), cardCount(&t, theme.colors(true)));
        const clock = std.Io.Clock.awake;
        var best: u64 = std.math.maxInt(u64);
        for (0..5) |_| {
            const start = clock.now(testing.io).toNanoseconds();
            t.frame();
            const ns: u64 = @intCast(clock.now(testing.io).toNanoseconds() - start);
            best = @min(best, ns);
        }
        costs[which] = best;
    }
    // Ten times the rows: linear is 10x; anything quadratic is ~100x.
    try testing.expect(costs[1] < costs[0] * 25);
}

// ------------------------------------------------------ inline image preview

/// The card around the mixed group, found again after a frame.
fn mixedCard(f: *Fixture) !ui.Rect {
    const at = textAt(&f.t, "lexer.zig", false) orelse return error.RowsMissing;
    return f.node(cardAround(&f.t, f.colors(), f.node(at).rect) orelse return error.ActivityCardMissing).rect;
}

/// Clicks the image row's verb: the row's own control (its file name is
/// another one, which opens the file pane).
fn toggleShot(f: *Fixture) !void {
    const c = try mixedCard(f);
    const shot = try findRow(&f.t, c, "Read", "synthetic-");
    const v = f.node(shot.verb).rect;
    f.t.click(v.x + v.w / 2, centerY(v));
    f.t.settle(1);
}

test "activity card preview clicking an image row opens the picture inside the card under it" {
    for ([_]bool{ true, false }) |dark| {
        var f: Fixture = undefined;
        try f.init(.{ .image = .fixture, .dark = dark });
        defer f.deinit();
        const k = f.colors();
        _ = try openMixed(&f);
        _ = f.a.engine.pump();
        f.t.settle(1);
        try toggleShot(&f);
        try testing.expect(f.a.view.groupOpen("detail/synthetic/reply/shot", false));
        const c = try mixedCard(&f);
        const shot = try findRow(&f.t, c, "Read", "synthetic-");
        var buf: [4]u32 = undefined;
        // One picture: the preview. The row's thumbnail hides while it's open.
        const pics = rastersIn(&f.t, c, &buf);
        try testing.expectEqual(@as(usize, 1), pics.len);
        try testing.expectEqual(@as(usize, 0), rastersIn(&f.t, shot.row, &buf).len);
        const pic = f.node(pics[0]);
        // Directly under the row, inside the card, at 1:1 (the 240 × 120
        // fixture is narrower than the card: never enlarged).
        try testing.expect(pic.rect.y >= shot.row.y + shot.row.h - 0.5);
        try testing.expect(pic.rect.y - (shot.row.y + shot.row.h) <= card.preview_gap + 8);
        try testing.expectApproxEqAbs(@as(f32, 240), pic.rect.w, 0.5);
        try testing.expectApproxEqAbs(@as(f32, 120), pic.rect.h, 0.5);
        try testing.expect(inside(c, pic.rect));
        // 6 px corners and a hairline edge in the border role.
        const parent = f.node(pic.parent);
        try testing.expect(@abs(pic.style.radius - card.preview_radius) < 0.01 or @abs(parent.style.radius - card.preview_radius) < 0.01);
        try testing.expect(eqColor(pic.style.border, k.border) or eqColor(parent.style.border, k.border));
        // A quiet caption under it: pixel size and bytes, tabular, muted.
        const cap_at = textAt(&f.t, "240 × 120 · 548 bytes", false) orelse return error.PreviewCaptionMissing;
        const cap = f.node(cap_at);
        try testing.expect(cap.rect.y >= pic.rect.y + pic.rect.h);
        try testing.expect(inside(c, cap.rect));
        try testing.expect(eqColor(cap.content.text.style.color, k.muted));
        try testing.expect(cap.content.text.style.tabular);
        // Clicking the row again closes it; the thumbnail is back on the row.
        try toggleShot(&f);
        try testing.expect(!f.a.view.groupOpen("detail/synthetic/reply/shot", false));
        const again = try findRow(&f.t, try mixedCard(&f), "Read", "synthetic-");
        try testing.expectEqual(@as(usize, 1), rastersIn(&f.t, again.row, &buf).len);
        try testing.expect(textAt(&f.t, "240 × 120 · 548 bytes", false) == null);
    }
}

test "activity card preview the file name opens the file in the side pane, the picture enlarges in place" {
    for ([_]bool{ true, false }) |picture| {
        var f: Fixture = undefined;
        try f.init(.{ .image = .fixture, .full = true, .width = 1440 });
        defer f.deinit();
        _ = try openMixed(&f);
        _ = f.a.engine.pump();
        f.t.settle(1);
        try testing.expect(!f.a.panels.host_open);
        if (picture) {
            try toggleShot(&f);
            var buf: [4]u32 = undefined;
            const pics = rastersIn(&f.t, try mixedCard(&f), &buf);
            if (pics.len != 1) return error.PreviewMissing;
            const r = f.node(pics[0]).rect;
            f.t.click(r.x + r.w / 2, centerY(r));
            f.t.settle(1);
            // Enlarged over the window (tests_ui_image_zoom.zig), not a side tab.
            try testing.expect(!f.a.panels.host_open);
            try testing.expect(@import("view_image_zoom.zig").visible(&f.a));
        } else {
            const shot = try findRow(&f.t, try mixedCard(&f), "Read", "synthetic-");
            const r = f.node(shot.object).rect;
            f.t.click(r.x + r.w / 2, centerY(r));
            f.t.settle(1);
            try testing.expect(f.a.panels.host_open);
            try testing.expectEqualStrings("assets/" ++ long_name, f.a.panels.selected orelse return error.NoFileSelected);
        }
    }
}

test "activity card preview Enter and Space on the focused image row toggle it" {
    var f: Fixture = undefined;
    try f.init(.{ .image = .fixture });
    defer f.deinit();
    _ = try openMixed(&f);
    _ = f.a.engine.pump();
    f.t.settle(1);
    var reached = false;
    var step: usize = 0;
    while (step < 80 and !reached) : (step += 1) {
        f.t.key(.tab);
        const shot = try findRow(&f.t, try mixedCard(&f), "Read", "synthetic-");
        for (f.t.ctx.nodes.items) |n| if (n.id == f.t.ctx.focus and inside(n.rect, f.node(shot.verb).rect) and inside(n.rect, f.node(shot.object).rect)) {
            reached = true;
        };
    }
    try testing.expect(reached);
    f.t.key(.enter);
    f.t.settle(1);
    try testing.expect(f.a.view.groupOpen("detail/synthetic/reply/shot", false));
    try testing.expect(f.t.hasText("240 × 120 · 548 bytes"));
    _ = f.t.shortcut(.{ .key = ' ' });
    f.t.settle(1);
    try testing.expect(!f.a.view.groupOpen("detail/synthetic/reply/shot", false));
}

test "activity card preview an unloadable picture says so in one line with the engine's reason" {
    var f: Fixture = undefined;
    try f.init(.{ .image = .refused });
    defer f.deinit();
    _ = try openMixed(&f);
    _ = f.a.engine.pump();
    f.t.settle(1);
    try toggleShot(&f);
    const c = try mixedCard(&f);
    const shot = try findRow(&f.t, c, "Read", "synthetic-");
    var line: ?u32 = null;
    for (f.t.ctx.nodes.items, 0..) |n, i| switch (n.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, "Couldn't load this image") != null) {
            line = @intCast(i);
        },
        else => {},
    };
    const at = line orelse return error.FailureLineMissing;
    try testing.expect(f.t.containsText("Synthetic resource unavailable"));
    const r = f.node(at).rect;
    try testing.expect(inside(c, r) and r.y >= shot.row.y + shot.row.h - 0.5);
    try testing.expect(f.node(at).content.text.lines.len <= 1);
    try testing.expect(eqColor(f.node(at).content.text.style.color, f.colors().muted));
    var buf: [4]u32 = undefined;
    try testing.expectEqual(@as(usize, 0), rastersIn(&f.t, c, &buf).len);
    // The row stays usable: it closes again.
    try toggleShot(&f);
    try testing.expect(!f.t.containsText("Couldn't load this image"));
}

/// Where the image row's opened detail ends: the top of the first row drawn
/// under it, or the card's bottom edge when it is the card's last row. Rows
/// run newest first (`expanded tree is newest first…`), so this asks where
/// things are rather than assuming an order.
const Layout = struct {
    shot: ui.Rect,
    /// The rows drawn above the image row, as `mixed_rows` lists them.
    above: [mixed_rows.len]?ui.Rect,
    below: f32,
};

fn layout(f: *Fixture) !Layout {
    const c = try mixedCard(f);
    const shot = try findRow(&f.t, c, "Read", "synthetic-");
    var out: Layout = .{ .shot = shot.row, .above = @splat(null), .below = c.y + c.h };
    for (mixed_rows, 0..) |spec, i| {
        const other = findRow(&f.t, c, spec.verb, spec.object) catch continue;
        if (other.row.y < shot.row.y) out.above[i] = other.row;
        if (other.row.y > shot.row.y) out.below = @min(out.below, other.row.y);
    }
    return out;
}

fn expectAboveStill(a: Layout, b: Layout) !void {
    try testing.expect(std.meta.eql(a.shot, b.shot));
    for (a.above, b.above) |x, y| try testing.expect(std.meta.eql(x, y));
}

/// The open preview's caption bottom, or null while it has none.
fn captionBottom(f: *Fixture) ?f32 {
    const r = f.t.findText("240 × 120 · 548 bytes") orelse return null;
    return r.y + r.h;
}

test "activity card preview a picture whose size is known opens at its own height" {
    // Second round (AC-F6a): the usual case. The picture (and so its size)
    // is in the cache before the row is opened: the stage is the picture
    // and its caption, with no empty band, and nothing moves afterwards.
    var f: Fixture = undefined;
    try f.init(.{ .image = .fixture });
    defer f.deinit();
    _ = try openMixed(&f);
    _ = f.a.engine.pump();
    f.t.settle(1);
    try toggleShot(&f);
    const opened = try layout(&f);
    var buf: [4]u32 = undefined;
    const pics = rastersIn(&f.t, try mixedCard(&f), &buf);
    try testing.expectEqual(@as(usize, 1), pics.len);
    const pic = f.node(pics[0]).rect;
    try testing.expectApproxEqAbs(@as(f32, 120), pic.h, 0.5);
    const cap = captionBottom(&f) orelse return error.PreviewCaptionMissing;
    // No empty band: whatever comes next starts right under the caption.
    try testing.expect(opened.below - cap <= card.preview_gap + 4);
    // The picture's own height, not the 320 px placeholder.
    try testing.expect(opened.below - (opened.shot.y + opened.shot.h) < card.preview_max_h);
    // And it stays put.
    for (0..30) |_| {
        f.t.frame();
        const now = try layout(&f);
        try expectAboveStill(opened, now);
        try testing.expectEqual(opened.below, now.below);
    }
}

/// What lies under the activity card in the transcript: its bottom edge,
/// then the footer, the subagent row and the answer.
const Under = struct { card_bottom: f32, access: f32, subagent: f32, answer: f32 };

fn under(f: *Fixture) !Under {
    const c = try mixedCard(f);
    return .{
        .card_bottom = c.y + c.h,
        .access = (f.t.findText("Tool access") orelse return error.ToolAccessMissing).y,
        .subagent = (f.t.findText("Audit synthetic icons") orelse return error.SubagentRowMissing).y,
        .answer = (f.t.findText("The synthetic flow is checked.") orelse return error.AnswerMissing).y,
    };
}

test "activity card preview a picture arriving late settles once, smoothly, keeping the card's bottom and all below it still" {
    // Third round (AC-F6b). The transcript is bottom-anchored (its column
    // justifies to the end and follows it), so when the placeholder settles
    // to the picture's height, the card's bottom edge and everything under
    // it stay where they are and the rows above move: once, in one
    // direction, over the 140 ms fold (on the first frame under reduced
    // motion). Inside the card the image row, picture and caption keep
    // their order and spacing.
    for ([_]bool{ false, true }) |reduced| {
        var f: Fixture = undefined;
        try f.init(.{ .image = .fixture });
        defer f.deinit();
        _ = try openMixed(&f);
        try toggleShot(&f);
        f.t.ctx.reduced_motion = reduced;
        const waiting = try layout(&f);
        const still = try under(&f);
        var buf: [4]u32 = undefined;
        try testing.expectEqual(@as(usize, 0), rastersIn(&f.t, try mixedCard(&f), &buf).len);
        try testing.expect(!f.t.containsText("Couldn't load this image"));
        const c0 = try mixedCard(&f);
        const placeholder = card.previewStageHeight(c0.w - 2 - 2 * card.pad_x);
        try testing.expect(placeholder > 0);
        try testing.expect(waiting.below - (waiting.shot.y + waiting.shot.h) >= placeholder);
        _ = f.a.engine.pump();
        // Each frame: where the image row is (everything above it moves
        // with it), and the picture's and caption's offsets from it.
        var tops: [40]f32 = undefined;
        var offsets: [40]?[2]f32 = undefined;
        for (&tops, &offsets) |*top, *offset| {
            f.t.frame();
            // Nothing under the card's top part moves: its bottom, the footer,
            // the subagent row, the answer.
            const now_under = try under(&f);
            inline for (.{ "card_bottom", "access", "subagent", "answer" }) |field| {
                try testing.expectApproxEqAbs(@field(still, field), @field(now_under, field), 0.5);
            }
            const now = try layout(&f);
            top.* = now.shot.y;
            // The rows above the image row ride with it, row for row.
            for (waiting.above, now.above) |was, is| {
                if (was) |w| {
                    const i = is orelse return error.RowAboveMissing;
                    try testing.expectApproxEqAbs(w.y - waiting.shot.y, i.y - now.shot.y, 0.01);
                }
            }
            offset.* = null;
            const pics = rastersIn(&f.t, try mixedCard(&f), &buf);
            const cap = f.t.findText("240 × 120 · 548 bytes");
            if (pics.len == 1 and cap != null) {
                const pic = f.node(pics[0]).rect;
                // Order: row, then picture, then caption.
                try testing.expect(pic.y >= now.shot.y + now.shot.h - 0.5);
                try testing.expect(cap.?.y >= pic.y + pic.h - 0.5);
                offset.* = .{ pic.y - now.shot.y, cap.?.y - now.shot.y };
            }
        }
        const final = tops[tops.len - 1];
        // Settled to the picture's own height: no empty band above the
        // card's (unmoved) bottom.
        const cap = captionBottom(&f) orelse return error.PreviewCaptionMissing;
        try testing.expect(still.card_bottom - cap <= card.preview_gap + 4);
        // The stage shrank, so the rows above came down.
        try testing.expect(final > waiting.shot.y);
        // Spacing inside the card is the same in every frame that drew the picture.
        const settled_offset = offsets[offsets.len - 1] orelse return error.PreviewMissing;
        for (offsets) |o| if (o) |v| {
            try testing.expectApproxEqAbs(settled_offset[0], v[0], 0.01);
            try testing.expectApproxEqAbs(settled_offset[1], v[1], 0.01);
        };
        // Once, in one direction, within the fold's time.
        for (1..tops.len) |i| try testing.expect(tops[i] >= tops[i - 1] - 0.01);
        var settled_at: usize = tops.len;
        for (tops, 0..) |v, i| if (@abs(v - final) < 0.01) {
            settled_at = i;
            break;
        };
        if (reduced) {
            try testing.expectEqual(@as(usize, 0), settled_at);
        } else {
            // 140 ms at 60 frames a second, with a frame or two to start.
            try testing.expect(settled_at <= 14);
            var between = false;
            for (tops[0..settled_at]) |v| if (v > waiting.shot.y + 0.5 and v < final - 0.5) {
                between = true;
            };
            try testing.expect(between);
        }
    }
}

test "activity card preview a large original is never decoded for the preview on the UI thread" {
    // Amended (second round): no row order assumed; a copy is still being
    // made (`shrinking`), and the original's size is known from its header,
    // so the picture's own box is held, not the tall placeholder.
    var f: Fixture = undefined;
    try f.init(.{ .image = .large });
    defer f.deinit();
    _ = try openMixed(&f);
    const item = imageItem(&f.a, image_path) orelse return error.ThumbnailNotCached;
    item.shrink_attempted = true;
    item.shrinking = true;
    _ = f.a.engine.pump();
    f.t.settle(1);
    try toggleShot(&f);
    try testing.expect(f.a.view.groupOpen("detail/synthetic/reply/shot", false));
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .image => |img| if (img.source == .encoded) try testing.expect(img.source.encoded.ptr != item.bytes.items.ptr),
        else => {},
    };
    // Still waiting for the off-thread copy: neither failure line.
    try testing.expect(!f.t.containsText("Couldn't load this image"));
    try testing.expect(!f.t.containsText(card.cant_preview));
    const l = try layout(&f);
    const held = l.below - (l.shot.y + l.shot.h);
    // The 240 × 120 picture's box, its caption and the gaps; not 320.
    try testing.expect(held >= 120);
    try testing.expect(held <= 120 + 2 * card.hairline + 2 * card.preview_gap + 16 + 4);
}

test "activity card preview a large original with no copy coming says it can't be previewed here" {
    // Second round (AC-F8): where no off-thread copy can be made (not macOS,
    // or the worker gave up), the preview doesn't say "Loading…" forever.
    var f: Fixture = undefined;
    try f.init(.{ .image = .large });
    defer f.deinit();
    _ = try openMixed(&f);
    const item = imageItem(&f.a, image_path) orelse return error.ThumbnailNotCached;
    // The worker was tried and is done, with no larger copy.
    item.shrink_attempted = true;
    item.shrinking = false;
    _ = f.a.engine.pump();
    f.t.settle(1);
    try toggleShot(&f);
    f.t.advance(2);
    const c = try mixedCard(&f);
    const shot = try findRow(&f.t, c, "Read", "synthetic-");
    const at = textAt(&f.t, card.cant_preview, false) orelse return error.CantPreviewLineMissing;
    const r = f.node(at).rect;
    try testing.expect(inside(c, r) and r.y >= shot.row.y + shot.row.h - 0.5);
    try testing.expect(eqColor(f.node(at).content.text.style.color, f.colors().muted));
    try testing.expect(!f.t.containsText("Loading"));
    try testing.expect(!f.t.containsText("Couldn't load this image"));
    var buf: [4]u32 = undefined;
    try testing.expectEqual(@as(usize, 0), rastersIn(&f.t, c, &buf).len);
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .image => |img| if (img.source == .encoded) try testing.expect(img.source.encoded.ptr != item.bytes.items.ptr),
        else => {},
    };
    // The file name still opens the file in the side pane.
    const name = f.node(shot.object).rect;
    f.t.click(name.x + name.w / 2, centerY(name));
    f.t.settle(1);
    try testing.expect(f.a.panels.host_open);
    try testing.expectEqualStrings("assets/" ++ long_name, f.a.panels.selected orelse return error.NoFileSelected);
}

test "activity card preview state an open preview survives chats and tabs" {
    var f: Fixture = undefined;
    try f.init(.{ .full = true, .image = .fixture, .width = 1440 });
    defer f.deinit();
    _ = try openMixed(&f);
    _ = f.a.engine.pump();
    f.t.settle(1);
    try toggleShot(&f);
    const check = struct {
        fn open(fx: *Fixture) !void {
            try testing.expect(fx.a.view.groupOpen("detail/synthetic/reply/shot", false));
            try testing.expect(fx.t.hasText("240 × 120 · 548 bytes"));
            var buf: [4]u32 = undefined;
            try testing.expectEqual(@as(usize, 1), rastersIn(&fx.t, try mixedCard(fx), &buf).len);
        }
    }.open;
    try check(&f);
    f.a.select("synthetic-other", null);
    try f.apply(mixed);
    f.t.settle(1);
    try testing.expect(!f.t.hasText("240 × 120 · 548 bytes"));
    f.a.select("synthetic", null);
    try f.apply(mixed);
    f.t.settle(1);
    try check(&f);
    f.a.openChatInTab("synthetic-other");
    f.t.settle(1);
    f.a.openChatInTab("synthetic");
    try f.apply(mixed);
    f.t.settle(1);
    try check(&f);
}

// ---------------------------------------------------------------- breaker

test "activity card breaker a file name's own control is a 32 px target" {
    // Breaker (AC-B7): the file name inside a row is its own control (it
    // opens the file); DESIGN.md rule 1 asks 32 px of every target, and
    // the row is 38 px, so there is room.
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const c = try openMixed(&f);
    for ([_]RowSpec{ mixed_rows[0], mixed_rows[1] }) |spec| {
        const hit = try findRow(&f.t, c, spec.verb, spec.object);
        const name = f.node(hit.object).rect;
        var target: ?ui.Rect = null;
        for (f.t.ctx.a11y_items.items) |item| if (std.mem.startsWith(u8, item.label, "Open ")) {
            const r = f.node(item.node_index).rect;
            if (inside(r, name) and inside(hit.row, r)) target = r;
        };
        const r = target orelse return error.FileLinkMissing;
        try testing.expect(r.h >= card.hit_target);
    }
}

/// The colour `fg` shows as over the opaque `bg`.
fn over(fg: ui.Color, bg: ui.Color) ui.Color {
    return .{ .r = fg.r * fg.a + bg.r * (1 - fg.a), .g = fg.g * fg.a + bg.g * (1 - fg.a), .b = fg.b * fg.a + bg.b * (1 - fg.a), .a = 1 };
}

/// Every text inside `r` reads at 4.5:1 or more on the ground it sits on
/// (the page, with any fill between composited on it).
fn expectReadable(f: *Fixture, r: ui.Rect) !void {
    const k = f.colors();
    var checked: usize = 0;
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (inside(r, n.rect) and tx.str.len > 0 and n.rect.w > 0) {
            // Fills between the text and the page, innermost last.
            var fills: [8]ui.Color = undefined;
            var nf: usize = 0;
            var i = n.parent;
            while (i != none and nf < fills.len) : (i = f.node(i).parent) {
                if (f.node(i).style.background) |bg| if (bg.a > 0) {
                    fills[nf] = bg;
                    nf += 1;
                };
            }
            var ground = k.background;
            while (nf > 0) {
                nf -= 1;
                ground = over(fills[nf], ground);
            }
            const ink = over(tx.style.color orelse k.text, ground);
            const ratio = theme.contrast(ink, ground);
            if (ratio < 4.5) {
                std.debug.print("\"{s}\" reads at {d:.2}:1 ({s})\n", .{ tx.str, ratio, if (f.dark) "dark" else "light" });
                return error.TextBelowContrast;
            }
            checked += 1;
        },
        else => {},
    };
    try testing.expect(checked > 0);
}

test "activity card breaker every word on the cards reads at 4.5 to 1 in Codegraff Dark and Light" {
    // Breaker (AC-B8): DESIGN.md's text contrast floor, computed from the
    // theme roles the cards draw with, in each state that has words: the
    // open card with a failed row's error and a picture's caption, a
    // picture still loading, a large picture with no copy coming, and the
    // checklist card.
    for ([_]bool{ true, false }) |dark| {
        {
            var f: Fixture = undefined;
            try f.init(.{ .image = .fixture, .dark = dark });
            defer f.deinit();
            _ = try openMixed(&f);
            _ = f.a.engine.pump();
            f.t.settle(1);
            try f.click("zig build check");
            try toggleShot(&f);
            try testing.expect(f.t.hasText("240 × 120 · 548 bytes"));
            try expectReadable(&f, try mixedCard(&f));
        }
        {
            // Still loading: the placeholder's words.
            var f: Fixture = undefined;
            try f.init(.{ .image = .fixture, .dark = dark });
            defer f.deinit();
            _ = try openMixed(&f);
            try toggleShot(&f);
            try expectReadable(&f, try mixedCard(&f));
        }
        {
            var f: Fixture = undefined;
            try f.init(.{ .image = .large, .dark = dark });
            defer f.deinit();
            _ = try openMixed(&f);
            const item = imageItem(&f.a, image_path) orelse return error.ThumbnailNotCached;
            item.shrink_attempted = true;
            _ = f.a.engine.pump();
            f.t.settle(1);
            try toggleShot(&f);
            try testing.expect(f.t.hasText(card.cant_preview));
            try expectReadable(&f, try mixedCard(&f));
        }
        {
            var f: Fixture = undefined;
            try f.init(.{ .doc = checklist_finished, .dark = dark });
            defer f.deinit();
            const at = f.t.findText("Draft the synthetic guide") orelse return error.ChecklistMissing;
            try expectReadable(&f, f.node(cardAround(&f.t, f.colors(), at) orelse return error.ChecklistCardMissing).rect);
        }
    }
}

test "activity card breaker an opened group stays open when a later plan takes the live card" {
    // Breaker (AC-B9): a turn that starts with a plan holds it out of its
    // group as the live card; when a second plan arrives, the first goes
    // back into the group at its place. The group the person opened must
    // stay the same group, open, in the detailed and compact transcripts.
    for ([_]bool{ false, true }) |compact| {
        var f: Fixture = undefined;
        try f.init(.{ .doc = plan_then_run, .compact = compact, .full = compact, .width = 1440 });
        defer f.deinit();
        if (compact) try f.click("Worked for 2s");
        try f.click("Ran 1 command");
        try testing.expect(f.t.findText("zig build") != null);
        try f.apply(plan_run_plan);
        f.t.settle(1);
        // The second plan is the live card; the first is a row of the group.
        try testing.expect(f.t.findText("Draft the synthetic guide") != null);
        try testing.expect(f.t.findText("zig build") != null);
        try testing.expect(f.t.findText("0/1 done") != null);
    }
}

test "activity card breaker a small file with enormous pixel dimensions is never decoded on the UI thread" {
    // Breaker (AC-B10): an 8 KB PNG whose header says 8192 × 8192 (64
    // megapixels, the most nanoui accepts) is "small" by its bytes, but
    // decoding it is a 256 MB inflate on the UI thread. The byte threshold
    // alone doesn't keep a large picture off the UI thread: neither the
    // thumbnail nor the opened preview may hand it to `ui.image`.
    var f: Fixture = undefined;
    try f.init(.{ .image = .huge });
    defer f.deinit();
    _ = try openMixed(&f);
    _ = f.a.engine.pump();
    f.t.settle(1);
    const item = imageItem(&f.a, image_path) orelse return error.ThumbnailNotCached;
    try testing.expect(item.status == .ready and item.bytes.items.len <= card.thumb_inline_max);
    try testing.expect(ui.imageSize(&f.t.ctx, "breaker-huge", item.bytes.items) != null);
    for (0..2) |step| {
        if (step == 1) try toggleShot(&f);
        for (f.t.ctx.nodes.items) |n| switch (n.content) {
            .image => |img| if (img.source == .encoded) try testing.expect(img.source.encoded.ptr != item.bytes.items.ptr),
            else => {},
        };
    }
}

test "activity card breaker a middle cut never splits a letter from its accent or an emoji sequence" {
    // Breaker (AC-B11): `middleEllipsized` cuts between code points; a name
    // in decomposed form ("e" + U+0301) or with an emoji ZWJ sequence must
    // be cut between whole characters, so no accent lands on the "…" and
    // no letter loses its accent.
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const c = &f.t.ctx;
    const st = kit.style(c, card.code_size, 18, .{ .mono = true, .color = f.colors().text });
    const names = [_][]const u8{
        comptime repeat("caf\u{65}\u{301}-", 12) ++ "menu.png",
        comptime repeat("team-\u{1F469}\u{200D}\u{1F4BB}-", 8) ++ "shot.png",
        comptime repeat("flag-\u{1F1F8}\u{1F1EC}-", 10) ++ "map.png",
    };
    const chrome = @import("view_tool_rows.zig");
    for (names) |name| {
        var w: f32 = 40;
        while (w < 400) : (w += 3) {
            const out = chrome.middleEllipsized(c, name, st, w);
            const dots = std.mem.indexOf(u8, out, "…") orelse continue;
            const head = out[0..dots];
            const tail = out[dots + "…".len ..];
            // The kept start is a prefix of the name that ends on a whole
            // character, and the kept end a suffix that starts on one.
            try testing.expect(std.mem.startsWith(u8, name, head));
            try testing.expect(std.mem.endsWith(u8, name, tail));
            // Both cut points fall between whole characters.
            for ([_]usize{ head.len, name.len - tail.len }) |at| {
                if (at == 0 or at == name.len) continue;
                try testing.expect(!continues(name[at..]) and !joins(name[0..at]));
            }
        }
    }
}

fn repeat(comptime s: []const u8, comptime n: usize) []const u8 {
    comptime var out: []const u8 = "";
    inline for (0..n) |_| out = out ++ s;
    return out;
}

/// Whether `s` starts with a code point that belongs to the character
/// before it (a combining mark, a joiner, a variation selector, a skin
/// tone, or the second of a flag's pair).
fn continues(s: []const u8) bool {
    const n = std.unicode.utf8ByteSequenceLength(s[0]) catch return true;
    if (n > s.len) return true;
    const cp = std.unicode.utf8Decode(s[0..n]) catch return true;
    return (cp >= 0x300 and cp <= 0x36F) or cp == 0x200D or cp == 0xFE0F or cp == 0xFE0E or (cp >= 0x1F3FB and cp <= 0x1F3FF);
}

/// Whether `s` ends with a joiner, so the next character belongs to it.
fn joins(s: []const u8) bool {
    return std.mem.endsWith(u8, s, "\u{200D}") or regionalOdd(s);
}

/// A flag is two regional indicators; an odd count at the end splits one.
fn regionalOdd(s: []const u8) bool {
    var n: usize = 0;
    var it = std.unicode.Utf8View.initUnchecked(s).iterator();
    while (it.nextCodepoint()) |cp| {
        if (cp >= 0x1F1E6 and cp <= 0x1F1FF) n += 1 else n = 0;
    }
    return n % 2 == 1;
}

test "activity card breaker an open picture stays inside the card at 320 px and in a wide window" {
    // Breaker (AC-B12): resizing with the preview open: the picture is
    // never wider than the card's inside nor enlarged past 1:1, the row
    // stays one 38 px line, and the caption stays inside the card.
    var f: Fixture = undefined;
    try f.init(.{ .image = .fixture });
    defer f.deinit();
    _ = try openMixed(&f);
    _ = f.a.engine.pump();
    f.t.settle(1);
    try toggleShot(&f);
    for ([_]f32{ 320, 2560, 900 }) |w| {
        f.t.resize(w, 1000);
        f.t.settle(1);
        const c = try mixedCard(&f);
        const shot = try findRow(&f.t, c, "Read", "synthetic-");
        try testing.expectApproxEqAbs(card.row_height, shot.row.h, 0.5);
        var buf: [4]u32 = undefined;
        const pics = rastersIn(&f.t, c, &buf);
        try testing.expectEqual(@as(usize, 1), pics.len);
        const pic = f.node(pics[0]).rect;
        try testing.expect(pic.w <= 240 + 0.5 and pic.h <= 120 + 0.5);
        try testing.expect(pic.x >= c.x + card.pad_x - 0.5 and pic.x + pic.w <= c.x + c.w - card.pad_x + 0.5);
        const cap = f.t.findText("240 × 120 · 548 bytes") orelse return error.PreviewCaptionMissing;
        try testing.expect(inside(c, cap));
    }
}

const plan_then_run =
    \\{"reset":[{"id":"reply","role":"assistant","status":"complete","durationMs":2000,"parts":[
    \\ {"id":"plan-1","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline the synthetic guide","done":false}]}},
    \\ {"id":"run","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build"},"output":"ok"},
    \\ {"id":"answer","kind":"text","text":"The synthetic outline is ready."}]}]}
;

const plan_run_plan =
    \\{"reset":[{"id":"reply","role":"assistant","status":"complete","durationMs":2000,"parts":[
    \\ {"id":"plan-1","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline the synthetic guide","done":false}]}},
    \\ {"id":"run","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build"},"output":"ok"},
    \\ {"id":"plan-2","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline the synthetic guide","done":true},{"text":"Draft the synthetic guide","done":false}]}},
    \\ {"id":"answer","kind":"text","text":"The synthetic outline is ready."}]}]}
;

test "activity card breaker a file badge sits right before a linked file name too" {
    // Breaker (AC-B13): in the chat that is open, a file name is a link
    // (it opens the side pane); its badge must still come after the verb
    // and right before the name, as AC-U16 holds for unlinked names.
    var f: Fixture = undefined;
    try f.init(.{});
    defer f.deinit();
    const c = try openMixed(&f);
    const hit = try findRow(&f.t, c, "Read", "parser.zig");
    const name = f.node(hit.object).rect;
    const verb = f.node(hit.verb).rect;
    var badge: ?ui.Rect = null;
    for (f.t.ctx.nodes.items) |n| switch (n.content) {
        .image => |im| if (im.source == .encoded and std.mem.startsWith(u8, im.source.encoded, "<svg") and inside(hit.row, n.rect) and
            @abs(centerY(n.rect) - centerY(name)) < 2 and n.rect.w <= 16)
        {
            if (badge == null or n.rect.x < badge.?.x) badge = n.rect;
        },
        else => {},
    };
    const b = badge orelse return error.FileBadgeMissing;
    try testing.expect(b.x >= verb.x + verb.w);
    try testing.expect(b.x + b.w <= name.x + 0.5);
    try testing.expect(name.x - (b.x + b.w) <= 8);
}

test "activity card breaker an earlier plan opened in its group never turns" {
    // Breaker (AC-B14): only the turn's latest plan is live; an earlier one,
    // opened as a row of its group while the turn runs, is a record and its
    // ring stays still. The latest plan here is all done, so nothing else on
    // the page turns: opening the earlier plan must not start frames.
    var f: Fixture = undefined;
    try f.init(.{ .doc = earlier_plan_live_turn });
    defer f.deinit();
    if (f.t.findText("zig build") == null) try f.click("Ran 1 command · updated todos");
    try testing.expect(f.t.findText("0/1 done") != null);
    f.t.settle(1);
    f.t.frame();
    const closed = f.t.ctx.animating or f.t.ctx.frame_in != null;
    try f.click("0/1 done");
    try testing.expect(f.a.view.groupOpen("detail/synthetic/reply/plan-1", false));
    try testing.expect(f.t.hasText("Outline the synthetic guide"));
    f.t.settle(1);
    f.t.frame();
    const opened = f.t.ctx.animating or f.t.ctx.frame_in != null;
    try testing.expectEqual(closed, opened);
}

const earlier_plan_live_turn =
    \\{"reset":[{"id":"reply","role":"assistant","status":"streaming","parts":[
    \\ {"id":"plan-1","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline the synthetic guide","done":false}]}},
    \\ {"id":"run","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build"},"output":"ok"},
    \\ {"id":"plan-2","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline the synthetic guide","done":true}]}},
    \\ {"id":"answer","kind":"text","text":"Synthetic progress."}]}]}
;

// --------------------------------------------------------------- fixtures

const no_agent =
    \\{"reset":[{"id":"prompt","role":"user","parts":[{"id":"text","kind":"text","text":"Check the synthetic onboarding flow"}]},
    \\{"id":"reply","role":"assistant","status":"complete","durationMs":4000,"parts":[
    \\ {"id":"shot","kind":"tool","call":{"kind":"readFile","path":"assets/
++ long_name ++
    \\"},"resolved":true,"output":"[synthetic image]"},
    \\ {"id":"source","kind":"tool","call":{"kind":"readFile","path":"src/parser.zig"},"resolved":true,"output":"fn parse() void {}"},
    \\ {"id":"tests","kind":"tool","call":{"kind":"exec","command":"zig build test"},"resolved":true,"output":"48 passed; 0 failed"},
    \\ {"id":"probe","kind":"tool","call":{"kind":"exec","command":"zig build check"},"resolved":true,"isError":true,"output":"error: synthetic check failed at src/parser.zig:12"},
    \\ {"id":"edit","kind":"tool","call":{"kind":"editFile","path":"src/parser.zig"},"resolved":true,"diffStats":[{"path":"src/parser.zig","additions":8,"deletions":3}]},
    \\ {"id":"pair","kind":"tool","call":{"kind":"applyPatch","path":"src/lexer.zig"},"resolved":true,"diffStats":[{"path":"src/lexer.zig","additions":2,"deletions":1},{"path":"src/token.zig","additions":4,"deletions":0}]},
    \\ {"id":"answer","kind":"text","text":"The synthetic flow is checked."}]}]}
;

const checklist_finished =
    \\{"reset":[{"id":"reply","role":"assistant","status":"complete","durationMs":2000,"parts":[
    \\ {"id":"plan","kind":"tool","resolved":true,"call":{"kind":"todo","items":[
    \\  {"text":"Outline the synthetic guide","done":true},{"text":"Draft the synthetic guide","done":false},{"text":"Review the synthetic guide","done":false}]}},
    \\ {"id":"answer","kind":"text","text":"The synthetic outline is ready."}]}]}
;

const checklist_running =
    \\{"reset":[{"id":"reply","role":"assistant","status":"streaming","parts":[
    \\ {"id":"plan","kind":"tool","resolved":true,"call":{"kind":"todo","items":[
    \\  {"text":"Outline the synthetic guide","done":true},{"text":"Draft the synthetic guide","done":false},{"text":"Review the synthetic guide","done":false}]}}]}]}
;

const two_todos =
    \\{"reset":[{"id":"reply","role":"assistant","status":"complete","durationMs":2000,"parts":[
    \\ {"id":"plan-1","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline the synthetic guide","done":false}]}},
    \\ {"id":"run","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build"},"output":"ok"},
    \\ {"id":"plan-2","kind":"tool","resolved":true,"call":{"kind":"todo","items":[{"text":"Outline the synthetic guide","done":true},{"text":"Draft the synthetic guide","done":false}]}},
    \\ {"id":"answer","kind":"text","text":"The synthetic outline is ready."}]}]}
;

const subagents =
    \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
    \\ {"id":"worker","kind":"tool","resolved":true,"subagentRef":"synthetic-child","subagentStatus":"cancelled","call":{"kind":"unknown","name":"Agent: Synthetic worker","input":{"description":"Audit synthetic icons"}}},
    \\ {"id":"writer","kind":"tool","resolved":true,"isError":true,"subagentRef":"synthetic-writer","subagentStatus":"failed","call":{"kind":"unknown","name":"Agent: Synthetic writer","input":{"description":"Draft synthetic copy"}}},
    \\ {"id":"answer","kind":"text","text":"One subagent stopped and one failed."}]}]}
;

const running =
    \\{"reset":[{"id":"reply","role":"assistant","status":"streaming","parts":[
    \\ {"id":"slow","kind":"tool","resolved":false,"call":{"kind":"exec","command":"zig build test --summary all"}}]}]}
;

const outside_rule =
    \\{"reset":[{"id":"reply","role":"assistant","status":"complete","parts":[
    \\ {"id":"ok","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/allowed.png"},"output":"[synthetic image]"},
    \\ {"id":"escape","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"../outside/secret.png"},"output":"[synthetic image]"},
    \\ {"id":"vector","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"assets/logo.svg"},"output":"<svg/>"},
    \\ {"id":"remote","kind":"tool","resolved":true,"call":{"kind":"readFile","path":"https://example.invalid/remote.png"},"output":"[synthetic image]"},
    \\ {"id":"answer","kind":"text","text":"Synthetic pictures read."}]}]}
;

const app_turn =
    \\{"reset":[{"id":"answer","role":"assistant","status":"complete","durationMs":3000,"parts":[
    \\ {"id":"read","kind":"tool","resolved":true,"output":"Synthetic offsite notes","call":{"kind":"readFile","path":"notes/offsite.md"}},
    \\ {"id":"count","kind":"tool","resolved":true,"output":"12","call":{"kind":"exec","command":"grep -c open notes/seats.txt"}},
    \\ {"id":"seats","kind":"tool","resolved":true,"output":"12 seats left: rows C to F.",
    \\  "call":{"kind":"unknown","name":"mcp__seatmap__list_seats"},
    \\  "mcpApp":{"serverName":"seatmap","resourceUri":"ui://seatmap/board.html","toolName":"list_seats","title":"Seat map"}},
    \\ {"id":"check","kind":"tool","resolved":true,"output":"ok","call":{"kind":"exec","command":"true"}},
    \\ {"id":"say","kind":"text","text":"Twelve seats are left. Open the seat map to pick one."}]}]}
;
