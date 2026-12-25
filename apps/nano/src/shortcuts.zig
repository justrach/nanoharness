//! The shortcuts a person can rebind, as the GPUI app keeps them
//! (crates/ui/src/settings.rs `ShortcutId`, `KeymapConfig`): each one's
//! name in `ui-settings.json`'s `keymap`, its label, group and description
//! on Settings › Shortcuts, and its macOS default. Combinations are stored
//! platform-neutral ("mod-shift-r") and shown as the platform writes them
//! (`platformBadge`): "⇧⌘R" on the Mac, "Ctrl+Shift+R" elsewhere.
const std = @import("std");
const ui = @import("nanoui").ui;

pub const Group = enum {
    files,
    browser,
    panels,
    sessions,
    projects,
    jump,

    pub fn label(g: Group) []const u8 {
        return switch (g) {
            .files => "Files",
            .browser => "Browser",
            .panels => "Panels",
            .sessions => "Sessions",
            .projects => "Projects",
            .jump => "Jump to session",
        };
    }
};

pub const Shortcut = struct {
    /// Its key in `keymap` ("jumpSession" holds nine, `slot` picks one).
    key: []const u8,
    slot: ?u8 = null,
    group: Group,
    title: []const u8,
    description: []const u8,
    default: []const u8,
};

const jump_description = "Open the session at this place in the sidebar list.";

/// The GPUI app's Appshot capture key (Control-Option-Space on the Mac,
/// `ShortcutId::CaptureAppshot`). Nano has no capture and shows no row for
/// it; the file keeps it as saved.
pub const appshot: Shortcut = .{ .key = "captureAppshot", .group = .sessions, .title = "Capture Appshot", .description = "", .default = "ctrl-alt-space" };

pub const split_right: Shortcut = .{ .key = "splitTerminal", .group = .panels, .title = "Split chat right", .description = "Split the chat column to the right, like Ghostty ⌘D, with a new chat in the new pane.", .default = "mod-d" };
pub const new_chat: Shortcut = .{ .key = "newSession", .group = .sessions, .title = "New chat", .description = "Open a new chat tab, preserving the current chat and split layout.", .default = "mod-t" };

/// In the page's order (`ShortcutId::ALL`, Appshots' left out). The keys
/// stay the GPUI app's (`splitTerminal`), so saved bindings still load; the
/// titles say what the keys do here.
pub const all = [_]Shortcut{
    .{ .key = "saveFile", .group = .files, .title = "Save file", .description = "Save the active workspace file.", .default = "mod-s" },
    .{ .key = "browserReload", .group = .browser, .title = "Reload browser page", .description = "Reload the focused browser tab.", .default = "mod-shift-r" },
    .{ .key = "toggleSidebar", .group = .panels, .title = "Toggle left sidebar", .description = "Show or hide sessions and settings navigation.", .default = "mod-b" },
    .{ .key = "toggleChanges", .group = .panels, .title = "Toggle right sidebar", .description = "Show or hide the right sidebar for the current session.", .default = "mod-r" },
    .{ .key = "toggleFiles", .group = .panels, .title = "Toggle files panel", .description = "Show or hide the files panel for the current session.", .default = "mod-e" },
    .{ .key = "toggleTerminal", .group = .panels, .title = "Toggle terminal", .description = "Show or hide the terminal for the current session.", .default = "mod-j" },
    .{ .key = "showArtifacts", .group = .panels, .title = "Show artifacts", .description = "Open this chat's artifacts and generated pages in the side panel.", .default = "mod-alt-a" },
    split_right,
    .{ .key = "splitTerminalDown", .group = .panels, .title = "Split chat down", .description = "Split the chat column downward, with a new chat in the new pane.", .default = "" },
    new_chat,
    .{ .key = "openModelPicker", .group = .sessions, .title = "Open model picker", .description = "Open the model picker for the current session.", .default = "mod-/" },
    .{ .key = "nextSession", .group = .sessions, .title = "Next tab or session", .description = "Switch to the next tab when two or more are open; otherwise select the next session in the sidebar.", .default = "ctrl-tab" },
    .{ .key = "prevSession", .group = .sessions, .title = "Previous tab or session", .description = "Switch to the previous tab when two or more are open; otherwise select the previous session in the sidebar.", .default = "ctrl-shift-tab" },
    .{ .key = "archiveSession", .group = .sessions, .title = "Archive session", .description = "Move the current session to the archived shelf.", .default = "mod-shift-a" },
    .{ .key = "closeTabWithoutArchiving", .group = .sessions, .title = "Close tab without archiving", .description = "Close the focused pane or tab without archiving, regardless of the archive-on-close setting.", .default = "mod-alt-w" },
    .{ .key = "reopenClosedTab", .group = .sessions, .title = "Reopen closed tab", .description = "Reopen the most recently closed chat tab where it was; press again for earlier ones.", .default = "mod-shift-t" },
    .{ .key = "newProject", .group = .projects, .title = "New project", .description = "Open the new project dialog.", .default = "mod-shift-n" },
    .{ .key = "openProjectPicker", .group = .projects, .title = "Open project picker", .description = "Open the project picker to switch the project new sessions run in.", .default = "mod-shift-p" },
} ++ jumps();

