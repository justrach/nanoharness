//! Settings › MCP servers › Add server and each row's Remove
//! (docs/test-plans/mcp-add-server.md), under nanoui's Tester with a fake
//! engine. The page never parses a paste: it sends `PreviewMcpServer`,
//! shows the masked preview or the problem the engine replies with, and
//! writes only on Add (`AddMcpServer { previewId }`). Remove asks first.
//! Synthetic servers and values only; `protocol/desktop/mcp-add.json` is
//! the shared vector.
const std = @import("std");
const json = std.json;
const ui = @import("nanoui").ui;
const set = @import("view_settings.zig");
const Harness = @import("tests_ui_tab_strip.zig").Harness;
const testing = std.testing;

const field_label = "Paste a URL, a command, or JSON";
const project_dir = "/synthetic/fieldnotes";

const secret_paste = "ACME_TOKEN=synthetic-env-secret npx -y @acme/docs-mcp";

const docs_preview =
    \\{"previewId":"p-synthetic-1","scope":"project","savedTo":"/synthetic/fieldnotes/.mcp.json",
    \\ "servers":[{"name":"acme-docs","transport":"stdio","command":"npx","args":["-y","@acme/docs-mcp"],"envNames":["ACME_TOKEN"]}],
    \\ "notes":["runs_command","secrets_in_project_file"]}
;

const docs_row =
    \\[{"name":"acme-docs","source":"project","transport":"stdio","origin":"npx","enabled":true,"state":"on_demand","toolCount":0,"tools":[]}]
;

fn noProject(h: *Harness) void {
    if (h.a.space) |s| h.a.gpa.free(s);
    h.a.space = null;
}

/// Opens Settings › MCP servers on `scene`'s replies, for the project
/// "local-project" (`/synthetic/fieldnotes`) unless `project` is false.
fn openPage(h: *Harness, scene: []const u8, project: bool) !void {
    if (project) h.a.select("a", "local-project") else noProject(h);
    h.a.engine.scene = try json.parseFromSlice(json.Value, testing.allocator, scene, .{});
    h.a.engine.state = .connected;
    h.a.settings.section = .mcp;
    set.open(&h.a);
    h.t.advance(0.3);
}

fn a11y(h: *Harness, label: []const u8) ?ui.A11yItem {
    for (h.t.ctx.a11y_items.items) |item| if (std.mem.eql(u8, item.label, label)) return item;
    return null;
}

fn rectOf(h: *Harness, label: []const u8) !ui.Rect {
    const item = a11y(h, label) orelse {
        std.debug.print("no control labelled \"{s}\"\n", .{label});
        return error.MissingControl;
    };
    return h.t.ctx.rects.get(item.id) orelse error.MissingControlRect;
}

fn press(h: *Harness, label: []const u8) !void {
    const r = try rectOf(h, label);
    h.t.click(r.x + r.w / 2, r.y + r.h / 2);
    h.t.advance(0.3);
}

fn countSent(h: *Harness, method: []const u8) usize {
    var n: usize = 0;
    for (h.a.engine.sent.items) |frame| {
        const v = json.parseFromSlice(json.Value, testing.allocator, frame, .{}) catch continue;
        defer v.deinit();
        if (v.value == .object) if (v.value.object.get("method")) |m| if (m == .string and std.mem.eql(u8, m.string, method)) {
            n += 1;
        };
    }
    return n;
}

/// The params of the last `method` sent, parsed (the caller deinits).
fn lastSent(h: *Harness, method: []const u8) !json.Parsed(json.Value) {
    var i = h.a.engine.sent.items.len;
    while (i > 0) {
        i -= 1;
        const v = try json.parseFromSlice(json.Value, testing.allocator, h.a.engine.sent.items[i], .{});
        if (v.value == .object) if (v.value.object.get("method")) |m| if (m == .string and std.mem.eql(u8, m.string, method)) return v;
        v.deinit();
    }
    std.debug.print("{s} was never sent\n", .{method});
    return error.NotSent;
}

fn param(v: json.Value, key: []const u8) ?json.Value {
    return v.object.get("params").?.object.get(key);
}

fn paramStr(v: json.Value, key: []const u8) ?[]const u8 {
    const p = param(v, key) orelse return null;
    return if (p == .string) p.string else null;
}

