//! Optimistic chat mutations (archive, rename, delete) with error rollback,
//! WatchChats snapshot reconciliation, and a non-blocking Undo toast.
const std = @import("std");
const rpc = @import("rpc.zig");
const requests = @import("requests.zig");
const workspace = @import("workspace.zig");
const queue = @import("queue.zig");
const App = @import("app.zig").App;

pub const undo_ttl_s: f64 = 5.0;

pub const QueueUndoToast = struct {
    chat_id: []u8,
    text: []u8,
    label: [64]u8 = undefined,
    label_len: usize = 0,
    expires_at: f64 = 0,

    pub fn deinit(u: *QueueUndoToast, gpa: std.mem.Allocator) void {
        gpa.free(u.chat_id);
        gpa.free(u.text);
    }
};

pub const PendingQueueRemove = struct {
    call_id: ?u64 = null,
    chat_id: []u8,
    row_id: []u8,
    prev_index: usize,
    prev_row: queue.Row,
    arena: std.heap.ArenaAllocator,

    pub fn deinit(p: *PendingQueueRemove, gpa: std.mem.Allocator) void {
        gpa.free(p.chat_id);
        gpa.free(p.row_id);
        p.arena.deinit();
    }
};

pub const PendingInterrupt = struct {
    call_id: ?u64 = null,
    chat_id: []u8,
    awaiting_idle: bool = false,

    pub fn deinit(p: *PendingInterrupt, gpa: std.mem.Allocator) void {
        gpa.free(p.chat_id);
    }
};

pub const UndoToast = struct {
    chat_id: []u8,
    label: [64]u8 = undefined,
    label_len: usize = 0,
    prev_archived: bool = false,
    expires_at: f64 = 0,

    pub fn deinit(u: *UndoToast, gpa: std.mem.Allocator) void {
        gpa.free(u.chat_id);
    }
};

pub const PendingKind = union(enum) {
    archive: struct { prev: bool, next: bool },
    rename: struct { prev_title: ?[]u8, next_title: []u8 },
    delete: struct { prev_index: usize, prev_chat: workspace.Chat, arena: std.heap.ArenaAllocator },
};

pub const Pending = struct {
    /// 0 when the call never went out: the next chat list says how the chat is.
    call_id: ?u64 = null,
    chat_id: []u8,
    kind: PendingKind,

    pub fn deinit(p: *Pending, gpa: std.mem.Allocator) void {
        gpa.free(p.chat_id);
        switch (p.kind) {
            .archive => {},
            .rename => |r| {
                if (r.prev_title) |t| gpa.free(t);
                gpa.free(r.next_title);
            },
            .delete => |*d| d.arena.deinit(),
        }
    }
};

