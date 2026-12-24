//! Deferred, synthetic StartAgentLogin replies through the real RPC mux.
//! No engine connection, browser URL, renderer, credentials, or auth files.
const std = @import("std");
const testing = std.testing;
const App = @import("app.zig").App;
const page = @import("view_settings_agents.zig");

fn scene(a: *App, text: []const u8) !void {
    a.engine.scene = try std.json.parseFromSlice(std.json.Value, testing.allocator, text, .{});
}

/// Deliver any queued reply first, including an obsolete reply after its retry.
/// Dispatching it twice also checks that a terminal reply cannot cancel twice.
fn deliver(a: *App, index: usize, twice: bool) !void {
    const frame = a.engine.queued.orderedRemove(index);
    defer a.gpa.free(frame);
    try a.engine.mux.dispatch(frame);
    if (twice) try a.engine.mux.dispatch(frame);
}

fn cancellations(a: *App, login: []const u8) !usize {
    var count: usize = 0;
    for (a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const o = parsed.value.object;
        if (!std.mem.eql(u8, o.get("method").?.string, "CancelAgentLogin")) continue;
        const params = o.get("params").?.object;
        if (std.mem.eql(u8, params.get("loginId").?.string, login)) count += 1;
        try testing.expect(params.get("targetDeviceId") == null);
    }
    return count;
}

const starts =
    \\{"StartAgentLogin":{"$seq":[{"loginId":"old-login"},{"loginId":"current-login"}]},"CancelAgentLogin":{}}
;

test "agent login lifecycle cancel then late start cancels the returned login exactly once" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, starts);
    page.startSignIn(&a, .antigravity);
    try testing.expect(a.view.agents.sign_in.?.login_id == null);
    page.cancelSignIn(&a);
    page.cancelSignIn(&a);
    try testing.expectEqual(@as(usize, 0), try cancellations(&a, "old-login"));
    try deliver(&a, 0, true);
    try testing.expectEqual(@as(usize, 1), try cancellations(&a, "old-login"));
    try testing.expect(a.view.agents.sign_in == null);
    try testing.expect(a.view.agents.sign_in_failure == null);
}

test "agent login lifecycle retry cancels stale start without taking ownership of the new attempt" {
    // Both reply orders, with explicit cancellation or direct replacement.
    for ([_]bool{ false, true }) |new_first| {
        for ([_]bool{ false, true }) |explicit_cancel| {
            var a: App = .init(testing.allocator, testing.io, 1);
            defer a.deinit();
            try scene(&a, starts);
            page.startSignIn(&a, .antigravity);
            if (explicit_cancel) page.cancelSignIn(&a);
            page.startSignIn(&a, .antigravity);
            const current_call = a.view.agents.sign_in.?.call;
            if (new_first) try deliver(&a, 1, false);
            try deliver(&a, 0, true);
            try testing.expectEqual(@as(usize, 1), try cancellations(&a, "old-login"));
            if (!new_first) {
                try testing.expect(a.view.agents.sign_in.?.login_id == null);
                try testing.expectEqual(current_call, a.view.agents.sign_in.?.call);
                try deliver(&a, 0, false);
            }
            try testing.expectEqualStrings("current-login", a.view.agents.sign_in.?.login_id.?);
            try testing.expect(a.view.agents.sign_in.?.next_poll != null);
            try testing.expectEqual(@as(usize, 0), try cancellations(&a, "current-login"));
            page.cancelSignIn(&a);
            page.cancelSignIn(&a);
            try testing.expectEqual(@as(usize, 1), try cancellations(&a, "current-login"));
        }
    }
}

test "agent login lifecycle replacing an active attempt cancels its known login" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a, starts);
    page.startSignIn(&a, .antigravity);
    try deliver(&a, 0, false);
    page.startSignIn(&a, .antigravity);
    try testing.expectEqual(@as(usize, 1), try cancellations(&a, "old-login"));
    try testing.expect(a.view.agents.sign_in.?.login_id == null);
}

test "agent login lifecycle stale start failure leaves retry intact and current failure is reported" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"StartAgentLogin":{"$seq":[{"$err":"Old synthetic failure"},{"$err":"Current synthetic failure"}]}}
    );
    page.startSignIn(&a, .antigravity);
    page.cancelSignIn(&a);
    page.startSignIn(&a, .antigravity);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in != null);
    try testing.expect(a.view.agents.sign_in_failure == null);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in == null);
    try testing.expectEqualStrings("Sign-in failed to start: Current synthetic failure", a.view.agents.sign_in_failure.?.message);
}

test "agent login lifecycle disconnected start fails synchronously and can be retried" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    page.startSignIn(&a, .antigravity);
    try testing.expect(a.view.agents.sign_in == null);
    try testing.expectEqualStrings("Sign-in failed to start: Engine not connected", a.view.agents.sign_in_failure.?.message);
    try scene(&a, starts);
    page.startSignIn(&a, .antigravity);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in_failure == null);
    try testing.expectEqualStrings("old-login", a.view.agents.sign_in.?.login_id.?);
    page.cancelSignIn(&a);
    try testing.expectEqual(@as(usize, 1), try cancellations(&a, "old-login"));
}

