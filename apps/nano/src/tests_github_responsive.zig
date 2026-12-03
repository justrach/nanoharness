//! Direct, offscreen GitHub fixtures: dimensions here are the actual pane,
//! deliberately unrelated to the workspace's cached host width.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const flow = @import("app_github_repository.zig");
const github = @import("view_github_repository.zig");
const theme = @import("theme.zig");
const display = @import("github_display.zig");

const repo: flow.Repository = .{
    .key = "responsive-demo",
    .host = "github.com",
    .owner = "synthetic-navigation-team",
    .name = "a-repository-with-a-deliberately-long-name",
    .url = "https://github.com/synthetic-navigation-team/a-repository-with-a-deliberately-long-name",
};
const title = "Keep a deliberately long synthetic pull request title readable beside its conversation without clipping repository navigation, author metadata, or the pagination controls";
const author = "synthetic-review-team-navigation-bot";
const list_page: flow.Page = .{
    .repository = repo,
    .kind = .pulls,
    .page = 2,
    .hasNextPage = true,
    .items = &.{.{ .number = 42, .title = title, .url = "https://github.com/demo/project/pull/42", .state = "open", .author = author, .updatedAt = "2026-11-13" }},
};
const detail_page: flow.Page = .{
    .repository = repo,
    .kind = .pull,
    .detail = .{
        .number = 42,
        .title = title,
        .url = "https://github.com/demo/project/pull/42",
        .state = "open",
        .author = author,
        .createdAt = "2026-11-12",
        .updatedAt = "2026-11-13",
        .body = "A synthetic description that remains reachable by scrolling.",
        .headRef = "feature/synthetic-responsive-repository-controls-and-long-branch-name",
        .baseRef = "main",
        .changedFiles = 123456,
        .additions = 987654321,
        .deletions = 123456789,
    },
};

const Fixture = struct {
    a: App,
    t: ui.Tester,

    fn init(f: *Fixture, width: f32, height: f32, page: flow.Page) !void {
        theme.registerFonts();
        f.a = .init(testing.allocator, testing.io, 1);
        errdefer f.a.deinit();
        f.a.offscreen = true;
        f.a.dark = true;
        // A stale/wider host measurement must not affect this local pane.
        f.a.view.chrome.host_width = 1400;
        const chats = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\[ {"id":"responsive-chat","deviceId":"local","title":"Synthetic navigation","cwd":"/synthetic/responsive","branch":"main","archived":false} ]
        , .{});
        defer chats.deinit();
        try f.a.chats.replace(chats.value);
        f.a.openChat("responsive-chat", null);
        f.a.panels.github_repository.list = try snapshot(list_page);
        if (page.kind != .pulls) {
            f.a.panels.github_repository.details = try snapshot(detail_page);
            f.a.panels.github_repository.number = 42;
            if (page.kind != .pull) f.a.panels.github_repository.content = try snapshot(page);
        }
        f.a.panels.github_repository.kind = page.kind;
        var next = page;
        next.page = 3;
        next.hasNextPage = false;
        const scene = try std.json.Stringify.valueAlloc(testing.allocator, .{ .BrowseCheckoutGitHub = .{ .@"$seq" = .{ next, page } } }, .{});
        defer testing.allocator.free(scene);
        f.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
        f.a.engine.state = .connected;
        try f.t.init(testing.allocator, .init(f, draw), .{ .width = width, .height = height, .dark = true });
        f.t.settle(0.1);
    }
    fn deinit(f: *Fixture) void {
        f.t.deinit();
        f.a.deinit();
    }
    fn draw(f: *Fixture, c: *ui.Context) void {
        _ = f.a.engine.pump();
        const root = ui.div(c).column().sizeFull();
        defer root.end();
        github.view(c, &f.a, theme.colors(f.a.dark orelse true));
    }
    fn text(f: *Fixture, label: []const u8) !ui.Rect {
        return f.t.findText(label) orelse error.MissingResponsiveText;
    }
    fn inViewport(f: *Fixture, rect: ui.Rect) !void {
        try testing.expect(rect.w > 0 and rect.h > 0);
        try testing.expect(rect.x >= -0.5 and rect.x + rect.w <= f.t.size.w + 0.5);
        try testing.expect(rect.y >= -0.5 and rect.y + rect.h <= f.t.size.h + 0.5);
    }
    fn containing(f: *Fixture, needle: []const u8) !ui.Rect {
        for (f.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.indexOf(u8, tx.str, needle) != null) return node.rect,
            else => {},
        };
        return error.MissingResponsiveText;
    }
    fn control(f: *Fixture, label: []const u8) !void {
        for (f.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, label)) {
                const parent = f.t.ctx.node(node.parent);
                try testing.expect(parent.interactive);
                try f.inViewport(parent.rect);
                try f.inViewport(node.rect);
                return;
            },
            else => {},
        };
        return error.MissingResponsiveControl;
    }
    fn horizontalTextBounds(f: *Fixture) !void {
        for (f.t.ctx.nodes.items) |node| switch (node.content) {
            .text => {
                try testing.expect(node.rect.x >= -0.5);
                try testing.expect(node.rect.x + node.rect.w <= f.t.size.w + 0.5);
            },
            else => {},
        };
    }
    fn wraps(f: *Fixture, label: []const u8) !void {
        for (f.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, label)) {
                try testing.expect(tx.lines.len > 1);
                return;
            },
            else => {},
        };
        return error.MissingWrappedText;
    }
};
fn snapshot(page: flow.Page) !flow.Snapshot {
    const json = try std.json.Stringify.valueAlloc(testing.allocator, page, .{});
    defer testing.allocator.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, json, .{});
    defer parsed.deinit();
    return flow.Snapshot.parse(testing.allocator, parsed.value);
}

