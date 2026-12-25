//! One explicit Add to chat action pairs the marked viewport with its notes.
const std = @import("std");
const builtin = @import("builtin");
const App = @import("app.zig").App;
const Browser = @import("app_browser.zig").Browser;
const PreviewCapture = @import("app_browser.zig").PreviewCapture;
const annotations = @import("preview_annotations.zig");
const attachments = @import("app_attachments.zig");
const files = @import("file_preview.zig");
const Allocator = std.mem.Allocator;
const Object = std.json.ObjectMap;
const Kind = enum { comment, text, draw, rectangle, arrow };
const max_marks = 32;

/// Called only after the native preview has captured the annotated screenshot.
/// A visible split peer isn't enough: the composer must still belong to this chat.
pub fn addToDraft(b: *Browser, payload: []const u8, png: []const u8) bool {
    const a = b.app;
    const owner = a.selected orelse return false;
    if (owner.len == 0 or !std.mem.eql(u8, owner, b.parent) or a.queue_edit != null or a.wizard != null) return false;
    if (a.findChat(owner)) |chat| {
        if (chat.archived) return false;
    } else if (a.chats_synced) return false;
    if (!b.isLocalPreview() or @import("browser_url.zig").loopbackPort(b.url) == null) return false;
    const url = b.url[0 .. std.mem.indexOfAny(u8, b.url, "?#") orelse b.url.len];
    if (url.len > 4096 or payload.len == 0 or payload.len > 256 * 1024) return false;

    // Check native image bounds and truncation without decoding pixels on the UI thread.
    if (png.len > attachments.max_bytes or files.sniff(png) != .png) return false;
    if (!std.mem.endsWith(u8, png, "\x00\x00\x00\x00IEND\xae\x42\x60\x82")) return false;
    const size = files.pixelSize(png) orelse return false;
    if (@as(u64, size.w) * size.h > 64 * 1024 * 1024) return false;

    var arena = std.heap.ArenaAllocator.init(a.gpa);
    defer arena.deinit();
    const existing = a.composer.text();
    const workspace = @import("dom_inspector.zig").workspace(b);
    const draft = formatDraft(arena.allocator(), existing, url, payload, if (workspace) |ws| ws.root else null) catch return false;
    // Reserve first: after staging the image, set must not truncate or allocate.
    if (!@import("text_buffer.zig").reserveInline(&a.composer, draft.len - existing.len)) return false;
    const index = a.attachments.items.items.len;
    attachments.stage(a, "preview-annotations.png", png) catch return false;
    // The first upload request can fail synchronously inside stage().
    const item = a.attachments.items.items[index];
    if (item.status == .failed or (item.status == .uploading and item.request == null)) {
        item.remove();
        return false;
    }
    a.composer.set(draft);
    a.composer.want_caret = draft.len;
    a.view.focus_composer = true;
    a.redraw();
    return true;
}

pub fn toggle(a: *App, b: *Browser) void {
    setAnnotating(a, b, !b.annotating);
}

/// Turn the in-page tools on or off. Only verified loopback previews get the
/// layer; leaving the tools keeps the marks in the page until navigation.
pub fn setAnnotating(a: *App, b: *Browser, want: bool) void {
    const on = want and b.isLocalPreview();
    if (on == b.annotating) {
        if (!on and comptime builtin.os.tag == .macos) {
            if (b.native) |n| n.clearAnnotateMode(true);
        }
        return;
    }
    if (!on) {
        b.annotating = false;
        if (b.preview_capture.active) b.preview_capture.valid = 0;
        if (comptime builtin.os.tag == .macos) {
            if (b.native) |n| n.clearAnnotateMode(true);
        }
        a.redraw();
        return;
    }
    b.inspecting = false;
    if (comptime builtin.os.tag == .macos) {
        if (b.native) |n| {
            n.clearInspectMode(true);
            if (!n.setAnnotateMode(true)) {
                b.annotating = false;
                b.notice.set("Wait for the local preview to finish loading before annotating.");
                a.redraw();
                return;
            }
        }
    }
    b.annotating = true;
    b.notice.clear();
    a.redraw();
}

/// Called by Browser.navigate before the URL changes: marks belong to the page.
pub fn closeForNavigation(b: *Browser) void {
    if (!b.annotating) return;
    b.annotating = false;
    if (b.preview_capture.active) b.preview_capture.valid = 0;
    if (comptime builtin.os.tag == .macos) {
        if (b.native) |n| n.clearAnnotateMode(false);
    }
}

