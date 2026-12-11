//! First-run setup (view_setup.zig), driven headlessly as a person would:
//! Graff first and picked, Return through the questions, and the answers
//! landing on the new chat and Settings.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const setup = @import("view_setup.zig");
const shortcuts = @import("shortcuts.zig");
const S = ui.Shortcut;

const testing = std.testing;

const harnesses =
    \\[{"id":"graff","name":"graff","installed":true,"enabled":true,"reasoningLevels":["low","medium","high"]},
    \\ {"id":"claude-code","name":"Claude Code","installed":true,"enabled":false},
    \\ {"id":"codex","name":"Codex","installed":false,"enabled":false}]
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.new_harness = try testing.allocator.dupe(u8, "codex");
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, harnesses, .{});
        defer parsed.deinit();
        try h.a.harnesses.replace(parsed.value);
        h.a.view.setup_checked = true;
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = true });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn press(h: *Harness, s: S) void {
        _ = h.t.shortcut(s);
        h.t.settle(1);
    }
};

test "setup starts on Graff, picked and recommended, with the extras as this device has them" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Start with Graff"));
    try testing.expect(h.t.hasText("Recommended"));
    try testing.expect(h.t.hasText("Optional, ready"));
    try testing.expect(h.t.hasText("Not installed on this computer"));
    try testing.expect(h.t.hasText("curl -fsSL https://chatgpt.com/codex/install.sh | sh"));
    try testing.expect(h.t.hasText("Copy"));
    var step_buf: [24]u8 = undefined;
    try testing.expect(h.t.hasText(try std.fmt.bufPrint(&step_buf, "1 of {d}", .{setup.questions})));
}

test "first-run setup with neither Claude Code nor ChatGPT CLI installed offers one-click install, copyable commands, and enables after install" {
    const missing =
        \\[{"id":"graff","name":"graff","installed":true,"enabled":true,"reasoningLevels":["low","medium","high"]},
        \\ {"id":"claude-code","name":"Claude Code","installed":false,"enabled":false,"canInstall":true},
        \\ {"id":"codex","name":"Codex","installed":false,"enabled":false,"canInstall":true}]
    ;
    const after_install =
        \\[{"id":"graff","name":"graff","installed":true,"enabled":true,"reasoningLevels":["low","medium","high"]},
        \\ {"id":"claude-code","name":"Claude Code","installed":true,"enabled":true,"canInstall":false},
        \\ {"id":"codex","name":"Codex","installed":false,"enabled":false,"canInstall":true}]
    ;
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var p_missing = try std.json.parseFromSlice(std.json.Value, testing.allocator, missing, .{});
    defer p_missing.deinit();
    try h.a.harnesses.replace(p_missing.value);
    const scene_body = try std.fmt.allocPrint(
        testing.allocator,
        "{{\"GetAutonomy\":{{\"autonomy\":\"workspace\",\"chosen\":false}},\"ListModels\":{{\"models\":[]}},\"InstallHarness\":{s},\"CancelInstall\":{{}},\"SetHarnessEnabled\":{s}}}",
        .{ after_install, after_install },
    );
    defer testing.allocator.free(scene_body);
    if (h.a.engine.scene) |*sc| sc.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene_body, .{});
    h.a.engine.state = .connected;

    setup.open(&h.a, 0);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Set up your coding CLIs"));
    try testing.expect(h.t.hasText("Install both"));
    try testing.expect(h.t.hasText("Check again"));
    try testing.expect(h.t.hasText("curl -fsSL https://claude.ai/install.sh | bash"));

    try h.t.clickText("Copy");
    h.t.settle(1);
    try testing.expect(h.t.hasText("Copied"));
    try testing.expectEqualStrings("curl -fsSL https://claude.ai/install.sh | bash", h.t.clipboard.items);

    try h.t.clickText("Install CLI");
    h.t.settle(1);
    var sent_install = false;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"InstallHarness\"") != null and
            std.mem.indexOf(u8, frame, "\"claude-code\"") != null)
            sent_install = true;
    }
    try testing.expect(sent_install);
    try testing.expect(h.a.view.setup.?.installing == null);
    try testing.expect(h.a.view.setup.?.extras_on[0]);
    try testing.expect(h.t.hasText("Optional, on"));

    // Hold the second install's queued reply before rendering to inspect the
    // in-flight spinner and Cancel button before the next frame pumps it.
    setup.installExtra(&h.a, 1);
    const held = try h.a.engine.queued.toOwnedSlice(testing.allocator);
    defer {
        for (held) |frame| testing.allocator.free(frame);
        testing.allocator.free(held);
    }
    h.t.settle(1);
    try testing.expectEqual(@as(?usize, 1), h.a.view.setup.?.installing);
    try testing.expect(h.t.hasText("Installing CLI on this computer…"));
    try testing.expect(h.t.hasText("Cancel"));

    try h.t.clickText("Cancel");
    h.t.settle(1);
    try testing.expect(h.a.view.setup.?.installing == null);
    var sent_cancel = false;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"CancelInstall\"") != null and
            std.mem.indexOf(u8, frame, "\"codex\"") != null)
            sent_cancel = true;
    }
    try testing.expect(sent_cancel);
}