fn pagination(f: *Fixture) !void {
    try f.control("Previous");
    try f.control("Next");
    try f.inViewport(try f.text("Page 2"));
    try f.t.clickText("Next");
    f.t.settle(0.1);
    try testing.expectEqual(@as(usize, 3), f.a.panels.github_repository.current().?.page);
    try f.control("Previous");
    try f.inViewport(try f.text("Page 3"));
    try f.t.clickText("Previous");
    f.t.settle(0.1);
    try testing.expectEqual(@as(usize, 2), f.a.panels.github_repository.current().?.page);
}

test "github responsive list keeps headers filters wrapped titles and clickable pagination inside 280 360 520 panes" {
    for ([_]f32{ 280, 360, 520 }) |width| {
        var f: Fixture = undefined;
        try f.init(width, 620, list_page);
        defer f.deinit();
        for ([_][]const u8{ "Session PRs", "Refresh", "Pull requests", "Issues", "Open", "Closed", "All" }) |label| try f.control(label);
        try f.horizontalTextBounds();
        try f.wraps(title);
        const title_rect = try f.text(title);
        const metadata = try f.containing(author ++ " · updated ");
        try testing.expect(metadata.y >= title_rect.y + title_rect.h);
        try f.inViewport(metadata);
        try pagination(&f);
    }
}

test "github responsive detail wraps title branches metadata and retains narrow section controls" {
    for ([_]f32{ 280, 360, 520 }) |width| {
        var f: Fixture = undefined;
        try f.init(width, 760, detail_page);
        defer f.deinit();
        for ([_][]const u8{ "Session PRs", "Refresh", "Pull requests", "Open on GitHub", "Summary", "Code", "Activity" }) |label| try f.control(label);
        try f.horizontalTextBounds();
        try f.wraps(title);
        const title_rect = try f.text(title);
        const metadata = try f.containing(author ++ " · opened ");
        try testing.expect(metadata.y >= title_rect.y + title_rect.h);
        try f.inViewport(metadata);
    }
}

test "github responsive file headers separate filename and counts without losing expansion or pagination" {
    const files_page: flow.Page = .{ .repository = repo, .kind = .files, .page = 2, .hasNextPage = true, .files = &.{.{ .filename = "src/navigation.zig", .status = "modified", .additions = 987654321, .deletions = 123456789 }} };
    for ([_]f32{ 280, 360, 520 }) |width| {
        var f: Fixture = undefined;
        try f.init(width, 760, files_page);
        defer f.deinit();
        try f.horizontalTextBounds();
        const filename = try f.text("src/navigation.zig");
        // The counts are one wrapping text (`display.fileCounts`).
        const counts = try f.text("+987654321 −123456789");
        try f.inViewport(filename);
        try f.inViewport(counts);
        try testing.expect(counts.y >= filename.y + filename.h);
        try f.t.clickText("src/navigation.zig");
        f.t.settle(0.1);
        try testing.expectEqual(@as(?usize, 0), f.a.panels.github_repository.expanded_file);
        try testing.expect(f.t.hasText("Patch not supplied by GitHub (binary, large or omitted)."));
        try pagination(&f);
    }
}

