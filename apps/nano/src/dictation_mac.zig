//! On-device dictation's microphone on the Mac: an AudioQueue that asks the
//! system for 16 kHz, one channel, floats (it converts whatever the device
//! records), and the microphone permission. Buffers arrive on the queue's
//! own thread and are copied under a lock the main thread takes only to
//! read them. The microphone is open only while a take is on. A Bluetooth
//! headset's telephone-quality microphone is passed over for the Mac's own
//! when the system's default input is one. Nothing heard is stored.
//!
//! Ported from nanowhisper's `audio_mac.zig` and `system_mac.zig`
//! (MIT, Copyright (c) 2026 justrach).
const std = @import("std");
const nanoui = @import("nanoui");
const objc = nanoui.objc;
const local = @import("dictation_local.zig");

const frames_per_buffer = 1024;
const buffer_count = 3;

const StreamDescription = extern struct {
    sample_rate: f64,
    format_id: u32,
    format_flags: u32,
    bytes_per_packet: u32,
    frames_per_packet: u32,
    bytes_per_frame: u32,
    channels_per_frame: u32,
    bits_per_channel: u32,
    reserved: u32 = 0,
};

const QueueBuffer = extern struct {
    capacity: u32,
    data: [*]u8,
    byte_size: u32,
    user_data: ?*anyopaque,
    packet_capacity: u32,
    packets: ?*anyopaque,
    packet_count: u32,
};

const Queue = *opaque {};
const InputCallback = *const fn (user: ?*anyopaque, queue: Queue, buffer: *QueueBuffer, start: ?*const anyopaque, packets: u32, descs: ?*const anyopaque) callconv(.c) void;

extern "c" fn AudioQueueNewInput(format: *const StreamDescription, callback: InputCallback, user: ?*anyopaque, run_loop: ?*anyopaque, mode: ?*anyopaque, flags: u32, out: *?Queue) i32;
extern "c" fn AudioQueueAllocateBuffer(queue: Queue, bytes: u32, out: *?*QueueBuffer) i32;
extern "c" fn AudioQueueEnqueueBuffer(queue: Queue, buffer: *QueueBuffer, packets: u32, descs: ?*const anyopaque) i32;
extern "c" fn AudioQueueStart(queue: Queue, start: ?*const anyopaque) i32;
extern "c" fn AudioQueueStop(queue: Queue, immediate: bool) i32;
extern "c" fn AudioQueueDispose(queue: Queue, immediate: bool) i32;
extern "c" fn AudioQueueSetProperty(queue: Queue, id: u32, data: *const anyopaque, size: u32) i32;

const Address = extern struct { selector: u32, scope: u32, element: u32 = 0 };
extern "c" fn AudioObjectGetPropertyDataSize(object: u32, address: *const Address, qualifier_size: u32, qualifier: ?*const anyopaque, size: *u32) i32;
extern "c" fn AudioObjectGetPropertyData(object: u32, address: *const Address, qualifier_size: u32, qualifier: ?*const anyopaque, size: *u32, data: *anyopaque) i32;
extern "c" fn CFRelease(ref: *anyopaque) void;

const system_object: u32 = 1;
const scope_global = fourcc("glob");
const scope_input = fourcc("inpt");

// A lock a thread without an `Io` can take (the queue's own thread).
extern "c" fn os_unfair_lock_lock(lock: *u32) void;
extern "c" fn os_unfair_lock_unlock(lock: *u32) void;