pub const State = struct {
    pending: std.ArrayList(Pending) = .empty,
    undo: ?UndoToast = null,
    pending_queue_removes: std.ArrayList(PendingQueueRemove) = .empty,
    queue_undo: ?QueueUndoToast = null,
    pending_interrupts: std.ArrayList(PendingInterrupt) = .empty,

    pub fn deinit(s: *State, gpa: std.mem.Allocator) void {
        for (s.pending.items) |*p| p.deinit(gpa);
        s.pending.deinit(gpa);
        s.clearUndo(gpa);
        for (s.pending_queue_removes.items) |*p| p.deinit(gpa);
        s.pending_queue_removes.deinit(gpa);
        s.clearQueueUndo(gpa);
        for (s.pending_interrupts.items) |*p| p.deinit(gpa);
        s.pending_interrupts.deinit(gpa);
    }

    pub fn clearUndo(s: *State, gpa: std.mem.Allocator) void {
        if (s.undo) |*u| u.deinit(gpa);
        s.undo = null;
    }

    pub fn clearQueueUndo(s: *State, gpa: std.mem.Allocator) void {
        if (s.queue_undo) |*u| u.deinit(gpa);
        s.queue_undo = null;
    }

    /// `chat_id` was archived or deleted here, and may still be put back: the
    /// engine hasn't answered, or Undo is on screen.
    pub fn mayComeBack(s: *const State, chat_id: []const u8) bool {
        if (s.undo) |u| if (std.mem.eql(u8, u.chat_id, chat_id)) return true;
        for (s.pending.items) |p| {
            const goes = switch (p.kind) {
                .archive => |x| x.next,
                .rename => false,
                .delete => true,
            };
            if (goes and std.mem.eql(u8, p.chat_id, chat_id)) return true;
        }
        return false;
    }

    pub fn isStopping(s: *const State, chat_id: ?[]const u8) bool {
        const cid = chat_id orelse return false;
        for (s.pending_interrupts.items) |p| {
            if (std.mem.eql(u8, p.chat_id, cid)) return true;
        }
        return false;
    }

    /// The window has one Undo toast (`undoToast` in view.zig): a newer
    /// Undo, of either kind, replaces the one showing.
    pub fn setUndo(s: *State, gpa: std.mem.Allocator, chat_id: []const u8, msg: []const u8, prev_archived: bool, expires_at: f64) void {
        s.clearUndo(gpa);
        s.clearQueueUndo(gpa);
        const dup_id = gpa.dupe(u8, chat_id) catch return;
        var toast: UndoToast = .{
            .chat_id = dup_id,
            .prev_archived = prev_archived,
            .expires_at = expires_at,
        };
        const n = @min(msg.len, toast.label.len);
        @memcpy(toast.label[0..n], msg[0..n]);
        toast.label_len = n;
        s.undo = toast;
    }

    pub fn setQueueUndo(s: *State, gpa: std.mem.Allocator, chat_id: []const u8, text: []const u8, msg: []const u8, expires_at: f64) void {
        s.clearQueueUndo(gpa);
        s.clearUndo(gpa);
        const dup_id = gpa.dupe(u8, chat_id) catch return;
        const dup_text = gpa.dupe(u8, text) catch {
            gpa.free(dup_id);
            return;
        };
        var toast: QueueUndoToast = .{
            .chat_id = dup_id,
            .text = dup_text,
            .expires_at = expires_at,
        };
        const n = @min(msg.len, toast.label.len);
        @memcpy(toast.label[0..n], msg[0..n]);
        toast.label_len = n;
        s.queue_undo = toast;
    }
};

fn cloneOptStr(alloc: std.mem.Allocator, s: ?[]const u8) !?[]const u8 {
    return if (s) |v| try alloc.dupe(u8, v) else null;
}

fn cloneChat(alloc: std.mem.Allocator, ch: workspace.Chat) !workspace.Chat {
    var copy = ch;
    copy.id = try alloc.dupe(u8, ch.id);
    copy.title = try cloneOptStr(alloc, ch.title);
    copy.space_id = try cloneOptStr(alloc, ch.space_id);
    copy.device_id = try cloneOptStr(alloc, ch.device_id);
    copy.parent_chat_id = try cloneOptStr(alloc, ch.parent_chat_id);
    copy.preview = try cloneOptStr(alloc, ch.preview);
    copy.harness = try cloneOptStr(alloc, ch.harness);
    copy.model = try cloneOptStr(alloc, ch.model);
    copy.reasoning = try cloneOptStr(alloc, ch.reasoning);
    copy.orchestrator = try cloneOptStr(alloc, ch.orchestrator);
    copy.service_tier = try cloneOptStr(alloc, ch.service_tier);
    copy.cwd = try cloneOptStr(alloc, ch.cwd);
    copy.harness_session_id = try cloneOptStr(alloc, ch.harness_session_id);
    copy.branch = try cloneOptStr(alloc, ch.branch);
    copy.row_branch = try cloneOptStr(alloc, ch.row_branch);
    copy.source = if (ch.source) |src| .{
        .checkout_id = try alloc.dupe(u8, src.checkout_id),
        .repo_root = try alloc.dupe(u8, src.repo_root),
        .cwd = try alloc.dupe(u8, src.cwd),
        .branch = try alloc.dupe(u8, src.branch),
    } else null;
    return copy;
}