test "Return walks the questions; Escape goes back; the answers land" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("How hard should it think?"));
    h.press(.{ .key = S.escape });
    try testing.expect(h.t.hasText("Start with Graff"));
    h.press(.{ .key = S.enter });
    h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("How much can it do without asking?"));
    try testing.expect(h.t.hasText("Workspace"));
    h.press(.{ .key = S.left });
    try testing.expectEqual(setup.Autonomy.read_only, h.a.view.setup.?.autonomy);
    h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("Ping you when it needs you?"));
    try h.t.clickText("No, I'll check in");
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    if (setup.questions > 4) h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("Your first agent is ready"));
    try testing.expect(h.t.hasText("Read only"));
    try h.t.clickText("Tour this project");
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.setup == null);
    try testing.expectEqualStrings("graff", h.a.new_harness);
    try testing.expect(!h.a.settings.get(.notifications_enabled));
    try testing.expect(std.mem.startsWith(u8, h.a.composer.text(), "Tour this project"));
}

const ready_shortcut_names = [_][]const u8{ "Command palette", "New chat", "Split chat right" };
const mac = @import("builtin").os.tag == .macos;
const palette_badge = if (mac) "⌘K" else "Ctrl+K";
const new_chat_default = if (mac) "⌘T" else "Ctrl+T";
const new_chat_fallback = if (mac) "⌘N" else "Ctrl+N";
const split_right_default = if (mac) "⌘D" else "Ctrl+D";
const new_chat_remapped = if (mac) "⇧⌘Y" else "Ctrl+Shift+Y";
const split_right_remapped = if (mac) "⌃⌥Right" else "Ctrl+Alt+Right";

fn setReadyBinding(a: *App, key: []const u8, combo: []const u8) !void {
    for (shortcuts.all) |entry| if (entry.slot == null and std.mem.eql(u8, entry.key, key)) {
        a.settings.setCombo(entry, combo);
        return;
    };
    return error.UnknownAction;
}

fn readyText(t: *const ui.Tester, text: []const u8) !u32 {
    var index: ?u32 = null;
    for (t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |content| if (std.mem.eql(u8, text, content.str)) {
            if (index != null) {
                std.debug.print("Ready draws {s} twice\n", .{text});
                return error.DuplicateReadyText;
            }
            index = @intCast(i);
        },
        else => {},
    };
    return index orelse {
        std.debug.print("Ready did not draw {s}\n", .{text});
        return error.MissingReadyText;
    };
}

fn containsNode(t: *const ui.Tester, ancestor: u32, node: u32) bool {
    var at = node;
    while (at != std.math.maxInt(u32)) : (at = t.ctx.nodes.items[at].parent) {
        if (at == ancestor) return true;
    }
    return false;
}

fn readyHintGroup(t: *const ui.Tester, labels: []const u32, label: u32) u32 {
    var group = label;
    while (t.ctx.nodes.items[group].parent != std.math.maxInt(u32)) {
        const parent = t.ctx.nodes.items[group].parent;
        for (labels) |other| {
            if (other != label and containsNode(t, parent, other)) return group;
        }
        group = parent;
    }
    return group;
}

