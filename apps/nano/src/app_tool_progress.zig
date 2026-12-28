//! Live `WatchToolProgress` stream for the focused chat (`crates/ui/src/state.rs`):
//! rolling tool output tails, live subagent states (`running` / `completed` /
//! `failed` / `cancelled`), `harness:build-wait` and the command it names
//! (`harness:build-wait-command`), and cross-turn `graff/waiting` background
//! subagents and jobs while a session is parked.
const std = @import("std");
const App = @import("app.zig").App;
const Allocator = std.mem.Allocator;

pub const build_wait_tool_id = "harness:build-wait";
pub const build_wait_command_tool_id = "harness:build-wait-command";
pub const graff_waiting_tool_id = "harness:graff-waiting";

pub const Item = struct {
    tool_id: []const u8,
    output: []const u8,
    state: ?[]const u8 = null,

    fn parse(raw: std.json.Value) ?Item {
        if (raw != .object) return null;
        const id = raw.object.get("toolId") orelse return null;
        if (id != .string or id.string.len == 0) return null;
        var item: Item = .{ .tool_id = id.string, .output = "" };
        if (raw.object.get("output")) |v| {
            if (v == .string) item.output = v.string;
        }
        if (raw.object.get("state")) |v| {
            if (v == .string and v.string.len > 0) item.state = v.string;
        }
        return item;
    }

    fn same(x: Item, y: Item) bool {
        return std.mem.eql(u8, x.tool_id, y.tool_id) and
            std.mem.eql(u8, x.state orelse "", y.state orelse "") and
            std.mem.eql(u8, x.output, y.output);
    }
};

pub const WaitingAgent = struct {
    id: []const u8 = "",
    name: []const u8 = "",
    model: []const u8 = "",
    task: []const u8 = "",
};

pub const WaitingJob = struct {
    id: []const u8 = "",
    command: []const u8 = "",
};

/// What waits for the build slot (#266): the earliest waiter's command, and
/// how many of the run's commands wait. `crates/proto/src/build_wait.rs`
/// `build_wait_command`; `protocol/desktop/build-wait.json` pins both.
pub const BuildWaitCommand = struct {
    command: []const u8,
    queued: u32 = 1,
};

pub const Waiting = struct {
    text: []const u8 = "",
    state: []const u8 = "parked",
    wakes: bool = true,
    agents: []WaitingAgent = &.{},
    jobs: []WaitingJob = &.{},
};

pub const State = struct {
    gpa: Allocator,
    arena: std.heap.ArenaAllocator,
    items: []Item = &.{},
    waiting: ?Waiting = null,
    build_wait_command: ?BuildWaitCommand = null,

    pub fn init(gpa: Allocator) State {
        return .{ .gpa = gpa, .arena = .init(gpa) };
    }

    pub fn deinit(s: *State) void {
        s.arena.deinit();
    }

    pub fn clear(s: *State, a: ?*App) void {
        const old = s.arena;
        s.arena = .init(s.gpa);
        s.items = &.{};
        s.waiting = null;
        s.build_wait_command = null;
        if (a) |app| app.retireArena(old) else {
            var ar = old;
            ar.deinit();
        }
    }

    pub fn find(s: *const State, tool_id: []const u8) ?Item {
        if (tool_id.len == 0) return null;
        for (s.items) |item| {
            if (std.mem.eql(u8, item.tool_id, tool_id)) return item;
        }
        return null;
    }

    pub fn replace(s: *State, a: ?*App, v: std.json.Value) !void {
        _ = try s.replaceChanged(a, v);
    }

    // The watch can repeat a complete snapshot. Compare borrowed values before
    // allocating or retiring any storage that the current frame still uses.
    fn matches(s: *const State, values: []const std.json.Value) bool {
        var i: usize = 0;
        for (values) |raw| {
            const item = Item.parse(raw) orelse continue;
            if (i >= s.items.len or !s.items[i].same(item)) return false;
            i += 1;
        }
        return i == s.items.len;
    }

    pub fn replaceChanged(s: *State, a: ?*App, v: std.json.Value) !bool {
        const values = if (v == .object) v.object.get("items") orelse return false else v;
        if (values != .array or s.matches(values.array.items)) return false;
        var next_arena: std.heap.ArenaAllocator = .init(s.gpa);
        errdefer next_arena.deinit();
        const ar = next_arena.allocator();

        var list: std.ArrayList(Item) = .empty;
        var next_waiting: ?Waiting = null;
        var next_command: ?BuildWaitCommand = null;

        for (values.array.items) |raw| {
            const item = Item.parse(raw) orelse continue;
            const dup_id = try ar.dupe(u8, item.tool_id);
            const dup_out = try ar.dupe(u8, item.output);
            const dup_state = if (item.state) |st| try ar.dupe(u8, st) else null;
            try list.append(ar, .{ .tool_id = dup_id, .output = dup_out, .state = dup_state });

            if (std.mem.eql(u8, dup_id, graff_waiting_tool_id)) {
                next_waiting = parseWaiting(ar, dup_out, dup_state) catch null;
            }
            if (next_command == null and std.mem.eql(u8, dup_id, build_wait_command_tool_id)) {
                next_command = parseBuildWaitCommand(ar, dup_out, dup_state);
            }
        }

        const old = s.arena;
        s.arena = next_arena;
        s.items = list.items;
        s.waiting = next_waiting;
        s.build_wait_command = next_command;
        if (a) |app| app.retireArena(old) else {
            var old_ar = old;
            old_ar.deinit();
        }
        return true;
    }
};

