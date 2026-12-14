//! A failed run's sign-in recovery driven as a person would, headlessly
//! (nanoui's Tester), on made-up chats and transcripts and no engine: the
//! error chip's "Log in" (`sign_in_for_chat`), the in-chat ChatGPT
//! reconnect card's steps (`render_reauth`), and a relayed sign-in caught
//! on the loopback.
const std = @import("std");
const nanoui = @import("nanoui");
const ui = nanoui.ui;
const App = @import("app.zig").App;
const rr = @import("reauth_recovery.zig");
const driver = @import("app_reauth.zig");
const accounts_page = @import("view_settings_accounts.zig");

const testing = std.testing;

const chats =
    \\[{"id":"claude-here","deviceId":"here","title":"Tidy the notes","archived":false,"lastMessageAt":"2026-10-03T00:00:00Z",
    \\  "config":{"harness":"claude-code","model":"sonnet","reasoning":null,"modelOptions":{},"sandbox":"workspace-write"}},
    \\ {"id":"codex-away","deviceId":"away","title":"Sketch a flow","archived":false,"lastMessageAt":"2026-10-02T00:00:00Z",
    \\  "config":{"harness":"codex","model":"gpt-5","reasoning":null,"modelOptions":{},"sandbox":"workspace-write"}},
    \\ {"id":"graff-here","deviceId":"here","title":"Plan the week","archived":false,"lastMessageAt":"2026-10-01T00:00:00Z",
    \\  "config":{"harness":"graff","model":"chatgpt/gpt-5","reasoning":null,"modelOptions":{},"sandbox":"workspace-write"}},
    \\ {"id":"orphan","title":"Unowned","archived":false,"lastMessageAt":"2026-09-30T00:00:00Z",
    \\  "config":{"harness":"codex","model":null,"reasoning":null,"modelOptions":{},"sandbox":"workspace-write"}}]
;

const devices =
    \\[{"id":"here","name":"Studio","platform":"macos"},{"id":"away","name":"Field laptop","platform":"macos"}]
;

const Harness = struct {
    a: App,
    t: ui.Tester,

    fn init(h: *Harness) !void {
        @import("theme.zig").registerFonts();
        h.a = .init(testing.allocator, testing.io, 1);
        h.a.dark = true;
        h.a.device_id = try testing.allocator.dupe(u8, "here");
        try replace(&h.a.chats, chats);
        try replace(&h.a.devices, devices);
        try h.t.init(testing.allocator, .init(&h.a, @import("view.zig").view), .{ .width = 1200, .height = 780, .dark = true, .theme = @import("theme.zig").ui(true) });
        h.t.settle(1);
    }

    fn deinit(h: *Harness) void {
        h.t.deinit();
        h.a.deinit();
    }

    /// Opens `chat` with `entries` as its transcript.
    fn show(h: *Harness, chat: []const u8, entries: []const u8) !void {
        h.a.openChat(chat, null);
        var buf: [4096]u8 = undefined;
        const frame = try std.fmt.bufPrint(&buf, "{{\"reset\":{s}}}", .{entries});
        var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        try h.a.transcript.apply(parsed.value);
        h.t.settle(1);
    }

    /// `NANO_SNAP_DIR=dir zig build test` saves what the test saw.
    fn snap(h: *Harness, name: []const u8) void {
        const dir = std.c.getenv("NANO_SNAP_DIR") orelse return;
        var buf: [1024]u8 = undefined;
        const path = std.fmt.bufPrint(&buf, "{s}/{s}.png", .{ std.mem.span(dir), name }) catch return;
        h.t.screenshot(path) catch {};
    }

    fn expectText(h: *Harness, want: []const u8) !void {
        if (!h.t.containsText(want)) std.debug.print("missing: {s}\n", .{want});
        try testing.expect(h.t.containsText(want));
    }
};

fn replace(list: anytype, text: []const u8) !void {
    var parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
    defer parsed.deinit();
    try list.replace(parsed.value);
}

/// A user's prompt, then the agent's reply that failed with `error_part`.
fn failed(comptime error_part: []const u8) []const u8 {
    return
    \\[{"id":"u1","role":"user","parts":[{"kind":"text","id":"t","text":"Summarise the release notes."}]},
    \\ {"id":"a1","role":"assistant","status":"complete","parts":[
    ++ error_part ++ "]}]";
}

/// `failed`, then the person's next message.
fn movedOn(comptime error_part: []const u8) []const u8 {
    const f = comptime failed(error_part);
    return f[0 .. f.len - 1] ++
        \\,{"id":"u2","role":"user","parts":[{"kind":"text","id":"t","text":"Carry on another way."}]}]
    ;
}

test "restart notices: historical update error parts are neutral while failures stay errors" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", failed(
        \\{"kind":"error","id":"e","message":"Harness updated to v0.2.190 — picking this run back up"}
    ));
    h.snap("restart-update-before-or-after");
    try h.expectText("Update");
    try testing.expect(!h.t.hasText("Error"));
    try testing.expect(!h.t.hasText("Log in"));
    try h.show("graff-here", failed(
        \\{"kind":"error","id":"e","message":"Harness restarted — picking this run back up"}
    ));
    try h.expectText("Restart");
    try testing.expect(!h.t.hasText("Error"));
    try h.show("graff-here", failed(
        \\{"kind":"error","id":"e","message":"Harness restarted — answer the question to pick this run back up"}
    ));
    try h.expectText("Restart");
    try testing.expect(!h.t.hasText("Error"));
    try h.show("graff-here", failed(
        \\{"kind":"error","id":"e","message":"Run interrupted by engine restart"}
    ));
    try h.expectText("Error");
    h.snap("restart-not-resumed");
}

const signed_out = failed(
    \\{"kind":"error","id":"e","message":"Claude Code isn't signed in.\nUse Settings → Agents → Sign in."}
);

test "an error signing in fixes reads Signed out, with Log in; Log in opens Accounts with that agent's sign-in started" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("claude-here", signed_out);
    try h.expectText("Signed out");
    try h.expectText("Log in");
    // One line, as the GPUI chip shows it.
    try h.expectText("Claude Code isn't signed in. Use Settings → Agents → Sign in.");
    try testing.expect(!h.t.hasText("Error"));
    h.snap("error-sign-in");
    // The engine's reply to StartAgentLogin, as a scene gives it.
    accounts_page.scene_accounts =
        \\{"loginStart":{"loginId":"l1","url":"https://claude.example/oauth/authorize?state=demo","mode":"paste-code"}}
    ;
    defer accounts_page.scene_accounts = null;
    try h.t.clickText("Log in");
    h.t.settle(1);
    try testing.expect(h.a.view.settings_open);
    try testing.expectEqual(@import("settings.zig").Section.agents, h.a.settings.section);
    // This computer's logins, and Claude Code's Add account under way.
    try testing.expect(h.a.view.accounts.target == null);
    const flow = h.a.view.accounts.login.flow orelse return error.NoSignIn;
    try testing.expectEqual(@import("accounts.zig").Harness.claude_code, flow.harness);
    try h.expectText("Add Claude account");
    h.snap("error-sign-in-accounts");
}

