//! How a finished tool call came out, beyond the wire's one `isError` bit
//! (#380). The engine marks three different things as errors: a call a gate
//! refused before it ran, a search that ran and matched nothing (grep and rg
//! exit 1), and a call that ran and failed. The group's summary and the
//! row's status word count and name them apart, so only the last reads as a
//! failure. Pure functions of the part's call, error bit and stored output,
//! pinned with the Rust side by `protocol/desktop/rules.json` (`toolOutcome`).
const std = @import("std");
const tr = @import("transcript.zig");

pub const Outcome = enum {
    /// Ran and succeeded, or hasn't finished.
    ok,
    /// Refused before it ran: declined by the person, not permitted in this
    /// mode, or denied with no one to ask. Nothing was executed.
    blocked,
    /// A search command that ran and matched nothing.
    no_match,
    /// Ran and failed, or failed in a way this rule can't tell apart.
    failed,
};

/// How graff's tool gate words a refusal, from the start of the output.
/// graff returns a refusal as an ordinary failed result (ACP status
/// `failed`, no typed reason), so its own words are the only sign; these
/// are its fixed texts (`agent_tool_gate.zig`, `plan_read_cmd.zig`). A text
/// that only starts like one of these and isn't a refusal is not something
/// a command prints: they are prose the gate writes, not program output.
pub const blocked_prefixes = [_][]const u8{
    // The person chose No on the approval prompt.
    "user declined this tool call",
    // Not pre-approved and no one to ask.
    "tool denied (",
    // Plan mode and orchestrator planning allow only read-only calls.
    "plan mode is on",
    "plan mode — read-only access outside the project was declined",
    "orchestrator Phase 1 planning",
    // A subagent's own limits.
    "destructive git is blocked for subagents",
    "this subagent is read-only",
};

/// Search programs whose documented exit status 1 means "no lines matched"
/// (2 or more is an error).
const search_programs = [_][]const u8{ "grep", "egrep", "fgrep", "rg" };

/// `p`'s outcome: `ok` for anything but a tool call.
pub fn of(p: *const tr.Part) Outcome {
    if (p.kind != .tool) return .ok;
    return classify(p.tool, p.text.items, p.is_error, p.output);
}

/// The rule. `command` is a shell call's command on one line (the row's
/// own text); `output` is the result as the doc keeps it.
pub fn classify(tool: tr.ToolKind, command: []const u8, is_error: bool, output: []const u8) Outcome {
    if (!is_error) return .ok;
    const out = std.mem.trim(u8, output, " \t\r\n");
    for (blocked_prefixes) |prefix| if (std.mem.startsWith(u8, out, prefix)) return .blocked;
    // graff ends a command's result with "[exit code N]"; with nothing
    // before it, the command printed nothing on stdout or stderr.
    if (tool == .exec and std.mem.eql(u8, out, "[exit code 1]") and endsInSearch(command)) return .no_match;
    return .failed;
}

/// Whether `command` is one pipeline whose last stage is a search program,
/// so its exit status is that search's. Any `;`, `&&`, `||`, `&` or line
/// break outside quotes means another command's status could be the one
/// reported, so the answer is no.
pub fn endsInSearch(command: []const u8) bool {
    var quote: u8 = 0;
    var stage: usize = 0;
    var i: usize = 0;
    while (i < command.len) : (i += 1) {
        const ch = command[i];
        if (quote != 0) {
            if (ch == '\\' and quote == '"') {
                i += 1;
            } else if (ch == quote) quote = 0;
            continue;
        }
        switch (ch) {
            '\\' => i += 1,
            '\'', '"' => quote = ch,
            ';', '&', '\n', '\r' => return false,
            '|' => {
                if (i + 1 < command.len and command[i + 1] == '|') return false;
                stage = i + 1;
            },
            else => {},
        }
    }
    if (quote != 0) return false;
    var words = std.mem.tokenizeAny(u8, command[stage..], " \t");
    const first = words.next() orelse return false;
    const slash = std.mem.lastIndexOfScalar(u8, first, '/');
    const program = if (slash) |at| first[at + 1 ..] else first;
    if (std.mem.eql(u8, program, "git")) {
        const sub = words.next() orelse return false;
        return std.mem.eql(u8, sub, "grep");
    }
    for (search_programs) |name| if (std.mem.eql(u8, program, name)) return true;
    return false;
}

