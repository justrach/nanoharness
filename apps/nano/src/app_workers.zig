//! App-owned background tasks and their main-thread deliveries. A native
//! wake contains no App or payload pointer: it can run after shutdown, or
//! never run at all, without stranding a payload or referencing dead state.
const std = @import("std");
const builtin = @import("builtin");
const nanoui = @import("nanoui");

pub const Message = struct {
    /// Main-thread only. Always consumes the message, even when discarded.
    finish: *const fn (*Message, apply: bool) void,
    owner: *Workers = undefined,
    next: ?*Message = null,
};

pub const Workers = struct {
    group: std.Io.Group = .init,
    stopped: bool = false, // main-thread only

    pub fn start(w: *Workers, io: std.Io, func: anytype, args: std.meta.ArgsTuple(@TypeOf(func))) !void {
        if (w.stopped) return error.ShuttingDown;
        try w.group.concurrent(io, func, args);
    }

    /// Transfers an owned payload from a tracked producer. The producer
    /// must not use it after posting, and must be joined before `stop`
    /// drains the inbox. Native callbacks are only wakeups, not ownership.
    pub fn post(w: *Workers, message: *Message) void {
        message.owner = w;
        lock();
        if (tail) |last| last.next = message else head = message;
        tail = message;
        mutex.unlock();
        if (!builtin.is_test) _ = nanoui.App.onMain(null, wake);
    }

    /// Also checked at the frame boundary in case the native queue refused a wake.
    pub fn drain(w: *Workers) void {
        while (take(w)) |message| message.finish(message, !w.stopped);
    }

    pub fn stop(w: *Workers, io: std.Io) void {
        w.stopped = true;
        w.group.cancel(io);
        w.drain();
    }
};

var mutex: std.atomic.Mutex = .unlocked;
var head: ?*Message = null;
var tail: ?*Message = null;

fn lock() void {
    while (!mutex.tryLock()) std.Thread.yield() catch {};
}

fn take(owner: ?*Workers) ?*Message {
    lock();
    defer mutex.unlock();
    var prev: ?*Message = null;
    var link = &head;
    while (link.*) |message| {
        if (owner == null or owner.? == message.owner) {
            link.* = message.next;
            if (tail == message) tail = prev;
            message.next = null;
            return message;
        }
        prev = message;
        link = &message.next;
    }
    return null;
}

fn wake(_: ?*anyopaque) callconv(.c) void {
    while (take(null)) |message| message.finish(message, !message.owner.stopped);
}

test "worker lifecycle cancels and joins active work, discarding its queued payload once" {
    const t = std.testing;
    const Job = struct {
        workers: *Workers,
        started: std.atomic.Value(bool) = .init(false),
        cancelled: bool = false,
        received: u8 = 0,
        applied: bool = false,
        message: Message = .{ .finish = finish },

        fn run(job: *@This(), io: std.Io) void {
            job.started.store(true, .release);
            io.sleep(.fromSeconds(30), .awake) catch |err| {
                job.cancelled = err == error.Canceled;
            };
            job.workers.post(&job.message);
        }

        fn finish(message: *Message, apply: bool) void {
            const job: *@This() = @fieldParentPtr("message", message);
            job.received += 1;
            job.applied = apply;
        }
    };
    var workers: Workers = .{};
    var job: Job = .{ .workers = &workers };
    defer workers.stop(t.io);
    try workers.start(t.io, Job.run, .{ &job, t.io });
    while (!job.started.load(.acquire)) std.Thread.yield() catch {};
    workers.stop(t.io);
    try t.expect(job.cancelled);
    try t.expectEqual(@as(u8, 1), job.received);
    try t.expect(!job.applied);
    try t.expect(take(&workers) == null);
    try t.expectError(error.ShuttingDown, workers.start(t.io, Job.run, .{ &job, t.io }));
}