fn findChatPtr(a: *App, id: []const u8) ?*workspace.Chat {
    for (a.chats.items) |*ch| if (std.mem.eql(u8, ch.id, id)) return ch;
    return null;
}

fn findChatIndex(a: *const App, id: []const u8) ?usize {
    for (a.chats.items, 0..) |ch, i| if (std.mem.eql(u8, ch.id, id)) return i;
    return null;
}

/// Immediately reflect archive/unarchive in local state and queue the Mutate RPC.
pub fn archiveChat(a: *App, chat_id: []const u8, archived: bool, show_undo: bool) void {
    const ch = findChatPtr(a, chat_id);
    const prev = if (ch) |c| c.archived else !archived;
    if (ch) |c| {
        if (c.archived != archived) {
            c.archived = archived;
            a.chats.revision +%= 1;
        }
    }
    if (archived) @import("app_panels.zig").reviewLeaves(a, chat_id) else @import("app_panels.zig").reviewStartsOver(a, chat_id);
    if (show_undo and archived) {
        a.optimistic.setUndo(a.gpa, chat_id, "Session archived", prev, a.now + undo_ttl_s);
    } else if (!archived) {
        if (a.optimistic.undo) |u| if (std.mem.eql(u8, u.chat_id, chat_id)) a.optimistic.clearUndo(a.gpa);
    }

    const dup_id = a.gpa.dupe(u8, chat_id) catch {
        a.request(requests.setChatArchived(chat_id, archived), .of(App, a, App.onNotice));
        a.redraw();
        return;
    };
    const pending_ix = a.optimistic.pending.items.len;
    a.optimistic.pending.append(a.gpa, .{
        .call_id = null,
        .chat_id = dup_id,
        .kind = .{ .archive = .{ .prev = prev, .next = archived } },
    }) catch {
        a.gpa.free(dup_id);
        a.request(requests.setChatArchived(chat_id, archived), .of(App, a, App.onNotice));
        a.redraw();
        return;
    };
    const call_id = a.send_(requests.setChatArchived(chat_id, archived), .of(App, a, onMutateReply));
    if (call_id) |id| {
        if (pending_ix < a.optimistic.pending.items.len and a.optimistic.pending.items[pending_ix].call_id == null) {
            a.optimistic.pending.items[pending_ix].call_id = id;
        }
    }
    a.redraw();
}

/// Undo the most recent optimistic archive from the sidebar toast.
pub fn undoArchive(a: *App) void {
    const u = a.optimistic.undo orelse return;
    var buf: [256]u8 = undefined;
    const n = @min(u.chat_id.len, buf.len);
    @memcpy(buf[0..n], u.chat_id[0..n]);
    const prev = u.prev_archived;
    a.optimistic.clearUndo(a.gpa);
    @import("app_panels.zig").reviewStays(a, buf[0..n]);
    archiveChat(a, buf[0..n], prev, false);
}

