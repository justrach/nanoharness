//! Question state belongs to a (chat, request), including while its RPC is
//! outstanding. Entries have stable addresses so a late reply cannot mutate
//! the wizard of whatever chat happens to be selected by then.
const std = @import("std");
const App = @import("app.zig").App;
const Wizard = @import("wizard.zig").Wizard;
const outcome = @import("question_outcome.zig");

pub const Entry = struct {
    app: *App,
    chat: []u8,
    request: []u8,
    wizard: ?Wizard = null,
    /// `in_flight`: `QueueCommand` sent, no reply. `answered`: the engine
    /// queued it; what the host did with it is `outcome` (#241).
    phase: enum { draft, in_flight, answered } = .draft,
    kind: outcome.Kind = .answer,
    call: ?u64 = null,
    /// When the command was sent, then when it was acknowledged.
    since: f64 = 0,
    /// The host's id for the command, from the `QueueCommand` reply.
    command: ?[]u8 = null,
    /// This chat's last queue frame carried outcomes (null: none seen yet).
    reports: ?bool = null,
    outcome: ?outcome.Status = null,
    /// The host's reason, for a rejection.
    resolution: ?[]u8 = null,
    said: ?outcome.Notice = null,
    attachment_paths: std.ArrayList([]u8) = .empty,
    /// Answered from an approval's card, which also shows `note`: why the
    /// last answer didn't get through. Another question's is said when its
    /// chat is in front again.
    approval: bool = false,
    note: ?[]u8 = null,

    pub fn setNote(e: *Entry, words: ?[]const u8) void {
        if (e.note) |old| e.app.gpa.free(old);
        e.note = if (words) |text| e.app.gpa.dupe(u8, text) catch null else null;
    }

    pub fn clearAttachments(e: *Entry) void {
        for (e.attachment_paths.items) |path| e.app.gpa.free(path);
        e.attachment_paths.deinit(e.app.gpa);
        e.attachment_paths = .empty;
    }

    /// Forget the previous command before sending another, or once the
    /// answer is back in the composer.
    pub fn clearCommand(e: *Entry) void {
        if (e.command) |id| e.app.gpa.free(id);
        if (e.resolution) |r| e.app.gpa.free(r);
        e.command = null;
        e.resolution = null;
        e.outcome = null;
        e.said = null;
    }

    /// Take what `frame` (this chat's latest queue frame) says about this
    /// entry's command.
    pub fn observe(e: *Entry, frame: std.json.Value) void {
        e.reports = outcome.reports(frame);
        const id = e.command orelse return;
        const r = outcome.find(frame, id) orelse return;
        e.outcome = r.status;
        if (e.resolution) |old| e.app.gpa.free(old);
        e.resolution = if (r.resolution) |text| e.app.gpa.dupe(u8, text) catch null else null;
    }

    pub fn retireWizard(e: *Entry) void {
        if (e.wizard) |*w| w.retire(e.app);
        e.wizard = null;
    }
};

const Frame = struct {
    chat: []u8,
    value: std.json.Parsed(std.json.Value),

    fn deinit(f: Frame, gpa: std.mem.Allocator) void {
        gpa.free(f.chat);
        f.value.deinit();
    }
};

pub const State = struct {
    entries: std.ArrayList(*Entry) = .empty,
    /// Each chat's latest queue frame, kept because it can arrive before the
    /// reply that names the command it reports on. As many as can be on
    /// screen; the oldest goes first.
    frames: std.ArrayList(Frame) = .empty,

    /// A new `WatchQueue` frame for `chat`: keep it and hand it to that
    /// chat's entries. Another chat's entries never see it.
    pub fn observe(s: *State, a: *App, chat: []const u8, value: std.json.Value) void {
        s.forgetFrame(a.gpa, chat);
        s.keepFrame(a.gpa, chat, value) catch {};
        for (s.entries.items) |e| if (std.mem.eql(u8, e.chat, chat)) e.observe(value);
    }

    fn keepFrame(s: *State, gpa: std.mem.Allocator, chat: []const u8, value: std.json.Value) !void {
        if (s.frames.items.len >= @import("tabs.zig").max_panes) s.frames.orderedRemove(0).deinit(gpa);
        const text = try std.json.Stringify.valueAlloc(gpa, value, .{});
        defer gpa.free(text);
        const own = try std.json.parseFromSlice(std.json.Value, gpa, text, .{});
        errdefer own.deinit();
        const id = try gpa.dupe(u8, chat);
        errdefer gpa.free(id);
        try s.frames.append(gpa, .{ .chat = id, .value = own });
    }

    /// The frame kept for `chat`.
    pub fn frameFor(s: *const State, chat: []const u8) ?std.json.Value {
        for (s.frames.items) |f| if (std.mem.eql(u8, f.chat, chat)) return f.value.value;
        return null;
    }

    pub fn forgetFrame(s: *State, gpa: std.mem.Allocator, chat: []const u8) void {
        for (s.frames.items, 0..) |f, i| if (std.mem.eql(u8, f.chat, chat)) return s.frames.orderedRemove(i).deinit(gpa);
    }

    pub fn find(s: *const State, chat: []const u8, request: []const u8) ?*Entry {
        for (s.entries.items) |e| {
            if (std.mem.eql(u8, e.chat, chat) and std.mem.eql(u8, e.request, request)) return e;
        }
        return null;
    }

    pub fn ensure(s: *State, a: *App, chat: []const u8, request: []const u8) !*Entry {
        if (s.find(chat, request)) |e| return e;
        const e = try a.gpa.create(Entry);
        errdefer a.gpa.destroy(e);
        const owned_chat = try a.gpa.dupe(u8, chat);
        errdefer a.gpa.free(owned_chat);
        const owned_request = try a.gpa.dupe(u8, request);
        errdefer a.gpa.free(owned_request);
        e.* = .{ .app = a, .chat = owned_chat, .request = owned_request };
        try s.entries.append(a.gpa, e);
        return e;
    }

    /// Resolution or a newer request retires the old draft and cancels its
    /// callback before freeing its stable context. Missing replay data alone
    /// is not authoritative evidence of resolution.
    pub fn reconcile(s: *State, a: *App) void {
        const chat = a.selected orelse return;
        const latest = @import("app_question.zig").latestInput(a);
        var i: usize = 0;
        while (i < s.entries.items.len) {
            const e = s.entries.items[i];
            const obsolete = if (std.mem.eql(u8, chat, e.chat) and latest != null)
                latest.?.resolved or !std.mem.eql(u8, latest.?.request_id, e.request)
            else
                false;
            if (!obsolete) {
                i += 1;
                continue;
            }
            if (e.call) |id| a.engine.cancel(id);
            e.retireWizard();
            e.clearAttachments();
            e.clearCommand();
            e.setNote(null);
            a.gpa.free(e.chat);
            a.gpa.free(e.request);
            a.gpa.destroy(e);
            _ = s.entries.orderedRemove(i);
        }
    }

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        for (s.entries.items) |e| {
            if (e.wizard) |*w| w.deinit();
            e.clearAttachments();
            e.clearCommand();
            e.setNote(null);
            gpa.free(e.chat);
            gpa.free(e.request);
            gpa.destroy(e);
        }
        s.entries.deinit(gpa);
        for (s.frames.items) |f| f.deinit(gpa);
        s.frames.deinit(gpa);
        s.* = .{};
    }
};
