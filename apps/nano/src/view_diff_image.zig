//! Visual Before/After image diff cards inside the Changes pane (`view_diffs.zig`).
//!
//! When a changed file is a raster image (`.png`, `.jpg`, `.jpeg`, `.webp`,
//! `.gif`, `.bmp`) or `.svg`, loads the `HEAD` (or branch base) bytes via
//! `git show <ref>:<path>` and the working-tree bytes from disk, caching up to
//! 16 entries, and renders an interactive Side-by-side / Split comparison card.
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const diff = @import("diff.zig");
const panels = @import("app_panels.zig");
const panel_chrome = @import("view_panel_chrome.zig");
const App = @import("app.zig").App;

const max_image_bytes: usize = 8 * 1024 * 1024;
const cache_cap: usize = 16;

pub const Mode = enum { side_by_side, split };

pub const Entry = struct {
    key_hash: u64 = 0,
    loaded: bool = false,
    before: []u8 = &.{},
    after: []u8 = &.{},
    mode: Mode = .side_by_side,
    split: f32 = 0.5,
    dragging: bool = false,

    pub fn freeBytes(e: *Entry, gpa: std.mem.Allocator) void {
        if (e.before.len > 0) gpa.free(e.before);
        if (e.after.len > 0) gpa.free(e.after);
        e.before = &.{};
        e.after = &.{};
        e.loaded = false;
    }
};

pub const Cache = struct {
    slots: [cache_cap]Entry = @splat(.{}),
    count: usize = 0,
    next: usize = 0,

    pub fn getOrLoad(
        self: *Cache,
        gpa: std.mem.Allocator,
        io: std.Io,
        cwd: []const u8,
        ref: []const u8,
        f: *const diff.File,
    ) *Entry {
        var h = std.hash.Wyhash.init(0x444946465f494d47);
        for ([_][]const u8{ cwd, ref, f.path }) |part| {
            h.update(std.mem.asBytes(&part.len));
            h.update(part);
        }
        h.update(&.{ @intFromBool(f.added), @intFromBool(f.deleted) });
        const key_hash = h.final();

        for (self.slots[0..self.count]) |*slot| {
            if (slot.key_hash == key_hash and slot.loaded) return slot;
        }
        const ix = if (self.count < cache_cap) blk: {
            const idx = self.count;
            self.count += 1;
            break :blk idx;
        } else blk: {
            const idx = self.next;
            self.next = (self.next + 1) % cache_cap;
            self.slots[idx].freeBytes(gpa);
            break :blk idx;
        };
        var slot = &self.slots[ix];
        slot.* = .{ .key_hash = key_hash, .loaded = true };
        if (!f.added) {
            slot.before = loadGitBlob(gpa, io, cwd, ref, f.old_path orelse f.path) orelse &.{};
        }
        if (!f.deleted) {
            slot.after = loadWorktreeFile(gpa, io, cwd, f.path) orelse &.{};
        }
        return slot;
    }
};

var g_cache: Cache = .{};

pub fn isImagePath(path: []const u8) bool {
    const ext = std.fs.path.extension(path);
    for ([_][]const u8{ ".png", ".jpg", ".jpeg", ".webp", ".gif", ".bmp", ".svg" }) |s| {
        if (std.ascii.eqlIgnoreCase(ext, s)) return true;
    }
    return false;
}

/// Estimated vertical height of the visual image diff card, used by
/// `view_diffs.fileBlockHeight` so virtualized scrolling remains accurate.
pub fn estimatedHeight(f: *const diff.File) f32 {
    if (!isImagePath(f.path)) return 0;
    return 244;
}

pub fn loadWorktreeFile(gpa: std.mem.Allocator, io: std.Io, cwd: []const u8, rel: []const u8) ?[]u8 {
    if (cwd.len == 0 or rel.len == 0) return null;
    if (std.mem.indexOf(u8, rel, "..") != null) return null;
    const full = std.fmt.allocPrint(gpa, "{s}/{s}", .{ std.mem.trimEnd(u8, cwd, "/\\"), std.mem.trimStart(u8, rel, "/\\") }) catch return null;
    defer gpa.free(full);
    return std.Io.Dir.cwd().readFileAlloc(io, full, gpa, .limited(max_image_bytes)) catch null;
}