test "a remote chat's Log in shows its computer's logins; a graff chat's, this one's, with nothing guessed" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("codex-away", failed(
        \\{"kind":"error","id":"e","message":"Request failed (401) Unauthorized"}
    ));
    try h.expectText("Signed out");
    try h.t.clickText("Log in");
    h.t.settle(1);
    // Codex's sign-in started on the chat's computer; no engine here, so
    // the page says so.
    try testing.expectEqualStrings("away", h.a.view.accounts.target.?);
    try testing.expectEqualStrings("Engine not connected", h.a.view.accounts.notice.items);
    try testing.expect(h.a.view.accounts.login.flow == null);
    // graff's own sign-ins are listed on the page; none is started.
    @import("view_settings.zig").close(&h.a);
    try h.show("graff-here", failed(
        \\{"kind":"error","id":"e","message":"You've hit your usage limit. Upgrade to Pro or try again later."}
    ));
    try h.expectText("Limit reached");
    try h.t.clickText("Log in");
    h.t.settle(1);
    try testing.expect(h.a.view.accounts.target == null);
    try testing.expectEqualStrings("", h.a.view.accounts.notice.items);
    try testing.expect(h.a.view.accounts.login.flow == null);
}

test "a chat with no known computer: Log in opens nothing and says why" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("orphan", signed_out);
    try h.t.clickText("Log in");
    h.t.settle(1);
    try testing.expect(!h.a.view.settings_open);
    try testing.expectEqualStrings(driver.host_unavailable, h.a.noticeText().?);
}

test "an error signing in doesn't fix keeps its plain chip, with no Log in" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    inline for (.{
        failed(
            \\{"kind":"error","id":"e","message":"Claude is overloaded right now — try again shortly."}
        ),
        failed(
            \\{"kind":"error","id":"e","message":"Your Codegraff credit is used up. Add credit and try again."}
        ),
        failed(
            \\{"kind":"error","id":"e","message":"ChatGPT plan usage limit reached for this period."}
        ),
    }) |t| {
        try h.show("claude-here", t);
        try testing.expect(h.t.hasText("Error"));
        try testing.expect(!h.t.hasText("Log in"));
    }
}

const closed_message = "The connection closed before the response finished.";
const long_message = "The server could not finish importing the reading list. The final chapter “Café by the sea” is missing from this edition.";

fn feedbackTurn(comptime message: []const u8) []const u8 {
    return failed("{\"kind\":\"error\",\"id\":\"e\",\"message\":\"" ++ message ++ "\"}");
}

fn feedbackText(t: *ui.Tester, text: []const u8) !u32 {
    for (t.ctx.nodes.items, 0..) |node, i| {
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, text)) return @intCast(i);
    }
    return error.FeedbackTextMissing;
}

fn feedbackButton(t: *ui.Tester, label: []const u8) !u32 {
    var found: ?u32 = null;
    for (t.ctx.a11y_items.items) |item| {
        if (!std.mem.eql(u8, item.label, label)) continue;
        try testing.expect(found == null and item.role == .button and item.enabled and !item.hidden);
        const r = t.ctx.node(item.node_index).rect;
        try testing.expect(r.w >= 32 and r.h >= 32);
        try testing.expect(r.x >= 0 and r.y >= 0 and r.x + r.w <= t.size.w and r.y + r.h <= t.size.h);
        found = item.node_index;
    }
    return found orelse error.MissingFeedbackButton;
}

test "chat feedback: name a closed connection without diagnosing unrelated failures" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", feedbackTurn(closed_message));
    try testing.expect(h.t.hasText("Connection closed"));
    try testing.expect(h.t.hasText(closed_message));
    try testing.expect(!h.t.hasText("Error") and !h.t.hasText("Log in") and !h.t.hasText("Retry"));
    try h.show("graff-here", feedbackTurn("Could not open the connection settings."));
    try testing.expect(h.t.hasText("Error") and !h.t.hasText("Connection closed"));
    try testing.expect(!h.t.hasText("Log in") and !h.t.hasText("Update key"));
}

// Composite ancestor fills so a title tinted against a tinted card still
// has to clear the contrast threshold in the rendered appearance.
fn feedbackBackground(t: *ui.Tester, i: u32, base: ui.Color) ui.Color {
    if (i == std.math.maxInt(u32)) return base;
    const node = t.ctx.node(i);
    const bg = feedbackBackground(t, node.parent, base);
    return @import("surface_palette.zig").flatten(node.style.background orelse .transparent, bg);
}

test "chat feedback: a narrow notice has a legible text column in both themes" {
    const surfaces = @import("surface_palette.zig");
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.dark = dark;
        h.a.settings.setText("surface", "opaque");
        h.t.resize(600, 740);
        try h.show("graff-here", feedbackTurn(long_message));
        const title = h.t.ctx.node(try feedbackText(&h.t, "Error"));
        const body = h.t.ctx.node(try feedbackText(&h.t, long_message));
        try testing.expectApproxEqAbs(title.rect.x, body.rect.x, 1);
        try testing.expect(body.rect.y >= title.rect.y + title.rect.h and body.rect.x + body.rect.w <= h.t.size.w);
        try testing.expect(body.content.text.style.wrap and body.rect.h >= 32);
        try testing.expectEqual(@as(f32, 13), title.content.text.style.size);
        try testing.expectEqual(ui.Weight.medium, title.content.text.style.weight);
        try testing.expectEqual(@as(f32, 12), body.content.text.style.size);
        for ([_]@TypeOf(title){ title, body }) |node| {
            const bg = feedbackBackground(&h.t, node.parent, @import("theme.zig").colors(dark).background);
            const fg = node.content.text.style.color orelse h.t.ctx.theme.text;
            try testing.expect(surfaces.contrast(fg, bg) >= 4.5);
        }
    }
}

test "chat feedback: a short sign-in heading stays level with Copy at every width" {
    const message = "Your session expired. Please sign in again to continue.";
    for ([_]bool{ false, true }) |dark| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.a.dark = dark;
        h.a.settings.applyUiMode(.developer);
        h.a.settings.setText("surface", "opaque");
        h.t.moveTo(0, 0);
        for ([_]f32{ 390, 1160 }) |width| {
            // Match the compact screenshot, where the chat occupies the full window.
            h.a.view.sidebar_open = width > 390;
            h.t.resize(width, 684);
            try h.show("graff-here", feedbackTurn(message));
            const title = h.t.findText("Signed out") orelse return error.MissingSignInTitle;
            const body = h.t.findText(message) orelse return error.MissingDiagnostic;
            const copy = h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect;
            // A one-line title must never reserve a line for each character,
            // even when the explanation itself needs several lines.
            try testing.expect(title.h <= 24);
            try testing.expectApproxEqAbs(title.y + title.h / 2, copy.y + copy.h / 2, 2);
            const gap = body.y - (title.y + title.h);
            try testing.expect(gap >= 0 and gap <= 12);
        }
    }
}

