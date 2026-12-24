//! The model picker's chip is its one on-screen control, and it works from
//! the keyboard as from the pointer. The action's other ways in (the
//! `openModelPicker` shortcut, the palette's Switch model and `/model`) are
//! the one action system, not extra controls: each opens the same picker,
//! hung from that chip and ready to type. Driven headlessly on made-up
//! chats, agents and models; no engine, no person's data.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const shortcuts = @import("shortcuts.zig");
const completion = @import("composer_completion.zig");
const rules = @import("completion_rules.zig");
const theme = @import("theme.zig");
const S = ui.Shortcut;
const testing = std.testing;

const catalog =
    \\[{"id":"openai/synthetic-fast","label":"Synthetic Fast","description":"128k context","maker":"openai","billing":"credits","reasoningLevels":["low","high"]},
    \\ {"id":"openai/synthetic-max","label":"Synthetic Max","description":"256k context","maker":"openai","billing":"credits","reasoningLevels":["high","max"]}]
;

/// An agent whose own command list has no `model`.
const no_model_commands =
    \\{"ListCommands":[{"name":"goal","description":"Synthetic goal command"},{"name":"compact","description":"Compact the synthetic context"}],"ListSkills":[],"QueueCommand":{"commandId":"synthetic-command"},"FocusChat":{},"Mutate":{}}
;
/// An agent with a `model` command of its own.
const own_model_commands =
    \\{"ListCommands":[{"name":"model","description":"Synthetic agent model command"},{"name":"compact","description":"Compact the synthetic context"}],"ListSkills":[],"QueueCommand":{"commandId":"synthetic-command"},"FocusChat":{},"Mutate":{}}
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, scene: []const u8) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = true;
        h.a.device_id = try testing.allocator.dupe(u8, "studio");
        h.a.new_harness = try testing.allocator.dupe(u8, "graff");
        h.a.models_for = try testing.allocator.dupe(u8, "graff");
        try replace(&h.a.devices,
            \\[{"id":"studio","name":"Studio"}]
        );
        try replace(&h.a.spaces,
            \\[{"id":"fieldnotes","deviceId":"studio","path":"/synthetic/fieldnotes"}]
        );
        try replace(&h.a.chats,
            \\[{"id":"cedar","deviceId":"studio","title":"Cedar layout audit","spaceId":"fieldnotes","cwd":"/synthetic/fieldnotes","archived":false,"config":{"harness":"graff","model":"openai/synthetic-fast","reasoning":"high"}},
            \\ {"id":"rowan","deviceId":"studio","title":"Rowan palette review","spaceId":"fieldnotes","cwd":"/synthetic/fieldnotes","archived":false,"config":{"harness":"graff","model":"openai/synthetic-max","reasoning":"high"}}]
        );
        try replace(&h.a.harnesses,
            \\[{"id":"graff","name":"graff","enabled":true},{"id":"codex","name":"Codex","enabled":true}]
        );
        try replace(&h.a.models, catalog);
        h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
        h.a.engine.state = .connected;
        h.a.openChat("cedar", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = true, .theme = theme.ui(true) });
        h.draw();
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    /// The catalog's answers delivered and drawn.
    fn draw(h: *Harness) void {
        for (0..2) |_| {
            _ = h.a.engine.pump();
            h.t.ctx.changed = true;
            h.t.settle(2);
        }
    }

    fn draft(h: *Harness, text: []const u8) void {
        h.a.composer.set(text);
        h.a.composer.want_caret = text.len;
        h.a.view.focus_composer = true;
        h.draw();
    }

    fn press(h: *Harness, key: S) void {
        _ = h.t.shortcut(key);
        h.t.settle(1);
    }

    /// The node the chip is drawn as, by the rect it last had.
    fn chip(h: *Harness) !u32 {
        const anchor = h.a.view.chip_anchor orelse return error.MissingChip;
        for (h.t.ctx.nodes.items, 0..) |node, i| {
            if (node.interactive and std.meta.eql(node.rect, anchor)) return @intCast(i);
        }
        return error.MissingChip;
    }

    fn chipId(h: *Harness) !u64 {
        return h.t.ctx.node(try h.chip()).id;
    }

    /// Tab from the message box until the chip has the focus, as a person
    /// with no pointer does.
    fn tabToChip(h: *Harness) !void {
        h.a.view.focus_composer = true;
        h.t.settle(1);
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        const want = try h.chipId();
        for (0..64) |_| {
            h.t.key(.tab);
            h.t.settle(1);
            if (h.t.ctx.focus == want) return;
        }
        return error.ChipNotInFocusOrder;
    }

    /// The chip where it is drawn once it has stopped moving, as a person
    /// aims at it. `chip_anchor` is the rect laid out a frame earlier, and
    /// the chip's slide and width change run on scheduled frames that
    /// `settle` doesn't wait for: a split pane's chip moves for about ten
    /// frames after it opens.
    fn restingChip(h: *Harness) !ui.Rect {
        var last: ?ui.Rect = null;
        var still: usize = 0;
        for (0..240) |_| {
            h.t.frame();
            const now = h.a.view.chip_anchor orelse {
                last = null;
                still = 0;
                continue;
            };
            still = if (last != null and std.meta.eql(last.?, now)) still + 1 else 0;
            last = now;
            if (still >= 3) return now;
        }
        return error.ChipNeverSettled;
    }

    fn clickChip(h: *Harness) !void {
        const chip_rect = try h.restingChip();
        h.t.click(chip_rect.x + chip_rect.w / 2, chip_rect.y + chip_rect.h / 2);
        h.t.settle(1);
    }

    /// `label` drawn in the card, above the chip and under the title bar,
    /// where the tab's second line names the model too.
    fn inCard(h: *Harness, label: []const u8) ?ui.Rect {
        const chip_rect = h.a.view.chip_anchor orelse return null;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |t| if (std.mem.eql(u8, t.str, label) and n.rect.y + n.rect.h < chip_rect.y and n.rect.y > @import("panel_chrome.zig").header_height) return n.rect,
            else => {},
        };
        return null;
    }

    fn clickInCard(h: *Harness, label: []const u8) !void {
        const r = h.inCard(label) orelse return error.MissingCardText;
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.t.settle(1);
    }

    /// The card is closed, the message box has the keys, and typing goes
    /// into the draft.
    fn expectKeysInDraft(h: *Harness) !void {
        try testing.expectEqual(.none, h.a.picker);
        h.t.settle(1);
        try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
        try testing.expect(h.t.ctx.focus != try h.chipId());
        h.t.typeText("hi");
        h.t.settle(1);
        try testing.expectEqualStrings("hi", h.a.composer.text());
    }

    fn chatModel(h: *Harness) []const u8 {
        const ch = h.a.findChat("cedar") orelse return "";
        return ch.model orelse "";
    }

    fn chipRing(h: *Harness) !bool {
        return h.t.ctx.node(try h.chip()).style.border != null;
    }

    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }
};

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

