//! The picker stages explicit (agent, model) pairs in one new Git draft.
//! Only Compare followed by Send starts work.
const std = @import("std");
const App = @import("app.zig").App;
const agent = @import("app_agent.zig");
const Pending = @import("app_send_feedback.zig").Pending;
const models = @import("model_picker.zig");
const requests = @import("requests.zig");
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;
const Space = @import("workspace.zig").Space;
const uuid = @import("ids.zig").uuid;

pub const limit = 4;

pub fn project(a: *const App) ?Space {
    if (a.selected != null or a.new_chat_mode or a.new_checkout_local) return null;
    const space = agent.newChatSpace(a) orelse return null;
    return if (space.git and space.path.len > 0) space else null;
}

pub const Selection = struct {
    choices: [limit]models.Favorite = undefined,
    count: usize = 0,
    /// Set only on explicit acceptance. Never serialized or copied into defaults.
    space_id: ?[]const u8 = null,
    /// Dropping or editing this selection invalidates the pending send.
    preparing: ?*Batch = null,

    pub fn confirmed(s: *const Selection) bool {
        return s.space_id != null;
    }

    pub fn items(s: *const Selection) []const models.Favorite {
        return s.choices[0..s.count];
    }

    pub fn index(s: *const Selection, row: models.Row) ?usize {
        for (s.items(), 0..) |v, i| {
            if (std.mem.eql(u8, v.harness, row.harness) and std.mem.eql(u8, v.model, row.model.id)) return i;
        }
        return null;
    }

    pub fn toggle(s: *Selection, gpa: Allocator, row: models.Row) !void {
        if (s.index(row)) |i| {
            gpa.free(s.choices[i].harness);
            gpa.free(s.choices[i].model);
            std.mem.copyForwards(models.Favorite, s.choices[i .. s.count - 1], s.choices[i + 1 .. s.count]);
            s.count -= 1;
            return;
        }
        if (s.count == limit) return error.TooManyModels;
        const harness = try gpa.dupe(u8, row.harness);
        errdefer gpa.free(harness);
        s.choices[s.count] = .{ .harness = harness, .model = try gpa.dupe(u8, row.model.id) };
        s.count += 1;
    }

    pub fn clear(s: *Selection, gpa: Allocator) void {
        for (s.items()) |v| {
            gpa.free(v.harness);
            gpa.free(v.model);
        }
        if (s.space_id) |id| gpa.free(id);
        s.* = .{};
    }
};

fn available(a: *const App, choice: models.Favorite) bool {
    if (choice.model.len == 0 or agent.modelOfFor(a, choice.harness, choice.model) == null) return false;
    for (a.harnesses.items) |h| if (std.mem.eql(u8, h.id, choice.harness)) return h.offered;
    return false;
}

fn notice(a: *App, message: []const u8) void {
    a.setNotice(message);
    a.redraw();
}

pub fn send(a: *App, prompt: []const u8, quotes: []const requests.PromptQuote) void {
    const picks = &a.view.model_picker.comparison;
    if (picks.preparing != null) return;
    const why = "Comparison needs the original Git project and new worktrees. Check the project or cancel the comparison.";
    const space = project(a) orelse return notice(a, why);
    if (!picks.confirmed() or picks.count < 2 or !std.mem.eql(u8, space.id, picks.space_id.?)) return notice(a, why);
    for (picks.items()) |choice| {
        if (!available(a, choice)) return notice(a, "A selected model is no longer available. Open the model picker to update your comparison.");
    }
    if (!a.engine.up()) return notice(a, "Wait for CodeGraff to reconnect, then send the comparison again.");
    const batch = Batch.prepare(a, space, prompt, quotes) catch
        return notice(a, "Couldn't prepare the comparison. Your draft is kept. Please try again.");
    picks.preparing = batch;
    batch.createChats(picks);
    a.redraw();
}

