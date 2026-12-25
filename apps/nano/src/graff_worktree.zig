//! Graff-owned git worktrees (crates/proto/src/graff_worktree.rs):
//! `graff -w <name>` makes `<root>/.graff/worktrees/<name>`, which the
//! session footer names "Graff worktree" and offers to merge back, archive
//! or remove (`graff worktree merge|archive|remove`).
const std = @import("std");

const marker = "/.graff/worktrees/";

/// `GraffWorktree`: slices of the path it was read from.
pub const GraffWorktree = struct {
    /// The main checkout the tree belongs to (where `graff worktree` runs).
    root: []const u8,
    /// The `-w` name.
    name: []const u8,
    /// The tree's own folder: `path` up to and including `name`.
    path: []const u8,

    /// `GraffWorktree::from_path`: the Graff worktree `path` is (or is
    /// inside), if any.
    pub fn fromPath(path: []const u8) ?GraffWorktree {
        const at = std.mem.indexOf(u8, path, marker) orelse return null;
        const root = path[0..at];
        const rest = path[at + marker.len ..];
        const name = rest[0 .. std.mem.indexOfScalar(u8, rest, '/') orelse rest.len];
        if (root.len == 0 or !validName(name)) return null;
        return .{ .root = root, .name = name, .path = path[0 .. at + marker.len + name.len] };
    }
};

/// `valid_name`: Graff's `-w` name rule, 1–64 of `[A-Za-z0-9._-]`.
pub fn validName(name: []const u8) bool {
    if (name.len < 1 or name.len > 64) return false;
    for (name) |b| if (!std.ascii.isAlphanumeric(b) and b != '.' and b != '_' and b != '-') return false;
    return true;
}

/// `graff_status_line` (pickers.rs): Graff's first non-blank line, the
/// tree's path (and macOS's `/private` spelling of it) shortened to its
/// name. In `buf`, cut to fit.
pub fn statusLine(buf: []u8, message: []const u8, tree_path: []const u8) []const u8 {
    var first: []const u8 = "Graff didn't say";
    var lines = std.mem.splitScalar(u8, message, '\n');
    while (lines.next()) |l| {
        const t = std.mem.trim(u8, l, " \t\r");
        if (t.len > 0) {
            first = t;
            break;
        }
    }
    const name = tree_path[if (std.mem.lastIndexOfScalar(u8, tree_path, '/')) |i| i + 1 else 0..];
    var n: usize = 0;
    var i: usize = 0;
    while (i < first.len and n < buf.len) {
        const rest = first[i..];
        const skip: usize = if (tree_path.len == 0) 0 else if (std.mem.startsWith(u8, rest, "/private") and std.mem.startsWith(u8, rest["/private".len..], tree_path))
            "/private".len + tree_path.len
        else if (std.mem.startsWith(u8, rest, tree_path)) tree_path.len else 0;
        if (skip > 0) {
            const m = @min(name.len, buf.len - n);
            @memcpy(buf[n..][0..m], name[0..m]);
            n += m;
            i += skip;
        } else {
            buf[n] = first[i];
            n += 1;
            i += 1;
        }
    }
    return buf[0..n];
}

