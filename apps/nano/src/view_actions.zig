//! Project actions in the title bar (crates/ui/src/shell/actions_ui.rs):
//! "+ Add action" until the project has one, then the preferred action
//! (click runs it) and a chevron for the menu of them all; the editor
//! dialog adds or changes one; runs show in the dock under the chat.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const actions = @import("app_actions.zig");
const jobs = @import("workflow_jobs.zig");
const question = @import("view_question.zig");
const App = @import("app.zig").App;

pub fn iconOf(name: []const u8) icons.Name {
    const pairs = .{
        .{ "play", icons.Name.@"action-play" },   .{ "test", icons.Name.@"action-test" },
        .{ "lint", icons.Name.@"action-lint" },   .{ "configure", icons.Name.@"action-configure" },
        .{ "build", icons.Name.@"action-build" }, .{ "debug", icons.Name.@"action-debug" },
    };
    inline for (pairs) |p| if (std.mem.eql(u8, name, p[0])) return p[1];
    return .@"action-play";
}

/// The control's width, so the title bar can place it.
pub fn controlWidth(c: *ui.Context, a: *const App) f32 {
    const x = &a.actions;
    if (x.status == .idle or x.status == .loading or x.status == .unsupported) return 0;
    const label: []const u8 = if (actions.preferred(a)) |p| p.name else if (x.status == .unavailable) "Actions unavailable" else "Add action";
    const text_w = @min(c.text.width(label, .{ .size = 11.5 }), 150);
    return 7 + 13 + 5 + text_w + 7 + (if (x.list.len > 0) @as(f32, 23) else 0) + 2;
}

pub fn control(c: *ui.Context, a: *App, k: theme.Colors) void {
    const x = &a.actions;
    if (controlWidth(c, a) == 0) return;
    // `border_1` inside the box, as GPUI's: the segments a point in.
    const frame = ui.div(c).row().h(24).rounded(6).border(k.border).borderW(1).p(1).clip();
    defer frame.end();
    if (c.rects.get(c.node(frame.index).id)) |r| x.anchor = r;
    if (actions.preferred(a)) |p| {
        {
            const seg = segment(c, k);
            defer seg.end();
            if (seg.clicked() and x.status == .ready) actions.run(a, p);
            icons.icon(c, iconOf(p.icon), 13, k.muted, 0);
            kit.fadeText(c, p.name, .{ .size = 11.5, .color = k.text.alpha(0.9) }, 150);
        }
        _ = c.leaf(.{ .width = .{ .px = 1 }, .height = .fill, .background = k.border }, .none, null);
        const chev = ui.div(c).row().w(23).hFull().center().hover(k.ink(0.07));
        defer chev.end();
        if (chev.clicked()) x.menu = !x.menu;
        icons.icon(c, .@"alt-arrow-down", 11, k.muted, 0);
        return;
    }
    const seg = segment(c, k);
    defer seg.end();
    if (x.status == .unavailable) {
        if (seg.clicked()) x.menu = !x.menu;
        icons.icon(c, .@"danger-triangle", 13, k.danger, 0);
        ui.text(c, "Actions unavailable", .{ .size = 11.5, .color = k.text.alpha(0.9) });
        return;
    }
    if (seg.clicked()) actions.openEditor(a, null);
    icons.icon(c, .plus, 13, k.muted, 0);
    ui.text(c, "Add action", .{ .size = 11.5, .color = k.text.alpha(0.9) });
}

const toolbar_h: f32 = 36;
const dock_h: f32 = 280;

/// Only the focused pane draws the toolbar. Keep split transcripts aligned
/// when the row would contain just "Add action".
pub fn toolbarHeight(a: *const App) f32 {
    switch (a.actions.status) {
        .idle, .loading, .unsupported => return 0,
        .unavailable => return toolbar_h,
        .ready => if (a.actions.list.len > 0) return toolbar_h,
    }
    const s = a.tabs.layout() orelse return toolbar_h;
    const split = s.panes.items.len > 1 and !s.zoomed and @import("view_tab_strip.zig").layoutExpanded(a) == null;
    return if (split) 0 else toolbar_h;
}

