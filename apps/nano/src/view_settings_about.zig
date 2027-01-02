//! This copy's version and update preferences. Remote computers keep their
//! update controls in Devices; the installed app's release notes stay here.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const set = @import("view_settings.zig");
const kit = @import("view_kit.zig");
const App = @import("app.zig").App;

pub fn releaseNotesUrl() []const u8 {
    return "https://github.com/justrach/nanoharness/releases/tag/v" ++ @import("build_info").version;
}

pub fn page(c: *ui.Context, a: *App, k: theme.Colors) void {
    set.header(c, k, "About & Updates", null);
    set.subtitle(c, k, "Check for new versions of CodeGraff on this computer.", true);
    const now = a.nowMs();
    const upd = @import("view_updates.zig");
    var summary_buf: [200]u8 = undefined;
    const summary = upd.updateSummary(&summary_buf, a, now);
    if (a.updates.desktop_update) {
        const ucard = set.card(c, k);
        defer ucard.end();
        {
            const r = set.row(c, k, true, false);
            defer r.end();
            set.tile(c, k, .refresh);
            const reserve: f32 = switch (summary.action) {
                .none => 0,
                .check, .view_release, .downloading => 148,
                .update, .restart, .retry => 156,
            };
            set.words(c, k, c.print("CodeGraff v{s}", .{@import("build_info").version}), c.print("{s}", .{summary.line}), reserve);
            switch (summary.action) {
                .none => {},
                .check => if (updateButton(c, k, "check-for-updates", "Check for updates", false, false)) upd.checkForUpdates(a),
                .view_release => |ver| if (updateButton(c, k, "view-app-release", "View release", false, false)) upd.triggerAppUpdate(a, ver),
                .downloading => _ = updateButton(c, k, "app-update-downloading", "Downloading…", false, true),
                .update => |ver| if (updateButton(c, k, "start-app-update", c.print("Update to v{s}", .{ver}), true, false)) upd.triggerAppUpdate(a, ver),
                .restart => |ver| if (updateButton(c, k, "restart-app-update", "Restart to update", true, false)) upd.triggerAppUpdate(a, ver),
                .retry => |ver| if (updateButton(c, k, "retry-app-update", "Try again", true, false)) upd.triggerAppUpdate(a, ver),
            }
        }
        {
            const enabled = a.updates.app_can_install;
            const windows = a.updates.windowsUI();
            const automatic = a.settings.get(.automatically_install_updates);
            const title = if (windows) "Download updates automatically" else "Install updates automatically";
            const detail = if (enabled)
                (if (windows)
                    "CodeGraff checks for updates every hour and downloads them in the background. Choose Restart to update when no chat is running."
                else
                    "CodeGraff checks for updates every hour and installs them in the background. Restart when you're ready; your running chats won't be interrupted. Turning this off doesn't cancel an installation already underway.")
            else
                "This installation still checks hourly; install updates manually.";
            set.switchRow(c, a, k, .automatically_install_updates, .refresh, title, detail, false, enabled);
            if (!automatic and a.settings.get(.automatically_install_updates)) upd.checkForUpdates(a);
        }
    } else {
        const r = set.row(c, k, true, false);
        defer r.end();
        set.tile(c, k, .refresh);
        set.words(c, k, c.print("CodeGraff v{s}", .{@import("build_info").version}), c.print("{s}", .{summary.line}), 0);
    }
    set.space(c, 16);
    if (kit.actionButton(c, k, "Release notes", .{
        .key = "installed-release-notes",
        .tip = c.print("What changed in CodeGraff v{s}. Opens GitHub in your browser.", .{@import("build_info").version}),
    })) upd.openExternalUrl(releaseNotesUrl());
}

/// Primary or ghost button on the top version row (`popover::btn_primary` /
/// `popover::btn_ghost` in `crates/ui/src/settings/devices.rs`).
fn updateButton(c: *ui.Context, k: theme.Colors, key: []const u8, label: []const u8, primary: bool, disabled: bool) bool {
    ui.key(c, key);
    var b = ui.div(c).row().px(12).h(32).itemsCenter().rounded(8);
    b = if (primary)
        b.bg(k.solid).border(k.solid).borderW(1)
    else
        b.border(k.border).borderW(1).bg(k.ink(0.03));
    if (disabled) {
        b = b.opacity(0.6);
    } else if (primary) {
        if (b.hovered()) b = b.opacity(0.9);
    } else {
        b = b.hover(k.hover);
    }
    defer b.end();
    ui.text(c, label, set.st(c, 12, .{
        .weight = .medium,
        .color = if (primary) k.on_solid else k.text,
    }));
    return @import("control_behavior.zig").activate(c, b.control(), k, label, !disabled, false);
}

