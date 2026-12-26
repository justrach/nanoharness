//! A preview request belongs to one acknowledged local turn. Only an actual
//! file edit supplies the signal to open it. The file name comes from the user.
const std = @import("std");
const builtin = @import("builtin");
const App = @import("app.zig").App;
const browser = @import("app_browser.zig");
const panels = @import("app_panels.zig");
const Editor = @import("app_file_editor.zig").Editor;
const server = @import("html_preview_server.zig");
const eql = std.mem.eql;

pub fn requestedFile(prompt: []const u8) ?[]const u8 {
    const text = std.mem.trim(u8, prompt, " \t\r\n");
    if (text.len == 0) return null;
    const last = text[text.len - 1];
    var line = text[0 .. text.len - @as(usize, @intFromBool(last == '.' or last == '!' or last == '?'))];
    // The last sentence must be a command in its own right, outside a code block.
    var i = line.len;
    while (i > 0) {
        i -= 1;
        // A line break can wrap a refusal such as "Do not\nopen poster.html".
        if (i + 1 < line.len and std.ascii.isWhitespace(line[i + 1]) and
            (line[i] == '.' or line[i] == '!' or line[i] == '?'))
        {
            line = std.mem.trimStart(u8, line[i + 1 ..], " \t\r\n");
            break;
        }
    }
    if (std.mem.indexOf(u8, text, "```") != null or std.mem.indexOf(u8, text, "~~~") != null) return null;
    var words = std.mem.tokenizeAny(u8, line, " \t");
    var verb = words.next() orelse return null;
    if (std.ascii.eqlIgnoreCase(verb, "please") or std.ascii.eqlIgnoreCase(verb, "then")) {
        verb = words.next() orelse return null;
    }
    if (!std.ascii.eqlIgnoreCase(verb, "open") and !std.ascii.eqlIgnoreCase(verb, "preview")) return null;
    const name = words.next() orelse return null;
    if (!validName(name)) return null;
    const suffix = std.mem.trim(u8, words.rest(), " \t");
    if (suffix.len != 0 and !std.ascii.eqlIgnoreCase(suffix, "in the built-in browser") and
        !std.ascii.eqlIgnoreCase(suffix, "in webkit") and !std.ascii.eqlIgnoreCase(suffix, "in codegraff")) return null;
    return name;
}

/// Tests supply an owned URL for a synthetic absolute path without a listener.
pub var testUrlForFile: ?*const fn (*App, []const u8) anyerror![]u8 = null;

pub const Request = struct {
    sent_at: f64,
    message: [128]u8 = undefined,
    message_len: usize,
    filename: [255]u8 = undefined,
    name_len: usize,
    root_id: ?u64,
    starting: bool,
    writes: usize = 0,
    refresh: bool,
};

fn project(a: *const App, chat_id: []const u8) ?[]const u8 {
    const chat = a.findChat(chat_id) orelse return null;
    const device = a.device_id orelse return null;
    if (chat.archived or !eql(u8, device, chat.device_id orelse return null)) return null;
    const space = a.findSpace(chat.space_id) orelse return null;
    if (!eql(u8, device, space.device_id orelse return null)) return null;
    const root = std.mem.trimEnd(u8, chat.cwd orelse space.path, "/\\");
    if (!std.fs.path.isAbsolute(root) or root.len <= 1) return null;
    if (a.env) |env| if (env.get("HOME")) |home| if (eql(u8, root, home)) return null;
    return root;
}

fn activePage(a: *App, chat: []const u8) ?*browser.Browser {
    const b = (a.panels.activeTab() orelse return null).browser orelse return null;
    if (!eql(u8, b.parent, chat) or !canViewSource(a, b)) return null;
    return b;
}

pub fn canViewSource(a: *App, b: *browser.Browser) bool {
    if (!b.isLocalPreview() or !eql(u8, a.selected orelse return false, b.parent)) return false;
    const root = project(a, b.parent) orelse return false;
    const path = b.design_path orelse return false;
    return validName(std.fs.path.basename(path)) and eql(u8, root, std.fs.path.dirname(path) orelse return false);
}