/// Immediately update a chat's title in local state and queue `renameChat`.
pub fn renameChat(a: *App, chat_id: []const u8, new_title: []const u8) void {
    const ch = findChatPtr(a, chat_id);
    const prev_copy: ?[]u8 = if (ch) |c| (if (c.title) |t| a.gpa.dupe(u8, t) catch null else null) else null;
    if (ch) |c| {
        c.title = a.chats.arena.allocator().dupe(u8, new_title) catch c.title;
        a.chats.revision +%= 1;
    }

    const dup_id = a.gpa.dupe(u8, chat_id) catch {
        if (prev_copy) |t| a.gpa.free(t);
        a.call("Mutate", .{ .op = "renameChat", .chatId = chat_id, .title = new_title }, .of(App, a, App.onNotice));
        a.redraw();
        return;
    };
    const dup_next = a.gpa.dupe(u8, new_title) catch {
        a.gpa.free(dup_id);
        if (prev_copy) |t| a.gpa.free(t);
        a.call("Mutate", .{ .op = "renameChat", .chatId = chat_id, .title = new_title }, .of(App, a, App.onNotice));
        a.redraw();
        return;
    };
    const pending_ix = a.optimistic.pending.items.len;
    a.optimistic.pending.append(a.gpa, .{
        .call_id = null,
        .chat_id = dup_id,
        .kind = .{ .rename = .{ .prev_title = prev_copy, .next_title = dup_next } },
    }) catch {
        a.gpa.free(dup_id);
        a.gpa.free(dup_next);
        if (prev_copy) |t| a.gpa.free(t);
        a.call("Mutate", .{ .op = "renameChat", .chatId = chat_id, .title = new_title }, .of(App, a, App.onNotice));
        a.redraw();
        return;
    };
    const call_id = a.engine.call("Mutate", .{ .op = "renameChat", .chatId = chat_id, .title = new_title }, .of(App, a, onMutateReply));
    if (call_id) |id| {
        if (pending_ix < a.optimistic.pending.items.len and a.optimistic.pending.items[pending_ix].call_id == null) {
            a.optimistic.pending.items[pending_ix].call_id = id;
        }
    }
    a.redraw();
}

/// Immediately remove `chat_id` from local state (snapshotted for rollback) and send `deleteChat`.
pub fn deleteChat(a: *App, chat_id: []const u8) void {
    @import("app_panels.zig").reviewLeaves(a, chat_id);
    var owned_id: ?[]u8 = a.gpa.dupe(u8, chat_id) catch null;
    if (findChatIndex(a, chat_id)) |ix| {
        var snap_arena = std.heap.ArenaAllocator.init(a.gpa);
        if (cloneChat(snap_arena.allocator(), a.chats.items[ix])) |cloned| {
            // Remove from visible list immediately while keeping underlying arena intact.
            var j = ix;
            while (j + 1 < a.chats.items.len) : (j += 1) {
                a.chats.items[j] = a.chats.items[j + 1];
            }
            a.chats.items = a.chats.items[0 .. a.chats.items.len - 1];
            a.chats.revision +%= 1;

            if (owned_id) |dup_id| {
                const pending_ix = a.optimistic.pending.items.len;
                if (a.optimistic.pending.append(a.gpa, .{
                    .call_id = null,
                    .chat_id = dup_id,
                    .kind = .{ .delete = .{ .prev_index = ix, .prev_chat = cloned, .arena = snap_arena } },
                })) |_| {
                    owned_id = null;
                    const call_id = a.engine.call("Mutate", .{ .op = "deleteChat", .chatId = chat_id }, .of(App, a, onMutateReply));
                    if (call_id) |id| {
                        if (pending_ix < a.optimistic.pending.items.len and a.optimistic.pending.items[pending_ix].call_id == null) {
                            a.optimistic.pending.items[pending_ix].call_id = id;
                        }
                    }
                    a.redraw();
                    return;
                } else |_| {
                    snap_arena.deinit();
                }
            } else {
                snap_arena.deinit();
            }
        } else |_| {
            snap_arena.deinit();
        }
    }
    if (owned_id) |dup_id| a.gpa.free(dup_id);
    a.call("Mutate", .{ .op = "deleteChat", .chatId = chat_id }, .of(App, a, App.onNotice));
    a.redraw();
}

fn findPendingIndex(a: *const App, call_id: u64) ?usize {
    if (call_id != 0) {
        for (a.optimistic.pending.items, 0..) |p, i| {
            if (p.call_id != null and p.call_id.? == call_id) return i;
        }
    }
    // Fallback for synchronous inline error callbacks before `call_id` was stored.
    var i = a.optimistic.pending.items.len;
    while (i > 0) {
        i -= 1;
        if (a.optimistic.pending.items[i].call_id == null) return i;
    }
    return null;
}