/// The picker is open on its model list, hung from the composer's chip
/// (the same anchor the chip's own card uses), with the search taking the
/// keys: what the shortcut, the palette and `/model` all open.
fn expectListFromChip(h: *Harness) !void {
    h.t.settle(1);
    try testing.expect(h.a.picker == .model);
    const p = &h.a.view.model_picker;
    try testing.expect(p.stage == null);
    const chip = h.a.view.chip_anchor orelse return error.MissingChip;
    const anchor = p.anchor orelse return error.MissingAnchor;
    try testing.expectEqualDeep(chip, anchor);
    // The card grows from the chip: its rows sit over it, from its leading edge.
    const row = h.inCard("Synthetic Fast") orelse return error.MissingCardText;
    try testing.expect(row.x >= chip.x and row.x < chip.x + @import("view_picker.zig").menu_width);
    // Ready to type: the keys go to the search, not the draft.
    const draft_before = h.a.composer.text().len;
    h.t.typeText("max");
    h.t.settle(1);
    try testing.expectEqualStrings("max", p.query.text());
    try testing.expectEqual(draft_before, h.a.composer.text().len);
}

test "model picker entry: the openModelPicker shortcut opens the same picker from the chip, ready to type" {
    // Kept in Settings > Shortcuts, at its default.
    var listed = false;
    for (shortcuts.all) |entry| if (std.mem.eql(u8, entry.key, "openModelPicker")) {
        listed = true;
        try testing.expectEqualStrings("mod-/", entry.default);
    };
    try testing.expect(listed);
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    h.press(.{ .key = '/', .cmd = true });
    try expectListFromChip(&h);
    // The same chord closes it and gives the keys back to the message box.
    h.press(.{ .key = '/', .cmd = true });
    try h.expectKeysInDraft();
}

test "model picker entry: the palette's Switch model opens the same picker from the chip, ready to type" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    const view_palette = @import("view_palette.zig");
    view_palette.toggle(&h.a, .preserve_tabs);
    h.t.settle(1);
    h.a.view.palette.query.set("switch model");
    h.t.settle(1);
    try h.t.clickText("Switch model");
    h.t.settle(1);
    try testing.expect(!h.a.view.palette.open);
    try expectListFromChip(&h);
    h.press(.{ .key = S.escape });
    try h.expectKeysInDraft();
}

