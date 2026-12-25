//! A pending question borrows the composer. Answers, picks and page position
//! belong to the (chat, request), not the globally selected chat or its frame.
const std = @import("std");
const tr = @import("transcript.zig");
const requests = @import("requests.zig");
const rpc = @import("rpc.zig");
const Wizard = @import("wizard.zig").Wizard;
const Entry = @import("question_drafts.zig").Entry;
const App = @import("app.zig").App;
const outcome = @import("question_outcome.zig");

/// An agent asking for permission: one question, headed "Approve tool",
/// "Approve command", "Approve file change" or "Permission", whose options
/// are exactly Yes and No, in either order. It is answered on its card and
/// never borrows the message box.
pub fn isApproval(questions: []const tr.Question) bool {
    if (questions.len != 1) return false;
    const q = questions[0];
    if (q.mcp_proposal != null or q.options.len != 2) return false;
    const eql = std.mem.eql;
    const no: usize = if (eql(u8, q.options[0], "Yes")) 1 else 0;
    if (!eql(u8, q.options[1 - no], "Yes") or !eql(u8, q.options[no], "No")) return false;
    for ([_][]const u8{ "Approve tool", "Approve command", "Approve file change", "Permission" }) |header| {
        if (eql(u8, q.header, header)) return true;
    }
    return false;
}

/// What an approval's card says: a plain sentence, and the command or path
/// it is about, empty when the sentence is all there is.
pub const Ask = struct { sentence: []const u8, subject: []const u8 = "" };

/// Reads the text of an approval. A request that arrives as JSON becomes a
/// sentence and its subject; text that can't be read is the sentence, whole
/// and as it was sent. What would hide or reorder any of it is written out
/// (`shownCommand`).
pub fn approvalAsk(arena: std.mem.Allocator, text: []const u8) Ask {
    const read = if (std.mem.startsWith(u8, text, json_ask)) jsonAsk(arena, text[json_ask.len..]) else sentenceAsk(arena, text);
    const ask: Ask = read orelse .{ .sentence = text };
    return .{ .sentence = writtenOut(arena, ask.sentence), .subject = writtenOut(arena, ask.subject) };
}

fn writtenOut(arena: std.mem.Allocator, text: []const u8) []const u8 {
    return @import("mcp_app_policy.zig").shownCommand(arena, text) catch "(not shown)";
}

/// The words crates/harness/src/opencode puts before a permission's JSON.
const json_ask = "Allow this OpenCode request once? ";

/// A permission as OpenCode sends it: `action` and `resources`, or
/// `permission` and `patterns` from older releases. Null when it is neither,
/// and when it names nothing though there should be something to say.
fn jsonAsk(arena: std.mem.Allocator, text: []const u8) ?Ask {
    const Value = std.json.Value;
    const root = std.json.parseFromSliceLeaky(Value, arena, text, .{}) catch return null;
    if (root != .object) return null;
    const kind = root.object.get("action") orelse root.object.get("permission") orelse return null;
    const about = root.object.get("resources") orelse root.object.get("patterns") orelse return null;
    if (kind != .string or about != .array) return null;
    var subject: std.ArrayList(u8) = .empty;
    for (about.array.items) |item| {
        if (item != .string) return null;
        const part = std.mem.trim(u8, item.string, " \t\r\n");
        if (part.len == 0) continue;
        if (subject.items.len > 0) subject.append(arena, '\n') catch return null;
        subject.appendSlice(arena, part) catch return null;
    }
    // "*" alone is how a tool without paths of its own names nothing. Beside
    // a path it is everything, and is said.
    if (std.mem.eql(u8, subject.items, "*")) subject.clearRetainingCapacity();
    const verbs = std.StaticStringMap([]const u8).initComptime(.{
        .{ "bash", "The agent wants to run" },
        .{ "shell", "The agent wants to run" },
        .{ "read", "The agent wants to read" },
        .{ "edit", "The agent wants to change" },
        .{ "write", "The agent wants to change" },
        .{ "patch", "The agent wants to change" },
        .{ "webfetch", "The agent wants to open" },
        .{ "websearch", "The agent wants to search the web for" },
        .{ "external_directory", "The agent wants to use a folder outside the project" },
    });
    const verb = verbs.get(kind.string);
    if (subject.items.len == 0) {
        const details = root.object.get("metadata") orelse .null;
        if (verb != null or (details == .object and details.object.count() > 0)) return null;
    }
    return .{ .sentence = verb orelse kindSentence(arena, kind.string), .subject = subject.items };
}

