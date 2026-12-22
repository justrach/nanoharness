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

// Settings › Accounts › CodeGraff (docs/test-plans/codegraff-plans.md).
const plan_usage =
    \\{"email":"ada@example.test","tier":"Standard","credits_micro_usd":12340000,"requests_30d":31}
;

fn plansPage(h: *Harness, usage: []const u8) !void {
    try shown(h, "[]",
        \\{"accounts":[],"warnings":[]}
    , "[]");
    try give(h, "setUsage", usage);
}

fn expectPlans(h: *Harness, expanded: bool) !void {
    try expectText(h, "Plans");
    try expectText(h, "View usage");
    try expectNoText(h, "Add credits");
    try testing.expect(@abs(try y(h, "Plans") - try y(h, "View usage")) < 12);
    for ([_][]const u8{ "CodeGraff plans", "Coding Plan", "Buy credits" }, 0..) |name, i| {
        var n: usize = 0;
        for (h.t.ctx.a11y_items.items) |item| {
            if (!std.mem.eql(u8, name, item.label)) continue;
            try testing.expect(std.mem.indexOfScalar(u64, h.t.ctx.last_focusable_ids.items, item.id) != null);
            n += 1;
        }
        try testing.expectEqual(@as(usize, @intFromBool(i == 0 or expanded)), n);
    }
    for ([_][]const u8{ "Free app", "Coding Plan", "Pay as you go", "Buy credits" }) |label| {
        if (expanded) try expectText(h, label) else try expectNoText(h, label);
    }
    for ([_][]const u8{
        "your own provider",                "may charge",      "$20/month",                    "Qwen4 35B and Inkling 2 Mini share one quota",
        "No automatic fallback to credits", "Prepaid credits", "Compute is billed separately",
    }) |detail| {
        if (h.t.containsText(detail) != expanded) std.debug.print("unexpected visibility: {s}\n", .{detail});
        try testing.expectEqual(expanded, h.t.containsText(detail));
    }
}

// CP-1
test "CodeGraff plans: signed out, Plans reveals and hides the comparison" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try plansPage(&h, "null");
    for ([_]bool{ false, true, false }, 0..) |expanded, i| {
        if (i > 0) try press(&h, "CodeGraff plans");
        try expectPlans(&h, expanded);
        try expectText(&h, "Sign in with Codegraff from the account menu to see your usage.");
        try expectNoText(&h, "Sign out");
        try testing.expect(h.a.view.last_opened_url == null);
    }
}

// CP-2
test "CodeGraff plans: signed in, keep usage and Sign out without Add credits" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try plansPage(&h, plan_usage);
    try expectText(&h, "$12.34 credits available");
    try expectText(&h, "Sign out");
    try expectNoText(&h, "Add credits");
    try expectPlans(&h, false);
    try press(&h, "CodeGraff plans");
    try expectPlans(&h, true);
    // The larger illustration must not push the paid option out of the
    // account's text column or add a gap above the next option.
    const account = h.t.findText("ada@example.test") orelse return error.TextNotFound;
    for ([_][]const u8{ "Coding Plan", "Free app", "Pay as you go" }) |label| {
        const title = h.t.findText(label) orelse return error.TextNotFound;
        try testing.expectApproxEqAbs(account.x, title.x, 1);
    }
    const free = try y(&h, "Free app");
    try testing.expectApproxEqAbs(free - try y(&h, "Coding Plan"), try y(&h, "Pay as you go") - free, 3);
    try expectText(&h, "$12.34 credits available");
    try expectText(&h, "Sign out");
    try give(&h, "setUsage",
        \\{"email":"ada@example.test","tier":"Standard","credits_micro_usd":10650000}
    );
    try expectPlans(&h, true);
    try expectText(&h, "ada@example.test");
    try expectText(&h, "$10.65 credits available");
    try expectText(&h, "Sign out");
}

// CP-3: App.openExternalUrl records the destination without opening a browser.
test "CodeGraff plans: actions open the matching public URLs" {
    const routes = [_][2][]const u8{
        .{ "Coding Plan", "https://codegraff.com/coding-plan" },
        .{ "Buy credits", "https://codegraff.com/buy" },
    };
    for ([_][]const u8{ "null", plan_usage }) |usage| {
        for (routes) |route| {
            var h: Harness = undefined;
            try h.init(false);
            defer h.deinit();
            try plansPage(&h, usage);
            try press(&h, "CodeGraff plans");
            try testing.expect(h.a.view.last_opened_url == null);
            try press(&h, route[0]);
            try testing.expectEqualStrings(route[1], h.a.view.last_opened_url orelse "(no URL)");
        }
    }
}

