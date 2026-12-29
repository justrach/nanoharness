//! The session footer's pull request, driven headlessly on made-up
//! projects, chats and PRs and no engine: its badge in each state
//! (change_requests.rs `pull_request_badge`, Composer surface), muted for a
//! shared branch's merged or closed PR (#357), its card, and the merge
//! controls (pickers.rs `render_change_request_merge`).
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const cr = @import("change_requests.zig");
const merging = @import("app_change_requests.zig");
const prs = @import("view_change_requests.zig");

const testing = std.testing;

const spaces =
    \\[{"id":"g","deviceId":"d","path":"/work/fieldnotes","gitDetected":true,"checkoutId":"main-co"}]
;

// "own" works in a worktree of its own; "main" and "peer" share the
// project's folder; "legacy" has no source context.
const chats =
    \\[{"id":"own","deviceId":"d","title":"Own","archived":false,"spaceId":"g","cwd":"/work/fieldnotes-wt/badges","branch":"feat/badges",
    \\  "sourceContext":{"checkoutId":"wt-1","repoRoot":"/work/fieldnotes","cwd":"/work/fieldnotes-wt/badges","branch":"feat/badges","observedAt":"2026-10-01T00:00:00Z"}},
    \\ {"id":"main","deviceId":"d","title":"Main","archived":false,"spaceId":"g","cwd":"/work/fieldnotes","branch":"feat/shared",
    \\  "sourceContext":{"checkoutId":"main-co","repoRoot":"/work/fieldnotes","cwd":"/work/fieldnotes","branch":"feat/shared","observedAt":"2026-10-01T00:00:00Z"}},
    \\ {"id":"peer","deviceId":"d","title":"Peer","archived":false,"spaceId":"g","cwd":"/work/fieldnotes","branch":"feat/shared",
    \\  "sourceContext":{"checkoutId":"main-co","repoRoot":"/work/fieldnotes","cwd":"/work/fieldnotes","branch":"feat/shared","observedAt":"2026-10-01T00:00:00Z"}},
    \\ {"id":"legacy","deviceId":"d","title":"Legacy","archived":false,"spaceId":"g","cwd":"/work/fieldnotes-wt/old","branch":"feat/badges"}]
;

fn pr(state: cr.State) cr.Summary {
    return .{ .provider = "github", .number = 90, .title = "Add pull request badges", .url = "https://github.com/acme/fieldnotes/pull/90", .state = state, .base_ref = "main", .head_ref = "feat/badges" };
}

const Harness = struct {
    a: App,
    t: ui.Tester,

    /// Opens `chat` with its branch's PR in `state` (none: no snapshot).
    fn init(h: *Harness, chat: []const u8, state: ?cr.State) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        var s = try std.json.parseFromSlice(std.json.Value, testing.allocator, spaces, .{});
        defer s.deinit();
        try h.a.spaces.replace(s.value);
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, chats, .{});
        defer parsed.deinit();
        try h.a.chats.replace(parsed.value);
        if (state) |st| {
            const c = h.a.findChat(chat).?;
            const src = c.source.?;
            var summary = pr(st);
            summary.head_ref = src.branch;
            try h.a.change_requests.client.store(
                .{ .device_id = "d", .cwd = src.repo_root, .branch = src.branch, .checkout_id = src.checkout_id },
                .{ .checkout_id = src.checkout_id, .device_id = "d", .cwd = src.repo_root, .branch = src.branch, .change_request = summary },
            );
        }
        h.a.openChat(chat, null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = true });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    fn colors(h: *Harness) @import("theme.zig").Colors {
        return @import("view_settings_appearance.zig").withAccent(@import("theme.zig").colors(true), &h.a);
    }

    /// The text `s`'s colour, and the box it's in.
    fn text(h: *Harness, s: []const u8) ?struct { color: ui.Color, box: ui.Rect, bg: ?ui.Color, radius: f32 } {
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, s)) {
                const p = h.t.ctx.nodes.items[n.parent];
                return .{ .color = tx.color, .box = p.rect, .bg = p.style.background, .radius = p.style.radius };
            },
            else => {},
        };
        return null;
    }

    /// `NANO_SNAP_DIR=dir`, running the test binary: saves what it saw.
    fn snap(h: *Harness, name: []const u8) void {
        const d = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(d), name }) catch return;
        h.t.screenshot(path) catch {};
    }
};

