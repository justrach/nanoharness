//! Searchable section descriptions, every setting's own title and the
//! everyday words for both; no settings data.
const std = @import("std");
const builtin = @import("builtin");
const shortcuts = @import("shortcuts.zig");
const Section = @import("settings.zig").Section;

pub fn description(section: Section) []const u8 {
    return switch (section) {
        .account => "CodeGraff profile, member card and sync",
        .appearance => "Fonts, text size, themes and motion",
        .notifications => "Sounds, alerts and anonymous performance sharing",
        .shortcuts => "Keyboard shortcuts and sending messages",
        .files => "Autosave, word wrap and project folders",
        .browsing => "Where GitHub PR and issue links open",
        .harnesses => "Installed agents and run preferences",
        .agents => "Provider sign-in, usage and cloud sandboxes",
        .mcp => "Connect tools and MCP servers",
        .extensions => "Trusted native plugin panels and actions",
        .github_ci => "Repositories, CI runners and checks",
        .devices => "Connected computers, pairing and remote control",
        .about => "App version, automatic updates and release notes",
        .usage => "Local model usage, token counts by CodeGraff, Codex and Antigravity",
        .archived => "Find and restore archived conversations",
    };
}

pub const computer_use_turn_label = "Allow clicking and typing";
pub const keep_awake_label = "Keep awake while agents work";
const keep_awake_words = "prevent idle sleep battery power";
const computer_use = if (@import("builtin").os.tag == .macos)
    "computer use accessibility screen recording input whole screen screenshots permissions nanocua type other MCP clients " ++ computer_use_turn_label
else
    "";

/// A direct result for specific tasks. Short fragments like “a” still show Agents.
pub fn matchesComputerUse(query: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, query, " \t\r\n");
    var specific = false;
    while (words.next()) |word| {
        if (!contains(computer_use, word)) return false;
        if (word.len >= 3 and !std.ascii.eqlIgnoreCase(word, "and")) specific = true;
    }
    return specific;
}

fn keywords(section: Section) []const u8 {
    return switch (section) {
        .account => "account profile member card join date sign in out cloud sync avatar",
        .appearance => "font typeface typography text size zoom conversation width reading colors dark light compact animation reduce motion before after design preview comparison visual diff switch theme default system auto",
        .notifications => "privacy telemetry metrics responsiveness scroll statistics consent sound volume banner",
        .shortcuts => "keys hotkey keybinding enter return stop escape",
        .files => "hidden ignored directory starting folder editor save wrap",
        .browsing => "browser native internal external GitHub pull request PR issue transcript URL link opening",
        .harnesses => "models context compaction titles installed agent nanoattention flint inkling qwen4 local metal claude codex " ++ keep_awake_label ++ " " ++ keep_awake_words ++ " " ++ computer_use,
        .agents => "login log in authentication credentials account token subscription billing claude codex api key limit remaining quota credits",
        .mcp => "integration tools protocol server",
        .extensions => "plugins extensions native panels controls callbacks github runners workers",
        .github_ci => "continuous integration build test runner repository GitHub concurrent jobs",
        .about => "update check upgrade hourly install automatic background download restart changelog build codegraff",
        .devices => "computer host remote desktop control relay approve approval chip pair pairing device key",
        .usage => "tokens model usage token counts local usage codex",
        .archived => "archive restore recover sessions chats history",
    };
}

pub fn matches(section: Section, query: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, query, " \t\r\n");
    while (words.next()) |word| {
        if (!contains(section.label(), word) and !contains(section.group(), word) and
            !contains(description(section), word) and !contains(keywords(section), word)) return false;
    }
    return true;
}

/// A setting as its page draws it: `title` is the row's own, word for word
/// (the page is scrolled to it by that title), and `words` what else a
/// person might call it.
pub const Row = struct { section: Section, title: []const u8, words: []const u8 = "" };

const windows = builtin.os.tag == .windows;

