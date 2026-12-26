//! The Artifacts pane (docs/test-plans/artifact-viewer.md): its rules, what a
//! live transcript frame does to it, and what it draws. Synthetic chats and
//! artifacts only: no engine, no WebKit, no network. Every test name starts
//! with "artifact viewer", so `-Dtest-filter="artifact viewer"` runs them all.
const std = @import("std");
const builtin = @import("builtin");
const testing = std.testing;
const nanoui = @import("nanoui");
const App = @import("app.zig").App;
const tr = @import("transcript.zig");
const viewer = @import("artifact_viewer.zig");
const fx = @import("app_artifact_viewer.zig");
const app_artifacts = @import("app_artifacts.zig");
const app_browser = @import("app_browser.zig");
const app_panels = @import("app_panels.zig");
const saved_view = @import("saved_view.zig");
const shortcuts = @import("shortcuts.zig");
const strip = @import("view_tab_strip.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;

const art1 = "art-0123456789abcdef01234567";
const art2 = "art-89abcdef0123456789abcdef";
const art3 = "art-aaaaaaaaaaaaaaaaaaaaaaaa";
const view1 = "0123456789abcdef0123456789abcdef";
const view2 = "fedcba9876543210fedcba9876543210";
const frame_old = "https://artifact.codegraff.com/" ++ art1 ++ "?t=1900000900.old";
const frame_new = "https://artifact.codegraff.com/" ++ art1 ++ "?t=1900001800.new";
const far_future: i64 = 4_000_000_000;

/// What an arriving frame carries, as the engine's doc would.
const Part = union(enum) {
    art: struct { id: []const u8, title: []const u8 = "Draft", vis: []const u8 = "private", format: []const u8 = "html" },
    page: struct { view: []const u8, html: []const u8 },
    app: struct { view: []const u8 },
    update: struct { n: u8 = 1, artifact: []const u8, resolved: bool = true, failed: bool = false },
};

fn partsJson(alloc: std.mem.Allocator, parts: []const Part) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(alloc);
    for (parts, 0..) |p, i| {
        if (i > 0) try out.append(alloc, ',');
        const text = switch (p) {
            .art => |x| try std.fmt.allocPrint(alloc, "{{\"id\":\"show-artifact:{s}\",\"kind\":\"artifact\",\"artifactId\":\"{s}\",\"title\":\"{s}\",\"format\":\"{s}\",\"visibility\":\"{s}\",\"url\":\"https://codegraff.com/a/{s}\"}}", .{ x.id, x.id, x.title, x.format, x.vis, x.id }),
            .page => |x| blk: {
                const html = try std.json.Stringify.valueAlloc(alloc, x.html, .{});
                defer alloc.free(html);
                break :blk try std.fmt.allocPrint(alloc, "{{\"id\":\"page-{s}\",\"kind\":\"tool\",\"resolved\":true,\"isError\":false,\"call\":{{\"kind\":\"unknown\",\"name\":\"render_html\",\"input\":{{\"html\":{s}}}}},\"view\":{{\"kind\":\"html\",\"id\":\"{s}\"}}}}", .{ x.view[0..8], html, x.view });
            },
            .app => |x| try std.fmt.allocPrint(alloc, "{{\"id\":\"app-{s}\",\"kind\":\"tool\",\"resolved\":true,\"isError\":false,\"call\":{{\"kind\":\"unknown\",\"name\":\"render_app\",\"input\":{{}}}},\"view\":{{\"kind\":\"mcpApp\",\"id\":\"{s}\"}}}}", .{ x.view[0..8], x.view }),
            .update => |x| try std.fmt.allocPrint(alloc, "{{\"id\":\"update-{d}\",\"kind\":\"tool\",\"resolved\":{s},\"isError\":{s},\"call\":{{\"kind\":\"mcp\",\"server\":\"codegraff\",\"tool\":\"update_artifact\",\"input\":{{\"artifactId\":\"{s}\",\"content\":\"<p>new</p>\"}}}}}}", .{ x.n, if (x.resolved) "true" else "false", if (x.failed) "true" else "false", x.artifact }),
        };
        defer alloc.free(text);
        try out.appendSlice(alloc, text);
    }
    return out.toOwnedSlice(alloc);
}

fn frameJson(alloc: std.mem.Allocator, chat_entry: []const u8, parts: []const Part, reset: bool) ![]u8 {
    const body = try partsJson(alloc, parts);
    defer alloc.free(body);
    return if (reset)
        std.fmt.allocPrint(alloc, "{{\"reset\":[{{\"id\":\"{s}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{s}]}}]}}", .{ chat_entry, body })
    else
        std.fmt.allocPrint(alloc, "{{\"upsert\":[{{\"entry\":{{\"id\":\"{s}\",\"role\":\"assistant\",\"status\":\"complete\",\"parts\":[{s}]}}}}]}}", .{ chat_entry, body });
}

/// Loads `parts` into a transcript that belongs to no app (the pure rules).
fn load(t: *tr.Transcript, parts: []const Part) !void {
    const text = try frameJson(testing.allocator, "m1", parts, true);
    defer testing.allocator.free(text);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try t.apply(parsed.value);
}

/// A transcript frame for the selected chat, then the pane's reading of it,
/// as `App.onDoc` does.
fn push(a: *App, parts: []const Part, reset: bool) !void {
    const text = try frameJson(testing.allocator, "m1", parts, reset);
    defer testing.allocator.free(text);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try a.transcript.apply(parsed.value);
    fx.onTranscriptFrame(a, reset);
}

fn applyLive(a: *App, frame: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
    defer parsed.deinit();
    try a.transcript.applyLive(parsed.value, a.now);
}