fn nonFatalOfflineError(e: []const u8) bool {
    return std.mem.eql(u8, e, "not connected") or
        std.mem.startsWith(u8, e, "unknown method") or
        std.mem.eql(u8, e, "isn't in this scene");
}

pub fn onMutateReply(a: *App, call_id: u64, reply: rpc.Reply) void {
    const ix = findPendingIndex(a, call_id) orelse {
        a.onNotice(call_id, reply);
        return;
    };
    switch (reply) {
        .ok, .done => {
            var removed = a.optimistic.pending.orderedRemove(ix);
            removed.deinit(a.gpa);
            @import("app_panels.zig").dropStaleReviews(a);
            return;
        },
        .item => return,
        .err => |err_msg| {
            if (nonFatalOfflineError(err_msg)) {
                a.optimistic.pending.items[ix].call_id = 0;
                return;
            }
            var removed = a.optimistic.pending.orderedRemove(ix);
            defer removed.deinit(a.gpa);
            // Refused, so the chat is as it was, and its review with it.
            if (removed.kind != .rename) @import("app_panels.zig").reviewStays(a, removed.chat_id);
            defer @import("app_panels.zig").dropStaleReviews(a);

            switch (removed.kind) {
                .archive => |arch| {
                    if (findChatPtr(a, removed.chat_id)) |ch| {
                        ch.archived = arch.prev;
                        a.chats.revision +%= 1;
                    }
                    if (a.optimistic.undo) |u| if (std.mem.eql(u8, u.chat_id, removed.chat_id)) {
                        a.optimistic.clearUndo(a.gpa);
                    };
                },
                .rename => |ren| {
                    if (findChatPtr(a, removed.chat_id)) |ch| {
                        ch.title = if (ren.prev_title) |t|
                            (a.chats.arena.allocator().dupe(u8, t) catch ch.title)
                        else
                            null;
                        a.chats.revision +%= 1;
                    }
                },
                .delete => |del| {
                    if (findChatIndex(a, removed.chat_id) == null) {
                        const alloc = a.chats.arena.allocator();
                        if (alloc.alloc(workspace.Chat, a.chats.items.len + 1)) |next| {
                            if (cloneChat(alloc, del.prev_chat)) |restored| {
                                const at = @min(del.prev_index, a.chats.items.len);
                                @memcpy(next[0..at], a.chats.items[0..at]);
                                next[at] = restored;
                                @memcpy(next[at + 1 ..], a.chats.items[at..]);
                                a.chats.items = next;
                                a.chats.revision +%= 1;
                            } else |_| {}
                        } else |_| {}
                    }
                },
            }
            a.onNotice(call_id, reply);
            a.setSidebarNotice(err_msg, undo_ttl_s);
            a.redraw();
        },
    }
}

fn sameOptStr(a_opt: ?[]const u8, b_str: []const u8) bool {
    const x = a_opt orelse return false;
    return std.mem.eql(u8, x, b_str);
}

