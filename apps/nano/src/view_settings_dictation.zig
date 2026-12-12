//! Settings › Agents › Transcription: choose between Parakeet (On-device)
//! and Codex voice, download/verify the model, and view status pills and
//! remedies. Apple Silicon Macs only; the card is compiled out elsewhere.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const groups = @import("control_group.zig");
const page = @import("view_settings_agents.zig");
const cards = @import("view_settings_agents_cards.zig");
const dl = @import("dictation_download.zig");
const models = @import("dictation_models.zig");
const local = @import("dictation_local.zig");
const dictate = @import("app_dictation.zig");
const global = @import("app_dictation_global.zig");
const machine = @import("dictation_machine.zig");
const history_mod = @import("dictation_history.zig");
const translate = @import("dictation_translate.zig");
const App = @import("app.zig").App;
const has_mac = local.supported;
const system_mac = if (has_mac) @import("dictation_system_mac.zig") else struct {};

pub const title = "Transcription";
pub const body = "Recognize speech in the composer. Parakeet (English) and Cohere Transcribe 2.0 Nano / 2B (14 languages) run on this Mac with audio kept on device; Codex voice uses your Codex account.";
pub const licence = "Speech model: NVIDIA Parakeet Unified English 0.6B, licensed by NVIDIA Corporation under the NVIDIA Open Model License.";
pub const cohere_licence = "Speech model: CohereLabs Cohere Transcribe 2.0 Nano (14 languages, Q8_0), licensed under the Apache-2.0 License.";
pub const cohere_2b_licence = "Speech model: CohereLabs Cohere Transcribe 2.0 (2B, 14 languages, Q8_0), licensed under the Apache-2.0 License.";

pub fn licenceText(p: local.Provider) []const u8 {
    return switch (p) {
        .cohere => cohere_licence,
        .cohere_2b => cohere_2b_licence,
        else => licence,
    };
}

pub const Action = enum {
    cancel,
    resume_download,
    remove,
    remove_model,
    download,
    download_again,
    choose_folder,

    pub fn label(x: Action) []const u8 {
        return x.labelFor(.cohere);
    }

    pub fn labelFor(x: Action, p: local.Provider) []const u8 {
        return switch (x) {
            .cancel => "Cancel",
            .resume_download => "Resume",
            .remove => "Remove",
            .remove_model => "Remove model",
            .download => switch (p) {
                .cohere => "Download (472 MB)",
                .cohere_2b => "Download (2.4 GB)",
                else => "Download (731 MB)",
            },
            .download_again => "Download again",
            .choose_folder => "Choose folder…",
        };
    }

    /// Where it leads, before it is pressed.
    pub fn tip(x: Action) []const u8 {
        return x.tipFor(.cohere);
    }

    pub fn tipFor(x: Action, p: local.Provider) []const u8 {
        return switch (x) {
            .cancel => "Stop the download. What has come is kept for Resume.",
            .resume_download => "Download the rest of the speech model",
            .remove => "Delete the partial download",
            .remove_model => "Delete the speech model from this Mac",
            .download, .download_again => "Download the speech model",
            .choose_folder => switch (p) {
                .cohere, .cohere_2b => "Use a copy you already have: a folder with model.safetensors and config.json",
                else => "Use a copy you already have: a folder with parakeet-unified-en-0.6b-Q8_0.gguf, or a converted copy of it",
            },
        };
    }
};

pub const Input = struct {
    provider: local.Provider = .cohere,
    installed: bool = false,
    phase: dl.Phase = .idle,
    part_bytes: u64 = 0,
    total_bytes: u64 = models.cohere.bytes,
    /// A refused start's words ("" for none).
    refusal: []const u8 = "",
    /// A failed conversion's error name.
    detail: []const u8 = "",
};

