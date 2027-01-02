//! Every request harness-nano sends the engine, built in one place so
//! `protocol/desktop/requests.json` can pin each one's JSON: the Zig runner
//! (parity.zig) checks these builders produce it, and the Rust runner
//! (crates/engine/tests/desktop_requests.rs) sends the same JSON to a real
//! engine and checks it is accepted. Optional fields are left out when null
//! (`rpc.Mux.call` writes them so); `{}` is `rpc.empty`, never `[]`.
const rpc = @import("rpc.zig");

const Empty = rpc.Empty;

/// A request's method and params.
pub fn Request(comptime P: type) type {
    return struct { method: []const u8, params: P };
}

pub fn none(method: []const u8) Request(Empty) {
    return .{ .method = method, .params = rpc.empty };
}

pub fn workspaceSyncStatus() Request(struct { workspaceOnly: bool }) {
    return .{ .method = "SyncStatus", .params = .{ .workspaceOnly = true } };
}

/// Aggregate this device's locally recorded token usage; it accepts no paths or targets.
pub fn localTokenUsage() Request(Empty) {
    return none("LocalTokenUsage");
}

// ── bots ─────────────────────────────────────────────────────────────

/// One change to the user's bots (`BotAction`). Which fields count depends
/// on the action: `text` is the job, the instruction, a memory entry or the
/// about text.
pub const BotAction = struct {
    action: []const u8,
    bot: ?[]const u8 = null,
    routine: ?[]const u8 = null,
    text: ?[]const u8 = null,
    when: ?[]const u8 = null,
    project: ?[]const u8 = null,
    primary: ?bool = null,
};

pub fn botAction(p: BotAction) Request(BotAction) {
    return .{ .method = "BotAction", .params = p };
}

pub fn botDetail(bot: []const u8) Request(struct { bot: []const u8 }) {
    return .{ .method = "BotDetail", .params = .{ .bot = bot } };
}

/// One run of a bot in its standing chat: a message, or one of its routines.
pub fn runBot(bot: []const u8, message: ?[]const u8, routine: ?[]const u8) Request(struct { bot: []const u8, message: ?[]const u8, routine: ?[]const u8 }) {
    return .{ .method = "RunBot", .params = .{ .bot = bot, .message = message, .routine = routine } };
}

// ── chats ────────────────────────────────────────────────────────────

pub const ModelOptions = struct {
    /// Saved in chat config only. Never sent as a run option.
    acpMode: ?[]const u8 = null,
    orchestrator: ?[]const u8 = null,
    serviceTier: ?[]const u8 = null,
    harnessAcpV2Preview: ?bool = null,
};

pub const Config = struct {
    harness: []const u8,
    model: ?[]const u8 = null,
    reasoning: ?[]const u8 = null,
    modelOptions: ModelOptions = .{},
    sandbox: []const u8 = "workspace-write",
    /// A plain chat (`chatMode`); left out for a coding session.
    chatMode: ?bool = null,
};

pub fn createChat(chat_id: []const u8, space_id: ?[]const u8, config: Config) Request(struct { op: []const u8, chatId: []const u8, spaceId: ?[]const u8, deviceId: ?[]const u8 = null, config: Config }) {
    return .{ .method = "Mutate", .params = .{ .op = "createChat", .chatId = chat_id, .spaceId = space_id, .config = config } };
}

/// A chat with no project names the device that hosts it, as GPUI's.
pub fn createChatOn(chat_id: []const u8, device_id: ?[]const u8, config: Config) @TypeOf(createChat("", null, .{ .harness = "" })) {
    var r = createChat(chat_id, null, config);
    r.params.deviceId = device_id;
    return r;
}

pub fn setChatConfig(chat_id: []const u8, config: Config) Request(struct { op: []const u8, chatId: []const u8, config: Config }) {
    return .{ .method = "Mutate", .params = .{ .op = "setChatConfig", .chatId = chat_id, .config = config } };
}

pub fn markChatSeen(chat_id: []const u8) Request(struct { op: []const u8, chatId: []const u8 }) {
    return .{ .method = "Mutate", .params = .{ .op = "markChatSeen", .chatId = chat_id } };
}

pub fn setChatArchived(chat_id: []const u8, archived: bool) Request(struct { op: []const u8, chatId: []const u8, archived: bool }) {
    return .{ .method = "Mutate", .params = .{ .op = "setChatArchived", .chatId = chat_id, .archived = archived } };
}

