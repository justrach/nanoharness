//! Only the app's own watched PTYs and provider-reported reset times have
//! actions. Output text, the state of a reply and guesses about limits do not.
const std = @import("std");
const App = @import("app.zig").App;
const Run = @import("app_actions.zig").Run;
const Log = @import("termlog.zig").Log;

pub fn canStop(run: *const Run, selected: ?[]const u8, connected: bool) bool {
    const owner = run.chat orelse return false;
    return connected and owner.len != 0 and std.mem.eql(u8, owner, selected orelse return false) and
        run.interactive() and run.host == null and run.terminal.len != 0 and
        run.opening == null and run.watch != null and run.exited == null and
        run.stopping == null and !run.stopped;
}

/// The log has already applied SGR and carriage returns. Borrow a bounded
/// suffix, even for streams that never print a newline.
pub fn outputTail(log: *const Log, budget: usize) []const u8 {
    var i = log.lines.items.len;
    while (i > 0) {
        i -= 1;
        const line = std.mem.trimEnd(u8, log.lines.items[i].text.items, " \t\r");
        if (line.len == 0) continue;
        var start = line.len -| budget;
        while (start < line.len and line[start] & 0xc0 == 0x80) start += 1;
        const tail = line[start..];
        return if (std.unicode.utf8ValidateSlice(tail)) tail else "";
    }
    return "";
}

pub const Reminder = struct {
    at: ?i64 = null,

    pub fn arm(self: *Reminder, reset: ?i64, now: i64) bool {
        const at = reset orelse return false;
        if (at <= now) return false;
        self.at = at;
        return true;
    }

    pub fn cancel(self: *Reminder) void {
        self.at = null;
    }

    pub fn takeDue(self: *Reminder, now: i64) bool {
        if (now < (self.at orelse return false)) return false;
        self.cancel();
        return true;
    }
};

/// The page's data arenas are replaced on refresh. Hold only a comparison
/// key and display text, independent of the selected account or chat.
pub const Alarm = struct {
    timer: Reminder = .{},
    key: u64,
    shown: bool = false,
    title: [128]u8 = undefined,
    len: usize = 0,

    pub fn name(self: *const Alarm) []const u8 {
        return self.title[0..self.len];
    }

    pub fn init(device: ?[]const u8, provider: []const u8, account: []const u8, label: []const u8) Alarm {
        var key: u64 = 0;
        for ([_][]const u8{ device orelse "", provider, account, label }) |part| key = std.hash.Wyhash.hash(key, part);
        var alarm = Alarm{ .key = key };
        const title = std.fmt.bufPrint(&alarm.title, "{s} · {s}", .{ provider, label }) catch
            std.fmt.bufPrint(&alarm.title, "Provider usage", .{}) catch unreachable;
        alarm.len = title.len;
        return alarm;
    }
};

pub fn tick(a: *App, now: f64) ?f64 {
    if (a.view.accounts.reminders.items.len == 0) return null;
    return tickAt(a, now, a.nowMs());
}

/// Compare with wall time even after sleep. App.tick takes monotonic deadlines.
pub fn tickAt(a: *App, now: f64, now_ms: i64) ?f64 {
    const p = &a.view.accounts;
    var next: ?i64 = null;
    var i: usize = 0;
    while (i < p.reminders.items.len) {
        const alarm = &p.reminders.items[i];
        if (alarm.timer.takeDue(now_ms)) {
            var buf: [200]u8 = undefined;
            const message = std.fmt.bufPrintSentinel(&buf, "{s} reached its scheduled reset time.", .{alarm.name()}, 0) catch unreachable;
            a.setCalmNotice(message);
            if (!@import("builtin").is_test and !a.offscreen) {
                const native = @import("native_notification.zig");
                if (@import("sound.zig").bannerAllowed(a.settings.get(.notifications_enabled), a.settings.get(.notifications_background_only), native.focused()))
                    _ = native.post("Usage reminder", message, null);
            }
            _ = p.reminders.orderedRemove(i);
            a.redraw();
            continue;
        }
        const at = alarm.timer.at orelse {
            _ = p.reminders.orderedRemove(i);
            continue;
        };
        next = @min(next orelse at, at);
        i += 1;
    }
    const deadline = next orelse return null;
    return now + @as(f64, @floatFromInt(@min(deadline -| now_ms, 60_000))) / 1000;
}
