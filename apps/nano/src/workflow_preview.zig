//! Inspect selections belong to one live document. The composer remains the
//! source of truth for sending, queueing, and restoring an ordinary draft.
const std = @import("std");
const ui = @import("nanoui").ui;
const App = @import("app.zig").App;
const feedback = @import("app_send_feedback.zig");
const Browser = @import("app_browser.zig").Browser;
const Service = @import("app_previews.zig").Service;
const kit = @import("view_kit.zig");
const theme = @import("theme.zig");
const Allocator = std.mem.Allocator;

pub fn matchesService(svc: Service, raw: []const u8) bool {
    const q = std.mem.trim(u8, raw, " \t\r\n");
    if (q.len == 0) return false;
    if (q[0] != ':') return std.ascii.findIgnoreCase(svc.name, q) != null;
    var buf: [5]u8 = undefined;
    const port = std.fmt.bufPrint(&buf, "{d}", .{svc.port}) catch return false;
    return std.mem.startsWith(u8, port, q[1..]);
}

pub const Marker = struct {
    selector: []const u8,
    highlighted: bool,
    number: usize,
};

const Link = struct {
    number: usize,
    selector: []u8,
    block: []u8,
    base_len: usize,
    offset: usize,

    fn deinit(l: Link, gpa: Allocator) void {
        gpa.free(l.selector);
        gpa.free(l.block);
    }

    fn note(l: Link) []const u8 {
        return if (l.block.len > l.base_len) l.block[l.base_len + 2 ..] else "";
    }

    // Never rewrite a draft by stale offsets. Edits around the generated
    // passage are fine. A manually rewritten passage becomes plain text.
    fn locate(l: Link, draft: []const u8) ?usize {
        if (l.offset <= draft.len and std.mem.startsWith(u8, draft[l.offset..], l.block)) return l.offset;
        return std.mem.lastIndexOf(u8, draft, l.block);
    }
};

pub const Links = struct {
    entries: std.ArrayList(Link) = .empty,
    next: usize = 1,
    hovered: ?usize = null,
    editing: ?usize = null,
    input: ui.TextBuffer = .{},
    submitted: ?[36]u8 = null,
    painted: bool = false,
    dirty: bool = false,

    pub fn deinit(s: *Links, gpa: Allocator) void {
        for (s.entries.items) |l| l.deinit(gpa);
        s.entries.deinit(gpa);
        @import("text_buffer.zig").deinit(&s.input);
        s.* = .{};
    }

    pub fn add(s: *Links, gpa: Allocator, selector: []const u8, block: []const u8, offset: usize) !void {
        if (s.submitted != null) s.reset(gpa);
        try s.entries.ensureUnusedCapacity(gpa, 1);
        const sel = try gpa.dupe(u8, selector);
        errdefer gpa.free(sel);
        s.entries.appendAssumeCapacity(.{
            .number = s.next,
            .selector = sel,
            .block = try gpa.dupe(u8, block),
            .base_len = block.len,
            .offset = offset,
        });
        s.next += 1;
        s.dirty = true;
    }

    /// Keep the person's own prompt above the metadata in view, even when
    /// collecting several selections would otherwise scroll it out of sight.
    pub fn promptEnd(s: *const Links) usize {
        return s.entries.items[0].offset -| 2;
    }

    fn reset(s: *Links, gpa: Allocator) void {
        while (s.entries.items.len > 0) s.drop(gpa, s.entries.items.len - 1);
        s.next = 1;
        s.input.clear();
        s.submitted = null;
    }

    fn drop(s: *Links, gpa: Allocator, i: usize) void {
        const link = s.entries.orderedRemove(i);
        if (s.hovered == link.number) s.hovered = null;
        if (s.editing == link.number) s.editing = null;
        link.deinit(gpa);
        s.dirty = true;
    }
};

fn ownsDraft(b: *const Browser) bool {
    const a = b.app;
    return a.queue_edit == null and a.wizard == null and std.mem.eql(u8, b.parent, a.selected orelse return false);
}

fn visible(b: *const Browser) bool {
    return b.links.submitted == null and ownsDraft(b) and !b.annotating and @import("dom_inspector.zig").current(b);
}

pub fn marker(b: *const Browser, number: usize) ?Marker {
    if (!visible(b)) return null;
    for (b.links.entries.items) |link| if (link.number == number) return .{
        .number = number,
        .selector = link.selector,
        .highlighted = b.links.hovered == number,
    };
    return null;
}

/// Hide submitted links immediately. Keep their metadata until the run
/// reply, because a rejection restores the prompt at the frame boundary.
pub fn sent(a: *App, pending: ?*const feedback.Pending) void {
    for (a.panels.tabs.items) |tab| {
        const b = tab.browser orelse continue;
        const s = &b.links;
        if (s.entries.items.len == 0 or s.submitted != null or !ownsDraft(b)) continue;
        if (pending) |p| {
            s.submitted = p.message[0..36].*;
            s.hovered = null;
        } else {
            s.reset(a.gpa);
            b.clearSource();
        }
        sync(b);
    }
}

