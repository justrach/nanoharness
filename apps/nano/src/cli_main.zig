//! Standalone native Zig CLI & launcher for Harness (`harness` executable).
//! Replaces `apps/harness` (Rust) while forwarding `headless` and `exo-acp` to
//! the sibling `harness-engine` binary, and serving `mcp`, `visual-check`,
//! `preview-servers`, `preview-daemon`, `update-daemon`, `status`, `sync`,
//! `sweep-caches`, `login`, `logout`, `daemon`, and `update` natively in Zig.
const std = @import("std");
const builtin = @import("builtin");
const Io = std.Io;
const Allocator = std.mem.Allocator;
const Map = std.process.Environ.Map;
const build_info = @import("build_info");
const engine_cli = @import("engine_cli.zig");
const engine_binary = @import("engine_binary.zig");
const cli_open = @import("cli_open.zig");
const engine_daemon = @import("engine_daemon.zig");
const mcp_server = @import("mcp_server.zig");
const updates_host = @import("updates_host.zig");
const visual_luau = @import("visual_luau.zig");
const preview_catalog = @import("preview/catalog.zig");
const preview_service = @import("preview/service.zig");
const cua_proxy = @import("cua/proxy.zig");
const cua_ctl = @import("cua/ctl.zig");

const default_ipc_port: u16 = 27664;
const default_edge_url = "https://edge.codegraff.com";

pub const usage =
    \\CodeGraff: native workspace for coding agents, by Standard Harness
    \\
    \\Usage: harness [OPTIONS] [FOLDER|URL]
    \\       harness <COMMAND>
    \\
    \\Commands:
    \\  headless         Run the engine without a UI
    \\                   (--opt-in AGENT, repeatable; also HARNESS_OPTED_IN)
    \\  login            Sign in and enable sync on the next engine start
    \\  logout           Remove the saved session and return to local-only
    \\  status           Show workspace mode, optional auth, and engine status
    \\  sync             Show live sync state from the running engine
    \\  sweep-caches [--dry-run]
    \\                   Remove build output (target, node_modules, ...) from
    \\                   idle worktrees the engine created
    \\  mcp              Serve the CodeGraff MCP server on stdin/stdout
    \\  cua mcp          Run the Computer Use MCP proxy on stdin/stdout (--turn-scoped)
    \\  cua ctl          Control Computer Use (status|stop|open|off|allow|grant)
    \\  daemon           install | uninstall | start | stop | restart | status
    \\  update [--check] Check for or apply a release update
    \\  visual-check     Validate a Luau show_visual script on stdin
    \\  preview-servers  Scan local loopback HTTP dev servers as JSON
    \\  preview-daemon   Run the preview discovery + proxy daemon
    \\  update-daemon    Run the release check/update daemon
    \\  help             Show this help message
    \\
    \\Options:
    \\  -h, --help       Show this help message
    \\  -V, --version    Print version
    \\
;

pub const CuaCtlAction = union(enum) {
    status,
    stop,
    open,
    off: enum { input, whole_screen },
    allow: enum { input, whole_screen, @"resume" },
    grant: enum { accessibility, screen },
};

pub const CuaAction = union(enum) {
    mcp: struct { turn_scoped: bool = false },
    ctl: struct {
        cmd: CuaCtlAction,
        json: bool = false,
        from: []const u8 = "harness cua ctl",
    },
};

pub const Action = union(enum) {
    version,
    help,
    headed: struct { open_arg: ?[]const u8 = null },
    engine: struct { subcmd: []const u8, rest: []const []const u8 },
    mcp,
    status,
    sync,
    sweep_caches: struct { dry_run: bool = false },
    login,
    logout,
    appshot,
    daemon: engine_cli.DaemonAction,
    update: struct { check: bool = false },
    visual_check,
    preview_servers: struct { ignore_pid: u32 = 0 },
    preview_daemon: struct {
        port: u16 = preview_catalog.proxy_port_default,
        catalog_file: ?[]const u8 = null,
        device_id: []const u8 = "local",
        device_name: []const u8 = "CodeGraff",
    },
    update_daemon: struct { edge_url: ?[]const u8 = null },
    cua: CuaAction,
};

pub const ParseOutcome = union(enum) {
    ok: Action,
    bad_arg: []const u8,
    missing_value: []const u8,
    missing_daemon_action,
    unknown_daemon_action: []const u8,
};

/// Bundled Graff releases before native discovery start this exact private
/// link as `nanocua mcp [--turn-scoped]`. Keep the ordinary workspace MCP
/// entry point separate, including when called from another symlink.
pub fn parseInvocation(program: []const u8, args: []const []const u8) ParseOutcome {
    if (builtin.os.tag == .macos and std.mem.endsWith(u8, program, "/Contents/Resources/bin/nanocua.app/Contents/MacOS/nanocua"))
        return parseCuaArgs(args);
    return parseArgs(args);
}

