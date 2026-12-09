//! Rendered file previews for `.svg` (native vector stage with backing/scale
//! controls) and `.html`/`.htm` (sandboxed isolated-origin loopback preview
//! via `html_preview_server.zig` and Nano's embedded loopback WKWebView).
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const App = @import("app.zig").App;
const html_srv = @import("html_preview_server.zig");

pub const Backing = enum { surface, light, dark };

pub const State = struct {
    backing: Backing = .surface,
    zoom_pct: u16 = 100,
    last_error: [192]u8 = undefined,
    last_error_len: usize = 0,
};

pub var state: State = .{};

pub fn isMarkdown(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".md") or std.ascii.endsWithIgnoreCase(path, ".markdown");
}

pub fn isSvg(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".svg");
}

pub fn isHtml(path: []const u8) bool {
    return std.ascii.endsWithIgnoreCase(path, ".html") or std.ascii.endsWithIgnoreCase(path, ".htm");
}

pub fn isPreviewable(path: []const u8) bool {
    return isMarkdown(path) or isSvg(path) or isHtml(path);
}

pub const SvgInfo = struct {
    view_box: []const u8 = "",
};

pub fn parseSvgInfo(bytes: []const u8) SvgInfo {
    const head = bytes[0..@min(bytes.len, 1024)];
    if (findAttr(head, "viewBox")) |vb| return .{ .view_box = vb };
    return .{};
}

fn findAttr(hay: []const u8, name: []const u8) ?[]const u8 {
    var i: usize = 0;
    while (i + name.len + 2 < hay.len) : (i += 1) {
        if (!std.mem.eql(u8, hay[i .. i + name.len], name)) continue;
        var p = i + name.len;
        while (p < hay.len and (hay[p] == ' ' or hay[p] == '\t')) : (p += 1) {}
        if (p >= hay.len or hay[p] != '=') continue;
        p += 1;
        while (p < hay.len and (hay[p] == ' ' or hay[p] == '\t')) : (p += 1) {}
        if (p >= hay.len or (hay[p] != '"' and hay[p] != '\'')) continue;
        const quote = hay[p];
        const start = p + 1;
        const end = std.mem.indexOfScalarPos(u8, hay, start, quote) orelse return null;
        return hay[start..end];
    }
    return null;
}

fn indexOfIgnoreCase(hay: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0 or needle.len > hay.len) return null;
    var i: usize = 0;
    while (i + needle.len <= hay.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(hay[i .. i + needle.len], needle)) return i;
    }
    return null;
}

pub fn extractHtmlTitle(bytes: []const u8) []const u8 {
    const head = bytes[0..@min(bytes.len, 8192)];
    const open = indexOfIgnoreCase(head, "<title>") orelse return "";
    const start = open + "<title>".len;
    const close = indexOfIgnoreCase(head[start..], "</title>") orelse return "";
    return std.mem.trim(u8, head[start .. start + close], " \t\r\n");
}

pub fn resolveWorkspaceFile(a: std.mem.Allocator, root: ?[]const u8, path: []const u8) ?[]u8 {
    if (path.len == 0) return null;
    if (std.fs.path.isAbsolute(path)) return a.dupe(u8, path) catch null;
    const cwd = root orelse return null;
    if (cwd.len == 0) return null;
    return std.fmt.allocPrint(a, "{s}/{s}", .{ std.mem.trimEnd(u8, cwd, "/\\"), std.mem.trimStart(u8, path, "/\\") }) catch null;
}

