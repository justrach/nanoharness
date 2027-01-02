//! About & Updates in desktop Settings. All device and update state is synthetic.
const std = @import("std");
const testing = std.testing;
const ui = @import("nanoui").ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const Section = @import("settings.zig").Section;
const view = @import("view_settings.zig");
const label = "About & Updates";
const automatic = if (@import("builtin").os.tag == .windows) "Download updates automatically" else "Install updates automatically";

fn open(h: *Harness, section: Section) !void {
    try h.init(false);
    h.a.settings.setSection(section);
    h.a.updates.desktop_update = true;
    h.a.updates.app_install_checked = true;
    h.a.updates.app_can_install = true;
    view.open(&h.a);
    h.t.settle(0.2);
}

fn aboutRow(h: *Harness) !ui.Rect {
    var row: ?ui.Rect = null;
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, label)) continue;
        const r = h.t.ctx.rects.get(item.id) orelse return error.MissingAboutRect;
        if (r.x >= h.a.view.sidebar_width) continue;
        try testing.expect(row == null);
        row = r;
    }
    return row orelse error.MissingAboutRow;
}

test "settings about: the bottom shortcut stays visible while the short sidebar scrolls" {
    var h: Harness = undefined;
    try open(&h, .files);
    defer h.deinit();
    h.t.resize(900, 520);
    h.t.settle(0.3);
    const before = try aboutRow(&h);
    try testing.expect(before.h >= 32 and before.y > 420 and before.y + before.h <= 520);
    const first = h.t.findText("Appearance") orelse return error.NoAppearance;
    h.t.scroll(first.x + 4, first.y + 4, -400);
    h.t.settle(0.3);
    if (h.t.findText("Appearance")) |moved| try testing.expect(moved.y < first.y);
    try testing.expectApproxEqAbs(before.y, (try aboutRow(&h)).y, 1);
    h.t.click(before.x + before.w / 2, before.y + before.h / 2);
    h.t.settle(0.3);
    try testing.expectEqualStrings("about", h.a.settings.section.key());
    try testing.expect(h.t.hasText("Check for updates"));
}

test "settings about: searching for updates opens app version, preferences and release notes" {
    var h: Harness = undefined;
    try open(&h, .files);
    defer h.deinit();
    h.t.typeText("updates");
    h.t.settle(0.1);
    _ = h.t.shortcut(.{ .key = ui.Shortcut.enter });
    h.t.settle(0.3);
    try testing.expectEqualStrings("about", h.a.settings.section.key());
    try testing.expectEqualStrings("", h.a.view.settings_search.text());
    try testing.expect(h.t.containsText(@import("build_info").version));
    try testing.expect(h.t.hasText("Check for updates"));
    try testing.expect(h.t.hasText("Release notes"));
    try testing.expect(!h.t.hasText("Automatic update checks"));
    try testing.expect(h.t.containsText("checks for updates every hour"));
    try testing.expect(h.t.hasText(automatic));
    try testing.expect(!h.t.hasText("Allow remote control"));
    try testing.expect(!h.a.updates.app_downloading);
    try testing.expect(h.a.settings.get(.automatically_install_updates));
    try h.t.clickText(automatic);
    h.t.settle(0.1);
    try testing.expect(!h.a.settings.get(.automatically_install_updates));
}

test "settings about: Devices retains remote controls and no longer offers app updates" {
    var h: Harness = undefined;
    try open(&h, .devices);
    defer h.deinit();
    try testing.expect(h.t.hasText("Allow remote control"));
    try testing.expect(h.t.hasText("Build box"));
    try testing.expect(!h.t.hasText("Check for updates"));
    try testing.expect(!h.t.hasText(automatic));
    try testing.expect(!h.t.hasText("Automatic update checks"));
}

test "settings about: saved section key opens About and restart appears only after staging" {
    var h: Harness = undefined;
    try open(&h, .files);
    defer h.deinit();
    const about = Section.fromKey("about") orelse return error.MissingAboutSection;
    try testing.expectEqualStrings(label, about.label());
    try testing.expectEqual(@as(?Section, .devices), Section.fromKey("devices"));
    h.a.settings.apply(
        \\{"settingsSection":"about","filesWordWrap":true}
    );
    const version = "99.0.1";
    @memcpy(h.a.release.latest[0..version.len], version);
    h.a.release.latest_len = version.len;
    h.a.release.succeeded = true;
    h.t.settle(0.3);
    try testing.expectEqual(about, h.a.settings.section);
    try testing.expect(h.a.settings.get(.files_word_wrap));
    try testing.expect(h.t.hasText("Update to v99.0.1"));
    try testing.expect(!h.t.hasText("Restart to update"));
    h.a.updates.setAppInstalled(version);
    h.t.settle(0.2);
    try testing.expect(h.t.hasText("Restart to update"));
    try testing.expect(!h.t.hasText("Update to v99.0.1"));
}

test "settings about: Space and Return toggle the automatic setting once each" {
    var h: Harness = undefined;
    try open(&h, .about);
    defer h.deinit();
    for (h.t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, "Check for updates")) continue;
        h.t.ctx.focus = item.id;
        break;
    } else return error.MissingUpdateCheck;
    h.t.settle(0.1);
    h.t.key(.tab);
    h.t.settle(0.1);
    const row = h.t.ctx.focus;
    try testing.expect(row != 0);
    try testing.expect(h.a.settings.get(.automatically_install_updates));
    h.press(.{ .key = ' ' });
    try testing.expect(!h.a.settings.get(.automatically_install_updates));
    try testing.expectEqual(row, h.t.ctx.focus);
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.id != row) continue;
        try testing.expectEqualStrings(automatic, item.label);
        try testing.expect(item.enabled and !item.selected);
        break;
    } else return error.MissingAutomaticLabel;
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(h.a.settings.get(.automatically_install_updates));
    try testing.expect(!h.a.updates.app_downloading);
}

test "settings about: release notes target the installed version tag" {
    const url = @import("view_settings_about.zig").releaseNotesUrl();
    try testing.expectEqualStrings("https://github.com/justrach/nanoharness/releases/tag/v" ++ @import("build_info").version, url);
}
