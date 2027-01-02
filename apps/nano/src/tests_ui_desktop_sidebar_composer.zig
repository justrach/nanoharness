//! Current desktop navigation/composer contracts, with made-up state only.
//! Import from tests.zig; the orchestrator owns running the shared build.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const sidebar = @import("view_sidebar.zig");
const expectDocked = @import("tests_ui_tab_strip.zig").expectDocked;
const composer = @import("view_composer.zig");
const draft = @import("view_newchat.zig");
const menus = @import("view_sidebar_menus.zig");
const write = @import("view_write.zig");
const settings = @import("settings.zig");
const testing = std.testing;

test {
    _ = @import("tests_ui_sidebar_fade.zig");
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.account.scope = .local;
        const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes","gitDetected":false}]
        , .{});
        defer spaces.deinit();
        try h.a.spaces.replace(spaces.value);
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic-chat","deviceId":"synthetic-device","title":"Synthetic navigation conversation","spaceId":"synthetic-project","archived":false}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{
            .width = 1200,
            .height = 780,
            .dark = dark,
            .theme = theme.ui(dark),
        });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }
};

fn disclosureArrow(t: *ui.Tester, label: []const u8) !ui.Rect {
    const text = textNode(t, label) orelse return error.NoDisclosureLabel;
    const parent = t.ctx.node(text).parent;
    for (t.ctx.nodes.items) |node| {
        if (node.parent == parent and node.rect.w == 12 and node.rect.h == 12) return node.rect;
    }
    return error.NoDisclosureArrow;
}

test "sidebar disclosure arrows stay aligned through hover collapse and Cmd+B" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[ {"id":"pin","deviceId":"synthetic-device","title":"Pinned example","spaceId":"synthetic-project","archived":false},
        \\  {"id":"live","deviceId":"synthetic-device","title":"Active example","spaceId":"synthetic-project","archived":false},
        \\  {"id":"archive","deviceId":"synthetic-device","title":"Archived example","spaceId":"synthetic-project","archived":true} ]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.settings.setPins(&.{"pin"});
    h.a.settings.set(.sidebar_show_archived, true);
    h.a.settings.setText("sidebarOrganization", "by_project");
    h.a.view.archived_open = true;
    h.t.settle(1);
    h.snap("sidebar-disclosure-alignment");
    const pinned = try disclosureArrow(&h.t, "Pinned");
    const project = try disclosureArrow(&h.t, "synthetic-notes");
    const archived = try disclosureArrow(&h.t, "Archived");
    try testing.expectApproxEqAbs(sidebar.widthOf(&h.a) - 16, project.x + project.w, 0.01);
    try testing.expectApproxEqAbs(pinned.x, project.x, 0.01);
    try testing.expectApproxEqAbs(pinned.x, archived.x, 0.01);

    h.t.moveTo(project.x + 6, project.y + 6);
    h.t.settle(1);
    try testing.expectApproxEqAbs(project.x, (try disclosureArrow(&h.t, "synthetic-notes")).x, 0.01);
    h.snap("sidebar-disclosure-hover");
    h.t.click(project.x + 6, project.y + 6);
    h.t.settle(1);
    try testing.expectApproxEqAbs(project.x, (try disclosureArrow(&h.t, "synthetic-notes (1)")).x, 0.01);
    h.t.click(project.x + 6, project.y + 6);
    h.t.settle(1);

    _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
    h.t.settle(1);
    _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
    h.t.settle(1);
    try testing.expectApproxEqAbs(project.x, (try disclosureArrow(&h.t, "synthetic-notes")).x, 0.01);
    try testing.expectApproxEqAbs(project.x, (try disclosureArrow(&h.t, "Pinned")).x, 0.01);
    try testing.expectApproxEqAbs(project.x, (try disclosureArrow(&h.t, "Archived")).x, 0.01);
}

test "retention 194 open workspace rows use each chat harness mark" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[ {"id":"claude","title":"Claude pane","archived":false,"config":{"harness":"claude-code"}},
        \\  {"id":"codex","title":"Codex pane","archived":false,"config":{"harness":"codex"}},
        \\  {"id":"unknown","title":"Future pane","archived":false,"config":{"harness":"future-agent"}} ]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.openChat("claude", null);
    try h.a.tabs.isolateWorkspace();
    h.a.addChatTab(false);
    h.a.openChat("codex", null);
    h.a.addChatTab(false);
    h.a.openChat("unknown", null);
    // Idle rows reserve the status slot without drawing a dot. Give one
    // conversation a pending question while its workspace retains its mark.
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"claude","status":"awaitingInput"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    // One pane's tabs are listed only when asked for.
    @import("tests_ui_tab_strip.zig").optInWorkspaceTree(&h.a);
    h.t.settle(1);
    h.snap("retention-194-mixed-harness");
    const tree = try @import("tests_ui_tab_strip.zig").workspaceTreeBounds(&h.t, sidebar.widthOf(&h.a));
    inline for (.{ .{ "Claude pane", "claude-mark" }, .{ "Codex pane", "openai-mark" }, .{ "Future pane", "graff-mark" } }) |pair| {
        var found = false;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |text| if (std.mem.eql(u8, text.str, pair[0]) and node.rect.x < sidebar.widthOf(&h.a) and node.rect.y >= tree.y and node.rect.y < tree.y + tree.h) {
                for (h.t.ctx.nodes.items) |mark| switch (mark.content) {
                    .image => |image| if (@abs(mark.rect.y + mark.rect.h / 2 - node.rect.y - node.rect.h / 2) < 3 and mark.rect.x < node.rect.x) {
                        if (image.source == .encoded and std.mem.eql(u8, image.source.encoded, @import("icons_svg").get(pair[1]))) found = true;
                    },
                    else => {},
                };
            },
            else => {},
        };
        try testing.expect(found);
    }
    // The ordinary list still shows the pending question beside Claude.
    const row = for (h.t.ctx.a11y_items.items) |item| {
        const r = h.t.ctx.node(item.node_index).rect;
        if (r.x < sidebar.widthOf(&h.a) and r.y >= tree.y + tree.h and std.mem.eql(u8, item.label, "Claude pane")) break r;
    } else return error.MissingClaudeSession;
    const title = for (h.t.ctx.nodes.items) |node| {
        if (row.contains(.{ .x = node.rect.x, .y = node.rect.y }) and node.content == .text and
            std.mem.eql(u8, node.content.text.str, "Claude pane")) break node.rect;
    } else return error.MissingWaitingRow;
    try expectRowIcon(&h, title, "chat-round-line");
}

fn expectRowIcon(h: *Harness, title: ui.Rect, comptime name: []const u8) !void {
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.x < title.x + title.w or r.x + r.w > sidebar.widthOf(&h.a) or
            @abs(r.y + r.h / 2 - title.y - title.h / 2) >= 3) continue;
        if (node.content == .image and node.content.image.source == .encoded and
            std.mem.eql(u8, node.content.image.source.encoded, @import("icons_svg").get(name))) return;
    }
    return error.MissingSidebarStatusIcon;
}

fn textNode(t: *ui.Tester, label: []const u8) ?u32 {
    for (t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, label)) return @intCast(i),
        else => {},
    };
    return null;
}

test "draft target controls keep four points around the computer and project" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const code = textNode(&h.t, "Code") orelse return error.NoModeChip;
    const mode = h.t.ctx.node(h.t.ctx.node(code).parent).rect;
    const strip = @import("view_tab_strip.zig");
    var buf: [160]u8 = undefined;
    const label = try std.fmt.bufPrint(&buf, "Run on: {s}", .{strip.deviceLabel(&h.a, strip.device(&h.a, strip.active(&h.a)))});
    const node = textNode(&h.t, label) orelse return error.NoComputerChip;
    const computer = h.t.ctx.node(h.t.ctx.node(node).parent).rect;
    const project = h.a.view.space_anchor orelse return error.NoProjectChip;
    try testing.expectApproxEqAbs(@as(f32, 4), computer.x - mode.x - mode.w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 4), project.x - computer.x - computer.w, 0.01);
}

test "desktop parity composer alignment matches the reference and compact width budget" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.dictation.probed.store(1, .release);
    // A wide sidebar exercises the compact pane at a normal window size.
    // Allow 1pt of page padding on each side of the 372pt content area.
    h.a.settings.setNumber("sidebarWidth", 400);
    const reference_width = 400 + 2 + 372;
    h.t.resize(reference_width, 480);
    h.t.settle(1);
    const pill = h.a.view.composer_anchor orelse return error.NoComposer;
    const field = for (h.t.ctx.nodes.items) |node| {
        if (node.id == h.a.view.composer_id) break node.rect.inset(node.style.padding);
    } else return error.NoComposerField;
    try testing.expectApproxEqAbs(@as(f32, 340), pill.w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 49), pill.h, 0.01);
    // Measure the writing area, not the outer hitbox that includes the chip gutters.
    try testing.expectApproxEqAbs(@as(f32, 75), field.x - pill.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 212), field.w, 0.01);
    var controls: [3]ui.Rect = undefined;
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.w == 28 and r.h == 28 and r.x > pill.x and r.x < pill.x + pill.w and r.y > pill.y and r.y < pill.y + pill.h) {
            if (n >= controls.len) return error.ExtraComposerControl;
            controls[n] = r;
            n += 1;
        }
    }
    try testing.expectEqual(controls.len, n);
    try testing.expectApproxEqAbs(@as(f32, 9), controls[0].x - pill.x, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 2), controls[1].x - controls[0].x - controls[0].w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 9), pill.x + pill.w - controls[2].x - controls[2].w, 0.01);
    for (controls) |r| try testing.expectApproxEqAbs(pill.y + pill.h / 2, r.y + r.h / 2, 0.01);
    const model = h.a.view.chip_anchor orelse return error.NoModelChip;
    const code = textNode(&h.t, "Code") orelse return error.NoModeChip;
    const mode = h.t.ctx.node(h.t.ctx.node(code).parent).rect;
    const project = h.a.view.space_anchor orelse return error.NoProjectChip;
    try testing.expectApproxEqAbs(@as(f32, 10), model.x - pill.x, 0.01);
    try testing.expectApproxEqAbs(pill.y + pill.h + 8, model.y, 0.01);
    try testing.expectApproxEqAbs(model.y + 12, mode.y + mode.h / 2, 0.01);
    // When narrow for its words, the project chip moves once to row 2
    // (24 + 2 gap + 22 / 2); when Nanosans fits on row 1, it stays centered
    // beside the mode chip inside the 10-point inset.
    const expected_project_center: f32 = if (draft.needsTargetRow(&h.t.ctx, &h.a, pill.w)) model.y + 37 else model.y + 12;
    try testing.expectApproxEqAbs(expected_project_center, project.y + project.h / 2, 0.01);
    try testing.expect(project.x + project.w <= pill.x + pill.w - 10 + 0.01);
    const last = textNode(&h.t, "Tour this project") orelse return error.NoStarter;
    const chip = h.t.ctx.node(h.t.ctx.node(last).parent).rect;
    try testing.expectApproxEqAbs(@as(f32, 24), pill.y - chip.y - chip.h, 0.01);
    h.snap("alignment-reference-width");

    // GPUI's compact_capacity is the measured field less eight points.
    // Six fewer pane points cross its 200-point compact minimum even empty.
    h.t.resize(reference_width - 6, 480);
    h.t.settle(1);
    try testing.expect(h.a.view.composer_expanded);
    try testing.expect(h.a.view.composer_anchor.?.h >= composer.expanded_min);
}

fn expectComposerHint(h: *Harness, expected: []const u8) !void {
    h.t.settle(1);
    const hint = h.t.ctx.node(textNode(&h.t, expected) orelse return error.NoComposerHint);
    const field = for (h.t.ctx.nodes.items) |node| {
        if (node.id == h.a.view.composer_id) break node.rect.inset(node.style.padding);
    } else return error.NoComposerField;
    const width = h.t.ctx.text.width(expected, hint.content.text.style);
    try testing.expect(hint.rect.x >= field.x - 0.01);
    try testing.expect(hint.rect.x + width <= field.x + field.w + 0.01);
}

test "desktop parity composer fits engine and editing hints beside a visible sidebar" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChatInTab("synthetic-chat");
    try expectComposerHint(&h, "Waiting for the engine…");
    h.t.resize(430, 640);
    try expectComposerHint(&h, "Connecting…");
    try testing.expect(h.a.view.composer_expanded);
    const field_id = h.a.view.composer_id;
    const start = &h.a.engine_start;
    const Status = @import("engine_start.zig").Status;
    for ([_]struct { Status, []const u8 }{ .{ .missing, "Install CodeGraff" }, .{ .failed, "Engine failed" } }) |case| {
        start.status = case[0];
        const detail = "Synthetic diagnostic with a long installation or log path";
        @memcpy(start.message[0..detail.len], detail);
        start.message_len = detail.len;
        try expectComposerHint(&h, case[1]);
    }
    h.a.engine.state = .connected;
    try expectComposerHint(&h, "Do anything…");
    h.a.queue_edit = .{ .row = &.{}, .lease = &.{}, .base_hash = &.{}, .renew_at = std.math.inf(f64) };
    try expectComposerHint(&h, "Edit message…");
    h.t.resize(1200, 640);
    try expectComposerHint(&h, "Edit queued message…");
    try testing.expectEqual(field_id, h.a.view.composer_id);
}

test "desktop parity sidebar history is the footer's last control and has the sidebar's 700ms tooltip" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    var controls: [1]ui.Rect = undefined;
    var count: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.w == 26 and r.h == 26 and r.y >= 736 and r.x < sidebar.widthOf(&h.a)) {
            if (count >= controls.len) return error.ExtraFooterControl;
            controls[count] = r;
            count += 1;
        }
    }
    // The title row's "New session" is the only "+"; none repeats it here.
    try testing.expectEqual(@as(usize, 1), count);
    h.t.moveTo(controls[0].x + 13, controls[0].y + 13);
    h.t.advance(0.6);
    try testing.expect(h.t.tooltipText() == null);
    h.t.advance(0.15);
    try testing.expectEqualStrings("Chat history", h.t.tooltipText() orelse return error.MissingHistoryTooltip);
}

test "desktop parity drafts and conversations share the compact dock and maximum width" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try testing.expect(h.a.selected == null);
        const fresh = h.a.view.composer_anchor orelse return error.NoDraftComposer;
        try testing.expectApproxEqAbs(@as(f32, 49), fresh.h, 1);
        try testing.expectApproxEqAbs(@import("view_settings_appearance.zig").default_transcript_width, fresh.w, 1);
        try testing.expect(fresh.y > 600);
        try testing.expect(!h.t.hasText("Working in"));
        const starter = h.t.findText("Build something new") orelse return error.NoStarter;
        try testing.expect(starter.y + starter.h <= fresh.y);
        h.snap(if (dark) "desktop-draft-dark" else "desktop-draft-light");
        h.a.openChatInTab("synthetic-chat");
        h.t.settle(1);
        const established = h.a.view.composer_anchor orelse return error.NoSessionComposer;
        try testing.expectApproxEqAbs(fresh.x, established.x, 1);
        try testing.expectApproxEqAbs(fresh.w, established.w, 1);
        try testing.expectApproxEqAbs(fresh.y + fresh.h, established.y + established.h, 1);
        try testing.expect(!h.t.hasText("Build something new"));
    }
}

test "joined sidebar keeps the greeting readable in a four-way split" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.t.resize(1100, 760);
    h.a.openChatInTab("synthetic-chat");
    for (0..3) |_| h.a.splitPane(.horizontal);
    h.t.settle(1);
    const heading = h.t.findText("What should Graff do?") orelse return error.ClippedGreeting;
    const starter = h.t.findText("Build something new") orelse return error.NoStarter;
    const dock = h.a.view.composer_anchor orelse return error.NoDraftComposer;
    try testing.expect(dock.w < 200);
    try testing.expect(heading.x >= dock.x - 1 and heading.x + heading.w <= dock.x + dock.w + 1);
    try testing.expect(heading.y + heading.h <= starter.y and starter.y + starter.h <= dock.y);
}

test "desktop parity starter keeps suggestions, focuses input, and targets a fresh folder" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try testing.expect(h.t.hasText("Tour this project"));
    try h.t.clickText("Build something new");
    h.t.settle(0.3);
    try testing.expect(h.a.new_no_project);
    try testing.expect(h.a.newChatSpace() == null);
    try testing.expect(std.mem.endsWith(u8, h.a.composer.text(), "My idea: "));
    try testing.expect(h.t.hasText("Build something new"));
    try testing.expect(!h.t.hasText("Tour this project"));
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
    try testing.expect(h.a.view.composer_anchor.?.h >= composer.expanded_min);
    h.snap("desktop-starter-expanded");
}