// CP-4
test "CodeGraff plans: usage failure does not block comparison" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try plansPage(&h, "false");
    try expectText(&h, "CodeGraff usage unavailable: Unexpected reply");
    try press(&h, "CodeGraff plans");
    try expectPlans(&h, true);
    try expectText(&h, "CodeGraff usage unavailable: Unexpected reply");
    try expectNoText(&h, "Sign out");
    try testing.expect(!h.t.containsText("credits available"));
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

// ── The breaker's cases (docs/test-plans/accounts-by-agent.md, AB-B*) ──

/// The engine's held answers, taken out for a test to deliver in its own
/// order.
fn takeHeld(h: *Harness) ![][]u8 {
    const held = try h.a.engine.held.toOwnedSlice(h.a.engine.gpa);
    h.a.engine.hold = false;
    return held;
}

fn deliver(h: *Harness, frame: []u8) !void {
    try h.a.engine.queued.append(h.a.engine.gpa, frame);
    h.t.advance(0.2);
}

fn pressAt(h: *Harness, name: []const u8, comptime how: enum { click, double }) !void {
    const item = control(h, name) orelse {
        std.debug.print("no control named: {s}\n", .{name});
        return error.MissingControl;
    };
    const r = h.t.ctx.rects.get(item.id) orelse return error.MissingControl;
    switch (how) {
        .click => h.t.click(r.x + r.w / 2, r.y + r.h / 2),
        .double => h.t.doubleClick(r.x + r.w / 2, r.y + r.h / 2),
    }
    h.t.settle(1);
}

const console_and_xai =
    \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true},{"id":"claude-code","name":"Claude Code","enabled":true}],
    \\ "ListAgentAccounts":{"accounts":[{"id":"c1","harness":"claude-code","email":"ada@example.test","active":false,"switchable":true},
    \\   {"id":"c2","harness":"claude-code","email":"bea@example.test","active":true,"switchable":true}],"warnings":[]},
    \\ "ActivateAgentAccount":{"accounts":[],"warnings":[]},
    \\ "CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
    \\ "ListGraffLogins":[{"id":"anthropic","name":"Anthropic Console","signedIn":true,"account":"ops@example.test"},
    \\   {"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"},
    \\   {"id":"zai","name":"Z.AI","signedIn":true}],
    \\ "SignOutGraffLogin":[{"id":"anthropic","name":"Anthropic Console","signedIn":false}]}
;

// AB-B1: a listing asked for before a sign out lands after its reply.
test "accounts by agent ui: a listing asked for before a sign out never shows the row signed in again" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[],"warnings":[]},"CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"}],
        \\ "SignOutGraffLogin":[{"id":"xai","name":"xAI","signedIn":false}]}
    );
    open(&h);
    h.t.advance(0.3);
    // A refresh (probing usage, slow), then Sign out, both waiting.
    h.a.engine.hold = true;
    page.load(&h.a, .refresh);
    h.t.settle(1);
    try press(&h, "Sign out of xAI");
    const held = try takeHeld(&h);
    defer h.a.engine.gpa.free(held);
    // The sign out's answer first, then the refresh's, read before it.
    try deliver(&h, held[held.len - 1]);
    try testing.expect(control(&h, "Sign in to xAI") != null);
    for (held[0 .. held.len - 1]) |frame| try deliver(&h, frame);
    try expectText(&h, "Not signed in");
    try testing.expect(control(&h, "Sign out of xAI") == null);
    try testing.expect(control(&h, "Sign in to xAI") != null);
}

