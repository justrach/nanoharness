//! Settings › Accounts by agent (docs/test-plans/accounts-by-agent.md),
//! driven as a person would under nanoui's Tester: each sign-in under the
//! agent that uses it, every row saying what is true, controls in words.
//! Synthetic people and devices only (`@example.test`, "Studio", "Build
//! box"); no engine unless a test answers from a scene.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const page = @import("view_settings_accounts.zig");
const icons_svg = @import("icons_svg");

const testing = std.testing;

// Fixtures.

/// Every agent with sign-ins here, enabled (`ListHarnesses`).
const all_enabled =
    \\[{"id":"graff","name":"graff","installed":true,"enabled":true},
    \\ {"id":"claude-code","name":"Claude Code","installed":true,"enabled":true},
    \\ {"id":"codex","name":"Codex","installed":true,"enabled":true},
    \\ {"id":"cursor","name":"Cursor","installed":true,"enabled":true}]
;

/// Claude Code with two accounts, the second in use; one Codex account.
const two_claude_one_codex =
    \\{"accounts":[
    \\ {"id":"c1","harness":"claude-code","email":"ada@example.test","planLabel":"Max","active":false,"switchable":true},
    \\ {"id":"c2","harness":"claude-code","email":"bea@example.test","planLabel":"Pro","active":true,"switchable":true},
    \\ {"id":"x1","harness":"codex","email":"kit@example.test","planLabel":"Plus","active":true,"switchable":true}],
    \\ "warnings":[]}
;

/// graff's listing in the engine's order: ChatGPT ready, Claude Agent on
/// (graff's older note names someone else), the Console signed in, xAI
/// signed in, Kimi and Z.AI signed out.
const listing =
    \\[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"},
    \\ {"id":"kimi","name":"Kimi","signedIn":false},
    \\ {"id":"zai","name":"Z.AI","signedIn":false},
    \\ {"id":"chatgpt-new","name":"ChatGPT","signedIn":true,"planUsage":true,"account":"ada@example.test","planLabel":"ChatGPT Plus"},
    \\ {"id":"anthropic","name":"Anthropic Console","signedIn":true,"account":"ops@example.test"},
    \\ {"id":"claude-agent","name":"Claude Agent","signedIn":true,"account":"old@example.test"}]
;

fn open(h: *Harness) void {
    h.t.resize(1200, 2600);
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .agents;
    h.t.settle(1);
}

/// Shows `reply` as the engine's answer to `which`'s call.
fn give(h: *Harness, comptime which: []const u8, reply: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, reply, .{});
    defer parsed.deinit();
    @field(page, which)(&h.a, parsed.value);
    h.t.settle(1);
}

/// The page with no engine, fed `agents`, `snapshot` and `graff`.
fn shown(h: *Harness, agents: []const u8, snapshot: []const u8, graff: []const u8) !void {
    open(h);
    try give(h, "setAgents", agents);
    try give(h, "setSnapshot", snapshot);
    try give(h, "setUsage", "null");
    try give(h, "setGraffLogins", graff);
}

/// An engine that answers from `replies` (and records what was sent).
fn connect(h: *Harness, replies: []const u8) !void {
    if (h.a.engine.scene) |*old| old.deinit();
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
    h.a.engine.state = .connected;
}

fn sentCount(h: *Harness, method: []const u8) !usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        if (std.mem.eql(u8, parsed.value.object.get("method").?.string, method)) n += 1;
    }
    return n;
}

/// The last frame sent for `method`, as sent.
fn lastSent(h: *Harness, method: []const u8) ?[]const u8 {
    var i = h.a.engine.sent.items.len;
    while (i > 0) {
        i -= 1;
        const frame = h.a.engine.sent.items[i];
        var needle: [96]u8 = undefined;
        const m = std.fmt.bufPrint(&needle, "\"method\":\"{s}\"", .{method}) catch return null;
        if (std.mem.indexOf(u8, frame, m) != null) return frame;
    }
    return null;
}

/// The control named `name` for assistive technology.
fn control(h: *Harness, name: []const u8) ?ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, name)) return item;
    return null;
}