/// Re-apply in-flight optimistic mutations after `a.chats.replace(v)`.
pub fn reconcileChats(a: *App) void {
    // One that never went out changed nothing: the list has the chat as it is.
    var i: usize = 0;
    while (i < a.optimistic.pending.items.len) {
        if (a.optimistic.pending.items[i].call_id != 0) {
            i += 1;
            continue;
        }
        var unsent = a.optimistic.pending.orderedRemove(i);
        defer unsent.deinit(a.gpa);
        if (unsent.kind != .rename) @import("app_panels.zig").reviewStays(a, unsent.chat_id);
    }
    if (a.optimistic.pending.items.len == 0) return;
    var changed = false;
    for (a.optimistic.pending.items) |*p| {
        switch (p.kind) {
            .archive => |arch| {
                if (findChatPtr(a, p.chat_id)) |ch| {
                    if (ch.archived != arch.next) {
                        ch.archived = arch.next;
                        changed = true;
                    }
                }
            },
            .rename => |ren| {
                if (findChatPtr(a, p.chat_id)) |ch| {
                    if (!sameOptStr(ch.title, ren.next_title)) {
                        ch.title = a.chats.arena.allocator().dupe(u8, ren.next_title) catch ch.title;
                        changed = true;
                    }
                }
            },
            .delete => |*del| {
                if (findChatIndex(a, p.chat_id)) |ix| {
                    del.prev_index = ix;
                    var j = ix;
                    while (j + 1 < a.chats.items.len) : (j += 1) {
                        a.chats.items[j] = a.chats.items[j + 1];
                    }
                    a.chats.items = a.chats.items[0 .. a.chats.items.len - 1];
                    changed = true;
                }
            },
        }
    }
    if (changed) a.chats.revision +%= 1;
}

fn cloneQueueRow(alloc: std.mem.Allocator, row: queue.Row) !queue.Row {
    var copy = row;
    copy.id = try alloc.dupe(u8, row.id);
    copy.text = try alloc.dupe(u8, row.text);
    if (row.paths.len > 0) {
        const paths = try alloc.alloc([]const u8, row.paths.len);
        for (row.paths, 0..) |path, i| {
            paths[i] = try alloc.dupe(u8, path);
        }
        copy.paths = paths;
    } else {
        copy.paths = &.{};
    }
    copy.gate = switch (row.gate) {
        .none => .none,
        .review => .review,
        .editing => |who| .{ .editing = try alloc.dupe(u8, who) },
    };
    return copy;
}

fn findQueueIndex(a: *const App, row_id: []const u8) ?usize {
    for (a.queue.items, 0..) |r, i| {
        if (std.mem.eql(u8, r.id, row_id)) return i;
    }
    return null;
}

fn ackedField(v: std.json.Value, field: []const u8) bool {
    if (v != .object) return false;
    const f = v.object.get(field) orelse return false;
    return f == .bool and f.bool;
}

fn findPendingQueueIndex(a: *const App, call_id: u64) ?usize {
    if (call_id != 0) {
        for (a.optimistic.pending_queue_removes.items, 0..) |p, i| {
            if (p.call_id != null and p.call_id.? == call_id) return i;
        }
    }
    var i = a.optimistic.pending_queue_removes.items.len;
    while (i > 0) {
        i -= 1;
        if (a.optimistic.pending_queue_removes.items[i].call_id == null) return i;
    }
    return null;
}

/// Immediately remove a queued prompt from local state and send `RemoveQueuedMessage`.
pub fn removeQueued(a: *App, row_id: []const u8, host_dev: ?[]const u8) void {
    const chat = a.selected orelse return;
    if (findQueueIndex(a, row_id)) |ix| {
        var snap_arena = std.heap.ArenaAllocator.init(a.gpa);
        if (cloneQueueRow(snap_arena.allocator(), a.queue.items[ix])) |cloned| {
            const can_undo = !cloned.agent and cloned.attachments == 0 and std.mem.trim(u8, cloned.text, " \t\r\n").len > 0;
            var j = ix;
            while (j + 1 < a.queue.items.len) : (j += 1) {
                a.queue.items[j] = a.queue.items[j + 1];
            }
            a.queue.items = a.queue.items[0 .. a.queue.items.len - 1];
            a.queue.revision +%= 1;

            if (can_undo) {
                a.optimistic.setQueueUndo(a.gpa, chat, cloned.text, "Queued prompt removed", a.now + undo_ttl_s);
            }

            const dup_chat = a.gpa.dupe(u8, chat) catch null;
            const dup_row = a.gpa.dupe(u8, row_id) catch null;
            if (dup_chat != null and dup_row != null) {
                const pending_ix = a.optimistic.pending_queue_removes.items.len;
                if (a.optimistic.pending_queue_removes.append(a.gpa, .{
                    .call_id = null,
                    .chat_id = dup_chat.?,
                    .row_id = dup_row.?,
                    .prev_index = ix,
                    .prev_row = cloned,
                    .arena = snap_arena,
                })) |_| {
                    const call_id = a.send_(requests.removeQueued(chat, row_id, host_dev), .of(App, a, onQueueRemoveReply));
                    if (call_id) |id| {
                        if (pending_ix < a.optimistic.pending_queue_removes.items.len and
                            a.optimistic.pending_queue_removes.items[pending_ix].call_id == null)
                        {
                            a.optimistic.pending_queue_removes.items[pending_ix].call_id = id;
                        }
                    }
                    a.redraw();
                    return;
                } else |_| {}
            }
            if (dup_chat) |c| a.gpa.free(c);
            if (dup_row) |r| a.gpa.free(r);
            snap_arena.deinit();
        } else |_| {
            snap_arena.deinit();
        }
    }
    a.request(requests.removeQueued(chat, row_id, host_dev), .of(App, a, App.onNotice));
    a.redraw();
}