test "artifact viewer: streaming appends avoid rebuilding history and mixed updates still reach the pane" {
    var counter = std.testing.FailingAllocator.init(testing.allocator, .{});
    var a = App.init(counter.allocator(), testing.io, 1);
    defer a.deinit();
    a.openChat("a", null);
    const hosted = try partsJson(testing.allocator, &.{.{ .art = .{ .id = art1 } }});
    defer testing.allocator.free(hosted);
    const history = try std.fmt.allocPrint(testing.allocator,
        \\{{"reset":[{{"id":"m1","role":"assistant","parts":[{s}]}},{{"id":"m2","role":"assistant","status":"streaming","parts":[{{"id":"t","kind":"text"}},{{"id":"r","kind":"reasoning"}}]}}]}}
    , .{hosted});
    defer testing.allocator.free(history);
    try applyLive(&a, history);
    fx.onTranscriptFrame(&a, true);
    const st = fx.chatState(&a, "a").?;
    const initial = st.sigs.get(art1).?;

    // Count allocations inside the pane only. A full reading materializes
    // the hosted item in a scratch arena even when its signature is unchanged.
    var full: usize = 0;
    var live: usize = 0;
    for (1..17) |len| {
        var buf: [256]u8 = undefined;
        try applyLive(&a, try std.fmt.bufPrint(&buf,
            \\{{"upsert":[],"remove":[],"append":[{{"entry":"m2","part":"t","text":"x","len":{d}}},{{"entry":"m2","part":"r","text":"y","len":{d}}}],"count":2,"contextUsage":{{"tokens":{d},"window":2000}}}}
        , .{ len, len, len }));
        const before = counter.allocations;
        fx.onTranscriptFrame(&a, false);
        live += counter.allocations - before;
        const baseline = counter.allocations;
        fx.onTranscriptFrame(&a, true);
        full += counter.allocations - baseline;
    }
    try testing.expectEqual(@as(?u64, 16), a.transcript.tokens);
    try testing.expectEqual(initial, st.sigs.get(art1).?);
    std.debug.print("\nArtifact viewer allocations for 16 frames: full={d}, append={d}\n", .{ full, live });
    try testing.expect(full >= 16);
    try testing.expect(live * 5 < full);

    // Replacing an artifact alongside a text append still changes its
    // signature, even if that frame reached a split pane before promotion.
    const revised = try partsJson(testing.allocator, &.{.{ .art = .{ .id = art1, .title = "Revised" } }});
    defer testing.allocator.free(revised);
    const mixed = try std.fmt.allocPrint(testing.allocator,
        \\{{"upsert":[{{"entry":{{"id":"m1","role":"assistant","parts":[{s}]}}}}],"append":[{{"entry":"m2","part":"t","text":"!","len":17}}],"count":2}}
    , .{revised});
    defer testing.allocator.free(mixed);
    try applyLive(&a, mixed);
    try applyLive(&a,
        \\{"append":[{"entry":"m2","part":"t","text":"!","len":18}],"count":2}
    );
    fx.onTranscriptFrame(&a, false);
    try testing.expect(initial != st.sigs.get(art1).?);
    try applyLive(&a, history);
    fx.onTranscriptFrame(&a, true);
    try testing.expectEqual(initial, st.sigs.get(art1).?);
}

fn open(h: *Harness) !void {
    h.a.panels.host_open = false;
    fx.showLatest(&h.a);
    h.t.settle(1);
}

fn artTab(h: *Harness, chat: []const u8) ?*app_panels.Tab {
    const ix = fx.tabIndex(&h.a, chat) orelse return null;
    return &h.a.panels.tabs.items[ix];
}

fn notice(a: *const App) []const u8 {
    return a.notice[0..a.notice_len];
}

/// The right-most text node `s` (the pane, not the chat's own card).
fn findRight(h: *Harness, s: []const u8) ?nanoui.ui.Rect {
    var best: ?nanoui.ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s) and (best == null or n.rect.x > best.?.x)) {
            best = n.rect;
        },
        .icon, .image, .texture, .hole, .canvas, .none => {},
    };
    return best;
}

fn clickRight(h: *Harness, s: []const u8) !void {
    const r = findRight(h, s) orelse return error.TextNotFound;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
}

const preview_label = if (builtin.os.tag == .macos) "Artifact preview" else "The artifact viewer is available on macOS.";

// ── items ────────────────────────────────────────────────────────────

test "artifact viewer: items are hosted artifacts and generated pages in transcript order, MCP apps left out" {
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    try load(&t, &.{
        .{ .art = .{ .id = art1, .title = "Draft v1" } },
        .{ .page = .{ .view = view1, .html = "<title>Retry flow</title><p>x</p>" } },
        .{ .app = .{ .view = view2 } },
        .{ .art = .{ .id = art2, .title = "Chart", .format = "svg", .vis = "public" } },
    });
    var cache: viewer.TitleCache = .{};
    defer cache.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const items = try viewer.collect(arena.allocator(), testing.allocator, &cache, t.entries.items, false);
    try testing.expectEqual(@as(usize, 3), items.len);
    try testing.expectEqual(viewer.Kind.hosted, items[0].kind);
    try testing.expectEqualStrings(art1, items[0].key);
    try testing.expectEqualStrings("Draft v1", items[0].title);
    try testing.expectEqualStrings("HTML", items[0].format_label);
    try testing.expectEqualStrings("private", items[0].visibility);
    try testing.expectEqual(viewer.Kind.page, items[1].kind);
    try testing.expectEqualStrings(view1, items[1].key);
    try testing.expectEqualStrings("Retry flow", items[1].title);
    try testing.expectEqualStrings("Page", items[1].format_label);
    try testing.expectEqual(viewer.Kind.hosted, items[2].kind);
    try testing.expectEqualStrings("SVG", items[2].format_label);
    try testing.expectEqualStrings("public", items[2].visibility);
}

test "artifact viewer: a repeated artifact keeps its first place and its latest metadata" {
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    try load(&t, &.{
        .{ .art = .{ .id = art1, .title = "Draft v1" } },
        .{ .art = .{ .id = art2, .title = "Chart" } },
        .{ .art = .{ .id = art1, .title = "Draft v2", .vis = "public" } },
    });
    var cache: viewer.TitleCache = .{};
    defer cache.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const items = try viewer.collect(arena.allocator(), testing.allocator, &cache, t.entries.items, false);
    try testing.expectEqual(@as(usize, 2), items.len);
    try testing.expectEqualStrings(art1, items[0].key);
    try testing.expectEqualStrings("Draft v2", items[0].title);
    try testing.expectEqualStrings("public", items[0].visibility);
    try testing.expectEqualStrings(art2, items[1].key);
}

test "artifact viewer: an artifact part with a bad id is no item" {
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    try load(&t, &.{
        .{ .art = .{ .id = "art-NOTHEX0123456789abcdef01", .title = "Bad" } },
        .{ .art = .{ .id = art1, .title = "Good" } },
    });
    var cache: viewer.TitleCache = .{};
    defer cache.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const items = try viewer.collect(arena.allocator(), testing.allocator, &cache, t.entries.items, false);
    try testing.expectEqual(@as(usize, 1), items.len);
    try testing.expectEqualStrings("Good", items[0].title);
}

test "artifact viewer: a page with no title is named by its place among the pages" {
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    try load(&t, &.{
        .{ .page = .{ .view = view1, .html = "<p>no title here</p>" } },
        .{ .art = .{ .id = art1, .title = "Draft v1" } },
        .{ .page = .{ .view = view2, .html = "<h1>Second page</h1>" } },
    });
    var cache: viewer.TitleCache = .{};
    defer cache.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const items = try viewer.collect(arena.allocator(), testing.allocator, &cache, t.entries.items, false);
    try testing.expectEqual(@as(usize, 3), items.len);
    try testing.expectEqualStrings("Generated page 1", items[0].title);
    try testing.expectEqualStrings("Second page", items[2].title);
    var buf: [32]u8 = undefined;
    try testing.expectEqualStrings("Generated page 3", viewer.fallbackTitle(&buf, 3));
}

