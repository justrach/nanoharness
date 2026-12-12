//! The surface pane right of the chat (crates/ui/src/shell.rs): a band of
//! tabs in the title bar's row (a checkout's diff, an open file), "+" to
//! add one, the picker while none is open, and the open tab's view. A file
//! shows its path as a breadcrumb, then Markdown as it reads or code with
//! line numbers and colours.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const file_icons = @import("file_icons.zig");
const kit = @import("view_kit.zig");
const tip = @import("view_tooltip.zig");
const panels = @import("app_panels.zig");
const file_editor = @import("app_file_editor.zig");
const highlight = @import("highlight.zig");
const preview = @import("file_preview.zig");
const App = @import("app.zig").App;

pub const width: f32 = 520;
const band_h: f32 = 38;
const file_status_h: f32 = 26;

pub fn host(c: *ui.Context, a: *App, k: theme.Colors) void {
    const bg = @import("view_panel_chrome.zig").zenPageBg(k);
    const col = ui.div(c).column().wFull().hFull().bg(bg).clip();
    defer col.end();
    const t = a.panels.activeTab() orelse return picker(c, a, k);
    if (t.kind == .github) {
        // The tab above already names it "GitHub ↳ <chat>"; no band repeats it.
        defer @import("github_images.zig").preview(c, a, k, c.rects.get(c.node(col.index).id));
        @import("view_git.zig").github(c, a, k);
        return;
    }
    switch (t.kind) {
        .diffs => @import("view_diffs.zig").diffs(c, a, k),
        .git => @import("view_git.zig").history(c, a, k),
        .github => @import("view_git.zig").github(c, a, k),
        .file => file(c, a, k, t.path),
        .browser => if (t.browser) |b| @import("view_browser.zig").draw(c, a, k, b),
        .design_canvas => @import("view_design_canvas.zig").draw(c, a, k),
        .tool_access => @import("view_tool_access.zig").draw(c, a, k),
        .subagent => if (t.agent) |s| subagentSurface(c, a, k, s),
    }
}

