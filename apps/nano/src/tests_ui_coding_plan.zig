//! Coding Plan UI: remaining % from gateway JSON, waitlist for signed-in
//! users without the plan, catalog context overlay. Flag off by default.
const std = @import("std");
const testing = std.testing;
const json = std.json;
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const page = @import("view_settings_accounts.zig");
const plan = @import("coding_plan.zig");
const rules = @import("rules.zig");

const usage =
    \\{"email":"rach@example.test","tier":"Pro","credits_micro_usd":999999999,"spend_30d_micro_usd":400000000,"requests_30d":12}
;

const active_plan =
    \\{"active":true,"name":"Coding Plan","price_display":"$25/mo","remaining_percent":73,"remaining_days":24,"resets_at":"2027-01-25T00:00:00.000Z","waitlist":"not_joined","plan":{"id":"coding_v7","name":"Coding Plan","remaining_percent":73,"period_end":"2027-01-25T00:00:00.000Z"},"models":[{"id":"qwen4-coding","label":"qwen4-coding","rate_vs_flash":0.1,"rate_vs_flash_display":"0.1×","context_window":1048576,"access_note":"Plan only"},{"id":"inkling-2-mini","label":"inkling-2-mini","rate_vs_flash":0.08,"rate_vs_flash_display":"0.08×","context_window":524288},{"id":"deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","rate_vs_flash":1,"rate_vs_flash_display":"1×","context_window":1048576},{"id":"kimi-k3.2-flash","label":"Kimi K3.2 Flash","rate_vs_flash":6.7,"rate_vs_flash_display":"6.7×","context_window":1048576,"access_note":"Opt-in with credits"}],"estimated_tokens_remaining":{"by_model":{"qwen4-coding":900000000,"inkling-2-mini":1100000000,"deepseek-v4.1-flash":90000000,"kimi-k3.2-flash":13000000}}}
;

const bare_plan =
    \\{"active":true}
;

const inactive_plan =
    \\{"active":false,"plan":null,"waitlist":"not_joined"}
;

fn give(h: *Harness, comptime which: []const u8, reply: []const u8) !void {
    var parsed = try json.parseFromSlice(json.Value, testing.allocator, reply, .{});
    defer parsed.deinit();
    @field(page, which)(&h.a, parsed.value);
    h.t.settle(1);
}

fn applyPlan(h: *Harness, text: []const u8) !void {
    var parsed = try json.parseFromSlice(json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    plan.apply(&h.a, parsed.value);
    h.a.view.coding_plan.now_ms = rules.parseTime("2027-01-01T00:00:00Z");
}

fn pinFlag(h: *Harness) void {
    h.a.view.coding_plan.ui = true;
    h.a.account.codegraff.signed_in = true;
}

fn loadPlanModels(h: *Harness) !void {
    h.a.gpa.free(h.a.new_harness);
    h.a.new_harness = try testing.allocator.dupe(u8, "graff");
    h.a.gpa.free(h.a.models_for);
    h.a.models_for = try testing.allocator.dupe(u8, "graff");
    const agents = try json.parseFromSlice(json.Value, testing.allocator,
        \\[{"id":"graff","name":"graff","enabled":true}]
    , .{});
    defer agents.deinit();
    try h.a.harnesses.replace(agents.value);
    const catalog = try json.parseFromSlice(json.Value, testing.allocator,
        \\[{"id":"codegraff/qwen4-coding","label":"qwen4-coding","billing":"plan","context":131072},
        \\ {"id":"codegraff/inkling-2-mini","label":"inkling-2-mini","billing":"plan","context":131072},
        \\ {"id":"codegraff/deepseek-v4.1-flash","label":"DeepSeek V4.1 Flash","billing":"plan","context":131072},
        \\ {"id":"codegraff/kimi-k3.2-flash","label":"Kimi K3.2 Flash","billing":"plan","context":131072},
        \\ {"id":"codegraff/synthetic-notes","label":"Synthetic Notes","billing":"credits","context":200000}]
    , .{});
    defer catalog.deinit();
    try h.a.models.replace(catalog.value);
}

test "coding plan flag off leaves picker and usage unchanged" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    try loadPlanModels(&h);
    h.a.togglePicker();
    h.t.settle(1);
    try testing.expect(!h.t.containsText("Join waitlist"));
    try testing.expect(!h.t.containsText("73% left"));
    try testing.expect(!h.t.containsText("You're on the waitlist"));
    h.a.togglePicker();
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .usage;
    h.t.settle(1);
    try testing.expect(!h.t.containsText("Coding Plan"));
    try testing.expect(!h.t.containsText("Join waitlist"));
}

