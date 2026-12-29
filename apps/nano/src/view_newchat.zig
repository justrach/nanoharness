//! New conversations use the same bottom-anchored input as established
//! conversations. Suggestions are separate conversation content, not a
//! heading or cards attached to a floating expanded composer (shell.rs).
const std = @import("std");
const welcome = @import("welcome.zig");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const theme = @import("theme.zig");
const icons = @import("icons.zig");
const kit = @import("view_kit.zig");
const composer = @import("view_composer.zig");
const draft_menu = @import("view_workflow_composer.zig");
const transcript_view = @import("view_transcript.zig");
const App = @import("app.zig").App;

const Starter = struct {
    icon: icons.Name,
    title: []const u8,
    /// One line on its tile saying what you get.
    blurb: []const u8,
    /// Computer Use opens its permissions and example before filling a draft.
    prompt: ?[]const u8 = null,
    needs_project: bool = false,
    fresh_folder: bool = false,
};

const starters = [_]Starter{
    .{ .icon = .@"magic-stick-3", .fresh_folder = true, .title = "Build something new", .blurb = "Describe an idea. The agent makes a folder, writes the code, and runs it.", .prompt = "Build something new from scratch. Create a new folder for it under ~/Projects, set it up, and get a first working version running. Ask me anything you need to know before you start.\n\nMy idea: " },
    .{ .icon = .magnifer, .title = "Research a topic", .blurb = "Get a sourced write-up on anything, with the key takeaways up front.", .prompt = "Research the topic below and give me a concise, well-sourced write-up: key takeaways first, then the details, with links to your sources.\n\nTopic: " },
    .{ .icon = .global, .title = "Plan a launch", .blurb = "Positioning, a go-to-market plan, and landing page copy for your product.", .prompt = "Help me take my product to market. Ask me about the product, who it's for, and my goals, then draft positioning, a go-to-market plan, and landing page copy.\n\nThe product: " },
    .{ .icon = .monitor, .title = "Computer Use", .blurb = "Review Mac permissions and try a read-only example." },
    .{ .icon = .@"file-code", .title = "Tour this project", .blurb = "Learn what the code does, how it's organized, and where to start.", .prompt = "Give me a tour of this project: what it does, how it's organized, how to run it, and where I'd start making changes.", .needs_project = true },
};

pub const suggestion_gap: f32 = 14;
pub const chip_h: f32 = 32;
pub const chip_gap: f32 = 6;

/// How long, from launch, the pane waits for saved tabs before the new-chat
/// greeting and starters show anyway (an engine that never connects).
pub const boot_hold_s: f64 = 3;

/// At launch, before the first sync restores the saved tabs, the pane
/// behind the composer stays empty rather than flash the greeting, starters
/// and their entrance for a chat that is about to reopen. The composer is
/// drawn and takes typing from the first frame throughout: what is typed
/// keeps its own tab when the saved tabs come back (`ux_rules.BootRestore`).
/// Nothing waits without saved tabs, once a chat is open, or after
/// `boot_hold_s`.
pub fn holdsForSavedTabs(tabs_ready: bool, has_saved_tabs: bool, has_selected_chat: bool, since_launch_s: f64) bool {
    return !tabs_ready and has_saved_tabs and !has_selected_chat and since_launch_s < boot_hold_s;
}

/// Whether the app has tabs saved from the last run to reopen.
pub fn hasSavedTabs(a: *const App) bool {
    return a.settings.open_tabs.items.len > 0 or a.settings.text("lastChatId") != null or a.settings.tabLayout() != null;
}

test "perceived speed: the new-chat screen waits only for saved tabs, and not forever" {
    try std.testing.expect(holdsForSavedTabs(false, true, false, 0));
    try std.testing.expect(!holdsForSavedTabs(true, true, false, 0));
    try std.testing.expect(!holdsForSavedTabs(false, false, false, 0));
    try std.testing.expect(!holdsForSavedTabs(false, true, true, 0));
    try std.testing.expect(!holdsForSavedTabs(false, true, false, boot_hold_s));
}

/// The greeting over the composer (`starters::greeting`): "Hi Rach. What
/// should Graff do?", by the first name only and never by an email; else
/// just the question.
pub fn greeting(buf: []u8, name: ?[]const u8) []const u8 {
    return personalized(buf, name, "What should Graff do?");
}