fn subagentSurface(c: *ui.Context, a: *App, k: theme.Colors, s: *@import("app_subagents.zig").Agent) void {
    const aw = @import("agent_work.zig");
    const vaw = @import("view_agent_work.zig");

    // Resolve live state and model from the parent transcript + WatchToolProgress.
    var model: []const u8 = "";
    // Without its chip in a loaded parent, a settled child's outcome is unknown.
    var sub_state: aw.AgentState = if (!s.frozen and !s.transcript.complete) .running else .ended;
    const session = @import("workspace.zig").sessionOf(a.sessions.items, s.parent);
    const parent_working = if (session) |row| row.status == .working else false;
    const selected_parent = if (a.selected) |id| std.mem.eql(u8, id, s.parent) else false;
    const parent_transcript = if (selected_parent) &a.transcript else if (a.peer(s.parent)) |peer| &peer.transcript else &s.transcript;
    for (parent_transcript.entries.items) |*e| {
        for (e.parts.items) |*p| {
            if (!std.mem.eql(u8, p.subagent_ref, s.doc)) continue;
            if (s.read_only) {
                if (!p.agent_communication) continue;
                // The handoff's own ToolResult says only that the message
                // was delivered. Never use it as the child's outcome.
                sub_state = switch (p.subagent_status orelse .unknown) {
                    .running => if (s.transcript.complete) .ended else .running,
                    .done => .completed,
                    .failed => .failed,
                    .cancelled => .cancelled,
                    .disconnected, .unknown => .ended,
                };
                continue;
            }
            if (!p.agent) continue;
            const live = @import("app_progress.zig").forChat(a, s.parent).find(p.id);
            sub_state = aw.resolveAgentState(
                if (live) |l| l.state else null,
                p.subagent_status,
                p.resolved,
                p.is_error,
                e.status == .streaming or parent_working,
            );
            const m = aw.invocationModel(c.alloc(), p.invocation);
            if (m.len > 0) model = m;
        }
    }

    // 1. Subagent header bar.
    {
        ui.key(c, "subagent-header");
        const bar = ui.div(c).row().wFull().h(36).px(12).gap(8).itemsCenter().clip();
        defer bar.end();
        const harness = if (a.findChat(s.parent)) |chat| chat.harness orelse "graff" else "graff";
        const mark = icons.harnessMark(harness);
        icons.icon(c, mark.name, 13, mark.brand orelse k.muted, 0);
        const title_cap = @max(80, a.view.chrome.host_width - (if (model.len > 0) @as(f32, 240) else @as(f32, 160)));
        kit.fadeText(c, s.title, kit.style(c, 12.5, 18, .{ .weight = .semibold, .color = k.text }), title_cap);
        if (model.len > 0) {
            kit.fadeText(c, model, kit.style(c, 11, 16, .{ .color = k.faint }), 96);
        }
        ui.spacer(c);

        {
            const pill_bg = switch (sub_state) {
                .running => k.accent.alpha(0.14),
                .failed => k.danger.alpha(0.14),
                .completed, .cancelled, .ended => k.ink(0.06),
            };
            const pill_fg = switch (sub_state) {
                .running => k.accent,
                .failed => k.danger,
                .completed, .cancelled, .ended => k.muted,
            };
            const pill_label = switch (sub_state) {
                .running => "Running",
                .completed => "Done",
                .failed => "Failed",
                .cancelled => "Stopped",
                .ended => "Ended",
            };
            const pill = ui.div(c).row().h(22).px(8).gap(5).itemsCenter().rounded(11).bg(pill_bg);
            if (sub_state == .running) vaw.paintSpinner(c, 10, 1.35, k.accent, k.accent.alpha(0.22));
            ui.text(c, pill_label, kit.style(c, 11, 15, .{ .weight = .medium, .color = pill_fg }));
            pill.end();
        }

        if (kit.iconButton(c, k, .close, .{ .size = 22, .icon = 11, .tip = .{ .text = "Close subagent" } })) {
            panels.closeTab(a, a.panels.active);
            return;
        }
    }
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);

    // The feed's error, in the transcript's error style, while it retries.
    if (s.error_text) |message| {
        ui.key(c, "subagent-feed-error");
        const pad = ui.div(c).column().wFull().px(14).pt(12);
        defer pad.end();
        @import("view_transcript.zig").noticeChip(c, &a.view.copy_feedback, k, "Couldn't load this subagent's transcript", message).end();
    }

    // 2. Scrollable subagent transcript.
    _ = @import("view_transcript.zig").entries(
        c,
        a,
        k,
        &s.transcript,
        @max(0, a.view.chrome.host_width - 2),
        !s.transcript.complete and !s.loaded,
        14,
    );

    if (s.read_only) return;
    // 3. Mid-task Steer subagent field (routes through parent session, never
    // FocusChat/Run on s.doc): the compact composer's plane, docked as the
    // composer is, with the subagent's own mark where Attach would be.
    {
        ui.key(c, "subagent-steer-bar");
        const bar = ui.div(c).column().wFull().px(12).pt(8).pb(12);
        defer bar.end();
        const composer = @import("view_composer.zig");
        const placeholder = if (sub_state == .running)
            c.print("Steer {s}…", .{s.title})
        else
            c.print("Follow up on {s}…", .{s.title});
        const trimmed = std.mem.trim(u8, a.view.subagent_steer.text(), " \t\r\n");
        const connected = a.engine.state == .connected;
        const mark = subagentMark(model, if (a.findChat(s.parent)) |chat| chat.harness orelse "graff" else null);
        const res = composer.compactField(c, k, &a.view.subagent_steer, .{
            .key = "subagent-steer-field",
            .placeholder = placeholder,
            .mark = .{
                .name = mark.name,
                .color = mark.brand orelse k.muted,
                .label = if (mark.known) c.print("{s} runs on {s}", .{ s.title, mark.label }) else mark.label,
            },
            // As the composer's Send: faint while a click can't send; with
            // the engine down a click still says why (`submitSubagentSteer`).
            .send = composer.sendButton(.{ .empty = trimmed.len == 0, .running = false, .connected = connected }),
            .send_tip = if (connected) "Send" else @import("engine_start.zig").waiting(a),
        });
        if (res.submitted) submitSubagentSteer(a, s, trimmed);
    }
}

/// The mark a subagent's steer field leads with: its model's maker, as
/// the model chip names a model (`makerIcon`), else the agent its parent
/// chat runs (`harnessMark`, graff's for a graff chat), else the generic
/// agent glyph when neither is known. `brand` null: tinted muted.
pub const SubagentMark = struct {
    name: icons.Name,
    brand: ?ui.Color = null,
    /// What it runs on (the model, else the agent), or "Subagent".
    label: []const u8,
    known: bool = true,
};

pub fn subagentMark(model: []const u8, harness: ?[]const u8) SubagentMark {
    if (model.len > 0) {
        if (@import("model_picker.zig").makerIcon(.{ .id = model, .label = model })) |name| return .{ .name = name, .label = model };
    }
    if (harness) |h| {
        const m = icons.harnessMark(h);
        return .{ .name = m.name, .brand = m.brand, .label = h };
    }
    return .{ .name = .bot, .label = "Subagent", .known = false };
}