fn press(h: *Harness, name: []const u8) !void {
    const item = control(h, name) orelse {
        std.debug.print("no control named: {s}\n", .{name});
        return error.MissingControl;
    };
    const r = h.t.ctx.rects.get(item.id) orelse return error.MissingControl;
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(1);
}

fn y(h: *Harness, text: []const u8) !f32 {
    const r = h.t.findText(text) orelse {
        std.debug.print("missing: {s}\n", .{text});
        return error.TextNotFound;
    };
    return r.y;
}

fn expectText(h: *Harness, want: []const u8) !void {
    if (!h.t.hasText(want)) std.debug.print("missing: {s}\n", .{want});
    try testing.expect(h.t.hasText(want));
}

fn expectNoText(h: *Harness, unwanted: []const u8) !void {
    if (h.t.hasText(unwanted)) std.debug.print("drawn but shouldn't be: {s}\n", .{unwanted});
    try testing.expect(!h.t.hasText(unwanted));
}

fn drawsIcon(h: *Harness, comptime name: []const u8) bool {
    const want = icons_svg.get(name);
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .image) continue;
        switch (node.content.image.source) {
            .encoded => |bytes| if (std.mem.eql(u8, bytes, want)) return true,
            else => {},
        }
    }
    return false;
}

/// A drawn text that starts with `head`, ends with `tail` and is cut
/// between them.
fn cutInTheMiddle(h: *Harness, head: []const u8, tail: []const u8) bool {
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, head) and std.mem.endsWith(u8, tx.str, tail) and std.mem.indexOf(u8, tx.str, "\u{2026}") != null) return true,
        else => {},
    };
    return false;
}

// AB-U1, AB-R1, AB-R2, AB-C1.
test "accounts by agent ui: groups in order, each with its caption, under the new subtitle" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex, listing);
    try expectText(&h, "Each sign-in is listed under the agent that uses it.");
    try testing.expect(!h.t.containsText("graff's provider sign-ins"));
    try expectNoText(&h, "graff providers");
    // CodeGraff, graff, Claude Code, Codex, Cursor.
    const heads = [_][]const u8{ "CodeGraff", "graff", "Claude Code", "Codex", "Cursor" };
    for (heads[0 .. heads.len - 1], heads[1..]) |above, below| {
        try testing.expect(try y(&h, above) < try y(&h, below));
    }
    // Each caption sits under its own heading.
    const captions = [_][2][]const u8{
        .{ "graff", "graff runs models on these. No other agent uses them." },
        .{ "Claude Code", "Used by Claude Code, and by graff's Claude Agent." },
        .{ "Codex", "Used by Codex. Separate from graff's ChatGPT sign-in." },
        .{ "Cursor", "Used by Cursor." },
    };
    for (captions, 0..) |cap, i| {
        const at = try y(&h, cap[1]);
        try testing.expect(at > try y(&h, cap[0]));
        if (i + 1 < captions.len) try testing.expect(at < try y(&h, captions[i + 1][0]));
    }
    // graff's sign-ins, all under graff, in this order (AB-R1).
    const members = [_][]const u8{ "ChatGPT", "Claude Agent", "Anthropic Console", "xAI", "Kimi", "Z.AI" };
    const top = try y(&h, "graff runs models on these. No other agent uses them.");
    const bottom = try y(&h, "Claude Code");
    var last = top;
    for (members) |m| {
        const at = try y(&h, m);
        if (!(at > last and at < bottom)) std.debug.print("out of place: {s}\n", .{m});
        try testing.expect(at > last and at < bottom);
        last = at;
    }
    // Claude Code's and Codex's own accounts stay in their groups.
    try testing.expect(try y(&h, "bea@example.test") > try y(&h, "Claude Code"));
    try testing.expect(try y(&h, "bea@example.test") < try y(&h, "Codex"));
    try testing.expect(try y(&h, "kit@example.test") > try y(&h, "Codex"));
}