test "chat feedback: Copy works at its edge and keeps the entire diagnostic" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(600, 740);
    try h.show("graff-here", feedbackTurn(long_message));
    const r = h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect;
    const title = h.t.findText("Error") orelse return error.MissingError;
    try testing.expect(r.x >= title.x + title.w);
    const message = h.t.findText(long_message) orelse return error.MissingDiagnostic;
    try testing.expectEqual(@as(f32, 0), r.intersect(message).w * r.intersect(message).h);
    h.t.click(r.x + r.w - 3, r.y + r.h / 2);
    h.t.frame();
    try testing.expectEqualStrings(long_message, h.t.clipboard.items);
    try testing.expectEqual(r, h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect);
}

test "chat feedback: restart and update keep a neutral hierarchy" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    inline for (.{
        .{ "Restart", "Harness restarted — picking this run back up" },
        .{ "Update", "Harness updated to v0.2.190 — picking this run back up" },
    }) |example| {
        try h.show("graff-here", feedbackTurn(example[1]));
        const title = h.t.ctx.node(try feedbackText(&h.t, example[0]));
        const body = h.t.ctx.node(try feedbackText(&h.t, example[1]));
        try testing.expectEqual(@as(f32, 13), title.content.text.style.size);
        try testing.expectApproxEqAbs(title.rect.x, body.rect.x, 1);
        const k = @import("theme.zig").colors(true);
        const color = title.content.text.style.color orelse k.text;
        try testing.expect(std.meta.eql(color, k.muted) or std.meta.eql(color, k.text));
        try testing.expect(!h.t.hasText("Error") and !h.t.hasText("Log in") and !h.t.hasText("Retry"));
    }
}

test "chat feedback: a named recovery action opens the correct account settings" {
    inline for (.{
        .{ "Signed out", "Your session expired. Please sign in again to continue.", "Log in", "Update key" },
        .{ "API key rejected", "The API key was rejected. Your sign-in is not affected.", "Update key", "Log in" },
    }) |example| {
        var h: Harness = undefined;
        try h.init();
        defer h.deinit();
        h.t.resize(600, 740);
        try h.show("graff-here", feedbackTurn(example[1]));
        try testing.expect(h.t.hasText(example[0]) and !h.t.hasText(example[3]));
        const action = h.t.ctx.node(try feedbackButton(&h.t, example[2]));
        const message = h.t.findText(example[1]) orelse return error.MissingDiagnostic;
        try testing.expect(action.rect.y >= message.y + message.h);
        h.t.ctx.a11yPress(action.id);
        h.t.frame();
        h.t.settle(0.4);
        try testing.expect(h.a.view.settings_open and h.a.settings.section == .agents);
        try testing.expect(h.a.view.accounts.target == null and h.a.view.accounts.login.flow == null);
    }
}

test "chat feedback: interrupted replies keep their text and a distinct inline status" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.t.resize(600, 740);
    try h.show("graff-here",
        \\[{"id":"a","role":"assistant","status":"aborted","parts":[{"id":"p","kind":"text","text":"I found two import formats."}]}]
    );
    try testing.expect(h.t.containsText("I found two import formats."));
    try testing.expect(!h.t.hasText("Error") and !h.t.hasText("Copy answer"));
    const label = h.t.findText("Response interrupted") orelse return error.MissingInterruption;
    for (h.t.ctx.nodes.items) |node| {
        if (node.content != .image) continue;
        const icon = node.rect;
        const gap = label.x - (icon.x + icon.w);
        if (gap >= 0 and gap <= 12 and @abs((icon.y + icon.h / 2) - (label.y + label.h / 2)) <= 2) return;
    }
    return error.MissingInterruptionIcon;
}

const reauth_part =
    \\{"kind":"error","id":"e","message":"ChatGPT needs you to sign in again.","reauth":"chatgpt-new"}
;
const reauth_error = failed(reauth_part);

/// Inspect the actual embedded illustration, separately from tinted SVG controls.
/// The atlas also needs a distinct key or a previous notice can reappear.
fn recoveryArt(t: *ui.Tester, name: []const u8, clear: []const ui.Rect) !?u64 {
    var hash: ?u64 = null;
    for (t.ctx.nodes.items) |n| {
        if (n.content != .image) continue;
        const im = n.content.image;
        if (im.tint != null or im.source != .encoded) continue;
        const bytes = im.source.encoded;
        if (!std.mem.startsWith(u8, bytes, "\x89PNG\r\n\x1a\n") and
            !(bytes.len >= 12 and std.mem.eql(u8, bytes[8..12], "WEBP"))) continue;
        try testing.expect(hash == null and im.opacity > 0);
        try testing.expectEqual(@TypeOf(t.ctx.text.images).key(name), im.key);
        const r = n.rect;
        try testing.expect(r.w >= 24 and r.h >= 24 and r.w <= 128 and r.h <= 128);
        try testing.expect(r.x >= 0 and r.y >= 0 and r.x + r.w <= t.size.w and r.y + r.h <= t.size.h);
        for (clear) |other| try testing.expectEqual(@as(f32, 0), r.intersect(other).w * r.intersect(other).h);
        hash = std.hash.Wyhash.hash(0, bytes);
    }
    return hash;
}

test "recovery art: connection, key and restart have distinct pictures across chat changes" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    for ([_]bool{ false, true }) |dark| {
        h.a.dark = dark;
        var seen: [3]?u64 = @splat(null);
        inline for (.{
            .{ 0, "recovery-connection", "Connection closed", closed_message },
            .{ 1, "recovery-key", "API key rejected", "The API key was rejected. Your sign-in is not affected." },
            .{ 2, "recovery-restart", "Restart", "Harness restarted — picking this run back up" },
            .{ 2, "recovery-restart", "Update", "Harness updated to v0.2.190 — picking this run back up" },
            .{ 0, "recovery-connection", "Connection closed", closed_message },
        }) |example| {
            try h.show("graff-here", feedbackTurn(example[3]));
            const title = h.t.ctx.node(try feedbackText(&h.t, example[2])).rect;
            const message = h.t.ctx.node(try feedbackText(&h.t, example[3])).rect;
            const copy = h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect;
            const hash = try recoveryArt(&h.t, example[1], &.{ title, message, copy }) orelse return error.MissingRecoveryIllustration;
            for (seen, 0..) |prior, i| if (prior) |p| try testing.expectEqual(i == example[0], p == hash);
            seen[example[0]] = hash;
        }
    }
}