/// A kind of permission without words of its own, by the name it was sent
/// under: as words when it is made of plain ones, else as it is.
fn kindSentence(arena: std.mem.Allocator, kind: []const u8) []const u8 {
    const plain = "The agent asks for permission";
    const name = arena.dupe(u8, cutText(arena, std.mem.trim(u8, kind, " \t\r\n"), 80)) catch return plain;
    if (name.len == 0) return plain;
    const words = for (name) |ch| switch (ch) {
        'a'...'z', 'A'...'Z', '0'...'9', '_', '-', '.', ' ' => {},
        else => break false,
    } else true;
    if (words) for (name) |*ch| switch (ch.*) {
        '_', '-', '.' => ch.* = ' ',
        else => {},
    };
    return std.fmt.allocPrint(arena, plain ++ ": {s}", .{name}) catch plain;
}

/// The sentences this app's adapters write ("… wants to run `make`. Allow
/// it?"), split into who wants what and the command or path.
fn sentenceAsk(arena: std.mem.Allocator, text: []const u8) ?Ask {
    const tail = ". Allow it?";
    if (!std.mem.endsWith(u8, text, tail)) return null;
    const body = text[0 .. text.len - tail.len];
    const mark = " wants to ";
    const at = std.mem.indexOf(u8, body, mark) orelse return null;
    const who = body[0..at];
    const what = body[at + mark.len ..];
    if (who.len == 0 or who.len > 40) return null;
    if (after(what, "run: ", "")) |x| return titled(arena, who, x);
    if (after(what, "run `", "`")) |x| return named(arena, who, "run", x);
    if (!std.mem.eql(u8, what, "modify files")) if (after(what, "modify ", "")) |x| return named(arena, who, "change", x);
    const use = after(what, "use ", "`") orelse return null;
    const split = std.mem.indexOf(u8, use, " on `") orelse return null;
    const tool = use[0..split];
    const x = std.mem.trim(u8, use[split + " on `".len ..], " \t\r\n");
    if (x.len == 0 or tool.len == 0 or tool.len > 80) return null;
    if (std.mem.eql(u8, tool, "Bash")) return named(arena, who, "run", x);
    if (std.mem.eql(u8, tool, "Write") or std.mem.eql(u8, tool, "Edit")) return named(arena, who, "change", x);
    const verb = std.fmt.allocPrint(arena, "use {s} on", .{tool}) catch return null;
    return named(arena, who, verb, x);
}

/// The title an agent that speaks ACP gives the thing it asks about: the
/// command itself, or graff's words for it (`gateTool`, src/agent_tool_gate.zig
/// in its repository).
fn titled(arena: std.mem.Allocator, who: []const u8, sent: []const u8) ?Ask {
    const title = codeSpan(arena, sent) orelse sent;
    const graffs = [_]struct { lead: []const u8, verb: []const u8 }{
        .{ .lead = "run: ", .verb = "run" },
        .{ .lead = "DESTRUCTIVE git — run: ", .verb = "run a git command that can lose work" },
        // Only the first line of it, and at most 80 characters.
        .{ .lead = "run python: ", .verb = "run Python that starts with" },
        .{ .lead = "edit_file ", .verb = "change" },
        .{ .lead = "write_file ", .verb = "change" },
        .{ .lead = "call MCP tool ", .verb = "use" },
    };
    for (graffs) |g| if (after(title, g.lead, "")) |x| return named(arena, who, g.verb, x);
    if (std.mem.eql(u8, title, "run python REPL")) return named(arena, who, "run Python", "");
    return named(arena, who, "run", title);
}

/// The command in a title sent as one Markdown code span, as the engine
/// reads such a title (`unwrap_command_title`, crates/harness/src/acp).
/// Null when it is anything else: two spans are not one command.
fn codeSpan(arena: std.mem.Allocator, title: []const u8) ?[]const u8 {
    const inner = after(title, "`", "`") orelse return null;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (i < inner.len) : (i += 1) {
        if (inner[i] == '`') return null;
        if (inner[i] == '\\' and i + 1 < inner.len and inner[i + 1] == '`') i += 1;
        out.append(arena, inner[i]) catch return null;
    }
    return out.items;
}

