//! Managed NanoAttention (`justrach/nanoattention`: Flint INT4, Inkling 2 Mini, Qwen4-35B-A3B, Muse-Glimmer-1.5-30B INT4/INT8, & Muse-Spark-Open-816B-A42B)
//! status model and pure unified-memory rules for Settings › Agents (macOS Apple Silicon only).
const std = @import("std");
const json = std.json;
const Allocator = std.mem.Allocator;

pub const name = "NanoAttention";
pub const provider = "nanoattention";
pub const model = provider ++ "/flint";
pub const inkling_model = provider ++ "/inkling-2-mini";
pub const qwen4_model = provider ++ "/qwen4-35b-a3b";
pub const glimmer_model = provider ++ "/muse-glimmer-1.5-30b";
pub const glimmer_int8_model = provider ++ "/muse-glimmer-1.5-30b-int8";
pub const spark_model = provider ++ "/muse-spark";
pub const download_label = "Download weights";
pub const download_url = "https://codegraff.com/flint";
pub const inkling_download_url = "https://huggingface.co/thinkingmachines/Inkling-2-Mini";
pub const qwen4_download_url = "https://codegraff.com/qwen4";
pub const glimmer_download_url = "https://codegraff.com/glimmer";
pub const spark_download_url = "https://huggingface.co/meta-models/Muse-Spark-Open-816B-A42B";
pub const description = "Run Flint INT4, Inkling 2 Mini, Qwen4-35B-A3B, Muse-Glimmer-1.5-30B (INT4 or INT8), or Muse-Spark-Open-816B-A42B locally on Apple Silicon Metal with managed start and stop.";
pub const setup = "Download the model weights, pick a context window that fits your Mac's unified memory, then turn the local server on. Choose " ++ model ++ ", " ++ inkling_model ++ ", " ++ qwen4_model ++ ", " ++ glimmer_model ++ ", " ++ glimmer_int8_model ++ ", or " ++ spark_model ++ " from Graff's model picker.";

pub const context_presets = [_]u32{ 8_192, 16_384, 32_768, 65_536, 131_072 };

pub const ModelKind = enum {
    flint,
    inkling,
    qwen4,
    glimmer,
    glimmer_int8,
    spark,

    pub const all = [_]ModelKind{ .flint, .inkling, .qwen4, .glimmer, .glimmer_int8, .spark };
    pub const family_tabs = [_]ModelKind{ .flint, .inkling, .qwen4, .glimmer, .spark };

    comptime {
        for (all, 0..) |kind, i| {
            if (@intFromEnum(kind) != i) @compileError("ModelKind.all must match enum declaration order");
        }
    }

    pub fn parse(raw: []const u8) ModelKind {
        if (std.mem.eql(u8, raw, "inkling") or std.mem.eql(u8, raw, "inkling-2-mini") or std.mem.eql(u8, raw, "inkling2_loop")) {
            return .inkling;
        }
        if (std.mem.eql(u8, raw, "qwen4") or std.mem.eql(u8, raw, "qwen4-35b-a3b") or std.mem.eql(u8, raw, "qwen4_moe") or std.mem.eql(u8, raw, "qwen4_moe_text")) {
            return .qwen4;
        }
        if (std.mem.eql(u8, raw, "glimmer_int8") or std.mem.eql(u8, raw, "glimmer-int8") or std.mem.eql(u8, raw, "muse-glimmer-1.5-30b-int8") or std.mem.eql(u8, raw, "muse-glimmer-1.5-30b-mlx-8bit")) {
            return .glimmer_int8;
        }
        if (std.mem.eql(u8, raw, "glimmer") or std.mem.eql(u8, raw, "muse-glimmer") or std.mem.eql(u8, raw, "muse-glimmer-1.5-30b") or std.mem.eql(u8, raw, "muse-glimmer-1.5-30b-int4") or std.mem.eql(u8, raw, "muse_glimmer") or std.mem.eql(u8, raw, "muse_glimmer_text")) {
            return .glimmer;
        }
        if (std.mem.eql(u8, raw, "spark") or std.mem.eql(u8, raw, "muse-spark") or std.mem.eql(u8, raw, "muse-spark-open") or std.mem.eql(u8, raw, "muse-spark-open-816b-a42b") or std.mem.eql(u8, raw, "muse_spark") or std.mem.eql(u8, raw, "muse_spark_text") or std.mem.eql(u8, raw, "musespark1x_omni")) {
            return .spark;
        }
        return .flint;
    }

    pub fn wire(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => "flint",
            .inkling => "inkling",
            .qwen4 => "qwen4",
            .glimmer => "glimmer",
            .glimmer_int8 => "glimmer_int8",
            .spark => "spark",
        };
    }

    pub fn label(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => "Flint INT4",
            .inkling => "Inkling 2 Mini",
            .qwen4 => "Qwen4-35B-A3B",
            .glimmer => "Muse-Glimmer-1.5-30B-INT4",
            .glimmer_int8 => "Muse-Glimmer-1.5-30B-INT8",
            .spark => "Muse-Spark-Open-816B-A42B",
        };
    }

    pub fn familyLabel(self: ModelKind) []const u8 {
        return switch (self) {
            .glimmer, .glimmer_int8 => "Muse-Glimmer",
            .spark => "Muse-Spark",
            else => self.label(),
        };
    }

    pub fn modelId(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => model,
            .inkling => inkling_model,
            .qwen4 => qwen4_model,
            .glimmer => glimmer_model,
            .glimmer_int8 => glimmer_int8_model,
            .spark => spark_model,
        };
    }

    /// Unlike the settings parser, an unrelated catalog ID must never default to Flint.
    pub fn fromModelId(id: []const u8) ?ModelKind {
        if (!std.mem.startsWith(u8, id, provider ++ "/")) return null;
        for (all) |kind| if (std.mem.eql(u8, kind.modelId(), id)) return kind;
        if (std.mem.eql(u8, id, glimmer_model ++ "-int4")) return .glimmer;
        return null;
    }

    /// Keep the precision visible when the full catalog label would truncate.
    pub fn shortLabel(self: ModelKind) []const u8 {
        return switch (self) {
            .glimmer => "Glimmer INT4",
            .glimmer_int8 => "Glimmer INT8",
            .spark => "Muse-Spark",
            else => self.label(),
        };
    }

    pub fn binaryName(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => "flint",
            .inkling, .qwen4 => "nano",
            .glimmer, .glimmer_int8 => "nano-glimmer",
            .spark => "nano-spark",
        };
    }

    pub fn envVar(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => "FLINT_BINARY",
            .inkling, .qwen4 => "NANO_BINARY",
            .glimmer, .glimmer_int8 => "NANO_GLIMMER_BIN",
            .spark => "NANO_SPARK_BIN",
        };
    }

    pub fn downloadUrl(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => download_url,
            .inkling => inkling_download_url,
            .qwen4 => qwen4_download_url,
            .glimmer, .glimmer_int8 => glimmer_download_url,
            .spark => spark_download_url,
        };
    }

    pub fn setupText(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => "Download the INT4 weights (about 23 GB), pick a context window that fits your Mac's unified memory, then turn the local server on. Choose " ++ model ++ " from Graff's model picker.",
            .inkling => "Download the Inkling 2 Mini weights (about 20 GB), pick a context window, then turn the local server on. Choose " ++ inkling_model ++ " from Graff's model picker.",
            .qwen4 => "Download the Qwen4-35B-A3B 4-bit weights (about 32 GB) with optional DFlash2 draft, pick a context window, then turn the local server on. Choose " ++ qwen4_model ++ " from Graff's model picker.",
            .glimmer => "Download the Muse-Glimmer-1.5-30B INT4 weights (about 18 GB) with INT4 DFlash2 assistant draft, pick a context window, then turn the local server on. Choose " ++ glimmer_model ++ " from Graff's model picker.",
            .glimmer_int8 => "Download the Muse-Glimmer-1.5-30B INT8 weights (about 39 GB) with BF16 DFlash2 assistant draft, pick a context window, then turn the local server on. Choose " ++ glimmer_int8_model ++ " from Graff's model picker.",
            .spark => "Download Muse-Spark-Open-816B-A42B weights (about 346 GB oQ3e for 512 GB Macs, or about 221 GB 2-bit for 256 GB Macs) with optional DFlash2 draft, pick a context window, then turn the local server on. Choose " ++ spark_model ++ " from Graff's model picker.",
        };
    }

    /// What the download button leads to, said before anyone follows it:
    /// where it opens, how much it is, and what running it needs.
    pub fn downloadNote(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => "Opens " ++ download_url ++ " in your browser. The weights are about 23 GB; running them needs 32 GB of unified memory or more.",
            .inkling => "Opens " ++ inkling_download_url ++ " in your browser. The weights are about 20 GB; running them needs 32 GB of unified memory or more.",
            .qwen4 => "Opens " ++ qwen4_download_url ++ " in your browser. The weights are about 32 GB; running them needs 32 GB of unified memory or more.",
            .glimmer => "Opens " ++ glimmer_download_url ++ " in your browser. The INT4 weights are about 18 GB including the INT4 DFlash2 draft; running them needs 32 GB of unified memory or more.",
            .glimmer_int8 => "Opens " ++ glimmer_download_url ++ " in your browser. The INT8 weights are about 39 GB including the BF16 DFlash2 draft; running them needs 48 GB of unified memory or more.",
            .spark => "Opens " ++ spark_download_url ++ " in your browser. The oQ3e weights are about 346 GB (512 GB of unified memory or more); 2-bit mixed weights are about 221 GB (256 GB of unified memory).",
        };
    }

    pub fn minRamGb(self: ModelKind) u32 {
        return switch (self) {
            .flint, .inkling, .qwen4, .glimmer => 32,
            .glimmer_int8 => 48,
            .spark => 512,
        };
    }

    pub fn dialogTitle(self: ModelKind) []const u8 {
        return switch (self) {
            .flint => "Choose Flint INT4 weights folder",
            .inkling => "Choose Inkling 2 Mini weights folder",
            .qwen4 => "Choose Qwen4-35B-A3B weights folder",
            .glimmer => "Choose Muse-Glimmer-1.5-30B-INT4 weights folder",
            .glimmer_int8 => "Choose Muse-Glimmer-1.5-30B-INT8 weights folder",
            .spark => "Choose Muse-Spark-Open-816B-A42B weights folder",
        };
    }
};