test "art motion recovery glint never covers Copy and stops while the notice remains" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.sidebar_open = false;
    try h.show("graff-here", feedbackTurn(closed_message));
    h.t.advance(0.38);
    for ([_]bool{ true, false }) |playing| {
        const copy = h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect;
        _ = try recoveryArt(&h.t, "recovery-connection", &.{copy}) orelse return error.NoConnectionArt;
        var found = false;
        for (h.t.ctx.nodes.items, 0..) |n, i| {
            if (n.content != .canvas or n.content.canvas.shapes.items.len == 0 or i == 0) continue;
            const prev = h.t.ctx.nodes.items[i - 1];
            if (prev.content != .image or prev.content.image.key != @TypeOf(h.t.ctx.text.images).key("recovery-connection")) continue;
            try testing.expectEqual(prev.rect, n.rect);
            found = true;
        }
        try testing.expectEqual(playing, found);
        if (playing) h.t.advance(1);
    }
}

test "recovery art: sign-in controls stay clear of the illustration through resize" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.sidebar_open = false;
    try h.show("graff-here", reauth_error);
    for ([_]f32{ 1160, 390, 1160 }) |width| {
        h.t.moveTo(0, 0);
        h.t.resize(width, 840);
        h.t.settle(0.5);
        const copy = h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect;
        const action = h.t.ctx.node(try feedbackButton(&h.t, "Continue with ChatGPT")).rect;
        try testing.expect(action.y >= copy.y + copy.h);
        const art = try recoveryArt(&h.t, "recovery-key", &.{ copy, action });
        if (width > 390 and art == null) return error.MissingSignInIllustration;
        if (width == 390) {
            h.t.click(copy.x + copy.w / 2, copy.y + copy.h / 2);
            h.t.frame();
            try testing.expectEqualStrings("ChatGPT needs you to sign in again.", h.t.clipboard.items);
        }
    }
}

fn key(host: []const u8) rr.Key {
    return .{ .host = host, .provider = .chatgpt_new };
}

const row: rr.Row = .{ .chat_id = "graff-here", .row_id = "a1#e" };

fn reply(text: []const u8) !std.json.Parsed(std.json.Value) {
    return std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
}

test "the reconnect card: Offer, a start with no engine, Starting and Cancel, Waiting and its poll" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", reauth_error);
    for ([_][]const u8{
        "Reconnect ChatGPT",
        "Sign in again on this computer to keep going in this chat.",
        "Continue with ChatGPT",
        "If you recently reset your password",
    }) |want| try h.expectText(want);
    var headings: usize = 0;
    for (h.t.ctx.nodes.items) |node| {
        if (node.content == .text and std.mem.eql(u8, node.content.text.str, "Reconnect ChatGPT")) headings += 1;
    }
    try testing.expectEqual(@as(usize, 1), headings);
    try testing.expect(!h.t.containsText("ChatGPT sign-in required"));
    try testing.expect(!h.t.containsText("ChatGPT needs you to sign in again."));
    const copy = h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect;
    h.t.click(copy.x + copy.w / 2, copy.y + copy.h / 2);
    h.t.frame();
    try testing.expectEqualStrings("ChatGPT needs you to sign in again.", h.t.clipboard.items);
    // Never "Log in": the typed error has its own card.
    try testing.expect(!h.t.hasText("Log in"));
    h.snap("reauth-offer");
    // No engine: the start fails in place, and offers it again.
    try h.t.clickText("Continue with ChatGPT");
    h.t.settle(1);
    try h.expectText("Couldn't reconnect ChatGPT");
    try h.expectText("CodeGraff's engine isn't connected.");
    try h.expectText("Continue with ChatGPT");
    h.snap("reauth-failed");
    // Starting: the spinner's line and Cancel, which goes back to Offer.
    _ = try h.a.reauth.rec.request(key("here"), row);
    h.t.settle(0.1);
    try h.expectText("Starting sign-in on this computer…");
    h.snap("reauth-starting");
    try h.t.clickText("Cancel");
    h.t.settle(0.1);
    try testing.expect(h.a.reauth.rec.phase(key("here")) == null);
    try h.expectText("Reconnect ChatGPT");
    // The host's reply moves it to Waiting, and polling begins.
    _ = try h.a.reauth.rec.request(key("here"), row);
    const rec = h.a.reauth.rec.find(key("here")).?;
    rec.start_call = 7;
    rec.start_attempt = rec.attempts;
    {
        var p = try reply("{\"loginId\":\"login-1\",\"url\":\"\",\"mode\":\"host-browser\"}");
        defer p.deinit();
        driver.onStart(&h.a, 7, .{ .ok = p.value });
    }
    h.t.settle(0.1);
    try h.expectText("Waiting for approval");
    try h.expectText("Finish signing in in the browser on this computer. ChatGPT's sign-in has to complete on that computer.");
    try h.expectText("Waiting for approval on this computer…");
    try testing.expect(!h.t.hasText("Open the sign-in page"));
    h.snap("reauth-waiting");
    // A progress line from the host takes the waiting line's place.
    rec.poll_at = null;
    rec.poll_call = 9;
    {
        var p = try reply("{\"status\":\"pending\",\"message\":\"Browser opened on Studio.\"}");
        defer p.deinit();
        driver.onPoll(&h.a, 9, .{ .ok = p.value });
    }
    h.t.settle(0.1);
    try h.expectText("Browser opened on Studio.");
    // Its next poll, 1.5 s on, finds no engine.
    h.t.advance(1.6);
    h.t.settle(0.1);
    try h.expectText("Couldn't check the sign-in: not connected");
}

test "the reconnect card: a specific provider explanation remains visible and copyable" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", failed(
        \\{"kind":"error","id":"e","message":"ChatGPT needs you to sign in again. Your account changed.","reauth":"chatgpt-new"}
    ));
    const detail = "ChatGPT needs you to sign in again. Your account changed.";
    try h.expectText(detail);
    try h.expectText("Continue with ChatGPT");
    const copy = h.t.ctx.node(try feedbackButton(&h.t, "Copy")).rect;
    h.t.click(copy.x + copy.w / 2, copy.y + copy.h / 2);
    h.t.frame();
    try testing.expectEqualStrings(detail, h.t.clipboard.items);
}

