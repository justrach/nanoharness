//! Product-telemetry, crash-upload, and background-network killswitches.
//! Rules live in `protocol/privacy-killswitch.json`.
const std = @import("std");

pub const Decision = struct {
    do_not_track: bool,
    offline: bool,
    product_telemetry: bool,
    crash_upload: bool,
    background_network: bool,
    create_telemetry_id: bool,
};

pub const Env = struct {
    dnt: ?[]const u8 = null,
    offline: ?[]const u8 = null,

    pub fn fromMap(map: ?*const std.process.Environ.Map) Env {
        return .{
            .dnt = if (map) |m| m.get("DO_NOT_TRACK") else null,
            .offline = if (map) |m| m.get("HARNESS_OFFLINE") else null,
        };
    }

    pub fn fromGet(dnt: ?[]const u8, offline: ?[]const u8) Env {
        return .{ .dnt = dnt, .offline = offline };
    }
};

pub fn flagOn(value: ?[]const u8) bool {
    const v = std.mem.trim(u8, value orelse return false, " \t\r\n");
    var buf: [8]u8 = undefined;
    if (v.len > buf.len) return false;
    const low = std.ascii.lowerString(&buf, v);
    return std.mem.eql(u8, low, "1") or std.mem.eql(u8, low, "true") or std.mem.eql(u8, low, "yes");
}

pub fn decide(consent: bool, crash_consent: bool, env: Env) Decision {
    const do_not_track = flagOn(env.dnt);
    const offline = flagOn(env.offline);
    const blocked = do_not_track or offline;
    return .{
        .do_not_track = do_not_track,
        .offline = offline,
        .product_telemetry = consent and !blocked,
        .crash_upload = crash_consent and !blocked,
        .background_network = !blocked,
        .create_telemetry_id = consent and !blocked,
    };
}

pub fn productTelemetryAllowed(consent: bool, map: ?*const std.process.Environ.Map) bool {
    return decide(consent, false, .fromMap(map)).product_telemetry;
}

pub fn backgroundNetworkAllowed(map: ?*const std.process.Environ.Map) bool {
    return decide(true, true, .fromMap(map)).background_network;
}

pub fn backgroundNetworkAllowedGet(dnt: ?[]const u8, offline: ?[]const u8) bool {
    return decide(true, true, .fromGet(dnt, offline)).background_network;
}

/// The message a check the user started shows when a killswitch stops it,
/// so it never fails silently. `HARNESS_OFFLINE` wins when both are set.
/// Null when the check may run. Same wording as the engine's
/// `harness_proto::privacy::blocked_message("Update checks", ..)`.
pub fn updateChecksOff(env: Env) ?[]const u8 {
    if (flagOn(env.offline)) return "Update checks are off because HARNESS_OFFLINE is on.";
    if (flagOn(env.dnt)) return "Update checks are off because DO_NOT_TRACK is on.";
    return null;
}

pub fn updateChecksOffIn(map: ?*const std.process.Environ.Map) ?[]const u8 {
    return updateChecksOff(.fromMap(map));
}

/// On-device dictation's speech model download, which the person starts in
/// Settings: refused under either killswitch, with the reason. Null when it
/// may run.
pub fn modelDownloadsOff(env: Env) ?[]const u8 {
    if (flagOn(env.offline)) return "Speech model downloads are off because HARNESS_OFFLINE is on.";
    if (flagOn(env.dnt)) return "Speech model downloads are off because DO_NOT_TRACK is on.";
    return null;
}

test "on-device dictation: model downloads off message names the variable and is null by default" {
    try std.testing.expect(modelDownloadsOff(.{}) == null);
    try std.testing.expect(modelDownloadsOff(.fromGet("0", "false")) == null);
    try std.testing.expectEqualStrings("Speech model downloads are off because DO_NOT_TRACK is on.", (modelDownloadsOff(.fromGet("1", null)) orelse return error.Missing));
    try std.testing.expectEqualStrings("Speech model downloads are off because HARNESS_OFFLINE is on.", (modelDownloadsOff(.fromGet(null, "yes")) orelse return error.Missing));
    try std.testing.expectEqualStrings("Speech model downloads are off because HARNESS_OFFLINE is on.", (modelDownloadsOff(.fromGet("1", "1")) orelse return error.Missing));
}

test "update checks off message names the variable and is null by default" {
    try std.testing.expect(updateChecksOff(.{}) == null);
    try std.testing.expect(updateChecksOff(.fromGet("0", "false")) == null);
    try std.testing.expectEqualStrings("Update checks are off because DO_NOT_TRACK is on.", updateChecksOff(.fromGet("1", null)).?);
    try std.testing.expectEqualStrings("Update checks are off because HARNESS_OFFLINE is on.", updateChecksOff(.fromGet(null, "yes")).?);
    try std.testing.expectEqualStrings("Update checks are off because HARNESS_OFFLINE is on.", updateChecksOff(.fromGet("1", "1")).?);
}