fn localEditor(a: *App, e: *Editor, chat: []const u8) bool {
    return e.matchesCurrent(a) and eql(u8, e.target.chatId orelse return false, chat) and
        eql(u8, e.target.targetDeviceId orelse return false, a.device_id orelse return false) and
        validName(e.path) and project(a, chat) != null;
}

fn activeSource(a: *App, chat: []const u8) ?*Editor {
    const e = (a.panels.activeTab() orelse return null).editor orelse return null;
    if (!localEditor(a, e, chat)) return null;
    const tab = a.panels.tabs.items[a.panels.active];
    if (tab.browser) |b| {
        if (!canViewSource(a, b) or !eql(u8, std.fs.path.basename(b.design_path.?), e.path)) return null;
    }
    return e;
}

fn editorSlot(a: *App, chat: []const u8, name: []const u8) ?usize {
    for (a.panels.tabs.items, 0..) |t, i| {
        if (t.kind != .file or !eql(u8, t.path, name)) continue;
        if (localEditor(a, t.editor orelse continue, chat)) return i;
    }
    return null;
}

fn switchToPage(a: *App, i: usize) void {
    const tab = &a.panels.tabs.items[i];
    const e = tab.editor.?;
    e.focused = false;
    e.focus = false;
    tab.kind = .browser;
    a.panels.host_open = true;
    a.view.strip.focused = .host;
    panels.showTab(a, i);
}

/// Called after the pending browser's owner is rechecked, before inserting
/// a new tab. Retain the original editor, including its selection and undo.
pub fn attachToEditor(a: *App, b: *browser.Browser) bool {
    if (!canViewSource(a, b)) {
        b.destroy();
        return true;
    }
    const i = editorSlot(a, b.parent, std.fs.path.basename(b.design_path.?)) orelse return false;
    const tab = &a.panels.tabs.items[i];
    const e = tab.editor.?;
    if (e.dirty() or e.composing or e.conflict) {
        b.destroy();
        return true;
    }
    if (tab.browser) |old| old.destroy();
    tab.browser = b;
    switchToPage(a, i);
    return true;
}

fn validName(name: []const u8) bool {
    if (name.len == 0 or name.len > 255 or name[0] == '.' or !@import("view_file_render.zig").isHtml(name)) return false;
    for (name) |ch| if (!std.ascii.isAlphanumeric(ch) and ch != '-' and ch != '_' and ch != '.') return false;
    return true;
}

fn matchesFile(path: []const u8, root: []const u8, name: []const u8) bool {
    if (eql(u8, path, name)) return true;
    if (std.mem.startsWith(u8, path, "./")) return eql(u8, path[2..], name);
    return eql(u8, std.fs.path.dirname(path) orelse return false, root) and eql(u8, std.fs.path.basename(path), name);
}

/// Decode links once. Never infer the file from a label or resolve traversal.
pub fn referenceName(a: *App, chat: []const u8, url: []const u8, buf: *[@import("artifact_links.zig").max_path]u8) ?[]const u8 {
    if (!eql(u8, a.selected orelse return null, chat)) return null;
    const root = project(a, chat) orelse return null;
    const path = @import("artifact_links.zig").localPath(url, buf) catch return null;
    const name = std.fs.path.basename(path);
    if (!validName(name) or !matchesFile(path, root, name)) return null;
    return name;
}

pub fn accepted(send: *const @import("app_send_feedback.zig").Pending) void {
    const a = send.app;
    const chat = send.chat;
    const message = send.message;
    const p = &a.previews;
    p.design = null;
    if (message.len == 0 or message.len > 128 or p.remote) return;
    // A snapshot can win the race with the first acknowledgment. Do not
    // reinterpret its completed writes as new edits on the next count update.
    if (send.first_in_chat) {
        const entries = a.transcript.entries.items;
        var i = entries.len;
        while (i != 0 and entries[i - 1].role != .user) i -= 1;
        if (i != 0 and eql(u8, entries[i - 1].id, message)) {
            for (entries[i..]) |entry| for (entry.parts.items) |part| {
                if (part.kind == .tool and part.resolved and (part.tool == .writeFile or part.tool == .editFile)) return;
            };
        }
    }
    const explicit = requestedFile(send.part.text.items);
    // Hiding the host keeps its active tab. Remember that file for
    // invalidation only. updateDesign checks visibility at write time.
    const name = explicit orelse if (activeSource(a, chat)) |e| e.path else std.fs.path.basename((activePage(a, chat) orelse return).design_path.?);
    if (name.len > 255) return;
    // CreateChat, the first doc snapshot and the Run acknowledgment race.
    // No filesystem operation is allowed until the local owner is known.
    const root = project(a, chat);
    if (root == null and (!send.first_in_chat or a.findChat(chat) != null)) return;
    var request: Request = .{
        .sent_at = send.submitted_at,
        .message_len = message.len,
        .name_len = name.len,
        .root_id = if (root) |dir| std.hash.Wyhash.hash(0, dir) else null,
        .starting = send.first_in_chat,
        .refresh = explicit == null,
    };
    @memcpy(request.message[0..message.len], message);
    @memcpy(request.filename[0..name.len], name);
    p.design = request;
}

