//! Synthetic regressions verifying that the active conversation card and Zen
//! footer clearly communicate what session is active and which project/branch/host
//! it runs in — across crowded top tab bars, split panes, and chrome-free full screen.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const chrome = @import("panel_chrome.zig");
const S = ui.Shortcut;
const testing = std.testing;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.device_id = try testing.allocator.dupe(u8, "studio");
        try replace(&h.a.devices,
            \\[{"id":"studio","name":"Studio Mac"},{"id":"builder","name":"Build box"}]
        );
        try replace(&h.a.spaces,
            \\[{"id":"fieldnotes","deviceId":"studio","name":"fieldnotes","path":"/work/fieldnotes","gitDetected":true},
            \\ {"id":"harbor","deviceId":"builder","name":"harbor","path":"/work/harbor","gitDetected":true},
            \\ {"id":"sketches","deviceId":"studio","name":"sketches","path":"/work/sketches","gitDetected":false}]
        );
        try replace(&h.a.chats,
            \\[{"id":"cedar","deviceId":"studio","title":"Cedar layout audit for desktop shell","spaceId":"fieldnotes","cwd":"/work/fieldnotes/.graff/worktrees/cedar-wt","branch":"feat/context-bar","archived":false,"lastMessageAt":"2026-11-24T06:00:00Z"},
            \\ {"id":"rowan","deviceId":"builder","title":"Rowan palette review","spaceId":"harbor","cwd":"/work/harbor","branch":"main","archived":false,"lastMessageAt":"2026-11-24T05:50:00Z"},
            \\ {"id":"birch","deviceId":"studio","title":"Birch onboarding polish","spaceId":"fieldnotes","cwd":"/work/fieldnotes","branch":"fix/onboarding","archived":false,"lastMessageAt":"2026-11-24T05:40:00Z"},
            \\ {"id":"maple","deviceId":"studio","title":"Maple composer alignment","spaceId":"fieldnotes","cwd":"/work/fieldnotes","branch":"feat/composer","archived":false,"lastMessageAt":"2026-11-24T05:30:00Z"},
            \\ {"id":"alder","deviceId":"studio","title":"Alder scroll follow-up","spaceId":"harbor","cwd":"/work/harbor","branch":"feat/scroll","archived":false,"lastMessageAt":"2026-11-24T05:20:00Z"},
            \\ {"id":"willow","deviceId":"studio","title":"Willow attachment strip","spaceId":"fieldnotes","cwd":"/work/fieldnotes","branch":"feat/attachments","archived":false,"lastMessageAt":"2026-11-24T05:10:00Z"},
            \\ {"id":"note","deviceId":"studio","title":"Plain studio sketch","spaceId":"sketches","cwd":"/work/sketches","branch":"main","archived":false,"lastMessageAt":"2026-11-24T05:00:00Z"},
            \\ {"id":"reading","deviceId":"builder","title":"Reading lists","spaceId":"harbor","cwd":"/work/harbor","branch":"main","archived":false,"lastMessageAt":"2026-11-24T04:55:00Z"}]
        );
        h.a.openChat("cedar", null);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = dark });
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

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

fn seedTranscript(h: *Harness) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"reset":[
        \\ {"id":"m1","role":"user","parts":[{"kind":"text","text":"Keep full project, chat title, and branch context visible inside the card even with 6 tabs or full screen."}]},
        \\ {"id":"m2","role":"assistant","parts":[{"kind":"text","text":"The quiet 32pt session header displays the project folder, full conversation title, and git branch at the top of the card, while Zen footer fills in the matching project + branch breadcrumb beside the composer."}]}
        \\]}
    , .{});
    defer parsed.deinit();
    try h.a.transcript.apply(parsed.value);
}