const testing = std.testing;

test "native updater settings describe hourly checks without an inert restart toggle" {
    theme.registerFonts();
    var a: App = .init(std.testing.allocator, std.testing.io, 1);
    defer a.deinit();
    a.settings.set(.restart_to_install_updates, true);
    a.settings.setSection(.about);
    set.open(&a);
    var t: ui.Tester = undefined;
    try t.init(std.testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780 });
    defer t.deinit();
    t.settle(1);
    const label = if (@import("builtin").os.tag == .windows) "Download updates automatically" else "Install updates automatically";
    try std.testing.expect(!t.hasText("Automatic update checks"));
    try std.testing.expect(t.containsText("checks hourly"));
    try std.testing.expect(t.hasText(label));
    try std.testing.expect(a.settings.get(.automatically_install_updates));
    try std.testing.expect(!t.hasText("Restart automatically to install updates"));
    try std.testing.expect(a.settings.get(.restart_to_install_updates));
    try t.clickText(label);
    t.settle(0.1);
    try std.testing.expect(a.settings.get(.automatically_install_updates)); // Unsupported builds cannot change the default.
    a.updates.app_install_checked = true;
    a.updates.app_can_install = true;
    t.settle(0.1);
    try t.clickText(label);
    t.settle(0.1);
    try std.testing.expect(!a.settings.get(.automatically_install_updates));
    try t.clickText(label);
    t.settle(0.1);
    try std.testing.expect(a.settings.get(.automatically_install_updates));
    try std.testing.expect(!a.updates.app_downloading);
}

test "Windows updater settings offer restart only after staging" {
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.settings.setSection(.about);
    set.open(&a);
    a.updates.test_windows_ui = true;
    a.updates.app_install_checked = true;
    const version = "99.0.1";
    @memcpy(a.release.latest[0..version.len], version);
    a.release.latest_len = version.len;
    a.release.succeeded = true;
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780 });
    defer t.deinit();
    t.settle(1);
    try testing.expect(t.hasText("CodeGraff v99.0.1 is available. Download it from GitHub to update this copy."));
    try testing.expect(!t.hasText("Restart to update"));
    try snapshotPortableSettings(&a, &t);
    try testing.expect(t.hasText("View release"));
    try testing.expect(!t.hasText("Check for updates"));
    try t.clickText("View release");
    t.settle(0.1);
    try testing.expect(a.updates.test_viewed_release);
    try testing.expect(!a.updates.app_downloading);
    try snapshotUpdaterSettings(&t, "windows-update-before.png");

    a.updates.app_can_install = true;
    t.settle(0.1);
    try testing.expect(t.hasText("Update to v99.0.1"));
    try testing.expect(!t.hasText("View release"));
    try testing.expect(!t.hasText("Restart to update"));
    a.updates.setAppInstalled(version);
    t.settle(0.1);
    try testing.expect(t.hasText("CodeGraff v99.0.1 is ready. Restart to update."));
    try testing.expect(t.hasText("Restart to update"));
    try snapshotUpdaterSettings(&t, "windows-update-after.png");
}

fn snapshotPortableSettings(a: *App, t: *ui.Tester) !void {
    if (std.c.getenv("NANO_SNAP_DIR") == null) return;
    const old_dark = a.dark;
    defer a.dark = old_dark;
    for ([_]bool{ false, true }) |dark| {
        a.dark = dark;
        for ([_]bool{ false, true }) |full| {
            a.view.full_screen = full;
            t.settle(0.2);
            var buf: [80]u8 = undefined;
            try snapshotUpdaterSettings(t, try std.fmt.bufPrint(&buf, "portable-settings-{s}-{s}.png", .{ if (dark) "dark" else "light", if (full) "fullscreen" else "window" }));
        }
    }
    a.view.full_screen = false;
    t.settle(0.2);
}

fn snapshotUpdaterSettings(t: *ui.Tester, name: []const u8) !void {
    const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
    var buf: [1024]u8 = undefined;
    try t.screenshot(try std.fmt.bufPrint(&buf, "{s}/{s}", .{ std.mem.span(dir), name }));
}
