//! First-run setup, the new chat and New project, driven as a person would
//! under nanoui's Tester. Made-up projects, computers and models only;
//! replies come from a scene.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const Workspace = @import("tests_ui_tab_strip.zig").Harness;
const setup = @import("view_setup.zig");
const flow = @import("app_project_setup.zig");
const S = ui.Shortcut;

const testing = std.testing;

/// Setup with nothing behind it: no project, computer or chat.
const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.new_harness = try testing.allocator.dupe(u8, "codex");
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"graff","name":"graff","installed":true,"enabled":true,"reasoningLevels":["low","medium","high"]},
            \\ {"id":"claude-code","name":"Claude Code","installed":true,"enabled":false},
            \\ {"id":"codex","name":"Codex","installed":true,"enabled":false}]
        , .{});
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

    /// Tab until the control named `name` has the keyboard.
    fn tabTo(h: *Harness, name: []const u8) !ui.A11yItem {
        for (0..30) |_| {
            h.t.key(.tab);
            h.t.settle(0.3);
            for (h.t.ctx.a11y_items.items) |item| {
                if (h.t.ctx.focus != 0 and item.id == h.t.ctx.focus and std.mem.eql(u8, item.label, name)) return item;
            }
        }
        std.debug.print("Tab never reached {s}\n", .{name});
        return error.NotReachable;
    }
};

fn connect(a: *App, replies: []const u8) !void {
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
    a.engine.state = .connected;
}

fn pump(h: anytype) void {
    while (h.a.engine.pump()) {}
    h.t.settle(0.5);
}

/// `text` in the row under the message box.
fn inFooter(h: *Workspace, text: []const u8) ?ui.Rect {
    const box = h.a.view.composer_anchor orelse return null;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, text) and node.rect.y > box.y + box.h and node.rect.x >= box.x) return node.rect,
        else => {},
    };
    return null;
}

fn clickFooter(h: *Workspace, text: []const u8) !void {
    const r = inFooter(h, text) orelse {
        std.debug.print("not under the message box: {s}\n", .{text});
        return error.TextNotFound;
    };
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
}

test "ux start: a chat without a project says Home folder under the message box and in the chooser" {
    var h: Workspace = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.newTab();
    h.a.new_no_project = true;
    h.t.settle(1);
    try testing.expect(h.a.newChatSpace() == null);
    try testing.expect(inFooter(&h, "Home folder") != null);
    try testing.expect(!h.t.hasText("No project"));
    @import("app_open_chooser.zig").open(&h.a, .new_tab);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Home folder"));
    try testing.expect(!h.t.hasText("Don't work in a project"));
}

test "ux start: setup offers its prompts only with a project to run them in" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, setup.questions);
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Tour this project") and !h.t.hasText("Fix a small bug"));
    try testing.expect(h.t.containsText("home folder"));
    try testing.expect(!h.t.containsText("No project"));
    // The arrows pick neither.
    for ([_]u21{ S.right, S.left, S.left }) |key| {
        h.press(.{ .key = key });
        try testing.expectEqual(@as(?usize, null), h.a.view.setup.?.starter);
    }

    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"sample","deviceId":"local","path":"/work/Sketchbook"}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Tour this project") and h.t.hasText("Fix a small bug"));
}

test "ux start: setup asks to sign in when there are no models to choose" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try connect(&h.a,
        \\{"GetAutonomy":{"autonomy":"workspace"},"ListModels":{"$err":"Synthetic sign-in needed"},"CodegraffAuthStatus":{"signedIn":false}}
    );
    setup.open(&h.a, 1);
    h.t.settle(0.5);
    pump(&h);
    try testing.expect(h.t.hasText("Sign in to choose a model"));
    try testing.expect(!h.t.hasText("Loading Graff's models…"));
}

test "ux start: signing in during setup loads the models" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try connect(&h.a,
        \\{"GetAutonomy":{"autonomy":"workspace"},
        \\ "ListModels":{"$seq":[{"$err":"Synthetic sign-in needed"},[{"id":"synthetic/oak","label":"Oak"}]]},
        \\ "CodegraffAuthStatus":{"$seq":[{"signedIn":false,"pending":true},{"signedIn":true,"pending":false}]}}
    );
    setup.open(&h.a, 1);
    h.t.settle(0.3);
    pump(&h);
    try testing.expect(h.a.account.codegraff.pending);
    try testing.expect(!h.t.hasText("Oak"));
    h.t.advance(2);
    pump(&h);
    pump(&h);
    try testing.expect(h.a.account.codegraff.signed_in);
    try testing.expect(h.t.hasText("Oak"));
}

