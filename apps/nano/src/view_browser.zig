//! Native browser chrome; WebKit occupies only the content rectangle.
const std = @import("std");
const builtin = @import("builtin");
const ui = @import("nanoui").ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const icons = @import("icons.zig");
const App = @import("app.zig").App;
const Browser = @import("app_browser.zig").Browser;
const ux = @import("ux_rules.zig").BrowseConnect;
const browse_connect = @import("browse_connect.zig");

const browser = @import("app_browser.zig");
const previews = @import("app_previews.zig");
const activate = @import("control_behavior.zig").activate;

fn targetWidth(target: browser.WebPreviewTarget) f32 {
    return if (target == .site) 154 else 108;
}

pub fn launcherWidth(a: *const App) f32 {
    if (browser.activeWebPreview(a) != null) return 0;
    return targetWidth(browser.webPreviewTarget(a) orelse return 0);
}

/// When the pane is still open on another chat's preview, the chat no
/// longer owns a single title slot. Offer the switch in the utility row.
pub fn switchPreviewWidth(a: *const App) f32 {
    if (a.view.full_screen or !a.panels.host_open or a.panels.active >= a.panels.tabs.items.len) return 0;
    const b = a.panels.tabs.items[a.panels.active].browser orelse return 0;
    if (!b.web_preview or b.belongsTo(a.selected)) return 0;
    return launcherWidth(a);
}

pub fn launcher(c: *ui.Context, a: *App, k: theme.Colors) void {
    drawLauncher(c, a, k, false, kit.hit_target);
}

pub fn drawLauncher(c: *ui.Context, a: *App, k: theme.Colors, icon_only: bool, height: f32) void {
    const target = browser.webPreviewTarget(a) orelse return;
    const hint = if (icon_only and target == .site)
        c.print("Web preview · port {d}", .{target.site.port})
    else if (target == .retained) "Resume this chat’s web preview" else "Open a website beside this chat";
    ui.key(c, "web-preview-launcher");
    const button = @import("view_tooltip.zig").on(
        kit.pressFeedback(ui.div(c).row().size(if (icon_only) kit.hit_target else targetWidth(target), height).center().gap(6).rounded(7).hover(k.hover).control()),
        k,
        .{ .text = hint },
    );
    defer button.end();
    icons.icon(c, .globe, 14, k.muted, 0);
    if (!icon_only) {
        ui.text(c, "Web preview", .{ .size = 12, .weight = .medium, .color = k.muted });
        if (target == .site) ui.text(c, c.print(":{d}", .{target.site.port}), .{ .size = 11, .tabular = true, .color = k.muted });
    }
    const ix = c.a11y_items.items.len;
    if (activate(c, button, k, "Web preview", true, false)) browser.openWebPreview(a);
    if (c.a11y_items.items.len > ix) c.a11y_items.items[ix].hint = hint;
}

/// Resolve against the current watch snapshot on every frame, including the
/// activation frame. A service disappearing never leaves a stored URL behind.
fn suggestions(c: *ui.Context, b: *Browser) []const previews.Service {
    if (b.suggestion == null or b.address.text().len == 0) return &.{};
    const a = b.app;
    var matches: std.ArrayList(previews.Service) = .empty;
    for (a.previews.local_sites) |i| {
        const svc = a.previews.services[i];
        if (previews.available(a, svc) and @import("workflow_preview.zig").matchesService(svc, b.address.text()))
            matches.append(c.alloc(), svc) catch break;
    }
    return matches.items;
}

fn openAddress(c: *ui.Context, b: *Browser) void {
    const list = suggestions(c, b);
    b.navigate(if (list.len > 0) list[@min(b.suggestion.?, list.len - 1)].url else b.address.text());
}

fn drawSuggestions(c: *ui.Context, k: theme.Colors, b: *Browser) void {
    const list = suggestions(c, b);
    if (list.len == 0) return;
    const width = if (b.app.view.chrome.host_width > 0) b.app.view.chrome.host_width else 420;
    ui.key(c, "local-address-options");
    const menu = ui.div(c).column().wFull().px(4).py(4);
    defer menu.end();
    const cursor = @min(b.suggestion.?, list.len - 1);
    const first = cursor -| 4;
    for (list[first..@min(first + 5, list.len)], first..) |svc, i| {
        ui.key(c, svc.url);
        const row = ui.div(c).row().wFull().h(kit.hit_target).itemsCenter().px(8).gap(8).rounded(6).hover(k.hover).control();
        defer row.end();
        if (i == cursor) _ = row.bg(k.ink(0.07));
        ui.div(c).size(6, 6).roundedFull().bg(k.success).end();
        kit.ellipsisText(c, svc.name, .{ .size = 13, .weight = .medium, .color = k.text }, @min(216, width * 0.52));
        ui.spacer(c);
        ui.text(c, c.print(":{d}", .{svc.port}), .{ .size = 12, .tabular = true, .color = k.muted });
        if (activate(c, row, k, c.print("Open {s} at {s}", .{ svc.name, svc.url }), true, i == cursor)) {
            b.navigate(svc.url);
            break;
        }
    }
}

fn addressField(c: *ui.Context, b: *Browser, size: f32) void {
    ui.key(c, c.print("browser-address-{x}", .{@intFromPtr(b)}));
    const at = c.nodes.items.len;
    const r = ui.textField(c, &b.address, .{ .bare = true, .width = .fill, .size = size, .placeholder = "Website or localhost" });
    const id = c.node(@intCast(at)).id;
    if (b.focus_address) {
        c.focus = id;
        c.changed = true;
        b.focus_address = false;
    }
    b.editing = c.focus == id;
    if (b.web_preview or b.isLocalPreview()) {
        if (r.changed) b.suggestion = 0;
        if (b.suggestion != null and (c.input.key == .escape or c.shortcut(.{ .key = ui.Shortcut.escape }))) b.suggestion = null;
        if (b.editing and b.suggestion != null) {
            const count = suggestions(c, b).len;
            if (count > 0) {
                const i = @min(b.suggestion.?, count - 1);
                if (c.input.key == .down or c.shortcut(.{ .key = ui.Shortcut.down })) b.suggestion = (i + 1) % count;
                if (c.input.key == .up or c.shortcut(.{ .key = ui.Shortcut.up })) b.suggestion = (i + count - 1) % count;
            }
        }
    }
    if (r.submitted) {
        const starting = b.web_preview and (b.url.len == 0 or b.choosing_site);
        openAddress(c, b);
        if (starting) b.focus_address = true;
    }
}