/// Each displayed key belongs to its action's group, below both starter prompts.
fn expectReadyShortcuts(t: *ui.Tester, new_chat: []const u8, split_right: ?[]const u8) !void {
    const tour = t.findText("Tour this project") orelse return error.MissingTourPrompt;
    const bug = t.findText("Fix a small bug") orelse return error.MissingBugPrompt;
    const prompts_bottom = @max(tour.y + tour.h, bug.y + bug.h);
    var labels: [ready_shortcut_names.len]u32 = undefined;
    for (ready_shortcut_names, &labels) |name, *label| label.* = try readyText(t, name);
    const badges = [_]?[]const u8{ palette_badge, new_chat, split_right };
    const nodes = t.ctx.nodes.items;
    for (labels, badges) |label, badge| {
        try testing.expect(nodes[label].rect.y >= prompts_bottom);
        const group = readyHintGroup(t, &labels, label);
        if (badge) |keys| {
            const cap = try readyText(t, keys);
            try testing.expect(nodes[cap].rect.y >= prompts_bottom);
            try testing.expect(containsNode(t, group, cap));
        } else {
            for (nodes, 0..) |node, i| {
                if (i == label or !containsNode(t, group, @intCast(i))) continue;
                if (node.content == .text) {
                    std.debug.print("Ready drew an unexpected key {s}\n", .{node.content.text.str});
                    return error.UnexpectedReadyBadge;
                }
            }
        }
    }
}

test "Ready shortcut hints show the three platform defaults underneath both starter prompts" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, setup.questions - 1);
    h.t.settle(1);
    for (ready_shortcut_names) |name| try testing.expect(!h.t.hasText(name));

    h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("Your first agent is ready"));
    try expectReadyShortcuts(&h.t, new_chat_default, split_right_default);
}

test "Ready shortcut hints follow both live remaps and keep the fixed command palette key" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, setup.questions);
    h.t.settle(1);

    try setReadyBinding(&h.a, "newSession", "mod-shift-y");
    try setReadyBinding(&h.a, "splitTerminal", "ctrl-alt-right");
    h.t.settle(1);
    try expectReadyShortcuts(&h.t, new_chat_remapped, split_right_remapped);
    try testing.expect(!h.t.hasText(new_chat_default));
    try testing.expect(!h.t.hasText(new_chat_fallback));
    try testing.expect(!h.t.hasText(split_right_default));

    h.press(.{ .key = S.escape });
    for (ready_shortcut_names) |name| try testing.expect(!h.t.hasText(name));
    h.press(.{ .key = S.enter });
    try expectReadyShortcuts(&h.t, new_chat_remapped, split_right_remapped);
}

test "Ready shortcut hints show the New chat fallback and remove stale keys when bindings are cleared" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try setReadyBinding(&h.a, "splitTerminal", "ctrl-alt-right");
    setup.open(&h.a, setup.questions);
    h.t.settle(1);

    try setReadyBinding(&h.a, "newSession", "");
    h.t.settle(1);
    try expectReadyShortcuts(&h.t, new_chat_fallback, split_right_remapped);
    try testing.expect(!h.t.hasText(new_chat_default));

    try setReadyBinding(&h.a, "splitTerminal", "");
    h.t.settle(1);
    try expectReadyShortcuts(&h.t, new_chat_fallback, null);
    try testing.expect(!h.t.hasText(split_right_default));
    try testing.expect(!h.t.hasText(split_right_remapped));
}

test "Ready shortcut hints include the minus key in a remap that opens a new chat" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const minus: S = .{ .key = '-', .cmd = mac, .ctrl = !mac, .alt = true };
    var buf: [64]u8 = undefined;
    try setReadyBinding(&h.a, "newSession", shortcuts.fromShortcut(&buf, minus) orelse return error.UnrecordableReadyShortcut);
    setup.open(&h.a, setup.questions);
    h.t.settle(1);
    const badge = if (mac) "⌥⌘-" else "Ctrl+Alt+-";
    const drew_minus_badge = h.t.hasText(badge);

    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.setup == null);
    const tabs_before = h.a.tabs.items.items.len;
    h.press(minus);
    try testing.expectEqual(tabs_before + 1, h.a.tabs.items.items.len);
    if (!drew_minus_badge) {
        std.debug.print("Ready omitted the minus from {s}\n", .{badge});
        return error.MissingReadyText;
    }
}