test "model picker entry: the app's /model opens the same picker from the chip, ready to type" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rows = try completion.entries(&h.a, arena.allocator(), rules.token("/model", 6).?);
    var app_model = false;
    for (rows) |e| if (std.mem.eql(u8, e.name, "model")) {
        if (e.action) |act| app_model = act == .model;
    };
    try testing.expect(app_model);
    h.draft("/model");
    h.press(.{ .key = S.tab });
    h.draw();
    try testing.expectEqualStrings("", h.a.composer.text());
    try expectListFromChip(&h);
}

test "model picker entry: beside an agent's own /model, /harness:model sent in full opens the same picker from the chip" {
    var h: Harness = undefined;
    try h.init(own_model_commands);
    defer h.deinit();
    // The agent's command keeps its name and sends; it opens no picker.
    h.draft("/model");
    h.press(.{ .key = S.tab });
    h.draw();
    try testing.expectEqualStrings("/model ", h.a.composer.text());
    try testing.expectEqual(.none, h.a.picker);
    // The menu offers no `/harness:model` row here; Return sends it as typed.
    h.draft("/harness:model");
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const rows = try completion.entries(&h.a, arena.allocator(), rules.token("/harness:model", 14).?);
    try testing.expectEqual(@as(usize, 0), rows.len);
    h.t.textOps(&.{.{ .command = .insert_newline }});
    h.draw();
    try testing.expectEqualStrings("", h.a.composer.text());
    try expectListFromChip(&h);
}

test "model picker entry: clicking the chip opens the compact card" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    try testing.expectEqual(.none, h.a.picker);
    const chip = h.a.view.chip_anchor orelse return error.MissingChip;
    h.t.click(chip.x + chip.w / 2, chip.y + chip.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.picker == .model);
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    // The full list is the same card's: its model row expands it, Escape
    // comes back to the compact card.
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.model_picker.stage == null);
    try testing.expect(h.a.view.model_picker.can_return_compact);
    h.press(.{ .key = S.escape });
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    h.press(.{ .key = S.escape });
    try testing.expectEqual(.none, h.a.picker);
}

test "model picker entry: Tab reaches the chip, it shows its focus, Return opens it and Escape returns to the message box" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    try h.tabToChip();
    const chip = try h.chip();
    // A visible focus state: the accent ring, painted.
    const ring = h.t.ctx.node(chip).style.border orelse return error.MissingFocusRing;
    try testing.expectEqualDeep(theme.colors(true).accent, ring);
    try testing.expect(h.t.ctx.node(chip).style.border_width > 0);
    var found = false;
    for (h.t.ctx.a11y_items.items) |item| if (item.node_index == chip) {
        found = true;
        try testing.expectEqual(ui.access.Role.button, item.role);
    };
    try testing.expect(found);
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expect(h.a.picker == .model);
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    h.snap("compact-card-from-keyboard");
    // Escape closes it, and (today's rule for the compact card) the message
    // box has the focus again.
    h.press(.{ .key = S.escape });
    try testing.expectEqual(.none, h.a.picker);
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    // Space opens it as Return does.
    try h.tabToChip();
    h.t.typeText(" ");
    h.t.settle(1);
    try testing.expect(h.a.picker == .model);
    try testing.expect(h.a.view.model_picker.stage.?.compact);
}

test "model picker entry: the chip opens the same card in a window, full screen, one pane and a split's focused pane" {
    try chipOpensEverywhere();
}

test "model picker entry: with Windows caption buttons, the chip opens the same card in a window, full screen, one pane and a split's focused pane" {
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    try chipOpensEverywhere();
}

