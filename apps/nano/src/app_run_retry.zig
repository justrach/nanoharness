//! Retry under a typed run error's card (`run_errors.RunErrorClass`): a new
//! turn in the same chat, with the chat's own agent and model, that sends the
//! class's `retryPrompt`. The failed prompt isn't replayed (nor its tools),
//! and the composer isn't read or cleared. Each card sends at most once; a
//! send the engine refuses offers it again. The phone does the same
//! (`TranscriptView.retry`).
const std = @import("std");
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const workspace = @import("workspace.zig");
const run_errors = @import("run_errors.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

/// A send whose reply may come before `engine.call` returns.
const in_call: u64 = std.math.maxInt(u64);

const Sent = struct { call: u64, key: []u8 };

/// The cards whose Retry was sent, by `<chat>\x00<row>`.
pub const State = struct {
    gpa: Allocator,
    sent: std.ArrayList(Sent) = .empty,

    pub fn init(gpa: Allocator) State {
        return .{ .gpa = gpa };
    }

    pub fn deinit(s: *State) void {
        for (s.sent.items) |x| s.gpa.free(x.key);
        s.sent.deinit(s.gpa);
    }

    fn find(s: *const State, chat_id: []const u8, row_id: []const u8) ?usize {
        for (s.sent.items, 0..) |x, i| {
            const sep = std.mem.indexOfScalar(u8, x.key, 0) orelse continue;
            if (std.mem.eql(u8, x.key[0..sep], chat_id) and std.mem.eql(u8, x.key[sep + 1 ..], row_id)) return i;
        }
        return null;
    }
};

/// Whether the card under `row_id` offers Retry: the chat is known with its
/// own agent and model, no turn is running, nothing was said after the
/// error, and this card hasn't sent one already.
pub fn offered(a: *App, chat_id: ?[]const u8, row_id: []const u8, later_activity: bool) bool {
    const id = chat_id orelse return false;
    if (later_activity) return false;
    const chat = a.findChat(id) orelse return false;
    if (chat.harness == null or chat.model == null) return false;
    const m = workspace.markOf(chat, workspace.sessionOf(a.sessions.items, chat.id), a.nowMs());
    if (m == .working or m == .awaiting_input) return false;
    return a.run_retry.find(id, row_id) == null;
}

/// Sends the retry turn for the card under `row_id`.
pub fn retry(a: *App, chat_id: []const u8, row_id: []const u8, class: run_errors.RunErrorClass) void {
    // With no engine the call answers at once with its error, which
    // releases the card and says why in the notice.
    if (!offered(a, chat_id, row_id, false)) return;
    const chat = a.findChat(chat_id) orelse return;
    const s = &a.run_retry;
    const key = std.mem.concat(s.gpa, u8, &.{ chat_id, "\x00", row_id }) catch return;
    s.sent.append(s.gpa, .{ .call = in_call, .key = key }) catch return s.gpa.free(key);
    var mb: [36]u8 = undefined;
    const message_id = @import("ids.zig").uuid(a.io, &mb);
    // The run an ordinary send in this chat makes (`App.sendFollowUp`): its
    // own sandbox above all, so a Retry never runs with more access than
    // the chat was given.
    const agent = @import("app_agent.zig");
    const harness = chat.harness orelse "graff";
    const id = a.engine.call("QueueCommand", requests.run(chat.id, message_id, .{
        .prompt = class.retryPrompt(),
        .harness = chat.harness,
        .model = chat.model,
        .reasoning = agent.sendReasoning(a, harness, chat.model, chat.reasoning),
        .modelOptions = .{
            .orchestrator = chat.orchestrator,
            .serviceTier = agent.sendServiceTier(a, harness, chat.model, chat.service_tier),
            .harnessAcpV2Preview = if (chat.acp_v2_preview) true else null,
        },
        .cwd = chat.cwd orelse "~",
        .sandbox = chat.sandbox orelse "workspace-write",
    }).params, .of(App, a, onReply));
    for (s.sent.items) |*x| if (x.call == in_call) {
        x.call = id orelse 0;
    };
    a.redraw();
}

fn onReply(a: *App, id: u64, r: rpc.Reply) void {
    const s = &a.run_retry;
    switch (r) {
        .err => |e| {
            const i = for (s.sent.items, 0..) |x, i| {
                if (x.call == id or x.call == in_call) break i;
            } else return;
            s.gpa.free(s.sent.orderedRemove(i).key);
            var buf: [256]u8 = undefined;
            a.setNotice(std.fmt.bufPrint(&buf, "Couldn't retry the turn: {s}", .{e}) catch "Couldn't retry the turn");
            a.redraw();
        },
        else => {},
    }
}