fn personalized(buf: []u8, name: ?[]const u8, question: []const u8) []const u8 {
    const n = std.mem.trim(u8, name orelse return question, " \t\n");
    var words = std.mem.tokenizeAny(u8, n, " \t\n");
    const first = words.next() orelse return question;
    if (std.mem.indexOfScalar(u8, first, '@') != null) return question;
    return std.fmt.bufPrint(buf, "Hi {s}. {s}", .{ first, question }) catch question;
}

test "the greeting uses the first name only (greeting_uses_the_first_name_only)" {
    var b: [96]u8 = undefined;
    try std.testing.expectEqualStrings("Hi Rach. What should Graff do?", greeting(&b, "Rach Pradhan"));
    try std.testing.expectEqualStrings("What should Graff do?", greeting(&b, "  "));
    try std.testing.expectEqualStrings("What should Graff do?", greeting(&b, "rach@example.com"));
    try std.testing.expectEqualStrings("What should Graff do?", greeting(&b, null));
}

pub fn canvas(c: *ui.Context, a: *App, k: theme.Colors) void {
    const pane_w = transcript_view.paneWidth(c, a);
    const pane_h = transcript_view.paneHeight(c, a) orelse c.size.h;
    const w = composer.dockedWidth(pane_w, transcript_view.column_w);
    const area = ui.div(c).column().wFull().grow().h(0).itemsCenter();
    defer area.end();
    // Center the hero and starter chips optically in spacious canvases while
    // keeping bottom-aligned flow in short or expanded panes so chips never
    // overlap the composer dock.
    const center_hero = pane_h >= 520 and !a.view.composer_expanded;
    const holding = !a.tabs_ready and holdsForSavedTabs(a.tabs_ready, hasSavedTabs(a), a.selected != null, c.time);
    if (holding) c.frameIn(@floatCast(@max(0.05, boot_hold_s - c.time)));
    {
        ui.scroll(c, .{
            .width = .fill,
            .height = .{ .px = 0 },
            .grow = 1,
            .align_items = .center,
            .justify = if (center_hero) .center else .end,
            .follow_end = !center_hero,
        });
        defer ui.end(c);
        if (!holding) {
            if (center_hero) _ = c.leaf(.{ .height = .{ .px = @min(72, (pane_h - 460) * 0.28) } }, .none, null);
            suggestions(c, a, k, w);
        }
    }
    _ = c.leaf(.{ .height = .{ .px = 24 } }, .none, null);
    composer.docked(c, a, k);
}

const phi: f32 = 1.618;

pub fn suggestions(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    ui.key(c, "new-conversation-suggestions");
    const enter = ui.motion.springFrame(c, .default, .{
        .initial = .{ .opacity = 0, .y = 6 },
        .target = .{ .opacity = 1, .y = 0 },
    });
    const box = ui.div(c).column().w(w).itemsCenter().gap(suggestion_gap).motion(enter);
    defer box.end();
    // Starter prompts replace composer content. A side question already has
    // context and a destination, so show its source instead.
    if (a.side_chat.draft_parent) |id| {
        icons.icon(c, .@"split-columns", 24, k.muted, 0);
        ui.text(c, "Side chat", kit.style(c, 20, 26, .{ .weight = .semibold, .color = k.text }));
        if (a.findChat(id)) |chat| if (chat.title) |title| {
            kit.ellipsisText(c, c.print("From {s}", .{title}), kit.style(c, 13, 18, .{ .color = k.muted }), w - 16);
        };
        return;
    }
    // Short and expanded panes keep the small mark and the same dock.
    const pane_h = transcript_view.paneHeight(c, a) orelse c.size.h;
    const roomy = !a.view.composer_expanded and pane_h >= 610 and w >= 380;
    if (!roomy or !welcome.illustration(c, .plane, .small)) {
        const mark = icons.harnessMark(a.new_harness);
        const badge = ui.div(c).row().size(40, 40).center().rounded(12).bg(k.ink(if (k.dark) 0.06 else 0.035)).border(k.border).borderW(1);
        defer badge.end();
        icons.icon(c, mark.name, 20, mark.brand orelse k.text, 0);
    }
    const buf = c.alloc().alloc(u8, 128) catch return;
    const name = if (a.account.user) |u| u.name else null;
    const heading = if (a.new_chat_mode)
        chat_mode.heading_title
    else if (a.new_harness.len == 0 or std.mem.eql(u8, a.new_harness, "graff"))
        greeting(buf, name)
    else
        personalized(buf, name, c.print("What should {s} do?", .{agent.harnessName(a, a.new_harness)}));
    // Keep the question intact in split panes. Longer names can wrap
    // instead of pushing the agent's name out of the greeting.
    const size: f32 = if (w < 260) 16 else 24;
    ui.text(c, heading, .{ .size = size, .line_height = size * phi, .weight = .semibold, .color = k.text, .wrap = true, .text_align = .center });
    starterChips(c, a, k, w, box);
}

