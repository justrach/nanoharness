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

/// A project on this computer, so setup offers "Tour this project".
fn addProject(h: *Harness) !void {
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"sample","deviceId":"local","path":"/work/Sketchbook"}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
}

fn journeyText(t: *ui.Tester, fragment: []const u8) bool {
    for (t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.ascii.findIgnoreCasePos(tx.str, 0, fragment) != null) return true,
        else => {},
    };
    return false;
}

fn journeyButton(t: *ui.Tester, label: []const u8) ?ui.A11yItem {
    for (t.ctx.a11y_items.items) |item| {
        if (item.role == .button and !item.hidden and std.mem.eql(u8, label, item.label)) return item;
    }
    return null;
}

fn journeyCalls(a: *const App, method: []const u8) usize {
    var count: usize = 0;
    for (a.engine.sent.items) |frame| {
        if (std.mem.indexOf(u8, frame, method) != null) count += 1;
    }
    return count;
}

test "journey: synced workspace still needs its own explicit Codegraff sign-in" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.account.scope = .synced;
    h.a.account.user = .{ .name = try testing.allocator.dupe(u8, "Synthetic Reader") };
    // No URL in the mock sign-in reply. The test can never launch a browser.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GetAutonomy":{"autonomy":"workspace"},"ListModels":{"models":[]},"CodegraffAuthStatus":{"signedIn":false},"CodegraffSignIn":{}}
    , .{});
    h.a.engine.state = .connected;
    setup.open(&h.a, 0);
    h.t.settle(1);
    const label = "Sign in with Codegraff";
    try testing.expect(!journeyText(&h.t, "already connected"));
    try testing.expect(!journeyText(&h.t, "connected with Codegraff"));
    try testing.expect(!journeyText(&h.t, "ready locally"));
    try testing.expect(h.t.hasText(label));
    const button = journeyButton(&h.t, label) orelse return error.MissingSignInButton;
    try testing.expect(button.enabled);
    try testing.expectEqual(0, journeyCalls(&h.a, "CodegraffSignIn"));
    try h.t.clickText(label);
    h.t.settle(0.3);
    try testing.expectEqual(1, journeyCalls(&h.a, "CodegraffSignIn"));
    try testing.expect(h.a.view.setup.?.step == 0);
}

test "journey: a sign-in reply without a browser link leaves a visible retry in setup" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GetAutonomy":{"autonomy":"workspace"},"ListModels":{"models":[]},"CodegraffAuthStatus":{"signedIn":false},"CodegraffSignIn":{}}
    , .{});
    h.a.engine.state = .connected;
    setup.open(&h.a, 0);
    h.t.settle(1);
    const label = "Sign in with Codegraff";
    try testing.expect(!journeyText(&h.t, "try again"));
    for (1..3) |attempt| {
        try h.t.clickText(label);
        h.t.settle(0.5);
        try testing.expectEqual(attempt, journeyCalls(&h.a, "CodegraffSignIn"));
        try testing.expect(h.a.view.setup != null and h.a.view.setup.?.step == 0);
        try testing.expect(journeyText(&h.t, "try again"));
        try testing.expect(!h.a.account.codegraff.pending and !h.a.account.codegraff.signed_in);
        try testing.expect(h.a.account.poll_at == null);
        const retry = journeyButton(&h.t, label) orelse return error.MissingRetryAction;
        try testing.expect(retry.enabled);
    }
}

test "journey: replaying setup protects an existing draft from starter clicks and arrow keys" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try addProject(&h);
    const draft = "Keep this draft through setup.";
    h.a.composer.set(draft);
    setup.open(&h.a, setup.questions);
    h.t.settle(1);
    const label = "Tour this project";
    try testing.expect(h.t.hasText(label));
    const starter = journeyButton(&h.t, label) orelse return error.MissingSetupStarter;
    try testing.expect(!starter.enabled);
    try h.t.clickText(label);
    h.t.settle(0.3);
    try testing.expect(h.a.view.setup.?.starter == null);
    h.press(.{ .key = S.right });
    try testing.expect(h.a.view.setup.?.starter == null);
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.setup == null);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try testing.expectEqual(0, journeyCalls(&h.a, "CreateChat"));
}