pub const State = enum {
    stopped,
    starting,
    running,
    @"error",

    pub fn parse(raw: []const u8) State {
        if (std.mem.eql(u8, raw, "starting")) return .starting;
        if (std.mem.eql(u8, raw, "running")) return .running;
        if (std.mem.eql(u8, raw, "error")) return .@"error";
        return .stopped;
    }
};

pub const RamTier = enum {
    unsupported_platform,
    insufficient_ram,
    tight,
    good,
    optimal,

    pub fn parse(raw: []const u8) RamTier {
        if (std.mem.eql(u8, raw, "insufficient_ram")) return .insufficient_ram;
        if (std.mem.eql(u8, raw, "tight")) return .tight;
        if (std.mem.eql(u8, raw, "good")) return .good;
        if (std.mem.eql(u8, raw, "optimal")) return .optimal;
        return .unsupported_platform;
    }
};

pub const Status = struct {
    platform_supported: bool = false,
    external_override: bool = false,
    ram_supported: bool = false,
    ram_tier: RamTier = .unsupported_platform,
    total_ram_gb: u32 = 0,
    total_ram_bytes: u64 = 0,
    metal_budget_gb: u32 = 0,
    min_ram_gb: u32 = 32,
    recommended_context: u32 = 0,
    max_context: u32 = 0,
    estimated_footprint_gb: u32 = 25,
    model_kind: ModelKind = .flint,
    binary_available: bool = false,
    flint_binary_available: bool = false,
    nano_binary_available: bool = false,
    glimmer_binary_available: bool = false,
    spark_binary_available: bool = false,
    checkpoint_valid: bool = false,
    flint_checkpoint_valid: bool = false,
    inkling_checkpoint_valid: bool = false,
    qwen4_checkpoint_valid: bool = false,
    qwen4_draft_detected: bool = false,
    glimmer_checkpoint_valid: bool = false,
    glimmer_draft_detected: bool = false,
    glimmer_int8_checkpoint_valid: bool = false,
    glimmer_int8_draft_detected: bool = false,
    spark_checkpoint_valid: bool = false,
    spark_draft_detected: bool = false,
    checkpoint_bytes: u64 = 0,
    state: State = .stopped,
    context: u32 = 32_768,
    checkpoint_dir: std.ArrayList(u8) = .empty,
    checkpoint_hint: std.ArrayList(u8) = .empty,
    flint_checkpoint_dir: std.ArrayList(u8) = .empty,
    flint_checkpoint_hint: std.ArrayList(u8) = .empty,
    inkling_checkpoint_dir: std.ArrayList(u8) = .empty,
    inkling_checkpoint_hint: std.ArrayList(u8) = .empty,
    qwen4_checkpoint_dir: std.ArrayList(u8) = .empty,
    qwen4_checkpoint_hint: std.ArrayList(u8) = .empty,
    glimmer_checkpoint_dir: std.ArrayList(u8) = .empty,
    glimmer_checkpoint_hint: std.ArrayList(u8) = .empty,
    glimmer_int8_checkpoint_dir: std.ArrayList(u8) = .empty,
    glimmer_int8_checkpoint_hint: std.ArrayList(u8) = .empty,
    spark_checkpoint_dir: std.ArrayList(u8) = .empty,
    spark_checkpoint_hint: std.ArrayList(u8) = .empty,
    endpoint_url: std.ArrayList(u8) = .empty,
    err: std.ArrayList(u8) = .empty,
    /// The engine's `downloads`, one slot per model (`downloadFor`).
    downloads: [ModelKind.all.len]DownloadSlot = @splat(.{}),

    pub fn deinit(self: *Status, gpa: Allocator) void {
        for (&self.downloads) |*slot| slot.deinit(gpa);
        self.checkpoint_dir.deinit(gpa);
        self.checkpoint_hint.deinit(gpa);
        self.flint_checkpoint_dir.deinit(gpa);
        self.flint_checkpoint_hint.deinit(gpa);
        self.inkling_checkpoint_dir.deinit(gpa);
        self.inkling_checkpoint_hint.deinit(gpa);
        self.qwen4_checkpoint_dir.deinit(gpa);
        self.qwen4_checkpoint_hint.deinit(gpa);
        self.glimmer_checkpoint_dir.deinit(gpa);
        self.glimmer_checkpoint_hint.deinit(gpa);
        self.glimmer_int8_checkpoint_dir.deinit(gpa);
        self.glimmer_int8_checkpoint_hint.deinit(gpa);
        self.spark_checkpoint_dir.deinit(gpa);
        self.spark_checkpoint_hint.deinit(gpa);
        self.endpoint_url.deinit(gpa);
        self.err.deinit(gpa);
    }

    pub fn replaceFromJson(self: *Status, gpa: Allocator, v: json.Value) !void {
        if (v != .object) return error.UnexpectedShape;
        const o = v.object;
        self.platform_supported = boolField(o, "platformSupported", false);
        self.external_override = boolField(o, "externalOverride", false);
        self.ram_supported = boolField(o, "ramSupported", false);
        self.ram_tier = RamTier.parse(strField(o, "ramTier") orelse "unsupported_platform");
        self.total_ram_gb = u32Field(o, "totalRamGb", 0);
        self.total_ram_bytes = u64Field(o, "totalRamBytes");
        self.metal_budget_gb = u32Field(o, "metalBudgetGb", 0);
        self.min_ram_gb = u32Field(o, "minRamGb", 32);
        self.recommended_context = u32Field(o, "recommendedContext", 0);
        self.max_context = u32Field(o, "maxContext", 0);
        self.estimated_footprint_gb = u32Field(o, "estimatedFootprintGb", 25);
        self.model_kind = ModelKind.parse(strField(o, "modelKind") orelse "flint");
        self.binary_available = boolField(o, "binaryAvailable", false);
        self.flint_binary_available = boolField(o, "flintBinaryAvailable", if (self.model_kind == .flint) self.binary_available else false);
        self.nano_binary_available = boolField(o, "nanoBinaryAvailable", if (self.model_kind == .inkling or self.model_kind == .qwen4) self.binary_available else false);
        self.glimmer_binary_available = boolField(o, "glimmerBinaryAvailable", if (self.model_kind == .glimmer or self.model_kind == .glimmer_int8) self.binary_available else false);
        self.spark_binary_available = boolField(o, "sparkBinaryAvailable", if (self.model_kind == .spark) self.binary_available else false);
        self.checkpoint_valid = boolField(o, "checkpointValid", false);
        self.flint_checkpoint_valid = boolField(o, "flintCheckpointValid", if (self.model_kind == .flint) self.checkpoint_valid else false);
        self.inkling_checkpoint_valid = boolField(o, "inklingCheckpointValid", if (self.model_kind == .inkling) self.checkpoint_valid else false);
        self.qwen4_checkpoint_valid = boolField(o, "qwen4CheckpointValid", if (self.model_kind == .qwen4) self.checkpoint_valid else false);
        self.qwen4_draft_detected = boolField(o, "qwen4DraftDetected", false);
        self.glimmer_checkpoint_valid = boolField(o, "glimmerCheckpointValid", if (self.model_kind == .glimmer) self.checkpoint_valid else false);
        self.glimmer_draft_detected = boolField(o, "glimmerDraftDetected", false);
        self.glimmer_int8_checkpoint_valid = boolField(o, "glimmerInt8CheckpointValid", if (self.model_kind == .glimmer_int8) self.checkpoint_valid else false);
        self.glimmer_int8_draft_detected = boolField(o, "glimmerInt8DraftDetected", false);
        self.spark_checkpoint_valid = boolField(o, "sparkCheckpointValid", if (self.model_kind == .spark) self.checkpoint_valid else false);
        self.spark_draft_detected = boolField(o, "sparkDraftDetected", false);
        self.checkpoint_bytes = u64Field(o, "checkpointBytes");
        self.state = State.parse(strField(o, "state") orelse "stopped");
        self.context = u32Field(o, "context", self.recommended_context);
        const dir = strField(o, "checkpointDir") orelse "";
        const hint = strField(o, "checkpointHint") orelse "";
        try setSlice(gpa, &self.checkpoint_dir, dir);
        try setSlice(gpa, &self.checkpoint_hint, hint);
        try setSlice(gpa, &self.flint_checkpoint_dir, strField(o, "flintCheckpointDir") orelse if (self.model_kind == .flint) dir else "");
        try setSlice(gpa, &self.flint_checkpoint_hint, strField(o, "flintCheckpointHint") orelse if (self.model_kind == .flint) hint else "");
        try setSlice(gpa, &self.inkling_checkpoint_dir, strField(o, "inklingCheckpointDir") orelse if (self.model_kind == .inkling) dir else "");
        try setSlice(gpa, &self.inkling_checkpoint_hint, strField(o, "inklingCheckpointHint") orelse if (self.model_kind == .inkling) hint else "");
        try setSlice(gpa, &self.qwen4_checkpoint_dir, strField(o, "qwen4CheckpointDir") orelse if (self.model_kind == .qwen4) dir else "");
        try setSlice(gpa, &self.qwen4_checkpoint_hint, strField(o, "qwen4CheckpointHint") orelse if (self.model_kind == .qwen4) hint else "");
        try setSlice(gpa, &self.glimmer_checkpoint_dir, strField(o, "glimmerCheckpointDir") orelse if (self.model_kind == .glimmer) dir else "");
        try setSlice(gpa, &self.glimmer_checkpoint_hint, strField(o, "glimmerCheckpointHint") orelse if (self.model_kind == .glimmer) hint else "");
        try setSlice(gpa, &self.glimmer_int8_checkpoint_dir, strField(o, "glimmerInt8CheckpointDir") orelse if (self.model_kind == .glimmer_int8) dir else "");
        try setSlice(gpa, &self.glimmer_int8_checkpoint_hint, strField(o, "glimmerInt8CheckpointHint") orelse if (self.model_kind == .glimmer_int8) hint else "");
        try setSlice(gpa, &self.spark_checkpoint_dir, strField(o, "sparkCheckpointDir") orelse if (self.model_kind == .spark) dir else "");
        try setSlice(gpa, &self.spark_checkpoint_hint, strField(o, "sparkCheckpointHint") orelse if (self.model_kind == .spark) hint else "");
        try setSlice(gpa, &self.endpoint_url, strField(o, "endpointUrl") orelse "");
        try setSlice(gpa, &self.err, strField(o, "error") orelse "");
        // A status without `downloads` (an engine from before them) has none.
        for (&self.downloads) |*slot| slot.present = false;
        const list = o.get("downloads") orelse return;
        if (list != .array) return;
        for (list.array.items) |item| {
            if (item != .object) continue;
            const d = item.object;
            const wire = strField(d, "model") orelse continue;
            // The model by its exact wire name: `ModelKind.parse` reads
            // anything it doesn't know as Flint.
            const at = for (ModelKind.all, 0..) |kind, i| {
                if (std.mem.eql(u8, kind.wire(), wire)) break i;
            } else continue;
            // A state this build doesn't know is no download.
            const state = std.meta.stringToEnum(DownloadState, strField(d, "state") orelse continue) orelse continue;
            const slot = &self.downloads[at];
            slot.state = state;
            slot.bytes_done = u64Field(d, "bytesDone");
            slot.bytes_total = u64Field(d, "bytesTotal");
            slot.retryable = boolField(d, "retryable", false);
            try setSlice(gpa, &slot.current_file, strField(d, "currentFile") orelse "");
            try setSlice(gpa, &slot.destination, strField(d, "destination") orelse "");
            try setSlice(gpa, &slot.err, strField(d, "error") orelse "");
            slot.present = true;
        }
    }
};