test "the reconnect card: an unsupported start, then Reconnected with Resume, busy and history" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", reauth_error);
    // An older host's start that leaks its URL: ended, and said so.
    _ = try h.a.reauth.rec.request(key("here"), row);
    const rec = h.a.reauth.rec.find(key("here")).?;
    rec.start_call = 3;
    rec.start_attempt = rec.attempts;
    {
        var p = try reply("{\"loginId\":\"l\",\"url\":\"https://auth.example/authorize\",\"mode\":\"browser\"}");
        defer p.deinit();
        driver.onStart(&h.a, 3, .{ .ok = p.value });
    }
    h.t.settle(0.1);
    try h.expectText("Update CodeGraff on the chat's computer to reconnect from here.");
    // The host verified the renewed sign-in: the card leads, the chip goes.
    _ = try h.a.reauth.rec.request(key("here"), row);
    try h.a.reauth.rec.set(key("here"), .reconnected);
    h.t.settle(0.1);
    try h.expectText("ChatGPT reconnected");
    try h.expectText("Active");
    try h.expectText("Signed in again on this computer. Nothing was resent: resume when you're ready.");
    try h.expectText("Resume conversation");
    try testing.expect(!h.t.hasText("ChatGPT sign-in required"));
    h.snap("reauth-reconnected");
    // Without an engine, Resume sends nothing and stays on offer.
    try h.t.clickText("Resume conversation");
    h.t.settle(0.1);
    try h.expectText("Resume conversation");
    try testing.expectEqual(@as(usize, 0), h.a.reauth.rec.resumed.items.len);
    // A running turn: Resume waits for it.
    var buf: [256]u8 = undefined;
    var date: [32]u8 = undefined;
    try replace(&h.a.sessions, try std.fmt.bufPrint(&buf, "[{{\"chatId\":\"graff-here\",\"status\":\"working\",\"updatedAt\":\"{s}\"}}]", .{isoNow(&date, h.a.nowMs())}));
    h.t.settle(0.1);
    try h.expectText("A turn is running in this chat. Resume once it finishes.");
    try testing.expect(!h.t.hasText("Resume conversation"));
    // A message after the error: the conversation moved on.
    try replace(&h.a.sessions, "[]");
    try h.show("graff-here", movedOn(reauth_part));
    try h.expectText("Signed in again on this computer.");
    try testing.expect(!h.t.hasText("Resume conversation"));
}

test "the reconnect card names the chat's own computer; an error the chat moved on from is only its chip" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const codex_part =
        \\{"kind":"error","id":"e","message":"Codex needs you to sign in again.","reauth":"codex"}
    ;
    try h.show("codex-away", failed(codex_part));
    try h.expectText("Sign in again on Field laptop to keep going in this chat.");
    try h.expectText("Reconnect ChatGPT");
    // The Codex route: device authorization, its code to enter.
    try h.a.reauth.rec.set(.{ .host = "away", .provider = .codex }, .{ .waiting = .{ .start = .{ .login_id = "l", .url = "https://auth.openai.com/codex/device", .mode = .device_code, .code = "WXYZ-1234" } } });
    h.t.settle(0.1);
    try h.expectText("Open the ChatGPT sign-in page and enter this code. You can approve on any device; the renewed sign-in is saved on Field laptop.");
    try h.expectText("WXYZ-1234");
    try h.expectText("Open the sign-in page");
    h.snap("reauth-device-code");
    try h.show("codex-away", movedOn(codex_part));
    try h.expectText("ChatGPT sign-in required");
    try testing.expect(!h.t.hasText("Waiting for approval"));
    try testing.expect(!h.t.hasText("Reconnect ChatGPT"));
}

test "the reconnect card: Resume runs as an ordinary send in that chat would: its sandbox, reasoning and options" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // A read-only chat with no working directory of its own, a saved
    // reasoning level its model no longer offers, and a preview flag.
    try replace(&h.a.chats,
        \\[{"id":"graff-locked","deviceId":"here","title":"Read-only review","archived":false,"lastMessageAt":"2026-10-01T00:00:00Z",
        \\  "config":{"harness":"graff","model":"openai/synthetic-fast","reasoning":"xhigh","modelOptions":{"harnessAcpV2Preview":true},"sandbox":"read-only"}}]
    );
    try replace(&h.a.models,
        \\[{"id":"openai/synthetic-fast","label":"Synthetic Fast","maker":"openai","billing":"credits","reasoningLevels":["low","medium"]}]
    );
    try h.show("graff-locked", reauth_error);
    const locked: rr.Row = .{ .chat_id = "graff-locked", .row_id = "a1#e" };
    _ = try h.a.reauth.rec.request(key("here"), locked);
    try h.a.reauth.rec.set(key("here"), .reconnected);
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{}}", .{});
    h.a.engine.state = .connected;
    h.t.settle(0.1);
    try h.t.clickText("Resume conversation");
    h.t.settle(0.1);
    // The person's next message in the same chat, sent the ordinary way.
    h.a.composer.set("Synthetic follow-up");
    h.a.send();
    h.t.settle(0.1);
    var reqs: std.ArrayList([]u8) = .empty;
    defer {
        for (reqs.items) |r| testing.allocator.free(r);
        reqs.deinit(testing.allocator);
    }
    try runRequests(&h, &reqs);
    try testing.expectEqual(@as(usize, 2), reqs.items.len);
    var parsed: [2]std.json.Parsed(std.json.Value) = undefined;
    for (&parsed, reqs.items) |*p, r| p.* = try std.json.parseFromSlice(std.json.Value, testing.allocator, r, .{});
    defer for (parsed) |p| p.deinit();
    const resume_req = parsed[0].value.object;
    const send_req = parsed[1].value.object;
    try testing.expectEqualStrings(rr.resume_prompt, resume_req.get("prompt").?.string);
    // Never more access than the chat was given.
    try testing.expectEqualStrings("read-only", resume_req.get("sandbox").?.string);
    for ([_][]const u8{ "harness", "model", "reasoning", "modelOptions", "cwd", "sandbox", "autoApprove", "turnOrigin" }) |field| {
        const x = try std.json.Stringify.valueAlloc(testing.allocator, resume_req.get(field) orelse .null, .{});
        defer testing.allocator.free(x);
        const y = try std.json.Stringify.valueAlloc(testing.allocator, send_req.get(field) orelse .null, .{});
        defer testing.allocator.free(y);
        if (!std.mem.eql(u8, x, y)) std.debug.print("{s}: resume {s}, send {s}\n", .{ field, x, y });
        try testing.expectEqualStrings(y, x);
    }
}

/// "YYYY-MM-DDTHH:MM:SSZ" for `ms` since the epoch.
fn isoNow(buf: []u8, ms: i64) []const u8 {
    const es: std.time.epoch.EpochSeconds = .{ .secs = @intCast(@divTrunc(ms, 1000)) };
    const day = es.getEpochDay().calculateYearDay();
    const md = day.calculateMonthDay();
    const ds = es.getDaySeconds();
    return std.fmt.bufPrint(buf, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}Z", .{ day.year, md.month.numeric(), md.day_index + 1, ds.getHoursIntoDay(), ds.getMinutesIntoHour(), ds.getSecondsIntoMinute() }) catch "";
}

/// The landing's hop to the UI thread, held for the test to run.
const Held = struct {
    var ctx: std.atomic.Value(?*anyopaque) = .init(null);
    var func: ?*const fn (?*anyopaque) callconv(.c) void = null;

    fn hold(c: ?*anyopaque, f: *const fn (?*anyopaque) callconv(.c) void) void {
        func = f;
        ctx.store(c, .release);
    }
};