test "journey: local setup refreshes the agent login once after a cold engine connection" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.account.scope = .local;
    h.a.engine.state = .disconnected;
    setup.open(&h.a, 0);
    h.t.settle(0.3);
    try testing.expect(journeyButton(&h.t, "Sign in with Codegraff") == null);
    try testing.expectEqual(0, journeyCalls(&h.a, "CodegraffAuthStatus"));
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GetAutonomy":{"autonomy":"workspace"},"ListModels":{"models":[]},"CodegraffAuthStatus":{"signedIn":true}}
    , .{});
    h.a.engine.state = .connected;
    h.t.settle(1);
    while (h.a.engine.pump()) {}
    h.t.settle(1);
    try testing.expectEqual(1, journeyCalls(&h.a, "CodegraffAuthStatus"));
    try testing.expect(h.a.account.user == null and h.a.account.codegraff.signed_in);
    try testing.expect(journeyText(&h.t, "Signed in") and journeyText(&h.t, "Codegraff"));
    try testing.expect(!journeyText(&h.t, "Sign in with Codegraff"));
    try testing.expectEqual(0, journeyCalls(&h.a, "CodegraffSignIn"));
}

test "journey: pending browser approval is neither a login nor a new sign-in" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.account.codegraff.pending = true;
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GetAutonomy":{"autonomy":"workspace"},"ListModels":{"models":[]},"CodegraffAuthStatus":{"pending":true}}
    , .{});
    h.a.engine.state = .connected;
    setup.open(&h.a, 0);
    h.t.settle(1);
    try testing.expect(journeyText(&h.t, "browser"));
    try testing.expect(!journeyText(&h.t, "already connected") and !journeyText(&h.t, "signed in"));
    try testing.expect(journeyButton(&h.t, "Sign in with Codegraff") == null);
    try testing.expectEqual(0, journeyCalls(&h.a, "CodegraffSignIn"));
}

test "journey: opening setup during an existing browser sign-in observes completion without a second request" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // The engine already has a browser sign-in in flight. This window did
    // not start it, so there is no local polling timer yet.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"GetAutonomy":{"autonomy":"workspace"},"ListModels":{"models":[]},
        \\ "CodegraffAuthStatus":{"$seq":[{"signedIn":false,"pending":true},{"signedIn":true,"pending":false}]}}
    , .{});
    h.a.engine.state = .connected;
    setup.open(&h.a, 0);
    h.t.settle(0.3);
    while (h.a.engine.pump()) {}
    h.t.settle(0.3);
    try testing.expect(journeyText(&h.t, "browser"));
    try testing.expect(h.a.account.codegraff.pending and !h.a.account.codegraff.signed_in);
    try testing.expectEqual(1, journeyCalls(&h.a, "CodegraffAuthStatus"));
    h.t.advance(2);
    while (h.a.engine.pump()) {}
    h.t.settle(0.3);
    try testing.expect(h.a.account.codegraff.signed_in and !h.a.account.codegraff.pending);
    try testing.expect(journeyText(&h.t, "Signed in") and !journeyText(&h.t, "browser"));
    try testing.expect(h.a.account.poll_at == null);
    h.t.advance(2);
    try testing.expectEqual(2, journeyCalls(&h.a, "CodegraffAuthStatus"));
    try testing.expectEqual(0, journeyCalls(&h.a, "CodegraffSignIn"));
}