test "sidebar avatar keeps signed-in identity in its tooltip and menu" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.account.scope = .synced;
    h.a.account.user = .{
        .name = try testing.allocator.dupe(u8, "Synthetic User"),
        .email = try testing.allocator.dupe(u8, "synthetic@example.invalid"),
    };
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Synthetic User"));
    // Footer whitespace is not a second click target.
    h.t.click(76, 758);
    try testing.expect(!h.a.view.account_menu);
    const avatar = h.a.view.account_anchor orelse return error.NoAvatar;
    h.t.moveTo(avatar.x + avatar.w / 2, avatar.y + avatar.h / 2);
    h.t.advance(0.75);
    try testing.expect(h.t.hasText("Account menu: Synthetic User"));
    h.t.click(avatar.x + avatar.w / 2, avatar.y + avatar.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.account_menu);
    try testing.expect(h.t.hasText("synthetic@example.invalid"));
}

// The tab-strip fixture has two registered devices, not two known live connections.
const SyncHarness = @import("tests_ui_tab_strip.zig").Harness;

fn openSyncAccount(h: *SyncHarness, signed_in: bool, scope: @import("app_account.zig").Scope, replies: []const u8) !void {
    h.a.account.scope = scope;
    if (signed_in) h.a.account.user = .{
        .name = try testing.allocator.dupe(u8, "Synthetic User"),
        .email = try testing.allocator.dupe(u8, "synthetic@example.invalid"),
    };
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
    h.a.engine.state = .connected;
    h.a.settings.setSection(.account);
    @import("view_settings.zig").open(&h.a);
    h.t.advance(0.4);
    try testing.expect(h.t.hasText("CodeGraff Account"));
}

fn expectSyncCalls(h: *SyncHarness, method: []const u8, params: []const u8, expected: usize) !void {
    var count: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (!std.mem.eql(u8, p.value.object.get("method").?.string, method)) continue;
        const actual = try std.json.Stringify.valueAlloc(testing.allocator, p.value.object.get("params").?, .{});
        defer testing.allocator.free(actual);
        try testing.expectEqualStrings(params, actual);
        count += 1;
    }
    try testing.expectEqual(expected, count);
}

test "account session sync: Account shows confirmed status and registered devices" {
    var h: SyncHarness = undefined;
    try h.init(false);
    defer h.deinit();
    try openSyncAccount(&h, true, .synced,
        \\{"SyncStatus":{"nowMs":200000,"workspace":{"connected":true,"synced":true,"lastSyncMs":199000,"pending":0}}}
    );
    try testing.expect(h.t.hasText("Session sync"));
    try testing.expect(h.t.hasText("Sync now"));
    try testing.expect(!h.t.containsText("Sign in with CodeGraff to sync sessions"));
    try testing.expect(h.t.hasText("Registered devices"));
    try testing.expect(h.t.hasText("2"));
    try testing.expect(!h.t.hasText("Connected devices"));
    try testing.expect(h.t.containsText("Last sync"));
    try testing.expect(h.t.containsText("just now") or h.t.containsText("Just now") or h.t.containsText("1s ago"));
    try expectSyncCalls(&h, "SyncStatus", "{\"workspaceOnly\":true}", 1);
    try expectSyncCalls(&h, "SyncWorkspaceNow", "{}", 0);
}

test "account session sync: a held request cannot duplicate or claim success and a failure can retry" {
    var h: SyncHarness = undefined;
    try h.init(true);
    defer h.deinit();
    try openSyncAccount(&h, true, .synced,
        \\{"SyncStatus":{"nowMs":200000,"workspace":{"connected":true,"synced":false,"lastSyncMs":0,"pending":1}},
        \\ "SyncWorkspaceNow":{"$err":"Workspace offline"}}
    );
    const button = h.t.findText("Sync now") orelse return error.MissingSyncNow;
    const engine = &h.a.engine;
    engine.hold = true;
    try h.t.clickText("Sync now");
    h.t.settle(0.2);
    try expectSyncCalls(&h, "SyncWorkspaceNow", "{}", 1);
    // Press the same place even if the caption has changed while waiting.
    h.t.click(button.x + button.w / 2, button.y + button.h / 2);
    h.t.settle(0.2);
    try expectSyncCalls(&h, "SyncWorkspaceNow", "{}", 1);
    try testing.expect(!h.t.containsText("Up to date") and !h.t.containsText("Sync complete") and !h.t.hasText("Synced"));
    try testing.expect(!h.t.containsText("just now") and !h.t.containsText("Just now"));

    engine.hold = false;
    try engine.queued.appendSlice(engine.gpa, engine.held.items);
    engine.held.clearRetainingCapacity();
    h.t.advance(0.2);
    try testing.expect(h.t.containsText("offline") or h.t.containsText("failed") or h.t.containsText("Couldn't sync"));
    try testing.expect(!h.t.containsText("Up to date"));
    try h.t.clickText("Retry");
    h.t.settle(0.2);
    try expectSyncCalls(&h, "SyncWorkspaceNow", "{}", 2);
}

test "account session sync: an unconfirmed manual reply needs Retry before showing a new sync time" {
    var h: SyncHarness = undefined;
    try h.init(false);
    defer h.deinit();
    try openSyncAccount(&h, true, .synced,
        \\{"SyncStatus":{"nowMs":200000,"workspace":{"connected":true,"synced":true,"lastSyncMs":80000,"pending":1}},
        \\ "SyncWorkspaceNow":{"$seq":[
        \\   {"nowMs":201000,"workspace":{"connected":true,"synced":false,"lastSyncMs":80000,"pending":1}},
        \\   {"nowMs":202000,"workspace":{"connected":true,"synced":true,"lastSyncMs":202000,"pending":0}}]}}
    );
    try testing.expect(h.t.hasText("Last sync 2 min ago"));
    try h.t.clickText("Sync now");
    h.t.advance(0.2);
    // An OK envelope can still carry the previous sync's timestamp.
    try testing.expect(!h.t.containsText("Last sync"));
    try testing.expect(h.t.containsText("Couldn't sync"));
    try h.t.clickText("Retry");
    h.t.advance(0.2);
    try expectSyncCalls(&h, "SyncWorkspaceNow", "{}", 2);
    try testing.expect(h.t.hasText("Last sync just now"));
    try testing.expect(h.t.hasText("Sync now"));
    try testing.expect(!h.t.hasText("1 pending"));
}

test "account session sync: signed-out and local workspaces cannot sync manually" {
    for ([_]bool{ false, true }) |signed_in| {
        var h: SyncHarness = undefined;
        try h.init(false);
        defer h.deinit();
        try openSyncAccount(&h, signed_in, if (signed_in) .local else .synced, "{}");
        try testing.expect(h.t.hasText(if (signed_in) "Sign out of sync" else "Sign in"));
        try testing.expect(!h.t.hasText("Sync now"));
        try expectSyncCalls(&h, "SyncStatus", "{\"workspaceOnly\":true}", 0);
        try expectSyncCalls(&h, "SyncWorkspaceNow", "{}", 0);
        if (signed_in) try testing.expect(!h.t.containsText("Sign in with CodeGraff to sync sessions"));
    }
}

test "desktop parity sidebar starts with project filter and exposes only current menu fields" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try testing.expectEqual(@as(f32, 224), sidebar.widthOf(&h.a));
    const filter = h.t.findText("All projects") orelse return error.NoProjectFilter;
    try testing.expect(filter.y < 80);
    try testing.expect(!h.t.hasText("Tabs · 1"));
    // Footer whitespace must not open the avatar's account menu.
    h.t.click(76, 758);
    try testing.expect(!h.a.view.account_menu);
    menus.openView(&h.a);
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Organize"));
    try testing.expect(h.t.hasText("Sort"));
    try testing.expect(h.t.hasText("Last activity"));
    try testing.expect(h.t.hasText("All"));
    const last_act = h.t.findText("Last activity").?;
    h.t.moveTo(last_act.x + 4, last_act.y + last_act.h / 2);
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("1d"));
    try testing.expect(h.t.hasText("3d"));
    try testing.expect(h.t.hasText("7d"));
    try testing.expect(h.t.hasText("30d"));
    const sub_7d = blk: {
        var found: ?ui.Rect = null;
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, "7d")) {
                found = node.rect;
            },
            else => {},
        };
        break :blk found orelse return error.MissingSubmenu7d;
    };
    h.t.click(sub_7d.x + sub_7d.w / 2, sub_7d.y + sub_7d.h / 2);
    h.t.settle(0.3);
    try testing.expectEqual(settings.LastActivity.d7, h.a.settings.lastActivity());
    // Unread and pinned sessions older than 7d must be filtered out.
    const now = std.Io.Clock.Timestamp.now(testing.io, .real).raw.toMilliseconds();
    const old_ms = now - 14 * 24 * 60 * 60 * 1000;
    const recent_ms = now - 2 * 60 * 60 * 1000;
    const aged = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"recent-chat","deviceId":"synthetic-device","title":"Recent item","spaceId":"synthetic-project","archived":false},
        \\ {"id":"old-completed","deviceId":"synthetic-device","title":"Old completed","spaceId":"synthetic-project","archived":false},
        \\ {"id":"old-pinned","deviceId":"synthetic-device","title":"Old pinned","spaceId":"synthetic-project","archived":false}]
    , .{});
    defer aged.deinit();
    try h.a.chats.replace(aged.value);
    h.a.chats.items[0].last_message_ms = recent_ms;
    h.a.chats.items[1].last_message_ms = old_ms;
    h.a.chats.items[2].last_message_ms = old_ms;
    h.a.settings.setPins(&.{"old-pinned"});
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Recent item"));
    try testing.expect(!h.t.hasText("Old completed"));
    try testing.expect(!h.t.hasText("Old pinned"));
    try h.t.clickText("Last activity");
    h.a.settings.setText("sidebarLastActivity", "all");
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Compact"));
    try testing.expect(h.t.hasText("Archived"));
    try testing.expect(!h.t.hasText("Show"));
    try testing.expect(!h.t.hasText("Agent icon"));
    try h.t.clickText("Compact");
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Agent icon"));
    try testing.expect(h.t.hasText("Last updated"));
    try testing.expect(h.t.hasText("Project name"));
    try h.t.clickText("Last updated");
    h.t.settle(0.3);
    try testing.expect(!h.a.settings.get(.sidebar_show_updated));
    try testing.expect(h.a.view.more_menu);
    h.snap("desktop-sidebar-display-menu");
}

test "desktop parity Write has a top toolbar and saves the same draft back to the dock" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.composer.set("Synthetic draft");
    write.open(&h.a);
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("Edit message"));
    try testing.expect(h.t.hasText("Send now"));
    try testing.expect(h.t.hasText("Save"));
    try testing.expect(!h.t.hasText("Done"));
    const save = h.t.findText("Save") orelse return error.NoSave;
    const edit = h.t.findText("Edit message") orelse return error.NoEditLabel;
    const edit_node = textNode(&h.t, "Edit message") orelse return error.NoEditLabel;
    const label_node = h.t.ctx.node(edit_node).parent;
    const toolbar_node = h.t.ctx.node(label_node).parent;
    const bar = h.t.ctx.node(toolbar_node).rect;
    var divider: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| {
        if (node.parent == toolbar_node and node.rect.h == 1) divider = node.rect;
    }
    const rule = divider orelse return error.NoToolbarDivider;
    try testing.expectApproxEqAbs(bar.x, rule.x, 0.01);
    try testing.expectApproxEqAbs(bar.w, rule.w, 0.01);
    try testing.expectApproxEqAbs(bar.y + write.toolbar_h - 1, rule.y, 0.01);
    try testing.expectApproxEqAbs(edit.y, save.y, 2);
    try testing.expect(save.y < 140);
    h.snap("desktop-write-toolbar");
    try h.t.clickText("Save");
    h.t.settle(0.3);
    try testing.expect(!h.a.view.write_open);
    try testing.expectEqualStrings("Synthetic draft", h.a.composer.text());
    try testing.expectEqual(h.a.view.composer_id, h.t.ctx.focus);
}

test "desktop parity Write Escape saves the draft and restores persistent starters" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.composer.set("Synthetic keyboard round trip");
    _ = h.t.shortcut(write.toggle);
    h.t.settle(0.3);
    try testing.expect(h.a.view.write_open);
    try testing.expect(h.t.hasText("Save"));
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.settle(0.3);
    try testing.expect(!h.a.view.write_open);
    try testing.expect(h.t.hasText("Build something new"));
    try testing.expectEqualStrings("Synthetic keyboard round trip", h.a.composer.text());
    h.snap("desktop-write-keyboard-roundtrip");
}

test "clicking the composer expand button opens Write even on an attachment-only draft with empty text" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try @import("app_attachments.zig").stage(&h.a, "image.png", "synthetic-png-bytes");
    h.t.settle(0.3);
    try testing.expectEqual(@as(usize, 0), h.a.composer.text().len);
    var expand_rect: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| {
        if (node.rect.w == 28 and node.rect.h == 28 and node.rect.y > 680 and node.rect.x > 300 and node.rect.x < 500) {
            expand_rect = node.rect;
        }
    }
    const r = expand_rect orelse return error.NoExpandButton;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(0.3);
    try testing.expect(h.a.view.write_open);
    try testing.expect(h.t.hasText("Edit message"));
}

test "sidebar single-line content is vertically centered inside its box" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic-chat","deviceId":"synthetic-device","title":"Box title","spaceId":"synthetic-project","archived":false}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"chatId":"synthetic-chat","status":"awaitingInput"}]
        , .{});
        defer sessions.deinit();
        try h.a.sessions.replace(sessions.value);
        h.a.sessions.items[0].updated_ms = h.a.nowMs();
        for ([_]@import("motion_rules.zig").UiMode{ .developer, .zen }) |mode| {
            h.a.settings.applyUiMode(mode);
            h.a.settings.set(.sidebar_compact, true);
            h.a.settings.setText("sidebarOrganization", "inOneList");
            for ([_]bool{ true, false }) |context| {
                h.a.settings.set(.sidebar_show_harness, context);
                h.a.settings.set(.sidebar_show_project_icon, context);
                h.a.settings.set(.sidebar_show_project_label, context);
                h.a.settings.set(.sidebar_show_branch, context);
                h.a.settings.set(.sidebar_show_updated, context);
                for ([_]bool{ true, false }) |waiting| {
                    h.a.sessions.items[0].status = if (waiting) .awaiting_input else .idle;
                    h.t.moveTo(1100, 100);
                    h.t.settle(0.2);
                    for ([_]bool{ false, true }) |hovered| {
                        const title = textNode(&h.t, "Box title") orelse return error.NoSessionTitle;
                        const text = h.t.ctx.node(title).rect;
                        var parent = h.t.ctx.node(title).parent;
                        while (parent != 0 and h.t.ctx.node(parent).style.radius != 7 and h.t.ctx.node(parent).style.radius != 8) {
                            parent = h.t.ctx.node(parent).parent;
                        }
                        if (parent == 0) return error.NoSessionBox;
                        const row = h.t.ctx.node(parent).rect;
                        if (hovered) {
                            h.t.moveTo(row.x + 4, row.y + row.h / 2);
                            h.t.settle(0.2);
                            const hovered_title = textNode(&h.t, "Box title") orelse return error.NoHoveredTitle;
                            const ht = h.t.ctx.node(hovered_title).rect;
                            try testing.expectApproxEqAbs(row.y + row.h / 2, ht.y + ht.h / 2, 0.51);
                        } else {
                            if (mode == .developer and context and waiting) h.snap(if (dark) "sidebar-centering-dark" else "sidebar-centering-light");
                            try testing.expectApproxEqAbs(row.y + row.h / 2, text.y + text.h / 2, 0.51);
                        }
                    }
                }
            }
        }
    }
}