test "Ready shortcut hints omit a Split chat right chord that dispatches to New chat" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try setReadyBinding(&h.a, "newSession", "");
    try setReadyBinding(&h.a, "splitTerminal", "mod-n");
    setup.open(&h.a, setup.questions);
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    const tabs_before = h.a.tabs.items.items.len;
    const strip = @import("view_tab_strip.zig");
    const panes_before = strip.chatCount(&h.a);
    h.press(.{ .key = 'n', .cmd = true });
    try testing.expectEqual(tabs_before + 1, h.a.tabs.items.items.len);
    try testing.expectEqual(panes_before, strip.chatCount(&h.a));

    setup.open(&h.a, setup.questions);
    h.t.settle(1);
    try expectReadyShortcuts(&h.t, new_chat_fallback, null);
}

test "Ready shortcut hints stay readable in a narrow window and fullscreen" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try setReadyBinding(&h.a, "newSession", "ctrl-alt-shift-right");
    const long_badge = if (mac) "⌃⌥⇧Right" else "Ctrl+Alt+Shift+Right";
    setup.open(&h.a, setup.questions);
    h.t.resize(760, 480);
    h.t.settle(1);
    h.t.scroll(380, 240, -1_000);
    const visible = ready_shortcut_names ++ [_][]const u8{ palette_badge, long_badge, split_right_default };
    for ([_]bool{ false, true }) |fullscreen| {
        if (fullscreen) {
            h.a.setFullScreen(true);
            h.t.resize(1600, 900);
            h.t.settle(1);
        }
        try expectReadyShortcuts(&h.t, long_badge, split_right_default);
        for (visible) |caption| {
            const i = try readyText(&h.t, caption);
            const rect = h.t.ctx.nodes.items[i].rect;
            try testing.expect(rect.x >= 0 and rect.x + rect.w <= h.t.size.w);
            try testing.expect(rect.y >= 0 and rect.y + rect.h <= h.t.size.h);
        }
    }
}

test "Skip setup leaves the defaults alone" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 1);
    h.t.settle(1);
    try h.t.clickText("Skip setup");
    h.t.settle(1);
    try testing.expect(h.a.view.setup == null);
    try testing.expectEqualStrings("codex", h.a.new_harness);
    try testing.expect(h.a.settings.get(.notifications_enabled));
}

test "onboarding renders as a dedicated opaque screen that hides and blocks the workspace below" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.dark = false;
    h.a.settings.setText("surface", "frosted");
    var chats_json = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"c1","deviceId":"local","title":"Cedar Notes","archived":false}]
    , .{});
    defer chats_json.deinit();
    try h.a.chats.replace(chats_json.value);
    h.a.openChat("c1", null);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Cedar Notes"));

    setup.open(&h.a, 0);
    h.t.settle(1);
    if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}/setup-screen.png", .{std.mem.span(dir)})) |path| {
            h.t.screenshot(path) catch {};
        } else |_| {}
    }

    // Setup content is visible, while nothing from the workspace/sidebar/tab strip is mounted underneath.
    try testing.expect(h.t.hasText("Start with Graff"));
    try testing.expect(!h.t.hasText("Cedar Notes"));
    try testing.expect(!h.t.hasText("New session"));

    // Setup panes are fully opaque even when frosted glass is enabled.
    var saw_full_root = false;
    for (h.t.ctx.nodes.items) |node| {
        if (@abs(node.rect.w - 1200) < 0.5 and @abs(node.rect.h - 780) < 0.5 and node.style.background != null) {
            try testing.expectApproxEqAbs(@as(f32, 1.0), node.style.background.?.a, 0.001);
            saw_full_root = true;
        }
    }
    try testing.expect(saw_full_root);

    // Workspace shortcuts (e.g. Cmd+T) are blocked while onboarding is active.
    const tabs_before = h.a.tabs.items.items.len;
    h.press(.{ .key = 't', .cmd = true });
    try testing.expectEqual(tabs_before, h.a.tabs.items.items.len);
    try testing.expect(h.a.view.setup != null);

    // Skipping onboarding restores the workspace cleanly.
    try h.t.clickText("Skip setup");
    h.t.settle(1);
    try testing.expect(h.a.view.setup == null);
    try testing.expect(h.t.hasText("Cedar Notes"));
}

