//! Settings › Agents › On-device dictation: one switch (turning it on
//! downloads the speech model: installing is opting in), what the download
//! is doing, and the model's remedies. Apple Silicon Macs only; the card
//! is compiled out elsewhere.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const kit = @import("view_kit.zig");
const set = @import("view_settings.zig");
const page = @import("view_settings_agents.zig");
const cards = @import("view_settings_agents_cards.zig");
const dl = @import("dictation_download.zig");
const models = @import("dictation_models.zig");
const local = @import("dictation_local.zig");
const dictate = @import("app_dictation.zig");
const App = @import("app.zig").App;

pub const title = "On-device dictation";
pub const body = "Type what you say into the composer. Speech is recognized on this Mac and the audio never leaves it. English only.";
pub const licence = "Speech model: NVIDIA Parakeet Unified English 0.6B, licensed by NVIDIA Corporation under the NVIDIA Open Model License.";

pub const Action = enum {
    cancel,
    resume_download,
    remove,
    remove_model,
    download,
    download_again,
    choose_folder,

    pub fn label(x: Action) []const u8 {
        return switch (x) {
            .cancel => "Cancel",
            .resume_download => "Resume",
            .remove => "Remove",
            .remove_model => "Remove model",
            .download => "Download",
            .download_again => "Download again",
            .choose_folder => "Choose folder…",
        };
    }

    /// Where it leads, before it is pressed.
    pub fn tip(x: Action) []const u8 {
        return switch (x) {
            .cancel => "Stop the download. What has come is kept for Resume.",
            .resume_download => "Download the rest of the speech model",
            .remove => "Delete the partial download",
            .remove_model => "Delete the speech model from this Mac and turn this off",
            .download, .download_again => "Download the speech model",
            .choose_folder => "Use a copy you already have: a folder with parakeet-unified-en-0.6b-Q8_0.gguf, or a converted copy of it",
        };
    }
};

pub const Input = struct {
    enabled: bool,
    installed: bool,
    phase: dl.Phase,
    part_bytes: u64,
    total_bytes: u64,
    /// A refused start's words ("" for none).
    refusal: []const u8 = "",
    /// A failed conversion's error name.
    detail: []const u8 = "",
};

pub const Card = struct {
    switch_on: bool = false,
    pill: ?[]const u8 = null,
    note: []const u8 = "",
    failure: ?[]const u8 = null,
    actions: [4]Action = undefined,
    action_count: usize = 0,

    pub fn has(c: *const Card, action: Action) bool {
        return std.mem.indexOfScalar(Action, c.actions[0..c.action_count], action) != null;
    }

    fn offer(c: *Card, action: Action) void {
        if (c.action_count == c.actions.len or c.has(action)) return;
        c.actions[c.action_count] = action;
        c.action_count += 1;
    }
};

/// What the card says and offers for this state. "Ready" only ever for a
/// verified model; the switch reads "Downloading" until it is.
pub fn describe(buf: []u8, in: Input) Card {
    var card = forState(buf, in);
    // A refused start says why, whatever else the card shows.
    if (in.refusal.len > 0) card.failure = in.refusal;
    return card;
}

fn forState(buf: []u8, in: Input) Card {
    var card: Card = .{ .switch_on = in.enabled };
    const busy = switch (in.phase) {
        .downloading, .checking, .installing => true,
        else => false,
    };
    if (in.installed and !busy) {
        if (in.enabled) {
            card.pill = "Ready";
            card.note = "Loads when you first dictate and unloads after 5 minutes idle.";
        } else card.note = "The speech model is on this Mac. Turn this on to use it.";
        card.offer(.remove_model);
        return card;
    }
    switch (in.phase) {
        .downloading => {
            card.pill = "Downloading";
            card.note = dl.downloadingText(buf, in.part_bytes, in.total_bytes);
            card.offer(.cancel);
        },
        .checking => {
            card.pill = "Downloading";
            card.note = "Checking the speech model…";
        },
        .installing => {
            card.pill = "Downloading";
            card.note = "Preparing the speech model…";
        },
        .paused => {
            if (in.enabled) card.pill = "Paused";
            card.note = dl.pausedText(buf, in.part_bytes, in.total_bytes);
            card.offer(.resume_download);
            card.offer(.remove);
        },
        .failed_check => {
            card.failure = dl.failed_check_text;
            card.offer(.download_again);
            card.offer(.choose_folder);
        },
        .not_found => {
            card.failure = dl.not_found_text;
            card.offer(.choose_folder);
            if (in.part_bytes > 0) card.offer(.remove);
        },
        .failed_install => {
            card.failure = std.fmt.bufPrint(buf, "The speech model couldn't be prepared ({s}).", .{if (in.detail.len > 0) in.detail else "unknown error"}) catch "The speech model couldn't be prepared.";
            card.offer(.remove);
        },
        .wrong_copy => {
            card.failure = dl.wrong_copy_text;
            card.offer(.choose_folder);
        },
        .idle, .installed => {
            if (in.enabled) {
                // On, and no model: what a mic press sends here to fix.
                card.note = "The speech model isn't on this Mac yet.";
                card.offer(.download);
            } else {
                card.note = std.fmt.bufPrint(buf, "Turning this on downloads a {d} MB speech model.", .{models.mb(in.total_bytes)}) catch "Turning this on downloads the speech model.";
            }
            card.offer(.choose_folder);
        },
    }
    return card;
}

fn inputFor(a: *const App) Input {
    const l = &a.dictation.local;
    return .{
        .enabled = a.settings.get(.local_dictation),
        .installed = l.installed,
        .phase = l.phase,
        .part_bytes = l.part_bytes,
        .total_bytes = l.model.bytes,
        .refusal = dictate.cardFailure(a) orelse "",
        .detail = dictate.failureDetail(a),
    };
}

/// The card, directly under the local-model card, in its geometry.
pub fn dictationCard(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (comptime !local.supported) return;
    // This Mac's: another device's Settings has no say in it.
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
        const tw = @max(w - 12 - 32 - pill_w, 120);
        {
            const col = ui.div(c).column().w(tw);
            defer col.end();
            const top = ui.div(c).row().gap(8).itemsCenter();
            defer top.end();
            page.title(c, k, title, @max(tw - pill_w, 80));
            if (d.pill) |p| pill(c, k, p);
        }
        ui.spacer(c);
        ui.key(c, "local-dictation-toggle");
        if (page.toggle(c, k, d.switch_on, true)) dictate.setLocalEnabled(a, !d.switch_on);
    }
    page.subtitleIn(c, k, body, w);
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
            if (cards.cardAction(c, k, x.label(), x.tip())) act(a, x);
        }
    }
    set.space(c, 10);
    const foot = ui.div(c).column().w(w);
    defer foot.end();
    ui.text(c, licence, set.st(c, 11, .{ .wrap = true, .color = k.muted }));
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