pub fn parseArgs(args: []const []const u8) ParseOutcome {
    if (args.len == 0) return .{ .ok = .{ .headed = .{} } };
    const first = args[0];
    const rest = args[1..];

    if (std.mem.eql(u8, first, "--version") or std.mem.eql(u8, first, "-V") or std.mem.eql(u8, first, "version")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .version };
    }
    if (std.mem.eql(u8, first, "--help") or std.mem.eql(u8, first, "-h") or std.mem.eql(u8, first, "help")) {
        return .{ .ok = .help };
    }
    if (std.mem.eql(u8, first, "headless") or std.mem.eql(u8, first, "exo-acp")) {
        return .{ .ok = .{ .engine = .{ .subcmd = first, .rest = rest } } };
    }
    if (std.mem.eql(u8, first, "mcp")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .mcp };
    }
    if (std.mem.eql(u8, first, "status")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .status };
    }
    if (std.mem.eql(u8, first, "sync")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .sync };
    }
    if (std.mem.eql(u8, first, "sweep-caches")) {
        var dry_run = false;
        for (rest) |arg| {
            if (std.mem.eql(u8, arg, "--dry-run")) {
                dry_run = true;
            } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
                return .{ .ok = .help };
            } else {
                return .{ .bad_arg = arg };
            }
        }
        return .{ .ok = .{ .sweep_caches = .{ .dry_run = dry_run } } };
    }
    if (std.mem.eql(u8, first, "login")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .login };
    }
    if (std.mem.eql(u8, first, "logout")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .logout };
    }
    if (std.mem.eql(u8, first, "appshot")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .appshot };
    }
    if (std.mem.eql(u8, first, "visual-check")) {
        if (rest.len > 0) return .{ .bad_arg = rest[0] };
        return .{ .ok = .visual_check };
    }
    if (std.mem.eql(u8, first, "daemon")) {
        if (rest.len == 0) return .missing_daemon_action;
        const act = std.meta.stringToEnum(engine_cli.DaemonAction, rest[0]) orelse return .{ .unknown_daemon_action = rest[0] };
        if (rest.len > 1) return .{ .bad_arg = rest[1] };
        return .{ .ok = .{ .daemon = act } };
    }
    if (std.mem.eql(u8, first, "update")) {
        var check = false;
        for (rest) |arg| {
            if (std.mem.eql(u8, arg, "--check")) {
                check = true;
            } else if (std.mem.eql(u8, arg, "-h") or std.mem.eql(u8, arg, "--help")) {
                return .{ .ok = .help };
            } else {
                return .{ .bad_arg = arg };
            }
        }
        return .{ .ok = .{ .update = .{ .check = check } } };
    }
    if (std.mem.eql(u8, first, "preview-servers")) {
        var ignore_pid: u32 = 0;
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            if (std.mem.eql(u8, rest[i], "--ignore-pid")) {
                i += 1;
                if (i >= rest.len) return .{ .missing_value = "--ignore-pid" };
                ignore_pid = std.fmt.parseInt(u32, rest[i], 10) catch return .{ .bad_arg = rest[i] };
            } else {
                return .{ .bad_arg = rest[i] };
            }
        }
        return .{ .ok = .{ .preview_servers = .{ .ignore_pid = ignore_pid } } };
    }
    if (std.mem.eql(u8, first, "preview-daemon")) {
        var port: u16 = preview_catalog.proxy_port_default;
        var catalog_file: ?[]const u8 = null;
        var device_id: []const u8 = "local";
        var device_name: []const u8 = "CodeGraff";
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            const flag = rest[i];
            if (std.mem.eql(u8, flag, "--port")) {
                i += 1;
                if (i >= rest.len) return .{ .missing_value = flag };
                port = std.fmt.parseInt(u16, rest[i], 10) catch return .{ .bad_arg = rest[i] };
            } else if (std.mem.eql(u8, flag, "--catalog")) {
                i += 1;
                if (i >= rest.len) return .{ .missing_value = flag };
                catalog_file = rest[i];
            } else if (std.mem.eql(u8, flag, "--device-id")) {
                i += 1;
                if (i >= rest.len) return .{ .missing_value = flag };
                device_id = rest[i];
            } else if (std.mem.eql(u8, flag, "--device-name")) {
                i += 1;
                if (i >= rest.len) return .{ .missing_value = flag };
                device_name = rest[i];
            } else {
                return .{ .bad_arg = flag };
            }
        }
        return .{ .ok = .{ .preview_daemon = .{
            .port = port,
            .catalog_file = catalog_file,
            .device_id = device_id,
            .device_name = device_name,
        } } };
    }
    if (std.mem.eql(u8, first, "update-daemon")) {
        var edge_url: ?[]const u8 = null;
        var i: usize = 0;
        while (i < rest.len) : (i += 1) {
            if (std.mem.eql(u8, rest[i], "--edge-url")) {
                i += 1;
                if (i >= rest.len) return .{ .missing_value = "--edge-url" };
                edge_url = rest[i];
            } else {
                return .{ .bad_arg = rest[i] };
            }
        }
        return .{ .ok = .{ .update_daemon = .{ .edge_url = edge_url } } };
    }
    if (std.mem.eql(u8, first, "cua")) {
        return parseCuaArgs(rest);
    }
    if (first.len > 0 and first[0] == '-') return .{ .bad_arg = first };
    if (rest.len > 0) return .{ .bad_arg = rest[0] };
    return .{ .ok = .{ .headed = .{ .open_arg = first } } };
}