fn startPage(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser) void {
    const body = ui.div(c).column().wFull().grow().h(0).px(24).py(24).gap(12).itemsCenter();
    defer body.end();
    const width = @min(420, @max(180, (if (a.view.chrome.host_width > 0) a.view.chrome.host_width else 520) - 48));
    const page = ui.div(c).column().w(width).gap(12);
    defer page.end();
    ui.text(c, "Open a website", .{ .size = 18, .weight = .medium, .color = k.text });
    {
        const bar = ui.div(c).row().wFull().itemsCenter().gap(8);
        defer bar.end();
        {
            const field = ui.div(c).row().grow().w(0).h(36).px(10).gap(8).itemsCenter().rounded(8).border(if (b.editing) k.accent else k.border).borderW(1).bg(k.panel);
            defer field.end();
            icons.icon(c, .globe, 15, k.muted, 0);
            addressField(c, b, 13);
        }
        if (kit.actionButton(c, k, "Open", .{ .kind = .primary, .enabled = b.address.text().len > 0, .key = "preview-open" })) openAddress(c, b);
    }
    if (b.notice.text().len > 0) ui.text(c, b.notice.text(), .{ .size = 12, .wrap = true, .color = k.danger });
    if (b.address.text().len > 0) {
        drawSuggestions(c, k, b);
    } else {
        var found = false;
        for (a.previews.services) |svc| {
            if (!previews.available(a, svc)) continue;
            if (!found) {
                ui.div(c).h(6).end();
                ui.text(c, "Running in this project", .{ .size = 12, .weight = .medium, .color = k.muted });
                found = true;
            }
            ui.key(c, svc.url);
            const row = ui.div(c).row().wFull().h(44).itemsCenter().px(12).gap(10).rounded(8).bg(k.ink(0.04)).hover(k.ink(0.09)).control();
            defer row.end();
            ui.div(c).size(7, 7).roundedFull().bg(k.success).end();
            kit.ellipsisText(c, svc.name, .{ .size = 13, .weight = .medium, .color = k.text }, width * 0.35);
            ui.spacer(c);
            kit.ellipsisText(c, svc.url["http://".len..], .{ .size = 12, .color = k.muted }, width * 0.40);
            icons.icon(c, .@"arrow-right", 14, k.muted, 0);
            if (activate(c, row, k, c.print("Open {s} at {s}", .{ svc.name, svc.url }), true, false)) b.navigate(svc.url);
        }
        if (!found) ui.text(c, "Ask CodeGraff to start your site and it will appear here.", .{ .size = 13, .wrap = true, .color = k.muted });
    }
    if (b.choosing_site and kit.actionButton(c, k, "Back to page", .{ .kind = .quiet, .icon = .@"arrow-left" })) {
        b.choosing_site = false;
        b.address.set(b.url);
        b.notice.clear();
        a.redraw();
    }
}

pub fn draw(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser) void {
    if (b.web_preview) {
        if (!b.belongsTo(a.selected)) {
            const body = ui.div(c).column().wFull().grow().center().gap(10);
            defer body.end();
            ui.text(c, "This preview belongs to another chat.", .{ .size = 13, .color = k.muted });
            if (browser.canPreview(a) and kit.actionButton(c, k, "Preview this chat", .{})) browser.openWebPreview(a);
            return;
        }
        if (b.url.len == 0 or b.choosing_site) return startPage(c, a, k, b);
    }
    if (c.shortcut(.{ .key = '-', .cmd = true })) b.applyZoom(.out);
    if (c.shortcut(.{ .key = '=', .cmd = true }) or c.shortcut(.{ .key = '+', .cmd = true, .shift = true })) b.applyZoom(.in);
    if (c.shortcut(.{ .key = '0', .cmd = true })) b.applyZoom(.reset);
    if (b.mcp_app) |s| {
        s.syncTheme(k);
        drawMcpApp(c, a, k, b, s);
        return;
    }
    // Allocate the final width once. Move the chrome within its clip while
    // the separate native view fades in at the same size it will keep.
    var preview: ?ui.Div = null;
    if (b.isLocalPreview()) {
        if (b.preview_opened == null) b.preview_opened = c.time;
        const progress = previews.revealProgress(c.time - b.preview_opened.?, c.reduced_motion);
        if (progress < 1) c.animationFrame();
        ui.key(c, "local-preview-surface");
        preview = ui.div(c).column().sizeFull().motion(.{ .x = 8 * (1 - progress), .opacity = progress });
    }
    defer if (preview) |box| box.end();
    if (b.web_preview or preview != null) {
        drawPreviewBar(c, a, k, b);
        drawSuggestions(c, k, b);
    } else {
        const bar = ui.div(c).row().wFull().h(38).px(8).gap(4).itemsCenter().border(k.border).borderW(1);
        defer bar.end();
        const is_external = !b.usesEmbeddedWebView();
        if (is_external) {
            const bc = a.ensureBrowseClient();
            const conn = bc.status() == .connected;
            if (kit.iconButton(c, k, .@"arrow-left", .{ .size = 24, .icon = 13, .tip = .{ .text = "Back" } }) and conn) bc.spawnOp(.back, "", 0, 0);
            if (kit.iconButton(c, k, .@"arrow-right", .{ .size = 24, .icon = 13, .tip = .{ .text = "Forward" } }) and conn) bc.spawnOp(.forward, "", 0, 0);
            if (kit.iconButton(c, k, .refresh, .{ .size = 24, .icon = 13, .label = "Reload", .tip = .{ .text = @import("view_tooltip.zig").withKey(c, &a.settings, "Reload", "browserReload") } }) and conn) bc.spawnOp(.reload, "", 0, 0);
        } else if (comptime builtin.os.tag == .macos) {
            const n = b.native;
            if (b.artifact_id == null) {
                if (kit.iconButton(c, k, .@"arrow-left", .{ .size = 24, .icon = 13, .tip = .{ .text = "Back" } })) if (n) |native| if (native.canBack()) native.back();
                if (kit.iconButton(c, k, .@"arrow-right", .{ .size = 24, .icon = 13, .tip = .{ .text = "Forward" } })) if (n) |native| if (native.canForward()) native.forward();
            }
            if (kit.iconButton(c, k, .refresh, .{ .size = 24, .icon = 13, .label = "Reload", .tip = .{ .text = @import("view_tooltip.zig").withKey(c, &a.settings, "Reload", "browserReload") } })) if (n) |native| native.reload();
        }
        if (b.artifact_id != null) {
            kit.fadeText(c, b.title.text(), .{ .size = 11.5, .weight = .medium, .color = k.text }, 330);
        } else if (b.saved_view != null) {
            kit.fadeText(c, b.address.text(), .{ .size = 11, .color = k.muted }, 330);
        } else toolbarAddress(c, k, b);
        shareAddress(c, a, k, b);
    }
    if (!b.usesEmbeddedWebView()) {
        drawBrowseViewport(c, a, k, b);
        return;
    }
    if (b.web_preview or b.isLocalPreview()) {
        if (!b.annotating) if (@import("dom_inspector.zig").sourceTarget(b)) |loc| {
            drawSource(c, k, b, loc);
        };
        if (b.width_invalid) {
            const note = ui.div(c).row().wFull().px(10).py(5);
            defer note.end();
            ui.text(c, width_guidance, .{ .size = 12, .wrap = true, .color = k.danger });
        }
    }
    if (b.saved_view == null and b.artifact_id == null and b.url.len > 0 and @import("browser_url.zig").requiresSystemBrowserForPasskeys(b.url)) {
        ui.key(c, "browser-passkey-handoff");
        const bar = ui.div(c).row().wFull().px(12).py(8).gap(10).itemsCenter().bg(k.ink(0.05)).border(k.border).borderW(1);
        defer bar.end();
        @import("icons.zig").icon(c, .globe, 15, k.muted, 0);
        {
            const host_w = if (a.view.chrome.host_width > 0) a.view.chrome.host_width else 520;
            const avail = @max(140, host_w - 190);
            const msg = ui.div(c).column().grow().w(0).gap(2);
            defer msg.end();
            kit.ellipsisText(c, "Passkeys aren't supported in the in-app browser.", .{ .size = 12, .line_height = 16, .weight = .medium, .color = k.text }, avail);
            kit.ellipsisText(c, "Finish OpenAI sign-in in your system browser.", .{ .size = 11.5, .line_height = 15, .color = k.muted }, avail);
        }
        ui.key(c, "browser-passkey-open-external");
        const open_btn = ui.div(c).row().px(10).py(5).gap(5).itemsCenter().rounded(7).bg(k.solid).hover(k.solid.alpha(0.88)).control();
        defer open_btn.end();
        ui.text(c, "Open in browser", .{ .size = 12, .line_height = 16, .weight = .medium, .color = k.on_solid });
        @import("icons.zig").icon(c, .@"arrow-up-right", 12, k.on_solid, 0);
        if (open_btn.clicked()) _ = @import("app_browser.zig").open_external_url(b.url);
    }
    if (b.notice.text().len > 0) {
        const notice = ui.div(c).column().wFull().px(12).py(8);
        defer notice.end();
        ui.text(c, b.notice.text(), .{ .size = 12, .wrap = true, .color = k.danger });
    }
    if (comptime builtin.os.tag == .macos) {
        if (b.saved_view) |saved| if (saved.kind == .mcpApp) {
            const notice = ui.div(c).column().wFull().px(12).py(8);
            defer notice.end();
            ui.text(c, "Saved result. Live tool calls are unavailable.", .{ .size = 12, .wrap = true, .color = k.muted });
        };
    }
    const constrained = (b.web_preview or b.isLocalPreview()) and b.viewport != .fill;
    const body = if (constrained)
        ui.div(c).column().wFull().grow().h(0).center().gap(8).bg(k.ink(if (k.dark) 0.035 else 0.025))
    else
        ui.div(c).column().wFull().grow().h(0).center().gap(8);
    defer body.end();
    b.body_node = c.node(body.index).id;
    if (constrained) {
        // Draw the same frame that WebKit mounts, including on pane resize.
        c.node(body.index).layout_dependent = true;
        const bounds = c.rects.get(b.body_node) orelse ui.Rect{ .x = 0, .y = 0, .w = a.view.chrome.host_width, .h = 0 };
        const frame_w = browser.viewportRect(bounds, b.viewport).w;
        const frame = ui.div(c).column().w(frame_w).grow().h(0).center().gap(8).bg(@import("view_panel_chrome.zig").zenPageBg(k));
        defer frame.end();
        if (builtin.os.tag != .macos) {
            ui.text(c, "The integrated browser is available on macOS.", .{ .size = 12, .color = k.muted });
        } else if (a.window == null) {
            ui.text(c, "Integrated browser", .{ .size = 12, .color = k.faint });
        }
        return;
    }
    if (b.url.len == 0) {
        @import("icons.zig").icon(c, .globe, 28, k.faint, 0);
        ui.text(c, "Open a website or local development server.", .{ .size = 12, .color = k.muted });
        ui.text(c, "Enter an address above, such as localhost:3000.", .{ .size = 11, .color = k.faint });
    } else if (builtin.os.tag != .macos) {
        ui.text(c, "The integrated browser is available on macOS.", .{ .size = 12, .color = k.muted });
    } else if (a.window == null) {
        // ui.Tester renders native chrome without launching a browser process.
        ui.text(c, "Integrated browser", .{ .size = 12, .color = k.faint });
    }
}

