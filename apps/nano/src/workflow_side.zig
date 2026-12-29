//! A side question starts as an ordinary unsent canvas. Only that draft
//! carries its source into the chat created by Send. Pane positions change
//! as tabs move or close, so a return is always addressed by chat id.
const std = @import("std");
const Allocator = std.mem.Allocator;
const App = @import("app.zig").App;
const quotes = @import("app_quotes.zig");
const tabs = @import("tabs.zig");

pub fn seed(gpa: Allocator, passage: []const u8) ![]u8 {
    return compose(gpa, "", passage, "\n\n");
}

pub fn appendAnswer(gpa: Allocator, draft: []const u8, answer: []const u8) ![]u8 {
    return compose(gpa, draft, answer, "");
}

fn compose(gpa: Allocator, draft: []const u8, passage: []const u8, suffix: []const u8) ![]u8 {
    if (std.mem.trim(u8, passage, " \t\r\n").len == 0) return error.EmptyPassage;
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    if (draft.len != 0) {
        try out.appendSlice(gpa, draft);
        try out.appendSlice(gpa, "\n\n");
    }
    try quotes.blockquote(gpa, &out, passage);
    try out.appendSlice(gpa, suffix);
    return out.toOwnedSlice(gpa);
}

pub const Action = enum { ask, bring_back };

const Request = struct {
    action: Action,
    source: []u8,
    passage: []u8,

    fn deinit(r: Request, gpa: Allocator) void {
        gpa.free(r.source);
        gpa.free(r.passage);
    }
};

pub const State = struct {
    pending: ?Request = null,
    draft_parent: ?[]u8 = null,
    parents: std.StringHashMapUnmanaged([]u8) = .empty,
    /// Borrows keys from parents. Only a local Send enters this set. An
    /// echoed prompt can retire before WatchChats lists its conversation.
    unlisted: std.StringHashMapUnmanaged(void) = .empty,

    pub fn deinit(s: *State, gpa: Allocator) void {
        if (s.pending) |r| r.deinit(gpa);
        s.leave(gpa);
        s.unlisted.deinit(gpa);
        var it = s.parents.iterator();
        while (it.next()) |pair| {
            gpa.free(pair.key_ptr.*);
            gpa.free(pair.value_ptr.*);
        }
        s.parents.deinit(gpa);
    }

    pub fn leave(s: *State, gpa: Allocator) void {
        if (s.draft_parent) |id| gpa.free(id);
        s.draft_parent = null;
    }

    pub fn restore(s: *State, gpa: Allocator, chat: []const u8, source: []const u8) !void {
        const id = try gpa.dupe(u8, source);
        errdefer gpa.free(id);
        _ = try s.link(gpa, chat, id);
    }

    fn link(s: *State, gpa: Allocator, chat: []const u8, id: []u8) ![]const u8 {
        const key = try gpa.dupe(u8, chat);
        errdefer gpa.free(key);
        try s.parents.putNoClobber(gpa, key, id);
        return key;
    }

    /// Transfer the draft's link to a newly created chat, before select().
    pub fn sent(s: *State, gpa: Allocator, chat: []const u8) !void {
        const id = s.draft_parent orelse return;
        try s.unlisted.ensureUnusedCapacity(gpa, 1);
        const key = try s.link(gpa, chat, id);
        s.unlisted.putAssumeCapacityNoClobber(key, {});
        s.draft_parent = null;
    }
};

pub fn parent(a: *const App) ?[]const u8 {
    return if (a.selected) |id| a.side_chat.parents.get(id) else a.side_chat.draft_parent;
}

/// Mutating a split while its panes are being drawn can invalidate the
/// iterator. Keep the selection until the next pre-layout pass.
pub fn queue(a: *App, action: Action, passage: []const u8) !void {
    const source = quotes.owner(a) orelse return;
    if (a.side_chat.pending != null) return;
    const id = try a.gpa.dupe(u8, source);
    errdefer a.gpa.free(id);
    a.side_chat.pending = .{ .action = action, .source = id, .passage = try a.gpa.dupe(u8, passage) };
    a.redraw();
}

pub fn settle(a: *App) void {
    const r = a.side_chat.pending orelse return;
    a.side_chat.pending = null;
    defer r.deinit(a.gpa);
    if (!std.mem.eql(u8, r.source, quotes.owner(a) orelse return)) return;
    switch (r.action) {
        .ask => ask(a, r) catch a.setNotice("Couldn't prepare a side chat. There isn't enough memory for the selection."),
        .bring_back => bringBack(a, r.passage) catch a.setNotice("Couldn't add the selection to the parent draft. There isn't enough memory."),
    }
}

fn ask(a: *App, r: Request) !void {
    const chat = a.findChat(r.source) orelse {
        a.setNotice("The project hasn't synced yet. Wait for the chat to load before starting a side chat.");
        return;
    };
    const axis: tabs.Axis = if (a.tabs.canSplit(.horizontal) and a.splitHasRoom(.horizontal)) .horizontal else .vertical;
    if (!a.tabs.canSplit(axis)) {
        if (a.tabs.canSplit(.horizontal)) return a.refuseSplit();
        return a.setNotice("No room for another side chat. Close a pane first.");
    }
    const text = try seed(a.gpa, r.passage);
    defer a.gpa.free(text);
    const id = try a.gpa.dupe(u8, r.source);
    a.splitPane(axis);
    if (a.selected != null) {
        a.gpa.free(id);
        return a.setNotice("Couldn't open a new pane for the side chat. Your draft is unchanged.");
    }
    a.view.strip.expanded = null;
    a.side_chat.draft_parent = id;
    @import("app_agent.zig").setChatMode(a, chat.chat_mode);
    a.composer.set(text);
}

fn bringBack(a: *App, passage: []const u8) !void {
    const id = parent(a) orelse return;
    if (a.findChat(id) == null) return a.setNotice("Couldn't add to the parent draft. The original chat is no longer available.");
    const text = try appendAnswer(a.gpa, a.drafts.get(id) orelse "", passage);
    defer a.gpa.free(text);
    a.openChatInTab(id);
    if (!std.mem.eql(u8, id, quotes.owner(a) orelse "")) {
        return a.setNotice("Couldn't open the parent draft. Finish editing the parent message first.");
    }
    a.composer.set(text);
    a.view.focus_composer = true;
}