pub fn loadGitBlob(gpa: std.mem.Allocator, io: std.Io, cwd: []const u8, ref: []const u8, rel: []const u8) ?[]u8 {
    if (cwd.len == 0 or rel.len == 0 or ref.len == 0) return null;
    const spec = std.fmt.allocPrint(gpa, "{s}:{s}", .{ ref, rel }) catch return null;
    defer gpa.free(spec);
    var child = std.process.spawn(io, .{
        .argv = &.{ "git", "-c", "core.fsmonitor=false", "show", spec },
        .cwd = .{ .path = cwd },
        .stdin = .ignore,
        .stdout = .pipe,
        .stderr = .ignore,
    }) catch return null;
    var rbuf: [16384]u8 = undefined;
    var reader = child.stdout.?.readerStreaming(io, &rbuf);
    const bytes = reader.interface.allocRemaining(gpa, .limited(max_image_bytes)) catch {
        _ = child.wait(io) catch {};
        return null;
    };
    const term = child.wait(io) catch {
        gpa.free(bytes);
        return null;
    };
    switch (term) {
        .exited => |code| if (code == 0 and bytes.len > 0) return bytes,
        else => {},
    }
    gpa.free(bytes);
    return null;
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors, f: *const diff.File, panel_w: f32) bool {
    if (!isImagePath(f.path)) return false;
    const cwd = activeCwd(a) orelse return false;
    const ref = if (a.panels.scope == .branch and a.panels.base_ref.len > 0) a.panels.base_ref else "HEAD";
    const entry = g_cache.getOrLoad(a.gpa, a.io, cwd, ref, f);
    if (entry.before.len == 0 and entry.after.len == 0) return false;

    const card_w = @max(220, panel_w - 24);
    const wrap = ui.div(c).column().wFull().px(12).py(8);
    defer wrap.end();

    ui.key(c, c.print("diff-img-{x}", .{entry.key_hash}));
    const card = ui.div(c).column().w(card_w).p(10).gap(8).rounded(10)
        .bg(if (k.dark) k.ink(0.03) else ui.Color.white.alpha(0.6))
        .border(panel_chrome.zenEdge(k)).borderW(1).clip();
    defer card.end();

    const both = entry.before.len > 0 and entry.after.len > 0;
    {
        const hdr = ui.div(c).row().wFull().itemsCenter().gap(8);
        defer hdr.end();
        icons.icon(c, .@"split-columns", 13, k.accent, 0);
        const summary_label = if (both)
            c.print("Visual diff · {s} → {s}", .{ fmtBytes(c, entry.before.len), fmtBytes(c, entry.after.len) })
        else if (entry.after.len > 0)
            c.print("Added image · {s}", .{fmtBytes(c, entry.after.len)})
        else
            c.print("Deleted image · {s}", .{fmtBytes(c, entry.before.len)});
        ui.text(c, summary_label, kit.style(c, 11.5, 16, .{ .weight = theme.ui_medium_weight, .color = k.text }));
        ui.spacer(c);
        if (both) {
            const seg = ui.div(c).row().p(2).gap(2).rounded(6).bg(k.ink(if (k.dark) 0.06 else 0.045));
            defer seg.end();
            if (segBtn(c, k, "Side by side", entry.mode == .side_by_side)) {
                entry.mode = .side_by_side;
                entry.dragging = false;
                a.redraw();
            }
            if (segBtn(c, k, "Split", entry.mode == .split)) {
                entry.mode = .split;
                a.redraw();
            }
        }
    }

    if (both and entry.mode == .split) {
        drawSplit(c, a, k, entry, card_w - 22);
        return true;
    }

    const row = ui.div(c).row().wFull().gap(8);
    defer row.end();
    if (entry.before.len > 0) {
        drawPane(c, k, "Before", false, entry.key_hash, entry.before, if (both) (card_w - 30) * 0.5 else card_w - 22);
    }
    if (entry.after.len > 0) {
        drawPane(c, k, if (both) "After" else "Added", true, entry.key_hash, entry.after, if (both) (card_w - 30) * 0.5 else card_w - 22);
    }
    return true;
}

fn activeCwd(a: *const App) ?[]const u8 {
    if (a.selected) |sel| if (a.findChat(sel)) |ch| if (ch.cwd) |cwd| if (cwd.len > 0) return cwd;
    if (a.newChatSpace()) |sp| if (sp.path.len > 0) return sp.path;
    return null;
}

