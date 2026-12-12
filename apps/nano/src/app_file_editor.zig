//! Conversation-owned workspace text editors. Every write uses the original
//! checkout/content fences and captured remote target; navigation never retargets it.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const rpc = @import("rpc.zig");
const Allocator = std.mem.Allocator;
pub const limit = 1024 * 1024;
const autosave_delay = 0.75;
test {
    _ = @import("tests_file_editor.zig");
}
pub const Target = struct {
    chatId: ?[]const u8 = null,
    spaceId: ?[]const u8 = null,
    checkoutPath: ?[]const u8 = null,
    targetDeviceId: ?[]const u8 = null,
};
const Snapshot = struct { text: []u8, revision: u64 };
const preview = @import("file_preview.zig");

/// A picture file's bytes, read in chunks through `ReadWorkspaceImage`
/// from the checkout the text read saw. Nothing else reads them.
pub const Picture = struct {
    status: enum { idle, loading, ready, failed } = .idle,
    /// Base64 as it arrives, until the last chunk.
    encoded: std.ArrayList(u8) = .empty,
    /// The decoded file; frames borrow it, so it is retired, never freed
    /// in place.
    bytes: []u8 = &.{},
    /// The first chunk's content hash, which every continuation names.
    hash: []u8 = &.{},
    offset: u64 = 0,
    chunks: usize = 0,
    request: ?u64 = null,
    /// Bumped by each load: part of the picture's key, so a reload decodes
    /// what's on disk now, not the last frame's picture.
    generation: u64 = 0,
};

