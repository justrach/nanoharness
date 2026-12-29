//! Private, local prompt storage and the continuation for an explicitly
//! requested send. Only committed host paths belong in a saved prompt.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const files = @import("app_attachments.zig");
const quotes = @import("app_quotes.zig");
const completion = @import("composer_completion.zig");
const Allocator = std.mem.Allocator;

const Scope = struct {
    workspace: ?@import("app_account.zig").Scope,
    user: ?[]const u8,
    device: ?[]const u8,
    chat: ?[]const u8,
    project: ?[]const u8,

    fn current(a: *const App) Scope {
        const chat = if (a.selected) |id| a.findChat(id) else null;
        return .{
            .workspace = a.account.scope,
            .user = if (a.account.user) |user| user.id else null,
            .device = if (chat) |ch| ch.device_id orelse a.device_id else a.draftDevice(),
            .chat = a.selected,
            .project = if (a.selected != null or a.new_no_project or a.new_chat_mode) null else if (a.newChatSpace()) |s| s.id else a.space,
        };
    }

    fn matches(scope: Scope, a: *const App) bool {
        const here = current(a);
        if (scope.workspace != here.workspace) return false;
        inline for (.{ "user", "device", "chat", "project" }) |field| {
            const x = @field(scope, field);
            const y = @field(here, field);
            if ((x == null) != (y == null) or !std.mem.eql(u8, x orelse "", y orelse "")) return false;
        }
        return true;
    }
};

const Passage = struct { text: []const u8, source: quotes.Source };
pub const Saved = struct {
    id: []const u8,
    scope: Scope,
    text: []const u8,
    paths: []const []const u8,
    passages: []const Passage,
    references: ?[]const u8,

    pub fn here(s: Saved, a: *const App) bool {
        return s.scope.matches(a);
    }

    pub fn title(s: Saved) []const u8 {
        const text = std.mem.trim(u8, s.text, " \r\n\t");
        const label = if (text.len > 0) text else if (s.paths.len > 0) files.displayName(s.paths[0]) else if (s.passages.len > 0) s.passages[0].text else "Blank prompt";
        return label[0 .. std.mem.indexOfAny(u8, label, "\r\n") orelse label.len];
    }

    // All fields borrow the editor or scratch storage until serialized.
    fn capture(a: *App, ar: Allocator) !Saved {
        const paths = try ar.alloc([]const u8, files.count(a));
        var i: usize = 0;
        for (a.attachments.items.items) |item| if (item.active(a)) {
            paths[i] = item.path orelse return error.PendingFile;
            i += 1;
        };
        const passages = try ar.alloc(Passage, quotes.count(a));
        i = 0;
        for (a.quotes.items.items) |item| if (item.active(a)) {
            passages[i] = .{ .text = item.text, .source = .{ .entry = item.entry, .part = item.part, .nth = item.nth } };
            i += 1;
        };
        const refs = try completion.capture(a, a.composer.text());
        defer if (refs) |v| a.gpa.free(v);
        return .{
            .id = @import("ids.zig").uuid(a.io, try ar.create([36]u8)),
            .scope = Scope.current(a),
            .text = a.composer.text(),
            .paths = paths,
            .passages = passages,
            .references = if (refs) |v| try ar.dupe(u8, v) else null,
        };
    }

    fn install(s: Saved, a: *App) !void {
        if (!@import("text_buffer.zig").reserveInline(&a.composer, s.text.len)) return error.OutOfMemory;
        errdefer clear(a);
        for (s.paths) |path| try files.attachExisting(a, path);
        for (s.passages) |q| try quotes.add(a, q.text, q.source);
        a.composer.set(s.text);
        if (!std.mem.eql(u8, s.text, a.composer.text())) return error.OutOfMemory;
        completion.restore(a, s.references);
        a.view.focus_composer = true;
        a.redraw();
    }
};