fn jumps() [9]Shortcut {
    var out: [9]Shortcut = undefined;
    for (&out, 0..) |*s, i| s.* = .{
        .key = "jumpSession",
        .slot = @intCast(i),
        .group = .jump,
        .title = std.fmt.comptimePrint("Jump to session {d}", .{i + 1}),
        .description = jump_description,
        .default = std.fmt.comptimePrint("mod-{d}", .{i + 1}),
    };
    return out;
}

/// The read-only group under them: the window's own keys
/// (`fixed_rows`, from the live keymap on macOS). None repeats a rebindable
/// row: those keys follow the binding, so a fixed copy would go stale.
pub const Fixed = struct { title: []const u8, combo: []const u8 = "", chord: ?ui.Shortcut = null };
pub const fixed_label = "Panes, tabs and the composer";
pub const fixed = [_]Fixed{
    .{ .title = "Close the pane (back to one column)", .combo = "mod-w" },
    .{ .title = "Next pane", .combo = "mod-]" },
    .{ .title = "Previous pane", .combo = "mod-[" },
    .{ .title = "Move to the pane on the left", .combo = "mod-alt-left" },
    .{ .title = "Move to the pane on the right", .combo = "mod-alt-right" },
    .{ .title = "Move to the pane above", .combo = "mod-alt-up" },
    .{ .title = "Move to the pane below", .combo = "mod-alt-down" },
    .{ .title = "Grow the pane to the left", .chord = resizePane(ui.Shortcut.left) },
    .{ .title = "Grow the pane to the right", .chord = resizePane(ui.Shortcut.right) },
    .{ .title = "Grow the pane up", .chord = resizePane(ui.Shortcut.up) },
    .{ .title = "Grow the pane down", .chord = resizePane(ui.Shortcut.down) },
    .{ .title = "Make all panes the same size", .combo = "mod-ctrl-=" },
    .{ .title = "Zoom the pane (and back)", .chord = zoom_pane },
    .{ .title = "Next chat tab", .combo = "mod-shift-]" },
    .{ .title = "Previous chat tab", .combo = "mod-shift-[" },
    .{ .title = "First chat tab (2–8 for the next ones)", .combo = "ctrl-1" },
    .{ .title = "Last chat tab", .combo = "ctrl-9" },
    .{ .title = "Jump to the message box", .combo = "mod-l" },
    .{ .title = "Scroll the chat up", .combo = "Page Up" },
    .{ .title = "Scroll the chat down", .combo = "Page Down" },
    .{ .title = "Go to the top of the chat (with an empty message box)", .combo = "mod-up" },
    .{ .title = "Go to the newest message (with an empty message box)", .combo = "mod-down" },
    .{ .title = "Write the message on a full page (and back)", .combo = "mod-shift-e" },
    .{ .title = command_palette_title, .combo = "mod-k" },
    .{ .title = "Visual tab overview", .combo = "mod-shift-\\" },
    .{ .title = "Enter or exit full screen", .chord = full_screen },
    .{ .title = "Toggle Zen / Developer mode", .chord = cycle_ui_mode },
    .{ .title = "Toggle Design Canvas", .chord = toggle_design_canvas },
    .{ .title = "Search sessions", .combo = "mod-f" },
    .{ .title = "Next session that needs you", .chord = next_needing_you },
    .{ .title = "Next active chat", .chord = next_active_chat },
    .{ .title = "Previous active chat", .chord = previous_active_chat },
    .{ .title = "Settings", .combo = "mod-," },
    .{ .title = "Bigger text (zoom in)", .combo = "mod-=" },
    .{ .title = "Smaller text (zoom out)", .combo = "mod--" },
    .{ .title = "Actual size (reset zoom)", .combo = "mod-0" },
};

fn badgeParts(combo: []const u8) struct { mods: []const u8, key: []const u8 } {
    // In a binding such as `mod-alt--`, the final hyphen is the key.
    const separators = if (std.mem.endsWith(u8, combo, "--")) combo[0 .. combo.len - 1] else combo;
    const cut = std.mem.lastIndexOfScalar(u8, separators, '-') orelse return .{ .mods = "", .key = combo };
    return .{ .mods = combo[0..cut], .key = combo[cut + 1 ..] };
}