test "journey: projectless setup says where the chat runs and where to sign in, and offers no prompt" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, setup.questions);
    h.t.settle(1);
    try testing.expect(!journeyText(&h.t, "Graff is live"));
    try testing.expect(h.t.hasText("Your first session"));
    try testing.expect(journeyText(&h.t, "home folder"));
    try testing.expect(journeyText(&h.t, "Settings › Provider accounts") and journeyText(&h.t, "Sign in with Codegraff"));
    try testing.expect(!h.t.hasText("Tour this project") and !h.t.hasText("Fix a small bug"));
    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.setup == null);
    try testing.expectEqualStrings("", h.a.composer.text());
    try testing.expect(h.a.selected == null and h.a.newChatSpace() == null);
    try testing.expectEqual(0, journeyCalls(&h.a, "CreateChat"));
}

fn journeyArt(t: *ui.Tester) ?ui.Rect {
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .image => |im| {
            if (im.source != .encoded or !std.mem.startsWith(u8, im.source.encoded, "\x89PNG\r\n\x1a\n")) continue;
            if (n.rect.w >= 100 and n.rect.h >= 40 and im.tint == null) return n.rect;
        },
        else => {},
    };
    return null;
}

test "journey: welcome illustration stays clear of setup actions and the new chat composer" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.settle(1);
    const art = journeyArt(&h.t) orelse return error.MissingWelcomeArt;
    const next = h.t.findText("Next") orelse return error.NoNextAction;
    try testing.expect(art.x >= 0 and art.x + art.w <= setup.layoutMetrics(1200).left_w);
    try testing.expect(art.y >= 0 and art.y + art.h <= next.y);
    setup.finish(&h.a, false);
    h.t.settle(1);
    const draft_art = journeyArt(&h.t) orelse return error.MissingDraftArt;
    const heading = h.t.findText("What should Graff do?") orelse return error.NoDraftHeading;
    const starter = h.t.findText("Build something new") orelse return error.NoDraftStarter;
    const composer = h.a.view.composer_anchor orelse return error.NoDraftComposer;
    try testing.expect(draft_art.y >= 0 and draft_art.y + draft_art.h <= heading.y);
    try testing.expect(heading.y + heading.h <= starter.y and starter.y + starter.h <= composer.y);
    h.t.resize(607, 440);
    h.t.settle(1);
    try testing.expect(journeyArt(&h.t) == null);
    try testing.expect(h.t.hasText("Build something new") and h.a.view.composer_anchor != null);
}

test "new chat centers each painted greeting line over the composer" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    setup.finish(&h.a, false);
    h.a.view.full_screen = true;
    h.t.resize(1600, 900);
    h.t.settle(1);
    try expectGreetingCentered(&h, "What should Graff do?", false);

    h.a.view.full_screen = false;
    h.a.account.user = .{ .name = try testing.allocator.dupe(u8, "Alexandria Example") };
    h.t.resize(460, 720);
    h.t.settle(1);
    try expectGreetingCentered(&h, "Hi Alexandria. What should Graff do?", true);
}

fn expectGreetingCentered(h: *Harness, greeting: []const u8, wrapped: bool) !void {
    const composer = h.a.view.composer_anchor orelse return error.NoDraftComposer;
    const center = composer.x + composer.w / 2;
    if (!wrapped) {
        const art = journeyArt(&h.t) orelse return error.MissingDraftArt;
        try testing.expectApproxEqAbs(center, art.x + art.w / 2, 1);
    }
    const heading = for (h.t.ctx.nodes.items) |node| {
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, greeting)) break node;
    } else return error.NoDraftHeading;
    const lines = heading.content.text.lines.len;
    try testing.expect(lines > 0 and (lines > 1) == wrapped);
    // The wrapping text box fills the column even when its glyphs hug the left edge.
    var line = heading.rect;
    line.h /= @floatFromInt(lines);
    for (0..lines) |_| {
        var left: f32 = std.math.inf(f32);
        var right: f32 = 0;
        for (h.t.instances.items) |inst| {
            if (inst.kind != 1) continue; // gpu.Kind.text
            const x, const y, const w, const height = inst.rect;
            if (!line.contains(.{ .x = x + w / 2, .y = y + height / 2 })) continue;
            left = @min(left, x);
            right = @max(right, x + w);
        }
        try testing.expect(left < right);
        try testing.expectApproxEqAbs(center, (left + right) / 2, 3);
        line.y += line.h;
    }
}

