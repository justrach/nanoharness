//! Tests for system-wide dictation & speak-to-translate integration inside CodeGraff.
const std = @import("std");
const testing = std.testing;
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const App = @import("app.zig").App;
const local = @import("dictation_local.zig");
const global = @import("app_dictation_global.zig");
const machine = @import("dictation_machine.zig");
const shortcut = @import("dictation_shortcut.zig");
const history_mod = @import("dictation_history.zig");
const translate = @import("dictation_translate.zig");

test "global dictation: formatOutput applies tidy, replacements, lowercase, strip-period, and smart join" {
    const gpa = testing.allocator;
    const first = try global.formatOutput(
        gpa,
        " [MUSIC] Hello nano ui, um, world. ",
        "nano ui => nanoui\num =>",
        false,
        false,
        "",
        true,
    );
    defer gpa.free(first);
    try testing.expectEqualStrings("Hello nanoui, world.", first);

    const joined_second = try global.formatOutput(
        gpa,
        "and it works.",
        "",
        false,
        true,
        first,
        true,
    );
    defer gpa.free(joined_second);
    try testing.expectEqualStrings(" And it works", joined_second);

    const lowered = try global.formatOutput(
        gpa,
        "Send To Sam.",
        "",
        true,
        true,
        "",
        false,
    );
    defer gpa.free(lowered);
    try testing.expectEqualStrings("send to sam", lowered);
}

test "global dictation: settings store persists flags, trigger mode, shortcut, target language, and replacements" {
    const gpa = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const dir = try tmp.dir.realPathFileAlloc(testing.io, ".", gpa);
    defer gpa.free(dir);
    var env: std.process.Environ.Map = .init(gpa);
    defer env.deinit();
    try env.put("HARNESS_DATA_DIR", dir);

    {
        var a: App = .init(gpa, testing.io, 1);
        defer a.deinit();
        a.offscreen = true;
        a.settings.deinit();
        a.settings = @import("settings.zig").Store.open(gpa, testing.io, &env);

        try testing.expect(!a.settings.get(.global_dictation_enabled));
        a.settings.set(.global_dictation_enabled, true);
        a.settings.set(.global_dictation_translate, true);
        a.settings.set(.global_dictation_no_final_period, true);
        global.setMode(&a, .tap);
        global.setTranslateTarget(&a, .ja);
        global.setRetention(&a, .week);
        global.setShortcut(&a, .fallback);
        global.setReplacementsText(&a, "code graph => CodeGraff");
    }

    var reloaded = @import("settings.zig").Store.open(gpa, testing.io, &env);
    defer reloaded.deinit();
    try testing.expect(reloaded.get(.global_dictation_enabled));
    try testing.expect(reloaded.get(.global_dictation_translate));
    try testing.expect(reloaded.get(.global_dictation_no_final_period));
    try testing.expectEqual(machine.Mode.tap, machine.Mode.fromKey(reloaded.text("globalDictationMode")));
    try testing.expectEqual(translate.Target.ja, translate.Target.fromKey(reloaded.text("globalDictationTranslateTarget")));
    try testing.expectEqual(history_mod.Retention.week, history_mod.Retention.fromKey(reloaded.text("globalDictationRetention")));
    try testing.expectEqualStrings("code graph => CodeGraff", reloaded.text("globalDictationReplacements") orelse "");
    try testing.expect(shortcut.Choice.decode(reloaded.text("globalDictationShortcut").?).?.eql(.fallback));
}

test "global dictation: Settings › Agents renders System-Wide Dictation, Speak-to-Translate, Replacements, and History headlessly" {
    if (!local.supported) return error.SkipZigTest;
    theme.registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.account.scope = .local;
    a.view.settings_open = true;
    a.settings.setSection(.harnesses);

    // Populate a synthetic dictation history entry to exercise history list rendering.
    const h = global.ensureHistory(&a) orelse return error.MissingHistory;
    h.add(.{ .text = "Translated phrase here", .raw = "Phrase here", .ms = 140, .model = "Cohere 2B" }, 1000, null);

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 960, .theme = theme.ui(false) });
    defer t.deinit();
    t.settle(1);

    try testing.expect(t.hasText("Transcription"));
    try testing.expect(t.hasText("Parakeet (On-device)"));

    a.view.agents.dictation_tab = .system;
    t.settle(1);
    try testing.expect(t.hasText("System-Wide Dictation"));

    a.view.agents.dictation_tab = .translate;
    t.settle(1);
    try testing.expect(t.hasText("Speak-to-Translate"));
    try testing.expect(t.hasText("Output & Replacements"));

    a.view.agents.dictation_tab = .history;
    t.settle(1);
    try testing.expect(t.hasText("Voice Stats & Backup"));
    try testing.expect(t.hasText("Words"));
    try testing.expect(t.hasText("Dictations"));
    try testing.expect(t.hasText("Choose Backup Folder…"));
    try testing.expect(t.hasText("Copy Summary"));
    try testing.expect(t.hasText("Recent Dictations"));
    try testing.expect(t.hasText("Translated phrase here"));
}