const chat_mode = @import("chat_mode.zig");
const agent = @import("app_agent.zig");
const rules = @import("motion_rules.zig");
const tip = @import("view_tooltip.zig");

/// The footer's controls after the model chip, in the order drawn.
const Control = enum { mode, follow, computer, project, checkout, branch };
const control_count = std.enums.values(Control).len;

fn ix(x: Control) usize {
    return @backingInt(x);
}

/// How soon each gives up its words, then its place, where the footer is
/// narrow (`Nano.FooterChips`): first the computer and the project, which
/// the tab strip names too, and the follow-up switch, whose glyph says
/// which it is; the ref last.
const control_rank = [control_count]usize{ 4, 1, 0, 2, 3, 5 };
/// A picker chip but for its words: two 8-point insets, a 12-point glyph,
/// a 12-point chevron and the two 6-point gaps.
const chip_chrome: f32 = 52;
const chip_max_w: f32 = 280;
/// The same for Chat | Code (no chevron) and for the follow-up switch
/// (a 5-point gap).
const control_chrome = [control_count]f32{ 34, 33, chip_chrome, chip_chrome, chip_chrome, chip_chrome };
const chip_st: ui.TextStyle = .{ .size = 12, .line_height = 12 * phi, .weight = theme.ui_medium_weight };

/// Chat | Code (`render_chat_mode_switch`): which the new session is; a
/// click switches. Dimmed while no Auto tier is on offer, saying why.
fn modeSwitch(c: *ui.Context, a: *App, k: theme.Colors, slot: rules.FooterSlot) void {
    if (slot.w == 0) return;
    const plain = a.new_chat_mode;
    const unavailable = !plain and agent.chatAvailability(a) == .unavailable;
    const hint = if (plain) "Plain chat. Click for a coding session" else if (unavailable) chat_mode.unavailable_note else "Coding session. Click for a plain chat";
    ui.key(c, "picker-chat-mode");
    var b = ui.div(c).row().h(20).px(8).gap(6).itemsCenter().rounded(6).hover(k.hover);
    if (unavailable) b = b.opacity(0.5);
    b = tip.on(b, k, .{ .text = hint });
    defer b.end();
    const ink = if (b.hovered()) k.text else k.metadata(0.7);
    icons.icon(c, if (plain) .@"chat-round-line" else .@"file-code", 12, ink, 0);
    if (slot.label > 0) ui.text(c, modeLabel(plain), .{ .size = 12, .line_height = 12 * phi, .weight = theme.ui_medium_weight, .color = ink });
    if (b.clicked()) agent.setChatMode(a, !plain);
}

fn modeLabel(plain: bool) []const u8 {
    return if (plain) "Chat" else "Code";
}

/// Same footer and model anchor as an established conversation. A draft
/// adds mode, an explicit execution computer, and its project/checkout,
/// centered cleanly under the composer pill. Where the composer is too
/// narrow for them all (a split pane), `footerChipWidths` shortens long
/// labels, then leaves controls their glyph alone, so none is cut at the
/// composer's edge or pushed out of reach.
const FooterLayout = struct {
    wide: bool,
    note: ?[]const u8,
    note_max: f32,
    note_w: f32,
    git_chrome: bool,
    labels: [control_count]?[]const u8,
    slots: [control_count]rules.FooterSlot,
    need_target_row: bool,
};