pub fn drawSvg(c: *ui.Context, a: *App, k: theme.Colors, path: []const u8, bytes: []const u8) void {
    const info = parseSvgInfo(bytes);
    {
        const bar = ui.div(c).row().wFull().h(34).px(12).gap(6).itemsCenter().bg(k.ink(if (k.dark) 0.025 else 0.02));
        defer bar.end();
        ui.text(c, "SVG", kit.style(c, 11, 15, .{ .weight = theme.ui_medium_weight, .color = k.accent }));
        if (info.view_box.len > 0) {
            ui.text(c, c.print("viewBox {s}", .{info.view_box}), kit.style(c, 11, 15, .{ .mono = true, .color = k.muted }));
        }
        ui.text(c, c.print("{d} B", .{bytes.len}), kit.style(c, 11, 15, .{ .tabular = true, .color = k.faint }));
        ui.spacer(c);
        for ([_]struct { b: Backing, label: []const u8 }{
            .{ .b = .surface, .label = "Auto" },
            .{ .b = .light, .label = "Light" },
            .{ .b = .dark, .label = "Dark" },
        }) |opt| {
            ui.key(c, c.print("svg-bg-{s}", .{opt.label}));
            const on = state.backing == opt.b;
            var pill = ui.div(c).row().h(22).px(7).itemsCenter().rounded(5).control();
            pill = if (on) pill.bg(k.selected) else pill.hover(k.ink(0.06));
            defer pill.end();
            ui.text(c, opt.label, kit.style(c, 11, 15, .{ .color = if (on) k.text else k.muted }));
            if (pill.clicked()) {
                state.backing = opt.b;
                a.redraw();
            }
        }
        for ([_]u16{ 100, 200 }) |pct| {
            ui.key(c, c.print("svg-zoom-{d}", .{pct}));
            const on = state.zoom_pct == pct;
            var pill = ui.div(c).row().h(22).px(7).itemsCenter().rounded(5).control();
            pill = if (on) pill.bg(k.selected) else pill.hover(k.ink(0.06));
            defer pill.end();
            ui.text(c, c.print("{d}%", .{pct}), kit.style(c, 11, 15, .{ .tabular = true, .color = if (on) k.text else k.muted }));
            if (pill.clicked()) {
                state.zoom_pct = pct;
                a.redraw();
            }
        }
    }
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);

    const stage_bg = switch (state.backing) {
        .surface => k.ink(if (k.dark) 0.04 else 0.03),
        .light => ui.Color.hex(0xf8f8f6),
        .dark => ui.Color.hex(0x161618),
    };
    const stage_scroll = ui.div(c).column().wFull().grow().h(0).p(20).center().bg(stage_bg).scrollY();
    defer stage_scroll.end();
    const trimmed = std.mem.trim(u8, bytes, " \t\r\n");
    if (trimmed.len == 0 or indexOfIgnoreCase(trimmed, "<svg") == null) {
        ui.text(c, "No <svg> element found in this file.", kit.style(c, 12, 17, .{ .color = k.muted }));
        return;
    }
    const max_dim: f32 = if (state.zoom_pct >= 200) 560 else 320;
    const hash = std.hash.Wyhash.hash(0x5356475f50524556, trimmed);
    const frame = ui.div(c).column().p(16).rounded(12).border(k.border).borderW(1).bg(stage_bg).center();
    defer frame.end();
    _ = ui.image(c, .{
        .key = c.print("file-svg:{s}:{x}:{d}", .{ path, hash, state.zoom_pct }),
        .source = .{ .encoded = trimmed },
        .max_width = max_dim,
        .max_height = max_dim,
        .scale = 1,
    });
}

