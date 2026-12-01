//! Before/after screenshots of the perceived-speed changes, from synthetic
//! data only. Skipped unless `NANO_CRAFT_SHOTS_DIR` is set; then every
//! "craft shot" test saves `<prefix>-<name>-<light|dark>[-fullscreen].png`
//! (prefix from `NANO_CRAFT_SHOTS_PREFIX`, default "after") and appends the
//! region that changed to `<prefix>-crops.csv` (points: x, y, w, h), for
//! cropping. It uses only APIs a build without these changes also has, so
//! the same file renders the "before" set on main.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const theme = @import("theme.zig");
const testing = std.testing;

const W: f32 = 1200;
const H: f32 = 780;

fn outDir() ?[]const u8 {
    return if (std.c.getenv("NANO_CRAFT_SHOTS_DIR")) |d| std.mem.span(d) else null;
}

fn prefix() []const u8 {
    return if (std.c.getenv("NANO_CRAFT_SHOTS_PREFIX")) |p| std.mem.span(p) else "after";
}

const Shot = struct {
    t: *ui.Tester,
    name: []const u8,
    dark: bool,
    fullscreen: bool = false,

    fn save(s: Shot, crop: ui.Rect) !void {
        const dir = outDir() orelse return;
        var buf: [512]u8 = undefined;
        const file = try std.fmt.bufPrint(&buf, "{s}-{s}-{s}{s}.png", .{ prefix(), s.name, if (s.dark) "dark" else "light", if (s.fullscreen) "-fullscreen" else "" });
        var path_buf: [1024]u8 = undefined;
        try s.t.screenshot(try std.fmt.bufPrint(&path_buf, "{s}/{s}", .{ dir, file }));
        var line_buf: [768]u8 = undefined;
        const line = try std.fmt.bufPrint(&line_buf, "{s},{d:.0},{d:.0},{d:.0},{d:.0}\n", .{ file, crop.x, crop.y, crop.w, crop.h });
        var csv_buf: [1024]u8 = undefined;
        const csv = try std.fmt.bufPrint(&csv_buf, "{s}/{s}-crops.csv", .{ dir, prefix() });
        var old: []u8 = &.{};
        defer if (old.len > 0) testing.allocator.free(old);
        old = std.Io.Dir.cwd().readFileAlloc(testing.io, csv, testing.allocator, .limited(1 << 20)) catch &.{};
        const all = try std.mem.concat(testing.allocator, u8, &.{ old, line });
        defer testing.allocator.free(all);
        try std.Io.Dir.cwd().writeFile(testing.io, .{ .sub_path = csv, .data = all });
    }
};

fn replace(list: anytype, text: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

const chats_json =
    \\[{"id":"a","deviceId":"local","title":"Tune the cache warmer","spaceId":"p","archived":false,"lastMessageAt":"2026-11-30T09:00:00Z"},
    \\ {"id":"b","deviceId":"local","title":"Sketch the onboarding copy","spaceId":"p","archived":false,"lastMessageAt":"2026-11-29T09:00:00Z"},
    \\ {"id":"c","deviceId":"local","title":"Audit the release checklist","spaceId":"p","archived":false,"lastMessageAt":"2026-11-28T09:00:00Z"}]
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness, dark: bool, chats: []const u8) !void {
        theme.registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.offscreen = true;
        h.a.dark = dark;
        h.a.device_id = try testing.allocator.dupe(u8, "local");
        try replace(&h.a.spaces,
            \\[{"id":"p","deviceId":"local","path":"/synthetic/fieldnotes","name":"fieldnotes"}]
        );
        try replace(&h.a.chats, chats);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = W, .height = H, .dark = dark, .theme = theme.ui(dark) });
    }
    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }
};

fn skipUnlessShooting() !void {
    if (outDir() == null) return error.SkipZigTest;
}

test "craft shot: the sidebar at launch, before the first chat sync" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark, "[]");
        defer h.deinit();
        h.a.chats_synced = false;
        h.t.settle(1);
        const side = h.a.settings.sidebarWidth();
        try (Shot{ .t = &h.t, .name = "sidebar-launch", .dark = dark }).save(.{ .x = 0, .y = 0, .w = side, .h = 260 });
    }
}

