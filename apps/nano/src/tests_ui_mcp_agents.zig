//! Settings › MCP servers says what each agent gets of each server
//! (docs/test-plans/mcp-agents.md, A9): a "Used by …" line under each
//! row, the "Not given to …" lines in its drawer, and two lines for the
//! page (which agents propose servers, which get them), all from the
//! engine's per-row `agents` decisions. No new control. Under nanoui's
//! Tester with a fake engine; synthetic servers only.
//! `protocol/desktop/mcp-agents.json` is the shared vector.
const std = @import("std");
const json = std.json;
const ui = @import("nanoui").ui;
const set = @import("view_settings.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const testing = std.testing;

fn loadVector(ar: std.mem.Allocator) !json.Value {
    const path = try std.fs.path.join(ar, &.{ @import("parity_options").protocol_dir, "mcp-agents.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, ar, .limited(1 << 22));
    return try json.parseFromSliceLeaky(json.Value, ar, text, .{});
}

/// The vector's row for `name` (the first, without a note).
fn vectorRow(v: json.Value, name: []const u8) json.Value {
    for (v.object.get("rows").?.array.items) |r| {
        const n = r.object.get("server").?.object.get("name").?.string;
        if (std.mem.eql(u8, n, name) and r.object.get("note") == null) return r;
    }
    @panic("no such row in mcp-agents.json");
}

const shown = [_][]const u8{ "acme-wiki", "acme-board", "acme-calendar", "acme-project", "acme-off" };

/// `ListMcpServers` rows for `shown`, with the vector's `agents` unless
/// `with_agents` is false (an engine from before this slice).
fn listReply(ar: std.mem.Allocator, v: json.Value, with_agents: bool) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(ar, "{\"ListMcpServers\":[");
    for (shown, 0..) |name, i| {
        const r = vectorRow(v, name);
        const s = r.object.get("server").?.object;
        const enabled = s.get("enabled").?.bool;
        // The vector's state where it gives one (acme-calendar waits for a
        // sign-in), else an on server starts on first use.
        const state = if (s.get("state")) |st| st.string else if (enabled) "on_demand" else "off";
        if (i > 0) try out.append(ar, ',');
        try out.print(ar, "{{\"name\":\"{s}\",\"source\":\"{s}\",\"transport\":\"{s}\",\"origin\":\"{s}\",\"enabled\":{},\"state\":\"{s}\",\"auth\":\"{s}\",\"toolCount\":0,\"tools\":[]", .{
            name,
            s.get("source").?.string,
            s.get("transport").?.string,
            name,
            enabled,
            state,
            s.get("auth").?.string,
        });
        if (with_agents) {
            try out.appendSlice(ar, ",\"agents\":");
            try out.appendSlice(ar, try std.json.Stringify.valueAlloc(ar, r.object.get("agents").?, .{}));
        }
        try out.append(ar, '}');
    }
    try out.appendSlice(ar, "]}");
    return out.items;
}

/// The vector's two page lines, `{project}` filled with the page's project
/// (third visit, B1).
fn pageLines(ar: std.mem.Allocator, h: *Harness, v: json.Value) ![2][]const u8 {
    const p = @import("view_settings_mcp.zig").project(&h.a) orelse return error.NoProject;
    const page = v.object.get("page").?.array.items;
    return .{
        try std.mem.replaceOwned(u8, ar, page[0].string, "{project}", p.name),
        page[1].string,
    };
}

fn openPage(h: *Harness, scene: []const u8) !void {
    h.a.select("a", "local-project");
    // A second page in one test replaces the first one's replies.
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, scene, .{});
    h.a.engine.state = .connected;
    // Lists again, from these replies, as a page opened afresh does.
    h.a.mcp.phase = .idle;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.3);
}

/// How many text nodes draw exactly `s`.
fn countText(h: *Harness, s: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) {
            n += 1;
        },
        else => {},
    };
    return n;
}

fn sizeOf(h: *Harness, s: []const u8) ?f32 {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) return tx.style.size,
        else => {},
    };
    return null;
}

fn expectDrawnOnce(h: *Harness, s: []const u8) !void {
    const n = countText(h, s);
    if (n != 1) {
        std.debug.print("drawn {d} times (want once): \"{s}\"\n", .{ n, s });
        return error.TestUnexpectedResult;
    }
}

/// Opens a row's drawer by clicking its name.
fn openRow(h: *Harness, name: []const u8) !void {
    const r = h.t.findText(name) orelse return error.NoSuchRow;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.advance(0.3);
}

fn startsWithCount(h: *Harness, prefix: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix)) {
            n += 1;
        },
        else => {},
    };
    return n;
}

const none = std.math.maxInt(u32);

/// The first node, in drawing order, whose text is exactly `s`.
fn textNode(h: *Harness, s: []const u8) ?u32 {
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) return @intCast(i),
        else => {},
    };
    return null;
}

/// Whether node `at` is `root` or lies inside it.
fn within(h: *Harness, at: u32, root: u32) bool {
    var i = at;
    while (i != none) : (i = h.t.ctx.nodes.items[i].parent) if (i == root) return true;
    return false;
}

/// Each `shown` row's own subtree: the child, of the container every row
/// shares, that holds the row's name. Five rows, five distinct subtrees.
fn rowRoots(h: *Harness) ![shown.len]u32 {
    return rowRootsOf(shown.len, h, shown);
}

/// `rowRoots` for the rows named `rows`.
fn rowRootsOf(comptime len: usize, h: *Harness, rows: [len][]const u8) ![len]u32 {
    var names: [len]u32 = undefined;
    for (rows, &names) |name, *n| n.* = textNode(h, name) orelse return error.NoSuchRow;
    // The rows' container: the nearest ancestor of the first name that
    // holds every name.
    var list = h.t.ctx.nodes.items[names[0]].parent;
    while (list != none) : (list = h.t.ctx.nodes.items[list].parent) {
        const all = for (names) |n| {
            if (!within(h, n, list)) break false;
        } else true;
        if (all) break;
    }
    if (list == none) return error.NoCommonContainer;
    var roots: [len]u32 = undefined;
    for (names, &roots) |n, *r| {
        var at = n;
        while (h.t.ctx.nodes.items[at].parent != list) at = h.t.ctx.nodes.items[at].parent;
        r.* = at;
    }
    for (roots, 0..) |r, i| for (roots[i + 1 ..]) |o| if (r == o) return error.RowsShareASubtree;
    return roots;
}

/// Text nodes inside `root` drawing exactly `s` (or, with `prefix`,
/// starting with it).
fn countIn(h: *Harness, root: u32, s: []const u8, prefix: bool) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |tx| {
            const hit = if (prefix) std.mem.startsWith(u8, tx.str, s) else std.mem.eql(u8, tx.str, s);
            if (hit and within(h, @intCast(i), root)) n += 1;
        },
        else => {},
    };
    return n;
}

