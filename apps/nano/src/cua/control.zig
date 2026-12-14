//! CUA approval gate, wire status, and release dev-flag guard.
//! Anything on the user's socket may turn something off or read the state;
//! nothing but a real hardware click in Harness turns something on.
//! Zero `nanoui` dependency.
const std = @import("std");

pub const Want = enum {
    input,
    whole_screen,
    @"resume",

    pub fn parse(s: []const u8) ?Want {
        return std.meta.stringToEnum(Want, s);
    }

    pub fn question(w: Want) []const u8 {
        return switch (w) {
            .input => "Allow input for one Graff turn?",
            .whole_screen => "Allow whole-screen access?",
            .@"resume" => "Resume Computer Use?",
        };
    }
};

/// Allow does nothing this long after the question appears, so a click meant
/// for whatever was under the pointer can't answer it.
pub const armed_after: f64 = 0.7;
/// An unanswered question goes away: it can't be answered by accident later.
pub const lifetime: f64 = 60;
/// After a Deny, new questions are refused this long, so nothing can keep
/// raising the window until the user gives in.
pub const quiet_after_deny: f64 = 15;

/// One question, and who is waiting for its answer.
pub const Request = struct {
    want: Want,
    at: f64,
    /// 0: nobody's waiting, the user asked in the panel (connections start at 1).
    conn: u64,
    from_buf: [32]u8 = undefined,
    from_len: u8 = 0,
    id_buf: [64]u8 = undefined,
    id_len: u8 = 0,

    /// Who says it's asking. Programs name themselves: this isn't proof.
    pub fn from(r: *const Request) []const u8 {
        return r.from_buf[0..r.from_len];
    }

    pub fn id(r: *const Request) []const u8 {
        return r.id_buf[0..r.id_len];
    }
};

pub const Gate = struct {
    request: ?Request = null,
    quiet_until: f64 = 0,

    pub const Asked = enum { waiting, busy, quiet };

    pub fn ask(g: *Gate, want: Want, from: []const u8, conn: u64, id: []const u8, now: f64) Asked {
        if (g.request != null) return .busy;
        if (now < g.quiet_until) return .quiet;
        if (id.len > 64) return .busy;
        var r: Request = .{ .want = want, .at = now, .conn = conn };
        @memcpy(r.id_buf[0..id.len], id);
        r.id_len = @intCast(id.len);
        // Shown to the user: printable ASCII only, up to 32 bytes, never empty.
        for (from) |ch| {
            if (r.from_len >= r.from_buf.len) break;
            if (ch < 0x20 or ch > 0x7e) continue;
            r.from_buf[r.from_len] = ch;
            r.from_len += 1;
        }
        if (r.from_len == 0) {
            const unknown = "A program";
            @memcpy(r.from_buf[0..unknown.len], unknown);
            r.from_len = unknown.len;
        }
        g.request = r;
        return .waiting;
    }

    pub fn armed(g: *const Gate, now: f64) bool {
        const r = g.request orelse return false;
        return now >= r.at + armed_after;
    }

    pub fn expired(g: *const Gate, now: f64) bool {
        const r = g.request orelse return false;
        return now >= r.at + lifetime;
    }

    /// The question, answered with Allow or gone away.
    pub fn take(g: *Gate) ?Request {
        const r = g.request;
        g.request = null;
        return r;
    }

    pub fn deny(g: *Gate, now: f64) ?Request {
        g.quiet_until = now + quiet_after_deny;
        return g.take();
    }
};

/// Wire reply to every `nanocua/*` control call. Field names are wire format.
pub const Status = struct {
    installed: bool = true,
    running: bool = true,
    stopped: bool = false,
    input: bool = false,
    inputHeld: bool = false,
    inputArmed: bool = false,
    inputTurns: usize = 0,
    persistentInput: bool = false,
    wholeScreen: bool = false,
    accessibility: bool = false,
    screenRecording: bool = false,
    agents: usize = 0,
    calls: u64 = 0,
    stopKey: bool = false,
    pending: ?[]const u8 = null,
    outcome: ?[]const u8 = null,
};

pub fn statusJson(a: std.mem.Allocator, s: Status) ![]u8 {
    return std.json.Stringify.valueAlloc(a, s, .{});
}

/// nanoui's `--nanoui-*` flags drive a window from the command line, which is
/// for debug tests only. Release builds must refuse them.
pub fn devFlagRefused(mode: std.lang.Optimize, arg: []const u8) bool {
    return mode != .debug and std.mem.startsWith(u8, arg, "--nanoui-");
}