fn parseCuaArgs(rest: []const []const u8) ParseOutcome {
    if (rest.len == 0) return .{ .missing_value = "cua" };
    const sub = rest[0];
    const sub_rest = rest[1..];
    if (std.mem.eql(u8, sub, "mcp")) {
        var turn_scoped = false;
        for (sub_rest) |arg| {
            if (std.mem.eql(u8, arg, "--turn-scoped")) {
                turn_scoped = true;
            } else {
                return .{ .bad_arg = arg };
            }
        }
        return .{ .ok = .{ .cua = .{ .mcp = .{ .turn_scoped = turn_scoped } } } };
    }
    if (std.mem.eql(u8, sub, "ctl")) {
        var json = false;
        var from: []const u8 = "harness cua ctl";
        var pos: [3][]const u8 = undefined;
        var npos: usize = 0;
        for (sub_rest) |arg| {
            if (std.mem.eql(u8, arg, "--json")) {
                json = true;
            } else if (std.mem.startsWith(u8, arg, "--from=")) {
                from = arg["--from=".len..];
            } else if (arg.len > 0 and arg[0] == '-') {
                return .{ .bad_arg = arg };
            } else {
                if (npos >= pos.len) return .{ .bad_arg = arg };
                pos[npos] = arg;
                npos += 1;
            }
        }
        if (npos == 0) return .{ .missing_value = "ctl" };
        const verb = pos[0];
        if (std.mem.eql(u8, verb, "status")) {
            if (npos > 1) return .{ .bad_arg = pos[1] };
            return .{ .ok = .{ .cua = .{ .ctl = .{ .cmd = .status, .json = json, .from = from } } } };
        }
        if (std.mem.eql(u8, verb, "stop")) {
            if (npos > 1) return .{ .bad_arg = pos[1] };
            return .{ .ok = .{ .cua = .{ .ctl = .{ .cmd = .stop, .json = json, .from = from } } } };
        }
        if (std.mem.eql(u8, verb, "open")) {
            if (npos > 1) return .{ .bad_arg = pos[1] };
            return .{ .ok = .{ .cua = .{ .ctl = .{ .cmd = .open, .json = json, .from = from } } } };
        }
        if (std.mem.eql(u8, verb, "off")) {
            if (npos < 2) return .{ .missing_value = "off" };
            if (npos > 2) return .{ .bad_arg = pos[2] };
            const cmd: CuaCtlAction = if (std.mem.eql(u8, pos[1], "input"))
                .{ .off = .input }
            else if (std.mem.eql(u8, pos[1], "whole_screen"))
                .{ .off = .whole_screen }
            else
                return .{ .bad_arg = pos[1] };
            return .{ .ok = .{ .cua = .{ .ctl = .{ .cmd = cmd, .json = json, .from = from } } } };
        }
        if (std.mem.eql(u8, verb, "allow")) {
            if (npos < 2) return .{ .missing_value = "allow" };
            if (npos > 2) return .{ .bad_arg = pos[2] };
            const cmd: CuaCtlAction = if (std.mem.eql(u8, pos[1], "input"))
                .{ .allow = .input }
            else if (std.mem.eql(u8, pos[1], "whole_screen"))
                .{ .allow = .whole_screen }
            else if (std.mem.eql(u8, pos[1], "resume"))
                .{ .allow = .@"resume" }
            else
                return .{ .bad_arg = pos[1] };
            return .{ .ok = .{ .cua = .{ .ctl = .{ .cmd = cmd, .json = json, .from = from } } } };
        }
        if (std.mem.eql(u8, verb, "grant")) {
            if (npos < 2) return .{ .missing_value = "grant" };
            if (npos > 2) return .{ .bad_arg = pos[2] };
            const cmd: CuaCtlAction = if (std.mem.eql(u8, pos[1], "accessibility"))
                .{ .grant = .accessibility }
            else if (std.mem.eql(u8, pos[1], "screen"))
                .{ .grant = .screen }
            else
                return .{ .bad_arg = pos[1] };
            return .{ .ok = .{ .cua = .{ .ctl = .{ .cmd = cmd, .json = json, .from = from } } } };
        }
        return .{ .bad_arg = verb };
    }
    return .{ .bad_arg = sub };
}

pub const WaitForExitParse = union(enum) {
    ok: struct { pid: ?u32, rest: []const []const u8 },
    missing_value: []const u8,
    bad_arg: []const u8,
};

pub fn stripWaitForExit(args: []const []const u8) WaitForExitParse {
    if (args.len > 0 and std.mem.eql(u8, args[0], "--wait-for-exit")) {
        if (args.len < 2) return .{ .missing_value = "--wait-for-exit" };
        const pid = std.fmt.parseInt(u32, args[1], 10) catch return .{ .bad_arg = args[1] };
        return .{ .ok = .{ .pid = pid, .rest = args[2..] } };
    }
    return .{ .ok = .{ .pid = null, .rest = args } };
}