fn computeFooterLayout(c: *ui.Context, a: *const App, w: f32, model_w: f32) FooterLayout {
    const wide = w >= rules.footer_wide_w;
    const note = agent.chatNote(a);
    const note_max = @max(0, w - 200);
    const note_w = if (note) |text| @min(@ceil(c.text.width(text, .{ .size = 11.5, .line_height = 11.5 * phi })), note_max) else 0;

    const strip = @import("view_tab_strip.zig");
    const space = a.newChatSpace();
    const git_chrome = a.settings.hierarchyProfile().shows_git_checkout_chrome;
    // In a split the pane header has the project and computer pickers.
    const targets = rules.footerHasTargets(strip.chatCount(a));
    // Outside Developer it shows only when there is one to choose between.
    const show_computer = targets and (git_chrome or @import("workspace.zig").hostCount(a.devices.items) > 1);
    var labels: [control_count]?[]const u8 = @splat(null);
    labels[ix(.mode)] = modeLabel(a.new_chat_mode);
    if (composer.followUpShown(a)) labels[ix(.follow)] = composer.followUpLabel(a);
    if (show_computer) {
        const dev = strip.deviceLabel(a, strip.device(a, strip.active(a)));
        labels[ix(.computer)] = if (git_chrome) c.print("Run on: {s}", .{dev}) else dev;
    }
    // Desktop exposes project choice only before sending a coding session.
    if (targets and !a.new_chat_mode) labels[ix(.project)] = agent.draftFolder(a);
    if (git_chrome) if (space) |s| if (s.git) {
        labels[ix(.checkout)] = checkoutLabel(a.new_checkout_local);
        labels[ix(.branch)] = if (a.new_ref) |ref| (if (a.new_checkout_local) ref else c.print("From {s}", .{ref})) else "Select ref";
    };

    var chips: [control_count]rules.FooterChip = undefined;
    var fitted: [control_count]rules.FooterSlot = undefined;
    var n: usize = 0;
    for (labels, control_chrome, control_rank) |label, chrome, rank| if (label) |text| {
        const limit: f32 = if (chrome == chip_chrome) chip_max_w - chip_chrome else std.math.floatMax(f32);
        chips[n] = .{ .chrome = chrome, .text = @min(@ceil(c.text.width(text, chip_st)), limit), .rank = rank };
        n += 1;
    };
    const draft_space = if (draft_menu.inFooter(a, w)) draft_menu.footer_size + rules.footerRowGap(w) else 0;
    rules.footerChipWidths(@max(0, rules.footerRoom(w, model_w, note_w) - draft_space), chips[0..n], fitted[0..n]);
    var slots: [control_count]rules.FooterSlot = @splat(.{});
    n = 0;
    for (labels, &slots) |label, *slot| if (label != null) {
        slot.* = fitted[n];
        n += 1;
    };
    const proj_crushed = labels[ix(.project)] != null and slots[ix(.project)].label == 0;
    const comp_crushed = labels[ix(.computer)] != null and slots[ix(.computer)].label == 0;
    return .{
        .wide = wide,
        .note = note,
        .note_max = note_max,
        .note_w = note_w,
        .git_chrome = git_chrome,
        .labels = labels,
        .slots = slots,
        .need_target_row = proj_crushed or (comp_crushed and (!git_chrome or a.view.full_screen)),
    };
}

/// True when the narrow footer had to crush Folder or Computer down to a bare
/// icon, so the composer allocates an extra target-selector strip row.
pub fn needsTargetRow(c: *ui.Context, a: *const App, w: f32) bool {
    return computeFooterLayout(c, a, w, composer.chipWidth(c, a)).need_target_row;
}

fn targetSlotForBudget(c: *ui.Context, label: []const u8, budget: f32) rules.FooterSlot {
    const nat = @min(@ceil(c.text.width(label, chip_st)), chip_max_w - chip_chrome);
    const label_w = @min(nat, @max(0, budget - chip_chrome));
    if (label_w >= 24) return .{ .w = chip_chrome + label_w, .label = label_w };
    if (nat > 0 and budget >= 28) return .{ .w = 28, .label = 0 };
    return .{};
}