const IllustrationId = struct { png_hash: u64, cache_key: u64 };

fn illustrationAbove(t: *ui.Tester, heading: []const u8, action: []const u8) !IllustrationId {
    const title = t.findText(heading) orelse return error.MissingIllustratedHeading;
    const button = t.findText(action) orelse return error.MissingIllustratedAction;
    var result: ?IllustrationId = null;
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .image => |im| {
            if (im.source != .encoded or !std.mem.startsWith(u8, im.source.encoded, "\x89PNG\r\n\x1a\n")) continue;
            if (n.rect.w < 100 or n.rect.h < 40 or im.tint != null) continue;
            try testing.expect(result == null and im.opacity > 0);
            try testing.expect(n.rect.x >= 0 and n.rect.x + n.rect.w <= t.size.w);
            try testing.expect(n.rect.y >= 0 and n.rect.y + n.rect.h <= title.y);
            try testing.expect(title.y + title.h <= button.y and button.y + button.h <= t.size.h);
            // Both matter. Distinct bytes under one atlas key can paint a previous step.
            result = .{ .png_hash = std.hash.Wyhash.hash(0, im.source.encoded), .cache_key = im.key };
        },
        else => {},
    };
    return result orelse error.MissingStepIllustration;
}

const headings: [setup.questions + 1][]const u8 = [_][]const u8{
    "Start with Graff",
    "How hard should it think?",
    "How much can it do without asking?",
    "Ping you when it needs you?",
} ++ (if (@import("dictation_local.zig").supported) [_][]const u8{"Voice dictation on your Mac"} else [_][]const u8{}) ++ [_][]const u8{"Your first session"};

test "journey: each setup step and new chat have distinct illustrations stable across Back and resize" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.settle(1);
    var art: [headings.len]IllustrationId = undefined;
    for (headings, 0..) |heading, step| {
        const action = if (step == setup.questions) "Start a session" else "Next";
        art[step] = try illustrationAbove(&h.t, heading, action);
        for (art[0..step]) |earlier| {
            try testing.expect(earlier.png_hash != art[step].png_hash);
            try testing.expect(earlier.cache_key != art[step].cache_key);
        }
        if (step > 0) {
            try h.t.clickText("Back");
            h.t.settle(0.4);
            try testing.expectEqual(art[step - 1], try illustrationAbove(&h.t, headings[step - 1], "Next"));
            h.press(.{ .key = S.enter });
        }
        h.t.resize(960, 720);
        h.t.settle(0.4);
        try testing.expectEqual(art[step], try illustrationAbove(&h.t, heading, action));
        h.t.resize(1200, 780);
        h.t.settle(0.4);
        h.press(.{ .key = S.enter });
    }
    const chat = try illustrationAbove(&h.t, "What should Graff do?", "Build something new");
    for (art) |step| {
        try testing.expect(step.png_hash != chat.png_hash);
        try testing.expect(step.cache_key != chat.cache_key);
    }
    h.t.resize(607, 440);
    h.t.settle(0.4);
    try testing.expect(journeyArt(&h.t) == null);
    h.t.resize(1200, 780);
    h.t.settle(0.4);
    try testing.expectEqual(chat, try illustrationAbove(&h.t, "What should Graff do?", "Build something new"));
}

fn activeArt(t: *ui.Tester) !bool {
    for (t.ctx.nodes.items, 0..) |n, i| {
        if (n.content != .canvas or n.content.canvas.shapes.items.len == 0 or i == 0) continue;
        const previous = t.ctx.nodes.items[i - 1];
        if (previous.content != .image or previous.rect.w < 100) continue;
        try testing.expectEqual(previous.rect, n.rect);
        return true;
    }
    return false;
}