test "Zen active tab shows a fitting chat title once and keeps project branch and host context" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.newWorkspaceSession();
    h.a.openChat("reading", null);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);
    h.t.settle(1);

    // The second tab has room for its name. The first needs the full title
    // in the header. Switching in either direction must work on frame one.
    for ([_]usize{ 1, 0, 1 }) |ix| {
        h.a.showTab(ix);
        h.t.frame();
        const title = if (ix == 1) "Reading lists" else "Cedar layout audit for desktop shell";
        const top = h.a.view.chrome.y;
        var tab_titles: usize = 0;
        var header_titles: usize = 0;
        var slash = false;
        var project = false;
        var branch = false;
        var host = false;
        for (h.t.ctx.nodes.items) |node| {
            if (node.content != .text or node.rect.x < h.a.view.chrome.x) continue;
            const label = node.content.text.str;
            if (node.rect.y < top) {
                if (std.mem.eql(u8, label, title)) tab_titles += 1;
            } else if (node.rect.y + node.rect.h <= top + 32) {
                if (std.mem.eql(u8, label, title)) header_titles += 1;
                if (std.mem.eql(u8, label, "/")) slash = true;
                if (std.mem.eql(u8, label, "harbor")) project = true;
                if (std.mem.eql(u8, label, "main")) branch = true;
                if (std.mem.eql(u8, label, "Build box")) host = true;
            }
        }
        if (ix == 1) {
            try testing.expect(project and branch and host);
            try testing.expectEqual(@as(usize, 1), tab_titles);
            try testing.expectEqual(@as(usize, 0), header_titles);
            try testing.expect(!slash);
        } else {
            try testing.expectEqual(@as(usize, 0), tab_titles);
            try testing.expectEqual(@as(usize, 1), header_titles);
            try testing.expect(slash);
        }
    }
}

test "Zen mode shows full project, chat title, and git branch inside the card and footer with 6 collapsed-sidebar tabs" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.view.sidebar_open = false;
    for ([_][]const u8{ "rowan", "birch", "maple", "alder", "willow" }) |id| {
        h.a.newWorkspaceSession();
        h.a.openChat(id, null);
    }
    h.a.showTab(0);
    try testing.expectEqualStrings("cedar", h.a.selected.?);
    try testing.expectEqual(@as(usize, 6), h.a.tabs.items.items.len);
    try seedTranscript(&h);
    h.t.settle(1);

    const card_top = h.a.view.chrome.y;
    const pill = h.a.view.composer_anchor orelse return error.MissingComposer;

    // Context header inside card (below header_height, within the first 32pt of card).
    const hdr_proj = h.t.findText("fieldnotes") orelse return error.MissingHeaderProject;
    try testing.expect(hdr_proj.y >= card_top and hdr_proj.y + hdr_proj.h <= card_top + 32);
    const hdr_title = h.t.findText("Cedar layout audit for desktop shell") orelse return error.MissingHeaderTitle;
    try testing.expect(hdr_title.y >= card_top and hdr_title.y + hdr_title.h <= card_top + 32);
    const hdr_branch = h.t.findText("feat/context-bar") orelse return error.MissingHeaderBranch;
    try testing.expect(hdr_branch.y >= card_top and hdr_branch.y + hdr_branch.h <= card_top + 32);
    // Zen footer breadcrumb sits under the composer pill.
    var footer_proj = false;
    var footer_branch = false;
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .text) continue;
        if (node.rect.y < pill.y + pill.h) continue;
        if (std.mem.eql(u8, node.content.text.str, "fieldnotes")) footer_proj = true;
        if (std.mem.eql(u8, node.content.text.str, "feat/context-bar")) footer_branch = true;
    }
    try testing.expect(footer_proj and footer_branch);
    h.snap("context-after-zen-light");
}

test "minimal full screen keeps project, chat title, branch, host, and clickable Cmd+K button inside the header" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try seedTranscript(&h);
    h.a.setFullScreen(true);
    h.t.settle(1);

    const kbd = if (comptime builtin.os.tag == .macos) "\u{2318}K" else "Ctrl+K";
    try testing.expectEqual(@as(f32, chrome.fs_top_inset), h.a.view.chrome.y);
    try testing.expect(h.t.hasText("fieldnotes"));
    try testing.expect(h.t.hasText("Cedar layout audit for desktop shell"));
    try testing.expect(h.t.hasText("feat/context-bar"));
    // This computer goes by one name everywhere, not by its stored one.
    try testing.expect(h.t.hasText(@import("strip_device.zig").localLabel()));
    try testing.expect(h.t.hasText(kbd));
    h.snap("context-after-fullscreen");

    // Clicking the header Cmd+K pill opens the command palette directly.
    try testing.expect(!h.a.view.palette.open);
    try h.t.clickText(kbd);
    h.t.settle(1);
    try testing.expect(h.a.view.palette.open);
    _ = h.t.shortcut(.{ .key = S.escape });
    h.t.settle(1);
}