pub fn footer(c: *ui.Context, a: *App, k: theme.Colors, w: f32) void {
    const col = ui.div(c).column().w(w).gap(2);
    defer col.end();

    var model_w: f32 = 0;
    var lay: FooterLayout = undefined;
    {
        var r = ui.div(c).row().w(w).h(24).px(10).gap(rules.footerRowGap(w)).itemsCenter().clip();
        if (w >= rules.footer_wide_w) r = r.justifyCenter();
        defer r.end();
        model_w = composer.chip(c, a, k);
        lay = computeFooterLayout(c, a, w, model_w);
        if (lay.wide) ui.div(c).size(3, 3).rounded(1.5).bg(k.muted.alpha(0.35)).end();

        const strip = @import("view_tab_strip.zig");
        const space = a.newChatSpace();
        const note_st: ui.TextStyle = .{ .size = 11.5, .line_height = 11.5 * phi, .color = k.muted };
        {
            const slot = if (lay.wide)
                ui.div(c).row().hFull().gap(rules.footer_chip_gap).itemsCenter().clip()
            else
                ui.div(c).row().grow().w(0).hFull().gap(rules.footer_chip_gap).itemsCenter().clip();
            defer slot.end();
            modeSwitch(c, a, k, lay.slots[ix(.mode)]);
            if (lay.slots[ix(.follow)].w > 0) composer.followUpChip(c, a, k, lay.slots[ix(.follow)].label == 0);
            // Keep the execution target beside the draft, not only in the
            // titlebar. Picking another host clears an incompatible project.
            // Once crushed, both move to the second row: drawn there only.
            // In a split neither is here: the pane header has them.
            var computer: ?ui.Rect = null;
            if (!lay.need_target_row) {
                if (lay.labels[ix(.computer)]) |label| {
                    if (footerChipAt(c, k, "picker-computer", .monitor, label, lay.slots[ix(.computer)], &computer))
                        strip.open(a, .device, strip.active(a), computer);
                }
                if (lay.labels[ix(.project)]) |label| projectChip(c, a, k, label, lay.slots[ix(.project)]);
            }
            if (lay.git_chrome) if (space) |s| if (s.git) {
                if (lay.labels[ix(.checkout)]) |label| if (footerChipAt(c, k, "picker-checkout", if (a.new_checkout_local) .folder else .@"folder-with-files", label, lay.slots[ix(.checkout)], &a.view.checkout_anchor)) {
                    a.view.checkout_menu = !a.view.checkout_menu;
                    a.view.ref_menu = false;
                };
                if (lay.labels[ix(.branch)]) |label| if (footerChipAt(c, k, "picker-branch", .@"git-branch", label, lay.slots[ix(.branch)], &a.view.ref_anchor)) {
                    a.view.ref_menu = !a.view.ref_menu;
                    a.view.checkout_menu = false;
                    if (a.view.ref_menu) @import("view_menus.zig").ensureRefs(a, s);
                };
            };
        }
        if (lay.note) |text| kit.ellipsisText(c, text, note_st, lay.note_max);
        if (draft_menu.inFooter(a, w)) draft_menu.footerButton(c, a, k);
    }

    if (lay.need_target_row) {
        const strip = @import("view_tab_strip.zig");
        ui.key(c, "draft-narrow-targets");
        var row2 = ui.div(c).row().w(w).h(22).px(10).gap(6).itemsCenter().clip();
        if (lay.wide) row2 = row2.justifyCenter();
        defer row2.end();
        const room = @max(0, w - 20);
        const proj_l = lay.labels[ix(.project)];
        const comp_l = lay.labels[ix(.computer)];
        var proj_slot: rules.FooterSlot = .{};
        var comp_slot: rules.FooterSlot = .{};
        if (proj_l != null and comp_l != null) {
            const p_nat = chip_chrome + @min(@ceil(c.text.width(proj_l.?, chip_st)), chip_max_w - chip_chrome);
            const c_nat = chip_chrome + @min(@ceil(c.text.width(comp_l.?, chip_st)), chip_max_w - chip_chrome);
            const avail = @max(0, room - 6);
            if (p_nat + c_nat <= avail) {
                proj_slot = targetSlotForBudget(c, proj_l.?, p_nat);
                comp_slot = targetSlotForBudget(c, comp_l.?, c_nat);
            } else {
                const half = avail / 2;
                const p_w = if (p_nat <= half) p_nat else if (c_nat <= half) avail - c_nat else half;
                const c_w = avail - p_w;
                proj_slot = targetSlotForBudget(c, proj_l.?, p_w);
                comp_slot = targetSlotForBudget(c, comp_l.?, c_w);
            }
        } else if (proj_l) |pl| {
            proj_slot = targetSlotForBudget(c, pl, room);
        } else if (comp_l) |cl| {
            comp_slot = targetSlotForBudget(c, cl, room);
        }
        if (proj_l) |pl| {
            var row2_space: ?ui.Rect = null;
            const state = &a.view.strip;
            const hit = footerChipAt(c, k, "picker-project", .folder, pl, proj_slot, &row2_space);
            // The only Project chip: the keyboard's and the menu's anchor.
            if (row2_space) |r| a.view.space_anchor = r;
            if (hit) {
                state.footer_second = true;
                toggleSpaceMenu(a);
            }
        }
        var row2_computer: ?ui.Rect = null;
        if (comp_l) |cl| {
            if (footerChipAt(c, k, "picker-computer", .monitor, cl, comp_slot, &row2_computer))
                strip.open(a, .device, strip.active(a), row2_computer);
        }
    }
}

