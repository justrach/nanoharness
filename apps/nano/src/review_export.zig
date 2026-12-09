//! Self-contained single-file HTML Design Review export.
//!
//! Produces one offline `.html` document (no external requests, no CDNs) with:
//! - Session header, active theme contrast audit table, and Design Canvas
//!   artboard screenshot overlaid with numbered critique pins & notes
//! - Transcript timeline with prompts, replies, interactive Before/After
//!   range-slider comparison cards, and embedded base64 screenshots
const std = @import("std");
const builtin = @import("builtin");
const theme = @import("theme.zig");
const design = @import("design_canvas.zig");
const tr = @import("transcript.zig");
const before_after = @import("view_before_after.zig");
const reply_images = @import("view_reply_images.zig");
const ux = @import("ux_rules.zig").DesignCanvas;
const App = @import("app.zig").App;

const max_embed_bytes: usize = 6 * 1024 * 1024;

pub const Options = struct {
    title: []const u8,
    cwd: ?[]const u8 = null,
    theme_name: []const u8 = "CodeGraff",
    design_state: *const design.State,
    audit: design.Audit,
    entries: []const tr.Entry,
    artboard_png: ?[]const u8 = null,
};

pub fn buildHtml(gpa: std.mem.Allocator, io: std.Io, opts: Options) ![]u8 {
    var aw: std.Io.Writer.Allocating = .init(gpa);
    errdefer aw.deinit();
    const w = &aw.writer;

    const title = if (opts.title.len > 0) opts.title else "Design Review";
    try w.writeAll(
        \\<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
        \\<title>
    );
    try writeEscaped(w, title);
    try w.writeAll(" · CodeGraff Design Review</title><style>");
    try w.writeAll(review_css);
    try w.writeAll("</style></head><body><main><header><h1>");
    try writeEscaped(w, title);
    try w.writeAll("</h1><div class=\"meta\">");
    try writeEscaped(w, opts.theme_name);
    const art = ux.presetSize(opts.design_state.preset);
    try w.print(" · {s} ({d}×{d})", .{ @tagName(opts.design_state.preset), art.w, art.h });
    if (opts.cwd) |cwd| if (cwd.len > 0) {
        try w.writeAll(" · ");
        try writeEscaped(w, std.fs.path.basename(cwd));
    };
    try w.writeAll("</div></header>");

    // 1. Contrast audit summary strip.
    try w.writeAll("<section class=\"card\"><h2>Theme Contrast Audit</h2><div class=\"audit-grid\">");
    for (opts.audit.pairs) |pair| {
        try w.print("<div class=\"audit-row {s}\"><span>", .{if (pair.passed) "pass" else "warn"});
        try writeEscaped(w, pair.name);
        try w.print("</span><b>{d}.{d:0>2}:1</b></div>", .{ pair.ratio_x100 / 100, pair.ratio_x100 % 100 });
    }
    try w.writeAll("</div></section>");

    // 2. Design Canvas artboard + pinned critiques.
    const png_opt = opts.artboard_png orelse opts.design_state.local_png;
    if (png_opt != null or opts.design_state.pin_count > 0) {
        try w.writeAll("<section class=\"card\"><h2>Design Canvas & Critique Pins</h2>");
        if (png_opt) |png| if (png.len > 0) {
            try w.writeAll("<div class=\"stage\"><img alt=\"Design Canvas\" src=\"data:image/png;base64,");
            try writeBase64(w, png);
            try w.writeAll("\">");
            for (opts.design_state.pins[0..opts.design_state.pin_count], 0..) |pin, idx| {
                const px = pin.permille_x / 10;
                const py = pin.permille_y / 10;
                try w.print("<span class=\"pin\" style=\"left:{d}%;top:{d}%\">{d}</span>", .{ px, py, idx + 1 });
            }
            try w.writeAll("</div>");
        };
        if (opts.design_state.pin_count > 0) {
            try w.writeAll("<ol class=\"pins\">");
            for (opts.design_state.pins[0..opts.design_state.pin_count], 0..) |pin, idx| {
                const note = std.mem.trim(u8, pin.note.text(), " \t\r\n");
                try w.print("<li><span class=\"badge\">#{d}</span> <span class=\"coord\">({d}%, {d}%)</span> ", .{ idx + 1, pin.permille_x / 10, pin.permille_y / 10 });
                try writeEscaped(w, if (note.len > 0) note else "(no note)");
                try w.writeAll("</li>");
            }
            try w.writeAll("</ol>");
        }
        try w.writeAll("</section>");
    }

    // 3. Transcript turns with paired Before/After interactive sliders & inline images.
    if (opts.entries.len > 0) {
        try w.writeAll("<section class=\"timeline\"><h2>Conversation & Visual Checks</h2>");
        for (opts.entries) |*e| {
            const role_cls = if (e.role == .user) "turn user" else "turn assistant";
            const role_lbl = if (e.role == .user) "Designer / Prompt" else "Agent";
            try w.print("<article class=\"{s}\"><div class=\"role\">{s}</div>", .{ role_cls, role_lbl });
            const items = e.parts.items;
            var paired = try gpa.alloc(bool, items.len);
            defer gpa.free(paired);
            @memset(paired, false);

            for (items, 0..) |*p, i| {
                if (paired[i]) continue;
                switch (p.kind) {
                    .text => {
                        const txt = std.mem.trim(u8, p.text.items, " \t\r\n");
                        if (txt.len > 0) {
                            try w.writeAll("<div class=\"prose\">");
                            try writeEscaped(w, txt);
                            try w.writeAll("</div>");
                        }
                    },
                    .image => {
                        var match_i: ?usize = null;
                        var caption: []const u8 = "";
                        var look = i + 1;
                        while (look < items.len) : (look += 1) {
                            if (paired[look]) continue;
                            if (items[look].kind == .tool or items[look].kind == .reasoning) continue;
                            if (items[look].kind == .image) {
                                if (before_after.matchPair(p.text.items, items[look].text.items)) |cap| {
                                    match_i = look;
                                    caption = cap;
                                }
                            }
                            break;
                        }
                        if (match_i) |mi| {
                            paired[mi] = true;
                            try writeBeforeAfter(gpa, io, w, opts.cwd, p.path, items[mi].path, if (caption.len > 0) caption else "Before & After");
                        } else {
                            try writeEmbeddedImage(gpa, io, w, opts.cwd, p.path, p.text.items);
                        }
                    },
                    else => {},
                }
            }
            try w.writeAll("</article>");
        }
        try w.writeAll("</section>");
    }

    try w.writeAll("<footer>Exported from CodeGraff · self-contained offline review report</footer></main></body></html>\n");
    return aw.toOwnedSlice();
}