test "a steer field leads with the subagent's own mark: its model's maker, else its agent's, else the generic agent glyph" {
    const t = std.testing;
    try t.expectEqual(icons.Name.@"claude-mark", subagentMark("claude-opus-4-6", "graff").name);
    try t.expectEqualStrings("claude-opus-4-6", subagentMark("claude-opus-4-6", "graff").label);
    try t.expectEqual(icons.Name.@"openai-mark", subagentMark("gpt-6.1-sol", "graff").name);
    // A model no maker is known for names the agent instead.
    try t.expectEqual(icons.Name.@"graff-mark", subagentMark("synthetic-model", "graff").name);
    try t.expectEqual(icons.Name.@"graff-mark", subagentMark("", "graff").name);
    try t.expectEqualStrings("graff", subagentMark("", "graff").label);
    const claude_code = subagentMark("", "claude-code");
    try t.expectEqual(icons.Name.@"claude-mark", claude_code.name);
    try t.expect(claude_code.brand != null);
    const unknown = subagentMark("", null);
    try t.expectEqual(icons.Name.bot, unknown.name);
    try t.expect(!unknown.known);
    try t.expectEqualStrings("Subagent", unknown.label);
}

pub fn submitSubagentSteer(a: *App, s: *const @import("app_subagents.zig").Agent, text: []const u8) void {
    if (s.read_only or !s.belongsTo(a.selected)) return;
    // As the composer's send: never silent with the engine down, and the
    // draft stays for when it reconnects.
    if (a.engine.state != .connected) {
        a.setNotice("The engine isn't connected yet, so nothing was sent. Your message is kept; send it once CodeGraff reconnects.");
        a.redraw();
        return;
    }
    const selected_parent = if (a.selected) |id| std.mem.eql(u8, id, s.parent) else false;
    const q = @import("app_queue.zig");
    const prompt = std.fmt.allocPrint(a.gpa, "For subagent \"{s}\": {s}", .{ s.title, text }) catch return;
    defer a.gpa.free(prompt);
    if (selected_parent and q.steerBlocker(a, true, false) == null) {
        q.steer(a, prompt, &.{});
    } else {
        // Queue against the owning parent, even when this surface came from a split peer.
        a.request(@import("requests.zig").queueMessage(s.parent, prompt, &.{}), .of(App, a, App.onNotice));
    }
    a.view.subagent_steer.clear();
    a.redraw();
}

fn band(c: *ui.Context, a: *App, k: theme.Colors) void {
    const b = ui.div(c).row().wFull().h(band_h).px(8).gap(4).itemsCenter().clip();
    defer b.end();
    var close: ?usize = null;
    var show: ?usize = null;
    for (a.panels.tabs.items, 0..) |t, i| {
        if (t.agent) |s| if (!s.belongsTo(a.selected)) continue;
        if (t.browser) |browser| if (!browser.belongsTo(a.selected)) continue;
        ui.key(c, c.print("host-tab-{d}", .{i}));
        const on = i == a.panels.active;
        var chip = ui.div(c).row().size(112, 24).px(6).gap(5).itemsCenter().rounded(6).clip();
        chip = if (on) chip.bg(k.wash(0.10)) else chip.hover(k.wash(0.06));
        // `SurfaceTabTooltip`: a file tab's path.
        if (t.kind == .file) chip = tip.on(chip, k, .{ .text = t.path, .look = .tab });
        if (t.browser) |browser| chip = tip.on(chip, k, .{ .text = c.print("{s}", .{browser.address.text()}), .look = .tab });
        defer chip.end();
        const hot = chip.hovered();
        if (chip.clicked() and !on) show = i;
        if (t.agent) |s| {
            const harness = if (a.findChat(s.parent)) |chat| chat.harness orelse "graff" else "graff";
            const mark = icons.harnessMark(harness);
            icons.icon(c, mark.name, 12, mark.brand orelse k.muted, 0);
        } else if (t.browser != null) icons.icon(c, .globe, 12, k.muted, 0) else if (t.kind == .diffs) icons.icon(c, .list, 12, k.muted, 0) else file_icons.icon(c, t.path, false, k.dark, 12);
        const title = if (t.agent) |s| s.title else if (t.browser) |browser| browser.title.text() else if (t.kind == .diffs) a.panels.scope.label() else std.fs.path.basename(t.path);
        kit.fadeText(c, title, .{ .size = 11.5, .color = if (on) k.text else k.muted }, if (hot) 62 else 82);
        if (hot) {
            ui.spacer(c);
            const x = tip.on(ui.div(c).row().size(16, 16).center().rounded(4).hover(k.wash(0.12)), k, .{ .text = "Close tab" });
            defer x.end();
            if (x.clicked()) close = i;
            icons.icon(c, .close, 10, k.muted, 0);
        }
    }
    if (kit.iconButton(c, k, .plus, .{ .size = 24, .icon = 14, .tip = .{ .text = "New surface" } })) {
        a.panels.active = a.panels.tabs.items.len;
        a.redraw();
    }
    if (close) |i| panels.closeTab(a, i) else if (show) |i| panels.showTab(a, i);
}

