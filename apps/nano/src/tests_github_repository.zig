//! Repository browser regressions over synthetic native views and RPC frames.
const std = @import("std");
const testing = std.testing;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const git = @import("app_git.zig");
const flow = @import("app_github_repository.zig");
const panels = @import("app_panels.zig");
const repo: flow.Repository = .{ .key = "repo-demo", .host = "github.com", .owner = "demo", .name = "fieldnotes", .url = "https://github.com/demo/fieldnotes" };
const pulls: flow.Page = .{ .repository = repo, .kind = .pulls, .hasNextPage = true, .items = &.{
    .{ .number = 42, .title = "Polish repository navigation", .url = "https://github.com/demo/fieldnotes/pull/42", .state = "open", .author = "demo-author", .updatedAt = "2026-11-13T10:00:00Z" },
} };
const pulls2: flow.Page = .{ .repository = repo, .kind = .pulls, .page = 2, .items = &.{
    .{ .number = 44, .title = "Improve repository search", .url = "https://github.com/demo/fieldnotes/pull/44", .state = "open", .isDraft = true, .author = "demo-reviewer", .updatedAt = "2026-11-12" },
} };
const closed: flow.Page = .{ .repository = repo, .kind = .pulls, .items = &.{
    .{ .number = 48, .title = "Closed synthetic pull request", .url = "https://github.com/demo/fieldnotes/pull/48", .state = "closed", .author = "demo-author", .updatedAt = "2026-11-10" },
} };
const issues: flow.Page = .{ .repository = repo, .kind = .issues, .items = &.{
    .{ .number = 51, .title = "Track keyboard navigation", .url = "https://github.com/demo/fieldnotes/issues/51", .state = "open", .author = "demo-reviewer", .updatedAt = "2026-11-13" },
} };
const detail: flow.Page = .{ .repository = repo, .kind = .pull, .detail = .{
    .number = 42,
    .title = "Polish repository navigation",
    .url = "https://github.com/demo/fieldnotes/pull/42",
    .state = "open",
    .author = "demo-author",
    .createdAt = "2026-11-12",
    .updatedAt = "2026-11-13",
    .body = "Make repository navigation clearer.\n\nSynthetic acceptance criteria:\n- Keep keyboard focus stable.\n- Preserve existing checkout files.\n- Cover navigation with native tests.",
    .headRef = "feature/navigation",
    .baseRef = "main",
    .additions = 18,
    .deletions = 4,
    .changedFiles = 2,
} };
const files: flow.Page = .{ .repository = repo, .kind = .files, .files = &.{
    .{ .filename = "src/navigation.zig", .status = "modified", .additions = 18, .deletions = 4, .patch = "@@ -1,2 +1,3 @@\n-pub const label = \"Old navigation\";\n+pub const label = \"Repository navigation\";\n+pub const keyboard_focus = true;" },
    .{ .filename = "assets/navigation.png", .status = "modified", .additions = 0, .deletions = 0, .patchTruncated = true },
} };
const activity: flow.Page = .{ .repository = repo, .kind = .activity, .hasNextPage = true, .events = &.{
    .{ .id = "event-1", .event = "commented", .author = "demo-reviewer", .createdAt = "2026-11-12", .body = "Please preserve keyboard focus when opening repository items." },
    .{ .id = "event-2", .event = "reviewed", .author = "demo-maintainer", .createdAt = "2026-11-13", .body = "The native flow looks good. Thanks for adding regression coverage." },
} };
const issue_detail: flow.Page = .{ .repository = repo, .kind = .issue, .detail = .{
    .number = 51,
    .title = "Track keyboard navigation",
    .url = "https://github.com/demo/fieldnotes/issues/51",
    .state = "open",
    .author = "demo-reviewer",
    .createdAt = "2026-11-11",
    .updatedAt = "2026-11-13",
    .body = "Synthetic repository issue details—not linked to a session.",
} };
fn setup(h: *Harness, dark: bool, pages: []const flow.Page) !void {
    try h.init(dark);
    const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"a","deviceId":"local","title":"Navigation polish","spaceId":"local-project","cwd":"/synthetic/fieldnotes","branch":"feature/navigation","archived":false},
        \\ {"id":"b","deviceId":"remote","title":"Remote work","spaceId":"remote-project","cwd":"/synthetic/remote","branch":"feature/remote","archived":false}]
    , .{});
    defer chats.deinit();
    try h.a.chats.replace(chats.value);
    const scene = try std.json.Stringify.valueAlloc(testing.allocator, .{ .BrowseCheckoutGitHub = .{ .@"$seq" = pages } }, .{});
    defer testing.allocator.free(scene);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
    h.a.engine.state = .connected;
    git.open(&h.a, .github);
    h.t.settle(0.1);
}
fn textRect(h: *Harness, text: []const u8) ?@import("nanoui").ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, text)) return node.rect,
        else => {},
    };
    return null;
}

fn containingTextRect(h: *Harness, needle: []const u8) ?@import("nanoui").ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.indexOf(u8, tx.str, needle) != null) return node.rect,
        else => {},
    };
    return null;
}

fn topTextRect(h: *Harness, text: []const u8) ?@import("nanoui").ui.Rect {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, text) and node.rect.y < h.a.view.chrome.y and node.rect.x >= h.a.view.sidebar_width) return node.rect,
        else => {},
    };
    return null;
}

test "github Cmd R reopens beside the invoking chat instead of the previous rightmost owner" {
    var h: Harness = undefined;
    try setup(&h, true, &.{pulls});
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.openChat("b", null);
    git.open(&h.a, .github);
    h.t.settle(1);
    try testing.expectEqualStrings("b", h.a.panels.github_repository.owner.?);
    h.a.focusPane(0);
    h.t.settle(0.2);
    _ = h.t.shortcut(.{ .key = 'r', .cmd = true });
    h.t.settle(0.2);
    try testing.expect(h.a.panels.host_open);
    try testing.expectEqualStrings("a", h.a.panels.github_repository.owner.?);
    _ = h.t.shortcut(.{ .key = 'r', .cmd = true });
    h.t.settle(0.2);
    try testing.expect(!h.a.panels.host_open);
    _ = h.t.shortcut(.{ .key = 'r', .cmd = true });
    h.t.settle(0.2);
    try testing.expectEqualStrings("a", h.a.panels.github_repository.owner.?);
    const child = topTextRect(&h, "GitHub") orelse return error.MissingChildTab;
    const parent = topTextRect(&h, "Navigation polish") orelse return error.MissingParentTab;
    const sibling = topTextRect(&h, "Remote work") orelse return error.MissingSiblingTab;
    try testing.expect(parent.x < child.x and child.x < sibling.x);
}

