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
const App = @import("app.zig").App;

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
        return x.labelFor(.parakeet);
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
        return x.tipFor(.parakeet);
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
    provider: local.Provider = .parakeet,
    installed: bool = false,
    phase: dl.Phase = .idle,
    part_bytes: u64 = 0,
    total_bytes: u64 = models.parakeet.bytes,
    /// A refused start's words ("" for none).
    refusal: []const u8 = "",
    /// A failed conversion's error name.
    detail: []const u8 = "",
};

pub const Card = struct {
    provider: local.Provider = .parakeet,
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