test "art motion overlays setup without shifting actions and respects reduced motion" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.frame();
    h.t.advance(0.42);
    try testing.expect(try activeArt(&h.t));
    const action = h.t.findText("Next") orelse return error.NoNext;
    h.t.advance(1.1);
    try testing.expect(!try activeArt(&h.t));
    try testing.expectEqual(action, h.t.findText("Next").?);
    try h.t.clickText("Next");
    h.t.advance(0.36);
    try testing.expect(try activeArt(&h.t));
    h.t.ctx.reduce_motion = true;
    h.t.frame();
    try testing.expect(!try activeArt(&h.t));
    try h.t.clickText("Back");
    h.t.advance(0.36);
    try testing.expect(!try activeArt(&h.t));
    _ = try illustrationAbove(&h.t, headings[0], "Next");
}

test "art motion skips a reduced appearance until the plane returns" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.frame();
    h.t.ctx.reduced_motion = true;
    setup.finish(&h.a, false);
    h.t.advance(0.3);
    _ = try illustrationAbove(&h.t, "What should Graff do?", "Build something new");
    try testing.expect(!try activeArt(&h.t));
    h.t.ctx.reduced_motion = false;
    h.t.advance(0.2);
    try testing.expect(!try activeArt(&h.t));

    h.t.resize(607, 440);
    try testing.expect(journeyArt(&h.t) == null);
    h.t.resize(1200, 780);
    h.t.advance(0.3);
    try testing.expect(try activeArt(&h.t));
    // The plane's dotted trail starts in the lower left. Setup glints stay above it.
    const key = @TypeOf(h.t.ctx.text.images).key("welcome-plane");
    for (h.t.ctx.nodes.items, 0..) |n, i| {
        if (n.content != .canvas or i == 0) continue;
        const previous = h.t.ctx.nodes.items[i - 1];
        if (previous.content != .image or previous.content.image.key != key) continue;
        for (n.content.canvas.shapes.items) |shape| {
            if (shape.rect[0] < n.rect.w / 2 and shape.rect[1] > n.rect.h / 2) return;
        }
    }
    return error.MissingFlightTrail;
}

test "art motion flight keeps the new chat composer stationary" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    h.t.frame();
    setup.finish(&h.a, false);
    h.t.frame();
    h.t.advance(0.45);
    try testing.expect(try activeArt(&h.t));
    const composer = h.a.view.composer_anchor orelse return error.NoDraftComposer;
    h.t.advance(1.0);
    try testing.expect(!try activeArt(&h.t));
    try testing.expectEqual(composer, h.a.view.composer_anchor.?);
}

test "journey: narrow setup pairs each progress label with its own thumbnail when height permits" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 0);
    for (headings, 0..) |heading, step| {
        var buf: [32]u8 = undefined;
        const progress = if (step == setup.questions) "Review your choices" else try std.fmt.bufPrint(&buf, "{d} of {d}", .{ step + 1, setup.questions });
        h.t.resize(1200, 780);
        h.t.settle(0.4);
        const full = try illustrationAbove(&h.t, heading, if (step == setup.questions) "Start a session" else "Next");
        h.t.resize(390, 684);
        h.t.settle(0.4);
        const label = h.t.findText(progress) orelse return error.MissingProgressLabel;
        const title = h.t.findText(heading) orelse return error.MissingIllustratedHeading;
        var found = false;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .image => |im| {
                if (im.source != .encoded or !std.mem.startsWith(u8, im.source.encoded, "\x89PNG\r\n\x1a\n")) continue;
                if (im.tint != null or n.rect.w < 65 or n.rect.h < 40) continue;
                try testing.expect(!found and im.opacity > 0);
                try testing.expectEqual(full.cache_key, im.key);
                try testing.expectEqual(full.png_hash, std.hash.Wyhash.hash(0, im.source.encoded));
                const r = n.rect;
                try testing.expect(label.x >= 24 and label.x + label.w <= r.x);
                try testing.expect(r.x + r.w <= h.t.size.w - 24);
                try testing.expect(r.y >= 0 and r.y + r.h <= title.y);
                const mid = label.y + label.h / 2;
                try testing.expect(r.y <= mid and mid <= r.y + r.h);
                found = true;
            },
            else => {},
        };
        try testing.expect(found);
        h.t.resize(607, 440);
        h.t.settle(0.4);
        try testing.expect(h.t.hasText(progress) and h.t.hasText(heading));
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .image => |im| {
                try testing.expect(im.key != full.cache_key);
                if (im.source == .encoded and im.tint == null and std.mem.startsWith(u8, im.source.encoded, "\x89PNG\r\n\x1a\n"))
                    return error.UnexpectedShortSetupArt;
            },
            else => {},
        };
        if (step < setup.questions) h.press(.{ .key = S.enter });
    }
}