test "agent login lifecycle cancelled start failure stays silent and malformed current reply fails" {
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"StartAgentLogin":{"$seq":[{"$err":"Cancelled synthetic failure"},{}]}}
    );
    page.startSignIn(&a, .antigravity);
    page.cancelSignIn(&a);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in_failure == null);
    page.startSignIn(&a, .antigravity);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in == null);
    try testing.expectEqualStrings("Sign-in failed to start: Unexpected reply", a.view.agents.sign_in_failure.?.message);
}

test "agent login lifecycle paste-code flow renders input and completes via CompleteAgentLogin" {
    const ui = @import("nanoui").ui;
    const set = @import("view_settings.zig");
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"StartAgentLogin":{"loginId":"ag-paste-1","url":"","mode":"paste-code"},
        \\ "PollAgentLogin":{"status":"pending","message":"Finish signing in in your browser, then paste the code."},
        \\ "CompleteAgentLogin":{"$seq":[{"$err":"Invalid authorization code"},{"accounts":[]}]}}
    );
    const catalog = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"antigravity","name":"Antigravity","installed":true,"enabled":false,"canInstall":false,"version":"1.5.14"}]
    , .{});
    defer catalog.deinit();
    a.settings.setSection(.harnesses);
    set.open(&a);
    // Drain any initial Settings page loads before seeding the synthetic catalog.
    for (a.engine.queued.items) |frame| a.gpa.free(frame);
    a.engine.queued.clearRetainingCapacity();
    page.setList(&a, catalog.value);

    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780 });
    defer t.deinit();
    t.settle(0.1);
    try testing.expect(!t.hasText("Submit"));

    page.startSignIn(&a, .antigravity);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in != null);
    try testing.expect(a.view.agents.sign_in.?.paste_code);
    t.settle(0.1);
    try testing.expect(t.ctx.focus != 0);
    try testing.expect(t.hasText("Submit"));
    try testing.expect(t.hasText("Cancel"));

    // Empty code stays local and prompts the user instead of calling CompleteAgentLogin.
    page.submitSignInCode(&a);
    try testing.expect(a.view.agents.sign_in.?.submit_err != null);
    try testing.expect(!a.view.agents.sign_in.?.submitting);
    t.settle(0.1);
    try testing.expect(t.hasText("Paste the authorization code from your browser."));

    // First submission fails: keeps the input open and surfaces the error.
    a.view.agents.sign_in_code.set("  bad-code  ");
    page.submitSignInCode(&a);
    try testing.expect(a.view.agents.sign_in.?.submitting);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in != null);
    try testing.expect(!a.view.agents.sign_in.?.submitting);
    try testing.expectEqualStrings("Invalid authorization code", a.view.agents.sign_in.?.submit_err.?);
    t.settle(0.1);
    try testing.expect(t.hasText("Invalid authorization code"));

    // Second submission succeeds: sends CompleteAgentLogin with trimmed code and clears pending sign-in.
    a.view.agents.sign_in_code.set("  good-auth-code  ");
    page.submitSignInCode(&a);
    var saw_complete = false;
    for (a.engine.sent.items) |frame| {
        const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator, frame, .{});
        defer parsed.deinit();
        const o = parsed.value.object;
        if (!std.mem.eql(u8, o.get("method").?.string, "CompleteAgentLogin")) continue;
        const params = o.get("params").?.object;
        if (std.mem.eql(u8, params.get("loginId").?.string, "ag-paste-1") and
            std.mem.eql(u8, params.get("code").?.string, "good-auth-code"))
        {
            saw_complete = true;
        }
    }
    try testing.expect(saw_complete);
    try deliver(&a, 0, false);
    try testing.expect(a.view.agents.sign_in == null);
    try testing.expectEqualStrings("", a.view.agents.sign_in_code.text());
}

test "agent login lifecycle Cancel beside a paste-code field ends the sign-in and leaves the page up" {
    // The field under the row was drawn from the sign-in Cancel had just ended.
    const ui = @import("nanoui").ui;
    const set = @import("view_settings.zig");
    @import("theme.zig").registerFonts();
    var a: App = .init(testing.allocator, testing.io, 1);
    defer a.deinit();
    try scene(&a,
        \\{"StartAgentLogin":{"loginId":"ag-paste-2","url":"","mode":"paste-code"},
        \\ "PollAgentLogin":{"status":"pending","message":"Finish signing in in your browser, then paste the code."},
        \\ "CancelAgentLogin":{}}
    );
    const catalog = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\[{"id":"antigravity","name":"Antigravity","installed":true,"enabled":false,"canInstall":false,"version":"1.5.14"}]
    , .{});
    defer catalog.deinit();
    a.settings.setSection(.harnesses);
    set.open(&a);
    for (a.engine.queued.items) |frame| a.gpa.free(frame);
    a.engine.queued.clearRetainingCapacity();
    page.setList(&a, catalog.value);
    var t: ui.Tester = undefined;
    try t.init(testing.allocator, .init(&a, @import("view.zig").view), .{ .width = 1200, .height = 780 });
    defer t.deinit();
    t.settle(0.1);
    page.startSignIn(&a, .antigravity);
    try deliver(&a, 0, false);
    t.settle(0.1);
    try testing.expect(t.hasText("Submit"));
    try t.clickText("Cancel");
    t.settle(0.1);
    try testing.expect(a.view.agents.sign_in == null);
    try testing.expectEqual(@as(usize, 1), try cancellations(&a, "ag-paste-2"));
    try testing.expect(!t.hasText("Submit"));
    try testing.expect(t.hasText("Antigravity"));
}