/// With no tab open: what can be opened here.
fn picker(c: *ui.Context, a: *App, k: theme.Colors) void {
    const previews = @import("app_previews.zig");
    const area = ui.div(c).column().wFull().grow().center().gap(8);
    defer area.end();
    const row_w = @min(@as(f32, 280), @max(0, a.view.chrome.host_width - 24));
    const label_w = @max(0, row_w - 28 - 15 - 10);
    if (a.previews.services.len > 0) {
        {
            const hdr = ui.div(c).row().w(row_w).px(4).itemsCenter();
            defer hdr.end();
            ui.text(c, "Live previews", .{ .size = 11, .weight = .semibold, .color = k.muted });
        }
        var open_preview: ?usize = null;
        for (a.previews.services, 0..) |svc, ix| {
            ui.key(c, c.print("host-live-preview-{d}", .{ix}));
            const row = tip.on(
                ui.div(c).row().w(row_w).h(44).px(14).gap(10).itemsCenter().rounded(10).border(k.accent.alpha(0.35)).borderW(1).bg(k.accent.alpha(0.06)).hover(k.accent.alpha(0.12)).clip(),
                k,
                .{ .text = svc.url },
            );
            defer row.end();
            if (row.clicked()) open_preview = ix;
            icons.icon(c, .globe, 15, k.accent, 0);
            var lbl_buf: [160]u8 = undefined;
            const lbl = previews.formatLabel(&lbl_buf, svc);
            kit.ellipsisText(c, c.print("{s}", .{lbl}), .{ .size = 13, .weight = .medium, .color = k.text }, label_w);
        }
        if (open_preview) |ix| {
            previews.openService(a, ix);
            return;
        }
    }
    for ([_]struct { title: []const u8, glyph: icons.Name, kind: panels.TabKind }{
        .{ .title = "Browser", .glyph = .globe, .kind = .browser },
        .{ .title = "Design Canvas", .glyph = .@"palette-search", .kind = .design_canvas },
        .{ .title = "Diffs", .glyph = .list, .kind = .diffs },
        .{ .title = "Git history", .glyph = .@"git-branch", .kind = .git },
        .{ .title = "GitHub", .glyph = .@"pull-request", .kind = .github },
    }) |item| {
        const row = ui.div(c).row().w(row_w).h(44).px(14).gap(10).itemsCenter().rounded(10).border(k.border).borderW(1).bg(k.ink(0.02)).hover(k.ink(0.05)).clip();
        defer row.end();
        if (row.clicked()) {
            switch (item.kind) {
                .browser => @import("app_browser.zig").openBlank(a),
                .design_canvas => panels.openDesignCanvas(a),
                .diffs => panels.addDiffsTab(a),
                .git, .github => @import("app_git.zig").open(a, item.kind),
                else => unreachable,
            }
        }
        icons.icon(c, item.glyph, 15, k.muted, 0);
        kit.ellipsisText(c, item.title, .{ .size = 13, .weight = .medium, .color = k.text }, label_w);
    }
}

const crumb_gap: f32 = 5;
const crumb_style: ui.TextStyle = .{ .size = 11 };
const button_style: ui.TextStyle = .{ .size = 11.5 };

/// A header button's width as `fileButton` lays it out.
fn buttonWidth(c: *ui.Context, label: []const u8) f32 {
    return c.text.width(label, button_style) + 14;
}