fn urlForFile(a: *App, path: []const u8) ![]u8 {
    if (builtin.is_test) if (testUrlForFile) |resolve| return resolve(a, path);
    // Check the final file itself before making a grant for its directory.
    const stat = try std.Io.Dir.cwd().statFile(a.io, path, .{ .follow_symlinks = false });
    if (stat.kind != .file) return error.NotRegularFile;
    return server.globalUrlForFile(a.gpa, a.io, path);
}

/// All three entry points (prompt, link and editor) share file identity and
/// tab reuse. The editor checkout id is opaque and is never a directory.
pub fn open(a: *App, chat: []const u8, name: []const u8) void {
    _ = show(a, chat, name, .open);
}

fn show(a: *App, chat: []const u8, name: []const u8, intent: enum { open, refresh, from_source }) bool {
    if (!validName(name) or !eql(u8, a.selected orelse return false, chat) or
        a.panels.pending_browser != null or browser.sourceOwner(a, chat) == null) return false;
    const root = project(a, chat) orelse return false;
    const path = std.fs.path.join(a.gpa, &.{ root, name }) catch return false;
    defer a.gpa.free(path);
    const current = if (a.panels.host_open) activePage(a, chat) else null;
    if (intent == .refresh and (current == null or !eql(u8, current.?.design_path.?, path))) return false;
    const slot = editorSlot(a, chat, name);
    if (slot) |i| {
        const e = a.panels.tabs.items[i].editor.?;
        if (e.dirty() or e.composing or e.conflict) {
            a.setCalmNotice("Save the file before previewing your changes.");
            return false;
        }
        // A clean mode switch reuses the same validated page and grant.
        // The tab's show handler reloads only a page invalidated by a write.
        if (intent == .from_source) if (a.panels.tabs.items[i].browser) |b| {
            if (canViewSource(a, b) and eql(u8, b.design_path.?, path)) {
                switchToPage(a, i);
                return true;
            }
        };
    }
    const url = urlForFile(a, path) catch {
        a.setNotice("Couldn't preview the HTML file. Check that the file exists in the project folder.");
        return false;
    };
    defer a.gpa.free(url);
    if (intent == .refresh) {
        if (!eql(u8, current.?.url, url)) return false;
        current.?.reload();
        return true;
    }
    if (slot) |i| if (a.panels.tabs.items[i].browser) |b| {
        if (canViewSource(a, b) and eql(u8, b.design_path.?, path) and eql(u8, b.url, url)) {
            b.reload();
            switchToPage(a, i);
            return true;
        }
    };
    browser.openPreview(a, chat, url, name);
    const b = a.panels.pending_browser orelse (a.panels.activeTab() orelse return false).browser orelse return false;
    if (!eql(u8, b.parent, chat) or !eql(u8, b.url, url)) return false;
    if (b.design_path) |old| a.gpa.free(old);
    b.design_path = a.gpa.dupe(u8, path) catch null;
    return b.design_path != null;
}

/// Consume the editor action even if the user needs to save first. Do not
/// replace the buffer with an older on-disk preview.
pub fn previewEditor(a: *App, editor: *Editor) bool {
    const chat = editor.target.chatId orelse return false;
    if (!localEditor(a, editor, chat)) return false;
    if (!a.panels.host_open or activeSource(a, chat) != editor or editor.loading or !editor.editable) return true;
    _ = show(a, chat, editor.path, .from_source);
    return true;
}