pub const Editor = struct {
    app: *App,
    target: Target,
    path: []u8,
    id: u64,
    origin: @import("tab_history.zig").Identity,
    buffer: ui.TextBuffer = .{ .document_undo = .{} },
    baseline: []u8 = &.{},
    checkout: []u8 = &.{},
    hash: []u8 = &.{},
    encoding: []const u8 = "utf8",
    ending: []const u8 = "lf",
    loading: bool = true,
    editable: bool = false,
    conflict: bool = false,
    error_text: ?[]u8 = null,
    revision: u64 = 0,
    saved_revision: u64 = 0,
    read_id: ?u64 = null,
    save_id: ?u64 = null,
    pending: ?Snapshot = null,
    autosave_at: ?f64 = null,
    composing: bool = false,
    field: u64 = 0,
    focus: bool = false,
    focused: bool = false,
    preview: bool = false,
    source_first_on_read: bool = false,
    caret_position: CaretPosition = .{},
    syntax: @import("editor_syntax.zig").Cache = .{},
    definition_note: ?[]const u8 = null,
    vim: bool = false,
    search: @import("editor_tools.zig").Search = .{},
    live: bool = false,
    check_at: ?f64 = null,
    analysis: @import("editor_lsp.zig").Analysis = .{},
    hover_at: ?usize = null,
    /// What the pane shows (`file_preview.route`): the editor only for text.
    surface: preview.Route = .text,
    /// The file's size as the last read gave it.
    size: u64 = 0,
    /// Why a file that isn't read is shown as unavailable.
    unavailable: []const u8 = "",
    picture: Picture = .{},

    pub fn create(a: *App, path: []const u8) !*Editor {
        if (!validPath(path)) return error.InvalidWorkspacePath;
        const e = try a.gpa.create(Editor);
        errdefer a.gpa.destroy(e);
        const owned_path = try a.gpa.dupe(u8, path);
        errdefer a.gpa.free(owned_path);
        e.* = .{ .app = a, .path = owned_path, .target = .{}, .id = a.panels.bumpShown(), .origin = a.tabs.identities.items[a.tabs.active] };
        if (a.selected) |chat| {
            const metadata = a.findChat(chat) orelse return error.MissingFileOwner;
            e.target.chatId = try a.gpa.dupe(u8, chat);
            errdefer a.gpa.free(e.target.chatId.?);
            if (metadata.device_id) |host| e.target.targetDeviceId = try a.gpa.dupe(u8, host);
        } else {
            const space = a.newChatSpace() orelse return error.MissingFileOwner;
            e.target.spaceId = try a.gpa.dupe(u8, space.id);
            errdefer a.gpa.free(e.target.spaceId.?);
            e.target.checkoutPath = try a.gpa.dupe(u8, space.path);
            errdefer a.gpa.free(e.target.checkoutPath.?);
            if (a.draftDevice()) |host| e.target.targetDeviceId = try a.gpa.dupe(u8, host);
        }
        if (a.tabs.layout()) |layout| e.origin.pane = layout.identities[layout.focus];
        e.preview = std.mem.endsWith(u8, path, ".md") or std.mem.endsWith(u8, path, ".markdown");
        e.source_first_on_read = e.preview and a.settings.uiMode() == .editor;
        return e;
    }
    pub fn destroy(e: *Editor) void {
        const a = e.app;
        e.cancelDefinition();
        e.releaseServer();
        if (!a.engine.stopping.load(.acquire)) {
            if (e.read_id) |id| a.engine.cancel(id);
            if (e.save_id) |id| a.engine.cancel(id);
        }
        e.resetPicture();
        e.search.deinit();
        if (e.pending) |pending| a.gpa.free(pending.text);
        e.syntax.deinit(a.gpa);
        @import("text_buffer.zig").deinit(&e.buffer);
        a.gpa.free(e.path);
        a.gpa.free(e.baseline);
        a.gpa.free(e.checkout);
        a.gpa.free(e.hash);
        if (e.error_text) |text| a.gpa.free(text);
        inline for (.{ "chatId", "spaceId", "checkoutPath", "targetDeviceId" }) |field| if (@field(e.target, field)) |text| a.gpa.free(text);
        a.gpa.destroy(e);
    }
    fn originIsCurrent(e: *const Editor) bool {
        const a = e.app;
        const identity = a.tabs.identities.items[a.tabs.active];
        const pane = if (a.tabs.layout()) |layout| layout.identities[layout.focus] else identity.pane;
        return identity.workspace == e.origin.workspace and pane == e.origin.pane;
    }
    pub fn belongsTo(e: *const Editor, chat: ?[]const u8) bool {
        // A draft may become a conversation after its editor was opened.
        // Its captured space target remains valid, and its pane identity
        // keeps the surface visible without replacing that new conversation.
        return if (e.target.chatId) |owner| same(owner, chat) else e.originIsCurrent();
    }
    pub fn matchesCurrent(e: *const Editor, a: *const App) bool {
        return same(e.target.chatId, a.selected) and (e.target.chatId != null or e.originIsCurrent());
    }
    pub fn dirty(e: *const Editor) bool {
        return e.pending != null or e.revision != e.saved_revision or !std.mem.eql(u8, e.baseline, e.buffer.text());
    }
    pub fn changed(e: *Editor) void {
        e.invalidateCaretPosition();
        e.revision +%= 1;
        e.armAutosave();
        e.app.redraw();
    }
    pub fn invalidateCaretPosition(e: *Editor) void {
        e.cancelDefinition();
        e.analysis = .{};
        e.check_at = if (e.live) e.app.now + 0.65 else null;
        e.search.match = null;
        e.caret_position = .{};
    }
    pub fn canDefine(e: *Editor) bool {
        const me = e.app.device_id orelse return false;
        const host = e.target.targetDeviceId orelse return false;
        return e.app.settings.uiMode() == .editor and e.editable and !e.preview and !e.loading and
            me.len != 0 and std.mem.eql(u8, me, host) and @import("editor_lsp.zig").supported(e.path);
    }
    pub fn cancelDefinition(e: *Editor) void {
        if (e.app.definition_job) |job| if (job.editor == e) {
            job.editor = null;
        };
        e.definition_note = null;
        e.hover_at = null;
    }
    pub fn releaseServer(e: *Editor) void {
        const a = e.app;
        if (a.editor_server_owner != e) return;
        a.editor_server.close(a.io);
        a.editor_server_owner = null;
    }
    pub fn liveTick(e: *Editor, c: *ui.Context) void {
        if (!e.live or !e.canDefine() or e.composing or e.app.panels.file_close.intent != null) return;
        const at = e.check_at orelse return;
        if (at > c.time) return c.frameIn(@floatCast(at - c.time));
        if (e.app.definition_job != null) return c.frameIn(0.1);
        e.check_at = null;
        DefinitionJob.start(e, e.caret_position.byte, .diagnostics) catch {
            e.definition_note = "Cannot check · retry live checks";
        };
    }
    pub fn define(e: *Editor, caret: usize) void {
        e.lookup(caret, .definition);
    }
    pub fn lookup(e: *Editor, caret: usize, kind: DefinitionJob.Kind) void {
        if (!e.canDefine() or e.composing) return;
        if (e.app.definition_job) |job| {
            if (job.editor != e or job.kind != kind) e.definition_note = "Busy · try again";
            return;
        }
        e.hover_at = null;
        DefinitionJob.start(e, caret, kind) catch {
            e.definition_note = "Could not start lookup · retry F12";
        };
    }
    pub fn caretPosition(e: *Editor, caret: usize) CaretPosition {
        e.caret_position = e.caret_position.move(e.buffer.text(), caret);
        return e.caret_position;
    }
    pub fn armAutosave(e: *Editor) void {
        e.autosave_at = if (e.app.settings.get(.files_autosave_enabled) and e.editable and !e.composing and !e.conflict)
            e.app.now + autosave_delay
        else
            null;
    }
    fn errorMessage(e: *Editor, message: ?[]const u8) void {
        if (e.error_text) |old| e.app.retireSlice(old);
        e.error_text = if (message) |text| e.app.gpa.dupe(u8, text) catch null else null;
    }
    pub fn read(e: *Editor) void {
        if (e.read_id != null or e.pending != null or e.dirty()) return;
        e.loading = true;
        e.errorMessage(null);
        // Reload reads the picture again too, after the file.
        e.resetPicture();
        e.read_id = e.app.engine.mux.next_id;
        e.read_id = e.app.send_(@import("requests.zig").readWorkspaceFile(.{ .chatId = e.target.chatId, .spaceId = e.target.spaceId, .checkoutPath = e.target.checkoutPath, .targetDeviceId = e.target.targetDeviceId, .path = e.path }), .of(Editor, e, onRead));
    }
    fn onRead(e: *Editor, id: u64, reply: rpc.Reply) void {
        if (id != 0 and e.read_id != id) return;
        e.read_id = null;
        e.loading = false;
        switch (reply) {
            .ok => |value| e.acceptRead(value) catch e.errorMessage("Could not retain file contents"),
            .err => |why| {
                e.errorMessage(why);
                // Nothing shown yet, or not text: the pane says why, in
                // place of an empty editor. Text already on screen stays
                // under the error.
                if (e.surface != .text or e.checkout.len == 0) {
                    e.editable = false;
                    e.surface = .unavailable;
                    e.unavailable = "";
                }
            },
            else => return,
        }
        e.app.redraw();
    }
    fn acceptRead(e: *Editor, value: std.json.Value) !void {
        if (e.dirty()) return e.errorMessage("File refresh did not replace unsaved edits");
        e.editable = false;
        if (value != .object) return e.errorMessage("Invalid file read response");
        const returned_path = str(value, "path") orelse return e.errorMessage("Missing file path in read response");
        if (!std.mem.eql(u8, returned_path, e.path)) return e.errorMessage("File read returned a different path");
        const size_value = value.object.get("size");
        e.size = if (size_value) |v| (if (v == .integer and v.integer >= 0) @intCast(v.integer) else 0) else 0;
        const read_only = str(value, "readOnlyReason");
        const surface = preview.route(e.path, str(value, "text") != null, read_only, e.size);
        if (surface != .text) return e.acceptPreview(value, surface, read_only);
        e.surface = .text;
        const text = str(value, "text") orelse {
            e.editable = false;
            return e.errorMessage(read_only orelse "This file cannot be shown as text");
        };
        const baseline = try e.app.gpa.dupe(u8, text);
        e.app.gpa.free(e.baseline);
        e.baseline = baseline;
        e.buffer.set(text);
        e.invalidateCaretPosition();
        const checkout = try e.app.gpa.dupe(u8, str(value, "checkoutId") orelse "");
        e.app.gpa.free(e.checkout);
        e.checkout = checkout;
        const hash = try e.app.gpa.dupe(u8, str(value, "contentHash") orelse "");
        e.app.gpa.free(e.hash);
        e.hash = hash;
        const encoding = str(value, "encoding") orelse "unsupported";
        const ending = str(value, "lineEnding") orelse "mixed";
        e.encoding = if (std.mem.eql(u8, encoding, "utf8Bom")) "utf8Bom" else "utf8";
        e.ending = if (std.mem.eql(u8, ending, "crlf")) "crlf" else "lf";
        const writable_encoding = std.mem.eql(u8, encoding, "utf8") or std.mem.eql(u8, encoding, "utf8Bom");
        const writable_ending = std.mem.eql(u8, ending, "lf") or std.mem.eql(u8, ending, "crlf") or std.mem.eql(u8, ending, "none");
        const reason = value.object.get("readOnlyReason");
        const size = value.object.get("size");
        const within_limit = if (size) |v| v == .integer and v.integer >= 0 and v.integer <= limit else false;
        const truncated = value.object.get("truncated");
        e.editable = e.checkout.len > 0 and e.hash.len > 0 and writable_encoding and writable_ending and within_limit and
            !(if (truncated) |v| v != .bool or v.bool else true) and (reason == null or reason.? == .null) and
            validText(text, e.encoding, e.ending);
        // Choose a default only for a new editor, never on reload or a mode
        // switch that would overwrite the person's Source/Preview choice.
        if (e.source_first_on_read and e.editable and e.app.settings.uiMode() == .editor) e.preview = false;
        e.source_first_on_read = false;
        e.conflict = false;
        e.revision = 0;
        e.saved_revision = 0;
        e.errorMessage(if (e.editable) null else str(value, "readOnlyReason") orelse "Read-only file: missing writable snapshot authority");
    }
    /// A file that isn't text: no editor, no text, nothing to save. A
    /// picture is read next, from the checkout this read came from.
    fn acceptPreview(e: *Editor, value: std.json.Value, surface: preview.Route, reason: ?[]const u8) !void {
        const gpa = e.app.gpa;
        const checkout = try gpa.dupe(u8, str(value, "checkoutId") orelse "");
        gpa.free(e.checkout);
        e.checkout = checkout;
        gpa.free(e.baseline);
        e.baseline = &.{};
        e.buffer.set("");
        e.invalidateCaretPosition();
        e.source_first_on_read = false;
        gpa.free(e.hash);
        e.hash = &.{};
        e.editable = false;
        e.conflict = false;
        e.revision = 0;
        e.saved_revision = 0;
        e.autosave_at = null;
        e.surface = surface;
        e.unavailable = preview.unavailableMessage(reason);
        e.errorMessage(null);
        if (surface == .image) e.loadPicture() else e.resetPicture();
    }
    /// Drops the picture and any chunk still coming.
    fn resetPicture(e: *Editor) void {
        const a = e.app;
        const p = &e.picture;
        if (p.request) |id| if (!a.engine.stopping.load(.acquire)) a.engine.cancel(id);
        p.request = null;
        p.encoded.clearAndFree(a.gpa);
        a.retireSlice(p.bytes);
        p.bytes = &.{};
        a.gpa.free(p.hash);
        p.hash = &.{};
        p.offset = 0;
        p.chunks = 0;
        p.status = .idle;
    }
    fn loadPicture(e: *Editor) void {
        e.resetPicture();
        e.picture.generation +%= 1;
        if (e.checkout.len == 0) return e.pictureFailed("The workspace didn't say which checkout this file is in.");
        e.picture.status = .loading;
        e.nextPictureChunk();
    }
    fn nextPictureChunk(e: *Editor) void {
        const p = &e.picture;
        p.request = e.app.engine.mux.next_id;
        p.request = e.app.send_(@import("requests.zig").readWorkspaceImage(.{
            .chatId = e.target.chatId,
            .spaceId = e.target.spaceId,
            .checkoutPath = e.target.checkoutPath,
            .targetDeviceId = e.target.targetDeviceId,
            .path = e.path,
            .expectedCheckoutId = e.checkout,
            .offset = p.offset,
            .expectedContentHash = if (p.offset > 0) p.hash else null,
        }), .of(Editor, e, onPictureChunk));
        // A send that fails without calling back still ends the load.
        if (p.request == null and p.status == .loading) e.pictureFailed("Couldn't ask the workspace for this image.");
    }
    fn pictureFailed(e: *Editor, why: []const u8) void {
        const p = &e.picture;
        p.request = null;
        p.status = .failed;
        p.encoded.clearAndFree(e.app.gpa);
        e.errorMessage(why);
        e.app.redraw();
    }
    fn onPictureChunk(e: *Editor, id: u64, reply: rpc.Reply) void {
        const p = &e.picture;
        if (p.status != .loading or (id != 0 and p.request != id)) return;
        p.request = null;
        const value = switch (reply) {
            .ok => |v| v,
            .err => |why| return e.pictureFailed(why),
            else => return e.pictureFailed("The image read ended before its data arrived."),
        };
        const bad = "The workspace sent an image this pane can't read.";
        if (value != .object) return e.pictureFailed(bad);
        const o = value.object;
        const data = str(value, "data") orelse return e.pictureFailed(bad);
        const mime = str(value, "mimeType") orelse return e.pictureFailed(bad);
        const hash = str(value, "contentHash") orelse return e.pictureFailed(bad);
        const done = o.get("done") orelse return e.pictureFailed(bad);
        if (done != .bool or !std.mem.startsWith(u8, mime, "image/") or hash.len == 0) return e.pictureFailed(bad);
        if (str(value, "checkoutId")) |checkout| if (!std.mem.eql(u8, checkout, e.checkout)) return e.pictureFailed("The workspace changed while this image loaded. Reload to see it now.");
        if (p.offset == 0) {
            const owned = e.app.gpa.dupe(u8, hash) catch return e.pictureFailed("Not enough memory to show this image.");
            e.app.gpa.free(p.hash);
            p.hash = owned;
        } else if (!std.mem.eql(u8, hash, p.hash)) return e.pictureFailed("The image changed while it loaded. Reload to see it now.");
        const max_encoded = std.base64.standard.Encoder.calcSize(preview.max_image_bytes);
        if (p.chunks >= preview.max_image_chunks or p.encoded.items.len + data.len > max_encoded) return e.pictureFailed("This image is larger than the preview limit.");
        p.chunks += 1;
        p.encoded.appendSlice(e.app.gpa, data) catch return e.pictureFailed("Not enough memory to show this image.");
        if (!done.bool) {
            const next = o.get("nextOffset") orelse return e.pictureFailed(bad);
            if (next != .integer or next.integer <= 0 or @as(u64, @intCast(next.integer)) <= p.offset) return e.pictureFailed(bad);
            p.offset = @intCast(next.integer);
            return e.nextPictureChunk();
        }
        const decoder = std.base64.standard.Decoder;
        const size = decoder.calcSizeForSlice(p.encoded.items) catch return e.pictureFailed(bad);
        if (size > preview.max_image_bytes) return e.pictureFailed("This image is larger than the preview limit.");
        const bytes = e.app.gpa.alloc(u8, size) catch return e.pictureFailed("Not enough memory to show this image.");
        decoder.decode(bytes, p.encoded.items) catch {
            e.app.gpa.free(bytes);
            return e.pictureFailed(bad);
        };
        p.encoded.clearAndFree(e.app.gpa);
        e.app.retireSlice(p.bytes);
        p.bytes = bytes;
        e.size = size;
        p.status = .ready;
        e.errorMessage(null);
        e.app.redraw();
    }
    pub fn save(e: *Editor) bool {
        if (!e.editable or e.loading or e.pending != null or e.conflict or e.composing or !e.dirty()) return false;
        e.autosave_at = null;
        if (!validText(e.buffer.text(), e.encoding, e.ending)) {
            e.errorMessage("File exceeds the editable limit or contains unsupported text");
            e.app.redraw();
            return false;
        }
        const text = e.app.gpa.dupe(u8, e.buffer.text()) catch {
            e.errorMessage("Could not prepare the save; unsaved text retained");
            e.app.redraw();
            return false;
        };
        e.pending = .{ .text = text, .revision = e.revision };
        e.errorMessage(null);
        e.save_id = e.app.engine.mux.next_id;
        e.save_id = e.app.send_(@import("requests.zig").writeWorkspaceFile(.{
            .chatId = e.target.chatId,
            .spaceId = e.target.spaceId,
            .checkoutPath = e.target.checkoutPath,
            .targetDeviceId = e.target.targetDeviceId,
            .path = e.path,
            .text = text,
            .expectedCheckoutId = e.checkout,
            .expectedContentHash = e.hash,
            .encoding = e.encoding,
            .lineEnding = e.ending,
        }), .of(Editor, e, onSave));
        // Request construction can fail without calling the reply handler.
        if (e.save_id == null and e.pending != null) onSave(e, 0, .{ .err = "Could not send the save; unsaved text retained" });
        e.app.redraw();
        return true;
    }
    fn onSave(e: *Editor, id: u64, reply: rpc.Reply) void {
        if (id != 0 and e.save_id != id) return;
        const pending = e.pending orelse return;
        e.pending = null;
        e.save_id = null;
        var written = false;
        defer if (!written) e.app.gpa.free(pending.text);
        switch (reply) {
            .ok => |value| {
                if (std.mem.eql(u8, str(value, "status") orelse "", "written")) {
                    const file = if (value == .object) value.object.get("file") else null;
                    if (file) |f| {
                        const path = str(f, "path") orelse "";
                        const hash = str(f, "contentHash") orelse "";
                        if (std.mem.eql(u8, path, e.path) and hash.len > 0) {
                            if (e.app.gpa.dupe(u8, hash)) |owned_hash| {
                                e.app.gpa.free(e.baseline);
                                e.baseline = pending.text;
                                e.app.gpa.free(e.hash);
                                e.hash = owned_hash;
                                e.saved_revision = pending.revision;
                                written = true;
                            } else |_| {}
                        }
                    }
                    if (!written) e.errorMessage("Invalid save acknowledgement; unsaved text retained");
                } else if (std.mem.eql(u8, str(value, "status") orelse "", "conflict")) {
                    e.conflict = true;
                    e.errorMessage("File changed on disk. Edits retained; reload only after explicitly discarding them.");
                } else e.errorMessage("Save was not acknowledged; unsaved text retained");
            },
            .err => |why| e.errorMessage(why),
            else => e.errorMessage("Save was not acknowledged; unsaved text retained"),
        }
        // baseline is the acknowledged snapshot, never whatever is typed now.
        // A later edit or failed/conflicting write must continue to block exit.
        if (written) {
            continueExit(e.app);
        } else {
            // Surface the error and keep the edits. Do not retry a failed or
            // conflicting write until another explicit edit or manual save.
            e.autosave_at = null;
        }
        e.app.redraw();
    }
    pub fn discard(e: *Editor) void {
        if (e.pending != null) return;
        e.autosave_at = null;
        e.composing = false;
        e.buffer.set(e.baseline);
        e.invalidateCaretPosition();
        e.revision +%= 1;
        e.saved_revision = e.revision;
        e.errorMessage(null);
    }
};