test "mcp agents ui: each row says which agents use it, and an off server says none" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    // Per row, not per page: the vector gives acme-calendar and
    // acme-project the same line ("Used by graff"), so a page-wide count
    // can't tell one row drawing it twice from each row drawing it once.
    const roots = try rowRoots(&h);
    var with_line: usize = 0;
    for (shown, roots) |name, root| {
        const want = vectorRow(v, name).object.get("usedBy").?;
        const any = countIn(&h, root, "Used by ", true);
        if (want == .string) {
            with_line += 1;
            // Its own line, once, and no other "Used by" line in the row.
            const own = countIn(&h, root, want.string, false);
            if (own != 1 or any != 1) {
                std.debug.print("{s}: \"{s}\" drawn {d} times, {d} \"Used by\" lines in the row (want 1 and 1)\n", .{ name, want.string, own, any });
                return error.TestUnexpectedResult;
            }
        } else if (any != 0) {
            // acme-off is used by nobody.
            std.debug.print("{s}: {d} \"Used by\" lines in an off row (want none)\n", .{ name, any });
            return error.TestUnexpectedResult;
        }
    }
    // Four of the five rows have a line; acme-off has none.
    try testing.expectEqual(@as(usize, 4), with_line);
    // And no "Used by" line is drawn outside a row.
    try testing.expectEqual(with_line, startsWithCount(&h, "Used by "));
}

test "mcp agents ui: a row's drawer says why each agent that doesn't get it doesn't" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    for ([_][]const u8{ "acme-board", "acme-calendar", "acme-project" }) |name| {
        const lines = vectorRow(v, name).object.get("withheld").?.array.items;
        try testing.expect(lines.len > 0);
        // Closed, the reasons wait in the drawer.
        for (lines) |l| try testing.expectEqual(@as(usize, 0), countText(&h, l.object.get("text").?.string));
        try openRow(&h, name);
        for (lines) |l| {
            const text = l.object.get("text").?.string;
            try expectDrawnOnce(&h, text);
            try testing.expectEqual(@as(?f32, 12), sizeOf(&h, text));
            // A sign-in's commands, under it (ZD-3 checks how).
            if (l.object.get("commands")) |cmds| for (cmds.array.items) |cmd| try expectDrawnOnce(&h, cmd.string);
        }
        try openRow(&h, name);
    }
}

test "mcp agents ui: the page says once which agents propose servers and which get them, in a window and in fullscreen" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    const page = try pageLines(ar, &h, v);
    for (page) |line| {
        try expectDrawnOnce(&h, line);
        const size = sizeOf(&h, line).?;
        try testing.expect(size == 11 or size == 12 or size == 13);
    }
    h.a.view.full_screen = true;
    h.t.settle(1);
    for (page) |line| try expectDrawnOnce(&h, line);
}

test "mcp agents ui: an engine that doesn't say what agents get draws no agent lines at all" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, false));
    try testing.expect(h.t.findText("acme-wiki") != null);
    try testing.expectEqual(@as(usize, 0), startsWithCount(&h, "Used by "));
    try testing.expectEqual(@as(usize, 0), startsWithCount(&h, "Not given to "));
    for (try pageLines(ar, &h, v)) |line| try testing.expectEqual(@as(usize, 0), countText(&h, line));
    // The positive half, so this isn't vacuous on a build without the lines.
    try openPage(&h, try listReply(ar, v, true));
    try testing.expect(startsWithCount(&h, "Used by ") > 0);
}

test "mcp agents ui: the agent lines add no control, and stay through leaving Settings and coming back" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    // The controls without the lines…
    try openPage(&h, try listReply(ar, v, false));
    var before: std.ArrayList([]const u8) = .empty;
    for (h.t.ctx.a11y_items.items) |item| try before.append(ar, try ar.dupe(u8, item.label));
    // …are the controls with them: no switch, no button.
    try openPage(&h, try listReply(ar, v, true));
    var after: std.ArrayList([]const u8) = .empty;
    for (h.t.ctx.a11y_items.items) |item| try after.append(ar, try ar.dupe(u8, item.label));
    try testing.expectEqual(before.items.len, after.items.len);
    for (before.items, after.items) |b, a| try testing.expectEqualStrings(b, a);
    try testing.expect(startsWithCount(&h, "Used by ") > 0);

    // Away to another section and back: the same lines.
    h.a.settings.section = .appearance;
    h.t.advance(0.3);
    h.a.settings.section = .mcp;
    h.t.advance(0.3);
    const wiki = vectorRow(v, "acme-wiki").object.get("usedBy").?.string;
    try expectDrawnOnce(&h, wiki);
}

test "mcp agents ui: an off server draws no Used by line even when its row says an agent uses it" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    // An engine whose row disagrees with itself (or a stale one): off, yet
    // used. The switch is what the person set; "Used by" would contradict it.
    try openPage(&h, "{\"ListMcpServers\":[{\"name\":\"acme-off\",\"source\":\"global\",\"transport\":\"stdio\",\"origin\":\"acme-off\",\"enabled\":false,\"state\":\"off\",\"auth\":\"none\",\"toolCount\":0,\"tools\":[],\"agents\":[{\"agent\":\"graff\",\"decision\":\"reads_itself\"},{\"agent\":\"grok\",\"decision\":\"give\"}]}]}");
    try testing.expect(h.t.findText("acme-off") != null);
    try testing.expectEqual(@as(usize, 0), startsWithCount(&h, "Used by "));
}

// ------------------------------------------------------- design revision
// docs/test-plans/mcp-agents.md, "Design revision": a reviewer's findings
// on the rendered page, each pinned here (ZD-1 to ZD-9).

/// One `ListMcpServers` row as JSON, `agents` as given (raw JSON, or null
/// for none) and `extra` fields spliced in (`,"hasApps":true`).
fn rowJson(ar: std.mem.Allocator, name: []const u8, transport: []const u8, origin: []const u8, state: []const u8, agents: ?[]const u8, extra: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ar, "{{\"name\":\"{s}\",\"source\":\"global\",\"transport\":\"{s}\",\"origin\":\"{s}\",\"enabled\":true,\"state\":\"{s}\",\"auth\":\"none\",\"toolCount\":0,\"tools\":[]{s}{s}{s}}}", .{
        name, transport, origin, state, if (agents != null) ",\"agents\":" else "", agents orelse "", extra,
    });
}

fn agentsOf(ar: std.mem.Allocator, row: json.Value) ![]const u8 {
    return std.json.Stringify.valueAlloc(ar, row.object.get("agents").?, .{});
}

/// The vector's `foreignRows` entry for `name`.
fn foreignRow(v: json.Value, name: []const u8) json.Value {
    for (v.object.get("foreignRows").?.array.items) |r| {
        if (std.mem.eql(u8, r.object.get("server").?.object.get("name").?.string, name)) return r;
    }
    @panic("no such foreign row in mcp-agents.json");
}