// AB-U2, AB-R3, AB-R4.
test "accounts by agent ui: a ready ChatGPT row has no primary button, only Manage usage and Sign out in words" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex, listing);
    // Signing in again when nothing is wrong is not offered.
    try expectNoText(&h, "Continue with ChatGPT");
    try testing.expect(control(&h, "Continue with ChatGPT") == null);
    try expectNoText(&h, "Sign in again");
    try testing.expect(!h.t.containsText("using your ChatGPT plan"));
    // The plan is the only chip; the status line says signed in.
    try expectText(&h, "ChatGPT Plus");
    try expectNoText(&h, "Signed in");
    try expectText(&h, "Manage usage");
    try testing.expect(control(&h, "Manage ChatGPT usage") != null);
    try testing.expect(control(&h, "Sign out of ChatGPT") != null);
    // Every other signed-in graff row: a quiet Sign out, no primary.
    for ([_][]const u8{ "Sign out of xAI", "Sign out of Anthropic Console" }) |name| {
        if (control(&h, name) == null) std.debug.print("no control named: {s}\n", .{name});
        try testing.expect(control(&h, name) != null);
    }
    try testing.expect(control(&h, "Sign in again to xAI") == null);
    // Signed out rows: one primary each.
    try testing.expect(control(&h, "Sign in to Kimi") != null);
    try testing.expect(control(&h, "Sign in to Z.AI") != null);
}

// AB-U3, AB-R5, AB-X3.
test "accounts by agent ui: Claude Agent says Turn off and names the Claude Code account in use" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex, listing);
    try expectText(&h, "Uses your Claude Code sign-in (bea@example.test)");
    try expectText(&h, "Turn off");
    try testing.expect(control(&h, "Turn off Claude Agent") != null);
    try testing.expect(!h.t.containsText("old@example.test"));
    try expectText(&h, "Used by Claude Code, and by graff's Claude Agent.");
    // One credential, one name: Claude Agent doesn't claim a sign-in.
    try expectNoText(&h, "Signed in as old@example.test");
}

// AB-U4, AB-R5.
test "accounts by agent ui: Claude Agent off says what it would do, with Turn on" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex,
        \\[{"id":"claude-agent","name":"Claude Agent","signedIn":false}]
    );
    try expectText(&h, "Off \u{00b7} lets graff run Claude on your Claude Code plan");
    try expectText(&h, "Turn on");
    try testing.expect(control(&h, "Turn on Claude Agent") != null);
    try expectNoText(&h, "Turn off");
    // Claude Code's caption drops its second clause.
    try expectText(&h, "Used by Claude Code.");
    try testing.expect(!h.t.containsText("and by graff's Claude Agent"));
}

// AB-U5, AB-R5.
test "accounts by agent ui: Claude Agent on while Claude Code is signed out offers Sign in to Claude Code" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true},{"id":"claude-code","name":"Claude Code","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[{"id":"c1","harness":"claude-code","email":"ada@example.test","active":false,"switchable":true}],"warnings":[]},
        \\ "CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":[{"id":"claude-agent","name":"Claude Agent","signedIn":true,"account":"ada@example.test"}]}
    );
    open(&h);
    h.t.advance(0.3);
    try expectText(&h, "Claude Code isn't signed in");
    try expectText(&h, "Sign in to Claude Code");
    // Turning it off is still there.
    try testing.expect(control(&h, "Turn off Claude Agent") != null);
    h.a.engine.hold = true;
    try press(&h, "Sign in to Claude Code");
    // The existing flow: graff's Claude Agent sign-in, which signs Claude
    // Code in first and then turns Claude Agent on.
    const frame = lastSent(&h, "StartAgentLogin") orelse return error.NothingSent;
    try testing.expect(std.mem.indexOf(u8, frame, "\"harness\":\"graff\"") != null);
    try testing.expect(std.mem.indexOf(u8, frame, "\"provider\":\"claude-agent\"") != null);
}

