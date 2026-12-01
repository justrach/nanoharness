//! Read-only inspection of an oversized clipboard paste. Only the owning
//! composer's in-memory bytes are eligible; a filename or ref isn't authority.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const Item = @import("app_attachments.zig").Item;
const theme = @import("theme.zig");
const focus = @import("preview_focus.zig");

const max_bytes = 64 * 1024;
const max_lines = 2000;

pub const State = struct {
    item: ?*Item = null,
    pane: ?u64 = null,
    scope: focus.State = .{},
};

fn pane(a: *const App) ?u64 {
    if (a.tabs.layout()) |s| return s.identities[s.focus];
    if (a.tabs.active >= a.tabs.identities.items.len) return null;
    return a.tabs.identities.items[a.tabs.active].pane;
}

pub fn open(c: *ui.Context, a: *App, item: *Item) void {
    if (!item.pasted_text or !item.active(a)) return;
    @import("view.zig").closeTransientPopovers(a);
    a.attachments.pasted_preview = .{ .item = item, .pane = pane(a) };
    a.view.focus_composer = false;
    c.selection.clear();
    c.changed = true;
}

pub fn visible(a: *const App) bool {
    const s = &a.attachments.pasted_preview;
    const item = s.item orelse return false;
    return item.active(a) and s.pane == pane(a) and !a.view.settings_open and a.bots.page == .none;
}

pub fn keys(c: *ui.Context, a: *App) bool {
    const s = &a.attachments.pasted_preview;
    if (s.item == null) return false;
    if (!visible(a)) {
        s.* = .{};
        c.selection.clear();
        return false;
    }
    a.view.focus_composer = false;
    s.scope.keys(c);
    if (c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape) {
        c.input.key = null;
        dismiss(c, s);
    } else if (c.input.shortcut) |shortcut| {
        // The composer has some shortcuts (including Send) even when its
        // field lacks focus. Only Copy and unmodified button activation
        // may pass through to the overlay's controls or selection code.
        const native = shortcut.native();
        const copy = (ui.Shortcut{ .key = 'c', .cmd = true }).native();
        const activate = !native.cmd and !native.ctrl and !native.alt and !native.shift and
            (native.key == ui.Shortcut.enter or native.key == ' ');
        if (!activate and !std.meta.eql(native, copy)) _ = c.shortcut(shortcut);
    }
    return true;
}

fn dismiss(c: *ui.Context, s: *State) void {
    s.scope.restore(c);
    s.* = .{};
    c.selection.clear();
    c.changed = true;
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!visible(a)) return;
    const s = &a.attachments.pasted_preview;
    const item = s.item.?;
    const first_frame = !s.scope.mounted;
    s.scope.begin(c);
    // Selection is window-wide in NanoUI. Only the preview may contribute a
    // selectable node while this overlay owns the pointer and keys.
    for (c.nodes.items) |*n| n.style.selectable = false;
    ui.key(c, "pasted-text-preview-backdrop");
    const backdrop = ui.div(c).fixed().size(c.size.w, c.size.h).bg(k.ink(0.24)).control().scrollY().wheel().layer(7);
    _ = backdrop.interaction();
    backdrop.end();
    const w = @max(1, @min(720, c.size.w - 32));
    const h = @max(1, @min(540, c.size.h - 32));
    ui.key(c, "pasted-text-preview");
    const card = ui.div(c).fixed().offset((c.size.w - w) / 2, (c.size.h - h) / 2).size(w, h)
        .column().p(16).gap(10).rounded(10).bg(k.background.alpha(1)).border(k.border).borderW(1).clip().layer(7);
    defer card.end();
    {
        const header = ui.div(c).row().gap(8).wFull().itemsCenter().control();
        defer header.end();
        ui.text(c, item.name, .{ .size = 14, .weight = .semibold, .color = k.text });
        ui.spacer(c);
        if (s.scope.button(c, k, "Close preview")) {
            dismiss(c, s);
            return;
        }
    }
    const text = excerpt(c.alloc(), item.bytes) catch {
        ui.text(c, "Couldn't display the pasted text.", .{ .size = 12, .color = k.danger });
        return;
    };
    ui.text(c, if (text.truncated) "Preview shortened. The full attachment is unchanged." else "Read-only preview", .{ .size = 12, .color = k.muted, .wrap = true });
    ui.key(c, "pasted-text-preview-scroll");
    const body = ui.div(c).column().wFull().grow().h(0).p(12).rounded(6).border(k.border).borderW(1)
        .scrollY().scrollbar(.always);
    defer body.end();
    const node = c.node(body.index);
    node.style.selectable = true;
    if (first_frame) ui.setScrollOffset(c, node.id, .y, 0);
    ui.text(c, text.bytes, .{ .size = 13, .line_height = 19, .mono = true, .color = k.text, .wrap = true });
}

const Excerpt = struct { bytes: []const u8, truncated: bool };

/// Bound both shaping work and the number of hard lines. Avoid splitting a
/// UTF-8 codepoint at the byte cap and normalize only the displayed line ends.
fn excerpt(gpa: std.mem.Allocator, bytes: []const u8) !Excerpt {
    var end: usize = @min(bytes.len, max_bytes);
    while (end < bytes.len and end > 0 and (bytes[end] & 0xc0) == 0x80) end -= 1;
    var lines: usize = 1;
    var has_cr = false;
    for (bytes[0..end], 0..) |ch, i| {
        if (ch == '\r') has_cr = true;
        if (ch != '\n' and (ch != '\r' or (i + 1 < end and bytes[i + 1] == '\n'))) continue;
        if (lines >= max_lines) {
            end = if (ch == '\n' and i > 0 and bytes[i - 1] == '\r') i - 1 else i;
            break;
        }
        lines += 1;
    }
    const prefix = bytes[0..end];
    if (!has_cr) return .{ .bytes = prefix, .truncated = end != bytes.len };
    const buf = try gpa.alloc(u8, prefix.len);
    var len: usize = 0;
    for (prefix, 0..) |ch, i| {
        if (ch == '\r' and i + 1 < prefix.len and prefix[i + 1] == '\n') continue;
        buf[len] = if (ch == '\r') '\n' else ch;
        len += 1;
    }
    return .{ .bytes = buf[0..len], .truncated = end != bytes.len };
}

test "pasted-text preview bounds shaping at byte, character and line boundaries" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const gpa = arena.allocator();
    const bytes = try gpa.alloc(u8, max_bytes + 4);
    @memset(bytes, 'a');
    @memcpy(bytes[max_bytes - 1 ..][0..4], "🌿");
    const utf8 = try excerpt(gpa, bytes);
    try std.testing.expect(utf8.truncated);
    try std.testing.expectEqual(max_bytes - 1, utf8.bytes.len);
    try std.testing.expect(std.unicode.utf8ValidateSlice(utf8.bytes));
    for (0..max_lines) |i| @memcpy(bytes[i * 2 ..][0..2], "\r\n");
    const lines = try excerpt(gpa, bytes);
    try std.testing.expect(lines.truncated);
    try std.testing.expectEqual(max_lines - 1, lines.bytes.len);
    try std.testing.expect(std.mem.allEqual(u8, lines.bytes, '\n'));
    const short = try excerpt(gpa, "a\rb\r\n\r\nc");
    try std.testing.expect(!short.truncated);
    try std.testing.expectEqualStrings("a\nb\n\nc", short.bytes);
}