/// The run dock's height under the chat, with its hairline: none while shut.
pub fn dockHeight(a: *const App) f32 {
    const notice: f32 = if (handoffNotice(a)) 34 else 0;
    if (!a.actions.dock_open or !actions.hasVisibleRun(&a.actions, a.selected)) return notice;
    return dock_h + 1 + notice;
}

/// Release desktop keeps project actions inside the conversation panel.
pub fn toolbar(c: *ui.Context, a: *App, k: theme.Colors) void {
    const x = &a.actions;
    if (toolbarHeight(a) == 0) return;
    const bar = ui.div(c).column().wFull().h(toolbar_h);
    defer bar.end();
    {
        const row_box = ui.div(c).row().wFull().grow().h(0).px(10).gap(6).itemsCenter();
        defer row_box.end();
        if (x.status == .unavailable) {
            const button = ui.div(c).row().h(24).px(8).center().rounded(6).border(k.border).borderW(1).hover(k.hover);
            defer button.end();
            if (c.rects.get(c.node(button.index).id)) |r| x.anchor = r;
            icons.icon(c, .@"danger-triangle", 13, k.danger, 0);
            if (button.clicked()) x.menu = !x.menu;
        } else {
            const viewport = ui.div(c).grow().w(0).h(24).clip();
            {
                defer viewport.end();
                const id = c.node(viewport.index).id;
                const available = if (c.rects.get(id)) |r| r.w else 0;
                var wanted: f32 = 14 + 13 + 5 + c.text.width("Add action", .{ .size = 11.5 });
                for (x.list) |action| wanted += 6 + 14 + 13 + 5 + c.text.width(action.name, .{ .size = 11.5 });
                const limit = @max(0, wanted - available);
                var offset = std.math.clamp(c.scroll.get(id) orelse 0, 0, limit);
                if (viewport.interaction().hovered and c.input.scroll.x != 0) {
                    offset = std.math.clamp(offset - c.input.scroll.x, 0, limit);
                    c.scroll.put(c.gpa, id, offset) catch {};
                    c.input.scroll.x = 0;
                    c.changed = true;
                }
                const list = ui.div(c).absolute().offset(-offset, 0).row().h(24).gap(6);
                defer list.end();
                for (x.list) |action| {
                    ui.key(c, action.id);
                    const button = segment(c, k).rounded(5);
                    defer button.end();
                    icons.icon(c, iconOf(action.icon), 13, k.muted, 0);
                    ui.text(c, action.name, .{ .size = 11.5, .color = k.text });
                    if (button.clicked()) actions.run(a, action);
                }
                const add = segment(c, k).rounded(5);
                defer add.end();
                icons.icon(c, .plus, 13, k.muted, 0);
                ui.text(c, "Add action", .{ .size = 11.5, .color = k.text });
                if (add.clicked()) actions.openEditor(a, null);
            }
            if (x.list.len > 0) {
                const button = ui.div(c).row().w(23).h(24).center().rounded(5).hover(k.hover);
                defer button.end();
                if (c.rects.get(c.node(button.index).id)) |r| x.anchor = r;
                icons.icon(c, .@"alt-arrow-down", 11, k.muted, 0);
                if (button.clicked()) x.menu = !x.menu;
            }
        }
    }
    ui.div(c).wFull().h(1).bg(k.border).end();
}

fn segment(c: *ui.Context, k: theme.Colors) ui.Div {
    return ui.div(c).row().hFull().px(7).gap(5).itemsCenter().hover(k.ink(0.07));
}

/// The menu under the control, and the editor dialog.
pub fn overlays(c: *ui.Context, a: *App, k: theme.Colors) void {
    const x = &a.actions;
    if (x.menu) if (x.anchor) |r| menu(c, a, k, r);
    if (x.editor != null) editor(c, a, k);
    if (x.command_review != null) reviewCommand(c, a, k);
}