/// One model's `downloads` entry as `Status` keeps it.
const DownloadSlot = struct {
    present: bool = false,
    state: DownloadState = .not_downloaded,
    bytes_done: u64 = 0,
    bytes_total: u64 = 0,
    retryable: bool = false,
    current_file: std.ArrayList(u8) = .empty,
    destination: std.ArrayList(u8) = .empty,
    err: std.ArrayList(u8) = .empty,

    fn deinit(self: *DownloadSlot, gpa: Allocator) void {
        self.current_file.deinit(gpa);
        self.destination.deinit(gpa);
        self.err.deinit(gpa);
    }
};

fn u64Field(o: json.ObjectMap, key: []const u8) u64 {
    const val = o.get(key) orelse return 0;
    if (val != .integer or val.integer < 0) return 0;
    return @intCast(val.integer);
}

fn boolField(o: json.ObjectMap, key: []const u8, fallback: bool) bool {
    const val = o.get(key) orelse return fallback;
    return if (val == .bool) val.bool else fallback;
}

fn u32Field(o: json.ObjectMap, key: []const u8, fallback: u32) u32 {
    const val = o.get(key) orelse return fallback;
    if (val != .integer or val.integer < 0) return fallback;
    return std.math.cast(u32, val.integer) orelse fallback;
}

fn strField(o: json.ObjectMap, key: []const u8) ?[]const u8 {
    const val = o.get(key) orelse return null;
    return if (val == .string) val.string else null;
}