/// The first node keyed `key` (`ui.key`), found as nanoui derives a keyed
/// box's id from its parent's.
fn keyed(h: *Harness, key: []const u8) ?u32 {
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (node.parent == none) continue;
        var hs = std.hash.Wyhash.init(h.t.ctx.nodes.items[node.parent].id);
        hs.update(key);
        if (hs.final() == node.id) return @intCast(i);
    }
    return null;
}

/// The "All" filter pill's top: the box keyed "all" that holds "All".
fn pillsTop(h: *Harness) ?f32 {
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (node.parent == none) continue;
        var hs = std.hash.Wyhash.init(h.t.ctx.nodes.items[node.parent].id);
        hs.update("all");
        if (hs.final() != node.id) continue;
        if (countIn(h, @intCast(i), "All", false) > 0) return node.rect.y;
    }
    return null;
}

fn rectOf(h: *Harness, s: []const u8) !ui.Rect {
    return h.t.findText(s) orelse {
        std.debug.print("not drawn: \"{s}\"\n", .{s});
        return error.TextNotDrawn;
    };
}

fn dumpTexts(h: *Harness, prefix: []const u8) void {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix)) std.debug.print("  | {s}\n", .{tx.str}),
        else => {},
    };
}

// ZD-1 (S2): an enabled server the engine reports agents for, none of
// which uses it, says "Used by no agent"; a row an older engine sent with
// no `agents` still draws no line.
test "mcp agents ui: an enabled server no agent uses says Used by no agent, and an older engine's row says nothing" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const nobody = try rowJson(ar, "acme-nobody", "stdio", "acme-nobody-mcp", "on_demand", try agentsOf(ar, foreignRow(v, "acme-nobody")), "");
    const old = try rowJson(ar, "acme-old", "stdio", "acme-old-mcp", "on_demand", null, "");
    const wiki = try rowJson(ar, "acme-wiki", "stdio", "acme-wiki-mcp", "on_demand", try agentsOf(ar, vectorRow(v, "acme-wiki")), "");
    try openPage(&h, try std.fmt.allocPrint(ar, "{{\"ListMcpServers\":[{s},{s},{s}]}}", .{ nobody, old, wiki }));
    try testing.expect(h.t.findText("acme-old") != null);
    if (countText(&h, "Used by no agent") != 1) {
        std.debug.print("\"Used by no agent\" drawn {d} times (want once, for acme-nobody); Used by lines:\n", .{countText(&h, "Used by no agent")});
        dumpTexts(&h, "Used by");
        return error.TestUnexpectedResult;
    }
    // acme-nobody's and acme-wiki's lines; none for acme-old.
    try testing.expectEqual(@as(usize, 2), startsWithCount(&h, "Used by "));
}

// ZU-7 (test author's correction): the `harness` and `browse` rows, whose
// decisions are identical, each draw the vector's line naming its own
// server ("a server called harness"), in its own row: the page passes the
// row's name to the words.
test "mcp agents ui: a row withheld for a reserved name names that server in its Used by line" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const rows = [_][]const u8{ "harness", "browse", "acme-wiki" };
    const harness = try rowJson(ar, "harness", "stdio", "acme-harness-mcp", "on_demand", try agentsOf(ar, vectorRow(v, "harness")), "");
    const browse = try rowJson(ar, "browse", "http", "https://mcp.acme.test/browse", "on_demand", try agentsOf(ar, vectorRow(v, "browse")), "");
    const wiki = try rowJson(ar, "acme-wiki", "stdio", "acme-wiki-mcp", "on_demand", try agentsOf(ar, vectorRow(v, "acme-wiki")), "");
    try openPage(&h, try std.fmt.allocPrint(ar, "{{\"ListMcpServers\":[{s},{s},{s}]}}", .{ harness, browse, wiki }));
    const roots = try rowRootsOf(rows.len, &h, rows);
    for (rows, roots) |name, root| {
        const want = vectorRow(v, name).object.get("usedBy").?.string;
        const own = countIn(&h, root, want, false);
        const any = countIn(&h, root, "Used by ", true);
        if (own != 1 or any != 1) {
            std.debug.print("{s}: \"{s}\" drawn {d} times, {d} \"Used by\" lines in the row (want 1 and 1); Used by lines:\n", .{ name, want, own, any });
            dumpTexts(&h, "Used by");
            return error.TestUnexpectedResult;
        }
    }
    try testing.expectEqual(@as(usize, rows.len), startsWithCount(&h, "Used by "));
}

/// The surface node `at` is drawn on: every box's background from the
/// window's down to its parent, each over the one before.
fn surfaceUnder(h: *Harness, at: u32, base: ui.Color) ui.Color {
    var chain: std.ArrayList(u32) = .empty;
    defer chain.deinit(testing.allocator);
    var i = h.t.ctx.nodes.items[at].parent;
    while (i != none) : (i = h.t.ctx.nodes.items[i].parent) chain.append(testing.allocator, i) catch {};
    var acc = base;
    var j = chain.items.len;
    while (j > 0) {
        j -= 1;
        if (h.t.ctx.nodes.items[chain.items[j]].style.background) |bg| acc = @import("design_canvas.zig").over(bg, acc);
    }
    return acc;
}

/// Measures every text starting with one of `prefixes`, or equal to a
/// page line, against the surface it's drawn on (the Design Canvas's own
/// measure); the number below 4.5:1, each printed. `checked` counts those
/// measured.
fn lowContrast(h: *Harness, prefixes: []const []const u8, page: []const []const u8, dark: bool, checked: *usize) usize {
    const canvas = @import("design_canvas.zig");
    const base = @import("theme.zig").colors(dark).background;
    var low: usize = 0;
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |tx| {
            var ours = false;
            for (prefixes) |p| ours = ours or std.mem.startsWith(u8, tx.str, p);
            for (page) |p| ours = ours or std.mem.eql(u8, p, tx.str);
            if (!ours) continue;
            checked.* += 1;
            const m = canvas.measure(tx.str, tx.color, surfaceUnder(h, @intCast(i), base));
            if (!m.passed) {
                std.debug.print("{s}: {d}.{d:0>2}:1 (want 4.5:1): \"{s}\"\n", .{ if (dark) "Dark" else "Light", m.ratio_x100 / 100, m.ratio_x100 % 100, tx.str });
                low += 1;
            }
        },
        else => {},
    };
    return low;
}