// AB-B2: a sign out sent to one device answers after another is shown.
test "accounts by agent ui: a sign out's answer for the device shown before never lands on the one shown now" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[],"warnings":[]},"CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":{"$seq":[
        \\   [{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"}],
        \\   [{"id":"xai","name":"xAI","signedIn":true,"account":"kit@example.test"},{"id":"zai","name":"Z.AI","signedIn":true}]]},
        \\ "SignOutGraffLogin":[{"id":"xai","name":"xAI","signedIn":false}]}
    );
    open(&h);
    h.t.advance(0.3);
    h.a.engine.hold = true;
    try press(&h, "Sign out of xAI");
    const held = try takeHeld(&h);
    defer h.a.engine.gpa.free(held);
    // "Build box" is shown, and its listing lands.
    page.signIn(&h.a, "remote", null);
    h.t.advance(0.3);
    try expectText(&h, "Signed in as kit@example.test");
    // The first device's sign out answers now.
    for (held) |frame| try deliver(&h, frame);
    try expectText(&h, "Signed in as kit@example.test");
    try expectText(&h, "Signed in on Build box");
    try testing.expect(control(&h, "Sign out of xAI") != null);
    // And Build box's own sign out isn't blocked by the first device's.
    try press(&h, "Sign out of Z.AI");
    try testing.expect(std.mem.indexOf(u8, lastSent(&h, "SignOutGraffLogin") orelse return error.NothingSent, "\"provider\":\"zai\"") != null);
}

// AB-B3: the Console's question doesn't outlive the page.
test "accounts by agent ui: leaving the page puts the Console's sign out question away" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h, console_and_xai);
    open(&h);
    h.t.advance(0.3);
    try press(&h, "Sign out of Anthropic Console");
    try expectText(&h, "Also signs the Anthropic CLI out on this device.");
    // Another Settings page, then back.
    h.a.settings.section = .usage;
    h.t.settle(1);
    h.a.settings.section = .agents;
    h.t.settle(1);
    try testing.expect(!h.t.containsText("Also signs the Anthropic CLI out"));
    try press(&h, "Sign out of Anthropic Console");
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    // Settings closed by any route (not only its Back), then opened again.
    h.a.view.settings_open = false;
    h.t.settle(1);
    open(&h);
    try testing.expect(!h.t.containsText("Also signs the Anthropic CLI out"));
    try press(&h, "Sign out of Anthropic Console");
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    try expectText(&h, "Also signs the Anthropic CLI out on this device.");
}

// AB-B4: a double click is one press.
test "accounts by agent ui: double-clicking the Console's Sign out asks, and sends nothing" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h, console_and_xai);
    open(&h);
    h.t.advance(0.3);
    try pressAt(&h, "Sign out of Anthropic Console", .double);
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    try expectText(&h, "Also signs the Anthropic CLI out on this device.");
    // Cancel puts it away; nothing sent.
    try press(&h, "Keep Anthropic Console signed in");
    try testing.expect(!h.t.containsText("Also signs the Anthropic CLI out"));
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    // Keyboard: two separate presses (Return) ask, then sign out.
    const id = (control(&h, "Sign out of Anthropic Console") orelse return error.MissingControl).id;
    var steps: usize = 0;
    while (h.t.ctx.focus != id and steps < 200) : (steps += 1) h.t.key(.tab);
    try testing.expectEqual(id, h.t.ctx.focus);
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    try expectText(&h, "Also signs the Anthropic CLI out on this device.");
    h.t.key(.enter);
    h.t.settle(1);
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SignOutGraffLogin"));
}

// AB-B5: a press on another row, or another device, answers no question.
test "accounts by agent ui: a press elsewhere, or another device, puts the Console's question away" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h, console_and_xai);
    open(&h);
    h.t.advance(0.3);
    // A tool row's Switch in between.
    try press(&h, "Sign out of Anthropic Console");
    try press(&h, "Switch to ada@example.test");
    h.t.advance(0.2);
    try testing.expect(!h.t.containsText("Also signs the Anthropic CLI out"));
    try press(&h, "Sign out of Anthropic Console");
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    // Shown on this device; then Build box: the warning there names it,
    // and its first press asks again.
    page.signIn(&h.a, "remote", null);
    h.t.advance(0.3);
    try testing.expect(!h.t.containsText("Also signs the Anthropic CLI out"));
    try press(&h, "Sign out of Anthropic Console");
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOutGraffLogin"));
    try expectText(&h, "Also signs the Anthropic CLI out on Build box.");
}