/// Graff's known answers, by words only that answer has, as a person reads
/// them: what happened, then what to do about it.
const known = [_]struct { says: []const u8, text: []const u8 }{
    .{ .says = "your working tree has uncommitted changes", .text = "Your project has uncommitted changes. Commit or stash them, then merge back." },
    .{ .says = "workspace has uncommitted files", .text = "This copy has uncommitted changes. Ask the agent to commit them, then merge back." },
    .{ .says = "couldn't auto-land", .text = "These changes overlap newer ones in your project, so nothing was merged. Ask the agent to bring this copy up to date, then merge back." },
    .{ .says = "workspace branch changed", .text = "This copy is no longer on its own branch. Ask the agent to switch it back, then merge back." },
    .{ .says = "nothing to land from", .text = "There is nothing to merge back. This copy has no changes that your project doesn't have." },
    .{ .says = "landed committed changes", .text = "Merged into your project's current branch. This copy couldn't be removed, so its folder is still there." },
    .{ .says = "current branch as one commit, removed the worktree", .text = "Merged into your project's current branch as one commit. This copy was removed." },
    .{ .says = "git commit failed", .text = "Git couldn't commit the changes to your project, so nothing was merged. This copy was kept." },
    .{ .says = "could not run git merge", .text = "Git couldn't merge in your project's folder. Check that it is a git repository, then merge back." },
    .{ .says = "no such task workspace", .text = "This copy no longer exists." },
    // It refuses before it looks: this copy may hold nothing at all.
    .{ .says = "removal may discard unique work", .text = "This copy was kept. Discard anyway deletes it, with any work that isn't merged back." },
    .{ .says = "ONLY on this branch", .text = only_here },
    .{ .says = " — has changes", .text = "This copy was kept because it has uncommitted changes. Ask the agent to commit them, then try again." },
    .{ .says = "could not verify it is safe to remove", .text = "This copy was kept because its changes couldn't be checked. Merge it back first, then try again." },
    .{ .says = "✓ archived ", .text = "Archived this copy. Its folder and branch were removed." },
    .{ .says = "✓ removed ", .text = "Removed this copy and its branch." },
};

const only_here = "This copy was kept because it has work found nowhere else. Merge it back to keep that work, or choose Discard anyway to delete it.";

/// What Graff answered, for the notice over the message box: a known answer
/// in full sentences, any other in Graff's words without the mark that
/// leads it. In `buf`, cut to fit.
pub fn answer(buf: []u8, message: []const u8, tree_path: []const u8) []const u8 {
    for (known) |x| if (std.mem.indexOf(u8, message, x.says) != null) return clip(x.text, buf.len);
    const from = "workspace targets ";
    if (std.mem.indexOf(u8, message, from)) |at| {
        const rest = message[at + from.len ..];
        const branch = rest[0 .. std.mem.indexOfAny(u8, rest, " \n") orelse rest.len];
        return std.fmt.bufPrint(buf, "This copy belongs to another branch. Switch your project to {s}, then merge back.", .{branch}) catch "This copy belongs to another branch. Switch your project to it, then merge back.";
    }
    var line = statusLine(buf, message, tree_path);
    for ([_][]const u8{ "✓", "✗", "⚠" }) |mark| if (std.mem.startsWith(u8, line, mark)) {
        line = std.mem.trimStart(u8, line[mark.len..], " ");
        break;
    };
    // `statusLine` cuts at a byte.
    return clip(line, if (line.len > 0 and !std.unicode.utf8ValidateSlice(line)) line.len - 1 else line.len);
}

/// `text` cut to at most `max` bytes, never inside a character.
pub fn clip(text: []const u8, max: usize) []const u8 {
    if (text.len <= max) return text;
    var end = max;
    while (end > 0 and text[end] & 0xC0 == 0x80) end -= 1;
    return text[0..end];
}