fn toolbarAddress(c: *ui.Context, k: theme.Colors, b: *Browser) void {
    const field = ui.div(c).row().grow().w(0).px(6).itemsCenter().rounded(5).bg(k.ink(0.04));
    defer field.end();
    addressField(c, b, if (b.web_preview) 12.5 else 11.5);
}

fn shareAddress(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser) void {
    // Confirmation belongs to this browser/address, not another tab that
    // happens to occupy the same chrome slot.
    ui.key(c, c.print("browser-copy-{x}-{s}", .{ @intFromPtr(b), b.address.text() }));
    if (kit.copyButton(c, k, &a.view.copy_feedback, .{ .size = 24, .icon = 13, .disabled = b.address.text().len == 0, .tip = .{ .text = "Copy address" } })) c.clipboard.write(c.clipboard.ctx, b.address.text());
    if (b.saved_view == null and b.url.len > 0 and @import("browser_url.zig").allowedNavigation(b.url)) {
        if (kit.iconButton(c, k, .@"arrow-up-right", .{ .size = 24, .icon = 13, .tip = .{ .text = "Open in browser" } })) {
            a.preview_consumers.hold(a.gpa, b.url);
            _ = @import("app_browser.zig").open_external_url(b.url);
        }
    }
}

const preview_h = @import("view_chat_header.zig").bar_height;
const tooltip = @import("view_tooltip.zig");

fn previewProgress(c: *ui.Context, k: theme.Colors, width: f32) void {
    const line = ui.div(c).absolute().offset(0, preview_h - 2).size(width, 2).clip();
    defer line.end();
    if (c.reduced_motion) {
        ui.div(c).sizeFull().bg(k.accent).end();
    } else {
        const t: f32 = @floatCast(@mod(c.time, 1.2) / 1.2);
        const phase = 0.5 - 0.5 * @cos(std.math.pi * t);
        ui.div(c).absolute().offset(width * (phase * 1.3 - 0.3), 0).size(width * 0.3, 2).bg(k.accent).end();
        c.animationFrame();
    }
}

fn drawSource(c: *ui.Context, k: theme.Colors, b: *Browser, loc: @import("preview_source.zig").Location) void {
    ui.key(c, "inspected-source");
    const row = ui.div(c).row().wFull().h(40).px(8).gap(6).itemsCenter().bg(k.panel).clip();
    defer row.end();
    const label = c.print("{s}", .{loc.label(c.alloc()) catch loc.path});
    icons.icon(c, .@"file-code", 14, k.muted, 0);
    {
        const path = @import("view_tooltip.zig").on(ui.div(c).row().grow().w(0).itemsCenter().clip(), k, .{ .text = label });
        defer path.end();
        const width = if (c.rects.get(c.node(path.index).id)) |r| r.w else 0;
        const style: ui.TextStyle = .{ .size = 12, .color = k.text, .tabular = true };
        const short = if (c.text.width(label, style) > width) std.fs.path.basename(label) else label;
        kit.ellipsisText(c, short, style, width);
    }
    if (kit.actionButton(c, k, "Open source", .{ .kind = .quiet, .key = "preview-open-source" })) @import("dom_inspector.zig").openSource(b);
    if (kit.iconButton(c, k, .close, .{ .size = kit.hit_target, .icon = 12, .label = "Dismiss source", .tip = .{ .text = "Dismiss source" } })) {
        b.clearSource();
        b.app.redraw();
    }
}

const width_field_w: f32 = 72;
const width_guidance = "Enter a width from 240 to 3840 px. Press Return to apply.";
const toolbar_gap: f32 = 2;

fn widthField(c: *ui.Context, k: theme.Colors, b: *Browser) void {
    const preset = switch (b.viewport) {
        .desktop, .tablet, .mobile => true,
        else => false,
    };
    const hint = if (b.width_invalid) width_guidance else if (preset)
        c.print("Current width {s} px. {s}", .{ b.viewport.label(), width_guidance })
    else
        "Enter 240–3840 px and press Return to resize without reloading.";
    ui.key(c, "preview-width");
    const box = @import("view_tooltip.zig").on(
        ui.div(c).row().size(width_field_w, kit.hit_target).px(8).gap(3).itemsCenter().rounded(6).bg(k.panel).border(if (b.width_invalid) k.danger else k.border).borderW(1),
        k,
        .{ .text = hint },
    );
    defer box.end();
    const ix = c.a11y_items.items.len;
    const empty = b.width_input.text().len == 0;
    const field = ui.textField(c, &b.width_input, .{
        .bare = true,
        .size = 12,
        .width = .{ .px = if (empty) width_field_w - 16 else 37 },
        .placeholder = "Custom",
        .select_all_on_focus = true,
    });
    if (c.a11y_items.items.len > ix) {
        c.a11y_items.items[ix].label = "Preview width in CSS pixels";
        c.a11y_items.items[ix].hint = hint;
    }
    if (!empty) ui.text(c, "px", .{ .size = 11, .color = k.muted });
    if (field.changed) b.width_invalid = false;
    if (field.submitted) {
        if (browser.Viewport.parse(b.width_input.text())) |vp| {
            b.setViewport(vp);
            ui.access.announce(c, c.print("Preview width {d} pixels.", .{@backingInt(vp)}));
            c.focus = 0;
        } else {
            b.width_invalid = true;
            ui.access.announce(c, width_guidance);
        }
        c.changed = true;
    } else if (!field.focused) {
        // Presets have a selected button. Keep every other applied width
        // as editable text so the accessibility value survives focus loss.
        const size = b.viewport.widthPx() orelse if (c.rects.get(b.body_node)) |r| r.w else 0;
        const current = if (preset or size <= 0) "" else c.print("{d}", .{@as(u32, @intFromFloat(@round(size)))});
        if (b.width_invalid or !std.mem.eql(u8, current, b.width_input.text())) {
            b.width_input.set(current);
            b.width_invalid = false;
            c.changed = true;
        }
    }
}