/// Background network entry points in this app and the killswitch call
/// each must make: (file, where the entry starts, the token it must hold).
/// The entry runs to the next top-level or member `fn`. Removing a gate, or
/// moving an entry without updating this list, fails the test below.
const gated = [_]struct { file: []const u8, text: []const u8, start: []const u8, token: []const u8 }{
    .{ .file = "performance.zig", .text = @embedFile("performance.zig"), .start = "fn reconcile(", .token = "privacy.zig\").productTelemetryAllowed(" },
    .{ .file = "view_settings.zig", .text = @embedFile("view_settings.zig"), .start = "fn switchRow(", .token = "privacy.zig\").productTelemetryAllowed(" },
    .{ .file = "view_updates.zig", .text = @embedFile("view_updates.zig"), .start = "pub fn tick(", .token = "privacy.zig\").backgroundNetworkAllowed(" },
    .{ .file = "view_updates.zig", .text = @embedFile("view_updates.zig"), .start = "pub fn checkForUpdates(", .token = "privacy.zig\").updateChecksOffIn(" },
    .{ .file = "graff_update.zig", .text = @embedFile("graff_update.zig"), .start = "fn check(", .token = "privacy.zig\").updateChecksOffIn(" },
    .{ .file = "updates_host.zig", .text = @embedFile("updates_host.zig"), .start = "pub fn runUpdateDaemon(", .token = "privacy.zig\").updateChecksOff(" },
    .{ .file = "updates_host.zig", .text = @embedFile("updates_host.zig"), .start = "pub fn forEngine(", .token = "privacy.zig\").updateChecksOff(" },
    .{ .file = "updates_host.zig", .text = @embedFile("updates_host.zig"), .start = "pub fn runUpdateCli(", .token = "privacy.zig\").updateChecksOff(" },
    .{ .file = "updates_host.zig", .text = @embedFile("updates_host.zig"), .start = "pub fn fetchLatest(", .token = "self.network_block" },
    .{ .file = "updates_host.zig", .text = @embedFile("updates_host.zig"), .start = "pub fn handle(", .token = "u.network_block" },
    .{ .file = "view_settings_mcp.zig", .text = @embedFile("view_settings_mcp.zig"), .start = "pub fn logoNetwork(", .token = "backgroundNetworkAllowed(" },
    .{ .file = "view_settings_mcp.zig", .text = @embedFile("view_settings_mcp.zig"), .start = "fn logoTile(", .token = "logoNetwork(" },
    .{ .file = "view_settings_mcp.zig", .text = @embedFile("view_settings_mcp.zig"), .start = "pub fn serverMark(", .token = "logoNetwork(" },
    // A curl spawn isn't seen by any HTTP-client scan: pinned here instead.
    .{ .file = "dictation_download.zig", .text = @embedFile("dictation_download.zig"), .start = "pub fn start(", .token = "privacy.zig\").modelDownloadsOff(" },
};

fn entryBody(text: []const u8, start: []const u8) ?[]const u8 {
    const at = std.mem.indexOf(u8, text, start) orelse return null;
    const rest = text[at + start.len ..];
    var end = rest.len;
    for ([_][]const u8{ "\npub fn ", "\nfn ", "\n    pub fn ", "\n    fn " }) |marker| {
        if (std.mem.indexOf(u8, rest, marker)) |i| end = @min(end, i);
    }
    return rest[0..end];
}

test "privacy killswitch: every background network entry point consults it" {
    for (gated) |g| {
        const body = entryBody(g.text, g.start) orelse {
            std.debug.print("{s}: `{s}` moved; update privacy.zig's gated list\n", .{ g.file, g.start });
            return error.EntryMoved;
        };
        if (std.mem.indexOf(u8, body, g.token) == null) {
            std.debug.print("{s}: `{s}` no longer consults `{s}`\n", .{ g.file, g.start, g.token });
            return error.KillswitchBypassed;
        }
    }
}

test "privacy killswitch matches protocol vectors" {
    const path = @import("parity_options").privacy_killswitch;
    const text = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, path, std.testing.allocator, .limited(1 << 20));
    defer std.testing.allocator.free(text);
    const parsed = try std.json.parseFromSlice(std.json.Value, std.testing.allocator, text, .{});
    defer parsed.deinit();
    const cases = parsed.value.object.get("cases").?.array.items;
    try std.testing.expect(cases.len > 0);
    for (cases) |case_val| {
        const case = case_val.object;
        const env = case.get("env").?.object;
        const expect = case.get("expect").?.object;
        const got = decide(case.get("consent").?.bool, case.get("crashConsent").?.bool, .fromGet(
            if (env.get("DO_NOT_TRACK")) |v| v.string else null,
            if (env.get("HARNESS_OFFLINE")) |v| v.string else null,
        ));
        try std.testing.expectEqual(expect.get("doNotTrack").?.bool, got.do_not_track);
        try std.testing.expectEqual(expect.get("offline").?.bool, got.offline);
        try std.testing.expectEqual(expect.get("productTelemetry").?.bool, got.product_telemetry);
        try std.testing.expectEqual(expect.get("crashUpload").?.bool, got.crash_upload);
        try std.testing.expectEqual(expect.get("backgroundNetwork").?.bool, got.background_network);
        try std.testing.expectEqual(expect.get("createTelemetryId").?.bool, got.create_telemetry_id);
    }
}

test "DO_NOT_TRACK=1 does not write a telemetry ID file" {
    var dir = std.testing.tmpDir(.{});
    defer dir.cleanup();
    const allowed = decide(true, true, .fromGet("1", null)).create_telemetry_id;
    if (allowed) try dir.dir.writeFile(std.testing.io, .{ .sub_path = "telemetry-id", .data = "nope" });
    try std.testing.expectError(error.FileNotFound, dir.dir.access(std.testing.io, "telemetry-id", .{}));
}
