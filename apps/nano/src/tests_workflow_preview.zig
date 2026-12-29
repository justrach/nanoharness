//! Offscreen previews. Deliver the same JSON callbacks as the WebKit bridge.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const browser = @import("app_browser.zig");
const preview = @import("workflow_preview.zig");
const inspector = @import("dom_inspector.zig");

const save =
    \\{"selector":"#save","tag":"button","text":"Save"}
;
const title =
    \\{"selector":"#title","tag":"h1","text":"Trails"}
;
const first = "1 · #save";
const second = "2 · #title";
const page = "http://localhost:5173/trails";

fn open(h: *Harness, url: []const u8) !*browser.Browser {
    if (@import("builtin").os.tag != .macos) return error.SkipZigTest;
    try h.init(false);
    errdefer h.deinit();
    h.a.view.sidebar_open = false;
    browser.openWebPreview(&h.a);
    h.t.settle(1);
    const b = browser.activeWebPreview(&h.a) orelse return error.MissingPreview;
    b.navigate(url);
    h.t.settle(1);
    try testing.expectEqualStrings(url, b.url);
    return b;
}

fn pick(h: *Harness, b: *browser.Browser, json: []const u8) !void {
    try h.t.clickText("Inspect");
    try testing.expect(b.inspecting);
    inspector.onPicked(&h.a, b, json);
    h.t.settle(1);
}

fn expectMarker(b: *browser.Browser, number: usize, selector: []const u8, lit: bool) !void {
    const m = preview.marker(b, number) orelse return error.MissingPreviewMarker;
    try testing.expectEqualStrings(selector, m.selector);
    try testing.expectEqual(lit, m.highlighted);
}

test "workflow preview hover links each composer chip to only its own element" {
    var h: Harness = undefined;
    const b = try open(&h, page);
    defer h.deinit();
    try pick(&h, b, save);
    try pick(&h, b, title);
    const composer = h.a.view.composer_anchor orelse return error.MissingComposer;
    for ([_][]const u8{ first, second }) |label| {
        const r = h.t.findText(label) orelse return error.MissingComposerChip;
        try testing.expect(r.x >= composer.x and r.y >= composer.y and r.x + r.w <= composer.x + composer.w + 1 and r.y + r.h <= composer.y + composer.h + 1);
    }
    try h.t.hoverText(first);
    h.t.settle(1);
    try expectMarker(b, 1, "#save", true);
    try expectMarker(b, 2, "#title", false);
    try h.t.hoverText(second);
    h.t.settle(1);
    try expectMarker(b, 1, "#save", false);
    try expectMarker(b, 2, "#title", true);
    h.t.moveTo(2, 2);
    h.t.settle(1);
    try expectMarker(b, 2, "#title", false);
}

fn edit(h: *Harness, label: []const u8, note: []const u8) !void {
    try h.t.clickText(label);
    h.t.settle(1);
    h.t.textOps(&.{.{ .command = .select_all }});
    h.t.typeText(note);
    h.t.key(.enter);
    h.t.settle(1);
}

fn removeFirst(h: *Harness) !void {
    const remove = for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .button and !item.hidden and item.enabled and std.mem.eql(u8, item.label, "Remove element 1"))
            break h.t.ctx.node(item.node_index).rect;
    } else return error.MissingRemoveElement;
    h.t.click(remove.x + remove.w / 2, remove.y + remove.h / 2);
    h.t.settle(1);
}

test "workflow preview removing an element restores indented draft bytes" {
    var h: Harness = undefined;
    const b = try open(&h, page);
    defer h.deinit();
    const draft = "    print('שלום')  \n\n";
    h.a.composer.set(draft);
    try pick(&h, b, save);
    try removeFirst(&h);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try testing.expect(preview.marker(b, 1) == null);
}

test "workflow preview reload retires picks before the next page callback" {
    var h: Harness = undefined;
    const b = try open(&h, page);
    defer h.deinit();
    try pick(&h, b, save);
    const before = try testing.allocator.dupe(u8, h.a.composer.text());
    defer testing.allocator.free(before);
    try h.t.clickText("Inspect");
    try testing.expect(b.inspecting);
    b.reload();
    inspector.onPicked(&h.a, b, title);
    h.t.settle(1);
    try testing.expectEqualStrings(before, h.a.composer.text());
    try testing.expect(!h.t.hasText(first) and !h.t.hasText(second));
    try testing.expect(preview.marker(b, 1) == null and preview.marker(b, 2) == null);
}