/// Ask the page for its marks, then take one WebKit snapshot and append both
/// to the owning chat's draft. In-flight work is discarded if the owner
/// switches, the tools close, or navigation changes the page.
pub fn capture(a: *App, b: *Browser) void {
    if (!b.annotating or !b.isLocalPreview() or b.preview_capture.active) return;
    if (builtin.os.tag != .macos) return;
    const native = b.native orelse return;
    const st = &b.preview_capture;
    if (st.payload) |old| {
        a.gpa.free(old);
        st.payload = null;
    }
    st.generation += 1;
    st.valid = st.generation;
    st.active = true;
    b.notice.clear();
    native.collectAnnotations(st, onCollected);
}

fn finishCapture(b: *Browser) void {
    if (comptime builtin.os.tag == .macos) {
        if (b.native) |native| native.restoreAnnotationTools();
    }
    const st = &b.preview_capture;
    st.active = false;
    st.valid = 0;
    if (st.payload) |payload| {
        b.app.gpa.free(payload);
        st.payload = null;
    }
}

fn onCollected(ctx: *anyopaque, result: ?[]const u8) void {
    const st: *PreviewCapture = @ptrCast(@alignCast(ctx));
    const b: *Browser = @fieldParentPtr("preview_capture", st);
    const a = b.app;
    if (!st.active) return;
    const generation = st.generation;
    const valid = b.annotating and st.valid == generation;
    if (valid) {
        if (result) |raw| {
            if (raw.len > 0 and raw.len <= annotations.max_payload_bytes) {
                st.payload = a.gpa.dupe(u8, raw) catch null;
            }
        }
    }
    if (!valid or st.payload == null) {
        const owner_ok = b.annotating and st.valid == generation;
        finishCapture(b);
        if (owner_ok) {
            b.notice.set("Add at least one unresolved mark before adding to chat.");
            a.redraw();
        }
        return;
    }
    if (comptime builtin.os.tag == .macos) {
        if (b.native) |native| {
            native.captureSnapshot(st, onCaptured);
            return;
        }
    }
    finishCapture(b);
    a.redraw();
}

fn onCaptured(ctx: *anyopaque, png: []const u8) void {
    const st: *PreviewCapture = @ptrCast(@alignCast(ctx));
    const b: *Browser = @fieldParentPtr("preview_capture", st);
    const a = b.app;
    if (!st.active) return;
    const valid = b.annotating and st.valid == st.generation;
    if (valid) {
        if (st.payload) |payload| {
            if (!addToDraft(b, payload, png)) {
                b.notice.set("Couldn't add these annotations to this chat's draft.");
            }
        }
    }
    finishCapture(b);
    a.redraw();
}

fn integer(obj: Object, key: []const u8) !i32 {
    const value = obj.get(key) orelse return error.InvalidAnnotation;
    if (value != .integer or value.integer < std.math.minInt(i32) or value.integer > std.math.maxInt(i32)) return error.InvalidAnnotation;
    return @intCast(value.integer);
}

/// Keep page-derived text on one line, distinct from the designer's next mark.
fn field(arena: Allocator, obj: Object, key: []const u8) ![]const u8 {
    const value = obj.get(key) orelse return "";
    if (value != .string or (try std.unicode.utf8CountCodepoints(value.string)) > 600) return error.InvalidAnnotation;
    const text = try arena.dupe(u8, value.string);
    for (text) |*c| {
        if (c.* < 32 or c.* == 127) c.* = ' ';
    }
    return std.mem.trim(u8, text, " ");
}

fn writeElement(arena: Allocator, w: *std.Io.Writer, element: std.json.Value, checkout: ?[]const u8) !void {
    if (element == .null) return;
    if (element != .object) return error.InvalidAnnotation;
    const selector = try field(arena, element.object, "selector");
    const text = try field(arena, element.object, "text");
    if (selector.len > 0) try w.print("\n  Element: `{s}`", .{selector});
    if (text.len > 0) try w.print("\n  Text: \"{s}\"", .{text});
    if (checkout) |root| if (element.object.get("source")) |source| {
        if (@import("preview_source.zig").resolve(arena, root, source)) |loc| {
            try w.print("\n  Source: `{s}`", .{try loc.label(arena)});
        }
    };
    const styles = element.object.get("styles") orelse return;
    if (styles != .object) return error.InvalidAnnotation;
    var prefix: []const u8 = "\n  Computed styles: ";
    for ([_][2][]const u8{
        .{ "color", "color" },        .{ "backgroundColor", "background-color" },
        .{ "fontSize", "font-size" }, .{ "fontWeight", "font-weight" },
        .{ "padding", "padding" },    .{ "borderRadius", "border-radius" },
    }) |pair| {
        const value = try field(arena, styles.object, pair[0]);
        if (value.len == 0) continue;
        try w.print("{s}`{s}: {s}`", .{ prefix, pair[1], value });
        prefix = ", ";
    }
}