fn waitForExitProcess(arena: Allocator, io: Io, pid: u32) void {
    if (comptime builtin.os.tag != .windows) return;
    const w = struct {
        const SYNCHRONIZE: u32 = 0x0010_0000;
        extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;
        extern "kernel32" fn OpenProcess(dwDesiredAccess: u32, bInheritHandle: i32, dwProcessId: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn WaitForSingleObject(hHandle: *anyopaque, dwMilliseconds: u32) callconv(.winapi) u32;
        extern "kernel32" fn CloseHandle(hObject: *anyopaque) callconv(.winapi) i32;
    };
    if (pid != w.GetCurrentProcessId()) {
        if (w.OpenProcess(w.SYNCHRONIZE, 0, pid)) |proc_handle| {
            defer _ = w.CloseHandle(proc_handle);
            _ = w.WaitForSingleObject(proc_handle, 60_000);
        }
    }
    const self_exe = std.process.executablePathAlloc(io, arena) catch return;
    const dir = std.fs.path.dirname(self_exe) orelse return;
    for ([_][]const u8{ "harness.exe.old", "harness-nano.exe.old", "harness-engine.exe.old", "WebView2Loader.dll.old" }) |old_name| {
        const old_path = std.fs.path.join(arena, &.{ dir, old_name }) catch continue;
        Io.Dir.cwd().deleteFile(io, old_path) catch {};
    }
}

pub fn main(init: std.process.Init) !void {
    if (comptime builtin.os.tag == .windows) attachParentConsole();
    const code = try run(init);
    if (code != 0) std.process.exit(code);
}

fn run(init: std.process.Init) !u8 {
    const gpa = init.gpa;
    const arena = init.arena.allocator();
    const io = init.io;
    const env = init.environ_map;
    const all_args = try init.minimal.args.toSlice(arena);
    const args: []const []const u8 = if (all_args.len > 1) all_args[1..] else &.{};
    if (comptime builtin.os.tag == .windows) {
        const update = @import("windows_update.zig");
        if (args.len > 0 and std.mem.eql(u8, args[0], update.helper_flag)) {
            update.runHelper(arena, io, env, args[1..]) catch |err| {
                std.log.err("Windows update: {t}", .{err});
                return 1;
            };
            return 0;
        }
    }

    var out_buf: [65536]u8 = undefined;
    var err_buf: [8192]u8 = undefined;
    var stdout_w = Io.File.stdout().writerStreaming(io, &out_buf);
    var stderr_w = Io.File.stderr().writerStreaming(io, &err_buf);
    const out = &stdout_w.interface;
    const err_w = &stderr_w.interface;

    const wait_split = switch (stripWaitForExit(args)) {
        .ok => |v| v,
        .missing_value => |flag| {
            try err_w.print("error: a value is required for '{s}'\n", .{flag});
            try err_w.flush();
            return 2;
        },
        .bad_arg => |arg| {
            try err_w.print("error: unexpected argument '{s}'\n", .{arg});
            try err_w.flush();
            return 2;
        },
    };
    if (wait_split.pid) |pid| waitForExitProcess(arena, io, pid);

    const action: Action = switch (parseInvocation(if (all_args.len == 0) "" else all_args[0], wait_split.rest)) {
        .ok => |a| a,
        .bad_arg => |arg| {
            try err_w.print("error: unexpected argument '{s}'\n", .{arg});
            try err_w.flush();
            return 2;
        },
        .missing_value => |flag| {
            try err_w.print("error: a value is required for '{s}'\n", .{flag});
            try err_w.flush();
            return 2;
        },
        .missing_daemon_action => {
            try err_w.writeAll("error: `harness daemon` requires an action: install | uninstall | start | stop | restart | status\n");
            try err_w.flush();
            return 2;
        },
        .unknown_daemon_action => |act| {
            try err_w.print("error: unknown daemon action '{s}'\n", .{act});
            try err_w.flush();
            return 2;
        },
    };

    switch (action) {
        .version => {
            try out.print("harness {s}\n", .{build_info.version});
            try out.flush();
            return 0;
        },
        .help => {
            try out.writeAll(usage);
            try out.flush();
            return 0;
        },
        .engine => |eng| return runEngineBinary(gpa, arena, io, env, eng.subcmd, eng.rest, err_w),
        .mcp => {
            mcp_server.serveStdio(gpa, io, env) catch |e| {
                try err_w.print("harness mcp: {t}\n", .{e});
                try err_w.flush();
                return 1;
            };
            return 0;
        },
        .status, .sync, .sweep_caches, .login, .logout => {
            var in_buf: [8192]u8 = undefined;
            var stdin_r = Io.File.stdin().readerStreaming(io, &in_buf);
            const ctx: engine_cli.Context = .{
                .gpa = gpa,
                .io = io,
                .env = env,
                .port = ipcPortFrom(env),
                .out = out,
                .in = &stdin_r.interface,
                .interactive = stdinIsTty(),
                .err = err_w,
            };
            return switch (action) {
                .status => try engine_cli.status(ctx),
                .sync => try engine_cli.sync(ctx),
                .sweep_caches => |sc| try engine_cli.sweepCaches(ctx, sc.dry_run),
                .login => try engine_cli.login(ctx),
                .logout => try engine_cli.logout(ctx),
                else => unreachable,
            };
        },
        .daemon => |da| {
            const data_dir = try engine_cli.resolveDataDir(gpa, io, env);
            defer gpa.free(data_dir);
            return try engine_daemon.main(gpa, io, env, data_dir, da, out);
        },
        .update => |upd| {
            const edge_url = edgeUrlFrom(env);
            const data_dir = engine_cli.resolveDataDir(gpa, io, env) catch null;
            defer if (data_dir) |d| gpa.free(d);
            const code = try updates_host.runUpdateCli(gpa, io, edge_url, data_dir, upd.check, out, err_w);
            try out.flush();
            try err_w.flush();
            return code;
        },
        .visual_check => return runVisualCheck(gpa, io, err_w),
        .preview_servers => |ps| {
            try preview_service.runServersScan(gpa, io, ps.ignore_pid, out);
            try out.flush();
            return 0;
        },
        .preview_daemon => |pd| {
            try preview_service.runDaemon(gpa, io, pd.port, pd.catalog_file, pd.device_id, pd.device_name);
            return 0;
        },
        .update_daemon => |ud| {
            try updates_host.runUpdateDaemon(gpa, io, ud.edge_url orelse edgeUrlFrom(env));
            return 0;
        },
        .appshot => return runAppshot(gpa, io, env, err_w),
        .cua => |cua_act| return runCua(gpa, arena, env, cua_act, err_w),
        .headed => |h| return runHeaded(gpa, arena, io, env, progName(all_args), h.open_arg, err_w),
    }
}

/// What the person typed to run this (`codegraff`, `harness`), for messages.
fn progName(all_args: []const []const u8) []const u8 {
    if (all_args.len == 0) return "harness";
    const base = std.fs.path.basename(all_args[0]);
    const stem = if (std.mem.endsWith(u8, base, ".exe")) base[0 .. base.len - 4] else base;
    return if (stem.len == 0) "harness" else stem;
}

fn ipcPortFrom(env: *const Map) u16 {
    if (env.get("HARNESS_IPC_PORT")) |raw| {
        const trimmed = std.mem.trim(u8, raw, " \t\r\n");
        if (trimmed.len > 0) return std.fmt.parseInt(u16, trimmed, 10) catch default_ipc_port;
    }
    return default_ipc_port;
}

fn edgeUrlFrom(env: *const Map) []const u8 {
    if (env.get("HARNESS_EDGE_URL")) |raw| {
        const t = std.mem.trim(u8, raw, " \t\r\n");
        if (t.len > 0) return t;
    }
    return default_edge_url;
}

fn stdinIsTty() bool {
    if (comptime builtin.os.tag == .windows) {
        const w = struct {
            const STD_INPUT_HANDLE: u32 = @bitCast(@as(i32, -10));
            extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;
            extern "kernel32" fn GetConsoleMode(hConsoleHandle: *anyopaque, lpMode: *u32) callconv(.winapi) i32;
        };
        const h = w.GetStdHandle(w.STD_INPUT_HANDLE) orelse return false;
        const invalid: *anyopaque = @ptrFromInt(std.math.maxInt(usize));
        if (h == invalid) return false;
        var mode: u32 = 0;
        return w.GetConsoleMode(h, &mode) != 0;
    }
    return std.c.isatty(0) != 0;
}

fn attachParentConsole() void {
    const w = struct {
        const ATTACH_PARENT_PROCESS: u32 = 0xFFFF_FFFF;
        const STD_INPUT_HANDLE: u32 = @bitCast(@as(i32, -10));
        const STD_OUTPUT_HANDLE: u32 = @bitCast(@as(i32, -11));
        const STD_ERROR_HANDLE: u32 = @bitCast(@as(i32, -12));
        extern "kernel32" fn AttachConsole(dwProcessId: u32) callconv(.winapi) i32;
        extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) ?*anyopaque;
        extern "kernel32" fn SetStdHandle(nStdHandle: u32, hHandle: *anyopaque) callconv(.winapi) i32;
    };
    const invalid: *anyopaque = @ptrFromInt(std.math.maxInt(usize));
    const ids = [_]u32{ w.STD_INPUT_HANDLE, w.STD_OUTPUT_HANDLE, w.STD_ERROR_HANDLE };
    var saved: [3]?*anyopaque = undefined;
    for (ids, 0..) |id, i| saved[i] = w.GetStdHandle(id);
    if (w.AttachConsole(w.ATTACH_PARENT_PROCESS) != 0) {
        for (ids, saved) |id, h_opt| {
            if (h_opt) |h| {
                if (h != invalid) _ = w.SetStdHandle(id, h);
            }
        }
    }
}

