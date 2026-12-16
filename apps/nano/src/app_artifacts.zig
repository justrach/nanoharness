//! Per-artifact state for CodeGraff hosted artifacts (`artifact.codegraff.com`):
//! mints short-lived frame URLs for the Artifacts pane and toggles
//! public/private visibility. Which artifact the pane shows, and when, is
//! `app_artifact_viewer.zig`'s; this module only answers what the engine knows.
const std = @import("std");
const json = std.json;
const App = @import("app.zig").App;
const rpc = @import("rpc.zig");
const art = @import("artifact_url.zig");
const Allocator = std.mem.Allocator;

pub const Entry = struct {
    frame_url: ?[]u8 = null,
    frame_expires_at: ?i64 = null,
    visibility: ?[]u8 = null,
    loading: bool = false,
    toggling: bool = false,
    err: ?[]u8 = null,

    pub fn deinit(e: *Entry, gpa: Allocator) void {
        inline for (.{ "frame_url", "visibility", "err" }) |f| {
            if (@field(e, f)) |s| gpa.free(s);
        }
        e.* = .{};
    }
};

const PendingKind = enum { frame, visibility };

const PendingCall = struct {
    artifact_id: []u8,
    kind: PendingKind,
};

pub const State = struct {
    entries: std.StringHashMapUnmanaged(Entry) = .{},
    pending: std.AutoHashMapUnmanaged(u64, PendingCall) = .{},

    pub fn deinit(s: *State, gpa: Allocator) void {
        var it = s.entries.iterator();
        while (it.next()) |kv| {
            gpa.free(kv.key_ptr.*);
            kv.value_ptr.deinit(gpa);
        }
        s.entries.deinit(gpa);

        var pit = s.pending.valueIterator();
        while (pit.next()) |p| gpa.free(p.artifact_id);
        s.pending.deinit(gpa);
        s.* = .{};
    }

    pub fn entry(s: *const State, artifact_id: []const u8) ?*const Entry {
        return s.entries.getPtr(artifact_id);
    }
};

fn ensureEntry(a: *App, artifact_id: []const u8) ?*Entry {
    const s = &a.hosted_artifacts;
    if (s.entries.getPtr(artifact_id)) |e| return e;
    const key = a.gpa.dupe(u8, artifact_id) catch return null;
    s.entries.put(a.gpa, key, .{}) catch {
        a.gpa.free(key);
        return null;
    };
    return s.entries.getPtr(artifact_id);
}

fn replaceOpt(gpa: Allocator, slot: *?[]u8, val: ?[]const u8) void {
    if (slot.*) |old| gpa.free(old);
    slot.* = if (val) |v| gpa.dupe(u8, v) catch null else null;
}

pub fn effectiveVisibility(a: *const App, artifact_id: []const u8, doc_visibility: []const u8) []const u8 {
    if (a.hosted_artifacts.entries.getPtr(artifact_id)) |e| {
        if (e.visibility) |v| return v;
    }
    return doc_visibility;
}

pub fn hasFreshFrameUrl(e: *const Entry, now_s: i64) bool {
    const furl = e.frame_url orelse return false;
    if (!art.isSandboxFrameUrl(furl)) return false;
    if (e.frame_expires_at) |exp| return exp > now_s + 60;
    return true;
}

/// The engine's current error for `artifact_id` ("Engine not connected"), if any.
pub fn errorFor(a: *const App, artifact_id: []const u8) ?[]const u8 {
    const e = a.hosted_artifacts.entries.getPtr(artifact_id) orelse return null;
    return e.err;
}

/// Whether a frame URL for `artifact_id` is being asked of the engine now.
pub fn isLoading(a: *const App, artifact_id: []const u8) bool {
    const e = a.hosted_artifacts.entries.getPtr(artifact_id) orelse return false;
    return e.loading;
}

/// A frame URL the pane can load now: the cached one while it has time left;
/// otherwise null, and the engine is asked for one (its reply reaches the
/// pane through `frameReady`). `explicit` is a person's own open, which
/// says in a notice when the engine is not there.
pub fn ensureFrame(a: *App, artifact_id: []const u8, explicit: bool) ?[]const u8 {
    if (!art.isValidId(artifact_id)) return null;
    const e = ensureEntry(a, artifact_id) orelse return null;
    const now_s: i64 = @divTrunc(a.nowMs(), 1000);
    if (hasFreshFrameUrl(e, now_s)) return e.frame_url.?;
    mint(a, artifact_id, e, explicit);
    return null;
}