pub fn drawHtml(c: *ui.Context, a: *App, k: theme.Colors, path: []const u8, bytes: []const u8, checkout_root: ?[]const u8) void {
    const title = extractHtmlTitle(bytes);
    const abs = resolveWorkspaceFile(c.alloc(), checkout_root, path);

    const body = ui.div(c).column().wFull().grow().h(0).p(24).gap(14).center();
    defer body.end();

    const card = ui.div(c).column().w(380).p(18).gap(12).rounded(12).border(k.border).borderW(1).bg(k.card);
    defer card.end();

    {
        const hdr = ui.div(c).row().wFull().itemsCenter().gap(10);
        defer hdr.end();
        icons.icon(c, .globe, 18, k.accent, 0);
        {
            const meta = ui.div(c).column().grow().w(0).gap(2);
            defer meta.end();
            ui.text(c, if (title.len > 0) title else std.fs.path.basename(path), kit.style(c, 13.5, 18, .{ .weight = .semibold, .color = k.text }));
            ui.text(c, c.print("Isolated HTML preview · {d} B · sandboxed origin", .{bytes.len}), kit.style(c, 11.5, 16, .{ .color = k.muted }));
        }
    }

    ui.text(c, "Serves this page and relative assets in its folder on a dedicated loopback origin with an opaque sandbox CSP (no cookies, no app authority, no dotfiles).", kit.style(c, 12, 17, .{ .color = k.muted, .wrap = true }));

    {
        const row = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer row.end();
        ui.key(c, "html-preview-open-tab");
        const open_tab = ui.div(c).row().h(32).px(12).gap(6).itemsCenter().rounded(7).bg(k.solid).hover(k.solid.alpha(0.88)).control();
        defer open_tab.end();
        icons.icon(c, .globe, 13, k.on_solid, 0);
        ui.text(c, "Open live preview", kit.style(c, 12, 16, .{ .weight = .medium, .color = k.on_solid }));
        if (open_tab.clicked()) {
            if (abs) |p| {
                if (html_srv.globalUrlForFile(a.gpa, a.io, p)) |url| {
                    defer a.gpa.free(url);
                    state.last_error_len = 0;
                    const parent = a.selected orelse "";
                    const tab_title = if (title.len > 0) title else std.fs.path.basename(path);
                    @import("app_browser.zig").openPreview(a, parent, url, tab_title);
                } else |_| {
                    setErr("Could not start isolated preview server for this file.");
                }
            } else {
                setErr("File path is outside a local workspace checkout.");
            }
            a.redraw();
        }

        ui.key(c, "html-preview-open-browser");
        const open_ext = ui.div(c).row().h(32).px(10).gap(5).itemsCenter().rounded(7).border(k.border).borderW(1).hover(k.ink(0.06)).control();
        defer open_ext.end();
        ui.text(c, "Browser", kit.style(c, 12, 16, .{ .color = k.text }));
        icons.icon(c, .@"arrow-up-right", 12, k.muted, 0);
        if (open_ext.clicked()) {
            if (abs) |p| {
                if (html_srv.globalUrlForFile(a.gpa, a.io, p)) |url| {
                    defer a.gpa.free(url);
                    state.last_error_len = 0;
                    _ = @import("app_browser.zig").open_external_url(url);
                } else |_| {
                    setErr("Could not start isolated preview server for this file.");
                }
            }
            a.redraw();
        }
    }

    if (state.last_error_len > 0) {
        ui.text(c, state.last_error[0..state.last_error_len], kit.style(c, 11.5, 16, .{ .color = k.danger, .wrap = true }));
    }
}

fn setErr(msg: []const u8) void {
    const n = @min(msg.len, state.last_error.len);
    @memcpy(state.last_error[0..n], msg[0..n]);
    state.last_error_len = n;
}

const testing = std.testing;

test "view_file_render: detects previewable formats and extracts SVG viewBox and HTML title" {
    try testing.expect(isSvg("icons/logo.SVG"));
    try testing.expect(isHtml("dist/index.html"));
    try testing.expect(isHtml("mock.HTM"));
    try testing.expect(isPreviewable("README.md"));
    try testing.expect(!isPreviewable("src/main.zig"));
    const info = parseSvgInfo("<svg xmlns='http://www.w3.org/2000/svg' viewBox=\"0 0 24 24\"><circle/></svg>");
    try testing.expectEqualStrings("0 0 24 24", info.view_box);
    try testing.expectEqualStrings("Landing Mock", extractHtmlTitle("<!doctype html><html><head><title>  Landing Mock </title></head></html>"));
}