/// Opens Add server and pastes `text` into its field, as Cmd-V would.
fn paste(h: *Harness, text: []const u8) !void {
    if (a11y(h, field_label) == null) try press(h, "Add server");
    const r = try rectOf(h, field_label);
    h.t.click(r.x + 8, r.y + r.h / 2);
    h.t.textOps(&.{.{ .insert = text }});
    h.t.advance(0.6);
}

/// The size of the drawn text `s`, exactly.
fn textSize(h: *Harness, s: []const u8) ?f32 {
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.eql(u8, tx.str, s)) return tx.style.size,
        else => {},
    };
    return null;
}

fn sizeOf(h: *Harness, prefix: []const u8) ?f32 {
    for (h.t.ctx.nodes.items) |n| switch (n.content) {
        .text => |tx| if (std.mem.startsWith(u8, tx.str, prefix)) return tx.style.size,
        else => {},
    };
    return null;
}

fn loadVector(ar: std.mem.Allocator) !json.Value {
    const path = try std.fs.path.join(ar, &.{ @import("parity_options").protocol_dir, "mcp-add.json" });
    const text = try std.Io.Dir.cwd().readFileAlloc(testing.io, path, ar, .limited(1 << 20));
    return try json.parseFromSliceLeaky(json.Value, ar, text, .{});
}

test "mcp add: Add server and the paste field are 32 point targets with 11, 12 or 13 point type" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","source":"global","transport":"stdio","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", true);
    const add = try rectOf(&h, "Add server");
    try testing.expect(add.h >= 32);
    try testing.expectEqual(@as(?f32, 12), textSize(&h, "Add server"));
    try press(&h, "Add server");
    // Opening it puts the caret in the field, ready for Cmd-V.
    const field = a11y(&h, field_label) orelse return error.MissingField;
    try testing.expect(h.t.ctx.focus == field.id);
    const fr = try rectOf(&h, field_label);
    try testing.expect(fr.h >= 32);
    for ([_][]const u8{ "This project", "All projects", "Cancel" }) |label| {
        const r = try rectOf(&h, label);
        try testing.expect(r.h >= 32);
    }
    try paste(&h, secret_paste);
    const confirm = try rectOf(&h, "Add acme-docs");
    try testing.expect(confirm.h >= 32);
    // The preview's type: names at 13, details at 12, quiet lines at 11.
    for ([_][]const u8{ "acme-docs", "This project", "All projects", "Cancel", "Add acme-docs" }) |s| {
        const size = textSize(&h, s) orelse {
            std.debug.print("not drawn: {s}\n", .{s});
            return error.TextNotDrawn;
        };
        try testing.expect(size == 11 or size == 12 or size == 13);
    }
    const saves = sizeOf(&h, "Saves to ") orelse return error.SavedToNotDrawn;
    try testing.expect(saves == 11 or saves == 12);
}

test "mcp add: pasting shows what was read and writes nothing until Add is pressed" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const vector = try loadVector(arena.allocator());
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","source":"global","transport":"stdio","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++
        \\, "AddMcpServer":
    ++ docs_row ++ "}", true);
    try paste(&h, secret_paste);

    const sent = try lastSent(&h, "PreviewMcpServer");
    defer sent.deinit();
    try testing.expectEqualStrings(secret_paste, paramStr(sent.value, "text").?);
    try testing.expectEqualStrings("project", paramStr(sent.value, "scope").?);
    try testing.expectEqualStrings(project_dir, paramStr(sent.value, "cwd").?);
    try testing.expect(paramStr(sent.value, "name") == null);
    try testing.expectEqual(@as(usize, 0), countSent(&h, "AddMcpServer"));

    // What was read, where it goes, and what adding it does.
    try testing.expect(h.t.containsText("acme-docs"));
    try testing.expect(h.t.containsText("npx -y @acme/docs-mcp"));
    try testing.expect(h.t.containsText("ACME_TOKEN"));
    try testing.expect(h.t.containsText("Saves to /synthetic/fieldnotes/.mcp.json"));
    const words = vector.object.get("noteWords").?.object;
    try testing.expect(h.t.containsText(words.get("runs_command").?.string));
    try testing.expect(h.t.containsText(words.get("secrets_in_project_file").?.string));
    // Read and masked: the secret isn't drawn anywhere, the field included.
    try testing.expect(!h.t.containsText("synthetic-env-secret"));

    try press(&h, "Add acme-docs");
    const added = try lastSent(&h, "AddMcpServer");
    defer added.deinit();
    try testing.expectEqualStrings("p-synthetic-1", paramStr(added.value, "previewId").?);
    try testing.expect(param(added.value, "text") == null);
    try testing.expectEqual(@as(usize, 1), countSent(&h, "AddMcpServer"));
    h.t.advance(0.4);
    // The panel closes and the new row is in the list, the old one kept.
    try testing.expect(a11y(&h, field_label) == null);
    try testing.expect(a11y(&h, "Add acme-docs") == null);
    try testing.expect(h.t.hasText("acme-docs"));
    try testing.expect(h.t.hasText("Starts on first use"));
    try testing.expect(h.t.hasText("demo-tools"));
}