fn runVisualCheck(gpa: Allocator, io: Io, err_w: *Io.Writer) !u8 {
    var in_buf: [16384]u8 = undefined;
    var reader = Io.File.stdin().readerStreaming(io, &in_buf);
    var aw: Io.Writer.Allocating = .init(gpa);
    defer aw.deinit();
    _ = reader.interface.streamRemaining(&aw.writer) catch |err| {
        try err_w.print("harness visual-check: reading stdin failed: {t}\n", .{err});
        try err_w.flush();
        return 1;
    };
    if (visual_luau.check(gpa, aw.written())) |msg| {
        defer gpa.free(msg);
        try err_w.print("{s}\n", .{msg});
        try err_w.flush();
        return 1;
    }
    return 0;
}

fn packUnixSunPath(sock_path: []const u8, dest: *[108]u8) error{NameTooLong}!usize {
    if (sock_path.len >= dest.len) return error.NameTooLong;
    @memset(dest, 0);
    @memcpy(dest[0..sock_path.len], sock_path);
    return sock_path.len + 1;
}

fn runAppshot(gpa: Allocator, io: Io, env: *const Map, err_w: *Io.Writer) !u8 {
    if (comptime builtin.os.tag != .linux) {
        try err_w.writeAll("harness appshot: only supported on Linux\n");
        try err_w.flush();
        return 1;
    }
    const linux = std.os.linux;
    const data_dir = try engine_cli.resolveDataDir(gpa, io, env);
    defer gpa.free(data_dir);
    const sock_path = try std.fs.path.join(gpa, &.{ data_dir, "appshot.sock" });
    defer gpa.free(sock_path);
    var addr_un: linux.sockaddr.un = .{ .family = linux.AF.UNIX, .path = undefined };
    const path_nul_len = packUnixSunPath(sock_path, &addr_un.path) catch |e| {
        try err_w.print("harness appshot: {s}: {t}\n", .{ sock_path, e });
        try err_w.flush();
        return 1;
    };
    const sock_rc = linux.socket(linux.AF.UNIX, linux.SOCK.DGRAM | linux.SOCK.CLOEXEC, 0);
    switch (linux.errno(sock_rc)) {
        .SUCCESS => {},
        else => |eno| {
            try err_w.print("bind appshot sender: {t}\n", .{eno});
            try err_w.flush();
            return 1;
        },
    }
    const fd: i32 = @intCast(sock_rc);
    defer _ = linux.close(fd);
    const payload = "capture";
    const addr_len: linux.socklen_t = @intCast(@offsetOf(linux.sockaddr.un, "path") + path_nul_len);
    const send_rc = linux.sendto(fd, payload.ptr, payload.len, 0, @ptrCast(&addr_un), addr_len);
    switch (linux.errno(send_rc)) {
        .SUCCESS => return 0,
        else => |eno| {
            try err_w.print("no running headed CodeGraff at {s}: {t}\n", .{ sock_path, eno });
            try err_w.flush();
            return 1;
        },
    }
}