pub fn createSpace(space_id: []const u8, device_id: []const u8, path: []const u8, git: bool) Request(struct { op: []const u8, spaceId: []const u8, deviceId: []const u8, path: []const u8, gitDetected: bool }) {
    return .{ .method = "Mutate", .params = .{ .op = "createSpace", .spaceId = space_id, .deviceId = device_id, .path = path, .gitDetected = git } };
}

/// Name-first AddSpacePalette; keep createSpace's existing wire vector unchanged.
pub fn createNamedSpace(space_id: []const u8, device_id: []const u8, path: []const u8, name: []const u8, git: bool) Request(struct { op: []const u8, spaceId: []const u8, deviceId: []const u8, path: []const u8, name: []const u8, gitDetected: bool }) {
    return .{ .method = "Mutate", .params = .{ .op = "createSpace", .spaceId = space_id, .deviceId = device_id, .path = path, .name = name, .gitDetected = git } };
}

/// Browse on the selected host; omit targetDeviceId for the local engine.
pub fn listFolders(path: ?[]const u8, host: ?[]const u8) Request(struct { path: ?[]const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ListFolders", .params = .{ .path = path, .targetDeviceId = host } };
}

pub fn listDrives(host: ?[]const u8) Request(struct { targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ListDrives", .params = .{ .targetDeviceId = host } };
}

pub fn gitHistory(cwd: []const u8, cursor: usize, host: ?[]const u8) Request(struct { cwd: []const u8, cursor: usize, limit: usize, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ListGitHistory", .params = .{ .cwd = cwd, .cursor = cursor, .limit = 50, .targetDeviceId = host } };
}

pub const GitActionKind = enum { stage, unstage, commit, push };
pub const GitAction = struct { kind: GitActionKind, path: ?[]const u8 = null, message: ?[]const u8 = null };

pub fn gitState(chat_id: []const u8, host: ?[]const u8) Request(struct { chatId: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "GetCheckoutGitState", .params = .{ .chatId = chat_id, .targetDeviceId = host } };
}

pub fn gitAction(chat_id: []const u8, checkout_id: []const u8, checksum: []const u8, action: GitAction, host: ?[]const u8) Request(struct { chatId: []const u8, checkoutId: []const u8, expectedChecksum: []const u8, action: GitAction, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ApplyCheckoutGitAction", .params = .{ .chatId = chat_id, .checkoutId = checkout_id, .expectedChecksum = checksum, .action = action, .targetDeviceId = host } };
}

pub const GitHubKind = enum { pulls, issues, pull, issue, files, activity };
pub const GitHubFilter = enum { open, closed, all };
pub const GitHubBrowse = struct {
    chatId: []const u8,
    kind: GitHubKind,
    state: ?GitHubFilter = null,
    number: ?u64 = null,
    page: usize = 1,
    expectedRepository: ?[]const u8 = null,
    targetDeviceId: ?[]const u8 = null,
    linkedRepository: ?struct { owner: []const u8, name: []const u8 } = null,
};
pub fn githubBrowse(params: GitHubBrowse) Request(GitHubBrowse) {
    return .{ .method = "BrowseCheckoutGitHub", .params = params };
}

pub fn listRefs(repo_path: []const u8, host: ?[]const u8) Request(struct { repoPath: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ListRefs", .params = .{ .repoPath = repo_path, .targetDeviceId = host } };
}

pub fn focusChat(chat_id: []const u8) Request(struct { chatId: []const u8 }) {
    return .{ .method = "FocusChat", .params = .{ .chatId = chat_id } };
}

pub fn watchDoc(chat_id: []const u8, opening_tail: bool) Request(struct { chatId: []const u8, openingTail: bool }) {
    return .{ .method = "WatchDocMessages", .params = .{ .chatId = chat_id, .openingTail = opening_tail } };
}

pub fn watchSelectedDoc(chat_id: []const u8, opening: bool, complete: bool) @TypeOf(watchDoc(chat_id, opening)) {
    return watchDoc(chat_id, opening and !complete);
}

test "selected transcript reconnect requests only a usable opening tail" {
    const expect = @import("std").testing.expect;
    try expect(!watchSelectedDoc("mock", true, true).params.openingTail);
    try expect(watchSelectedDoc("mock", true, false).params.openingTail);
    try expect(!watchSelectedDoc("mock", false, false).params.openingTail);
    try expect(!watchSelectedDoc("mock", false, true).params.openingTail);
}

pub fn fetchToolBlob(blob_ref: []const u8) Request(struct { blobRef: []const u8 }) {
    return .{ .method = "FetchToolBlob", .params = .{ .blobRef = blob_ref } };
}

// ── MCP apps (SEP-1865) ─────────────────────────────────────────────
// Local engine only: never forwarded to another device. `cwd` is the one
// folder the server's config is read from, the same for the list, the
// fetch and every call of one app (app_mcp_apps.zig).

pub fn mcpAppList(server: []const u8, cwd: ?[]const u8) Request(struct { serverName: []const u8, cwd: ?[]const u8 }) {
    return .{ .method = "McpAppList", .params = .{ .serverName = server, .cwd = cwd } };
}

/// From a tool row, `chatId` (its chat) and `toolCallId` (its part id), both
/// or neither: the engine returns that call's input and result from this
/// device's journal. From Settings, neither.
pub fn mcpAppFetchResource(server: []const u8, uri: []const u8, cwd: ?[]const u8, chat_id: ?[]const u8, tool_call_id: ?[]const u8) Request(struct { serverName: []const u8, resourceUri: []const u8, cwd: ?[]const u8, chatId: ?[]const u8, toolCallId: ?[]const u8 }) {
    const row = chat_id != null and tool_call_id != null;
    return .{ .method = "McpAppFetchResource", .params = .{ .serverName = server, .resourceUri = uri, .cwd = cwd, .chatId = if (row) chat_id else null, .toolCallId = if (row) tool_call_id else null } };
}

/// Runs against what the fetch pinned (`appSessionId`, its folder included).
pub fn mcpAppCallTool(server: []const u8, tool: []const u8, app_session_id: []const u8, arguments: ?@import("std").json.Value) Request(struct { serverName: []const u8, toolName: []const u8, appSessionId: []const u8, arguments: ?@import("std").json.Value }) {
    return .{ .method = "McpAppCallTool", .params = .{ .serverName = server, .toolName = tool, .appSessionId = app_session_id, .arguments = arguments } };
}

// ── MCP servers: Add server and Remove ──────────────────────────────
// The person's own engine only (never an agent's token, never relayed): a
// paste carries secrets. The page never parses a paste; the engine replies
// with a masked preview and its `previewId`, and Add sends only that id.

/// Where an add is saved or a remove deletes from: the project's
/// `.mcp.json`, or the user's `~/.codegraff/mcp.json`.
pub const McpScope = enum { project, user };

/// Reads `text` (a URL, a command line or JSON). `name` names a paste of
/// one server; `cwd` is the page's project, which also counts for names
/// already in use at user level.
pub fn previewMcpServer(text: []const u8, name: ?[]const u8, scope: McpScope, cwd: ?[]const u8) Request(struct { text: []const u8, name: ?[]const u8, scope: McpScope, cwd: ?[]const u8 }) {
    return .{ .method = "PreviewMcpServer", .params = .{ .text = text, .name = name, .scope = scope, .cwd = cwd } };
}

/// Writes exactly the preview the engine showed.
pub fn addMcpServer(preview_id: []const u8) Request(struct { previewId: []const u8 }) {
    return .{ .method = "AddMcpServer", .params = .{ .previewId = preview_id } };
}

/// Deletes one server from the scope's file; the reply is the whole list.
pub fn removeMcpServer(name: []const u8, scope: McpScope, cwd: ?[]const u8) Request(struct { name: []const u8, scope: McpScope, cwd: ?[]const u8 }) {
    return .{ .method = "RemoveMcpServer", .params = .{ .name = name, .scope = scope, .cwd = cwd } };
}

/// A host's update status, as a stream (settings/devices/updates.rs).
pub fn updateStatus(target: []const u8) Request(struct { targetDeviceId: []const u8 }) {
    return .{ .method = "UpdateStatus", .params = .{ .targetDeviceId = target } };
}

pub fn checkForUpdates(target: []const u8) Request(struct { targetDeviceId: []const u8 }) {
    return .{ .method = "CheckForUpdates", .params = .{ .targetDeviceId = target } };
}

pub fn queueUpdate(target: []const u8) Request(struct { targetDeviceId: []const u8 }) {
    return .{ .method = "QueueUpdate", .params = .{ .targetDeviceId = target } };
}

pub fn listModels(harness: []const u8) Request(struct { harness: []const u8 }) {
    return .{ .method = "ListModels", .params = .{ .harness = harness } };
}

pub fn listModelsForce(harness: []const u8) Request(struct { harness: []const u8, force: bool }) {
    return .{ .method = "ListModels", .params = .{ .harness = harness, .force = true } };
}

/// Scope is the engine's existing catalog_root contract, not a local guessed cwd.
pub const CatalogScope = struct {
    harness: []const u8,
    chatId: ?[]const u8 = null,
    spaceId: ?[]const u8 = null,
    path: ?[]const u8 = null,
};

pub fn listCommands(scope: CatalogScope) Request(CatalogScope) {
    return .{ .method = "ListCommands", .params = scope };
}

pub fn listSkills(scope: CatalogScope) Request(CatalogScope) {
    return .{ .method = "ListSkills", .params = scope };
}

// ── commands ─────────────────────────────────────────────────────────

pub const PromptQuote = struct {
    entry: []const u8,
    part: []const u8,
    nth: usize,
    text: []const u8,
    start: usize,
    end: usize,
};

pub const RunRequest = struct {
    prompt: []const u8,
    promptQuotes: ?[]const PromptQuote = null,
    turnOrigin: []const u8 = "human",
    harness: ?[]const u8 = null,
    model: ?[]const u8 = null,
    reasoning: ?[]const u8 = null,
    modelOptions: ModelOptions = .{},
    cwd: []const u8,
    sandbox: []const u8 = "workspace-write",
    autoApprove: bool = false,
    /// A fresh worktree the host makes as it drains the run, and runs in
    /// (`WorktreeSpec`); an older host ignores it and runs in `cwd`.
    worktree: ?WorktreeSpec = null,
};

pub const WorktreeSpec = struct {
    repoPath: []const u8,
    /// Empty: the host resolves the repository's default branch.
    base: []const u8 = "",
    spaceId: ?[]const u8 = null,
};

const Run = struct { kind: []const u8, messageId: []const u8, request: RunRequest };

pub fn run(chat_id: []const u8, message_id: []const u8, request: RunRequest) Request(struct { chatId: []const u8, command: Run }) {
    return .{ .method = "QueueCommand", .params = .{ .chatId = chat_id, .command = Run{ .kind = "run", .messageId = message_id, .request = request } } };
}

pub fn interrupt(chat_id: []const u8) Request(struct { chatId: []const u8, command: struct { kind: []const u8 } }) {
    return .{ .method = "QueueCommand", .params = .{ .chatId = chat_id, .command = .{ .kind = "interrupt" } } };
}

pub const Answer = @import("wizard.zig").Answer;

pub fn respondInput(chat_id: []const u8, request_id: []const u8, answers: []const Answer) Request(struct { chatId: []const u8, command: struct { kind: []const u8, requestId: []const u8, answers: []const Answer } }) {
    return .{ .method = "QueueCommand", .params = .{ .chatId = chat_id, .command = .{ .kind = "respondInput", .requestId = request_id, .answers = answers } } };
}

pub fn dismissInput(chat_id: []const u8, request_id: []const u8) Request(struct { chatId: []const u8, command: struct { kind: []const u8, requestId: []const u8 } }) {
    return .{ .method = "QueueCommand", .params = .{ .chatId = chat_id, .command = .{ .kind = "dismissInput", .requestId = request_id } } };
}

// ── the queue ────────────────────────────────────────────────────────

pub fn watchQueue(chat_id: []const u8) Request(struct { chatId: []const u8 }) {
    return .{ .method = "WatchQueue", .params = .{ .chatId = chat_id } };
}

pub fn watchToolProgress(chat_id: []const u8) Request(struct { chatId: []const u8 }) {
    return .{ .method = "WatchToolProgress", .params = .{ .chatId = chat_id } };
}

pub fn queueMessage(chat_id: []const u8, text: []const u8, prompt_quotes: []const PromptQuote) Request(struct { chatId: []const u8, text: []const u8, holdForTurnEnd: bool, promptQuotes: ?[]const PromptQuote }) {
    return .{ .method = "QueueMessage", .params = .{ .chatId = chat_id, .text = text, .holdForTurnEnd = true, .promptQuotes = if (prompt_quotes.len == 0) null else prompt_quotes } };
}

const Row = struct { chatId: []const u8, id: []const u8, targetDeviceId: ?[]const u8 };

pub fn removeQueued(chat_id: []const u8, row: []const u8, host: ?[]const u8) Request(Row) {
    return .{ .method = "RemoveQueuedMessage", .params = Row{ .chatId = chat_id, .id = row, .targetDeviceId = host } };
}

pub fn sendQueuedNow(chat_id: []const u8, row: []const u8, host: ?[]const u8) Request(Row) {
    return .{ .method = "SendQueuedMessageNow", .params = Row{ .chatId = chat_id, .id = row, .targetDeviceId = host } };
}

pub fn steerQueuedNow(chat_id: []const u8, row: []const u8, host: ?[]const u8) Request(Row) {
    return .{ .method = "SteerQueuedMessageNow", .params = Row{ .chatId = chat_id, .id = row, .targetDeviceId = host } };
}

pub fn beginEdit(chat_id: []const u8, row: []const u8, device: []const u8, instance: []const u8, host: ?[]const u8) Request(struct { chatId: []const u8, id: []const u8, editorDeviceId: []const u8, editorInstanceId: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "BeginQueuedMessageEdit", .params = .{ .chatId = chat_id, .id = row, .editorDeviceId = device, .editorInstanceId = instance, .targetDeviceId = host } };
}

pub fn renewEdit(chat_id: []const u8, row: []const u8, lease: []const u8, host: ?[]const u8) Request(struct { chatId: []const u8, id: []const u8, leaseId: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "RenewQueuedMessageEdit", .params = .{ .chatId = chat_id, .id = row, .leaseId = lease, .targetDeviceId = host } };
}

/// `action` is commit, cancel or discard; a commit carries the text and
/// the hash of the text the lease began from.
pub fn finishEdit(chat_id: []const u8, row: []const u8, lease: []const u8, action: []const u8, text: ?[]const u8, hash: ?[]const u8, host: ?[]const u8) Request(struct { chatId: []const u8, id: []const u8, leaseId: []const u8, action: []const u8, text: ?[]const u8, expectedTextHash: ?[]const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "FinishQueuedMessageEdit", .params = .{ .chatId = chat_id, .id = row, .leaseId = lease, .action = action, .text = text, .expectedTextHash = hash, .targetDeviceId = host } };
}

// ── panels ───────────────────────────────────────────────────────────

pub fn watchDiffs(host: ?[]const u8) Request(struct { targetDeviceId: ?[]const u8 }) {
    return .{ .method = "WatchCheckoutDiffs", .params = .{ .targetDeviceId = host } };
}

pub fn watchPreviews(chat_id: []const u8) Request(struct { chatId: []const u8 }) {
    return .{ .method = "WatchPreviews", .params = .{ .chatId = chat_id } };
}

pub fn getDiff(cwd: []const u8, mode: []const u8, base_ref: ?[]const u8, chat_id: ?[]const u8, host: ?[]const u8) Request(struct { cwd: []const u8, mode: []const u8, baseRef: ?[]const u8, chatId: ?[]const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "GetCheckoutDiff", .params = .{ .cwd = cwd, .mode = mode, .baseRef = base_ref, .chatId = chat_id, .targetDeviceId = host } };
}

pub fn discard(chat_id: []const u8, checkout_id: []const u8, checksum: []const u8, host: ?[]const u8) Request(struct { chatId: []const u8, checkoutId: []const u8, expectedChecksum: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "DiscardWorkingTree", .params = .{ .chatId = chat_id, .checkoutId = checkout_id, .expectedChecksum = checksum, .targetDeviceId = host } };
}

pub fn discardFile(chat_id: []const u8, checkout_id: []const u8, checksum: []const u8, path: []const u8, hunk_patch: ?[]const u8, host: ?[]const u8) Request(struct { chatId: []const u8, checkoutId: []const u8, expectedChecksum: []const u8, path: []const u8, hunkPatch: ?[]const u8 = null, targetDeviceId: ?[]const u8 = null }) {
    return .{ .method = "DiscardWorkingTreeFile", .params = .{ .chatId = chat_id, .checkoutId = checkout_id, .expectedChecksum = checksum, .path = path, .hunkPatch = hunk_patch, .targetDeviceId = host } };
}

const DirectoryListing = struct { chatId: []const u8, directory: []const u8, includeIgnored: bool, cursor: ?[]const u8, targetDeviceId: ?[]const u8 };

pub fn listDirectory(chat_id: []const u8, dir: []const u8, include_ignored: bool, host: ?[]const u8) Request(DirectoryListing) {
    return listDirectoryPage(chat_id, dir, include_ignored, null, host);
}

/// The engine's `nextCursor` is an opaque string, scoped to the directory and visibility mode.
pub fn listDirectoryPage(chat_id: []const u8, dir: []const u8, include_ignored: bool, cursor: ?[]const u8, host: ?[]const u8) Request(DirectoryListing) {
    return .{ .method = "ListWorkspaceDirectory", .params = .{ .chatId = chat_id, .directory = dir, .includeIgnored = include_ignored, .cursor = cursor, .targetDeviceId = host } };
}

pub fn searchFiles(chat_id: []const u8, query: []const u8, include_ignored: bool, host: ?[]const u8) Request(struct { chatId: []const u8, query: []const u8, includeIgnored: bool, limit: u16, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "SearchWorkspaceFiles", .params = .{ .chatId = chat_id, .query = query[0..@min(query.len, 256)], .includeIgnored = include_ignored, .limit = 200, .targetDeviceId = host } };
}

pub fn readFile(chat_id: []const u8, path: []const u8, host: ?[]const u8) Request(struct { chatId: []const u8, path: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ReadWorkspaceFile", .params = .{ .chatId = chat_id, .path = path, .targetDeviceId = host } };
}

pub const WorkspaceFileRead = struct {
    chatId: ?[]const u8 = null,
    spaceId: ?[]const u8 = null,
    checkoutPath: ?[]const u8 = null,
    targetDeviceId: ?[]const u8 = null,
    path: []const u8,
};
pub fn readWorkspaceFile(params: WorkspaceFileRead) Request(WorkspaceFileRead) {
    return .{ .method = "ReadWorkspaceFile", .params = params };
}

/// A chunk of a workspace picture (`ReadWorkspaceImage`): the same target
/// and path the text read used, fenced to the checkout that read saw. A
/// continuation names the content hash the first chunk gave.
pub const WorkspaceImageRead = struct {
    chatId: ?[]const u8 = null,
    spaceId: ?[]const u8 = null,
    checkoutPath: ?[]const u8 = null,
    targetDeviceId: ?[]const u8 = null,
    path: []const u8,
    expectedCheckoutId: []const u8,
    offset: u64,
    expectedContentHash: ?[]const u8 = null,
};
pub fn readWorkspaceImage(params: WorkspaceImageRead) Request(WorkspaceImageRead) {
    return .{ .method = "ReadWorkspaceImage", .params = params };
}

pub const WorkspaceFileWrite = struct {
    chatId: ?[]const u8 = null,
    spaceId: ?[]const u8 = null,
    checkoutPath: ?[]const u8 = null,
    targetDeviceId: ?[]const u8 = null,
    path: []const u8,
    text: []const u8,
    expectedCheckoutId: []const u8,
    expectedContentHash: []const u8,
    encoding: []const u8,
    lineEnding: []const u8,
};
pub fn writeWorkspaceFile(params: WorkspaceFileWrite) Request(WorkspaceFileWrite) {
    return .{ .method = "WriteWorkspaceFile", .params = params };
}

pub fn watchGit(space_id: []const u8, checkout: []const u8, host: ?[]const u8) Request(struct { spaceId: []const u8, checkoutPath: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "WatchWorkspaceGitStatus", .params = .{ .spaceId = space_id, .checkoutPath = checkout, .targetDeviceId = host } };
}

// ── project actions ──────────────────────────────────────────────────

pub const ActionDraft = struct { name: []const u8, command: []const u8, icon: []const u8, runOnWorktreeCreate: bool };

pub fn listActions(space_id: []const u8, host: ?[]const u8) Request(struct { spaceId: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ListProjectActions", .params = .{ .spaceId = space_id, .targetDeviceId = host } };
}

pub fn upsertAction(space_id: []const u8, action_id: ?[]const u8, action: ActionDraft, host: ?[]const u8) Request(struct { spaceId: []const u8, actionId: ?[]const u8, action: ActionDraft, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "UpsertProjectAction", .params = .{ .spaceId = space_id, .actionId = action_id, .action = action, .targetDeviceId = host } };
}

pub fn deleteAction(space_id: []const u8, action_id: []const u8, host: ?[]const u8) Request(struct { spaceId: []const u8, actionId: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "DeleteProjectAction", .params = .{ .spaceId = space_id, .actionId = action_id, .targetDeviceId = host } };
}

pub fn runAction(space_id: []const u8, chat_id: []const u8, action_id: []const u8, host: ?[]const u8) Request(struct { spaceId: []const u8, chatId: []const u8, actionId: []const u8, cols: u16, rows: u16, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "RunProjectAction", .params = .{ .spaceId = space_id, .chatId = chat_id, .actionId = action_id, .cols = 80, .rows = 24, .targetDeviceId = host } };
}

pub const TerminalCommand = struct { shell: []const u8, source: []const u8 };

pub fn openCommandTerminal(chat: []const u8, cwd: []const u8, command: TerminalCommand) Request(struct { chatId: []const u8, cwd: []const u8, command: TerminalCommand, cols: u16, rows: u16 }) {
    return .{ .method = "OpenLocalCommandTerminal", .params = .{ .chatId = chat, .cwd = cwd, .command = command, .cols = 80, .rows = 24 } };
}

pub fn getAgentHandoff(chat: []const u8) Request(struct { chatId: []const u8 }) {
    return .{ .method = "GetAgentTerminalHandoff", .params = .{ .chatId = chat } };
}

pub fn approveAgentHandoff(chat: []const u8, id: []const u8) Request(struct { chatId: []const u8, id: []const u8 }) {
    return .{ .method = "ApproveAgentTerminalHandoff", .params = .{ .chatId = chat, .id = id } };
}

pub fn writeAgentTerminal(chat: []const u8, id: []const u8, data: []const u8) Request(struct { chatId: []const u8, terminalId: []const u8, data: []const u8 }) {
    return .{ .method = "WriteAgentTerminal", .params = .{ .chatId = chat, .terminalId = id, .data = data } };
}

pub fn subscribeAgentTerminal(chat: []const u8, id: []const u8, seq: ?u64) Request(struct { chatId: []const u8, terminalId: []const u8, afterSeq: ?u64 }) {
    return .{ .method = "SubscribeAgentTerminal", .params = .{ .chatId = chat, .terminalId = id, .afterSeq = seq } };
}

pub fn closeAgentTerminal(chat: []const u8, id: []const u8) Request(struct { chatId: []const u8, terminalId: []const u8 }) {
    return .{ .method = "CloseAgentTerminal", .params = .{ .chatId = chat, .terminalId = id } };
}

pub fn writeTerminal(terminal_id: []const u8, data: []const u8) Request(struct { terminalId: []const u8, data: []const u8 }) {
    return .{ .method = "WriteTerminal", .params = .{ .terminalId = terminal_id, .data = data } };
}

pub fn subscribeTerminal(terminal_id: []const u8, host: ?[]const u8) Request(struct { terminalId: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "SubscribeTerminal", .params = .{ .terminalId = terminal_id, .targetDeviceId = host } };
}

pub fn closeTerminal(terminal_id: []const u8, host: ?[]const u8) Request(struct { terminalId: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "CloseTerminal", .params = .{ .terminalId = terminal_id, .targetDeviceId = host } };
}

// ── Graff worktrees ──────────────────────────────────────────────────

/// `GraffWorktreeAction`: "merge", "archive", "remove" or "discard" the
/// chat's Graff worktree (`run_graff_worktree_action`, pickers.rs).
pub fn graffWorktreeAction(chat_id: []const u8, action: []const u8, host: ?[]const u8) Request(struct { chatId: []const u8, action: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "GraffWorktreeAction", .params = .{ .chatId = chat_id, .action = action, .targetDeviceId = host } };
}

// ── pull requests ────────────────────────────────────────────────────

/// `WatchCheckoutChangeRequest` (state.rs `spawn_change_request_watch`):
/// the branch's PR on the checkout at `cwd`, a checked stream.
pub fn watchChangeRequest(p: @import("change_requests.zig").WatchParams) Request(@import("change_requests.zig").WatchParams) {
    return .{ .method = "WatchCheckoutChangeRequest", .params = p };
}

/// `MergeChangeRequest` (pickers.rs `run_change_request_merge`).
pub fn mergeChangeRequest(p: @import("change_requests.zig").MergeParams) Request(@import("change_requests.zig").MergeParams) {
    return .{ .method = "MergeChangeRequest", .params = p };
}

// ── agent CLI updates ────────────────────────────────────────────────

pub fn watchHarnessUpdates(host: ?[]const u8) Request(struct { targetDeviceId: ?[]const u8 }) {
    return .{ .method = "WatchHarnessUpdates", .params = .{ .targetDeviceId = host } };
}

pub fn checkHarnessUpdates(harness: ?[]const u8, host: ?[]const u8) Request(struct { harness: ?[]const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "CheckHarnessUpdates", .params = .{ .harness = harness, .targetDeviceId = host } };
}

pub fn applyHarnessUpdate(harness: []const u8, host: ?[]const u8) Request(struct { harness: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "ApplyHarnessUpdate", .params = .{ .harness = harness, .targetDeviceId = host } };
}

pub fn cancelHarnessUpdate(harness: []const u8, host: ?[]const u8) Request(struct { harness: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "CancelHarnessUpdate", .params = .{ .harness = harness, .targetDeviceId = host } };
}

pub fn dismissHarnessUpdate(harness: []const u8, version: ?[]const u8, host: ?[]const u8) Request(struct { harness: []const u8, version: ?[]const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "DismissHarnessUpdate", .params = .{ .harness = harness, .version = version, .targetDeviceId = host } };
}

pub fn setHarnessUpdatePolicy(harness: []const u8, auto_update: bool, host: ?[]const u8) Request(struct { harness: []const u8, autoUpdate: bool, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "SetHarnessUpdatePolicy", .params = .{ .harness = harness, .autoUpdate = auto_update, .targetDeviceId = host } };
}

pub const GenerateCustomTheme = struct {
    prompt: []const u8,
    dark: ?bool = null,
    harness: ?[]const u8 = null,
};

pub fn generateCustomTheme(prompt: []const u8, dark: ?bool, harness: ?[]const u8) Request(GenerateCustomTheme) {
    return .{ .method = "GenerateCustomTheme", .params = .{ .prompt = prompt, .dark = dark, .harness = harness } };
}

pub const NativeFlintTarget = struct {
    targetDeviceId: ?[]const u8 = null,
};

pub const StartNativeFlint = struct {
    checkpointDir: ?[]const u8 = null,
    context: ?u32 = null,
    modelKind: ?[]const u8 = null,
    targetDeviceId: ?[]const u8 = null,
};

pub fn nativeFlintStatus(target_device_id: ?[]const u8) Request(NativeFlintTarget) {
    return .{ .method = "GetNativeFlintStatus", .params = .{ .targetDeviceId = target_device_id } };
}

pub fn nativeGlimmerProgress(target_device_id: ?[]const u8) Request(NativeFlintTarget) {
    return .{ .method = "GetNativeGlimmerProgress", .params = .{ .targetDeviceId = target_device_id } };
}

pub fn ensureNativeModel(kind: []const u8, device: ?[]const u8) Request(struct { modelKind: []const u8, targetDeviceId: ?[]const u8 }) {
    return .{ .method = "EnsureNativeModel", .params = .{ .modelKind = kind, .targetDeviceId = device } };
}

pub fn startNativeModel(
    checkpoint_dir: ?[]const u8,
    context: ?u32,
    model_kind: ?[]const u8,
    target_device_id: ?[]const u8,
) Request(StartNativeFlint) {
    return .{ .method = "StartNativeFlint", .params = .{
        .checkpointDir = checkpoint_dir,
        .context = context,
        .modelKind = model_kind,
        .targetDeviceId = target_device_id,
    } };
}

pub fn startNativeFlint(checkpoint_dir: ?[]const u8, context: ?u32, target_device_id: ?[]const u8) Request(StartNativeFlint) {
    return startNativeModel(checkpoint_dir, context, null, target_device_id);
}

pub fn stopNativeFlint(target_device_id: ?[]const u8) Request(NativeFlintTarget) {
    return .{ .method = "StopNativeFlint", .params = .{ .targetDeviceId = target_device_id } };
}

pub fn dictationStatus(target_device_id: ?[]const u8) Request(struct { targetDeviceId: ?[]const u8 = null }) {
    return .{ .method = "GetDictationStatus", .params = .{ .targetDeviceId = target_device_id } };
}

/// A model's in-app weights download: start (also resume and retry), pause,
/// cancel. Each answers with the native status, as `GetNativeFlintStatus`.
pub const NativeModelDownload = struct {
    modelKind: []const u8,
    targetDeviceId: ?[]const u8 = null,
};

pub fn startNativeModelDownload(model_kind: []const u8, target_device_id: ?[]const u8) Request(NativeModelDownload) {
    return .{ .method = "StartNativeModelDownload", .params = .{ .modelKind = model_kind, .targetDeviceId = target_device_id } };
}

pub fn pauseNativeModelDownload(model_kind: []const u8, target_device_id: ?[]const u8) Request(NativeModelDownload) {
    return .{ .method = "PauseNativeModelDownload", .params = .{ .modelKind = model_kind, .targetDeviceId = target_device_id } };
}

pub fn cancelNativeModelDownload(model_kind: []const u8, target_device_id: ?[]const u8) Request(NativeModelDownload) {
    return .{ .method = "CancelNativeModelDownload", .params = .{ .modelKind = model_kind, .targetDeviceId = target_device_id } };
}