test "mcp add: Cancel closes the panel and sends nothing" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", true);
    try paste(&h, secret_paste);
    try press(&h, "Cancel");
    try testing.expect(a11y(&h, field_label) == null);
    try testing.expect(a11y(&h, "Add acme-docs") == null);
    try testing.expectEqual(@as(usize, 0), countSent(&h, "AddMcpServer"));
    // Opened again, it starts empty: the cancelled paste isn't kept.
    try press(&h, "Add server");
    const field = a11y(&h, field_label) orelse return error.MissingField;
    try testing.expectEqualStrings("", field.value);
}

test "mcp add: an unreadable paste says what is wrong and keeps the text" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const problem = "The command line uses “;”, which needs a shell. CodeGraff starts the command directly: put the rest in a script and paste the script's path.";
    const missing = "The `graff` CLI was not found on this device — install it first.";
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":{"$seq":[{"problem":{"code":"shell_syntax","message":"
    ++ problem ++
        \\"}},{"$err":"
    ++ missing ++
        \\"}]}}
    , true);
    const text = "npx -y @acme/docs-mcp; rm -rf ~";
    try paste(&h, text);
    try testing.expect(h.t.containsText(problem));
    const field = a11y(&h, field_label) orelse return error.FieldGone;
    try testing.expectEqualStrings(text, field.value);
    try testing.expectEqual(@as(usize, 0), countSent(&h, "AddMcpServer"));
    for (h.t.ctx.a11y_items.items) |item| {
        // Nothing to confirm: no "Add <name>" while the paste doesn't read.
        if (std.mem.startsWith(u8, item.label, "Add ") and !std.mem.eql(u8, item.label, "Add server")) {
            std.debug.print("offered: {s}\n", .{item.label});
            return error.OfferedAnAdd;
        }
    }
    // Edited, it is read again; an engine failure shows its own words.
    h.t.textOps(&.{.{ .insert = " " }});
    h.t.advance(0.6);
    try testing.expectEqual(@as(usize, 2), countSent(&h, "PreviewMcpServer"));
    try testing.expect(h.t.containsText(missing));
    try testing.expect(!h.t.containsText(problem));
    const kept = a11y(&h, field_label) orelse return error.FieldGone;
    try testing.expectEqualStrings(text ++ " ", kept.value);
}

test "mcp add: a paste of one unnamed server asks for a name and is read again with it" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":{"$seq":[{"problem":{"code":"needs_name","message":"Give this server a name."}},
    ++ docs_preview ++ "]}}", true);
    const text = "{\"command\":\"npx\",\"args\":[\"-y\",\"@acme/docs-mcp\"]}";
    try paste(&h, text);
    try testing.expect(h.t.containsText("Give this server a name."));
    const name = try rectOf(&h, "Server name");
    try testing.expect(name.h >= 32);
    h.t.click(name.x + 8, name.y + name.h / 2);
    h.t.textOps(&.{.{ .insert = "acme-docs" }});
    h.t.advance(0.6);
    const sent = try lastSent(&h, "PreviewMcpServer");
    defer sent.deinit();
    try testing.expectEqualStrings(text, paramStr(sent.value, "text").?);
    try testing.expectEqualStrings("acme-docs", paramStr(sent.value, "name").?);
    try testing.expect(a11y(&h, "Add acme-docs") != null);
}

