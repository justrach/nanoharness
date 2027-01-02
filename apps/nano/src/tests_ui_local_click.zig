//! Drive the composer's real model chip with a pointer. Replies come from
//! synthetic scenes. No server, weights, saved settings or network.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const Kind = @import("native_flint.zig").ModelKind;
const mac = @import("builtin").os.tag == .macos;

const cloud =
    \\[{"id":"demo/cloud","label":"Cloud Demo","reasoningLevels":["high"]}]
;
const machine =
    \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":96,"context":65536,"recommendedContext":65536,"maxContext":131072,
    \\"nanoBinaryAvailable":true,"inklingCheckpointValid":true,"inklingCheckpointDir":"/synthetic/inkling",
    \\"glimmerBinaryAvailable":true,"glimmerInt8CheckpointValid":true,"glimmerInt8CheckpointDir":"/synthetic/glimmer-int8",
;
const stopped = machine ++
    \\"modelKind":"inkling","state":"stopped"}
;
const inkling = machine ++
    \\"modelKind":"inkling","modelId":"inkling-2-mini","state":"running","endpointUrl":"http://127.0.0.1:1234/v1/chat/completions"}
;
const glimmer = machine ++
    \\"modelKind":"glimmer_int8","modelId":"muse-glimmer-1.5-30b-int8","state":"running","endpointUrl":"http://127.0.0.1:1234/v1/chat/completions"}
;
const draft = "Outline the next chapter";

fn replace(list: anytype, text: []const u8) !void {
    const v = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer v.deinit();
    try list.replace(v.value);
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, comptime models: []const u8, comptime status: []const u8, comptime start: []const u8) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        errdefer h.a.deinit();
        h.a.offscreen = true;
        h.a.view.sidebar_open = false;
        h.a.device_id = try testing.allocator.dupe(u8, "studio");
        h.a.new_harness = try testing.allocator.dupe(u8, "graff");
        h.a.models_for = try testing.allocator.dupe(u8, "graff");
        try replace(&h.a.devices,
            \\[{"id":"studio","name":"Studio","platform":"macos"},{"id":"bench","name":"Bench","platform":"linux"},{"id":"peer","name":"Desk","platform":"macos"}]
        );
        try replace(&h.a.harnesses,
            \\[{"id":"graff","name":"Graff","enabled":true},{"id":"codex","name":"Codex","enabled":true}]
        );
        try replace(&h.a.models, models);
        if (h.a.models.items.len > 0) {
            h.a.new_model = try testing.allocator.dupe(u8, "demo/cloud");
            h.a.new_reasoning = try testing.allocator.dupe(u8, "high");
        }
        h.a.composer.set(draft);
        const scene = "{\"ListModels\":" ++ models ++ ",\"GetNativeFlintStatus\":" ++ status ++ ",\"EnsureNativeModel\":" ++ start ++ "}";
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
        h.a.engine.state = .connected;
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1120, .height = 780 });
        h.draw();
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn draw(h: *Harness) void {
        for (0..3) |_| {
            _ = h.a.engine.pump();
            h.t.settle(0.4);
        }
    }

    fn release(h: *Harness) !void {
        const e = &h.a.engine;
        e.hold = false;
        try e.queued.appendSlice(e.gpa, e.held.items);
        e.held.clearRetainingCapacity();
        h.draw();
    }

    fn count(h: *Harness, comptime method: []const u8) usize {
        var n: usize = 0;
        for (h.a.engine.sent.items) |frame| {
            if (std.mem.indexOf(u8, frame, "\"method\":\"" ++ method ++ "\"") != null) n += 1;
        }
        return n;
    }

    fn noSideEffects(h: *Harness) !void {
        try testing.expectEqual(@as(usize, 0), h.count("StopNativeFlint"));
        try testing.expectEqual(@as(usize, 0), h.count("StartNativeFlint"));
        try testing.expectEqual(@as(usize, 0), h.count("StartNativeModelDownload"));
        try testing.expect(!h.a.view.settings_open);
        try testing.expectEqualStrings(draft, h.a.composer.text());
    }

    fn ensureRequest(h: *Harness, comptime kind: Kind) !void {
        try h.noSideEffects();
        try testing.expectEqual(@as(usize, 1), h.count("EnsureNativeModel"));
        for (h.a.engine.sent.items) |frame| {
            if (std.mem.indexOf(u8, frame, "\"method\":\"EnsureNativeModel\"") == null) continue;
            const v = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
            defer v.deinit();
            const params = v.value.object.get("params").?.object;
            try testing.expectEqualStrings(kind.wire(), (params.get("modelKind") orelse return error.MissingKind).string);
            try testing.expect(!params.contains("checkpointDir") and !params.contains("context"));
            const device = if (params.get("targetDeviceId")) |v_id| (if (v_id == .string) v_id.string else "studio") else "studio";
            try testing.expectEqualStrings(h.a.draftDevice().?, device);
        }
    }

    fn selected(h: *Harness, expected: []const u8) !void {
        try h.noSideEffects();
        const t = h.a.target();
        try testing.expectEqualStrings("graff", t.harness);
        try testing.expectEqualStrings(expected, t.model orelse return error.NoModel);
        try testing.expect(t.reasoning == null);
    }

    fn inside(h: *Harness, label: []const u8) ?ui.Rect {
        const chip = h.a.view.chip_anchor orelse return null;
        for (h.t.ctx.nodes.items) |n| {
            if (n.content != .text or !std.mem.eql(u8, n.content.text.str, label)) continue;
            if (n.rect.y > @import("panel_chrome.zig").header_height and n.rect.y + n.rect.h < chip.y) return n.rect;
        }
        return null;
    }

    fn click(h: *Harness, r: ui.Rect) void {
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.draw();
    }

    fn open(h: *Harness) !void {
        h.click(h.a.view.chip_anchor orelse return error.MissingChooseModel);
        try testing.expect(h.a.picker == .model);
        // The compact thinking card expands from its model row. With an
        // empty Graff catalog the chip goes straight to the full picker.
        if (h.a.view.model_picker.stage != null) h.click(h.inside("Cloud Demo") orelse return error.NoCompactRow);
        if (h.inside(Kind.inkling.label()) == null) {
            if (h.inside("Local models") orelse h.inside("Local")) |r| h.click(r);
        }
        try testing.expect(h.count("GetNativeFlintStatus") > 0);
        try testing.expectEqual(@as(usize, 0), h.count("EnsureNativeModel"));
        try h.noSideEffects();
    }

    fn choose(h: *Harness, kind: Kind) !void {
        const row = h.inside(kind.label()) orelse return error.MissingLocalChoice;
        h.click(row);
        if (h.inside("Switch model") orelse h.inside("Switch")) |r| h.click(r);
    }
};