pub const Card = struct {
    provider: local.Provider = .cohere,
    pill: ?[]const u8 = null,
    note: []const u8 = "",
    failure: ?[]const u8 = null,
    actions: [4]Action = undefined,
    action_count: usize = 0,

    pub fn has(c: *const Card, action: Action) bool {
        return std.mem.indexOfScalar(Action, c.actions[0..c.action_count], action) != null;
    }

    pub fn offer(c: *Card, action: Action) void {
        if (c.action_count == c.actions.len or c.has(action)) return;
        c.actions[c.action_count] = action;
        c.action_count += 1;
    }
};

/// What the card says and offers for this state.
pub fn describe(buf: []u8, in: Input) Card {
    var card = forState(buf, in);
    if (in.refusal.len > 0) card.failure = in.refusal;
    return card;
}

fn forState(buf: []u8, in: Input) Card {
    var card: Card = .{ .provider = in.provider };
    const busy = switch (in.phase) {
        .downloading, .checking, .installing => true,
        else => false,
    };
    const is_local = in.provider.isLocal();

    if (in.installed and !busy) {
        if (is_local) {
            card.pill = "Ready";
            card.note = "Loads when you first dictate and unloads after 5 minutes idle.";
        } else {
            card.note = "Codex voice uses your Codex account. Your on-device speech model stays on this Mac.";
        }
        card.offer(.remove_model);
        return card;
    }

    switch (in.phase) {
        .downloading => {
            if (is_local) card.pill = "Downloading";
            card.note = dl.downloadingText(buf, in.part_bytes, in.total_bytes);
            card.offer(.cancel);
        },
        .checking => {
            if (is_local) card.pill = "Downloading";
            card.note = "Checking the speech model…";
        },
        .installing => {
            if (is_local) card.pill = "Downloading";
            card.note = "Preparing the speech model…";
        },
        .paused => {
            if (is_local) card.pill = "Paused";
            card.note = dl.pausedText(buf, in.part_bytes, in.total_bytes);
            card.offer(.resume_download);
            card.offer(.remove);
        },
        .failed_check => {
            card.failure = dl.failed_check_text;
            if (is_local) {
                card.offer(.download_again);
                card.offer(.choose_folder);
            }
        },
        .not_found => {
            card.failure = dl.not_found_text;
            if (is_local) card.offer(.choose_folder);
            if (in.part_bytes > 0) card.offer(.remove);
        },
        .failed_install => {
            card.failure = std.fmt.bufPrint(buf, "The speech model couldn't be prepared ({s}).", .{if (in.detail.len > 0) in.detail else "unknown error"}) catch "The speech model couldn't be prepared.";
            card.offer(.remove);
        },
        .wrong_copy => {
            card.failure = dl.wrong_copy_text;
            if (is_local) card.offer(.choose_folder);
        },
        .idle, .installed => {
            if (is_local) {
                if (in.refusal.len == 0) {
                    card.pill = "Not downloaded";
                    card.note = "The speech model isn't on this Mac yet.";
                    card.offer(.download);
                } else {
                    card.pill = "Not downloaded";
                    card.note = "";
                }
                card.offer(.choose_folder);
            } else {
                card.note = "Codex voice uses your Codex account.";
            }
        },
    }
    return card;
}

fn inputFor(a: *const App) Input {
    const l = &a.dictation.local;
    return .{
        .provider = dictate.currentProvider(a),
        .installed = l.installed,
        .phase = l.phase,
        .part_bytes = l.part_bytes,
        .total_bytes = l.model.bytes,
        .refusal = dictate.cardFailure(a) orelse "",
        .detail = dictate.failureDetail(a),
    };
}