/// "mod-shift-n" as a key-cap shows it, "⇧⌘N" (`badge_combo` on the Mac):
/// the modifiers' glyphs in ⌃⌥⇧⌘ order, then the key, its first letter
/// upper case.
pub fn badge(buf: []u8, combo: []const u8) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    const parts = badgeParts(combo);
    const order = [_][2][]const u8{ .{ "ctrl", "⌃" }, .{ "alt", "⌥" }, .{ "shift", "⇧" }, .{ "mod", "⌘" } };
    for (order) |o| {
        var it = std.mem.splitScalar(u8, parts.mods, '-');
        while (it.next()) |part| if (std.mem.eql(u8, part, o[0])) {
            w.writeAll(o[1]) catch {};
            break;
        };
    }
    if (parts.key.len > 0) {
        w.writeByte(std.ascii.toUpper(parts.key[0])) catch {};
        w.writeAll(parts.key[1..]) catch {};
    }
    return w.buffered();
}

/// Platform-aware compact shortcut badge: Mac uses glyphs (`⇧⌘R`), while
/// Windows and Linux show readable modifier names (`Ctrl+Shift+R`).
pub fn platformBadgeFor(os: std.Target.Os.Tag, buf: []u8, combo: []const u8) []const u8 {
    if (os == .macos) return badge(buf, combo);
    var w: std.Io.Writer = .fixed(buf);
    const parts = badgeParts(combo);
    const order = [_][2][]const u8{ .{ "ctrl", "Ctrl" }, .{ "mod", "Ctrl" }, .{ "alt", "Alt" }, .{ "shift", "Shift" } };
    var wrote_ctrl = false;
    for (order) |o| {
        var it = std.mem.splitScalar(u8, parts.mods, '-');
        while (it.next()) |part| if (std.mem.eql(u8, part, o[0])) {
            if (std.mem.eql(u8, o[1], "Ctrl")) {
                if (wrote_ctrl) break;
                wrote_ctrl = true;
            }
            w.writeAll(o[1]) catch {};
            w.writeByte('+') catch {};
            break;
        };
    }
    if (parts.key.len > 0) {
        w.writeByte(std.ascii.toUpper(parts.key[0])) catch {};
        w.writeAll(parts.key[1..]) catch {};
    }
    return w.buffered();
}

pub fn platformBadge(buf: []u8, combo: []const u8) []const u8 {
    return platformBadgeFor(@import("builtin").os.tag, buf, combo);
}

/// A pressed combination as stored: mod, ctrl, alt, shift, then the key
/// (`combo_from_keystroke_on`); null without Control, Option or Command, or
/// for a key a shortcut can't use.
pub fn fromShortcut(buf: []u8, s: ui.Shortcut) ?[]const u8 {
    if (!s.cmd and !s.ctrl and !s.alt) return null;
    const S = ui.Shortcut;
    var ascii: [1]u8 = undefined;
    const key: []const u8 = switch (s.key) {
        ' ' => "space",
        S.tab => "tab",
        S.enter => "enter",
        S.escape => return null,
        S.up => "up",
        S.down => "down",
        S.left => "left",
        S.right => "right",
        else => blk: {
            if (s.key > 127) return null;
            ascii[0] = std.ascii.toLower(@intCast(s.key));
            break :blk &ascii;
        },
    };
    var w: std.Io.Writer = .fixed(buf);
    if (s.cmd) w.writeAll("mod-") catch return null;
    if (s.ctrl) w.writeAll("ctrl-") catch return null;
    if (s.alt) w.writeAll("alt-") catch return null;
    if (s.shift) w.writeAll("shift-") catch return null;
    w.writeAll(key) catch return null;
    return w.buffered();
}