fn reviewCommand(c: *ui.Context, a: *App, k: theme.Colors) void {
    const review = if (a.actions.command_review) |*pending| pending else return;
    if (!actions.canReview(a, review)) return actions.dismissCommand(a);
    if (c.shortcut(.{ .key = ui.Shortcut.escape }) or c.input.key == .escape) {
        c.input.key = null;
        return actions.dismissCommand(a);
    }
    {
        const scrim = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(6).bg(.{ .a = 0.35 });
        defer scrim.end();
        if (scrim.clicked()) return actions.dismissCommand(a);
    }
    const w = @min(560, c.size.w - 24);
    const card = kit.shadowLg(ui.div(c).fixed().offset((c.size.w - w) / 2, @max(12, c.size.h * 0.16)).w(w).layer(7)
        .column().p(16).gap(8).bg(k.composer).border(k.border).borderW(1).rounded(12));
    defer card.end();
    ui.text(c, if (review.handoff != null) "Review agent terminal request" else "Review command", .{ .size = 15, .weight = .semibold, .color = k.text });
    ui.text(c, c.print("{s} · This device · {s}", .{ review.shell, review.cwd }), kit.style(c, 12, 16, .{ .wrap = true, .color = k.text }));
    ui.text(c, "This runs with your account’s permissions, outside the agent sandbox.", kit.style(c, 12, 16, .{ .wrap = true, .color = k.muted }));
    {
        ui.scroll(c, .{ .width = .fill, .height = .{ .px = @min(160, c.size.h * 0.28) }, .padding = .{ .left = 8, .right = 8, .top = 6, .bottom = 6 } });
        defer ui.end(c);
        // Render-owned copy: either button may free the pending review this frame.
        const text = c.alloc().dupe(u8, review.source) catch return;
        ui.text(c, text, kit.style(c, 12, 17, .{ .mono = true, .wrap = true, .color = k.text }));
    }
    const row_ = ui.div(c).row().wFull().gap(8).itemsCenter();
    defer row_.end();
    ui.spacer(c);
    // While reviewing, Tab stays within the dialog; Return starts on Cancel.
    c.focusable_ids.clearRetainingCapacity();
    ui.key(c, "command-cancel");
    const focus_cancel = review.want_focus;
    review.want_focus = false;
    if (commandReviewButton(c, k, "Cancel", false, focus_cancel)) return actions.dismissCommand(a);
    ui.key(c, "command-approve");
    if (commandReviewButton(c, k, "Run in terminal", true, false)) actions.startCommand(a);
}

fn commandReviewButton(c: *ui.Context, k: theme.Colors, label: []const u8, primary: bool, take_focus: bool) bool {
    const frame = ui.div(c).row().px(13).py(6).rounded(8).itemsCenter().control()
        .bg(if (primary) k.solid else k.code_header);
    defer frame.end();
    if (take_focus) c.focus = c.node(frame.index).id;
    ui.text(c, label, .{ .size = 13, .weight = .medium, .color = if (primary) k.on_solid else k.text });
    return @import("control_behavior.zig").activate(c, frame, k, label, true, false);
}

fn menu(c: *ui.Context, a: *App, k: theme.Colors, r: ui.Rect) void {
    const x = &a.actions;
    {
        const back = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(4);
        defer back.end();
        if (back.clicked()) {
            x.menu = false;
            return;
        }
    }
    const w: f32 = 280;
    const m = kit.shadowLg(ui.div(c).fixed().offset(@min(r.x, c.size.w - w - 8), r.y + r.h + 6).w(w).layer(5).column().p(4).gap(2)
        .bg(k.composer).border(k.border).borderW(1).rounded(12));
    defer m.end();
    // One lit row for the pointer and the keys (Up, Down, Return).
    a.view.popup.begin(.actions);
    defer a.view.popup.end();
    {
        const h = ui.div(c).row().px(8).pt(6).pb(4);
        defer h.end();
        ui.text(c, "PROJECT ACTIONS", .{ .size = 10, .weight = .medium, .color = k.muted });
    }
    if (x.status == .unavailable) {
        const e = ui.div(c).column().wFull().px(8).py(6);
        if (x.error_text) |t| ui.text(c, t, kit.style(c, 12, 17, .{ .wrap = true, .color = k.danger }));
        e.end();
        if (row(c, a, k, .refresh, "Retry")) {
            x.status = .idle;
            actions.refresh(a);
        }
    }
    for (x.list) |act| {
        ui.key(c, c.print("act-{s}", .{act.id}));
        const label = if (act.setup) c.print("{s} (setup)", .{act.name}) else act.name;
        const rr = ui.div(c).row().wFull().px(8).py(6).gap(10).itemsCenter().rounded(7);
        defer rr.end();
        const run_clicked = a.view.popup.row(rr, k.selected, false).picked;
        icons.icon(c, iconOf(act.icon), 15, k.muted, 0);
        ui.text(c, label, .{ .size = 13, .color = k.text });
        ui.spacer(c);
        if (kit.iconButton(c, k, .@"settings-minimalistic", .{ .size = 22, .radius = 5, .icon = 14, .label = "Edit action" })) {
            actions.openEditor(a, act);
            return;
        }
        if (run_clicked) return actions.run(a, act);
    }
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
    if (row(c, a, k, .plus, "Add action")) actions.openEditor(a, null);
}