/// Settings › Agents › Transcription picker card.
pub fn dictationCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (comptime !local.supported) return;
    if (a.view.agents.target != null) return;
    var buf: [240]u8 = undefined;
    const d = describe(&buf, inputFor(a));
    const w = page.cardInner();
    const cd = page.card(c, k, 20);
    defer cd.end();
    const in = ui.div(c).column().wFull().p(16);
    defer in.end();

    {
        const hdr = ui.div(c).row().wFull().gap(12).itemsCenter();
        defer hdr.end();
        const pill_w: f32 = if (d.pill) |p| page.badgeW(c, p) + 8 else 0;
        const tw = @max(w - pill_w, 120);
        const top = ui.div(c).row().w(tw).gap(8).itemsCenter();
        defer top.end();
        page.title(c, k, title, @max(tw - pill_w, 80));
        if (d.pill) |p| pill(c, k, p);
    }
    page.subtitleIn(c, k, body, w);

    {
        set.space(c, 10);
        const tab_opts = [_]groups.Option{
            .{ .label = "Models" },
            .{ .label = "System-Wide" },
            .{ .label = "Translate" },
            .{ .label = "History" },
        };
        const p = &a.view.agents;
        if (groups.pickFit(c, k, "Transcription section", &tab_opts, @intFromEnum(p.dictation_tab), true, .tab, .compact, w)) |ix| {
            p.dictation_tab = @enumFromInt(ix);
            a.redraw();
        }
    }

    switch (a.view.agents.dictation_tab) {
        .models => renderModelsTab(c, a, k, d, w),
        .system => renderSystemTab(c, a, k, w),
        .translate => renderTranslateTab(c, a, k, w),
        .history => renderHistoryTab(c, a, k, w),
    }
}