test "github responsive short list and activity panes reserve clickable pagination below scrolling headers" {
    const activity_page: flow.Page = .{ .repository = repo, .kind = .activity, .page = 2, .hasNextPage = true, .events = &.{.{ .id = "synthetic-comment", .event = "commented", .author = author, .createdAt = "2026-11-13", .body = "A synthetic review comment." }} };
    for ([_]f32{ 280, 360, 520 }) |width| {
        for ([_]flow.Page{ list_page, activity_page }) |page| {
            var f: Fixture = undefined;
            try f.init(width, 180, page);
            defer f.deinit();
            try f.control("Session PRs");
            try f.control("Refresh");
            try pagination(&f);
            // Detail content taller than the viewport scrolls instead of
            // displacing the footer. Section navigation remains reachable.
            if (page.kind == .activity) {
                const section = try f.text("Activity");
                f.t.scroll(width / 2, 95, 90 - section.y);
                f.t.settle(0.2);
                try f.control("Activity");
                try f.control("Previous");
                try f.control("Next");
            }
        }
    }
}

test "github activity hides pagination footer on single-page timelines and keeps it for multi-page timelines" {
    const single_activity: flow.Page = .{
        .repository = repo,
        .kind = .activity,
        .page = 1,
        .hasNextPage = false,
        .events = &.{
            .{ .id = "synthetic-event-1", .event = "commented", .author = "demo-reviewer", .createdAt = "2026-11-12", .body = "First synthetic timeline note." },
            .{ .id = "synthetic-event-2", .event = "committed", .author = author, .createdAt = "2026-11-13", .body = "Follow-up synthetic commit event." },
        },
    };
    {
        var f: Fixture = undefined;
        try f.init(520, 620, single_activity);
        defer f.deinit();
        if (std.c.getenv("NANO_GITHUB_ACTIVITY_SNAP")) |path| {
            try f.t.screenshot(std.mem.span(path));
        }
        try testing.expect(f.t.hasText("First synthetic timeline note."));
        try testing.expect(!f.t.hasText("Previous"));
        try testing.expect(!f.t.hasText("Page 1"));
        try testing.expect(!f.t.hasText("Next"));
    }

    // Multi-page page 1 keeps pagination visible (Next active, Previous disabled).
    const multi_first: flow.Page = .{
        .repository = repo,
        .kind = .activity,
        .page = 1,
        .hasNextPage = true,
        .events = single_activity.events,
    };
    {
        var f: Fixture = undefined;
        try f.init(520, 620, multi_first);
        defer f.deinit();
        try f.inViewport(try f.text("Previous"));
        try f.inViewport(try f.text("Page 1"));
        try f.control("Next");
    }

    // Multi-page last page keeps pagination so Previous remains clickable.
    const multi_last: flow.Page = .{
        .repository = repo,
        .kind = .activity,
        .page = 2,
        .hasNextPage = false,
        .events = single_activity.events,
    };
    {
        var f: Fixture = undefined;
        try f.init(520, 620, multi_last);
        defer f.deinit();
        f.a.engine.scene.?.deinit();
        const scene = try std.json.Stringify.valueAlloc(testing.allocator, .{ .BrowseCheckoutGitHub = .{ .@"$seq" = .{multi_first} } }, .{});
        defer testing.allocator.free(scene);
        f.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, scene, .{});
        try f.control("Previous");
        try f.inViewport(try f.text("Page 2"));
        try f.inViewport(try f.text("Next"));
        try f.t.clickText("Previous");
        f.t.settle(0.1);
        try testing.expectEqual(@as(usize, 1), f.a.panels.github_repository.current().?.page);
    }
}