fn expectColor(want: ui.Color, got: ui.Color) !void {
    try testing.expectApproxEqAbs(want.r, got.r, 1e-4);
    try testing.expectApproxEqAbs(want.g, got.g, 1e-4);
    try testing.expectApproxEqAbs(want.b, got.b, 1e-4);
    try testing.expectApproxEqAbs(want.a, got.a, 1e-4);
}

test "an open PR from the chat's own worktree: a 20-point badge in the success tone at the footer's right, Merge beside it" {
    var h: Harness = undefined;
    try h.init("own", .open);
    defer h.deinit();
    h.snap("footer-pr-open");
    const k = h.colors();
    const b = h.text("#90").?;
    try expectColor(k.success.alpha(0.85), b.color);
    try expectColor(k.success.alpha(0.08), b.bg.?);
    try testing.expectEqual(@as(f32, 20), b.box.h);
    try testing.expectEqual(@as(f32, 6), b.radius);
    try testing.expect(h.t.hasText("Merge"));
    // The trailing group: the badge ends inside the footer's two 10-point
    // insets (`composer-footer`'s and `render_footer`'s), Merge before it.
    const pill = h.a.view.composer_anchor.?;
    try testing.expectApproxEqAbs(pill.x + pill.w - 20, b.box.x + b.box.w, 0.5);
    try testing.expect(h.t.findText("Merge").?.x < b.box.x);
    try testing.expect(h.t.findText("feat/badges").?.x < h.t.findText("Merge").?.x);
}

test "merged in the accent, closed in danger; neither offers Merge" {
    for ([_]cr.State{ .merged, .closed }) |st| {
        var h: Harness = undefined;
        try h.init("own", st);
        defer h.deinit();
        h.snap(if (st == .merged) "footer-pr-merged" else "footer-pr-closed");
        const k = h.colors();
        const b = h.text("#90").?;
        const tone = if (st == .merged) k.accent else k.danger;
        try expectColor(tone.alpha(0.85), b.color);
        try expectColor(tone.alpha(0.08), b.bg.?);
        try testing.expect(!h.t.hasText("Merge"));
    }
}

test "#357: a shared branch's merged PR is muted; its open one keeps its tone" {
    {
        var h: Harness = undefined;
        try h.init("main", .merged);
        defer h.deinit();
        h.snap("footer-pr-shared-merged");
        const k = h.colors();
        try expectColor(k.muted.alpha(0.85), h.text("#90").?.color);
        try expectColor(k.muted.alpha(0.08), h.text("#90").?.bg.?);
    }
    {
        var h: Harness = undefined;
        try h.init("main", .open);
        defer h.deinit();
        try expectColor(h.colors().success.alpha(0.85), h.text("#90").?.color);
        try testing.expect(h.t.hasText("Merge"));
    }
}

fn hover(t: *ui.Tester, s: []const u8) !void {
    const r = t.findText(s) orelse return error.TextNotFound;
    t.moveTo(r.x + r.w / 2, r.y + r.h / 2);
}

test "the badge deepens under the pointer, and after 350 ms its card says what it is and where it was found" {
    var h: Harness = undefined;
    try h.init("main", .open);
    defer h.deinit();
    const k = h.colors();
    try hover(&h.t, "#90");
    h.t.frame();
    const b = h.text("#90").?;
    try expectColor(k.success, b.color);
    try expectColor(k.success.alpha(0.16), b.bg.?);
    // The card needs a nanoui with tooltips (justrach/nanoui, Div.tooltipWith).
    if (comptime @hasDecl(ui.Div, "tooltipWith")) try card(&h, k);
}

fn card(h: *Harness, k: @import("theme.zig").Colors) !void {
    try testing.expect(!h.t.hasText("PR #90 · Open"));
    h.t.advance(0.4);
    h.t.frame();
    h.snap("footer-pr-card");
    try testing.expect(h.t.tooltipText() != null);
    try testing.expect(h.t.hasText("PR #90 · Open"));
    try testing.expect(h.t.hasText("Add pull request badges"));
    try testing.expect(h.t.hasText("Found from branch feat/shared, also used by 1 other chat. Not necessarily this chat's."));
    try expectColor(k.success, h.text("PR #90 · Open").?.color);
    // Its own chat's PR has no note.
    var own: Harness = undefined;
    try own.init("own", .open);
    defer own.deinit();
    try hover(&own.t, "#90");
    own.t.frame();
    own.t.advance(0.4);
    own.t.frame();
    try testing.expect(own.t.hasText("PR #90 · Open"));
    try testing.expect(!own.t.containsText("Found from branch"));
}