test "journey: coding greeting follows the selected agent" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const catalog = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"codex","name":"Codex","installed":true,"enabled":true}]
    , .{});
    defer catalog.deinit();
    try h.a.harnesses.replace(catalog.value);
    h.t.settle(0.3);
    try testing.expect(h.t.hasText("What should Codex do?"));
    try testing.expect(!h.t.hasText("What should Graff do?"));
}

test "workspace polish: enabled starters read as actions and the footer keeps solid ink" {
    const theme = @import("theme.zig");
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.dark = dark;
        h.a.settings.applyUiMode(.developer);
        h.a.settings.setText("surface", "opaque");
        h.t.settle(1);
        const k = theme.colors(dark);
        const composer = h.a.view.composer_anchor orelse return error.NoComposer;
        var starters: usize = 0;
        var footer: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text) continue;
            const tx = node.content.text;
            if (std.mem.eql(u8, tx.str, "Build something new") or std.mem.eql(u8, tx.str, "Research a topic")) {
                try testing.expectEqual(k.text, tx.style.color.?);
                try testing.expectEqual(theme.ui_medium_weight, tx.style.weight);
                starters += 1;
            }
            if (node.rect.y > composer.y and (std.mem.eql(u8, tx.str, "Queue") or std.mem.eql(u8, tx.str, "Home folder"))) {
                const ink = tx.style.color.?;
                try testing.expectEqual(@as(f32, 1), ink.a);
                try testing.expect(theme.contrast(ink, k.column()) >= 4.5);
                footer += 1;
            }
        }
        try testing.expectEqual(@as(usize, 2), starters);
        try testing.expect(footer > 0);
        const before = h.t.findText("Build something new") orelse return error.MissingStarter;
        try h.t.hoverText("Build something new");
        h.t.advance(0.4);
        try testing.expectEqual(before, h.t.findText("Build something new").?);
    }
}

test "adaptive starters keep every wrapped action visible on hover" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.a.view.sidebar_open = true;
    for ([_]f32{ 674, 440 }) |height| {
        h.t.resize(662, height);
        h.t.moveTo(10, 20);
        h.t.settle(1);
        const first = h.t.findText("Build something new") orelse return error.MissingStarter;
        const last = h.t.findText("Plan a launch") orelse return error.MissingStarter;
        try testing.expect(last.y > first.y);
        try h.t.hoverText("Build something new");
        h.t.advance(0.85);
        const shown = h.t.ctx.tooltip.shown orelse return error.MissingStarterHint;
        try testing.expect(std.mem.indexOf(u8, shown.text, "Describe an idea") != null);
        const rect = h.t.ctx.rects.get(shown.id) orelse return error.MissingStarterHint;
        const composer = h.a.view.composer_anchor orelse return error.MissingComposer;
        try testing.expect(rect.y + rect.h <= first.y or rect.y >= last.y + last.h);
        try testing.expect(rect.y + rect.h <= composer.y);
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or !std.mem.startsWith(u8, node.content.text.str, "What should ")) continue;
            try testing.expect(rect.y + rect.h <= node.rect.y or rect.y >= node.rect.y + node.rect.h);
            break;
        } else return error.MissingGreeting;
        try testing.expectEqual(last, h.t.findText("Plan a launch").?);
    }
}