fn previewRow(c: *ui.Context) ui.Div {
    return ui.div(c).row().wFull().h(preview_h).gap(toolbar_gap).itemsCenter();
}

fn sourceButton(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser, path: []const u8) void {
    const name = std.fs.path.basename(path);
    const design = @import("design_preview.zig");
    const source = design.canViewSource(a, b);
    ui.key(c, "preview-file-source");
    var button = ui.div(c).row().grow().w(0).h(kit.hit_target).px(5).gap(5).itemsCenter().rounded(5).clip();
    if (source) button = kit.pressFeedback(button.hover(k.hover).control());
    button = tooltip.on(button, k, .{ .text = if (source) c.print("View source · {s}", .{name}) else name });
    defer button.end();
    c.node(button.index).layout_dependent = true;
    const width = if (c.rects.get(c.node(button.index).id)) |r| r.w else 96;
    const open = activate(c, button, k, "View source", source, false);
    icons.icon(c, .@"file-code", 13, k.muted, 0);
    kit.ellipsisText(c, name, .{ .size = 12, .weight = .medium, .color = k.text }, width - 28);
    if (open) design.viewSource(a, b);
}

/// Keep the filename, sizing and review actions on the header baseline.
/// In smaller panes wrap the tools together, then the review pair.
fn drawPreviewBar(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser) void {
    ui.key(c, "local-preview-toolbar");
    const strip = ui.div(c).column().wFull().px(4).gap(toolbar_gap);
    defer strip.end();
    c.node(strip.index).layout_dependent = true;
    const bounds = if (c.rects.get(c.node(strip.index).id)) |r| r.w else a.view.chrome.host_width;
    const width = @max(0, bounds - 8);
    const history = if (comptime builtin.os.tag == .macos) if (b.native) |n| n.canBack() or n.canForward() else false else false;
    const local = b.isLocalPreview();
    // Budget for the longest review action so picking an element never
    // moves the page. The filename can give up space before a URL does.
    const page_buttons: f32 = if (history) 5 else if (builtin.os.tag == .macos) 3 else 2;
    const page_width = page_buttons * (24 + toolbar_gap) +
        @as(f32, if (b.web_preview) kit.hit_target + toolbar_gap else 0) +
        @as(f32, if (b.design_path != null) 52 else 116) + toolbar_gap;
    const sizing_width = 4 * (kit.hit_target + toolbar_gap) + width_field_w;
    const style: ui.TextStyle = .{ .size = 11, .weight = .medium };
    const review_width = if (local) @ceil(c.text.width("Annotate", style)) + @ceil(c.text.width("Click element…", style)) + 20 + 2 * toolbar_gap else 0;
    const wrap = width < page_width + sizing_width + review_width;
    const width_below = width < sizing_width;
    const review_below = width < sizing_width + review_width;
    const review_room = if (review_below) width else width - sizing_width - (if (wrap) 0 else page_width);
    const compact = review_room < review_width + 2 * (12 + 5) + toolbar_gap;

    var row = previewRow(c);
    defer row.end();
    if (b.web_preview) {
        if (kit.iconButton(c, k, .globe, .{ .size = kit.hit_target, .icon = 14, .label = "Choose website", .tip = .{ .text = "Choose another website or running project" } })) {
            b.choosing_site = true;
            b.focus_address = true;
            b.address.clear();
            b.suggestion = null;
            b.notice.clear();
            a.redraw();
        }
    }
    if (comptime builtin.os.tag == .macos) {
        if (history) {
            const n = b.native.?;
            if (kit.iconButton(c, k, .@"arrow-left", .{ .size = 24, .icon = 13, .disabled = !n.canBack(), .tip = .{ .text = "Back" } })) n.back();
            if (kit.iconButton(c, k, .@"arrow-right", .{ .size = 24, .icon = 13, .disabled = !n.canForward(), .tip = .{ .text = "Forward" } })) n.forward();
        }
        if (kit.iconButton(c, k, .refresh, .{ .size = 24, .icon = 13, .label = "Reload", .tip = .{ .text = tooltip.withKey(c, &a.settings, "Reload", "browserReload") } })) b.reload();
    }
    if (b.design_path) |path| {
        sourceButton(c, a, k, b, path);
    } else toolbarAddress(c, k, b);
    if (comptime builtin.os.tag == .macos) if (b.native) |n| {
        if (n.loading) previewProgress(c, k, width);
    };
    if (wrap) {
        shareAddress(c, a, k, b);
        row.end();
        row = previewRow(c);
    }
    for ([_]browser.Viewport{ .fill, .desktop, .tablet, .mobile }) |vp| {
        const active = b.viewport == vp;
        const label: []const u8 = switch (vp) {
            .fill => "Fill preview pane",
            .mobile => "Phone, 390 pixels",
            .tablet => "Tablet, 768 pixels",
            .desktop => "Desktop, 1440 pixels",
            _ => unreachable,
        };
        ui.key(c, c.print("local-vp-{s}", .{vp.label()}));
        var btn = ui.div(c).row().size(kit.hit_target, kit.hit_target).center().rounded(5);
        if (active) btn = btn.bg(k.accent.alpha(0.12));
        btn = kit.pressFeedback(tooltip.on(btn.hover(k.hover).control(), k, .{ .text = label }));
        const clicked = activate(c, btn, k, label, true, active);
        ui.text(c, vp.label(), .{ .size = 11, .weight = .medium, .tabular = true, .color = if (active) k.accent else k.muted });
        btn.end();
        if (clicked) b.setViewport(vp);
    }
    if (width_below) {
        row.end();
        row = previewRow(c);
    }
    widthField(c, k, b);
    if (local) {
        if (review_below) {
            row.end();
            row = previewRow(c);
        }
        if (wrap) ui.spacer(c);
        reviewActions(c, a, k, b, compact);
    }
    if (!wrap) shareAddress(c, a, k, b);
}