// AB-B6: one sign out at a time, and the others say they're waiting.
test "accounts by agent ui: while one sign out is in flight every other Sign out says it is unavailable" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h, console_and_xai);
    open(&h);
    h.t.advance(0.3);
    try testing.expect((control(&h, "Sign out of Z.AI") orelse return error.MissingControl).enabled);
    h.a.engine.hold = true;
    try press(&h, "Sign out of xAI");
    for ([_][]const u8{ "Sign out of xAI", "Sign out of Z.AI", "Sign out of Anthropic Console" }) |name| {
        const item = control(&h, name) orelse return error.MissingControl;
        if (item.enabled) std.debug.print("still offered: {s}\n", .{name});
        try testing.expect(!item.enabled);
        // Still on the Tab path.
        try testing.expect(std.mem.indexOfScalar(u64, h.t.ctx.last_focusable_ids.items, item.id) != null);
    }
    try press(&h, "Sign out of Z.AI");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SignOutGraffLogin"));
    const held = try takeHeld(&h);
    defer h.a.engine.gpa.free(held);
    for (held) |frame| try deliver(&h, frame);
    // Answered (the reply lists the Console alone): nothing waits now.
    try testing.expect(h.a.view.accounts.busy_graff == null);
    try testing.expect((control(&h, "Sign in to Anthropic Console") orelse return error.MissingControl).enabled);
}

// AB-B7: a failed sign out's line follows its row, and goes when untrue.
test "accounts by agent ui: a failed sign out's line stays with its row, and goes once it is signed out" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"graff","name":"graff","enabled":true}],
        \\ "ListAgentAccounts":{"accounts":[],"warnings":[]},"CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},
        \\ "ListGraffLogins":[{"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"},{"id":"kimi","name":"Kimi","signedIn":false}],
        \\ "SignOutGraffLogin":{"$err":"Could not sign out of xai: Permission denied (os error 13)"}}
    );
    open(&h);
    h.t.advance(0.3);
    try press(&h, "Sign out of xAI");
    h.t.advance(0.3);
    const line = "Couldn't sign out of xAI: Permission denied (os error 13)";
    try expectText(&h, line);
    // The listing again, another provider before it: still under xAI.
    try give(&h, "setGraffLogins",
        \\[{"id":"synthetic-cloud","name":"Synthetic Cloud","signedIn":true},{"id":"kimi","name":"Kimi","signedIn":false},
        \\ {"id":"xai","name":"xAI","signedIn":true,"account":"ada@example.test"}]
    );
    try expectText(&h, line);
    // graff's order: xAI, Kimi, then Synthetic Cloud.
    try testing.expect(try y(&h, line) > try y(&h, "xAI"));
    try testing.expect(try y(&h, line) < try y(&h, "Kimi"));
    // A listing without xAI at all: the failure still says so.
    try give(&h, "setGraffLogins",
        \\[{"id":"kimi","name":"Kimi","signedIn":false}]
    );
    try expectText(&h, line);
    // Signed out since (by graff, say): the line would be untrue.
    try give(&h, "setGraffLogins",
        \\[{"id":"xai","name":"xAI","signedIn":false},{"id":"kimi","name":"Kimi","signedIn":false}]
    );
    try expectNoText(&h, line);
}

fn countText(h: *Harness, s: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) {
            n += 1;
        },
        else => {},
    };
    return n;
}

fn countControls(h: *Harness, name: []const u8) usize {
    var n: usize = 0;
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, name)) {
        n += 1;
    };
    return n;
}

// AB-B8: DESIGN.md rule 3 while the one-time plan note shows.
test "accounts by agent ui: Manage usage is drawn once while the ChatGPT plan note shows" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex, listing);
    page.replace(h.a.gpa, &h.a.view.accounts.confirmation, "You're using your ChatGPT plan");
    h.t.settle(1);
    try expectText(&h, "You're using your ChatGPT plan");
    try testing.expectEqual(@as(usize, 1), countText(&h, "Manage usage"));
    try testing.expectEqual(@as(usize, 1), countControls(&h, "Manage ChatGPT usage"));
    try expectText(&h, "Got it");
    // The row without it (plan usage off): the note keeps its own.
    try give(&h, "setGraffLogins",
        \\[{"id":"chatgpt-new","name":"ChatGPT","signedIn":false,"planUsage":false,"account":"ada@example.test"}]
    );
    try testing.expectEqual(@as(usize, 1), countControls(&h, "Manage ChatGPT usage"));
}