/// A launch with saved tabs before the first sync, with a prompt typed.
fn bootWait(h: *Harness, fullscreen: bool) void {
    h.a.settings.apply(
        \\{"openTabs":["b","a"],"lastChatId":"a"}
    );
    if (fullscreen) h.a.setFullScreen(true);
    h.a.tabs_ready = false;
    h.a.select(null, null);
    h.t.moveTo(600, 400);
    h.t.frame();
    h.t.frame();
    h.t.typeText("Draft typed while the saved tabs load");
    h.t.frame();
}

test "craft shot: the pane and composer during the saved-tabs wait, and after the tabs restore" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(dark, chats_json);
        defer h.deinit();
        h.t.settle(1);
        bootWait(&h, fullscreen);
        const pane: ui.Rect = .{ .x = 0, .y = 0, .w = W, .h = H };
        try (Shot{ .t = &h.t, .name = "launch-wait", .dark = dark, .fullscreen = fullscreen }).save(pane);
        h.a.chats_synced = true;
        h.a.restoreTabs();
        h.t.settle(0.5);
        try (Shot{ .t = &h.t, .name = "launch-restored", .dark = dark, .fullscreen = fullscreen }).save(pane);
    };
}

const FilesView = struct {
    a: *App,
    dark: bool,
    fn view(p: *FilesView, c: *ui.Context) void {
        @import("view_files.zig").explorer(c, p.a, theme.colors(p.dark));
    }
};

test "craft shot: the file search panel mid-typing" {
    try skipUnlessShooting();
    const files = @import("app_files.zig");
    for ([_]bool{ false, true }) |dark| {
        theme.registerFonts();
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        a.offscreen = true;
        a.dark = dark;
        a.device_id = try testing.allocator.dupe(u8, "local");
        try replace(&a.spaces,
            \\[{"id":"p","deviceId":"local","path":"/synthetic/fieldnotes","name":"fieldnotes"}]
        );
        try replace(&a.chats, chats_json);
        a.openChat("a", null);
        a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"ListWorkspaceDirectory":{"entries":[]},"SearchWorkspaceFiles":[
            \\ {"path":"src/cache_warmer.zig","name":"cache_warmer.zig","kind":"file"},
            \\ {"path":"src/cache_policy.zig","name":"cache_policy.zig","kind":"file"},
            \\ {"path":"docs/cache.md","name":"cache.md","kind":"file"}]}
        , .{});
        a.engine.state = .connected;
        // The panel alone, so the next answer lands only when pumped: the
        // shot is the moment between a keystroke and its reply.
        var fv: FilesView = .{ .a = &a, .dark = dark };
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&fv, FilesView.view), .{ .width = 320, .height = 240, .dark = dark, .theme = theme.ui(dark) });
        defer t.deinit();
        files.toggle(&a);
        a.panels.search.set("cac");
        files.search(&a);
        _ = a.engine.pump();
        t.frame();
        // The next keystroke, as each build's search box handles it.
        a.panels.search.set("cach");
        if (comptime @hasDecl(files, "searchTyped")) files.searchTyped(&a) else files.search(&a);
        t.frame();
        try (Shot{ .t = &t, .name = "file-search-typing", .dark = dark }).save(.{ .x = 0, .y = 0, .w = 320, .h = 240 });
        _ = a.engine.pump();
    }
}

const PageView = struct {
    a: *App,
    dark: bool,
    accounts: bool,
    fn view(p: *PageView, c: *ui.Context) void {
        const k = theme.colors(p.dark);
        const bg = ui.div(c).column().sizeFull().bg(k.background).p(24);
        defer bg.end();
        const col = ui.div(c).column().w(720);
        defer col.end();
        if (p.accounts) @import("view_settings_accounts.zig").page(c, p.a, k) else @import("view_settings_usage.zig").pageView(c, p.a, k);
    }
};