test "github pane keeps a useful width and its tab joins the body with curved shoulders" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, &.{pulls});
        defer h.deinit();
        try h.t.clickText("Browse repository");
        h.a.splitPane(.horizontal);
        h.a.openChat("b", null);
        h.a.focusPane(0);
        git.open(&h.a, .github);
        h.t.settle(1);
        h.t.resize(1050, 700);
        h.t.settle(0.2);
        try testing.expect(h.a.view.chrome.host_width >= 420);
        const cap = h.a.view.strip.host_tab_rect orelse return error.MissingAttachedCap;
        try testing.expect(cap.w < h.a.view.chrome.host_width - 16);
        var joined = false;
        for (h.t.ctx.nodes.items) |node| {
            // Above the panes: the title bar, or the pane header row when
            // the split's panes stay beside GitHub (#396).
            if (node.style.shadows.len == 2 and node.rect.y < h.a.view.chrome.y and node.rect.y > 0 and node.rect.w > 100) {
                try testing.expectApproxEqAbs(cap.x, node.rect.x, 1);
                try testing.expectApproxEqAbs(cap.w, node.rect.w, 1);
                joined = true;
            }
        }
        try testing.expect(joined);
        try screenshot(&h, if (dark) "attached-dark" else "attached-light");
        h.t.resize(760, 620);
        h.t.settle(0.2);
        const previous = textRect(&h, "Previous") orelse return error.MissingPagination;
        const next = textRect(&h, "Next") orelse return error.MissingPagination;
        try testing.expect(previous.x >= 0 and next.x + next.w <= h.t.size.w);
        try testing.expect(h.a.view.chrome.host_width >= 420);
        try screenshot(&h, if (dark) "attached-narrow-dark" else "attached-narrow-light");
        h.t.resize(1600, 900);
        h.t.settle(0.2);
        try testing.expect(h.a.view.strip.expanded == null);
        try testing.expect(topTextRect(&h, "Navigation polish") != null);
        try testing.expect(topTextRect(&h, "Remote work") != null);
    }
}

test "github child stays beside its originating split and retains repository on other chat focus" {
    var h: Harness = undefined;
    try setup(&h, true, &.{pulls});
    defer h.deinit();
    // Alpha is the first pane, Beta the second; GitHub belongs to Alpha.
    h.a.splitPane(.horizontal);
    h.a.openChat("b", null);
    h.a.focusPane(0);
    git.open(&h.a, .github);
    h.t.settle(1);
    try h.t.clickText("Browse repository");
    h.t.settle(1);
    try screenshot(&h, "child-placement");
    const github = textRect(&h, "demo/fieldnotes") orelse return error.NoRepositoryTitle;
    const beta = topTextRect(&h, "Remote work") orelse return error.NoNeighborTitle;
    try testing.expect(github.x < beta.x);
    // The tab names the chat it was split from; no band in the pane repeats it.
    try testing.expect(topTextRect(&h, "↳ Navigation polish") != null);
    try testing.expect(!h.t.hasText("Split from Navigation polish"));
    const calls = try githubCalls(&h);
    h.a.focusPane(1);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("demo/fieldnotes"));
    try testing.expectEqual(calls, try githubCalls(&h));
    h.a.panels.host_open = false;
    h.a.panels.host_open = true;
    panels.showTab(&h.a, h.a.panels.active);
    h.t.settle(0.2);
    try testing.expect(topTextRect(&h, "↳ Navigation polish") != null);
    try testing.expect(h.t.hasText("demo/fieldnotes"));
}

test "github child vertical layout bounds the child to its parent row and hides it in another workspace" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, &.{pulls});
        defer h.deinit();
        h.a.splitPane(.vertical);
        h.a.openChat("b", null);
        h.a.focusPane(0);
        git.open(&h.a, .github);
        h.t.settle(1);
        try h.t.clickText("Browse repository");
        h.t.settle(0.2);
        const parent = topTextRect(&h, "Navigation polish") orelse return error.MissingParentTab;
        const child = topTextRect(&h, "GitHub") orelse return error.MissingChildTab;
        const sibling = topTextRect(&h, "Remote work") orelse return error.MissingSiblingTab;
        try testing.expect(parent.x < child.x and child.x < sibling.x);
        const title = textRect(&h, "demo/fieldnotes") orelse return error.NoRepositoryTitle;
        try testing.expect(title.x > h.a.view.chrome.x + h.a.view.chrome.chat_width);
        // Identify the repository body by its position and width. Docked
        // panels have square corners, and only the first row owns the body.
        const frame = h.a.view.chrome;
        const chrome = @import("panel_chrome.zig");
        const host_x = frame.x + frame.chat_width + chrome.zen_gutter;
        const row_height = (frame.height - chrome.tab_top) / 2;
        var bounded = false;
        for (h.t.ctx.nodes.items) |node| {
            const r = node.rect;
            if (node.style.background == null or @abs(r.x - host_x) > 1 or @abs(r.w - frame.host_width) > 1 or @abs(r.y - frame.y) > 1) continue;
            if (title.y < r.y or title.y + title.h > r.y + r.h) continue;
            try testing.expectApproxEqAbs(row_height, r.h, 1);
            bounded = true;
            break;
        }
        try testing.expect(bounded);
        try screenshot(&h, if (dark) "child-vertical-dark" else "child-vertical-light");
        const calls = try githubCalls(&h);
        h.a.newTab();
        h.t.settle(0.2);
        try testing.expect(!@import("view_tab_strip.zig").hasHost(&h.a));
        try testing.expect(topTextRect(&h, "↳ Navigation polish") == null);
        h.a.showTab(0);
        h.t.settle(0.2);
        try testing.expect(h.t.hasText("demo/fieldnotes"));
        try testing.expectEqual(calls, try githubCalls(&h));
        h.a.focusPane(0);
        h.a.closePanel();
        h.t.settle(0.2);
        try testing.expect(!@import("view_tab_strip.zig").hasHost(&h.a));
        h.a.openChatInTab("a");
        h.t.settle(0.2);
        try testing.expect(h.t.hasText("demo/fieldnotes"));
        try testing.expectEqualStrings("a", h.a.panels.github_repository.owner.?);
        try testing.expectEqual(calls, try githubCalls(&h));
    }
}

