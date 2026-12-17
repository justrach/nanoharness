//! Searchable section descriptions and task-oriented aliases; no settings data.
const std = @import("std");
const Section = @import("settings.zig").Section;

pub fn description(section: Section) []const u8 {
    return switch (section) {
        .account => "CodeGraff profile, member card and sync",
        .appearance => "Fonts, text size, themes and motion",
        .notifications => "Sounds, alerts and anonymous performance sharing",
        .shortcuts => "Keyboard shortcuts, sending and completion",
        .files => "Autosave, word wrap and project folders",
        .browsing => "Where GitHub PR and issue links open",
        .harnesses => "Installed agents and run preferences",
        .agents => "Provider sign-in, usage and cloud sandboxes",
        .mcp => "Connect tools and MCP servers",
        .extensions => "Trusted native plugin panels and actions",
        .github_ci => "Repositories, CI runners and checks",
        .devices => "Connected computers and app updates",
        .usage => "Local model usage, token counts by CodeGraff, Codex and Antigravity",
        .archived => "Find and restore archived conversations",
    };
}

pub const computer_use_turn_label = "Allow clicking and typing";
const computer_use = if (@import("builtin").os.tag == .macos)
    "computer use accessibility screen recording input whole screen screenshots permissions nanocua type " ++ computer_use_turn_label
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
        .account => "profile member card join date sign in out cloud sync avatar",
        .appearance => "font typeface typography text size zoom conversation width reading colors dark light compact animation reduce motion before after design preview comparison visual diff switch theme default system auto",
        .notifications => "privacy telemetry metrics responsiveness scroll statistics consent sound volume banner",
        .shortcuts => "keys hotkey enter return slash commands suggestions stop escape",
        .files => "hidden ignored directory starting folder editor save wrap",
        .browsing => "browser native internal external GitHub pull request PR issue transcript URL link opening",
        .harnesses => "models context compaction titles installed agent nanoattention flint inkling qwen4 local metal transcription parakeet cohere dictation voice " ++ computer_use,
        .agents => "login authentication credentials account token subscription billing",
        .mcp => "integration tools protocol server",
        .extensions => "plugins extensions native panels controls callbacks github runners workers",
        .github_ci => "continuous integration build test runner repository GitHub",
        .devices => "update release version hourly install automatic background download restart computer host remote desktop control relay approve approval chip pair pairing device key",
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
    try t.expect(matches(.devices, "hourly updates"));
    try t.expect(matches(.devices, "automatic updates"));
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