pub fn onQueueRemoveReply(a: *App, call_id: u64, reply: rpc.Reply) void {
    const ix = findPendingQueueIndex(a, call_id) orelse {
        a.onNotice(call_id, reply);
        return;
    };
    switch (reply) {
        .item => return,
        .ok => |v| {
            var removed = a.optimistic.pending_queue_removes.orderedRemove(ix);
            defer removed.deinit(a.gpa);
            if (!ackedField(v, "removed")) {
                if (a.optimistic.queue_undo) |u| if (std.mem.eql(u8, u.chat_id, removed.chat_id)) {
                    a.optimistic.clearQueueUndo(a.gpa);
                };
                a.setNotice("That message had already left the queue");
                a.redraw();
            }
        },
        .done => {
            var removed = a.optimistic.pending_queue_removes.orderedRemove(ix);
            removed.deinit(a.gpa);
        },
        .err => |err_msg| {
            var removed = a.optimistic.pending_queue_removes.orderedRemove(ix);
            defer removed.deinit(a.gpa);
            if (nonFatalOfflineError(err_msg)) return;

            if (a.selected) |sel| if (std.mem.eql(u8, sel, removed.chat_id) and findQueueIndex(a, removed.row_id) == null) {
                const alloc = a.queue.arena.allocator();
                if (alloc.alloc(queue.Row, a.queue.items.len + 1)) |next| {
                    if (cloneQueueRow(alloc, removed.prev_row)) |restored| {
                        const at = @min(removed.prev_index, a.queue.items.len);
                        @memcpy(next[0..at], a.queue.items[0..at]);
                        next[at] = restored;
                        @memcpy(next[at + 1 ..], a.queue.items[at..]);
                        a.queue.items = next;
                        a.queue.revision +%= 1;
                    } else |_| {}
                } else |_| {}
            };
            if (a.optimistic.queue_undo) |u| if (std.mem.eql(u8, u.chat_id, removed.chat_id)) {
                a.optimistic.clearQueueUndo(a.gpa);
            };
            a.setNotice("Couldn't remove the message");
            a.redraw();
        },
    }
}

/// Re-apply in-flight optimistic queue removals after `a.queue.replace(...)`.
pub fn reconcileQueue(a: *App) void {
    if (a.optimistic.pending_queue_removes.items.len == 0) return;
    const chat = a.selected orelse return;
    var changed = false;
    for (a.optimistic.pending_queue_removes.items) |*p| {
        if (!std.mem.eql(u8, p.chat_id, chat)) continue;
        if (findQueueIndex(a, p.row_id)) |ix| {
            p.prev_index = ix;
            var j = ix;
            while (j + 1 < a.queue.items.len) : (j += 1) {
                a.queue.items[j] = a.queue.items[j + 1];
            }
            a.queue.items = a.queue.items[0 .. a.queue.items.len - 1];
            changed = true;
        }
    }
    if (changed) a.queue.revision +%= 1;
}

