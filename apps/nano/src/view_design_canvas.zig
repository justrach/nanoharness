//! Paper.design-inspired responsive design canvas and theme inspector inside
//! Nano's right host surface (`.design_canvas` tab kind). Its own chrome
//! keeps `DESIGN.md`'s rules: every control a 32 px target from the shared
//! kit, three type sizes in two weights, and one lit control in the toolbar
//! (`tests_design_canvas.zig`).
const std = @import("std");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const ux = @import("ux_rules.zig").DesignCanvas;
const design = @import("design_canvas.zig");
const groups = @import("control_group.zig");
const App = @import("app.zig").App;

const inner_radius: f32 = @floatFromInt(design.inner_radius);
const presets = [_]ux.ArtboardPreset{ .mobile, .tablet, .desktop };

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors) void {
    const s = &a.view.design;

    const root = ui.div(c).column().wFull().grow().h(0).bg(k.panel);
    defer root.end();

    toolbar(c, a, k, s);
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);

    const body = ui.div(c).row().wFull().grow().h(0).clip();
    defer body.end();

    stage(c, a, k, s);
    if (s.show_inspector) {
        _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .fill, .background = k.border }, .none, null);
        inspectorDrawer(c, a, k, s, design.auditTheme(k));
    }
}

fn toolbar(c: *ui.Context, a: *App, k: theme.Colors, s: *design.State) void {
    const bar = ui.div(c).row().wFull().h(44).px(8).gap(4).itemsCenter().bg(k.shell);
    defer bar.end();

    // Artboard widths (Paper.design frames): the house "pick one of N".
    const widths = [_]groups.Option{ .{ .label = "390" }, .{ .label = "768" }, .{ .label = "1440" } };
    const at = std.mem.indexOfScalar(ux.ArtboardPreset, &presets, s.preset) orelse 0;
    if (groups.pick(c, k, "Artboard width", &widths, at, true, .radio_button, .settings)) |i| {
        s.setPreset(presets[i]);
        a.redraw();
    }

    // Zoom: out, the level (a click returns to 100%), in. The level keeps
    // its width from 25% to 400%, so Zoom in stays under the pointer.
    if (kit.iconButton(c, k, .minus, .{ .size = kit.hit_target, .icon = 14, .tip = .{ .text = "Zoom out" } })) {
        s.stepZoom(false);
        a.redraw();
    }
    if (kit.actionButton(c, k, c.print("{d}%", .{s.zoom_pct}), .{
        .kind = .quiet,
        .key = "design-zoom-reset",
        .tip = "Reset zoom to 100%",
        .tabular = true,
        .min_w = 56,
    })) {
        s.resetZoom();
        a.redraw();
    }
    if (kit.iconButton(c, k, .plus, .{ .size = kit.hit_target, .icon = 14, .tip = .{ .text = "Zoom in" } })) {
        s.stepZoom(true);
        a.redraw();
    }

    ui.spacer(c);

    // Pin mode is this control's own state: the one lit thing in the bar.
    const pin_label = if (s.pin_count > 0) c.print("Pin ({d})", .{s.pin_count}) else "Pin";
    if (kit.actionButton(c, k, pin_label, .{
        .kind = .quiet,
        .icon = .pin,
        .selected = s.pin_mode,
        .key = "design-pin-toggle",
        .tip = if (s.pin_mode) "Stop pinning" else "Click the artboard to pin a note",
        .tabular = true,
    })) {
        s.pin_mode = !s.pin_mode;
        a.redraw();
    }
    // The open drawer is its own state; lighting this too would give the
    // bar a second lit control beside Pin.
    if (kit.iconButton(c, k, .checklist, .{
        .size = kit.hit_target,
        .icon = 16,
        .tip = .{ .text = if (s.show_inspector) "Hide inspector" else "Show inspector" },
    })) {
        s.show_inspector = !s.show_inspector;
        a.redraw();
    }
    if (kit.actionButton(c, k, "Exit", .{ .kind = .quiet, .tip = "Exit Design mode" })) {
        a.settings.applyUiMode(.zen);
        @import("app_panels.zig").closeDesignCanvas(a);
        a.redraw();
    }
}

