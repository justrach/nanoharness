//! Settings › Accounts, Agents and Devices, and signing out of sync, driven
//! as a person would under nanoui's Tester. Made-up people and computers
//! only; replies come from a scene.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const settings = @import("view_settings.zig");
const account = @import("app_account.zig");
const Section = @import("settings.zig").Section;

const testing = std.testing;

/// Claude Code signed in, Codex not; signed out of CodeGraff.
const signed_out =
    \\{"ListHarnesses":[{"id":"graff","name":"graff","installed":true,"enabled":true},
    \\  {"id":"claude-code","name":"Claude Code","installed":true,"enabled":true},
    \\  {"id":"codex","name":"Codex","installed":true,"enabled":true}],
    \\ "ListAgentAccounts":{"accounts":[{"id":"c1","harness":"claude-code","email":"ada@example.test","active":true,"switchable":true}],"warnings":[]},
    \\ "CodegraffUsage":null,"CodegraffJobs":{"jobs":[]},"CodegraffGithubRunners":null,
    \\ "ListGraffLogins":[{"id":"xai","name":"xAI","signedIn":false}],"CodegraffSignIn":{}}
;

fn connect(h: *Harness, replies: []const u8) !void {
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, replies, .{});
    h.a.engine.state = .connected;
}

fn open(h: *Harness, section: Section) void {
    h.t.resize(1200, 2600);
    settings.open(&h.a);
    h.a.settings.section = section;
    h.t.settle(1);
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

/// The control named `name` for assistive technology.
fn control(h: *Harness, name: []const u8) ?ui.Rect {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, name)) return h.t.ctx.rects.get(item.id);
    return null;
}

fn press(h: *Harness, name: []const u8) !void {
    const r = control(h, name) orelse {
        std.debug.print("no control named: {s}\n", .{name});
        return error.MissingControl;
    };
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.settle(0.5);
}

fn y(h: *Harness, text: []const u8) !f32 {
    const r = h.t.findText(text) orelse {
        std.debug.print("missing: {s}\n", .{text});
        return error.TextNotFound;
    };
    return r.y;
}

/// `sessions` as just heard, in a synced workspace. Chat "a" is on this
/// computer, "b" on Build box.
fn running(h: *Harness, sessions: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, sessions, .{});
    defer parsed.deinit();
    try h.a.sessions.replace(parsed.value);
    for (h.a.sessions.items) |*s| s.updated_ms = h.a.nowMs();
    h.a.account.scope = .synced;
}

test "ux accounts: Sign in to CodeGraff is on the Accounts page and on GitHub CI" {
    for ([_]Section{ .agents, .github_ci }) |section| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        try connect(&h, signed_out);
        open(&h, section);
        try testing.expect(!h.t.containsText("account menu"));
        try press(&h, "Sign in to CodeGraff");
        try testing.expectEqual(@as(usize, 1), try sentCount(&h, "CodegraffSignIn"));
        // The scene gives no address to open: said on the page it was asked on.
        try testing.expect(h.t.containsText("open the sign-in page"));
        try testing.expect(control(&h, "Sign in to CodeGraff") != null);
    }
}

const billing_choice = "In your browser, choose Personal or an organization if available.";

test "organization billing: only local sign-in explains the browser choice" {
    for ([_]bool{ true, false }) |remote| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        if (remote) h.a.view.accounts.target = try testing.allocator.dupe(u8, "remote");
        try connect(&h, signed_out);
        open(&h, .agents);
        try testing.expectEqual(!remote, h.t.hasText(billing_choice));
        try testing.expectEqual(!remote, control(&h, "Sign in to CodeGraff") != null);
        if (remote) continue;
        try press(&h, "Sign in to CodeGraff");
        try testing.expectEqual(@as(usize, 1), try sentCount(&h, "CodegraffSignIn"));
        // No URL in the synthetic reply. Keep the choice and retry available.
        try testing.expect(h.t.containsText("open the sign-in page"));
        try testing.expect(h.t.hasText(billing_choice));
        try testing.expect(control(&h, "Sign in to CodeGraff") != null);
    }
}

const organization_usage =
    \\{"email":"org-42@example.test","tier":"free","organization_name":"Café North",
    \\ "credits_micro_usd":12340000,"spend_30d_micro_usd":2500000,"requests_30d":31,
    \\ "key_budget_monthly_micro_usd":20000000,"key_spend_monthly_micro_usd":5000000}
;