fn row(c: *ui.Context, a: *App, k: theme.Colors, icon: icons.Name, label: []const u8) bool {
    const r = ui.div(c).row().wFull().px(8).py(6).gap(10).itemsCenter().rounded(7);
    defer r.end();
    const picked = a.view.popup.row(r, k.selected, false).picked;
    icons.icon(c, icon, 15, k.muted, 0);
    ui.text(c, label, .{ .size = 13, .color = k.text });
    return picked;
}

fn editor(c: *ui.Context, a: *App, k: theme.Colors) void {
    const x = &a.actions;
    const e = &x.editor.?;
    if (c.shortcut(.{ .key = ui.Shortcut.escape })) return actions.closeEditor(a);
    {
        const scrim = ui.div(c).fixed().offset(0, 0).size(c.size.w, c.size.h).layer(6).bg(.{ .a = 0.35 });
        defer scrim.end();
        if (scrim.clicked()) return actions.closeEditor(a);
    }
    const w: f32 = 440;
    const card = kit.shadowLg(ui.div(c).fixed().offset((c.size.w - w) / 2, @max(40, c.size.h * 0.18)).w(w).layer(7).column().p(20)
        .bg(k.composer).border(k.wash(0.10)).borderW(1).rounded(16));
    defer card.end();
    if (e.confirm_delete) return confirmDelete(c, a, k, e);
    ui.text(c, if (e.id == null) "Add action" else "Edit action", .{ .size = 15, .weight = .semibold, .color = k.text });
    fieldLabel(c, k, "Name");
    const name_at = c.nodes.items.len;
    field(c, k, &e.name, "Action name", false);
    if (e.want_focus) {
        // The field's frame is built first, the text field's box right after.
        if (name_at + 1 < c.nodes.items.len) c.focus = c.node(@intCast(name_at + 1)).id;
        e.want_focus = false;
    }
    fieldLabel(c, k, "Command");
    const command_at = c.nodes.items.len;
    field(c, k, &e.command, "Command", true);
    // Tab and Shift-Tab move between the two fields.
    if (name_at + 1 < c.nodes.items.len and command_at + 1 < c.nodes.items.len) {
        const name_id = c.node(@intCast(name_at + 1)).id;
        const command_id = c.node(@intCast(command_at + 1)).id;
        // Tab arrives as a shortcut or as a key, as the platform sends it.
        const key_tab = c.input.key == .tab;
        const fwd = c.shortcut(.{ .key = ui.Shortcut.tab }) or (key_tab and !c.input.shift);
        const back = c.shortcut(.{ .key = ui.Shortcut.tab, .shift = true }) or (key_tab and c.input.shift);
        if (fwd and c.focus == name_id) c.focus = command_id;
        if (back and c.focus == command_id) c.focus = name_id;
    }
    fieldLabel(c, k, "Icon");
    {
        const tiles = ui.div(c).row().gap(6);
        defer tiles.end();
        for (actions.icons, 0..) |n, i| {
            ui.key(c, n);
            const on = e.icon == i;
            const t = ui.div(c).row().size(34, 34).center().rounded(7).border(if (on) k.muted else k.border).borderW(1).bg(k.ink(if (on) 0.10 else 0.03));
            defer t.end();
            if (t.clicked()) e.icon = i;
            icons.icon(c, iconOf(n), 16, if (on) k.text else k.muted, 0);
        }
    }
    {
        const cb = ui.div(c).row().pt(14).gap(8).itemsCenter();
        defer cb.end();
        if (cb.clicked()) e.setup = !e.setup;
        const box = ui.div(c).row().size(16, 16).center().rounded(4).border(k.border_strong).borderW(1);
        const filled = if (e.setup) box.bg(k.text) else box;
        if (e.setup) icons.icon(c, .check, 12, k.on_solid, 0);
        filled.end();
        ui.text(c, "Run automatically on worktree creation", .{ .size = 13, .color = k.text });
    }
    if (e.err) |msg| {
        const er = ui.div(c).row().pt(10);
        defer er.end();
        ui.text(c, msg, .{ .size = 12, .color = k.danger });
    }
    const foot = ui.div(c).row().wFull().pt(18).gap(8).itemsCenter();
    defer foot.end();
    if (e.id != null) {
        var del = ui.div(c).row().px(12).py(6).rounded(8).hover(k.ink(0.06));
        defer del.end();
        if (del.clicked()) e.confirm_delete = true;
        ui.text(c, "Delete action", .{ .size = 13, .color = k.danger });
    }
    ui.spacer(c);
    if (question.button(c, k, "Cancel", false, true)) return actions.closeEditor(a);
    if (question.button(c, k, if (e.saving) "Saving…" else "Save action", true, !e.saving)) actions.save(a);
}