pub const State = struct {
    menu: ?ui.Rect = null,
    generation: u64 = 0,
    // The menu reads once on opening. Never reparse the file on a frame.
    cache: ?std.json.Parsed([]Saved) = null,

    // Failed sends must remain recoverable even if storage went offline
    // after submission and another draft now owns the editor.
    recovery: std.ArrayList(std.json.Parsed(Saved)) = .empty,

    pub fn deinit(s: *State, gpa: Allocator) void {
        for (s.recovery.items) |r| r.deinit();
        s.recovery.deinit(gpa);
        if (s.cache) |old| old.deinit();
    }

    pub fn rows(s: *const State) []const Saved {
        return if (s.cache) |parsed| parsed.value else &.{};
    }

    fn replace(s: *State, parsed: std.json.Parsed([]Saved)) void {
        if (s.cache) |old| old.deinit();
        s.cache = parsed;
    }
};

const limit = 32 << 20;
// Use the containing directory's ACL on Windows. Both files are owner-only on POSIX.
const storage_permissions: std.Io.File.Permissions = if (@import("builtin").os.tag == .windows) .default_file else .fromMode(0o600);

fn pathFor(a: *App, gpa: Allocator) !?[]u8 {
    if (a.settings.path) |path| return try std.fmt.allocPrint(gpa, "{s}.drafts", .{path});
    if (!a.offscreen) return error.NoStorage;
    return null;
}

fn parse(a: *App, bytes: []const u8) !std.json.Parsed([]Saved) {
    return std.json.parseFromSlice([]Saved, a.gpa, bytes, .{ .allocate = .alloc_always });
}

pub fn reload(a: *App) !void {
    const path = try pathFor(a, a.gpa) orelse return;
    defer a.gpa.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(a.io, path, a.gpa, .limited(limit)) catch |err| switch (err) {
        error.FileNotFound => return a.prompt_stash.replace(try parse(a, "[]")),
        else => return err,
    };
    defer a.gpa.free(bytes);
    a.prompt_stash.replace(try parse(a, bytes));
}

fn save(a: *App, rows: []const Saved) !void {
    const bytes = try std.json.Stringify.valueAlloc(a.gpa, rows, .{});
    defer a.gpa.free(bytes);
    if (bytes.len > limit) return error.StashFull;
    const parsed = try parse(a, bytes);
    errdefer parsed.deinit();
    if (try pathFor(a, a.gpa)) |path| {
        defer a.gpa.free(path);
        var staged = try std.Io.Dir.cwd().createFileAtomic(a.io, path, .{ .make_path = true, .replace = true, .permissions = storage_permissions });
        defer staged.deinit(a.io);
        try staged.file.writeStreamingAll(a.io, bytes);
        try staged.file.sync(a.io);
        try staged.replace(a.io);
    }
    a.prompt_stash.replace(parsed);
}

// Keep two windows from racing a read-modify-replace. The lock lives
// beside the data, since replacement changes the data file's identity.
fn writerLock(a: *App) !?std.Io.File {
    const path = try pathFor(a, a.gpa) orelse return null;
    defer a.gpa.free(path);
    if (std.fs.path.dirname(path)) |dir| try std.Io.Dir.cwd().createDirPath(a.io, dir);
    const lock = try std.fmt.allocPrint(a.gpa, "{s}.lock", .{path});
    defer a.gpa.free(lock);
    return try std.Io.Dir.cwd().createFile(a.io, lock, .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true, .permissions = storage_permissions });
}

fn prepend(a: *App, saved: Saved) !void {
    const lock = try writerLock(a);
    defer if (lock) |f| f.close(a.io);
    try reload(a);
    const old = a.prompt_stash.rows();
    const rows = try a.gpa.alloc(Saved, old.len + 1);
    defer a.gpa.free(rows);
    rows[0] = saved;
    @memcpy(rows[1..], old);
    try save(a, rows);
}

fn fail(a: *App, why: []const u8) bool {
    a.setNotice(why);
    a.redraw();
    return false;
}

pub fn available(a: *const App) bool {
    return a.wizard == null and a.queue_edit == null and a.view.model_picker.comparison.preparing == null;
}

pub fn empty(a: *const App) bool {
    return a.composer.text().len == 0 and files.count(a) == 0 and quotes.count(a) == 0;
}

fn clear(a: *App) void {
    files.clear(a);
    quotes.clear(a);
    a.composer.clear();
    completion.restore(a, null);
    a.view.focus_composer = true;
    a.redraw();
}