test "adaptive starters keep a single row hint clear of the composer at minimum height" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.settings.applyUiMode(.developer);
    h.a.view.sidebar_open = true;
    h.t.resize(800, 480);
    h.t.settle(1);
    const first = h.t.findText("Build something new") orelse return error.MissingStarter;
    const last = h.t.findText("Plan a launch") orelse return error.MissingStarter;
    try testing.expectEqual(first.y, last.y);
    try h.t.hoverText("Plan a launch");
    h.t.advance(0.85);
    const shown = h.t.ctx.tooltip.shown orelse return error.MissingStarterHint;
    try testing.expect(std.mem.indexOf(u8, shown.text, "Positioning") != null);
    const rect = h.t.ctx.rects.get(shown.id) orelse return error.MissingStarterHint;
    const composer = h.a.view.composer_anchor orelse return error.MissingComposer;
    try testing.expect(rect.y + rect.h <= composer.y);
}

test "journey: existing text and project survive a starter click" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const spaces = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"sample","deviceId":"local","path":"/work/Sketchbook"}]
    , .{});
    defer spaces.deinit();
    try h.a.spaces.replace(spaces.value);
    const label = "Build something new";
    const draft = "Keep this draft for review.";
    h.a.composer.set(draft);
    h.t.settle(0.5);
    try testing.expect(h.a.newChatSpace() != null and h.t.hasText(label));
    try h.t.clickText(label);
    h.t.settle(0.3);
    try testing.expectEqualStrings(draft, h.a.composer.text());
    try testing.expect(!h.a.new_no_project);
    try testing.expectEqualStrings("sample", h.a.newChatSpace().?.id);
    const disabled = journeyButton(&h.t, label) orelse return error.MissingStarter;
    try testing.expect(!disabled.enabled);
    // A press dismisses help until the pointer leaves the press point.
    h.t.moveTo(0, 0);
    try h.t.hoverText(label);
    h.t.advance(0.5);
    const hint = h.t.tooltipText() orelse return error.NoDraftHint;
    try testing.expect(std.ascii.findIgnoreCasePos(hint, 0, "draft") != null);
    h.a.composer.set("");
    h.t.settle(0.3);
    const enabled = journeyButton(&h.t, label) orelse return error.MissingStarter;
    try testing.expect(enabled.enabled);
    try h.t.clickText(label);
    h.t.settle(0.3);
    try testing.expect(h.a.new_no_project and std.mem.endsWith(u8, h.a.composer.text(), "My idea: "));
}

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

test "journey: both notification descriptions keep clear of compact selection controls" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    setup.open(&h.a, 3);
    for ([_]f32{ 320, 390, 860 }) |width| {
        h.t.resize(width, 812);
        h.t.settle(1);
        var descriptions: usize = 0;
        for (h.t.ctx.nodes.items) |n| {
            if (n.content != .text) continue;
            const v = n.content.text;
            if (!std.mem.startsWith(u8, v.str, "When a session") and !std.mem.startsWith(u8, v.str, "Sessions still")) continue;
            descriptions += 1;
            // The right-hand padding, indicator and gap need 48 points.
            const end = n.rect.x + setup.layoutMetrics(width).right_w - 96;
            if (v.lines.len == 0) {
                try testing.expect(n.rect.x + h.t.ctx.text.width(v.str, v.style) <= end + 1);
            } else for (v.lines) |line| {
                try testing.expect(n.rect.x + h.t.ctx.text.width(v.str[line.start..line.end], v.style) <= end + 1);
            }
            try testing.expect(n.rect.h < 90);
        }
        try testing.expectEqual(2, descriptions);
    }
}