// ZD-2 (M2): the 12 px agent lines (each row's "Used by", the drawers'
// "Not given to" lines, the page's lines) reach 4.5:1 on the surface they
// are drawn on, in Codegraff Light and Dark, measured as the Design Canvas
// measures a theme (`design_canvas.measure`).
test "mcp agents ui: the agent lines reach 4.5 to 1 on their surface in Light and Dark" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var low: usize = 0;
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.setText("surface", "opaque");
        try openPage(&h, try listReply(ar, v, true));
        const page = try pageLines(ar, &h, v);
        // Away from every row, so none is drawn hovered.
        h.t.moveTo(2, 2);
        h.t.advance(0.3);
        var rows: usize = 0;
        low += lowContrast(&h, &.{"Used by "}, &page, dark, &rows);
        // The four rows' lines (the page's lines, once drawn, too).
        try testing.expect(rows >= 4);
        // Each drawer's lines, one drawer open at a time.
        var lines: usize = 0;
        for ([_][]const u8{ "acme-board", "acme-calendar", "acme-project" }) |name| {
            try openRow(&h, name);
            h.t.moveTo(2, 2);
            h.t.advance(0.3);
            low += lowContrast(&h, &.{"Not given to "}, &.{}, dark, &lines);
            try openRow(&h, name);
        }
        try testing.expect(lines >= 3);
        // Third visit (B4): the drawer's headings, "Other agents" and
        // "Available tools", are text a person reads too.
        try openPage(&h, try boardWithTools(ar, v));
        try openRow(&h, "acme-board");
        h.t.moveTo(2, 2);
        h.t.advance(0.3);
        var headings: usize = 0;
        low += lowContrast(&h, &.{ "Other agents", "Available tools" }, &.{}, dark, &headings);
        try testing.expect(headings >= 2);
    }
    try testing.expectEqual(@as(usize, 0), low);
}

/// A page of acme-board alone, with one tool and the vector's `agents`.
fn boardWithTools(ar: std.mem.Allocator, v: json.Value) ![]const u8 {
    const board = try std.fmt.allocPrint(ar, "{{\"name\":\"acme-board\",\"source\":\"global\",\"transport\":\"http\",\"origin\":\"https://board.example.test\",\"enabled\":true,\"state\":\"ready\",\"auth\":\"bearer\",\"hasApps\":false,\"toolCount\":1,\"tools\":[{{\"name\":\"list_cards\",\"description\":\"List cards\"}}],\"agents\":{s}}}", .{try agentsOf(ar, vectorRow(v, "acme-board"))});
    return std.fmt.allocPrint(ar, "{{\"ListMcpServers\":[{s}]}}", .{board});
}

/// Whether node `at` lies inside a box with id `id`.
fn insideId(h: *Harness, at: u32, id: u64) ?u32 {
    var i = at;
    while (i != none) : (i = h.t.ctx.nodes.items[i].parent) if (h.t.ctx.nodes.items[i].id == id) return i;
    return null;
}

/// Whether anything inside `root` is drawn in `col` (a dot's fill or an
/// icon's tint): the tool rows' copied mark.
fn markedIn(h: *Harness, root: u32, col: ui.Color) bool {
    for (h.t.ctx.nodes.items, 0..) |node, i| {
        if (!within(h, @intCast(i), root)) continue;
        if (node.style.background) |bg| if (std.meta.eql(bg, col)) return true;
        switch (node.content) {
            .image => |im| if (im.tint) |t| if (std.meta.eql(t, col)) return true,
            else => {},
        }
    }
    return false;
}

// ZD-3 (M3): a sign-in's remedy says what to do in a sentence and draws
// the agent's own command on a line of its own, in the mono face; a click
// copies exactly the command, with the tool rows' copy feedback (the
// page's `copy_feedback` on the command's box, and its success mark).
test "mcp agents ui: a sign-in's command is drawn on its own line in mono and copies on click" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    try openRow(&h, "acme-calendar");
    const k = @import("view_settings_appearance.zig").withAccent(@import("theme.zig").colors(false), &h.a);
    // No command is run from inside a sentence.
    if (h.t.containsText("sign in with grok mcp login")) {
        std.debug.print("the command is still inside the sentence:\n", .{});
        dumpTexts(&h, "Not given to");
        return error.TestUnexpectedResult;
    }
    // Third visit (B5): Grok and Devin share one sentence, each command a
    // chip of its own under it.
    const sentence_text = "Not given to Grok or Devin: each keeps its own sign-in. Add acme-calendar to each, then run:";
    const sentence = try rectOf(&h, sentence_text);
    for ([_][]const u8{ "grok mcp login acme-calendar", "devin mcp login acme-calendar" }) |command| {
        const cmd_at = textNode(&h, command) orelse {
            std.debug.print("the command isn't drawn as its own text: \"{s}\"\n", .{command});
            return error.TextNotDrawn;
        };
        const cmd = h.t.ctx.nodes.items[cmd_at];
        try testing.expect(cmd.content.text.style.mono);
        // On the next line: below the sentence, not after it.
        try testing.expect(cmd.rect.y >= sentence.y + sentence.h - 0.5);
        h.t.click(cmd.rect.x + cmd.rect.w / 2, cmd.rect.y + cmd.rect.h / 2);
        h.t.frame();
        try testing.expectEqualStrings(command, h.t.clipboard.items);
        const fb = h.a.mcp.copy_feedback;
        try testing.expect(fb.active(fb.button, h.t.ctx.time));
        const box = insideId(&h, textNode(&h, command).?, fb.button) orelse {
            std.debug.print("the copy feedback isn't on the command's box\n", .{});
            return error.TestUnexpectedResult;
        };
        try testing.expect(markedIn(&h, box, k.success));
    }
    // Hermes and Antigravity have no command Harness knows: one line, none.
    try expectDrawnOnce(&h, "Not given to Hermes and Antigravity: they keep their own sign-in. Add it in their own settings and sign in there.");
}

// ZD-4 (S4): the drawer's withheld lines sit under a heading, "Other
// agents", drawn as "Available tools" is (size, weight, colour), the first
// line 8 px below it.
test "mcp agents ui: a drawer's withheld lines sit under an Other agents heading styled as Available tools" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const board = try std.fmt.allocPrint(ar, "{{\"name\":\"acme-board\",\"source\":\"global\",\"transport\":\"http\",\"origin\":\"https://board.example.test\",\"enabled\":true,\"state\":\"ready\",\"auth\":\"bearer\",\"hasApps\":false,\"toolCount\":1,\"tools\":[{{\"name\":\"list_cards\",\"description\":\"List cards\"}}],\"agents\":{s}}}", .{try agentsOf(ar, vectorRow(v, "acme-board"))});
    try openPage(&h, try std.fmt.allocPrint(ar, "{{\"ListMcpServers\":[{s}]}}", .{board}));
    try testing.expectEqual(@as(usize, 0), countText(&h, "Other agents"));
    try openRow(&h, "acme-board");
    const tools_at = textNode(&h, "Available tools") orelse return error.NoToolsHeading;
    const heading_at = textNode(&h, "Other agents") orelse {
        std.debug.print("no \"Other agents\" heading in the open drawer\n", .{});
        return error.TestUnexpectedResult;
    };
    try expectDrawnOnce(&h, "Other agents");
    const tools = h.t.ctx.nodes.items[tools_at].content.text;
    const heading = h.t.ctx.nodes.items[heading_at].content.text;
    try testing.expectEqual(tools.style.size, heading.style.size);
    try testing.expectEqual(tools.style.weight, heading.style.weight);
    try testing.expect(std.meta.eql(tools.color, heading.color));
    const hr = h.t.ctx.nodes.items[heading_at].rect;
    const line = vectorRow(v, "acme-board").object.get("withheld").?.array.items[0].object.get("text").?.string;
    const lr = try rectOf(&h, line);
    const gap = lr.y - (hr.y + hr.h);
    if (@abs(gap - 8) > 0.5) {
        std.debug.print("the first line is {d} px below Other agents (want 8)\n", .{gap});
        return error.TestUnexpectedResult;
    }
}