test "desktop parity layout rules cover narrow wrapping, reserved context, and Write gutters" {
    const widths = [_]f32{ 100, 100, 100 };
    try testing.expectEqual(@as(usize, 2), draft.chipRowEnd(&widths, 0, 206));
    try testing.expectEqual(@as(usize, 1), draft.chipRowEnd(&widths, 0, 205));
    try testing.expectEqual(@as(usize, 1), draft.chipRowEnd(&widths, 0, 0));
    try testing.expectEqual(@as(f32, 30), sidebar.contextHeight(false, false, false, false));
    for (1..16) |mask| try testing.expectEqual(@as(f32, 38), sidebar.contextHeight(mask & 1 != 0, mask & 2 != 0, mask & 4 != 0, mask & 8 != 0));
    try testing.expectEqual(@as(usize, 5), menus.viewItemCount(true));
    try testing.expectEqual(@as(usize, 10), menus.viewItemCount(false));
    try testing.expect(settings.LastActivity.d1.matches(1_000_000, 1_000_000 + 23 * 60 * 60 * 1000));
    try testing.expect(!settings.LastActivity.d1.matches(1_000_000, 1_000_000 + 25 * 60 * 60 * 1000));
    try testing.expect(settings.LastActivity.d7.matches(1_000_000, 1_000_000 + 6 * 24 * 60 * 60 * 1000));
    try testing.expect(!settings.LastActivity.d7.matches(1_000_000, 1_000_000 + 8 * 24 * 60 * 60 * 1000));
    try testing.expect(settings.LastActivity.all.matches(1_000_000, 1_000_000 + 365 * 24 * 60 * 60 * 1000));
    try testing.expectEqual(menus.Choice.archived, menus.displayRows(true)[0]);
    try testing.expectEqual(@as(f32, 380), write.pageWidth(420));
    try testing.expectEqual(@as(f32, 400), write.pageWidth(480));
    try testing.expectEqual(@as(f32, 720), write.pageWidth(1600));
}

test "desktop parity settings default to project groups and clamp saved sidebar widths" {
    var s: settings.Store = .{ .gpa = testing.allocator, .io = testing.io };
    defer s.deinit();
    try testing.expectEqual(settings.Organization.by_project, s.organization());
    try testing.expectEqual(@as(f32, 224), s.sidebarWidth());
    s.setNumber("sidebarWidth", 10);
    try testing.expectEqual(@as(f32, 224), s.sidebarWidth());
    s.setNumber("sidebarWidth", 900);
    try testing.expectEqual(@as(f32, 400), s.sidebarWidth());
    s.setNumber("sidebarWidth", 300);
    try testing.expectEqual(@as(f32, 300), s.sidebarWidth());
    try testing.expectEqualStrings("General", settings.Section.appearance.group());
    try testing.expectEqualStrings("Agents & tools", settings.Section.agents.group());
    try testing.expectEqualStrings("Devices and data", settings.Section.archived.group());
}

test "desktop parity project navigation reuses its workspace and keeps peer conversations" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/notes","gitDetected":false},
        \\ {"id":"other-project","deviceId":"synthetic-device","path":"/work/other","gitDetected":false}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"first","deviceId":"synthetic-device","title":"First conversation","spaceId":"synthetic-project","archived":false},
        \\ {"id":"second","deviceId":"synthetic-device","title":"Second conversation","spaceId":"synthetic-project","archived":false},
        \\ {"id":"other","deviceId":"synthetic-device","title":"Other project conversation","spaceId":"other-project","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.openChat("first", "synthetic-project");
    const palette = @import("view_palette.zig");
    palette.activate(&h.a, .{ .chat = "other" });
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expect(h.a.tabs.layout() != null);
    try testing.expectEqualStrings("other", h.a.selected.?);
    h.t.settle(1);
    // A single pane in a project workspace is still an ordinary tab.
    try testing.expect(!h.t.hasText("Open tabs"));
    try testing.expect(!h.t.hasText("Open workspaces"));
    try testing.expect(h.a.view.strip.active_tab_anchor != null);
    // Explicit opt-in also exposes it above the project groups.
    @import("tests_ui_tab_strip.zig").optInWorkspaceTree(&h.a);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Open tabs"));
    const project_group = h.t.findText("notes") orelse return error.NoProjectGroup;
    var other_workspace_row = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.startsWith(u8, text.str, "Other project") and node.rect.x < sidebar.widthOf(&h.a) and node.rect.y < project_group.y) {
            other_workspace_row = true;
        },
        else => {},
    };
    try testing.expect(other_workspace_row);
    palette.activate(&h.a, .{ .chat = "second" });
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expectEqualStrings("second", h.a.selected.?);
    const split = h.a.tabs.layout().?;
    try testing.expectEqual(@as(usize, 2), split.groups[split.focus].count());
    palette.activate(&h.a, .{ .chat = "first" });
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    try testing.expectEqualStrings("first", h.a.selected.?);
}

test "retention 794 New workspace remains distinct from the pane New tab action" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChat("synthetic-chat", "synthetic-project");
    try h.a.tabs.isolateWorkspace();
    h.t.settle(1);
    const workspaces = h.a.tabs.items.items.len;
    const old_layout = h.a.tabs.layout().?;
    const old_tabs = old_layout.groups[0].items.items.ptr;
    const old_panes = old_layout.panes.items.len;
    // The pane menu's New tab asks for a destination in the existing panel.
    const strip = @import("view_tab_strip.zig");
    strip.newTab(&h.a, .{ .chat = old_layout.focus });
    h.t.settle(1);
    try testing.expect(h.a.view.open_chooser.open);
    try testing.expectEqual(@import("app_open_chooser.zig").Intent.new_tab, h.a.view.open_chooser.intent);
    try testing.expectEqual(workspaces, h.a.tabs.items.items.len);
    @import("app_open_chooser.zig").close(&h.a);
    h.t.settle(1);
    // The sidebar title row's "+" ("New session") makes a workspace; the
    // footer no longer repeats it.
    var create: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        const r = h.t.ctx.nodes.items[item.node_index].rect;
        if (std.mem.eql(u8, item.label, "New session") and r.x < sidebar.widthOf(&h.a)) create = r;
    }
    const button = create orelse return error.NoWorkspaceCreate;
    h.t.moveTo(button.x + button.w / 2, button.y + button.h / 2);
    // The sidebar's help waits its 700 ms.
    h.t.advance(0.75);
    try testing.expectEqualStrings("New session", h.t.tooltipText() orelse return error.NoWorkspaceTooltip);
    h.snap("retention-794-new-workspace-label");
    h.t.click(button.x + button.w / 2, button.y + button.h / 2);
    h.t.settle(1);
    try testing.expectEqual(workspaces + 1, h.a.tabs.items.items.len);
    try testing.expectEqual(old_panes, h.a.tabs.splits.items[0].?.panes.items.len);
    try testing.expect(h.a.tabs.splits.items[0].?.groups[0].items.items.ptr == old_tabs);
    try testing.expect(!h.a.view.open_chooser.open);
}

test "desktop parity sidebar exposes independent drafts and restores their prompts" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    @import("tests_ui_tab_strip.zig").optInWorkspaceTree(&h.a);
    h.a.openChat("synthetic-chat", "synthetic-project");
    try h.a.tabs.isolateWorkspace();
    h.a.addChatTab(false);
    h.a.composer.set("First workspace draft");
    h.a.newWorkspaceSession();
    h.a.composer.set("Second workspace draft");
    h.t.settle(1);
    try testing.expect(h.t.hasText("New session"));
    try h.t.clickText("New session");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), h.a.tabs.active);
    try testing.expectEqualStrings("First workspace draft", h.a.composer.text());
}

test "draft computer selection remains available in the titlebar" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.select(null, "synthetic-project");
        h.t.settle(1);
        const computer = h.a.view.strip.device_anchor orelse return error.NoComputerChip;
        try testing.expect(computer.y < 38);
        const project = h.a.view.space_anchor orelse return error.NoProjectChip;
        try testing.expect(project.y > 38);
    }
}

test "desktop parity account menu shows one identity line and an avatar-only footer" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try testing.expect(!h.t.hasText("Local only"));
    h.a.view.account_menu = true;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Stored on this device"));
    try testing.expect(!h.t.hasText("Local only"));
    const identity = h.t.findText("Stored on this device") orelse return error.NoIdentity;
    const sign_in = h.t.findText("Sign in with Codegraff") orelse return error.NoSignIn;
    try testing.expect(identity.y < sign_in.y);
    const sign_in_node = textNode(&h.t, "Sign in with Codegraff") orelse return error.NoSignIn;
    const label = h.t.ctx.node(sign_in_node).parent;
    const row = h.t.ctx.node(h.t.ctx.node(label).parent).rect;
    // GPUI menu_row_base uses five points above and below its 13-point text.
    try testing.expectApproxEqAbs(@as(f32, 31), row.h, 0.1);
}

test "desktop parity projectless drafts retain a footer computer picker" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.pickDraftDevice("synthetic-projectless-device");
    h.t.settle(1);
    try testing.expect(h.a.newChatSpace() == null);
    var label_buf: [160]u8 = undefined;
    const label = try std.fmt.bufPrint(&label_buf, "Run on: {s}", .{@import("view_tab_strip.zig").deviceLabel(&h.a, h.a.draftDevice())});
    var footer: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |text| if (std.mem.eql(u8, text.str, label) and node.rect.y > 38) {
            footer = node.rect;
        },
        else => {},
    };
    const computer = footer orelse return error.NoComputerChip;
    h.t.click(computer.x + computer.w / 2, computer.y + computer.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.strip.menu == .device);
    try testing.expect(h.a.view.strip.device_anchor.?.y > 38);
    try testing.expect(h.t.hasText("Home folder"));
}

/// A draft in a project with git: the footer's full set of controls.
fn gitDraft(h: *Harness) !void {
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-git","deviceId":"synthetic-device","name":"synthetic","path":"/work/synthetic","gitDetected":true}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    if (h.a.space) |old| h.a.gpa.free(old);
    h.a.space = try h.a.gpa.dupe(u8, "synthetic-git");
    h.a.new_ref = try h.a.gpa.dupe(u8, "main");
    h.a.select(null, null);
    h.t.settle(1);
    // Anchors are the frame before's: one more so they are this layout's.
    h.t.frame();
}

/// The draft's target chips moved to their own row under the footer's
/// first when they had no room for their words.
fn targetRowControls(h: *Harness, out: []ui.Rect) ![]ui.Rect {
    const model = h.a.view.chip_anchor orelse return error.NoModelChip;
    const pill = h.a.view.composer_anchor orelse return error.NoComposer;
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.h != 20 or r.w <= 0 or r.x < pill.x or r.y < model.y + 24 or r.y + r.h > model.y + 50) continue;
        if (n >= out.len) return error.ExtraFooterControl;
        out[n] = r;
        n += 1;
    }
    return out[0..n];
}

/// The footer's controls after the model chip: every 20-point box in its
/// 24-point row.
fn footerControls(h: *Harness, out: []ui.Rect) ![]ui.Rect {
    const model = h.a.view.chip_anchor orelse return error.NoModelChip;
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.h != 20 or r.w <= 0 or r.y < model.y or r.y + r.h > model.y + 24 or r.x < model.x + model.w) continue;
        if (n >= out.len) return error.ExtraFooterControl;
        out[n] = r;
        n += 1;
    }
    return out[0..n];
}

test "draft footer controls end inside the composer in split panes" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try gitDraft(&h);
    var buf: [8]ui.Rect = undefined;

    // Unsplit there is room: every control keeps its words.
    for ([_][]const u8{ "Code", "synthetic", "New worktree", "From main" }) |label| try testing.expect(h.t.hasText(label));
    try testing.expectEqual(@as(usize, 5), (try footerControls(&h, &buf)).len);

    h.a.splitPane(.horizontal);
    // A fresh sibling intentionally resets Git picks. Choose its own base
    // before checking the full footer's responsive geometry.
    try testing.expect(h.a.new_ref == null);
    h.a.new_ref = try h.a.gpa.dupe(u8, "main");
    h.t.settle(1);
    for ([_]f32{ 1440, 1200, 1000, 900 }) |window_w| {
        h.t.resize(window_w, 780);
        h.t.settle(1);
        if (window_w == 1200) h.snap("draft-footer-split-pane");
        const pill = h.a.view.composer_anchor orelse return error.NoComposer;
        const controls = try footerControls(&h, &buf);
        var row2_buf: [4]ui.Rect = undefined;
        const targets = try targetRowControls(&h, &row2_buf);
        // Mode, checkout and ref: the computer and project are the pane
        // header's in a split, not drawn a second time here. None left
        // out, none past the row's 10-point inset, each whole or its
        // 28-point glyph.
        try testing.expectEqual(@as(usize, 3), controls.len + targets.len);
        try testing.expectEqual(@as(usize, 0), targets.len);
        const focus = h.a.tabs.layout().?.focus;
        try testing.expect(h.a.view.strip.panes[focus].project);
        try testing.expect(h.a.view.strip.panes[focus].computer);
        for (targets) |r| try testing.expect(r.x + r.w <= pill.x + pill.w - 10 + 0.01);
        for (controls, 0..) |r, i| {
            try testing.expect(r.x + r.w <= pill.x + pill.w - 10 + 0.01);
            try testing.expect(r.w >= 28);
            if (i > 0) try testing.expectApproxEqAbs(@as(f32, 4), r.x - controls[i - 1].x - controls[i - 1].w, 0.01);
        }
        // The ref is the last to give up its words.
        if (window_w >= 1000) try testing.expect(h.t.hasText("From main"));
    }

    // 900 points wide: the checkout is a glyph that still opens its menu,
    // and says what it is.
    try testing.expect(!h.t.hasText("New worktree"));
    const checkout = h.a.view.checkout_anchor orelse return error.NoCheckoutChip;
    try testing.expectApproxEqAbs(@as(f32, 28), checkout.w, 0.01);
    h.t.moveTo(checkout.x + checkout.w / 2, checkout.y + checkout.h / 2);
    h.t.advance(0.56);
    try testing.expectEqualStrings("New worktree", h.t.tooltipText() orelse return error.NoTooltip);
    h.t.click(checkout.x + checkout.w / 2, checkout.y + checkout.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.checkout_menu);
    try testing.expect(h.t.hasText("Current checkout"));
}

test "zen mode flattens sidebar and footer hierarchy while developer mode restores full controls" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try gitDraft(&h);

    // Developer mode exposes git checkout/branch chips in the draft footer.
    try testing.expectEqual(@import("motion_rules.zig").UiMode.developer, h.a.settings.uiMode());
    try testing.expect(h.t.hasText("New worktree"));
    try testing.expect(h.t.hasText("From main"));

    // Switching to Zen mode flattens the sidebar to a single list and hides git plumbing in the footer.
    h.a.settings.applyUiMode(.zen);
    h.a.settings.setNumber("sidebarWidth", 256);
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());
    try testing.expectEqual(settings.Organization.in_one_list, h.a.settings.organization());
    try testing.expect(!h.t.hasText("New worktree"));
    try testing.expect(!h.t.hasText("From main"));

    // Toggling UI mode returns to Developer mode and restores the full hierarchy.
    h.a.settings.toggleUiMode();
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.developer, h.a.settings.uiMode());
    try testing.expectEqual(settings.Organization.by_project, h.a.settings.organization());
    try testing.expect(h.t.hasText("New worktree"));
    try testing.expect(h.t.hasText("From main"));

    // 1-click sidebar footer pill switches straight from Dev -> Zen and Zen -> Dev.
    const dev_pill = textNode(&h.t, "Dev") orelse return error.NoSidebarModePill;
    const pill_rect = h.t.ctx.node(h.t.ctx.node(dev_pill).parent).rect;
    h.t.click(pill_rect.x + pill_rect.w / 2, pill_rect.y + pill_rect.h / 2);
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());
    try testing.expect(h.t.hasText("Sign in"));
    try testing.expect(h.t.hasText("New chat"));
    try testing.expect(!h.t.hasText("New worktree"));
    const zen_pill = textNode(&h.t, "Zen") orelse return error.NoZenFooterModePill;
    const zen_rect = h.t.ctx.node(h.t.ctx.node(zen_pill).parent).rect;
    h.t.click(zen_rect.x + zen_rect.w / 2, zen_rect.y + zen_rect.h / 2);
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.developer, h.a.settings.uiMode());
    h.a.settings.toggleUiMode();
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());

    // Cmd+Shift+M toggles back to Developer mode in one shortcut, and again back to Zen.
    try testing.expect(h.t.shortcut(.{ .key = 'm', .cmd = true, .shift = true }));
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.developer, h.a.settings.uiMode());
    try testing.expect(h.t.hasText("New worktree"));
    try testing.expect(h.t.shortcut(.{ .key = 'm', .cmd = true, .shift = true }));
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());

    // Individual moving parts can be turned on and off independently while keeping Zen's flat list and mode.
    h.a.settings.toggleMovingPart(.git_checkout_chrome);
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());
    try testing.expect(h.a.settings.hierarchyProfile().shows_git_checkout_chrome);
    try testing.expect(h.a.settings.hierarchyProfile().flat_session_list);
    try testing.expect(h.t.hasText("New worktree"));
    h.a.settings.toggleMovingPart(.git_checkout_chrome);
    h.t.settle(0.3);
    try testing.expectEqual(@import("motion_rules.zig").UiMode.zen, h.a.settings.uiMode());
    try testing.expect(!h.a.settings.hierarchyProfile().shows_git_checkout_chrome);
    try testing.expect(!h.t.hasText("New worktree"));

    // Command palette preserves 5 idle actions and surfaces mode/part switches when queried.
    const pal = @import("palette.zig");
    try testing.expectEqual(@as(usize, 5), pal.actionsFor("", true).len);
    try testing.expect(pal.actionsFor("zen", true).len >= 1);
    try testing.expect(pal.actionsFor("rail", true).len >= 1);
}