fn setSlice(gpa: Allocator, dst: *std.ArrayList(u8), src: []const u8) !void {
    dst.clearRetainingCapacity();
    try dst.appendSlice(gpa, src);
}

/// Estimated Apple Silicon unified memory footprint (GB) for Flint INT4 or
/// Inkling 2 Mini. Mirrors `crates/engine/src/flint_policy.rs`.
pub fn estimatedFootprintGbFor(kind: ModelKind, context: u32) u32 {
    return switch (kind) {
        .flint => if (context <= 8_192)
            25
        else if (context <= 16_384)
            27
        else if (context <= 32_768)
            31
        else if (context <= 65_536)
            37
        else
            49,
        .inkling => if (context <= 8_192)
            24
        else if (context <= 16_384)
            25
        else if (context <= 32_768)
            27
        else if (context <= 65_536)
            31
        else
            39,
        .qwen4 => if (context <= 8_192)
            24
        else if (context <= 16_384)
            25
        else if (context <= 32_768)
            26
        else if (context <= 65_536)
            28
        else
            32,
        .glimmer => if (context <= 8_192)
            20
        else if (context <= 16_384)
            21
        else if (context <= 32_768)
            23
        else if (context <= 65_536)
            27
        else
            35,
        .glimmer_int8 => if (context <= 8_192)
            40
        else if (context <= 16_384)
            41
        else if (context <= 32_768)
            43
        else if (context <= 65_536)
            47
        else
            55,
        .spark => if (context <= 8_192)
            368
        else if (context <= 16_384)
            372
        else if (context <= 32_768)
            380
        else if (context <= 65_536)
            400
        else
            440,
    };
}

pub fn estimatedFootprintGb(context: u32) u32 {
    return estimatedFootprintGbFor(.flint, context);
}

pub fn contextLabel(context: u32) []const u8 {
    return switch (context) {
        8_192 => "8K",
        16_384 => "16K",
        32_768 => "32K",
        65_536 => "64K",
        131_072 => "128K",
        else => "32K",
    };
}

pub fn effectiveModel(st: *const Status, chosen: ?ModelKind) ModelKind {
    if (st.state == .running) return st.model_kind;
    return chosen orelse st.model_kind;
}

pub fn binaryAvailableFor(st: *const Status, kind: ModelKind) bool {
    return switch (kind) {
        .flint => st.flint_binary_available or (st.model_kind == .flint and st.binary_available),
        .inkling, .qwen4 => st.nano_binary_available or (st.model_kind == kind and st.binary_available),
        .glimmer, .glimmer_int8 => st.glimmer_binary_available or ((st.model_kind == .glimmer or st.model_kind == .glimmer_int8) and st.binary_available),
        .spark => st.spark_binary_available or (st.model_kind == .spark and st.binary_available),
    };
}

pub fn checkpointDirFor(st: *const Status, kind: ModelKind) []const u8 {
    return switch (kind) {
        .flint => if (st.flint_checkpoint_dir.items.len > 0) st.flint_checkpoint_dir.items else st.checkpoint_dir.items,
        .inkling => st.inkling_checkpoint_dir.items,
        .qwen4 => st.qwen4_checkpoint_dir.items,
        .glimmer => st.glimmer_checkpoint_dir.items,
        .glimmer_int8 => st.glimmer_int8_checkpoint_dir.items,
        .spark => st.spark_checkpoint_dir.items,
    };
}

pub fn checkpointValidFor(st: *const Status, kind: ModelKind) bool {
    return switch (kind) {
        .flint => st.flint_checkpoint_valid or (st.model_kind == .flint and st.checkpoint_valid),
        .inkling => st.inkling_checkpoint_valid or (st.model_kind == .inkling and st.checkpoint_valid),
        .qwen4 => st.qwen4_checkpoint_valid or (st.model_kind == .qwen4 and st.checkpoint_valid),
        .glimmer => st.glimmer_checkpoint_valid or (st.model_kind == .glimmer and st.checkpoint_valid),
        .glimmer_int8 => st.glimmer_int8_checkpoint_valid or (st.model_kind == .glimmer_int8 and st.checkpoint_valid),
        .spark => st.spark_checkpoint_valid or (st.model_kind == .spark and st.checkpoint_valid),
    };
}

pub fn checkpointHintFor(st: *const Status, kind: ModelKind) []const u8 {
    return switch (kind) {
        .flint => if (st.flint_checkpoint_hint.items.len > 0) st.flint_checkpoint_hint.items else st.checkpoint_hint.items,
        .inkling => st.inkling_checkpoint_hint.items,
        .qwen4 => st.qwen4_checkpoint_hint.items,
        .glimmer => st.glimmer_checkpoint_hint.items,
        .glimmer_int8 => st.glimmer_int8_checkpoint_hint.items,
        .spark => st.spark_checkpoint_hint.items,
    };
}

const gib: u64 = 1024 * 1024 * 1024;
const spark_2bit_max_bytes: u64 = 232 * gib;

fn sparkKvOverheadGb(context: u32) u32 {
    if (context <= 8_192) return 1;
    if (context <= 16_384) return 2;
    if (context <= 32_768) return 3;
    if (context <= 65_536) return 5;
    return 9;
}

pub fn estimatedFootprintGbForCheckpoint(kind: ModelKind, context: u32, checkpoint_bytes: u64) u32 {
    if (kind == .spark and checkpoint_bytes > 0) {
        const shard_gib: u32 = @intCast((checkpoint_bytes + gib - 1) / gib);
        const runtime_overhead: u32 = if (checkpoint_bytes <= spark_2bit_max_bytes) 7 else 14;
        return shard_gib + runtime_overhead + sparkKvOverheadGb(context);
    }
    return estimatedFootprintGbFor(kind, context);
}

pub fn effectiveContextFor(st: *const Status, kind: ModelKind, chosen: ?u32) u32 {
    if (st.state == .running and st.context > 0) return st.context;
    const max_ctx = maxContextFor(st, kind);
    if (chosen) |c| {
        if (c > 0 and (max_ctx == 0 or c <= max_ctx)) return c;
    }
    if (kind == st.model_kind and st.context > 0 and (max_ctx == 0 or st.context <= max_ctx)) return st.context;
    const rec = recommendedContextFor(st, kind);
    if (rec > 0) return rec;
    return 8_192;
}

pub fn effectiveContext(st: *const Status, chosen: ?u32) u32 {
    return effectiveContextFor(st, st.model_kind, chosen);
}

pub fn minRamGbFor(kind: ModelKind) u32 {
    return kind.minRamGb();
}

pub fn effectiveMinRamGb(st: *const Status, kind: ModelKind) u32 {
    if (kind == st.model_kind and st.min_ram_gb > 0) return st.min_ram_gb;
    return minRamGbFor(kind);
}

pub fn ramSupportedFor(st: *const Status, kind: ModelKind) bool {
    if (!st.platform_supported) return false;
    if (kind == st.model_kind) return st.ram_supported;
    const req = minRamGbFor(kind);
    if (!st.ram_supported and req >= st.min_ram_gb) return false;
    if (st.total_ram_gb > 0) return st.total_ram_gb >= req;
    return st.ram_supported;
}

/// Whether the user may pick a weights folder for `kind`. A 256 GB Mac can
/// still pick a 2-bit Spark checkpoint even before Spark is active.
pub fn canChooseWeightsFor(st: *const Status, kind: ModelKind) bool {
    if (!st.platform_supported) return false;
    if (ramSupportedFor(st, kind)) return true;
    return kind == .spark and st.total_ram_gb >= 240;
}

pub fn maxContextFor(st: *const Status, kind: ModelKind) u32 {
    if (!ramSupportedFor(st, kind)) return 0;
    if (kind == st.model_kind) return st.max_context;
    if (kind == .spark) return if (st.total_ram_gb >= 480) 131_072 else 16_384;
    if (kind == .glimmer_int8) return if (st.total_ram_gb < 62) 32_768 else 131_072;
    if (st.total_ram_gb < 46) return 16_384;
    if (st.total_ram_gb < 62) return 65_536;
    return 131_072;
}