test "artifact viewer: a finished update call changes the item's signature, an unfinished or failed one does not" {
    var cache: viewer.TitleCache = .{};
    defer cache.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const base: Part = .{ .art = .{ .id = art1, .title = "Draft v1" } };
    const cases = [_]struct { parts: []const Part, same: bool }{
        .{ .parts = &.{base}, .same = true },
        .{ .parts = &.{ base, .{ .update = .{ .artifact = art1, .resolved = false } } }, .same = true },
        .{ .parts = &.{ base, .{ .update = .{ .artifact = art1, .failed = true } } }, .same = true },
        .{ .parts = &.{ base, .{ .update = .{ .artifact = art2 } } }, .same = true },
        .{ .parts = &.{ base, .{ .update = .{ .artifact = art1 } } }, .same = false },
        .{ .parts = &.{ base, .{ .update = .{ .artifact = art1 } }, .{ .update = .{ .n = 2, .artifact = art1 } } }, .same = false },
    };
    var plain: u64 = 0;
    var once: u64 = 0;
    for (cases, 0..) |case, i| {
        var t: tr.Transcript = .{ .gpa = testing.allocator };
        defer t.deinit();
        try load(&t, case.parts);
        const items = try viewer.collect(arena.allocator(), testing.allocator, &cache, t.entries.items, true);
        try testing.expectEqual(@as(usize, 1), items.len);
        if (i == 0) plain = items[0].sig;
        if (i == 4) once = items[0].sig;
        try testing.expectEqual(case.same, items[0].sig == plain);
        if (i == 5) try testing.expect(items[0].sig != once);
        // The composer's reading leaves updates out.
        const bare = try viewer.collect(arena.allocator(), testing.allocator, &cache, t.entries.items, false);
        try testing.expectEqual(plain == 0, false);
        try testing.expectEqual(bare[0].sig == viewer.hostedSig("Draft v1", "html", "private", "https://codegraff.com/a/" ++ art1, 0), true);
    }
}

test "artifact viewer: only a finished MCP update_artifact call names an artifact it updated" {
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    try load(&t, &.{
        .{ .update = .{ .n = 1, .artifact = art1 } },
        .{ .update = .{ .n = 2, .artifact = art2, .resolved = false } },
        .{ .update = .{ .n = 3, .artifact = art3, .failed = true } },
        .{ .art = .{ .id = art1 } },
    });
    const parts = t.entries.items[0].parts.items;
    try testing.expectEqualStrings(art1, viewer.updateTarget(&parts[0]) orelse return error.NoTarget);
    try testing.expect(viewer.updateTarget(&parts[1]) == null);
    try testing.expect(viewer.updateTarget(&parts[2]) == null);
    try testing.expect(viewer.updateTarget(&parts[3]) == null);
}

// ── page titles ──────────────────────────────────────────────────────

fn callFor(alloc: std.mem.Allocator, html: []const u8) ![]u8 {
    const escaped = try std.json.Stringify.valueAlloc(alloc, html, .{});
    defer alloc.free(escaped);
    return std.fmt.allocPrint(alloc, "{{\n  \"kind\": \"unknown\",\n  \"name\": \"render_html\",\n  \"input\": {{\n    \"html\": {s}\n  }}\n}}", .{escaped});
}

fn titleOf(arena: std.mem.Allocator, html: []const u8) !?[]const u8 {
    const call = try callFor(arena, html);
    return viewer.extractTitle(arena, call);
}

test "artifact viewer: a page is titled by its title element, else its first heading" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("Retry flow", (try titleOf(a, "<html><head><title>Retry flow</title></head><body><h1>Other</h1></body></html>")).?);
    try testing.expectEqualStrings("Retry flow", (try titleOf(a, "<body><h1 class=\"hero\">  Retry <b>flow</b>\n </h1><h1>Second</h1></body>")).?);
    try testing.expectEqualStrings("Up", (try titleOf(a, "<TITLE>Up</TITLE>")).?);
    try testing.expect((try titleOf(a, "<p>nothing to name it</p>")) == null);
    try testing.expect((try titleOf(a, "")) == null);
}

test "artifact viewer: a page title is plain text on one line" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("A & B <3 'q' \"x\" A", (try titleOf(a, "<title>A &amp; B &lt;3 &#39;q&#39; &quot;x&quot; &#x41;</title>")).?);
    try testing.expectEqualStrings("A B", (try titleOf(a, "<title>\n  A\t\tB  </title>")).?);
    try testing.expectEqualStrings("ab", (try titleOf(a, "<title>a<b>b</b></title>")).?);
    try testing.expectEqualStrings("Say \"hi\"", (try titleOf(a, "<title>Say \"hi\"</title>")).?);
    // A heading stands in when the title element never closes.
    try testing.expectEqualStrings("Heading", (try titleOf(a, "<title>Oops<h1>Heading</h1>")).?);
    try testing.expect((try titleOf(a, "<title>Oops, never closed")) == null);
    // JSON escapes the call carries for non-ASCII text.
    const raw = "{\n  \"kind\": \"unknown\",\n  \"name\": \"render_html\",\n  \"input\": {\n    \"html\": \"<title>caf\\u00e9 \\u2713</title>\"\n  }\n}";
    try testing.expectEqualStrings("café ✓", (try viewer.extractTitle(a, raw)).?);
}

test "artifact viewer: a page title is cut at 200 characters, not 200 bytes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var long: std.ArrayList(u8) = .empty;
    try long.appendSlice(a, "<title>");
    for (0..250) |_| try long.appendSlice(a, "é");
    try long.appendSlice(a, "</title>");
    const title = (try titleOf(a, long.items)).?;
    try testing.expectEqual(@as(usize, 200), try std.unicode.utf8CountCodepoints(title));
    try testing.expect(std.unicode.utf8ValidateSlice(title));
}

test "artifact viewer: a page's title is read from its first 64 KiB only" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const pad = try a.alloc(u8, 70 * 1024);
    @memset(pad, 'x');
    const late = try std.mem.concat(a, u8, &.{ "<p>", pad, "</p><title>Late</title>" });
    try testing.expect((try titleOf(a, late)) == null);
    // A page of 2 MiB still names itself from its head.
    const big = try a.alloc(u8, 2 * 1024 * 1024);
    @memset(big, 'y');
    const early = try std.mem.concat(a, u8, &.{ "<title>Early</title><p>", big, "</p>" });
    try testing.expectEqualStrings("Early", (try titleOf(a, early)).?);
}

test "artifact viewer: a page's title is read once per view" {
    var cache: viewer.TitleCache = .{};
    defer cache.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("One", cache.get(testing.allocator, view1, try callFor(a, "<title>One</title>")).?);
    try testing.expectEqualStrings("One", cache.get(testing.allocator, view1, try callFor(a, "<title>Two</title>")).?);
    try testing.expect(cache.get(testing.allocator, view2, try callFor(a, "<p>none</p>")) == null);
    try testing.expect(cache.get(testing.allocator, view2, try callFor(a, "<title>Late</title>")) == null);
}