fn file(c: *ui.Context, a: *App, k: theme.Colors, path: []const u8) void {
    const editor = if (a.panels.activeTab()) |tab| tab.editor else null;
    // Markdown, SVG and HTML have a rendered view beside their source.
    const previewable = @import("view_file_render.zig").isPreviewable(path);
    // Only text is saved; a picture or a file that isn't shown has nothing to.
    const text_surface = if (editor) |e| e.surface == .text else true;
    const dirty = if (editor) |e| e.dirty() else false;
    {
        // What's right of the path, measured first, so the path gets the rest.
        var right: f32 = 0;
        if (editor) |e| {
            if (dirty) right += crumb_gap + c.text.width("Modified", crumb_style);
            if (e.editable and previewable) right += crumb_gap + buttonWidth(c, if (e.preview) "Source" else "Preview");
            if (text_surface) right += crumb_gap + buttonWidth(c, if (e.pending != null) "Saving…" else "Save file");
            right += crumb_gap + buttonWidth(c, "Reload file");
        }
        const bar = ui.div(c).row().wFull().h(36).px(12).gap(crumb_gap).itemsCenter().border(k.border).borderW(0).clip();
        defer bar.end();
        const room = @max(0, a.view.chrome.host_width - 24 - right - 12 - crumb_gap);
        breadcrumb(c, k, path, room);
        if (editor) |e| {
            if (dirty) ui.text(c, "Modified", .{ .size = 11, .color = k.muted });
            if (e.editable) {
                if (previewable) {
                    if (fileButton(c, k, if (e.preview) "Source" else "Preview", true)) {
                        e.preview = !e.preview;
                        e.focus = !e.preview;
                    }
                }
            }
            if (text_surface) {
                if (fileButton(c, k, if (e.pending != null) "Saving…" else "Save file", e.editable and !e.composing and dirty and e.pending == null and !e.conflict)) _ = e.save();
            }
            if (fileButton(c, k, "Reload file", e.pending == null and !e.loading and e.picture.status != .loading)) file_editor.requestReload(a, e);
        }
    }
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    if (editor) |e| {
        if (e.loading) return centered(c, k, "Loading…");
        if (e.surface != .text) return previewSurface(c, a, k, e);
        if (e.error_text) |message| ui.text(c, message, .{ .size = 12, .color = if (e.editable) k.danger else k.muted, .wrap = true });
        e.focused = false;
        if (e.editable and !e.preview) {
            const show_status = a.settings.uiMode() == .editor;
            const tools = @import("editor_tools.zig");
            if (show_status) tools.bar(c, e, k);
            var source: SourceRows = .{ .editor = e, .palette = k.syntax, .accent = k.accent };
            const gutter: f32 = if (show_status) source.width(c) else 0;
            // Inserting the search row must not change the field identity
            // while focus belongs to the query rather than the source.
            ui.key(c, "workspace-file-body");
            const body = ui.div(c).column().wFull().grow().h(0).p(12).pl(12 + gutter).scrollY();
            ui.key(c, c.print("workspace-file-editor-{d}", .{e.id}));
            e.field = c.peekId(null);
            if (e.focus) {
                e.focus = false;
                // An explicit file-open requests focus, but a delayed read
                // must not steal it back after the user chose another pane.
                if (@import("view_tab_strip.zig").active(a) == .host) {
                    a.view.focus_composer = false;
                    c.focus = e.field;
                }
            }
            if (c.focus == e.field and c.shortcut(.{ .key = 'a', .cmd = true })) {
                e.buffer.want_selection = .{ 0, std.math.maxInt(usize) };
                c.selection.clear();
                c.changed = true;
            }
            if (show_status and e.vim and c.focus == e.field and !e.composing and a.panels.file_close.intent == null) tools.commands(c, e);
            if (c.focus == e.field and e.canDefine() and !e.composing and a.panels.file_close.intent == null and
                (c.shortcut(.{ .key = ui.Shortcut.f(12) }) or c.input.key == .f12))
            {
                c.input.key = null;
                e.define(e.caret_position.byte);
            }
            const bar_height: f32 = if (show_status and e.search.mode != .closed) 36 else 0;
            const body_height = a.view.chrome.height - 100 - bar_height - (if (show_status) file_status_h else 0);
            const lines: u16 = @intFromFloat(std.math.clamp(body_height / 19, 4, 200));
            const result = ui.textField(c, &e.buffer, .{
                .placeholder = "Edit file…",
                .width = .fill,
                .bare = true,
                .mono = true,
                .size = 12.5,
                .line_height = 19,
                .multiline = true,
                .word_wrap = a.settings.get(.files_word_wrap),
                .reversible_preedit = true,
                .keys = if (show_status and e.vim) .vim else .system,
                .range_wash_context = &source,
                .range_wash_provider = if (show_status and e.search.match != null and e.search.mode != .closed) SourceRows.matchWash else null,
                .decoration = if (show_status) .{ .context = &source, .row = SourceRows.decorate } else null,
                .max_lines = lines,
            });
            e.focused = result.focused;
            const checking = if (a.definition_job) |job| job.editor == e and job.kind == .diagnostics else false;
            if (!checking and (e.definition_note != null or e.hover_at != null) and
                (!show_status or !e.focused or e.caret_position.byte != result.caret)) e.cancelDefinition();
            const inserted_break = result.submitted and !result.composing and e.buffer.insert(result.caret, "\n") == 1;
            if (inserted_break) e.buffer.want_caret = result.caret + 1;
            if (result.changed or inserted_break) {
                // A native event can confirm one edit and start a new mark.
                // Arm for the confirmed edit; tick still pauses while marked.
                e.composing = false;
                e.changed();
            } else if (result.preedit_changed or e.composing != result.composing) {
                // Focus loss can restore the preedit's original bytes without
                // reporting a committed edit (or arming autosave).
                e.invalidateCaretPosition();
            }
            e.composing = result.composing;
            if (!e.composing and e.pending == null and a.panels.file_close.intent == null) {
                if (e.autosave_at) |deadline| c.frameIn(@floatCast(@max(0, deadline - c.time)));
            }
            if (show_status) source.draw(c, k, gutter, @min(result.lines, lines), e.caretPosition(result.caret).line);
            body.end();
            if (show_status) {
                e.liveTick(c);
                tools.feedback(c, e, k);
                fileStatus(c, k, e, result.caret + @as(usize, @intFromBool(inserted_break)));
            }
            return;
        }
        return previewFile(c, a, k, path, e.buffer.text(), e.target.chatId, if (e.checkout.len > 0) e.checkout else null);
    }
    const f = a.panels.file;
    if (f.loading) return centered(c, k, "Loading…");
    const text = f.text orelse return centered(c, k, f.reason orelse "This file can't be shown.");
    previewFile(c, a, k, path, text, a.selected, null);
}