fn renderModelsTab(c: *ui.Context, a: *App, k: theme.Colors, d: Card, w: f32) void {
    // Provider segmented picker (`Parakeet (On-device)` | `Cohere Transcribe` | `Cohere 2.0 (2B)` | `Codex voice`),
    // using the shared `.settings` segmented control matching DESIGN.md.
    {
        set.space(c, 12);
        const opts = [_]groups.Option{
            .{ .label = local.Provider.parakeet.label() },
            .{ .label = local.Provider.cohere.label() },
            .{ .label = local.Provider.cohere_2b.label() },
            .{ .label = local.Provider.codex.label() },
        };
        const selected_ix: usize = switch (d.provider) {
            .parakeet => 0,
            .cohere => 1,
            .cohere_2b => 2,
            .codex => 3,
        };
        const picker_w = groups.width(c, &opts);
        const fits_inline = w >= picker_w + 88;
        var row = ui.div(c).wFull().gap(10);
        row = if (fits_inline) row.row().itemsCenter() else row.column();
        defer row.end();
        ui.text(c, "Provider", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        if (fits_inline) ui.spacer(c);
        if (groups.pickFit(c, k, "Transcription provider", &opts, selected_ix, true, .radio_button, .settings, w)) |ix| {
            dictate.setProvider(a, switch (ix) {
                0 => .parakeet,
                1 => .cohere,
                2 => .cohere_2b,
                else => .codex,
            });
        }
    }

    if (d.note.len > 0) {
        set.space(c, 10);
        const n = ui.div(c).column().w(w);
        defer n.end();
        ui.text(c, d.note, set.st(c, 12, .{ .wrap = true, .color = k.text }));
    }
    if (d.failure) |text| {
        set.space(c, 8);
        const f = ui.div(c).column().w(w);
        defer f.end();
        ui.text(c, text, set.st(c, 12, .{ .wrap = true, .color = k.danger_muted.alpha(0.9) }));
    }
    if (d.action_count > 0) {
        set.space(c, 10);
        const row = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer row.end();
        for (d.actions[0..d.action_count]) |x| {
            ui.key(c, c.print("local-dictation-{t}", .{x}));
            if (cards.cardAction(c, k, x.labelFor(d.provider), x.tipFor(d.provider))) act(a, x);
        }
    }
    set.space(c, 10);
    const foot = ui.div(c).column().w(w);
    defer foot.end();
    ui.text(c, licenceText(d.provider), set.st(c, 11, .{ .wrap = true, .color = k.muted }));
}

fn renderSystemTab(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    set.space(c, 12);
    const enabled = a.settings.get(.global_dictation_enabled);
    const has_model = global.resolveInstalledLocalModel(a) != null;
    const has_ax = global.accessibilityGranted(a);
    const pill_label: []const u8 = if (!enabled)
        "Off"
    else if (!has_model)
        "Needs model"
    else if (!has_ax)
        "Fallback hotkey"
    else
        "Active";

    {
        const hdr = ui.div(c).row().wFull().gap(12).itemsCenter();
        defer hdr.end();
        const badge_w = page.badgeW(c, pill_label);
        const tw = @max(w - 12 - 32 - 8 - badge_w, 120);
        {
            const col = ui.div(c).row().w(tw).gap(8).itemsCenter();
            defer col.end();
            ui.text(c, "System-Wide Dictation", set.st(c, 13, .{ .weight = .medium, .color = k.text }));
            ui.key(c, "global-dictation-status-pill");
            const active = std.mem.eql(u8, pill_label, "Active");
            var sb = ui.div(c).row().px(8).py(2).roundedFull().itemsCenter().gap(5);
            sb = if (active) sb.bg(k.success.alpha(0.12)) else sb.border(k.border).borderW(1);
            defer sb.end();
            if (active) kit.dot(c, 5, k.success);
            ui.text(c, pill_label, set.st(c, 10.5, .{ .color = if (active) k.success_muted.alpha(0.95) else k.muted }));
        }
        ui.spacer(c);
        ui.key(c, "global-dictation-enabled");
        if (page.toggle(c, k, enabled, true)) {
            a.settings.toggle(.global_dictation_enabled);
            if (!a.dictation.global.started) global.start(a) else global.reconcile(a);
            a.redraw();
        }
    }
    set.space(c, 4);
    ui.text(c, "Hold or double-tap Option anywhere on your Mac to dictate into CodeGraff or paste into any app. Runs offline using Parakeet or Cohere Transcribe.", set.st(c, 12, .{ .wrap = true, .color = k.muted }));

    {
        set.space(c, 12);
        const opts = [_]groups.Option{
            .{ .label = machine.Mode.labels[0] },
            .{ .label = machine.Mode.labels[1] },
            .{ .label = machine.Mode.labels[2] },
        };
        const m = global.mode(a);
        const selected_ix: usize = switch (m) {
            .hold_or_double => 0,
            .hold => 1,
            .tap => 2,
        };
        const picker_w = groups.width(c, &opts);
        const fits_inline = w >= picker_w + 100;
        var row = ui.div(c).wFull().gap(10);
        row = if (fits_inline) row.row().itemsCenter() else row.column();
        defer row.end();
        ui.text(c, "Trigger mode", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        if (fits_inline) ui.spacer(c);
        if (groups.pickFit(c, k, "System dictation trigger mode", &opts, selected_ix, true, .radio_button, .settings, w)) |ix| {
            global.setMode(a, switch (ix) {
                0 => .hold_or_double,
                1 => .hold,
                else => .tap,
            });
        }
    }

    {
        set.space(c, 10);
        const choice = global.shortcutChoice(a);
        var sc_buf: [48]u8 = undefined;
        const sc_str = std.fmt.bufPrint(&sc_buf, "{f}", .{choice}) catch "\u{2325}";
        const row = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer row.end();
        ui.text(c, c.print("Trigger: {s}   \u{00B7}   Re-paste last: \u{2325}\u{21E7}V", .{sc_str}), set.st(c, 12, .{ .color = k.muted }));
        ui.spacer(c);
        ui.key(c, "global-dictation-key-opt");
        if (cards.cardAction(c, k, "\u{2325} Option", "Use lone Option hold / double-tap")) {
            global.setShortcut(a, .dictate);
        }
        ui.key(c, "global-dictation-key-fallback");
        if (cards.cardAction(c, k, "\u{2303}\u{2325}Space", "Use Control-Option-Space hotkey")) {
            global.setShortcut(a, .fallback);
        }
    }

    if (comptime has_mac) {
        if (!has_ax) {
            set.space(c, 10);
            const row = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer row.end();
            const msg = "Accessibility lets Option work alone and auto-pastes into any app (falls back to \u{2303}\u{2325}Space meanwhile).";
            const col = ui.div(c).column().grow().w(0);
            ui.text(c, msg, set.st(c, 11.5, .{ .wrap = true, .color = k.muted }));
            col.end();
            ui.key(c, "global-dictation-ax-ask");
            if (cards.cardAction(c, k, "Allow Accessibility", "Open System Settings Privacy & Security Accessibility")) {
                system_mac.askAccessibility();
            }
        }
        if (a.dictation.local.micOf()) |mic| {
            if (mic.status(mic.ctx) != .granted) {
                set.space(c, 8);
                const row = ui.div(c).row().wFull().gap(8).itemsCenter();
                defer row.end();
                ui.text(c, "Microphone access is required for system-wide dictation.", set.st(c, 11.5, .{ .color = k.muted }));
                ui.spacer(c);
                ui.key(c, "global-dictation-mic-ask");
                if (cards.cardAction(c, k, "Allow Microphone", "Grant microphone permission")) {
                    if (mic.status(mic.ctx) == .unknown) global.askMicrophonePermission(a) else system_mac.openMicrophoneSettings();
                }
            }
        }
    }

    set.space(c, 12);
    toggleRow(c, a, k, "global-live-preview", "Live words under HUD pill", .global_dictation_live_preview);
    toggleRow(c, a, k, "global-warm-mic", "Keep microphone warm (450 ms pre-roll)", .global_dictation_warm_mic);
    toggleRow(c, a, k, "global-restore-clipboard", "Restore clipboard after auto-paste", .global_dictation_restore_clipboard);
    toggleRow(c, a, k, "global-join-takes", "Smart space between consecutive dictations", .global_dictation_join_takes);
    toggleRow(c, a, k, "global-sounds", "Start & finish sound cues", .global_dictation_sounds);
    toggleRow(c, a, k, "global-hud-bottom", "Show floating HUD pill at bottom of screen", .global_dictation_hud_bottom);
}

fn renderTranslateTab(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const p = &a.view.agents;
    const on = a.settings.get(.global_dictation_translate);
    const tgt = global.translateTarget(a);

    set.space(c, 12);
    {
        const hdr = ui.div(c).row().wFull().gap(12).itemsCenter();
        defer hdr.end();
        ui.text(c, "Speak-to-Translate", set.st(c, 13, .{ .weight = .medium, .color = k.text }));
        ui.spacer(c);
        ui.key(c, "global-translate-toggle");
        if (page.toggle(c, k, on, true)) {
            a.settings.toggle(.global_dictation_translate);
            global.reconcile(a);
            a.redraw();
        }
    }
    set.space(c, 4);
    ui.text(c, "Speak in one language and automatically insert on-device Apple Translation output into CodeGraff or any app.", set.st(c, 12, .{ .wrap = true, .color = k.muted }));

    set.space(c, 10);
    {
        const opts = [_]groups.Option{
            .{ .label = translate.Target.presets[0].label() },
            .{ .label = translate.Target.presets[1].label() },
            .{ .label = translate.Target.presets[2].label() },
            .{ .label = translate.Target.presets[3].label() },
        };
        const selected_ix: usize = for (translate.Target.presets, 0..) |preset, idx| {
            if (preset == tgt) break idx;
        } else opts.len;

        const picker_w = groups.width(c, &opts);
        const fits_inline = w >= picker_w + 80;
        var row = ui.div(c).wFull().gap(8);
        row = if (fits_inline) row.row().itemsCenter() else row.column();
        defer row.end();
        ui.text(c, "Target", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        if (fits_inline) ui.spacer(c);
        if (groups.pickFit(c, k, "Translate target language", &opts, selected_ix, true, .radio_button, .settings, w)) |ix| {
            global.setTranslateTarget(a, translate.Target.presets[ix]);
        }
    }

    set.space(c, 8);
    {
        const g = &a.dictation.global;
        const pack_note: []const u8 = switch (g.pack_state) {
            .installed => "Pack installed on this Mac",
            .supported => "Download language pack in System Settings \u{203A} Translation Languages",
            .unsupported => "Requires macOS 26 Apple Translation",
            .helper_missing => "Build with harness-translate helper",
            .unknown => tgt.label(),
        };
        const row = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer row.end();
        ui.text(c, c.print("Active: {s} ({s}) \u{00B7} {s}", .{ tgt.label(), tgt.shortCode(), pack_note }), set.st(c, 11.5, .{ .color = k.muted }));
        ui.spacer(c);
        ui.key(c, "global-translate-cycle");
        if (cards.cardAction(c, k, "More languages…", "Cycle through English, Chinese, Korean, Portuguese, Italian, Hindi")) {
            global.setTranslateTarget(a, tgt.nextSelectable());
        }
        if (comptime has_mac) {
            ui.key(c, "global-translate-settings");
            if (cards.cardAction(c, k, "Translation Languages", "Open System Settings Translation Languages")) {
                system_mac.openTranslationSettings();
            }
        }
    }

    set.space(c, 14);
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    set.space(c, 12);

    ui.text(c, "Output & Replacements", set.st(c, 13, .{ .weight = .medium, .color = k.text }));
    set.space(c, 4);
    ui.text(c, "Format output or rewrite terms (use \"heard => written\", separated by ; or new lines).", set.st(c, 12, .{ .wrap = true, .color = k.muted }));
    set.space(c, 8);
    toggleRow(c, a, k, "global-no-final-period", "Strip trailing period from short dictations", .global_dictation_no_final_period);
    toggleRow(c, a, k, "global-lowercase", "Convert dictated output to lowercase", .global_dictation_lowercase);

    if (!p.dictation_replacements_synced) {
        p.dictation_replacements.set(global.replacementsText(a));
        p.dictation_replacements_synced = true;
    }

    set.space(c, 8);
    {
        const box = ui.div(c).row().wFull().px(10).py(8).rounded(8).border(k.border).borderW(1).bg(k.ink(0.03));
        defer box.end();
        const res = ui.textField(c, &p.dictation_replacements, .{
            .placeholder = "nano ui => nanoui; um => ",
            .placeholder_color = k.faint,
            .width = .fill,
            .bare = true,
            .multiline = true,
            .max_lines = 4,
            .size = 12,
            .line_height = 18,
            .mono = true,
        });
        if (res.changed) {
            global.setReplacementsText(a, p.dictation_replacements.text());
        }
    }
}

fn renderHistoryTab(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const p = &a.view.agents;
    set.space(c, 12);

    const h = global.ensureHistory(a);
    const now_s: i64 = @divFloor(a.nowMs(), 1000);
    const st: history_mod.Stats = if (h) |hist| hist.computeStats(now_s) else .{};
    const backup_dir = global.statsBackupDir(a);
    {
        const box = ui.div(c).column().w(w).p(12).gap(10).rounded(12).border(k.border).borderW(1).bg(k.ink(0.02));
        defer box.end();
        {
            const top = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer top.end();
            ui.text(c, "Voice Stats & Backup", set.st(c, 13, .{ .weight = .medium, .color = k.text }));
            ui.spacer(c);
            if (backup_dir.len > 0) {
                const base = std.fs.path.basename(backup_dir);
                const chip = ui.div(c).row().px(8).py(2).roundedFull().border(k.border).borderW(1);
                defer chip.end();
                ui.text(c, c.print("Folder: {s}", .{if (base.len > 0) base else backup_dir}), set.st(c, 10.5, .{ .color = k.muted }));
            }
        }
        {
            const row = ui.div(c).row().wFull().gap(10);
            defer row.end();
            statTile(c, k, "Words", c.print("{d}", .{st.total_words}));
            statTile(c, k, "Dictations", c.print("{d}", .{st.total_sessions}));
            statTile(c, k, "Time saved", c.print("{d:.1}m", .{st.estimated_minutes_saved}));
            statTile(c, k, "Streak", c.print("{d}d", .{st.current_streak_days}));
        }
        {
            const actions = ui.div(c).row().wFull().gap(8).itemsCenter();
            defer actions.end();
            ui.key(c, "global-stats-choose-folder");
            if (cards.cardAction(c, k, if (backup_dir.len == 0) "Choose Backup Folder…" else "Change Folder…", "Save JSON and CSV stats snapshots to any folder")) {
                global.chooseStatsBackupFolder(a);
            }
            if (backup_dir.len > 0) {
                ui.key(c, "global-stats-save-now");
                if (cards.cardAction(c, k, "Save Backup Now", "Write updated JSON and CSV stats")) {
                    global.saveStatsBackupNow(a);
                }
                ui.key(c, "global-stats-unlink");
                if (cards.cardAction(c, k, "Unlink", "Stop syncing stats to this folder")) {
                    global.clearStatsBackupDir(a);
                }
            }
            ui.spacer(c);
            ui.key(c, "global-stats-copy-md");
            if (cards.cardAction(c, k, "Copy Summary", "Copy Markdown stats summary to clipboard")) {
                global.copyStatsMarkdown(a);
            }
        }
        const notice = global.statsNotice(a);
        if (notice.len > 0) {
            ui.text(c, notice, set.st(c, 11.5, .{ .wrap = true, .color = k.muted }));
        }
    }

    set.space(c, 14);
    {
        const hdr = ui.div(c).row().wFull().gap(8).itemsCenter();
        defer hdr.end();
        ui.text(c, "Recent Dictations", set.st(c, 13, .{ .weight = .medium, .color = k.text }));
        ui.spacer(c);
        if (h) |hist| {
            if (hist.entries.items.len > 0) {
                ui.key(c, "global-history-clear");
                if (cards.cardAction(c, k, "Clear all", "Delete all dictation history entries")) {
                    hist.clear();
                    a.redraw();
                }
            }
        }
    }

    set.space(c, 10);
    {
        const opts = [_]groups.Option{
            .{ .label = history_mod.Retention.labels[0] },
            .{ .label = history_mod.Retention.labels[1] },
            .{ .label = history_mod.Retention.labels[2] },
            .{ .label = history_mod.Retention.labels[3] },
        };
        const r = global.retention(a);
        const selected_ix: usize = @backingInt(r);
        const picker_w = groups.width(c, &opts);
        const fits_inline = w >= picker_w + 100;
        var row = ui.div(c).wFull().gap(8);
        row = if (fits_inline) row.row().itemsCenter() else row.column();
        defer row.end();
        ui.text(c, "Keep history", set.st(c, 12, .{ .weight = .medium, .color = k.text }));
        if (fits_inline) ui.spacer(c);
        if (groups.pickFit(c, k, "Dictation history retention", &opts, selected_ix, true, .radio_button, .settings, w)) |ix| {
            global.setRetention(a, @enumFromInt(ix));
        }
    }

    set.space(c, 10);
    {
        const sbox = ui.div(c).row().wFull().h(32).px(10).itemsCenter().rounded(8).border(k.border).borderW(1).bg(k.ink(0.03));
        defer sbox.end();
        _ = ui.textField(c, &p.dictation_history_search, .{
            .placeholder = "Search recent dictations…",
            .placeholder_color = k.faint,
            .width = .fill,
            .bare = true,
            .size = 12,
            .line_height = 18,
        });
    }

    const hist = h orelse return;
    var matches: std.ArrayList(u32) = .empty;
    defer matches.deinit(a.gpa);
    hist.search(a.gpa, p.dictation_history_search.text(), &matches) catch {};

    if (matches.items.len == 0) {
        set.space(c, 8);
        ui.text(c, if (hist.entries.items.len == 0) "No system dictations yet." else "No matching entries.", set.st(c, 12, .{ .color = k.muted }));
        return;
    }

    const show_count = @min(matches.items.len, 8);
    set.space(c, 8);
    for (matches.items[0..show_count]) |ix| {
        const entry = hist.entries.items[ix];
        ui.key(c, c.print("hist-row-{d}", .{entry.id}));
        const row = ui.div(c).row().wFull().py(6).gap(8).itemsCenter();
        defer row.end();
        {
            const col = ui.div(c).column().grow().w(0);
            defer col.end();
            ui.text(c, entry.text, set.st(c, 12, .{ .wrap = true, .color = k.text }));
            if (entry.model.len > 0) {
                ui.text(c, c.print("{s} \u{00B7} {d} ms", .{ entry.model, entry.ms }), set.st(c, 10.5, .{ .color = k.muted }));
            }
        }
        ui.key(c, c.print("hist-copy-{d}", .{entry.id}));
        if (cards.cardAction(c, k, "Copy", "Copy dictation text to clipboard")) {
            global.copyHistoryEntry(a, entry.text);
        }
        ui.key(c, c.print("hist-del-{d}", .{entry.id}));
        if (cards.cardAction(c, k, "Delete", "Remove entry")) {
            hist.remove(entry.id);
            a.redraw();
            break;
        }
    }
}

fn statTile(c: *ui.Context, k: theme.Colors, label: []const u8, value: []const u8) void {
    const col = ui.div(c).column().grow().w(0).gap(2);
    defer col.end();
    ui.text(c, value, set.st(c, 17, .{ .weight = .semibold, .tabular = true, .color = k.text }));
    ui.text(c, label, set.st(c, 11, .{ .color = k.muted }));
}

fn toggleRow(
    c: *ui.Context,
    a: *App,
    k: theme.Colors,
    key_id: []const u8,
    label_text: []const u8,
    comptime flag: @import("settings.zig").Flag,
) void {
    const r = ui.div(c).row().wFull().py(4).gap(12).itemsCenter();
    defer r.end();
    ui.text(c, label_text, set.st(c, 12, .{ .color = k.text }));
    ui.spacer(c);
    ui.key(c, key_id);
    if (page.toggle(c, k, a.settings.get(flag), true)) {
        a.settings.toggle(flag);
        global.reconcile(a);
        a.redraw();
    }
}

/// The status pill beside the title: success's tint when ready, a quiet
/// outline while the download runs or waits.
fn pill(c: *ui.Context, k: theme.Colors, label: []const u8) void {
    const ready = std.mem.eql(u8, label, "Ready");
    ui.key(c, "local-dictation-status");
    var sb = ui.div(c).row().px(8).py(2).roundedFull().itemsCenter().gap(5);
    sb = if (ready) sb.bg(k.success.alpha(0.12)) else sb.border(k.border).borderW(1);
    defer sb.end();
    if (ready) kit.dot(c, 5, k.success);
    ui.text(c, label, set.st(c, 10.5, .{ .color = if (ready) k.success_muted.alpha(0.95) else k.muted }));
}

fn act(a: *App, x: Action) void {
    switch (x) {
        .cancel => dictate.cancelDownload(a),
        .resume_download, .download, .download_again => dictate.resumeDownload(a),
        .remove, .remove_model => dictate.removeModel(a),
        .choose_folder => dictate.chooseFolder(a),
    }
}