/// A group's calls, counted by outcome. Unfinished calls count as calls.
pub const Counts = struct {
    calls: usize = 0,
    blocked: usize = 0,
    no_match: usize = 0,
    failed: usize = 0,
};

pub fn count(parts: []const tr.Part) Counts {
    var n: Counts = .{};
    for (parts) |*p| if (p.kind == .tool) {
        n.calls += 1;
        switch (of(p)) {
            .ok => {},
            .blocked => n.blocked += 1,
            .no_match => n.no_match += 1,
            .failed => n.failed += 1,
        }
    };
    return n;
}

/// The outcome segments of a group's summary, in their fixed order:
/// " · 1 failed · 1 blocked · 1 no match", each only when it isn't zero.
pub fn writeSegments(w: *std.Io.Writer, n: Counts, first: *bool) void {
    const segs = [_]struct { usize, []const u8 }{ .{ n.failed, "failed" }, .{ n.blocked, "blocked" }, .{ n.no_match, "no match" } };
    for (segs) |s| if (s[0] > 0) {
        if (!first.*) w.writeAll(" · ") catch {};
        first.* = false;
        w.print("{d} {s}", .{ s[0], s[1] }) catch {};
    };
}

/// How much of the outcome a short summary names.
pub const Detail = enum { all, issues, priority, none };

/// As space shrinks, drop empty searches first, then retain the most
/// important outcome (failed, otherwise blocked) before the count alone.
pub fn shortLabel(buf: []u8, n: Counts, detail: Detail) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.print("{d} tool call{s}", .{ n.calls, if (n.calls == 1) "" else "s" }) catch {};
    var first = false;
    switch (detail) {
        .all => writeSegments(&w, n, &first),
        .issues => writeSegments(&w, .{ .failed = n.failed, .blocked = n.blocked }, &first),
        .priority => writeSegments(&w, .{ .failed = n.failed, .blocked = if (n.failed == 0) n.blocked else 0 }, &first),
        .none => {},
    }
    return w.buffered();
}

const testing = std.testing;