/// The field owns wrapping and input. Its visible row offsets also place
/// these labels, outside the horizontal scroller and the selectable text.
const SourceRows = struct {
    editor: *file_editor.Editor,
    palette: highlight.Palette,
    accent: ui.Color,
    labels: std.ArrayList(struct { number: usize, y: f32 }) = .empty,
    begun: bool = false,

    const style: ui.TextStyle = .{ .size = 11, .line_height = 19, .mono = true };

    fn matchWash(ctx: ?*anyopaque, arena: std.mem.Allocator, text: []const u8, changed: bool, _: bool) []const ui.TextFieldRangeWash {
        const self: *SourceRows = @ptrCast(@alignCast(ctx.?));
        const search = &self.editor.search;
        const at = search.match orelse return &.{};
        const query = search.query.text();
        if (changed or search.mode == .line or at >= text.len or !std.mem.startsWith(u8, text[at..], query)) return &.{};
        const wash = arena.alloc(ui.TextFieldRangeWash, 1) catch return &.{};
        wash[0] = .{ .start = at, .end = at + query.len, .color = self.accent.alpha(0.28) };
        return wash;
    }

    fn width(self: *SourceRows, c: *ui.Context) f32 {
        const count = 1 + std.mem.count(u8, self.editor.buffer.text(), "\n");
        return 12 + @ceil(c.text.width(c.print("{d}", .{@max(100, count)}), style));
    }

    fn decorate(ctx: *anyopaque, arena: std.mem.Allocator, text: []const u8, start: usize, end: usize, number: ?usize, y: f32) []const ui.Span {
        const self: *SourceRows = @ptrCast(@alignCast(ctx));
        const e = self.editor;
        if (!self.begun) {
            e.syntax.begin(e.app.gpa, text, langOf(e.path));
            self.begun = true;
        }
        if (number) |n| self.labels.append(arena, .{ .number = n, .y = y }) catch {};
        return e.syntax.spans(arena, text, start, end, self.palette);
    }

    fn draw(self: *SourceRows, c: *ui.Context, k: theme.Colors, gutter: f32, rows: usize, current: usize) void {
        const column = ui.div(c).absolute().offset(-gutter, 2).size(gutter, 19 * @as(f32, @floatFromInt(rows))).clip();
        defer column.end();
        for (self.labels.items) |label| {
            const text = c.print("{d}", .{label.number});
            const x = gutter - 12 - c.text.width(text, style);
            _ = c.leaf(.{ .absolute = true, .offset = .{ .x = x, .y = label.y } }, .{ .text = .{
                .str = text,
                .style = style,
                .color = if (label.number == current) k.accent else k.muted,
            } }, null);
        }
    }
};

fn fileStatus(c: *ui.Context, k: theme.Colors, e: *file_editor.Editor, caret: usize) void {
    const position = e.caretPosition(caret);
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    const row = ui.div(c).row().wFull().h(file_status_h - 1).px(12).gap(6).itemsCenter().clip();
    defer row.end();
    const style: ui.TextStyle = .{ .size = 11, .color = k.muted, .tabular = true };
    ui.text(c, c.print("Ln {d}, Col {d}", .{ position.line, position.column }), style);
    @import("editor_tools.zig").status(c, e, k);
    ui.spacer(c);
    if (e.canDefine()) ui.text(c, e.definition_note orelse "F12 Definition", style);
    // Show the on-disk format used on save; the editor buffer is LF UTF-8.
    ui.text(c, if (std.mem.eql(u8, e.ending, "crlf")) "CRLF" else "LF", style);
    ui.text(c, if (std.mem.eql(u8, e.encoding, "utf8Bom")) "UTF-8 BOM" else "UTF-8", style);
}