test "swarm chats stay out of Activity and pins but remain addressable by the monitor" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.settings.setText("sidebarLastActivity", "all");
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"parent","deviceId":"synthetic-device","title":"Running a swarm","spaceId":"synthetic-project","archived":false},
        \\ {"id":"swarm-00000000-0000-4000-8000-000000000001","deviceId":"synthetic-device","title":"Worker notes","spaceId":"synthetic-project","archived":false},
        \\ {"id":"swarm-00000000-0000-4000-8000-000000000002","deviceId":"synthetic-device","title":"Combined answer","spaceId":"synthetic-project","archived":false},
        \\ {"id":"ordinary","deviceId":"synthetic-device","title":"Review 1","spaceId":"synthetic-project","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("Activity"));
    try testing.expect(h.t.hasText("Running a swarm"));
    try testing.expect(h.t.hasText("Review 1"));
    try testing.expect(!h.t.hasText("Worker notes"));
    try testing.expect(!h.t.hasText("Combined answer"));
    try testing.expectEqual(@as(usize, 2), menus.activityCount(&h.a, .all));
    const worker = "swarm-00000000-0000-4000-8000-000000000001";
    const answer = "swarm-00000000-0000-4000-8000-000000000002";
    h.a.settings.setPins(&.{ worker, "parent" });
    h.t.settle(0.5);
    const pins = sidebar.visiblePins(&h.a, h.t.ctx.alloc());
    try testing.expectEqual(@as(usize, 1), pins.len);
    try testing.expectEqualStrings("parent", pins[0]);
    for ([_][]const u8{ worker, answer }) |id| {
        const chat = h.a.findChat(id) orelse return error.MissingSwarmChat;
        try testing.expect(!sidebar.listed(&h.a, chat));
        h.a.openChatInTab(id);
        try testing.expectEqualStrings(id, h.a.selected.?);
    }
}

test "zeron sidebar layout, titlebar back/forward navigation, and smooth disclosure collapse" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.settings.setNumber("sidebarWidth", 256);
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"proj-h","deviceId":"synthetic-device","name":"Harness","path":"/work/harness","gitDetected":true},
        \\ {"id":"proj-m","deviceId":"synthetic-device","name":"Mail","path":"/work/mail","gitDetected":true}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    const now = std.Io.Clock.Timestamp.now(testing.io, .real).raw.toMilliseconds();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"c-init","deviceId":"synthetic-device","title":"Initial Greeting Session","config":{"harness":"claude-code"},"spaceId":"proj-h","archived":false},
        \\ {"id":"c-casual","deviceId":"synthetic-device","title":"Casual Greeting Session","config":{"harness":"codex"},"spaceId":"proj-m","archived":false},
        \\ {"id":"c-arch","deviceId":"synthetic-device","title":"hey there","config":{"harness":"claude-code"},"spaceId":"proj-m","archived":true}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.chats.items[0].last_message_ms = now;
    h.a.chats.items[1].last_message_ms = now - 23 * 60 * 60 * 1000;
    h.a.chats.items[2].last_message_ms = now - 23 * 60 * 60 * 1000;
    h.t.settle(1);

    // The titlebar keeps its right-aligned menu above the full-width project button.
    const more = h.a.view.more_anchor orelse return error.MissingMoreButton;
    try testing.expect(more.y < 38);
    try testing.expect(more.x > 180);
    const filter = h.a.view.filter_anchor orelse return error.MissingProjectButton;
    try testing.expectApproxEqAbs(sidebar.cardInnerW(&h.a) - 16, filter.w, 0.5);
    try testing.expect(h.t.hasText("All projects"));
    try testing.expect(h.t.hasText("New chat"));
    try testing.expect(h.t.hasText("Search"));
    try testing.expect(h.t.hasText("Pull requests"));
    try testing.expect(h.t.hasText("Activity"));
    try testing.expect(h.t.hasText("Archived"));
    try testing.expect(h.t.hasText("Star on GitHub"));
    try testing.expect(h.t.hasText("Sign in"));
    try testing.expect(!h.t.hasText("Local"));

    // Navigate Home -> c-init -> c-casual, then verify [←] and [→] history navigation.
    try testing.expect(!h.a.canGoBack());
    h.a.openChatInTab("c-init");
    h.t.settle(0.4);
    try testing.expect(h.a.canGoBack());
    try testing.expect(!h.a.canGoForward());
    h.snap("desktop-zeron-sidebar");

    // Both surfaces extend to the window edges.
    try testing.expect(@import("view_tab_strip.zig").rendering.selectedBounds(&h.a) == null);
    _ = try expectDocked(&h.t.ctx, 256, 42);

    // The lone chat keeps its title in the window header.
    var topbar_pill = false;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (n.rect.y < 42 and std.mem.eql(u8, tx.str, "Initial Greeting Session")) {
            topbar_pill = true;
            break;
        },
        else => {},
    };
    try testing.expect(topbar_pill);

    h.a.goBack();
    h.t.settle(0.4);
    try testing.expect(h.a.selected == null);
    try testing.expect(h.a.canGoForward());
    h.a.goForward();
    h.t.settle(0.4);
    try testing.expectEqualStrings("c-init", h.a.selected.?);

    // Smooth 0.18s disclosure collapse & expand on "Activity".
    const hasCasualInSidebar = struct {
        fn check(t: *ui.Tester) bool {
            // The visible title can keep its last word instead of its middle.
            for (t.ctx.a11y_items.items) |item| {
                if (t.ctx.node(item.node_index).rect.x < 256 and std.mem.eql(u8, item.label, "Casual Greeting Session")) return true;
            }
            return false;
        }
    }.check;
    try testing.expect(hasCasualInSidebar(&h.t));
    try h.t.clickText("Activity");
    h.t.advance(0.06);
    try testing.expect(!h.a.view.sessions_open);
    // Mid-collapse: disclosure tween is active and still revealing partial rows.
    const sess_tw = h.a.view.disclosures.get("sessions") orelse return error.MissingSessionsTween;
    try testing.expect(sess_tw.animating(h.t.ctx.time, false));
    h.t.settle(1);
    try testing.expect(!hasCasualInSidebar(&h.t));
    try testing.expect(h.t.hasText("Activity (2)"));
    try h.t.clickText("Activity (2)");
    h.t.settle(1);
    try testing.expect(hasCasualInSidebar(&h.t));

    // Settings has one way back even with several underlying chats.
    @import("view_settings.zig").open(&h.a);
    h.t.settle(0.4);
    _ = try expectDocked(&h.t.ctx, 256, 42);
    try testing.expect(!h.t.hasText("Initial Greeting Session"));
    try testing.expect(h.a.view.strip.active_tab_anchor == null);
    try h.t.clickText("Back to chats");
    h.t.settle(0.4);
    try testing.expect(!h.a.view.settings_open);
    try testing.expectEqualStrings("c-init", h.a.selected.?);
    h.a.newWorkspaceSession();
    h.a.openChat("c-casual", "proj-m");
    @import("view_settings.zig").open(&h.a);
    h.t.settle(0.4);
    _ = try expectDocked(&h.t.ctx, 256, 42);
    try testing.expect(!h.t.hasText("Initial Greeting Session"));
    try testing.expect(h.a.view.strip.active_tab_anchor == null);
    try h.t.clickText("Back to chats");
    h.t.settle(0.4);
    try testing.expect(!h.a.view.settings_open);
    try testing.expectEqualStrings("c-casual", h.a.selected.?);
    // All tabs remain available on return, with the previous selection intact.
    const first_tab = for (h.t.ctx.nodes.items) |n| {
        switch (n.content) {
            .text => |tx| if (n.rect.y < 42 and n.rect.x >= 256 and std.mem.eql(u8, tx.str, "Initial Greeting Session")) {
                break n.rect;
            },
            else => {},
        }
    } else return error.MissingReturnedTab;
    h.t.click(first_tab.x + 3, first_tab.y + first_tab.h / 2);
    h.t.settle(0.4);
    try testing.expectEqualStrings("c-init", h.a.selected.?);

    // Pure luminance invariant: Zen cards stay strictly lighter than the shell across dark×frosted combinations.
    const panel_chrome = @import("view_panel_chrome.zig");
    const surfaces = @import("surface_palette.zig");
    for ([_]bool{ false, true }) |is_dark| {
        const base = theme.builtin(is_dark);
        for ([_]bool{ false, true }) |is_frosted| {
            const k = surfaces.apply(base, is_frosted);
            const page = panel_chrome.zenPageBg(k);
            const sh = k.shell.alpha(1);
            try testing.expect(theme.contrast(page, .{}) > theme.contrast(sh, .{}));
            if (!is_frosted) {
                const side_bg = panel_chrome.zenSidebarBg(k);
                try testing.expect(theme.contrast(side_bg, .{}) > theme.contrast(sh, .{}));
            }
        }
    }
}

test "top-right unified updates control opens the 340pt popover and dispatches Update & Update all" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    const devs = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-device","name":"Synthetic Mac Studio","online":true}]
    , .{});
    defer devs.deinit();
    try h.a.devices.replace(devs.value);
    if (h.a.device_id) |old| h.a.gpa.free(old);
    h.a.device_id = try h.a.gpa.dupe(u8, "synthetic-device");

    const updates = @import("agent_updates.zig");
    try updates.setTestStatuses(&h.a, "synthetic-device", true,
        \\[{"harness":"claude-code","installedVersion":"2.1.319","latestVersion":"2.1.322","phase":"available","canApply":true},
        \\ {"harness":"pi","installedVersion":"1.5.0","latestVersion":"1.5.2","phase":"available","canApply":true},
        \\ {"harness":"opencode","installedVersion":"1.0.2-R2040.1","latestVersion":"1.4.15-R8339.1","phase":"available","canApply":true}]
    );
    h.t.settle(1);
    h.t.frame();

    // No Home bottom island anymore; unified updates control sits in top-right titlebar.
    try testing.expect(!h.t.hasText("3 agent updates \u{00b7} Synthetic Mac Studio"));
    const btn_rect = h.a.view.updates_anchor orelse return error.MissingTopbarUpdatesButton;
    try testing.expect(btn_rect.y < 38);
    try testing.expect(btn_rect.x > 700);
    const update_width = @import("view_updates.zig").topbarUpdatesWidth(&h.a);
    try testing.expect(update_width <= 52);
    try testing.expectApproxEqAbs(update_width, btn_rect.w, 0.5);
    try testing.expect(h.t.hasText("3"));
    var update_buttons: usize = 0;
    for (h.t.ctx.a11y_items.items) |item| {
        const updates_button = std.mem.eql(u8, item.label, "3 updates");
        if (!updates_button and !std.mem.eql(u8, item.label, "Web preview")) continue;
        if (updates_button) update_buttons += 1;
        const node = h.t.ctx.node(item.node_index);
        try testing.expect(item.role == .button and item.enabled);
        if (node.style.background) |bg| try testing.expectEqual(@as(f32, 0), bg.a);
        try testing.expect(node.style.border == null);
    }
    try testing.expectEqual(@as(usize, 1), update_buttons);
    h.snap("desktop-updates-button");

    // Click the top-right control to open the 340pt anchored popover.
    h.t.click(btn_rect.x + btn_rect.w / 2, btn_rect.y + btn_rect.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.updates_popover);
    try testing.expect(h.t.hasText("Update all"));
    try testing.expect(h.t.hasText("Claude Code"));
    try testing.expect(h.t.hasText("2.1.319 \u{2192} 2.1.322"));
    try testing.expect(h.t.hasText("Pi"));
    try testing.expect(h.t.hasText("OpenCode"));
    h.snap("desktop-updates-popover");

    // Clicking a single [Update] button dispatches ApplyHarnessUpdate for Claude Code.
    try h.t.clickText("Update");
    h.t.settle(0.3);
    const single = h.a.agent_updates.last_action orelse return error.MissingDispatchedUpdateAction;
    try testing.expectEqualStrings("ApplyHarnessUpdate", single.method);
    try testing.expectEqualStrings("claude-code", single.harness);

    // Clicking [Update all] dispatches updates across all updatable rows (reaching opencode).
    try h.t.clickText("Update all");
    h.t.settle(0.3);
    const batch = h.a.agent_updates.last_action orelse return error.MissingDispatchedBatchAction;
    try testing.expectEqualStrings("ApplyHarnessUpdate", batch.method);
    try testing.expectEqualStrings("opencode", batch.harness);

    // 4+ updates inside the popover wrap in a scroll container with overlay scrollbar and 18pt bottom fade.
    try updates.setTestStatuses(&h.a, "synthetic-device", true,
        \\[{"harness":"claude-code","installedVersion":"2.1.319","latestVersion":"2.1.322","phase":"available","canApply":true},
        \\ {"harness":"codex","installedVersion":"0.168.0","latestVersion":"0.169.0","phase":"available","canApply":true},
        \\ {"harness":"pi","installedVersion":"1.5.0","latestVersion":"1.5.2","phase":"available","canApply":true},
        \\ {"harness":"opencode","installedVersion":"1.0.2","latestVersion":"1.4.15","phase":"available","canApply":true}]
    );
    h.t.settle(0.4);
    h.t.frame();
    try testing.expect(h.a.view.updates_popover);
    var has_scroll_fade_list = false;
    for (h.t.ctx.nodes.items) |n| {
        if (n.style.scroll and n.style.scroll_edge_fade == 18 and n.style.scrollbar == .overlay) {
            has_scroll_fade_list = true;
            break;
        }
    }
    try testing.expect(has_scroll_fade_list);
}

test "unified updates Skip persists per version token and reappears only when a newer version arrives" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    const devs = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-device","name":"Synthetic Mac Studio","online":true}]
    , .{});
    defer devs.deinit();
    try h.a.devices.replace(devs.value);
    if (h.a.device_id) |old| h.a.gpa.free(old);
    h.a.device_id = try h.a.gpa.dupe(u8, "synthetic-device");

    const updates = @import("agent_updates.zig");
    const avail =
        \\[{"harness":"claude-code","installedVersion":"2.1.319","latestVersion":"2.1.322","phase":"available","canApply":true}]
    ;
    try updates.setTestStatuses(&h.a, "synthetic-device", true, avail);
    h.t.settle(1);
    h.t.frame();
    const btn_rect = h.a.view.updates_anchor orelse return error.MissingTopbarUpdatesButton;
    h.t.click(btn_rect.x + btn_rect.w / 2, btn_rect.y + btn_rect.h / 2);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Skip"));

    try h.t.clickText("Skip");
    h.t.settle(1);
    try testing.expect(h.a.settings.isUpdateSkipped("agent:synthetic-device:claude-code", "2.1.322"));
    try testing.expect(h.a.view.updates_anchor == null);
    try testing.expect(!h.a.view.updates_popover);

    // Re-receiving the same version keeps it hidden.
    try updates.setTestStatuses(&h.a, "synthetic-device", true, avail);
    h.t.settle(1);
    try testing.expect(h.a.view.updates_anchor == null);

    // Receiving a newer version brings the topbar updates pill back.
    try updates.setTestStatuses(&h.a, "synthetic-device", true,
        \\[{"harness":"claude-code","installedVersion":"2.1.322","latestVersion":"2.1.330","phase":"available","canApply":true}]
    );
    h.t.settle(1);
    h.t.frame();
    try testing.expect(h.a.view.updates_anchor != null);
}