// AB-U6, AB-R6.
test "accounts by agent ui: the Anthropic Console's sign out says it also signs the Anthropic CLI out, before it acts" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[],"warnings":[]},"CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":[{"id":"anthropic","name":"Anthropic Console","signedIn":true,"account":"ops@example.test"}],
        \\ "SignOutGraffLogin":[{"id":"anthropic","name":"Anthropic Console","signedIn":false}]}
    );
    open(&h);
    h.t.advance(0.3);
    try testing.expect(!h.t.containsText("Also signs the Anthropic CLI out"));
    try press(&h, "Sign out of Anthropic Console");
    // Asked first: the line, and nothing sent.
    try expectText(&h, "Also signs the Anthropic CLI out on this device.");
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    try testing.expect(try y(&h, "Also signs the Anthropic CLI out on this device.") > try y(&h, "Anthropic Console"));
    // Confirmed: one sign out, for the Console.
    try press(&h, "Sign out of Anthropic Console");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SignOutGraffLogin"));
    try testing.expect(std.mem.indexOf(u8, lastSent(&h, "SignOutGraffLogin") orelse return error.NothingSent, "\"provider\":\"anthropic\"") != null);
}

// AB-U7, AB-R2.
test "accounts by agent ui: groups follow the agents enabled on the selected device" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    // graff on; Claude Code, Codex and Cursor off; a Codex login all the same.
    try shown(&h,
        \\[{"id":"graff","name":"graff","enabled":true},{"id":"claude-code","name":"Claude Code","enabled":false},
        \\ {"id":"codex","name":"Codex","enabled":false},{"id":"cursor","name":"Cursor","enabled":false}]
    ,
        \\{"accounts":[{"id":"x1","harness":"codex","email":"kit@example.test","active":true,"switchable":true}],"warnings":[]}
    ,
        \\[{"id":"chatgpt-new","name":"ChatGPT","signedIn":true,"planUsage":true,"account":"ada@example.test"}]
    );
    try expectText(&h, "CodeGraff");
    try expectText(&h, "graff");
    try expectText(&h, "Codex");
    try expectText(&h, "kit@example.test");
    try expectNoText(&h, "Claude Code");
    try expectNoText(&h, "Cursor");
    try testing.expect(!h.t.containsText("Cursor isn't connected"));
}

// AB-X2.
test "accounts by agent ui: with no agent enabled, only the groups with logins show" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h,
        \\[{"id":"graff","name":"graff","enabled":false},{"id":"claude-code","name":"Claude Code","enabled":false},
        \\ {"id":"codex","name":"Codex","enabled":false},{"id":"cursor","name":"Cursor","enabled":false}]
    ,
        \\{"accounts":[{"id":"x1","harness":"codex","email":"kit@example.test","active":true,"switchable":true}],"warnings":[]}
    ,
        \\[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"},{"id":"kimi","name":"Kimi","signedIn":false}]
    );
    try expectText(&h, "CodeGraff");
    try expectText(&h, "graff");
    try expectText(&h, "xAI");
    try expectText(&h, "Codex");
    try expectNoText(&h, "Claude Code");
    try expectNoText(&h, "Cursor");
    // graff disabled and signed out everywhere: its group goes too.
    try give(&h, "setGraffLogins",
        \\[{"id":"xai","name":"xAI","signedIn":false},{"id":"kimi","name":"Kimi","signedIn":false}]
    );
    try expectNoText(&h, "graff");
    try expectNoText(&h, "xAI");
    try expectText(&h, "Codex");
}

// AB-U8, AB-X5.
test "accounts by agent ui: an expired row says so and offers Sign in again, until a new sign-in lands" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex,
        \\[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test","needsSignIn":true}]
    );
    try expectText(&h, "Sign-in expired");
    try expectText(&h, "Sign in again");
    try testing.expect(control(&h, "Sign in again to xAI") != null);
    try testing.expect(control(&h, "Sign out of xAI") != null);
    // Signed in again: the listing no longer says so, and neither does the row.
    try give(&h, "setGraffLogins",
        \\[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"}]
    );
    try expectText(&h, "Signed in as ada@example.test");
    try expectNoText(&h, "Sign-in expired");
    try expectNoText(&h, "Sign in again");
    try testing.expect(control(&h, "Sign out of xAI") != null);
}