test "local click: Glimmer INT8 starts from the chip and survives a stale cloud-only list" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init(cloud, stopped, glimmer);
    defer h.deinit();
    try h.open();
    try testing.expect(h.inside(Kind.inkling.label()) != null);
    try testing.expect(h.inside(Kind.glimmer.label()) == null);
    h.a.engine.hold = true;
    try h.choose(.glimmer_int8);
    try h.ensureRequest(.glimmer_int8);
    try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
    try h.release();
    try h.selected("nanoattention/muse-glimmer-1.5-30b-int8");
    try testing.expect(h.count("ListModels") >= 2);
}

test "local click: Inkling starts even with an empty catalog and no preferred model" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init("[]", stopped, inkling);
    defer h.deinit();
    try h.open();
    try h.choose(.inkling);
    try h.ensureRequest(.inkling);
    try h.selected("nanoattention/inkling-2-mini");
}

test "local click: selecting the running server reuses it" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init(cloud, glimmer, glimmer);
    defer h.deinit();
    try h.open();
    try h.choose(.glimmer_int8);
    try h.ensureRequest(.glimmer_int8);
    try h.selected("nanoattention/muse-glimmer-1.5-30b-int8");
}

test "local click: an idle Glimmer can switch to Inkling through one request" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init(cloud, glimmer, inkling);
    defer h.deinit();
    try h.open();
    try h.choose(.inkling);
    try h.ensureRequest(.inkling);
    try h.selected("nanoattention/inkling-2-mini");
}

test "local click: a Glimmer turn in another chat prevents replacement" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init(cloud, glimmer, "{\"$err\":\"Another local turn is running\"}");
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"other","title":"Story review","deviceId":"studio","config":{"harness":"graff","model":"nanoattention/muse-glimmer-1.5-30b-int8"}}]
    );
    try replace(&h.a.sessions,
        \\[{"chatId":"other","status":"working","updatedAt":"2099-01-01T00:00:00Z"}]
    );
    try h.open();
    try testing.expect(h.inside(Kind.glimmer_int8.label()) != null);
    if (h.inside(Kind.inkling.label()) != null) try h.choose(.inkling);
    try h.noSideEffects();
    try testing.expectEqual(@as(usize, 0), h.count("EnsureNativeModel"));
    try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
}