fn formatDraft(arena: Allocator, existing: []const u8, url: []const u8, payload: []const u8, checkout: ?[]const u8) ![]const u8 {
    const root = try std.json.parseFromSliceLeaky(std.json.Value, arena, payload, .{});
    if (root != .object) return error.InvalidAnnotation;
    const width = try integer(root.object, "width");
    const height = try integer(root.object, "height");
    if (width <= 0 or height <= 0 or width > 65535 or height > 65535) return error.InvalidAnnotation;
    const marks = root.object.get("marks") orelse return error.InvalidAnnotation;
    if (marks != .array or marks.array.items.len == 0 or marks.array.items.len > max_marks) return error.InvalidAnnotation;

    var out: std.Io.Writer.Allocating = .init(arena);
    const w = &out.writer;
    if (existing.len > 0) try w.print("{s}\n\n", .{existing});
    try w.print("Web preview annotations on `{s}` ({d}×{d} CSS px viewport)\nUnresolved marks on the attached screenshot:", .{ url, width, height });
    // Preserve the IDs on the screenshot even after a mark was resolved or deleted.
    var ids: [max_marks]i32 = undefined;
    for (marks.array.items, 0..) |mark, i| {
        if (mark != .object) return error.InvalidAnnotation;
        const obj = mark.object;
        const id = try integer(obj, "id");
        if (id < 1 or id > 9999 or std.mem.indexOfScalar(i32, ids[0..i], id) != null) return error.InvalidAnnotation;
        ids[i] = id;
        const tag = obj.get("kind") orelse return error.InvalidAnnotation;
        if (tag != .string) return error.InvalidAnnotation;
        const kind = std.meta.stringToEnum(Kind, tag.string) orelse return error.InvalidAnnotation;
        const note = try field(arena, obj, "note");
        const shape = kind != .comment and kind != .text;
        if (!shape and note.len == 0) return error.InvalidAnnotation;
        const x = try integer(obj, "x");
        const y = try integer(obj, "y");
        const end_x = try integer(obj, "endX");
        const end_y = try integer(obj, "endY");
        try w.print("\n- #{d} {s} at ({d}, {d})", .{ id, @tagName(kind), x, y });
        if (shape) try w.print(" → ({d}, {d})", .{ end_x, end_y });
        if (note.len > 0) try w.print(": {s}", .{note});
        if (obj.get("element")) |element| try writeElement(arena, w, element, checkout);
    }
    return try out.toOwnedSlice();
}

test "preview annotations append ordered marks and a PNG to the owner's draft or change nothing" {
    const t = std.testing;
    var a: @import("app.zig").App = .init(t.allocator, t.io, 1);
    defer a.deinit();
    a.offscreen = true;
    a.select("owner", null);
    const b = try Browser.create(&a, "owner");
    defer b.destroy();
    b.web_preview = true;
    b.url = try a.gpa.dupe(u8, "http://localhost:5173/cards?secret=123#private");
    const png = @embedFile("icons/project-default.png");
    const payload =
        \\{"width":390,"height":704,"marks":[
        \\{"id":3,"kind":"comment","note":"More space","x":34,"y":-8,"endX":34,"endY":-8,
        \\ "element":{"selector":"button.cta","text":"Buy","styles":{"padding":"8px"}}},
        \\{"id":8,"kind":"arrow","x":30,"y":20,"endX":410,"endY":90}]}
    ;
    const prior = "  Keep this draft  ";
    a.composer.set(prior);
    try attachments.stage(&a, "prior.txt", "prior");
    try t.expect(!addToDraft(b, payload, "not a png"));
    try t.expect(!addToDraft(b, payload[0 .. payload.len - 1], png));
    try t.expect(!addToDraft(b, payload[0 .. payload.len - 2] ++ ",{}]}", png));
    try t.expectEqualStrings(prior, a.composer.text());
    try t.expectEqual(1, attachments.count(&a));

    try t.expect(addToDraft(b, payload, png));
    const text = a.composer.text();
    try t.expect(std.mem.startsWith(u8, text, prior ++ "\n\n"));
    try t.expect(std.mem.indexOf(u8, text, "#private") == null);
    try t.expect(std.mem.indexOf(u8, text, "secret") == null);
    var cursor: usize = 0;
    for ([_][]const u8{ "http://localhost:5173/cards", "390×704", "#3", "(34, -8)", "More space", "button.cta", "Buy", "padding: 8px", "#8", "arrow", "(410, 90)" }) |part| {
        cursor = (std.mem.indexOfPos(u8, text, cursor, part) orelse return error.MissingAnnotation) + part.len;
    }
    try t.expectEqual(2, attachments.count(&a));
    try t.expectEqualSlices(u8, png, a.attachments.items.items[1].bytes);
    try t.expectEqual(0, a.pending_sends.items.len);
    a.select("other", null);
    try t.expect(!addToDraft(b, payload, png));
    try t.expectEqual(0, attachments.count(&a));
}