fn stage(c: *ui.Context, a: *App, k: theme.Colors, s: *design.State) void {
    ui.key(c, "design-canvas-stage");
    const area = ui.div(c).column().grow().w(0).hFull().bg(k.ink(if (k.dark) 0.03 else 0.025)).clip().control().wheel();
    defer area.end();

    const rect = c.rects.get(c.node(area.index).id) orelse ui.Rect{ .x = 0, .y = 0, .w = 600, .h = 600 };

    // Mouse wheel zooms or pans on the canvas.
    if (area.hovered() and c.input.scroll.y != 0) {
        if (c.input.cmd or c.input.ctrl) {
            s.stepZoom(c.input.scroll.y > 0);
        } else {
            s.pan_y = std.math.clamp(s.pan_y + c.input.scroll.y, -480, 480);
            s.pan_x = std.math.clamp(s.pan_x + c.input.scroll.x, -480, 480);
        }
        c.input.scroll = .{};
        c.changed = true;
    }

    // Dot-grid backdrop: faint enough to sit behind the artboard, so it has
    // no switch of its own.
    {
        const cv = ui.canvas(c, .{ .absolute = true, .width = .fill, .height = .fill });
        const step: f32 = 24;
        var gx: f32 = 16;
        while (gx < rect.w) : (gx += step) {
            var gy: f32 = 16;
            while (gy < rect.h) : (gy += step) {
                cv.line(.{ .x = gx, .y = gy }, .{ .x = gx + 0.1, .y = gy }, .{ .width = 1.8, .color = k.muted.alpha(0.14) });
            }
        }
    }

    const art = ux.presetSize(s.preset);
    const scale_fit = @min((@max(rect.w - 48, 120)) / @as(f32, @floatFromInt(art.w)), (@max(rect.h - 64, 120)) / @as(f32, @floatFromInt(art.h)));
    const scale = scale_fit * (@as(f32, @floatFromInt(s.zoom_pct)) / 100.0);
    const frame_w = @max(180.0, @as(f32, @floatFromInt(art.w)) * scale);
    // The preset's height is the frame's least: on a short stage the frame
    // grows to what it holds rather than cut it.
    const shape_h = @max(220.0, @as(f32, @floatFromInt(art.h)) * scale);

    // Artboard dimension label header above frame; placed with the frame.
    const hdr = ui.div(c).absolute().row().gap(6).itemsCenter();
    ui.text(c, c.print("{s}  {d}×{d}", .{ @tagName(s.preset), art.w, art.h }), .{ .size = kit.text_caption, .weight = .medium, .color = k.muted });
    hdr.end();

    ui.key(c, "design-artboard-frame");
    const board = kit.shadowLg(
        ui.div(c).absolute().w(frame_w).column().p(16).gap(12)
            .bg(k.background).border(k.border_strong).borderW(1).rounded(16).clip().control(),
    );
    defer board.end();
    c.node(board.index).style.min_height = shape_h;
    // Centred and pinned by the height it was drawn at; when that changes
    // (another preset, a resize), the frame is laid out once more.
    c.node(board.index).layout_dependent = true;
    const drawn_h = if (c.rects.get(c.node(board.index).id)) |br| br.h else 0;
    const frame_h = @max(shape_h, drawn_h);
    const ox = (rect.w - frame_w) * 0.5 + s.pan_x;
    const oy = @max(18.0, (rect.h - frame_h) * 0.5 + s.pan_y);
    _ = hdr.offset(ox, @max(2, oy - 18));
    _ = board.offset(ox, oy);

    if (s.pin_mode and board.clicked()) {
        if (c.rects.get(c.node(board.index).id)) |br| {
            const nx = (c.input.mouse.x - br.x) / @max(br.w, 1);
            const ny = (c.input.mouse.y - br.y) / @max(br.h, 1);
            _ = s.addPinNorm(nx, ny);
            a.redraw();
        }
    }

    // Live artboard content: local preview capture, browse.app snapshot, or theme token specimen.
    const browse_snap = if (s.source == .browse_snapshot)
        (if (a.browse_conn) |bc| bc.snapshotCopy(c.alloc()) else null)
    else
        null;

    if (s.source == .local_preview) {
        if (s.local_png) |png| {
            const title = if (s.preview_url.text().len > 0) s.preview_url.text() else "Local preview";
            kit.ellipsisText(c, title, .{ .size = kit.text_caption, .weight = .medium, .color = k.muted }, @max(80, frame_w - 32));
            _ = ui.image(c, .{
                .key = c.print("design-local-{d}", .{s.local_png_seq}),
                .source = .{ .encoded = png },
                .box = .{ .w = @max(120, frame_w - 32), .h = @max(120, shape_h - 60) },
                .radius = inner_radius,
            });
        } else {
            artboardLocalPreviewEmpty(c, a, k, s, frame_w);
        }
    } else if (browse_snap) |img| {
        ui.text(c, if (img.title.len > 0) img.title else img.url, .{ .size = kit.text_caption, .weight = .medium, .color = k.muted });
        _ = ui.image(c, .{
            .key = c.print("design-browse-{d}", .{img.seq}),
            .source = .{ .encoded = img.png },
            .box = .{ .w = @max(120, frame_w - 32), .h = @max(120, shape_h - 60) },
            .radius = inner_radius,
        });
    } else {
        artboardThemeSpecimen(c, k, s, frame_w);
    }

    if (s.source == .browse_snapshot and s.show_dom_overlay) if (a.browse_conn) |bc| {
        var nodes: [8]@import("browse_connect.zig").StyleNode = undefined;
        const ncount = bc.inspectCopy(&nodes);
        if (ncount > 0) {
            const ov = ui.div(c).absolute().offset(10, @max(10, frame_h - 30 - @as(f32, @floatFromInt(@min(ncount, 3))) * 22)).column().gap(4);
            defer ov.end();
            for (nodes[0..@min(ncount, 3)], 0..) |nd, ni| {
                ui.key(c, c.print("dom-ov-{d}", .{ni}));
                const tag_pill = ui.div(c).row().h(20).px(6).gap(4).itemsCenter().rounded(5)
                    .bg(k.shell.alpha(0.9)).border(if (nd.hit_ok) k.success.alpha(0.5) else k.warning.alpha(0.6)).borderW(1);
                ui.text(c, c.print("<{s}> {d}px r={d}", .{ nd.tagSlice(), nd.font_size_px, nd.radius_px }), .{
                    .size = kit.text_caption,
                    .mono = true,
                    .color = if (nd.hit_ok) k.text else k.warning,
                });
                tag_pill.end();
            }
        }
    };

    // Spatial numbered callout pins overlaid on the artboard.
    const on_accent = k.onAccent();
    // The badge keeps its 22 px; its target grows around it to 32 (rule 1).
    const hit = kit.hit_target;
    for (s.pins[0..s.pin_count], 0..) |pin, idx| {
        const px = std.math.clamp(pin.x * frame_w - hit / 2, 0, @max(0, frame_w - hit));
        const py = std.math.clamp(pin.y * frame_h - hit / 2, 0, @max(0, frame_h - hit));
        ui.key(c, c.print("design-pin-{d}", .{idx}));
        const selected = if (s.focus_pin) |fp| fp == idx else false;
        const target = ui.div(c).absolute().offset(px, py).size(hit, hit).center().control();
        const badge = ui.div(c).row().size(22, 22).center().roundedFull()
            .bg(if (selected) k.text else k.accent).border(k.background).borderW(1.5);
        ui.text(c, c.print("{d}", .{idx + 1}), .{ .size = kit.text_caption, .weight = .medium, .tabular = true, .color = if (selected) k.background else on_accent });
        badge.end();
        if (target.clicked()) {
            s.focus_pin = idx;
            a.redraw();
        }
        target.end();
    }
}