/// Match saved intent against native keys, including mod's Control alias on
/// Linux/Windows. Serializing the physical key first loses that distinction.
pub fn matches(combo: []const u8, pressed: ui.Shortcut) bool {
    const S = ui.Shortcut;
    var want: S = .{ .key = 0 };
    var key = combo;
    while (true) {
        if (std.mem.startsWith(u8, key, "mod-")) {
            want.cmd = true;
            key = key[4..];
        } else if (std.mem.startsWith(u8, key, "ctrl-")) {
            want.ctrl = true;
            key = key[5..];
        } else if (std.mem.startsWith(u8, key, "alt-")) {
            want.alt = true;
            key = key[4..];
        } else if (std.mem.startsWith(u8, key, "shift-")) {
            want.shift = true;
            key = key[6..];
        } else break;
    }
    if (!want.cmd and !want.ctrl and !want.alt) return false;
    const names = .{ .{ "space", @as(u21, ' ') }, .{ "tab", S.tab }, .{ "enter", S.enter }, .{ "up", S.up }, .{ "down", S.down }, .{ "left", S.left }, .{ "right", S.right } };
    want.key = inline for (names) |entry| {
        if (std.mem.eql(u8, key, entry[0])) break entry[1];
    } else blk: {
        if (key.len != 1) return false;
        break :blk std.ascii.toLower(key[0]);
    };
    const expected = want.native();
    const actual = pressed.native();
    const actual_key = if (actual.key < 128) std.ascii.toLower(@as(u8, @intCast(actual.key))) else actual.key;
    return expected.key == actual_key and expected.cmd == actual.cmd and expected.ctrl == actual.ctrl and expected.alt == actual.alt and expected.shift == actual.shift;
}

/// ⌘↩ is the composer's, whatever the keymap says.
pub fn reserved(combo: []const u8) bool {
    return std.mem.eql(u8, combo, "mod-enter");
}

const testing = std.testing;

test "combinations shown and stored as the GPUI app's" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("⇧⌘R", platformBadgeFor(.macos, &buf, "mod-shift-r"));
    try testing.expectEqualStrings("⌥⌘W", platformBadgeFor(.macos, &buf, "mod-alt-w"));
    try testing.expectEqualStrings("⌃⇧Tab", platformBadgeFor(.macos, &buf, "ctrl-shift-tab"));
    try testing.expectEqualStrings("⌘/", platformBadgeFor(.macos, &buf, "mod-/"));
    var raw: [64]u8 = undefined;
    try testing.expectEqualStrings("⇧⌘R", platformBadgeFor(.macos, &buf, fromShortcut(&raw, .{ .key = 'r', .cmd = true, .shift = true }).?));
    try testing.expectEqualStrings("mod-alt-w", fromShortcut(&buf, .{ .key = 'w', .cmd = true, .alt = true }).?);
    try testing.expect(fromShortcut(&buf, .{ .key = 'r' }) == null);
    try testing.expect(fromShortcut(&buf, .{ .key = ui.Shortcut.escape, .cmd = true }) == null);
    try testing.expect(reserved("mod-enter"));
    try testing.expectEqual(@as(usize, 18 + 9), all.len);
    try testing.expectEqualStrings("mod-9", all[all.len - 1].default);
}

test "key-caps as the GPUI app's badges on the Mac (`badge_combos_use_mac_glyphs`)" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("⌘1", badge(&buf, "mod-1"));
    try testing.expectEqualStrings("⇧⌘A", badge(&buf, "mod-shift-a"));
    try testing.expectEqualStrings("⇧⌘N", badge(&buf, "shift-mod-n"));
    try testing.expectEqualStrings("⌃⌥⌘Space", badge(&buf, "mod-alt-ctrl-space"));
    try testing.expectEqualStrings("⌘,", badge(&buf, "mod-,"));
    try testing.expectEqualStrings("⌘K", badge(&buf, "mod-k"));
    try testing.expectEqualStrings("⌘J", platformBadgeFor(.macos, &buf, "mod-j"));
    try testing.expectEqualStrings("Ctrl+J", platformBadgeFor(.linux, &buf, "mod-j"));
    try testing.expectEqualStrings("Ctrl+Alt+D", chordBadgeFor(.windows, &buf, toggle_design_canvas));
    try testing.expectEqualStrings("Ctrl+Shift+M", chordBadgeFor(.linux, &buf, cycle_ui_mode));
    try testing.expectEqualStrings("⇧⌘M", chordBadgeFor(.macos, &buf, cycle_ui_mode));
}

test "key-caps preserve a literal minus on every desktop platform" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("⌥⌘-", platformBadgeFor(.macos, &buf, "mod-alt--"));
    try testing.expectEqualStrings("Ctrl+Alt+-", platformBadgeFor(.windows, &buf, "mod-alt--"));
    try testing.expectEqualStrings("Ctrl+Alt+-", platformBadgeFor(.linux, &buf, "ctrl-alt--"));
}

/// The command palette's key: fixed, as the GPUI app binds it
/// (`KeyBinding::new(&platform_combo("mod-k"), ToggleCommandPalette)`).
pub const command_palette: ui.Shortcut = .{ .key = 'k', .cmd = true };
pub const command_palette_title = "Command palette";