// ZD-5 (S5): the page explains itself in three lines of copy, the
// subtitle no longer says graff starts the servers, and nothing says "for
// now": between the header and the filters, exactly the subtitle and the
// vector's two page lines, in that order.
test "mcp agents ui: the page explains itself in three lines: the subtitle, who gets servers, who proposes them" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    // Third visit (B1): the vector's two lines, nothing else.
    const want = try pageLines(ar, &h, v);
    // The page's title (16 pt), not the sidebar's entry of the same name.
    const header = for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "MCP servers") and tx.style.size == 16) break node.rect,
        else => {},
    } else return error.NoPageTitle;
    const pills_y = pillsTop(&h) orelse return error.NoFilters;
    var got: std.ArrayList([]const u8) = .empty;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        // In the page's column (not the sidebar beside it).
        .text => |tx| if (node.rect.x >= header.x - 0.5 and node.rect.y >= header.y + header.h - 0.5 and node.rect.y + node.rect.h <= pills_y + 0.5) try got.append(ar, tx.str),
        else => {},
    };
    var same = got.items.len == want.len;
    if (same) for (got.items, want) |g, w| {
        if (!std.mem.eql(u8, g, w)) same = false;
    };
    if (!same) {
        std.debug.print("the page's explanation, top to bottom:\n", .{});
        for (got.items) |g| std.debug.print("  got:  {s}\n", .{g});
        for (want) |w| std.debug.print("  want: {s}\n", .{w});
        return error.TestUnexpectedResult;
    }
    try testing.expect(!h.t.containsText("graff starts"));
    try testing.expect(!h.t.containsText("for now"));
}

/// Whether the text at `at` is drawn whole within `right`: its box ends
/// there, and a text cut to fit ends in an ellipsis (drawn, or the
/// style's).
fn fitsBefore(h: *Harness, at: u32, full: []const u8, right: f32) bool {
    const node = h.t.ctx.nodes.items[at];
    const tx = node.content.text;
    if (node.rect.x + node.rect.w > right + 0.5) return false;
    // It's the whole text only if that fits; else it's cut with "…".
    if (std.mem.eql(u8, tx.str, full)) return tx.style.truncate == .ellipsis or tx.style.truncate == .middle or h.t.ctx.text.width(full, tx.style) <= node.rect.w + 0.5;
    return std.mem.endsWith(u8, tx.str, "…");
}

/// The first text node inside `root` starting with `prefix` (a name or
/// origin, whole or cut).
fn startingWithin(h: *Harness, root: u32, prefix: []const u8) ?u32 {
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix) and within(h, @intCast(i), root)) return @intCast(i),
        else => {},
    };
    return null;
}

// ZD-6 (S7): at the narrowest window (760 px), a long name, a long `npx`
// command and a long URL's host are cut with an ellipsis inside their
// column and never run under the row's buttons: Apps and Reconnect, Sign
// in and Reconnect, Reconnect alone. (A row never carries both Apps and
// Sign in: a server waiting for a sign-in offers no apps.)
test "mcp agents ui: a long name or origin is cut with an ellipsis before the row's buttons in the narrowest window" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const agents_json = try agentsOf(ar, vectorRow(v, "acme-wiki"));
    const long = "-acme-synthetic-field-notes-calendar-and-board-integration";
    const npx = "npx -y @acme/synthetic-field-notes-mcp-server-with-a-long-package-name --workspace /synthetic/fieldnotes";
    const url = "https://mcp.a-very-long-subdomain-for-synthetic-field-notes.example.test/v1/calendar/events";
    const host = "mcp.a-very-long-subdomain-for-synthetic-field-notes.example.test";
    const Case = struct { name: []const u8, origin: []const u8, buttons: []const []const u8 };
    const cases = [_]Case{
        .{ .name = "stdio" ++ long, .origin = npx, .buttons = &.{"Reconnect"} },
        .{ .name = "apps" ++ long, .origin = host, .buttons = &.{"Reconnect"} },
        .{ .name = "signin" ++ long, .origin = host, .buttons = &.{ "Sign in", "Reconnect" } },
    };
    const rows = [_][]const u8{
        try rowJson(ar, cases[0].name, "stdio", npx, "on_demand", agents_json, ""),
        try rowJson(ar, cases[1].name, "http", url, "ready", agents_json, ",\"hasApps\":true"),
        try rowJson(ar, cases[2].name, "http", url, "needs_login", agents_json, ""),
    };
    try openPage(&h, try std.fmt.allocPrint(ar, "{{\"ListMcpServers\":[{s},{s},{s}]}}", .{ rows[0], rows[1], rows[2] }));
    h.t.resize(760, 780);
    h.t.settle(1);
    var bad: usize = 0;
    for (cases) |case| {
        // Its first 7 characters: a long name may be cut short at 760 px.
        const prefix = case.name[0..7];
        const name_at = startingWith(&h, prefix) orelse return error.NoSuchRow;
        const row = rowBox(&h, name_at) orelse return error.NoSuchRow;
        // Where the row's first button begins: its controls, by name (third
        // visit: Reconnect may be drawn as its icon alone).
        const left = buttonsLeft(&h, row, case.buttons) orelse {
            std.debug.print("{s}: no row holds its buttons\n", .{case.name});
            return error.NoButtonsInRow;
        };
        for ([_][]const u8{ case.name, case.origin }) |full| {
            const at = startingWithin(&h, row, full[0..8]) orelse {
                std.debug.print("{s}: not drawn: {s}\n", .{ case.name, full });
                bad += 1;
                continue;
            };
            if (!fitsBefore(&h, at, full, left)) {
                const r = h.t.ctx.nodes.items[at].rect;
                const str = h.t.ctx.nodes.items[at].content.text.str;
                std.debug.print("{s}: \"{s}\" ends at {d}, the buttons begin at {d}, cut with an ellipsis: {}\n", .{ case.name, str, r.x + r.w, left, std.mem.endsWith(u8, str, "…") });
                bad += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 0), bad);
}