test "local click: a late start cannot change the draft on another device" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init(cloud, stopped, inkling);
    defer h.deinit();
    try h.open();
    h.a.engine.hold = true;
    try h.choose(.inkling);
    try h.ensureRequest(.inkling);
    h.a.pickDraftDevice("bench");
    try h.release();
    try testing.expectEqualStrings("bench", h.a.draftDevice().?);
    try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
    try h.noSideEffects();
}

test "local click: failed or mismatched starts never select the requested route" {
    if (!mac) return;
    inline for (.{ "{\"$err\":\"Unknown method EnsureNativeModel\"}", "{\"$err\":\"Another local turn is running\"}", glimmer, stopped }) |reply| {
        var h: Harness = undefined;
        try h.init(cloud, stopped, reply);
        defer h.deinit();
        try h.open();
        try h.choose(.inkling);
        try h.ensureRequest(.inkling);
        try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
        if (std.mem.indexOf(u8, reply, "Unknown method") != null) try testing.expect(h.t.containsText("Unknown method EnsureNativeModel"));
        if (std.mem.indexOf(u8, reply, "Another local") != null) try testing.expect(h.t.containsText("Another local turn is running"));
        if (std.mem.eql(u8, reply, glimmer) or std.mem.eql(u8, reply, stopped)) try testing.expect(h.t.containsText("Settings → Agents → NanoAttention"));
    }
}

test "local click: typing a local model and pressing Return starts only that choice" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init(cloud, stopped, inkling);
    defer h.deinit();
    h.a.togglePicker();
    h.draw();
    h.t.typeText("Inkling");
    h.draw();
    try testing.expect(h.inside(Kind.inkling.label()) != null);
    try testing.expect(h.inside(Kind.glimmer_int8.label()) == null);
    try testing.expectEqual(@as(usize, 0), h.count("EnsureNativeModel"));
    h.t.key(.enter);
    h.draw();
    try h.ensureRequest(.inkling);
    try h.selected("nanoattention/inkling-2-mini");
}

test "local click: a remote draft checks and starts on the chosen Mac" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init(cloud, stopped, inkling);
    defer h.deinit();
    h.a.pickDraftDevice("peer");
    h.draw();
    try h.open();
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"method\":\"GetNativeFlintStatus\"") == null) continue;
        try testing.expect(std.mem.indexOf(u8, frame, "\"targetDeviceId\":\"peer\"") != null);
    }
    try h.choose(.inkling);
    try h.ensureRequest(.inkling);
    try testing.expectEqualStrings("peer", h.a.draftDevice().?);
    try h.selected("nanoattention/inkling-2-mini");
}

test "local click: the chip names the action when Graff returns an empty catalog" {
    if (!mac) return;
    var h: Harness = undefined;
    try h.init("[]", stopped, inkling);
    defer h.deinit();
    h.a.ensureModels("graff");
    h.draw();
    h.t.advance(0.4);
    const catalog = h.a.view.model_picker.catalogs.get("graff") orelse return error.MissingCatalog;
    try testing.expect(catalog.loaded and !catalog.loading and catalog.models.items.len == 0);
    const chip = h.a.view.chip_anchor orelse return error.MissingChip;
    const label = h.t.findText("Choose model") orelse return error.MissingVisibleChipLabel;
    try testing.expect(label.x >= chip.x and label.y >= chip.y);
    try testing.expect(label.x + label.w <= chip.x + chip.w and label.y + label.h <= chip.y + chip.h);
}

test "local click: an external override preserves the catalog and bypasses managed activation" {
    if (!mac) return;
    const models =
        \\[{"id":"demo/cloud","label":"Cloud Demo","reasoningLevels":["high"]},
        \\ {"id":"nanoattention/inkling-2-mini","label":"External Inkling","reasoningLevels":[]}]
    ;
    const external = machine ++
        \\"modelKind":"inkling","state":"stopped","externalOverride":true}
    ;
    var h: Harness = undefined;
    try h.init(models, external, inkling);
    defer h.deinit();
    try h.open();
    const row = h.inside("External Inkling") orelse return error.MissingExternalChoice;
    try testing.expect(h.inside(Kind.inkling.label()) == null);
    try testing.expect(h.inside(Kind.glimmer_int8.label()) == null);
    h.click(row);
    try testing.expectEqual(@as(usize, 0), h.count("EnsureNativeModel"));
    try h.selected("nanoattention/inkling-2-mini");
    try testing.expectEqualStrings("External Inkling", h.a.modelLabel(h.a.target().model));
}