/// What `text` holds between `lead` and `end`, unless that is nothing.
fn after(text: []const u8, lead: []const u8, end: []const u8) ?[]const u8 {
    if (text.len < lead.len + end.len or !std.mem.startsWith(u8, text, lead) or !std.mem.endsWith(u8, text, end)) return null;
    const inner = std.mem.trim(u8, text[lead.len .. text.len - end.len], " \t\r\n");
    return if (inner.len > 0) inner else null;
}

fn named(arena: std.mem.Allocator, who: []const u8, verb: []const u8, subject: []const u8) ?Ask {
    const sentence = std.fmt.allocPrint(arena, "{s} wants to {s}", .{ who, verb }) catch return null;
    return .{ .sentence = sentence, .subject = subject };
}

/// `text` in at most `max` bytes, cut between two characters with "…".
pub fn cutText(arena: std.mem.Allocator, text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    const more = "…";
    var end = max -| more.len;
    while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
    return std.mem.concat(arena, u8, &.{ text[0..end], more }) catch text[0..end];
}

/// Later assistant status messages do not resolve an earlier input. Only a
/// resolved transcript part does that; a submitted answer waits on the host.
pub fn latestInput(a: *const App) ?*const tr.Part {
    return latestIn(&a.transcript);
}

fn latestIn(transcript: *const tr.Transcript) ?*const tr.Part {
    const entries = transcript.entries.items;
    var i = entries.len;
    while (i > 0) {
        i -= 1;
        const e = &entries[i];
        if (e.role != .assistant) continue;
        var j = e.parts.items.len;
        while (j > 0) {
            j -= 1;
            const p = &e.parts.items[j];
            if (p.kind == .input and p.questions.len > 0) return p;
        }
    }
    return null;
}

pub fn pendingInput(a: *const App) ?*const tr.Part {
    const chat = a.selected orelse return null;
    const p = latestInput(a) orelse return null;
    // A newer question supersedes older ones, even once it resolves.
    if (p.resolved) return null;
    if (a.question_drafts.find(chat, p.request_id)) |saved| if (saved.phase != .draft) return null;
    return p;
}

/// The approval waiting in `chat`, whose transcript this is. An answer on
/// its way takes it down, until that answer is known to have failed.
pub fn approvalIn(a: *const App, chat: []const u8, transcript: *const tr.Transcript) ?*const tr.Part {
    const p = latestIn(transcript) orelse return null;
    if (p.resolved or !isApproval(p.questions)) return null;
    if (a.question_drafts.find(chat, p.request_id)) |saved| if (saved.phase != .draft) return null;
    return p;
}

/// The approval waiting in the open chat.
pub fn approval(a: *const App) ?*const tr.Part {
    return approvalIn(a, a.selected orelse return null, &a.transcript);
}

/// Selection identifies the transcript, not keyboard ownership: a host or
/// files pane can be active while the selected chat remains on screen.
pub fn ownsActivePane(a: *const App) bool {
    if (a.selected == null or a.view.settings_open or a.view.write_open or a.bots.page != .none) return false;
    const pane = if (a.tabs.layout()) |s| s.focus else 0;
    const strip = @import("view_tab_strip.zig");
    const owner: strip.Panel = .{ .chat = pane };
    // A panel that has closed no longer has the focus it was left with.
    const closed = switch (a.view.strip.focused) {
        .chat => false,
        .host => !strip.hasHost(a),
        .files => !strip.hasFiles(a),
    };
    if (!closed and !strip.same(a.view.strip.focused, owner)) return false;
    if (a.view.strip.expanded) |expanded| if (!@import("view_tab_strip.zig").same(expanded, owner)) return false;
    return true;
}

/// Durable attention for rows (and panel tabs), even after session status
/// freshness expires. Never select the chat just to discover its question.
pub fn needsInput(a: *const App, chat: []const u8) bool {
    if (a.selected) |id| if (std.mem.eql(u8, id, chat)) return pendingInput(a) != null;
    for (a.peers.items) |*peer| {
        if (!std.mem.eql(u8, peer.id, chat)) continue;
        if (latestIn(&peer.transcript)) |p| {
            if (p.resolved) return false;
            if (a.question_drafts.find(chat, p.request_id)) |saved| return saved.phase == .draft;
            return true;
        }
        break;
    }
    for (a.question_drafts.entries.items) |saved| {
        if (std.mem.eql(u8, saved.chat, chat) and saved.phase == .draft and saved.wizard != null) return true;
    }
    return false;
}

