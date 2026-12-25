//! The session footer's Graff worktree actions (pickers.rs
//! `run_graff_worktree_action`): one at a time, the chat it runs for
//! marked busy, then Graff's verdict kept under the chat's id.
const std = @import("std");
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const graff_worktree = @import("graff_worktree.zig");
const App = @import("app.zig").App;

/// `GraffWorktreeOutcome`.
pub const Outcome = enum { done, kept, failed };

/// `GraffWorktreeStatus`: Graff's last word on a chat's tree.
pub const Status = struct {
    chat_id: []u8,
    outcome: Outcome,
    /// Graff said the tree holds work found nowhere else: "Discard anyway".
    can_discard: bool,
    message: []u8,
};

pub const State = struct {
    /// The chat an action runs for, and its tree's path (owned).
    busy: ?[]u8 = null,
    busy_tree: []u8 = &.{},
    /// The action it runs is Merge back.
    merging: bool = false,
    status: ?Status = null,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        s.clearBusy(gpa);
        s.clearStatus(gpa);
    }

    fn clearBusy(s: *State, gpa: std.mem.Allocator) void {
        if (s.busy) |b| gpa.free(b);
        gpa.free(s.busy_tree);
        s.busy = null;
        s.busy_tree = &.{};
    }

    fn clearStatus(s: *State, gpa: std.mem.Allocator) void {
        if (s.status) |st| {
            gpa.free(st.chat_id);
            gpa.free(st.message);
        }
        s.status = null;
    }

    /// The chat's agent works again: that its copy was merged says nothing
    /// about what it changes now.
    pub fn turnRuns(s: *State, gpa: std.mem.Allocator, chat_id: []const u8) void {
        if (s.statusFor(chat_id)) |st| if (st.outcome == .done) s.clearStatus(gpa);
    }

    /// The verdict shown for `chat_id`, if it's that chat's.
    pub fn statusFor(s: *const State, chat_id: []const u8) ?Status {
        const st = s.status orelse return null;
        return if (std.mem.eql(u8, st.chat_id, chat_id)) st else null;
    }
};

/// Asks the engine to `action` the chat's tree, on the chat's computer.
pub fn run(a: *App, chat_id: []const u8, action: []const u8) void {
    const s = &a.graff_worktree;
    if (s.busy != null) return;
    const chat = a.findChat(chat_id) orelse return;
    const local = a.device_id orelse "";
    const host: ?[]const u8 = if (chat.device_id) |d| (if (std.mem.eql(u8, d, local)) null else d) else null;
    s.clearStatus(a.gpa);
    s.busy = a.gpa.dupe(u8, chat_id) catch return;
    s.busy_tree = a.gpa.dupe(u8, chat.cwd orelse "") catch &.{};
    s.merging = std.mem.eql(u8, action, "merge");
    // The answer takes this notice's place, so nothing moves when it comes.
    if (isOpen(a, chat_id)) a.setCalmNotice(if (std.mem.eql(u8, action, "merge")) "Merging back…" else if (std.mem.eql(u8, action, "archive")) "Archiving this copy…" else "Removing this copy…");
    a.request(requests.graffWorktreeAction(chat_id, action, host), .of(App, a, onReply));
    a.redraw();
}

fn onReply(a: *App, _: u64, reply: rpc.Reply) void {
    const s = &a.graff_worktree;
    const chat_id = s.busy orelse return;
    var outcome: Outcome = .failed;
    var message: []const u8 = "";
    switch (reply) {
        .ok => |v| if (v == .object) {
            const o = v.object;
            if (o.get("outcome")) |x| if (x == .string) {
                if (std.mem.eql(u8, x.string, "done")) outcome = .done else if (std.mem.eql(u8, x.string, "kept")) outcome = .kept;
            };
            if (o.get("message")) |x| if (x == .string) {
                message = x.string;
            };
        },
        .err => |e| message = e,
        else => return,
    }
    apply(a, chat_id, outcome, message);
}

/// Records Graff's verdict for the busy chat's tree, ends the wait and says
/// it over the message box, where every mode and width shows it.
pub fn apply(a: *App, chat_id: []const u8, outcome: Outcome, message: []const u8) void {
    const s = &a.graff_worktree;
    var buf: [200]u8 = undefined;
    const line = graff_worktree.answer(&buf, message, s.busy_tree);
    say(a, chat_id, outcome, line);
    const id = a.gpa.dupe(u8, chat_id) catch return;
    const text = a.gpa.dupe(u8, line) catch {
        a.gpa.free(id);
        return;
    };
    s.clearBusy(a.gpa);
    s.clearStatus(a.gpa);
    s.status = .{
        .chat_id = id,
        .outcome = outcome,
        .can_discard = outcome != .done and (std.mem.indexOf(u8, message, "--discard") != null or std.mem.indexOf(u8, message, "ONLY on this branch") != null),
        .message = text,
    };
    a.redraw();
}

fn isOpen(a: *const App, chat_id: []const u8) bool {
    return if (a.selected) |id| std.mem.eql(u8, id, chat_id) else false;
}

/// The answer as a notice: calm once it's done, the ordinary one when
/// there's something to do. An answer for a chat that isn't open names it.
fn say(a: *App, chat_id: []const u8, outcome: Outcome, line: []const u8) void {
    const title: ?[]const u8 = if (isOpen(a, chat_id)) null else if (a.findChat(chat_id)) |ch| ch.title else null;
    var buf: [200]u8 = undefined;
    // Without room for both, the answer matters more than the name.
    const text = if (title) |t| std.fmt.bufPrint(&buf, "{s}: {s}", .{ graff_worktree.clip(t, 40), line }) catch line else line;
    if (outcome == .done) a.setCalmNotice(text) else a.setNotice(text);
}