test "Merge asks Merge #90?; Cancel takes it back; confirming without an engine says so" {
    var h: Harness = undefined;
    try h.init("own", .open);
    defer h.deinit();
    try h.t.clickText("Merge");
    h.t.settle(1);
    h.snap("footer-pr-armed");
    try testing.expect(h.t.hasText("Merge #90?"));
    try testing.expect(h.t.hasText("Cancel"));
    try expectColor(h.colors().success.alpha(0.75), h.text("Merge #90?").?.color);
    try h.t.clickText("Cancel");
    h.t.settle(1);
    try testing.expect(!h.t.hasText("Merge #90?"));
    try testing.expect(h.t.hasText("Merge"));
    try h.t.clickText("Merge");
    h.t.settle(1);
    try h.t.clickText("Merge #90?");
    h.t.settle(1);
    h.snap("footer-pr-refused");
    try testing.expect(h.a.change_requests.busy == null);
    try testing.expect(h.t.hasText("not connected"));
    try expectColor(h.colors().danger, h.text("not connected").?.color);
    // Merge is offered again beside the answer.
    try testing.expect(h.t.hasText("Merge"));
}

test "Merge can be pressed again beside a long refusal, in the footer and in the GitHub panel" {
    // The press drops the refusal, which was then measured to be cut to size.
    const refusal = "GitHub refused to merge this pull request: two required checks haven't finished and one review is missing";
    for ([_]bool{ false, true }) |panel| {
        var h: Harness = undefined;
        try h.init("own", .open);
        defer h.deinit();
        if (panel) @import("app_git.zig").open(&h.a, .github);
        h.a.change_requests.busy = try testing.allocator.dupe(u8, "own");
        merging.applyMerge(&h.a, .{ .merged = false, .message = refusal });
        h.t.settle(1);
        try testing.expect(h.t.containsText("GitHub refused"));
        // The panel is right of the chat, and so is its Merge.
        var merge: ?ui.Rect = null;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, "Merge") and (merge == null or n.rect.x > merge.?.x)) {
                merge = n.rect;
            },
            else => {},
        };
        h.t.click(merge.?.x + merge.?.w / 2, merge.?.y + merge.?.h / 2);
        h.t.settle(1);
        try testing.expect(h.a.change_requests.isArmed("own", 90));
        try testing.expect(!h.t.containsText("GitHub refused"));
    }
}

test "a merge running says Merging #90…; the host's yes is in success" {
    var h: Harness = undefined;
    try h.init("own", .open);
    defer h.deinit();
    h.a.change_requests.busy = try testing.allocator.dupe(u8, "own");
    h.t.settle(1);
    h.snap("footer-pr-merging");
    try testing.expect(h.t.hasText("Merging #90…"));
    try testing.expect(!h.t.hasText("Merge"));
    try expectColor(h.colors().muted.alpha(0.7), h.text("Merging #90…").?.color);
    merging.applyMerge(&h.a, .{ .merged = true, .message = "Merged pull request #90" });
    h.t.settle(1);
    try testing.expect(h.t.hasText("Merged pull request #90"));
    try expectColor(h.colors().success, h.text("Merged pull request #90").?.color);
}

test "the host's answer stays after the PR merged: no Merge, the answer, the merged badge" {
    var h: Harness = undefined;
    try h.init("own", .merged);
    defer h.deinit();
    h.a.change_requests.busy = try testing.allocator.dupe(u8, "own");
    merging.applyMerge(&h.a, .{ .merged = true, .message = "Merged pull request #90" });
    h.t.settle(1);
    try testing.expect(h.t.hasText("Merged pull request #90"));
    try testing.expect(!h.t.hasText("Merge"));
    try testing.expect(h.t.hasText("#90"));
}