test "a relayed ChatGPT sign-in: the browser's redirect, caught here, fills the dialog to be sent on" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const login = @import("view_settings_accounts_login.zig");
    const net = std.Io.net;
    // A free loopback port for the authorize page's redirect.
    const port = blk: {
        var probe = try (try net.IpAddress.parseIp4("127.0.0.1", 0)).listen(testing.io, .{});
        defer probe.deinit(testing.io);
        break :blk probe.socket.address.getPort();
    };
    var ub: [256]u8 = undefined;
    const url = try std.fmt.bufPrint(&ub, "https://auth.example/authorize?client_id=c&redirect_uri=http%3A%2F%2F127.0.0.1%3A{d}%2Fauth%2Fcallback&state=s", .{port});
    @import("view_settings.zig").open(&h.a);
    h.a.settings.section = .agents;
    h.a.view.accounts.login.flow = .{ .stage = .paste, .harness = .graff, .provider = try testing.allocator.dupe(u8, "chatgpt-new"), .start = .{ .login_id = "l1", .url = url, .mode = .relay_browser } };
    h.t.settle(1);
    try h.expectText("CodeGraff catches the page it returns to");
    const old_hop = login.hop;
    login.hop = Held.hold;
    defer login.hop = old_hop;
    login.spawnRelay(&h.a, url);
    try testing.expect(h.a.view.accounts.login.relay != null);
    // The browser lands on this computer's loopback.
    {
        const s = try (try net.IpAddress.parseIp4("127.0.0.1", port)).connect(testing.io, .{ .mode = .stream });
        defer s.close(testing.io);
        var wb: [256]u8 = undefined;
        var w = s.writer(testing.io, &wb);
        try w.interface.writeAll("GET /auth/callback?code=abc&state=s HTTP/1.1\r\nHost: x\r\n\r\n");
        try w.interface.flush();
        var rb: [64]u8 = undefined;
        var bufs = [_][]u8{&rb};
        _ = s.readWithControl(testing.io, &bufs, &.{}) catch {};
    }
    var waited: usize = 0;
    while (Held.ctx.load(.acquire) == null and waited < 500) : (waited += 1) try std.Io.sleep(testing.io, .fromMilliseconds(10), .awake);
    // On the UI thread, as the main queue would run it.
    (Held.func orelse return error.NotLanded)(Held.ctx.load(.acquire));
    h.t.settle(0.1);
    var want: [96]u8 = undefined;
    try testing.expectEqualStrings(try std.fmt.bufPrint(&want, "http://127.0.0.1:{d}/auth/callback?code=abc&state=s", .{port}), h.a.view.accounts.login.code.text());
    // Cancel lets the port go.
    login.cancel(&h.a);
    try testing.expect(h.a.view.accounts.login.relay == null);
}

/// #397: a turn that replied and ran a tool, then stalled, was retried by the
/// agent, and had the retry refused. The typed class says so in plain words,
/// keeps the work above it, offers one Retry that sends a new turn with the
/// chat's own agent and model, and folds the agent's text behind Details.
/// The same failure without the class keeps the neutral Error chip.
const stalled_turn =
    \\[{"id":"u1","role":"user","parts":[{"kind":"text","id":"t","text":"Tidy the release notes."}]},
    \\ {"id":"a1","role":"assistant","status":"complete","parts":[
    \\  {"kind":"text","id":"r","text":"Reading the notes first."},
    \\  {"kind":"tool","id":"s1","resolved":true,"call":{"kind":"readFile","path":"notes/synthetic-plan.md"}},
;
const stalled_detail = "The provider returned an unexpected error. Technical details: api error: Bad Request (code -32603)";

test "typed run error: a stalled turn whose automatic retry was refused: its class, its kept work, one Retry, folded detail" {
    const class = @import("run_errors.zig").RunErrorClass.stall_retry_rejected;
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", stalled_turn ++
        \\  {"kind":"error","id":"e","message":"
    ++ stalled_detail ++
        \\","errorClass":"stallRetryRejected"}]}]
    );
    h.snap("stall-retry-rejected");
    try h.expectText("Response stalled");
    try h.expectText(class.summary());
    try h.expectText("Reading the notes first.");
    try testing.expect(!h.t.hasText("Error"));
    try testing.expect(!h.t.hasText("Log in"));
    try h.expectText("Retry");
    // The agent's own text waits behind Details.
    try testing.expect(!h.t.containsText("Bad Request"));
    try h.t.clickText("Details");
    h.t.settle(0.1);
    try h.expectText(stalled_detail);
    h.snap("stall-retry-rejected-details");

    // With no engine, Retry says why and stays on offer.
    try h.t.clickText("Retry");
    h.t.settle(0.1);
    try h.expectText("Retry");
    try testing.expectEqual(@as(usize, 0), h.a.run_retry.sent.items.len);
    // Retry sends one new turn: the class's prompt, the chat's own agent and model.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{}}", .{});
    h.a.engine.state = .connected;
    try h.t.clickText("Retry");
    h.t.settle(0.1);
    var runs: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (!std.mem.eql(u8, p.value.object.get("method").?.string, "QueueCommand")) continue;
        const params = p.value.object.get("params").?.object;
        try testing.expectEqualStrings("graff-here", params.get("chatId").?.string);
        const req = params.get("command").?.object.get("request").?.object;
        try testing.expectEqualStrings(class.retryPrompt(), req.get("prompt").?.string);
        const chat = h.a.findChat("graff-here").?;
        try testing.expectEqualStrings(chat.harness.?, req.get("harness").?.string);
        try testing.expectEqualStrings(chat.model.?, req.get("model").?.string);
        runs += 1;
    }
    try testing.expectEqual(@as(usize, 1), runs);
    // Sent once: the card no longer offers it.
    try testing.expect(!h.t.hasText("Retry"));
    try h.expectText("Response stalled");
    h.a.engine.state = .disconnected;

    // A message after the error: the chat moved on, so no Retry.
    try h.show("graff-here", stalled_turn ++
        \\  {"kind":"error","id":"e2","message":"
    ++ stalled_detail ++
        \\","errorClass":"stallRetryRejected"}]},
        \\ {"id":"u2","role":"user","parts":[{"kind":"text","id":"t","text":"Carry on another way."}]}]
    );
    try h.expectText("Response stalled");
    try testing.expect(!h.t.hasText("Retry"));

    // Untyped, the same failure stays the neutral Error chip: nothing is read into its prose.
    try h.show("graff-here", stalled_turn ++
        \\  {"kind":"error","id":"e3","message":"
    ++ stalled_detail ++
        \\"}]}]
    );
    h.snap("stall-retry-legacy");
    try h.expectText("Error");
    try h.expectText(stalled_detail);
    try testing.expect(!h.t.hasText("Response stalled"));
    try testing.expect(!h.t.hasText("Retry"));
}

// ── Breaker additions for #397 ──────────────────────────────────────────

const typed_stall =
    \\{"kind":"error","id":"e","message":"
++ stalled_detail ++
    \\","errorClass":"stallRetryRejected"}
;

/// The named control `label` as assistive technology sees it.
fn control(h: *Harness, label: []const u8) !ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| {
        if (item.role == .button and std.mem.eql(u8, item.label, label)) return item;
    }
    std.debug.print("no button named {s}\n", .{label});
    return error.NoSuchButton;
}

/// The `QueueCommand` run requests the engine received, as JSON text.
fn runRequests(h: *Harness, out: *std.ArrayList([]u8)) !void {
    for (h.a.engine.sent.items) |frame| {
        const p = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer p.deinit();
        if (!std.mem.eql(u8, p.value.object.get("method").?.string, "QueueCommand")) continue;
        const req = p.value.object.get("params").?.object.get("command").?.object.get("request").?;
        try out.append(testing.allocator, try std.json.Stringify.valueAlloc(testing.allocator, req, .{}));
    }
}

test "typed run error: a part with a typed sign-in route keeps the reconnect card, not the class" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", failed(
        \\{"kind":"error","id":"e","message":"ChatGPT needs you to sign in again.","reauth":"chatgpt-new","errorClass":"stallRetryRejected"}
    ));
    try h.expectText("Reconnect ChatGPT");
    try testing.expect(!h.t.hasText("Response stalled"));
    try testing.expect(!h.t.hasText("Retry"));
}