fn confirmDelete(c: *ui.Context, a: *App, k: theme.Colors, e: *actions.Editor) void {
    ui.text(c, "Delete action?", .{ .size = 15, .weight = .semibold, .color = k.text });
    const body = ui.div(c).row().pt(8);
    ui.text(c, c.print("“{s}” will be permanently deleted.", .{std.mem.trim(u8, e.name.text(), " ")}), .{ .size = 13, .color = k.muted });
    body.end();
    const foot = ui.div(c).row().wFull().pt(18).gap(8).justifyEnd();
    defer foot.end();
    if (question.button(c, k, "Cancel", false, true)) e.confirm_delete = false;
    var del = ui.div(c).row().px(12).py(6).rounded(8).bg(k.danger);
    defer del.end();
    if (del.clicked()) actions.delete(a);
    ui.text(c, "Delete", .{ .size = 13, .weight = .medium, .color = .{ .r = 1, .g = 1, .b = 1 } });
}

fn fieldLabel(c: *ui.Context, k: theme.Colors, text: []const u8) void {
    const l = ui.div(c).row().pt(12).pb(5);
    defer l.end();
    ui.text(c, text, .{ .size = 12, .weight = .medium, .color = k.muted });
}

fn field(c: *ui.Context, k: theme.Colors, buf: *ui.TextBuffer, placeholder: []const u8, command: bool) void {
    const f = ui.div(c).column().wFull().px(12).py(8).rounded(8).bg(k.ink(0.04)).border(k.border).borderW(1).minW(0);
    const sized = if (command) f.h(88) else f;
    defer sized.end();
    const field_id = c.peekId(null);
    const field_index: u32 = @intCast(c.nodes.items.len);
    _ = ui.textField(c, buf, .{ .placeholder = placeholder, .width = .fill, .bare = true, .size = 14, .multiline = command, .max_lines = 4 });
    c.node(field_index).style.scroll_bar = false;
    _ = c.scrollbars.remove(field_id);
}