test "no badge without a current source context, nor on a device whose engine refused the watch" {
    {
        var h: Harness = undefined;
        try h.init("legacy", null);
        defer h.deinit();
        try h.a.change_requests.client.store(.{ .device_id = "d", .cwd = "/work/fieldnotes", .branch = "feat/badges", .checkout_id = "wt-1" }, .{ .checkout_id = "wt-1", .device_id = "d", .cwd = "/work/fieldnotes", .branch = "feat/badges", .change_request = pr(.open) });
        h.t.settle(1);
        try testing.expect(h.t.hasText("Worktree"));
        try testing.expect(!h.t.hasText("#90"));
    }
    {
        var h: Harness = undefined;
        try h.init("own", .open);
        defer h.deinit();
        try testing.expect(h.t.hasText("#90"));
        h.a.change_requests.client.markUnsupported("d", "0.2.2");
        h.t.settle(1);
        try testing.expect(!h.t.hasText("#90"));
        try testing.expect(!h.t.hasText("Merge"));
    }
}

/// The Sidebar surface (the command palette's): 16 tall, 4 in, 4 round,
/// 10-point mono, no glyph.
const SidebarBadge = struct {
    k: @import("theme.zig").Colors,
    fn view(s: *SidebarBadge, c: *ui.Context) void {
        const root = ui.div(c).row().sizeFull().p(20).itemsStart();
        defer root.end();
        prs.badge(c, s.k, pr(.closed), .own_branch, .sidebar, false);
    }
};

test "the Sidebar surface: 16 tall, 4 round, 10-point number, no glyph" {
    @import("theme.zig").registerFonts();
    var s: SidebarBadge = .{ .k = @import("theme.zig").colors(true) };
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&s, SidebarBadge.view), .{ .width = 200, .height = 80, .dark = true });
    defer t.deinit();
    t.frame();
    for (t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "#90")) {
            const p = t.ctx.nodes.items[n.parent];
            try testing.expectEqual(@as(f32, 16), p.rect.h);
            try testing.expectEqual(@as(f32, 4), p.style.radius);
            try testing.expectEqual(@as(f32, 10), tx.style.size);
            try testing.expect(tx.style.mono);
            try expectColor(s.k.danger.alpha(0.85), tx.color);
            // No glyph: the number alone, 4 in from either side.
            try testing.expectApproxEqAbs(p.rect.w - 8, n.rect.w, 0.5);
            return;
        },
        else => {},
    };
    return error.TextNotFound;
}

const browser = @import("app_browser.zig");

const Capture = struct {
    var count: usize = 0;
    fn open(url: []const u8) bool {
        if (!std.mem.eql(u8, pr(.open).url, url)) @panic("unexpected external PR destination");
        count += 1;
        return true;
    }
};

fn expectOwnReview(h: *Harness) !void {
    try testing.expectEqual(@as(usize, 0), Capture.count);
    const s = &h.a.panels.github_repository;
    try testing.expect(s.open and h.a.panels.host_open);
    try testing.expectEqualStrings("own", h.a.selected.?);
    try testing.expectEqualStrings("own", s.owner.?);
    try testing.expectEqual(@as(?u64, 90), s.number);
    try testing.expectEqualStrings("github.com/acme/fieldnotes", s.repository().?.key);
    try testing.expectEqual(@as(usize, 1), h.a.panels.tabs.items.len);
    try testing.expect(!h.a.change_requests.isArmed("own", 90));
    // Offline, the same host remedy as the transcript still applies.
    try testing.expect(h.t.containsText("Connect to the checkout's host"));
    try testing.expect(h.t.hasText("Refresh"));
}

test "pr navigation composer badge follows the preference and one-click overrides" {
    const saved = browser.open_external_url;
    browser.open_external_url = Capture.open;
    defer browser.open_external_url = saved;
    const Case = struct { native: bool = true, shift: bool = false, cmd: bool = false, ctrl: bool = false, external: bool };
    for ([_]Case{
        .{ .external = false },
        .{ .native = false, .external = true },
        .{ .shift = true, .external = true },
        .{ .native = false, .shift = true, .external = false },
        .{ .cmd = true, .external = true },
        .{ .ctrl = true, .external = true },
    }) |case| {
        var h: Harness = undefined;
        try h.init("own", .open);
        defer h.deinit();
        Capture.count = 0;
        h.a.settings.set(.open_github_links_in_harness, case.native);
        h.t.setMods(.{ .shift = case.shift, .cmd = case.cmd, .ctrl = case.ctrl });
        try h.t.clickText("#90");
        h.t.settle(0.3);
        try testing.expectEqual(case.native, h.a.settings.get(.open_github_links_in_harness));
        if (case.external) {
            try testing.expectEqual(@as(usize, 1), Capture.count);
            try testing.expectEqual(@as(usize, 0), h.a.panels.tabs.items.len);
        } else try expectOwnReview(&h);
    }
}