test "mcp add: where it is saved follows the page's project and can be switched before adding" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", true);
    try press(&h, "Add server");
    try testing.expect(a11y(&h, "This project").?.selected);
    try testing.expect(!a11y(&h, "All projects").?.selected);
    try paste(&h, "https://mcp.example.test/sse");
    {
        const sent = try lastSent(&h, "PreviewMcpServer");
        defer sent.deinit();
        try testing.expectEqualStrings("project", paramStr(sent.value, "scope").?);
    }
    try press(&h, "All projects");
    try testing.expect(a11y(&h, "All projects").?.selected);
    {
        const sent = try lastSent(&h, "PreviewMcpServer");
        defer sent.deinit();
        try testing.expectEqualStrings("user", paramStr(sent.value, "scope").?);
        // The project still counts for names already in use.
        try testing.expectEqualStrings(project_dir, paramStr(sent.value, "cwd").?);
    }
    try testing.expectEqual(@as(usize, 2), countSent(&h, "PreviewMcpServer"));
    try testing.expectEqual(@as(usize, 0), countSent(&h, "AddMcpServer"));
}

test "mcp add: with no project picked it saves for all projects, and This project is off" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", false);
    try press(&h, "Add server");
    const this_project = a11y(&h, "This project") orelse return error.MissingScope;
    try testing.expect(!this_project.enabled);
    try testing.expect(a11y(&h, "All projects").?.selected);
    try paste(&h, "https://mcp.example.test/sse");
    const sent = try lastSent(&h, "PreviewMcpServer");
    defer sent.deinit();
    try testing.expectEqualStrings("user", paramStr(sent.value, "scope").?);
    try testing.expect(param(sent.value, "cwd") == null);
}

test "mcp add: switching project drops an unconfirmed preview" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", true);
    try paste(&h, secret_paste);
    try testing.expect(a11y(&h, "Add acme-docs") != null);
    h.a.select(null, "remote-project");
    h.t.advance(0.4);
    // Its id was for the other project's file: nothing left to confirm.
    try testing.expect(a11y(&h, "Add acme-docs") == null);
    try testing.expectEqual(@as(usize, 0), countSent(&h, "AddMcpServer"));
}

test "mcp add: a failed add says so, adds no row and keeps the preview" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const why = "Couldn't add acme-docs: permission denied";
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++
        \\, "AddMcpServer":{"$err":"
    ++ why ++ "\"}}", true);
    try paste(&h, secret_paste);
    try press(&h, "Add acme-docs");
    h.t.advance(0.4);
    try testing.expect(h.t.containsText(why));
    // Not added: no row, and the preview stays to read again.
    try testing.expect(!h.t.containsText("Starts on first use"));
    try testing.expect(h.t.containsText("Saves to /synthetic/fieldnotes/.mcp.json"));
    try testing.expect(!h.t.containsText("synthetic-env-secret"));
}

/// A row's Remove, wherever the row keeps it: on the row, or in its
/// drawer (opened by clicking the server's name).
fn removeLabel(h: *Harness, name: []const u8) ![]const u8 {
    const label = try std.fmt.allocPrint(h.a.gpa, "Remove {s}", .{name});
    if (a11y(h, label) == null) if (h.t.findText(name)) |r| {
        h.t.click(r.x + r.w / 2, r.y + r.h / 2);
        h.t.advance(0.3);
    };
    return label;
}

fn pressRemove(h: *Harness, name: []const u8) !void {
    const label = try removeLabel(h, name);
    defer h.a.gpa.free(label);
    try press(h, label);
}

const three_rows =
    \\[{"name":"acme-docs","source":"project","transport":"stdio","state":"on_demand"},
    \\ {"name":"acme-wiki","source":"global","transport":"stdio","state":"on_demand"},
    \\ {"name":"acme-feed","source":"imported","transport":"http","state":"off","enabled":false}]
;