pub const Recorder = struct {
    gpa: std.mem.Allocator = std.heap.c_allocator,
    queue: ?Queue = null,
    lock: u32 = 0,
    samples: std.ArrayList(f32) = .empty,
    level_now: f32 = 0,
    /// The queue is open; buffers that arrive after it closes are dropped.
    running: std.atomic.Value(bool) = .init(false),

    pub fn capture(r: *Recorder) local.Capture {
        return .{ .ctx = r, .start = start, .stop = stop, .heard = heard, .level = level };
    }

    fn start(ctx: *anyopaque) anyerror!void {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        os_unfair_lock_lock(&r.lock);
        r.samples.clearRetainingCapacity();
        r.level_now = 0;
        os_unfair_lock_unlock(&r.lock);
        try r.open();
    }

    fn stop(ctx: *anyopaque, gpa: std.mem.Allocator) []f32 {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        r.close();
        os_unfair_lock_lock(&r.lock);
        defer os_unfair_lock_unlock(&r.lock);
        defer r.samples.clearRetainingCapacity();
        return gpa.dupe(f32, r.samples.items) catch &.{};
    }

    fn heard(ctx: *anyopaque) usize {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        os_unfair_lock_lock(&r.lock);
        defer os_unfair_lock_unlock(&r.lock);
        return r.samples.items.len;
    }

    fn level(ctx: *anyopaque) f32 {
        const r: *Recorder = @ptrCast(@alignCast(ctx));
        os_unfair_lock_lock(&r.lock);
        defer os_unfair_lock_unlock(&r.lock);
        return r.level_now;
    }

    pub fn deinit(r: *Recorder) void {
        r.close();
        r.samples.deinit(r.gpa);
    }

    fn open(r: *Recorder) !void {
        if (r.queue != null) return;
        const format: StreamDescription = .{
            .sample_rate = local.sample_rate,
            .format_id = fourcc("lpcm"),
            .format_flags = 1 | 8, // float, packed
            .bytes_per_packet = 4,
            .frames_per_packet = 1,
            .bytes_per_frame = 4,
            .channels_per_frame = 1,
            .bits_per_channel = 32,
        };
        var queue: ?Queue = null;
        if (AudioQueueNewInput(&format, &onBuffer, r, null, null, 0, &queue) != 0) return error.NoMicrophone;
        const q = queue orelse return error.NoMicrophone;
        errdefer _ = AudioQueueDispose(q, true);
        if (builtInInsteadOfBluetooth()) |uid| {
            defer CFRelease(uid);
            // kAudioQueueProperty_CurrentDevice: the device's UID, a CFString.
            _ = AudioQueueSetProperty(q, fourcc("aqcd"), @ptrCast(&uid), @sizeOf(*anyopaque));
        }
        for (0..buffer_count) |_| {
            var buf: ?*QueueBuffer = null;
            if (AudioQueueAllocateBuffer(q, frames_per_buffer * 4, &buf) != 0) return error.NoMicrophone;
            if (AudioQueueEnqueueBuffer(q, buf.?, 0, null) != 0) return error.NoMicrophone;
        }
        r.running.store(true, .release);
        if (AudioQueueStart(q, null) != 0) {
            r.running.store(false, .release);
            return error.NoMicrophone;
        }
        r.queue = q;
    }

    fn close(r: *Recorder) void {
        const q = r.queue orelse return;
        r.queue = null;
        // Synchronous: no buffer arrives once this returns.
        _ = AudioQueueStop(q, true);
        r.running.store(false, .release);
        _ = AudioQueueDispose(q, true);
    }

    fn onBuffer(user: ?*anyopaque, queue: Queue, buffer: *QueueBuffer, _: ?*const anyopaque, _: u32, _: ?*const anyopaque) callconv(.c) void {
        const r: *Recorder = @ptrCast(@alignCast(user.?));
        if (!r.running.load(.acquire)) return;
        const n = buffer.byte_size / 4;
        const got: [*]align(1) const f32 = @ptrCast(buffer.data);
        r.keep(got[0..n]);
        _ = AudioQueueEnqueueBuffer(queue, buffer, 0, null);
    }

    /// Into the take, up to its two minutes; the meter follows.
    fn keep(r: *Recorder, got: []align(1) const f32) void {
        os_unfair_lock_lock(&r.lock);
        defer os_unfair_lock_unlock(&r.lock);
        r.level_now = loudness(got);
        const room = local.max_take_samples -| r.samples.items.len;
        const n = @min(room, got.len);
        r.samples.ensureUnusedCapacity(r.gpa, n) catch return;
        for (got[0..n]) |s| r.samples.appendAssumeCapacity(s);
    }
};

/// The built-in microphone's UID (a CFString the caller releases) when the
/// system's default input is a Bluetooth device and the Mac has a
/// microphone of its own; null otherwise, and the default is used.
fn builtInInsteadOfBluetooth() ?*anyopaque {
    var default: u32 = 0;
    var size: u32 = @sizeOf(u32);
    if (AudioObjectGetPropertyData(system_object, &.{ .selector = fourcc("dIn "), .scope = scope_global }, 0, null, &size, &default) != 0) return null;
    const transport = transportOf(default) orelse return null;
    if (transport != fourcc("blue") and transport != fourcc("blea")) return null;
    var bytes: u32 = 0;
    const devices_at: Address = .{ .selector = fourcc("dev#"), .scope = scope_global };
    if (AudioObjectGetPropertyDataSize(system_object, &devices_at, 0, null, &bytes) != 0) return null;
    var ids: [64]u32 = undefined;
    bytes = @min(bytes, @sizeOf(@TypeOf(ids)));
    if (AudioObjectGetPropertyData(system_object, &devices_at, 0, null, &bytes, &ids) != 0) return null;
    for (ids[0 .. bytes / 4]) |id| {
        if (transportOf(id) != fourcc("bltn")) continue;
        var streams: u32 = 0;
        if (AudioObjectGetPropertyDataSize(id, &.{ .selector = fourcc("stm#"), .scope = scope_input }, 0, null, &streams) != 0 or streams == 0) continue;
        var uid: ?*anyopaque = null;
        var uid_size: u32 = @sizeOf(?*anyopaque);
        if (AudioObjectGetPropertyData(id, &.{ .selector = fourcc("uid "), .scope = scope_global }, 0, null, &uid_size, @ptrCast(&uid)) != 0) continue;
        if (uid) |u| return u;
    }
    return null;
}