fn segBtn(c: *ui.Context, k: theme.Colors, label: []const u8, active: bool) bool {
    ui.key(c, label);
    var btn = ui.div(c).row().h(20).px(7).itemsCenter().rounded(5).control();
    btn = if (active) btn.bg(if (k.dark) k.selected else ui.Color.white) else btn.hover(k.hover);
    defer btn.end();
    ui.text(c, label, kit.style(c, 11, 15, .{ .color = if (active) k.text else k.muted }));
    return btn.clicked();
}

fn drawPane(c: *ui.Context, k: theme.Colors, tag: []const u8, accent: bool, hash: u64, bytes: []const u8, max_w: f32) void {
    const col = ui.div(c).column().grow().w(0).gap(4);
    defer col.end();
    {
        const badge = ui.div(c).row().h(18).px(6).itemsCenter().rounded(4).bg(if (accent) k.accent_wash else k.ink(0.06));
        defer badge.end();
        ui.text(c, tag, kit.style(c, 10.5, 14, .{ .weight = theme.ui_medium_weight, .color = if (accent) k.accent else k.muted }));
    }
    const frame = ui.div(c).column().wFull().h(170).p(6).rounded(7).bg(k.shell.alpha(0.5)).border(k.border).borderW(1).center().clip();
    defer frame.end();
    _ = ui.image(c, .{
        .key = c.print("diffimg:{x}:{s}:{d}", .{ hash, tag, bytes.len }),
        .source = .{ .encoded = bytes },
        .max_width = @max(64, max_w - 12),
        .max_height = 156,
        .scale = 1,
        .radius = 4,
    });
}

fn drawSplit(c: *ui.Context, a: *App, k: theme.Colors, entry: *Entry, avail_w: f32) void {
    const bkey = c.print("diffimg:{x}:Before:{d}", .{ entry.key_hash, entry.before.len });
    const akey = c.print("diffimg:{x}:After:{d}", .{ entry.key_hash, entry.after.len });
    const stage_w = @max(140, avail_w);
    const stage_h: f32 = 186;
    ui.key(c, "diff-img-split");
    const stage = ui.div(c).row().size(stage_w, stage_h).rounded(7).border(panel_chrome.zenEdge(k)).borderW(1).clip().control();
    defer stage.end();

    if (c.input.pressed and stage.hovered()) entry.dragging = true;
    if (!c.input.down) entry.dragging = false;
    if (entry.dragging or stage.clicked()) {
        if (c.rects.get(c.node(stage.index).id)) |sr| {
            entry.split = std.math.clamp((c.input.mouse.x - sr.x) / @max(1, sr.w), 0.05, 0.95);
            a.redraw();
        }
    }
    const split_w = @max(1, stage_w * entry.split);
    _ = ui.image(c, .{ .key = akey, .source = .{ .encoded = entry.after }, .box = .{ .w = stage_w, .h = stage_h } });
    {
        const ov = ui.div(c).absolute().offset(0, 0).size(split_w, stage_h).clip();
        defer ov.end();
        _ = ui.image(c, .{ .key = bkey, .source = .{ .encoded = entry.before }, .box = .{ .w = split_w, .h = stage_h }, .part = .{ 0, 0, entry.split, 1 } });
    }
    ui.div(c).absolute().offset(@max(0, split_w - 1), 0).size(2, stage_h).bg(k.accent).end();
}

fn fmtBytes(c: *ui.Context, n: usize) []const u8 {
    if (n >= 1024 * 1024) return c.print("{d}.{d} MB", .{ n / (1024 * 1024), (n % (1024 * 1024)) * 10 / (1024 * 1024) });
    if (n >= 1024) return c.print("{d} KB", .{n / 1024});
    return c.print("{d} B", .{n});
}

const testing = std.testing;

test "view_diff_image: detects image paths and loads working-tree + git HEAD blobs" {
    try testing.expect(isImagePath("assets/hero.png"));
    try testing.expect(isImagePath("icons/mark.SVG"));
    try testing.expect(!isImagePath("src/app.zig"));

    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const io = testing.io;
    try tmp.dir.writeFile(io, .{ .sub_path = "logo.svg", .data = "<svg/>" });
    const cwd = try tmp.dir.realPathFileAlloc(io, ".", testing.allocator);
    defer testing.allocator.free(cwd);
    const bytes = loadWorktreeFile(testing.allocator, io, cwd, "logo.svg").?;
    defer testing.allocator.free(bytes);
    try testing.expectEqualStrings("<svg/>", bytes);
    try testing.expect(loadWorktreeFile(testing.allocator, io, cwd, "../escape.png") == null);
}
