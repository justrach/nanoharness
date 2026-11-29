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
    // The standalone artboard review uses the same native pane but no account,
    // engine, settings file, updater, telemetry, or CLI installation.
    const preview_only = preview: {
        if (comptime @import("builtin").os.tag != .macos) break :preview false;
        const args = try init.minimal.args.toSlice(init.arena.allocator());
        // Finder launches the specially named executable without command-line flags.
        if (args.len > 0 and std.mem.eql(u8, std.fs.path.basename(args[0]), "harness-design-preview")) break :preview true;
        for (args) |arg| if (std.mem.eql(u8, arg, "--design-preview")) break :preview true;
        break :preview false;
    };
    if (comptime @import("builtin").os.tag == .macos) {
        if (!preview_only) @import("mac_bundle.zig").seed(init.gpa, init.io, init.environ_map);
    }
    theme.registerFonts();
    var a: App = .init(init.gpa, init.io, Engine.portFrom(init.environ_map));
    defer a.deinit();
    var lifecycle: Lifecycle = .{ .state = &a, .navigation = &a.external_navigation };
    var options = lifecycle.options();
    if (preview_only) {
        options.name = "Harness Design Preview";
        options.quit_on_last_window_closed = true;
        options.on_open_urls = null;
        lifecycle.navigation = null;
    }
    const app = try nanoui.App.create(init, options);
    defer app.destroy();
    lifecycle.native = app;
    defer lifecycle.detach();
    if (preview_only) {
        a.view.setup_checked = true;
        @import("app_browser.zig").openDesignStarter(&a);
        @import("app_browser.zig").settleFrame(&a);
        a.view.strip.expanded = .host;
        try lifecycle.open();
        try app.run();
        if (comptime @import("builtin").os.tag == .macos) if (app.flags.snapshot) |path| {
            if (a.panels.activeTab()) |tab| if (tab.browser) |b| if (b.starter) {
                const win = a.window orelse return error.NoNativeWindow;
                const size = win.nativeView() orelse return error.NoNativeWindow;
                try @import("design_snapshot.zig").includeStarter(b.native orelse return error.ArtboardNotMounted, path, size.width, size.height);
            };
        };
        return;
    }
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
    }
    @import("frame_profile.zig").start(&a);
    // Panics, fatal signals and hangs leave their stacks in ~/.harness/logs.
    if (a.settings.dataDir()) |dir| crash_log.start(init.io, dir);
    // Custom themes either app added, for the pickers and a picked one.
    if (a.settings.dataDir()) |dir| @import("themes.zig").loadLibrary(init.io, dir);
    a.view.setFilter(init.gpa, a.settings.spaceFilter());
    // System, Light or Dark, as Settings › Appearance has it.
    a.dark = switch (@import("view_settings_appearance.zig").mode(&a)) {
        .system => null,
        .light => false,
        .dark => true,
    };
    try @import("native_menu.zig").install(app, &a);
    // The same window size the desktop reopens with, rather than a one-off
    // Nano size that visibly jumps when moving between the two apps.
    try lifecycle.open();
    try a.start();
    // Whether this device can dictate, found off the main thread.
    @import("app_dictation.zig").probe(&a);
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
    @import("view_updates.zig").checkForUpdates(&a);
    @import("graff_update.zig").start(&a);
    try app.run();
}