fn artboardThemeSpecimen(c: *ui.Context, k: theme.Colors, s: *const design.State, frame_w: f32) void {
    // Showcase active theme surface tokens + 2x2 swatches + concentric Dia specimen.
    // It fills the frame's height, its sample prompt card at the foot.
    const hero = ui.div(c).column().wFull().grow().p(12).gap(8).rounded(inner_radius)
        .bg(k.composer).border(k.border).borderW(1);
    defer hero.end();
    {
        const row = ui.div(c).row().wFull().itemsCenter().gap(6);
        defer row.end();
        const dot = ui.div(c).row().size(18, 18).rounded(5).bg(k.accent);
        dot.end();
        kit.ellipsisText(c, "Design Token Stage", .{ .size = kit.text_title, .weight = .medium, .color = k.text }, @max(80, frame_w - 110));
    }
    ui.text(c, c.print("Artboard {s} · 16px outer -> {d}px concentric", .{ @tagName(s.preset), design.inner_radius }), .{
        .size = kit.text_caption,
        .wrap = true,
        .color = k.muted,
    });

    // 2x2 Swatch Specimen Grid (never collides on narrow 390px mobile artboard)
    const swatch_rows = .{
        .{ .{ "Surface", k.background }, .{ "Composer", k.composer } },
        .{ .{ "Accent", k.accent }, .{ "Ink", k.text } },
    };
    inline for (swatch_rows) |pair| {
        const r = ui.div(c).row().wFull().gap(6);
        defer r.end();
        inline for (pair) |sw| {
            const card = ui.div(c).column().grow().w(0).p(6).gap(4).rounded(8).bg(k.ink(0.04)).border(k.border).borderW(1);
            defer card.end();
            ui.div(c).wFull().h(16).rounded(4).bg(sw[1]).border(k.border).borderW(1).end();
            ui.text(c, sw[0], .{ .size = kit.text_caption, .color = k.muted });
        }
    }

    // Concentric Composer & Hit Target Specimen
    ui.spacer(c);
    const comp = ui.div(c).column().wFull().p(10).gap(8).rounded(inner_radius).bg(k.background).border(k.border).borderW(1);
    defer comp.end();
    ui.text(c, "Sample prompt card", .{ .size = kit.text_caption, .color = k.muted });
    const cta = ui.div(c).row().wFull().h(32).px(10).center().rounded(8).bg(k.accent);
    ui.text(c, "Apply tokens (>= 32px)", .{ .size = kit.text_caption, .weight = .medium, .color = k.onAccent() });
    cta.end();
}