test "topbar updates pill disappears automatically once agent or engine updates finish" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    const devs = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-device","name":"Synthetic Mac Studio","online":true}]
    , .{});
    defer devs.deinit();
    try h.a.devices.replace(devs.value);
    if (h.a.device_id) |old| h.a.gpa.free(old);
    h.a.device_id = try h.a.gpa.dupe(u8, "synthetic-device");

    const updates = @import("agent_updates.zig");
    const vu = @import("view_updates.zig");

    // 1. Available agent update renders the topbar updates pill.
    try updates.setTestStatuses(&h.a, "synthetic-device", true,
        \\[{"harness":"claude-code","installedVersion":"2.1.319","latestVersion":"2.1.322","phase":"available","canApply":true}]
    );
    h.t.settle(1);
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), vu.topbarUpdatesCount(&h.a));
    try testing.expect(h.a.view.updates_anchor != null);

    // 2. Once the agent finishes updating (`phase: "updated"`), the topbar pill goes away automatically.
    try updates.setTestStatuses(&h.a, "synthetic-device", true,
        \\[{"harness":"claude-code","installedVersion":"2.1.322","latestVersion":"2.1.322","phase":"updated","canApply":false}]
    );
    h.t.settle(1);
    h.t.frame();
    h.snap("completed-update-pill");
    try testing.expectEqual(@as(usize, 0), vu.topbarUpdatesCount(&h.a));
    try testing.expectEqual(@as(f32, 0), vu.topbarUpdatesWidth(&h.a));
    try testing.expect(h.a.view.updates_anchor == null);
    try testing.expect(!h.a.view.updates_popover);

    // 3. A completed Codegraff engine update (`graff_kind == .updated`) also stays out of the topbar pill,
    //    while a staged desktop app update awaiting Restart (matching installed version) still stays actionable.
    const to = "0.302.99.0";
    @memcpy(h.a.updates.graff_to[0..to.len], to);
    h.a.updates.graff_to_len = to.len;
    h.a.updates.graff_kind = .updated;
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), vu.topbarUpdatesCount(&h.a));

    const app_ver = "99.0.0";
    @memcpy(h.a.release.latest[0..app_ver.len], app_ver);
    h.a.release.latest_len = app_ver.len;
    h.a.updates.setAppInstalled(app_ver);
    h.t.settle(1);
    h.t.frame();
    try testing.expectEqual(@as(usize, 1), vu.topbarUpdatesCount(&h.a));
    try testing.expect(h.a.view.updates_anchor != null);
}

test "failed Codex Xcode license update shows diagnostic, Copy command, and local-only Open Terminal (#125)" {
    const updates = @import("agent_updates.zig");
    const vu = @import("view_updates.zig");

    // 1. Local Mac: surfaces Xcode license explanation, Copy command, Open Terminal, and Retry.
    {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        const devs = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic-device","name":"Synthetic MacBook","online":true}]
        , .{});
        defer devs.deinit();
        try h.a.devices.replace(devs.value);
        if (h.a.device_id) |old| h.a.gpa.free(old);
        h.a.device_id = try h.a.gpa.dupe(u8, "synthetic-device");

        try updates.setTestStatuses(&h.a, "synthetic-device", true,
            \\[{"harness":"codex","installedVersion":"0.171.0","latestVersion":"0.172.0","phase":"failed","canApply":true,"error":{"kind":"install","message":"Error: Agreeing to the Xcode/iOS license requires admin privileges, please run \"sudo xcodebuild -license\" and then retry this command."}}]
        );
        h.t.settle(1);
        h.t.frame();
        const btn = h.a.view.updates_anchor orelse return error.MissingTopbarUpdatesButton;
        h.t.click(btn.x + btn.w / 2, btn.y + btn.h / 2);
        h.t.settle(0.4);
        h.t.frame();
        try testing.expect(h.a.view.updates_popover);
        try testing.expect(h.t.hasText("Homebrew can\u{2019}t update Codex until you accept the Xcode license."));
        try testing.expect(h.t.hasText("Copy command"));
        try testing.expect(h.t.hasText("Open Terminal"));
        try testing.expect(h.t.hasText("Retry"));
        try testing.expect(h.t.hasText("Skip"));

        try h.t.clickText("Copy command");
        h.t.settle(0.2);
        try testing.expectEqualStrings(vu.xcode_license_cmd, h.t.clipboard.items);

        try h.t.clickText("Open Terminal");
        h.t.settle(0.2);
        try testing.expectEqual(@as(u32, 1), h.a.updates.test_opened_terminal_count);
        try testing.expect(h.a.agent_updates.last_action == null);

        try h.t.clickText("Retry");
        h.t.settle(0.2);
        const retry = h.a.agent_updates.last_action orelse return error.MissingRetryAction;
        try testing.expectEqualStrings("ApplyHarnessUpdate", retry.method);
        try testing.expectEqualStrings("codex", retry.harness);
    }

    // 2. Remote Mac: shows remote device recovery instruction and omits Open Terminal.
    {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        const devs = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic-device","name":"Local MacBook","online":true},{"id":"remote-mac","name":"Build Mini","online":true}]
        , .{});
        defer devs.deinit();
        try h.a.devices.replace(devs.value);
        if (h.a.device_id) |old| h.a.gpa.free(old);
        h.a.device_id = try h.a.gpa.dupe(u8, "synthetic-device");

        try updates.setTestStatuses(&h.a, "remote-mac", true,
            \\[{"harness":"codex","installedVersion":"0.171.0","latestVersion":"0.172.0","phase":"failed","canApply":true,"error":{"kind":"install","message":"Error: please run sudo xcodebuild -license"}}]
        );
        h.t.settle(1);
        h.t.frame();
        const btn = h.a.view.updates_anchor orelse return error.MissingTopbarUpdatesButton;
        h.t.click(btn.x + btn.w / 2, btn.y + btn.h / 2);
        h.t.settle(0.4);
        h.t.frame();
        try testing.expect(h.t.hasText("Homebrew can\u{2019}t update Codex until you accept the Xcode license."));
        try testing.expect(h.t.hasText("Run sudo xcodebuild -license on Build Mini, review and accept the license, then retry."));
        try testing.expect(h.t.hasText("Copy command"));
        try testing.expect(!h.t.hasText("Open Terminal"));
        try testing.expect(h.t.hasText("Retry"));
    }

    // 3. Generic unrecognized failure: shows wrapped diagnostic alongside Retry and Skip.
    {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        const devs = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"synthetic-device","name":"Local MacBook","online":true}]
        , .{});
        defer devs.deinit();
        try h.a.devices.replace(devs.value);
        if (h.a.device_id) |old| h.a.gpa.free(old);
        h.a.device_id = try h.a.gpa.dupe(u8, "synthetic-device");

        try updates.setTestStatuses(&h.a, "synthetic-device", true,
            \\[{"harness":"codex","installedVersion":"0.171.0","latestVersion":"0.172.0","phase":"failed","canApply":true,"error":{"kind":"install","message":"Error: SHA256 checksum mismatch for codex bottle"}}]
        );
        h.t.settle(1);
        h.t.frame();
        const btn = h.a.view.updates_anchor orelse return error.MissingTopbarUpdatesButton;
        h.t.click(btn.x + btn.w / 2, btn.y + btn.h / 2);
        h.t.settle(0.4);
        h.t.frame();
        try testing.expect(h.t.hasText("Error: SHA256 checksum mismatch for codex bottle"));
        try testing.expect(!h.t.hasText("Open Terminal"));
        try testing.expect(!h.t.hasText("Copy command"));
        try testing.expect(h.t.hasText("Retry"));
        try testing.expect(h.t.hasText("Skip"));
    }
}

test "an update failure that only mentions Xcode and a LICENSE file keeps its own diagnostic (#125)" {
    const updates = @import("agent_updates.zig");
    const vu = @import("view_updates.zig");
    const unrelated = "npm error EACCES: permission denied, unlink '/opt/demo/node_modules/xcode/LICENSE'";

    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    const devs = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-device","name":"Local MacBook","online":true}]
    , .{});
    defer devs.deinit();
    try h.a.devices.replace(devs.value);
    if (h.a.device_id) |old| h.a.gpa.free(old);
    h.a.device_id = try h.a.gpa.dupe(u8, "synthetic-device");

    try updates.setTestStatuses(&h.a, "synthetic-device", true,
        \\[{"harness":"codex","installedVersion":"0.171.0","latestVersion":"0.172.0","phase":"failed","canApply":true,"error":{"kind":"install","message":"npm error EACCES: permission denied, unlink '/opt/demo/node_modules/xcode/LICENSE'"}}]
    );
    h.t.settle(1);
    h.t.frame();
    const btn = h.a.view.updates_anchor orelse return error.MissingTopbarUpdatesButton;
    h.t.click(btn.x + btn.w / 2, btn.y + btn.h / 2);
    h.t.settle(0.4);
    h.t.frame();
    if (std.c.getenv("NANO_SNAP_DIR")) |dir| {
        var buf: [1024]u8 = undefined;
        const path = try std.fmt.bufPrint(&buf, "{s}/update-failure-unrelated.png", .{std.mem.span(dir)});
        h.t.screenshot(path) catch {};
    }
    try testing.expect(h.t.hasText(unrelated));
    try testing.expect(!h.t.hasText("Copy command"));
    try testing.expect(!h.t.hasText("Open Terminal"));
    try testing.expect(h.t.hasText("Retry"));
    try testing.expect(h.t.hasText("Skip"));

    try testing.expect(!vu.isXcodeLicenseBlocker(null));
    try testing.expect(!vu.isXcodeLicenseBlocker(unrelated));
    try testing.expect(!vu.isXcodeLicenseBlocker("license changed\nnpm error gyp: No Xcode or CLT version detected!"));
    for ([_][]const u8{
        "Error: You have not agreed to the Xcode license. Run `sudo xcodebuild -license` and retry.",
        "You have not agreed to the Xcode license agreements.",
        "Agreeing to the Xcode/iOS license requires admin privileges",
        "The Xcode license has not been accepted",
        "  sudo xcodebuild -license accept",
    }) |msg| try testing.expect(vu.isXcodeLicenseBlocker(msg));
}

test "sidebar star banner, right-click menu, bottom account row, and compact model account popover" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.t.settle(1);

    // Right-click on the Star on GitHub banner opens its context menu and copies codegraff URL.
    const star_txt = h.t.findText("Star on GitHub") orelse return error.MissingStarBanner;
    h.t.secondaryClick(star_txt.x + 12, star_txt.y + star_txt.h / 2);
    h.t.settle(0.4);
    try testing.expect(h.a.view.star_menu);
    try testing.expect(h.t.hasText("Open in browser"));
    try testing.expect(h.t.hasText("Copy link"));
    try h.t.clickText("Copy link");
    h.t.settle(0.4);
    try testing.expectEqualStrings(sidebar.star_github_url, h.t.clipboard.items);
    try testing.expect(!h.a.view.star_menu);

    // Left-clicking Star on GitHub records the codegraff URL and persists dismissal.
    try h.t.clickText("Star on GitHub");
    h.t.settle(0.4);
    try testing.expectEqualStrings("https://github.com/justrach/codegraff", h.a.view.last_opened_url.?);
    try testing.expect(h.a.settings.get(.star_banner_dismissed));
    try testing.expect(!h.t.hasText("Star on GitHub"));

    // Reset star banner and verify close button dismisses without opening URL.
    h.a.settings.set(.star_banner_dismissed, false);
    h.a.gpa.free(h.a.view.last_opened_url.?);
    h.a.view.last_opened_url = null;
    h.t.settle(0.4);
    const sr = h.t.findText("Star on GitHub") orelse return error.MissingStarBanner;
    var close_rect: ?ui.Rect = null;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .image => if (@abs((n.rect.y + n.rect.h / 2) - (sr.y + sr.h / 2)) < 8 and n.rect.x < 256) {
            if (close_rect == null or n.rect.x > close_rect.?.x) close_rect = n.rect;
        },
        else => {},
    };
    const cr = close_rect orelse return error.MissingStarClose;
    h.t.click(cr.x + cr.w / 2, cr.y + cr.h / 2);
    h.t.settle(0.4);
    try testing.expect(h.a.settings.get(.star_banner_dismissed));
    try testing.expect(h.a.view.last_opened_url == null);
    try testing.expect(!h.t.hasText("Star on GitHub"));

    // Clicking Sign in in the bottom sidebar row opens Settings directly on Profile & sync
    // with aligned Settings panels at y == 42, single Back to chats + esc hints, and no duplicate Back button.
    try h.t.clickText("Sign in");
    h.t.settle(0.4);
    try testing.expect(h.a.view.settings_open);
    try testing.expectEqual(settings.Section.account, h.a.settings.section);
    try testing.expect(h.t.hasText("Profile & sync"));
    try testing.expect(h.t.hasText("CodeGraff Account"));
    try testing.expect(h.t.hasText("Yours when you sign in"));
    try testing.expect(h.t.hasText("Back to chats"));
    const side_w = h.a.settings.sidebarWidth();
    _ = try expectDocked(&h.t.ctx, side_w, 42);
    var duplicate_back_row = false;
    var topbar_nav_control = false;
    var esc_badge_count: usize = 0;
    for (h.t.ctx.nodes.items) |n| {
        switch (n.content) {
            .text => |tx| {
                if (std.mem.eql(u8, tx.str, "Back")) duplicate_back_row = true;
                if (std.mem.eql(u8, tx.str, "esc")) esc_badge_count += 1;
            },
            else => {},
        }
        if (n.rect.y < 38 and n.rect.x < side_w and n.rect.w == 24 and n.rect.h == 24 and n.style.control) {
            topbar_nav_control = true;
        }
    }
    try testing.expect(!duplicate_back_row);
    try testing.expect(!topbar_nav_control);
    // One way out of Settings, Back to chats with its esc hint; no second Close pill.
    try testing.expectEqual(@as(usize, 1), esc_badge_count);

    // Pressing Escape exits Zen Settings cleanly; reopening and clicking "Back to chats" also exits.
    _ = h.t.shortcut(.{ .key = @import("nanoui").ui.Shortcut.escape });
    h.t.settle(0.4);
    try testing.expect(!h.a.view.settings_open);
    try h.t.clickText("Sign in");
    h.t.settle(0.4);
    try testing.expect(h.a.view.settings_open);

    // Click the single "Back to chats" row to close Settings while remaining in the draft workspace.
    try h.t.clickText("Back to chats");
    h.t.settle(0.4);
    try testing.expect(!h.a.view.settings_open);

    // Test compact composer model+account+slider popover with per-model brand accent color.
    h.a.setHarness("codex");
    const mfor = try h.a.gpa.dupe(u8, "codex");
    h.a.retireSlice(h.a.models_for);
    h.a.models_for = mfor;
    const mjson = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"openai/gpt-6.1-sol","label":"GPT-6.1-Sol","context":1048576,"maker":"openai","billing":"plan","reasoningLevels":["low","medium","high","xhigh"],"defaultReasoningLevel":"high"}]
    , .{});
    defer mjson.deinit();
    try h.a.models.replace(mjson.value);
    h.a.setModel("openai/gpt-6.1-sol");
    const accts = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"accounts":[{"id":"acct-1","harness":"codex","email":"alex@example.com","active":true,"switchable":true},{"id":"acct-2","harness":"codex","email":"team@example.com","active":false,"switchable":true}]}
    , .{});
    defer accts.deinit();
    @import("view_settings_accounts.zig").setSnapshot(&h.a, accts.value);
    h.t.settle(0.4);
    h.a.togglePickerCompact();
    h.t.settle(0.4);
    try testing.expect(h.a.view.model_picker.track != null);
    const tr = h.a.view.model_picker.track.?;
    var has_blue_rail = false;
    var has_capsule_thumb = false;
    var slider_textures: usize = 0;
    for (h.t.ctx.nodes.items) |n| {
        if (n.content == .texture and n.rect.y >= tr.y - 2 and n.rect.y <= tr.y + tr.h + 2) {
            slider_textures += 1;
        }
        if (n.rect.h == 28 and n.rect.w > 40) {
            if (n.style.background) |bg| {
                if (bg.b > bg.r + 0.2) has_blue_rail = true;
            }
        }
        if (n.rect.w == 44 and n.rect.h == 32) {
            has_capsule_thumb = true;
        }
    }
    try testing.expectEqual(@as(usize, 0), slider_textures);
    try testing.expect(has_blue_rail);
    try testing.expect(has_capsule_thumb);
    try testing.expect(h.t.hasText("Account"));
    try testing.expect(h.t.hasText("alex@example.com"));
    try testing.expect(h.t.hasText("REASONING"));
    try h.t.clickText("Account");
    h.t.settle(0.4);
    try testing.expect(h.a.view.model_picker.account_submenu);
    try testing.expect(h.t.hasText("Add account"));

    // Close picker and open a chat panel: unscrolled Zen chat panel must not paint topFade strips.
    h.a.togglePickerCompact();
    h.a.openChatInTab("synthetic-chat");
    h.t.settle(0.4);
    var top_fade_strips: usize = 0;
    for (h.t.ctx.nodes.items) |n| {
        if (n.rect.x >= side_w and n.rect.y >= 42 and n.rect.y < 70 and n.rect.h == 1 and n.rect.w > 200) {
            if (n.style.background != null) top_fade_strips += 1;
        }
    }
    try testing.expectEqual(@as(usize, 0), top_fade_strips);
}