test "journey: compact review spells out notification status" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(320, 812);
    setup.open(&h.a, setup.questions);
    h.a.view.setup.?.notify = true;
    h.t.settle(1);
    try testing.expect(h.t.hasText("Desktop banners on"));
}

const missing_clis =
    \\[{"id":"graff","name":"graff","installed":true,"enabled":true,"reasoningLevels":["low","medium","high"]},
    \\ {"id":"claude-code","name":"Claude Code","installed":false,"enabled":false,"canInstall":true},
    \\ {"id":"codex","name":"Codex","installed":false,"enabled":false,"canInstall":true}]
;

test "journey: narrow setup keeps agent names, install status and actions separate" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    var missing = try std.json.parseFromSlice(std.json.Value, testing.allocator, missing_clis, .{});
    defer missing.deinit();
    try h.a.harnesses.replace(missing.value);
    setup.open(&h.a, 0);
    for ([_]f32{ 390, 320, 448, 860 }) |width| {
        h.t.resize(width, 830);
        h.t.settle(1);
        const refresh = h.t.findText("Check again") orelse return error.MissingRefresh;
        try testing.expect(refresh.x + refresh.w <= width - 24);
        var buttons: usize = 0;
        for (h.t.ctx.nodes.items) |n| {
            if (n.content != .text or !std.mem.eql(u8, n.content.text.str, "Install CLI")) continue;
            buttons += 1;
            const action = n.rect;
            const title = h.t.findText(if (buttons == 1) "Claude Code" else "ChatGPT · OpenAI Codex") orelse return error.MissingAgent;
            try testing.expect(@abs(action.y - title.y) <= 90);
            try testing.expect(action.x >= 24 and action.x + action.w <= width - 24);
            for (h.t.ctx.nodes.items) |other| {
                if (other.content != .text) continue;
                const str = other.content.text.str;
                if (!(std.mem.eql(u8, str, "Not installed on this computer") or
                    std.mem.eql(u8, str, "Claude Code") or std.mem.eql(u8, str, "ChatGPT · OpenAI Codex"))) continue;
                const r = other.rect;
                try testing.expect(r.y + r.h <= action.y or action.y + action.h <= r.y or r.x + r.w + 12 <= action.x);
            }
        }
        try testing.expectEqual(2, buttons);
    }
}

test "first-run setup with neither Claude Code nor ChatGPT CLI installed offers one-click install, copyable commands, and enables after install" {
    const missing = missing_clis;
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
    try addProject(&h);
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
    try testing.expect(h.t.hasText("Your first session"));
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
    try addProject(&h);
    setup.open(&h.a, setup.questions - 1);
    h.t.settle(1);
    for (ready_shortcut_names) |name| try testing.expect(!h.t.hasText(name));

    h.press(.{ .key = S.enter });
    try testing.expect(h.t.hasText("Your first session"));
    try expectReadyShortcuts(&h.t, new_chat_default, split_right_default);
}

test "Ready shortcut hints follow both live remaps and keep the fixed command palette key" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try addProject(&h);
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
    try addProject(&h);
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
    try addProject(&h);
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
    try addProject(&h);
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
    try testing.expect(journeyText(&t, "sign in here once CodeGraff is connected"));
    try testing.expect(!journeyText(&t, "Ready locally"));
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

    try addProject(&h);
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
    try testing.expect(h.t.hasText("Your first session"));
    try testing.expect(h.t.hasText("Option dictation on"));

    h.press(.{ .key = S.enter });
    try testing.expect(h.a.view.setup == null);
    try testing.expect(h.a.settings.get(.global_dictation_enabled));
    try testing.expect(h.a.settings.get(.global_dictation_lowercase));
    try testing.expect(!h.a.settings.get(.global_dictation_no_final_period));
}