fn locateBinary(
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    env: *const Map,
    env_key: []const u8,
    bin_name: []const u8,
    check_cargo_target: bool,
) !?[]const u8 {
    if (env.get(env_key)) |explicit| {
        const t = std.mem.trim(u8, explicit, " \t\r\n");
        if (t.len > 0 and engine_binary.executable(gpa, t)) return try arena.dupe(u8, t);
    }
    const self_exe = std.process.executablePathAlloc(io, arena) catch null;
    const exe_dir = if (self_exe) |exe| std.fs.path.dirname(exe) else null;
    if (exe_dir) |dir| {
        const sibling = try std.fs.path.join(arena, &.{ dir, bin_name });
        if (engine_binary.executable(gpa, sibling)) return sibling;
    }
    if (check_cargo_target) {
        var configured: std.ArrayList([]u8) = .empty;
        try engine_binary.appendConfigured(arena, &configured, env, exe_dir, bin_name);
        for (configured.items) |path| if (engine_binary.executable(gpa, path)) return path;
        if (exe_dir) |dir| {
            for (engine_binary.profiles) |profile| {
                const dev4 = try std.fs.path.join(arena, &.{ dir, "..", "..", "..", "..", "target", profile, bin_name });
                if (engine_binary.executable(gpa, dev4)) return dev4;
                const dev3 = try std.fs.path.join(arena, &.{ dir, "..", "..", "..", "target", profile, bin_name });
                if (engine_binary.executable(gpa, dev3)) return dev3;
            }
        }
    }
    if (env.get("PATH")) |path| {
        const sep: u8 = if (builtin.os.tag == .windows) ';' else ':';
        var it = std.mem.tokenizeScalar(u8, path, sep);
        while (it.next()) |dir| {
            const cand = try std.fs.path.join(arena, &.{ dir, bin_name });
            if (engine_binary.executable(gpa, cand)) return cand;
        }
    }
    return null;
}

fn runEngineBinary(
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    env: *const Map,
    subcmd: []const u8,
    rest: []const []const u8,
    err_w: *Io.Writer,
) !u8 {
    const bin_name = if (builtin.os.tag == .windows) "harness-engine.exe" else "harness-engine";
    const engine_exe = try locateBinary(gpa, arena, io, env, "HARNESS_ENGINE_BIN", bin_name, true) orelse {
        try err_w.print("harness: could not locate `{s}`\n", .{bin_name});
        try err_w.flush();
        return 1;
    };
    var argv: std.ArrayList([]const u8) = .empty;
    try argv.append(arena, engine_exe);
    try argv.append(arena, subcmd);
    for (rest) |a| try argv.append(arena, a);

    if (comptime builtin.os.tag != .windows) {
        const failed = std.process.replace(io, .{ .argv = argv.items, .environ_map = env });
        try err_w.print("harness: failed to exec {s}: {t}\n", .{ engine_exe, failed });
        try err_w.flush();
        return 1;
    }

    var child = try std.process.spawn(io, .{
        .argv = argv.items,
        .environ_map = env,
        .create_no_window = true,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    });
    const term = try child.wait(io);
    return switch (term) {
        .exited => |c| c,
        else => 1,
    };
}

fn macBundleExists(io: Io, arena: Allocator, bundle_path: []const u8) bool {
    const nano = std.fs.path.join(arena, &.{ bundle_path, "Contents", "MacOS", "harness-nano" }) catch return false;
    _ = Io.Dir.cwd().statFile(io, nano, .{}) catch return false;
    return true;
}

fn runCua(
    gpa: Allocator,
    arena: Allocator,
    env: *const Map,
    cua_act: CuaAction,
    err_w: *Io.Writer,
) !u8 {
    switch (cua_act) {
        .mcp => |m| {
            return cua_proxy.run(gpa, env, m.turn_scoped) catch |e| {
                try err_w.print("harness cua mcp: {t}\n", .{e});
                try err_w.flush();
                return 1;
            };
        },
        .ctl => |c| {
            var words: [2][]const u8 = undefined;
            const slice: []const []const u8 = switch (c.cmd) {
                .status => blk: {
                    words[0] = "status";
                    break :blk words[0..1];
                },
                .stop => blk: {
                    words[0] = "stop";
                    break :blk words[0..1];
                },
                .open => blk: {
                    words[0] = "open";
                    break :blk words[0..1];
                },
                .off => |what| blk: {
                    words[0] = "off";
                    words[1] = @tagName(what);
                    break :blk words[0..2];
                },
                .allow => |what| blk: {
                    words[0] = "allow";
                    words[1] = @tagName(what);
                    break :blk words[0..2];
                },
                .grant => |which| blk: {
                    words[0] = "grant";
                    words[1] = @tagName(which);
                    break :blk words[0..2];
                },
            };
            const cmd = (try cua_ctl.parse(arena, slice, c.from)) orelse {
                try err_w.writeAll(cua_ctl.usage);
                try err_w.flush();
                return 2;
            };
            return cua_ctl.runCommand(arena, env, cmd, c.json) catch |e| {
                try err_w.print("harness cua ctl: {t}\n", .{e});
                try err_w.flush();
                return 1;
            };
        },
    }
}