fn toggleSpaceMenu(a: *App) void {
    if (a.view.strip.menu == .folder and a.view.strip.footer_folder) {
        a.view.strip.menu = null;
        a.view.space_menu = false;
    } else {
        a.view.space_menu = true;
    }
    a.redraw();
}

/// The shared strip owns the project's searchable menu and panel-local
/// mutation.
fn projectChip(c: *ui.Context, a: *App, k: theme.Colors, label: []const u8, slot: rules.FooterSlot) void {
    if (footerChipAt(c, k, "picker-project", .folder, label, slot, &a.view.space_anchor)) {
        a.view.strip.footer_second = false;
        toggleSpaceMenu(a);
    }
}

pub fn checkoutLabel(local: bool) []const u8 {
    return if (local) "Current checkout" else "New worktree";
}

/// A quiet chip: an icon, its words and a chevron (`footer_chip`), keeping
/// where it was laid out for a menu to hang from. `slot` is the room it
/// was given: its words ellipsized to `slot.label`, its glyph alone at 0
/// (the words then in its tooltip), nothing at all at `slot.w` 0.
fn footerChipAt(c: *ui.Context, k: theme.Colors, key: []const u8, icon: icons.Name, label: []const u8, slot: rules.FooterSlot, anchor: ?*?ui.Rect) bool {
    if (slot.w == 0) return false;
    const glyph_only = slot.label == 0;
    ui.key(c, key);
    var b = ui.div(c).row().h(20).maxW(chip_max_w).px(8).gap(6).itemsCenter().rounded(6).hover(k.hover);
    if (glyph_only or c.text.width(label, chip_st) > slot.label) b = tip.on(b, k, .{ .text = label });
    defer b.end();
    if (anchor) |p| if (c.rects.get(c.node(b.index).id)) |r| {
        p.* = r;
    };
    const ink = if (b.hovered()) k.text else k.metadata(0.7);
    icons.icon(c, icon, 12, ink, 0);
    if (glyph_only) return b.clicked();
    var st = chip_st;
    st.color = ink;
    kit.ellipsisText(c, label, st, slot.label);
    icons.icon(c, .@"alt-arrow-down", 12, k.metadata(0.5), 0);
    return b.clicked();
}