test "mcp add: Remove asks first, Keep sends nothing, and the row goes once removed" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":
    ++ three_rows ++
        \\, "RemoveMcpServer":{"$seq":[
        \\   [{"name":"acme-wiki","source":"global","transport":"stdio","state":"on_demand"},
        \\    {"name":"acme-feed","source":"imported","transport":"http","state":"off","enabled":false}],
        \\   [{"name":"acme-feed","source":"imported","transport":"http","state":"off","enabled":false}]]}}
    , true);
    {
        const label = try removeLabel(&h, "acme-docs");
        defer h.a.gpa.free(label);
        const remove = try rectOf(&h, label);
        try testing.expect(remove.h >= 32);
    }
    {
        // An imported server isn't in either file this page writes.
        const label = try removeLabel(&h, "acme-feed");
        defer h.a.gpa.free(label);
        try testing.expect(a11y(&h, label) == null);
    }

    try pressRemove(&h, "acme-docs");
    try testing.expectEqual(@as(usize, 0), countSent(&h, "RemoveMcpServer"));
    try testing.expect(h.t.containsText("Remove acme-docs from this project's .mcp.json?"));
    try press(&h, "Keep acme-docs");
    try testing.expectEqual(@as(usize, 0), countSent(&h, "RemoveMcpServer"));
    try testing.expect(a11y(&h, "Yes, remove acme-docs") == null);
    try testing.expect(h.t.hasText("acme-docs"));

    try pressRemove(&h, "acme-docs");
    try press(&h, "Yes, remove acme-docs");
    {
        const sent = try lastSent(&h, "RemoveMcpServer");
        defer sent.deinit();
        try testing.expectEqualStrings("acme-docs", paramStr(sent.value, "name").?);
        try testing.expectEqualStrings("project", paramStr(sent.value, "scope").?);
        try testing.expectEqualStrings(project_dir, paramStr(sent.value, "cwd").?);
    }
    h.t.advance(0.4);
    try testing.expect(!h.t.hasText("acme-docs"));
    try testing.expect(h.t.hasText("acme-wiki"));

    // A user-level server says so, and is removed from the user's file.
    try pressRemove(&h, "acme-wiki");
    try testing.expect(h.t.containsText("Remove acme-wiki from all your projects (~/.codegraff/mcp.json)?"));
    try press(&h, "Yes, remove acme-wiki");
    {
        const sent = try lastSent(&h, "RemoveMcpServer");
        defer sent.deinit();
        try testing.expectEqualStrings("acme-wiki", paramStr(sent.value, "name").?);
        try testing.expectEqualStrings("user", paramStr(sent.value, "scope").?);
    }
    h.t.advance(0.4);
    try testing.expect(!h.t.hasText("acme-wiki"));
    try testing.expectEqual(@as(usize, 2), countSent(&h, "RemoveMcpServer"));
}

test "mcp add: a failed remove says why and keeps the row" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    const why = "acme-docs isn't in this project's .mcp.json.";
    try openPage(&h,
        \\{"ListMcpServers":
    ++ three_rows ++
        \\, "RemoveMcpServer":{"$err":"
    ++ why ++ "\"}}", true);
    try pressRemove(&h, "acme-docs");
    try press(&h, "Yes, remove acme-docs");
    h.t.advance(0.4);
    try testing.expect(h.t.containsText(why));
    try testing.expect(h.t.hasText("acme-docs"));
    const label = try removeLabel(&h, "acme-docs");
    defer h.a.gpa.free(label);
    try testing.expect(a11y(&h, label) != null);
}

test "mcp add: the empty state offers Add server, not a terminal command" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[]}
    , true);
    try testing.expect(h.t.hasText("No MCP servers configured"));
    try testing.expect(!h.t.containsText("graff mcp add"));
    try testing.expect(!h.t.containsText("CLI"));
    try testing.expect(!h.t.containsText("terminal"));
    const add = try rectOf(&h, "Add server");
    try testing.expect(add.h >= 32);
    try press(&h, "Add server");
    try testing.expect(a11y(&h, field_label) != null);
}

