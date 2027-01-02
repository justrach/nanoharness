//! A lightweight sample for the selected chat's live turn. The model server
//! reports work on its host, so a sample never follows a chat or a device.
const std = @import("std");
const App = @import("app.zig").App;
const native = @import("native_flint.zig");
const requests = @import("requests.zig");
const rpc = @import("rpc.zig");
const workspace = @import("workspace.zig");

fn glimmerModel(name: []const u8) ?native.ModelKind {
    var buf: [96]u8 = undefined;
    if (name.len > buf.len) return null;
    const id = std.ascii.lowerString(&buf, name);
    const prefix = native.provider ++ "/";
    // Older local catalogs used bare IDs. Never strip another provider.
    const local = if (std.mem.startsWith(u8, id, prefix)) id[prefix.len..] else id;
    return switch (native.ModelKind.parse(local)) {
        .glimmer => .glimmer,
        .glimmer_int8 => .glimmer_int8,
        else => null,
    };
}

test "glimmer progress: managed model IDs keep their precision" {
    for ([_][]const u8{ native.glimmer_model, native.glimmer_model ++ "-int4", "Muse-Glimmer-1.5-30B-INT4", "glimmer" }) |id|
        try std.testing.expect(glimmerModel(id) == .glimmer);
    for ([_][]const u8{ native.glimmer_int8_model, "Muse-Glimmer-1.5-30B-MLX-8bit", "glimmer_int8" }) |id|
        try std.testing.expect(glimmerModel(id) == .glimmer_int8);
    for ([_][]const u8{ "other/muse-glimmer-1.5-30b", native.glimmer_model ++ "-other", native.qwen4_model }) |id|
        try std.testing.expect(glimmerModel(id) == null);
}

pub const Sample = struct {
    phase: enum { loading, prefill, decode },
    current: u64,
    total: u64,

    fn read(value: std.json.Value, expected: native.ModelKind) ?Sample {
        if (value != .object) return null;
        const obj = value.object;
        const model = obj.get("model") orelse return null;
        if (model != .string or !std.mem.eql(u8, model.string, expected.wire())) return null;
        const phase = obj.get("phase") orelse return null;
        if (phase != .string) return null;
        const current = count(obj.get("current") orelse return null) orelse return null;
        const total = count(obj.get("total") orelse return null) orelse return null;
        const kind = std.meta.stringToEnum(@FieldType(Sample, "phase"), phase.string) orelse return null;
        if (kind == .prefill and current > total) return null;
        return .{ .phase = kind, .current = current, .total = total };
    }

    fn count(value: std.json.Value) ?u64 {
        return if (value == .integer) std.math.cast(u64, value.integer) else null;
    }

    pub fn label(s: Sample, c: *@import("nanoui").ui.Context, comptime size: enum { full, short, minimal }) []const u8 {
        const prefix = switch (size) {
            .full => "Local Glimmer · ",
            .short => "Glimmer · ",
            .minimal => "",
        };
        return switch (s.phase) {
            .loading => if (size == .short) "Loading Glimmer" else prefix ++ "Loading model",
            .prefill => if (s.total == 0)
                prefix ++ "Reading prompt"
            else
                c.print(prefix ++ (if (size == .full) "Reading prompt · {d}/{d} tokens" else "{d}/{d}"), .{ s.current, s.total }),
            // The generation limit is a ceiling, not a target.
            .decode => c.print(prefix ++ (if (size == .full) "Generating · " else "") ++ "{d} {s}", .{ s.current, if (s.current == 1) "token" else "tokens" }),
        };
    }
};

/// Owned by a single chat feed. Its RPC registration is cancelled before
/// the feed is removed, including when a different chat takes focus.
pub const State = struct {
    kind: ?native.ModelKind = null,
    device: ?[]u8 = null,
    started_ms: ?i64 = null,
    connection: u64 = 0,
    pending: ?u64 = null,
    next: f64 = 0,
    unsupported: bool = false,
    sample: ?Sample = null,

    pub fn clear(s: *State, a: *App) void {
        if (s.pending) |id| a.engine.cancel(id);
        if (s.device) |d| a.gpa.free(d);
        s.* = .{};
    }

    pub fn tick(s: *State, a: *App, chat_id: []const u8, now: f64, handler: rpc.Handler) ?f64 {
        const session = workspace.sessionOf(a.sessions.items, chat_id) orelse return s.stop(a);
        if (session.status != .working or a.optimistic.isStopping(chat_id)) return s.stop(a);
        const chat = a.findChat(chat_id) orelse return s.stop(a);
        if (!std.mem.eql(u8, chat.harness orelse "graff", "graff")) return s.stop(a);
        const kind = glimmerModel(chat.model orelse return s.stop(a)) orelse return s.stop(a);
        const device = chat.device_id orelse return s.stop(a);
        const conn = a.engine_start.connection_generation;
        if (kind != s.kind or session.started_ms != s.started_ms or conn != s.connection or
            !std.mem.eql(u8, s.device orelse "", device))
        {
            s.clear(a);
            s.device = a.gpa.dupe(u8, device) catch return null;
            s.kind = kind;
            s.started_ms = session.started_ms;
            s.connection = conn;
        }
        if (s.unsupported) return null;
        if (s.pending != null) {
            // Do not keep an old counter on screen while the host stalls.
            if (now >= s.next) s.sample = null;
            return if (s.sample != null) s.next else null;
        }
        if (now >= s.next) {
            s.next = now + 1;
            const target: ?[]const u8 = if (std.mem.eql(u8, a.device_id orelse "", device)) null else device;
            s.pending = a.send_(requests.nativeGlimmerProgress(target), handler);
            if (s.pending == null) s.sample = null;
        }
        return s.next;
    }

    fn stop(s: *State, a: *App) ?f64 {
        if (s.kind != null) s.clear(a);
        return null;
    }

    pub fn reply(s: *State, id: u64, result: rpc.Reply) void {
        if (s.pending != id) return;
        s.pending = null;
        s.sample = switch (result) {
            .ok => |value| Sample.read(value, s.kind.?),
            else => null,
        };
        if (result == .err) {
            s.unsupported = std.ascii.findIgnoreCase(result.err, "unknown method") != null or
                std.ascii.findIgnoreCase(result.err, "unsupported method") != null;
        }
    }
};