test "organization billing: remote usage never offers local sign-out" {
    inline for (.{
        .{ organization_usage, "Café North" },
        .{ "{\"email\":\"member@example.test\",\"tier\":\"pro\"}", "member@example.test" },
    }) |account_case| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        h.a.view.accounts.target = try testing.allocator.dupe(u8, "remote");
        try connect(&h,
            \\{"ListAgentAccounts":{"accounts":[],"warnings":[]},"ListGraffLogins":[],"CodegraffJobs":{"jobs":[]},"CodegraffUsage":
        ++ account_case[0] ++ "}");
        open(&h, .agents);
        try testing.expect(h.t.hasText(account_case[1]));
        try testing.expect(!h.t.hasText("Sign out of CodeGraff"));
        try testing.expect(control(&h, "Sign out of CodeGraff") == null);
    }
}

test "organization billing: show the organization and usage, then clear both on sign-out" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListAgentAccounts":{"accounts":[],"warnings":[]},"ListGraffLogins":[],
        \\ "CodegraffJobs":{"jobs":[]},"CodegraffSignOut":{},"CodegraffUsage":{"$seq":[
    ++ organization_usage ++ ",null]}}");
    open(&h, .agents);
    for ([_][]const u8{
        "Café North",
        "Organization",
        "Billed to your organization",
        "In use",
        "$12.34 credits available",
        "$2.50 spent · 31 requests in 30 days",
        "Key budget",
        "25% used",
        "Organization dashboard",
        "Sign out of CodeGraff",
    }) |label| _ = try y(&h, label);
    for ([_][]const u8{ "org-42@example.test", "free", "Add credits", "View usage", billing_choice }) |label| {
        try testing.expect(!h.t.hasText(label));
    }
    try h.t.clickText("Sign out of CodeGraff");
    h.t.settle(0.5);
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "CodegraffSignOut"));
    try testing.expect(h.t.hasText(billing_choice));
    for ([_][]const u8{ "Café North", "Organization", "Organization dashboard", "Sign out of CodeGraff", "25% used" }) |label| {
        try testing.expect(!h.t.hasText(label));
    }
}

test "organization billing: only a nonempty name changes personal controls on refresh" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try connect(&h,
        \\{"ListAgentAccounts":{"accounts":[],"warnings":[]},"ListGraffLogins":[],"CodegraffJobs":{"jobs":[]},
        \\ "CodegraffUsage":{"$seq":[
        \\   {"email":"org-42@example.test","tier":"free"},
        \\   {"email":"org-42@example.test","tier":"free","organization_name":null},
        \\   {"email":"org-42@example.test","tier":"free","organization_name":""},
        \\   {"email":"org-42@example.test","tier":"free","organization_name":"  "},
        \\   {"email":"ada@example.test","tier":"free","organization_name":"West Studio"},
        \\   {"$err":"summary offline"},
        \\   {"email":"ada@example.test","tier":"pro"}]}}
    );
    open(&h, .agents);
    for (0..4) |_| {
        for ([_][]const u8{ "org-42@example.test", "free", "Graff CLI account on this device", "Add credits", "View usage", "Sign out of CodeGraff" }) |label| _ = try y(&h, label);
        try testing.expect(!h.t.hasText("Organization"));
        try testing.expect(!h.t.hasText("Organization dashboard"));
        try h.t.clickText("Refresh");
        h.t.settle(0.5);
    }
    try testing.expect(h.t.hasText("West Studio"));
    try testing.expect(!h.t.hasText("ada@example.test"));
    try testing.expect(h.t.hasText("Organization dashboard"));
    try h.t.clickText("Refresh");
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("CodeGraff usage unavailable: summary offline"));
    try testing.expect(!h.t.hasText("West Studio"));
    try testing.expect(!h.t.hasText("Organization dashboard"));
    try h.t.clickText("Refresh");
    h.t.settle(0.5);
    for ([_][]const u8{ "ada@example.test", "pro", "Add credits", "View usage" }) |label| _ = try y(&h, label);
    try testing.expect(!h.t.hasText("Organization dashboard"));
}

test "organization billing: dashboard opens the organization URL and reports a browser failure" {
    const browser = @import("app_browser.zig");
    const Capture = struct {
        var calls: usize = 0;
        var correct: bool = true;
        fn record(url: []const u8) bool {
            calls += 1;
            correct = correct and std.mem.eql(u8, url, "https://codegraff.com/dashboard/org");
            return calls != 2;
        }
    };
    const saved = browser.open_external_url;
    browser.open_external_url = Capture.record;
    defer browser.open_external_url = saved;
    Capture.calls = 0;
    Capture.correct = true;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListAgentAccounts":{"accounts":[],"warnings":[]},"ListGraffLogins":[],"CodegraffJobs":{"jobs":[]},"CodegraffUsage":
    ++ organization_usage ++ "}");
    open(&h, .agents);
    const failure = "Couldn’t open the organization dashboard. Check your default browser.";
    // The browser refuses the second launch. A successful retry clears the remedy.
    for (1..4) |attempt| {
        try h.t.clickText("Organization dashboard");
        h.t.settle(0.5);
        try testing.expectEqual(attempt, Capture.calls);
        try testing.expect(Capture.correct);
        try testing.expectEqual(attempt == 2, h.t.hasText(failure));
    }
}