/// A text node in the fullscreen pane captions (above the pane cards).
fn captionText(h: *Harness, text: []const u8) bool {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, text) and node.rect.y < h.a.view.chrome.y) return true,
        else => {},
    };
    return false;
}

test "fullscreen project names stay with both chat titles as focus changes" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.splitPane(.horizontal);
    h.a.openChat("rowan", null);
    h.a.setFullScreen(true);
    h.t.settle(1);

    // The project remains readable in each pane even when the sidebar is hidden.
    try testing.expect(h.t.hasText("Cedar layout audit for desktop shell"));
    try testing.expect(h.t.hasText("Rowan palette review"));
    try testing.expect(captionText(&h, "harbor"));
    try testing.expect(captionText(&h, "fieldnotes"));
    // Changing focus must not hide the other pane’s project.
    h.a.focusPane(0);
    h.t.settle(1);
    try testing.expect(captionText(&h, "fieldnotes"));
    try testing.expect(captionText(&h, "harbor"));
}

test "non-git projects show folder and title cleanly without leaking git branch text" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.settings.applyUiMode(.zen);
    h.a.openChat("note", null);
    h.t.settle(1);

    try testing.expect(h.t.hasText("sketches"));
    try testing.expect(h.t.hasText("Plain studio sketch"));
    try testing.expect(!h.t.hasText("main"));
    try testing.expect(!h.t.hasText("Local checkout"));
    try testing.expect(!h.t.hasText("Worktree"));
    try testing.expect(!h.t.hasText("No ref"));
}

test "3-pane split draft always exposes clickable folder and computer selectors in narrow Developer and fullscreen Zen modes" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try seedTranscript(&h);
    h.a.view.sidebar_open = false;
    h.a.splitPane(.horizontal);
    h.a.openChat("rowan", null);
    h.a.splitPane(.horizontal);
    h.t.settle(1);

    // Focused 3rd pane is a ~380px draft split off pane 2 ("rowan" on "builder"): developer mode keeps labeled Project and Computer pills reachable.
    try testing.expect(h.t.hasText("Home folder") or h.t.hasText("harbor"));
    try testing.expect(h.t.hasText("Run on: Build box") or h.t.hasText("Build box"));
    h.snap("browse-narrow-zen-draft");

    // Fullscreen keeps labeled targets both in the 28pt draft header and under the composer when narrow.
    h.a.settings.applyUiMode(.zen);
    h.a.setFullScreen(true);
    h.t.settle(1);
    try testing.expect(h.t.hasText("Build box"));
    try testing.expect(h.t.hasText("Home folder") or h.t.hasText("harbor"));
    h.snap("browse-fs-draft-targets");
}

test "browse-style Cmd+K switcher previews selected items, splits with Cmd+D, and closes background tabs with Cmd+Backspace" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.openChatInTab("rowan");
    h.a.openChatInTab("note");
    h.a.showTab(0);
    try seedTranscript(&h);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 3), h.a.tabs.items.items.len);

    _ = h.t.shortcut(.{ .key = 'k', .cmd = true });
    h.t.settle(1);
    try testing.expect(h.a.view.palette.open);
    try testing.expect(h.t.hasText("Open tabs"));
    try testing.expect(h.t.hasText("3 open"));
    try testing.expect(h.t.hasText("Switch to Tab ↩"));
    try testing.expect(h.t.hasText("Split ⌘D"));
    h.snap("browse-cmdk-preview");

    // Close highlighted open tab with Cmd+Backspace while keeping palette open.
    _ = h.t.shortcut(S.native(.{ .cmd = true, .key = S.backspace }));
    h.t.settle(1);
    try testing.expect(h.a.view.palette.open);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.items.items.len);

    // Split open highlighted tab with Cmd+D.
    _ = h.t.shortcut(S.native(.{ .cmd = true, .key = 'd' }));
    h.t.settle(1);
    try testing.expect(!h.a.view.palette.open);
    try testing.expect(h.a.tabs.layout() != null);
    try testing.expectEqual(@as(usize, 2), h.a.tabs.layout().?.panes.items.len);
}

