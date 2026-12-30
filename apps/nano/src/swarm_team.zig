//! A draft owns its model ids. Catalog refreshes can replace all underlying strings.
const std = @import("std");
const Model = @import("workspace.zig").Model;
const eql = std.mem.eql;

pub const Mode = enum { same, custom, auto };
pub const final = 6;
pub const max_runs = 16;
pub const agents = [_]struct { id: []const u8, label: []const u8 }{
    .{ .id = "graff", .label = "Graff" },
    .{ .id = "codex", .label = "Codex" },
    .{ .id = "antigravity", .label = "Antigravity" },
    .{ .id = "claude-code", .label = "Claude" },
};

pub const Pick = struct {
    agent: []const u8,
    model: []const u8,
    reasoning: ?[]const u8,
};

/// Catalog order varies. Ultracode and Ultrathink also change settings or
/// the prompt, so they must be selected explicitly.
pub fn highestEffort(levels: []const []const u8) ?[]const u8 {
    for ([_][]const u8{ "ultra", "max", "xhigh", "high", "medium", "low", "minimal" }) |want| {
        for (levels) |level| if (eql(u8, level, want)) return level;
    }
    return null;
}

pub const Choice = struct {
    agent: usize = 0,
    bytes: [256]u8 = undefined,
    len: usize = 0,
    effort: [16]u8 = undefined,
    effort_len: usize = 0,

    pub fn from(agent: usize, model: []const u8) Choice {
        var result = Choice{ .agent = agent };
        if (model.len <= result.bytes.len) {
            @memcpy(result.bytes[0..model.len], model);
            result.len = model.len;
        }
        return result;
    }
    pub fn forModel(agent: usize, model: Model) Choice {
        var choice = from(agent, model.id);
        if (highestEffort(model.levels)) |level| choice.setEffort(level);
        return choice;
    }
    pub fn pin(self: *const Choice) Pick {
        return .{ .agent = agents[self.agent].id, .model = self.bytes[0..self.len], .reasoning = if (self.effort_len > 0) self.effort[0..self.effort_len] else null };
    }
    pub fn find(self: *const Choice, models: []const Model) ?Model {
        for (models) |m| if (eql(u8, self.pin().model, m.id)) return m;
        return null;
    }
    pub fn setEffort(self: *Choice, level: []const u8) void {
        if (level.len > self.effort.len) return;
        @memcpy(self.effort[0..level.len], level);
        self.effort_len = level.len;
    }
};

pub const Draft = struct {
    mode: Mode = .same,
    count: usize = 2,
    extra: usize = 1,
    shared: Choice = .{},
    custom: ?[7]Choice = null,
    automatic: [7]Choice = @splat(.{}),
    auto_count: ?usize = null,
    suggested_count: usize = 2,

    pub fn slot(self: *Draft, index: usize) *Choice {
        return switch (self.mode) {
            .same => &self.shared,
            .custom => &self.custom.?[index],
            .auto => &self.automatic[index],
        };
    }
    pub fn switchTo(self: *Draft, mode: Mode) void {
        if (mode == .custom and self.custom == null) {
            self.custom = if (self.mode == .auto) self.automatic else @splat(self.shared);
            if (self.mode == .auto) self.count = self.auto_count orelse self.suggested_count;
        }
        self.mode = mode;
    }

    // Auto stays on the CodeGraff route. Use the lighter Flash tier for
    // checking evidence and reserve Pro for synthesis on multi-part goals.
    pub fn suggest(self: *Draft, models: []const Model, goal: []const u8) usize {
        var flash: ?Model = null;
        var pro: ?Model = null;
        for (models) |m| {
            if (!std.mem.startsWith(u8, m.id, "codegraff/deepseek-")) continue;
            if (flash == null and std.mem.indexOf(u8, m.id, "-flash") != null) flash = m;
            if (pro == null and std.mem.indexOf(u8, m.id, "-pro") != null) pro = m;
        }
        const parts = std.mem.countScalar(u8, goal, '\n') + std.mem.countScalar(u8, goal, '?');
        const complex = goal.len > 180 or parts >= 2;
        self.suggested_count = if (goal.len > 600 or parts >= 5) 4 else if (complex) 3 else 2;
        self.automatic = @splat(if (flash) |m| Choice.forModel(0, m) else .{});
        if (complex) {
            if (pro) |m| self.automatic[final] = Choice.forModel(0, m);
        }
        return self.auto_count orelse self.suggested_count;
    }
};

pub fn creditRoute(pick: Pick) bool {
    return eql(u8, pick.agent, "graff") and std.mem.startsWith(u8, pick.model, "codegraff/");
}

/// Dollars, up to two decimal places. Never round a typed limit upward.
pub fn micros(text: []const u8) ?u64 {
    if (text.len == 0 or text.len > 10) return null;
    var value: u64 = 0;
    var decimals: ?usize = null;
    for (text) |b| {
        if (b == '.' and decimals == null) {
            decimals = 0;
            continue;
        }
        if (!std.ascii.isDigit(b)) return null;
        if (decimals) |*digits| {
            digits.* += 1;
            if (digits.* > 2) return null;
        }
        value = value * 10 + (b - '0');
    }
    if (value == 0) return null;
    return value * switch (decimals orelse 0) {
        0 => @as(u64, 1_000_000),
        1 => @as(u64, 100_000),
        else => @as(u64, 10_000),
    };
}