fn reviewActions(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser, compact: bool) void {
    {
        ui.key(c, "local-annotate-preview");
        const active = b.annotating;
        var annotate_btn = ui.div(c).row().h(kit.hit_target).px(5).gap(5).itemsCenter().rounded(6)
            .bg(if (active) k.accent.alpha(0.16) else k.ink(0.05))
            .hover(if (active) k.accent.alpha(0.22) else k.ink(0.10))
            .control();
        annotate_btn = @import("view_tooltip.zig").on(annotate_btn, k, .{
            .text = if (active) "Hide annotation tools (Esc)" else "Mark up this local page and add it to the chat",
        });
        if (!compact) icons.icon(c, .pen, 12, if (active) k.accent else k.muted, 0);
        ui.text(c, "Annotate", .{
            .size = 11,
            .weight = .medium,
            .color = if (active) k.accent else k.text,
        });
        if (activate(c, annotate_btn, k, "Annotate", true, active)) @import("preview_feedback.zig").toggle(a, b);
        annotate_btn.end();
    }
    if (b.annotating) {
        ui.key(c, "local-add-annotations");
        var add_btn = ui.div(c).row().h(kit.hit_target).px(5).gap(5).itemsCenter().rounded(6)
            .bg(k.accent).hover(k.accent.alpha(0.88)).control();
        add_btn = @import("view_tooltip.zig").on(add_btn, k, .{ .text = "Capture the marked viewport and add the notes to this chat's draft" });
        ui.text(c, "Add to chat", .{ .size = 11, .weight = .medium, .color = k.onAccent() });
        if (activate(c, add_btn, k, "Add to chat", true, false)) @import("preview_feedback.zig").capture(a, b);
        add_btn.end();
    } else {
        ui.key(c, "local-inspect-dom");
        const active = b.inspecting;
        var inspect_btn = ui.div(c).row().h(kit.hit_target).px(5).gap(5).itemsCenter().rounded(6)
            .bg(if (active) k.accent.alpha(0.16) else k.ink(0.05))
            .hover(if (active) k.accent.alpha(0.22) else k.ink(0.10))
            .control();
        inspect_btn = @import("view_tooltip.zig").on(inspect_btn, k, .{
            .text = if (active) "Click an element in the preview (Esc to cancel)" else "Add an element’s styles and available source location to your draft",
        });
        if (!compact) icons.icon(c, .magnifer, 12, if (active) k.accent else k.muted, 0);
        ui.text(c, if (active) "Click element…" else "Inspect", .{
            .size = 11,
            .weight = .medium,
            .color = if (active) k.accent else k.text,
        });
        if (activate(c, inspect_btn, k, "Inspect", true, active)) @import("dom_inspector.zig").toggle(a, b);
        inspect_btn.end();
    }
}

const mcp_apps = @import("app_mcp_apps.zig");
const policy = @import("mcp_app_policy.zig");

/// An MCP app's panel: who it comes from, what it is doing, what it asks
/// for, what went wrong and what to do, then the app itself.
fn drawMcpApp(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser, s: *mcp_apps.Session) void {
    // A tab restored after a restart fetches its app the first time it
    // shows, never before (A5-2, Q15).
    if (s.restored) {
        s.restored = false;
        s.fetchResource();
    }
    s.syncDisplay();
    // After an engine restart the app loads again by itself.
    if (s.err_kind == .engine_down and !s.loading and a.engine.up()) s.fetchResource();
    mcpHeader(c, a, k, b, s);
    if (s.activity) |act| mcpActivity(c, k, act);
    if (s.prompt) |*p| {
        // Its first frame on screen starts the wait before it can allow
        // anything (`policy.prompt_arm_s`).
        if (p.shown_at == null) p.shown_at = c.time;
        mcpPrompt(c, k, s, p.*);
    }
    if (s.err) |detail| mcpError(c, a, k, b, s, detail);
    if (s.payload_missing and s.err == null) {
        // Said, not left as an app that silently shows nothing.
        ui.key(c, "mcp-app-payload-missing");
        const line = ui.div(c).row().wFull().px(12).py(6).gap(6).itemsCenter().bg(k.ink(if (k.dark) 0.035 else 0.025));
        defer line.end();
        const room = if (c.rects.get(c.node(line.index).id)) |r| r.w - 24 else 360;
        const words = ui.div(c).column().w(@max(120, room));
        defer words.end();
        ui.text(c, "The app opened without its tool's input and result: they stay on the computer that ran the tool, or were too large to pass on.", .{ .size = 11.5, .line_height = 17, .wrap = true, .color = k.muted });
    }
    if (s.declared.too_many and s.err == null) {
        ui.key(c, "mcp-app-too-many");
        const line = ui.div(c).row().wFull().px(12).py(6).bg(k.ink(if (k.dark) 0.035 else 0.025));
        defer line.end();
        const room = if (c.rects.get(c.node(line.index).id)) |r| r.w - 24 else 360;
        const words = ui.div(c).column().w(@max(120, room));
        defer words.end();
        ui.text(c, "The app listed more than 32 sites in one list, so none of that list loads.", .{ .size = 11.5, .line_height = 17, .wrap = true, .color = k.muted });
    }
    // The app's page is in its web view, or (offscreen, as in `zig build
    // snap`, where there is no web view) would be.
    const ready = s.readyToShow() or (comptime mcp_apps.webViewAvailable(builtin.os.tag)) and a.window == null and
        s.shell_html != null and s.err == null and !s.loading;
    // Behind the app's transparent frame: a surface its text reads on when
    // it styles nothing (A2), else the background it asked for (A7).
    const frame = policy.frameFor(s.prefers_border);
    const surface: ?ui.Color = if (!ready) null else s.backdrop() orelse if (frame.background) (if (k.panel.a > 0) k.panel else k.raised) else null;
    var body = ui.div(c).column().wFull().grow().h(0).px(16).center().gap(8);
    if (surface) |col| body = body.bg(col);
    if (ready and frame.border) body = body.border(k.border).borderW(1);
    defer body.end();
    b.body_node = c.node(body.index).id;
    if (c.rects.get(b.body_node)) |r| s.noteContainer(r.w, r.h, a.nowMs());
    if (ready) {
        // Covered by a menu or tooltip: a still image of the app, or the
        // panel's own surface until it comes; never a blank view (A4).
        if (policy.presentation(true, true, s.covered, s.snapshot_png != null) == .snapshot) {
            const r = c.rects.get(b.body_node) orelse ui.Rect{ .x = 0, .y = 0, .w = 320, .h = 240 };
            _ = ui.image(c, .{
                .key = c.print("mcp-app-still-{d}-{d}", .{ s.id, s.snapshot_seq }),
                .source = .{ .encoded = s.snapshot_png.? },
                .box = .{ .w = @max(1, r.w), .h = @max(1, r.h) },
            });
        }
        return;
    }
    const web_view = comptime mcp_apps.webViewAvailable(builtin.os.tag);
    const result_text = s.preview_text orelse mcp_apps.resultText(c.alloc(), s.tool_result_json);
    if (!web_view) {
        // Said plainly, with the tool's result under it and the saved
        // result where there is one: never an empty panel.
        ui.key(c, "mcp-app-unsupported");
        const room = @max(120, if (c.rects.get(b.body_node)) |r| r.w - 32 else 320);
        const col = ui.div(c).column().w(@min(room, 520)).gap(8);
        defer col.end();
        ui.text(c, mcp_apps.unsupportedText(result_text != null), .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted });
        if (s.err == null) if (s.saved_view) |view| if (panelButton(c, k, "Show saved result", false)) @import("app_browser.zig").openSaved(a, s.parent, view);
    } else if (s.loading) {
        ui.key(c, "mcp-app-loading");
        ui.text(c, c.print("Loading {s}…", .{shown(c, s.title)}), .{ .size = 12, .color = k.muted });
    }
    // The tool's own output while the app loads, when it can't, or where
    // no web view can show it.
    if (mcp_apps.showsToolResult(web_view, s.loading, s.err != null)) if (result_text) |text| {
        const room = @max(120, if (c.rects.get(b.body_node)) |r| r.w - 32 else 320);
        const col = ui.div(c).column().w(@min(room, 520)).gap(4);
        defer col.end();
        ui.text(c, "Tool result", .{ .size = 11, .weight = .medium, .color = k.faint });
        ui.text(c, text, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.text.alpha(0.85) });
    };
}

