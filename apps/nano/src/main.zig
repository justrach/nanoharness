//! harness-nano: Harness's desktop app on nanoui. A window of its own,
//! drawn in Zig, over the same engine the GPUI app runs: the daemon (or
//! `harness headless`) on `HARNESS_IPC_PORT`. Nothing here holds workspace
//! state; the engine does, so both apps can be open on one engine at once.
const std = @import("std");
const nanoui = @import("nanoui");
const App = @import("app.zig").App;
const Engine = @import("engine.zig").Engine;
const theme = @import("theme.zig");
const crash_log = @import("crash_log.zig");
const Lifecycle = @import("window_lifecycle.zig").Lifecycle;

/// Warnings too, in every build: why a picture isn't drawn, say. A fatal
/// signal's stack trace in every build too, into the crash log.
pub const std_options: std.Options = .{ .log_level = .warn, .enable_segfault_handler = true };

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    for (args[1..]) |arg| {
        if (@import("cua/control.zig").devFlagRefused(@import("builtin").mode, arg)) {
            std.log.err("harness-nano: {s} is only for debug builds", .{arg});
            std.process.exit(2);
        }
    }
    for (args[1..]) |arg| {
        if (std.mem.eql(u8, arg, "--parakeet-worker")) {
            return @import("parakeet_worker.zig").run(init);
        }
    }
    if (comptime @import("builtin").os.tag == .macos) {
        // An installed Harness.app renames itself to CodeGraff.app once and
        // relaunches from there; this returns when there is nothing to do.
        @import("bundle_rename.zig").run(init.gpa, init.io, init.environ_map, args.len > 1);
        @import("mac_bundle.zig").seed(init.gpa, init.io, init.environ_map);
    }
    theme.registerFonts();
    var a: App = .init(init.gpa, init.io, Engine.portFrom(init.environ_map));
    defer a.deinit();
    var lifecycle: Lifecycle = .{ .state = &a, .navigation = &a.external_navigation };
    const app = try nanoui.App.create(init, lifecycle.options());
    defer app.destroy();
    lifecycle.native = app;
    // Opening the native window can synchronously paint and tick updates.
    // A one-shot capture exits before asynchronous replies can be delivered.
    a.updates.snapshot = app.flags.snapshot != null;
    defer lifecycle.detach();
    defer a.stopWorkers();
    const harness_override = init.environ_map.get("HARNESS_NANO_HARNESS");
    a.new_harness = try init.gpa.dupe(u8, harness_override orelse "graff");
    a.settings = .open(init.gpa, init.io, init.environ_map);
    // The new chat opens on the last explicit picks, unless a scene or test
    // pinned its agent for this run.
    if (harness_override == null) @import("composer_defaults.zig").apply(&a);
    a.env = init.environ_map;
    const gui = if (comptime @hasField(nanoui.App, "gui")) app.gui else true;
    a.performance.available = !@import("builtin").is_test and @import("builtin").mode != .debug and !app.flags.hidden and app.flags.play == null and app.flags.script.len == 0 and gui;
    if (a.performance.available) a.performance.start(init.gpa, init.io);
    // codegraff #941: this window's browser tabs are graff's preview
    // consumers. Hidden, scripted and replayed runs leave the file alone.
    if (!@import("builtin").is_test and !app.flags.hidden and app.flags.play == null and app.flags.script.len == 0 and gui) {
        if (init.environ_map.get("HOME")) |home| a.preview_consumers.enable(init.gpa, init.io, home);
        const CuaBridge = struct {
            fn redraw(ctx: *anyopaque) void {
                const state: *App = @ptrCast(@alignCast(ctx));
                state.redraw();
            }
            fn getWindow(ctx: *anyopaque) ?*nanoui.Window {
                const state: *App = @ptrCast(@alignCast(ctx));
                return state.window;
            }
        };
        // Don't accept approval requests or show input controls on a platform
        // whose backend cannot perform any Computer Use actions.
        if (comptime @import("builtin").os.tag == .macos)
            a.cua.startLive(init.environ_map, app.flags.hidden, .{ .ptr = &a, .func = CuaBridge.redraw }, &a, CuaBridge.getWindow);
    }
    @import("frame_profile.zig").start(&a);
    // Panics, fatal signals and hangs leave their stacks in ~/.harness/logs.
    if (a.settings.dataDir()) |dir| crash_log.start(init.io, dir);
    // Skip custom theme-library disk reads until post-paint when built-in themes handle launch.
    const themes_mod = @import("themes.zig");
    const need_sync_themes = !themes_mod.hasBuiltin(a.settings.themeId(false)) or !themes_mod.hasBuiltin(a.settings.themeId(true));
    if (need_sync_themes) if (a.settings.dataDir()) |dir| themes_mod.loadLibrary(init.io, dir);
    a.view.setFilter(init.gpa, a.settings.spaceFilter());
    // System, Light or Dark, as Settings › Appearance has it.
    a.dark = switch (@import("view_settings_appearance.zig").mode(&a)) {
        .system => null,
        .light => false,
        .dark => true,
    };
    // Start engine discovery/connection before menu bar & window setup so IPC
    // connection overlaps with AppKit/Metal setup.
    try a.start();
    try @import("native_menu.zig").install(app, &a);
    // The same window size the desktop reopens with, rather than a one-off
    // Nano size that visibly jumps when moving between the two apps.
    try lifecycle.open();
    // `harness FOLDER` started this process directly (Linux, Windows, a
    // developer binary): its link, handled as if the OS had delivered it.
    if (init.environ_map.get("HARNESS_OPEN_ROUTE")) |route| if (route.len > 0) lifecycle.openRoute(route);
    // A chat to open at launch, for checks that render the window offscreen.
    if (init.environ_map.get("HARNESS_NANO_OPEN_CHAT")) |id| a.openChat(id, null);
    // Panels to open with it: "diffs", "files", "git-history", "github".
    if (init.environ_map.get("HARNESS_NANO_PANELS")) |list| {
        a.panels.files_open = std.mem.indexOf(u8, list, "files") != null;
        if (std.mem.indexOf(u8, list, "diffs") != null) a.panels.tabs.append(a.gpa, .{ .kind = .diffs }) catch {};
        a.panels.host_open = a.panels.tabs.items.len > 0;
        if (std.mem.indexOf(u8, list, "git-history") != null) @import("app_git.zig").open(&a, .git);
        if (std.mem.indexOf(u8, list, "github") != null) @import("app_git.zig").open(&a, .github);
    }
    // Proves the crash log: a hang of 5 seconds, or a panic, once the
    // window is up.
    if (init.environ_map.get("HARNESS_NANO_CRASH_TEST")) |what| crash_log.selfTest(what);
    a.release.done = .{ .ctx = &a, .func = App.releaseCame };
    const immediate_probes = app.flags.hidden or init.environ_map.get("HARNESS_DEV_GRAFF_NOTICE") != null;
    if (immediate_probes) {
        if (!need_sync_themes) if (a.settings.dataDir()) |dir| themes_mod.loadLibrary(init.io, dir);
        @import("app_dictation.zig").probe(&a);
        if (!a.updates.snapshot) {
            @import("view_updates.zig").checkForUpdates(&a);
            @import("graff_update.zig").start(&a);
        }
    } else {
        nanoui.App.after(120, &a, deferredStartup);
    }
    try app.run();
}

fn deferredStartup(ctx: ?*anyopaque) callconv(.c) void {
    const a: *App = @ptrCast(@alignCast(ctx orelse return));
    const themes_mod = @import("themes.zig");
    if (a.settings.dataDir()) |dir| {
        if (themes_mod.library.entries.items.len == 0 and themes_mod.load_warning == null) {
            themes_mod.loadLibrary(a.io, dir);
        }
    }
    @import("app_dictation.zig").probe(a);
    if (!a.offscreen) @import("app_dictation_global.zig").start(a);
    if (!a.updates.snapshot) {
        @import("view_updates.zig").checkForUpdates(a);
        @import("graff_update.zig").start(a);
    }
}