// ── the behaviour table and the pill ─────────────────────────────────

test "artifact viewer: a frame reads an item as new, updated, or nothing" {
    try testing.expectEqual(@as(?viewer.Event, .created), viewer.classify(null, 7, false));
    try testing.expectEqual(@as(?viewer.Event, .created), viewer.classify(null, 7, true));
    try testing.expectEqual(@as(?viewer.Event, null), viewer.classify(7, 7, true));
    try testing.expectEqual(@as(?viewer.Event, null), viewer.classify(7, 7, false));
    try testing.expectEqual(@as(?viewer.Event, .updated_shown), viewer.classify(7, 8, true));
    try testing.expectEqual(@as(?viewer.Event, .updated_other), viewer.classify(7, 8, false));
}

test "artifact viewer: the behaviour table" {
    const E = viewer.Event;
    const P = viewer.Pane;
    const A = viewer.Action;
    const rows = [_]struct { E, P, bool, A }{
        .{ .created, .closed, true, .open_and_show },
        .{ .created, .closed, false, .open_and_show },
        .{ .created, .empty, true, .open_and_show },
        .{ .created, .empty, false, .open_and_show },
        .{ .created, .viewer, true, .show },
        .{ .created, .viewer, false, .mark_unseen },
        .{ .created, .other, true, .background_unseen },
        .{ .created, .other, false, .background_unseen },
        .{ .updated_shown, .viewer, true, .refresh },
        .{ .updated_shown, .viewer, false, .refresh },
        .{ .updated_shown, .closed, true, .mark_unseen },
        .{ .updated_shown, .empty, true, .mark_unseen },
        .{ .updated_shown, .other, true, .mark_unseen },
        .{ .updated_shown, .other, false, .mark_unseen },
        .{ .updated_other, .viewer, true, .show },
        .{ .updated_other, .viewer, false, .mark_unseen },
        .{ .updated_other, .closed, true, .mark_unseen },
        .{ .updated_other, .empty, false, .mark_unseen },
        .{ .updated_other, .other, true, .mark_unseen },
    };
    for (rows) |r| try testing.expectEqual(r[3], viewer.decide(r[0], r[1], r[2]));
}

test "artifact viewer: the pill names one item and counts several" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("Draft v1", viewer.pillLabel(&buf, 1, "Draft v1"));
    try testing.expectEqualStrings("2 artifacts", viewer.pillLabel(&buf, 2, "Draft v2"));
    try testing.expectEqualStrings("12 artifacts", viewer.pillLabel(&buf, 12, "x"));
    try testing.expectEqualStrings("", viewer.pillLabel(&buf, 0, ""));
}

test "artifact viewer: the pill needs an item and a footer wide enough" {
    try testing.expect(!viewer.pillShown(0, 600));
    try testing.expect(!viewer.pillShown(1, 259));
    try testing.expect(viewer.pillShown(1, 260));
    try testing.expect(viewer.pillShown(3, 736));
}

test "artifact viewer: the caption says the format and who can see the item" {
    var buf: [96]u8 = undefined;
    const hosted: viewer.Item = .{ .kind = .hosted, .key = art1, .title = "t", .format_label = "HTML", .visibility = "private", .sig = 0 };
    try testing.expectEqualStrings("HTML · Private", viewer.caption(&buf, hosted, false));
    var svg = hosted;
    svg.format_label = "SVG";
    try testing.expectEqualStrings("SVG · Public", viewer.caption(&buf, svg, true));
    const page: viewer.Item = .{ .kind = .page, .key = view1, .title = "t", .format_label = "Page", .visibility = "", .sig = 0 };
    try testing.expectEqualStrings("Generated page · On this computer", viewer.caption(&buf, page, false));
    try testing.expectEqualStrings("HTML", viewer.formatLabel("html"));
    try testing.expectEqualStrings("SVG", viewer.formatLabel("svg"));
    try testing.expectEqualStrings("Markdown", viewer.formatLabel("markdown"));
    try testing.expectEqualStrings("Artifact", viewer.formatLabel("pdf"));
}

test "artifact viewer: the shortcut is bound, and its default avoids every fixed and reserved chord" {
    const KP = @import("ux_rules.zig").KeymapPartition;
    var found = false;
    for (shortcuts.all) |s| {
        if (std.mem.eql(u8, s.key, "showArtifacts")) {
            found = true;
            try testing.expectEqualStrings("mod-alt-a", s.default);
            try testing.expectEqualStrings("Show artifacts", s.title);
            try testing.expectEqual(shortcuts.Group.panels, s.group);
        } else {
            try testing.expect(!std.mem.eql(u8, s.default, "mod-alt-a"));
        }
    }
    try testing.expect(found);
    const chord: KP.Chord = .{ .code = 'a', .cmd = true, .alt = true };
    try testing.expect(KP.canBindShortcut(chord, 99, &KP.default_rebindable_chords));
}

// ── what a live frame does ───────────────────────────────────────────

test "artifact viewer: a reset frame records the items and opens nothing" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(!fx.anyUnseen(&h.a));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(usize, 1), fx.items(&h.a, arena.allocator()).len);
    // The same item arriving live afterwards is not new.
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, false);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
}

test "artifact viewer: the first frame for a chat only records, even when it is not a reset" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    // A transcript promoted from a split pane carries items the pane never saw arrive.
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, false);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(!fx.anyUnseen(&h.a));
    // The next new item is live news.
    try push(&h.a, &.{ .{ .art = .{ .id = art1, .title = "Draft v1" } }, .{ .art = .{ .id = art2, .title = "Draft v2" } } }, false);
    try testing.expect(fx.tabIndex(&h.a, "a") != null);
}

test "artifact viewer: a new item with the pane closed opens the pane on the Artifacts tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    try push(&h.a, &.{ .{ .art = .{ .id = art1, .title = "Draft v1" } }, .{ .art = .{ .id = art2, .title = "Draft v2" } } }, false);
    const ix = fx.tabIndex(&h.a, "a") orelse return error.NoArtifactsTab;
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(ix, h.a.panels.active);
    try testing.expectEqual(app_panels.TabKind.artifacts, h.a.panels.tabs.items[ix].kind);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try testing.expect(fx.isFollowing(&h.a));
    try testing.expect(!fx.isUnseen(&h.a, art2));
    const b = h.a.panels.tabs.items[ix].browser orelse return error.NoBrowser;
    try testing.expectEqualStrings(art2, b.artifact_id.?);
    try testing.expectEqualStrings("Draft v2", b.title.text());
    try testing.expect(b.native == null);
}