fn transportOf(device: u32) ?u32 {
    var transport: u32 = 0;
    var size: u32 = @sizeOf(u32);
    if (AudioObjectGetPropertyData(device, &.{ .selector = fourcc("tran"), .scope = scope_global }, 0, null, &size, &transport) != 0) return null;
    return transport;
}

fn fourcc(comptime s: *const [4]u8) u32 {
    return std.mem.readInt(u32, s, .big);
}

/// A buffer's loudness for the mic's wash: its RMS on a scale where quiet
/// speech already shows and a raised voice fills it (-50 dB to -10 dB).
pub fn loudness(got: []align(1) const f32) f32 {
    if (got.len == 0) return 0;
    var sum: f64 = 0;
    for (got) |s| sum += @as(f64, s) * s;
    const rms = @sqrt(sum / @as(f64, @floatFromInt(got.len)));
    if (rms <= 0) return 0;
    const db = 20 * @log10(rms);
    return @floatCast(std.math.clamp((db + 50) / 40, 0, 1));
}

// The microphone permission.

var no_ctx: u8 = 0;
pub const mic: local.Mic = .{ .ctx = &no_ctx, .status = status, .ask = ask };

fn status(_: *anyopaque) local.Permission {
    const pool = objc.Pool.push();
    defer pool.pop();
    // AVAuthorizationStatus: not determined, restricted, denied, authorized.
    const s = objc.msg(objc.NSInteger, objc.class("AVCaptureDevice"), "authorizationStatusForMediaType:", .{objc.nsString("soun")});
    return switch (s) {
        0 => .unknown,
        3 => .granted,
        else => .denied,
    };
}

var answer: ?local.Answer = null;
var granted: std.atomic.Value(bool) = .init(false);

/// Shows the system's question (once ever: after a no, only System
/// Settings changes it); `answered` runs on the main thread.
fn ask(_: *anyopaque, answered: local.Answer) void {
    const pool = objc.Pool.push();
    defer pool.pop();
    answer = answered;
    const Reply = struct {
        var unused: u8 = 0;
        fn got(_: *u8, yes: objc.BOOL) void {
            granted.store(yes == objc.YES, .release);
            // On a queue of AVFoundation's: back to the main thread.
            objc.dispatchMain(null, onMain);
        }
        fn onMain(_: ?*anyopaque) callconv(.c) void {
            if (answer) |a| a.func(a.ctx, granted.load(.acquire));
            answer = null;
        }
    };
    var block = objc.Block(u8, &.{objc.BOOL}).init(&Reply.unused, Reply.got);
    objc.msg(void, objc.class("AVCaptureDevice"), "requestAccessForMediaType:completionHandler:", .{ objc.nsString("soun"), @as(*anyopaque, @ptrCast(&block)) });
}

pub const microphone_settings = "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone";

test "on-device dictation: silence reads empty on the mic's wash, a full-scale tone full" {
    const quiet: [64]f32 = @splat(0);
    try std.testing.expectEqual(@as(f32, 0), loudness(&quiet));
    var loud: [64]f32 = undefined;
    for (&loud, 0..) |*s, i| s.* = if (i % 2 == 0) 0.9 else -0.9;
    try std.testing.expectEqual(@as(f32, 1), loudness(&loud));
}

test "on-device dictation: the recorder keeps two minutes at most" {
    var r: Recorder = .{ .gpa = std.testing.allocator };
    defer r.samples.deinit(r.gpa);
    var chunk: [16000]f32 = undefined;
    @memset(&chunk, 0.1);
    for (0..125) |_| r.keep(&chunk);
    try std.testing.expectEqual(@as(usize, local.max_take_samples), r.samples.items.len);
}
