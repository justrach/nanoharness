//! Continue with another agent without spending credits or modifying the source chat.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const testing = std.testing;
const menu = @import("view_chat_menu.zig");

const context =
    \\{"reset":[
    \\ {"id":"system","role":"system","parts":[{"kind":"text","text":"hidden policy"}]},
    \\ {"id":"user","role":"user","parts":[{"kind":"text","text":"Design the orchard poster"}]},
    \\ {"id":"reply","role":"assistant","parts":[
    \\   {"id":"r","kind":"reasoning","text":"private scratch"},
    \\   {"id":"t","kind":"tool","resolved":true,"call":{"kind":"exec","command":"opaque command"},"output":"diagnostic dump"},
    \\   {"kind":"text","text":"The headline is blue."}]}]}
;

fn replace(list: anytype, source: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, source, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.settings.setText("surface", "opaque");
        h.a.account.scope = .local;
        h.a.device_id = try testing.allocator.dupe(u8, "studio");
        h.a.new_harness = try testing.allocator.dupe(u8, "graff");
        try replace(&h.a.devices,
            \\[{"id":"studio","name":"Studio"}]
        );
        try replace(&h.a.spaces,
            \\[{"id":"notes","deviceId":"studio","path":"/synthetic/notes"},
            \\ {"id":"orchard","deviceId":"studio","path":"/synthetic/orchard","gitDetected":true}]
        );
        try replace(&h.a.chats,
            \\[{"id":"poster","deviceId":"studio","spaceId":"orchard","title":"Market poster","cwd":"/synthetic/orchard","config":{"harness":"graff","model":"draft-v1"}},
            \\ {"id":"ext-codex-sample","deviceId":"studio","spaceId":"orchard","title":"Imported sketch","config":{"harness":"graff"}},
            \\ {"id":"ext-claude-sample","deviceId":"studio","spaceId":"orchard","title":"Imported notes","config":{"harness":"graff"}}]
        );
        try replace(&h.a.harnesses,
            \\[{"id":"graff","name":"Graff","enabled":true,"installed":true},
            \\ {"id":"codex","name":"Codex","enabled":true,"installed":true},
            \\ {"id":"hermes","name":"Hermes","enabled":false,"installed":true}]
        );
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"WatchDocMessages":[],"FocusChat":{},"ListModels":[],"ListCommands":[],"ListSkills":[]}
        , .{});
        h.a.engine.state = .connected;
        h.a.openChat("poster", "orchard");
        try h.seed(context);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = dark });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn seed(h: *Harness, json: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
    }

    fn openMenu(h: *Harness) void {
        menu.open(&h.a, h.a.selected.?, .{ .x = 140, .y = 180 });
        h.t.settle(0.3);
    }

    fn choose(h: *Harness) !void {
        h.openMenu();
        try testing.expect(h.t.hasText("Continue with…"));
        try h.t.clickText("Continue with…");
        h.t.settle(0.3);
        try testing.expect(h.t.hasText("Codex"));
        try testing.expect(!h.t.hasText("Hermes"));
        try testing.expect(h.t.containsText("account") or h.t.containsText("billing") or h.t.containsText("subscription"));
    }

    fn prepare(h: *Harness) !void {
        try h.choose();
        try h.t.clickText("Codex");
        h.t.settle(0.5);
        try testing.expect(h.a.selected == null);
        try testing.expectEqualStrings("codex", h.a.target().harness);
        try testing.expectEqualStrings("orchard", h.a.space orelse return error.MissingSpace);
        try h.expectUnsent();
    }

    fn expectUnsent(h: *Harness) !void {
        for (h.a.engine.sent.items) |frame| {
            for ([_][]const u8{ "CreateChat", "createChat", "SendMessage", "QueueCommand", "\"Command\"", "setChatConfig", "Design the orchard poster" }) |marker|
                try testing.expect(!std.mem.containsAtLeast(u8, frame, 1, marker));
        }
    }
};

test "continue agent opens a linked unsent draft and preserves the original tab" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.composer.set("Keep this unsent line");
    const source = h.a.tabs.active;
    try h.prepare();
    const destination = h.a.tabs.active;
    try testing.expect(destination != source);
    const draft = h.a.composer.text();
    var buf: [256]u8 = undefined;
    const link = h.a.external_navigation.conversationLink(&buf, &h.a, "poster") orelse return error.NoLink;
    for ([_][]const u8{ "Market poster", link, "Design the orchard poster", "The headline is blue." }) |needle|
        try testing.expect(std.mem.indexOf(u8, draft, needle) != null);
    for ([_][]const u8{ "Keep this unsent line", "hidden policy", "private scratch", "opaque command", "diagnostic dump" }) |needle|
        try testing.expect(std.mem.indexOf(u8, draft, needle) == null);
    const copy = try testing.allocator.dupe(u8, draft);
    defer testing.allocator.free(copy);
    h.a.showTab(source);
    try testing.expectEqualStrings("poster", h.a.selected.?);
    try testing.expectEqualStrings("graff", h.a.target().harness);
    try testing.expectEqualStrings("Keep this unsent line", h.a.composer.text());
    h.a.showTab(destination);
    try testing.expectEqualStrings(copy, h.a.composer.text());
    try testing.expectEqualStrings("codex", h.a.target().harness);
    try h.expectUnsent();
}