test "ux start: Skip setup keeps the model already confirmed and leaves later questions alone" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try connect(&h.a,
        \\{"GetAutonomy":{"autonomy":"workspace"},"SetAutonomy":{"autonomy":"workspace"},
        \\ "ListModels":[{"id":"synthetic/oak","label":"Oak"}],"CodegraffAuthStatus":{"signedIn":true}}
    );
    setup.open(&h.a, 0);
    h.t.settle(0.5);
    pump(&h);
    h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("Oak"));
    h.press(.{ .key = S.enter });
    try testing.expectEqual(@as(usize, 2), h.a.view.setup.?.step);
    try h.t.clickText("Skip setup");
    h.t.settle(1);
    try testing.expect(h.a.view.setup == null);
    try testing.expectEqualStrings("graff", h.a.new_harness);
    try testing.expectEqualStrings("synthetic/oak", h.a.new_model orelse return error.ModelDropped);
    try testing.expect(h.a.settings.get(.notifications_enabled));
}

test "ux start: Skip setup keeps the notification answer once Next confirmed it" {
    // Without the voice step the next one is the last, which has no Skip.
    if (setup.questions <= 4) return error.SkipZigTest;
    for ([_]bool{ false, true }) |confirmed| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        setup.open(&h.a, 3);
        h.t.settle(1);
        try h.t.clickText("No, I'll check in");
        h.t.settle(1);
        if (confirmed) h.press(.{ .key = S.enter });
        try h.t.clickText("Skip setup");
        h.t.settle(1);
        try testing.expect(h.a.view.setup == null);
        try testing.expectEqual(!confirmed, h.a.settings.get(.notifications_enabled));
    }
}

test "ux start: switching a new chat to Chat and back keeps its agent, its model and the default" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const relative = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}", .{tmp.sub_path});
    defer testing.allocator.free(relative);
    const base = try std.Io.Dir.cwd().realPathFileAlloc(testing.io, relative, testing.allocator);
    defer testing.allocator.free(base);
    const defaults_path = try std.fs.path.join(testing.allocator, &.{ base, "composer-defaults.json" });
    defer testing.allocator.free(defaults_path);

    var h: Workspace = undefined;
    try h.init(true);
    defer h.deinit();
    if (h.a.settings.path) |old| h.a.gpa.free(old);
    h.a.settings.path = try std.fs.path.join(h.a.gpa, &.{ base, "ui-settings.json" });
    h.a.newTab();
    h.a.setHarness("codex");
    h.a.setModel("synthetic/oak");
    h.t.settle(1);
    try clickFooter(&h, "Code");
    try testing.expect(h.a.new_chat_mode);
    try testing.expectEqualStrings("graff", h.a.new_harness);
    try clickFooter(&h, "Chat");
    try testing.expect(!h.a.new_chat_mode);
    try testing.expectEqualStrings("codex", h.a.new_harness);
    try testing.expectEqualStrings("synthetic/oak", h.a.new_model orelse return error.ModelDropped);

    const body = try std.Io.Dir.cwd().readFileAlloc(testing.io, defaults_path, testing.allocator, .limited(1 << 20));
    defer testing.allocator.free(body);
    const saved = try std.json.parseFromSlice(std.json.Value, testing.allocator, body, .{});
    defer saved.deinit();
    try testing.expectEqualStrings("codex", saved.value.object.get("harness").?.string);
}

const folders =
    \\{"ListDrives":{"drives":[]},"ListFolders":{"$seq":[
    \\ {"path":"/synthetic/home","entries":[]},
    \\ {"path":"/synthetic/oak","entries":[]},
    \\ {"path":"/synthetic/harbor","entries":[]}]}}
;

test "ux start: choosing a folder names a new project after it" {
    var h: Workspace = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h.a, folders);
    h.a.addFolder();
    h.t.settle(1);
    try h.t.clickText("Add folder…");
    pump(&h);
    pump(&h);
    try h.t.clickText("Use this folder");
    h.t.settle(1);
    const p = &h.a.view.project_setup;
    try testing.expectEqualStrings("oak", p.name.text());
    try testing.expect(flow.canSubmit(&h.a));
    // Another folder renames it: nobody typed "oak".
    try h.t.clickText("Change…");
    pump(&h);
    pump(&h);
    try testing.expectEqualStrings("/synthetic/harbor", flow.ready(p).?.path);
    try h.t.clickText("Use this folder");
    h.t.settle(1);
    try testing.expectEqualStrings("harbor", p.name.text());
}

