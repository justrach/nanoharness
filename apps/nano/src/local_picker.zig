//! Graff's catalog names the running server. The target Mac also knows
//! which installed models it can start without a download.
const std = @import("std");
const App = @import("app.zig").App;
const native = @import("native_flint.zig");
const Kind = native.ModelKind;
const requests = @import("requests.zig");
const rpc = @import("rpc.zig");
const workspace = @import("workspace.zig");

fn host(a: *const App) ?[]const u8 {
    if (a.selected) |id| return (a.findChat(id) orelse return null).device_id;
    return a.draftDevice();
}

fn pane(a: *const App) u64 {
    if (a.tabs.layout()) |split| return split.identities[split.focus];
    if (a.tabs.active >= a.tabs.identities.items.len) return 0;
    return a.tabs.identities.items[a.tabs.active].pane;
}

fn relevant(a: *const App) bool {
    if (a.picker == .none or !a.engine.up() or a.view.settings_open or @import("app_agent.zig").chatMode(a)) return false;
    if (std.mem.eql(u8, a.target().harness, "graff")) return true;
    if (a.selected == null and a.view.model_picker.starred) {
        for (a.view.model_picker.shown_starred.items) |f| if (std.mem.eql(u8, f.harness, "graff")) return true;
    }
    return false;
}