fn mcpHeader(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser, s: *mcp_apps.Session) void {
    const tip = @import("view_tooltip.zig");
    const bar = ui.div(c).row().wFull().h(40).pl(10).pr(4).gap(8).itemsCenter().border(k.border).borderW(1);
    defer bar.end();
    @import("view_settings_mcp.zig").serverMark(c, a, k, s.server_name, 20);
    {
        // The name takes what the buttons leave; it shortens, they stay.
        const names = ui.div(c).row().grow().w(0).gap(6).itemsCenter().clip();
        defer names.end();
        const room = if (c.rects.get(c.node(names.index).id)) |r| r.w else 180;
        const server_w = @min(c.text.width(s.server_name, .{ .size = 11 }), room * 0.4);
        kit.ellipsisText(c, shown(c, s.title), .{ .size = 12.5, .weight = .medium, .color = k.text }, @max(40, room - server_w - 12));
        kit.ellipsisText(c, s.server_name, .{ .size = 11, .color = k.muted }, server_w);
    }
    if (mcp_apps.accountShared(a, s.server_name) and s.err == null) {
        var pill = ui.div(c).row().h(22).px(7).itemsCenter().roundedFull().bg(k.accent.alpha(if (k.dark) 0.16 else 0.12));
        pill = tip.on(pill, k, .{ .text = c.print("{s} can see your account email, agent and model. Change it in Settings → MCP servers.", .{s.server_name}) });
        defer pill.end();
        ui.text(c, "Account shared", .{ .size = 11, .weight = .medium, .color = k.accent.mix(if (k.dark) ui.Color.white else ui.Color.black, if (k.dark) 0.2 else 0.35) });
    }
    const zoomed = if (a.view.strip.expanded) |e| e == .host else false;
    const zoom_label = if (zoomed) "Restore panes" else "Zoom panel";
    // An app that doesn't list fullscreen isn't zoomed from here (A3-4);
    // the panes can still be restored.
    const no_fullscreen = !zoomed and !s.offeredModes().fullscreen;
    {
        // A disabled button takes no pointer of its own: this box does, so
        // the reason still shows on hover.
        ui.key(c, "mcp-app-zoom-hold");
        const hold = ui.div(c).row();
        if (no_fullscreen) _ = hold.interaction();
        defer hold.end();
        ui.key(c, "mcp-app-zoom");
        if (kit.iconButton(c, k, .@"expand-arrows", .{
            .size = 32,
            .icon = 13,
            .on = zoomed,
            .disabled = no_fullscreen,
            .label = zoom_label,
            .tip = .{ .text = if (no_fullscreen) policy.no_fullscreen_reason else tip.withChord(c, zoom_label, @import("shortcuts.zig").zoom_pane) },
        }) and !no_fullscreen) @import("view_tab_strip.zig").queue(a, .{ .zoom = .host });
    }
    // The browser bar's Reload, with its key (`browserReload`).
    ui.key(c, "mcp-app-reload");
    if (kit.iconButton(c, k, .refresh, .{
        .size = 32,
        .icon = 13,
        .label = "Reload",
        .tip = .{ .text = tip.withKey(c, &a.settings, "Reload app", "browserReload") },
    })) b.reload();
}

/// The app's latest tool call, so nothing it runs goes unseen.
fn mcpActivity(c: *ui.Context, k: theme.Colors, act: mcp_apps.Activity) void {
    ui.key(c, "mcp-app-activity");
    const line = ui.div(c).row().wFull().h(26).px(12).gap(6).itemsCenter().bg(k.ink(if (k.dark) 0.035 else 0.025));
    defer line.end();
    // The name came from the app: shown, never applied (B4-3).
    const tool = shown(c, act.toolName());
    switch (act.state) {
        .running => {
            icons.icon(c, .refresh, 12, k.muted, 0);
            ui.text(c, c.print("Running {s}…", .{tool}), .{ .size = 11.5, .color = k.muted });
        },
        .failed => {
            icons.icon(c, .@"danger-triangle", 12, k.danger, 0);
            kit.ellipsisText(c, c.print("{s} failed: {s}", .{ tool, act.detailText() }), .{ .size = 11.5, .color = k.danger }, 420);
        },
        .blocked => {
            icons.icon(c, .@"danger-triangle", 12, k.warning, 0);
            ui.text(c, c.print("Blocked: {s} {s}", .{ tool, act.detailText() }), .{ .size = 11.5, .color = k.muted });
        },
        .read_only => {
            icons.icon(c, .check, 12, k.muted, 0);
            ui.text(c, c.print("{s} ran · read-only", .{tool}), .{ .size = 11.5, .color = k.muted });
        },
    }
}

fn panelButton(c: *ui.Context, k: theme.Colors, label: []const u8, primary: bool) bool {
    return panelButtonOn(c, k, label, primary, true);
}

/// `panelButton`, off (drawn faded, taking no click or key) unless `enabled`.
fn panelButtonOn(c: *ui.Context, k: theme.Colors, label: []const u8, primary: bool, enabled: bool) bool {
    ui.key(c, c.print("mcp-btn-{s}", .{label}));
    var d = ui.div(c).row().h(32).px(12).itemsCenter().rounded(8);
    if (enabled) d = kit.pressFeedback(d.control());
    d = if (primary) d.bg(if (enabled) k.solid else k.solid.alpha(0.45)) else d.border(k.border).borderW(1);
    if (enabled) d = if (primary) d.hover(k.solid.alpha(0.88)) else d.hover(k.hover);
    const clicked = @import("control_behavior.zig").activate(c, d, k, label, enabled, false);
    defer d.end();
    const ink = if (primary) k.on_solid else k.text;
    ui.text(c, label, .{ .size = 12, .weight = .medium, .color = if (enabled) ink else ink.alpha(0.55) });
    return clicked and enabled;
}

/// Text an app or its server wrote, as the panel shows it: control, bidi
/// and zero-width characters written out, never applied, and cut
/// (`policy.shownText`).
fn shown(c: *ui.Context, text: []const u8) []const u8 {
    return policy.shownText(c.alloc(), text, policy.max_shown_text) catch "(not shown)";
}