fn runHeaded(
    gpa: Allocator,
    arena: Allocator,
    io: Io,
    env: *const Map,
    prog: []const u8,
    open_arg: ?[]const u8,
    err_w: *Io.Writer,
) !u8 {
    // Refuse a path that names no folder here, before the app is touched.
    const resolved = cli_open.resolve(io, arena, Io.Dir.cwd(), open_arg);
    if (cli_open.failure(arena, prog, open_arg orelse "", resolved)) |msg| {
        try err_w.writeAll(msg);
        try err_w.flush();
        return 2;
    }
    const route: ?[]const u8 = switch (resolved) {
        .route => |r| r,
        else => null,
    };

    const self_exe = std.process.executablePathAlloc(io, arena) catch null;

    if (comptime builtin.os.tag == .macos) {
        const no_handoff = if (env.get("HARNESS_NO_BUNDLE_HANDOFF")) |v| v.len > 0 else false;
        const explicit_nano = if (env.get("HARNESS_NANO_BIN")) |v| std.mem.trim(u8, v, " \t\r\n").len > 0 else false;
        if (!no_handoff and !explicit_nano) {
            // The bundle launches harness-nano directly. A CLI invocation,
            // including from a script without a TTY, must reopen that same app
            // through LaunchServices rather than spawning a second Dock app.
            var handoff_bundle = if (self_exe) |p| @import("mac_bundle.zig").ancestor(p) else null;
            // CodeGraff.app first, then Harness.app (the name before the
            // first-launch rename), in /Applications, then ~/Applications.
            if (handoff_bundle == null) {
                inline for (@import("brand.zig").bundle_folders) |folder| {
                    if (handoff_bundle == null and macBundleExists(io, arena, "/Applications/" ++ folder))
                        handoff_bundle = "/Applications/" ++ folder;
                }
            }
            if (handoff_bundle == null) if (env.get("HOME")) |home| {
                inline for (@import("brand.zig").bundle_folders) |folder| {
                    if (handoff_bundle == null) {
                        const user_app = try std.fs.path.join(arena, &.{ home, "Applications", folder });
                        if (macBundleExists(io, arena, user_app)) handoff_bundle = user_app;
                    }
                }
            };
            if (handoff_bundle) |bundle| {
                // The link alone, never `--env`: LaunchServices delivers it to
                // a running app and launches one that is not running.
                const open_child = try std.process.spawn(io, .{
                    .argv = try cli_open.macOpenArgv(arena, bundle, route),
                    .stdin = .inherit,
                    .stdout = .inherit,
                    .stderr = .inherit,
                });
                const what = open_arg orelse "the request";
                switch (cli_open.waitWithDeadline(io, open_child.id.?, cli_open.open_timeout_ms)) {
                    .exited => |code| {
                        if (code == 0) return 0;
                        try err_w.print("{s}: could not hand {s} to CodeGraff (`open` exited with code {d}). Quit CodeGraff and run the command again.\n", .{ prog, what, code });
                    },
                    .signaled => try err_w.print("{s}: could not hand {s} to CodeGraff (`open` stopped unexpectedly). Run the command again.\n", .{ prog, what }),
                    .timed_out => try err_w.print("{s}: CodeGraff did not answer within {d} seconds. If it is not responding, quit it and run the command again.\n", .{ prog, cli_open.open_timeout_ms / 1000 }),
                }
                try err_w.flush();
                return 1;
            }
        }
    }

    const nano_name = if (builtin.os.tag == .windows) "harness-nano.exe" else "harness-nano";
    const nano_bin = try locateBinary(gpa, arena, io, env, "HARNESS_NANO_BIN", nano_name, false) orelse {
        try err_w.print("harness: could not locate `{s}`\n", .{nano_name});
        try err_w.flush();
        return 1;
    };

    var child_env = try env.clone(arena);
    if (self_exe) |exe| try child_env.put("HARNESS_NANO_ENGINE_BIN", exe);
    if (route) |r| try child_env.put("HARNESS_OPEN_ROUTE", r);

    var child = try std.process.spawn(io, .{
        .argv = &.{nano_bin},
        .environ_map = &child_env,
        .stdin = .inherit,
        .stdout = .inherit,
        .stderr = .inherit,
    });
    const term = try child.wait(io);
    return switch (term) {
        .exited => |c| c,
        else => 1,
    };
}

const testing = std.testing;