/// The path as "root › … › folder › file", shortened in the middle by whole
/// segments to fit `room` (`file_preview.crumbPlan`). The whole path shows
/// as a tooltip only when some of it isn't drawn.
fn breadcrumb(c: *ui.Context, k: theme.Colors, path: []const u8, room: f32) void {
    var segs: [256][]const u8 = undefined;
    var widths: [256]f32 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, path, '/');
    while (it.next()) |seg| {
        if (n == segs.len) break;
        segs[n] = seg;
        widths[n] = c.text.width(seg, crumb_style);
        n += 1;
    }
    const sep = crumb_gap + c.text.width("›", crumb_style) + crumb_gap;
    ui.key(c, "file-pane-breadcrumb");
    var crumbs = ui.div(c).row().grow().w(0).gap(crumb_gap).itemsCenter().clip();
    // The row as last laid out, less the icon; the pane's width before then.
    // A point of slack keeps rounding from clipping the file's last letter.
    const laid = if (c.rects.get(c.node(crumbs.index).id)) |r| r.w - 12 - crumb_gap else room;
    const plan = preview.crumbPlan(widths[0..n], sep, c.text.width("…", crumb_style), @max(0, @min(room, laid) - 1));
    // The breadcrumbs' `FileEditorTooltip`, only when it says more than
    // the row: hung below the header, it would cover the file's first line
    // for nothing.
    if (plan.elided or plan.cut) crumbs = tip.on(crumbs, k, .{ .text = path, .look = .file });
    defer crumbs.end();
    file_icons.icon(c, path, false, k.dark, 12);
    var first = true;
    var gap_drawn = false;
    for (segs[0..n], 0..) |seg, i| {
        if (!plan.shows(i, n)) {
            if (!gap_drawn) {
                gap_drawn = true;
                if (!first) ui.text(c, "›", .{ .size = 11, .color = k.faint });
                first = false;
                ui.text(c, "…", .{ .size = 11, .color = k.faint });
            }
            continue;
        }
        if (!first) ui.text(c, "›", .{ .size = 11, .color = k.faint });
        first = false;
        const last = i + 1 == n;
        const st: ui.TextStyle = .{ .size = 11, .color = if (last) k.muted else k.faint };
        if (plan.cut and last) {
            kit.ellipsisText(c, seg, st, plan.file_max);
        } else if (plan.cut and i + 2 == n) {
            kit.ellipsisText(c, seg, st, plan.parent_max);
        } else ui.text(c, seg, st);
    }
}

/// A file that isn't text: its picture, or why there's none.
fn previewSurface(c: *ui.Context, a: *App, k: theme.Colors, e: *file_editor.Editor) void {
    var size_buf: [32]u8 = undefined;
    const size = preview.sizeLabel(&size_buf, e.size);
    switch (e.surface) {
        .text => {},
        .image => switch (e.picture.status) {
            .idle, .loading => notice(c, a, k, .@"file-image", "Loading image…", null),
            .failed => notice(c, a, k, .@"file-image", "Couldn't load this image", e.error_text),
            .ready => picture(c, a, k, e),
        },
        .empty => notice(c, a, k, .@"file-image", "This image file is empty", size),
        .binary => notice(c, a, k, .document, "Can't preview this file", size),
        .too_large => {
            var limit_buf: [32]u8 = undefined;
            const limit = preview.sizeLabel(&limit_buf, preview.max_image_bytes);
            notice(c, a, k, if (preview.imageFormatOfPath(e.path) != null) .@"file-image" else .document, "Too large to preview", c.print("{s} · previews are limited to {s}", .{ size, limit }));
        },
        .unavailable => if (e.error_text) |why|
            notice(c, a, k, .document, preview.readFailureTitle(why), why)
        else
            notice(c, a, k, .document, "Can't preview this file", e.unavailable),
    }
}

/// The pane's empty state: a quiet glyph, what's the case, and a detail.
fn notice(c: *ui.Context, a: *const App, k: theme.Colors, glyph: icons.Name, title: []const u8, detail: ?[]const u8) void {
    const box = ui.div(c).column().wFull().grow().center().gap(6).p(24);
    defer box.end();
    icons.icon(c, glyph, 22, k.faint, 0);
    ui.text(c, title, .{ .size = 12, .weight = .medium, .color = k.muted });
    const d = detail orelse return;
    if (d.len == 0) return;
    var st: ui.TextStyle = .{ .size = 11.5, .color = k.muted, .tabular = true };
    // A short detail sits centred under the title; a long one wraps.
    st.wrap = c.text.width(d, st) > a.view.chrome.host_width - 48;
    ui.text(c, d, st);
}