test "tool outcome: only a call that ran and failed is a failure" {
    const planning = "orchestrator Phase 1 planning is read-only — only read-only commands run now. Include this command in exit_plan_mode(plan) for Phase 2.";
    try testing.expectEqual(Outcome.ok, classify(.exec, "cat a.txt", false, "alpha"));
    try testing.expectEqual(Outcome.ok, classify(.exec, "grep -n beta a.txt", false, ""));
    try testing.expectEqual(Outcome.blocked, classify(.exec, "sed -n '1,1p' a.txt", true, planning));
    try testing.expectEqual(Outcome.blocked, classify(.writeFile, "notes.md", true, "user declined this tool call. Do not retry it."));
    try testing.expectEqual(Outcome.blocked, classify(.exec, "make", true, "tool denied (run: make): not pre-approved"));
    try testing.expectEqual(Outcome.blocked, classify(.exec, "touch x", true, "plan mode is on — only read-only commands run (ls/cat/grep/git status…). Put this command in the plan instead."));
    try testing.expectEqual(Outcome.blocked, classify(.exec, "git -c a=b log", true, "plan mode is on: this Git query form is not supported, so it was not run."));
    try testing.expectEqual(Outcome.blocked, classify(.exec, "cat /etc/hosts", true, "plan mode — read-only access outside the project was declined"));
    try testing.expectEqual(Outcome.blocked, classify(.exec, "git reset --hard", true, "destructive git is blocked for subagents (no one to confirm)"));
    try testing.expectEqual(Outcome.blocked, classify(.editFile, "a.zig", true, "this subagent is read-only (an informational task)"));
    try testing.expectEqual(Outcome.no_match, classify(.exec, "grep -nF -- beta a.txt", true, "[exit code 1]"));
    try testing.expectEqual(Outcome.no_match, classify(.exec, "rg beta", true, "\n[exit code 1]\n"));
    try testing.expectEqual(Outcome.no_match, classify(.exec, "git grep -n beta", true, "[exit code 1]"));
    try testing.expectEqual(Outcome.no_match, classify(.exec, "cat a.txt | /usr/bin/grep -E 'a|b'", true, "[exit code 1]"));
    // Genuine failures stay failures.
    try testing.expectEqual(Outcome.failed, classify(.exec, "cat missing.txt", true, "cat: missing.txt: No such file or directory\n[exit code 1]"));
    try testing.expectEqual(Outcome.failed, classify(.exec, "false", true, "[exit code 1]"));
    try testing.expectEqual(Outcome.failed, classify(.exec, "grep beta missing.txt", true, "grep: missing.txt: No such file or directory\n[exit code 2]"));
    try testing.expectEqual(Outcome.failed, classify(.exec, "grep beta a.txt", true, "[exit code 2]"));
    try testing.expectEqual(Outcome.failed, classify(.exec, "grep -c beta a.txt", true, "0\n[exit code 1]"));
    try testing.expectEqual(Outcome.failed, classify(.exec, "grep beta a.txt", true, ""));
    try testing.expectEqual(Outcome.failed, classify(.search, "beta", true, "[exit code 1]"));
    try testing.expectEqual(Outcome.failed, classify(.exec, "zig build test", true, "1 failed"));
    // A refusal's words must lead the output; quoting them later is output.
    try testing.expectEqual(Outcome.failed, classify(.exec, "cat log.txt", true, "error: tool denied (run: x)"));
}

test "tool outcome: a search's exit status is only its own in one pipeline" {
    try testing.expect(endsInSearch("grep beta a.txt"));
    try testing.expect(endsInSearch("  egrep beta a.txt"));
    try testing.expect(endsInSearch("ls | fgrep beta"));
    try testing.expect(endsInSearch("rg -n 'a;b' src"));
    try testing.expect(endsInSearch("grep \"a && b\" a.txt"));
    try testing.expect(!endsInSearch("grep beta a.txt | wc -l"));
    try testing.expect(!endsInSearch("test -f a.txt && grep beta a.txt"));
    try testing.expect(!endsInSearch("grep beta a.txt || true"));
    try testing.expect(!endsInSearch("cd src; grep beta a.txt"));
    try testing.expect(!endsInSearch("grep beta a.txt &"));
    try testing.expect(!endsInSearch("grepx beta"));
    try testing.expect(!endsInSearch("git log --grep beta"));
    try testing.expect(!endsInSearch("grep 'unclosed"));
    try testing.expect(!endsInSearch(""));
}

test "tool outcome: a narrow summary's words" {
    var buf: [96]u8 = undefined;
    const n: Counts = .{ .calls = 3, .blocked = 1, .no_match = 1, .failed = 1 };
    try testing.expectEqualStrings("3 tool calls · 1 failed · 1 blocked · 1 no match", shortLabel(&buf, n, .all));
    try testing.expectEqualStrings("3 tool calls · 1 failed · 1 blocked", shortLabel(&buf, n, .issues));
    try testing.expectEqualStrings("3 tool calls · 1 failed", shortLabel(&buf, n, .priority));
    try testing.expectEqualStrings("3 tool calls · 2 blocked", shortLabel(&buf, .{ .calls = 3, .blocked = 2 }, .priority));
    try testing.expectEqualStrings("1 tool call", shortLabel(&buf, .{ .calls = 1 }, .all));
}