test "modelEffortColor uses Harness per-model brand colors across dark and light modes" {
    const picker = @import("view_picker.zig");
    const dark_k = theme.colors(true);
    const light_k = theme.colors(false);

    const gpt: @import("workspace.zig").Model = .{ .id = "openai/gpt-6.1-sol", .label = "GPT-6.1-Sol", .maker = "openai" };
    try testing.expectEqual(@as(u24, 0x66b5ff), picker.colorToHex(picker.modelEffortColor(gpt, "codex", dark_k)));
    try testing.expectEqual(@as(u24, 0x2563eb), picker.colorToHex(picker.modelEffortColor(gpt, "codex", light_k)));

    const claude: @import("workspace.zig").Model = .{ .id = "anthropic/claude-opus-5.5", .label = "Claude Opus 5.5", .maker = "anthropic" };
    try testing.expectEqual(@as(u24, 0xd97757), picker.colorToHex(picker.modelEffortColor(claude, "claude-code", dark_k)));
    try testing.expectEqual(@as(u24, 0xd97757), picker.colorToHex(picker.modelEffortColor(claude, "claude-code", light_k)));

    const unknown: @import("workspace.zig").Model = .{ .id = "custom/model", .label = "Custom Model" };
    try testing.expectEqual(picker.colorToHex(dark_k.accent), picker.colorToHex(picker.modelEffortColor(unknown, "custom", dark_k)));
}

test "desktop 3-pane horizontal split contains tool rows, question chips, and session footer within each pane" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.t.resize(1280, 780);
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"proj-split","deviceId":"synthetic-device","name":"harness","path":"/work/harness","gitDetected":true}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"split-a","deviceId":"synthetic-device","title":"Left Split Pane","spaceId":"proj-split","cwd":"/work/.graff/worktrees/s1","branch":"feat/split-a","archived":false},
        \\ {"id":"split-b","deviceId":"synthetic-device","title":"Center Split Pane","spaceId":"proj-split","cwd":"/work/.graff/worktrees/s2","branch":"feat/split-b","archived":false},
        \\ {"id":"split-c","deviceId":"synthetic-device","title":"Right Split Pane","spaceId":"proj-split","cwd":"/work/.graff/worktrees/s3","branch":"feat/split-c","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);

    h.a.openChatInTab("split-a");
    h.a.splitPane(.horizontal);
    h.a.tabs.setCurrent("split-b");
    h.a.select("split-b", "proj-split");
    h.a.splitPane(.horizontal);
    h.a.tabs.setCurrent("split-c");
    h.a.select("split-c", "proj-split");
    h.a.focusPane(1);
    h.t.settle(1);

    const doc_b = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"e1","role":"assistant","status":"complete","parts":[
        \\  {"id":"t1","kind":"tool","resolved":true,"call":{"kind":"shell","command":"git status --short"}},
        \\  {"id":"t2","kind":"tool","resolved":true,"call":{"kind":"editFile","path":"apps/nano/src/view_question.zig"}},
        \\  {"id":"m1","kind":"text","text":"Checking where `main`, the branches and the worktrees stand before changing anything."},
        \\  {"id":"q1","kind":"input","resolved":false,"questions":[{"id":"q-main","header":"Cleanup","question":"This worktree is now on `main`, level with `origin/main` (b3727a7), which cleanup mode should run?","options":["Prune clean throwaway worktrees","Keep all worktrees"]}]}
        \\]}]}
    , .{});
    defer doc_b.deinit();
    try h.a.transcript.apply(doc_b.value);
    h.t.settle(1);
    h.t.frame();
    h.snap("desktop-3pane-split-fixed");

    // The transcript chip stays in the center pane; the active question in
    // this narrow split gets a separate window-bounded answer card.
    const q_label = h.t.findText("Question") orelse return error.MissingQuestionChip;
    const layout_s = h.a.tabs.layout() orelse return error.MissingSplitLayout;
    try testing.expectEqual(@as(usize, 3), layout_s.panes.items.len);
    const pane_each = h.a.view.chrome.chat_width / 3;
    const center_right = sidebar.widthOf(&h.a) + h.a.view.chrome.leading + pane_each * 2;
    try testing.expect(q_label.x + q_label.w < center_right);
    try testing.expect(@import("view_question.zig").expanded(&h.t.ctx, &h.a));
    try testing.expect(h.t.hasText("Stop turn"));
    var question_text_found = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, "This worktree is now")) {
            question_text_found = true;
            try testing.expect(node.rect.x >= 0 and node.rect.x + node.rect.w <= h.t.ctx.size.w + 1);
        },
        else => {},
    };
    try testing.expect(question_text_found);
}

test "session footer renders account usage ring alongside context ring, opens account switcher popover, and optimistically switches accounts" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();

    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"c-usage","deviceId":"synthetic-device","title":"Account usage footer session","spaceId":"synthetic-project","archived":false,"config":{"harness":"claude-code","model":"anthropic/claude-opus-5.5"}}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);

    h.a.openChatInTab("c-usage");
    const doc = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[{"id":"u1","role":"user","status":"complete","parts":[{"id":"p1","kind":"text","text":"Check footer rings"}]}],
        \\ "contextUsage":{"tokens":46000,"window":200000}}
    , .{});
    defer doc.deinit();
    try h.a.transcript.apply(doc.value);
    h.t.settle(1);

    // Without usageWindows, only #context-usage renders.
    try testing.expect(h.t.hasText("23%"));
    try testing.expect(h.a.view.account_usage.anchor == null);

    const accts = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"accounts":[
        \\  {"id":"acct-primary","harness":"claude-code","email":"alex@example.com","planLabel":"Max 20x","active":true,"switchable":true,
        \\   "usageWindows":[{"label":"5h","usedFraction":0.38,"resetsAt":"2026-11-15T14:00:00Z"},{"label":"7d","usedFraction":0.21,"resetsAt":"2026-11-20T00:00:00Z"}]},
        \\  {"id":"acct-backup","harness":"claude-code","email":"studio@example.com","planLabel":"Pro","active":false,"switchable":true,
        \\   "usageWindows":[{"label":"5h","usedFraction":0.86,"resetsAt":"2026-11-15T16:00:00Z"}]}
        \\]}
    , .{});
    defer accts.deinit();
    @import("view_settings_accounts.zig").setSnapshot(&h.a, accts.value);
    h.t.settle(1);
    h.t.frame();

    // Both rings sit side by side (#account-usage to the left of #context-usage) with zero idle wake timer.
    try testing.expect(h.t.hasText("38%"));
    try testing.expect(h.t.hasText("23%"));
    try testing.expect(h.a.tick(h.t.ctx.time) == null);
    h.t.ctx.input.window_active = false;
    h.t.frame();
    try testing.expect(h.t.ctx.frame_in == null);
    h.t.ctx.input.window_active = true;
    h.t.frame();
    const acct_anchor = h.a.view.account_usage.anchor orelse return error.NoAccountUsageAnchor;
    const ctx_anchor = h.a.view.context.anchor orelse return error.NoContextUsageAnchor;
    try testing.expect(acct_anchor.x + acct_anchor.w <= ctx_anchor.x + 0.01);

    // Provide a mock scene reply for ActivateAgentAccount before clicking.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"ActivateAgentAccount":{"ok":true}}
    , .{});
    h.a.engine.state = .connected;

    // Click #account-usage -> opens #account-usage-menu upward above the footer ring.
    h.t.click(acct_anchor.x + acct_anchor.w / 2, acct_anchor.y + acct_anchor.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.account_usage.open);
    for ([_][]const u8{ "Claude Code accounts", "alex@example.com", "Max 20x", "In use", "5h", "7d", "studio@example.com", "Pro", "86%" }) |needle| {
        try testing.expect(h.t.hasText(needle));
    }
    const card = h.a.view.account_usage.card orelse return error.NoAccountUsageCard;
    try testing.expect(card.y + card.h <= acct_anchor.y + 0.01);

    // Clicking the inactive switchable account optimistically switches and sends ActivateAgentAccount.
    try h.t.clickText("studio@example.com");
    h.t.settle(1);
    try testing.expect(h.t.hasText("86%"));
    var sent_activate = false;
    for (h.a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, "ActivateAgentAccount") != null and std.mem.indexOf(u8, frame, "acct-backup") != null) {
            sent_activate = true;
            break;
        }
    }
    try testing.expect(sent_activate);

    // Pressing Escape dismisses the popover cleanly.
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.settle(1);
    try testing.expect(!h.a.view.account_usage.open);

    // Clicking #context-usage pins the context card immediately without waiting for hover delay.
    h.t.click(ctx_anchor.x + ctx_anchor.w / 2, ctx_anchor.y + ctx_anchor.h / 2);
    h.t.settle(1);
    try testing.expect(h.a.view.context.open);
    try testing.expect(h.a.view.context.pinned);
    try testing.expect(h.t.hasText("Context"));
}

test "single Zen chat and settings stay flush with the joined sidebar without a stray tab" {
    const rendering = @import("view_tab_strip.zig").rendering;
    const Find = struct {
        /// Find the leftmost tab in the title bar.
        fn firstPill(ctx: *ui.Context) ?ui.Rect {
            for (ctx.nodes.items) |n| {
                if (n.rect.y < 38 and @abs(n.rect.h - 28) < 0.5 and n.style.clip and n.style.control) {
                    return n.rect;
                }
            }
            return null;
        }
    };

    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    // Two synthetic devices keep the device picker visible, and a
    // second conversation in the same project lets the strip hold two tabs later.
    const devices = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-device","name":"Synthetic studio"},{"id":"synthetic-remote","name":"Synthetic build box"}]
    , .{});
    defer devices.deinit();
    try h.a.devices.replace(devices.value);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-chat","deviceId":"synthetic-device","title":"Synthetic navigation conversation","spaceId":"synthetic-project","archived":false},
        \\ {"id":"synthetic-second","deviceId":"synthetic-device","title":"Synthetic follow-up conversation","spaceId":"synthetic-project","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.a.settings.applyUiMode(.zen);
    h.a.openChatInTab("synthetic-chat");
    h.t.settle(1);

    // Only real tabs belong above the conversation. Preserve the device picker
    // and [⋯] clearance for both the default and a wider docked sidebar.
    for ([_]f32{ 224, 300 }) |width| {
        h.a.settings.setNumber("sidebarWidth", width);
        h.t.settle(0.5);
        const card = try expectDocked(&h.t.ctx, h.a.view.sidebar_width, 42);
        const more = h.a.view.more_anchor orelse return error.MissingMoreAnchor;
        const device = h.a.view.strip.device_anchor orelse return error.MissingDeviceAnchor;
        try testing.expectApproxEqAbs(width, card.x, 0.5);
        try testing.expect(Find.firstPill(&h.t.ctx) == null);
        try testing.expect(more.x + more.w + 12 <= device.x);
        try testing.expect(device.x >= @import("window_chrome.zig").leading);
    }

    // A single hidden chat must not become a selected tab in Settings.
    try h.t.clickText("Sign in");
    h.t.settle(0.4);
    try testing.expect(h.a.view.settings_open);
    {
        const card = try expectDocked(&h.t.ctx, h.a.view.sidebar_width, 42);
        try testing.expectApproxEqAbs(@as(f32, 300), card.x, 0.5);
        try testing.expect(Find.firstPill(&h.t.ctx) == null);
        try testing.expect(h.a.view.strip.active_tab_anchor == null);
    }

    // The page stays flush while the first tab clears its rounded corner.
    try h.t.clickText("Back to chats");
    h.t.settle(0.4);
    h.a.openChatInTab("synthetic-second");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 2), rendering.singleSpec(&h.a).n);
    try testing.expect(!rendering.usesWindowedChatCaption(&h.a));
    {
        const card = try expectDocked(&h.t.ctx, h.a.view.sidebar_width, 42);
        const pill = Find.firstPill(&h.t.ctx) orelse return error.MissingActivePill;
        try testing.expectApproxEqAbs(@as(f32, 300), card.x, 0.5);
        try testing.expectApproxEqAbs(card.x + 6, pill.x, 0.5);
    }

    // At the default width the first tab follows the chat back to 224 and clears [⋯].
    h.a.settings.setNumber("sidebarWidth", 224);
    h.t.settle(0.5);
    {
        const card = try expectDocked(&h.t.ctx, h.a.view.sidebar_width, 42);
        const pill = Find.firstPill(&h.t.ctx) orelse return error.MissingActivePill;
        const more = h.a.view.more_anchor orelse return error.MissingMoreAnchor;
        try testing.expectApproxEqAbs(@as(f32, 224), card.x, 0.5);
        try testing.expectApproxEqAbs(card.x + 6, pill.x, 0.5);
        try testing.expect(more.x + more.w + 12 <= pill.x);
    }

    // Two tabs, sidebar collapsed: the strip starts after the traffic lights, toggle, history, and mode controls.
    _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
    h.t.settle(0.5);
    try testing.expect(h.a.view.sidebar_width < 0.5);
    try testing.expect(!rendering.usesWindowedChatCaption(&h.a));
    {
        const pill = Find.firstPill(&h.t.ctx) orelse return error.MissingActivePill;
        const min_x = @import("window_chrome.zig").leading + 24 + 56 + 14;
        try testing.expect(pill.x >= min_x - 0.5);
    }
}

fn sidebarRefinementRows(h: *Harness, empty: bool) !void {
    const data = try std.json.parseFromSlice(std.json.Value, testing.allocator, if (empty) "[]" else
        \\[{"id":"guide","deviceId":"synthetic-device","spaceId":"synthetic-project","title":"Field guide","archived":false},
        \\ {"id":"route","deviceId":"synthetic-device","spaceId":"synthetic-project","title":"Walking route","archived":false},
        \\ {"id":"itinerary","deviceId":"synthetic-device","spaceId":"synthetic-project","title":"Island itinerary","archived":false}]
    , .{});
    defer data.deinit();
    try h.a.chats.replace(data.value);
    h.a.chats_synced = true;
    const day = 24 * 60 * 60 * 1000;
    for (h.a.chats.items, 0..) |*ch, i| ch.last_message_ms = h.a.nowMs() - (2 + @as(i64, @intCast(i)) * 4) * day;
    h.t.settle(0.5);
}

test "sidebar refinement: first message guidance" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try sidebarRefinementRows(&h, true);
    for ([_][]const u8{ "inOneList", "byStatus" }) |organization| {
        h.a.settings.setText("sidebarOrganization", organization);
        h.t.settle(0.4);
        try testing.expect(h.t.hasText("No sessions yet"));
        try testing.expect(h.t.hasText("Send a message to start."));
        try testing.expect(!h.t.hasText("Sessions"));
        try testing.expect(!h.t.hasText("No recent sessions"));
    }
}

test "workspace polish: the date range has one raised selection and three full height targets" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try sidebarRefinementRows(&h, false);
        for ([_][]const u8{ "All", "7d", "1d" }) |pick| {
            try h.t.clickText(pick);
            h.t.moveTo(0, 0);
            h.t.settle(0.4);
            for ([_][]const u8{ "1d", "7d", "All" }) |label| {
                const text = textNode(&h.t, label) orelse return error.MissingActivityLabel;
                const face = h.t.ctx.node(h.t.ctx.node(text).parent);
                const target = h.t.ctx.node(face.parent);
                try testing.expect(target.style.control and target.rect.w >= 32 and target.rect.h >= 32);
                try testing.expectEqual(std.mem.eql(u8, label, pick), face.style.background != null);
                const well = h.t.ctx.node(target.parent);
                var found = false;
                for (h.t.ctx.nodes.items) |node| {
                    if (node.parent != target.parent or node.style.background == null) continue;
                    if (node.rect.w < well.rect.w - 4 or node.rect.h <= face.rect.h or node.rect.h >= target.rect.h) continue;
                    if (std.mem.eql(u8, label, "1d")) try testing.expectEqual(@as(f32, 2), face.rect.x - node.rect.x);
                    if (std.mem.eql(u8, label, "All")) try testing.expectEqual(@as(f32, 2), node.rect.x + node.rect.w - face.rect.x - face.rect.w);
                    found = true;
                }
                try testing.expect(found);
            }
        }
    }
}

