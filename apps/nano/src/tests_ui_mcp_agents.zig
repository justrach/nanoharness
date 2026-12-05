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

test "mcp agents ui: each row says which agents use it, and an off server says none" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const v = try loadVector(ar);
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h, try listReply(ar, v, true));
    for (shown) |name| {
        const want = vectorRow(v, name).object.get("usedBy").?;
        if (want == .string) try expectDrawnOnce(&h, want.string);
    }
    // acme-off is used by nobody: four rows say "Used by", not five.
    try testing.expectEqual(@as(usize, 4), startsWithCount(&h, "Used by "));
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