/// Own every prompt and worktree spec before sending the first RPC. Queue
/// only when every create succeeded. Individual run failures go through
/// normal per-chat draft recovery and never retry their siblings.
pub const Batch = struct {
    app: *App,
    repo: []const u8,
    base: []const u8,
    count: usize,
    pending: [limit]*Pending = undefined,
    remaining: usize,
    failed: bool = false,

    fn prepare(a: *App, space: Space, prompt: []const u8, quotes: []const requests.PromptQuote) !*Batch {
        const picks = &a.view.model_picker.comparison;
        const b = try a.gpa.create(Batch);
        errdefer a.gpa.destroy(b);
        const repo = try a.gpa.dupe(u8, space.path);
        errdefer a.gpa.free(repo);
        const base = try a.gpa.dupe(u8, a.new_ref orelse "");
        errdefer a.gpa.free(base);
        b.* = .{ .app = a, .repo = repo, .base = base, .count = picks.count, .remaining = picks.count };
        var count: usize = 0;
        errdefer for (b.pending[0..count]) |p| {
            p.finished = true;
            p.withdrawn = true;
        };
        for (0..picks.count) |i| {
            var chat_buf: [36]u8 = undefined;
            var msg_buf: [36]u8 = undefined;
            b.pending[i] = try @import("app_send_feedback.zig").begin(a, uuid(a.io, &chat_buf), uuid(a.io, &msg_buf), prompt, quotes);
            count += 1;
        }
        b.pending[0].comparison = b;
        return b;
    }

    pub fn destroy(b: *Batch) void {
        const gpa = b.app.gpa;
        gpa.free(b.repo);
        gpa.free(b.base);
        gpa.destroy(b);
    }

    fn createChats(b: *Batch, picks: *const Selection) void {
        for (picks.items(), 0..) |choice, i| {
            const req = requests.createChat(b.pending[i].chat, picks.space_id, .{ .harness = choice.harness, .model = choice.model });
            const before = b.remaining;
            // Transport failure can report synchronously. Encoding failures
            // return null without invoking the handler.
            if (b.app.send_(req, .of(Batch, b, created)) == null and before == b.remaining)
                b.created(0, .{ .err = "Could not send create request." });
        }
    }

    /// Recheck the effective prompt, including selected commands, quotes and
    /// uploads. Never clear a newer edit or send to a changed target.
    fn unchanged(b: *Batch, picks: *const Selection) bool {
        const a = b.app;
        const space = project(a) orelse return false;
        if (!a.engine.up() or !std.mem.eql(u8, picks.space_id orelse return false, space.id) or
            !std.mem.eql(u8, b.repo, space.path) or !std.mem.eql(u8, b.base, a.new_ref orelse "")) return false;
        for (picks.items()) |choice| if (!available(a, choice)) return false;
        const completed = @import("composer_completion.zig").prompt(a) catch return false;
        defer if (completed) |p| a.gpa.free(p);
        const text = std.mem.trim(u8, completed orelse a.composer.text(), " \n\t");
        const quoted = @import("app_quotes.zig").prompt(a, text) catch return false;
        defer if (quoted) |p| a.gpa.free(p);
        const attached = @import("app_attachments.zig").prompt(a, quoted orelse text) catch return false;
        defer if (attached) |p| a.gpa.free(p);
        return std.mem.eql(u8, b.pending[0].part.text.items, attached orelse quoted orelse text);
    }

    fn created(b: *Batch, _: u64, reply: rpc.Reply) void {
        if (reply == .item) return;
        if (reply == .err) b.failed = true;
        b.remaining -= 1;
        if (b.remaining != 0) return;
        const a = b.app;
        const picks = &a.view.model_picker.comparison;
        const active = picks.preparing == b;
        if (active) picks.preparing = null;
        if (!active or b.failed or !b.unchanged(picks)) {
            for (b.pending[0..b.count]) |p| {
                p.finished = true;
                p.withdrawn = true;
            }
            if (!active) return;
            if (b.failed) return notice(a, "Couldn't create every comparison chat. No runs started. Check the project and connection.");
            return notice(a, "The draft or target changed. No runs started. Check your comparison and send again.");
        }
        var confirmed = picks.*;
        defer confirmed.clear(a.gpa);
        picks.* = .{};
        @import("app_attachments.zig").clear(a);
        @import("app_quotes.zig").clear(a);
        @import("workflow_preview.zig").sent(a, null);
        a.composer.clear();
        b.showChats();
        a.view.stick_end = true;
        a.view.local_send = true;
        for (confirmed.items(), 0..) |choice, i| {
            const p = b.pending[i];
            const req = requests.run(p.chat, p.message, .{
                .prompt = p.part.text.items,
                .promptQuotes = if (p.prompt_quotes.len > 0) p.prompt_quotes else null,
                .cwd = b.repo,
                .harness = choice.harness,
                .model = choice.model,
                .worktree = .{ .repoPath = b.repo, .base = b.base, .spaceId = confirmed.space_id },
            });
            if (b.app.send_(req, .of(Pending, p, Pending.onReply)) == null and !p.finished)
                p.onReply(0, .{ .err = "Couldn't queue this comparison run. Retry in its chat." });
        }
    }

    fn showChats(b: *Batch) void {
        const a = b.app;
        // Populate the layout before selecting once. This subscribes each
        // pane to its own transcript without activating every chat in turn.
        const first = if (a.tabs.layout()) |s| s.focus else 0;
        const original_tab = a.tabs.active;
        a.tabs.setCurrent(b.pending[0].chat);
        for (b.pending[1..b.count]) |p| {
            if (!(a.tabs.canSplit(.horizontal) and a.splitHasRoom(.horizontal) and (a.tabs.split(.horizontal) catch false))) {
                const tab = a.tabs.active;
                a.tabs.newTab();
                if (a.tabs.active == tab) break;
            }
            a.tabs.setCurrent(p.chat);
        }
        a.tabs.active = original_tab;
        if (a.tabs.layout() != null) a.tabs.focusPane(first);
        a.view.strip.focused = .{ .chat = first };
        a.select(b.pending[0].chat, null);
    }
};