/// Logical (not word-wrapped) position. Columns count Unicode scalar
/// values, as the field's left/right caret movement does, not UTF-8 bytes.
const CaretPosition = struct {
    byte: usize = 0,
    line: usize = 1,
    column: usize = 1,

    /// Within the same text, walk only the distance the caret moved. Going
    /// backward across a newline also needs the start of the destination line.
    fn move(old: CaretPosition, text: []const u8, caret: usize) CaretPosition {
        var to = @min(caret, text.len);
        while (to > 0 and to < text.len and !scalarStart(text[to])) to -= 1;
        var pos = old;
        pos.byte = to;
        if (to >= old.byte) {
            for (text[old.byte..to]) |b| {
                if (b == '\n') {
                    pos.line += 1;
                    pos.column = 1;
                } else if (scalarStart(b)) pos.column += 1;
            }
        } else {
            const crossed = text[to..old.byte];
            const lines = std.mem.count(u8, crossed, "\n");
            pos.line -= lines;
            if (lines == 0) {
                pos.column -= scalarCount(crossed);
            } else {
                const start = if (std.mem.lastIndexOfScalar(u8, text[0..to], '\n')) |lf| lf + 1 else 0;
                pos.column = 1 + scalarCount(text[start..to]);
            }
        }
        return pos;
    }

    fn scalarStart(b: u8) bool {
        return b & 0xc0 != 0x80;
    }

    fn scalarCount(text: []const u8) usize {
        var count: usize = 0;
        for (text) |b| if (scalarStart(b)) {
            count += 1;
        };
        return count;
    }
};

