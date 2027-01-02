//! Settings › Agents' header switcher and the cards around the list
//! (harnesses.rs `render_device_switcher`, `render_screen_access`,
//! `render_graff_draft_subagents`, `render_titles`).
const std = @import("std");
const rules = @import("rules.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const shots = @import("view_settings_appshots.zig");
const groups = @import("control_group.zig");
const behavior = @import("control_behavior.zig");
const workspace = @import("workspace.zig");
const agents = @import("agents.zig");
const page = @import("view_settings_agents.zig");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

const title = page.title;
const subtitleIn = page.subtitleIn;
const toggle = page.toggle;
const badge = page.badge;
const badgeW = page.badgeW;
const actionW = page.actionW;
const card = page.card;
const cardInner = page.cardInner;
const errorStrip = page.errorStrip;
const Page = page.Page;
const setTarget = page.setTarget;
const loadDraft = page.loadDraft;
const loadTitles = page.loadTitles;

// The device switcher (`render_device_switcher`).

fn platformIcon(p: []const u8) icons.Name {
    if (std.mem.eql(u8, p, "macos") or std.mem.eql(u8, p, "darwin")) return .laptop;
    if (std.mem.eql(u8, p, "ios") or std.mem.eql(u8, p, "android")) return .smartphone;
    return .monitor;
}

/// The computers by when they were added, then id.
pub fn sortedDevices(alloc: Allocator, devices: []const workspace.Device) []workspace.Device {
    var kept: std.ArrayList(workspace.Device) = .empty;
    for (devices) |d| if (workspace.canHost(d)) kept.append(alloc, d) catch {};
    const out = kept.items;
    std.sort.insertion(workspace.Device, out, {}, struct {
        fn lt(_: void, x: workspace.Device, y: workspace.Device) bool {
            if (x.created_ms != y.created_ms) return x.created_ms < y.created_ms;
            return std.mem.order(u8, x.id, y.id) == .lt;
        }
    }.lt);
    return out;
}

fn eqlOpt(x: ?[]const u8, y: ?[]const u8) bool {
    if (x == null or y == null) return x == null and y == null;
    return std.mem.eql(u8, x.?, y.?);
}

/// The trigger keeps focus while a menu is open. Some windows send Return
/// as a key and Space as text instead of offering a shortcut to MenuCursor.
/// Let the focused control consume those events, then pick the highlighted row.
fn toggleMenu(c: *ui.Context, a: *App, k: theme.Colors, trigger: ui.Div, label: []const u8, enabled: bool, open: bool) bool {
    const pick = open and c.focus == trigger.id() and (c.input.key == .enter or std.mem.eql(u8, c.input.chars, " "));
    if (!behavior.activate(c, trigger, k, label, enabled, open)) return false;
    if (!pick) return true;
    a.view.popup.pick = a.view.popup.at != null;
    return false;
}

pub fn switcher(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.agents;
    const effective: ?[]const u8 = p.target orelse a.device_id;
    var selected: ?workspace.Device = null;
    for (a.devices.items) |d| if (eqlOpt(d.id, effective)) {
        selected = d;
    };
    const open = p.device_menu;
    ui.key(c, "agents-device-switcher");
    var t = ui.div(c).row().h(28).px(8).gap(6).itemsCenter().rounded(6).control();
    t = if (open) t.bg(k.ink(0.06)) else t.hover(k.ink(0.04));
    defer t.end();
    if (c.rects.get(c.node(t.index).id)) |r| p.device_anchor = r;
    icons.icon(c, platformIcon(if (selected) |d| d.platform else "macos"), 16, k.muted, 0);
    const name = if (selected) |d| d.name else "This device";
    kit.ellipsisText(c, name, set.st(c, 12.5, .{ .weight = .medium, .color = k.text }), 240);
    kit.dot(c, 6, if (eqlOpt(effective, a.device_id)) k.success else k.ink(0.2));
    icons.icon(c, .@"sort-vertical", 14, k.muted.alpha(if (open) 0.9 else 0.4), 0);
    if (open and a.view.popup.owner != .agents_device) c.focus = t.id();
    if (toggleMenu(c, a, k, t, c.print("Device, {s}", .{name}), true, open)) {
        p.title_menu = null;
        p.device_menu = !open;
        a.redraw();
    } else if (open and c.keyboard_modality and c.focus != t.id()) {
        p.device_menu = false;
    }
}

/// "Devices", then a row each; picking one shows it (this one: no
/// passthrough).
pub fn deviceMenu(c: *ui.Context, a: *App, k: theme.Colors, at: ui.Rect) void {
    const p = &a.view.agents;
    {
        // A press anywhere else closes it (`on_mouse_down_out`).
        if (kit.pressedOutside(c, at)) {
            p.device_menu = false;
            return a.redraw();
        }
    }
    const w: f32 = 220;
    // `anchored_menu`: pinned at the trigger's top left, 6 down (over it),
    // moved only when it would leave the window.
    const x = rules.snapToWindow(at.x, w, c.size.w, 8);
    const y = at.y + 6;
    ui.key(c, "agents-device-menu");
    const m = @import("view_sidebar_menus.zig").held(kit.shadowLg(ui.div(c).fixed().offset(x, y).w(w).layer(5).column().p(4 + 1).gap(2)
        .bg(k.composer).border(k.border).borderW(1).rounded(12)));
    defer m.end();
    {
        const hd = ui.div(c).row().wFull().px(8).pt(6).pb(4);
        defer hd.end();
        ui.text(c, "D\u{200A}E\u{200A}V\u{200A}I\u{200A}C\u{200A}E\u{200A}S", set.st(c, 10, .{ .weight = .medium, .color = k.muted }));
    }
    const effective: ?[]const u8 = p.target orelse a.device_id;
    const cur = &a.view.popup;
    cur.begin(.agents_device);
    defer cur.end();
    for (sortedDevices(c.alloc(), a.devices.items)) |d| {
        ui.key(c, c.print("agents-device-{s}", .{d.id}));
        const active = eqlOpt(d.id, effective);
        const local = eqlOpt(d.id, a.device_id);
        const r = ui.div(c).row().wFull().px(8).py(5).gap(10).itemsCenter().rounded(7);
        defer r.end();
        c.addA11y(r.index, .option, d.name, if (local) "You" else "", active, true);
        // One lit row, the keys' and the pointer's; the device shown is checked.
        const it = cur.row(r, if (k.is_harp) k.active else k.selected, active);
        const hot = it.lit;
        icons.icon(c, platformIcon(d.platform), 16, k.muted, 0);
        const you: f32 = if (local) 10 + c.text.width("You", .{ .size = 10.5 }) else 0;
        {
            const n = ui.div(c).row().grow().w(0);
            defer n.end();
            kit.ellipsisText(c, d.name, set.st(c, 13, .{ .color = if (active or hot) k.text else k.text.alpha(0.9) }), w - 10 - 16 - 16 - 10 - 6 - 10 - you - (if (active) @as(f32, 22) else 0));
        }
        if (local) ui.text(c, "You", set.st(c, 10.5, .{ .color = k.muted }));
        kit.dot(c, 6, if (local) k.success else k.ink(0.2));
        if (active) icons.icon(c, .check, 12, k.muted, 0);
        // Nothing after it: this frees the id the rows compare with.
        if (it.picked) return setTarget(a, if (local) null else d.id);
    }
}

// The cards around the list.

/// Screen Recording for agents (`render_screen_access`): agents run under
/// Harness, so their screenshots use its macOS grant.
pub fn screenAccess(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (comptime @import("builtin").os.tag != .macos) return;
    screenAccessFor(c, a, k, shots.capabilities().capture == .ready);
}

/// The card with the grant as given. Nano can't relaunch itself, so after
/// asking it says to quit and reopen rather than offering a restart button.
pub fn screenAccessFor(c: *ui.Context, a: *App, k: theme.Colors, granted: bool) void {
    const p = &a.view.agents;
    const status = if (granted) "Allowed" else "Off";
    const allow = !granted and !p.screen_requested;
    const after = !granted and p.screen_requested;
    var controls_w = badgeW(c, status);
    if (allow) controls_w += 8 + actionW(c, "Allow");
    if (after) controls_w += 8 + actionW(c, "Open System Settings");
    const description = if (granted)
        "Agents can take screenshots, for example to check a UI they built."
    else if (p.screen_requested)
        "Turn on CodeGraff under Screen Recording, then quit and reopen CodeGraff. Running agents stop when CodeGraff quits; your chats are kept."
    else
        "Lets agents take screenshots, for example to check a UI they built. macOS asks once, and the change applies after you quit and reopen CodeGraff.";
    const inner = cardInner();
    // The words take what the controls leave, at least 200; less, and
    // the controls wrap under them.
    const fits = inner - 12 - controls_w >= 200;
    const words_w = if (fits) inner - 12 - controls_w else inner;
    {
        const cd = set.card(c, k);
        defer cd.end();
        var in = ui.div(c).p(16).wFull().gap(12);
        in = if (fits) in.row().itemsCenter() else in.column();
        defer in.end();
        {
            // `gap(4)` above `page_subtitle`'s own 4.
            const col = ui.div(c).column().w(words_w);
            defer col.end();
            title(c, k, "Screen Recording", words_w);
            set.space(c, 4);
            subtitleIn(c, k, description, words_w);
        }
        const ctl = ui.div(c).row().gap(8).itemsCenter();
        defer ctl.end();
        badge(c, k, status).end();
        if (allow) if (shots.action(c, k, "Allow")) {
            shots.request("/System/Library/Frameworks/CoreGraphics.framework/CoreGraphics", "CGRequestScreenCaptureAccess");
            p.screen_requested = true;
        };
        if (after) {
            if (shots.action(c, k, "Open System Settings")) _ = nanoui.shell.openUrl("x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture");
        }
    }
    set.space(c, 4);
}

/// Managed local NanoAttention server (Flint INT4, Inkling 2 Mini, Qwen4-35B-A3B, Muse-Glimmer-1.5-30B INT4/INT8, and Muse-Spark-Open-816B-A42B) with unified-memory guard (macOS only).
pub fn nativeFlintCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (comptime @import("builtin").os.tag != .macos) return;
    const flint = @import("native_flint.zig");
    const p = &a.view.agents;
    const st = &p.flint_status;
    const w = cardInner();
    const cd = card(c, k, 20);
    defer cd.end();
    const in = ui.div(c).column().wFull().p(16);
    defer in.end();

    const ready = p.flint == .ready;
    const running = ready and st.state == .running;
    const model = flint.effectiveModel(st, p.flint_model);
    const ram_ok = flint.ramSupportedFor(st, model);
    const max_ctx = flint.maxContextFor(st, model);
    const ctx = flint.effectiveContextFor(st, model, p.flint_context);
    const has_custom = p.flint_custom_dir.items.len > 0;
    const can_start = ready and flint.canStartFor(st, model, ctx, has_custom);
    const can_toggle = ready and !p.flint_busy and (running or can_start);
    const pill_label = if (ready) flint.statusBadgeFor(st, model, p.flint_busy, has_custom) else if (p.flint == .failed) "Unavailable" else "Checking…";

    // Header row: title + live status pill + explicit On/Off server switch.
    {
        const hdr = ui.div(c).row().wFull().gap(12).itemsCenter();
        defer hdr.end();
        const badge_w = badgeW(c, pill_label);
        const tw = @max(w - 12 - 32 - 8 - badge_w, 120);
        {
            const col = ui.div(c).column().w(tw);
            defer col.end();
            const top = ui.div(c).row().gap(8).itemsCenter();
            defer top.end();
            title(c, k, flint.name, @max(tw - 10, 80));
            ui.key(c, "native-flint-status-badge");
            var sb = ui.div(c).row().px(8).py(2).roundedFull().itemsCenter().gap(5);
            if (running) {
                sb = sb.bg(k.success.alpha(0.12));
            } else if (ready and (!ram_ok or !st.platform_supported)) {
                sb = sb.bg(k.warning.alpha(0.12));
            } else {
                sb = sb.border(k.border).borderW(1);
            }
            defer sb.end();
            if (running) kit.dot(c, 5, k.success);
            ui.text(c, pill_label, set.st(c, 10.5, .{ .color = if (running)
                k.success_muted.alpha(0.95)
            else if (ready and (!ram_ok or !st.platform_supported))
                k.warning.alpha(0.95)
            else
                k.muted }));
        }
        ui.spacer(c);
        ui.key(c, "native-flint-toggle");
        if (toggle(c, k, running, can_toggle)) {
            if (running) page.stopFlint(a) else page.startFlint(a);
        }
    }
    subtitleIn(c, k, flint.description, w);

    // Unified-memory headroom panel.
    if (ready) {
        set.space(c, 12);
        const mem_box = ui.div(c).column().wFull().p(12).gap(6).rounded(10).bg(k.ink(0.03)).border(k.border).borderW(1);
        defer mem_box.end();
        const inner_w = @max(w - 26, 120);
        const summary_buf = c.alloc().alloc(u8, 128) catch return;
        const summary = flint.ramSummaryFor(summary_buf, st, model, ctx);
        ui.text(c, summary, set.st(c, 12, .{ .weight = .medium, .wrap = true, .color = k.text }));
        if (st.platform_supported and st.total_ram_gb > 0) {
            const frac = flint.ramFractionFor(st, model, ctx);
            const bar_color = if (!ram_ok or frac >= 0.88)
                k.danger
            else if (flint.ramTierFor(st, model) == .tight or frac >= 0.68)
                k.warning
            else
                k.success;
            const meter = ui.div(c).row().w(inner_w).h(5).roundedFull().bg(k.ink(0.08)).clip();
            defer meter.end();
            if (frac > 0) _ = c.leaf(.{
                .width = .{ .px = inner_w * @max(frac, 0.02) },
                .height = .{ .px = 5 },
                .radius = 2.5,
                .background = bar_color.alpha(0.85),
            }, .none, null);
        }
        const adv = ui.div(c).column().w(inner_w);
        defer adv.end();
        ui.text(c, flint.ramAdviceFor(st, model), set.st(c, 11.5, .{ .wrap = true, .color = k.muted }));
    }

    // Model: the shared segmented control (32-point segments, arrow keys
    // move focus, Enter or Space picks). Fixed while the server runs, as
    // the context row's "Stop to change" says.
    if (ready and st.platform_supported) {
        set.space(c, 12);
        const mod_row = ui.div(c).row().wFull().gap(10).itemsCenter();
        defer mod_row.end();
        ui.text(c, "Model", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        var opts: [flint.ModelKind.family_tabs.len]groups.Option = undefined;
        for (flint.ModelKind.family_tabs, 0..) |kind, i| opts[i] = .{ .label = kind.familyLabel() };
        const family_model: flint.ModelKind = if (model == .glimmer_int8) .glimmer else model;
        const at = std.mem.indexOfScalar(flint.ModelKind, &flint.ModelKind.family_tabs, family_model) orelse 0;
        const can_switch = !running and !p.flint_busy;
        if (groups.pick(c, k, "NanoAttention model", &opts, at, can_switch, .radio_button, .settings)) |i| {
            const kind = flint.ModelKind.family_tabs[i];
            if (kind != family_model) {
                p.flint_model = kind;
                if (p.flint_context) |chosen_ctx| {
                    if (chosen_ctx > flint.maxContextFor(st, kind)) p.flint_context = null;
                }
                p.flint_custom_dir.clearRetainingCapacity();
                p.flint_err.clearRetainingCapacity();
                a.redraw();
            }
        }
    }

    // Precision selector for Muse-Glimmer-1.5-30B (INT4 vs INT8).
    if (ready and st.platform_supported and (model == .glimmer or model == .glimmer_int8)) {
        set.space(c, 8);
        const prec_row = ui.div(c).row().wFull().gap(10).itemsCenter();
        defer prec_row.end();
        ui.text(c, "Precision", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        const prec_opts = [_]groups.Option{
            .{ .label = "INT4 · 18 GB" },
            .{ .label = "INT8 · 39 GB" },
        };
        const prec_at: usize = if (model == .glimmer_int8) 1 else 0;
        const can_switch_prec = !running and !p.flint_busy;
        if (groups.pick(c, k, "NanoAttention glimmer precision", &prec_opts, prec_at, can_switch_prec, .radio_button, .settings)) |i| {
            const kind: flint.ModelKind = if (i == 1) .glimmer_int8 else .glimmer;
            if (kind != model) {
                p.flint_model = kind;
                if (p.flint_context) |chosen_ctx| {
                    if (chosen_ctx > flint.maxContextFor(st, kind)) p.flint_context = null;
                }
                p.flint_custom_dir.clearRetainingCapacity();
                p.flint_err.clearRetainingCapacity();
                a.redraw();
            }
        }
    }

    // RAM-gated context window selector.
    if (ready and st.platform_supported and ram_ok) {
        set.space(c, 10);
        const ctx_row = ui.div(c).row().wFull().gap(6).itemsCenter();
        defer ctx_row.end();
        ui.text(c, "Context", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        set.space(c, 2);
        const available = for (flint.context_presets, 0..) |preset, i| {
            if (preset > max_ctx) break i;
        } else flint.context_presets.len;
        const chosen = std.mem.indexOfScalar(u32, &flint.context_presets, ctx);
        const focus = groups.Roving.begin(c, ctx_row, "Context", chosen, if (running or p.flint_busy) 0 else available, false);
        for (flint.context_presets, 0..) |preset, i| {
            const allowed = preset <= max_ctx;
            const selected = chosen == i;
            const interactive = allowed and !running and !p.flint_busy;
            ui.key(c, c.print("native-flint-ctx-{d}", .{preset}));
            var pill = ui.div(c).row().roundedFull().control();
            pill = if (selected)
                pill.px(9).py(3).bg(k.success.alpha(0.14))
            else
                pill.px(9).py(3).border(k.border).borderW(1);
            if (!allowed or (running and !selected)) pill = pill.opacity(0.32);
            defer pill.end();
            const hot = interactive and !selected and pill.hovered();
            ui.text(c, flint.contextLabel(preset), set.st(c, 11, .{ .color = if (selected)
                k.success_muted.alpha(0.95)
            else if (hot)
                k.text
            else
                k.muted }));
            if (focus.activate(c, k, pill, i, .radio_button, flint.contextLabel(preset), selected) and !selected) {
                p.flint_context = preset;
                a.redraw();
            }
        }
        if (running) {
            ui.spacer(c);
            ui.text(c, "Stop to change", set.st(c, 11, .{ .color = k.muted }));
        }
    }

    // Checkpoint folder status & actions.
    set.space(c, 12);
    const model_bin_ok = flint.binaryAvailableFor(st, model);
    const model_ckpt_ok = flint.checkpointValidFor(st, model);
    // The model's in-app weights download, if the engine offers one.
    const download: ?flint.Download = if (ready) flint.downloadFor(st, model) else null;
    const download_under_way = if (download) |d| d.underWay() else false;
    if (ready and st.platform_supported) {
        const shown_dir = if (has_custom) p.flint_custom_dir.items else flint.checkpointDirFor(st, model);
        const dir_row = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer dir_row.end();
        kit.dot(c, 6, if (model_ckpt_ok or has_custom) k.success else k.ink(0.22));
        const label_w = @max(w - 14, 120);
        const dir_text = if (shown_dir.len > 0) blk: {
            if (!has_custom and ((model == .qwen4 and st.qwen4_draft_detected) or (model == .glimmer and st.glimmer_draft_detected) or (model == .glimmer_int8 and st.glimmer_int8_draft_detected) or (model == .spark and st.spark_draft_detected))) {
                break :blk c.print("Weights: {s} · DFlash2 draft detected", .{shown_dir});
            }
            break :blk c.print("Weights: {s}", .{shown_dir});
        } else "Weights folder not configured";
        kit.ellipsisText(c, dir_text, set.st(c, 12, .{ .color = if (model_ckpt_ok or has_custom) k.text else k.muted }), label_w);
    }

    if (ready and !model_bin_ok and st.platform_supported) {
        set.space(c, 6);
        const warn = ui.div(c).column().w(w);
        defer warn.end();
        ui.text(c, c.print("CodeGraff couldn’t find `{s}`, which runs this model. Reinstall CodeGraff on the Mac running this model. For a development build, set {s}.", .{ model.binaryName(), model.envVar() }), set.st(c, 11.5, .{ .wrap = true, .color = k.warning.alpha(0.95) }));
    } else if (running) {
        set.space(c, 6);
        const live_note = ui.div(c).column().w(w);
        defer live_note.end();
        const active_text = if ((model == .qwen4 and st.qwen4_draft_detected) or (model == .glimmer and st.glimmer_draft_detected) or (model == .glimmer_int8 and st.glimmer_int8_draft_detected) or (model == .spark and st.spark_draft_detected))
            c.print("Active in Graff as {s} · DFlash2 draft · single request at a time.", .{model.modelId()})
        else
            c.print("Active in Graff as {s} · single request at a time.", .{model.modelId()});
        ui.text(c, active_text, set.st(c, 11.5, .{ .wrap = true, .color = k.success_muted.alpha(0.9) }));
    } else if (download_under_way) {
        // The download's own lines below say what is happening; "Download
        // the … weights" would contradict them.
    } else if (ready and st.platform_supported and ram_ok and !model_ckpt_ok and !has_custom) {
        set.space(c, 6);
        const hint_box = ui.div(c).column().w(w);
        defer hint_box.end();
        // Why the engine didn't take the folder it has, then what to fetch
        // and how big it is, before the download button is reached.
        const hint = flint.checkpointHintFor(st, model);
        if (hint.len > 0) ui.text(c, hint, set.st(c, 11.5, .{ .wrap = true, .color = k.warning.alpha(0.95) }));
        ui.text(c, model.setupText(), set.st(c, 11.5, .{ .wrap = true, .color = k.muted }));
    }

    if (download) |d| if (d.underWay()) downloadLines(c, k, d, w);

    // A failed request from here first; else why the server itself failed.
    const failure = if (p.flint_err.items.len > 0) p.flint_err.items else if (ready) flint.failureText(st) else "";
    if (failure.len > 0) {
        set.space(c, 8);
        const eb = ui.div(c).column().w(w);
        defer eb.end();
        ui.text(c, failure, set.st(c, 12, .{ .wrap = true, .color = k.danger_muted.alpha(0.9) }));
    }

    set.space(c, 12);
    {
        const actions = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer actions.end();
        if (ready and flint.canChooseWeightsFor(st, model) and p.target == null and !running) {
            ui.key(c, "native-flint-choose-folder");
            if (cardAction(c, k, "Choose weights folder…", model.dialogTitle())) page.pickFlintFolder(a);
        }
        if (download) |d| {
            downloadActions(c, a, k, model, d, model_ckpt_ok);
        } else {
            // No in-app download for this model: its page, in the browser.
            ui.key(c, "native-flint-download");
            if (cardAction(c, k, flint.download_label, model.downloadNote())) page.openDownloadPage(a, model.downloadUrl());
        }
    }
}

/// What an in-app weights download is doing, how far it got, and why it
/// stopped if it failed. The words follow the engine's status.
fn downloadLines(c: *ui.Context, k: theme.Colors, d: @import("native_flint.zig").Download, w: f32) void {
    const flint = @import("native_flint.zig");
    set.space(c, 8);
    const box = ui.div(c).column().w(w).gap(6);
    defer box.end();
    const doing: []const u8 = switch (d.state) {
        .downloading => if (d.current_file.len > 0) c.print("Downloading {s}", .{d.current_file}) else "Starting the download…",
        .verifying => if (d.current_file.len > 0) c.print("Verifying {s}", .{d.current_file}) else "Verifying the downloaded files…",
        else => "",
    };
    if (doing.len > 0) kit.ellipsisText(c, doing, set.st(c, 12, .{ .weight = .medium, .color = k.text }), w);
    if (d.state == .failed) {
        const why = if (d.err.len > 0) d.err else "The download stopped. Try it again.";
        ui.text(c, why, set.st(c, 12, .{ .wrap = true, .color = k.danger_muted.alpha(0.9) }));
    }
    const line_buf = c.alloc().alloc(u8, 128) catch return;
    const line = flint.downloadProgressLine(line_buf, d);
    if (line.len == 0) return;
    {
        // How much is on disk. Green only while bytes are arriving.
        const frac = flint.downloadFraction(d);
        const meter = ui.div(c).row().w(w).h(5).roundedFull().bg(k.ink(0.08)).clip();
        defer meter.end();
        if (frac > 0) _ = c.leaf(.{
            .width = .{ .px = w * @max(frac, 0.01) },
            .height = .{ .px = 5 },
            .radius = 2.5,
            .background = if (d.active()) k.success.alpha(0.85) else k.ink(0.32),
        }, .none, null);
    }
    ui.text(c, line, set.st(c, 11.5, .{ .color = k.muted }));
}

/// The one or two things that can be done to a download in its state.
/// Start, resume and retry are one request under the name that fits.
/// `accepted`: the engine takes the folder as the model's weights.
fn downloadActions(c: *ui.Context, a: *App, k: theme.Colors, kind: @import("native_flint.zig").ModelKind, d: @import("native_flint.zig").Download, accepted: bool) void {
    const flint = @import("native_flint.zig");
    const Offer = enum { download, pause, @"resume", retry, verify, none };
    const offer: Offer = switch (d.state) {
        .not_downloaded => .download,
        .downloading, .verifying => .pause,
        .paused => .@"resume",
        // After a failure trying again can't fix, the offer comes back for
        // once the cause is dealt with.
        .failed => if (d.retryable) .retry else .download,
        // Every file is there by size, yet the engine doesn't take the
        // folder: starting again hashes each file and fetches a wrong one.
        .complete => if (accepted) .none else .verify,
    };
    // Sized for the note, which names the folder in full.
    const buf = c.alloc().alloc(u8, @max(512, flint.downloadNoteLen(d))) catch return;
    switch (offer) {
        .download => {
            ui.key(c, "native-flint-download");
            if (cardAction(c, k, flint.download_label, flint.downloadNoteFor(buf, kind, d))) page.downloadWeights(a, .start);
            return;
        },
        .pause => {
            ui.key(c, "native-flint-download-pause");
            if (cardAction(c, k, "Pause", "Stops after the piece in flight and keeps what was downloaded. Resume continues from there.")) page.downloadWeights(a, .pause);
        },
        .@"resume" => {
            ui.key(c, "native-flint-download-resume");
            if (cardAction(c, k, "Resume", "Continues the download from what is already on disk.")) page.downloadWeights(a, .start);
        },
        .retry => {
            ui.key(c, "native-flint-download-retry");
            if (cardAction(c, k, "Retry", "Tries again, continuing from what is already on disk.")) page.downloadWeights(a, .start);
        },
        .verify => {
            ui.key(c, "native-flint-download-verify");
            if (cardAction(c, k, "Verify weights", "Checks every downloaded file against its SHA-256 and downloads again any that doesn't match.")) page.downloadWeights(a, .start);
            return;
        },
        .none => return,
    }
    ui.key(c, "native-flint-download-cancel");
    if (cardAction(c, k, "Cancel", flint.downloadCancelNote(buf, d))) page.downloadWeights(a, .cancel);
}

/// A card's text button: 32 points tall, Enter or Space activates it as a
/// click does, and `tip` says where it leads before it is pressed.
pub fn cardAction(c: *ui.Context, k: theme.Colors, label: []const u8, tip: []const u8) bool {
    const b = @import("view_tooltip.zig").on(ui.div(c).row().h(32).px(10).gap(6).rounded(8).itemsCenter().hover(k.ink(0.06)).control(), k, .{ .text = tip });
    defer b.end();
    ui.text(c, label, set.st(c, 12, .{ .color = if (b.hovered()) k.text else k.muted }));
    return @import("control_behavior.zig").activate(c, b, k, label, true, false);
}

/// graff's child agents (`render_graff_draft_subagents`).
pub fn draftCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.agents;
    const ready = p.draft == .ready;
    const cd = card(c, k, 20);
    defer cd.end();
    const r = ui.div(c).row().wFull().p(16).gap(12).itemsCenter();
    defer r.end();
    const w = cardInner() - 12 - 32;
    {
        const col = ui.div(c).column().w(w);
        defer col.end();
        title(c, k, "Experimental Graff ACP child agents", w);
        subtitleIn(c, k, "Show live transcripts of Graff's foreground child agents while the parent turn runs. Background agents still show only in their parent's tool row. Needs Graff 0.0.302.5 or later; transcripts aren't restored when a session reloads yet.", w);
    }
    if (toggle(c, k, ready and p.draft_on, ready and !p.draft_saving)) loadDraft(a, !p.draft_on);
}

/// Bots, off until turned on here. The switch is graff's on this device
/// (`graff bot enable`), so a terminal and this window agree.
pub fn botsCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const bots = @import("bots.zig");
    const b = &a.bots;
    // Another device's switch is not this window's to flip, and an engine
    // from before bots has none.
    if (a.view.agents.target != null or b.phase == .absent) return;
    const ready = b.phase == .loaded;
    const cd = card(c, k, 20);
    defer cd.end();
    const in = ui.div(c).column().wFull().p(16);
    defer in.end();
    {
        const r = ui.div(c).row().wFull().gap(12).itemsCenter();
        defer r.end();
        const w = cardInner() - 12 - 32;
        {
            const col = ui.div(c).column().w(w);
            defer col.end();
            title(c, k, "Experimental: Bots", w);
            subtitleIn(c, k, "Standing roles with one job, their own memory, and routines that start by themselves while CodeGraff is open. They appear under your chats. Turning this off keeps every bot and runs nothing.", w);
        }
        ui.key(c, "bots-enabled");
        if (toggle(c, k, ready and b.enabled, ready and !b.busy)) bots.act(a, .{ .action = if (b.enabled) "disable" else "enable" });
    }
    // Why the switch did not move: an old graff, most often.
    if (b.notice.items.len > 0 and b.page == .none) {
        set.space(c, 8);
        const n = ui.div(c).column().w(cardInner());
        defer n.end();
        ui.text(c, b.notice.items, set.st(c, 12, .{ .wrap = true, .color = k.danger_muted.alpha(0.9) }));
    }
}

/// How much agents on the device may do without asking, first on the page:
/// setup's question, under setup's name for it.
pub fn accessCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const setup = @import("view_setup.zig");
    const p = &a.view.agents;
    const w = cardInner();
    const cd = card(c, k, 20);
    defer cd.end();
    const in = ui.div(c).column().wFull().p(16).gap(2);
    defer in.end();
    title(c, k, "Access", w);
    subtitleIn(c, k, "How much agents on this device can do without asking. Applies to new runs of Codex, Claude Code and ACP agents.", w);
    if (p.autonomy != .failed) set.space(c, 8);
    switch (p.autonomy) {
        .ready => {
            var opts: [setup.Autonomy.all.len]groups.Option = undefined;
            for (setup.Autonomy.all, 0..) |x, i| opts[i] = .{ .label = x.label() };
            const at = std.mem.indexOfScalar(setup.Autonomy, &setup.Autonomy.all, p.autonomy_level) orelse 0;
            const r = ui.div(c).row();
            defer r.end();
            if (groups.pickFit(c, k, "Access", &opts, at, !p.autonomy_saving, .radio_button, .settings, w)) |i| {
                const x = setup.Autonomy.all[i];
                if (x != p.autonomy_level) page.loadAutonomy(a, x);
            }
        },
        // No level is lit before the device has said its own; the control's
        // room is kept, so its answer moves nothing.
        .idle, .loading => set.space(c, 36),
        .failed => {},
    }
    const note: []const u8 = switch (p.autonomy) {
        .ready => if (p.autonomy_chosen) p.autonomy_level.blurb() else c.print("{s} The default until you pick one.", .{p.autonomy_level.blurb()}),
        .failed => "Update CodeGraff on that computer to set this.",
        .idle, .loading => " ",
    };
    set.space(c, 6);
    const n = ui.div(c).column().w(w);
    defer n.end();
    ui.text(c, note, set.st(c, 12, .{ .wrap = true, .color = k.muted }));
}