test "typed run error: Retry runs as an ordinary send in that chat would: its sandbox, reasoning and options" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try replace(&h.a.chats,
        \\[{"id":"graff-locked","deviceId":"here","title":"Read-only review","archived":false,"lastMessageAt":"2026-10-01T00:00:00Z",
        \\  "config":{"harness":"graff","model":"chatgpt/gpt-5","reasoning":"high","modelOptions":{"harnessAcpV2Preview":true},"sandbox":"read-only"}}]
    );
    try h.show("graff-locked", stalled_turn ++ typed_stall ++ "]}]");
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{}}", .{});
    h.a.engine.state = .connected;
    try h.t.clickText("Retry");
    h.t.settle(0.1);
    h.a.composer.set("Synthetic follow-up");
    h.a.send();
    h.t.settle(0.1);
    var reqs: std.ArrayList([]u8) = .empty;
    defer {
        for (reqs.items) |r| testing.allocator.free(r);
        reqs.deinit(testing.allocator);
    }
    try runRequests(&h, &reqs);
    try testing.expectEqual(@as(usize, 2), reqs.items.len);
    var parsed: [2]std.json.Parsed(std.json.Value) = undefined;
    for (&parsed, reqs.items) |*p, r| p.* = try std.json.parseFromSlice(std.json.Value, testing.allocator, r, .{});
    defer for (parsed) |p| p.deinit();
    const retry_req = parsed[0].value.object;
    const send_req = parsed[1].value.object;
    try testing.expectEqualStrings("read-only", retry_req.get("sandbox").?.string);
    for ([_][]const u8{ "harness", "model", "reasoning", "modelOptions", "cwd", "sandbox", "autoApprove", "turnOrigin" }) |field| {
        const x = try std.json.Stringify.valueAlloc(testing.allocator, retry_req.get(field) orelse .null, .{});
        defer testing.allocator.free(x);
        const y = try std.json.Stringify.valueAlloc(testing.allocator, send_req.get(field) orelse .null, .{});
        defer testing.allocator.free(y);
        if (!std.mem.eql(u8, x, y)) std.debug.print("{s}: retry {s}, send {s}\n", .{ field, x, y });
        try testing.expectEqualStrings(y, x);
    }
}

test "typed run error: Retry and Details are named buttons with a 32 px target that the keyboard works" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", stalled_turn ++ typed_stall ++ "]}]");
    for ([_][]const u8{ "Retry", "Details" }) |label| {
        const item = try control(&h, label);
        const r = h.t.ctx.node(item.node_index).rect;
        if (r.h < 32) std.debug.print("{s} is {d} px tall\n", .{ label, r.h });
        try testing.expect(r.h >= 32);
    }
    // Details opens and closes from the keyboard.
    try testing.expect(!h.t.containsText("Bad Request"));
    h.t.ctx.focus = (try control(&h, "Details")).id;
    h.t.key(.enter);
    h.t.settle(0.1);
    try h.expectText(stalled_detail);
    h.t.ctx.focus = (try control(&h, "Details")).id;
    h.t.key(.enter);
    h.t.settle(0.1);
    try testing.expect(!h.t.containsText("Bad Request"));
    // Retry sends once from the keyboard.
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{}}", .{});
    h.a.engine.state = .connected;
    h.t.ctx.focus = (try control(&h, "Retry")).id;
    h.t.key(.enter);
    h.t.settle(0.1);
    var reqs: std.ArrayList([]u8) = .empty;
    defer {
        for (reqs.items) |r| testing.allocator.free(r);
        reqs.deinit(testing.allocator);
    }
    try runRequests(&h, &reqs);
    try testing.expectEqual(@as(usize, 1), reqs.items.len);
    try testing.expect(!h.t.hasText("Retry"));
}

test "typed run error: no Retry while the chat's turn runs, nor without its saved agent and model" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    const turn = stalled_turn ++ typed_stall ++ "]}]";
    try h.show("graff-here", turn);
    try h.expectText("Retry");
    // A turn running (a later send) in this chat: Retry would race it.
    const working = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"graff-here","status":"working","updatedAt":"2099-01-01T00:00:00Z"}]
    , .{});
    defer working.deinit();
    try h.a.sessions.replace(working.value);
    h.t.settle(0.1);
    try h.expectText("Response stalled");
    try testing.expect(!h.t.hasText("Retry"));
    // A chat with no saved model: a Retry would fall back to a default.
    try h.show("orphan", turn);
    try h.expectText("Response stalled");
    try testing.expect(!h.t.hasText("Retry"));
}

test "typed run error: Retry sends one turn however often it is activated, and none while a turn runs" {
    const class = @import("run_errors.zig").RunErrorClass.stall_retry_rejected;
    const retry = @import("app_run_retry.zig");
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    try h.show("graff-here", stalled_turn ++ typed_stall ++ "]}]");
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{}}", .{});
    h.a.engine.state = .connected;
    // A pointer, keyboard and assistive press landing before the next frame.
    retry.retry(&h.a, "graff-here", "a1#e", class);
    retry.retry(&h.a, "graff-here", "a1#e", class);
    h.t.settle(0.1);
    retry.retry(&h.a, "graff-here", "a1#e", class);
    var reqs: std.ArrayList([]u8) = .empty;
    defer {
        for (reqs.items) |r| testing.allocator.free(r);
        reqs.deinit(testing.allocator);
    }
    try runRequests(&h, &reqs);
    try testing.expectEqual(@as(usize, 1), reqs.items.len);
    // Another card, in a chat whose turn is running: nothing is sent.
    const working = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"chatId":"claude-here","status":"working","updatedAt":"2099-01-01T00:00:00Z"}]
    , .{});
    defer working.deinit();
    try h.a.sessions.replace(working.value);
    retry.retry(&h.a, "claude-here", "a1#e", class);
    for (reqs.items) |r| testing.allocator.free(r);
    reqs.clearRetainingCapacity();
    try runRequests(&h, &reqs);
    try testing.expectEqual(@as(usize, 1), reqs.items.len);
}