test "github pull summary leads with state and title above the Markdown article" {
    var summary_page = detail;
    summary_page.detail.?.state = "merged";
    summary_page.detail.?.labels = &.{ "design", "desktop" };
    summary_page.detail.?.body =
        "## What changed\n\n" ++
        "The project switcher now keeps its place while you look through recent work. " ++
        "Keyboard focus returns to the same project when you come back.\n\n" ++
        "## Preview\n\n" ++
        "![Synthetic project preview](https://raw.githubusercontent.com/demo/repo/media/image.png)";
    var article_order = true;
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, &.{ pulls, summary_page });
        defer h.deinit();
        h.a.view.sidebar_open = false;
        h.a.settings.setText("surface", "opaque");
        h.a.settings.setNumber("rightPaneWidth", 620);
        h.t.resize(1420, 880);
        try h.t.clickText("Browse repository");
        try h.t.clickText("Polish repository navigation");
        try h.a.panels.github_repository.images.seed("https://raw.githubusercontent.com/demo/repo/media/image.png", @embedFile("testdata/github-preview.png"));
        for ([_]bool{ false, true }) |fullscreen| {
            h.a.setFullScreen(fullscreen);
            h.t.settle(0.3);
            try screenshot(&h, if (dark)
                (if (fullscreen) "pr-summary-dark-fullscreen" else "pr-summary-dark")
            else
                (if (fullscreen) "pr-summary-light-fullscreen" else "pr-summary-light"));
            const nav = textRect(&h, "Summary") orelse return error.MissingSummaryTab;
            const state = textRect(&h, "Merged") orelse return error.MissingPullState;
            const title = textRect(&h, "Polish repository navigation") orelse return error.MissingPullTitle;
            const article = textRect(&h, "What changed") orelse return error.MissingArticle;
            article_order = article_order and title.y < state.y and state.y < nav.y and nav.y < article.y;
            try testing.expect(article.y - title.y < 220);
            try testing.expect(h.t.hasText("Preview image"));
        }
    }
    try testing.expect(article_order);
}

test "github child description and activity images open the image viewer without navigating away" {
    var picture_detail = detail;
    picture_detail.detail.?.body = "![Synthetic image](https://raw.githubusercontent.com/demo/repo/media/image.png)";
    var picture_activity = activity;
    picture_activity.events = &.{.{ .id = "image-event", .event = "commented", .author = "demo-reviewer", .createdAt = "2026-11-13", .body = picture_detail.detail.?.body }};
    var h: Harness = undefined;
    try setup(&h, true, &.{ pulls, picture_detail, picture_activity });
    defer h.deinit();
    try h.t.clickText("Browse repository");
    try h.t.clickText("Polish repository navigation");
    try h.a.panels.github_repository.images.seed("https://raw.githubusercontent.com/demo/repo/media/image.png", @embedFile("testdata/github-preview.png"));
    for (0..2) |i| {
        if (i == 1) try h.t.clickText("Activity");
        h.t.settle(0.2);
        try screenshot(&h, if (i == 0) "image-inline" else "image-activity");
        const calls = h.a.engine.sent.items.len;
        if (i == 0) {
            const image = for (h.t.ctx.nodes.items) |node| {
                if (node.content == .image and node.rect.w > 100 and node.rect.h > 100 and node.rect.x > h.a.view.chrome.x + h.a.view.chrome.chat_width) break node.rect;
            } else return error.NoInlineImage;
            h.t.click(image.x + image.w / 2, image.y + image.h / 2);
        } else try h.t.clickText("Preview image");
        h.t.settle(0.2);
        // The app's one image viewer, over the whole window: no sheet in the pane.
        const zv = @import("view_image_zoom.zig");
        const s = &h.a.view.image_zoom;
        try testing.expect(zv.visible(&h.a));
        try testing.expect(!h.t.hasText("GitHub image preview"));
        try testing.expect(!h.t.hasText("Close preview"));
        try testing.expectEqual(h.t.size.w, s.drawn.scrim.?.w);
        const origin = s.focus.origin;
        // Tab goes round its own controls, back to Close; a GitHub picture
        // is not the chat's, so it has no Annotate or Open in side panel.
        try testing.expect(labeledControlOrNull(&h, "Annotate") == null);
        try testing.expect(labeledControlOrNull(&h, "Open in side panel") == null);
        const close = try labeledControl(&h, "Close");
        try testing.expectEqual(close, h.t.ctx.focus);
        var steps: usize = 0;
        while (steps < 8) : (steps += 1) {
            h.t.key(.tab);
            if (h.t.ctx.focus == close) break;
        }
        try testing.expect(steps >= 1 and steps < 8);
        const picture = s.drawn.image.?;
        const px = picture.x + picture.w * 0.6;
        const py = picture.y + picture.h * 0.5;
        h.t.moveTo(px, py);
        h.t.scroll(px, py, 80);
        h.t.settle(3);
        try testing.expect(s.scale > 0);
        const zoomed = s.drawn.image.?.w;
        try testing.expect(zoomed > picture.w);
        h.t.pinch(px, py, 1.25, 0, 0);
        h.t.settle(3);
        try testing.expect(s.drawn.image.?.w >= zoomed);
        const fit = labeledControlOrNull(&h, "Zoom to fit") orelse return error.MissingAccessibleControl;
        _ = fit;
        for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, "Zoom to fit")) {
            const r = h.t.ctx.node(item.node_index).rect;
            h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        };
        h.t.settle(3);
        try testing.expectApproxEqAbs(picture.w, s.drawn.image.?.w, 0.5);
        try screenshot(&h, "image-preview");
        if (i == 0) {
            const r = s.drawn.close.?;
            h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        } else _ = h.t.shortcut(.{ .key = @import("nanoui").ui.Shortcut.escape });
        h.t.settle(0.2);
        try testing.expect(!zv.visible(&h.a));
        try testing.expectEqual(origin, h.t.ctx.focus);
        // Settling the zoom crosses the unrelated live-progress retry timer.
        // No browsing or image fetching is allowed during inspection.
        for (h.a.engine.sent.items[calls..]) |frame| {
            const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
            defer parsed.deinit();
            try testing.expectEqualStrings("WatchToolProgress", parsed.value.object.get("method").?.string);
        }
        try testing.expectEqual(if (i == 0) flow.Kind.pull else flow.Kind.activity, h.a.panels.github_repository.kind);
    }
}