pub fn viewSource(a: *App, b: *browser.Browser) void {
    if (!canViewSource(a, b)) return;
    const name = std.fs.path.basename(b.design_path.?);
    @import("app_files.zig").openFile(a, name);
    const e = (a.panels.activeTab() orelse return).editor orelse return;
    if (e.matchesCurrent(a) and eql(u8, e.path, name)) {
        e.preview = false;
        e.focus = true;
    }
}

/// Invalidate only the matching chat's two surfaces. Off-screen views
/// consume the invalidation on their next explicit visit, with no read,
/// grant, navigation or change of focus while the user looks elsewhere.
fn updateDesign(a: *App, chat: []const u8, name: []const u8, refresh: bool) bool {
    if (a.panels.pending_browser != null or browser.sourceOwner(a, chat) == null) return false;
    const slot = editorSlot(a, chat, name);
    const protected = if (slot) |i| blk: {
        const e = a.panels.tabs.items[i].editor.?;
        break :blk e.dirty() or e.composing or e.conflict;
    } else false;
    if (!refresh and !protected) {
        if (!show(a, chat, name, .open)) return false;
        for (a.panels.tabs.items) |tab| {
            const e = tab.editor orelse continue;
            if (localEditor(a, e, chat) and eql(u8, e.path, name)) e.diskChanged(false);
        }
        return true;
    }
    for (a.panels.tabs.items, 0..) |tab, i| {
        const shown = a.panels.host_open and a.panels.active == i;
        if (tab.browser) |b| {
            if (!canViewSource(a, b) or !eql(u8, std.fs.path.basename(b.design_path.?), name)) continue;
            if (shown and tab.kind == .browser) {
                if (!show(a, chat, name, .refresh)) return false;
            } else b.design_stale = true;
        } else if (slot == null or slot.? != i) continue;
        if (tab.editor) |e| if (localEditor(a, e, chat) and eql(u8, e.path, name)) {
            e.diskChanged(shown and tab.kind == .file);
        };
        return true;
    }
    return false;
}

pub fn onTranscriptFrame(a: *App, was_reset: bool) void {
    const p = &a.previews;
    var req = p.design orelse return;
    if (a.engine.state != .connected or p.remote or a.now < req.sent_at or a.now - req.sent_at >= 600) {
        p.design = null;
        return;
    }
    const chat = a.selected orelse return;
    if (!eql(u8, chat, p.chat_id orelse return)) return;
    const entries = a.transcript.entries.items;
    var i = entries.len;
    while (i != 0 and entries[i - 1].role != .user) i -= 1;
    const ours = i != 0 and eql(u8, entries[i - 1].id, req.message[0..req.message_len]);
    if (was_reset) {
        // Only opening snapshots of a new chat can precede its first write.
        // Never treat a completed edit from history as a live result.
        if (!req.starting or (entries.len != 0 and !ours)) {
            p.design = null;
            return;
        }
        for (entries[i..]) |entry| for (entry.parts.items) |part| {
            if (part.kind == .tool and part.resolved and (part.tool == .writeFile or part.tool == .editFile)) {
                p.design = null;
                return;
            }
        };
        return;
    }
    if (!ours) return;
    const root = project(a, chat) orelse return;
    const root_id = std.hash.Wyhash.hash(0, root);
    if (req.root_id != null and req.root_id.? != root_id) {
        p.design = null;
        return;
    }
    req.root_id = root_id;
    req.starting = false;
    const name = req.filename[0..req.name_len];
    var writes: usize = 0;
    for (entries[i..]) |entry| {
        if (entry.role != .assistant or entry.status == .aborted) continue;
        for (entry.parts.items) |part| {
            if (part.kind != .tool or !part.resolved or part.is_error or
                (part.tool != .writeFile and part.tool != .editFile)) continue;
            if (matchesFile(part.path, root, name)) writes += 1;
        }
    }
    if (writes > req.writes) {
        p.design = null;
        if (!updateDesign(a, chat, name, req.refresh)) return;
        // Further edits can update the retained views, never open them again.
        req.refresh = true;
        req.writes = writes;
    }
    p.design = req;
}

test {
    _ = @import("tests_design_preview.zig");
}