test "pr navigation session title opens a review while explicit GitHub and Merge stay separate" {
    const saved = browser.open_external_url;
    browser.open_external_url = Capture.open;
    defer browser.open_external_url = saved;
    var h: Harness = undefined;
    try h.init("own", .open);
    defer h.deinit();
    Capture.count = 0;
    @import("app_git.zig").open(&h.a, .github);
    h.t.settle(0.2);
    try h.t.clickText("Open on GitHub");
    h.t.settle(0.2);
    try testing.expectEqual(@as(usize, 1), Capture.count);
    try testing.expect(h.t.hasText("Session pull requests"));
    try testing.expect(h.t.hasText("Merge"));
    Capture.count = 0;
    try h.t.clickText(pr(.open).title);
    h.t.settle(0.2);
    try expectOwnReview(&h);
    try h.t.clickText("Open on GitHub");
    h.t.settle(0.2);
    try testing.expectEqual(@as(usize, 1), Capture.count);
    try testing.expect(h.a.panels.github_repository.open);
}

test "pr navigation palette badge opens the result's review once without routing through the current chat" {
    const saved = browser.open_external_url;
    browser.open_external_url = Capture.open;
    defer browser.open_external_url = saved;
    var h: Harness = undefined;
    try h.init("own", .open);
    defer h.deinit();
    Capture.count = 0;
    h.a.openChat("main", null);
    h.t.settle(0.2);
    try testing.expect(!h.t.hasText("#90"));
    _ = h.t.shortcut(.{ .key = 'k', .cmd = true });
    h.t.settle(0.2);
    h.t.typeText("badges");
    h.t.settle(0.2);
    try testing.expect(h.a.view.palette.open);
    try h.t.clickText("#90");
    h.t.settle(0.3);
    try expectOwnReview(&h);
    try testing.expect(!h.a.view.palette.open);
    try testing.expectEqual(@as(usize, 2), @import("view_tab_strip_render.zig").singleSpec(&h.a).n);
}

test "pr navigation a session review stays in its owning split after focus moves" {
    const saved = browser.open_external_url;
    browser.open_external_url = Capture.open;
    defer browser.open_external_url = saved;
    Capture.count = 0;
    var h: Harness = undefined;
    try h.init("own", .open);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.openChat("main", null);
    h.a.focusPane(0);
    @import("app_git.zig").open(&h.a, .github);
    h.a.focusPane(1);
    h.t.settle(0.3);
    try testing.expectEqualStrings("main", h.a.selected.?);
    try testing.expectEqualStrings("own", h.a.panels.github_repository.owner.?);
    try h.t.clickText(pr(.open).title);
    h.t.settle(0.2);
    const s = &h.a.panels.github_repository;
    try testing.expect(s.open);
    try testing.expectEqualStrings("own", s.owner orelse return error.MissingOwner);
    try testing.expectEqualStrings("own", s.target.?.chat);
    try testing.expectEqual(@as(?u64, 90), s.number);
    try testing.expectEqual(@as(usize, 0), Capture.count);
}

test "pr navigation badge review requires a matching GitHub pull number" {
    var summary = pr(.open);
    for ([_][]const u8{
        "",
        "https://github.com/acme/fieldnotes/pull/91",
        "https://github.com/acme/fieldnotes/issues/90",
        "https://github.com/acme/ספר/pull/90",
        "https://github.com/acme/fieldnotes/pull/9223372036854775808",
        "https://github.com/acme/fieldnotes/pull/90?" ++ @as([8192]u8, @splat('a')),
    }) |url| {
        summary.url = url;
        try testing.expect(prs.pullTarget(summary) == null);
    }
    summary.number = std.math.maxInt(i64);
    summary.url = "https://github.com/acme/fieldnotes/pull/9223372036854775807";
    try testing.expectEqual(summary.number, prs.pullTarget(summary).?.number);
}