test "editor mode logical caret counts Unicode scalars and newlines in both directions" {
    const text = "é😀\n字\n";
    var pos = (CaretPosition{}).move(text, text.len);
    try std.testing.expectEqual(CaretPosition{ .byte = text.len, .line = 3 }, pos);
    pos = pos.move(text, "é😀".len);
    try std.testing.expectEqual(CaretPosition{ .byte = 6, .column = 3 }, pos);
    pos = pos.move(text, "é".len);
    try std.testing.expectEqual(CaretPosition{ .byte = 2, .column = 2 }, pos);
    pos = pos.move(text, "é😀\n字".len);
    try std.testing.expectEqual(CaretPosition{ .byte = 10, .line = 2, .column = 2 }, pos);
}

/// Only live workspace editors can schedule writes. Navigation may park an
/// editor, but never changes its capture of the file, checkout, or device.
pub fn tick(a: *App, now: f64) ?f64 {
    const enabled = a.settings.get(.files_autosave_enabled);
    var next: ?f64 = null;
    if (a.editor_server_owner) |owner| {
        const tab = a.panels.activeTab();
        if (now >= a.editor_server.expires or !a.panels.host_open or tab == null or tab.?.editor != owner or !owner.live or !owner.canDefine()) {
            owner.releaseServer();
        } else next = a.editor_server.expires;
    }
    for (a.panels.tabs.items) |tab| if (tab.editor) |e| {
        if (!enabled) {
            e.autosave_at = null;
            continue;
        }
        // Opt-in affects edits made while it is enabled, not older dirty
        // buffers that a person may have deliberately left unsaved.
        const deadline = e.autosave_at orelse continue;
        if (e.composing) continue;
        // An in-flight write must acknowledge its hash first. A close or
        // reload dialog must keep its explicit Save/Discard/Cancel choice.
        if (e.pending != null or a.panels.file_close.intent != null) continue;
        if (deadline > now) {
            next = if (next) |n| @min(n, deadline) else deadline;
        } else {
            e.autosave_at = null;
            _ = e.save();
        }
    };
    return next;
}