pub fn stash(a: *App) bool {
    if (!available(a)) return fail(a, "Finish the current edit before stashing a prompt.");
    if (empty(a)) return fail(a, "Write a prompt or attach a file to stash it.");
    if (!files.ready(a)) return fail(a, "Wait for uploads to finish or remove failed files before stashing.");
    var arena = std.heap.ArenaAllocator.init(a.gpa);
    defer arena.deinit();
    const saved = Saved.capture(a, arena.allocator()) catch return fail(a, "Couldn’t prepare this prompt. Your draft is still here.");
    prepend(a, saved) catch |err| return fail(a, if (err == error.StashFull) "Draft storage is full. Restore a saved prompt to free space." else "Couldn’t save the prompt to local storage. Your draft is still here.");
    // Restoring text never revives a command awaiting its catalog or
    // permission to submit separately billed comparison runs.
    if (a.completion.held_send) |held| {
        held.deinit(a.gpa);
        a.completion.held_send = null;
        a.clearNotice();
    }
    a.view.model_picker.comparison.clear(a.gpa);
    clear(a);
    if (a.prompt_nav.active()) {
        a.composer.set(a.prompt_nav.draft);
        a.prompt_nav.retire(a);
    }
    return true;
}

pub fn recovered(a: *const App) usize {
    var n: usize = 0;
    for (a.prompt_stash.recovery.items) |r| if (r.value.here(a)) {
        n += 1;
    };
    return n;
}

pub fn count(a: *App) usize {
    var n = recovered(a);
    reload(a) catch return n;
    for (a.prompt_stash.rows()) |s| if (s.here(a)) {
        n += 1;
    };
    return n;
}

pub fn restore(a: *App, index: usize) bool {
    return restoreSelected(a, index, null);
}

pub fn restoreSelected(a: *App, index: usize, expected: ?[]const u8) bool {
    if (!available(a) or !empty(a)) return fail(a, "Stash or clear your current prompt before restoring another one.");
    var n: usize = 0;
    const recovery = &a.prompt_stash.recovery;
    for (recovery.items, 0..) |r, i| {
        if (!r.value.here(a)) continue;
        if (if (expected) |id| std.mem.eql(u8, id, r.value.id) else n == index) {
            r.value.install(a) catch return fail(a, "Couldn’t restore the whole prompt. The original is still in Drafts.");
            recovery.orderedRemove(i).deinit();
            a.view.model_picker.comparison.clear(a.gpa);
            return true;
        }
        n += 1;
    }
    const lock = writerLock(a) catch return fail(a, "Couldn’t open local storage for editing. The prompt is still saved.");
    defer if (lock) |f| f.close(a.io);
    reload(a) catch return fail(a, "Couldn’t read saved prompts from local storage.");
    const rows = a.prompt_stash.rows();
    for (rows, 0..) |s, i| {
        if (!s.here(a)) continue;
        if (if (expected) |id| std.mem.eql(u8, id, s.id) else n == index) {
            const kept = a.gpa.alloc(Saved, rows.len - 1) catch return fail(a, "Not enough memory to restore this prompt.");
            defer a.gpa.free(kept);
            @memcpy(kept[0..i], rows[0..i]);
            @memcpy(kept[i..], rows[i + 1 ..]);
            s.install(a) catch return fail(a, "Couldn’t restore the whole prompt. The saved copy is unchanged.");
            save(a, kept) catch {
                clear(a);
                return fail(a, "Couldn’t update local storage. The prompt is still saved.");
            };
            a.view.model_picker.comparison.clear(a.gpa);
            return true;
        }
        n += 1;
    }
    return fail(a, "This prompt is no longer saved here.");
}

pub const Destination = enum { stay, draft, next };
pub fn destination(new: bool, idle: bool, accepted: bool) Destination {
    if (!idle or !accepted) return .stay;
    return if (new) .draft else .next;
}

pub fn canAdvance(a: *const App) bool {
    return available(a) and a.selectedStatus() == .idle and !a.view.model_picker.comparison.confirmed() and a.side_chat.draft_parent == null;
}