// Exercise the real subscription and outgoing RPCs with a synthetic host.
// Hold its replies so no automatic stream end races the next injected item.
fn wakeStream(h: *Harness) !u64 {
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{}", .{});
    h.a.engine.state = .connected;
    h.a.engine.hold = true;
    if (h.a.device_id == null) h.a.device_id = try testing.allocator.dupe(u8, "d");
    @import("app_git.zig").open(&h.a, .github);
    merging.reconcile(&h.a);
    h.t.settle(0.2);
    for (h.a.change_requests.watches.items) |w| {
        if (std.mem.eql(u8, w.key.branch, "feat/badges")) return w.id orelse error.NoStream;
    }
    return error.NoBranchWatch;
}

const WakeFrame = struct {
    signals: ?[]const u8 = "baseline",
    state: []const u8 = "open",
    number: u64 = 90,
    url: []const u8 = "https://github.com/acme/fieldnotes/pull/90",
};

fn wakeFrame(h: *Harness, id: u64, v: WakeFrame) !void {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const path = try std.fs.path.join(a, &.{ @import("parity_options").protocol_dir, "pr-wake.json" });
    const data = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, a, .limited(1 << 20));
    const cases = try std.json.parseFromSliceLeaky(std.json.Value, a, data, .{});
    const wire = try std.json.Stringify.valueAlloc(a, .{ .id = id, .item = .{
        .deviceId = "d",
        .checkoutId = "wt-1",
        .cwd = "/work/fieldnotes",
        .branch = "feat/badges",
        .updatedAt = "2026-12-17T11:40:00Z",
        .changeRequest = .{
            .provider = "github",
            .number = v.number,
            .url = v.url,
            .state = v.state,
            .headRef = "feat/badges",
            .baseRef = "main",
            .title = "Untrusted PR title",
            .wakeSignals = if (v.signals) |name| cases.object.get(name).?.object.get("wakeSignals") else null,
        },
    } }, .{ .emit_null_optional_fields = false });
    try h.a.engine.mux.dispatch(wire);
    h.t.settle(0.2);
}

fn expectWakeCount(h: *Harness, expected: usize) !void {
    var count: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const row = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer row.deinit();
        const method = (row.value.object.get("method") orelse continue).string;
        if (!std.mem.eql(u8, method, "QueueMessage") and !std.mem.eql(u8, method, "QueueCommand")) continue;
        const params = row.value.object.get("params").?.object;
        if (params.get("command")) |cmd| try testing.expectEqualStrings("run", cmd.object.get("kind").?.string);
        try testing.expectEqualStrings("own", params.get("chatId").?.string);
        try testing.expect(std.mem.indexOf(u8, frame, "#90") != null);
        try testing.expect(std.mem.indexOf(u8, frame, "Untrusted") == null);
        try testing.expect(std.mem.indexOf(u8, frame, "review-") == null);
        count += 1;
    }
    try testing.expectEqual(expected, count);
}

fn startWatching(h: *Harness) !void {
    try h.t.clickText("Watch PR");
    h.t.settle(0.2);
    try testing.expect(h.t.containsText("credits"));
    try h.t.clickText("Start watching");
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Stop watching"));
    try expectWakeCount(h, 0);
}

test "PR wake requires consent and an old host still shows its PR" {
    var h: Harness = undefined;
    try h.init("own", null);
    defer h.deinit();
    const id = try wakeStream(&h);
    try wakeFrame(&h, id, .{ .signals = null });
    try testing.expect(h.t.hasText("Untrusted PR title"));
    try testing.expect(!h.t.hasText("Watch PR"));
    try wakeFrame(&h, id, .{});
    try testing.expect(h.t.hasText("Watch PR"));
    try h.t.clickText("Watch PR");
    h.t.settle(0.2);
    try testing.expect(h.t.containsText("credits"));
    try h.t.clickText("Cancel");
    h.t.settle(0.2);
    try wakeFrame(&h, id, .{ .signals = "combined" });
    try expectWakeCount(&h, 0);
    try startWatching(&h);
    try wakeFrame(&h, id, .{ .signals = "combined" });
    try expectWakeCount(&h, 0);
}