test "sidebar refinement: activity filters and recovery" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try sidebarRefinementRows(&h, false);
    const filter = h.t.findText("All projects") orelse return error.MissingProjects;
    var right: f32 = 0;
    for ([_][]const u8{ "Last active", "1d", "7d", "All" }) |label| {
        const r = h.t.findText(label) orelse return error.MissingActivityLabel;
        try testing.expect(r.x >= right and r.x + r.w < sidebar.widthOf(&h.a));
        try testing.expect(r.y >= filter.y + filter.h);
        right = r.x + r.w;
    }
    try h.t.clickText("7d");
    h.t.settle(0.4);
    try testing.expectEqual(settings.LastActivity.d7, h.a.settings.lastActivity());
    try testing.expect(h.t.hasText("Field guide"));
    try testing.expect(h.t.hasText("Walking route"));
    try testing.expect(!h.t.hasText("Island itinerary"));
    try h.t.clickText("1d");
    h.t.settle(0.4);
    try testing.expectEqual(settings.LastActivity.d1, h.a.settings.lastActivity());
    try testing.expect(!h.t.hasText("Field guide"));
    try testing.expect(!h.t.hasText("No sessions yet"));
    try testing.expect(h.t.hasText("No recent sessions"));
    try testing.expect(h.t.containsText("Choose All to see older chats."));
    try h.t.clickText("All");
    h.t.settle(0.4);
    try testing.expectEqual(settings.LastActivity.all, h.a.settings.lastActivity());
    try testing.expect(h.t.hasText("Island itinerary"));
    try testing.expect(!h.t.hasText("No recent sessions"));
}

test "sidebar refinement: compact list keeps selection" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.set(.sidebar_compact, true);
    h.a.settings.setText("sidebarOrganization", "inOneList");
    try sidebarRefinementRows(&h, false);
    try h.t.clickText("Walking route");
    h.t.settle(0.4);
    try testing.expectEqualStrings("route", h.a.selected orelse return error.MissingSelection);
    try h.t.clickText("7d");
    h.t.settle(0.4);
    try testing.expectEqualStrings("route", h.a.selected orelse return error.MissingSelection);
    try testing.expect(h.t.hasText("Field guide"));
    try testing.expect(!h.t.hasText("Island itinerary"));
    h.a.settings.applyUiMode(.zen);
    h.t.settle(0.4);
    try testing.expect(!h.t.hasText("7d"));
    try testing.expect(!h.t.hasText("1d"));
}

test "sidebar refinement: another project's older chats cannot cause a recovery hint" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/synthetic-notes"},
        \\ {"id":"empty-project","deviceId":"synthetic-device","path":"/work/empty-notes"}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    try sidebarRefinementRows(&h, false);
    try h.t.clickText("1d");
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("No recent sessions"));
    h.a.setSpaceFilter("empty-project");
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("No sessions yet"));
    try testing.expect(!h.t.containsText("Choose All to see older chats."));
    try h.t.clickText("All");
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("No sessions yet"));
    try testing.expect(!h.t.hasText("Field guide"));
    h.a.setSpaceFilter(null);
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("Field guide"));
}

test "sidebar refinement: menu activity ranges remain visible and selectable" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.setNumber("sidebarWidth", 224);
    try sidebarRefinementRows(&h, false);
    for ([_]settings.LastActivity{ .d3, .d30 }) |range| {
        h.a.settings.setText("sidebarLastActivity", range.key());
        h.t.settle(0.4);
        const label = if (range == .d3) "3d" else "30d";
        const middle = h.t.findText(label) orelse return error.MissingActivityRange;
        const all = h.t.findText("All") orelse return error.MissingAll;
        try testing.expect(middle.x + middle.w <= all.x);
        try testing.expect(!h.t.hasText("7d"));
        try testing.expect(h.t.hasText("Field guide"));
        try testing.expectEqual(range == .d30, h.t.hasText("Island itinerary"));
        try h.t.clickText(label);
        h.t.settle(0.4);
        try testing.expectEqual(range, h.a.settings.lastActivity());
        try h.t.clickText("All");
        h.t.settle(0.4);
        try testing.expect(h.t.hasText("7d"));
        try testing.expect(!h.t.hasText(label));
        try testing.expect(h.t.hasText("Island itinerary"));
    }
}

fn sidebarButton(h: *Harness, label: []const u8, row_y: ?f32) !ui.Rect {
    var button: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, label)) continue;
        const r = h.t.ctx.nodes.items[item.node_index].rect;
        if (r.x >= sidebar.widthOf(&h.a)) continue;
        if (row_y) |y| if (@abs(r.y + r.h / 2 - y) > 2) continue;
        try testing.expect(button == null and item.role == .button and item.enabled and !item.hidden);
        try testing.expectEqual(@as(f32, 32), r.w);
        try testing.expectEqual(@as(f32, 32), r.h);
        try testing.expect(r.x + r.w <= sidebar.widthOf(&h.a));
        button = r;
    }
    return button orelse error.MissingSidebarButton;
}

test "sidebar refinement: search sits beside the project selector" {
    for ([_]@import("motion_rules.zig").UiMode{ .developer, .design }) |mode| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.settings.applyUiMode(mode);
        for ([_]f32{ 224, 300 }) |width| {
            h.a.settings.setNumber("sidebarWidth", width);
            h.t.settle(0.4);
            const filter = h.a.view.filter_anchor orelse return error.MissingProjectSelector;
            const search = h.a.view.search_anchor orelse return error.MissingSearchAnchor;
            try testing.expectEqual(try sidebarButton(&h, "Search sessions", null), search);
            const gap = search.x - filter.x - filter.w;
            try testing.expect(gap >= 0 and gap <= 10);
            try testing.expectApproxEqAbs(search.y + search.h / 2, filter.y + filter.h / 2, 1);
            h.t.click(search.x + search.w / 2, search.y + search.h / 2);
            h.t.settle(0.4);
            try testing.expect(h.a.view.search.open and h.t.hasText("Include archived sessions"));
            _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
            h.t.settle(0.4);
            try testing.expect(!h.a.view.search.open);
            try h.t.clickText("All projects");
            h.t.settle(0.4);
            try testing.expect(h.a.view.filter_menu and !h.a.view.search.open);
            menus.close(&h.a);
        }
    }
}

test "sidebar refinement: search covers all dates and restores the activity window" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try sidebarRefinementRows(&h, false);
    try h.t.clickText("1d");
    h.t.settle(0.4);
    try testing.expect(!h.t.hasText("Island itinerary"));
    const search = h.a.view.search_anchor orelse return error.MissingSearchAnchor;
    h.t.click(search.x + search.w / 2, search.y + search.h / 2);
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("Last active"));
    h.t.typeText("Island itinerary");
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("1 result"));
    try testing.expect(h.t.hasText("Searching all dates"));
    try testing.expect(!h.t.hasText("Last active") and !h.t.hasText("1d"));
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.settle(0.4);
    try testing.expect(h.a.view.search.open and h.a.view.search.query.text().len == 0);
    try testing.expectEqual(settings.LastActivity.d1, h.a.settings.lastActivity());
    try testing.expect(h.t.hasText("Last active") and h.t.hasText("1d"));
    try testing.expect(!h.t.hasText("Searching all dates"));
    try testing.expect(h.t.hasText("No recent sessions") and !h.t.hasText("Island itinerary"));
}

fn sidebarTitle(h: *Harness, prefix: []const u8) !u32 {
    for (h.t.ctx.nodes.items, 0..) |node, i| switch (node.content) {
        .text => |text| if (node.rect.x < sidebar.widthOf(&h.a) and std.mem.startsWith(u8, text.str, prefix)) return @intCast(i),
        else => {},
    };
    return error.MissingSidebarTitle;
}

test "sidebar simplicity: Zen navigation has four aligned full-width buttons" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        h.a.settings.setNumber("sidebarWidth", if (dark) 300 else 224);
        h.t.moveTo(650, 300);
        h.t.settle(0.5);
        var previous: ?ui.Rect = null;
        var label_x: ?f32 = null;
        for ([_][]const u8{ "New chat", "Search", "Pull requests", "All projects" }) |label| {
            const title = h.t.ctx.node(try sidebarTitle(&h, label)).rect;
            if (label_x) |x| try testing.expectApproxEqAbs(x, title.x, 0.5);
            label_x = title.x;
            const row = for (h.t.ctx.a11y_items.items) |item| {
                if (!std.mem.eql(u8, item.label, label)) continue;
                const n = h.t.ctx.node(item.node_index);
                if (!n.rect.contains(.{ .x = title.x + 1, .y = title.y + title.h / 2 })) continue;
                try testing.expect(item.role == .button and item.enabled and !item.hidden);
                try testing.expect(n.style.border == null);
                if (n.style.background) |bg| try testing.expect(bg.a == 0);
                break n.rect;
            } else return error.MissingZenNavigationButton;
            try testing.expectEqual(@as(f32, 32), row.h);
            try testing.expect(row.w >= sidebar.widthOf(&h.a) - 40);
            if (previous) |p| {
                try testing.expectApproxEqAbs(p.x, row.x, 0.5);
                try testing.expectApproxEqAbs(p.w, row.w, 0.5);
                try testing.expect(row.y >= p.y + p.h);
            }
            previous = row;
        }
        const filter = previous.?;
        h.t.click(filter.x + filter.w - 5, filter.y + 16);
        h.t.settle(0.3);
        try testing.expect(h.a.view.filter_menu);
    }
}

// Only inspect the visual line in the sidebar. The same title and mark can
// also appear in a tab, the chat itself or a tooltip.
const ChatLine = struct {
    title: ui.Rect,
    images: usize = 0,
    monograms: usize = 0,
    times: usize = 0,
    status_shapes: usize = 0,
    working_pixels: usize = 0,

    fn read(h: *Harness, title: []const u8, comptime mark: []const u8) !ChatLine {
        var line = ChatLine{ .title = h.t.ctx.node(try sidebarTitle(h, title)).rect };
        const cy = line.title.y + line.title.h / 2;
        for (h.t.ctx.nodes.items) |n| {
            const r = n.rect;
            if (r.x >= sidebar.widthOf(&h.a) or @abs(r.y + r.h / 2 - cy) > 5) continue;
            switch (n.content) {
                .image => |img| {
                    try testing.expect(img.source == .encoded);
                    try testing.expect(std.mem.eql(u8, img.source.encoded, @import("icons_svg").get(mark)));
                    line.images += 1;
                },
                .text => |txt| {
                    if (txt.style.mono and txt.str.len == 1) line.monograms += 1;
                    if (txt.style.tabular) line.times += 1;
                },
                else => if (n.style.background != null) {
                    if ((r.w == 6 and r.h == 6) or (r.w == 3 and r.h == 13)) line.status_shapes += 1;
                    if (r.w == 2 and r.h == 2) line.working_pixels += 1;
                },
            }
        }
        return line;
    }
};

// The same title and project may be visible elsewhere in the workspace.
// Only descendants of the actual tooltip count as preview content.
fn hoverTextNode(t: *ui.Tester, value: []const u8) !u32 {
    const tip = t.ctx.tooltip.shown orelse return error.MissingChatPreview;
    for (t.ctx.nodes.items, 0..) |n, i| {
        if (n.content != .text or std.ascii.findIgnoreCasePos(n.content.text.str, 0, value) == null) continue;
        var p = n.parent;
        while (p != std.math.maxInt(u32)) : (p = t.ctx.node(p).parent) {
            if (t.ctx.node(p).id == tip.id) return @intCast(i);
        }
    }
    return error.MissingChatPreviewText;
}

test "sidebar simplicity: delayed chat preview separates title and context and yields to row actions" {
    const contrast = @import("surface_palette.zig").contrast;
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        h.a.settings.setText("surface", "opaque");
        try sidebarRefinementRows(&h, false);
        const row = h.t.ctx.node(try sidebarTitle(&h, "Field guide")).rect;
        h.t.moveTo(row.x + 5, row.y + row.h / 2);
        h.t.advance(0.60);
        try testing.expect(h.t.tooltipRect() == null);
        h.t.advance(0.20);
        const box = h.t.tooltipRect() orelse return error.NoChatPreview;
        try testing.expect(box.x >= sidebar.widthOf(&h.a) and box.x + box.w <= h.t.size.w);
        const bg = for (h.t.ctx.nodes.items) |n| {
            if (n.id == h.t.ctx.tooltip.shown.?.id) break n.style.background orelse return error.NoChatPreviewFill;
        } else return error.NoChatPreview;
        try testing.expect(contrast(theme.colors(dark).text, bg) >= 4.5);
        const title = h.t.ctx.node(try hoverTextNode(&h.t, "Field guide"));
        try testing.expectEqualStrings("Field guide", title.content.text.str);
        for ([_][]const u8{ "Graff", "synthetic-notes", "2d" }) |value| {
            const detail = h.t.ctx.node(try hoverTextNode(&h.t, value));
            try testing.expect(detail.rect.y >= title.rect.y + title.rect.h);
            try testing.expect(detail.content.text.style.size < title.content.text.style.size);
            try testing.expect(contrast(detail.content.text.color, bg) >= 4.5);
        }
        for ([_][]const u8{ "Archive chat", "Chat options" }, [_][]const u8{ "Archive", "More actions" }) |label, hint| {
            const action = for (h.t.ctx.a11y_items.items) |item| {
                if (!std.mem.eql(u8, item.label, label)) continue;
                try testing.expect(item.enabled and !item.hidden and item.role == .button);
                break h.t.ctx.node(item.node_index).rect;
            } else return error.MissingChatHoverAction;
            try testing.expect(action.x + action.w <= box.x);
            h.t.moveTo(action.x + action.w / 2, action.y + action.h / 2);
            h.t.advance(0.8);
            try testing.expectEqualStrings(hint, h.t.tooltipText() orelse return error.MissingActionHint);
        }
        h.t.moveTo(650, 300);
        h.t.advance(0.1);
        try testing.expect(h.t.tooltipRect() == null);
    }
}

test "sidebar simplicity: a long chat preview wraps inside the narrow window clear of the title" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.t.resize(390, 684);
    const name = "Import notes from Kindle and sort the reading list by author and publication year";
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator, "[{\"id\":\"import\",\"title\":\"" ++ name ++ "\",\"spaceId\":\"synthetic-project\",\"config\":{\"harness\":\"codex\"}}]", .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(0.4);
    const row = h.t.ctx.node(try sidebarTitle(&h, "Import")).rect;
    h.t.moveTo(row.x + 5, row.y + row.h / 2);
    h.t.advance(0.8);
    const box = h.t.tooltipRect() orelse return error.NoChatPreview;
    try testing.expect(box.x >= 0 and box.y >= 0 and box.x + box.w <= h.t.size.w and box.y + box.h <= h.t.size.h);
    try testing.expect(box.y >= row.y + row.h or box.y + box.h <= row.y);
    const title = h.t.ctx.node(try hoverTextNode(&h.t, name));
    try testing.expectEqualStrings(name, title.content.text.str);
    try testing.expect(title.content.text.style.wrap and title.rect.h > 24);
    const agent = h.t.ctx.node(try hoverTextNode(&h.t, "Codex"));
    try testing.expect(agent.rect.y >= title.rect.y + title.rect.h and agent.rect.y + agent.rect.h <= box.y + box.h);
}

test "sidebar simplicity: Zen keeps one harness mark and reveals time on hover" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try sidebarRefinementRows(&h, false);
    const line = try ChatLine.read(&h, "Field guide", "graff-mark");
    try testing.expectEqual(1, line.images);
    try testing.expectEqual(0, line.monograms);
    try testing.expectEqual(0, line.times);
    h.t.moveTo(line.title.x + 5, line.title.y + line.title.h / 2);
    h.t.advance(0.8);
    _ = try hoverTextNode(&h.t, "2d");
    try testing.expectApproxEqAbs(line.title.x, h.t.ctx.node(try sidebarTitle(&h, "Field guide")).rect.x, 0.5);
}