pub fn recommendedContextFor(st: *const Status, kind: ModelKind) u32 {
    if (!ramSupportedFor(st, kind)) return 0;
    if (kind == st.model_kind) return st.recommended_context;
    if (kind == .spark) return if (st.total_ram_gb >= 480) 65_536 else 8_192;
    if (st.total_ram_gb < 46) return 8_192;
    if (st.total_ram_gb < 94) return 32_768;
    return 65_536;
}

pub fn ramTierFor(st: *const Status, kind: ModelKind) RamTier {
    if (!st.platform_supported) return .unsupported_platform;
    if (!ramSupportedFor(st, kind)) return .insufficient_ram;
    if (kind == st.model_kind) return st.ram_tier;
    const max_ctx = maxContextFor(st, kind);
    if (max_ctx <= 16_384) return .tight;
    if (max_ctx <= 65_536) return .good;
    return .optimal;
}

pub fn needsRamBadge(min_gb: u32) []const u8 {
    return switch (min_gb) {
        32 => "Needs 32 GB RAM",
        48 => "Needs 48 GB RAM",
        64 => "Needs 64 GB RAM",
        128 => "Needs 128 GB RAM",
        256 => "Needs 256 GB RAM",
        512 => "Needs 512 GB RAM",
        else => "Insufficient RAM",
    };
}

pub fn canStartFor(st: *const Status, kind: ModelKind, selected_context: u32, has_custom_dir: bool) bool {
    if (!st.platform_supported or !ramSupportedFor(st, kind) or !binaryAvailableFor(st, kind)) return false;
    if (!checkpointValidFor(st, kind) and !has_custom_dir) return false;
    return selected_context > 0 and selected_context <= maxContextFor(st, kind);
}

pub fn canStart(st: *const Status, selected_context: u32, has_custom_dir: bool) bool {
    return canStartFor(st, st.model_kind, selected_context, has_custom_dir);
}

fn effectiveFootprintGb(st: *const Status, kind: ModelKind, selected_context: u32) u32 {
    if (kind == st.model_kind) {
        if (st.checkpoint_bytes > 0) {
            return estimatedFootprintGbForCheckpoint(kind, selected_context, st.checkpoint_bytes);
        }
        if (st.estimated_footprint_gb > 0 and selected_context == st.context) {
            return st.estimated_footprint_gb;
        }
        // If engine reported a 2-bit Spark footprint without checkpoint_bytes, keep KV deltas relative to it.
        if (kind == .spark and st.min_ram_gb == 256 and st.estimated_footprint_gb > 0) {
            const base = st.estimated_footprint_gb -| sparkKvOverheadGb(if (st.context > 0) st.context else 8_192);
            return base + sparkKvOverheadGb(selected_context);
        }
    }
    return estimatedFootprintGbFor(kind, selected_context);
}

pub fn ramFractionFor(st: *const Status, kind: ModelKind, selected_context: u32) f32 {
    if (st.total_ram_gb == 0) return 0;
    const est: f32 = @floatFromInt(effectiveFootprintGb(st, kind, selected_context));
    const total: f32 = @floatFromInt(st.total_ram_gb);
    return std.math.clamp(est / total, 0.0, 1.0);
}

pub fn ramFraction(st: *const Status, selected_context: u32) f32 {
    return ramFractionFor(st, st.model_kind, selected_context);
}

/// The card's status pill for `kind`. A model whose weights the engine
/// hasn't found says so instead of a plain "Off", unless a folder was just
/// picked here (the engine checks that one when the server starts).
pub fn statusBadgeFor(st: *const Status, kind: ModelKind, busy: bool, has_custom_dir: bool) []const u8 {
    if (busy) return if (st.state == .running) "Stopping…" else "Starting…";
    return switch (st.state) {
        .running => "Running",
        .starting => "Starting…",
        .@"error" => "Error",
        .stopped => if (!st.platform_supported)
            "Apple Silicon only"
        else if (!ramSupportedFor(st, kind))
            needsRamBadge(effectiveMinRamGb(st, kind))
        else if (!binaryAvailableFor(st, kind))
            "Runtime missing"
        else if (!checkpointValidFor(st, kind) and !has_custom_dir)
            // Not while they are arriving or being checked.
            if (downloadFor(st, kind)) |d| switch (d.state) {
                .downloading => "Downloading weights",
                .verifying => "Verifying weights",
                else => "Weights needed",
            } else "Weights needed"
        else
            "Off",
    };
}

pub fn statusBadge(st: *const Status, busy: bool) []const u8 {
    return statusBadgeFor(st, st.model_kind, busy, false);
}

/// Why the server last failed, from the engine's status, with what to do
/// about it; empty while nothing has failed.
pub fn failureText(st: *const Status) []const u8 {
    if (st.state != .@"error") return "";
    return if (st.err.items.len > 0) st.err.items else "The local server stopped unexpectedly. Turn it back on and try again.";
}

pub fn ramSummaryFor(buf: []u8, st: *const Status, kind: ModelKind, selected_context: u32) []const u8 {
    if (!st.platform_supported) return "Requires macOS on Apple Silicon (arm64)";
    if (!ramSupportedFor(st, kind)) {
        const min_est = if (kind == st.model_kind and st.estimated_footprint_gb > 0)
            st.estimated_footprint_gb
        else
            estimatedFootprintGbFor(kind, 8_192);
        return std.fmt.bufPrint(buf, "{d} GB unified memory · needs at least {d} GB (~{d} GB minimum)", .{
            st.total_ram_gb,
            effectiveMinRamGb(st, kind),
            min_est,
        }) catch "Insufficient unified memory";
    }
    const est = effectiveFootprintGb(st, kind, selected_context);
    return std.fmt.bufPrint(buf, "{d} GB unified memory · ~{d} GB estimated for {s} context", .{
        st.total_ram_gb,
        est,
        contextLabel(selected_context),
    }) catch "Unified memory ready";
}

pub fn ramSummary(buf: []u8, st: *const Status, selected_context: u32) []const u8 {
    return ramSummaryFor(buf, st, st.model_kind, selected_context);
}

fn insufficientRamAdvice(min_gb: u32) []const u8 {
    return switch (min_gb) {
        32 => "This model needs at least 32 GB of unified memory.",
        48 => "This model needs at least 48 GB of unified memory.",
        64 => "This model needs at least 64 GB of unified memory.",
        128 => "This model needs at least 128 GB of unified memory.",
        256 => "This model needs at least 256 GB of unified memory.",
        512 => "This model needs at least 512 GB of unified memory.",
        else => "This Mac does not have enough unified memory for this model.",
    };
}

fn tightRamAdvice(min_gb: u32) []const u8 {
    return switch (min_gb) {
        32 => "Tight fit on 32 GB Macs — close memory-heavy apps before starting. Context is capped at 16K.",
        48 => "Tight fit on 48 GB Macs — close memory-heavy apps before starting. Context is capped at 32K.",
        256 => "Tight fit on 256 GB Macs — close memory-heavy apps before starting. Context is capped at 16K.",
        512 => "Tight fit on 512 GB Macs — close memory-heavy apps before starting. Context is capped at 16K.",
        else => "Tight fit in unified memory — close memory-heavy apps before starting. Context is capped at 16K.",
    };
}