fn chipOpensEverywhere() !void {
    for ([_]bool{ false, true }) |full_screen| for ([_]bool{ false, true }) |split| {
        errdefer std.debug.print("chip case: full_screen={} split={}\n", .{ full_screen, split });
        var h: Harness = undefined;
        try h.init(no_model_commands);
        defer h.deinit();
        if (split) {
            h.a.splitPane(.horizontal);
            h.t.settle(1);
        }
        if (full_screen) {
            h.a.setFullScreen(true);
            h.t.settle(1);
        }
        // By pointer, once the chip has come to rest where it is drawn.
        try h.clickChip();
        try testing.expect(h.a.picker == .model);
        try testing.expect(h.a.view.model_picker.stage.?.compact);
        h.press(.{ .key = S.escape });
        try testing.expectEqual(.none, h.a.picker);
        // By keyboard.
        try h.tabToChip();
        h.t.key(.enter);
        h.t.settle(1);
        try testing.expect(h.a.picker == .model);
        try testing.expect(h.a.view.model_picker.stage.?.compact);
        h.press(.{ .key = S.escape });
        try testing.expectEqual(.none, h.a.picker);
        // The shortcut opens the same picker from the same chip.
        h.press(.{ .key = '/', .cmd = true });
        try expectListFromChip(&h);
        h.press(.{ .key = S.escape });
        try testing.expectEqual(.none, h.a.picker);
    };
}

/// A split's new pane slides its composer in, and its chip grows from the
/// loader to its label, over the first frames: a frame-paced settle can end
/// while it still moves (it did on the Windows runner). A click on the chip
/// then still opens its card, in a window and in full screen, with this
/// host's caption room and with Windows'.
fn chipOpensWhileSplitSettles() !void {
    for ([_]bool{ false, true }) |full_screen| for (1..12) |frames| {
        errdefer std.debug.print("split case: full_screen={} frames={d}\n", .{ full_screen, frames });
        var h: Harness = undefined;
        try h.init(no_model_commands);
        defer h.deinit();
        if (full_screen) h.a.setFullScreen(true);
        h.a.splitPane(.horizontal);
        for (0..frames) |_| h.t.frame();
        try h.clickChip();
        try testing.expect(h.a.picker == .model);
        try testing.expect(h.a.view.model_picker.stage.?.compact);
    };
}

test "model picker entry: a click on the chip opens its card while a new split pane is still settling" {
    try chipOpensWhileSplitSettles();
}

test "model picker entry: with Windows caption buttons, a click on the chip opens its card while a new split pane is still settling" {
    const caption = @import("window_chrome.zig");
    caption.useMetricsOf(.windows);
    defer caption.useMetricsOf(@import("builtin").os.tag);
    try chipOpensWhileSplitSettles();
}

test "model picker entry: picking a model by pointer, the card closes and typing goes into the draft" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    try h.clickChip();
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    // The compact card's model row expands to the list; a model there is
    // picked live and the compact card comes back showing it.
    try h.clickInCard("Synthetic Fast");
    try testing.expect(h.a.view.model_picker.stage == null);
    try h.clickInCard("Synthetic Max");
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    try testing.expectEqualStrings("openai/synthetic-max", h.chatModel());
    // Closed by a click outside it.
    h.t.click(1100, 200);
    h.t.settle(1);
    try h.expectKeysInDraft();
}

test "model picker entry: picking a model by keyboard, the card closes and typing goes into the draft" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    try h.tabToChip();
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    // Return expands to the list, the arrows move, Return picks.
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.model_picker.stage == null);
    h.press(.{ .key = S.down });
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.model_picker.stage.?.compact);
    try testing.expect(!std.mem.eql(u8, "openai/synthetic-fast", h.chatModel()));
    h.press(.{ .key = S.escape });
    try h.expectKeysInDraft();
}

test "model picker entry: a click outside the card gives the keys to the message box, not the chip" {
    for ([_]bool{ false, true }) |keyboard| {
        var h: Harness = undefined;
        try h.init(no_model_commands);
        defer h.deinit();
        if (keyboard) {
            try h.tabToChip();
            h.t.key(.enter);
            h.t.settle(1);
        } else try h.clickChip();
        try testing.expect(h.a.picker == .model);
        h.t.click(1100, 200);
        h.t.settle(1);
        try h.expectKeysInDraft();
    }
}

test "model picker entry: Space on the focused chip closes its card and gives the keys to the message box" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    try h.tabToChip();
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expect(h.a.picker == .model);
    h.t.typeText(" ");
    h.t.settle(1);
    try h.expectKeysInDraft();
}

test "model picker entry: a pointer click on the chip never paints the keyboard focus ring" {
    var h: Harness = undefined;
    try h.init(no_model_commands);
    defer h.deinit();
    try h.clickChip();
    try testing.expect(h.a.picker == .model);
    try testing.expect(!try h.chipRing());
    h.press(.{ .key = S.escape });
    try testing.expect(!try h.chipRing());
    // Keyboard focus paints it; a click afterwards takes it off again.
    try h.tabToChip();
    try testing.expect(try h.chipRing());
    try h.clickChip();
    try testing.expect(h.a.picker == .model);
    try testing.expect(!try h.chipRing());
}