/// Focused PTY input is sent directly. Do not store it in a text field or
/// echo it here; the child controls echo, including password prompts.
fn terminalKeys(c: *ui.Context, a: *App, k: theme.Colors, r: *actions.Run) void {
    if (r.agent) |agent| ui.key(c, agent.id) else ui.key(c, c.print("command-input-{x}", .{r.block.?}));
    const input = ui.div(c).row().wFull().h(28).px(10).gap(6).itemsCenter().control().hover(k.hover);
    defer input.end();
    const id = c.node(input.index).id;
    const ready = r.watch != null and r.exited == null;
    c.addA11y(input.index, .button, "Focus terminal input", "", false, ready);
    if (ready) {
        _ = c.interact(input.index, .{ .focusable = true, .text = true });
        if (r.want_focus) c.focus = id;
        r.want_focus = false;
    }
    const focused = ready and c.focus == id;
    if (focused) a.actions.typing_in = id;
    icons.icon(c, .terminal, 12, if (focused) k.accent else k.muted, 0);
    ui.text(c, if (r.opening != null) "Opening terminal…" else if (!ready) "Terminal is not accepting input" else if (focused) "Terminal focused · Ctrl+C to interrupt" else "Click to type in terminal", .{ .size = 11, .color = if (focused) k.text else k.muted });
    if (!focused or a.actions.command_review != null) return;

    if (c.input.shortcut) |s| {
        if (s.ctrl and !s.cmd and !s.alt and !s.shift and (s.key == 'c' or s.key == 'd')) {
            c.input.shortcut = null;
            c.shortcut_taken = true;
            actions.terminalInput(a, r, if (s.key == 'c') "\x03" else "\x04");
            return;
        }
        if (s.cmd or s.ctrl) return;
    }
    if (c.input.key) |key| {
        const bytes: []const u8 = switch (key) {
            .enter => "\r",
            .backspace => "\x7f",
            .delete => "\x1b[3~",
            .up => "\x1b[A",
            .down => "\x1b[B",
            .right => "\x1b[C",
            .left => "\x1b[D",
            .home => "\x1b[H",
            .end => "\x1b[F",
            else => "",
        };
        if (bytes.len > 0 and !c.input.cmd and !c.input.ctrl) {
            c.input.key = null;
            c.input.chars = "";
            c.input.ops = &.{};
            actions.terminalInput(a, r, bytes);
            return;
        }
    }
    if (c.input.ops.len > 0) {
        for (c.input.ops) |op| switch (op) {
            .insert => |text| sendTyped(c, a, r, text),
            .command => |cmd| actions.terminalInput(a, r, switch (cmd) {
                .insert_newline => "\r",
                .delete_backward => "\x7f",
                .delete_forward => "\x1b[3~",
                .move_up => "\x1b[A",
                .move_down => "\x1b[B",
                .move_left => "\x1b[D",
                .move_right => "\x1b[C",
                else => "",
            }),
            else => {},
        };
        c.input.ops = &.{};
        c.input.chars = "";
    } else if (c.input.chars.len > 0) {
        sendTyped(c, a, r, c.input.chars);
        c.input.chars = "";
    }
}

fn sendTyped(c: *ui.Context, a: *App, r: *actions.Run, text: []const u8) void {
    // A paste must not double as pressing Return or sending terminal controls.
    const clean = c.alloc().alloc(u8, text.len) catch return;
    var n: usize = 0;
    for (text) |b| if (b >= 32 and b != 127) {
        clean[n] = b;
        n += 1;
    };
    actions.terminalInput(a, r, clean[0..n]);
}

fn handoffNotice(a: *const App) bool {
    return actions.visibleHandoff(a) != null or (!a.actions.dock_open and actions.processNoticeRun(a) != null);
}

fn terminalStatus(c: *ui.Context, k: theme.Colors, run: *const actions.Run, room: f32) void {
    const ink = if (run.exited) |code| (if (code == 0) k.success_muted else k.danger) else k.text;
    ui.text(c, run.agentStatus(), kit.style(c, 12, 16, .{ .weight = .medium, .color = ink }));
    // A negative sentinel means launching failed. There is no exit code.
    if (run.exited) |code| {
        if (code > 0) {
            const exit = c.print("Exit {d}", .{code});
            const style = kit.style(c, 11, 16, .{ .tabular = true, .color = k.muted });
            if (room >= c.text.width(exit, style)) ui.text(c, exit, style);
        }
    }
}

fn rule(c: *ui.Context, k: theme.Colors) void {
    _ = c.leaf(.{ .width = .fill, .height = .{ .px = 1 }, .background = k.border }, .none, null);
}