/// Flex-wrap the native starter controls using measured titles.
fn starterChips(c: *ui.Context, a: *App, k: theme.Colors, w: f32, greeting_box: ui.Div) void {
    const label: ui.TextStyle = .{ .size = 12, .line_height = 12 * phi, .weight = theme.ui_medium_weight };
    const padding = 12;
    const glyph = 14;
    const gap = 7;
    const chrome = 2 * padding + glyph + gap;
    const hover_alpha: f32 = if (k.dark) 0.14 else 0.09;
    var shown: [starters.len]Starter = undefined;
    var widths: [starters.len]f32 = undefined;
    var n: usize = 0;
    for (starters) |s| {
        if (s.needs_project and a.newChatSpace() == null) continue;
        if (s.prompt == null and !@import("view_cua_chip.zig").showDraftStarter(a)) continue;
        shown[n] = s;
        widths[n] = @min(w, @ceil(c.text.width(s.title, label)) + chrome);
        n += 1;
    }
    const box = ui.div(c).column().w(w).gap(chip_gap).itemsCenter();
    defer box.end();
    var start: usize = 0;
    while (start < n) {
        var end = chipRowEnd(widths[0..n], start, w);
        // Avoid a single orphaned suggestion when the last two fit together.
        if (end + 1 == n and end - start >= 3 and widths[end - 1] + chip_gap + widths[end] <= w) end -= 1;
        const row = ui.div(c).row().gap(chip_gap).itemsCenter();
        defer row.end();
        for (shown[start..end], widths[start..end], 0..) |s, cw, chip_ix| {
            ui.key(c, s.title);
            const chip_enter = ui.motion.springFrame(c, .fast, .{
                .initial = .{ .opacity = 0, .y = 5, .scale = 0.98 },
                .target = .{ .opacity = 1, .y = 0, .scale = 1 },
                .delay = ui.motion.stagger(start + chip_ix, 0.022),
            });
            // Computer Use opens settings without replacing a draft.
            const enabled = s.prompt == null or welcome.canStartDraft(a);
            var b = ui.div(c).row().h(chip_h).w(cw).px(padding).gap(gap).itemsCenter().roundedFull()
                .bg(k.ink(if (k.dark) 0.05 else 0.022)).border(k.border.alpha(0.6)).borderW(1).motion(chip_enter);
            if (enabled) b = kit.pressFeedback(b.hover(k.accent.alpha(hover_alpha)).control());
            const hint = if (enabled) s.blurb else "Clear your draft or open a new chat to use this starter.";
            b = tip.on(b, k, .{ .text = hint, .delay = tip.delayFor(.content) });
            if (b.hovered()) placeStarterHint(c, a, box, greeting_box, hint);
            defer b.end();
            var st = label;
            st.color = if (enabled) k.text else k.faint;
            const icon_ink = if (enabled and b.hovered())
                theme.ensureContrast(k.accent, k.column().mix(k.accent, hover_alpha), 3)
            else
                k.muted;
            icons.icon(c, s.icon, glyph, icon_ink, 0);
            kit.ellipsisText(c, s.title, st, @max(0, cw - chrome));
            if (@import("control_behavior.zig").activate(c, b, k, s.title, enabled, false)) {
                const prompt = s.prompt orelse {
                    @import("view_settings.zig").openComputerUse(a);
                    continue;
                };
                if (s.fresh_folder) a.new_no_project = true;
                a.composer.set(prompt);
                a.view.focus_composer = true;
                a.redraw();
            }
        }
        start = end;
    }
}

/// Keep a wrapped group available as the pointer moves between choices.
/// A short pane may need the hint above both the group and the dock.
fn placeStarterHint(c: *ui.Context, a: *const App, box: ui.Div, greeting_box: ui.Div, hint: []const u8) void {
    const req = if (c.tooltip.request) |*r| r else return;
    if (!std.mem.eql(u8, req.text, hint)) return;
    const group = c.rects.get(box.id()) orelse return;
    if (group.h > chip_h) req.anchor = group;
    const opts = &req.opts;
    opts.max_width = @min(opts.max_width, group.w);
    const dock = a.view.composer_anchor orelse return;
    const inner = @max(1, opts.max_width - opts.padding.horizontal() - 2 * opts.border_width);
    const lines: f32 = @floatFromInt(c.text.wrapAttributed(hint, opts.text, &.{}, inner).len);
    const height = c.text.lineHeight(opts.text) * lines + opts.padding.vertical() + 2 * opts.border_width;
    if (group.y + group.h + height + 2 * chip_gap > dock.y) {
        // Include the dock in the area NanoUI must keep clear. Prefer
        // empty space above the illustration if the pane has room.
        const hero = c.rects.get(greeting_box.id()) orelse group;
        var keep_clear = if (hero.y >= height + 2 * chip_gap) hero else group;
        keep_clear.h = c.size.h - keep_clear.y;
        req.anchor = keep_clear;
    }
}

/// End-exclusive wrapped row; even a too-wide chip must make progress.
pub fn chipRowEnd(widths: []const f32, start: usize, available: f32) usize {
    var end = start;
    var used: f32 = 0;
    while (end < widths.len) : (end += 1) {
        const next = used + (if (end > start) chip_gap else @as(f32, 0)) + widths[end];
        if (end > start and next > available) break;
        used = next;
    }
    return end;
}