pub fn ramAdviceFor(st: *const Status, kind: ModelKind) []const u8 {
    if (!st.platform_supported) {
        return "NanoAttention local models run on Apple Silicon Macs only for now.";
    }
    if (!ramSupportedFor(st, kind)) {
        if (kind == .spark and st.total_ram_gb >= 240 and st.total_ram_gb < 480) {
            return "256 GB Mac: choose a compatible 2-bit Spark checkpoint (~221 GB). Standard oQ3e weights require 512 GB of unified memory.";
        }
        return insufficientRamAdvice(effectiveMinRamGb(st, kind));
    }
    return switch (ramTierFor(st, kind)) {
        .unsupported_platform => "NanoAttention local models run on Apple Silicon Macs only for now.",
        .insufficient_ram => insufficientRamAdvice(effectiveMinRamGb(st, kind)),
        .tight => tightRamAdvice(effectiveMinRamGb(st, kind)),
        .good => switch (kind) {
            .flint => "Fits comfortably in unified memory up to 64K context (32K recommended).",
            .inkling => "Inkling 2 Mini (~19.5 GB) fits comfortably up to 64K context.",
            .qwen4 => "Qwen4-35B-A3B (~20 GB active residency) fits comfortably up to 64K context.",
            .glimmer => "Muse-Glimmer-1.5-30B-INT4 (~16 GB weights + DFlash2 draft) fits comfortably up to 64K context.",
            .glimmer_int8 => "Muse-Glimmer-1.5-30B-INT8 (~33 GB weights + BF16 DFlash2 draft) fits comfortably up to 32K context on 48 GB Macs.",
            .spark => "Muse-Spark-Open-816B-A42B fits comfortably up to 64K context.",
        },
        .optimal => switch (kind) {
            .flint => "Full unified memory headroom for Flint INT4 across 8K–128K context.",
            .inkling => "Full unified memory headroom for Inkling 2 Mini across 8K–128K context.",
            .qwen4 => "Full unified memory headroom for Qwen4-35B-A3B across 8K–128K context.",
            .glimmer => "Full unified memory headroom for Muse-Glimmer-1.5-30B-INT4 across 8K–128K context.",
            .glimmer_int8 => "Full unified memory headroom for Muse-Glimmer-1.5-30B-INT8 across 8K–128K context.",
            .spark => "Full unified memory headroom for Muse-Spark-Open-816B-A42B across 8K–128K context.",
        },
    };
}

pub fn ramAdvice(st: *const Status) []const u8 {
    return ramAdviceFor(st, st.model_kind);
}

// ---- In-app weights download (engine: crates/engine/src/model_download.rs).
// Tests: tests_native_download.zig and tests_ui_native_download.zig; the
// plan is docs/test-plans/native-model-download.md.

pub const DownloadState = enum {
    not_downloaded,
    downloading,
    paused,
    verifying,
    failed,
    complete,
};

/// One entry of the engine status's `downloads`. Its text is borrowed from
/// the `Status` it was read from.
pub const Download = struct {
    state: DownloadState = .not_downloaded,
    bytes_done: u64 = 0,
    bytes_total: u64 = 0,
    /// The file being fetched or verified; empty when there is none.
    current_file: []const u8 = "",
    /// The weights folder.
    destination: []const u8 = "",
    /// Why it failed; empty unless `state` is `.failed`.
    err: []const u8 = "",
    /// Whether Retry can help.
    retryable: bool = false,

    /// Whether bytes are moving or being checked: the engine's status is
    /// worth asking for again.
    pub fn active(d: Download) bool {
        return d.state == .downloading or d.state == .verifying;
    }

    /// Whether the card shows the download's own lines (what it is doing,
    /// how far it got, why it failed) in place of the setup hint.
    pub fn underWay(d: Download) bool {
        return d.state != .not_downloaded and d.state != .complete;
    }
};

/// `kind`'s in-app download as the engine reported it; null when the engine
/// reported none (Flint INT4, Inkling 2 Mini, or an engine from before
/// downloads), and the card keeps the browser link.
pub fn downloadFor(st: *const Status, kind: ModelKind) ?Download {
    const slot = &st.downloads[@intFromEnum(kind)];
    if (!slot.present) return null;
    return .{
        .state = slot.state,
        .bytes_done = slot.bytes_done,
        .bytes_total = slot.bytes_total,
        .current_file = slot.current_file.items,
        .destination = slot.destination.items,
        .err = slot.err.items,
        .retryable = slot.retryable,
    };
}

/// A byte count as people read it (`protocol/desktop/model-download.json`):
/// decimal units, one decimal place, rounded down.
pub fn formatSize(buf: []u8, bytes: u64) []const u8 {
    const units = [_]struct { name: []const u8, size: u64 }{
        .{ .name = "GB", .size = 1_000_000_000 },
        .{ .name = "MB", .size = 1_000_000 },
        .{ .name = "kB", .size = 1_000 },
    };
    for (units) |u| {
        if (bytes >= u.size) return std.fmt.bufPrint(buf, "{d}.{d} {s}", .{ bytes / u.size, bytes % u.size / (u.size / 10), u.name }) catch "";
    }
    if (bytes == 1) return "1 byte";
    return std.fmt.bufPrint(buf, "{d} bytes", .{bytes}) catch "";
}

/// Whole percent done, rounded down; 100 only once every byte is there.
pub fn downloadPercent(done: u64, total: u64) u8 {
    if (total == 0) return 0;
    if (done >= total) return 100;
    return @intCast(@as(u128, done) * 100 / total);
}

/// How much of the download is there, 0 to 1, for the card's bar.
pub fn downloadFraction(d: Download) f32 {
    if (d.bytes_total == 0) return 0;
    const done: f64 = @floatFromInt(@min(d.bytes_done, d.bytes_total));
    return @floatCast(done / @as(f64, @floatFromInt(d.bytes_total)));
}

/// "12.4 GB of 32.9 GB · 37%" while bytes are moving or after a failure,
/// "Paused at …" when paused, and nothing before a download or after it.
pub fn downloadProgressLine(buf: []u8, d: Download) []const u8 {
    const lead: []const u8 = switch (d.state) {
        .downloading, .verifying => "",
        .paused => "Paused at ",
        .failed => if (d.bytes_done == 0) return "" else "",
        .not_downloaded, .complete => return "",
    };
    var done_buf: [32]u8 = undefined;
    var total_buf: [32]u8 = undefined;
    return std.fmt.bufPrint(buf, "{s}{s} of {s} · {d}%", .{
        lead,
        formatSize(&done_buf, d.bytes_done),
        formatSize(&total_buf, d.bytes_total),
        downloadPercent(d.bytes_done, d.bytes_total),
    }) catch "";
}

/// What the Download button does, said before it is pressed: how much it
/// fetches, where it puts it, and what is already there.
pub fn downloadNoteFor(buf: []u8, kind: ModelKind, d: Download) []const u8 {
    // A folder path too long for `buf` is named by its last part, so the
    // size and what is kept are always said.
    return downloadNoteWith(buf, kind, d, d.destination) orelse
        downloadNoteWith(buf, kind, d, std.fs.path.basename(d.destination)) orelse
        downloadNoteWith(buf, kind, d, "the models folder") orelse "";
}

pub fn downloadNote(buf: []u8, d: Download) []const u8 {
    return downloadNoteFor(buf, .qwen4, d);
}

/// The bytes `downloadNote` needs to name `d`'s whole folder.
pub fn downloadNoteLen(d: Download) usize {
    return d.destination.len + 280;
}

fn downloadNoteWith(buf: []u8, kind: ModelKind, d: Download, folder: []const u8) ?[]const u8 {
    // The total to the nearest whole GB ("about 33 GB").
    const about_gb = (d.bytes_total + 500_000_000) / 1_000_000_000;
    const payload_desc = switch (kind) {
        .glimmer => "4-bit weights and the INT4 DFlash2 draft",
        .glimmer_int8 => "8-bit weights and the BF16 DFlash2 draft",
        else => "4-bit weights and the DFlash2 draft",
    };
    var kept_buf: [32]u8 = undefined;
    var w: std.Io.Writer = .fixed(buf);
    w.print("Downloads the {s}, about {d} GB, into {s} (the draft goes in the folder beside it).", .{ payload_desc, about_gb, folder }) catch return null;
    if (d.bytes_done > 0) w.print(" {s} already downloaded; the download continues from there.", .{formatSize(&kept_buf, d.bytes_done)}) catch return null;
    w.print(" Running the model needs {d} GB of unified memory or more.", .{minRamGbFor(kind)}) catch return null;
    return w.buffered();
}