test "Graff's answers become sentences that say what to do; an unknown one is shown as it wrote it" {
    var buf: [200]u8 = undefined;
    const tree = "/w/app/.graff/worktrees/3f9c2a7be01d84c6";
    const Case = struct { []const u8, []const u8 };
    for ([_]Case{
        .{ "✗ your working tree has uncommitted changes — commit or stash them first, then `graff worktree merge 3f9c2a7be01d84c6`", "Your project has uncommitted changes. Commit or stash them, then merge back." },
        .{ "✗ workspace has uncommitted files or could not be verified — commit or stash its changes before landing", "This copy has uncommitted changes. Ask the agent to commit them, then merge back." },
        .{ "✓ landed 3f9c2a7be01d84c6 → current branch as one commit, removed the worktree", "Merged into your project's current branch as one commit. This copy was removed." },
        .{ "✗ workspace targets release/2 — land from that branch's checkout", "This copy belongs to another branch. Switch your project to release/2, then merge back." },
        .{ "kept /w/app/.graff/worktrees/3f9c2a7be01d84c6 — has changes", "This copy was kept because it has uncommitted changes. Ask the agent to commit them, then try again." },
        .{ "✓ archived /w/app/.graff/worktrees/3f9c2a7be01d84c6 (removed checkout and branch graff/3f9c2a7be01d84c6)", "Archived this copy. Its folder and branch were removed." },
        // Refused without looking, then after a look.
        .{ "✗ removal may discard unique work — confirm with `graff worktree remove 3f9c2a7be01d84c6 --discard`, or use archive to keep unmerged changes", "This copy was kept. Discard anyway deletes it, with any work that isn't merged back." },
        .{ "kept /w/app/.graff/worktrees/3f9c2a7be01d84c6 — 2 commits ONLY on this branch", "This copy was kept because it has work found nowhere else. Merge it back to keep that work, or choose Discard anyway to delete it." },
        .{ "✗ something new about /w/app/.graff/worktrees/3f9c2a7be01d84c6\nmore", "something new about 3f9c2a7be01d84c6" },
        .{ "not connected", "not connected" },
        .{ "", "Graff didn't say" },
    }) |x| try testing.expectEqualStrings(x[1], answer(&buf, x[0], tree));
    // Every sentence fits a notice, and none is graff's shorthand.
    for (known) |x| {
        try testing.expect(x.text.len <= buf.len);
        try testing.expect(std.mem.indexOfScalar(u8, x.text, '`') == null);
        try testing.expect(std.mem.endsWith(u8, x.text, "."));
    }
    // Cut to fit, never inside a character.
    var small: [8]u8 = undefined;
    try testing.expect(std.unicode.utf8ValidateSlice(answer(&small, "abcdef — kept", "")));
}

const testing = std.testing;

test "parses Graff worktree paths (parses_graff_worktree_paths)" {
    const tree = GraffWorktree.fromPath("/repo/.graff/worktrees/harness-ab12").?;
    try testing.expectEqualStrings("/repo", tree.root);
    try testing.expectEqualStrings("harness-ab12", tree.name);
    try testing.expectEqualStrings("/repo/.graff/worktrees/harness-ab12", tree.path);
    const inside = GraffWorktree.fromPath("/repo/.graff/worktrees/x/src/lib.rs").?;
    try testing.expectEqualStrings("/repo/.graff/worktrees/x", inside.path);
    for ([_][]const u8{ "/repo", "/repo/.graff/worktrees/", "/.graff/worktrees/x", "/r/.graff/worktrees/bad name" }) |other|
        try testing.expect(GraffWorktree.fromPath(other) == null);
}

test "Graff's name rule" {
    try testing.expect(validName("harness-0199a1b2c3d4"));
    try testing.expect(validName("a.b_c-d"));
    const long: [65]u8 = @splat('x');
    try testing.expect(!validName(&long));
    try testing.expect(validName(long[0..64]));
    try testing.expect(!validName("a/b"));
    try testing.expect(!validName(""));
}

test "Graff's verdict as one line, the tree named rather than spelled out" {
    var buf: [200]u8 = undefined;
    const tree = "/w/app/.graff/worktrees/harness-ab12";
    try testing.expectEqualStrings("Merged harness-ab12 into main", statusLine(&buf, "\n  Merged /w/app/.graff/worktrees/harness-ab12 into main\nmore", tree));
    try testing.expectEqualStrings("kept harness-ab12: unmerged work", statusLine(&buf, "kept /private/w/app/.graff/worktrees/harness-ab12: unmerged work", tree));
    try testing.expectEqualStrings("Graff didn't say", statusLine(&buf, " \n ", tree));
    try testing.expectEqualStrings("as is", statusLine(&buf, "as is", ""));
}