test "artifact viewer: following, a new item replaces the shown one in the same tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2, .title = "Draft v2" } } }, false);
    const first = artTab(&h, "a").?.browser.?;
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } }, .{ .art = .{ .id = art3, .title = "Draft v3" } } }, false);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    const now = artTab(&h, "a").?.browser.?;
    try testing.expect(now != first);
    try testing.expectEqualStrings(art3, now.artifact_id.?);
    try testing.expectEqualStrings(art3, fx.currentKey(&h.a).?);
    // The old view is kept alive until the frame ends, in the retired list.
    try testing.expectEqual(@as(usize, 1), h.a.panels.retired.items.len);
    try testing.expect(h.a.panels.retired.items[0].browser.? == first);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.panels.retired.items.len);
}

test "artifact viewer: pinned to an older item, a new item waits unseen and the tab stays" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, false);
    fx.showKey(&h.a, art1);
    try testing.expectEqualStrings(art1, fx.currentKey(&h.a).?);
    try testing.expect(!fx.isFollowing(&h.a));
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } }, .{ .art = .{ .id = art3 } } }, false);
    try testing.expectEqualStrings(art1, fx.currentKey(&h.a).?);
    try testing.expect(fx.isUnseen(&h.a, art3));
    try testing.expect(!fx.isUnseen(&h.a, art2));
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    // The pill's way back to the newest follows it again.
    fx.showLatest(&h.a);
    try testing.expectEqualStrings(art3, fx.currentKey(&h.a).?);
    try testing.expect(fx.isFollowing(&h.a));
    try testing.expect(!fx.isUnseen(&h.a, art3));
}

test "artifact viewer: picking the newest item resumes following, an older one pins" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, true);
    fx.showKey(&h.a, art2);
    try testing.expect(fx.isFollowing(&h.a));
    fx.showKey(&h.a, art1);
    try testing.expect(!fx.isFollowing(&h.a));
    fx.showKey(&h.a, art2);
    try testing.expect(fx.isFollowing(&h.a));
    // An unknown key opens nothing and changes nothing.
    fx.showKey(&h.a, art3);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
}

test "artifact viewer: another tab the person picked keeps the pane, the new item waits behind it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    try h.a.panels.tabs.append(h.a.panels.gpa, .{ .kind = .tool_access, .shown = h.a.panels.bumpShown() });
    h.a.panels.active = 0;
    h.a.panels.host_open = true;
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2, .title = "Draft v2" } } }, false);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.panels.active);
    try testing.expectEqual(app_panels.TabKind.tool_access, h.a.panels.tabs.items[h.a.panels.active].kind);
    try testing.expect(fx.isUnseen(&h.a, art2));
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try testing.expect(fx.tabIndex(&h.a, "a") != null);
    // Coming to it clears the mark.
    fx.showLatest(&h.a);
    try testing.expectEqual(fx.tabIndex(&h.a, "a").?, h.a.panels.active);
    try testing.expect(!fx.isUnseen(&h.a, art2));
}

test "artifact viewer: an update to the shown item loads it once, after its new frame URL" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    fx.showLatest(&h.a);
    const b = artTab(&h, "a").?.browser.?;
    app_artifacts.frameReady(&h.a, art1, frame_old, far_future);
    try testing.expectEqual(@as(u32, 1), b.loads);
    try testing.expectEqualStrings(frame_old, b.frame_url.?);
    const entry = h.a.hosted_artifacts.entry(art1).?;
    try testing.expect(entry.frame_url != null);

    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v2", .vis = "public" } }}, false);
    try testing.expectEqualStrings("Draft v2", b.title.text());
    // The stale URL is gone and nothing has loaded yet: no reload before the new URL.
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url == null);
    try testing.expectEqual(@as(u32, 1), b.loads);
    try testing.expectEqualStrings(frame_old, b.frame_url.?);

    app_artifacts.frameReady(&h.a, art1, frame_new, far_future);
    try testing.expectEqual(@as(u32, 2), b.loads);
    try testing.expectEqualStrings(frame_new, b.frame_url.?);
    try testing.expectEqual(b, artTab(&h, "a").?.browser.?);
}

test "artifact viewer: a finished update_artifact call refreshes the shown item though its metadata did not change" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const art: Part = .{ .art = .{ .id = art1, .title = "Draft v1" } };
    try push(&h.a, &.{art}, true);
    fx.showLatest(&h.a);
    const b = artTab(&h, "a").?.browser.?;
    app_artifacts.frameReady(&h.a, art1, frame_old, far_future);
    try testing.expectEqual(@as(u32, 1), b.loads);

    // Called but not finished: nothing to load yet.
    try push(&h.a, &.{ art, .{ .update = .{ .artifact = art1, .resolved = false } } }, false);
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url != null);
    // Failed: the page did not change.
    try push(&h.a, &.{ art, .{ .update = .{ .artifact = art1, .failed = true } } }, false);
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url != null);
    // Finished: load it again, once its new frame URL is minted.
    try push(&h.a, &.{ art, .{ .update = .{ .artifact = art1 } } }, false);
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url == null);
    try testing.expectEqual(@as(u32, 1), b.loads);
    app_artifacts.frameReady(&h.a, art1, frame_new, far_future);
    try testing.expectEqual(@as(u32, 2), b.loads);
}

test "artifact viewer: an update while another tab is active waits unseen and loads when the tab comes forward" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    fx.showLatest(&h.a);
    const b = artTab(&h, "a").?.browser.?;
    app_artifacts.frameReady(&h.a, art1, frame_old, far_future);
    try h.a.panels.tabs.append(h.a.panels.gpa, .{ .kind = .tool_access, .shown = h.a.panels.bumpShown() });
    h.a.panels.active = h.a.panels.tabs.items.len - 1;

    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v2" } }}, false);
    try testing.expect(fx.isUnseen(&h.a, art1));
    try testing.expectEqual(@as(u32, 1), b.loads);
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url != null);

    app_panels.showTab(&h.a, fx.tabIndex(&h.a, "a").?);
    try testing.expect(!fx.isUnseen(&h.a, art1));
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url == null);
    app_artifacts.frameReady(&h.a, art1, frame_new, far_future);
    try testing.expectEqual(@as(u32, 2), b.loads);
}

test "artifact viewer: a reset that finds the shown item changed loads it again when it is on screen" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    fx.showLatest(&h.a);
    const b = artTab(&h, "a").?.browser.?;
    app_artifacts.frameReady(&h.a, art1, frame_old, far_future);
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v2" } }}, true);
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url == null);
    try testing.expect(!fx.isUnseen(&h.a, art1));
    app_artifacts.frameReady(&h.a, art1, frame_new, far_future);
    try testing.expectEqual(@as(u32, 2), b.loads);
}

test "artifact viewer: another item's update is shown when following and waits when pinned" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{ .{ .art = .{ .id = art1, .title = "A" } }, .{ .art = .{ .id = art2, .title = "B" } } }, true);
    fx.showLatest(&h.a);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try push(&h.a, &.{ .{ .art = .{ .id = art1, .title = "A2" } }, .{ .art = .{ .id = art2, .title = "B" } } }, false);
    try testing.expectEqualStrings(art1, fx.currentKey(&h.a).?);
    try testing.expect(!fx.isUnseen(&h.a, art1));

    fx.showKey(&h.a, art1);
    try testing.expect(fx.isFollowing(&h.a) == false);
    try push(&h.a, &.{ .{ .art = .{ .id = art1, .title = "A2" } }, .{ .art = .{ .id = art2, .title = "B2" } } }, false);
    try testing.expectEqualStrings(art1, fx.currentKey(&h.a).?);
    try testing.expect(fx.isUnseen(&h.a, art2));
}