// AB-U9, AB-R7.
test "accounts by agent ui: couldn't check names why and offers only what can work" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex,
        \\[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test","checkError":"no answer in time"}]
    );
    try expectText(&h, "Couldn't check: no answer in time");
    try expectNoText(&h, "Sign in again");
    try testing.expect(control(&h, "Sign in again to xAI") == null);
    try testing.expect(control(&h, "Sign in to xAI") == null);
    try testing.expect(control(&h, "Sign out of xAI") != null);
    // Never "expired" for a check that said nothing.
    try expectNoText(&h, "Sign-in expired");
}

// AB-X1.
test "accounts by agent ui: a provider the table doesn't know sits under graff with generic controls" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex,
        \\[{"id":"xai","name":"xAI","signedIn":false},{"id":"zai","name":"Z.AI","signedIn":false},
        \\ {"id":"synthetic-cloud","name":"Synthetic Cloud","signedIn":false},
        \\ {"id":"synthetic-plan","name":"Synthetic Plan","signedIn":true,"account":"ada@example.test"}]
    );
    try testing.expect(try y(&h, "Synthetic Cloud") > try y(&h, "Z.AI"));
    try testing.expect(try y(&h, "Synthetic Cloud") > try y(&h, "graff"));
    try testing.expect(try y(&h, "Synthetic Plan") < try y(&h, "Claude Code"));
    try testing.expect(control(&h, "Sign in to Synthetic Cloud") != null);
    try testing.expect(control(&h, "Sign out of Synthetic Plan") != null);
}

// AB-X4.
test "accounts by agent ui: Sign out clicked twice sends one request" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[],"warnings":[]},"CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"},{"id":"kimi","name":"Kimi","signedIn":false}],
        \\ "SignOutGraffLogin":[{"id":"xai","name":"xAI","signedIn":false},{"id":"kimi","name":"Kimi","signedIn":false}]}
    );
    open(&h);
    h.t.advance(0.3);
    // The reply waits, as a slow engine's would.
    h.a.engine.hold = true;
    try press(&h, "Sign out of xAI");
    try press(&h, "Sign out of xAI");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SignOutGraffLogin"));
}

// AB-X5b: a sign out that fails.
test "accounts by agent ui: a failed sign out says why on its row, which stays signed in" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[],"warnings":[]},"CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"},{"id":"kimi","name":"Kimi","signedIn":false}],
        \\ "SignOutGraffLogin":{"$err":"permission denied"}}
    );
    open(&h);
    h.t.advance(0.3);
    try press(&h, "Sign out of xAI");
    h.t.advance(0.3);
    try expectText(&h, "Couldn't sign out of xAI: permission denied");
    // On the row: under xAI, above the next one.
    const at = try y(&h, "Couldn't sign out of xAI: permission denied");
    try testing.expect(at > try y(&h, "xAI"));
    try testing.expect(at < try y(&h, "Kimi"));
    try expectText(&h, "Signed in as ada@example.test");
    try testing.expect(control(&h, "Sign out of xAI") != null);
}

// AB-X7.
test "accounts by agent ui: another device's rows keep their controls, and act on that device" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[],"warnings":[]},"CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":[{"id":"zai","name":"Z.AI","signedIn":true},
        \\  {"id":"anthropic","name":"Anthropic Console","signedIn":true,"account":"ops@example.test"}],
        \\ "SignOutGraffLogin":[{"id":"zai","name":"Z.AI","signedIn":false}]}
    );
    open(&h);
    h.t.advance(0.3);
    // "Build box", as a failed run's Log in or the device list selects it.
    page.signIn(&h.a, "remote", null);
    h.t.advance(0.3);
    try expectText(&h, "Signed in on Build box");
    try expectNoText(&h, "Signed in on this device");
    // The Console's warning names that device, not this one.
    try press(&h, "Sign out of Anthropic Console");
    try expectText(&h, "Also signs the Anthropic CLI out on Build box.");
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    try press(&h, "Sign out of Z.AI");
    const frame = lastSent(&h, "SignOutGraffLogin") orelse return error.NothingSent;
    try testing.expect(std.mem.indexOf(u8, frame, "\"provider\":\"zai\"") != null);
    try testing.expect(std.mem.indexOf(u8, frame, "\"targetDeviceId\":\"remote\"") != null);
}

