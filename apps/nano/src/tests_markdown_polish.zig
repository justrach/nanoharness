//! A reply's Markdown, drawn in Codegraff Light and Dark from synthetic
//! text: inline code takes the accent wash in Light and body text on the
//! raised surface in Dark; list markers take the accent, a task box is
//! empty until it is done, a code block under an item starts on the item's
//! text edge, a nested item indented as CommonMark nests it is one level in,
//! and the compact "Worked for" line sits quieter than the reply it opens.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const md = @import("markdown.zig");
const view_markdown = @import("view_markdown.zig");
const testing = std.testing;
/// A drawn box, as the Tester keeps it.
const Node = @typeInfo(@FieldType(@FieldType(ui.Context, "nodes"), "items")).pointer.child;

const Fixture = struct {
    colors: theme.Colors,
    src: []const u8,
    feedback: kit.CopyFeedback = .{},

    fn view(f: *@This(), c: *ui.Context) void {
        const root = ui.div(c).column().sizeFull().bg(f.colors.background).p(12);
        defer root.end();
        view_markdown.markdown(c, f.colors, f.src, &f.feedback);
    }
};

fn render(t: *ui.Tester, f: *Fixture) !void {
    theme.registerFonts();
    try t.init(testing.allocator, .init(f, Fixture.view), .{ .width = 520, .height = 700, .dark = f.colors.dark });
    t.settle(3);
}

fn textNode(t: *ui.Tester, needle: []const u8) !Node {
    for (t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, needle) != null) return node,
        else => {},
    };
    return error.MissingText;
}

/// The nodes drawn in an item's marker column: left of its text, on its
/// first line.
fn markerNodes(t: *ui.Tester, item: ui.Rect, out: []Node) []Node {
    var n: usize = 0;
    for (t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.w <= 0 or r.h <= 0 or r.w > 24) continue;
        if (r.x + r.w > item.x or r.x < item.x - 32) continue;
        if (r.y + r.h <= item.y or r.y >= item.y + 22.5) continue;
        if (n < out.len) {
            out[n] = node;
            n += 1;
        }
    }
    return out[0..n];
}

test "transcript markdown: inline code takes the accent on the accent wash, in Codegraff Light and Dark" {
    for ([_]bool{ false, true }) |dark| {
        var f: Fixture = .{ .colors = theme.builtin(dark), .src =
            \\The `fold_rows` pass runs once per import.
            \\
            \\- **Index** keeps the `token_table` warm
        };
        var t: ui.Tester = undefined;
        try render(&t, &f);
        defer t.deinit();
        const k = f.colors;
        for ([_][]const u8{ "fold_rows", "token_table" }) |needle| {
            const node = try textNode(&t, needle);
            const tx = node.content.text;
            const at = std.mem.indexOf(u8, tx.str, needle).?;
            const span = for (tx.spans) |s| {
                if (s.mono and s.start <= at and s.end >= at + needle.len) break s;
            } else return error.MissingCodeSpan;
            const ink = span.color orelse tx.color;
            const tint = span.background orelse return error.MissingTint;
            if (k.inline_on_raised) {
                try testing.expect(std.meta.eql(ink, k.text));
                try testing.expect(std.meta.eql(tint, k.raised));
            } else {
                try testing.expect(std.meta.eql(ink, k.accent));
                try testing.expect(std.meta.eql(tint, k.accent_wash));
            }
        }
    }
}

test "transcript markdown: list bullets and numbers take the accent" {
    for ([_]bool{ false, true }) |dark| {
        var f: Fixture = .{ .colors = theme.builtin(dark), .src =
            \\- **Importer** reads every fixture
            \\
            \\1. Run the importer
            \\2. Compare the totals
        };
        var t: ui.Tester = undefined;
        try render(&t, &f);
        defer t.deinit();
        const k = f.colors;
        var dots: usize = 0;
        for (t.ctx.nodes.items) |node| {
            if (node.style.radius == view_markdown.list_dot / 2 and node.rect.w == view_markdown.list_dot) {
                dots += 1;
                try testing.expect(std.meta.eql(node.style.background.?, k.accent));
            }
        }
        try testing.expectEqual(@as(usize, 1), dots);
        for ([_][]const u8{ "1.", "2." }) |number| {
            const node = for (t.ctx.nodes.items) |n| switch (n.content) {
                .text => |tx| if (std.mem.eql(u8, tx.str, number)) break n,
                else => {},
            } else return error.MissingNumber;
            try testing.expect(std.meta.eql(node.content.text.color, k.accent));
        }
    }
}