test "artifact viewer: a refused open keeps the item unseen and loses nothing" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    h.a.view.settings_open = true;
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2, .title = "Draft v2" } } }, false);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(fx.isUnseen(&h.a, art2));
    h.a.view.settings_open = false;
    fx.showLatest(&h.a);
    try testing.expectEqual(fx.tabIndex(&h.a, "a").?, h.a.panels.active);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try testing.expect(!fx.isUnseen(&h.a, art2));
}

test "artifact viewer: closing the tab is not undone by an update, a new item brings it back" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2, .title = "Draft v2" } } }, false);
    app_panels.closeTab(&h.a, fx.tabIndex(&h.a, "a").?);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);

    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2, .title = "Draft v2b" } } }, false);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(fx.isUnseen(&h.a, art2));

    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } }, .{ .art = .{ .id = art3, .title = "Draft v3" } } }, false);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(fx.tabIndex(&h.a, "a").?, h.a.panels.active);
    try testing.expectEqualStrings(art3, fx.currentKey(&h.a).?);
    try testing.expect(fx.isFollowing(&h.a));
}

test "artifact viewer: a generated page shows in the Artifacts tab, an MCP app's result stays a browser tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{
        .{ .art = .{ .id = art1, .title = "Draft v1" } },
        .{ .page = .{ .view = view1, .html = "<title>Retry flow</title>" } },
        .{ .app = .{ .view = view2 } },
    }, true);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(usize, 2), fx.items(&h.a, arena.allocator()).len);

    app_browser.openSaved(&h.a, "a", saved_view.View.init(.html, view1).?);
    const tab = artTab(&h, "a") orelse return error.NoArtifactsTab;
    const b = tab.browser.?;
    try testing.expect(b.saved_view != null);
    try testing.expect(b.artifact_id == null);
    try testing.expectEqualStrings("graff-view://html/" ++ view1, b.url);
    try testing.expectEqualStrings("Retry flow", b.title.text());
    try testing.expectEqualStrings(view1, fx.currentKey(&h.a).?);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);

    // An MCP app's saved result keeps its own browser tab.
    app_browser.openSaved(&h.a, "a", saved_view.View.init(.mcpApp, view2).?);
    try testing.expect(h.a.panels.pending_browser != null);
    try testing.expectEqualStrings(view1, fx.currentKey(&h.a).?);
}

test "artifact viewer: switching between a hosted item and a page retires the old view each time" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{
        .{ .art = .{ .id = art1, .title = "Draft v1" } },
        .{ .page = .{ .view = view1, .html = "<title>Retry flow</title>" } },
    }, true);
    fx.showKey(&h.a, art1);
    fx.showKey(&h.a, view1);
    fx.showKey(&h.a, art1);
    fx.showKey(&h.a, view1);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    try testing.expectEqual(@as(usize, 3), h.a.panels.retired.items.len);
    try testing.expect(artTab(&h, "a").?.browser.?.saved_view != null);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.panels.retired.items.len);
}

test "artifact viewer: another chat never sees this chat's items, tab or unseen mark" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, false);
    try testing.expect(fx.tabIndex(&h.a, "a") != null);

    h.a.openChat("b", null);
    h.t.settle(1);
    try testing.expect(h.a.panels.activeTab() == null);
    try testing.expect(fx.currentKey(&h.a) == null);
    try testing.expect(!fx.anyUnseen(&h.a));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(usize, 0), fx.items(&h.a, arena.allocator()).len);

    try push(&h.a, &.{.{ .art = .{ .id = art3, .title = "Other chat" } }}, true);
    try testing.expect(fx.tabIndex(&h.a, "b") == null);
    fx.showLatest(&h.a);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
    try testing.expect(fx.tabIndex(&h.a, "b").? != fx.tabIndex(&h.a, "a").?);
    try testing.expectEqualStrings("b", h.a.panels.activeTab().?.path);
    try testing.expectEqualStrings(art3, fx.currentKey(&h.a).?);
    // The strip names only this chat's tab.
    try testing.expectEqualStrings("Artifacts", strip.hostTitle(&h.a, h.a.panels.activeTab().?));

    h.a.openChat("a", null);
    h.t.settle(1);
    try testing.expect(h.a.panels.activeTab() == null);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, true);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try testing.expectEqual(@as(usize, 2), h.a.panels.tabs.items.len);
}

// ── what it draws ────────────────────────────────────────────────────

test "artifact viewer: the header names the item, its format and who can see it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Quarterly board" } }}, true);
    try open(&h);
    try testing.expect(findRight(&h, "Quarterly board") != null);
    try testing.expect(h.t.hasText("HTML · Private"));
    try testing.expect(h.t.hasText("Share"));
    try testing.expect(h.t.hasText(preview_label));
    try testing.expect(!h.t.hasText("Make private"));
}

test "artifact viewer: a public item offers to go private and says it is public" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Quarterly board", .vis = "public", .format = "svg" } }}, true);
    try open(&h);
    try testing.expect(h.t.hasText("SVG · Public"));
    try testing.expect(h.t.hasText("Make private"));
    try testing.expect(!h.t.hasText("Share"));
}

test "artifact viewer: with the engine down, Share says so and changes nothing" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Quarterly board" } }}, true);
    try open(&h);
    try clickRight(&h, "Share");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Engine not connected"));
    try testing.expect(h.t.hasText("HTML · Private"));
    try testing.expect(h.t.hasText("Share"));
}

test "artifact viewer: with the engine down the pane says so and the item stays openable" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Quarterly board" } }}, true);
    try open(&h);
    try testing.expect(h.t.hasText("Engine not connected"));
    try testing.expect(fx.tabIndex(&h.a, "a") != null);
}

test "artifact viewer: a generated page's header says it is on this computer and offers no sharing" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .page = .{ .view = view1, .html = "<title>Retry flow</title><p>x</p>" } }}, true);
    try open(&h);
    try testing.expect(findRight(&h, "Retry flow") != null);
    try testing.expect(h.t.hasText("Generated page · On this computer"));
    try testing.expect(!h.t.hasText("Share"));
    try testing.expect(!h.t.hasText("Make private"));
    try testing.expect(!h.t.hasText("Engine not connected"));
}