fn agentNotice(c: *ui.Context, a: *App, k: theme.Colors) void {
    if (!handoffNotice(a)) return;
    const w = @import("view_transcript.zig").paneWidth(c, a);
    rule(c, k);
    const bar = ui.div(c).row().wFull().h(33).pl(14).pr(8).gap(6).itemsCenter();
    defer bar.end();
    if (actions.visibleHandoff(a) != null) {
        icons.icon(c, .terminal, 15, k.muted, 0);
        if (w >= 360) ui.text(c, "Waiting for approval", kit.style(c, 12, 16, .{ .color = k.text }));
        ui.spacer(c);
        if (kit.actionButton(c, k, "Review terminal request", .{ .kind = .quiet })) actions.reviewHandoff(a);
    } else if (actions.processNoticeRun(a)) |i| {
        const run = &a.actions.runs.items[i];
        const done = run.exited != null or run.stopped;
        ui.key(c, if (run.agent) |agent| agent.id else run.terminal);
        if (w >= 260) icons.icon(c, .terminal, 15, k.muted, 0);
        if (done or w >= 330) terminalStatus(c, k, run, w - 254);
        if (w > 375 and jobs.canStop(run, a.selected, a.engine.state == .connected)) {
            const tail = jobs.outputTail(&run.log, @intFromFloat(@min(128, (w - 330) / 8)));
            if (tail.len > 0) kit.ellipsisText(c, tail, kit.style(c, 12, 16, .{ .mono = true, .color = k.muted }), w - 330);
        }
        ui.spacer(c);
        if (done) {
            if (kit.actionButton(c, k, "View output", .{ .kind = .quiet, .trailing = if (w >= 290) .@"alt-arrow-up" else null })) actions.showRun(a, i);
            if (kit.iconButton(c, k, .close, .{
                .size = kit.hit_target,
                .icon = 14,
                .label = "Dismiss terminal notice",
            })) {
                run.agent.?.notice_dismissed = true;
                a.redraw();
            }
        } else if (kit.actionButton(c, k, if (run.agent != null) "Open agent terminal" else "Open terminal", .{ .kind = .quiet })) actions.showRun(a, i);
    }
}

/// Reveal a newly selected terminal once layout knows its position. Leave
/// the strip alone when the user scrolls back to inspect an older tab.
const TabReveal = struct {
    last: u64 = 0,
    selected: u64 = 0,
    width: f32 = 0,

    fn show(self: *TabReveal, c: *ui.Context, strip_id: u64, tab_id: u64) void {
        const viewport = c.rects.get(strip_id);
        const tab = c.rects.get(tab_id);
        if (viewport == null or tab == null) {
            self.* = .{};
            c.animationFrame();
            return;
        }
        const box = viewport.?;
        const r = tab.?;
        const changed = self.selected != tab_id or self.width != box.w or c.frame > self.last + 1;
        self.* = .{ .last = c.frame, .selected = tab_id, .width = box.w };
        if (!changed or box.w <= 0) return;
        const delta = if (r.x + r.w > box.x + box.w) r.x + r.w - (box.x + box.w) else @min(0, r.x - box.x);
        if (delta != 0) ui.setScrollOffset(c, strip_id, .x, ui.scrollOffset(c, strip_id, .x) + delta);
    }
};