/// Opens or closes the wizard as questions come and go; each frame. Queue
/// editing has exclusive ownership of the composer until its lease finishes.
pub fn syncWizard(a: *App) void {
    freeRetired(a);
    a.question_drafts.reconcile(a);
    if (a.queue_edit != null) return;
    const pending = pendingInput(a);
    if (a.wizard) |*w| {
        if (pending != null and std.mem.eql(u8, pending.?.request_id, w.request_id)) {
            // Retain the exact answer, page, picks and attachments while
            // another surface owns input, but never advance it offscreen.
            if (!ownsActivePane(a)) w.advance_at = null;
            return;
        }
        closeWizard(a);
    }
    if (!ownsActivePane(a)) return;
    const p = pending orelse return;
    // Its card (view_approval.zig) leaves the message box alone.
    if (isApproval(p.questions)) return;
    const chat = a.selected orelse return;
    const saved = a.question_drafts.find(chat, p.request_id);
    const w = if (saved != null and saved.?.wizard != null) blk: {
        const w = saved.?.wizard.?;
        saved.?.wizard = null;
        break :blk w;
    } else Wizard.init(a.gpa, p.request_id, p.questions) catch return;
    a.draft_stash.clearRetainingCapacity();
    a.draft_stash.appendSlice(a.gpa, a.prompt_nav.draftOf(a.composer.text())) catch {};
    a.prompt_nav.retire(a);
    a.composer.set(w.typed[w.page].items);
    a.wizard = w;
    // Why it is open again, if that came while another chat was in front.
    if (saved) |entry| if (entry.note) |why| {
        a.setNotice(why);
        entry.setNote(null);
    };
    if (saved) |entry| if (entry.attachment_paths.items.len > 0) {
        @import("app_attachments.zig").restore(a, a.composer.text(), entry.attachment_paths.items) catch {
            a.setNotice("Couldn't restore the answer attachments; your answer is still available");
            return;
        };
        entry.clearAttachments();
    };
}

/// Close after resolution; question strings can still be borrowed by the
/// current UI frame and are retired on the next tick.
fn closeWizard(a: *App) void {
    freeRetired(a);
    a.retired_wizard = a.wizard;
    a.wizard = null;
    restorePrompt(a);
}

fn restorePrompt(a: *App) void {
    a.composer.set(a.draft_stash.items);
    a.draft_stash.clearRetainingCapacity();
}

/// Hand the composer to navigation or a queue editor without retiring the
/// unfinished answer. Disarm auto-advance while the question is offscreen.
pub fn suspendQuestion(a: *App) void {
    const w = if (a.wizard) |*w| w else return;
    const chat = a.selected orelse return;
    const saved = a.question_drafts.ensure(a, chat, w.request_id) catch return;
    saveTyped(a, w);
    w.advance_at = null;
    saved.retireWizard();
    saved.wizard = a.wizard;
    a.wizard = null;
    restorePrompt(a);
}

fn saveTyped(a: *App, w: *Wizard) void {
    w.typed[w.page].clearRetainingCapacity();
    w.typed[w.page].appendSlice(a.gpa, a.composer.text()) catch {};
}

fn turnPage(a: *App, w: *Wizard, to: usize) void {
    saveTyped(a, w);
    w.page = to;
    w.advance_at = null;
    a.composer.set(w.typed[to].items);
    a.redraw();
}

pub fn pick(a: *App, option: usize) void {
    if (a.wizard) |*w| w.pick(option, a.now);
    a.redraw();
}

pub fn advance(a: *App) void {
    const w = if (a.wizard) |*w| w else return;
    saveTyped(a, w);
    if (!w.canAdvance()) return;
    if (w.last()) return submit(a);
    turnPage(a, w, w.page + 1);
}

pub fn back(a: *App) void {
    const w = if (a.wizard) |*w| w else return;
    if (w.page == 0) return;
    turnPage(a, w, w.page - 1);
}