// AB-B9: ChatGPT with plan usage off (what `Chatgpt.status` said before).
test "accounts by agent ui: ChatGPT with plan usage off says so and offers the plan, a key, or Sign out" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h, all_enabled, two_claude_one_codex,
        \\[{"id":"chatgpt-new","name":"ChatGPT","signedIn":false,"planUsage":false,"account":"ada@example.test"}]
    );
    try expectText(&h, "Signed in as ada@example.test \u{00b7} plan usage is off");
    try testing.expect(control(&h, "Continue with ChatGPT") != null);
    try testing.expect(control(&h, "Use an OpenAI API key") != null);
    try testing.expect(control(&h, "Sign out of ChatGPT") != null);
    try expectNoText(&h, "Sign in again");
    try expectNoText(&h, "Not signed in");
    // Signed out: one primary, and no plan line.
    try give(&h, "setGraffLogins",
        \\[{"id":"chatgpt-new","name":"ChatGPT","signedIn":false}]
    );
    try expectText(&h, "Not signed in");
    try testing.expect(control(&h, "Continue with ChatGPT") != null);
    try testing.expect(control(&h, "Sign out of ChatGPT") == null);
    try testing.expect(!h.t.containsText("plan usage is off"));
}

// AB-B10: an agent off (or missing from the list) never hides a sign-in
// whose state isn't known.
test "accounts by agent ui: graff off with a listing that failed still shows why" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try shown(&h,
        \\[{"id":"claude-code","name":"Claude Code","enabled":true}]
    , two_claude_one_codex, "{}");
    try expectText(&h, "graff");
    try expectText(&h, "Couldn't check: Unexpected reply");
    // Known, and nothing signed in: graff (off, left out of the list) goes.
    try give(&h, "setGraffLogins",
        \\[{"id":"xai","name":"xAI","signedIn":false}]
    );
    try expectNoText(&h, "graff");
    // Claude Agent on, graff missing from the list: its row stays reachable.
    try give(&h, "setGraffLogins",
        \\[{"id":"claude-agent","name":"Claude Agent","signedIn":true}]
    );
    try testing.expect(control(&h, "Turn off Claude Agent") != null);
}

fn hasUnsafe(text: []const u8) ?[]const u8 {
    for (text) |b| if (b < 0x20 or b == 0x7f) return "a control character";
    for ([_][]const u8{ "\u{202E}", "\u{202D}", "\u{2066}", "\u{2067}", "\u{2068}", "\u{2069}", "\u{200B}", "\u{200E}", "\u{200F}", "\u{FEFF}" }) |bad| {
        if (std.mem.indexOf(u8, text, bad) != null) return "a bidi or invisible character";
    }
    return null;
}

// AB-B11: untrusted names, addresses and reasons.
test "accounts by agent ui: control, bidi and invisible characters and endless text from the engine are made plain" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const long_reason = comptime repeated("no answer ", 600);
    const long_name = comptime repeated("Synthetic ", 120);
    const graff_listing = "[{\"id\":\"xai\",\"name\":\"x\\u202eIA\",\"signedIn\":true,\"account\":\"ada\\u0000\\n\\u200b@example.test\\u2066\",\"organization\":\"Synthetic\\r\\nLabs\\u202d\"}," ++
        "{\"id\":\"zai\",\"name\":\"Z.AI\",\"signedIn\":true,\"checkError\":\"" ++ long_reason ++ "\\u001b[31m\"}," ++
        "{\"id\":\"synthetic-cloud\",\"name\":\"" ++ long_name ++ "\",\"signedIn\":true}]";
    try shown(&h, all_enabled,
        \\{"accounts":[{"id":"c1","harness":"claude-code","email":"bea\u202e@example.test\u0007","active":false,"switchable":true}],"warnings":[]}
    , graff_listing);
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| {
            if (hasUnsafe(tx.str)) |what| std.debug.print("drawn with {s}: {s}\n", .{ what, tx.str });
            try testing.expect(hasUnsafe(tx.str) == null);
            try testing.expect(tx.str.len <= 1024);
        },
        else => {},
    };
    for (h.t.ctx.a11y_items.items) |item| {
        if (hasUnsafe(item.label)) |what| std.debug.print("named with {s}: {s}\n", .{ what, item.label });
        try testing.expect(hasUnsafe(item.label) == null);
    }
    // Each control still names what it acts on, however long the name.
    try testing.expect(control(&h, "Sign out of xIA") != null);
    try testing.expect(control(&h, "Forget bea@example.test") != null);
    var long_out = false;
    for (h.t.ctx.a11y_items.items) |item| {
        if (std.mem.startsWith(u8, item.label, "Sign out of Synthetic Synthetic") and std.mem.endsWith(u8, item.label, "\u{2026}")) long_out = true;
    }
    try testing.expect(long_out);
    // The reason is cut, and still says what it is.
    var reason_cut = false;
    for (h.t.ctx.nodes.items) |node| switch (node.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, "Couldn't check: no answer")) {
            reason_cut = true;
            try testing.expect(tx.str.len < 16 + @import("accounts.zig").reason_max + 4);
        },
        else => {},
    };
    try testing.expect(reason_cut);
}