/// Keep the panel toggle outside the scrolling strip. Each run owns a
/// separate close target, so closing a background tab never focuses it.
fn runTabs(c: *ui.Context, a: *App, k: theme.Colors) ?usize {
    const x = &a.actions;
    const strip = ui.div(c).row().wFull().h(40).px(8).gap(6).itemsCenter();
    defer strip.end();
    var close: ?usize = null;
    {
        const list = c.open(.{ .direction = .row, .width = .fill, .height = .{ .px = 32 }, .scroll_x = true, .gap = 4 }, "terminal-tabs");
        var active_tab: ?u64 = null;
        defer ui.end(c);
        for (x.runs.items, 0..) |r, i| {
            if (!r.visible(a.selected)) continue;
            ui.key(c, c.print("run-{d}", .{i}));
            const on = i == x.dock_active;
            const tab = ui.div(c).row().h(32).itemsCenter().rounded(7).bg(if (on) k.selected else .transparent);
            defer tab.end();
            if (on) active_tab = c.node(tab.index).id;
            {
                const tab_button = ui.div(c).row().h(32).pl(9).pr(4).gap(6).itemsCenter().rounded(6).hover(k.hover).control();
                defer tab_button.end();
                if (@import("control_behavior.zig").activate(c, tab_button, k, r.name, true, on)) {
                    x.dock_active = i;
                    x.runs.items[i].want_focus = r.interactive() and r.exited == null;
                }
                const ink = if (on) k.text else k.muted;
                const icon: icons.Name = if (r.exited) |code| (if (code == 0) .check else .@"danger-triangle") else .terminal;
                const color = if (r.exited) |code| (if (code == 0) k.success_muted else k.danger) else ink;
                icons.icon(c, icon, 14, color, 0);
                kit.ellipsisText(c, r.name, kit.style(c, 12, 16, .{ .color = ink, .weight = if (on) .medium else .regular }), 146);
            }
            if (r.opening == null and r.stopping == null and kit.iconButton(c, k, .close, .{
                .size = kit.hit_target,
                .icon = 12,
                .label = c.print("Close {s}", .{r.name}),
            })) close = i;
        }
        if (active_tab) |id| c.state(TabReveal, "reveal-run").show(c, c.node(list).id, id);
    }
    const active = &x.runs.items[x.dock_active];
    if (jobs.canStop(active, a.selected, a.engine.state == .connected)) {
        if (kit.actionButton(c, k, "Stop process", .{
            .key = c.print("stop-terminal-{s}", .{active.terminal}),
            .kind = .danger,
            .tip = "Stop this terminal’s process and keep its output",
        })) actions.stopProcess(a, x.dock_active);
    } else if (active.agent == null and (active.stopping != null or active.stopped)) {
        ui.text(c, if (active.stopped) "Stopped" else "Stopping", kit.style(c, 12, 16, .{ .color = k.muted }));
    }
    if (kit.iconButton(c, k, .@"alt-arrow-down", .{
        .size = kit.hit_target,
        .icon = 16,
        .label = "Hide terminal",
        .tip = .{ .text = @import("view_tooltip.zig").withKey(c, &a.settings, "Hide terminal", "toggleTerminal") },
    })) x.dock_open = false;
    return close;
}

/// The dock under the chat: a tab per run, its output as a log.
pub fn dock(c: *ui.Context, a: *App, k: theme.Colors) void {
    const x = &a.actions;
    agentNotice(c, a, k);
    if (!x.dock_open or !actions.hasVisibleRun(x, a.selected)) return;
    rule(c, k);
    const bg = @import("view_panel_chrome.zig").zenPageBg(k);
    const d = ui.div(c).column().wFull().h(dock_h).bg(bg);
    defer d.end();
    if (!x.runs.items[x.dock_active].visible(a.selected)) {
        for (x.runs.items, 0..) |run, i| if (run.visible(a.selected)) {
            x.dock_active = i;
            break;
        };
    }
    if (runTabs(c, a, k)) |i| return actions.closeRun(a, i);
    rule(c, k);
    const r = &x.runs.items[x.dock_active];
    if (r.agent) |agent| {
        const header = ui.div(c).row().wFull().px(14).py(8).gap(8).itemsStart().bg(k.ink(0.025));
        defer header.end();
        {
            ui.scroll(c, .{ .width = .fill, .height = .{ .px = 32 } });
            defer ui.end(c);
            ui.text(c, agent.command, kit.style(c, 12, 16, .{ .wrap = true, .mono = true, .color = k.text }));
        }
        terminalStatus(c, k, r, @import("view_transcript.zig").paneWidth(c, a) - 288);
    }
    if (r.interactive() and r.exited == null and r.stopping == null and !r.stopped) terminalKeys(c, a, k, r);
    ui.key(c, c.print("terminal-output-{d}", .{x.dock_active}));
    ui.scroll(c, .{ .grow = 1, .width = .fill, .padding = .{ .left = 14, .right = 14, .top = 4, .bottom = 10 }, .follow_end = true });
    defer ui.end(c);
    const st = kit.style(c, 12, 18, .{ .mono = true, .color = k.text });
    for (r.log.lines.items) |*l| {
        var spans: std.ArrayList(ui.Span) = .empty;
        for (l.runs.items) |run_| spans.append(c.alloc(), .{
            .start = run_.start,
            .end = run_.end,
            .color = if (run_.style.fg) |fg| (if (run_.style.dim) fg.alpha(0.6) else fg) else if (run_.style.dim) k.muted else null,
            .weight = if (run_.style.bold) .semibold else null,
            .italic = run_.style.italic,
        }) catch {};
        ui.richText(c, if (l.text.items.len == 0) " " else l.text.items, spans.items, st);
    }
}