test "onboarding queries autonomy and Graff models once the engine connects after cold open" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.state = .disconnected;
    setup.open(&h.a, 0);
    h.t.settle(1);
    try testing.expect(!h.a.view.setup.?.engine_seeded);
    try testing.expectEqual(@as(usize, 0), h.a.engine.sent.items.len);

    // Engine finishes connecting while onboarding is already on screen.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GetAutonomy":{"autonomy":"read-only","chosen":true},"ListModels":{"models":[{"id":"graff-test","label":"Graff Test"}]}}
    , .{});
    h.a.engine.state = .connected;
    h.t.settle(2);
    while (h.a.engine.pump()) {}
    h.t.settle(1);
    try testing.expect(h.a.view.setup.?.engine_seeded);
    var saw_autonomy = false;
    var saw_models = false;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "\"GetAutonomy\"") != null) saw_autonomy = true;
        if (std.mem.indexOf(u8, frame, "\"ListModels\"") != null) saw_models = true;
    }
    try testing.expect(saw_autonomy);
    try testing.expect(saw_models);
    try testing.expectEqual(setup.Autonomy.read_only, h.a.view.setup.?.autonomy);
}

test "onboarding stays within narrow and short window bounds without clipping controls" {
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.dark = false;
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, harnesses, .{});
    defer parsed.deinit();
    try a.harnesses.replace(parsed.value);
    a.view.setup_checked = true;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 760, .height = 520, .dark = false });
    defer t.deinit();

    setup.open(&a, 0);
    t.settle(2);
    if (std.c.getenv("NANO_UX_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        if (std.fmt.bufPrint(&buf, "{s}/after-setup-narrow.png", .{std.mem.span(dir)})) |path| {
            t.screenshot(path) catch {};
        } else |_| {}
    }

    try testing.expect(setup.layoutMetrics(760).stacked);
    try testing.expect(t.hasText("Skip setup"));
    try testing.expect(t.hasText("Next"));
    try testing.expect(t.hasText("Ready locally — sign in to CodeGraff anytime in Settings"));
    for (t.ctx.nodes.items) |node| {
        if (node.rect.w > 0 and node.rect.h > 0) {
            try testing.expect(node.rect.x + node.rect.w <= 760.5);
        }
    }
}

test "onboarding guards Next during active CLI install and supports arrow keys on notify and ready steps" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const missing =
        \\[{"id":"graff","name":"graff","installed":true,"enabled":true},
        \\ {"id":"claude-code","name":"Claude Code","installed":false,"enabled":false,"canInstall":true},
        \\ {"id":"codex","name":"Codex","installed":false,"enabled":false,"canInstall":true}]
    ;
    var p_missing = try std.json.parseFromSlice(std.json.Value, testing.allocator, missing, .{});
    defer p_missing.deinit();
    try h.a.harnesses.replace(p_missing.value);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"InstallHarness":{},"CancelInstall":{}}
    , .{});
    h.a.engine.state = .connected;

    setup.open(&h.a, 0);
    h.t.settle(1);
    setup.installExtra(&h.a, 0);
    const held = try h.a.engine.queued.toOwnedSlice(testing.allocator);
    defer {
        for (held) |frame| testing.allocator.free(frame);
        testing.allocator.free(held);
    }
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    try testing.expectEqual(@as(usize, 0), h.a.view.setup.?.step);
    try testing.expect(h.t.hasText("Wait for the CLI install to finish, or click Cancel first."));

    // Escape cancels active CLI install rather than ignoring it.
    h.press(.{ .key = S.escape });
    try testing.expect(h.a.view.setup.?.installing == null);

    // Notify and ready steps respond to Left/Right arrows.
    h.a.view.setup.?.step = 3;
    h.t.settle(1);
    h.press(.{ .key = S.right });
    try testing.expect(!h.a.view.setup.?.notify);
    h.press(.{ .key = S.left });
    try testing.expect(h.a.view.setup.?.notify);

    h.a.view.setup.?.step = setup.questions;
    h.t.settle(1);
    h.press(.{ .key = S.right });
    try testing.expectEqual(@as(?usize, 0), h.a.view.setup.?.starter);
    h.press(.{ .key = S.right });
    try testing.expectEqual(@as(?usize, 1), h.a.view.setup.?.starter);
}