fn labeledControlOrNull(h: *Harness, label: []const u8) ?u64 {
    return labeledControl(h, label) catch null;
}

fn labeledControl(h: *Harness, label: []const u8) !u64 {
    for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.eql(u8, item.label, label)) return item.id;
    }
    return error.MissingAccessibleControl;
}

test "github keyboard cards buttons and disclosures activate exactly once" {
    var h: Harness = undefined;
    try setup(&h, true, &.{ pulls, detail, files });
    defer h.deinit();
    try h.t.clickText("Browse repository");
    h.t.settle(0.1);
    // Focus the actual card, just as Tab does, without invoking its pointer path.
    const card_id = for (h.t.ctx.nodes.items) |node| {
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, "Polish repository navigation")) break h.t.ctx.node(node.parent).id;
    } else return error.NoPullCard;
    h.t.ctx.focus = card_id;
    const before = try githubCalls(&h);
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expectEqual(flow.Kind.pull, h.a.panels.github_repository.kind);
    try testing.expectEqual(before + 1, try githubCalls(&h));
    h.t.ctx.focus = try labeledControl(&h, "Code");
    _ = h.t.shortcut(.{ .key = ' ' });
    h.t.settle(0.1);
    try testing.expectEqual(flow.Kind.files, h.a.panels.github_repository.kind);
    h.a.panels.github_repository.expanded_file = null;
    h.t.settle(0.1);
    h.t.ctx.focus = try labeledControl(&h, "src/navigation.zig");
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expectEqual(@as(?usize, 0), h.a.panels.github_repository.expanded_file);
    _ = h.t.shortcut(.{ .key = ' ' });
    h.t.settle(0.1);
    try testing.expect(h.a.panels.github_repository.expanded_file == null);
}

test "github keyboard choice arrows move focus without fetching until committed" {
    var h: Harness = undefined;
    try setup(&h, true, &.{ pulls, issues });
    defer h.deinit();
    try h.t.clickText("Browse repository");
    h.t.settle(0.1);
    h.t.ctx.focus = try labeledControl(&h, "Pull requests");
    const before = try githubCalls(&h);
    h.t.key(.right);
    try testing.expectEqual(try labeledControl(&h, "Issues"), h.t.ctx.focus);
    try testing.expectEqual(flow.Kind.pulls, h.a.panels.github_repository.kind);
    try testing.expectEqual(before, try githubCalls(&h));
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expectEqual(flow.Kind.issues, h.a.panels.github_repository.kind);
    try testing.expectEqual(before + 1, try githubCalls(&h));
    try testing.expectEqual(try labeledControl(&h, "Issues"), h.t.ctx.focus);
}

fn githubCalls(h: *Harness) !usize {
    var count: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, "BrowseCheckoutGitHub")) count += 1;
    }
    return count;
}

fn request(h: *Harness) !std.json.Parsed(std.json.Value) {
    var i = h.a.engine.sent.items.len;
    while (i > 0) {
        i -= 1;
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, h.a.engine.sent.items[i], .{});
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, "BrowseCheckoutGitHub")) return parsed;
        parsed.deinit();
    }
    return error.NoGitHubRequest;
}
fn screenshot(h: *Harness, name: []const u8) !void {
    const raw = std.c.getenv("NANO_GITHUB_REPO_SNAP_DIR") orelse return;
    var buf: [1024]u8 = undefined;
    const path = try std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(raw), name });
    try h.t.screenshot(path);
}

test "repository github browser lists all repository PRs pages filters and issues without polling" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, &.{ pulls, pulls2, pulls, closed, issues });
        defer h.deinit();
        try testing.expect(h.a.panels.github_repository.list == null);
        try h.t.clickText("Browse repository");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("demo/fieldnotes"));
        // One line counts the loaded page, honestly; the charts stay folded.
        try testing.expect(h.t.hasText("1 loaded · 1 open · more on next page"));
        try testing.expect(!h.t.hasText("State split"));
        try testing.expect(h.t.hasText("Polish repository navigation"));
        // No session PR was injected: rows really come from repository results.
        try screenshot(&h, if (dark) "repository-dark" else "repository-light");
        const idle_calls = h.a.engine.sent.items.len;
        h.t.settle(3);
        try testing.expectEqual(idle_calls, h.a.engine.sent.items.len);
        try h.t.clickText("Next");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("Improve repository search"));
        var req = try request(&h);
        defer req.deinit();
        const p = req.value.object.get("params").?.object;
        try testing.expectEqual(@as(i64, 2), p.get("page").?.integer);
        try testing.expectEqualStrings("repo-demo", p.get("expectedRepository").?.string);
        try testing.expect(p.get("targetDeviceId") == null);
        try h.t.clickText("Previous");
        try h.t.clickText("Closed");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("Closed synthetic pull request"));
        try h.t.clickText("Issues");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("Track keyboard navigation"));
        var issue_request = try request(&h);
        defer issue_request.deinit();
        try testing.expectEqualStrings("issues", issue_request.value.object.get("params").?.object.get("kind").?.string);
        for (h.a.engine.sent.items) |frame| {
            var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
            defer parsed.deinit();
            const method = parsed.value.object.get("method").?.string;
            try testing.expect(!std.mem.eql(u8, method, "MergeChangeRequest"));
            try testing.expect(!std.mem.eql(u8, method, "ApplyCheckoutGitAction"));
        }
    }
}