test "CARGO_TARGET_DIR supplies the engine before PATH but never the GUI" {
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    var storage = std.heap.ArenaAllocator.init(testing.allocator);
    defer storage.deinit();
    const arena = storage.allocator();
    const io = testing.io;
    const name = "synthetic-engine.exe";
    try tmp.dir.createDirPath(io, "Cargo output/debug");
    try tmp.dir.createDirPath(io, "tools");
    for ([_][]const u8{ "Cargo output/debug/" ++ name, "tools/" ++ name }) |path| {
        const file = try tmp.dir.createFile(io, path, .{ .permissions = .fromMode(0o755) });
        file.close(io);
    }
    const target = try tmp.dir.realPathFileAlloc(io, "Cargo output", arena);
    const tools = try tmp.dir.realPathFileAlloc(io, "tools", arena);
    const built = try std.fs.path.join(arena, &.{ target, "debug", name });
    const other = try std.fs.path.join(arena, &.{ tools, name });
    var env = Map.init(testing.allocator);
    defer env.deinit();
    try env.put("CARGO_TARGET_DIR", target);
    try env.put("PATH", tools);
    try testing.expectEqualStrings(built, (try locateBinary(testing.allocator, arena, io, &env, "HARNESS_ENGINE_BIN", name, true)).?);
    try testing.expectEqualStrings(other, (try locateBinary(testing.allocator, arena, io, &env, "HARNESS_NANO_BIN", name, false)).?);
    try env.put("HARNESS_ENGINE_BIN", other);
    try testing.expectEqualStrings(other, (try locateBinary(testing.allocator, arena, io, &env, "HARNESS_ENGINE_BIN", name, true)).?);
}

test "cli_main parses subcommands, flags, and unexpected arguments" {
    try testing.expectEqual(Action.version, parseArgs(&.{"--version"}).ok);
    try testing.expectEqual(Action.version, parseArgs(&.{"-V"}).ok);
    try testing.expectEqual(Action.help, parseArgs(&.{"--help"}).ok);
    try testing.expectEqual(Action.mcp, parseArgs(&.{"mcp"}).ok);
    try testing.expectEqual(Action.visual_check, parseArgs(&.{"visual-check"}).ok);

    const upd_check = parseArgs(&.{ "update", "--check" }).ok;
    try testing.expect(upd_check.update.check);

    try testing.expect(!parseArgs(&.{"sweep-caches"}).ok.sweep_caches.dry_run);
    try testing.expect(parseArgs(&.{ "sweep-caches", "--dry-run" }).ok.sweep_caches.dry_run);
    try testing.expectEqualStrings("--all", parseArgs(&.{ "sweep-caches", "--all" }).bad_arg);

    const pd = parseArgs(&.{ "preview-daemon", "--port", "7331", "--device-id", "d1", "--device-name", "Mac", "--catalog", "/tmp/c.json" }).ok;
    try testing.expectEqual(@as(u16, 7331), pd.preview_daemon.port);
    try testing.expectEqualStrings("d1", pd.preview_daemon.device_id);
    try testing.expectEqualStrings("Mac", pd.preview_daemon.device_name);
    try testing.expectEqualStrings("/tmp/c.json", pd.preview_daemon.catalog_file.?);

    const bad = parseArgs(&.{"--invalid-startup-test-option"});
    try testing.expectEqualStrings("--invalid-startup-test-option", bad.bad_arg);

    const headed = parseArgs(&.{"/tmp/proj"}).ok;
    try testing.expectEqualStrings("/tmp/proj", headed.headed.open_arg.?);

    const headless_opt_in = parseArgs(&.{ "headless", "--opt-in", "antigravity" }).ok;
    try testing.expectEqualStrings("headless", headless_opt_in.engine.subcmd);
    try testing.expectEqual(@as(usize, 2), headless_opt_in.engine.rest.len);
    try testing.expectEqualStrings("--opt-in", headless_opt_in.engine.rest[0]);
    try testing.expectEqualStrings("antigravity", headless_opt_in.engine.rest[1]);
}

test "cli_main packUnixSunPath enforces null-terminated 108-byte AF_UNIX bound" {
    var buf: [108]u8 = undefined;
    const len = try packUnixSunPath("/tmp/appshot.sock", &buf);
    try testing.expectEqual(@as(usize, "/tmp/appshot.sock".len + 1), len);
    try testing.expectEqualStrings("/tmp/appshot.sock", buf[0.."/tmp/appshot.sock".len]);
    try testing.expectEqual(@as(u8, 0), buf["/tmp/appshot.sock".len]);

    const max_ok: [107]u8 = @splat('a');
    try testing.expectEqual(@as(usize, 108), try packUnixSunPath(&max_ok, &buf));
    try testing.expectEqual(@as(u8, 0), buf[107]);

    const too_long: [108]u8 = @splat('a');
    try testing.expectError(error.NameTooLong, packUnixSunPath(&too_long, &buf));
}

test "cli_main stripWaitForExit accepts optional relaunch pid before subcommand" {
    const plain = stripWaitForExit(&.{"--version"}).ok;
    try testing.expect(plain.pid == null);
    try testing.expectEqual(@as(usize, 1), plain.rest.len);

    const waited = stripWaitForExit(&.{ "--wait-for-exit", "4242" }).ok;
    try testing.expectEqual(@as(?u32, 4242), waited.pid);
    try testing.expectEqual(@as(usize, 0), waited.rest.len);
    try testing.expect(parseArgs(waited.rest).ok.headed.open_arg == null);

    const with_sub = stripWaitForExit(&.{ "--wait-for-exit", "77", "update" }).ok;
    try testing.expectEqual(@as(?u32, 77), with_sub.pid);
    try testing.expect(!parseArgs(with_sub.rest).ok.update.check);

    try testing.expectEqualStrings("--wait-for-exit", stripWaitForExit(&.{"--wait-for-exit"}).missing_value);
    try testing.expectEqualStrings("not-a-pid", stripWaitForExit(&.{ "--wait-for-exit", "not-a-pid" }).bad_arg);
}