test "craft shot: Accounts and Usage while they refresh" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |is_accounts| {
        theme.registerFonts();
        var a: App = .init(testing.allocator, testing.io, 1);
        defer a.deinit();
        a.offscreen = true;
        a.dark = dark;
        a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator,
            \\{"LocalTokenUsage":{"periodStart":"2026-11-01","asOf":"2026-11-30","partial":false,"rows":[
            \\ {"runtime":"Harness","model":"sample-model-a","inputTokens":1200000,"outputTokens":320000},
            \\ {"runtime":"Harness","model":"sample-model-b","inputTokens":620000,"outputTokens":80000},
            \\ {"runtime":"Codex","model":"sample-model-c","inputTokens":450000,"outputTokens":50000}]},
            \\ "ListAgentAccounts":{"accounts":[
            \\  {"id":"acc-1","harness":"claude-code","email":"dev@example.invalid","active":true,"planLabel":"Max"},
            \\  {"id":"acc-2","harness":"codex","email":"ops@example.invalid","active":true,"planLabel":"Pro"}]},
            \\ "CodegraffUsage":null,"CodegraffJobs":null,"ListGraffLogins":[]}
        , .{});
        a.engine.state = .connected;
        var pv: PageView = .{ .a = &a, .dark = dark, .accounts = is_accounts };
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&pv, PageView.view), .{ .width = 780, .height = 900, .dark = dark, .theme = theme.ui(dark) });
        defer t.deinit();
        // First load, answered.
        t.frame();
        _ = a.engine.pump();
        t.frame();
        _ = a.engine.pump();
        t.frame();
        // Refresh, its answer not in yet.
        if (is_accounts) @import("view_settings_accounts.zig").load(&a, .refresh) else @import("view_settings_usage.zig").load(&a, true);
        t.frame();
        try (Shot{ .t = &t, .name = if (is_accounts) "accounts-refreshing" else "usage-refreshing", .dark = dark }).save(.{ .x = 0, .y = 0, .w = 780, .h = 900 });
        _ = a.engine.pump();
    };
}

test "craft shot: the archive Undo toast with the sidebar closed and in fullscreen" {
    try skipUnlessShooting();
    for ([_]bool{ false, true }) |dark| for ([_]bool{ false, true }) |fullscreen| {
        var h: Harness = undefined;
        try h.init(dark, chats_json);
        defer h.deinit();
        h.a.openChat("a", null);
        h.a.view.sidebar_open = false;
        if (fullscreen) h.a.setFullScreen(true);
        h.t.moveTo(600, 400);
        h.t.settle(0.5);
        h.a.setArchived("b", true);
        h.t.frame();
        try (Shot{ .t = &h.t, .name = "undo-toast", .dark = dark, .fullscreen = fullscreen }).save(.{ .x = 300, .y = 0, .w = 600, .h = 120 });
    };
}

/// The loader ring at 160 points, drawn by the real ring code, with the run
/// loop's timing: the display's next beat while something animates (a
/// streaming reply's veil), else when the loader asked.
var ring_streaming: bool = false;

fn ringView(_: *u8, c: *ui.Context) void {
    const kit = @import("view_kit.zig");
    const k = theme.colors(true);
    const box = ui.div(c).column().size(200, 200).center().bg(k.background);
    defer box.end();
    @import("view_agent_work.zig").paintSpinner(c, 160, 12, k.accent, k.accent.alpha(0.2));
    kit.loaderFrame(c, 1.0 / 30.0);
    if (ring_streaming) c.animationFrame();
}

test "craft shot: loader ring frames while streaming, idle and in a background window" {
    try skipUnlessShooting();
    const dir = outDir().?;
    const Situation = struct { name: []const u8, streaming: bool, active: bool };
    for ([_]Situation{
        .{ .name = "streaming", .streaming = true, .active = true },
        .{ .name = "idle", .streaming = false, .active = true },
        .{ .name = "background", .streaming = false, .active = false },
    }) |s| {
        ring_streaming = s.streaming;
        theme.registerFonts();
        var state: u8 = 0;
        var t: ui.Tester = undefined;
        try t.init(testing.allocator, .init(&state, ringView), .{ .width = 200, .height = 200, .dark = true });
        defer t.deinit();
        var now: f64 = 20.013;
        t.time = now;
        t.ctx.input.window_active = s.active;
        t.frame();
        for (0..12) |i| {
            const wait: f64 = if (t.ctx.animating) 1.0 / 60.0 else (t.ctx.frame_in orelse 0.5);
            now += wait;
            t.time = now;
            t.ctx.input.window_active = s.active;
            t.ctx.changed = true;
            t.frame();
            var buf: [1024]u8 = undefined;
            try t.screenshot(try std.fmt.bufPrint(&buf, "{s}/{s}-ring-{s}-{d:0>2}-{d:.0}ms.png", .{ dir, prefix(), s.name, i, wait * 1000 }));
        }
    }
    ring_streaming = false;
}