test "desktop mcp-add vectors: the page shows each preview and problem the engine sends, and no secret" {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const ar = arena.allocator();
    const vector = try loadVector(ar);
    for (vector.object.get("cases").?.array.items) |case| {
        const case_name = case.object.get("name").?.string;
        errdefer std.debug.print("case: {s}\n", .{case_name});
        var reply: []const u8 = undefined;
        if (case.object.get("servers")) |servers| {
            reply = try std.fmt.allocPrint(ar,
                \\{{"previewId":"p-vector","scope":"project","savedTo":"/synthetic/fieldnotes/.mcp.json","servers":{s},"notes":[]}}
            , .{try json.Stringify.valueAlloc(ar, servers, .{})});
        } else {
            const e = case.object.get("error").?.object;
            const message = if (e.get("message")) |m| m.string else e.get("messageStartsWith").?.string;
            const problem: json.Value = blk: {
                var o: json.ObjectMap = .empty;
                try o.put(ar, "code", e.get("code").?);
                try o.put(ar, "message", .{ .string = message });
                break :blk .{ .object = o };
            };
            reply = try std.fmt.allocPrint(ar, "{{\"problem\":{s}}}", .{try json.Stringify.valueAlloc(ar, problem, .{})});
        }
        const scene = try std.fmt.allocPrint(ar,
            \\{{"ListMcpServers":[{{"name":"demo-tools","state":"ready"}}],"PreviewMcpServer":{s}}}
        , .{reply});
        var h: Harness = undefined;
        try h.init(false);
        defer h.deinit();
        try openPage(&h, scene, true);
        // The field takes what a person pastes; a control character is the
        // engine's to refuse, so stand in plain text for it here.
        var text = case.object.get("text").?.string;
        for (text) |ch| if (ch < 0x20 and ch != '\n' and ch != '\t') {
            text = "synthetic paste";
            break;
        };
        try paste(&h, text);
        if (case.object.get("servers")) |servers| {
            for (servers.array.items) |s| {
                const o = s.object;
                try testing.expect(h.t.containsText(o.get("name").?.string));
                if (o.get("url")) |u| try testing.expect(h.t.containsText(u.string));
                if (o.get("command")) |cmd| try testing.expect(h.t.containsText(cmd.string));
                inline for (.{ "args", "envNames", "headerNames", "ignored" }) |key| {
                    if (o.get(key)) |list| for (list.array.items) |item| {
                        if (!h.t.containsText(item.string)) {
                            std.debug.print("{s} not drawn: {s}\n", .{ key, item.string });
                            return error.NotDrawn;
                        }
                    };
                }
            }
            if (case.object.get("secrets")) |secrets| for (secrets.array.items) |secret| {
                if (h.t.containsText(secret.string)) {
                    std.debug.print("secret drawn: {s}\n", .{secret.string});
                    return error.SecretDrawn;
                }
            };
        } else {
            const e = case.object.get("error").?.object;
            const message = if (e.get("message")) |m| m.string else e.get("messageStartsWith").?.string;
            try testing.expect(h.t.containsText(message));
        }
    }
}

// ------------------------------------------------- breaker additions
//
// From the mutation pass (docs/test-plans/mcp-add-server.md, "Breaker").

const user_preview =
    \\{"previewId":"p-synthetic-user","scope":"user","savedTo":"~/.codegraff/mcp.json",
    \\ "servers":[{"name":"acme-docs","transport":"stdio","command":"npx","args":["-y","@acme/docs-mcp"],"envNames":["ACME_TOKEN"]}],
    \\ "notes":["runs_command"]}
;

/// The answers the fake engine held (`Engine.hold`), taken out so a test
/// can deliver them late or out of order.
fn holdReplies(h: *Harness) ![][]u8 {
    return h.a.engine.held.toOwnedSlice(h.a.engine.gpa);
}

fn deliver(h: *Harness, replies: []const []u8) !void {
    for (replies) |r| try h.a.engine.queued.append(h.a.engine.gpa, r);
}

// Mutant: a reply was taken whatever call it answered. A slow reply for
// "This project" that lands after the switch to "All projects" (and
// before that read's own reply) must not become what Add confirms.
test "mcp add: an old reply that lands after a switch of where it is saved is not the one confirmed" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":{"$seq":[
    ++ docs_preview ++ "," ++ user_preview ++
        \\]}, "AddMcpServer":
    ++ docs_row ++ "}", true);
    try press(&h, "Add server");
    const r = try rectOf(&h, field_label);
    h.t.click(r.x + 8, r.y + r.h / 2);
    // From here the engine's answers wait until the test delivers them.
    h.a.engine.hold = true;
    h.t.textOps(&.{.{ .insert = secret_paste }});
    h.t.advance(0.4);
    try testing.expectEqual(@as(usize, 1), countSent(&h, "PreviewMcpServer"));
    const first = try holdReplies(&h);
    defer h.a.engine.gpa.free(first);
    try testing.expectEqual(@as(usize, 1), first.len);
    // Switched before it lands: the second read goes, its answer held too.
    try press(&h, "All projects");
    try testing.expectEqual(@as(usize, 2), countSent(&h, "PreviewMcpServer"));
    const second = try holdReplies(&h);
    defer h.a.engine.gpa.free(second);
    try testing.expectEqual(@as(usize, 1), second.len);
    h.a.engine.hold = false;
    // The old answer lands first, then the one for All projects.
    try deliver(&h, first);
    h.t.frame();
    try deliver(&h, second);
    h.t.advance(0.3);
    try testing.expect(h.t.containsText("Saves to ~/.codegraff/mcp.json"));
    try testing.expect(!h.t.containsText("Saves to /synthetic/fieldnotes/.mcp.json"));
    try press(&h, "Add acme-docs");
    const added = try lastSent(&h, "AddMcpServer");
    defer added.deinit();
    try testing.expectEqualStrings("p-synthetic-user", paramStr(added.value, "previewId").?);
}