test "ux accounts: finishing a CodeGraff sign-in refreshes the open Accounts and GitHub CI pages" {
    const setup = @import("view_setup.zig");
    for ([_]struct { Section, []const u8, []const u8 }{
        .{ .agents, "CodegraffUsage", "grace@example.test" },
        .{ .github_ci, "CodegraffGithubRunners", "Run GitHub Actions on Codegraff" },
    }) |x| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        // A sign-in is open in the browser. Setup, which follows it, is
        // skipped: pressing Sign in with an address in the scene would open
        // a real browser.
        try connect(&h, signed_out[0 .. signed_out.len - 1] ++
            \\,"GetAutonomy":{"autonomy":"workspace"},"CodegraffAuthStatus":{"signedIn":false,"pending":true}}
        );
        setup.open(&h.a, 0);
        h.t.advance(0.3);
        try press(&h, "Skip setup");
        open(&h, x[0]);
        h.t.advance(0.3);
        try testing.expect(h.t.hasText("Waiting for your browser"));
        try testing.expect(control(&h, "Reopen browser to sign in to CodeGraff") != null);
        const asked = try sentCount(&h, x[1]);
        try testing.expect(asked > 0);

        // The browser finishes it, and the next poll hears so.
        h.a.engine.scene.?.deinit();
        h.a.engine.scene = null;
        try connect(&h,
            \\{"CodegraffAuthStatus":{"signedIn":true,"pending":false},
            \\ "CodegraffUsage":{"email":"grace@example.test","tier":"pro"},"CodegraffJobs":{"jobs":[]},
            \\ "CodegraffGithubRunners":{"available":true,"enabled":true,"installations":[]}}
        );
        h.t.advance(3);
        try testing.expectEqual(asked + 1, try sentCount(&h, x[1]));
        try testing.expect(control(&h, "Sign in to CodeGraff") == null);
        try testing.expect(control(&h, "Reopen browser to sign in to CodeGraff") == null);
        try testing.expect(h.t.hasText(x[2]));
    }
}

test "ux accounts: another computer's Accounts page says where to sign in, without a button" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    h.a.view.accounts.target = try testing.allocator.dupe(u8, "remote");
    try connect(&h, signed_out);
    open(&h, .agents);
    try testing.expect(h.t.hasText("To see its usage, sign in from CodeGraff on Build box."));
    try testing.expect(control(&h, "Sign in to CodeGraff") == null);
}

test "ux accounts: signing out of sync says how many chats stop, and Cancel keeps them" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"SignOut":{}}
    );
    try running(&h,
        \\[{"chatId":"a","status":"working"},{"chatId":"b","status":"working"}]
    );
    account.signOut(&h.a);
    h.t.settle(0.5);
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOut"));
    // Build box keeps its own chat running.
    try testing.expect(h.t.hasText("1 chat running on this computer will stop."));
    try press(&h, "Cancel");
    try testing.expect(!h.t.hasText("Sign out of sync?"));
    try testing.expect(h.a.view.dialogs.delete == null);

    account.signOut(&h.a);
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("Sign out of sync?"));
    h.press(.{ .key = ui.Shortcut.escape });
    try testing.expect(!h.t.hasText("Sign out of sync?"));
    try testing.expectEqual(@as(usize, 0), try sentCount(&h, "SignOut"));

    // Confirmed, it signs out once. A chat waiting for an answer stops too.
    try running(&h,
        \\[{"chatId":"a","status":"awaitingInput"}]
    );
    account.signOut(&h.a);
    h.t.settle(0.5);
    try testing.expect(h.t.hasText("1 chat running on this computer will stop."));
    try press(&h, "Sign out");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SignOut"));
    try testing.expect(!h.t.hasText("Sign out of sync?"));
}

test "ux accounts: with nothing running on this computer, signing out of sync asks nothing" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try running(&h,
        \\[{"chatId":"a","status":"idle"},{"chatId":"b","status":"working"}]
    );
    try connect(&h,
        \\{"SignOut":{}}
    );
    account.signOut(&h.a);
    h.t.settle(0.5);
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SignOut"));
    try testing.expect(h.a.view.dialogs.delete == null);
}