fn str(v: std.json.Value, key: []const u8) ?[]const u8 {
    if (v != .object) return null;
    const value = v.object.get(key) orelse return null;
    return if (value == .string) value.string else null;
}
fn same(a: ?[]const u8, b: ?[]const u8) bool {
    return if (a) |x| if (b) |y| std.mem.eql(u8, x, y) else false else b == null;
}
pub fn validPath(path: []const u8) bool {
    if (path.len == 0 or path.len > 4096 or path[0] == '/' or std.mem.indexOfScalar(u8, path, '\\') != null or std.mem.indexOfScalar(u8, path, 0) != null) return false;
    var parts = std.mem.splitScalar(u8, path, '/');
    var count: usize = 0;
    while (parts.next()) |part| {
        count += 1;
        if (count > 256 or part.len == 0 or std.mem.eql(u8, part, "..") or std.mem.eql(u8, part, ".") or std.ascii.eqlIgnoreCase(part, ".git") or std.mem.indexOfScalar(u8, part, ':') != null) return false;
    }
    return std.unicode.utf8ValidateSlice(path);
}
fn validText(text: []const u8, encoding: []const u8, ending: []const u8) bool {
    if (!std.unicode.utf8ValidateSlice(text) or std.mem.indexOfScalar(u8, text, 0) != null or std.mem.indexOfScalar(u8, text, '\r') != null) return false;
    const extra = if (std.mem.eql(u8, ending, "crlf")) std.mem.count(u8, text, "\n") else 0;
    const bom: usize = if (std.mem.eql(u8, encoding, "utf8Bom")) 3 else 0;
    return text.len <= limit and extra + bom <= limit - text.len;
}