test "artifact viewer: the switcher lists the chat's items newest first, and picking one pins it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{ .{ .art = .{ .id = art1, .title = "First draft" } }, .{ .art = .{ .id = art2, .title = "Second draft" } } }, true);
    try open(&h);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try clickRight(&h, "Second draft");
    h.t.settle(1);
    const newest = findRight(&h, "Second draft").?;
    const older = findRight(&h, "First draft").?;
    // Two rows under the button, the newest first.
    try testing.expect(older.y > newest.y);
    try clickRight(&h, "First draft");
    h.t.settle(1);
    try testing.expectEqualStrings(art1, fx.currentKey(&h.a).?);
    try testing.expect(!fx.isFollowing(&h.a));
    try testing.expect(!h.a.artifact_viewer.switcher_open);
}

test "artifact viewer: picking a newer item than the one shown shows it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{ .{ .art = .{ .id = art1, .title = "First draft" } }, .{ .art = .{ .id = art2, .title = "Second draft" } } }, true);
    try open(&h);
    fx.showKey(&h.a, art1);
    h.t.settle(1);
    try clickRight(&h, "First draft");
    h.t.settle(1);
    // The rows under the picked one are still to be drawn when it is pressed.
    try clickRight(&h, "Second draft");
    h.t.settle(1);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try testing.expect(!h.a.artifact_viewer.switcher_open);
}

test "artifact viewer: Share pressed again on a card that couldn't reach the engine keeps one answer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Quarterly board" } }}, true);
    h.t.settle(1);
    for (0..2) |_| {
        try h.t.clickText("Share");
        h.t.settle(1);
        try testing.expect(h.t.hasText("Engine not connected"));
        try testing.expect(h.t.hasText("Share"));
    }
}

test "artifact viewer: the chat card's Open lands in the Artifacts tab" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Quarterly board" } }}, true);
    h.t.settle(1);
    try h.t.clickText("Open");
    h.t.settle(1);
    const ix = fx.tabIndex(&h.a, "a") orelse return error.NoArtifactsTab;
    try testing.expectEqual(ix, h.a.panels.active);
    try testing.expect(h.a.panels.host_open);
    for (h.a.panels.tabs.items) |t| try testing.expect(t.kind != .browser);
    try testing.expectEqualStrings(art1, fx.currentKey(&h.a).?);
}

test "artifact viewer: the pill counts the chat's items and opens the newest" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, true);
    h.t.settle(1);
    try testing.expect(h.t.hasText("2 artifacts"));
    try testing.expect(!h.a.panels.host_open);
    try h.t.clickText("2 artifacts");
    h.t.settle(1);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(fx.tabIndex(&h.a, "a").?, h.a.panels.active);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
}

test "artifact viewer: a narrow footer leaves the pill out" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, true);
    h.t.settle(1);
    try testing.expect(h.t.hasText("2 artifacts"));
    h.t.resize(520, 780);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("2 artifacts"));
}

test "artifact viewer: the shortcut opens the newest item, or says there is none" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.press(.{ .key = 'a', .cmd = true, .alt = true });
    try testing.expectEqualStrings("This chat has no artifacts yet.", notice(&h.a));
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    h.press(.{ .key = 'a', .cmd = true, .alt = true });
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqual(fx.tabIndex(&h.a, "a").?, h.a.panels.active);
    try testing.expectEqualStrings(art1, fx.currentKey(&h.a).?);
}

test "artifact viewer: the empty pane offers Artifacts only when the chat has items" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.panels.host_open = true;
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Artifacts"));
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    h.a.panels.host_open = true;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Artifacts"));
    try h.t.clickText("Artifacts");
    h.t.settle(1);
    try testing.expectEqual(fx.tabIndex(&h.a, "a").?, h.a.panels.active);
}

test "artifact viewer: the tab is titled Artifacts and wears the file glyph" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Quarterly board" } }}, true);
    try open(&h);
    const tab = artTab(&h, "a").?.*;
    try testing.expectEqualStrings("Artifacts", strip.hostTitle(&h.a, tab));
    try testing.expectEqual(@import("icons.zig").Name.@"file-code", strip.glyph(&h.a, .host));
}

// ── the breaker's tests ──────────────────────────────────────────────
// Each one kills a mutant of the rules or the effects that the tests above
// let live (docs/test-plans/artifact-viewer.md, "Mutation result"), or holds
// an attack the pane has to survive.

test "artifact viewer: a second reset that brings a new item opens nothing and marks nothing" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    // A reconnect's reset may carry what was made while the app was away.
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, true);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(!fx.anyUnseen(&h.a));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(usize, 2), fx.items(&h.a, arena.allocator()).len);
}

test "artifact viewer: an unseen mark stays with its chat" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    try h.a.panels.tabs.append(h.a.panels.gpa, .{ .kind = .tool_access, .shown = h.a.panels.bumpShown() });
    h.a.panels.active = 0;
    h.a.panels.host_open = true;
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, false);
    try testing.expect(fx.anyUnseen(&h.a));

    h.a.openChat("b", null);
    h.t.settle(1);
    try testing.expect(!fx.anyUnseen(&h.a));
    try testing.expect(!fx.isUnseen(&h.a, art2));
    try push(&h.a, &.{.{ .art = .{ .id = art3 } }}, true);
    try testing.expect(!fx.anyUnseen(&h.a));

    h.a.openChat("a", null);
    h.t.settle(1);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, true);
    try testing.expect(fx.anyUnseen(&h.a));
    try testing.expect(fx.isUnseen(&h.a, art2));
}

test "artifact viewer: a minted address loads only the tabs that show that artifact" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    fx.showLatest(&h.a);
    const first = artTab(&h, "a").?.browser.?;
    h.a.openChat("b", null);
    h.t.settle(1);
    try push(&h.a, &.{.{ .art = .{ .id = art3, .title = "Other chat" } }}, true);
    fx.showLatest(&h.a);
    const second = artTab(&h, "b").?.browser.?;
    try testing.expect(first != second);

    app_artifacts.frameReady(&h.a, art1, frame_old, far_future);
    try testing.expectEqual(@as(u32, 1), first.loads);
    try testing.expectEqual(@as(u32, 0), second.loads);
    try testing.expect(second.frame_url == null);
    app_artifacts.frameReady(&h.a, art3, "https://artifact.codegraff.com/" ++ art3 ++ "?t=1900000900.sig", far_future);
    try testing.expectEqual(@as(u32, 1), first.loads);
    try testing.expectEqual(@as(u32, 1), second.loads);
}

test "artifact viewer: a page made in a chat on another computer is not opened on its own, and says so when asked" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChat("b", null);
    h.t.settle(1);
    try push(&h.a, &.{.{ .art = .{ .id = art3, .title = "Other chat" } }}, true);
    try push(&h.a, &.{ .{ .art = .{ .id = art3, .title = "Other chat" } }, .{ .page = .{ .view = view1, .html = "<title>Remote page</title>" } } }, false);
    try testing.expect(fx.tabIndex(&h.a, "b") == null);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(!fx.anyUnseen(&h.a));
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqual(@as(usize, 2), fx.items(&h.a, arena.allocator()).len);

    fx.showKey(&h.a, view1);
    try testing.expectEqualStrings("This view is saved on another computer. Open it there.", notice(&h.a));
    try testing.expect(fx.tabIndex(&h.a, "b") == null);
}