/// First-run setup, to go through again.
pub fn setupCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const setup = @import("view_setup.zig");
    const w = cardInner();
    const cd = card(c, k, 20);
    defer cd.end();
    const r = ui.div(c).row().wFull().p(16).gap(12).itemsCenter();
    defer r.end();
    const tw = w - 12 - actionW(c, "Replay setup");
    {
        const col = ui.div(c).column().w(tw);
        defer col.end();
        title(c, k, "First-run setup", tw);
        subtitleIn(c, k, "Agent, effort, access and notifications, one question at a time.", tw);
    }
    ui.key(c, "replay-setup");
    if (shots.action(c, k, "Replay setup")) setup.open(a, 0);
}

/// The session-title agent and model (`render_titles`).
pub fn titlesCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    const p = &a.view.agents;
    const w = cardInner();
    const cd = card(c, k, 20);
    defer cd.end();
    const in = ui.div(c).column().wFull().p(16);
    defer in.end();
    title(c, k, "Session titles", w);
    subtitleIn(c, k, "Graff, Claude Code and Codex can name chats from your first message. You can rename a chat at any time.", w);
    if (p.titles != .ready) {
        set.space(c, 8);
        const m = ui.div(c).column().w(w);
        defer m.end();
        ui.text(c, if (p.titles == .failed) p.titles_failure.items else "Loading title settings…", set.st(c, 14, .{ .wrap = true, .color = k.text }));
        return;
    }
    for ([_]bool{ false, true }) |is_model| titleRow(c, a, k, is_model, w);
    if (p.models == .failed) _ = errorStrip(c, k, p.models_failure.items, w);
}