fn artboardLocalPreviewEmpty(c: *ui.Context, a: *App, k: theme.Colors, s: *const design.State, frame_w: f32) void {
    const hero = ui.div(c).column().wFull().grow().p(12).gap(10).center().rounded(inner_radius)
        .bg(k.composer).border(k.border).borderW(1);
    defer hero.end();
    icons.icon(c, .globe, 22, k.muted, 0);
    const label = if (s.preview_url.text().len > 0)
        s.preview_url.text()
    else if (a.previews.services.len > 0)
        a.previews.services[0].url
    else
        "No local preview captured yet";
    kit.ellipsisText(c, label, .{ .size = kit.text_body, .weight = .medium, .color = k.text }, @max(80, frame_w - 48));
    const msg_box = ui.div(c).w(@max(120, frame_w - 64));
    ui.text(c, "Open a localhost dev server in the Browser tab and click Send to Design to capture live pixels here.", .{
        .size = kit.text_caption,
        .wrap = true,
        .color = k.muted,
    });
    msg_box.end();
    if (@import("app_browser.zig").findActiveLocalPreview(a)) |b| {
        if (kit.actionButton(c, k, "Capture preview", .{ .icon = .refresh, .key = "design-capture-local" })) {
            @import("app_browser.zig").captureForDesignCanvas(a, b);
        }
    } else if (a.previews.services.len > 0) {
        if (kit.actionButton(c, k, "Open live preview", .{ .icon = .globe, .key = "design-open-live-preview" })) {
            _ = @import("app_previews.zig").openFirst(a);
        }
    }
}

/// A drawer section's name: sentence case, in the caption size.
fn sectionLabel(c: *ui.Context, k: theme.Colors, label: []const u8) void {
    ui.text(c, label, .{ .size = kit.text_caption, .line_height = 14, .weight = .medium, .color = k.muted });
}