pub fn undoQueueRemove(a: *App) void {
    const u = a.optimistic.queue_undo orelse return;
    const chat = a.gpa.dupe(u8, u.chat_id) catch return;
    defer a.gpa.free(chat);
    const text = a.gpa.dupe(u8, u.text) catch return;
    defer a.gpa.free(text);
    a.optimistic.clearQueueUndo(a.gpa);
    a.request(requests.queueMessage(chat, text, &.{}), .of(App, a, App.onNotice));
    a.redraw();
}

pub fn dismissQueueUndo(a: *App) void {
    a.optimistic.clearQueueUndo(a.gpa);
    a.redraw();
}

fn findPendingInterruptIndex(a: *const App, call_id: u64) ?usize {
    if (call_id != 0) {
        for (a.optimistic.pending_interrupts.items, 0..) |p, i| {
            if (p.call_id != null and p.call_id.? == call_id) return i;
        }
    }
    var i = a.optimistic.pending_interrupts.items.len;
    while (i > 0) {
        i -= 1;
        if (a.optimistic.pending_interrupts.items[i].call_id == null) return i;
    }
    return null;
}

/// Immediately enter the Stopping state for `chat_id` and deduplicate repeat clicks.
pub fn interruptChat(a: *App, chat_id: []const u8) void {
    if (a.optimistic.isStopping(chat_id)) return;
    const dup_id = a.gpa.dupe(u8, chat_id) catch {
        a.request(requests.interrupt(chat_id), .of(App, a, App.onNotice));
        return;
    };
    const pending_ix = a.optimistic.pending_interrupts.items.len;
    a.optimistic.pending_interrupts.append(a.gpa, .{
        .call_id = null,
        .chat_id = dup_id,
        .awaiting_idle = false,
    }) catch {
        a.gpa.free(dup_id);
        a.request(requests.interrupt(chat_id), .of(App, a, App.onNotice));
        return;
    };
    const call_id = a.send_(requests.interrupt(chat_id), .of(App, a, onInterruptReply));
    if (call_id) |id| {
        if (pending_ix < a.optimistic.pending_interrupts.items.len and
            a.optimistic.pending_interrupts.items[pending_ix].call_id == null)
        {
            a.optimistic.pending_interrupts.items[pending_ix].call_id = id;
        }
    }
    a.redraw();
}

pub fn onInterruptReply(a: *App, call_id: u64, reply: rpc.Reply) void {
    const ix = findPendingInterruptIndex(a, call_id) orelse {
        a.onNotice(call_id, reply);
        return;
    };
    switch (reply) {
        .item => return,
        .ok, .done => {
            a.optimistic.pending_interrupts.items[ix].awaiting_idle = true;
            reconcileSessions(a);
            a.redraw();
        },
        .err => {
            var removed = a.optimistic.pending_interrupts.orderedRemove(ix);
            removed.deinit(a.gpa);
            a.onNotice(call_id, reply);
            a.redraw();
        },
    }
}

/// Clear any optimistic Stopping indicator once the session's turn is over. One
/// that waits for an answer is still running until the stop reaches it.
pub fn reconcileSessions(a: *App) void {
    if (a.optimistic.pending_interrupts.items.len == 0) return;
    var i = a.optimistic.pending_interrupts.items.len;
    while (i > 0) {
        i -= 1;
        const chat_id = a.optimistic.pending_interrupts.items[i].chat_id;
        const over = switch (workspace.statusOf(a.sessions.items, chat_id)) {
            .working, .awaiting_input => false,
            else => true,
        };
        if (over) {
            var removed = a.optimistic.pending_interrupts.orderedRemove(i);
            removed.deinit(a.gpa);
        }
    }
}