/// The artifact changed: forget its frame URL and ask for another.
pub fn refreshFrame(a: *App, artifact_id: []const u8) void {
    if (!art.isValidId(artifact_id)) return;
    const e = ensureEntry(a, artifact_id) orelse return;
    replaceOpt(a.gpa, &e.frame_url, null);
    e.frame_expires_at = null;
    mint(a, artifact_id, e, false);
}

fn mint(a: *App, artifact_id: []const u8, e: *Entry, explicit: bool) void {
    if (!a.engine.up()) {
        replaceOpt(a.gpa, &e.err, "Engine not connected");
        if (explicit) a.setNotice("Sign in or start CodeGraff engine to preview this artifact.");
        a.redraw();
        return;
    }
    replaceOpt(a.gpa, &e.err, null);
    // One ask in flight serves every request: its reply loads the page.
    if (e.loading) return;
    e.loading = true;
    callArtifactRpc(a, artifact_id, .frame, "CodegraffArtifactFrameUrl", .{ .artifactId = artifact_id });
    a.redraw();
}

/// The engine minted `frame_url` for `artifact_id` (the reply to
/// `CodegraffArtifactFrameUrl`, and what tests deliver without an engine):
/// it is kept, and any pane showing the artifact loads it.
pub fn frameReady(a: *App, artifact_id: []const u8, frame_url: []const u8, expires_at: ?i64) void {
    if (!art.isValidId(artifact_id) or !art.isSandboxFrameUrl(frame_url)) return;
    const e = ensureEntry(a, artifact_id) orelse return;
    replaceOpt(a.gpa, &e.frame_url, frame_url);
    e.frame_expires_at = expires_at;
    replaceOpt(a.gpa, &e.err, null);
    @import("app_artifact_viewer.zig").frameMinted(a, artifact_id);
    a.redraw();
}

pub fn toggleVisibility(a: *App, artifact_id: []const u8, current_visibility: []const u8) void {
    if (!art.isValidId(artifact_id)) return;
    const e = ensureEntry(a, artifact_id) orelse return;
    if (e.toggling) return;
    if (!a.engine.up()) {
        replaceOpt(a.gpa, &e.err, "Engine not connected");
        a.redraw();
        return;
    }
    const vis = effectiveVisibility(a, artifact_id, current_visibility);
    const next_vis: []const u8 = if (std.mem.eql(u8, vis, "public")) "private" else "public";
    replaceOpt(a.gpa, &e.err, null);
    replaceOpt(a.gpa, &e.frame_url, null);
    e.frame_expires_at = null;
    e.toggling = true;
    callArtifactRpc(a, artifact_id, .visibility, "CodegraffArtifactSetVisibility", .{
        .artifactId = artifact_id,
        .visibility = next_vis,
    });
    a.redraw();
}

fn callArtifactRpc(a: *App, artifact_id: []const u8, kind: PendingKind, method: []const u8, params: anytype) void {
    const req_id = a.engine.call(method, params, .of(App, a, onRpcReply)) orelse {
        if (a.hosted_artifacts.entries.getPtr(artifact_id)) |e| {
            e.loading = false;
            e.toggling = false;
            replaceOpt(a.gpa, &e.err, "Engine not connected");
        }
        return;
    };
    const dup_id = a.gpa.dupe(u8, artifact_id) catch return;
    a.hosted_artifacts.pending.put(a.gpa, req_id, .{ .artifact_id = dup_id, .kind = kind }) catch {
        a.gpa.free(dup_id);
    };
}