pub const State = struct {
    device: ?[]u8 = null,
    chat: ?[]u8 = null,
    pane_id: u64 = 0,
    generation: u64 = 0,
    request: ?u64 = null,
    choosing: ?Kind = null,
    available: std.EnumSet(Kind) = .empty,
    running: ?Kind = null,
    supported: bool = false,
    message: std.ArrayList(u8) = .empty,

    pub fn clear(s: *State, gpa: std.mem.Allocator) void {
        if (s.device) |d| gpa.free(d);
        if (s.chat) |id| gpa.free(id);
        s.message.deinit(gpa);
        // Do not interrupt a server startup when dismissing a picker.
        // Its late reply cannot match a later request ID.
        s.* = .{};
    }

    fn current(s: *const State, a: *const App) bool {
        if (s.device == null or !relevant(a) or s.generation != a.engine_start.connection_generation or s.pane_id != pane(a)) return false;
        if (!std.mem.eql(u8, s.device.?, host(a) orelse return false)) return false;
        return if (a.selected) |id| std.mem.eql(u8, s.chat orelse return false, id) else s.chat == null;
    }

    pub fn target(s: *const State, a: *const App) ?[]const u8 {
        const device = s.device orelse return null;
        return if (std.mem.eql(u8, device, a.device_id orelse "")) null else device;
    }

    pub fn sync(s: *State, a: *App) void {
        if (s.current(a)) return;
        if (s.device != null) s.clear(a.gpa);
        if (!relevant(a)) return;
        const device = host(a) orelse return;
        s.device = a.gpa.dupe(u8, device) catch return;
        if (a.selected) |id| s.chat = a.gpa.dupe(u8, id) catch return s.clear(a.gpa);
        s.pane_id = pane(a);
        s.generation = a.engine_start.connection_generation;
        s.request = a.send_(requests.nativeFlintStatus(s.target(a)), .of(App, a, onStatus));
    }

    fn onStatus(a: *App, id: u64, r: rpc.Reply) void {
        const p = &a.view.model_picker;
        const s = &p.local;
        if (s.request != id or !s.current(a)) return;
        s.request = null;
        defer a.redraw();
        if (r != .ok) return;
        var st: native.Status = .{};
        defer st.deinit(a.gpa);
        st.replaceFromJson(a.gpa, r.ok) catch return;
        // A custom NanoAttention endpoint owns its catalog, even when
        // the host also has compatible weights installed.
        if (!st.platform_supported or st.external_override) return;
        s.supported = true;
        if (st.state == .running) s.running = st.model_kind;
        for (Kind.all) |kind| {
            // The engine picks the saved context and revalidates it. A running
            // model's context says nothing about the next model's budget.
            if (kind == s.running or native.canStartFor(&st, kind, native.context_presets[0], false))
                s.available.insert(kind);
        }
        p.detail = null;
        p.hover_target = null;
        @import("view_picker.zig").refreshLocalRows(a);
    }

    /// A remote host's status overrides stale local routes from ListModels.
    pub fn merge(s: *const State, gpa: std.mem.Allocator, catalog: []const workspace.Model) ![]const workspace.Model {
        if (!s.supported) return catalog;
        var list: std.ArrayList(workspace.Model) = .empty;
        try list.ensureTotalCapacity(gpa, catalog.len + Kind.all.len);
        for (catalog) |model| if (Kind.fromModelId(model.id) == null) {
            list.appendAssumeCapacity(model);
        };
        for (Kind.all) |kind| if (s.available.contains(kind)) {
            list.appendAssumeCapacity(.{ .id = kind.modelId(), .label = kind.label(), .billing = "local" });
        };
        return list.items;
    }

    pub fn choice(s: *const State, row: @import("model_picker.zig").Row) ?Kind {
        if (row.header != null or !std.mem.eql(u8, row.harness, "graff")) return null;
        const kind = Kind.fromModelId(row.model.id) orelse return null;
        return if (s.available.contains(kind)) kind else null;
    }

    fn fail(s: *State, a: *App, reason: []const u8) void {
        s.message.clearRetainingCapacity();
        s.message.appendSlice(a.gpa, reason) catch {};
        a.redraw();
    }

    pub fn choose(s: *State, a: *App, kind: Kind) void {
        if (s.request != null or !s.current(a) or !s.available.contains(kind)) return;
        // Also guard between tool calls, when a working local chat has no
        // active inference. The engine still checks for concurrent requests.
        for (a.sessions.items) |session| {
            if (session.status != .working) continue;
            const ch = a.findChat(session.chat_id) orelse continue;
            if (!std.mem.eql(u8, ch.device_id orelse continue, s.device.?)) continue;
            if (!std.mem.eql(u8, ch.harness orelse "graff", "graff")) continue;
            const used = Kind.fromModelId(ch.model orelse continue) orelse continue;
            if (used != kind) return s.fail(a, "Another chat is using this Mac’s local model. Wait for it to finish, then switch.");
        }
        s.message.clearRetainingCapacity();
        s.request = a.send_(requests.ensureNativeModel(kind.wire(), s.target(a)), .of(App, a, onChosen)) orelse
            return s.fail(a, "Couldn’t reach the selected Mac. Check the connection and try again.");
        s.choosing = kind;
        a.redraw();
    }

    fn onChosen(a: *App, id: u64, r: rpc.Reply) void {
        const p = &a.view.model_picker;
        const s = &p.local;
        if (s.request != id or !s.current(a)) return;
        const kind = s.choosing orelse return;
        s.request = null;
        s.choosing = null;
        if (p.pending != null or p.stage != null or p.comparison.count != 0) return;
        if (r == .err) return s.fail(a, r.err);
        if (r != .ok or !confirmed(r.ok, kind))
            return s.fail(a, "The Mac didn’t confirm the switch. Check Settings → Agents → NanoAttention on that Mac.");
        if (a.selected == null and !std.mem.eql(u8, a.new_harness, "graff")) a.setHarness("graff");
        a.pickModel(kind.modelId());
        a.view.focus_composer = true;
        _ = @import("model_picker.zig").refreshCatalog(a, "graff");
        a.redraw();
    }
};

fn confirmed(value: std.json.Value, kind: Kind) bool {
    if (value != .object) return false;
    const state = value.object.get("state") orelse return false;
    const model = value.object.get("modelKind") orelse return false;
    const id = value.object.get("modelId") orelse return false;
    return state == .string and std.mem.eql(u8, state.string, "running") and
        model == .string and std.mem.eql(u8, model.string, kind.wire()) and
        id == .string and std.mem.eql(u8, id.string, kind.modelId()[native.provider.len + 1 ..]);
}