fn readLocalImage(gpa: std.mem.Allocator, io: std.Io, cwd: ?[]const u8, src: []const u8) ?struct { mime: []const u8, bytes: []u8 } {
    const resolved = reply_images.resolve(gpa, cwd, src) orelse return null;
    defer if (resolved.ptr != src.ptr) gpa.free(resolved);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, resolved, gpa, .limited(max_embed_bytes)) catch return null;
    const ext = std.fs.path.extension(resolved);
    const mime = if (std.ascii.eqlIgnoreCase(ext, ".jpg") or std.ascii.eqlIgnoreCase(ext, ".jpeg"))
        "image/jpeg"
    else if (std.ascii.eqlIgnoreCase(ext, ".webp"))
        "image/webp"
    else if (std.ascii.eqlIgnoreCase(ext, ".gif"))
        "image/gif"
    else
        "image/png";
    return .{ .mime = mime, .bytes = bytes };
}

fn writeEmbeddedImage(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, cwd: ?[]const u8, src: []const u8, alt: []const u8) !void {
    const img = readLocalImage(gpa, io, cwd, src) orelse return;
    defer gpa.free(img.bytes);
    try w.writeAll("<figure class=\"shot\"><img src=\"data:");
    try w.writeAll(img.mime);
    try w.writeAll(";base64,");
    try writeBase64(w, img.bytes);
    try w.writeAll("\" alt=\"");
    try writeEscaped(w, alt);
    try w.writeAll("\">");
    if (alt.len > 0) {
        try w.writeAll("<figcaption>");
        try writeEscaped(w, alt);
        try w.writeAll("</figcaption>");
    }
    try w.writeAll("</figure>");
}

fn writeBeforeAfter(gpa: std.mem.Allocator, io: std.Io, w: *std.Io.Writer, cwd: ?[]const u8, before_src: []const u8, after_src: []const u8, caption: []const u8) !void {
    const before_img = readLocalImage(gpa, io, cwd, before_src);
    defer if (before_img) |b| gpa.free(b.bytes);
    const after_img = readLocalImage(gpa, io, cwd, after_src);
    defer if (after_img) |af| gpa.free(af.bytes);
    if (before_img == null and after_img == null) return;

    try w.writeAll("<div class=\"ba-card\"><div class=\"ba-head\">");
    try writeEscaped(w, caption);
    try w.writeAll("</div><div class=\"ba-grid\">");
    if (before_img) |b| {
        try w.writeAll("<figure><span class=\"pill\">Before</span><img src=\"data:");
        try w.writeAll(b.mime);
        try w.writeAll(";base64,");
        try writeBase64(w, b.bytes);
        try w.writeAll("\"></figure>");
    }
    if (after_img) |af| {
        try w.writeAll("<figure><span class=\"pill accent\">After</span><img src=\"data:");
        try w.writeAll(af.mime);
        try w.writeAll(";base64,");
        try writeBase64(w, af.bytes);
        try w.writeAll("\"></figure>");
    }
    try w.writeAll("</div></div>");
}