fn modelLabel(p: *const Page, id: []const u8) []const u8 {
    if (p.models == .ready) if (p.title_models) |ms| for (ms.items) |m| if (std.mem.eql(u8, m.id, id)) return m.label;
    return id;
}

fn titleRow(c: *ui.Context, a: *App, k: theme.Colors, is_model: bool, w: f32) void {
    const p = &a.view.agents;
    const automatic = if (p.title_harness == null)
        "Automatic (depends on agent)"
    else if (p.title_harness == .graff)
        "Automatic (Graff default)"
    else
        "Automatic (cheapest model)";
    const label = if (is_model)
        (if (p.title_model) |m| modelLabel(p, m) else automatic)
    else
        agents.titleHarnessLabel(p.title_harness);
    const interactive = !p.title_saving and (!is_model or p.title_harness != null);
    const name = if (is_model) "Title model" else "Title harness";
    set.space(c, 12);
    title(c, k, name, w);
    {
        ui.key(c, if (is_model) "title-model" else "title-harness");
        var g = ui.div(c).row().wFull().px(10).py(6).rounded(8).control();
        if (interactive) g = g.hover(k.ink(0.06)) else g = g.opacity(0.5);
        defer g.end();
        ui.text(c, label, set.st(c, 12, .{ .color = if (interactive and g.hovered()) k.text else k.muted }));
        if (toggleMenu(c, a, k, g, c.print("{s}, {s}", .{ name, label }), interactive, p.title_menu == is_model)) {
            p.device_menu = false;
            p.title_menu = if (p.title_menu == is_model) null else is_model;
            a.redraw();
        } else if (p.title_menu == is_model and (!interactive or (c.keyboard_modality and c.focus != g.id()))) {
            p.title_menu = null;
        }
    }
    if (p.title_menu != is_model) return;
    ui.key(c, if (is_model) "title-model-options" else "title-harness-options");
    const list = ui.div(c).column().wFull().maxH(240).scrollY();
    defer list.end();
    c.addA11y(list.index, .listbox, name, "", false, true);
    const cur = &a.view.popup;
    cur.begin(if (is_model) .title_model else .title_harness);
    defer cur.end();
    cur.scroll = list.id();
    // "Automatic", then each model, or each agent on, installed and able
    // to title.
    if (choiceRow(c, a, k, "Automatic", p.title_model == null and (is_model or p.title_harness == null))) {
        loadTitles(a, .{ .harness = if (is_model) p.title_harness else null, .model = null });
    }
    if (is_model) {
        if (p.models == .ready) if (p.title_models) |ms| for (ms.items) |m| {
            const on = if (p.title_model) |model| std.mem.eql(u8, model, m.id) else false;
            ui.key(c, c.print("title-choice-model-{s}", .{m.id}));
            if (choiceRow(c, a, k, m.label, on)) loadTitles(a, .{ .harness = p.title_harness, .model = m.id });
        };
    } else if (p.phase == .ready) for (p.descriptors()) |d| {
        if (!(agents.descriptorEnabled(d) and d.installed and agents.supportsTitles(d.id) and d.id != .mock)) continue;
        ui.key(c, c.print("title-choice-harness-{s}", .{d.id.wire()}));
        const selected = p.title_harness == d.id;
        if (choiceRow(c, a, k, d.name, selected)) {
            if (selected) {
                p.title_menu = null;
                a.redraw();
            } else loadTitles(a, .{ .harness = d.id, .model = null });
        }
    };
}

fn choiceRow(c: *ui.Context, a: *App, k: theme.Colors, label: []const u8, active: bool) bool {
    const r = ui.div(c).row().wFull().px(8).py(6).gap(10).itemsCenter().rounded(7).control();
    defer r.end();
    c.addA11y(r.index, .option, label, "", active, true);
    const it = a.view.popup.row(r, k.selected, active);
    ui.text(c, label, set.st(c, 13, .{ .color = if (active or it.lit) k.text else k.text.alpha(0.9) }));
    if (active) icons.icon(c, .check, 12, k.muted, 0);
    return it.picked;
}