/// The row's box holding the text at `at`: the bordered card a server is
/// drawn in.
fn rowBox(h: *Harness, at: u32) ?u32 {
    var i = h.t.ctx.nodes.items[at].parent;
    while (i != none) : (i = h.t.ctx.nodes.items[i].parent) {
        const st = h.t.ctx.nodes.items[i].style;
        if (st.border != null and st.border_width == 1 and st.radius == 12) return i;
    }
    return null;
}

/// The left edge of the first of `row`'s controls whose accessible name
/// starts with one of `names`; none when there is none.
fn buttonsLeft(h: *Harness, row: u32, names: []const []const u8) ?f32 {
    const rr = h.t.ctx.nodes.items[row].rect;
    var left: ?f32 = null;
    for (h.t.ctx.a11y_items.items) |item| {
        const named = for (names) |n| {
            if (std.mem.startsWith(u8, item.label, n)) break true;
        } else false;
        if (!named) continue;
        const r = h.t.ctx.rects.get(item.id) orelse continue;
        if (r.y < rr.y or r.y + r.h > rr.y + rr.h) continue;
        left = @min(left orelse r.x, r.x);
    }
    return left;
}

/// The first text node starting with `prefix`.
fn startingWith(h: *Harness, prefix: []const u8) ?u32 {
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix)) return @intCast(i),
        else => {},
    };
    return null;
}

// ZD-7 (S8): the page's agent lines keep their room while the list loads,
// so the list doesn't move down when the servers arrive: the filters land
// no lower than the loading cards stood.
test "mcp agents ui: the page lines keep their room while the list loads, so the list doesn't jump down" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.select("a", "local-project");
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, try listReply(ar, v, true), .{});
    h.a.engine.state = .connected;
    // The engine's answer waits until the test delivers it.
    h.a.engine.hold = true;
    h.a.mcp.phase = .idle;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.3);
    const skeleton = keyed(&h, "mcp-skel-0") orelse return error.NoLoadingCards;
    const loading_y = h.t.ctx.nodes.items[skeleton].rect.y;
    const held = try h.a.engine.held.toOwnedSlice(h.a.engine.gpa);
    defer h.a.engine.gpa.free(held);
    h.a.engine.hold = false;
    for (held) |r| try h.a.engine.queued.append(h.a.engine.gpa, r);
    h.t.advance(0.3);
    try testing.expect(startsWithCount(&h, "Used by ") > 0);
    const loaded_y = pillsTop(&h) orelse return error.NoFilters;
    if (loaded_y > loading_y + 4) {
        std.debug.print("the list moved down {d} px when the servers arrived (loading cards at {d}, filters at {d})\n", .{ loaded_y - loading_y, loading_y, loaded_y });
        return error.TestUnexpectedResult;
    }
}

// ZD-8 (P1): the "Used by" line sits 4 px under the line above it (the
// spacing steps are multiples of 4).
test "mcp agents ui: the Used by line is 4 px under the line above it" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    const used_at = startingWith(&h, "Used by ") orelse return error.NoUsedBy;
    const used = h.t.ctx.nodes.items[used_at];
    // The nearest box above it, among its siblings, that draws something.
    const parent = h.t.ctx.nodes.items[used.parent];
    var above: ?ui.Rect = null;
    var i = parent.first_child;
    while (i != none and i != used_at) : (i = h.t.ctx.nodes.items[i].next) {
        const n = h.t.ctx.nodes.items[i];
        const drawn = n.child_count > 0 or n.content != .none or n.style.background != null;
        if (drawn and n.rect.h > 0) above = n.rect;
    }
    const a = above orelse return error.NothingAbove;
    const gap = used.rect.y - (a.y + a.h);
    if (@abs(gap - 4) > 0.5) {
        std.debug.print("\"Used by\" is {d} px under the line above it (want 4)\n", .{gap});
        return error.TestUnexpectedResult;
    }
}

/// Whether `prefix` and then `path` are drawn on one line with the path in
/// the mono face: one text with a mono span over the path, or the words
/// and a mono text of the path beside them.
pub fn monoPathAfter(nodes: anytype, prefix: []const u8, path: []const u8) bool {
    var words: ?ui.Rect = null;
    for (nodes) |node| switch (node.content) {
        .text => |tx| {
            if (std.mem.startsWith(u8, tx.str, prefix) and std.mem.startsWith(u8, tx.str[prefix.len..], path)) {
                for (tx.spans) |sp| if (sp.mono and sp.start <= prefix.len and sp.end >= prefix.len + path.len) return true;
            }
            if (std.mem.eql(u8, std.mem.trim(u8, tx.str, " "), std.mem.trim(u8, prefix, " "))) words = node.rect;
        },
        else => {},
    };
    const w = words orelse return false;
    for (nodes) |node| switch (node.content) {
        .text => |tx| if (tx.style.mono and std.mem.startsWith(u8, tx.str, path) and @abs(node.rect.y - w.y) < 2 and node.rect.x >= w.x + w.w - 0.5) return true,
        else => {},
    };
    return false;
}

// ZD-9 (P2): where a server is saved reads one way in the proposal card
// and the drawer: "Saves to <path>" on the card (ZD-10 in
// tests_ui_mcp_propose.zig), "Saved to <path>" in the drawer, the path in
// the mono face; for a user-level and a project server.
test "mcp agents ui: a drawer says Saved to with the path in the mono face" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    const p = @import("view_settings_mcp.zig").project(&h.a) orelse return error.NoProject;
    for ([_][2][]const u8{
        .{ "acme-wiki", "~/.codegraff/mcp.json" },
        .{ "acme-project", try std.fmt.allocPrint(ar, "{s}/.mcp.json", .{p.path}) },
    }) |case| {
        try openRow(&h, case[0]);
        if (!monoPathAfter(h.t.ctx.nodes.items, "Saved to ", case[1])) {
            std.debug.print("{s}'s drawer doesn't say \"Saved to\" {s} in mono; it says:\n", .{ case[0], case[1] });
            dumpTexts(&h, "Saved");
            return error.TestUnexpectedResult;
        }
        try openRow(&h, case[0]);
    }
}

// ------------------------------------------------------------ third visit
// docs/test-plans/mcp-agents.md, "Third visit": the second design review
// of the page (B1 to B9), each pinned here.

// ZD-11 (B1): what Reconnect does is said where Reconnect is, in its
// tooltip, not in the page's copy.
test "mcp agents ui: Reconnect's tooltip says it refreshes the tools the next turn sees" {
    if (!@import("view_tooltip.zig").has) return;
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    const item = for (h.t.ctx.a11y_items.items) |it| {
        if (std.mem.startsWith(u8, it.label, "Reconnect")) break it;
    } else return error.NoReconnect;
    const rect = h.t.ctx.rects.get(item.id) orelse return error.MissingControlRect;
    // The page doesn't say it (before the tooltip, which does, is drawn).
    try testing.expect(!h.t.containsText("Reconnect refreshes"));
    h.t.moveTo(rect.x + rect.w / 2, rect.y + rect.h / 2);
    h.t.advance(0.75);
    const tip = h.t.tooltipText() orelse {
        std.debug.print("Reconnect has no tooltip\n", .{});
        return error.TestUnexpectedResult;
    };
    try testing.expectEqualStrings(v.object.get("reconnectTip").?.string, tip);
}