// AB-B12: the Settings Tab fix, on every page.
test "accounts by agent ui: Tab and Shift+Tab visit every Settings page's controls once each" {
    const Section = @import("settings.zig").Section;
    for (Section.all) |section| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.t.resize(1200, 1600);
        @import("view_settings.zig").open(&h.a);
        h.a.settings.section = section;
        h.t.settle(1);
        h.t.settle(1);
        const ids = try testing.allocator.dupe(u64, h.t.ctx.last_focusable_ids.items);
        defer testing.allocator.free(ids);
        // No control is on the Tab path twice (Tab would stop on it).
        for (ids, 0..) |id, i| if (std.mem.indexOfScalar(u64, ids[i + 1 ..], id) != null) {
            std.debug.print("{s}: a control is on the Tab path twice ({d} stops)\n", .{ @tagName(section), ids.len });
            return error.TabStopsTwice;
        };
        if (ids.len < 2) continue;
        // Settings opens focused on search. Reach Back by keyboard so the
        // previous frame's text-field state matches the focused control.
        h.t.ctx.input.shift = true;
        h.t.key(.tab);
        h.t.ctx.input.shift = false;
        try testing.expectEqual(ids[0], h.t.ctx.focus);
        // From the first stop, Tab moves every time; Shift+Tab comes back.
        var seen: std.ArrayList(u64) = .empty;
        defer seen.deinit(testing.allocator);
        try seen.append(testing.allocator, ids[0]);
        const n = @min(ids.len, 40);
        for (1..n) |_| {
            const before = h.t.ctx.focus;
            h.t.key(.tab);
            if (h.t.ctx.focus == before) {
                std.debug.print("{s}: Tab stayed on a stop\n", .{@tagName(section)});
                return error.TabStayed;
            }
            try seen.append(testing.allocator, h.t.ctx.focus);
        }
        h.t.ctx.input.shift = true;
        defer h.t.ctx.input.shift = false;
        var i = seen.items.len - 1;
        while (i > 0) : (i -= 1) {
            h.t.key(.tab);
            if (h.t.ctx.focus != seen.items[i - 1]) {
                std.debug.print("{s}: Shift+Tab from stop {d} didn't come back\n", .{ @tagName(section), i });
                return error.ShiftTabWrong;
            }
        }
    }
}

/// `s`, `n` times over, at compile time.
fn repeated(comptime s: []const u8, comptime n: usize) *const [s.len * n]u8 {
    comptime {
        @setEvalBranchQuota(100_000);
        var out: [s.len * n]u8 = undefined;
        for (0..n) |i| @memcpy(out[i * s.len ..][0..s.len], s);
        const final = out;
        return &final;
    }
}

// AB-B6b: the page's one-at-a-time rule holds without the view's dimming.
test "accounts by agent ui: a second sign out asked for while one is in flight is not sent" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h, console_and_xai);
    open(&h);
    h.t.advance(0.3);
    h.a.engine.hold = true;
    page.signOutGraff(&h.a, "xai");
    page.signOutGraff(&h.a, "zai");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SignOutGraffLogin"));
    try testing.expectEqualStrings("xai", h.a.view.accounts.busy_graff orelse "(none)");
}