/// A reserved command record in state `waiting` whose output is a JSON object
/// with a `command` string that is more than ASCII spaces; `queued` is read
/// when it is an integer from 1 to 2^32 - 1, and is 1 otherwise.
pub fn parseBuildWaitCommand(ar: Allocator, output: []const u8, state: ?[]const u8) ?BuildWaitCommand {
    if (!std.mem.eql(u8, state orelse return null, "waiting")) return null;
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, ar, output, .{}) catch return null;
    if (parsed != .object) return null;
    const raw = parsed.object.get("command") orelse return null;
    if (raw != .string) return null;
    const command = std.mem.trim(u8, raw.string, " \t\r\n");
    if (command.len == 0) return null;
    const queued: u32 = if (parsed.object.get("queued")) |q|
        (if (q == .integer and q.integer >= 1 and q.integer <= std.math.maxInt(u32)) @intCast(q.integer) else 1)
    else
        1;
    return .{ .command = ar.dupe(u8, command) catch return null, .queued = queued };
}

fn parseWaiting(ar: Allocator, output: []const u8, state: ?[]const u8) !?Waiting {
    if (state) |st| {
        if (std.mem.eql(u8, st, "completed") or std.mem.eql(u8, st, "cancelled") or std.mem.eql(u8, st, "failed")) return null;
    }
    const trimmed = std.mem.trim(u8, output, " \t\r\n");
    if (trimmed.len == 0) return null;
    const parsed = try std.json.parseFromSliceLeaky(std.json.Value, ar, trimmed, .{});
    if (parsed != .object) return null;
    const o = parsed.object;
    const text = if (o.get("text")) |tv| (if (tv == .string) try ar.dupe(u8, tv.string) else "") else "";
    const wakes = if (o.get("wakes")) |wv| (if (wv == .bool) wv.bool else true) else true;

    var agents: std.ArrayList(WaitingAgent) = .empty;
    if (o.get("agents")) |av| if (av == .array) {
        for (av.array.items) |item| {
            if (item != .object) continue;
            const ao = item.object;
            const id = strField(ao, "subagentId") orelse strField(ao, "agentId") orelse try idField(ar, ao, "id");
            const name = strField(ao, "name") orelse strField(ao, "label") orelse "";
            const model = strField(ao, "model") orelse "";
            const task = strField(ao, "task") orelse strField(ao, "description") orelse "";
            if (id.len == 0 and name.len == 0 and task.len == 0) continue;
            try agents.append(ar, .{
                .id = try ar.dupe(u8, id),
                .name = try ar.dupe(u8, name),
                .model = try ar.dupe(u8, model),
                .task = try ar.dupe(u8, task),
            });
        }
    };

    var jobs: std.ArrayList(WaitingJob) = .empty;
    if (o.get("jobs")) |jv| if (jv == .array) {
        for (jv.array.items) |item| {
            if (item != .object) continue;
            const jo = item.object;
            const id = strField(jo, "jobId") orelse try idField(ar, jo, "id");
            const cmd = strField(jo, "command") orelse strField(jo, "label") orelse strField(jo, "title") orelse "";
            if (id.len == 0 and cmd.len == 0) continue;
            try jobs.append(ar, .{
                .id = try ar.dupe(u8, id),
                .command = try ar.dupe(u8, cmd),
            });
        }
    };

    if (text.len == 0 and agents.items.len == 0 and jobs.items.len == 0) return null;
    return .{
        .text = text,
        .state = state orelse "parked",
        .wakes = wakes,
        .agents = agents.items,
        .jobs = jobs.items,
    };
}

fn strField(o: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const v = o.get(key) orelse return null;
    return if (v == .string and v.string.len > 0) v.string else null;
}

fn idField(ar: Allocator, o: std.json.ObjectMap, key: []const u8) ![]const u8 {
    const value = o.get(key) orelse return "";
    return switch (value) {
        .string => value.string,
        .integer => try std.fmt.allocPrint(ar, "{d}", .{value.integer}),
        else => "",
    };
}

test "809 progress snapshots accept RPC envelopes and numeric waiting identities" {
    const testing = std.testing;
    var state: State = .init(testing.allocator);
    defer state.deinit();
    const parsed = try std.json.parseFromSlice(std.json.Value, testing.allocator,
        \\{"items":[{"toolId":"agent","output":"Synthetic live tail","state":"running"},
        \\{"toolId":"harness:graff-waiting","state":"waking","output":"{\"wakes\":true,\"agents\":[{\"id\":2,\"subagentId\":\"child-doc\",\"label\":\"Verifier\"}],\"jobs\":[{\"id\":1,\"command\":\"zig build test\"}]}"}]}
    , .{});
    defer parsed.deinit();
    try state.replace(null, parsed.value);
    try testing.expectEqualStrings("Synthetic live tail", state.find("agent").?.output);
    try testing.expectEqualStrings("child-doc", state.waiting.?.agents[0].id);
    try testing.expectEqualStrings("Verifier", state.waiting.?.agents[0].name);
    try testing.expectEqualStrings("1", state.waiting.?.jobs[0].id);
    const cleared = try std.json.parseFromSlice(std.json.Value, testing.allocator, "{\"items\":[]}", .{});
    defer cleared.deinit();
    try state.replace(null, cleared.value);
    try testing.expect(state.waiting == null);
    try testing.expect(state.find("agent") == null);
}