pub const Intent = enum { tab, window, quit, reload };
pub const Completion = struct { ctx: *anyopaque, func: *const fn (*anyopaque) void };
pub const CloseState = struct {
    intent: ?Intent = null,
    target: ?*Editor = null,
    completion: ?Completion = null,
};
pub fn cancelExit(a: *App) void {
    if (a.panels.file_close.intent != null) {
        if (blocking(a)) |e| e.focus = true;
    }
    a.panels.file_close = .{};
    a.redraw();
}
fn blocking(a: *App) ?*Editor {
    const close = a.panels.file_close;
    if (close.intent == .tab or close.intent == .reload) {
        if (close.target) |e| if (e.dirty()) return e;
        return null;
    }
    for (a.panels.tabs.items) |tab| if (tab.editor) |e| if (e.dirty()) return e;
    return null;
}
pub fn reveal(a: *App, e: *Editor) void {
    const was = a.view.in_pre_tree;
    a.view.in_pre_tree = true;
    defer a.view.in_pre_tree = was;
    a.view.palette.open = false;
    a.picker = .none;
    a.view.strip.menu = null;
    a.view.write_open = false;
    if (e.target.chatId) |chat| {
        a.openChatInTab(chat);
    } else {
        // Blank editors return to their actual canvas while it exists.
        // If that canvas was explicitly closed, recover a blank owner rather
        // than replacing an unrelated conversation or unsent draft.
        var found = false;
        for (a.tabs.identities.items, 0..) |identity, ix| {
            if (identity.workspace == e.origin.workspace) {
                a.showTab(ix);
                if (a.tabs.layout()) |layout| {
                    for (layout.identities[0..layout.panes.items.len], 0..) |pane, pane_ix| if (pane == e.origin.pane) {
                        a.focusPane(pane_ix);
                        found = true;
                        break;
                    };
                } else found = identity.pane == e.origin.pane;
                break;
            }
        }
        if (!found) {
            a.newTab();
            a.select(null, e.target.spaceId);
            e.origin = a.tabs.identities.items[a.tabs.active];
        }
    }
    for (a.panels.tabs.items, 0..) |tab, ix| if (tab.editor == e) {
        a.panels.active = ix;
        a.panels.host_open = true;
        a.view.strip.focused = .host;
        a.view.strip.expanded = null;
        e.preview = false;
        e.focus = true;
        break;
    };
}
pub fn requestExit(a: *App, intent: Intent, completion: Completion) bool {
    if (a.panels.file_close.intent != null) return false;
    a.panels.file_close = .{ .intent = intent, .completion = completion };
    if (blocking(a)) |e| {
        reveal(a, e);
        a.redraw();
        return false;
    }
    a.panels.file_close = .{};
    return true;
}
pub fn requestTabClose(a: *App, e: *Editor) bool {
    if (!e.dirty()) return true;
    if (a.panels.file_close.intent == null) a.panels.file_close = .{ .intent = .tab, .target = e };
    reveal(a, e);
    a.redraw();
    return false;
}
pub fn requestReload(a: *App, e: *Editor) void {
    if (e.pending != null) return;
    if (e.dirty()) {
        if (a.panels.file_close.intent == null) a.panels.file_close = .{ .intent = .reload, .target = e };
        reveal(a, e);
    } else {
        e.read();
    }
    a.redraw();
}
pub const Decision = enum { cancel, discard, save };
pub fn decide(a: *App, decision: Decision) void {
    const e = blocking(a) orelse return continueExit(a);
    switch (decision) {
        .cancel => cancelExit(a),
        .discard => {
            if (e.pending != null) return;
            e.discard();
            continueExit(a);
        },
        .save => {
            _ = e.save();
        },
    }
    a.redraw();
}
fn continueExit(a: *App) void {
    const state = a.panels.file_close;
    const intent = state.intent orelse return;
    if (blocking(a)) |e| {
        reveal(a, e);
        return;
    }
    a.panels.file_close = .{};
    if (intent == .tab) {
        for (a.panels.tabs.items, 0..) |tab, ix| if (tab.editor == state.target) {
            @import("app_panels.zig").closeTab(a, ix);
            break;
        };
    } else if (intent == .reload) {
        if (state.target) |e| e.read();
    } else if (state.completion) |completion| completion.func(completion.ctx);
}
// One lookup per app. The worker owns its snapshot and never touches Editor;
// closing, editing or leaving the field detaches the main-thread recipient.
pub const DefinitionJob = struct {
    pub const Kind = enum { definition, diagnostics, hover };
    const workers = @import("app_workers.zig");
    app: *App,
    editor: ?*Editor,
    caret: usize,
    text: []u8,
    path: []u8,
    kind: Kind,
    session: @import("editor_lsp.zig").Session = .{},
    analysis: anyerror!@import("editor_lsp.zig").Analysis = .{},
    result: anyerror!?usize = null,
    message: workers.Message = .{ .finish = finish },

    fn start(e: *Editor, caret: usize, kind: Kind) !void {
        const a = e.app;
        const job = try a.gpa.create(DefinitionJob);
        errdefer a.gpa.destroy(job);
        const path = try a.gpa.dupe(u8, e.path);
        errdefer a.gpa.free(path);
        const text = try a.gpa.dupe(u8, e.buffer.text());
        errdefer a.gpa.free(text);
        job.* = .{ .app = a, .editor = e, .caret = caret, .path = path, .text = text, .kind = kind };
        // Only one worker owns the pipes. A different editor, even with
        // the same path, must never reuse the previous synthetic document.
        if (a.editor_server_owner) |owner| {
            if (owner == e and e.live and a.now < a.editor_server.expires) {
                job.session = a.editor_server;
                a.editor_server = .{};
                a.editor_server_owner = null;
            } else owner.releaseServer();
        }
        errdefer job.session.close(a.io);
        try a.workers.start(a.io, work, .{ job, &a.workers, a.io });
        a.definition_job = job;
        e.definition_note = switch (kind) {
            .definition => "Finding definition…",
            .hover => "Reading symbol…",
            .diagnostics => "Checking…",
        };
    }
    fn work(job: *DefinitionJob, owner: *workers.Workers, io: std.Io) void {
        const lsp = @import("editor_lsp.zig");
        if (job.kind == .definition) {
            job.result = job.session.run(io, std.heap.page_allocator, job.path, job.text, job.caret, null);
        } else {
            var analysis: lsp.Analysis = .{};
            if (job.session.run(io, std.heap.page_allocator, job.path, job.text, if (job.kind == .hover) job.caret else null, &analysis)) |_| {
                job.analysis = analysis;
            } else |err| job.analysis = err;
        }
        owner.post(&job.message);
    }
    fn finish(message: *workers.Message, apply: bool) void {
        const job: *DefinitionJob = @fieldParentPtr("message", message);
        const a = job.app;
        a.definition_job = null;
        defer a.gpa.destroy(job);
        defer a.gpa.free(job.text);
        defer a.gpa.free(job.path);
        defer job.session.close(a.io);
        if (!apply) return;
        const e = job.editor orelse return;
        defer a.redraw();
        e.definition_note = null;
        if (e.composing or !std.mem.eql(u8, e.buffer.text(), job.text)) return;
        if (job.kind == .diagnostics and e.live) e.check_at = a.now;
        const tab = a.panels.activeTab() orelse return;
        if (tab.editor != e or !a.panels.host_open or a.panels.file_close.intent != null or !e.canDefine()) return;
        if (e.live and job.session.pid() != null) {
            a.editor_server = job.session;
            job.session = .{};
            a.editor_server.expires = a.now + 30;
            a.editor_server_owner = e;
        }
        if (job.kind != .diagnostics and (!e.focused or e.caret_position.byte != job.caret)) return;
        if (job.kind != .definition) {
            e.check_at = null;
            e.analysis = job.analysis catch |err| {
                e.definition_note = if (err == error.Timeout) "clangd timed out" else "Check clangd in Xcode tools";
                return;
            };
            if (job.kind == .hover) {
                if (e.analysis.hover().len == 0) e.definition_note = "No symbol information" else e.hover_at = job.caret;
            }
            return;
        }
        const dest = job.result catch |err| {
            e.definition_note = switch (err) {
                error.Timeout => "Lookup timed out · retry F12",
                error.FileNotFound, error.ServerExited => "Check clangd in Xcode tools",
                else => "Lookup failed · retry F12",
            };
            return;
        };
        if (dest) |at| e.buffer.want_caret = at else e.definition_note = "No definition in this file";
    }
};