fn narrowLarge(h: *Harness, dark: bool, fullscreen: bool) void {
    h.a.dark = dark;
    h.a.settings.setUiFontSize(20);
    if (fullscreen) h.a.applyFullScreenState(true);
    h.a.view.sidebar_open = true;
    h.t.resize(760, 480);
    h.draw();
}

fn descendant(h: *Harness, child: u32, parent: u32) bool {
    var at = child;
    while (at != std.math.maxInt(u32)) : (at = h.t.ctx.nodes.items[at].parent) {
        if (at == parent) return true;
    }
    return false;
}

fn visibleText(h: *Harness, index: u32) !void {
    const nodes = h.t.ctx.nodes.items;
    const node = nodes[index];
    const r = node.rect;
    try testing.expect(r.w > 0 and r.h > 0);
    try testing.expect(r.x >= 0 and r.y >= 0 and r.x + r.w <= h.t.ctx.size.w + 1 and r.y + r.h <= h.t.ctx.size.h + 1);
    if (!node.content.text.style.wrap) {
        try testing.expect(h.t.ctx.text.width(node.content.text.str, node.content.text.style) <= r.w + 1);
    }
    var at = node.parent;
    while (at != std.math.maxInt(u32)) : (at = nodes[at].parent) {
        const box = nodes[at];
        if (!box.style.clip and !box.style.scroll) continue;
        try testing.expect(r.x >= box.rect.x - 1 and r.y >= box.rect.y - 1);
        try testing.expect(r.x + r.w <= box.rect.x + box.rect.w + 1 and r.y + r.h <= box.rect.y + box.rect.h + 1);
    }
}

test "local click: managed precision stays visible at maximum UI scale" {
    if (!mac) return;
    const both = machine ++
        \\"glimmerCheckpointValid":true,"glimmerCheckpointDir":"/synthetic/glimmer-int4","modelKind":"inkling","state":"stopped"}
    ;
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(cloud, both, glimmer);
        defer h.deinit();
        narrowLarge(&h, dark, fullscreen);
        try h.open();
        for ([_]Kind{ .glimmer, .glimmer_int8 }, [_][]const u8{ "INT4", "INT8" }) |kind, precision| {
            const row = for (h.t.ctx.a11y_items.items) |item| {
                if (std.mem.eql(u8, item.label, kind.label())) break item.node_index;
            } else return error.MissingExactLocalModelName;
            const bounds = h.t.ctx.nodes.items[row].rect;
            var found = false;
            for (h.t.ctx.nodes.items, 0..) |node, index| {
                if (node.content != .text or std.mem.indexOf(u8, node.content.text.str, precision) == null or !descendant(&h, @intCast(index), row)) continue;
                try visibleText(&h, @intCast(index));
                try testing.expect(node.rect.y >= bounds.y - 1 and node.rect.y + node.rect.h <= bounds.y + bounds.h + 1);
                found = true;
            }
            try testing.expect(found);
        }
    };
}

test "local click: the runtime failure fits inside the picker at maximum UI scale" {
    if (!mac) return;
    const reason = "Native Glimmer runtime (`nano-glimmer`) was not found in this app bundle or PATH (set NANO_GLIMMER_BIN).";
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(cloud, stopped, "{\"$err\":\"" ++ reason ++ "\"}");
        defer h.deinit();
        narrowLarge(&h, dark, fullscreen);
        h.a.togglePicker();
        h.draw();
        h.t.typeText("Glimmer");
        h.draw();
        h.t.key(.enter);
        h.draw();
        try h.ensureRequest(.glimmer_int8);
        try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
        const note = for (h.t.ctx.nodes.items, 0..) |node, index| {
            if (node.content == .text and std.mem.eql(u8, node.content.text.str, reason)) break index;
        } else return error.MissingRuntimeFailure;
        try visibleText(&h, @intCast(note));
    };
}