/// The picture, scaled down to fit the pane and centred, with its pixel
/// size and file size under it. No gutter, no caret: nothing to edit.
fn picture(c: *ui.Context, a: *App, k: theme.Colors, e: *file_editor.Editor) void {
    const bytes = e.picture.bytes;
    const format = preview.sniff(bytes) orelse return notice(c, a, k, .@"file-image", "Couldn't load this image", "Its contents aren't an image this pane can draw.");
    if (!ui.imageTypeDecodes(format.mime())) return notice(c, a, k, .@"file-image", "Can't preview this image here", c.print("This system can't draw {s} images.", .{format.mime()}));
    const key = c.print("file-pane:{d}:{d}", .{ e.id, e.picture.generation });
    const natural = ui.imageSize(c, key, bytes) orelse return notice(c, a, k, .@"file-image", "Couldn't decode this image", "It may be damaged, or larger than 64 megapixels.");
    const caption_h: f32 = 18;
    const pad: f32 = 16;
    ui.key(c, c.print("file-pane-picture-{d}", .{e.id}));
    const area = ui.div(c).column().wFull().grow().h(0).p(pad).gap(8).center().clip();
    defer area.end();
    // The room this frame has, from the last layout; the pane's own width and
    // what's under the header the first time, then once more when laid out.
    const last = c.rects.get(c.node(area.index).id);
    if (last == null) c.frameIn(0);
    const room: ui.Rect = .{
        .x = 0,
        .y = 0,
        .w = (if (last) |r| r.w else a.view.chrome.host_width) - 2 * pad,
        .h = (if (last) |r| r.h else a.view.chrome.height - 37) - 2 * pad - caption_h - 8,
    };
    const fit = preview.fitRect(natural, room);
    if (fit.w >= 1 and fit.h >= 1) _ = ui.image(c, .{
        .key = key,
        .source = .{ .encoded = bytes },
        .box = .{ .w = fit.w, .h = fit.h },
        .radius = 0,
    });
    var buf: [96]u8 = undefined;
    const text = preview.caption(&buf, @intFromFloat(natural.w), @intFromFloat(natural.h), bytes.len);
    ui.text(c, c.print("{s}", .{text}), .{ .size = 11, .color = k.muted, .tabular = true });
}

fn previewFile(c: *ui.Context, a: *App, k: theme.Colors, path: []const u8, text: []const u8, owner: ?[]const u8, checkout_root: ?[]const u8) void {
    const file_render = @import("view_file_render.zig");
    if (file_render.isSvg(path)) return file_render.drawSvg(c, a, k, path, text);
    if (file_render.isHtml(path)) {
        const root = checkout_root orelse (if (owner) |oid| (if (a.findChat(oid)) |ch| ch.cwd else null) else null);
        return file_render.drawHtml(c, a, k, path, text, root);
    }
    const markdown = file_render.isMarkdown(path);
    const wrap = a.settings.get(.files_word_wrap);
    ui.scroll(c, .{ .grow = 1, .width = .fill, .scroll_x = !markdown and !wrap, .padding = .{ .left = 16, .right = 16, .top = 12, .bottom = 24 } });
    defer ui.end(c);
    if (markdown) return @import("view_markdown.zig").withLinks(c, k, text, a, owner);
    code(c, k, text, langOf(path), wrap);
}

fn fileButton(c: *ui.Context, k: theme.Colors, label: []const u8, enabled: bool) bool {
    ui.key(c, label);
    var button = ui.div(c).row().px(7).py(5).rounded(5);
    if (enabled) button = button.hover(k.selected).control() else button = button.opacity(0.4);
    defer button.end();
    ui.text(c, label, .{ .size = 11.5, .color = k.text });
    return enabled and button.clicked();
}

/// Code with its line numbers, coloured as the language reads.
fn code(c: *ui.Context, k: theme.Colors, text: []const u8, lang: []const u8, wrap: bool) void {
    const pal = k.syntax;
    var st = kit.style(c, 12.5, 19, .{ .mono = true, .color = k.text });
    st.wrap = wrap;
    const num = kit.style(c, 11, 19, .{ .mono = true, .color = k.faint });
    var in_block: highlight.State = .{};
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    while (it.next()) |l| {
        n += 1;
        if (n > 4000) break;
        var r = ui.div(c).row().gap(12);
        if (wrap) r = r.wFull();
        defer r.end();
        {
            const g = ui.div(c).row().w(36).justifyEnd();
            defer g.end();
            ui.text(c, c.print("{d}", .{n}), num);
        }
        ui.richText(c, if (l.len == 0) " " else l, highlight.line(c.alloc(), l, lang, pal, &in_block), st);
    }
}

/// The language a path names, for colouring (`language_for_path`): a
/// Dockerfile's, a Makefile's, Cargo.lock's, else its extension's.
pub fn langOf(path: []const u8) []const u8 {
    const name = std.fs.path.basename(path);
    const named = [_][2][]const u8{ .{ "dockerfile", "dockerfile" }, .{ "containerfile", "dockerfile" }, .{ "makefile", "make" }, .{ "gnumakefile", "make" }, .{ "cargo.lock", "toml" } };
    for (named) |n| if (std.ascii.eqlIgnoreCase(name, n[0])) return n[1];
    const ext = std.fs.path.extension(name);
    return if (ext.len > 1) ext[1..] else "";
}

fn centered(c: *ui.Context, k: theme.Colors, text: []const u8) void {
    const box = ui.div(c).column().wFull().grow().center();
    defer box.end();
    ui.text(c, text, .{ .size = 12, .color = k.muted });
}