/// What Cancel does, said before it is pressed: nothing is deleted.
pub fn downloadCancelNote(buf: []u8, d: Download) []const u8 {
    var kept_buf: [32]u8 = undefined;
    if (d.bytes_done == 0) return "Stops the download.";
    return std.fmt.bufPrint(buf, "Stops the download. The {s} already downloaded stays on disk, and downloading again continues from it.", .{formatSize(&kept_buf, d.bytes_done)}) catch "Stops the download.";
}

test "Native Flint setup links to public weights and names the live route" {
    const testing = std.testing;
    try testing.expectEqualStrings("https://codegraff.com/flint", download_url);
    try testing.expectEqualStrings("nanoattention/flint", model);
    try testing.expect(std.mem.indexOf(u8, setup, model) != null);
}

test "Native Flint RAM guard blocks under 32 GB and caps 32 GB Macs at 16K" {
    const testing = std.testing;
    var low: Status = .{
        .platform_supported = true,
        .ram_supported = false,
        .ram_tier = .insufficient_ram,
        .total_ram_gb = 16,
        .min_ram_gb = 32,
        .max_context = 0,
        .binary_available = true,
        .checkpoint_valid = true,
    };
    try testing.expect(!canStart(&low, 8_192, false));
    try testing.expectEqualStrings("Needs 32 GB RAM", statusBadge(&low, false));

    var tight: Status = .{
        .platform_supported = true,
        .ram_supported = true,
        .ram_tier = .tight,
        .total_ram_gb = 32,
        .min_ram_gb = 32,
        .recommended_context = 8_192,
        .max_context = 16_384,
        .binary_available = true,
        .checkpoint_valid = true,
    };
    try testing.expect(canStart(&tight, 8_192, false));
    try testing.expect(canStart(&tight, 16_384, false));
    try testing.expect(!canStart(&tight, 32_768, false));
    try testing.expect(ramFraction(&tight, 8_192) > 0.75);
}

test "Native Flint parses engine status JSON payload" {
    const testing = std.testing;
    const raw =
        \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":37,"binaryAvailable":true,"checkpointDir":"/tmp/flint","checkpointValid":true,"state":"running","context":65536,"endpointUrl":"http://127.0.0.1:8080/v1/chat/completions"}
    ;
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, raw, .{});
    defer parsed.deinit();
    var st: Status = .{};
    defer st.deinit(testing.allocator);
    try st.replaceFromJson(testing.allocator, parsed.value);
    try testing.expect(st.platform_supported);
    try testing.expect(st.ram_supported);
    try testing.expectEqual(RamTier.optimal, st.ram_tier);
    try testing.expectEqual(State.running, st.state);
    try testing.expectEqual(@as(u32, 65_536), st.context);
    try testing.expectEqualStrings("/tmp/flint", st.checkpoint_dir.items);
    try testing.expectEqualStrings("Running", statusBadge(&st, false));
}

test "NanoAttention states each model's setup honestly" {
    const testing = std.testing;
    var st: Status = .{
        .platform_supported = true,
        .ram_supported = true,
        .ram_tier = .optimal,
        .total_ram_gb = 64,
        .max_context = 131_072,
        .model_kind = .flint,
        .binary_available = true,
        .flint_binary_available = true,
        .nano_binary_available = false,
        .checkpoint_valid = true,
        .flint_checkpoint_valid = true,
        .inkling_checkpoint_valid = false,
    };
    // Installed: Flint's runtime and weights are there; the server is off.
    try testing.expectEqualStrings("Off", statusBadgeFor(&st, .flint, false, false));
    try testing.expect(canStartFor(&st, .flint, 32_768, false));
    // Not installed: no `nano` runtime, so Inkling can't start whatever is picked.
    try testing.expectEqualStrings("Runtime missing", statusBadgeFor(&st, .inkling, false, false));
    try testing.expect(!canStartFor(&st, .inkling, 32_768, true));
    // Runtime there, weights not: says so, and a picked folder lets it try.
    st.nano_binary_available = true;
    try testing.expectEqualStrings("Weights needed", statusBadgeFor(&st, .inkling, false, false));
    try testing.expect(!canStartFor(&st, .inkling, 32_768, false));
    try testing.expectEqualStrings("Off", statusBadgeFor(&st, .inkling, false, true));
    try testing.expect(canStartFor(&st, .inkling, 32_768, true));
    // Failed: the engine's reason, or a remedy when it gave none.
    st.state = .@"error";
    try testing.expectEqualStrings("Error", statusBadgeFor(&st, .inkling, false, false));
    try testing.expectEqualStrings("The local server stopped unexpectedly. Turn it back on and try again.", failureText(&st));
    try st.err.appendSlice(testing.allocator, "Native Inkling runtime (`nano`) was not found (set NANO_BINARY).");
    defer st.err.deinit(testing.allocator);
    try testing.expectEqualStrings(st.err.items, failureText(&st));
    st.state = .stopped;
    try testing.expectEqualStrings("", failureText(&st));
    // Unsupported on this machine: both models, before anything else.
    st.platform_supported = false;
    for (ModelKind.all) |kind| try testing.expectEqualStrings("Apple Silicon only", statusBadgeFor(&st, kind, false, true));
    st.platform_supported = true;
    st.ram_supported = false;
    for (ModelKind.all) |kind| try testing.expectEqualStrings(needsRamBadge(kind.minRamGb()), statusBadgeFor(&st, kind, false, true));
}

test "NanoAttention states the download's size and needs before it opens" {
    const testing = std.testing;
    for (ModelKind.all) |kind| {
        const note = kind.downloadNote();
        try testing.expect(std.mem.indexOf(u8, note, kind.downloadUrl()) != null);
        try testing.expect(std.mem.startsWith(u8, kind.downloadUrl(), "https://"));
        try testing.expect(std.mem.indexOf(u8, note, "GB") != null);
        try testing.expect(std.mem.indexOf(u8, note, "GB of unified memory") != null);
        if (kind == .spark) {
            try testing.expect(std.mem.indexOf(u8, note, "512 GB of unified memory") != null);
        } else if (kind == .glimmer_int8) {
            try testing.expect(std.mem.indexOf(u8, note, "48 GB of unified memory") != null);
        } else {
            try testing.expect(std.mem.indexOf(u8, note, "32 GB of unified memory") != null);
        }
        try testing.expect(std.mem.indexOf(u8, kind.setupText(), "GB") != null);
        try testing.expect(std.mem.indexOf(u8, kind.setupText(), kind.modelId()) != null);
    }
}

test "NanoAttention reads an engine without Inkling as Flint only" {
    // What an engine from before Inkling sends: no modelKind, no per-model fields.
    const testing = std.testing;
    const raw =
        \\{"platformSupported":true,"ramSupported":true,"ramTier":"good","totalRamGb":64,"minRamGb":32,"recommendedContext":32768,"maxContext":65536,"estimatedFootprintGb":31,"binaryAvailable":true,"checkpointDir":"/tmp/flint","checkpointValid":true,"state":"stopped","context":32768}
    ;
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, raw, .{});
    defer parsed.deinit();
    var st: Status = .{};
    defer st.deinit(testing.allocator);
    try st.replaceFromJson(testing.allocator, parsed.value);
    try testing.expectEqual(ModelKind.flint, st.model_kind);
    try testing.expectEqualStrings("/tmp/flint", checkpointDirFor(&st, .flint));
    try testing.expect(canStartFor(&st, .flint, 32_768, false));
    try testing.expectEqualStrings("", checkpointDirFor(&st, .inkling));
    try testing.expectEqualStrings("Runtime missing", statusBadgeFor(&st, .inkling, false, true));
    try testing.expect(!canStartFor(&st, .inkling, 32_768, true));
}

