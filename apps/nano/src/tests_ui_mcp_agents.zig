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
        if (i > 0) try out.append(ar, ',');
        try out.print(ar, "{{\"name\":\"{s}\",\"source\":\"{s}\",\"transport\":\"{s}\",\"origin\":\"{s}\",\"enabled\":{},\"state\":\"{s}\",\"auth\":\"{s}\",\"toolCount\":0,\"tools\":[]", .{
            name,
            s.get("source").?.string,
            s.get("transport").?.string,
            name,
            s.get("enabled").?.bool,
            if (s.get("enabled").?.bool) "on_demand" else "off",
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
    var names: [shown.len]u32 = undefined;
    for (shown, &names) |name, *n| n.* = textNode(h, name) orelse return error.NoSuchRow;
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
    var roots: [shown.len]u32 = undefined;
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
        for (lines) |l| try testing.expectEqual(@as(usize, 0), countText(&h, l.string));
        try openRow(&h, name);
        for (lines) |l| {
            try expectDrawnOnce(&h, l.string);
            try testing.expectEqual(@as(?f32, 12), sizeOf(&h, l.string));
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
    const page = v.object.get("page").?.array.items;
    for (page) |line| {
        try expectDrawnOnce(&h, line.string);
        const size = sizeOf(&h, line.string).?;
        try testing.expect(size == 11 or size == 12 or size == 13);
    }
    h.a.view.full_screen = true;
    h.t.settle(1);
    for (page) |line| try expectDrawnOnce(&h, line.string);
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
    for (v.object.get("page").?.array.items) |line| try testing.expectEqual(@as(usize, 0), countText(&h, line.string));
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