test "ux accounts: an agent with no login has one button, Sign in, and cloud computers come after" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    // One cloud computer to buy, and cloud sandboxes to make.
    try connect(&h, signed_out[0 .. signed_out.len - 1] ++
        \\,"CodegraffComputer":{"enabled":true,"freeSlots":1},"CodegraffSandboxes":{"enabled":true}}
    );
    open(&h, .agents);
    // Claude Code has a login, so only it offers another.
    var adds: usize = 0;
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, "Add account")) {
            adds += 1;
        },
        else => {},
    };
    try testing.expectEqual(@as(usize, 1), adds);
    const at = control(&h, "Sign in to Codex") orelse return error.MissingControl;
    const computers = h.t.findText("Cloud computer") orelse return error.MissingCloudComputers;
    const machines = h.t.findText("Cloud sandboxes") orelse return error.MissingCloudSandboxes;
    try testing.expect(computers.y > at.y and machines.y > at.y);
    // The browse card is drawn on macOS only.
    if (@import("builtin").os.tag == .macos) {
        const browse = h.t.findText("browse") orelse return error.MissingBrowse;
        try testing.expect(browse.y > at.y);
    }
    try press(&h, "Sign in to Codex");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "StartAgentLogin"));
}

test "ux accounts: Access comes first on the Agents page and saves the level picked" {
    if (!@import("view_setup.zig").enabled) return error.SkipZigTest;
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try connect(&h,
        \\{"ListHarnesses":[{"id":"pi","name":"Pi","installed":true,"enabled":true}],
        \\ "GetAutonomy":{"autonomy":"workspace","chosen":true},"SetAutonomy":{"autonomy":"full-access","chosen":true}}
    );
    open(&h, .harnesses);
    try testing.expect(try y(&h, "Access") < try y(&h, "Pi"));
    try testing.expect(!h.t.hasText("Autonomy"));
    try testing.expect(h.t.hasText("Edits this project. Asks before anything else."));
    try press(&h, "Full access");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SetAutonomy"));
    try testing.expect(h.t.hasText("Runs anything without asking."));
    // The level in use sends nothing more.
    try press(&h, "Full access");
    try testing.expectEqual(@as(usize, 1), try sentCount(&h, "SetAutonomy"));
}

const pairing_ready =
    \\{"GetRemoteControl":{"enabled":false},"GetRemoteApprovals":{"items":[]},
    \\ "GetControlPairing":{"pairingId":null,"candidate":null,"pairedDevices":[]}}
;

fn devices(h: *Harness, last_seen_ms: i64) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"local","name":"Studio","platform":"macos","version":"0.2.292"},
        \\ {"id":"synthetic-build-box-0002","name":"Build box in the back room of the synthetic workshop by the window over the yard","platform":"macos","version":"0.2.292"}]
    , .{});
    defer parsed.deinit();
    try h.a.devices.replace(parsed.value);
    h.a.devices.items[1].last_seen_ms = last_seen_ms;
    try connect(h, pairing_ready);
    open(h, .devices);
}

test "ux accounts: the device list comes first, and each line says Online or when it was last seen" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try devices(&h, h.a.nowMs() - 3 * 3600 * 1000);
    const first = try y(&h, "Studio");
    try testing.expect(first < try y(&h, "Pair a device"));
    try testing.expect(first < try y(&h, "Allow remote control"));
    const on = h.t.findText("Online") orelse return error.TextNotFound;
    const seen = h.t.findText("Last seen 3h ago") orelse return error.TextNotFound;
    // Each before its platform, on its own line.
    for ([_]ui.Rect{ on, seen }) |start| {
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => |tx| if (std.mem.eql(u8, tx.str, "macOS") and @abs(n.rect.y - start.y) < 6) try testing.expect(start.x < n.rect.x),
            else => {},
        };
    }
    // An offer can't reach a computer that's offline.
    try testing.expect(!h.t.hasText("Send pairing offer"));
}

test "ux accounts: a device's line ends before its buttons" {
    for ([_]f32{ 1000, 1200 }) |width| {
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        try devices(&h, h.a.nowMs());
        h.t.resize(width, 1400);
        h.t.settle(0.5);
        const name = try std.fmt.allocPrint(testing.allocator, "Send pairing offer to {s}", .{h.a.devices.items[1].name});
        defer testing.allocator.free(name);
        const offer = control(&h, name) orelse return error.MissingControl;
        for (h.t.ctx.nodes.items) |n| switch (n.content) {
            .text => {
                if (n.rect.x >= offer.x or n.rect.y + n.rect.h < offer.y - 8 or n.rect.y > offer.y + offer.h + 8) continue;
                try testing.expect(n.rect.x + n.rect.w <= offer.x + 0.5);
            },
            else => {},
        };
    }
}