pub fn saveFocused(a: *App) bool {
    if (!a.panels.host_open or a.view.settings_open or a.view.write_open) return false;
    const tab = a.panels.activeTab() orelse return false;
    const e = tab.editor orelse return false;
    if (!e.focused and @import("view_tab_strip.zig").active(a) != .host) return false;
    _ = e.save();
    return true;
}
pub fn keys(c: *ui.Context, a: *App) bool {
    if (a.panels.file_close.intent != null) {
        if (c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape) decide(a, .cancel);
        // Returning from global dispatch alone does not stop composer/field
        // render handlers. The modal must release their entire input lease.
        if (c.input.shortcut) |shortcut| _ = c.shortcut(shortcut);
        c.input.shortcut = null;
        c.input.key = null;
        c.input.chars = "";
        c.input.ops = &.{};
        c.focus = 0;
        return true;
    }
    if (a.panels.activeTab()) |tab| if (tab.editor) |e| {
        if (@import("editor_tools.zig").shortcuts(c, e)) return true;
        if (e.field != 0 and c.focus == e.field and c.shortcut(.{ .key = ui.Shortcut.enter, .cmd = true })) return true;
    };
    return false;
}
pub fn dialog(c: *ui.Context, a: *App, k: @import("theme.zig").Colors) void {
    if (a.panels.file_close.intent == null) return;
    const e = blocking(a) orelse return;
    const scrim = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(12).bg(.{ .a = 0.35 }).center();
    defer scrim.end();
    const card = ui.div(c).column().w(@min(460, c.size.w - 32)).p(20).gap(12).rounded(12).bg(k.overlay).border(k.border).borderW(1);
    defer card.end();
    _ = card.interaction();
    ui.text(c, "Save changes before closing?", .{ .size = 16, .weight = .semibold, .color = k.text });
    ui.text(c, e.path, .{ .size = 13, .color = k.muted, .wrap = true });
    if (e.error_text) |message| ui.text(c, message, .{ .size = 12, .color = k.danger, .wrap = true });
    if (e.pending != null) ui.text(c, "Saving… waiting for confirmation", .{ .size = 12, .color = k.muted });
    const actions = ui.div(c).row().wFull().justifyEnd().gap(8);
    defer actions.end();
    for ([_]struct { label: []const u8, decision: Decision }{ .{ .label = "Cancel", .decision = .cancel }, .{ .label = "Discard changes", .decision = .discard }, .{ .label = "Save changes", .decision = .save } }) |action| {
        const enabled = action.decision == .cancel or (e.pending == null and (action.decision != .save or (!e.conflict and !e.composing)));
        var button = ui.div(c).row().px(10).py(7).rounded(7);
        if (enabled) button = button.hover(k.selected).control() else button = button.opacity(0.4);
        defer button.end();
        ui.text(c, action.label, .{ .size = 13, .color = k.text });
        if (enabled and button.clicked()) decide(a, action.decision);
    }
}