test "fullscreen project captions keep all six folders visible beside Web preview" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.t.resize(1344, 680);
    try replace(&h.a.chats,
        \\[{"id":"cedar","deviceId":"studio","spaceId":"fieldnotes","cwd":"/work/fieldnotes/.graff/worktrees/feature","title":"Cedar layout audit","archived":false},
        \\ {"id":"guide","deviceId":"studio","cwd":"/work/guide/","title":"Guide to trails","archived":false},
        \\ {"id":"rowan","deviceId":"builder","spaceId":"harbor","title":"Rowan palette review","archived":false},
        \\ {"id":"orchard","deviceId":"studio","cwd":"/work/orchard","title":"Review the orchard","archived":false},
        \\ {"id":"print","deviceId":"builder","cwd":"/work/print","title":"Print references","archived":false},
        \\ {"id":"maps","deviceId":"studio","cwd":"/work/maps","title":"Map routes","archived":false}]
    );
    // Let the fullscreen width replace the initial window with its sidebar
    // before splitPane checks how many chats can fit.
    h.a.setFullScreen(true);
    h.t.settle(1);
    for ([_][]const u8{ "guide", "rowan", "orchard", "print", "maps" }) |id| {
        h.a.splitPane(.horizontal);
        h.a.openChat(id, null);
        h.t.settle(1);
    }
    try testing.expectEqual(6, h.a.tabs.layout().?.panes.items.len);
    try replace(&h.a.sessions,
        \\[{"chatId":"cedar","status":"awaitingInput"}]
    );
    for ([_]usize{ 3, 0, 2, 1, 4, 5 }) |focus| {
        h.a.focusPane(focus);
        h.t.settle(1);
        const y = h.a.view.chrome.y;
        const top = y - chrome.fs_pane_header_h;
        // A second baseline pushed the title against the pane edge even
        // when all six folders were present. Check every visible text run.
        var labels: usize = 0;
        for (h.t.ctx.nodes.items) |node| {
            const r = node.rect;
            if (node.content != .text or r.y >= y or r.y + r.h <= top or r.w == 0) continue;
            try testing.expect(@abs(r.y + r.h / 2 - (top + y) / 2) <= 1);
            try testing.expect(r.y >= top + 4 and r.y + r.h <= y - 4);
            labels += 1;
        }
        try testing.expectEqual(6, labels);
        var prev: f32 = 0;
        var focused: ui.Rect = undefined;
        for ([_][]const u8{ "fieldnotes", "guide", "harbor", "orchard", "print", "maps" }, 0..) |name, i| {
            const r = for (h.t.ctx.nodes.items) |node| {
                if (node.content != .text or !std.mem.eql(u8, node.content.text.str, name)) continue;
                if (node.rect.y >= top and node.rect.y + node.rect.h <= y) break node.rect;
            } else return error.MissingFullscreenProject;
            try testing.expect(r.x > prev and r.w > 0 and r.x + r.w < 1344);
            if (focus == i) focused = r;
            prev = r.x + r.w;
        }
        if (focus == 3) {
            try h.t.hoverText("guide");
            h.t.advance(1);
            h.t.frame();
            const hint = h.t.tooltipText() orelse return error.MissingProjectTooltip;
            // NanoUI renders this tooltip on one line and drops newlines.
            try testing.expectEqualStrings("Guide to trails · /work/guide/", hint);
            h.t.moveTo(600, 300);
            h.t.settle(1);
        }
        if (builtin.os.tag == .macos) {
            const button = for (h.t.ctx.a11y_items.items) |item| {
                if (item.role == .button and item.enabled and !item.hidden and std.mem.eql(u8, item.label, "Web preview"))
                    break h.t.ctx.node(item.node_index).rect;
            } else return error.MissingPreview;
            try testing.expect(button.x >= focused.x + focused.w and button.y >= y - chrome.fs_pane_header_h);
            try testing.expect(button.y + button.h <= y and button.w <= 32);
            if (focus == 5) {
                h.t.click(button.x + button.w / 2, button.y + button.h / 2);
                h.t.settle(1);
                try testing.expect(@import("app_browser.zig").activeWebPreview(&h.a) != null);
            }
        }
    }
}

test {
    _ = @import("tests_ui_continue_agent.zig");
}