test "continue agent cancel and imported chats preserve their original destination" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.composer.set("Keep this line");
    try h.choose();
    h.t.key(.escape);
    h.t.settle(0.3);
    try testing.expectEqualStrings("Keep this line", h.a.composer.text());
    try testing.expectEqualStrings("poster", h.a.selected.?);
    for ([_][]const u8{ "ext-codex-sample", "ext-claude-sample" }) |id| {
        h.a.openChat(id, "orchard");
        try h.seed(context);
        h.openMenu();
        try testing.expect(h.t.hasText("Rename…"));
        try testing.expect(!h.t.hasText("Continue with…"));
        try testing.expectEqualStrings("graff", h.a.target().harness);
        h.t.key(.escape);
        h.t.settle(0.3);
    }
    try h.expectUnsent();
}

test "continue agent leaves the next fresh tab on its original agent and model" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try replace(&h.a.harnesses,
        \\[{"id":"graff","name":"Graff","enabled":true,"installed":true},
        \\ {"id":"antigravity","name":"Antigravity","enabled":true,"installed":true}]
    );
    // The preferred new-tab model can differ from the open session's draft-v1.
    const original = "graff-picked-before";
    if (h.a.new_model) |old| h.a.gpa.free(old);
    h.a.new_model = try h.a.gpa.dupe(u8, original);
    h.openMenu();
    try h.t.clickText("Continue with…");
    h.t.settle(0.3);
    try h.t.clickText("Antigravity");
    h.t.settle(0.5);
    const handoff = h.a.tabs.active;
    try testing.expectEqualStrings("antigravity", h.a.target().harness);
    const draft = try testing.allocator.dupe(u8, h.a.composer.text());
    defer testing.allocator.free(draft);
    try testing.expect(std.mem.indexOf(u8, draft, "Design the orchard poster") != null);
    h.a.newTab();
    h.t.settle(0.3);
    try testing.expect(h.a.tabs.active != handoff);
    try testing.expectEqualStrings("graff", h.a.target().harness);
    try testing.expectEqualStrings(original, h.a.target().model orelse return error.MissingOriginalModel);
    try testing.expectEqualStrings("", h.a.composer.text());
    h.a.showTab(handoff);
    h.t.settle(0.3);
    try testing.expectEqualStrings("antigravity", h.a.target().harness);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try h.expectUnsent();
}

test "continue agent bounds older context and retains the latest request as UTF-8" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const older = try testing.allocator.alloc(u8, 24000);
    defer testing.allocator.free(older);
    for (0..8000) |i| @memcpy(older[3 * i ..][0..3], "雪");
    const fixture = try std.mem.concat(testing.allocator, u8, &.{
        "{\"reset\":[{\"id\":\"old\",\"role\":\"assistant\",\"parts\":[{\"kind\":\"text\",\"text\":\"",
        older,
        "\"}]},{\"id\":\"recent\",\"role\":\"user\",\"parts\":[{\"kind\":\"text\",\"text\":\"Try the winter palette 雪\"}]}]}",
    });
    defer testing.allocator.free(fixture);
    try h.seed(fixture);
    try h.prepare();
    const draft = h.a.composer.text();
    try testing.expect(draft.len <= 16 * 1024);
    try testing.expect(std.unicode.utf8ValidateSlice(draft));
    try testing.expect(std.mem.indexOf(u8, draft, "Try the winter palette 雪") != null);
}

test "continue agent never offers an empty or private-only handoff" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.openMenu();
    try testing.expect(h.t.hasText("Continue with…"));
    h.t.key(.escape);
    h.t.settle(0.3);
    try h.seed(
        \\{"reset":[{"id":"r","role":"assistant","parts":[{"kind":"reasoning","text":"private scratch"}]}]}
    );
    h.openMenu();
    try testing.expect(!h.t.hasText("Continue with…"));
    try testing.expectEqualStrings("poster", h.a.selected.?);
    try h.expectUnsent();
}