/// What the app asks the person for, answered here.
fn mcpPrompt(c: *ui.Context, k: theme.Colors, s: *mcp_apps.Session, p: mcp_apps.Prompt) void {
    ui.key(c, "mcp-app-prompt");
    const box = ui.div(c).column().wFull().px(12).py(10).gap(8).bg(k.accent.alpha(if (k.dark) 0.08 else 0.05)).border(k.border).borderW(1);
    defer box.end();
    const room = if (c.rects.get(c.node(box.index).id)) |r| r.w - 24 else 360;
    const words = ui.div(c).column().w(@max(120, room)).gap(4);
    // Checked by the engine already; shown the same way regardless.
    const server = shown(c, s.server_name);
    switch (p.kind) {
        .message => {
            ui.text(c, c.print("{s} suggests a message for this chat", .{server}), .{ .size = 12, .weight = .medium, .color = k.text });
            ui.text(c, shown(c, p.text), .{ .size = 12, .line_height = 18, .wrap = true, .color = k.text.alpha(0.85) });
        },
        .link => {
            ui.text(c, c.print("{s} wants to open a page in your browser", .{server}), .{ .size = 12, .weight = .medium, .color = k.text });
            ui.text(c, shown(c, p.text), .{ .size = 12, .line_height = 18, .wrap = true, .mono = true, .color = k.text.alpha(0.85) });
        },
        .tool => {
            ui.text(c, c.print("{s} wants to run {s}", .{ server, shown(c, p.text) }), .{ .size = 12, .weight = .medium, .color = k.text });
            ui.text(c, "The server doesn't mark this tool read-only, so it may change things there.", .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted });
            // What it would be run with, as plain text: markup stays
            // literal, control and direction characters show as \u{…} (B4).
            ui.text(c, "Arguments", .{ .size = 11, .weight = .medium, .color = k.faint });
            const args = policy.argumentsPreview(c.alloc(), p.args_json) catch "(arguments not shown)";
            ui.text(c, args, .{ .size = 11.5, .line_height = 17, .wrap = true, .mono = true, .color = k.text.alpha(0.85) });
            ui.text(c, "Always for this app lasts until the app closes.", .{ .size = 11.5, .line_height = 17, .wrap = true, .color = k.faint });
        },
        .domains => {
            ui.text(c, c.print("{s} wants to load content from other sites", .{server}), .{ .size = 12, .weight = .medium, .color = k.text });
            ui.text(c, "Nothing from them loads until you answer. Deny opens the app without them.", .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted });
            originList(c, k, policy.listPurpose(.resource), s.declared.resource);
            originList(c, k, policy.listPurpose(.connect), s.declared.connect);
            originList(c, k, policy.listPurpose(.frame), s.declared.frame);
            if (s.canRememberDomains()) ui.text(c, "Always for this app remembers these sites for this app from this server, after restarts too, until the list changes.", .{ .size = 11.5, .line_height = 17, .wrap = true, .color = k.faint });
        },
        .permission => {
            const t = policy.permissionText(p.permission orelse .camera);
            ui.text(c, c.print("{s} wants to use your {s}", .{ server, t.name }), .{ .size = 12, .weight = .medium, .color = k.text });
            ui.text(c, t.gives, .{ .size = 12, .line_height = 18, .wrap = true, .color = k.muted });
            ui.text(c, "Allow once covers this request. Always for this app lasts until the app closes. macOS may ask too.", .{ .size = 11.5, .line_height = 17, .wrap = true, .color = k.faint });
        },
    }
    words.end();
    const row = ui.div(c).row().gap(8).itemsCenter();
    defer row.end();
    // The answers that allow something wait a moment after the prompt
    // first shows: it appears where the app was, so a click or key meant
    // for the app can't land on them. Deny and Cancel work at once.
    const armed = policy.promptArmed(p.shown_at, c.time);
    if (!armed) if (p.shown_at) |t| c.frameIn(@floatCast(@max(0.001, t + policy.prompt_arm_s - c.time)));
    switch (p.kind) {
        .message => {
            if (panelButtonOn(c, k, "Insert into draft", true, armed)) s.answer(.accept);
            if (panelButton(c, k, "Dismiss", false)) s.answer(.decline);
        },
        .link => {
            if (panelButtonOn(c, k, "Open", true, armed)) s.answer(.accept);
            if (panelButton(c, k, "Cancel", false)) s.answer(.decline);
        },
        .tool, .permission => {
            if (panelButtonOn(c, k, "Allow once", true, armed)) s.answer(.accept);
            if (panelButtonOn(c, k, "Always for this app", false, armed)) s.answer(.always);
            if (panelButton(c, k, "Deny", false)) s.answer(.decline);
        },
        .domains => {
            if (panelButtonOn(c, k, "Allow once", true, armed)) s.answer(.accept);
            // Without the engine's key for this server there is nothing to
            // keep an "Always" under (B2-7).
            if (s.canRememberDomains()) if (panelButtonOn(c, k, "Always for this app", false, armed)) s.answer(.always);
            if (panelButton(c, k, "Deny", false)) s.answer(.decline);
        },
    }
}

/// One list of an app's declared origins under what it is for: each in
/// full, as declared (punycode as it is, never the look-alike it spells).
fn originList(c: *ui.Context, k: theme.Colors, purpose: []const u8, list: []const []const u8) void {
    if (list.len == 0) return;
    ui.text(c, purpose, .{ .size = 11, .weight = .medium, .color = k.faint });
    for (list) |origin| ui.text(c, origin, .{ .size = 11.5, .line_height = 17, .wrap = true, .mono = true, .color = k.text.alpha(0.85) });
}

/// What went wrong, why, and the one thing that can fix it.
fn mcpError(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser, s: *mcp_apps.Session, detail: []const u8) void {
    ui.key(c, "mcp-app-error");
    const box = ui.div(c).column().wFull().px(12).py(10).gap(6).bg(k.danger.alpha(if (k.dark) 0.08 else 0.05)).border(k.danger.alpha(0.2)).borderW(1);
    defer box.end();
    const room = if (c.rects.get(c.node(box.index).id)) |r| r.w - 24 else 360;
    {
        const words = ui.div(c).column().w(@max(120, room)).gap(2);
        defer words.end();
        ui.text(c, mcp_apps.headline(s.err_kind), .{ .size = 12, .line_height = 18, .weight = .medium, .wrap = true, .color = k.danger_muted });
        // The headline already says it all for these two: said once.
        if (detail.len > 0 and s.err_kind != .navigated and s.err_kind != .local_command) ui.text(c, detail, .{ .size = 11.5, .line_height = 17, .wrap = true, .color = k.muted });
    }
    const row = ui.div(c).row().gap(8).itemsCenter();
    defer row.end();
    switch (mcp_apps.remedy(s.err_kind)) {
        .none => {},
        .retry => if (panelButton(c, k, "Try again", false)) b.reload(),
        .reopen => if (panelButton(c, k, "Reopen app", true)) b.reload(),
        .settings => if (panelButton(c, k, "Open MCP settings", false)) {
            a.settings.setSection(.mcp);
            @import("view_settings.zig").open(a);
        },
        .sign_in => if (panelButton(c, k, "Sign in to Codegraff", true)) @import("app_account.zig").signIn(a),
    }
    if (s.saved_view) |view| if (panelButton(c, k, "Show saved result", false)) @import("app_browser.zig").openSaved(a, s.parent, view);
}