test "PR wake sends once per new signal to the opted-in chat even after switching chats" {
    for ([_][]const u8{ "review", "checkRun", "statusContext", "conflict", "combined" }) |name| {
        var h: Harness = undefined;
        try h.init("own", null);
        defer h.deinit();
        const id = try wakeStream(&h);
        try wakeFrame(&h, id, .{});
        try startWatching(&h);
        h.a.openChat("peer", null);
        try wakeFrame(&h, id, .{ .signals = name });
        try expectWakeCount(&h, 1);
        try wakeFrame(&h, id, .{ .signals = name });
        try expectWakeCount(&h, 1);
    }
}

test "PR wake ignores recovery and wakes again on a fresh failure" {
    var h: Harness = undefined;
    try h.init("own", null);
    defer h.deinit();
    const id = try wakeStream(&h);
    try wakeFrame(&h, id, .{ .signals = "checkRun" });
    try startWatching(&h);
    try wakeFrame(&h, id, .{});
    try expectWakeCount(&h, 0);
    try wakeFrame(&h, id, .{ .signals = "checkRun" });
    try expectWakeCount(&h, 1);
    try wakeFrame(&h, id, .{});
    try wakeFrame(&h, id, .{ .signals = "statusContext" });
    try expectWakeCount(&h, 2);
}

test "PR wake sign-in changes revoke the watch even when the same PR persists" {
    var h: Harness = undefined;
    try h.init("own", null);
    defer h.deinit();
    const id = try wakeStream(&h);
    try wakeFrame(&h, id, .{});
    try startWatching(&h);
    h.a.account.codegraff.signed_in = !h.a.account.codegraff.signed_in;
    try wakeFrame(&h, id, .{ .signals = "review" });
    try testing.expect(!h.t.hasText("Stop watching"));
    try expectWakeCount(&h, 0);
}

test "PR wake stops on unwatch, terminal state, or replacement even if the original PR returns" {
    for ([_]?WakeFrame{
        null,
        .{ .state = "merged", .signals = "combined" },
        .{ .state = "closed", .signals = "combined" },
        .{ .number = 91, .url = "https://github.com/acme/fieldnotes/pull/91", .signals = "combined" },
        .{ .url = "https://github.com/other/fieldnotes/pull/90", .signals = "combined" },
    }) |stop| {
        var h: Harness = undefined;
        try h.init("own", null);
        defer h.deinit();
        const id = try wakeStream(&h);
        try wakeFrame(&h, id, .{});
        try startWatching(&h);
        if (stop) |v| try wakeFrame(&h, id, v) else try h.t.clickText("Stop watching");
        try wakeFrame(&h, id, .{ .signals = "review" });
        try testing.expect(!h.t.hasText("Stop watching"));
        try expectWakeCount(&h, 0);
    }
}

// Exercise the sidebar's public controls through nanoui's accessibility tree.
// A footer badge in the active chat cannot stand in for a pinned shortcut.
const ReadingButton = enum { new, search, settings, pin, unpin, review };

fn readingButton(h: *Harness, action: ReadingButton) ?ui.Rect {
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role != .button) continue;
        const r = h.t.ctx.node(item.node_index).rect;
        if (r.w <= 0 or r.h <= 0 or r.x < 0 or r.y < 0 or r.y + r.h > h.t.ctx.size.h + 0.5) continue;
        const match = switch (action) {
            .new => std.mem.eql(u8, item.label, "New chat"),
            .search => std.mem.eql(u8, item.label, "Search") or std.mem.eql(u8, item.label, "Search sessions"),
            .settings => std.mem.eql(u8, item.label, "Settings"),
            .pin => std.mem.eql(u8, item.label, "Pin review"),
            .unpin => std.mem.eql(u8, item.label, "Unpin review"),
            .review => std.mem.indexOf(u8, item.label, "#90") != null,
        };
        if (!match) continue;
        switch (action) {
            .new, .search, .settings => if (r.y < 38 or r.x + r.w > 64) continue,
            .review => if (r.y < 38 or r.x + r.w > (if (h.a.view.sidebar_open) @import("view_sidebar.zig").widthOf(&h.a) else @as(f32, 64)) + 0.5) continue,
            .pin, .unpin => {},
        }
        return r;
    }
    return null;
}

fn readingClick(h: *Harness, action: ReadingButton) !void {
    const r = readingButton(h, action) orelse return error.MissingReadingButton;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(0.5);
}