test "repository github browser inspects PR summary code and activity natively" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, &.{ pulls, detail, files, activity });
        defer h.deinit();
        try h.t.clickText("Browse repository");
        try h.t.clickText("Polish repository navigation");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("feature/navigation → main"));
        try testing.expect(h.t.hasText("2 files · +18 / −4"));
        try screenshot(&h, if (dark) "summary-dark" else "summary-light");
        try h.t.clickText("Code");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("src/navigation.zig"));
        try testing.expect(!h.t.hasText(files.files[0].patch.?));
        try h.t.clickText("src/navigation.zig");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("pub const label = \"Repository navigation\";"));
        try screenshot(&h, if (dark) "code-dark" else "code-light");
        try h.t.clickText("assets/navigation.png");
        h.t.settle(0.1);
        try testing.expect(!h.t.hasText("pub const label = \"Repository navigation\";"));
        try testing.expect(h.t.hasText("Patch incomplete; open on GitHub for the full diff."));
        try h.t.clickText("Activity");
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("demo-reviewer · commented"));
        try testing.expect(h.t.hasText(activity.events[1].body.?));
        try screenshot(&h, if (dark) "activity-dark" else "activity-light");
        const calls = h.a.engine.sent.items.len;
        try h.t.clickText("Summary");
        try testing.expectEqual(calls, h.a.engine.sent.items.len);
        try h.t.clickText("Pull requests");
        try testing.expectEqual(calls, h.a.engine.sent.items.len);
        try testing.expect(h.t.hasText("Pull requests"));
        try testing.expect(h.t.hasText("Polish repository navigation"));
    }
}

test "repository github browser opens issue details with activity but no PR code controls" {
    var h: Harness = undefined;
    try setup(&h, true, &.{ pulls, issues, issue_detail, activity });
    defer h.deinit();
    try h.t.clickText("Browse repository");
    try h.t.clickText("Issues");
    try h.t.clickText("Track keyboard navigation");
    try testing.expect(h.t.hasText(issue_detail.detail.?.body));
    try testing.expect(!h.t.hasText("Code"));
    try h.t.clickText("Activity");
    try testing.expect(h.t.hasText("demo-reviewer · commented"));
}

test "repository github browser resets context and ignores late host replies after close" {
    var h: Harness = undefined;
    try setup(&h, true, &.{pulls});
    defer h.deinit();
    flow.show(&h.a);
    const old = h.a.panels.github_repository.pending.?;
    h.a.openChatInTab("b");
    // Focus alone no longer reparents GitHub. An explicit open does.
    try testing.expectEqual(old, h.a.panels.github_repository.pending.?);
    git.open(&h.a, .github);
    flow.show(&h.a);
    const fresh = h.a.panels.github_repository.pending.?;
    try testing.expect(old != fresh);
    var req = try request(&h);
    defer req.deinit();
    const p = req.value.object.get("params").?.object;
    try testing.expectEqualStrings("b", p.get("chatId").?.string);
    try testing.expectEqualStrings("remote", p.get("targetDeviceId").?.string);
    const json = try std.json.Stringify.valueAlloc(testing.allocator, pulls, .{});
    defer testing.allocator.free(json);
    const stale = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"ok\":{s}}}", .{ old, json });
    defer testing.allocator.free(stale);
    try h.a.engine.mux.dispatch(stale);
    try testing.expect(h.a.panels.github_repository.list == null);
    try testing.expectEqual(fresh, h.a.panels.github_repository.pending.?);
    const replacement = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"b","deviceId":"remote","title":"Another checkout","cwd":"/synthetic/replaced","branch":"other","archived":false}]
    , .{});
    defer replacement.deinit();
    try h.a.chats.replace(replacement.value);
    panels.chatsArrived(&h.a);
    const replaced = h.a.panels.github_repository.pending.?;
    try testing.expect(replaced != fresh);
    try testing.expect(!h.a.engine.mux.pending.contains(fresh));
    panels.closeTab(&h.a, h.a.panels.active);
    try testing.expect(!h.a.engine.mux.pending.contains(replaced));
    try testing.expect(h.a.panels.github_repository.target == null);
}

test "repository github presentation renders descriptions as native Markdown" {
    for ([_]bool{ false, true }) |dark| {
        var rich = detail;
        var description = detail.detail.?;
        description.body = "## Readable description\n\nReview **native formatting** without raw Markdown markers.\n\n- Preserve keyboard focus\n- Keep checkout files unchanged\n\n> A synthetic review note.\n\n```zig\nconst ready = true;\n```\n\n| Check | Result |\n| --- | --- |\n| Native UI | Passed |";
        rich.detail = description;
        var h: Harness = undefined;
        try setup(&h, dark, &.{ pulls, rich });
        defer h.deinit();
        try h.t.clickText("Browse repository");
        try h.t.clickText("Polish repository navigation");
        h.t.settle(0.1);
        try screenshot(&h, if (dark) "formatted-summary-dark" else "formatted-summary-light");
        try testing.expect(h.t.hasText("Readable description"));
        try testing.expect(!h.t.hasText(description.body));
        try testing.expect(h.t.hasText("Description"));
        h.t.resize(760, 780);
        h.t.settle(0.2);
        for ([_][]const u8{ description.title, "Readable description", "Description" }) |label| {
            const rect = h.t.findText(label) orelse return error.MissingNarrowDescription;
            try testing.expect(rect.x >= 0 and rect.x + rect.w <= h.t.size.w);
        }
        try screenshot(&h, if (dark) "formatted-summary-narrow-dark" else "formatted-summary-narrow-light");
    }
}