test "sidebar simplicity: unread replies use a ring while input and failure have distinct shapes" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try sidebarRefinementRows(&h, false);
    // All three chats have unseen messages. Only the idle one is just unread.
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"guide","status":"idle"},{"chatId":"route","status":"awaitingInput"},{"chatId":"itinerary","status":"errored"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    for (h.a.sessions.items) |*session| session.updated_ms = h.a.nowMs();
    h.t.settle(0.4);
    try expectRowIcon(&h, h.t.ctx.node(try sidebarTitle(&h, "Walking route")).rect, "chat-round-line");
    try expectRowIcon(&h, h.t.ctx.node(try sidebarTitle(&h, "Island itinerary")).rect, "danger-triangle");
    const title = h.t.ctx.node(try sidebarTitle(&h, "Field guide")).rect;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (r.x < title.x + title.w or r.x + r.w > sidebar.widthOf(&h.a) or @abs(r.y + r.h / 2 - title.y - title.h / 2) >= 3) continue;
        try testing.expect(node.content != .image);
        if (r.w >= 5 and r.w <= 9 and r.h == r.w and node.style.border != null) {
            try testing.expectEqual(theme.colors(false).accent, node.style.border.?);
            try testing.expect(node.style.border_width > 0 and node.style.radius == r.w / 2 and node.style.background == null);
            break;
        }
    } else return error.MissingUnreadRing;
    h.t.moveTo(title.x + 5, title.y + title.h / 2);
    h.t.advance(0.8);
    _ = try hoverTextNode(&h.t, "Unread");
    h.t.moveTo(650, 300);
    h.a.settings.applyUiMode(.developer);
    h.a.settings.set(.sidebar_compact, false);
    h.t.settle(0.4);
    _ = try sidebarTitle(&h, "Unread");
    try testing.expect(!h.t.hasText("Done"));
}

test "sidebar simplicity: working chats keep their own harness and title position" {
    for ([_]@import("motion_rules.zig").UiMode{ .zen, .developer }) |mode| {
        var h: Harness = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.settings.applyUiMode(mode);
        h.a.settings.set(.sidebar_compact, true);
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"map","title":"Map key","spaceId":"synthetic-project","config":{"harness":"codex"}},
            \\ {"id":"trails","title":"Trail map","spaceId":"synthetic-project","config":{"harness":"graff"}}]
        , .{});
        defer chats.deinit();
        try h.a.chats.replace(chats.value);
        h.t.settle(0.4);
        const idle = try ChatLine.read(&h, "Map key", "openai-mark");
        try testing.expectEqual(1, idle.images);
        const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"chatId":"map","status":"working"}]
        , .{});
        defer sessions.deinit();
        try h.a.sessions.replace(sessions.value);
        h.a.sessions.items[0].updated_ms = h.a.nowMs();
        h.t.settle(0.4);
        const busy = try ChatLine.read(&h, "Map key", "openai-mark");
        const other = try ChatLine.read(&h, "Trail map", "graff-mark");
        try testing.expectEqual(1, busy.images);
        try testing.expectEqual(1, other.images);
        try testing.expectEqual(6, busy.working_pixels);
        try testing.expectEqual(0, other.working_pixels);
        try testing.expectApproxEqAbs(idle.title.x, busy.title.x, 0.5);
        try testing.expectApproxEqAbs(other.title.x, busy.title.x, 0.5);
    }
}

test "sidebar simplicity: compact Developer leaves idle rows clear and honors identity settings" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.a.settings.set(.sidebar_compact, true);
    h.a.settings.set(.sidebar_show_project_icon, false);
    try sidebarRefinementRows(&h, false);
    try h.t.clickText("Walking route");
    h.t.moveTo(650, 300);
    h.t.settle(0.5);
    for ([_][]const u8{ "Field guide", "Walking route" }) |title| {
        const line = try ChatLine.read(&h, title, "graff-mark");
        try testing.expectEqual(1, line.images);
        try testing.expectEqual(0, line.monograms);
        try testing.expectEqual(0, line.status_shapes);
    }
    h.a.settings.set(.sidebar_show_harness, false);
    h.a.settings.set(.sidebar_show_project_icon, true);
    h.t.settle(0.4);
    const custom = try ChatLine.read(&h, "Field guide", "graff-mark");
    try testing.expectEqual(0, custom.images);
    try testing.expectEqual(1, custom.monograms);
}

test "sidebar simplicity: Zen honors saved row options with Compact off" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    // Compact is a Developer menu choice. Zen reads the saved choice
    // without repeating the field toggles in its own menu.
    h.a.settings.applyUiMode(.developer);
    h.a.settings.set(.sidebar_compact, true);
    try sidebarRefinementRows(&h, false);
    menus.openView(&h.a);
    h.t.settle(0.3);
    try h.t.clickText("Compact");
    h.t.settle(0.3);
    try testing.expect(!h.a.settings.get(.sidebar_compact));
    menus.close(&h.a);
    h.a.settings.applyUiMode(.zen);
    h.a.settings.set(.sidebar_show_harness, false);
    h.a.settings.set(.sidebar_show_project_icon, true);
    h.a.settings.set(.sidebar_show_updated, true);
    h.t.moveTo(650, 300);
    h.t.settle(0.4);
    const project = try ChatLine.read(&h, "Field guide", "graff-mark");
    try testing.expectEqual(0, project.images);
    try testing.expectEqual(1, project.monograms);
    try testing.expectEqual(1, project.times);

    h.a.settings.set(.sidebar_show_harness, true);
    h.a.settings.set(.sidebar_show_project_icon, false);
    h.a.settings.set(.sidebar_show_updated, false);
    h.t.moveTo(650, 300);
    h.t.settle(0.4);
    const agent = try ChatLine.read(&h, "Field guide", "graff-mark");
    try testing.expectEqual(1, agent.images);
    try testing.expectEqual(0, agent.monograms);
    try testing.expectEqual(0, agent.times);
}

test "sidebar simplicity: hovering a Zen search result reveals its full context" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try sidebarRefinementRows(&h, false);
    try h.t.clickText("Search");
    h.t.settle(0.3);
    h.t.typeText("guide");
    h.t.settle(0.4);
    try testing.expect(h.t.hasText("1 result"));
    const title = h.t.ctx.node(try sidebarTitle(&h, "Field guide")).rect;
    h.t.moveTo(title.x + 5, title.y + title.h / 2);
    h.t.advance(0.8);
    for ([_][]const u8{ "Field guide", "synthetic-notes", "Graff", "2d" }) |value| {
        _ = try hoverTextNode(&h.t, value);
    }
    const box = h.t.tooltipRect() orelse return error.MissingSearchHintFrame;
    try testing.expect(box.x >= sidebar.widthOf(&h.a) or box.y >= title.y + title.h);
}

test "sidebar simplicity: clicking the harness mark opens its chat" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    try sidebarRefinementRows(&h, false);
    const title = (try ChatLine.read(&h, "Walking route", "graff-mark")).title;
    const mark = for (h.t.ctx.nodes.items) |n| {
        const r = n.rect;
        if (n.content == .image and r.x < title.x and @abs(r.y + r.h / 2 - title.y - title.h / 2) < 3) break r;
    } else return error.MissingHarnessMark;
    h.t.moveTo(mark.x + mark.w / 2, mark.y + mark.h / 2);
    h.t.advance(0.8);
    const hint = h.t.tooltipText() orelse return error.MissingHarnessName;
    try testing.expect(std.ascii.findIgnoreCasePos(hint, 0, "Graff") != null);
    h.t.click(mark.x + mark.w / 2, mark.y + mark.h / 2);
    h.t.settle(0.4);
    try testing.expectEqualStrings("route", h.a.selected orelse return error.MissingSelection);
}

test "sidebar simplicity: the scrolling chat list fades above Archived" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.settings.set(.sidebar_show_archived, true);
    h.t.resize(960, 410);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"a","title":"Alder"},{"id":"b","title":"Birch"},{"id":"c","title":"Cedar"},
        \\ {"id":"d","title":"Dogwood"},{"id":"e","title":"Elm"},{"id":"f","title":"Fir"},
        \\ {"id":"g","title":"Ginkgo"},{"id":"h","title":"Holly"},{"id":"i","title":"Ivy","archived":true}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("Archived"));
    var parent = h.t.ctx.node(try sidebarTitle(&h, "Alder")).parent;
    while (parent != 0 and !h.t.ctx.node(parent).style.scroll) parent = h.t.ctx.node(parent).parent;
    if (parent == 0) return error.MissingChatScroller;
    const list = h.t.ctx.node(parent);
    try testing.expect((h.t.ctx.scroll_max.get(list.id) orelse 0) > 0);
    try testing.expect(list.style.scroll_edge_fade > 0 and list.style.scroll_edge_fade <= 18);
}

test "sidebar refinement: compact emphasis follows the selected session" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.a.settings.set(.sidebar_compact, true);
    try sidebarRefinementRows(&h, false);
    for ([_][]const u8{ "Field guide", "Walking route" }, [_][]const u8{ "Walking route", "Field guide" }) |active, other| {
        try h.t.clickText(active);
        h.t.moveTo(650, 300);
        h.t.settle(0.5);
        const current = try sidebarTitle(&h, active);
        const inactive = try sidebarTitle(&h, other);
        try testing.expectEqual(ui.Weight.medium, h.t.ctx.node(current).content.text.style.weight);
        try testing.expectEqual(ui.Weight.regular, h.t.ctx.node(inactive).content.text.style.weight);
    }
    try testing.expectEqualStrings("route", h.a.selected orelse return error.NoSelectedSession);
    const x = h.t.ctx.node(try sidebarTitle(&h, "Walking route")).rect.x;
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"route","status":"working"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    h.a.sessions.items[0].updated_ms = h.a.nowMs();
    h.t.settle(0.4);
    try testing.expectApproxEqAbs(x, h.t.ctx.node(try sidebarTitle(&h, "Walking route")).rect.x, 0.5);
}

fn busySidebar(h: *Harness) !void {
    h.a.settings.applyUiMode(.developer);
    h.a.settings.setText("sidebarLastActivity", "all");
    h.a.settings.set(.sidebar_compact, true);
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"synthetic-project","deviceId":"synthetic-device","path":"/work/Atlas"},
        \\ {"id":"coast","deviceId":"synthetic-device","path":"/work/Coastal research and marine conservation"}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"map","deviceId":"synthetic-device","spaceId":"synthetic-project","title":"Trail maps"},
        \\ {"id":"print","deviceId":"synthetic-device","spaceId":"synthetic-project","title":"Print edition"},
        \\ {"id":"survey","deviceId":"synthetic-device","spaceId":"coast","title":"Compare the seasonal survey results across all monitoring sites"},
        \\ {"id":"tide","deviceId":"synthetic-device","spaceId":"coast","title":"Tide tables"},
        \\ {"id":"photos","deviceId":"synthetic-device","spaceId":"coast","title":"Sort photos"},
        \\ {"id":"bird","deviceId":"synthetic-device","spaceId":"coast","title":"Species list"},
        \\ {"id":"draft","deviceId":"synthetic-device","spaceId":"coast","title":"First draft","archived":true}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    const sessions = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"survey","status":"working"},{"chatId":"photos","status":"awaitingInput"},{"chatId":"bird","status":"errored"}]
    , .{});
    defer sessions.deinit();
    try h.a.sessions.replace(sessions.value);
    const now = h.a.nowMs();
    for (h.a.sessions.items) |*session| session.updated_ms = now;
    for (h.a.chats.items, 1..) |*chat, i| chat.last_message_ms = now - @as(i64, @intCast(i)) * 600_000;
    h.a.settings.setPins(&.{"map"});
    h.a.settings.set(.sidebar_show_archived, true);
    h.a.view.archived_open = true;
    h.t.settle(0.5);
}

test "sidebar refinement: project action reserves space and starts in its project" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try busySidebar(&h);
    const idle = h.t.ctx.node(try sidebarTitle(&h, "Coast")).rect;
    h.t.moveTo(idle.x + 4, idle.y + idle.h / 2);
    h.t.settle(0.3);
    const label = h.t.ctx.node(try sidebarTitle(&h, "Coast")).rect;
    try testing.expectEqual(idle, label);
    const cy = label.y + label.h / 2;
    var folder = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .image => |img| if (img.source == .encoded and std.mem.eql(u8, img.source.encoded, @import("icons_svg").get("folder")) and
            node.rect.x + node.rect.w <= label.x and @abs(node.rect.y + node.rect.h / 2 - cy) < 3)
        {
            folder = true;
        },
        else => {},
    };
    try testing.expect(folder);
    const button = try sidebarButton(&h, "New session in this project", cy);
    try testing.expect(label.x + label.w <= button.x);
    const before = h.a.tabs.items.items.len;
    h.t.click(button.x + button.w / 2, button.y + button.h / 2);
    h.t.settle(0.5);
    try testing.expectEqual(before + 1, h.a.tabs.items.items.len);
    try testing.expectEqualStrings("coast", h.a.space orelse return error.WrongProject);
    try testing.expect(!h.a.new_no_project and h.a.selected == null);
    try testing.expect(h.a.view.groupOpen("project:coast", true));
    try testing.expect(h.t.hasText("Tide tables"));
}

test "sidebar refinement: footer history accepts an edge click and Escape preserves the draft" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.setNumber("sidebarWidth", 224);
    h.a.composer.set("Field notes in progress");
    h.t.settle(0.4);
    const account = try sidebarButton(&h, "Account menu", null);
    const theme_button = try sidebarButton(&h, "Switch theme", null);
    const history = try sidebarButton(&h, "Chat history", null);
    try testing.expect(account.x + account.w <= theme_button.x);
    try testing.expect(theme_button.x + theme_button.w <= history.x);
    // The last two points of the 32pt hit target lie outside its 26pt icon.
    h.t.click(history.x + history.w - 2, history.y + history.h / 2);
    h.t.settle(0.4);
    try testing.expect(h.a.view.palette.open and h.a.view.palette.navigation == .chat_history);
    try testing.expect(h.t.hasText("Chat history") and !h.a.view.account_menu);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.escape });
    h.t.settle(0.4);
    try testing.expect(!h.a.view.palette.open);
    try testing.expectEqualStrings("Field notes in progress", h.a.composer.text());
}

test "sidebar refinement: synthetic screenshots" {
    if (std.c.getenv("NANO_SNAP_DIR") == null) return;
    inline for (.{ false, true }) |dark| {
        inline for (.{ false, true }) |full| {
            const suffix = (if (dark) "-dark" else "-light") ++ (if (full) "-full" else "-window");
            var h: Harness = undefined;
            try h.init(dark);
            defer h.deinit();
            h.a.settings.setText("surface", "opaque");
            if (full) h.a.setFullScreen(true);
            h.a.view.sidebar_open = true;
            h.t.resize(if (full) 1440 else 960, if (full) 960 else 780);
            try sidebarRefinementRows(&h, true);
            try testing.expect(h.t.hasText("All projects"));
            h.snap("empty" ++ suffix);
            try sidebarRefinementRows(&h, false);
            try testing.expect(h.t.hasText("Island itinerary"));
            h.snap("sessions" ++ suffix);
            h.a.settings.setText("sidebarLastActivity", "1d");
            h.t.settle(0.5);
            try testing.expect(!h.t.hasText("Field guide"));
            h.snap("filtered" ++ suffix);
            try busySidebar(&h);
            h.snap("busy" ++ suffix);
            const group = h.t.ctx.node(try sidebarTitle(&h, "Coast")).rect;
            h.t.moveTo(group.x + 4, group.y + group.h / 2);
            h.t.settle(0.2);
            h.snap("hover-project" ++ suffix);
        }
    }
}

test "sidebar refinement: a search result shows the matched word beyond the title prefix" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"import","spaceId":"synthetic-project","deviceId":"synthetic-device","title":"Import notes from the 📚 archive into the Reading list","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    h.t.settle(0.4);
    const search = h.a.view.search_anchor orelse return error.MissingSearchAnchor;
    h.t.click(search.x + search.w / 2, search.y + search.h / 2);
    h.t.typeText("reading");
    for ([_]bool{ true, false }) |compact| {
        h.a.settings.set(.sidebar_compact, compact);
        h.t.settle(0.4);
        try testing.expect(h.t.hasText("1 result"));
        try testing.expect(h.t.containsText("Reading list"));
    }
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter });
    h.t.settle(0.4);
    try testing.expectEqualStrings("import", h.a.selected orelse return error.NoSelectedSession);
}