test "completion swarm budget rejects fractional cents, malformed or zero amounts" {
    for ([_][]const u8{ "", "0.00", "-.10", "1e7", "1..1", ".005", "10000000000000000" }) |v|
        try std.testing.expect(micros(v) == null);
    try std.testing.expectEqual(@as(?u64, 1500000), micros("1.50"));
    try std.testing.expectEqual(@as(?u64, 500000), micros(".5"));
    try std.testing.expectEqual(@as(?u64, 3000000), micros("3"));
}

test "completion swarm auto allocates only live CodeGraff tiers and custom choices stay independent" {
    const models = [_]Model{
        .{ .label = "Flash", .id = "other/deepseek-v4-flash" },
        .{ .label = "Pro", .id = "codegraff/deepseek-v4-pro" },
        .{ .label = "Flash", .id = "codegraff/deepseek-v4-flash" },
    };
    var draft: Draft = .{};
    draft.switchTo(.auto);
    try std.testing.expectEqual(@as(usize, 2), draft.suggest(&models, "Compare"));
    try std.testing.expectEqualStrings(models[2].id, draft.slot(final).pin().model);
    try std.testing.expectEqual(@as(usize, 3), draft.suggest(&models, "Compare? Validate?"));
    try std.testing.expectEqualStrings(models[1].id, draft.slot(final).pin().model);
    draft.switchTo(.custom);
    try std.testing.expectEqual(@as(usize, 3), draft.count);
    draft.slot(1).* = Choice.from(1, "synthetic");
    draft.slot(1).setEffort("high");
    try std.testing.expectEqualStrings(models[2].id, draft.slot(0).pin().model);
    try std.testing.expectEqualStrings("high", draft.slot(1).pin().reasoning.?);
    try std.testing.expect(draft.slot(0).pin().reasoning == null);
    draft.switchTo(.auto);
    _ = draft.suggest(models[0..2], "Compare");
    try std.testing.expectEqual(@as(usize, 0), draft.slot(0).len);
}

test "completion swarm effort ranks only ordinary levels advertised by this model" {
    const team = @This();
    if (!@hasDecl(team, "highestEffort")) return error.MissingEffortRule;
    const cases = [_]struct { levels: []const []const u8, want: ?[]const u8 }{
        .{ .levels = &.{}, .want = null },
        .{ .levels = &.{ "none", "ultracode", "ultrathink", "unknown" }, .want = null },
        .{ .levels = &.{ "none", "minimal" }, .want = "minimal" },
        .{ .levels = &.{ "low", "minimal" }, .want = "low" },
        .{ .levels = &.{ "medium", "low" }, .want = "medium" },
        .{ .levels = &.{ "high", "medium", "ultracode" }, .want = "high" },
        .{ .levels = &.{ "xhigh", "high", "ultrathink" }, .want = "xhigh" },
        .{ .levels = &.{ "max", "xhigh", "low" }, .want = "max" },
        .{ .levels = &.{ "none", "ultra", "max", "ultracode" }, .want = "ultra" },
    };
    for (cases) |case| {
        const actual = team.highestEffort(case.levels);
        if (case.want) |level| {
            try std.testing.expectEqualStrings(level, actual orelse return error.MissingEffort);
        } else try std.testing.expect(actual == null);
    }
}

test "completion swarm effort assigns each explicit pin independently and preserves unadvertised defaults" {
    const models = [_]Model{
        .{ .id = "codegraff/deepseek-v4-flash", .label = "Flash", .levels = &.{ "none", "high", "medium" } },
        .{ .id = "codegraff/deepseek-v4-pro", .label = "Pro", .levels = &.{ "max", "high" } },
        .{ .id = "codegraff/synthetic", .label = "No ladder", .reasoning_default = "high" },
    };
    var draft: Draft = .{};
    try std.testing.expect(draft.shared.pin().reasoning == null);
    if (!@hasDecl(Choice, "forModel")) return error.MissingModelChoice;
    draft.shared = Choice.forModel(0, models[0]);
    try std.testing.expectEqualStrings("high", draft.slot(final).pin().reasoning orelse return error.MissingEffort);
    draft.switchTo(.custom);
    draft.slot(1).* = Choice.forModel(0, models[2]);
    draft.slot(final).* = Choice.forModel(0, models[1]);
    try std.testing.expectEqualStrings("high", draft.slot(0).pin().reasoning.?);
    try std.testing.expect(draft.slot(1).pin().reasoning == null);
    try std.testing.expectEqualStrings("max", draft.slot(final).pin().reasoning orelse return error.MissingEffort);
    const raw = Choice.from(0, models[1].id);
    try std.testing.expect(raw.pin().reasoning == null);
}

test "completion swarm effort auto checks each selected tier's own ladder" {
    const models = [_]Model{
        .{ .id = "codegraff/deepseek-v4-flash", .label = "Flash", .levels = &.{ "medium", "low" } },
        .{ .id = "codegraff/deepseek-v4-pro", .label = "Pro", .levels = &.{ "high", "xhigh" } },
    };
    var draft: Draft = .{};
    draft.switchTo(.auto);
    const count = draft.suggest(&models, "Compare? Validate?");
    for (0..count) |i| try std.testing.expectEqualStrings("medium", draft.slot(i).pin().reasoning orelse return error.MissingReviewerEffort);
    try std.testing.expectEqualStrings("xhigh", draft.slot(final).pin().reasoning orelse return error.MissingFinalEffort);
}