fn inspectorDrawer(c: *ui.Context, a: *App, k: theme.Colors, s: *design.State, audit: design.Audit) void {
    const drawer = ui.div(c).column().w(232).hFull().p(10).gap(12).bg(k.shell).scrollY();
    defer drawer.end();

    // 1. The open theme's text colours, each measured against its surface.
    {
        const sec = ui.div(c).column().wFull().gap(4);
        defer sec.end();
        sectionLabel(c, k, "Contrast");
        for (audit.pairs) |pair| {
            ui.key(c, pair.name);
            const row = ui.div(c).row().wFull().h(28).px(8).gap(8).itemsCenter().rounded(kit.radius_control).bg(k.ink(0.04));
            defer row.end();
            icons.icon(c, if (pair.passed) .check else .@"danger-triangle", 13, if (pair.passed) k.success else k.warning, 0);
            kit.ellipsisText(c, pair.name, .{ .size = kit.text_body, .line_height = 16, .color = k.text }, 124);
            ui.spacer(c);
            ui.text(c, c.print("{d}.{d:0>2}:1", .{ pair.ratio_x100 / 100, pair.ratio_x100 % 100 }), .{
                .size = kit.text_body,
                .line_height = 16,
                .tabular = true,
                .color = if (pair.passed) k.muted else k.text,
            });
        }
        if (audit.failing() > 0) {
            const note = ui.div(c).w(212);
            ui.text(c, "Text needs 4.5:1 to meet WCAG AA.", .{ .size = kit.text_caption, .wrap = true, .color = k.muted });
            note.end();
        }
    }

    // 2. What the artboard shows.
    {
        const sec = ui.div(c).column().wFull().gap(6);
        defer sec.end();
        sectionLabel(c, k, "Source");
        const sources = [_]groups.Option{ .{ .label = "Tokens" }, .{ .label = "App" }, .{ .label = "Browse" } };
        if (groups.pick(c, k, "Canvas source", &sources, @backingInt(s.source), true, .radio_button, .settings)) |i| {
            s.source = switch (i) {
                0 => .theme_preview,
                1 => .local_preview,
                else => .browse_snapshot,
            };
            if (s.source == .local_preview) {
                if (@import("app_browser.zig").findActiveLocalPreview(a)) |b| {
                    @import("app_browser.zig").captureForDesignCanvas(a, b);
                }
            } else if (s.source == .browse_snapshot) if (a.browse_conn) |bc| {
                _ = bc.refreshScreenshot() catch {};
            };
            a.redraw();
        }

        if (s.source == .local_preview) {
            const local_row = ui.div(c).row().wFull().gap(4).itemsCenter();
            if (@import("app_browser.zig").findActiveLocalPreview(a)) |b| {
                if (kit.actionButton(c, k, "Recapture", .{ .icon = .refresh, .key = "design-recapture-local" })) {
                    @import("app_browser.zig").captureForDesignCanvas(a, b);
                }
            } else if (a.previews.services.len > 0) {
                if (kit.actionButton(c, k, "Open preview", .{ .icon = .globe, .key = "design-open-preview-drawer" })) {
                    _ = @import("app_previews.zig").openFirst(a);
                }
            }
            local_row.end();
        }

        if (kit.actionButton(c, k, "Backdrop & Scene Studio…", .{ .icon = .tuning })) @import("view_custom_theme_studio.zig").open(a);

        if (s.source == .browse_snapshot) {
            sectionLabel(c, k, "Live DOM styles");
            const dom_row = ui.div(c).row().wFull().gap(4).itemsCenter();
            if (kit.actionButton(c, k, "Overlay", .{ .kind = .quiet, .selected = s.show_dom_overlay, .tip = if (s.show_dom_overlay) "Hide styles on the artboard" else "Show styles on the artboard" })) {
                s.show_dom_overlay = !s.show_dom_overlay;
                a.redraw();
            }
            if (kit.actionButton(c, k, "Sync DOM", .{})) {
                if (a.browse_conn) |bc| bc.spawnOp(.inspect_styles, "", 0, 0);
            }
            dom_row.end();
            if (a.browse_conn) |bc| {
                var nodes: [8]@import("browse_connect.zig").StyleNode = undefined;
                const ncount = bc.inspectCopy(&nodes);
                if (ncount == 0) {
                    const msg_box = ui.div(c).w(212);
                    ui.text(c, "Click Sync DOM after connecting browse.app to inspect live CSS & hit targets.", .{ .size = kit.text_caption, .wrap = true, .color = k.muted });
                    msg_box.end();
                } else {
                    for (nodes[0..@min(ncount, 4)], 0..) |nd, ni| {
                        ui.key(c, c.print("dom-row-{d}", .{ni}));
                        const nrow = ui.div(c).row().wFull().p(5).gap(6).itemsCenter().rounded(kit.radius_control).bg(k.ink(0.04));
                        icons.icon(c, if (nd.hit_ok) .check else .@"danger-triangle", 11, if (nd.hit_ok) k.success else k.warning, 0);
                        kit.ellipsisText(c, c.print("<{s}> {d}px r={d} ({d}×{d})", .{ nd.tagSlice(), nd.font_size_px, nd.radius_px, nd.w, nd.h }), .{ .size = kit.text_caption, .mono = true, .color = k.text }, 182);
                        nrow.end();
                    }
                }
            }
        }
    }

    // 3. Pins and their notes.
    {
        const sec = ui.div(c).column().wFull().gap(6);
        defer sec.end();
        // As tall with Clear as without, so the first pin doesn't move the list.
        const hdr = ui.div(c).row().wFull().h(kit.hit_target).itemsCenter();
        sectionLabel(c, k, "Pins");
        ui.spacer(c);
        if (s.pin_count > 0) {
            if (kit.actionButton(c, k, "Clear", .{ .kind = .quiet, .tip = "Remove every pin" })) {
                s.clearPins();
                a.redraw();
            }
        }
        hdr.end();

        if (s.pin_count == 0) {
            const box = ui.div(c).w(212);
            ui.text(c, "Turn on Pin, then click the artboard to leave a note.", .{ .size = kit.text_caption, .wrap = true, .color = k.muted });
            box.end();
        } else {
            var remove_idx: ?usize = null;
            for (s.pins[0..s.pin_count], 0..) |*pin, idx| {
                ui.key(c, c.print("dpin-{d}", .{idx}));
                const card = ui.div(c).column().wFull().pl(8).pb(8).gap(2).rounded(kit.radius_control).bg(k.ink(0.04));
                defer card.end();
                const top = ui.div(c).row().wFull().itemsCenter().gap(4);
                ui.text(c, c.print("#{d} ({d}%, {d}%)", .{ idx + 1, pin.permille_x / 10, pin.permille_y / 10 }), .{ .size = kit.text_caption, .weight = .medium, .tabular = true, .color = k.accent });
                ui.spacer(c);
                if (kit.iconButton(c, k, .close, .{ .size = kit.hit_target, .icon = 12, .label = "Remove pin" })) remove_idx = idx;
                top.end();
                const note = ui.div(c).row().wFull().pr(8);
                // A note wraps onto further lines rather than clip at the
                // card's edge; Return still ends it, Shift-Return breaks a line.
                _ = ui.textField(c, &pin.note, .{
                    .placeholder = "Describe fix…",
                    .placeholder_color = k.faint,
                    .width = .fill,
                    .bare = true,
                    .size = kit.text_body,
                    .line_height = 16,
                    .multiline = true,
                    .max_lines = 4,
                });
                note.end();
            }
            if (remove_idx) |ri| {
                s.removePin(ri);
                a.redraw();
            }
            if (kit.actionButton(c, k, "Send critique to chat", .{ .kind = .primary, .icon = .@"arrow-up", .key = "design-send-to-agent" })) sendCritiqueToComposer(a, s, k);
        }
        if (kit.actionButton(c, k, "Export review HTML", .{ .kind = .quiet, .icon = .@"arrow-up-right", .key = "design-export-html", .tip = "Save a self-contained HTML design review report" })) {
            @import("review_export.zig").exportAndOpen(a, k);
        }
    }
}