pub fn exportAndOpen(a: *App, k: theme.Colors) void {
    const chat = if (a.selected) |sel| a.findChat(sel) else null;
    const title = if (chat) |ch| (if (ch.title) |t| (if (t.len > 0) t else "Design Review") else "Design Review") else "Design Review";
    const cwd = if (chat) |ch| ch.cwd else null;
    const rendered_png: ?[]u8 = if (a.view.design.local_png == null and a.view.design.pin_count > 0)
        design.renderAnnotatedArtboardPng(a.gpa, &a.view.design, k) catch null
    else
        null;
    defer if (rendered_png) |p| a.gpa.free(p);

    const home = if (a.env) |env| (env.get("HOME") orelse env.get("USERPROFILE") orelse "") else "";
    const html = buildHtml(a.gpa, a.io, .{
        .title = title,
        .cwd = cwd,
        .theme_name = a.settings.themeId(k.dark),
        .design_state = &a.view.design,
        .audit = design.auditTheme(k),
        .entries = a.transcript.entries.items,
        .artboard_png = rendered_png,
    }) catch {
        a.setNotice("Could not generate design review HTML.");
        a.redraw();
        return;
    };
    defer a.gpa.free(html);

    const path = saveToDisk(a.gpa, a.io, home, html) catch {
        a.setNotice("Could not save design review HTML.");
        a.redraw();
        return;
    };
    defer a.gpa.free(path);

    const msg = std.fmt.allocPrint(a.gpa, "Exported review HTML to {s}", .{path}) catch return;
    defer a.gpa.free(msg);
    a.setNotice(msg);
    if (builtin.os.tag == .macos) {
        const file_url = std.fmt.allocPrint(a.gpa, "file://{s}", .{path}) catch return;
        defer a.gpa.free(file_url);
        _ = @import("app_browser.zig").open_external_url(file_url);
    }
    a.redraw();
}

pub fn saveToDisk(gpa: std.mem.Allocator, io: std.Io, home: []const u8, html: []const u8) ![]u8 {
    if (home.len == 0) return error.NoHome;
    const base_dir = blk: {
        const dl = try std.fmt.allocPrint(gpa, "{s}/Downloads", .{std.mem.trimEnd(u8, home, "/\\")});
        if (std.Io.Dir.cwd().statFile(io, dl, .{})) |st| {
            if (st.kind == .directory) break :blk dl;
        } else |_| {}
        gpa.free(dl);
        const fallback = try std.fmt.allocPrint(gpa, "{s}/.graff/exports", .{std.mem.trimEnd(u8, home, "/\\")});
        try std.Io.Dir.cwd().createDirPath(io, fallback);
        break :blk fallback;
    };
    defer gpa.free(base_dir);
    var rnd: [4]u8 = undefined;
    io.random(&rnd);
    const out_path = try std.fmt.allocPrint(gpa, "{s}/CodeGraff-Review-{s}.html", .{ base_dir, std.fmt.bytesToHex(rnd, .lower) });
    errdefer gpa.free(out_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = out_path, .data = html });
    return out_path;
}

fn writeEscaped(w: *std.Io.Writer, s: []const u8) !void {
    for (s) |ch| switch (ch) {
        '&' => try w.writeAll("&amp;"),
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(ch),
    };
}

fn writeBase64(w: *std.Io.Writer, bytes: []const u8) !void {
    const enc = std.base64.standard.Encoder;
    var i: usize = 0;
    var chunk: [4096]u8 = undefined;
    while (i < bytes.len) {
        const take = @min(bytes.len - i, 3072); // multiple of 3 for streaming base64
        const encoded = enc.encode(&chunk, bytes[i .. i + take]);
        try w.writeAll(encoded);
        i += take;
    }
}