// Mutant: every keystroke sent the paste. Typing that doesn't pause sends
// it once, when it does.
test "mcp add: typing without a pause sends one read, after the pause" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", true);
    try press(&h, "Add server");
    const r = try rectOf(&h, field_label);
    h.t.click(r.x + 8, r.y + r.h / 2);
    for ([_][]const u8{ "npx", " -y", " @acme/docs-mcp" }) |part| {
        h.t.textOps(&.{.{ .insert = part }});
        h.t.advance(0.1);
    }
    try testing.expectEqual(@as(usize, 0), countSent(&h, "PreviewMcpServer"));
    h.t.advance(0.4);
    try testing.expectEqual(@as(usize, 1), countSent(&h, "PreviewMcpServer"));
    const sent = try lastSent(&h, "PreviewMcpServer");
    defer sent.deinit();
    try testing.expectEqualStrings("npx -y @acme/docs-mcp", paramStr(sent.value, "text").?);
}

// Mutant: Add server was offered with the engine down, where nothing it
// does can work.
test "mcp add: Add server is off while the engine is down" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}]}
    , true);
    try testing.expect(a11y(&h, "Add server").?.enabled);
    h.a.engine.state = .connecting;
    h.t.advance(0.1);
    const add = a11y(&h, "Add server") orelse return error.MissingControl;
    try testing.expect(!add.enabled);
}

// Mutant: an edit left the old preview drawn, with its Add, until the
// edit was read. What was read is for the old text.
test "mcp add: an edit takes the old preview and its Add away at once" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", true);
    try paste(&h, secret_paste);
    try testing.expect(a11y(&h, "Add acme-docs") != null);
    try press(&h, "Edit paste");
    h.t.textOps(&.{.{ .insert = " " }});
    try testing.expect(a11y(&h, "Add acme-docs") == null);
    try testing.expect(!h.t.containsText("Saves to /synthetic/fieldnotes/.mcp.json"));
}

// Mutant: arguments were drawn as bare words. One with a space in it is
// drawn quoted, so the line reads as the command that runs.
test "mcp add: an argument with a space is drawn quoted" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":{"previewId":"p-synthetic-2","scope":"project","savedTo":"/synthetic/fieldnotes/.mcp.json",
        \\   "servers":[{"name":"docs-mcp","transport":"stdio","command":"npx","args":["-y","@acme/docs-mcp","--root","./field notes"]}],
        \\   "notes":["runs_command"]}}
    , true);
    try paste(&h, "npx -y @acme/docs-mcp --root \"./field notes\"");
    try testing.expect(h.t.containsText("npx -y @acme/docs-mcp --root './field notes'"));
}

// Mutant: the scope stayed "This project" when the page's project went
// away with the panel open, and the read went out for a project with no
// folder.
test "mcp add: when the page's project goes away, it saves for all projects" {
    var h: Harness = undefined;
    try h.init(false);
    defer h.deinit();
    try openPage(&h,
        \\{"ListMcpServers":[{"name":"demo-tools","state":"ready"}],
        \\ "PreviewMcpServer":
    ++ docs_preview ++ "}", true);
    try press(&h, "Add server");
    try testing.expect(a11y(&h, "This project").?.selected);
    const all = h.a.spaces.items;
    defer h.a.spaces.items = all;
    h.a.spaces.items = all[0..0];
    h.t.advance(0.1);
    try testing.expect(a11y(&h, "All projects").?.selected);
    try testing.expect(!a11y(&h, "This project").?.enabled);
    try paste(&h, "https://mcp.example.test/sse");
    const sent = try lastSent(&h, "PreviewMcpServer");
    defer sent.deinit();
    try testing.expectEqualStrings("user", paramStr(sent.value, "scope").?);
    try testing.expect(param(sent.value, "cwd") == null);
}