pub fn sendAndAdvance(a: *App, visible: []const []const u8) void {
    if (!canAdvance(a)) {
        _ = fail(a, "Send and advance needs one idle chat. Finish the current task first.");
        return;
    }
    if (empty(a)) {
        _ = fail(a, "Write a prompt or attach a file before sending.");
        return;
    }
    a.sendPrompt(null, .{ .next = nextVisible(a, visible), .generation = a.prompt_stash.generation });
}

// Borrowed until the command catalog or Run RPC needs to retain it.
pub const Intent = struct {
    next: ?[]const u8,
    generation: u64,

    pub fn clone(intent: Intent, gpa: Allocator) !Intent {
        return .{ .next = if (intent.next) |id| try gpa.dupe(u8, id) else null, .generation = intent.generation };
    }

    pub fn deinit(intent: Intent, gpa: Allocator) void {
        if (intent.next) |id| gpa.free(id);
    }
};

fn eligible(a: *const App, id: []const u8) bool {
    const chat = a.findChat(id) orelse return false;
    return !chat.archived and !a.settings.sidebar_workflow.snoozed.map.contains(id) and @import("view_sidebar.zig").listed(a, chat);
}

fn nextVisible(a: *const App, visible: []const []const u8) ?[]const u8 {
    const current = a.selected orelse return null;
    var seen = false;
    for (visible) |id| {
        if (std.mem.eql(u8, id, current)) {
            seen = true;
        } else if (seen and eligible(a, id)) return id;
    }
    return null;
}

fn recover(a: *App, saved: Saved) !void {
    const bytes = try std.json.Stringify.valueAlloc(a.gpa, saved, .{});
    defer a.gpa.free(bytes);
    const copy = try std.json.parseFromSlice(Saved, a.gpa, bytes, .{ .allocate = .alloc_always });
    errdefer copy.deinit();
    try a.prompt_stash.recovery.insert(a.gpa, 0, copy);
}

// This continuation is owned by the exact Run RPC, never by “the next
// reply”. Each queued request outlives the frame's borrowed sidebar IDs.
pub const Advance = struct {
    original: std.json.Parsed(Saved),
    intent: Intent,

    pub fn init(a: *App, intent: Intent) !Advance {
        var arena = std.heap.ArenaAllocator.init(a.gpa);
        defer arena.deinit();
        const ar = arena.allocator();
        const saved = try Saved.capture(a, ar);
        const bytes = try std.json.Stringify.valueAlloc(ar, saved, .{});
        const original = try std.json.parseFromSlice(Saved, a.gpa, bytes, .{ .allocate = .alloc_always });
        errdefer original.deinit();
        return .{ .original = original, .intent = try intent.clone(a.gpa) };
    }

    pub fn deinit(x: Advance, gpa: Allocator) void {
        x.original.deinit();
        x.intent.deinit(gpa);
    }

    pub fn finish(x: Advance, a: *App, accepted: bool) void {
        const saved = x.original.value;
        const unchanged = x.intent.generation == a.prompt_stash.generation and saved.here(a) and available(a) and empty(a);
        if (!accepted) {
            if (unchanged) {
                if (saved.install(a)) |_| return else |_| {}
            }
            prepend(a, saved) catch {
                recover(a, saved) catch {
                    _ = fail(a, "The send failed and there isn’t enough memory to recover the prompt.");
                    return;
                };
                _ = fail(a, "The send failed. Local storage is unavailable, so recover your prompt from Drafts before closing this window.");
                return;
            };
            _ = fail(a, "The send failed. Your original prompt is in Drafts.");
            return;
        }
        if (!unchanged or a.view.settings_open or a.view.write_open) return;
        switch (destination(saved.scope.chat == null, true, accepted)) {
            .stay => {},
            // The original draft still holds its project and checkout picks.
            .draft => a.view.focus_composer = true,
            .next => {
                if (x.intent.next) |id| {
                    if (eligible(a, id)) {
                        a.openChatInTab(id);
                        return;
                    }
                    _ = fail(a, "Sent, but the next chat is no longer available.");
                } else {
                    a.newTab();
                    if (a.selected != null) _ = fail(a, "Sent, but there’s no room for a new tab.");
                }
            },
        }
    }
};