test "repository github list rows keep long titles and metadata inside the card" {
    var long = pulls;
    var entries = [_]flow.Item{pulls.items[0]};
    entries[0].title = "A long synthetic pull request title that wraps across several lines in a narrow repository panel without losing its author or update metadata";
    long.items = &entries;
    var h: Harness = undefined;
    try setup(&h, false, &.{long});
    defer h.deinit();
    try h.t.clickText("Browse repository");
    h.t.resize(760, 780);
    h.t.settle(0.2);
    const title = h.t.findText(entries[0].title) orelse return error.MissingLongTitle;
    const author = containingTextRect(&h, "demo-author · updated ") orelse return error.MissingAuthor;
    try testing.expect(author.y >= title.y + title.h);
    const card = for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (node.interactive and node.style.radius == @import("view_kit.zig").radius_control and r.x <= title.x and r.y <= title.y and r.x + r.w >= title.x + title.w) break r;
    } else return error.MissingRepositoryCard;
    try testing.expect(author.y + author.h < card.y + card.h);
    try screenshot(&h, "repository-long-title-narrow");
}

test "repository github surface plus opens the surface picker instead of a chat tab" {
    var h: Harness = undefined;
    try setup(&h, false, &.{pulls});
    defer h.deinit();
    const tabs_before = h.a.tabs.items.items.len;
    const title = topTextRect(&h, "GitHub") orelse return error.MissingGitHubTab;
    h.t.moveTo(title.x + title.w / 2, title.y + title.h / 2);
    h.t.settle(0.1);
    var plus: ?@import("nanoui").ui.Rect = null;
    for (h.t.ctx.nodes.items) |node| {
        const r = node.rect;
        if (node.interactive and r.y < 38 and r.x > title.x + title.w and r.w == 18 and r.h == 18) {
            if (plus == null or r.x < plus.?.x) plus = r;
        }
    }
    const target = plus orelse return error.MissingSurfacePlus;
    h.t.click(target.x + target.w / 2, target.y + target.h / 2);
    h.t.settle(0.1);
    try testing.expectEqual(tabs_before, h.a.tabs.items.items.len);
    try testing.expect(h.t.hasText("Git history"));
    try testing.expect(h.t.hasText("Browser"));
    try testing.expectEqualStrings("a", h.a.selected.?);
}

test "repository github session empty state does not invent an authentication failure" {
    var h: Harness = undefined;
    try setup(&h, false, &.{pulls});
    defer h.deinit();
    try testing.expect(h.t.hasText("No session-linked pull requests"));
    try testing.expect(!h.t.hasText("No session pull request is available. The host needs gh installed and signed in to GitHub."));
    try h.t.clickText("Browse repository");
    try testing.expect(h.t.hasText("Polish repository navigation"));
}

test "repository github browser masks raw errors rejects changed repo replies and unsafe URLs" {
    var h: Harness = undefined;
    try setup(&h, true, &.{pulls});
    defer h.deinit();
    try h.t.clickText("Browse repository");
    flow.load(&h.a, .pulls, 2);
    const id = h.a.panels.github_repository.pending.?;
    const err = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"err\":\"private provider output\"}}", .{id});
    defer testing.allocator.free(err);
    try h.a.engine.mux.dispatch(err);
    h.t.settle(0.1);
    try testing.expect(h.a.panels.github_repository.error_text != null);
    try testing.expect(!h.t.hasText("private provider output"));
    flow.refresh(&h.a);
    _ = h.a.engine.pump();
    try testing.expect(h.a.panels.github_repository.error_text == null);
    flow.load(&h.a, .pulls, 2);
    var changed = pulls2;
    changed.repository.key = "another-repository";
    const changed_json = try std.json.Stringify.valueAlloc(testing.allocator, changed, .{});
    defer testing.allocator.free(changed_json);
    const changed_frame = try std.fmt.allocPrint(testing.allocator, "{{\"id\":{d},\"ok\":{s}}}", .{ h.a.panels.github_repository.pending.?, changed_json });
    defer testing.allocator.free(changed_frame);
    try h.a.engine.mux.dispatch(changed_frame);
    try testing.expect(h.a.panels.github_repository.error_text != null);
    try testing.expectEqualStrings("repo-demo", h.a.panels.github_repository.repository().?.key);
    var unsafe = repo;
    unsafe.owner = "../escape";
    try testing.expectError(error.InvalidGitHubURL, flow.itemUrl(testing.allocator, unsafe, 42, true));
    unsafe = repo;
    unsafe.host = "untrusted.invalid";
    try testing.expectError(error.InvalidGitHubURL, flow.itemUrl(testing.allocator, unsafe, 42, true));
    const url = try flow.itemUrl(testing.allocator, repo, 42, true);
    defer testing.allocator.free(url);
    try testing.expectEqualStrings("https://github.com/demo/fieldnotes/pull/42", url);
}

const review_line = "pub const message = \"Keep long source lines intact while reviewing repository changes, without turning one source line into a paragraph.\";";
const review_files: flow.Page = .{ .repository = repo, .kind = .files, .files = &.{
    .{ .filename = "src/navigation.zig", .status = "modified", .additions = 2, .deletions = 1, .patch = "@@ -40,2 +40,3 @@ fn render() {\n const stable = true;\n-pub const label = \"Old navigation\";\n+pub const label = \"Repository navigation\";\n+" ++ review_line },
    .{ .filename = "assets/navigation.png", .previousFilename = "assets/old-navigation.png", .status = "renamed", .additions = 0, .deletions = 0, .patchTruncated = true },
    .{ .filename = "src/keyboard.zig", .status = "added", .additions = 1, .deletions = 0, .patch = "@@ -0,0 +1 @@\n+pub const focus_retained = true;" },
} };