test "local click: the selected composer chip keeps its INT8 suffix at maximum UI scale" {
    if (!mac) return;
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(cloud, stopped, glimmer);
        defer h.deinit();
        narrowLarge(&h, dark, fullscreen);
        h.a.togglePicker();
        h.draw();
        h.t.typeText("Glimmer");
        h.draw();
        h.t.key(.enter);
        h.draw();
        try h.selected("nanoattention/muse-glimmer-1.5-30b-int8");
        const chip = h.a.view.chip_anchor orelse return error.MissingSelectedChip;
        var found = false;
        for (h.t.ctx.nodes.items, 0..) |node, index| {
            if (node.content != .text or std.mem.indexOf(u8, node.content.text.str, "INT8") == null) continue;
            const r = node.rect;
            if (r.x < chip.x or r.y < chip.y or r.x + r.w > chip.x + chip.w + 1 or r.y + r.h > chip.y + chip.h + 1) continue;
            try visibleText(&h, @intCast(index));
            found = true;
        }
        try testing.expect(found);
    };
}

test "local click: empty search opens local model settings through accessibility on the chosen Mac" {
    if (!mac) return;
    for ([_]?[]const u8{ null, "peer" }) |device| {
        var h: Harness = undefined;
        try h.init(cloud, stopped, inkling);
        defer h.deinit();
        if (device) |id| {
            h.a.pickDraftDevice(id);
            h.draw();
        }
        h.a.togglePicker();
        h.draw();
        h.t.typeText("غير موجود");
        h.draw();
        const manage = for (h.t.ctx.a11y_items.items) |item| {
            if (std.mem.eql(u8, item.label, "Manage local models")) break item;
        } else return error.MissingManageLocalModels;
        try testing.expect(manage.enabled);
        h.t.ctx.a11yPress(h.t.ctx.node(manage.node_index).id);
        h.t.frame();
        h.draw();
        try testing.expect(h.a.view.settings_open and h.a.settings.section == .harnesses);
        try testing.expect(h.a.picker == .none);
        if (device) |id| {
            try testing.expectEqualStrings(id, h.a.view.agents.target orelse return error.MissingSettingsHost);
            try testing.expectEqualStrings(id, h.a.draftDevice().?);
        } else try testing.expect(h.a.view.agents.target == null);
        inline for (.{ "EnsureNativeModel", "StopNativeFlint", "StartNativeFlint", "StartNativeModelDownload" }) |method| {
            try testing.expectEqual(@as(usize, 0), h.count(method));
        }
        try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
        try testing.expectEqualStrings(draft, h.a.composer.text());
    }
}

test "local click: a stale catalog route cannot bypass a pending host status" {
    if (!mac) return;
    const stale =
        \\[{"id":"demo/cloud","label":"Cloud Demo","reasoningLevels":["high"]},
        \\ {"id":"nanoattention/muse-glimmer-1.5-30b","label":"Stale INT4 route","billing":"local"}]
    ;
    var h: Harness = undefined;
    try h.init(stale, stopped, inkling);
    defer h.deinit();
    h.a.engine.hold = true;
    try h.open();
    h.t.typeText("Stale INT4 route");
    h.draw();
    try testing.expect(h.count("GetNativeFlintStatus") > 0);
    if (h.inside("Stale INT4 route")) |row| {
        h.click(row);
        if (h.a.view.model_picker.stage != null) {
            h.t.key(.enter);
            h.draw();
        }
    }
    try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
    try testing.expectEqual(@as(usize, 0), h.count("EnsureNativeModel"));
    try h.noSideEffects();
    try h.release();
    if (h.a.view.model_picker.stage != null) {
        h.t.key(.enter);
        h.draw();
    }
    try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
    if (h.a.picker != .none) {
        h.a.togglePicker();
        h.draw();
    }
    h.a.togglePicker();
    h.draw();
    try h.choose(.inkling);
    try h.ensureRequest(.inkling);
    try h.selected("nanoattention/inkling-2-mini");
}

test "local click: a running reply with the right kind but wrong route never selects it" {
    if (!mac) return;
    const wrong = machine ++
        \\"modelKind":"inkling","modelId":"inkling-2-mini-wrong","state":"running"}
    ;
    var h: Harness = undefined;
    try h.init(cloud, stopped, wrong);
    defer h.deinit();
    try h.open();
    try h.choose(.inkling);
    try h.ensureRequest(.inkling);
    try testing.expectEqualStrings("demo/cloud", h.a.target().model.?);
    try testing.expect(h.t.containsText("Settings → Agents → NanoAttention"));
}