pub fn tick(a: *App, now: f64) ?f64 {
    // A resolved or superseding input wins over any deadline in the same
    // UI turn: retire those drafts before deciding anything (#241).
    a.question_drafts.reconcile(a);
    var next: ?f64 = null;
    for (a.question_drafts.entries.items) |saved| {
        if (saved.phase == .draft) continue;
        const step = outcome.decide(.{
            .phase = if (saved.phase == .in_flight) .in_flight else .answered,
            .since = saved.since,
            .now = now,
            .has_command = saved.command != null,
            .reports = saved.reports,
            .outcome = saved.outcome,
            .said = saved.said,
        });
        if (step.next) |at| next = if (next) |old| @min(old, at) else at;
        const here = if (a.selected) |chat| std.mem.eql(u8, chat, saved.chat) else false;
        // Words belong to the chat on screen. Another chat's waiting notice
        // is said once it is selected again; never in this composer.
        // Why an approval is open again is said on its card, whose chat may
        // be in another pane. Another chat's question keeps it (`syncWizard`).
        if (step.say) |notice| if (saved.approval and step.reopen) {
            var buf: [200]u8 = undefined;
            saved.setNote(outcome.approvalText(&buf, notice, saved.resolution));
        } else if (here) {
            saved.said = notice;
            var buf: [200]u8 = undefined;
            const words = outcome.text(&buf, notice, saved.kind, saved.resolution);
            if (outcome.calm(notice)) a.setCalmNotice(words) else a.setNotice(words);
            a.redraw();
        } else if (step.reopen) {
            var buf: [200]u8 = undefined;
            saved.setNote(outcome.text(&buf, notice, saved.kind, saved.resolution));
        };
        if (step.reopen) {
            // Cancel the old handler before reusing its entry.
            if (saved.call) |id| a.engine.cancel(id);
            saved.call = null;
            saved.phase = .draft;
            saved.clearCommand();
            a.redraw();
        }
    }
    syncWizard(a);
    const w = if (a.wizard) |*w| w else return next;
    if (!ownsActivePane(a)) return next;
    const at = w.advance_at orelse return next;
    if (now < at) return if (next) |old| @min(old, at) else at;
    w.advance_at = null;
    advance(a);
    return next;
}

/// The `WatchQueue` frame of a chat on screen: the host's outcomes for its
/// answers and dismissals (protocol/desktop/question-outcomes.json).
pub fn onQueueFrame(a: *App, chat: []const u8, frame: std.json.Value) void {
    a.question_drafts.observe(a, chat, frame);
    a.redraw();
}

fn submit(a: *App) void {
    const chat = a.selected orelse return;
    const w = if (a.wizard) |*w| w else return;
    var arena: std.heap.ArenaAllocator = .init(a.gpa);
    defer arena.deinit();
    const answers = w.answers(arena.allocator()) catch return;
    const attachments = @import("app_attachments.zig");
    const trailer = attachments.prompt(a, "") catch {
        a.setNotice("Wait for the answer attachments to finish uploading before submitting");
        return;
    };
    defer if (trailer) |text| a.gpa.free(text);
    if (trailer) |text| if (answers.len > 0) {
        const last = &answers[answers.len - 1];
        const labels = arena.allocator().alloc([]const u8, last.labels.len + 1) catch return;
        @memcpy(labels[0..last.labels.len], last.labels);
        labels[last.labels.len] = text;
        last.labels = labels;
    };
    const saved = a.question_drafts.ensure(a, chat, w.request_id) catch return;
    captureAttachments(a, saved) catch return;
    suspendQuestion(a);
    // Only committed references ride the command. Failed or unacknowledged
    // delivery keeps those refs in the request-owned recovery entry.
    attachments.clear(a);
    send(a, saved, .answer);
    const req = requests.respondInput(saved.chat, saved.request, answers);
    saved.call = a.engine.call(req.method, req.params, .of(Entry, saved, onAnswered));
    a.redraw();
}

/// A fresh command for this (chat, request): forget the last one's outcome.
fn send(a: *App, saved: *Entry, kind: outcome.Kind) void {
    saved.clearCommand();
    saved.setNote(null);
    saved.kind = kind;
    saved.phase = .in_flight;
    saved.since = a.now;
}

fn captureAttachments(a: *App, saved: *Entry) !void {
    var paths: std.ArrayList([]u8) = .empty;
    errdefer {
        for (paths.items) |path| a.gpa.free(path);
        paths.deinit(a.gpa);
    }
    for (a.attachments.items.items) |item| if (item.active(a)) {
        const path = try a.gpa.dupe(u8, item.path orelse continue);
        paths.append(a.gpa, path) catch |err| {
            a.gpa.free(path);
            return err;
        };
    };
    saved.clearAttachments();
    saved.attachment_paths = paths;
}