test "artifact viewer: a shown update clears the mark it earned while the pane was pinned" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const one: Part = .{ .art = .{ .id = art1, .title = "A" } };
    const three: Part = .{ .art = .{ .id = art3, .title = "C" } };
    try push(&h.a, &.{ one, .{ .art = .{ .id = art2, .title = "B" } }, three }, true);
    fx.showKey(&h.a, art1);
    try testing.expect(!fx.isFollowing(&h.a));
    try push(&h.a, &.{ one, .{ .art = .{ .id = art2, .title = "B2" } }, three }, false);
    try testing.expect(fx.isUnseen(&h.a, art2));
    // The newest brings the pane back to following; B's next update is shown.
    fx.showKey(&h.a, art3);
    try testing.expect(fx.isFollowing(&h.a));
    try testing.expect(fx.isUnseen(&h.a, art2));
    try push(&h.a, &.{ one, .{ .art = .{ .id = art2, .title = "B3" } }, three }, false);
    try testing.expectEqualStrings(art2, fx.currentKey(&h.a).?);
    try testing.expect(!fx.isUnseen(&h.a, art2));
}

test "artifact viewer: a new item after the tab was closed follows again, whatever the pane was pinned to" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, true);
    fx.showKey(&h.a, art1);
    try testing.expect(!fx.isFollowing(&h.a));
    app_panels.closeTab(&h.a, fx.tabIndex(&h.a, "a").?);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } }, .{ .art = .{ .id = art3 } } }, false);
    try testing.expectEqualStrings(art3, fx.currentKey(&h.a).?);
    try testing.expect(fx.isFollowing(&h.a));
}

test "artifact viewer: an expired address is asked for again, not loaded" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    // An address minted long ago for the artifact, kept from an earlier look.
    app_artifacts.frameReady(&h.a, art1, frame_old, 1);
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    fx.showLatest(&h.a);
    const b = artTab(&h, "a").?.browser.?;
    try testing.expect(b.frame_url == null);
    try testing.expectEqual(@as(u32, 0), b.loads);
    try testing.expectEqualStrings("Engine not connected", app_artifacts.errorFor(&h.a, art1).?);
}

test "artifact viewer: an archived chat's new item waits unseen, the pane stays shut" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"a","deviceId":"local","title":"Alpha","spaceId":"local-project","archived":true}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    try push(&h.a, &.{ .{ .art = .{ .id = art1 } }, .{ .art = .{ .id = art2 } } }, false);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.panels.host_open);
    try testing.expect(fx.isUnseen(&h.a, art2));
}

test "artifact viewer: a chat deleted while its Artifacts tab is open takes the tab with it" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1 } }}, true);
    fx.showLatest(&h.a);
    try testing.expect(fx.tabIndex(&h.a, "a") != null);
    const none = try std.json.parseFromSlice(std.json.Value, testing.allocator, "[]", .{});
    defer none.deinit();
    try h.a.chats.replace(none.value);
    h.a.chats_synced = true;
    app_browser.settleFrame(&h.a);
    try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
    try testing.expectEqual(@as(usize, 1), h.a.panels.retired.items.len);
}

test "artifact viewer: an Artifacts tab with no view still draws, and is only its own chat's" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const mine = try h.a.gpa.dupe(u8, "a");
    try h.a.panels.tabs.append(h.a.panels.gpa, .{ .kind = .artifacts, .path = mine, .shown = h.a.panels.bumpShown() });
    const theirs = try h.a.gpa.dupe(u8, "b");
    try h.a.panels.tabs.append(h.a.panels.gpa, .{ .kind = .artifacts, .path = theirs, .shown = h.a.panels.bumpShown() });
    h.a.panels.host_open = true;
    h.a.panels.active = 0;
    h.t.settle(1);
    try testing.expect(h.t.hasText("No artifacts in this chat yet."));
    try testing.expectEqualStrings("Artifacts", strip.hostTitle(&h.a, h.a.panels.tabs.items[0]));
    h.a.panels.active = 1;
    try testing.expect(h.a.panels.activeTab() == null);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("No artifacts in this chat yet."));
}

test "artifact viewer: an update while Settings covers the pane waits, and loads when the pane is drawn again" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v1" } }}, true);
    fx.showLatest(&h.a);
    const b = artTab(&h, "a").?.browser.?;
    app_artifacts.frameReady(&h.a, art1, frame_old, far_future);
    h.a.view.settings_open = true;
    try push(&h.a, &.{.{ .art = .{ .id = art1, .title = "Draft v2" } }}, false);
    try testing.expect(fx.isUnseen(&h.a, art1));
    try testing.expectEqual(@as(u32, 1), b.loads);
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url != null);

    h.a.view.settings_open = false;
    h.t.settle(1);
    try testing.expect(!fx.isUnseen(&h.a, art1));
    try testing.expect(h.a.hosted_artifacts.entry(art1).?.frame_url == null);
    app_artifacts.frameReady(&h.a, art1, frame_new, far_future);
    try testing.expectEqual(@as(u32, 2), b.loads);
}

test "artifact viewer: an update call with megabytes of content is still read, an id that is no id is not" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const big = try a.alloc(u8, 2 * 1024 * 1024);
    @memset(big, 'z');
    const good = try std.fmt.allocPrint(a, "{{\"reset\":[{{\"id\":\"m1\",\"role\":\"assistant\",\"parts\":[{{\"id\":\"u1\",\"kind\":\"tool\",\"resolved\":true,\"isError\":false,\"call\":{{\"kind\":\"mcp\",\"server\":\"codegraff\",\"tool\":\"update_artifact\",\"input\":{{\"content\":\"{s}\",\"artifactId\":\"{s}\"}}}}}},{{\"id\":\"u2\",\"kind\":\"tool\",\"resolved\":true,\"isError\":false,\"call\":{{\"kind\":\"mcp\",\"server\":\"codegraff\",\"tool\":\"update_artifact\",\"input\":{{\"artifactId\":\"art-short\"}}}}}}]}}]}}", .{ big, art1 });
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, good, .{});
    defer parsed.deinit();
    var t: tr.Transcript = .{ .gpa = testing.allocator };
    defer t.deinit();
    try t.apply(parsed.value);
    const parts = t.entries.items[0].parts.items;
    try testing.expectEqualStrings(art1, viewer.updateTarget(&parts[0]) orelse return error.NoTarget);
    try testing.expect(viewer.updateTarget(&parts[1]) == null);
}

test "artifact viewer: a title element's attributes may hold a closing bracket" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try testing.expectEqualStrings("Real", (try titleOf(a, "<title data-x=\">\" class='>'>Real</title>")).?);
    try testing.expectEqualStrings("Real", (try titleOf(a, "<h1 title=\"a>b\">Real</h1>")).?);
}