fn onRpcReply(a: *App, id: u64, r: rpc.Reply) void {
    const kv = a.hosted_artifacts.pending.fetchRemove(id) orelse return;
    const pending = kv.value;
    defer a.gpa.free(pending.artifact_id);
    const e = a.hosted_artifacts.entries.getPtr(pending.artifact_id) orelse return;
    switch (pending.kind) {
        .frame => e.loading = false,
        .visibility => e.toggling = false,
    }
    switch (r) {
        .err => |msg| {
            const why = if (std.mem.eql(u8, msg, "not connected")) "Engine not connected" else msg;
            replaceOpt(a.gpa, &e.err, why);
            a.setNotice(why);
        },
        .ok => |v| {
            if (v != .object) {
                replaceOpt(a.gpa, &e.err, "Unexpected artifact response");
            } else {
                const o = v.object;
                if (o.get("visibility")) |vis| if (vis == .string and art.isValidVisibility(vis.string)) {
                    replaceOpt(a.gpa, &e.visibility, vis.string);
                };
                if (o.get("frameExpiresAt")) |exp| {
                    e.frame_expires_at = if (exp == .integer) exp.integer else null;
                } else if (pending.kind == .frame) {
                    e.frame_expires_at = null;
                }
                if (o.get("frameUrl")) |fu| if (fu == .string and art.isSandboxFrameUrl(fu.string)) {
                    replaceOpt(a.gpa, &e.frame_url, fu.string);
                };
                replaceOpt(a.gpa, &e.err, null);
                if (pending.kind == .frame) {
                    // The page can load now; with no address in the reply it cannot.
                    if (e.frame_url == null) replaceOpt(a.gpa, &e.err, "The engine sent no address for this artifact");
                    @import("app_artifact_viewer.zig").frameMinted(a, pending.artifact_id);
                }
            }
        },
        else => {},
    }
    a.redraw();
}

const testing = std.testing;

test "a minted frame URL is kept, and a stale one is not fresh" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    const art_id = "art-0123456789abcdef01234567";
    // Nothing minted yet: no entry, nothing loading, no error.
    try testing.expect(a.hosted_artifacts.entry(art_id) == null);
    frameReady(&a, art_id, "https://artifact.codegraff.com/art-0123456789abcdef01234567?t=1000.sig", 1000);
    const e = a.hosted_artifacts.entry(art_id).?;
    try testing.expect(!e.loading);
    try testing.expect(e.err == null);
    try testing.expect(hasFreshFrameUrl(e, 900));
    try testing.expect(!hasFreshFrameUrl(e, 950));
    // An address that is not the artifact sandbox's is refused.
    frameReady(&a, art_id, "https://evil.example/art-0123456789abcdef01234567", null);
    try testing.expectEqualStrings("https://artifact.codegraff.com/art-0123456789abcdef01234567?t=1000.sig", a.hosted_artifacts.entry(art_id).?.frame_url.?);
}

test "historical reset marks artifacts seen without opening; fresh frame url check respects expiry" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    a.selected = try a.gpa.dupe(u8, "chat-art");
    const art_id = "art-0123456789abcdef01234567";
    const frame = try json.parseFromSlice(json.Value,
        testing.allocator,
        \\{"reset":[{"id":"m1","role":"assistant","parts":[{"id":"show-artifact:art-0123456789abcdef01234567","kind":"artifact","artifactId":"art-0123456789abcdef01234567","title":"Architecture","format":"html","visibility":"private","url":"https://codegraff.com/a/art-0123456789abcdef01234567"}]}]}
    , .{});
    defer frame.deinit();
    try a.transcript.apply(frame.value);
    const viewer = @import("app_artifact_viewer.zig");
    viewer.onTranscriptFrame(&a, true);
    // Seen: the pane knows the artifact, and nothing opened or asked the engine.
    try testing.expect(viewer.chatState(&a, "chat-art").?.sigs.contains(art_id));
    try testing.expectEqual(@as(usize, 0), a.panels.tabs.items.len);
    try testing.expect(a.hosted_artifacts.entry(art_id) == null);

    var sample: Entry = .{
        .frame_url = try testing.allocator.dupe(u8, "https://artifact.codegraff.com/art-0123456789abcdef01234567?t=1000.sig"),
        .frame_expires_at = 1000,
    };
    defer sample.deinit(testing.allocator);
    try testing.expect(hasFreshFrameUrl(&sample, 900));
    try testing.expect(!hasFreshFrameUrl(&sample, 950));
}