test "coding plan active shows remaining and four rates, never wholesale" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    pinFlag(&h);
    try applyPlan(&h, active_plan);
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .agents;
    h.t.resize(1200, 900);
    h.t.settle(1);
    try give(&h, "setUsage", usage);
    try testing.expect(h.t.containsText("73%"));
    try testing.expect(h.t.containsText("left"));
    try testing.expect(h.t.containsText("24 days"));
    try testing.expect(h.t.containsText("In use"));
    try testing.expect(h.t.containsText("0.1×"));
    try testing.expect(h.t.containsText("0.08×"));
    try testing.expect(h.t.containsText("1×"));
    try testing.expect(h.t.containsText("6.7×"));
    try testing.expect(!h.t.containsText("$400"));
    try testing.expect(!h.t.containsText("list price"));
    try testing.expect(!h.t.containsText("credits available"));
    try testing.expect(!h.t.containsText("Join waitlist"));
}

test "coding plan missing gateway fields are not drawn" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    pinFlag(&h);
    try applyPlan(&h, bare_plan);
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .usage;
    h.t.settle(1);
    try testing.expect(!h.t.containsText("$25/mo"));
    try testing.expect(!h.t.containsText("0.1×"));
    try testing.expect(!h.t.containsText("73%"));
    try testing.expect(!h.t.containsText("Join waitlist"));
}

test "coding plan models show catalog context, not a 128k default" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    pinFlag(&h);
    try applyPlan(&h, active_plan);
    try loadPlanModels(&h);
    h.a.togglePicker();
    h.t.settle(1);
    try testing.expect(h.t.containsText("Coding Plan"));
    try testing.expect(h.t.containsText("0.1×"));
    try testing.expect(h.t.containsText("73% left"));
    try testing.expect(!h.t.containsText("128k"));
    try h.t.hoverText("Kimi K3.2 Flash");
    h.t.advance(0.25);
    h.t.settle(1);
    try testing.expect(h.t.containsText("Context"));
    try testing.expect(h.t.containsText("1M"));
    try testing.expect(!h.t.containsText("128k"));
    try h.t.hoverText("inkling-2-mini");
    h.t.advance(0.25);
    h.t.settle(1);
    try testing.expect(h.t.containsText("512k"));
    try testing.expect(!h.t.containsText("128k"));
}

test "coding plan usage page is one shared pool from gateway remaining" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    pinFlag(&h);
    try applyPlan(&h, active_plan);
    h.a.engine.state = .connected;
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .usage;
    h.t.settle(1);
    try testing.expect(h.t.containsText("73%"));
    try testing.expect(h.t.containsText("left"));
    try testing.expect(h.t.containsText("24 days"));
    try testing.expect(!h.t.containsText("One shared pool this month"));
    try testing.expect(!h.t.containsText("$400"));
}