/// Dismiss follows the same outcome rules as answering. A transport failure
/// or a host refusal leaves the original question available.
pub fn dismiss(a: *App) void {
    const chat = a.selected orelse return;
    const w = a.wizard orelse return;
    const saved = a.question_drafts.ensure(a, chat, w.request_id) catch return;
    suspendQuestion(a);
    send(a, saved, .dismiss);
    const req = requests.dismissInput(saved.chat, saved.request);
    saved.call = a.engine.call(req.method, req.params, .of(Entry, saved, onAnswered));
    a.redraw();
}

fn onAnswered(saved: *Entry, _: u64, reply: rpc.Reply) void {
    const a = saved.app;
    switch (reply) {
        .ok => |value| {
            saved.phase = .answered;
            saved.call = null;
            // The engine queued the command; that is not the host applying
            // it. Wait for the host's outcome for this command id (#241).
            saved.since = a.now;
            const id = if (value == .object) value.object.get("commandId") else null;
            if (id) |v| if (v == .string and v.string.len > 0) {
                saved.command = a.gpa.dupe(u8, v.string) catch null;
            };
            // Its outcome can be in a frame that came before this reply.
            if (a.question_drafts.frameFor(saved.chat)) |frame| saved.observe(frame);
        },
        .err => |err| {
            saved.phase = .draft;
            saved.call = null;
            saved.clearCommand();
            // An approval's card says it, wherever its chat is on screen.
            if (saved.approval) {
                const words = std.fmt.allocPrint(a.gpa, "Couldn't send your answer: {s}", .{err}) catch null;
                defer if (words) |text| a.gpa.free(text);
                saved.setNote(words orelse "Couldn't send your answer");
                return a.redraw();
            }
            // A late failure is owned by the old chat. Never replace the
            // answer or composer of the newly selected conversation.
            if (a.selected) |chat| if (std.mem.eql(u8, chat, saved.chat)) {
                a.setNotice(err);
                syncWizard(a);
            };
        },
        else => return,
    }
    a.redraw();
}

fn freeRetired(a: *App) void {
    if (a.retired_wizard) |*w| w.retire(a);
    a.retired_wizard = null;
}

pub fn deinit(a: *App) void {
    if (a.wizard) |*w| w.deinit();
    if (a.retired_wizard) |*w| w.deinit();
    a.retired_wizard = null;
    a.question_drafts.deinit(a.gpa);
    a.draft_stash.deinit(a.gpa);
}

/// The approval card's answer (view_approval.zig) to `p`, which waits in
/// `chat`, through the same acknowledgement path as `submit`. Never a
/// dismissal, which would stop the turn, and never the message box's text.
pub fn answerApproval(a: *App, chat: []const u8, p: *const tr.Part, allow: bool) void {
    if (p.resolved or !isApproval(p.questions)) return;
    const saved = a.question_drafts.ensure(a, chat, p.request_id) catch return;
    if (saved.phase != .draft) return;
    saved.approval = true;
    const answers = [_]@import("wizard.zig").Answer{.{ .questionId = p.questions[0].id, .labels = &.{if (allow) "Yes" else "No"} }};
    send(a, saved, .answer);
    const req = requests.respondInput(saved.chat, saved.request, &answers);
    saved.call = a.engine.call(req.method, req.params, .of(Entry, saved, onAnswered));
    a.redraw();
}

/// Why the last answer to an approval didn't get through, for its card.
pub fn approvalNote(a: *const App, chat: []const u8, request: []const u8) ?[]const u8 {
    const saved = a.question_drafts.find(chat, request) orelse return null;
    return saved.note;
}

/// The proposal card's answer (view_question.zig `proposal`): exactly
/// `label`, "Add" or "Don't add" (protocol/desktop/mcp-propose.json
/// `answers`), for the card's question, through the same acknowledgement
/// path as `submit`. Never a dismissal, which would stop the turn, and never
/// the composer's text or attachments: they belong to the draft underneath.
pub fn answerProposal(a: *App, label: []const u8) void {
    const chat = a.selected orelse return;
    const w = if (a.wizard) |*w| w else return;
    const q = w.question();
    if (q.mcp_proposal == null) return;
    const saved = a.question_drafts.ensure(a, chat, w.request_id) catch return;
    const answers = [_]@import("wizard.zig").Answer{.{ .questionId = q.id, .labels = &.{label} }};
    suspendQuestion(a);
    // An answer like `submit`'s: it waits on the host's outcome (#241).
    send(a, saved, .answer);
    const req = requests.respondInput(saved.chat, saved.request, &answers);
    saved.call = a.engine.call(req.method, req.params, .of(Entry, saved, onAnswered));
    a.redraw();
}
