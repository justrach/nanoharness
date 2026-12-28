//! A handoff is a new, editable prompt. No run, credentials, session ID,
//! tools or attachments are carried from the original agent.
const std = @import("std");
const App = @import("app.zig").App;
const workspace = @import("workspace.zig");
const tr = @import("transcript.zig");
const Allocator = std.mem.Allocator;

pub fn destination(ch: workspace.Chat, h: workspace.Harness) bool {
    return h.offered and h.id.len != 0 and !std.mem.eql(u8, h.id, ch.harness orelse "graff");
}

/// ListHarnesses describes this computer. Never use that list to start
/// a session on another host or fall back to an unrelated project.
pub fn available(arena: Allocator, a: *const App, ch: workspace.Chat) bool {
    if (!std.mem.eql(u8, a.selected orelse return false, ch.id)) return false;
    if (std.mem.startsWith(u8, ch.id, "ext-") or ch.parent_chat_id != null) return false;
    const device = a.device_id orelse return false;
    if (!std.mem.eql(u8, ch.device_id orelse device, device)) return false;
    if (ch.space_id) |id| {
        const project = a.findSpace(id) orelse return false;
        if (!std.mem.eql(u8, project.device_id orelse device, device)) return false;
    }
    const locator = a.external_navigation.locator(a) orelse return false;
    if (!std.meta.eql(locator, a.view.chat_menu.workspace_id orelse return false)) return false;
    for (a.harnesses.items) |h| if (destination(ch, h)) {
        var i = a.transcript.entries.items.len;
        while (i > 0) {
            i -= 1;
            const e = &a.transcript.entries.items[i];
            if (e.role != .assistant and !e.isHumanPrompt()) continue;
            for (e.parts.items) |*p| if (visibleText(arena, e, p).len > 0) return true;
        }
        break;
    };
    return false;
}

/// Match the transcript's projection of sent messages. In particular a
/// text part can contain a hidden trailer of absolute attachment paths.
fn visibleText(arena: Allocator, e: *const tr.Entry, part: *const tr.Part) []const u8 {
    if (part.kind != .text) return "";
    var text: []const u8 = part.text.items;
    if (e.role == .user) {
        const parsed = @import("attachment_refs.zig").parse(arena, text) catch return "";
        text = parsed.text;
        if (e.prompt_quotes.len != 0)
            text = (@import("app_quotes.zig").displayText(arena, text, e.prompt_quotes) catch return "") orelse return "";
    }
    return std.mem.trim(u8, text, " \r\n\t");
}

fn prefix(text: []const u8, max: usize) []const u8 {
    var end = @min(text.len, max);
    while (end > 0 and end < text.len and text[end] & 0xc0 == 0x80) end -= 1;
    return text[0..end];
}

const limit = 16 * 1024;

/// Fill from the end in chronological order. Reserve half of the available
/// space for the latest request even after a very long assistant reply.
fn prompt(arena: Allocator, buf: *[limit]u8, title: []const u8, link: []const u8, entries: []const tr.Entry) ?[]const u8 {
    const header = std.fmt.bufPrint(buf, "Continue the work in “{s}”.\n{s}", .{ prefix(title, 256), link }) catch return null;
    var start: usize = limit;
    var floor = header.len + (limit - header.len) / 2;
    var i = entries.len;
    while (i > 0) {
        i -= 1;
        const e = &entries[i];
        if (e.role != .assistant and !e.isHumanPrompt()) continue;
        const label = if (e.role == .user) "\n\nUser\n" else "\n\nAssistant\n";
        var j = e.parts.items.len;
        while (j > 0) {
            j -= 1;
            const text = visibleText(arena, e, &e.parts.items[j]);
            if (text.len == 0) continue;
            if (e.role == .user) floor = header.len;
            const ellipsis = "…";
            if (start - floor <= label.len + ellipsis.len) break;
            const room = start - floor - label.len;
            const clipped = text.len > room;
            const body = if (clipped) prefix(text, room - ellipsis.len) else text;
            if (clipped) {
                start -= ellipsis.len;
                @memcpy(buf[start..][0..ellipsis.len], ellipsis);
            }
            start -= body.len;
            @memcpy(buf[start..][0..body.len], body);
            start -= label.len;
            @memcpy(buf[start..][0..label.len], label);
        }
        if (start - header.len < 16) break;
    }
    if (start == limit) return null;
    std.mem.copyForwards(u8, buf[header.len..][0 .. limit - start], buf[start..]);
    return buf[0 .. header.len + limit - start];
}

pub fn prepare(arena: Allocator, a: *App, ch: workspace.Chat, h: workspace.Harness) void {
    if (!destination(ch, h) or !available(arena, a, ch))
        return a.setNotice("This conversation or agent changed. Reopen the conversation menu.");
    var url: [512]u8 = undefined;
    const link = a.external_navigation.conversationLink(&url, a, ch.id) orelse
        return a.setNotice("Couldn’t link this conversation. Copy the text into a new session instead.");
    var buf: [limit]u8 = undefined;
    const draft = prompt(arena, &buf, ch.title orelse "Untitled session", link, a.transcript.entries.items) orelse
        return a.setNotice("There’s no conversation text to continue yet.");
    const previous = a.tabs.items.items.len;
    a.newTab();
    if (a.tabs.items.items.len == previous or a.selected != null)
        return a.setNotice("Couldn’t open a new tab. Close an unused tab and try again.");
    const agent = @import("app_agent.zig");
    agent.setChatMode(a, false);
    agent.setDraftHarness(a, h.id, .once);
    if (!std.mem.eql(u8, a.target().harness, h.id))
        return a.setNotice("Couldn’t select that agent. Choose an agent in the new tab.");
    a.composer.set(draft);
    a.redraw();
}