test "onboarding disables frosted canvas background, forces opaque panes, and blocks pointer hits below" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.dark = false;
    h.a.settings.setText("surface", "frosted");
    setup.open(&h.a, 0);
    h.t.settle(1);

    try testing.expectApproxEqAbs(@as(f32, 1.0), h.t.ctx.theme.background.a, 0.001);
    try testing.expectApproxEqAbs(@as(f32, 1.0), setup.opaqueColor(ui.Color.white.alpha(0.35)).a, 0.001);

    var saw_setup_root = false;
    for (h.t.ctx.nodes.items) |node| {
        if (node.style.layer == 9 and node.rect.w >= 1199.5 and node.rect.h >= 779.5) {
            try testing.expect(node.interactive);
            try testing.expect(node.style.background != null);
            try testing.expectApproxEqAbs(@as(f32, 1.0), node.style.background.?.a, 0.001);
            saw_setup_root = true;
        }
    }
    try testing.expect(saw_setup_root);

    // Deliberately pass a frosted/translucent palette over a full-window clickable
    // button below to verify both panes force alpha=1 and root_base blocks hits.
    const Probe = struct {
        app: *App,
        under_clicks: usize = 0,

        fn draw(p: *@This(), c: *ui.Context) void {
            const surfaces = @import("surface_palette.zig");
            const base = @import("theme.zig").builtin(false);
            const frosted = surfaces.apply(base, true);
            const bg = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).bg(base.shell);
            defer bg.end();
            const under_btn = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).control();
            defer under_btn.end();
            if (under_btn.clicked()) p.under_clicks += 1;
            setup.overlay(c, p.app, frosted);
        }
    };

    var probe: Probe = .{ .app = &h.a };
    var probe_t: ui.Tester = undefined;
    try probe_t.init(testing.allocator, .init(&probe, Probe.draw), .{ .width = 1200, .height = 780, .dark = false });
    defer probe_t.deinit();
    probe_t.settle(1);

    var saw_probe_root = false;
    var saw_probe_right = false;
    for (probe_t.ctx.nodes.items) |node| {
        if (node.style.layer == 9 and node.rect.w >= 1199.5 and node.rect.h >= 779.5) {
            try testing.expect(node.interactive);
            try testing.expect(node.style.background != null);
            try testing.expectApproxEqAbs(@as(f32, 1.0), node.style.background.?.a, 0.001);
            saw_probe_root = true;
        } else if (node.rect.x >= 300 and node.rect.h >= 779.5 and node.rect.w >= 400 and node.style.background != null) {
            try testing.expectApproxEqAbs(@as(f32, 1.0), node.style.background.?.a, 0.001);
            saw_probe_right = true;
        }
    }
    try testing.expect(saw_probe_root);
    try testing.expect(saw_probe_right);

    probe_t.click(900, 60);
    probe_t.settle(1);
    try testing.expectEqual(@as(usize, 0), probe.under_clicks);
}

test "onboarding voice step previews dictation styles and persists settings" {
    if (!@import("dictation_local.zig").supported) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();

    setup.open(&h.a, 4);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Voice dictation on your Mac"));
    try testing.expect(h.t.hasText("CodeGraff Voice"));
    try testing.expect(h.t.hasText("Ship the fix tonight."));

    try h.t.clickText("Clean");
    h.t.settle(1);
    try testing.expectEqual(@as(u8, 1), h.a.view.setup.?.voice_style);
    try testing.expect(h.t.hasText("Ship the fix tonight"));
    try testing.expect(h.t.hasText("4 words \u{00B7} No period"));

    try h.t.clickText("Lowercase");
    h.t.settle(1);
    try testing.expectEqual(@as(u8, 2), h.a.view.setup.?.voice_style);
    try testing.expect(h.t.hasText("ship the fix tonight"));

    try h.t.clickText("Use Option anywhere on your Mac");
    h.t.settle(1);
    try testing.expect(h.a.view.setup.?.voice_enabled);

    h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("Your first agent is ready"));
    try testing.expect(h.t.hasText("Option dictation on"));

    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.setup == null);
    try testing.expect(h.a.settings.get(.global_dictation_enabled));
    try testing.expect(h.a.settings.get(.global_dictation_lowercase));
    try testing.expect(!h.a.settings.get(.global_dictation_no_final_period));
}
