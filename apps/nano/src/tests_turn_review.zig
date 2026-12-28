//! Earlier Review links must read that turn's saved edits, even if the same
//! path changed again. The fake checkout always returns unrelated content.
const std = @import("std");
const ui = @import("nanoui").ui;
const testing = std.testing;
const Harness = @import("tests_ux_review.zig").Harness;

const checkout =
    \\diff --git a/checkout.txt b/checkout.txt
    \\--- a/checkout.txt
    \\+++ b/checkout.txt
    \\@@ -1 +1 @@
    \\-baseline
    \\+checkout_only
    \\
;

const saved =
    \\{"id":"e","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"palette.txt"},"diff":{"oldText":"dawn\n","newText":"lagoon\n"}},
    \\{"id":"bad","kind":"tool","resolved":true,"isError":true,"call":{"kind":"editFile","path":"rejected.txt"},"diff":{"oldText":"ignore","newText":"rejected_change"}}
;

const counts_only =
    \\{"id":"e","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"palette.txt"},"diffStats":[{"path":"palette.txt","additions":1,"deletions":1}]}
;

const earlier = "1 file changed +1 −1 · Review";
const latest = "1 file changed +2 −1 · Review";

fn load(h: *Harness, comptime edits: []const u8, comptime status: []const u8) !void {
    const frame = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[
        \\ {"id":"q1","role":"user","parts":[{"id":"a","kind":"text","text":"Set the morning color."}]},
        \\ {"id":"r1","role":"assistant","status":"complete","parts":[
    ++ edits ++
        \\,{"id":"t","kind":"text","text":"Updated the base color."}]},
        \\ {"id":"q2","role":"user","parts":[{"id":"a","kind":"text","text":"Try a darker pair."}]},
        \\ {"id":"r2","role":"assistant","status":
    ++ "\"" ++ status ++ "\"" ++
        \\,"parts":[
        \\ {"id":"e2","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"palette.txt"},"diff":{"oldText":"lagoon\n","newText":"midnight\npine\n"}},
        \\ {"id":"t","kind":"text","text":"Added the two color options."}]}]}
    , .{});
    defer frame.deinit();
    try h.a.transcript.apply(frame.value);
    h.rest();
}

fn button(h: *Harness, label: []const u8) ?ui.Rect {
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .button and item.enabled and std.mem.eql(u8, item.label, label)) return h.t.ctx.node(item.node_index).rect;
    }
    return null;
}

fn press(h: *Harness, label: []const u8) !void {
    const r = button(h, label) orelse return error.MissingReviewAction;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.rest();
    try testing.expect(h.a.panels.host_open);
}

fn expectHistory(h: *Harness) !void {
    try testing.expect(h.inPanel("Earlier turn") != null);
    try testing.expect(h.inPanel("palette.txt") != null);
    try testing.expect(h.inPanel("Working tree") == null);
    try testing.expect(h.inPanel("checkout_only") == null);
    try testing.expect(h.inPanel("midnight") == null);
    try testing.expect(h.inPanel("rejected") == null);
    try testing.expect(button(h, "Discard all changes") == null);
}

test "turn review isolates the selected edits and returns to the latest live diff" {
    var h: Harness = undefined;
    try h.init(1440, checkout);
    defer h.deinit();
    try load(&h, saved, "complete");
    const requests = h.requestsWith("GetCheckoutDiff");
    try press(&h, earlier);
    try expectHistory(&h);
    try testing.expect(h.inPanel("dawn") != null);
    try testing.expect(h.inPanel("lagoon") != null);
    try testing.expectEqual(requests, h.requestsWith("GetCheckoutDiff"));
    try press(&h, latest);
    try testing.expect(h.a.panels.scope == .turn);
    try testing.expect(h.t.hasText("Latest turn"));
    try testing.expect(h.inPanel("checkout_only") != null);
    try testing.expect(h.inPanel("lagoon") == null);
}

test "turn review explains unavailable content without substituting the checkout" {
    var h: Harness = undefined;
    try h.init(1280, checkout);
    defer h.deinit();
    try load(&h, counts_only, "complete");
    const requests = h.requestsWith("GetCheckoutDiff");
    try press(&h, earlier);
    try expectHistory(&h);
    try testing.expect(h.inPanel("Diff unavailable") != null);
    try testing.expect(h.inPanel("lagoon") == null);
    try testing.expectEqual(requests, h.requestsWith("GetCheckoutDiff"));
}

test "turn review while a later turn streams stays scoped to its origin chat" {
    var h: Harness = undefined;
    try h.init(1440, checkout);
    defer h.deinit();
    try load(&h, saved, "streaming");
    // The live reply follows the bottom, leaving the earlier link above the clip.
    h.t.moveTo(720, 350);
    h.t.scroll(720, 350, 120);
    h.rest();
    try testing.expect(button(&h, latest) == null);
    try press(&h, earlier);
    try expectHistory(&h);
    try testing.expect(h.inPanel("lagoon") != null);
    try h.goTo("b");
    try testing.expect(!h.t.containsText("lagoon"));
    // Even the same paths and entry IDs in another chat must never recover
    // the first chat's patch.
    try load(&h, counts_only, "complete");
    try press(&h, earlier);
    try expectHistory(&h);
    try testing.expect(h.inPanel("Diff unavailable") != null);
    try testing.expect(h.inPanel("lagoon") == null);
}

const sidecar =
    \\{"id":"e","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"palette.txt"},"diffRef":"a/e.diff","diffStats":[{"path":"palette.txt","additions":1,"deletions":1}]}
;

fn openSidecar(h: *Harness, path: []const u8) !void {
    const blob = try std.json.Stringify.valueAlloc(testing.allocator, .{
        .path = path,
        .oldText = "tape",
        .newText = "deck",
    }, .{});
    defer testing.allocator.free(blob);
    const scene = try std.json.Stringify.valueAlloc(testing.allocator, .{ .FetchToolBlob = .{ .text = blob } }, .{});
    defer testing.allocator.free(scene);
    const next = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{ .allocate = .alloc_always });
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = next;

    try load(h, sidecar, "complete");
    try testing.expectEqual(@as(usize, 0), h.requestsWith("FetchToolBlob"));
    const requests = h.requestsWith("GetCheckoutDiff");
    try press(h, earlier);
    try testing.expectEqual(@as(usize, 1), h.requestsWith("FetchToolBlob"));
    try testing.expectEqual(@as(usize, 1), h.requestsWith("\"blobRef\":\"a/e.diff\""));
    try testing.expectEqual(requests, h.requestsWith("GetCheckoutDiff"));
    try expectHistory(h);
}

test "turn review fetches a saved diff once on demand" {
    var h: Harness = undefined;
    try h.init(1440, checkout);
    defer h.deinit();
    try openSidecar(&h, "palette.txt");
    try testing.expect(h.inPanel("tape") != null);
    try testing.expect(h.inPanel("deck") != null);
    try testing.expect(h.inPanel("Diff unavailable") == null);
}

test "turn review rejects a saved diff for a different path" {
    var h: Harness = undefined;
    try h.init(1440, checkout);
    defer h.deinit();
    try openSidecar(&h, "different.txt");
    try testing.expect(h.inPanel("Diff unavailable") != null);
    try testing.expect(h.inPanel("different.txt") == null);
    try testing.expect(h.inPanel("tape") == null);
    try testing.expect(h.inPanel("deck") == null);
}