test "transcript markdown: an unchecked task shows an empty box and a checked one the check" {
    for ([_]bool{ false, true }) |dark| {
        var f: Fixture = .{ .colors = theme.builtin(dark), .src =
            \\- [ ] Drop the legacy loader
            \\- [x] Batch the fixture reads
        };
        var t: ui.Tester = undefined;
        try render(&t, &f);
        defer t.deinit();
        const k = f.colors;
        var buf: [16]Node = undefined;

        const open = (try textNode(&t, "Drop the legacy")).rect;
        var box = false;
        for (markerNodes(&t, open, &buf)) |node| {
            // No glyph at all: not a check, however faint.
            try testing.expect(node.content != .image);
            if (node.style.border) |edge| {
                box = true;
                try testing.expect(node.style.background == null);
                try testing.expect(std.meta.eql(edge, k.muted));
                try testing.expect(node.rect.w >= 10 and node.rect.w <= 14);
                try testing.expectEqual(node.rect.w, node.rect.h);
            }
        }
        try testing.expect(box);

        const done = (try textNode(&t, "Batch the fixture")).rect;
        var check = false;
        for (markerNodes(&t, done, &buf)) |node| {
            if (node.content == .image) {
                check = true;
                try testing.expect(std.meta.eql(node.content.image.tint.?, k.success));
            }
        }
        try testing.expect(check);
    }
}

test "transcript markdown: a code block under a list item starts on the item's text edge" {
    var f: Fixture = .{ .colors = theme.builtin(false), .src =
        \\Steps:
        \\
        \\1. Build the sample:
        \\   ```sh
        \\   zig build sample
        \\   ```
        \\2. Run it against the fixtures.
        \\
        \\```sh
        \\zig build test
        \\```
    };
    var t: ui.Tester = undefined;
    try render(&t, &f);
    defer t.deinit();
    const lead = (try textNode(&t, "Steps:")).rect;
    const first = (try textNode(&t, "Build the sample")).rect;
    const second = (try textNode(&t, "Run it against")).rect;
    try testing.expectEqual(first.x, second.x);
    var panels: [2]ui.Rect = undefined;
    var n: usize = 0;
    for (t.ctx.nodes.items) |node| {
        if (node.style.radius == 10 and node.style.background != null and std.meta.eql(node.style.background.?, f.colors.code_bg)) {
            if (n < panels.len) panels[n] = node.rect;
            n += 1;
        }
    }
    try testing.expectEqual(@as(usize, 2), n);
    // The item's code hangs on its text; the reply's own code on the
    // paragraph's edge.
    try testing.expectEqual(first.x, panels[0].x);
    try testing.expectEqual(lead.x, panels[1].x);
    // Both end on the column's edge.
    try testing.expectApproxEqAbs(panels[1].x + panels[1].w, panels[0].x + panels[0].w, 0.5);
}

test "transcript markdown: a nested item is one level deeper however it is indented, as CommonMark nests it" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const pal: md.Palette = .{ .code = .hex(0x000000), .code_bg = .hex(0x111111), .link = .hex(0x0000ff) };
    const Case = struct { src: []const u8, depths: []const u8 };
    const cases = [_]Case{
        // Two spaces, four spaces and a tab under "- ": one level in.
        .{ .src = "- parent\n  - child", .depths = &.{ 0, 1 } },
        .{ .src = "- parent\n    - child", .depths = &.{ 0, 1 } },
        .{ .src = "- parent\n\t- child", .depths = &.{ 0, 1 } },
        // Under "1. " the content starts three columns in.
        .{ .src = "1. parent\n   - child", .depths = &.{ 0, 1 } },
        .{ .src = "1. parent\n    - child", .depths = &.{ 0, 1 } },
        // Four spaces a level: three levels, then back out.
        .{ .src = "- a\n    - b\n        - c\n    - d\n- e", .depths = &.{ 0, 1, 2, 1, 0 } },
        // Siblings stay siblings.
        .{ .src = "- a\n    - b\n    - c", .depths = &.{ 0, 1, 1 } },
        // One space isn't past the parent's content column: a sibling.
        .{ .src = "- a\n - b", .depths = &.{ 0, 0 } },
    };
    for (cases) |case| {
        const blocks = md.parse(arena.allocator(), case.src, pal);
        try testing.expectEqual(case.depths.len, blocks.len);
        for (blocks, case.depths) |b, depth| try testing.expectEqual(depth, b.item.depth);
    }
}