pub const rows = [_]Row{
    .{ .section = .account, .title = "Session sync", .words = "cloud devices chats" },
    .{ .section = .appearance, .title = "Interface font", .words = "typeface typography" },
    .{ .section = .appearance, .title = "Text size", .words = "bigger smaller larger font zoom interface scale" },
    .{ .section = .appearance, .title = "Conversation width", .words = "wider narrower column" },
    .{ .section = .appearance, .title = "Theme", .words = "themes colors palette" },
    .{ .section = .appearance, .title = "Conversation" },
    .{ .section = .appearance, .title = "Default system theme", .words = "dark mode light mode auto" },
    .{ .section = .appearance, .title = "Light theme", .words = "light mode colors" },
    .{ .section = .appearance, .title = "Dark theme", .words = "dark mode night colors" },
    .{ .section = .appearance, .title = "Accent color", .words = "colour highlight" },
    .{ .section = .appearance, .title = "Theme library", .words = "import custom themes" },
    .{ .section = .appearance, .title = "Backdrop studio", .words = "background wallpaper animated scene" },
    .{ .section = .appearance, .title = "Frosted glass", .words = "transparent blur window background" },
    .{ .section = .appearance, .title = "Mode preset", .words = "zen developer design workspace layout" },
    .{ .section = .appearance, .title = "Open workspaces", .words = "sidebar tabs" },
    .{ .section = .appearance, .title = "Git & branch controls", .words = "checkout worktree pull request" },
    .{ .section = .appearance, .title = "Prompt rail", .words = "jump" },
    .{ .section = .appearance, .title = "Actions toolbar", .words = "build run buttons" },
    .{ .section = .appearance, .title = "Grouped sidebar sections", .words = "grouping projects folders" },
    .{ .section = .appearance, .title = "Row branch & agent badges", .words = "sidebar" },
    .{ .section = .appearance, .title = "Project & activity filters", .words = "sidebar sort status" },
    .{ .section = .appearance, .title = "Compact mode", .words = "collapse thinking tool calls" },
    .{ .section = .appearance, .title = "Design before & after", .words = "comparison preview" },
    .{ .section = .appearance, .title = "Reduce motion", .words = "animation" },
    .{ .section = .appearance, .title = "Motion physics", .words = "animation speed spring" },
    .{ .section = .appearance, .title = "Live preview", .words = "motion animation" },
} ++ (if (@import("haptic_drags.zig").offered) [_]Row{
    .{ .section = .appearance, .title = "Haptic feedback", .words = "trackpad vibration" },
} else [_]Row{}) ++ [_]Row{
    .{ .section = .notifications, .title = "Session sounds", .words = "mute volume audio" },
    .{ .section = .notifications, .title = "Task completed", .words = "sound finished done" },
    .{ .section = .notifications, .title = "Input required", .words = "sound question" },
    .{ .section = .notifications, .title = "Errors and disconnections", .words = "sound failed" },
    .{ .section = .notifications, .title = "Attaching files", .words = "sound paste drop" },
    .{ .section = .notifications, .title = "Desktop notifications", .words = "alerts banner" },
    .{ .section = .notifications, .title = "Only when in the background", .words = "notifications banner" },
    .{ .section = .notifications, .title = "Share anonymous responsiveness stats", .words = "privacy telemetry analytics" },
    .{ .section = .shortcuts, .title = "Send messages with", .words = "enter return new line" },
    .{ .section = .shortcuts, .title = "Messages while the agent is working", .words = "queue steer" },
    .{ .section = .shortcuts, .title = "Stop active agent with Escape", .words = "interrupt cancel" },
    .{ .section = .files, .title = "Autosave", .words = "automatically save" },
    .{ .section = .files, .title = "Word wrap", .words = "long lines editor" },
    .{ .section = .files, .title = "Show all files", .words = "hidden ignored" },
    .{ .section = .files, .title = "New project starting folder", .words = "default directory location" },
    .{ .section = .browsing, .title = "Open GitHub links in CodeGraff", .words = "browser" },
    .{ .section = .harnesses, .title = "Transcription", .words = "dictation voice microphone parakeet cohere speech" },
    .{ .section = .harnesses, .title = "Experimental Graff ACP child agents", .words = "subagents" },
    .{ .section = .harnesses, .title = "Experimental: Bots", .words = "routines" },
    .{ .section = .harnesses, .title = "Session titles", .words = "chat names rename" },
    .{ .section = .harnesses, .title = "Title harness", .words = "chat names agent" },
    .{ .section = .harnesses, .title = "Title model", .words = "chat names" },
    .{ .section = .harnesses, .title = "Access", .words = "autonomy full read only permission permissions approval approve ask" },
    .{ .section = .harnesses, .title = keep_awake_label, .words = keep_awake_words },
    .{ .section = .harnesses, .title = "First-run setup", .words = "onboarding welcome replay" },
    .{ .section = .about, .title = if (windows) "Download updates automatically" else "Install updates automatically", .words = "upgrade new version" },
    .{ .section = .devices, .title = "Device pairing", .words = "pair phone" },
    .{ .section = .devices, .title = "Allow remote control", .words = "phone relay" },
    .{ .section = .archived, .title = @import("archive_close.zig").settings_title, .words = "tab archiving" },
};