test "ux start: choosing a folder keeps a typed project name" {
    var h: Workspace = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h.a, folders);
    h.a.addFolder();
    h.t.settle(1);
    h.t.typeText("Field guide");
    try h.t.clickText("Add folder…");
    pump(&h);
    pump(&h);
    try h.t.clickText("Use this folder");
    h.t.settle(1);
    try testing.expectEqualStrings("Field guide", h.a.view.project_setup.name.text());
}

test "ux start: in Zen a new chat names its computer only when there are two" {
    for ([_]bool{ false, true }) |full_screen| {
        var h: Workspace = undefined;
        try h.init(true);
        defer h.deinit();
        h.a.settings.applyUiMode(.zen);
        h.a.view.full_screen = full_screen;
        h.a.newTab();
        h.t.settle(1);
        const name = @import("view_tab_strip.zig").deviceLabel(&h.a, h.a.draftDevice());
        try testing.expect(inFooter(&h, name) != null);
        const one = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[{"id":"local","name":"Studio"}]
        , .{});
        defer one.deinit();
        try h.a.devices.replace(one.value);
        h.t.settle(1);
        try testing.expect(inFooter(&h, @import("view_tab_strip.zig").deviceLabel(&h.a, h.a.draftDevice())) == null);
        try testing.expect(inFooter(&h, "Code") != null);
    }
}

test "ux start: setup says where signing in is, not a menu it isn't in" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.settle(1);
    try testing.expect(!h.t.containsText("account menu"));
    h.a.view.setup.?.step = setup.questions;
    h.t.settle(1);
    try testing.expect(!h.t.containsText("account menu"));
    try testing.expect(h.t.containsText("Settings › Provider accounts"));
}

test "ux start: Tab reaches setup's buttons and answers, and Return or Space presses them" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 3);
    h.t.settle(1);
    // Next shows that it has the keyboard.
    const forward = try h.tabTo("Next");
    try testing.expect(h.t.ctx.node(forward.node_index).style.border != null);
    _ = try h.tabTo("No, I'll check in");
    h.press(.{ .key = ' ' });
    try testing.expect(!h.a.view.setup.?.notify);
    try testing.expectEqual(@as(usize, 3), h.a.view.setup.?.step);
    _ = try h.tabTo("Back");
    h.press(.{ .key = S.enter });
    try testing.expectEqual(@as(usize, 2), h.a.view.setup.?.step);
    _ = try h.tabTo("Skip setup");
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.setup == null);
}

test "ux start: Tab reaches setup's agents and models" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try connect(&h.a,
        \\{"GetAutonomy":{"autonomy":"workspace"},"SetHarnessEnabled":{},"CodegraffAuthStatus":{"signedIn":false},
        \\ "ListModels":[{"id":"synthetic/oak","label":"Oak"},{"id":"synthetic/elm","label":"Elm"}]}
    );
    setup.open(&h.a, 0);
    h.t.settle(0.5);
    pump(&h);
    _ = try h.tabTo("Sign in with Codegraff");
    _ = try h.tabTo("Claude Code");
    const was = h.a.view.setup.?.extras_on[0];
    h.press(.{ .key = ' ' });
    try testing.expectEqual(!was, h.a.view.setup.?.extras_on[0]);
    h.a.view.setup.?.step = 1;
    h.t.settle(1);
    _ = try h.tabTo("Elm");
    h.press(.{ .key = S.enter });
    try testing.expectEqual(@as(usize, 1), h.a.view.setup.?.model);
    try testing.expectEqual(@as(usize, 1), h.a.view.setup.?.step);
}

test "ux start: Return still goes on after a click, and when setup opens over a focused message box" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.focus_composer = true;
    h.t.settle(1);
    setup.open(&h.a, 0);
    h.t.settle(1);
    h.press(.{ .key = S.enter });
    try testing.expectEqual(@as(usize, 1), h.a.view.setup.?.step);
    try h.t.clickText("Back");
    h.t.settle(1);
    try h.t.clickText("Next");
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), h.a.view.setup.?.step);
    h.press(.{ .key = S.enter });
    try testing.expectEqual(@as(usize, 2), h.a.view.setup.?.step);
    try testing.expectEqualStrings("", h.a.composer.text());
}