// AB-X8.
test "accounts by agent ui: long emails are cut in the middle, both ends showing" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const long = "ada.lovelace.with.a.remarkably.long.mailbox.name.that.keeps.going.and.going.for.the.sake.of.this.test.only@example.test";
    try shown(&h, all_enabled,
        \\{"accounts":[{"id":"c1","harness":"claude-code","email":"ada.lovelace.with.a.remarkably.long.mailbox.name.that.keeps.going.and.going.for.the.sake.of.this.test.only@example.test","active":true,"switchable":true}],"warnings":[]}
    ,
        \\[{"id":"xai","name":"xAI","signedIn":true,"account":"ada.lovelace.with.a.remarkably.long.mailbox.name.that.keeps.going.and.going.for.the.sake.of.this.test.only@example.test"}]
    );
    try testing.expect(!h.t.containsText(long));
    try testing.expect(cutInTheMiddle(&h, "Signed in as ada.lovelace", "example.test"));
    try testing.expect(cutInTheMiddle(&h, "ada.lovelace", "example.test"));
}

// AB-X9.
test "accounts by agent ui: the ChatGPT plan note shows once, under ChatGPT in graff's group" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex, listing);
    page.replace(h.a.gpa, &h.a.view.accounts.confirmation, "You're using your ChatGPT plan");
    h.t.settle(1);
    const note = try y(&h, "You're using your ChatGPT plan");
    try testing.expect(note > try y(&h, "graff runs models on these. No other agent uses them."));
    try testing.expect(note > try y(&h, "ChatGPT"));
    try testing.expect(note < try y(&h, "Claude Agent"));
    try h.t.clickText("Got it");
    h.t.settle(1);
    try expectNoText(&h, "You're using your ChatGPT plan");
    try testing.expect(h.a.view.accounts.confirmation == null);
}

// AB-X10, AB-A1, AB-C3.
test "accounts by agent ui: every former trash action is in words, named, 32 px and on the Tab path" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex, listing);
    try testing.expect(!drawsIcon(&h, "trash-bin-minimalistic"));
    // The tool rows' chip reads In use; graff rows carry no Signed in chip.
    try expectText(&h, "In use");
    try expectNoText(&h, "Active");
    try expectNoText(&h, "Signed in");
    const names = [_][]const u8{
        "Sign out of xAI",
        "Sign out of ChatGPT",
        "Sign out of Anthropic Console",
        "Turn off Claude Agent",
        "Manage ChatGPT usage",
        "Sign in to Kimi",
        "Forget ada@example.test",
        "Switch to ada@example.test",
    };
    for (names) |name| {
        const item = control(&h, name) orelse {
            std.debug.print("no control named: {s}\n", .{name});
            return error.MissingControl;
        };
        const r = h.t.ctx.rects.get(item.id) orelse return error.MissingControl;
        if (r.w < 32 or r.h < 32) std.debug.print("{s}: {d}x{d}\n", .{ name, r.w, r.h });
        try testing.expect(r.w >= 32 and r.h >= 32);
        try testing.expect(std.mem.indexOfScalar(u64, h.t.ctx.last_focusable_ids.items, item.id) != null);
    }
    // Tab reaches xAI's Sign out.
    const target = (control(&h, "Sign out of xAI") orelse return error.MissingControl).id;
    var steps: usize = 0;
    while (h.t.ctx.focus != target and steps < 200) : (steps += 1) h.t.key(.tab);
    try testing.expectEqual(target, h.t.ctx.focus);
}

// AB-C2.
test "accounts by agent ui: no em dashes anywhere on the page" {
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init(dark);
        defer h.deinit();
        try shown(&h, all_enabled,
            \\{"accounts":[],"warnings":[]}
        , listing);
        for (h.t.ctx.nodes.items) |node| switch (node.content) {
            .text => |tx| {
                if (std.mem.indexOf(u8, tx.str, "\u{2014}") != null) std.debug.print("em dash in: {s}\n", .{tx.str});
                try testing.expect(std.mem.indexOf(u8, tx.str, "\u{2014}") == null);
            },
            else => {},
        };
    }
}