/// One search result: a page, or the setting on it called `title`.
pub const Found = struct { section: Section, title: ?[]const u8 = null };
pub const max_found = std.enums.values(Section).len + rows.len + shortcuts.all.len;

/// Every result, the likeliest first, which is what Return opens: a setting
/// typed by its own name; a page whose name has the words; settings with
/// them in their title, then in what else they are called; the pages about
/// them; and the shortcuts named so.
pub fn search(query: []const u8, buf: *[max_found]Found) []Found {
    return searchForDevice(query, true, buf);
}

pub fn searchForDevice(query: []const u8, local: bool, buf: *[max_found]Found) []Found {
    var n: usize = 0;
    const whole = std.mem.trim(u8, query, " \t\r\n");
    const by_title = namesARow(whole);
    for (0..6) |rank| {
        for (Section.all) |s| {
            // Account used to be the name of the sync page. Keep that
            // shortcut ahead of the provider list, including while typing.
            const profile = s == .account and std.ascii.startsWithIgnoreCase("account", whole);
            const at: usize = if (profile or named(s.label(), "", whole)) 1 else 4;
            if (at == rank and matches(s, whole)) add(buf, &n, .{ .section = s });
        }
        if (by_title) for (rows) |r| {
            if ((!local or !@import("dictation_local.zig").supported) and std.mem.eql(u8, r.title, "Transcription")) continue;
            const at: usize = if (std.ascii.eqlIgnoreCase(r.title, whole)) 0 else if (named(r.title, "", whole)) 2 else 3;
            if (at == rank and named(r.title, r.words, whole)) add(buf, &n, .{ .section = r.section, .title = r.title });
        };
        if (by_title) for (shortcuts.all) |sc| {
            const at: usize = if (std.ascii.eqlIgnoreCase(sc.title, whole)) 0 else 5;
            if (at == rank and named(sc.title, "", whole)) add(buf, &n, .{ .section = .shortcuts, .title = sc.title });
        };
    }
    return buf[0..n];
}

fn add(buf: *[max_found]Found, n: *usize, f: Found) void {
    buf[n.*] = f;
    n.* += 1;
}

/// Whether every word typed is in one of the two.
fn named(title: []const u8, others: []const u8, query: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, query, " \t\r\n");
    while (words.next()) |word| if (!contains(title, word) and !contains(others, word)) return false;
    return true;
}

/// A letter or two finds pages only: they are in most titles.
fn namesARow(query: []const u8) bool {
    var words = std.mem.tokenizeAny(u8, query, " \t\r\n");
    while (words.next()) |word| if (word.len >= 3) return true;
    return false;
}