/// A row as JSON with a source and an origin of its own.
fn sourcedRow(ar: std.mem.Allocator, name: []const u8, source: []const u8, transport: []const u8, origin: []const u8, state: []const u8, agents: []const u8) ![]const u8 {
    return std.fmt.allocPrint(ar, "{{\"name\":\"{s}\",\"source\":\"{s}\",\"transport\":\"{s}\",\"origin\":\"{s}\",\"enabled\":true,\"state\":\"{s}\",\"auth\":\"none\",\"toolCount\":0,\"tools\":[],\"hasApps\":false,\"agents\":{s}}}", .{ name, source, transport, origin, state, agents });
}

// ZD-12 (B2): at the narrowest window (760 px) every row is laid out by
// one rule: its name, its scope pill and its host (or "stdio") on its first
// line, the pill never dropped and a host never cut below 8 characters;
// before either would give, Reconnect is its icon alone (a 32 px target,
// named and tipped "Reconnect <name>").
test "mcp agents ui: in the narrowest window every row keeps its scope and at least 8 characters of its host" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const agents_json = try agentsOf(ar, vectorRow(v, "acme-wiki"));
    const Case = struct { name: []const u8, source: []const u8, badge: []const u8 };
    const cases = [_]Case{
        .{ .name = "acme-wiki", .source = "global", .badge = "stdio" },
        .{ .name = "acme-board", .source = "global", .badge = "board.example.test" },
        .{ .name = "acme-calendar", .source = "global", .badge = "calendar.example.test" },
        .{ .name = "acme-project", .source = "project", .badge = "stdio" },
    };
    const rows = [_][]const u8{
        try sourcedRow(ar, "acme-wiki", "global", "stdio", "acme-wiki-mcp", "on_demand", agents_json),
        try sourcedRow(ar, "acme-board", "global", "http", "https://board.example.test/mcp", "ready", agents_json),
        try sourcedRow(ar, "acme-calendar", "global", "http", "https://calendar.example.test/mcp", "needs_login", agents_json),
        try sourcedRow(ar, "acme-project", "project", "stdio", "acme-project-mcp", "on_demand", agents_json),
    };
    try openPage(&h, try std.fmt.allocPrint(ar, "{{\"ListMcpServers\":[{s},{s},{s},{s}]}}", .{ rows[0], rows[1], rows[2], rows[3] }));
    h.t.resize(760, 900);
    h.t.settle(1);
    var bad: usize = 0;
    for (cases) |case| {
        const name_at = startingWith(&h, case.name[0..6]) orelse return error.NoSuchRow;
        const row = rowBox(&h, name_at) orelse return error.NoSuchRow;
        const name_r = h.t.ctx.nodes.items[name_at].rect;
        const mid = name_r.y + name_r.h / 2;
        // The scope pill, on the name's line.
        if (startingWithin(&h, row, case.source)) |at| {
            const r = h.t.ctx.nodes.items[at].rect;
            if (@abs(r.y + r.h / 2 - mid) > 4) {
                std.debug.print("{s}: its scope pill isn't on the name's line\n", .{case.name});
                bad += 1;
            }
        } else {
            std.debug.print("{s}: its scope pill ({s}) was dropped\n", .{ case.name, case.source });
            bad += 1;
        }
        // The host (or "stdio"), on the name's line, 8 characters at least.
        if (startingWithin(&h, row, case.badge[0..@min(case.badge.len, 5)])) |at| {
            const node = h.t.ctx.nodes.items[at];
            const str = node.content.text.str;
            const kept = if (std.mem.endsWith(u8, str, "…")) str.len - "…".len else if (node.content.text.style.truncate == .ellipsis) visibleChars(&h, at) else str.len;
            if (@abs(node.rect.y + node.rect.h / 2 - mid) > 4) {
                std.debug.print("{s}: \"{s}\" isn't on the name's line\n", .{ case.name, str });
                bad += 1;
            } else if (kept < @min(case.badge.len, 8)) {
                std.debug.print("{s}: \"{s}\" is cut to {d} characters (want 8 at least)\n", .{ case.name, str, kept });
                bad += 1;
            }
        } else {
            std.debug.print("{s}: its host ({s}) isn't drawn\n", .{ case.name, case.badge });
            bad += 1;
        }
        // Reconnect, whole or its icon alone: a 32 px target at least.
        const recon = for (h.t.ctx.a11y_items.items) |it| {
            if (!std.mem.startsWith(u8, it.label, "Reconnect")) continue;
            const r = h.t.ctx.rects.get(it.id) orelse continue;
            if (r.y >= h.t.ctx.nodes.items[row].rect.y and r.y + r.h <= h.t.ctx.nodes.items[row].rect.y + h.t.ctx.nodes.items[row].rect.h) break it;
        } else return error.NoReconnect;
        const rr = h.t.ctx.rects.get(recon.id).?;
        if (rr.h < 32 or rr.w < 32) {
            std.debug.print("{s}: Reconnect is {d}x{d} (want 32 at least)\n", .{ case.name, rr.w, rr.h });
            bad += 1;
        }
        if (!std.mem.eql(u8, recon.label, "Reconnect")) {
            const want = try std.fmt.allocPrint(ar, "Reconnect {s}", .{case.name});
            if (!std.mem.eql(u8, recon.label, want)) {
                std.debug.print("{s}: the icon's name is \"{s}\" (want \"{s}\")\n", .{ case.name, recon.label, want });
                bad += 1;
            }
        }
    }
    try testing.expectEqual(@as(usize, 0), bad);
}

/// How many characters of the text at `at` are drawn when its style cuts
/// it to its box (an ellipsis takes one).
fn visibleChars(h: *Harness, at: u32) usize {
    const node = h.t.ctx.nodes.items[at];
    const tx = node.content.text;
    if (h.t.ctx.text.width(tx.str, tx.style) <= node.rect.w + 0.5) return tx.str.len;
    var n: usize = tx.str.len;
    while (n > 0) : (n -= 1) {
        const cut = std.fmt.allocPrint(testing.allocator, "{s}…", .{tx.str[0..n]}) catch return 0;
        defer testing.allocator.free(cut);
        if (h.t.ctx.text.width(cut, tx.style) <= node.rect.w + 0.5) return n;
    }
    return 0;
}