test "github code review uses numbered colored source rows instead of wrapped patch prose" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, &.{ pulls, detail, review_files });
        defer h.deinit();
        try h.t.clickText("Browse repository");
        try h.t.clickText("Polish repository navigation");
        try h.t.clickText("Code");
        h.a.view.strip.expanded = .host;
        h.t.resize(660, 860);
        h.t.settle(0.2);
        try h.t.clickText("src/navigation.zig");
        h.t.settle(0.2);
        try screenshot(&h, if (dark) "code-review-dark" else "code-review-light");
        try testing.expect(h.t.hasText(review_line));
        try testing.expect(h.t.hasText("pub const label = \"Old navigation\";"));
        try testing.expect(h.t.hasText("40"));
        try testing.expect(h.t.hasText("42"));
        const code = textRect(&h, review_line) orelse return error.MissingSourceLine;
        try testing.expect(code.h <= 24);
        const header = textRect(&h, "src/navigation.zig").?;
        const viewport = for (h.t.ctx.nodes.items) |node| {
            if (node.style.scroll_x and node.rect.y <= code.y and node.rect.y + node.rect.h >= code.y + code.h) break node.rect;
        } else return error.MissingHorizontalDiffViewport;
        h.t.hscroll(viewport.x + viewport.w / 2, code.y + code.h / 2, -140);
        h.t.settle(0.2);
        try testing.expect(textRect(&h, review_line).?.x < code.x - 50);
        try testing.expectEqual(header.x, textRect(&h, "src/navigation.zig").?.x);
        const calls = try githubCalls(&h);
        try h.t.clickText("src/keyboard.zig");
        h.t.settle(0.2);
        try testing.expect(!h.t.hasText(review_line));
        try testing.expect(h.t.hasText("pub const focus_retained = true;"));
        try h.t.clickText("assets/navigation.png");
        h.t.settle(0.2);
        try testing.expect(h.t.hasText("Previously: assets/old-navigation.png"));
        try testing.expect(h.t.hasText("Patch incomplete; open on GitHub for the full diff."));
        try testing.expect(h.t.hasText("Patch not supplied by GitHub (binary, large or omitted)."));
        try testing.expectEqual(calls, try githubCalls(&h));
    }
}

test "repository github analytics dashboard renders overview charts and filters client side without extra RPCs" {
    const dashboard_items = [_]flow.Item{
        .{ .number = 156, .title = "Starred named operators and gathered equations fall back", .url = "https://github.com/demo/fieldnotes/issues/156", .state = "open", .author = "lin", .updatedAt = "2026-11-24", .createdAt = "2026-11-24", .labels = &.{"math"} },
        .{ .number = 155, .title = "A dollar price steals the opener of a later equation", .url = "https://github.com/demo/fieldnotes/issues/155", .state = "open", .author = "lin", .updatedAt = "2026-11-24", .createdAt = "2026-11-24", .labels = &.{"math"} },
        .{ .number = 153, .title = "An unmatched math opener disables later complete math", .url = "https://github.com/demo/fieldnotes/issues/153", .state = "open", .author = "lin", .updatedAt = "2026-11-24", .createdAt = "2026-11-24", .labels = &.{"math"} },
        .{ .number = 150, .title = "Unsaved edits in other panes block blank pane reuse", .url = "https://github.com/demo/fieldnotes/issues/150", .state = "open", .author = "ada", .updatedAt = "2026-11-23", .createdAt = "2026-11-23", .labels = &.{"splits"} },
        .{ .number = 149, .title = "Returning to a parked split restores wrong model pick", .url = "https://github.com/demo/fieldnotes/issues/149", .state = "open", .author = "ada", .updatedAt = "2026-11-23", .createdAt = "2026-11-23", .labels = &.{"splits"} },
        .{ .number = 143, .title = "Accepted slash commands have no composer highlight", .url = "https://github.com/demo/fieldnotes/issues/143", .state = "closed", .author = "sam", .updatedAt = "2026-11-22", .createdAt = "2026-11-22", .labels = &.{"composer"} },
        .{ .number = 138, .title = "Session reveal jumps to a parked duplicate", .url = "https://github.com/demo/fieldnotes/issues/138", .state = "closed", .author = "ada", .updatedAt = "2026-11-22", .createdAt = "2026-11-21", .labels = &.{"splits"} },
        .{ .number = 128, .title = "Explicit spacing around binary operators falls back", .url = "https://github.com/demo/fieldnotes/issues/128", .state = "closed", .author = "lin", .updatedAt = "2026-11-21", .createdAt = "2026-11-20", .labels = &.{"math"} },
        .{ .number = 124, .title = "Thin space after boxed math triggers literal fallback", .url = "https://github.com/demo/fieldnotes/issues/124", .state = "closed", .author = "lin", .updatedAt = "2026-11-21", .createdAt = "2026-11-20", .labels = &.{"math"} },
        .{ .number = 119, .title = "Appearance font controls do nothing in Settings", .url = "https://github.com/demo/fieldnotes/issues/119", .state = "closed", .author = "kai", .updatedAt = "2026-11-20", .createdAt = "2026-11-19", .labels = &.{"settings"} },
        .{ .number = 116, .title = "Scroll to bottom button hops sideways in narrow panes", .url = "https://github.com/demo/fieldnotes/issues/116", .state = "closed", .author = "sam", .updatedAt = "2026-11-20", .createdAt = "2026-11-19", .labels = &.{"composer"} },
        .{ .number = 114, .title = "Dragging transcript scrollbar thumb fails to scroll chat", .url = "https://github.com/demo/fieldnotes/issues/114", .state = "closed", .author = "sam", .updatedAt = "2026-11-19", .createdAt = "2026-11-19", .labels = &.{"composer"} },
    };
    const dashboard_page: flow.Page = .{
        .repository = repo,
        .kind = .issues,
        .page = 1,
        .hasNextPage = false,
        .items = &dashboard_items,
    };

    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try setup(&h, dark, &.{ pulls, dashboard_page });
        defer h.deinit();
        try h.t.clickText("Browse repository");
        try h.t.clickText("Issues");
        h.t.settle(0.1);

        // Split pane view (~500px host width): one summary line, charts folded.
        h.t.resize(1120, 760);
        h.t.settle(0.1);
        try testing.expect(h.t.hasText("12 loaded · 5 open · 7 closed"));
        try testing.expect(!h.t.hasText("State split"));
        try h.t.clickText("Show charts");
        h.t.settle(0.1);
        try testing.expect(h.a.settings.get(.github_charts_expanded));
        try testing.expect(h.t.hasText("State split"));
        try testing.expect(h.t.hasText("By label"));
        try testing.expect(h.t.hasText("Recent activity"));
        try testing.expect(h.t.hasText("Hide charts"));
        if (dark) try screenshot(&h, "dashboard-split-dark");

        // Expanded wide view (~900px host width)
        h.a.view.strip.expanded = .host;
        h.t.resize(1120, 760);
        h.t.settle(0.1);
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => {
                try testing.expect(node.rect.x >= -0.5);
                try testing.expect(node.rect.x + node.rect.w <= h.t.size.w + 0.5);
            },
            else => {},
        };
        try screenshot(&h, if (dark) "dashboard-wide-dark" else "dashboard-wide-light");

        if (dark) {
            const calls_before = try githubCalls(&h);
            // Click the "math" label bar in By Label -> filters client-side with 0 extra RPCs.
            try h.t.clickText("math");
            h.t.settle(0.1);
            try testing.expectEqual(calls_before, try githubCalls(&h));
            try testing.expect(h.t.hasText("Showing 5 of 12 (label: math)"));
            try testing.expect(h.t.hasText("Starred named operators and gathered equations fall back"));
            try testing.expect(!h.t.hasText("Unsaved edits in other panes block blank pane reuse"));

            // Click State Split "Open" legend row -> combines with label filter (`open` AND `math`).
            const open_legend = try labeledControl(&h, "Filter state: Open");
            h.t.ctx.focus = open_legend;
            h.t.key(.enter);
            h.t.settle(0.1);
            try testing.expectEqual(calls_before, try githubCalls(&h));
            try testing.expect(h.t.hasText("Showing 3 of 12 (state: open · math)"));

            // Reset filter restores all 12 items without touching RPCs.
            try h.t.clickText("Clear filter");
            h.t.settle(0.1);
            try testing.expectEqual(calls_before, try githubCalls(&h));
            try testing.expect(!h.t.hasText("Clear filter"));
            try testing.expect(h.t.hasText("Unsaved edits in other panes block blank pane reuse"));
        }
    }
}