fn sendCritiqueToComposer(a: *App, s: *design.State, k: theme.Colors) void {
    const formatted = design.formatFeedback(a.gpa, s, k) catch return;
    defer a.gpa.free(formatted);

    // Stage captured local preview, browse.app snapshot, or annotated token artboard PNG.
    var staged_live = false;
    if (s.source == .local_preview) if (s.local_png) |png| {
        if (png.len > 0) {
            @import("app_attachments.zig").stage(a, "design-canvas-critique.png", png) catch {};
            staged_live = true;
        }
    };
    if (!staged_live and s.source == .browse_snapshot) if (a.browse_conn) |bc| {
        if (bc.snapshotCopy(a.gpa)) |snap| {
            defer {
                a.gpa.free(snap.png);
                a.gpa.free(snap.title);
                a.gpa.free(snap.url);
            }
            if (snap.png.len > 0) {
                @import("app_attachments.zig").stage(a, "design-canvas-critique.png", snap.png) catch {};
                staged_live = true;
            }
        }
    };
    if (!staged_live) {
        if (design.renderAnnotatedArtboardPng(a.gpa, s, k)) |png| {
            defer a.gpa.free(png);
            @import("app_attachments.zig").stage(a, "design-canvas-critique.png", png) catch {};
        } else |_| {}
    }

    const cur = std.mem.trim(u8, a.composer.text(), " \t\r\n");
    if (cur.len == 0) {
        a.composer.set(formatted);
    } else {
        const joined = std.fmt.allocPrint(a.gpa, "{s}\n\n{s}", .{ cur, formatted }) catch return;
        defer a.gpa.free(joined);
        a.composer.set(joined);
    }
    a.view.focus_composer = true;
    a.redraw();
}