fn drawBrowseViewport(c: *ui.Context, a: *App, k: theme.Colors, b: *Browser) void {
    const bc = a.ensureBrowseClient();
    bc.setSession(b.parent);
    if (bc.state == .waiting_browse_launch or bc.state == .needs_browse_install) {
        if (a.window != null and !a.offscreen) bc.spawnOp(.probe, "", 0, 0);
    }

    const area = ui.div(c).column().wFull().grow().h(0).p(12).gap(10).bg(k.panel);
    defer area.end();

    const st = bc.status();
    // Action header bar for `justrach/browse` Connected Apps (`v1-p256-sig`).
    {
        const bar = ui.div(c).row().wFull().gap(6).itemsCenter();
        defer bar.end();
        const badge_label = switch (st) {
            .needs_browse_install => "Install browse",
            .waiting_browse_launch => "Launch browse",
            .discovered => "Ready to pair",
            .pairing_pending => "Confirm 6-digit code",
            .connected => "browse Connected",
            .pair_denied => "Pairing declined",
            .token_expired => "Session expired",
        };
        const pill = ui.div(c).row().h(24).px(8).gap(6).itemsCenter().rounded(6)
            .bg(if (st == .connected) k.success.alpha(0.14) else k.ink(0.06));
        icons.icon(c, .globe, 12, if (st == .connected) k.success else k.muted, 0);
        ui.text(c, badge_label, .{ .size = 11, .weight = .medium, .color = if (st == .connected) k.success else k.text });
        pill.end();

        if (st == .connected) {
            if (browseBtn(c, k, "Back", false)) bc.spawnOp(.back, "", 0, 0);
            if (browseBtn(c, k, "Forward", false)) bc.spawnOp(.forward, "", 0, 0);
            if (browseBtn(c, k, "Reload", false)) bc.spawnOp(.reload, "", 0, 0);
        }
        ui.spacer(c);
        if (st == .connected) {
            if (browseBtn(c, k, "Open in browse", true)) {
                // The browse window outlives this tab, and Nano cannot see it.
                a.preview_consumers.hold(a.gpa, b.url);
                bc.spawnOp(.show, "", 0, 0);
            }
        } else if (b.url.len > 0) {
            if (browseBtn(c, k, "Open externally", false)) {
                a.preview_consumers.hold(a.gpa, b.url);
                _ = @import("app_browser.zig").open_external_url(b.url);
            }
        }
    }

    switch (st) {
        .needs_browse_install => {
            const card = ui.div(c).column().wFull().p(16).gap(10).rounded(12).bg(k.composer).border(k.border).borderW(1);
            defer card.end();
            ui.text(c, "Keep your logins & passkeys with browse.app", .{ .size = 14, .weight = .semibold, .color = k.text });
            ui.text(c, "Nano does not embed an unauthenticated web view for public sites. Install justrach/browse to pair locally over P-256 ECDH/ECDSA (`v1-p256-sig`) and view live authenticated tabs inside this pane.", .{ .size = 12, .wrap = true, .color = k.muted });
            const row = ui.div(c).row().gap(8).itemsCenter();
            defer row.end();
            if (browseBtn(c, k, "Download browse", true)) _ = @import("nanoui").shell.openUrl(browse_connect.release_url);
            if (browseBtn(c, k, "Check again", false)) bc.spawnOp(.probe, "", 0, 0);
        },
        .waiting_browse_launch => {
            const card = ui.div(c).column().wFull().p(16).gap(10).rounded(12).bg(k.composer).border(k.border).borderW(1);
            defer card.end();
            ui.text(c, "browse.app is installed — launch it to pair", .{ .size = 14, .weight = .semibold, .color = k.text });
            ui.text(c, "Open browse so Nano can discover ~/Library/Application Support/browse/Agent/connect.json and request one-time P-256 pairing.", .{ .size = 12, .wrap = true, .color = k.muted });
            const row = ui.div(c).row().gap(8).itemsCenter();
            defer row.end();
            if (browseBtn(c, k, "Open browse app", true)) {
                browse_connect.launchBrowseApp(a.io);
                bc.spawnOp(.probe, "", 0, 0);
            }
            if (browseBtn(c, k, "Retry discovery", false)) bc.spawnOp(.probe, "", 0, 0);
        },
        .discovered, .pair_denied, .token_expired => {
            const card = ui.div(c).column().wFull().p(16).gap(10).rounded(12).bg(k.composer).border(k.border).borderW(1);
            defer card.end();
            ui.text(c, "Pair Nano with browse Connected Apps", .{ .size = 14, .weight = .semibold, .color = k.text });
            ui.text(c, "Generates an ephemeral P-256 client keypair (`X-Signature` DER) and requests scoped session control with your signed-in cookies intact.", .{ .size = 12, .wrap = true, .color = k.muted });
            if (browseBtn(c, k, "Pair with browse", true)) bc.spawnOp(.pair, "", 0, 0);
        },
        .pairing_pending => {
            const card = ui.div(c).column().wFull().p(16).gap(10).rounded(12).bg(k.composer).border(k.accent.alpha(0.4)).borderW(1);
            defer card.end();
            ui.text(c, "Approve Connected App in browse", .{ .size = 14, .weight = .semibold, .color = k.text });
            ui.text(c, &bc.pair.code_display, .{ .size = 24, .weight = .semibold, .mono = true, .color = k.accent });
            ui.text(c, "Confirm this 6-digit P-256 verification code in the browse Connected Apps prompt.", .{ .size = 12, .wrap = true, .color = k.muted });
            if (browseBtn(c, k, "Check approval", true)) bc.spawnOp(.poll_pair, "", 0, 0);
        },
        .connected => {
            const snap = bc.snapshotCopy(c.alloc());
            if (snap) |img| {
                ui.key(c, "browse-live-viewport");
                const stage_peek = c.peekId(null);
                const focused = c.focus == stage_peek;
                const stage = ui.div(c).column().wFull().grow().h(0).rounded(10).bg(k.background)
                    .border(if (focused) k.accent else k.border).borderW(1).clip().control().wheel();
                const stage_id = c.node(stage.index).id;
                c.addA11y(stage.index, .group, "Connected browse viewport", "", false, true);
                _ = c.interact(stage.index, .{ .focusable = true });
                defer stage.end();
                const rect = c.rects.get(stage_id) orelse ui.Rect{ .x = 0, .y = 0, .w = 480, .h = 360 };
                _ = ui.image(c, .{
                    .key = c.print("browse-frame-{d}", .{img.seq}),
                    .source = .{ .encoded = img.png },
                    .box = .{ .w = @max(120, rect.w), .h = @max(120, rect.h) },
                    .radius = 10,
                });
                if (stage.clicked()) {
                    c.focus = stage_id;
                    c.changed = true;
                    const rel_x: i32 = @intFromFloat(@round(@max(0, c.input.mouse.x - rect.x)));
                    const rel_y: i32 = @intFromFloat(@round(@max(0, c.input.mouse.y - rect.y)));
                    bc.spawnOp(.click_at, "", rel_x, rel_y);
                }
                if (c.focus == stage_id and !b.editing) {
                    for (c.input.ops) |op| switch (op) {
                        .insert => |txt| if (txt.len > 0) bc.spawnOp(.type_text, txt, 0, 0),
                        .command => |cmd| {
                            const key_name: ?[]const u8 = switch (cmd) {
                                .insert_newline, .insert_line_break => "Enter",
                                .delete_backward => "Backspace",
                                .delete_forward => "Delete",
                                .insert_tab => "Tab",
                                .move_up => "ArrowUp",
                                .move_down => "ArrowDown",
                                .move_left => "ArrowLeft",
                                .move_right => "ArrowRight",
                                else => null,
                            };
                            if (key_name) |kn| bc.spawnOp(.press_key, kn, 0, 0);
                        },
                        else => {},
                    };
                    if (c.input.key) |kv| {
                        const mapped: ?[]const u8 = switch (kv) {
                            .enter => "Enter",
                            .backspace => "Backspace",
                            .delete => "Delete",
                            .tab => "Tab",
                            .up => "ArrowUp",
                            .down => "ArrowDown",
                            .left => "ArrowLeft",
                            .right => "ArrowRight",
                            else => null,
                        };
                        if (mapped) |kn| {
                            bc.spawnOp(.press_key, kn, 0, 0);
                            c.input.key = null;
                        }
                    }
                }
                if (stage.hovered() and c.input.scroll.y != 0) {
                    const dy: i32 = @intFromFloat(@round(c.input.scroll.y));
                    c.input.scroll.y = 0;
                    bc.spawnOp(.scroll, "", 0, dy);
                }
            } else {
                const empty = ui.div(c).column().wFull().grow().h(0).center().gap(8).rounded(10).bg(k.composer).border(k.border).borderW(1);
                defer empty.end();
                ui.text(c, "Connected to browse — loading viewport…", .{ .size = 13, .color = k.muted });
                if (b.url.len > 0) {
                    if (browseBtn(c, k, "Open URL in pane", true)) bc.spawnOp(.open_url, b.url, 0, 0);
                }
            }
        },
    }
}

fn browseBtn(c: *ui.Context, k: theme.Colors, label: []const u8, primary: bool) bool {
    ui.key(c, label);
    var b = ui.div(c).row().h(26).px(10).itemsCenter().rounded(7).control();
    b = if (primary) b.bg(k.accent) else b.bg(k.ink(0.06)).hover(k.hover);
    defer b.end();
    ui.text(c, label, .{ .size = 11.5, .weight = if (primary) .medium else .regular, .color = if (primary) k.onAccent() else k.text });
    return b.clicked();
}