test "coding plan signed-in user without the plan sees join waitlist, not a subscribe upsell" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    pinFlag(&h);
    try applyPlan(&h, inactive_plan);
    try loadPlanModels(&h);
    h.a.togglePicker();
    h.t.settle(1);
    try testing.expect(h.t.containsText("Coding Plan · Join waitlist"));
    try testing.expect(!h.t.containsText("Subscribe"));
    try testing.expect(!h.t.containsText("$25/mo"));
    try testing.expect(!h.t.containsText("73% left"));
    h.a.togglePicker();
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .usage;
    h.t.settle(1);
    try testing.expect(h.t.containsText("Coding Plan · Join waitlist"));
    try testing.expect(!h.t.containsText("Add credits"));
}

test "coding plan waitlist join from a successful reply shows you're on the waitlist" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    pinFlag(&h);
    try applyPlan(&h, inactive_plan);
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"CodegraffCodingPlanWaitlist":{"ok":true}}
    , .{});
    h.a.engine.state = .connected;
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .usage;
    h.t.settle(1);
    try testing.expect(h.t.containsText("Coding Plan · Join waitlist"));
    h.t.clickText("Coding Plan · Join waitlist") catch return error.MissingWaitlist;
    _ = h.a.engine.pump();
    h.t.settle(1);
    try testing.expect(h.t.containsText("You're on the waitlist"));
    try testing.expect(!h.t.containsText("Join waitlist"));
}

test "coding plan waitlist 404 is not treated as a join" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    pinFlag(&h);
    try applyPlan(&h, inactive_plan);
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"CodegraffCodingPlanWaitlist":{"$err":"Coding Plan waitlist isn't available yet."}}
    , .{});
    h.a.engine.state = .connected;
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .usage;
    h.t.settle(1);
    h.t.clickText("Coding Plan · Join waitlist") catch return error.MissingWaitlist;
    _ = h.a.engine.pump();
    h.t.settle(1);
    try testing.expect(h.t.containsText("Join waitlist"));
    try testing.expect(!h.t.containsText("You're on the waitlist"));
    try testing.expect(h.t.containsText("isn't available yet"));
}

test "coding plan signed out never shows the waitlist even with the flag on" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.coding_plan.ui = true;
    h.a.account.codegraff.signed_in = false;
    try applyPlan(&h, inactive_plan);
    try loadPlanModels(&h);
    h.a.togglePicker();
    h.t.settle(1);
    try testing.expect(!h.t.containsText("Join waitlist"));
    try testing.expect(!h.t.containsText("You're on the waitlist"));
}

test "coding plan waitlist shows after engine connect without opening the account menu" {
    const App = @import("app.zig").App;
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    h.a.view.coding_plan.ui = true;
    h.a.account.codegraff.signed_in = false;
    try loadPlanModels(&h);
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"CodegraffAuthStatus":{"signedIn":true},"CodegraffCodingPlan":{"active":false,"plan":null,"waitlist":"not_joined"}}
    , .{});
    h.a.engine.state = .connected;
    App.stateChanged(&h.a, .connected);
    while (h.a.engine.pump()) {}
    h.t.settle(1);
    try testing.expect(h.a.account.codegraff.signed_in);
    h.a.togglePicker();
    while (h.a.engine.pump()) {}
    h.t.settle(1);
    try testing.expect(h.t.containsText("Coding Plan · Join waitlist"));
}

test "coding plan gateway error does not invent waitlist or remaining" {
    var h: Harness = undefined;
    try h.init(true);
    defer h.deinit();
    pinFlag(&h);
    try loadPlanModels(&h);
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator,
        \\{"CodegraffCodingPlan":{"$err":"couldn't reach CodeGraff"}}
    , .{});
    h.a.engine.state = .connected;
    h.a.togglePicker();
    while (h.a.engine.pump()) {}
    h.t.settle(1);
    try testing.expect(!h.t.containsText("Join waitlist"));
    try testing.expect(!h.t.containsText("You're on the waitlist"));
    try testing.expect(!h.t.containsText("73%"));
    try testing.expect(!h.t.containsText("0.11×"));
    try testing.expect(!h.t.containsText("$25/mo"));
}