fn contains(hay: []const u8, needle: []const u8) bool {
    if (needle.len > hay.len) return false;
    for (0..hay.len - needle.len + 1) |i| if (std.ascii.eqlIgnoreCase(hay[i..][0..needle.len], needle)) return true;
    return false;
}

test "settings discovery searches task words across section metadata" {
    const t = std.testing;
    try t.expect(matches(.browsing, "GitHub links"));
    try t.expect(matches(.browsing, "external PR"));
    try t.expect(matches(.notifications, "privacy telemetry"));
    try t.expect(matches(.about, "hourly updates"));
    try t.expect(matches(.about, "automatic updates"));
    try t.expect(matches(.devices, "remote control"));
    try t.expect(matches(.devices, "pair a device"));
    try t.expect(matches(.appearance, "font motion"));
    try t.expect(matches(.appearance, "before after design"));
    try t.expect(!matches(.appearance, "menu aim"));
    // Typography, the first section of Appearance.
    try t.expect(matches(.appearance, "font"));
    try t.expect(matches(.appearance, "text size"));
    try t.expect(matches(.appearance, "conversation width"));
    try t.expect(matches(.appearance, "typeface"));
    try t.expect(!matches(.files, "GitHub links"));
    try t.expect(!matches(.browsing, "GitHub nonsense"));
    try t.expect(matches(.browsing, " \t "));
}

fn firstFor(query: []const u8, buf: *[max_found]Found) ?Found {
    const found = search(query, buf);
    return if (found.len > 0) found[0] else null;
}

test "settings discovery finds each setting by its own title, first" {
    const t = std.testing;
    var buf: [max_found]Found = undefined;
    for (rows) |r| {
        if (!@import("dictation_local.zig").supported and std.mem.eql(u8, r.title, "Transcription")) {
            try t.expect(firstFor(r.title, &buf) == null);
            continue;
        }
        const f = firstFor(r.title, &buf) orelse return error.MissingSetting;
        try t.expectEqual(r.section, f.section);
        try t.expectEqualStrings(r.title, f.title orelse return error.FoundOnlyThePage);
    }
    for (shortcuts.all) |sc| {
        const f = firstFor(sc.title, &buf) orelse return error.MissingShortcut;
        try t.expectEqual(Section.shortcuts, f.section);
        try t.expectEqualStrings(sc.title, f.title orelse return error.FoundOnlyThePage);
    }
}

test "settings discovery finds settings by everyday words and pages by theirs" {
    const t = std.testing;
    var buf: [max_found]Found = undefined;
    for ([_][2][]const u8{
        .{ "text size", "Text size" },
        .{ "bigger", "Text size" },
        .{ "compact", "Compact mode" },
        .{ "mute", "Session sounds" },
        .{ "grouping", "Grouped sidebar sections" },
        .{ "dark mode", "Default system theme" },
        .{ "permission", "Access" },
        .{ "zen", "Mode preset" },
    }) |case| try t.expectEqualStrings(case[1], (firstFor(case[0], &buf) orelse return error.NothingFound).title orelse return error.FoundOnlyThePage);
    for ([_][]const u8{ "claude", "codex", "api key", "limit" }) |word| {
        const found = search(word, &buf);
        const listed = for (found) |f| {
            if (f.section == .agents) break true;
        } else false;
        if (!listed) std.debug.print("\"{s}\" does not find Accounts\n", .{word});
        try t.expect(listed);
    }
    // A page's own name finds the page before the settings that share it.
    try t.expect((firstFor("notifications", &buf) orelse return error.NothingFound).title == null);
    try t.expectEqual(@as(usize, 0), search("zzzzzzzz", &buf).len);
    try t.expectEqual(@as(usize, 0), search("menu aim", &buf).len);
    try t.expectEqual(@as(usize, 0), search("GitHub nonsense", &buf).len);
    // A letter or two lists pages only.
    for (search("a", &buf)) |f| try t.expect(f.title == null);
}