test "NanoAttention parses Qwen4 status fields including DFlash2 draft detection" {
    const testing = std.testing;
    const raw =
        \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":28,"modelKind":"qwen4","modelId":"qwen4-35b-a3b","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"checkpointDir":"/tmp/qwen4","checkpointValid":true,"qwen4CheckpointDir":"/tmp/qwen4","qwen4CheckpointValid":true,"qwen4DraftDetected":true,"state":"stopped","context":65536}
    ;
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, raw, .{});
    defer parsed.deinit();
    var st: Status = .{};
    defer st.deinit(testing.allocator);
    try st.replaceFromJson(testing.allocator, parsed.value);
    try testing.expectEqual(ModelKind.qwen4, st.model_kind);
    try testing.expectEqualStrings("nanoattention/qwen4-35b-a3b", st.model_kind.modelId());
    try testing.expect(st.qwen4_draft_detected);
    try testing.expectEqualStrings("/tmp/qwen4", checkpointDirFor(&st, .qwen4));
    try testing.expect(canStartFor(&st, .qwen4, 65_536, false));
    try testing.expectEqual(@as(u32, 32), estimatedFootprintGbFor(.qwen4, 131_072));
}

test "NanoAttention parses Glimmer status fields including DFlash2 draft detection" {
    const testing = std.testing;
    const raw =
        \\{"platformSupported":true,"ramSupported":true,"ramTier":"optimal","totalRamGb":128,"minRamGb":32,"recommendedContext":65536,"maxContext":131072,"estimatedFootprintGb":27,"modelKind":"glimmer","modelId":"muse-glimmer-1.5-30b","binaryAvailable":true,"flintBinaryAvailable":true,"nanoBinaryAvailable":true,"glimmerBinaryAvailable":true,"checkpointDir":"/tmp/muse-glimmer-1.5-30b-int4","checkpointValid":true,"glimmerCheckpointDir":"/tmp/muse-glimmer-1.5-30b-int4","glimmerCheckpointValid":true,"glimmerDraftDetected":true,"state":"stopped","context":65536}
    ;
    const parsed = try json.parseFromSlice(json.Value, testing.allocator, raw, .{});
    defer parsed.deinit();
    var st: Status = .{};
    defer st.deinit(testing.allocator);
    try st.replaceFromJson(testing.allocator, parsed.value);
    try testing.expectEqual(ModelKind.glimmer, st.model_kind);
    try testing.expectEqualStrings("nanoattention/muse-glimmer-1.5-30b", st.model_kind.modelId());
    try testing.expect(st.glimmer_draft_detected);
    try testing.expectEqualStrings("/tmp/muse-glimmer-1.5-30b-int4", checkpointDirFor(&st, .glimmer));
    try testing.expect(canStartFor(&st, .glimmer, 65_536, false));
    try testing.expectEqual(@as(u32, 23), estimatedFootprintGbFor(.glimmer, 32_768));
}

test "NanoAttention parses Spark status, device budget fields, and dynamic RAM badges" {
    const testing = std.testing;
    // 256 GB Mac with default/oQ3e Spark -> refused with "Needs 512 GB RAM".
    const raw_256 =
        \\{"platformSupported":true,"ramSupported":false,"ramTier":"insufficient_ram","totalRamGb":256,"totalRamBytes":274877906944,"metalBudgetGb":230,"minRamGb":512,"recommendedContext":0,"maxContext":0,"estimatedFootprintGb":368,"modelKind":"spark","modelId":"muse-spark","binaryAvailable":true,"sparkBinaryAvailable":true,"checkpointDir":"/tmp/muse-spark-open-816b-a42b","checkpointValid":true,"sparkCheckpointDir":"/tmp/muse-spark-open-816b-a42b","sparkCheckpointValid":true,"sparkDraftDetected":true,"state":"stopped","context":0}
    ;
    const parsed_256 = try json.parseFromSlice(json.Value, testing.allocator, raw_256, .{});
    defer parsed_256.deinit();
    var st_256: Status = .{};
    defer st_256.deinit(testing.allocator);
    try st_256.replaceFromJson(testing.allocator, parsed_256.value);
    try testing.expectEqual(ModelKind.spark, st_256.model_kind);
    try testing.expectEqualStrings("nanoattention/muse-spark", st_256.model_kind.modelId());
    try testing.expectEqual(@as(u64, 274_877_906_944), st_256.total_ram_bytes);
    try testing.expectEqual(@as(u32, 230), st_256.metal_budget_gb);
    try testing.expectEqual(@as(u32, 512), st_256.min_ram_gb);
    try testing.expect(st_256.spark_draft_detected);
    try testing.expect(!canStartFor(&st_256, .spark, 8_192, false));
    try testing.expectEqualStrings("Needs 512 GB RAM", statusBadgeFor(&st_256, .spark, false, false));
    try testing.expect(std.mem.indexOf(u8, ramAdviceFor(&st_256, .spark), "512 GB") != null);
    var buf: [160]u8 = undefined;
    const summary = ramSummaryFor(&buf, &st_256, .spark, 8_192);
    try testing.expect(std.mem.indexOf(u8, summary, "256 GB unified memory") != null);
    try testing.expect(std.mem.indexOf(u8, summary, "needs at least 512 GB") != null);

    // 256 GB Mac with 2-bit Spark checkpoint -> tight fit at 8K/16K, minRamGb=256.
    const raw_256_2bit =
        \\{"platformSupported":true,"ramSupported":true,"ramTier":"tight","totalRamGb":256,"totalRamBytes":274877906944,"metalBudgetGb":230,"minRamGb":256,"recommendedContext":8192,"maxContext":16384,"estimatedFootprintGb":229,"modelKind":"spark","modelId":"muse-spark","binaryAvailable":true,"sparkBinaryAvailable":true,"checkpointDir":"/tmp/muse-spark-2bit","checkpointValid":true,"sparkCheckpointDir":"/tmp/muse-spark-2bit","sparkCheckpointValid":true,"sparkDraftDetected":false,"state":"stopped","context":8192}
    ;
    const parsed_2bit = try json.parseFromSlice(json.Value, testing.allocator, raw_256_2bit, .{});
    defer parsed_2bit.deinit();
    var st_2bit: Status = .{};
    defer st_2bit.deinit(testing.allocator);
    try st_2bit.replaceFromJson(testing.allocator, parsed_2bit.value);
    try testing.expect(canStartFor(&st_2bit, .spark, 8_192, false));
    try testing.expect(canStartFor(&st_2bit, .spark, 16_384, false));
    try testing.expect(!canStartFor(&st_2bit, .spark, 32_768, false));
    try testing.expectEqualStrings("Off", statusBadgeFor(&st_2bit, .spark, false, false));
    try testing.expect(std.mem.indexOf(u8, ramAdviceFor(&st_2bit, .spark), "256 GB Macs") != null);
    const summary_2bit = ramSummaryFor(&buf, &st_2bit, .spark, 8_192);
    try testing.expect(std.mem.indexOf(u8, summary_2bit, "~229 GB estimated for 8K context") != null);
    // Switching from 8K to 16K on 2-bit Spark stays checkpoint-aware (~230 GB, not 372 GB).
    const summary_2bit_16k = ramSummaryFor(&buf, &st_2bit, .spark, 16_384);
    try testing.expect(std.mem.indexOf(u8, summary_2bit_16k, "~230 GB estimated for 16K context") != null);

    // Switching away from blocked Spark on a 256 GB Mac keeps Flint startable with 128K max context.
    st_256.flint_binary_available = true;
    st_256.flint_checkpoint_valid = true;
    try testing.expect(canChooseWeightsFor(&st_256, .spark));
    try testing.expect(ramSupportedFor(&st_256, .flint));
    try testing.expectEqual(@as(u32, 131_072), maxContextFor(&st_256, .flint));
    try testing.expect(canStartFor(&st_256, .flint, 65_536, false));
}