test "pr navigation a slow review identifies the chosen pull before its details arrive" {
    var h: Harness = undefined;
    try setup(&h, true, &.{ pulls, detail });
    defer h.deinit();
    try h.t.clickText("Browse repository");
    h.a.engine.hold = true;
    try h.t.clickText(pulls.items[0].title);
    h.t.settle(0.2);
    const s = &h.a.panels.github_repository;
    try testing.expect(s.pending != null and s.details == null);
    try testing.expect(h.t.hasText("Summary"));
    try screenshot(&h, "loading-review");
    try testing.expect(h.t.hasText(pulls.items[0].title));
    try testing.expect(h.t.containsText("#42"));
    try testing.expect(!h.t.containsText("Make repository navigation clearer."));
    for (h.a.engine.held.items) |reply| try h.a.engine.mux.dispatch(reply);
    h.t.settle(0.2);
    try testing.expect(h.t.containsText("Make repository navigation clearer."));
}

test "pr navigation Back cancels an outstanding review and ignores its late reply" {
    var h: Harness = undefined;
    try setup(&h, true, &.{ pulls, detail });
    defer h.deinit();
    try h.t.clickText("Browse repository");
    h.a.engine.hold = true;
    try h.t.clickText(pulls.items[0].title);
    h.t.settle(0.2);
    const s = &h.a.panels.github_repository;
    const id = s.pending orelse return error.MissingPendingReview;
    try h.t.clickText("Pull requests");
    h.t.settle(0.2);
    try testing.expect(!h.a.engine.mux.pending.contains(id));
    for (h.a.engine.held.items) |reply| try h.a.engine.mux.dispatch(reply);
    h.t.settle(0.2);
    try testing.expect(s.pending == null and s.number == null);
    try testing.expectEqual(flow.Kind.pulls, s.kind);
    try testing.expect(h.t.hasText("1 loaded · 1 open · more on next page"));
    try testing.expect(!h.t.hasText("Summary"));
    try testing.expectEqual(@as(usize, 2), try githubCalls(&h));
}

test "pr navigation Back restores the filtered list at the row being read" {
    var rows: [20]flow.Item = @splat(pulls.items[0]);
    for (&rows, 0..) |*row, ix| {
        row.number = ix + 1;
        row.title = "Other changes";
    }
    rows[8] = pulls.items[0];
    var h: Harness = undefined;
    try setup(&h, true, &.{ .{ .repository = repo, .kind = .pulls, .items = &rows }, detail });
    defer h.deinit();
    try h.t.clickText("Browse repository");
    flow.toggleAuthorFilter(&h.a, "demo-author");
    h.t.settle(0.2);
    const title = rows[8].title;
    const initial = h.t.findText(title) orelse return error.MissingListRow;
    h.t.scroll(initial.x + 10, 350, -360);
    h.t.settle(0.5);
    const reading = h.t.findText(title) orelse return error.MissingScrolledRow;
    try testing.expect(reading.y < initial.y - 100);
    try h.t.clickText(title);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Summary"));
    try h.t.clickText("Pull requests");
    h.t.settle(0.5);
    const restored = h.t.findText(title) orelse return error.MissingRestoredRow;
    try testing.expectApproxEqAbs(reading.y, restored.y, 1);
    try testing.expectEqualStrings("demo-author", h.a.panels.github_repository.author_filter.?);
    try testing.expectEqual(@as(usize, 2), try githubCalls(&h));
}

test "pr navigation a modified list click opens the selected pull externally without losing the list" {
    const browser = @import("app_browser.zig");
    const Capture = struct {
        var count: usize = 0;
        fn open(url: []const u8) bool {
            if (!std.mem.eql(u8, pulls.items[0].url, url)) return false;
            count += 1;
            return true;
        }
    };
    const saved = browser.open_external_url;
    browser.open_external_url = Capture.open;
    defer browser.open_external_url = saved;
    Capture.count = 0;
    var h: Harness = undefined;
    try setup(&h, true, &.{pulls});
    defer h.deinit();
    try h.t.clickText("Browse repository");
    h.t.settle(0.2);
    flow.toggleAuthorFilter(&h.a, "demo-author");
    h.t.settle(0.2);
    h.t.setMods(.{ .shift = true });
    try h.t.clickText(pulls.items[0].title);
    h.t.settle(0.2);
    const s = &h.a.panels.github_repository;
    try testing.expectEqual(@as(usize, 1), Capture.count);
    try testing.expectEqual(@as(usize, 1), try githubCalls(&h));
    try testing.expect(s.number == null and s.kind == .pulls);
    try testing.expectEqualStrings("demo-author", s.author_filter.?);
}