test "transcript markdown: the compact Worked-for line is quieter than the reply under it" {
    const App = @import("app.zig").App;
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.dark = true;
    a.settings.set(.transcript_compact_mode, true);
    a.openChat("synthetic-worked-for", null);
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 900, .dark = true });
    defer t.deinit();
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[
        \\ {"id":"u","role":"user","parts":[{"id":"p","kind":"text","text":"Tidy the synthetic fixtures"}]},
        \\ {"id":"a","role":"assistant","status":"complete","durationMs":125400,"parts":[
        \\  {"id":"n","kind":"text","text":"Looking at the synthetic fixtures first."},
        \\  {"id":"x","kind":"tool","resolved":true,"call":{"kind":"exec","command":"zig build test"}},
        \\  {"id":"t","kind":"text","text":"The synthetic fixtures are tidy now."}]}]}
    , .{});
    defer parsed.deinit();
    try a.transcript.apply(parsed.value);
    t.settle(2);
    const k = theme.colors(true);
    const label = try textNode(&t, "Worked for 2m 5s");
    const reply = try textNode(&t, "tidy now");
    // Smaller than the reply's words, in the muted colour.
    try testing.expect(label.content.text.style.size < reply.content.text.style.size);
    try testing.expect(label.content.text.style.size <= kit.type_body);
    try testing.expect(std.meta.eql(label.content.text.color, k.muted));
    // One hairline at the separator colour between the line and the reply.
    var rules: usize = 0;
    for (t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.h == 1 and r.y > label.rect.y and r.y < reply.rect.y and node.style.background != null) {
            rules += 1;
            try testing.expect(std.meta.eql(node.style.background.?, k.border));
        }
    }
    try testing.expectEqual(@as(usize, 1), rules);
    // The line still opens the work it folds.
    try t.clickText("Worked for 2m 5s");
    t.settle(2);
    try testing.expect(t.containsText("Looking at the synthetic fixtures first."));
}

fn spanColor(node: Node, needle: []const u8) !ui.Color {
    const tx = node.content.text;
    const at = std.mem.indexOf(u8, tx.str, needle) orelse return error.NoNeedle;
    const lo: u32 = @intCast(at);
    const hi: u32 = @intCast(at + needle.len);
    for (tx.spans) |s| {
        if (s.start <= lo and s.end >= hi) return s.color orelse tx.color;
    }
    return tx.color;
}

fn hasWash(t: *ui.Tester, needle: []const u8, want: ui.Color) bool {
    const text = textNode(t, needle) catch return false;
    const tr = text.rect;
    for (t.ctx.nodes.items) |node| {
        const bg = node.style.background orelse continue;
        if (!std.meta.eql(bg, want)) continue;
        const r = node.rect;
        if (r.x <= tr.x + 1 and r.y <= tr.y + 1 and r.x + r.w + 1 >= tr.x + tr.w and r.y + r.h + 1 >= tr.y + tr.h) return true;
    }
    return false;
}

test "transcript markdown: a zig fence paints distinct tokens and a diff fence washes added and removed lines" {
    const themes = @import("themes.zig");
    const src =
        \\```zig
        \\fn next(it: *Iter) ?Row {
        \\    const n: u32 = 64;
        \\    return Row.parse(line, "once") catch null; // Il1 O0 {}[]
        \\}
        \\```
        \\
        \\```diff
        \\@@ -1,4 +1,4 @@
        \\ fn load(text: []const u8) ![]Row {
        \\-    const rows = try parseTwice(text);
        \\+    const rows = try parseOnce(text);
        \\```
    ;
    try testing.expect(view_markdown.diffLineWash(theme.builtin(true), "+++ a/file") == null);
    try testing.expect(view_markdown.diffLineWash(theme.builtin(true), "--- a/file") == null);
    try testing.expect(view_markdown.diffLineWash(theme.builtin(true), "+added") != null);
    try testing.expect(view_markdown.diffLineWash(theme.builtin(true), "-removed") != null);
    for ([_][]const u8{ "codegraff-light", "codegraff-dark", "graff-moon" }) |id| {
        const v = themes.find(id) orelse return error.Missing;
        var f: Fixture = .{ .colors = v.colors, .src = src };
        var t: ui.Tester = undefined;
        try render(&t, &f);
        defer t.deinit();
        const k = f.colors;
        const pal = k.syntax;
        const zig_fn = try textNode(&t, "fn next");
        try testing.expect(std.meta.eql(try spanColor(zig_fn, "fn"), pal.keyword));
        try testing.expect(std.meta.eql(try spanColor(zig_fn, "next"), pal.function));
        try testing.expect(std.meta.eql(try spanColor(zig_fn, "Iter"), pal.type));
        try testing.expect(std.meta.eql(try spanColor(zig_fn, "Row"), pal.type));
        const zig_num = try textNode(&t, "u32 = 64");
        try testing.expect(std.meta.eql(try spanColor(zig_num, "u32"), pal.type));
        try testing.expect(std.meta.eql(try spanColor(zig_num, "64"), pal.number));
        const zig_str = try textNode(&t, "\"once\"");
        try testing.expect(std.meta.eql(try spanColor(zig_str, "\"once\""), pal.string));
        try testing.expect(std.meta.eql(try spanColor(zig_str, "// Il1"), pal.comment));
        const add = k.diff_add.alpha(if (k.dark) 0.18 else 0.12);
        const del = k.diff_del.alpha(if (k.dark) 0.18 else 0.12);
        try testing.expect(hasWash(&t, "+    const rows = try parseOnce", add));
        try testing.expect(hasWash(&t, "-    const rows = try parseTwice", del));
        try testing.expect(!hasWash(&t, "@@ -1,4 +1,4 @@", add));
        try testing.expect(!hasWash(&t, "@@ -1,4 +1,4 @@", del));
    }
}