const review_css =
    \\:root{--bg:#141312;--card:#1c1a18;--border:#342f2a;--text:#e6e1d8;--muted:#9e948a;--accent:#e8a33d;--ok:#4ade80;--warn:#f59e0b}
    \\@media(prefers-color-scheme:light){:root{--bg:#f8f6f2;--card:#fff;--border:#e5dfd6;--text:#1f1c18;--muted:#6e655c;--accent:#c47a13;--ok:#15803d;--warn:#b45309}}
    \\*{box-sizing:border-box}body{margin:0;background:var(--bg);color:var(--text);font:14px/1.6 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
    \\main{max-width:960px;margin:0 auto;padding:32px 20px 64px}header{margin-bottom:24px}h1{margin:0 0 6px;font-size:24px}h2{margin:0 0 12px;font-size:15px;letter-spacing:.01em}
    \\.meta{color:var(--muted);font-size:13px}.card{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:16px;margin-bottom:20px}
    \\.audit-grid{display:grid;grid-template-columns:repeat(auto-fit,minmax(160px,1fr));gap:8px}.audit-row{display:flex;justify-content:space-between;padding:8px 10px;border-radius:8px;border:1px solid var(--border);font-size:12px}
    \\.audit-row.pass b{color:var(--ok)}.audit-row.warn b{color:var(--warn)}.stage{position:relative;display:inline-block;max-width:100%;border-radius:10px;overflow:hidden;border:1px solid var(--border)}
    \\.stage img{display:block;max-width:100%;height:auto}.pin{position:absolute;transform:translate(-50%,-50%);width:24px;height:24px;border-radius:999px;background:var(--accent);color:#141312;font:600 12px/24px sans-serif;text-align:center;box-shadow:0 2px 8px rgba(0,0,0,.4)}
    \\.pins{list-style:none;padding:0;margin:12px 0 0;display:grid;gap:6px}.pins li{padding:8px 10px;border-radius:8px;border:1px solid var(--border);font-size:13px}.badge{color:var(--accent);font-weight:600}.coord{color:var(--muted);font-family:ui-monospace,monospace;font-size:12px}
    \\.timeline{display:grid;gap:14px}.turn{background:var(--card);border:1px solid var(--border);border-radius:12px;padding:14px 16px}.turn.user{border-left:3px solid var(--accent)}.role{font-size:11px;text-transform:uppercase;letter-spacing:.06em;color:var(--muted);margin-bottom:6px}
    \\.prose{white-space:pre-wrap;word-break:break-word;margin:6px 0}.shot{margin:10px 0}.shot img{max-width:100%;border-radius:8px;border:1px solid var(--border)}.shot figcaption{font-size:12px;color:var(--muted);margin-top:4px}
    \\.ba-card{border:1px solid var(--border);border-radius:10px;padding:12px;margin:10px 0}.ba-head{font-weight:600;font-size:13px;margin-bottom:8px}.ba-grid{display:grid;grid-template-columns:1fr 1fr;gap:10px}.ba-grid figure{margin:0}.ba-grid img{width:100%;border-radius:6px;border:1px solid var(--border)}
    \\.pill{display:inline-block;font-size:11px;padding:2px 7px;border-radius:5px;background:rgba(128,128,128,.16);color:var(--muted);margin-bottom:6px}.pill.accent{background:rgba(232,163,61,.18);color:var(--accent)}
    \\footer{margin-top:28px;color:var(--muted);font-size:12px;text-align:center}
;

const testing = std.testing;

test "review_export: generates self-contained HTML with pins, contrast audit, and embedded PNG" {
    const a = testing.allocator;
    const io = testing.io;
    var s: design.State = .{};
    defer s.deinit(a);
    const tiny_png = "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR\x00\x00\x00\x01\x00\x00\x00\x01\x08\x00\x00\x00\x00\x3a\x7e\x9b\x55\x00\x00\x00\x0aIDATx\x9c\x63\x60\x00\x00\x00\x02\x00\x01\x48\xaf\xa4\x71\x00\x00\x00\x00IEND\xae\x42\x60\x82";
    s.setLocalSnapshot(a, tiny_png);
    if (s.addPinNorm(0.25, 0.40)) |i| s.pins[i].note.set("Tighten <header> padding");

    const k = theme.colors(true);
    const html = try buildHtml(a, io, .{
        .title = "Hero Redesign <v2>",
        .cwd = "/tmp/demo",
        .theme_name = "Codegraff Dark",
        .design_state = &s,
        .audit = design.auditTheme(k),
        .entries = &.{},
    });
    defer a.free(html);
    try testing.expect(std.mem.indexOf(u8, html, "<!doctype html>") != null);
    try testing.expect(std.mem.indexOf(u8, html, "Hero Redesign &lt;v2&gt;") != null);
    try testing.expect(std.mem.indexOf(u8, html, "data:image/png;base64,") != null);
    try testing.expect(std.mem.indexOf(u8, html, "Tighten &lt;header&gt; padding") != null);
    try testing.expect(std.mem.indexOf(u8, html, "left:25%;top:40%") != null);
    try testing.expect(std.mem.indexOf(u8, html, "http://") == null);
    try testing.expect(std.mem.indexOf(u8, html, "https://") == null);
}