test "github showPagination shows only when there is another page to turn to" {
    try testing.expect(!github.showPagination(.pull, .{ .repository = repo, .kind = .pull, .page = 1, .hasNextPage = false }));
    try testing.expect(!github.showPagination(.issue, .{ .repository = repo, .kind = .issue, .page = 1, .hasNextPage = false }));
    try testing.expect(!github.showPagination(.activity, .{ .repository = repo, .kind = .activity, .page = 1, .hasNextPage = false }));
    try testing.expect(github.showPagination(.activity, .{ .repository = repo, .kind = .activity, .page = 1, .hasNextPage = true }));
    try testing.expect(github.showPagination(.activity, .{ .repository = repo, .kind = .activity, .page = 2, .hasNextPage = false }));
    try testing.expect(github.showPagination(.activity, .{ .repository = repo, .kind = .activity, .page = 2, .hasNextPage = true }));
    // An empty or single-page list has nothing to turn to.
    try testing.expect(!github.showPagination(.pulls, .{ .repository = repo, .kind = .pulls, .page = 1, .hasNextPage = false }));
    try testing.expect(!github.showPagination(.issues, .{ .repository = repo, .kind = .issues, .page = 1, .hasNextPage = false }));
    try testing.expect(!github.showPagination(.files, .{ .repository = repo, .kind = .files, .page = 1, .hasNextPage = false }));
    try testing.expect(github.showPagination(.pulls, .{ .repository = repo, .kind = .pulls, .page = 1, .hasNextPage = true }));
    try testing.expect(github.showPagination(.issues, .{ .repository = repo, .kind = .issues, .page = 2, .hasNextPage = false }));
    try testing.expect(github.showPagination(.files, .{ .repository = repo, .kind = .files, .page = 2, .hasNextPage = true }));
}

test "github detail counts wrap rather than run past a pane a few points narrower than they are" {
    // "123456 files · +987654321 / −123456789" is about 250 points wide:
    // one line at 280 here, and already past 280 with Windows' metrics.
    const files_page: flow.Page = .{ .repository = repo, .kind = .files, .page = 2, .hasNextPage = true, .files = &.{.{ .filename = "src/navigation.zig", .status = "modified", .additions = 987654321, .deletions = 123456789 }} };
    for ([_]f32{ 260, 270 }) |width| {
        for ([_]flow.Page{ detail_page, files_page }) |page| {
            var f: Fixture = undefined;
            try f.init(width, 760, page);
            defer f.deinit();
            try f.horizontalTextBounds();
            try f.inViewport(try f.containing("123456 files"));
        }
    }
}

test "github file counts wrap inside a narrow pane rather than run past it beside the status chip" {
    // A file's "+987654321 −123456789" beside its status chip is wider than
    // the card at these widths with any platform's metrics; the counts break
    // onto further lines instead of running past the pane.
    const files_page: flow.Page = .{ .repository = repo, .kind = .files, .page = 2, .hasNextPage = true, .files = &.{.{ .filename = "src/navigation.zig", .status = "modified", .additions = 987654321, .deletions = 123456789 }} };
    for ([_]f32{ 200, 220, 240 }) |width| {
        var f: Fixture = undefined;
        try f.init(width, 760, files_page);
        defer f.deinit();
        var seen = false;
        for (f.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| if (std.mem.indexOf(u8, tx.str, "987654321") != null or std.mem.indexOf(u8, tx.str, "123456789") != null) {
                seen = true;
                try testing.expect(node.rect.x >= -0.5);
                try testing.expect(node.rect.x + node.rect.w <= width + 0.5);
            },
            else => {},
        };
        try testing.expect(seen);
    }
}

test "github fileCounts drops a zero and marks where each count sits" {
    var buf: [48]u8 = undefined;
    const both = display.fileCounts(&buf, 342, 57);
    try testing.expectEqualStrings("+342 −57", both.text);
    try testing.expectEqualStrings("+342", both.text[both.additions.?[0]..both.additions.?[1]]);
    try testing.expectEqualStrings("−57", both.text[both.deletions.?[0]..both.deletions.?[1]]);

    const added = display.fileCounts(&buf, 12, 0);
    try testing.expectEqualStrings("+12", added.text);
    try testing.expect(added.deletions == null);

    const removed = display.fileCounts(&buf, 0, 9);
    try testing.expectEqualStrings("−9", removed.text);
    try testing.expect(removed.additions == null);

    // A file with no counts still shows one.
    const none = display.fileCounts(&buf, 0, 0);
    try testing.expectEqualStrings("+0", none.text);

    const widest = display.fileCounts(&buf, std.math.maxInt(u64), std.math.maxInt(u64));
    try testing.expectEqualStrings("+18446744073709551615 −18446744073709551615", widest.text);
}