/// Manual edits in the composer can also remove a generated passage.
pub fn settle(b: *Browser) void {
    const s = &b.links;
    if (s.entries.items.len == 0 and !s.painted) return;
    if (s.submitted) |id| {
        for (b.app.pending_sends.items) |p| {
            if (!p.finished and std.mem.eql(u8, p.message, &id)) return;
        }
        if (!ownsDraft(b)) return;
        s.submitted = null;
        if (b.app.composer.text().len == 0) {
            s.reset(b.app.gpa);
            b.clearSource();
            return;
        }
    }
    if (ownsDraft(b)) {
        var i: usize = 0;
        while (i < s.entries.items.len) {
            const link = &s.entries.items[i];
            if (link.locate(b.app.composer.text())) |at| {
                link.offset = at;
                i += 1;
            } else s.drop(b.app.gpa, i);
        }
    }
    if (!visible(b)) s.hovered = null;
    sync(b);
}

fn sync(b: *Browser) void {
    const s = &b.links;
    const show = s.entries.items.len > 0 and visible(b);
    if (s.painted == show and (!show or !s.dirty)) return;
    if (comptime @import("builtin").os.tag == .macos) if (b.native) |n| {
        var marks: std.ArrayList(Marker) = .empty;
        defer marks.deinit(b.app.gpa);
        if (show) for (s.entries.items) |l| {
            if (marker(b, l.number)) |m| marks.append(b.app.gpa, m) catch return;
        };
        n.paintSelections(marks.items);
    };
    s.painted = show;
    s.dirty = false;
}

fn remove(b: *Browser, index: usize) void {
    const a = b.app;
    const s = &b.links;
    const l = s.entries.items[index];
    const draft = a.composer.text();
    if (l.locate(draft)) |at| {
        var lo = at;
        var hi = at + l.block.len;
        if (std.mem.endsWith(u8, draft[0..at], "\n\n")) lo -= 2 else if (std.mem.startsWith(u8, draft[hi..], "\n\n")) hi += 2;
        a.composer.remove(lo, hi);
        a.composer.want_caret = lo;
    }
    if (l.number + 1 == s.next) b.clearSource();
    s.drop(a.gpa, index);
    a.redraw();
}

fn save(a: *App, s: *Links, l: *Link) !void {
    const at = l.locate(a.composer.text()) orelse return;
    const note = std.mem.trim(u8, s.input.text(), " \t\r\n");
    const replacement = try std.fmt.allocPrint(a.gpa, "{s}{s}{s}", .{ l.block[0..l.base_len], if (note.len > 0) ": " else "", note });
    errdefer a.gpa.free(replacement);
    if (a.composer.replace(at, at + l.block.len, replacement) != replacement.len) return error.OutOfMemory;
    a.composer.want_caret = s.promptEnd();
    a.gpa.free(l.block);
    l.block = replacement;
}

pub fn strip(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const b = (a.panels.activeTab() orelse return).browser orelse return;
    const s = &b.links;
    if (s.entries.items.len == 0 or !visible(b)) return;
    ui.key(c, "preview-links");
    const area = ui.div(c).column().wFull().maxH(148).px(12).pt(8).gap(4).scrollY().scrollbar(.{ .overlay = k.muted.alpha(0.45) });
    defer area.end();
    var hover: ?usize = null;
    var discard: ?usize = null;
    for (s.entries.items, 0..) |*link, i| {
        ui.key(c, c.print("element-{x}-{d}", .{ @intFromPtr(b), link.number }));
        const chip = ui.div(c).row().wFull().h(kit.hit_target).itemsCenter().rounded(6).bg(k.ink(0.045));
        defer chip.end();
        const label = c.print("{d} · {s}", .{ link.number, link.selector });
        const editing = s.editing == link.number;
        {
            const target = ui.div(c).row().grow().w(0).h(kit.hit_target).itemsCenter().px(8).gap(8).rounded(6).hover(k.hover).control();
            defer target.end();
            const hint = c.print("Edit note for {s}", .{label});
            _ = @import("view_tooltip.zig").on(target, k, .{ .text = hint });
            if (c.hot == c.node(target.index).id) hover = link.number;
            if (@import("control_behavior.zig").activate(c, target, k, hint, true, editing)) {
                s.editing = link.number;
                s.input.set(link.note());
                s.input.focus();
                a.view.focus_composer = false;
            }
            const room = @max(32, w - 84);
            kit.ellipsisText(c, label, .{ .size = 12, .weight = .medium, .tabular = true, .color = k.text }, room * 0.52);
            kit.ellipsisText(c, if (link.note().len > 0) c.print("{s}", .{link.note()}) else "Add note", .{ .size = 12, .color = k.muted }, room * 0.48);
        }
        if (kit.iconButton(c, k, .close, .{ .size = kit.hit_target, .icon = 12, .label = c.print("Remove element {d}", .{link.number}) })) discard = i;
    }
    if (s.editing) |number| for (s.entries.items) |*link| {
        if (number != link.number) continue;
        ui.key(c, c.print("element-note-{d}", .{number}));
        const row = ui.div(c).row().wFull().gap(4).itemsCenter();
        defer row.end();
        const result = blk: {
            const field = ui.div(c).row().grow().w(0);
            defer field.end();
            break :blk ui.textField(c, &s.input, .{ .width = .fill, .size = 13, .placeholder = c.print("Note for element {d}", .{number}) });
        };
        const apply = kit.actionButton(c, k, "Save", .{ .kind = .quiet });
        if (apply or result.submitted) {
            save(a, s, link) catch return a.setNotice("Couldn't save the element note. Shorten the draft and try again.");
            s.editing = null;
            c.changed = true;
        } else if (c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape) {
            s.editing = null;
            c.changed = true;
        }
        break;
    };
    if (s.hovered != hover) {
        s.hovered = hover;
        s.dirty = true;
    }
    if (discard) |i| remove(b, i);
    sync(b);
}