/// The New chat alias available even when its configurable key is cleared.
pub const new_chat_fallback: ui.Shortcut = .{ .key = 'n', .cmd = true };

/// Command maps to Control off macOS. Use a distinct chord there so Ctrl+Arrow
/// is available to editors and Ctrl+Alt+Arrow can still switch panes.
pub fn resizePane(key: u21) ui.Shortcut {
    return if (@import("builtin").os.tag == .macos)
        .{ .key = key, .cmd = true, .ctrl = true }
    else
        .{ .key = key, .ctrl = true, .alt = true, .shift = true };
}

const keymap_partition = @import("ux_rules.zig").KeymapPartition;
pub const cycle_ui_mode = windowShortcut(keymap_partition.cycle_ui_mode);
pub const toggle_design_canvas = windowShortcut(keymap_partition.toggle_design_canvas);

fn windowShortcut(chord: keymap_partition.Chord) ui.Shortcut {
    return .{ .key = chord.code, .cmd = chord.cmd, .ctrl = chord.ctrl, .alt = chord.alt, .shift = chord.shift };
}

/// The window's fixed keys that tooltips name (`fixed` lists them in
/// Settings); the view matches the same values.
pub const close_pane: ui.Shortcut = .{ .key = 'w', .cmd = true };
pub const search_sessions: ui.Shortcut = .{ .key = 'f', .cmd = true };
/// The next session with a question or a failure, in the sidebar's order.
pub const next_needing_you: ui.Shortcut = .{ .key = 'j', .cmd = true, .shift = true };
pub const next_active_chat: ui.Shortcut = .{ .key = ']', .cmd = true, .alt = true };
pub const previous_active_chat: ui.Shortcut = .{ .key = '[', .cmd = true, .alt = true };
pub const open_settings: ui.Shortcut = .{ .key = ',', .cmd = true };
pub const zoom_pane: ui.Shortcut = .{ .key = ui.Shortcut.enter, .cmd = true, .shift = true };
pub const tab_overview: ui.Shortcut = .{ .key = '\\', .cmd = true, .shift = true };
/// ⌃⌘F on the Mac; F11 elsewhere (the view also takes Ctrl+Cmd+F there).
pub const full_screen: ui.Shortcut = if (@import("builtin").os.tag == .macos) .{ .key = 'f', .cmd = true, .ctrl = true } else .{ .key = ui.Shortcut.f(11) };

fn chordBadgeFor(os: std.Target.Os.Tag, buf: []u8, chord: ui.Shortcut) []const u8 {
    var combo_buf: [64]u8 = undefined;
    const combo = fromShortcut(&combo_buf, chord) orelse {
        // A bare function key: "F11".
        if (!chord.shift and chord.key >= ui.Shortcut.f(1) and chord.key <= ui.Shortcut.f(20))
            return std.fmt.bufPrint(buf, "F{d}", .{chord.key - ui.Shortcut.f(1) + 1}) catch "";
        return "";
    };
    return platformBadgeFor(os, buf, combo);
}

test "fixed chords as the platform shows them" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("⌘W", chordBadgeFor(.macos, &buf, close_pane));
    try testing.expectEqualStrings("Ctrl+W", chordBadgeFor(.windows, &buf, close_pane));
    try testing.expectEqualStrings("⌘F", chordBadgeFor(.macos, &buf, search_sessions));
    try testing.expectEqualStrings("Ctrl+F", chordBadgeFor(.linux, &buf, search_sessions));
    try testing.expectEqualStrings("⌘,", chordBadgeFor(.macos, &buf, open_settings));
    try testing.expectEqualStrings("⇧⌘Enter", chordBadgeFor(.macos, &buf, zoom_pane));
    try testing.expectEqualStrings("⇧⌘\\", chordBadgeFor(.macos, &buf, tab_overview));
    try testing.expectEqualStrings("⌃⌘F", chordBadgeFor(.macos, &buf, .{ .key = 'f', .cmd = true, .ctrl = true }));
    try testing.expectEqualStrings("F11", chordBadgeFor(.linux, &buf, .{ .key = ui.Shortcut.f(11) }));
}

pub fn chordBadge(buf: []u8, chord: ui.Shortcut) []const u8 {
    return chordBadgeFor(@import("builtin").os.tag, buf, chord);
}

/// Keep fixed workspace mode and active-chat keys out of both recorded and
/// previously saved overrides, including native Control aliases.
pub fn isWorkspaceModeBinding(combo: []const u8) bool {
    return matches(combo, cycle_ui_mode) or matches(combo, toggle_design_canvas) or
        matches(combo, next_active_chat) or matches(combo, previous_active_chat);
}