fn readingCollapse(h: *Harness) !void {
    h.t.moveTo(510, 300);
    try testing.expect(h.a.view.sidebar_open);
    _ = h.t.shortcut(.{ .key = 'b', .cmd = true });
    h.t.settle(0.6);
    try testing.expect(!h.a.view.sidebar_open);
}

test "reading flow rail keeps chat, search and settings reachable and yields on narrow windows" {
    var h: Harness = undefined;
    try h.init("own", null);
    defer h.deinit();
    h.a.view.sidebar_open = true;
    h.t.settle(0.5);
    try readingCollapse(&h);
    const new_chat = readingButton(&h, .new) orelse return error.MissingRailNewChat;
    const search = readingButton(&h, .search) orelse return error.MissingRailSearch;
    const settings = readingButton(&h, .settings) orelse return error.MissingRailSettings;
    try testing.expect(new_chat.y + new_chat.h <= search.y and search.y + search.h <= settings.y);
    for ([_]ui.Rect{ new_chat, search, settings }) |r| {
        try testing.expect(r.w >= 24 and r.h >= 24);
        try testing.expectApproxEqAbs(new_chat.x + new_chat.w / 2, r.x + r.w / 2, 1);
    }
    h.snap("reading-rail");
    h.t.resize(390, 640);
    h.t.settle(0.6);
    try testing.expect(readingButton(&h, .new) == null);
    try testing.expect(readingButton(&h, .search) == null);
    try testing.expect(readingButton(&h, .settings) == null);
    h.t.resize(1200, 780);
    h.t.settle(0.6);
    try readingClick(&h, .search);
    try testing.expect(h.a.view.sidebar_open and h.a.view.search.open);
    try testing.expectEqualStrings("own", h.a.selected orelse return error.MissingChat);
}

test "reading flow pinned review returns to its chat from sidebar or rail and unpins for this session" {
    const saved = browser.open_external_url;
    browser.open_external_url = Capture.open;
    defer browser.open_external_url = saved;
    for ([_]bool{ false, true }) |collapse| {
        var h: Harness = undefined;
        try h.init("own", .open);
        defer h.deinit();
        h.a.view.sidebar_open = true;
        h.a.settings.set(.open_github_links_in_harness, true);
        h.t.settle(0.5);
        Capture.count = 0;
        try h.t.clickText("#90");
        h.t.settle(0.5);
        try expectOwnReview(&h);
        try readingClick(&h, .pin);
        try testing.expect(readingButton(&h, .unpin) != null);
        h.snap("reading-pinned-review");
        @import("app_panels.zig").closeTab(&h.a, 0);
        h.a.openChat("main", null);
        h.t.settle(0.5);
        try testing.expectEqualStrings("main", h.a.selected orelse return error.MissingChat);
        try testing.expect(!h.a.panels.host_open);
        if (collapse) try readingCollapse(&h);
        h.snap(if (collapse) "reading-pin-rail" else "reading-pin-sidebar");
        try readingClick(&h, .review);
        try expectOwnReview(&h);
        try readingClick(&h, .unpin);
        try testing.expect(readingButton(&h, .pin) != null);
        try testing.expect(readingButton(&h, .review) == null);
        try expectOwnReview(&h);
    }
}

test "reading flow review pins distinguish the same number in different chats and repositories" {
    const pins = @import("review_pins.zig");
    var h: Harness = undefined;
    try h.init("own", .open);
    defer h.deinit();
    var first: pins.Pin = .{ .chat = "own", .owner = "Acme", .repo = "FieldNotes", .number = 90, .section = .activity };
    var second = first;
    second.chat = "main";
    var third = first;
    third.repo = "weather";
    pins.toggle(&h.a, first);
    first.owner = "acme";
    first.repo = "fieldnotes";
    first.section = .code;
    try testing.expect(pins.pinned(&h.a, first));
    try testing.expect(!pins.pinned(&h.a, second));
    try testing.expect(!pins.pinned(&h.a, third));
    pins.toggle(&h.a, second);
    pins.toggle(&h.a, third);
    try testing.expectEqual(@as(usize, 3), pins.list(&h.a).len);
    try testing.expectEqual(.activity, pins.list(&h.a)[0].section);
    pins.toggle(&h.a, first);
    h.t.settle(0.2);
    try testing.expect(!pins.pinned(&h.a, first));
    try testing.expect(pins.pinned(&h.a, second));
    try testing.expect(pins.pinned(&h.a, third));
}