test "workflow preview edits notes independently and sends only remaining selections" {
    var h: Harness = undefined;
    const b = try open(&h, page);
    defer h.deinit();
    const draft = "Keep the footer.";
    h.a.composer.set(draft);
    try pick(&h, b, save);
    try pick(&h, b, title);
    try edit(&h, first, "Wider button");
    try edit(&h, second, "Smaller heading");
    try edit(&h, first, "Softer corners");
    const text = h.a.composer.text();
    try testing.expect(std.mem.startsWith(u8, text, draft));
    try testing.expect(std.mem.indexOf(u8, text, "Wider button") == null);
    try testing.expect(std.mem.indexOf(u8, text, "Softer corners") != null);
    try testing.expect(std.mem.indexOf(u8, text, "Smaller heading") != null);
    try removeFirst(&h);
    try testing.expect(!h.t.hasText(first) and h.t.hasText(second));
    try testing.expect(preview.marker(b, 1) == null);
    try expectMarker(b, 2, "#title", false);
    try testing.expectEqual(@as(usize, 0), h.a.pending_sends.items.len);

    h.a.send(); // Offline, preserve the draft and the page.
    h.t.settle(1);
    try testing.expect(h.t.hasText(second));
    try expectMarker(b, 2, "#title", false);
    h.a.engine.state = .connected;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
    h.a.engine.hold = true;
    h.a.send();
    try testing.expectEqual(@as(usize, 1), h.a.pending_sends.items.len);
    const sent = h.a.pending_sends.items[0].part.text.items;
    try testing.expect(std.mem.startsWith(u8, sent, draft));
    try testing.expect(std.mem.indexOf(u8, sent, "#save") == null);
    try testing.expect(std.mem.indexOf(u8, sent, "Softer corners") == null);
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, sent, "Smaller heading"));
    try testing.expectEqual(@as(usize, 1), std.mem.count(u8, sent, "#title"));
    h.t.settle(1);
    try testing.expect(preview.marker(b, 2) == null and !h.t.hasText(second));
}

test "workflow preview chat switch restores links and navigation retires stale picks" {
    var h: Harness = undefined;
    const b = try open(&h, page);
    defer h.deinit();
    try pick(&h, b, save);
    try testing.expect(h.t.hasText(first));
    h.a.openChat("b", null);
    h.t.settle(1);
    try testing.expect(!h.t.hasText(first));
    try testing.expect(preview.marker(b, 1) == null);
    h.a.openChat("a", null);
    browser.openWebPreview(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText(first));
    try expectMarker(b, 1, "#save", false);
    try h.t.clickText("Inspect");
    b.navigate("https://studio.example.test/cards");
    inspector.onPicked(&h.a, b, title);
    h.t.settle(1);
    try testing.expect(!h.t.hasText(first) and !h.t.hasText(second));
    try testing.expect(preview.marker(b, 1) == null and preview.marker(b, 2) == null);
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "#title") == null);
}

test "workflow preview matches a running service name or port prefix" {
    const svc: @import("app_previews.zig").Service = .{
        .id = "v",
        .name = "Vite",
        .port = 5173,
        .hostname = "trails.localhost",
        .url = "http://trails.localhost:7331",
        .project_name = "Trails",
        .harness_owned = true,
    };
    for ([_][]const u8{ "vi", "VITE", ":51", ":5173" }) |q| try testing.expect(preview.matchesService(svc, q));
    for ([_][]const u8{ "next", ":73", ":51730", ":51a", "http://example.test/:5173" }) |q| try testing.expect(!preview.matchesService(svc, q));
}

fn query(h: *Harness, b: *browser.Browser, text: []const u8) !void {
    b.focus_address = true;
    h.t.settle(1);
    h.t.textOps(&.{.{ .command = .select_all }});
    h.t.typeText(text);
    h.t.settle(1);
    try testing.expectEqualStrings(text, b.address.text());
}

test "workflow preview address offers only matching live local services from any page" {
    var h: Harness = undefined;
    const b = try open(&h, "https://studio.example.test/cards");
    defer h.deinit();
    const sites = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"remote":false,"services":[{"name":"Vite","port":5173,"hostname":"trails.localhost"},
        \\{"name":"Docs","port":3000},{"name":"Virtual","port":5180,"hostname":"external.example.test"}]}
    , .{});
    defer sites.deinit();
    h.a.previews.applySnapshot(h.a.gpa, sites.value);
    try query(&h, b, "vi");
    try testing.expect(h.t.hasText("Vite") and !h.t.hasText("Virtual") and !h.t.hasText("Docs"));
    h.snap("service-name");
    try h.t.clickText("Vite");
    h.t.settle(1);
    try testing.expectEqualStrings("http://trails.localhost:7331/", b.url);
    try query(&h, b, ":30");
    try testing.expect(h.t.hasText("Docs") and !h.t.hasText("Vite"));
    h.snap("service-port");
    h.a.previews.clearData();
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Docs"));
    try testing.expectEqualStrings("http://trails.localhost:7331/", b.url);
}

test "workflow preview rejected send restores both draft and editable link" {
    var h: Harness = undefined;
    const b = try open(&h, page);
    defer h.deinit();
    h.a.composer.set("Leave the footer as it is.");
    try pick(&h, b, save);
    try edit(&h, first, "Keep the label");
    h.t.moveTo(2, 2);
    const draft = try testing.allocator.dupe(u8, h.a.composer.text());
    defer testing.allocator.free(draft);
    h.a.engine.state = .connected;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"QueueCommand":{"$err":"Synthetic rejection"}}
    , .{});
    h.a.send();
    try testing.expectEqual(@as(usize, 1), h.a.pending_sends.items.len);
    try testing.expect(preview.marker(b, 1) == null);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.pending_sends.items.len);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try expectMarker(b, 1, "#save", false);
    try edit(&h, first, "Use a shorter label");
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "Keep the label") == null);
    try testing.expect(std.mem.indexOf(u8, h.a.composer.text(), "Use a shorter label") != null);
}