/// The border colour of the box around the first text `label` (a button).
fn buttonEdge(h: *Harness, label: []const u8) ?ui.Color {
    var i = h.t.ctx.nodes.items[textNode(h, label) orelse return null].parent;
    while (i != none) : (i = h.t.ctx.nodes.items[i].parent) {
        if (h.t.ctx.nodes.items[i].style.border) |b| return b;
    }
    return null;
}

fn luminance(col: ui.Color) u32 {
    return @import("design_canvas.zig").relativeLuminance10000(col);
}

/// The contrast of `a` against `b`, times 100.
fn contrast100(a: ui.Color, b: ui.Color) u32 {
    const la = luminance(a) + 500;
    const lb = luminance(b) + 500;
    return @max(la, lb) * 100 / @min(la, lb);
}

// ZD-13 (B3): an open drawer recedes from the row it opens from in both
// themes (its fill darker than the row's), and its buttons' borders stand
// out from its fill at least as much as the row's buttons' borders from
// the row's.
test "mcp agents ui: an open drawer recedes from its row in Light and Dark, and its buttons' borders stay visible" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var bad: usize = 0;
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.setText("surface", "opaque");
        try openPage(&h, try listReply(ar, v, true));
        try openRow(&h, "acme-wiki");
        h.t.moveTo(2, 2);
        h.t.advance(0.3);
        const base = @import("theme.zig").colors(dark).background;
        const row = surfaceUnder(&h, textNode(&h, "acme-wiki") orelse return error.NoSuchRow, base);
        const drawer = surfaceUnder(&h, textNode(&h, "Remove") orelse return error.NoRemove, base);
        const theme_name = if (dark) "Dark" else "Light";
        if (luminance(drawer) >= luminance(row)) {
            std.debug.print("{s}: the drawer ({d}) is no darker than its row ({d})\n", .{ theme_name, luminance(drawer), luminance(row) });
            bad += 1;
        }
        // A button's edge as drawn: Reconnect's on the row, Remove's in
        // the drawer.
        const row_edge = buttonEdge(&h, "Reconnect") orelse return error.NoReconnect;
        const drawer_edge = buttonEdge(&h, "Remove") orelse return error.NoRemove;
        const on_row = contrast100(@import("design_canvas.zig").over(row_edge, row), row);
        const on_drawer = contrast100(@import("design_canvas.zig").over(drawer_edge, drawer), drawer);
        if (on_drawer < on_row) {
            std.debug.print("{s}: a button's border is {d}/100:1 on the drawer, {d}/100:1 on the row\n", .{ theme_name, on_drawer, on_row });
            bad += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), bad);
}

// ZD-14 (B5): each sign-in command is a 32 px target whose words sit where
// a 24 px chip puts them (5 px under the sentence), and Grok's and
// Devin's chips stand 4 px apart.
test "mcp agents ui: a sign-in command is a 32 px target, its words unmoved, and two chips stand 4 px apart" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    try openRow(&h, "acme-calendar");
    const sentence = try rectOf(&h, "Not given to Grok or Devin: each keeps its own sign-in. Add acme-calendar to each, then run:");
    var chips: [2]ui.Rect = undefined;
    for ([_][]const u8{ "grok mcp login acme-calendar", "devin mcp login acme-calendar" }, 0..) |command, i| {
        const label = try std.fmt.allocPrint(ar, "Copy {s}", .{command});
        const item = for (h.t.ctx.a11y_items.items) |it| {
            if (std.mem.eql(u8, it.label, label)) break it;
        } else return error.NoCopyControl;
        const target = h.t.ctx.rects.get(item.id) orelse return error.MissingControlRect;
        try testing.expect(target.h >= 32);
        const text = h.t.ctx.nodes.items[textNode(&h, command).?].rect;
        // The chip as drawn: the box with a fill holding the command.
        var at = h.t.ctx.nodes.items[textNode(&h, command).?].parent;
        while (h.t.ctx.nodes.items[at].style.background == null) at = h.t.ctx.nodes.items[at].parent;
        chips[i] = h.t.ctx.nodes.items[at].rect;
        if (i == 0 and @abs(text.y - (sentence.y + sentence.h) - 5) > 0.5) {
            std.debug.print("the command's words are {d} px under the sentence (want 5)\n", .{text.y - (sentence.y + sentence.h)});
            return error.TestUnexpectedResult;
        }
        try testing.expectEqual(@as(f32, 24), chips[i].h);
    }
    const gap = if (@abs(chips[0].y - chips[1].y) < 0.5) chips[1].x - (chips[0].x + chips[0].w) else chips[1].y - (chips[0].y + chips[0].h);
    if (@abs(gap - 4) > 0.5) {
        std.debug.print("the two chips are {d} px apart (want 4)\n", .{gap});
        return error.TestUnexpectedResult;
    }
}

// ZD-15 (B6): from an engine that doesn't say what agents get, the list
// doesn't move between loading and loaded either.
test "mcp agents ui: an older engine's list doesn't move when it arrives" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.select("a", "local-project");
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, try listReply(ar, v, false), .{});
    h.a.engine.state = .connected;
    h.a.engine.hold = true;
    h.a.mcp.phase = .idle;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.3);
    const skeleton = keyed(&h, "mcp-skel-0") orelse return error.NoLoadingCards;
    const loading_y = h.t.ctx.nodes.items[skeleton].rect.y;
    const held = try h.a.engine.held.toOwnedSlice(h.a.engine.gpa);
    defer h.a.engine.gpa.free(held);
    h.a.engine.hold = false;
    for (held) |r| try h.a.engine.queued.append(h.a.engine.gpa, r);
    h.t.advance(0.3);
    try testing.expect(h.t.findText("acme-wiki") != null);
    const loaded_y = pillsTop(&h) orelse return error.NoFilters;
    if (@abs(loaded_y - loading_y) > 4) {
        std.debug.print("the list moved {d} px when an older engine's servers arrived (loading cards at {d}, filters at {d})\n", .{ loaded_y - loading_y, loading_y, loaded_y });
        return error.TestUnexpectedResult;
    }
}

// ZD-16 (B7): the tools count beside the filters counts the rows shown.
test "mcp agents ui: the tools count counts the rows the filter shows" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"acme-wiki","source":"global","transport":"stdio","origin":"acme-wiki-mcp","enabled":true,"state":"ready","auth":"none","toolCount":3,"tools":[]},
        \\ {"name":"acme-off","source":"global","transport":"stdio","origin":"acme-off-mcp","enabled":false,"state":"off","auth":"none","toolCount":1,"tools":[]}]}
    );
    try testing.expect(h.t.hasText("4 tools"));
    try h.t.clickText("Off");
    h.t.advance(0.3);
    if (!h.t.hasText("1 tool") or h.t.hasText("4 tools")) {
        std.debug.print("with Off on, the count says:\n", .{});
        dumpTexts(&h, "");
        return error.TestUnexpectedResult;
    }
}