test "one run for a chat: Retry, Resume and an ordinary send carry the same agent, sandbox, reasoning and options" {
    const class = @import("run_errors.zig").RunErrorClass.stall_retry_rejected;
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    // A read-only chat with no working directory of its own, a saved
    // reasoning level its model no longer offers, and a preview flag.
    try replace(&h.a.chats,
        \\[{"id":"graff-locked","deviceId":"here","title":"Read-only review","archived":false,"lastMessageAt":"2026-10-01T00:00:00Z",
        \\  "config":{"harness":"graff","model":"openai/synthetic-fast","reasoning":"xhigh","modelOptions":{"harnessAcpV2Preview":true},"sandbox":"read-only"}}]
    );
    try replace(&h.a.models,
        \\[{"id":"openai/synthetic-fast","label":"Synthetic Fast","maker":"openai","billing":"credits","reasoningLevels":["low","medium"]}]
    );
    try h.show("graff-locked", stalled_turn ++ typed_stall ++ "]}]");
    h.a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"QueueCommand\":{}}", .{});
    h.a.engine.state = .connected;
    // Retry under the stalled turn's card.
    @import("app_run_retry.zig").retry(&h.a, "graff-locked", "a1#e", class);
    // Resume under a reconnect card in the same chat.
    const signed_in: rr.Row = .{ .chat_id = "graff-locked", .row_id = "a9#e" };
    _ = try h.a.reauth.rec.request(key("here"), signed_in);
    try h.a.reauth.rec.set(key("here"), .reconnected);
    driver.action(&h.a, signed_in.chat_id, signed_in.row_id, .chatgpt_new, .@"resume");
    // The person's next message, sent the ordinary way.
    h.a.composer.set("Synthetic follow-up");
    h.a.send();
    h.t.settle(0.1);
    var reqs: std.ArrayList([]u8) = .empty;
    defer {
        for (reqs.items) |r| testing.allocator.free(r);
        reqs.deinit(testing.allocator);
    }
    try runRequests(&h, &reqs);
    try testing.expectEqual(@as(usize, 3), reqs.items.len);
    var parsed: [3]std.json.Parsed(std.json.Value) = undefined;
    for (&parsed, reqs.items) |*p, r| p.* = try std.json.parseFromSlice(std.json.Value, testing.allocator, r, .{});
    defer for (parsed) |p| p.deinit();
    const retry_req = parsed[0].value.object;
    const resume_req = parsed[1].value.object;
    const send_req = parsed[2].value.object;
    try testing.expectEqualStrings(class.retryPrompt(), retry_req.get("prompt").?.string);
    try testing.expectEqualStrings(rr.resume_prompt, resume_req.get("prompt").?.string);
    try testing.expectEqualStrings("Synthetic follow-up", send_req.get("prompt").?.string);
    // The chat's own access, and its reasoning as the model's catalog allows.
    try testing.expectEqualStrings("read-only", send_req.get("sandbox").?.string);
    try testing.expect((send_req.get("reasoning") orelse std.json.Value.null) == .null);
    for ([_][]const u8{ "harness", "model", "reasoning", "modelOptions", "cwd", "sandbox", "autoApprove", "turnOrigin" }) |field| {
        const want = try std.json.Stringify.valueAlloc(testing.allocator, send_req.get(field) orelse .null, .{});
        defer testing.allocator.free(want);
        for ([_]struct { []const u8, std.json.ObjectMap }{ .{ "retry", retry_req }, .{ "resume", resume_req } }) |pair| {
            const got = try std.json.Stringify.valueAlloc(testing.allocator, pair[1].get(field) orelse .null, .{});
            defer testing.allocator.free(got);
            if (!std.mem.eql(u8, want, got)) std.debug.print("{s}: {s} {s}, send {s}\n", .{ field, pair[0], got, want });
            try testing.expectEqualStrings(want, got);
        }
    }
}

test "chat feedback: only a direct closure report gets the connection heading" {
    const closed = @import("run_errors.zig").connectionClosed;
    for ([_][]const u8{
        "CONNECTION CLOSED",
        "The connection was closed by the service.",
        "Connection closed unexpectedly.",
        "The connection closed before any text arrived.",
    }) |report| try testing.expect(closed(report));
    for ([_][]const u8{
        "",
        "Failed to find ‘Connection closed’ in the document.",
        "Connection closedown failed.",
        "خطأ في الملف “connection closed”.",
    }) |other| try testing.expect(!closed(other));
}

test "chat feedback: the device-code actions stack when narrow and Cancel is reachable" {
    var h: Harness = undefined;
    try h.init();
    defer h.deinit();
    h.a.view.sidebar_open = false;
    try h.show("codex-away", failed(
        \\{"kind":"error","id":"e","message":"Codex needs you to sign in again.","reauth":"codex"}
    ));
    try h.a.reauth.rec.set(.{ .host = "away", .provider = .codex }, .{ .waiting = .{ .start = .{
        .login_id = "login",
        .url = "https://example.invalid/device",
        .mode = .device_code,
        .code = "WXYZ-1234",
    } } });
    for ([_]f32{ 1160, 300 }) |width| {
        h.t.resize(width, 940);
        h.t.settle(0.5);
        const open = h.t.ctx.node(try feedbackButton(&h.t, "Open the sign-in page")).rect;
        const cancel = h.t.ctx.node(try feedbackButton(&h.t, "Cancel")).rect;
        const code = h.t.findText("WXYZ-1234") orelse return error.MissingCode;
        try testing.expect(open.y >= code.y + code.h);
        if (width == 300) {
            try testing.expect(cancel.y >= open.y + open.h);
            try testing.expectApproxEqAbs(open.x, cancel.x, 1);
        } else {
            try testing.expect(cancel.x >= open.x + open.w);
            try testing.expectApproxEqAbs(open.y, cancel.y, 1);
        }
    }
    const cancel = h.t.ctx.node(try feedbackButton(&h.t, "Cancel"));
    h.t.ctx.a11yPress(cancel.id);
    h.t.frame();
    h.t.settle(0.3);
    try testing.expect(!h.t.hasText("Waiting for approval") and h.t.hasText("Reconnect ChatGPT"));
}
