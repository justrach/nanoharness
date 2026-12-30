//! Pure hardware, unified-memory, binary, and checkpoint rules for Native Flint
//! (`justrach/nanoattention`). Kept free of I/O in the policy layer so every
//! RAM tier and context guard can be tested deterministically on every OS.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub const GIB: u64 = 1024 * 1024 * 1024;
pub const MIN_RAM_GB: u32 = 32;
pub const MIN_RAM_BYTES: u64 = 30 * GIB;
pub const TIGHT_MAX_RAM_BYTES: u64 = 46 * GIB;
pub const GLIMMER_INT8_MIN_RAM_GB: u32 = 48;
pub const GLIMMER_INT8_MIN_RAM_BYTES: u64 = 46 * GIB;
pub const GOOD_MAX_RAM_BYTES: u64 = 62 * GIB;
pub const HIGH_RAM_BYTES: u64 = 94 * GIB;

pub const SPARK_2BIT_MIN_BYTES: u64 = 100 * GIB;
pub const SPARK_2BIT_MAX_BYTES: u64 = 232 * GIB;
pub const SPARK_2BIT_MIN_RAM_GB: u32 = 256;
pub const SPARK_2BIT_MIN_RAM_BYTES: u64 = 240 * GIB;
pub const SPARK_DEFAULT_MIN_RAM_GB: u32 = 512;
pub const SPARK_DEFAULT_MIN_RAM_BYTES: u64 = 480 * GIB;

pub const CONTEXT_PRESETS: [u32; 5] = [8_192, 16_384, 32_768, 65_536, 131_072];

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct FlintHardware {
    pub macos_arm64: bool,
    pub total_ram_bytes: u64,
    pub metal_budget_bytes: u64,
}

pub const fn default_metal_budget_bytes(total_ram_bytes: u64) -> u64 {
    total_ram_bytes.saturating_mul(9) / 10
}

impl FlintHardware {
    pub const fn new(macos_arm64: bool, total_ram_bytes: u64) -> Self {
        Self {
            macos_arm64,
            total_ram_bytes,
            metal_budget_bytes: default_metal_budget_bytes(total_ram_bytes),
        }
    }

    pub const fn with_metal_budget(
        macos_arm64: bool,
        total_ram_bytes: u64,
        metal_budget_bytes: u64,
    ) -> Self {
        let budget = if metal_budget_bytes == 0 {
            default_metal_budget_bytes(total_ram_bytes)
        } else if metal_budget_bytes > total_ram_bytes {
            total_ram_bytes
        } else {
            metal_budget_bytes
        };
        Self {
            macos_arm64,
            total_ram_bytes,
            metal_budget_bytes: budget,
        }
    }

    pub const fn effective_metal_budget_bytes(self) -> u64 {
        if self.metal_budget_bytes == 0 {
            default_metal_budget_bytes(self.total_ram_bytes)
        } else if self.metal_budget_bytes > self.total_ram_bytes {
            self.total_ram_bytes
        } else {
            self.metal_budget_bytes
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum RamTier {
    UnsupportedPlatform,
    InsufficientRam,
    Tight,
    Good,
    Optimal,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FlintRamAssessment {
    pub platform_supported: bool,
    pub ram_supported: bool,
    pub tier: RamTier,
    pub total_ram_gb: u32,
    pub metal_budget_gb: u32,
    pub min_ram_gb: u32,
    pub recommended_context: u32,
    pub max_context: u32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NativeModelKind {
    #[default]
    Flint,
    Inkling,
    Qwen4,
    Glimmer,
    GlimmerInt8,
    Spark,
}

impl NativeModelKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Flint => "flint",
            Self::Inkling => "inkling",
            Self::Qwen4 => "qwen4",
            Self::Glimmer => "glimmer",
            Self::GlimmerInt8 => "glimmer_int8",
            Self::Spark => "spark",
        }
    }

    pub const fn model_id(self) -> &'static str {
        match self {
            Self::Flint => "flint",
            Self::Inkling => "inkling-2-mini",
            Self::Qwen4 => "qwen4-35b-a3b",
            Self::Glimmer => "muse-glimmer-1.5-30b",
            Self::GlimmerInt8 => "muse-glimmer-1.5-30b-int8",
            Self::Spark => "muse-spark",
        }
    }

    /// The name Settings shows for the model.
    pub const fn label(self) -> &'static str {
        match self {
            Self::Flint => "Flint INT4",
            Self::Inkling => "Inkling 2 Mini",
            Self::Qwen4 => "Qwen4-35B-A3B",
            Self::Glimmer => "Muse-Glimmer-1.5-30B-INT4",
            Self::GlimmerInt8 => "Muse-Glimmer-1.5-30B-INT8",
            Self::Spark => "Muse-Spark-Open-816B-A42B",
        }
    }

    /// The page the model's weights come from, for a model the app doesn't
    /// download itself. Mirrors `apps/nano/src/native_flint.zig`.
    pub const fn download_page(self) -> &'static str {
        match self {
            Self::Flint => "https://codegraff.com/flint",
            Self::Inkling => "https://huggingface.co/thinkingmachines/Inkling-2-Mini",
            Self::Qwen4 => "https://codegraff.com/qwen4",
            Self::Glimmer | Self::GlimmerInt8 => "https://codegraff.com/glimmer",
            Self::Spark => "https://huggingface.co/meta-models/Muse-Spark-Open-816B-A42B",
        }
    }

    pub fn parse(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "flint" => Some(Self::Flint),
            "inkling" | "inkling-2-mini" | "inkling2_loop" => Some(Self::Inkling),
            "qwen4" | "qwen4-35b-a3b" | "qwen4_moe" | "qwen4_moe_text" => Some(Self::Qwen4),
            "glimmer"
            | "muse-glimmer"
            | "muse-glimmer-1.5-30b"
            | "muse-glimmer-1.5-30b-int4"
            | "muse_glimmer"
            | "muse_glimmer_text" => Some(Self::Glimmer),
            "glimmer_int8"
            | "glimmer-int8"
            | "muse-glimmer-1.5-30b-int8"
            | "muse-glimmer-1.5-30b-mlx-8bit" => Some(Self::GlimmerInt8),
            "spark"
            | "muse-spark"
            | "muse-spark-open"
            | "muse-spark-open-816b-a42b"
            | "muse_spark"
            | "muse_spark_text"
            | "musespark1x_omni" => Some(Self::Spark),
            _ => None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct CheckpointConfig {
    pub model_kind: NativeModelKind,
    pub vocab_size: usize,
    pub max_position_embeddings: u32,
    pub eos_token_ids: Vec<u32>,
}

/// Estimated Apple Silicon unified memory footprint (GiB) for Flint INT4
/// (~22.6 GiB resident weights + FP32 KV cache + runtime buffers),
/// Inkling 2 Mini (~19.5 GiB NVFP4/MXFP8/BF16 weights + ring/KV buffers),
/// or Qwen4-35B-A3B 4-bit (~20 GiB active/MoE residency + GDN/QSA state).
pub fn estimated_footprint_gb_for(kind: NativeModelKind, context: u32) -> u32 {
    match kind {
        NativeModelKind::Flint => {
            if context <= 8_192 {
                25
            } else if context <= 16_384 {
                27
            } else if context <= 32_768 {
                31
            } else if context <= 65_536 {
                37
            } else {
                49
            }
        }
        NativeModelKind::Inkling => {
            if context <= 8_192 {
                24
            } else if context <= 16_384 {
                25
            } else if context <= 32_768 {
                27
            } else if context <= 65_536 {
                31
            } else {
                39
            }
        }
        NativeModelKind::Qwen4 => {
            if context <= 8_192 {
                24
            } else if context <= 16_384 {
                25
            } else if context <= 32_768 {
                26
            } else if context <= 65_536 {
                28
            } else {
                32
            }
        }
        NativeModelKind::Glimmer => {
            if context <= 8_192 {
                20
            } else if context <= 16_384 {
                21
            } else if context <= 32_768 {
                23
            } else if context <= 65_536 {
                27
            } else {
                35
            }
        }
        NativeModelKind::GlimmerInt8 => {
            if context <= 8_192 {
                40
            } else if context <= 16_384 {
                41
            } else if context <= 32_768 {
                43
            } else if context <= 65_536 {
                47
            } else {
                55
            }
        }
        NativeModelKind::Spark => {
            // Default assumes oQ3e (~346 GiB) + sliding/runtime headroom + full-attn KV cache.
            if context <= 8_192 {
                368
            } else if context <= 16_384 {
                372
            } else if context <= 32_768 {
                380
            } else if context <= 65_536 {
                400
            } else {
                440
            }
        }
    }
}

fn spark_is_2bit_checkpoint(checkpoint_bytes: Option<u64>) -> bool {
    matches!(checkpoint_bytes, Some(bytes) if (SPARK_2BIT_MIN_BYTES..=SPARK_2BIT_MAX_BYTES).contains(&bytes))
}

/// Full-attention KV cache overhead for Muse-Spark-Open-816B-A42B:
/// 16 full-attention layers * 16 KV heads * 64 head_dim * 2 (K+V) * 2 B (BF16) = 64 KiB/tok.
fn spark_kv_overhead_gb(context: u32) -> u32 {
    if context <= 8_192 {
        1
    } else if context <= 16_384 {
        2
    } else if context <= 32_768 {
        3
    } else if context <= 65_536 {
        5
    } else {
        9
    }
}

pub fn estimated_footprint_gb(context: u32) -> u32 {
    estimated_footprint_gb_for(NativeModelKind::Flint, context)
}

pub fn estimated_footprint_gb_for_checkpoint(
    kind: NativeModelKind,
    context: u32,
    checkpoint_bytes: Option<u64>,
) -> u32 {
    if kind == NativeModelKind::Spark
        && let Some(bytes) = checkpoint_bytes.filter(|&b| b > 0)
    {
        let shard_gib = bytes.div_ceil(GIB) as u32;
        let runtime_overhead_gb = if bytes <= SPARK_2BIT_MAX_BYTES { 7 } else { 14 };
        return shard_gib
            .saturating_add(runtime_overhead_gb)
            .saturating_add(spark_kv_overhead_gb(context));
    }
    estimated_footprint_gb_for(kind, context)
}

pub fn min_ram_gb_for(kind: NativeModelKind, checkpoint_bytes: Option<u64>) -> u32 {
    match kind {
        NativeModelKind::Spark => {
            if spark_is_2bit_checkpoint(checkpoint_bytes) {
                SPARK_2BIT_MIN_RAM_GB
            } else {
                SPARK_DEFAULT_MIN_RAM_GB
            }
        }
        NativeModelKind::GlimmerInt8 => GLIMMER_INT8_MIN_RAM_GB,
        NativeModelKind::Flint
        | NativeModelKind::Inkling
        | NativeModelKind::Qwen4
        | NativeModelKind::Glimmer => MIN_RAM_GB,
    }
}

pub fn round_ram_gb(bytes: u64) -> u32 {
    ((bytes.saturating_add(GIB / 2)) / GIB) as u32
}

/// Sums regular `.safetensors` file sizes in `dir`.
///
/// When `model.safetensors.index.json` is present, every shard referenced in
/// `weight_map` must exist as a non-empty regular file so partially downloaded
/// checkpoints cannot masquerade as smaller quantizations. Returns `None` if
/// `dir` is missing, unreadable, incomplete, or contains no non-empty shards.
pub fn checkpoint_safetensors_bytes(dir: &Path) -> Option<u64> {
    let index_path = dir.join("model.safetensors.index.json");
    if index_path.is_file() {
        let raw = std::fs::read_to_string(&index_path).ok()?;
        let parsed: serde_json::Value = serde_json::from_str(&raw).ok()?;
        let weight_map = parsed.get("weight_map")?.as_object()?;
        let mut shards = std::collections::BTreeSet::new();
        for val in weight_map.values() {
            let name = val.as_str()?;
            if name.is_empty() || name.contains("..") {
                return None;
            }
            shards.insert(name);
        }
        if shards.is_empty() {
            return None;
        }
        let mut total: u64 = 0;
        for shard in shards {
            let meta = std::fs::metadata(dir.join(shard)).ok()?;
            if !meta.is_file() || meta.len() == 0 {
                return None;
            }
            total = total.saturating_add(meta.len());
        }
        return (total > 0).then_some(total);
    }

    let entries = std::fs::read_dir(dir).ok()?;
    let mut total: u64 = 0;
    let mut found = false;
    for entry in entries {
        let Ok(entry) = entry else {
            return None;
        };
        let path = entry.path();
        if !path
            .extension()
            .and_then(|ext| ext.to_str())
            .is_some_and(|ext| ext.eq_ignore_ascii_case("safetensors"))
        {
            continue;
        }
        let Ok(meta) = std::fs::metadata(&path) else {
            return None;
        };
        if meta.is_file() {
            if meta.len() == 0 {
                return None;
            }
            found = true;
            total = total.saturating_add(meta.len());
        }
    }
    (found && total > 0).then_some(total)
}

pub fn assess_hardware_for_model(
    hw: FlintHardware,
    kind: NativeModelKind,
    checkpoint_bytes: Option<u64>,
) -> FlintRamAssessment {
    let total_ram_gb = round_ram_gb(hw.total_ram_bytes);
    let metal_budget_gb = round_ram_gb(hw.effective_metal_budget_bytes());
    let min_ram_gb = min_ram_gb_for(kind, checkpoint_bytes);
    if !hw.macos_arm64 {
        return FlintRamAssessment {
            platform_supported: false,
            ram_supported: false,
            tier: RamTier::UnsupportedPlatform,
            total_ram_gb,
            metal_budget_gb,
            min_ram_gb,
            recommended_context: 0,
            max_context: 0,
        };
    }
    if kind == NativeModelKind::Spark {
        let is_2bit = spark_is_2bit_checkpoint(checkpoint_bytes);
        let min_ram_bytes = if is_2bit {
            SPARK_2BIT_MIN_RAM_BYTES
        } else {
            SPARK_DEFAULT_MIN_RAM_BYTES
        };
        let metal_budget = hw.effective_metal_budget_bytes();
        let min_footprint_bytes =
            (estimated_footprint_gb_for_checkpoint(kind, 8_192, checkpoint_bytes) as u64)
                .saturating_mul(GIB);
        if hw.total_ram_bytes < min_ram_bytes || metal_budget < min_footprint_bytes {
            return FlintRamAssessment {
                platform_supported: true,
                ram_supported: false,
                tier: RamTier::InsufficientRam,
                total_ram_gb,
                metal_budget_gb,
                min_ram_gb,
                recommended_context: 0,
                max_context: 0,
            };
        }
        if hw.total_ram_bytes < SPARK_DEFAULT_MIN_RAM_BYTES {
            let max_context =
                if (estimated_footprint_gb_for_checkpoint(kind, 16_384, checkpoint_bytes) as u64)
                    .saturating_mul(GIB)
                    <= metal_budget
                {
                    16_384
                } else {
                    8_192
                };
            return FlintRamAssessment {
                platform_supported: true,
                ram_supported: true,
                tier: RamTier::Tight,
                total_ram_gb,
                metal_budget_gb,
                min_ram_gb,
                recommended_context: 8_192,
                max_context,
            };
        }
        let mut max_context = 8_192;
        for preset in CONTEXT_PRESETS {
            let need = (estimated_footprint_gb_for_checkpoint(kind, preset, checkpoint_bytes)
                as u64)
                .saturating_mul(GIB);
            if need <= metal_budget {
                max_context = preset;
            }
        }
        let recommended_context = if max_context >= 65_536 {
            65_536
        } else if max_context >= 32_768 {
            32_768
        } else {
            8_192
        };
        let tier = if max_context >= 131_072 {
            RamTier::Optimal
        } else if max_context >= 65_536 {
            RamTier::Good
        } else {
            RamTier::Tight
        };
        return FlintRamAssessment {
            platform_supported: true,
            ram_supported: true,
            tier,
            total_ram_gb,
            metal_budget_gb,
            min_ram_gb,
            recommended_context,
            max_context,
        };
    }
    let min_ram_bytes = if kind == NativeModelKind::GlimmerInt8 {
        GLIMMER_INT8_MIN_RAM_BYTES
    } else {
        MIN_RAM_BYTES
    };
    let (tier_cap_max, tier_rec, base_tier) = if hw.total_ram_bytes < min_ram_bytes {
        return FlintRamAssessment {
            platform_supported: true,
            ram_supported: false,
            tier: RamTier::InsufficientRam,
            total_ram_gb,
            metal_budget_gb,
            min_ram_gb,
            recommended_context: 0,
            max_context: 0,
        };
    } else if hw.total_ram_bytes < TIGHT_MAX_RAM_BYTES {
        (16_384, 8_192, RamTier::Tight)
    } else if hw.total_ram_bytes < GOOD_MAX_RAM_BYTES {
        (65_536, 32_768, RamTier::Good)
    } else {
        let rec = if hw.total_ram_bytes >= HIGH_RAM_BYTES {
            65_536
        } else {
            32_768
        };
        (131_072, rec, RamTier::Optimal)
    };

    // Enforce the effective Metal wired-memory budget for every model, keeping
    // the physical-RAM tier cap as an upper bound.
    let metal_budget = hw.effective_metal_budget_bytes();
    let mut max_context = 0;
    for preset in CONTEXT_PRESETS {
        if preset > tier_cap_max {
            break;
        }
        let need = (estimated_footprint_gb_for_checkpoint(kind, preset, checkpoint_bytes) as u64)
            .saturating_mul(GIB);
        if need <= metal_budget {
            max_context = preset;
        }
    }
    if max_context == 0 {
        return FlintRamAssessment {
            platform_supported: true,
            ram_supported: false,
            tier: RamTier::InsufficientRam,
            total_ram_gb,
            metal_budget_gb,
            min_ram_gb,
            recommended_context: 0,
            max_context: 0,
        };
    }
    let recommended_context = tier_rec.min(max_context);
    let tier = if max_context < tier_cap_max {
        if max_context <= 16_384 {
            RamTier::Tight
        } else if max_context <= 65_536 {
            RamTier::Good
        } else {
            base_tier
        }
    } else {
        base_tier
    };
    FlintRamAssessment {
        platform_supported: true,
        ram_supported: true,
        tier,
        total_ram_gb,
        metal_budget_gb,
        min_ram_gb,
        recommended_context,
        max_context,
    }
}

pub fn assess_hardware(hw: FlintHardware) -> FlintRamAssessment {
    assess_hardware_for_model(hw, NativeModelKind::Flint, None)
}

pub fn validate_context_for_model_assessment(
    assessment: &FlintRamAssessment,
    kind: NativeModelKind,
    context: u32,
    checkpoint_bytes: Option<u64>,
) -> Result<u32, String> {
    if !assessment.platform_supported {
        return Err(format!(
            "Native {} currently requires macOS on Apple Silicon (arm64).",
            kind.label()
        ));
    }
    if !assessment.ram_supported {
        if assessment.total_ram_gb >= assessment.min_ram_gb {
            return Err(format!(
                "Native {} needs ~{} GB at 8K context, which exceeds this Mac's {} GB Metal memory budget ({} GB unified memory).",
                kind.label(),
                estimated_footprint_gb_for_checkpoint(kind, 8_192, checkpoint_bytes),
                assessment.metal_budget_gb,
                assessment.total_ram_gb
            ));
        }
        return Err(format!(
            "Native {} requires at least {} GB of unified memory (this Mac has {} GB).",
            kind.label(),
            assessment.min_ram_gb,
            assessment.total_ram_gb
        ));
    }
    if !CONTEXT_PRESETS.contains(&context) {
        return Err(format!(
            "Unsupported Native {} context {context}; choose one of 8192, 16384, 32768, 65536, or 131072.",
            kind.label()
        ));
    }
    if context > assessment.max_context {
        return Err(format!(
            "{}K context (~{} GB) for {} exceeds the safe limit ({}K) for this {} GB Mac.",
            context / 1024,
            estimated_footprint_gb_for_checkpoint(kind, context, checkpoint_bytes),
            kind.label(),
            assessment.max_context / 1024,
            assessment.total_ram_gb
        ));
    }
    Ok(context)
}

pub fn validate_context_for_assessment(
    assessment: &FlintRamAssessment,
    context: u32,
) -> Result<u32, String> {
    validate_context_for_model_assessment(assessment, NativeModelKind::Flint, context, None)
}

pub fn clamp_context_for_assessment(
    assessment: &FlintRamAssessment,
    preferred: Option<u32>,
) -> u32 {
    if !assessment.platform_supported || !assessment.ram_supported {
        return 0;
    }
    match preferred {
        Some(ctx) if CONTEXT_PRESETS.contains(&ctx) && ctx <= assessment.max_context => ctx,
        _ => assessment.recommended_context,
    }
}

pub fn probe_host_hardware() -> FlintHardware {
    #[cfg(target_os = "macos")]
    {
        let total_ram_bytes = macos_memsize_bytes().unwrap_or(0);
        let metal_budget_bytes = match macos_iogpu_wired_limit_bytes() {
            Some(limit) if limit > 0 => limit.min(total_ram_bytes),
            _ => default_metal_budget_bytes(total_ram_bytes),
        };
        FlintHardware {
            macos_arm64: cfg!(target_arch = "aarch64"),
            total_ram_bytes,
            metal_budget_bytes,
        }
    }
    #[cfg(not(target_os = "macos"))]
    {
        FlintHardware {
            macos_arm64: false,
            total_ram_bytes: 0,
            metal_budget_bytes: 0,
        }
    }
}

#[cfg(target_os = "macos")]
fn macos_sysctl_u64(name: &[u8]) -> Option<u64> {
    let mut buf = [0u8; 8];
    let mut len = buf.len();
    // SAFETY: sysctlbyname writes into our 8-byte buffer up to `len` bytes.
    let rc = unsafe {
        libc::sysctlbyname(
            name.as_ptr().cast(),
            buf.as_mut_ptr().cast(),
            &mut len,
            std::ptr::null_mut(),
            0,
        )
    };
    if rc != 0 {
        return None;
    }
    match len {
        8 => Some(u64::from_ne_bytes(buf)),
        4 => Some(u32::from_ne_bytes([buf[0], buf[1], buf[2], buf[3]]) as u64),
        _ => None,
    }
}

#[cfg(target_os = "macos")]
fn macos_memsize_bytes() -> Option<u64> {
    macos_sysctl_u64(b"hw.memsize\0").filter(|&v| v > 0)
}

#[cfg(target_os = "macos")]
fn macos_iogpu_wired_limit_bytes() -> Option<u64> {
    macos_sysctl_u64(b"iogpu.wired_limit_mb\0")
        .filter(|&mb| mb > 0)
        .map(|mb| mb.saturating_mul(1024 * 1024))
}

pub fn expand_tilde(raw: &str) -> PathBuf {
    let trimmed = raw.trim();
    if let Some(rest) = trimmed.strip_prefix("~/")
        && let Some(home) = std::env::var_os("HOME")
    {
        return PathBuf::from(home).join(rest);
    }
    if trimmed == "~"
        && let Some(home) = std::env::var_os("HOME")
    {
        return PathBuf::from(home);
    }
    PathBuf::from(trimmed)
}

fn parse_eos_token_ids(config: &serde_json::Value) -> Result<Vec<u32>, String> {
    match config.get("eos_token_id") {
        Some(serde_json::Value::Number(n)) => {
            let id = n
                .as_u64()
                .and_then(|v| u32::try_from(v).ok())
                .ok_or_else(|| "config.json has an invalid eos_token_id".to_string())?;
            Ok(vec![id])
        }
        Some(serde_json::Value::Array(arr)) => {
            let mut ids = Vec::with_capacity(arr.len());
            for item in arr {
                let id = item
                    .as_u64()
                    .and_then(|v| u32::try_from(v).ok())
                    .ok_or_else(|| "config.json has an invalid eos_token_id entry".to_string())?;
                ids.push(id);
            }
            if ids.is_empty() {
                return Err("config.json has an empty eos_token_id list".into());
            }
            Ok(ids)
        }
        _ => Err("config.json is missing eos_token_id".into()),
    }
}

pub fn validate_checkpoint_dir(dir: &Path) -> Result<CheckpointConfig, String> {
    if !dir.is_dir() {
        return Err(format!("Checkpoint folder not found: {}", dir.display()));
    }
    let config_path = dir.join("config.json");
    let config_raw = std::fs::read_to_string(&config_path)
        .map_err(|_| format!("Missing config.json in {}", dir.display()))?;
    let config: serde_json::Value = serde_json::from_str(&config_raw)
        .map_err(|e| format!("Invalid config.json in {}: {e}", dir.display()))?;
    let top_model_type = config.get("model_type").and_then(serde_json::Value::as_str);
    let text_model_type = config
        .get("text_config")
        .and_then(|t| t.get("model_type"))
        .and_then(serde_json::Value::as_str);
    let is_inkling = top_model_type == Some("inkling2_loop");
    let is_qwen4 = matches!(top_model_type, Some("qwen4_moe" | "qwen4_moe_text"))
        || matches!(text_model_type, Some("qwen4_moe" | "qwen4_moe_text"));
    let is_glimmer = matches!(top_model_type, Some("muse_glimmer" | "muse_glimmer_text"))
        || matches!(text_model_type, Some("muse_glimmer" | "muse_glimmer_text"));
    let is_spark = matches!(
        top_model_type,
        Some("muse_spark" | "muse_spark_text" | "musespark1x_omni")
    ) || matches!(
        text_model_type,
        Some("muse_spark" | "muse_spark_text" | "musespark1x_omni")
    );
    let (model_kind, vocab_size, max_position_embeddings) = if is_inkling {
        let text = config
            .get("text_config")
            .and_then(serde_json::Value::as_object)
            .ok_or_else(|| "Inkling config.json is missing text_config".to_string())?;
        let vocab_size = text
            .get("unpadded_vocab_size")
            .or_else(|| text.get("vocab_size"))
            .and_then(|v| v.as_u64())
            .and_then(|v| usize::try_from(v).ok())
            .filter(|&v| v > 0)
            .ok_or_else(|| "Inkling text_config is missing a positive vocab_size".to_string())?;
        let max_position_embeddings = text
            .get("model_max_length")
            .or_else(|| text.get("max_position_embeddings"))
            .and_then(|v| v.as_u64())
            .and_then(|v| u32::try_from(v).ok())
            .filter(|&v| v > 0)
            .ok_or_else(|| {
                "Inkling text_config is missing a positive model_max_length".to_string()
            })?;
        (
            NativeModelKind::Inkling,
            vocab_size,
            max_position_embeddings,
        )
    } else if is_qwen4 || is_glimmer || is_spark {
        let kind = if is_spark {
            NativeModelKind::Spark
        } else if is_glimmer {
            if glimmer_config_is_int8(&config) {
                NativeModelKind::GlimmerInt8
            } else {
                NativeModelKind::Glimmer
            }
        } else {
            NativeModelKind::Qwen4
        };
        let name = kind.label();
        let text = config
            .get("text_config")
            .and_then(serde_json::Value::as_object);
        let top = config.as_object();
        let vocab_size = text
            .and_then(|t| t.get("vocab_size"))
            .or_else(|| top.and_then(|m| m.get("vocab_size")))
            .and_then(|v| v.as_u64())
            .and_then(|v| usize::try_from(v).ok())
            .filter(|&v| v > 0)
            .ok_or_else(|| format!("{name} config.json is missing a positive vocab_size"))?;
        let max_position_embeddings = text
            .and_then(|t| {
                t.get("max_position_embeddings")
                    .or_else(|| t.get("model_max_length"))
            })
            .or_else(|| {
                top.and_then(|m| {
                    m.get("max_position_embeddings")
                        .or_else(|| m.get("model_max_length"))
                })
            })
            .and_then(|v| v.as_u64())
            .and_then(|v| u32::try_from(v).ok())
            .filter(|&v| v > 0)
            .ok_or_else(|| {
                format!("{name} config.json is missing a positive max_position_embeddings")
            })?;
        (kind, vocab_size, max_position_embeddings)
    } else {
        let vocab_size = config
            .get("vocab_size")
            .and_then(|v| v.as_u64())
            .and_then(|v| usize::try_from(v).ok())
            .filter(|&v| v > 0)
            .ok_or_else(|| "config.json is missing a positive vocab_size".to_string())?;
        let max_position_embeddings = config
            .get("max_position_embeddings")
            .and_then(|v| v.as_u64())
            .and_then(|v| u32::try_from(v).ok())
            .filter(|&v| v > 0)
            .ok_or_else(|| {
                "config.json is missing a positive max_position_embeddings".to_string()
            })?;
        (NativeModelKind::Flint, vocab_size, max_position_embeddings)
    };
    let mut eos_token_ids = parse_eos_token_ids(&config).or_else(|top_err| {
        config
            .get("text_config")
            .ok_or(top_err)
            .and_then(parse_eos_token_ids)
    })?;
    if matches!(
        model_kind,
        NativeModelKind::Glimmer | NativeModelKind::GlimmerInt8 | NativeModelKind::Spark
    ) {
        // Muse-Glimmer and Muse-Spark checkpoints list <|end_of_text|> (200001)
        // in config.json and [200001, 200008] (<|eot|>) in generation_config.json.
        if let Ok(gen_raw) = std::fs::read_to_string(dir.join("generation_config.json"))
            && let Ok(gen_cfg) = serde_json::from_str::<serde_json::Value>(&gen_raw)
            && let Ok(gen_eos) = parse_eos_token_ids(&gen_cfg)
        {
            for id in gen_eos {
                if !eos_token_ids.contains(&id) {
                    eos_token_ids.push(id);
                }
            }
        }
        if eos_token_ids.contains(&200_001) && !eos_token_ids.contains(&200_008) {
            eos_token_ids.push(200_008);
        }
    }
    if !dir.join("tokenizer.json").is_file() {
        return Err(format!("Missing tokenizer.json in {}", dir.display()));
    }
    let has_safetensors = dir_has_safetensors(dir)?;
    if !has_safetensors {
        return Err(format!(
            "No .safetensors weight shards found in {}",
            dir.display()
        ));
    }
    Ok(CheckpointConfig {
        model_kind,
        vocab_size,
        max_position_embeddings,
        eos_token_ids,
    })
}

fn dir_has_safetensors(dir: &Path) -> Result<bool, String> {
    Ok(std::fs::read_dir(dir)
        .map_err(|e| format!("Could not read {}: {e}", dir.display()))?
        .filter_map(Result::ok)
        .any(|entry| {
            entry
                .path()
                .extension()
                .and_then(|ext| ext.to_str())
                .is_some_and(|ext| ext.eq_ignore_ascii_case("safetensors"))
        }))
}

fn is_valid_dflash_draft_dir(cand: &Path) -> bool {
    if !cand.is_dir() {
        return false;
    }
    let Ok(raw) = std::fs::read_to_string(cand.join("config.json")) else {
        return false;
    };
    let Ok(cfg) = serde_json::from_str::<serde_json::Value>(&raw) else {
        return false;
    };
    let has_target_layers = cfg.get("target_layer_ids").is_some()
        || cfg
            .get("dflash_config")
            .and_then(|d| d.get("target_layer_ids"))
            .is_some();
    let model_type_dflash = cfg
        .get("model_type")
        .and_then(serde_json::Value::as_str)
        .is_some_and(|s| s.to_ascii_lowercase().contains("dflash"));
    let arch_dflash = cfg
        .get("architectures")
        .and_then(serde_json::Value::as_array)
        .is_some_and(|arr| {
            arr.iter()
                .filter_map(serde_json::Value::as_str)
                .any(|s| s.to_ascii_lowercase().contains("dflash"))
        });
    (has_target_layers || model_type_dflash || arch_dflash)
        && dir_has_safetensors(cand).unwrap_or(false)
}

/// Auto-detect an adjacent or nested DFlash2 speculative draft directory for Qwen4-35B-A3B.
pub fn detect_qwen4_draft_dir(checkpoint_dir: &Path) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(parent) = checkpoint_dir.parent() {
        candidates.push(parent.join("qwen4-35b-a3b-dflash2"));
    }
    candidates.push(checkpoint_dir.join("dflash2"));

    candidates
        .into_iter()
        .find(|c| is_valid_dflash_draft_dir(c))
}

/// Auto-detect an adjacent or nested DFlash2 INT4 or BF16-gs64 draft directory
/// for Muse-Glimmer-1.5-30B-INT4 (or an explicit `NANO_GLIMMER_DRAFT` override).
pub fn detect_glimmer_draft_dir(checkpoint_dir: &Path) -> Option<PathBuf> {
    if let Some(explicit) = std::env::var_os("NANO_GLIMMER_DRAFT") {
        let p = PathBuf::from(explicit);
        if is_valid_dflash_draft_dir(&p) {
            return Some(p);
        }
    }
    detect_glimmer_draft_dir_in(checkpoint_dir)
}

fn glimmer_config_is_int8(config: &serde_json::Value) -> bool {
    let quant = config
        .get("quantization")
        .or_else(|| config.get("quantization_config"))
        .or_else(|| {
            config.get("text_config").and_then(|t| {
                t.get("quantization")
                    .or_else(|| t.get("quantization_config"))
            })
        });
    quant
        .and_then(|q| q.get("bits"))
        .and_then(serde_json::Value::as_u64)
        == Some(8)
}

fn checkpoint_is_glimmer_int8(checkpoint_dir: &Path) -> bool {
    if let Some(name) = checkpoint_dir.file_name().and_then(|n| n.to_str()) {
        let lower = name.to_ascii_lowercase();
        if lower.contains("mlx-8bit") || lower.contains("int8") {
            return true;
        }
    }
    std::fs::read_to_string(checkpoint_dir.join("config.json"))
        .ok()
        .and_then(|raw| serde_json::from_str::<serde_json::Value>(&raw).ok())
        .is_some_and(|cfg| glimmer_config_is_int8(&cfg))
}

fn detect_glimmer_draft_dir_in(checkpoint_dir: &Path) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(parent) = checkpoint_dir.parent() {
        if let Some(name) = checkpoint_dir.file_name().and_then(|n| n.to_str()) {
            candidates.push(parent.join(format!("{name}-assistant")));
            candidates.push(parent.join(format!("{name}-dflash2")));
        }
        if checkpoint_is_glimmer_int8(checkpoint_dir) {
            candidates.push(parent.join("muse-glimmer-1.5-30b-assistant"));
            candidates.push(parent.join("muse-glimmer-1.5-30b-bf16-gs64-assistant"));
            candidates.push(parent.join("muse-glimmer-1.5-30b-int4-assistant"));
            candidates.push(parent.join("muse-glimmer-1.5-30b-dflash2"));
        } else {
            candidates.push(parent.join("muse-glimmer-1.5-30b-int4-assistant"));
            candidates.push(parent.join("muse-glimmer-1.5-30b-assistant"));
            candidates.push(parent.join("muse-glimmer-1.5-30b-bf16-gs64-assistant"));
            candidates.push(parent.join("muse-glimmer-1.5-30b-dflash2"));
        }
    }
    candidates.push(checkpoint_dir.join("assistant"));
    candidates.push(checkpoint_dir.join("dflash2"));

    candidates
        .into_iter()
        .find(|c| is_valid_dflash_draft_dir(c))
}

/// Auto-detect an adjacent or nested DFlash2 speculative draft directory for
/// Muse-Spark-Open-816B-A42B (or an explicit `NANO_SPARK_DRAFT` override).
pub fn detect_spark_draft_dir(checkpoint_dir: &Path) -> Option<PathBuf> {
    if let Some(explicit) = std::env::var_os("NANO_SPARK_DRAFT") {
        let p = PathBuf::from(explicit);
        if is_valid_dflash_draft_dir(&p) {
            return Some(p);
        }
    }
    detect_spark_draft_dir_in(checkpoint_dir)
}

fn detect_spark_draft_dir_in(checkpoint_dir: &Path) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(parent) = checkpoint_dir.parent() {
        if let Some(name) = checkpoint_dir.file_name().and_then(|n| n.to_str()) {
            candidates.push(parent.join(format!("{name}-assistant")));
            candidates.push(parent.join(format!("{name}-dflash2")));
        }
        candidates.push(parent.join("muse-spark-open-dflash2"));
        candidates.push(parent.join("muse-spark-open-816b-a42b-assistant"));
        candidates.push(parent.join("muse-spark-open-816b-a42b-dflash2"));
    }
    candidates.push(checkpoint_dir.join("assistant"));
    candidates.push(checkpoint_dir.join("dflash2"));

    candidates
        .into_iter()
        .find(|c| is_valid_dflash_draft_dir(c))
}

fn first_valid_candidate(
    kind: NativeModelKind,
    candidates: Vec<PathBuf>,
    fallback: PathBuf,
) -> PathBuf {
    for candidate in candidates {
        if validate_checkpoint_dir(&candidate).is_ok_and(|cfg| cfg.model_kind == kind) {
            return candidate;
        }
    }
    fallback
}

pub fn discover_default_checkpoint_for(
    kind: NativeModelKind,
    saved: Option<&str>,
    data_dir: &Path,
) -> PathBuf {
    if let Some(saved) = saved.map(str::trim).filter(|s| !s.is_empty()) {
        return expand_tilde(saved);
    }
    let mut candidates = Vec::new();
    match kind {
        NativeModelKind::Flint => {
            if let Some(home) = std::env::var_os("HOME") {
                let home = PathBuf::from(home);
                candidates.push(home.join("newflint").join("models").join("flint-int4"));
                candidates.push(home.join(".harness").join("models").join("flint-int4"));
            }
            let fallback = data_dir.join("models").join("flint-int4");
            candidates.push(fallback.clone());
            first_valid_candidate(kind, candidates, fallback)
        }
        NativeModelKind::Inkling => {
            if let Some(home) = std::env::var_os("HOME") {
                let home = PathBuf::from(home);
                candidates.push(home.join(".harness").join("models").join("inkling-2-mini"));
                candidates.push(
                    home.join(".harness")
                        .join("models")
                        .join("thinkingmachines--Inkling-2-Mini"),
                );
                candidates.push(home.join("models").join("inkling-2-mini"));
                candidates.push(home.join("models").join("thinkingmachines--Inkling-2-Mini"));
            }
            let fallback = data_dir.join("models").join("inkling-2-mini");
            candidates.push(fallback.clone());
            first_valid_candidate(kind, candidates, fallback)
        }
        NativeModelKind::Qwen4 => {
            if let Some(home) = std::env::var_os("HOME") {
                let home = PathBuf::from(home);
                candidates.push(
                    home.join("newflint")
                        .join("models")
                        .join("qwen4-35b-a3b-mlx-4bit"),
                );
                candidates.push(
                    home.join(".harness")
                        .join("models")
                        .join("qwen4-35b-a3b-mlx-4bit"),
                );
                candidates.push(home.join(".harness").join("models").join("qwen4-35b-a3b"));
                candidates.push(home.join("models").join("qwen4-35b-a3b-mlx-4bit"));
                candidates.push(home.join("models").join("qwen4-35b-a3b"));
            }
            let fallback = data_dir.join("models").join("qwen4-35b-a3b-mlx-4bit");
            candidates.push(fallback.clone());
            first_valid_candidate(kind, candidates, fallback)
        }
        NativeModelKind::Glimmer => {
            if let Some(home) = std::env::var_os("HOME") {
                let home = PathBuf::from(home);
                candidates.push(
                    home.join(".harness")
                        .join("models")
                        .join("muse-glimmer-1.5-30b-int4"),
                );
                candidates.push(home.join(".cache").join("muse-glimmer-1.5-30b-int4"));
                candidates.push(home.join("models").join("muse-glimmer-1.5-30b-int4"));
            }
            let fallback = data_dir.join("models").join("muse-glimmer-1.5-30b-int4");
            candidates.push(fallback.clone());
            first_valid_candidate(kind, candidates, fallback)
        }
        NativeModelKind::GlimmerInt8 => {
            if let Some(home) = std::env::var_os("HOME") {
                let home = PathBuf::from(home);
                candidates.push(
                    home.join(".harness")
                        .join("models")
                        .join("muse-glimmer-1.5-30b-mlx-8bit"),
                );
                candidates.push(home.join(".cache").join("muse-glimmer-1.5-30b-mlx-8bit"));
                candidates.push(home.join("models").join("muse-glimmer-1.5-30b-mlx-8bit"));
            }
            let fallback = data_dir
                .join("models")
                .join("muse-glimmer-1.5-30b-mlx-8bit");
            candidates.push(fallback.clone());
            first_valid_candidate(kind, candidates, fallback)
        }
        NativeModelKind::Spark => {
            if let Some(home) = std::env::var_os("HOME") {
                let home = PathBuf::from(home);
                candidates.push(home.join(".cache").join("muse-spark-open-816b-a42b"));
                candidates.push(
                    home.join(".harness")
                        .join("models")
                        .join("muse-spark-open-816b-a42b"),
                );
                candidates.push(home.join("models").join("muse-spark-open-816b-a42b"));
            }
            let fallback = data_dir.join("models").join("muse-spark-open-816b-a42b");
            candidates.push(fallback.clone());
            first_valid_candidate(kind, candidates, fallback)
        }
    }
}

pub fn discover_default_checkpoint(saved: Option<&str>, data_dir: &Path) -> PathBuf {
    discover_default_checkpoint_for(NativeModelKind::Flint, saved, data_dir)
}

fn is_executable(path: &Path) -> bool {
    if !path.is_file() {
        return false;
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::metadata(path)
            .map(|m| m.permissions().mode() & 0o111 != 0)
            .unwrap_or(false)
    }
    #[cfg(not(unix))]
    {
        true
    }
}

fn probe_bundled_or_managed_binary(bin_name: &str, data_dir: &Path) -> Option<PathBuf> {
    if let Ok(exe) = std::env::current_exe()
        && let Some(macos_dir) = exe.parent()
    {
        let bundled = macos_dir
            .parent()
            .map(|contents| contents.join("Resources").join("bin").join(bin_name));
        if let Some(path) = bundled
            && is_executable(&path)
        {
            return Some(path);
        }
        let sibling = macos_dir.join(bin_name);
        if is_executable(&sibling) {
            return Some(sibling);
        }
    }
    let managed = data_dir.join("bin").join(bin_name);
    if is_executable(&managed) {
        return Some(managed);
    }
    None
}

pub fn resolve_flint_binary(data_dir: &Path) -> Option<PathBuf> {
    if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        return None;
    }
    if let Some(explicit) = std::env::var_os("FLINT_BINARY") {
        let p = PathBuf::from(explicit);
        if is_executable(&p) {
            return Some(p);
        }
    }
    if let Some(found) = probe_bundled_or_managed_binary("flint", data_dir) {
        return Some(found);
    }
    if let Some(paths) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&paths) {
            let candidate = dir.join("flint");
            if is_executable(&candidate) {
                return Some(candidate);
            }
        }
    }
    None
}

/// Pure resolver for `nano` (excluding `PATH` lookup so `/usr/bin/nano`, the
/// macOS text editor, is never picked). Checks explicit override, app bundle/managed
/// bin dirs, and sibling of a resolved `flint` binary.
fn resolve_nano_in(
    explicit: Option<&Path>,
    exe_dir: Option<&Path>,
    data_dir: &Path,
    flint_binary: Option<&Path>,
) -> Option<PathBuf> {
    if let Some(p) = explicit
        && is_executable(p)
    {
        return Some(p.to_path_buf());
    }
    if let Some(macos_dir) = exe_dir {
        let bundled = macos_dir
            .parent()
            .map(|contents| contents.join("Resources").join("bin").join("nano"));
        if let Some(path) = bundled
            && is_executable(&path)
        {
            return Some(path);
        }
        let sibling = macos_dir.join("nano");
        if is_executable(&sibling) {
            return Some(sibling);
        }
    }
    let managed = data_dir.join("bin").join("nano");
    if is_executable(&managed) {
        return Some(managed);
    }
    if let Some(flint_dir) = flint_binary.and_then(Path::parent) {
        let sibling = flint_dir.join("nano");
        if is_executable(&sibling) {
            return Some(sibling);
        }
    }
    None
}

pub fn resolve_nano_binary(data_dir: &Path) -> Option<PathBuf> {
    if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        return None;
    }
    let explicit = std::env::var_os("NANO_BINARY").map(PathBuf::from);
    let exe = std::env::current_exe().ok();
    let exe_dir = exe.as_deref().and_then(Path::parent);
    let flint_bin = resolve_flint_binary(data_dir);
    resolve_nano_in(explicit.as_deref(), exe_dir, data_dir, flint_bin.as_deref())
}

fn resolve_glimmer_in(
    explicit: Option<&Path>,
    exe_dir: Option<&Path>,
    data_dir: &Path,
    flint_binary: Option<&Path>,
    nano_binary: Option<&Path>,
) -> Option<PathBuf> {
    if let Some(p) = explicit
        && is_executable(p)
    {
        return Some(p.to_path_buf());
    }
    if let Some(macos_dir) = exe_dir {
        let bundled = macos_dir
            .parent()
            .map(|contents| contents.join("Resources").join("bin").join("nano-glimmer"));
        if let Some(path) = bundled
            && is_executable(&path)
        {
            return Some(path);
        }
        let sibling = macos_dir.join("nano-glimmer");
        if is_executable(&sibling) {
            return Some(sibling);
        }
    }
    let managed = data_dir.join("bin").join("nano-glimmer");
    if is_executable(&managed) {
        return Some(managed);
    }
    for peer in [flint_binary, nano_binary].into_iter().flatten() {
        if let Some(peer_dir) = peer.parent() {
            let sibling = peer_dir.join("nano-glimmer");
            if is_executable(&sibling) {
                return Some(sibling);
            }
        }
    }
    None
}

pub fn resolve_glimmer_binary(data_dir: &Path) -> Option<PathBuf> {
    if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        return None;
    }
    let explicit = std::env::var_os("NANO_GLIMMER_BIN").map(PathBuf::from);
    let exe = std::env::current_exe().ok();
    let exe_dir = exe.as_deref().and_then(Path::parent);
    let flint_bin = resolve_flint_binary(data_dir);
    let nano_bin = resolve_nano_binary(data_dir);
    if let Some(found) = resolve_glimmer_in(
        explicit.as_deref(),
        exe_dir,
        data_dir,
        flint_bin.as_deref(),
        nano_bin.as_deref(),
    ) {
        return Some(found);
    }
    if let Some(paths) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&paths) {
            let candidate = dir.join("nano-glimmer");
            if is_executable(&candidate) {
                return Some(candidate);
            }
        }
    }
    None
}

fn dir_has_glimmer_shaders(dir: &Path) -> bool {
    dir.join("mg_kernels_m4.metallib").is_file() || dir.join("mg_kernels_m3.metallib").is_file()
}

fn resolve_glimmer_shaders_in(
    explicit: Option<&Path>,
    binary: &Path,
    data_dir: &Path,
) -> Option<PathBuf> {
    if let Some(p) = explicit
        && dir_has_glimmer_shaders(p)
    {
        return Some(p.to_path_buf());
    }
    if let Some(bin_dir) = binary.parent() {
        for cand in [
            bin_dir.to_path_buf(),
            bin_dir.join("glimmer-shaders"),
            bin_dir.join("build").join("glimmer"),
        ] {
            if dir_has_glimmer_shaders(&cand) {
                return Some(cand);
            }
        }
    }
    let managed = data_dir.join("bin").join("glimmer-shaders");
    if dir_has_glimmer_shaders(&managed) {
        return Some(managed);
    }
    None
}

pub fn resolve_glimmer_shaders(binary: &Path, data_dir: &Path) -> Option<PathBuf> {
    let explicit = std::env::var_os("NANO_GLIMMER_SHADERS").map(PathBuf::from);
    resolve_glimmer_shaders_in(explicit.as_deref(), binary, data_dir)
}

fn resolve_spark_in(
    explicit: Option<&Path>,
    exe_dir: Option<&Path>,
    data_dir: &Path,
    flint_binary: Option<&Path>,
    nano_binary: Option<&Path>,
    glimmer_binary: Option<&Path>,
) -> Option<PathBuf> {
    if let Some(p) = explicit
        && is_executable(p)
    {
        return Some(p.to_path_buf());
    }
    if let Some(macos_dir) = exe_dir {
        let bundled = macos_dir
            .parent()
            .map(|contents| contents.join("Resources").join("bin").join("nano-spark"));
        if let Some(path) = bundled
            && is_executable(&path)
        {
            return Some(path);
        }
        let sibling = macos_dir.join("nano-spark");
        if is_executable(&sibling) {
            return Some(sibling);
        }
    }
    let managed = data_dir.join("bin").join("nano-spark");
    if is_executable(&managed) {
        return Some(managed);
    }
    for peer in [flint_binary, nano_binary, glimmer_binary]
        .into_iter()
        .flatten()
    {
        if let Some(peer_dir) = peer.parent() {
            let sibling = peer_dir.join("nano-spark");
            if is_executable(&sibling) {
                return Some(sibling);
            }
        }
    }
    None
}

pub fn resolve_spark_binary(data_dir: &Path) -> Option<PathBuf> {
    if !cfg!(all(target_os = "macos", target_arch = "aarch64")) {
        return None;
    }
    let explicit = std::env::var_os("NANO_SPARK_BIN").map(PathBuf::from);
    let exe = std::env::current_exe().ok();
    let exe_dir = exe.as_deref().and_then(Path::parent);
    let flint_bin = resolve_flint_binary(data_dir);
    let nano_bin = resolve_nano_binary(data_dir);
    let glimmer_bin = resolve_glimmer_binary(data_dir);
    if let Some(found) = resolve_spark_in(
        explicit.as_deref(),
        exe_dir,
        data_dir,
        flint_bin.as_deref(),
        nano_bin.as_deref(),
        glimmer_bin.as_deref(),
    ) {
        return Some(found);
    }
    if let Some(paths) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&paths) {
            let candidate = dir.join("nano-spark");
            if is_executable(&candidate) {
                return Some(candidate);
            }
        }
    }
    None
}

pub fn resolve_runtime_binary(kind: NativeModelKind, data_dir: &Path) -> Option<PathBuf> {
    match kind {
        NativeModelKind::Flint => resolve_flint_binary(data_dir),
        NativeModelKind::Inkling | NativeModelKind::Qwen4 => resolve_nano_binary(data_dir),
        NativeModelKind::Glimmer | NativeModelKind::GlimmerInt8 => resolve_glimmer_binary(data_dir),
        NativeModelKind::Spark => resolve_spark_binary(data_dir),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn non_apple_silicon_is_unsupported() {
        let a = assess_hardware(FlintHardware::new(false, 128 * GIB));
        assert!(!a.platform_supported);
        assert!(!a.ram_supported);
        assert_eq!(a.tier, RamTier::UnsupportedPlatform);
        assert_eq!(a.max_context, 0);
        assert!(validate_context_for_assessment(&a, 8_192).is_err());
    }

    #[test]
    fn apple_silicon_ram_tiers_match_flint_footprint() {
        let low = assess_hardware(FlintHardware::new(true, 16 * GIB));
        assert!(low.platform_supported);
        assert!(!low.ram_supported);
        assert_eq!(low.tier, RamTier::InsufficientRam);
        assert!(validate_context_for_assessment(&low, 8_192).is_err());

        let m24 = assess_hardware(FlintHardware::new(true, 24 * GIB));
        assert!(!m24.ram_supported);

        let m32 = assess_hardware(FlintHardware::new(true, 32 * GIB));
        assert!(m32.ram_supported);
        assert_eq!(m32.tier, RamTier::Tight);
        assert_eq!(m32.recommended_context, 8_192);
        assert_eq!(m32.max_context, 16_384);
        assert!(validate_context_for_assessment(&m32, 16_384).is_ok());
        assert!(validate_context_for_assessment(&m32, 32_768).is_err());

        let m48 = assess_hardware(FlintHardware::new(true, 48 * GIB));
        assert_eq!(m48.tier, RamTier::Good);
        assert_eq!(m48.recommended_context, 32_768);
        assert_eq!(m48.max_context, 65_536);
        assert!(validate_context_for_assessment(&m48, 65_536).is_ok());
        assert!(validate_context_for_assessment(&m48, 131_072).is_err());

        let m64 = assess_hardware(FlintHardware::new(true, 64 * GIB));
        assert_eq!(m64.tier, RamTier::Optimal);
        assert_eq!(m64.recommended_context, 32_768);
        assert_eq!(m64.max_context, 131_072);
        assert!(validate_context_for_assessment(&m64, 131_072).is_ok());

        let m128 = assess_hardware(FlintHardware::new(true, 128 * GIB));
        assert_eq!(m128.tier, RamTier::Optimal);
        assert_eq!(m128.recommended_context, 65_536);
        assert_eq!(m128.max_context, 131_072);
        assert_eq!(m128.metal_budget_gb, round_ram_gb(128 * GIB * 9 / 10));
    }

    #[test]
    fn checkpoint_safetensors_bytes_sums_only_regular_safetensors_files() {
        let dir = tempfile::tempdir().unwrap();
        assert_eq!(
            checkpoint_safetensors_bytes(&dir.path().join("missing")),
            None
        );
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), None);
        std::fs::write(dir.path().join("config.json"), b"{}").unwrap();
        std::fs::write(dir.path().join("empty.safetensors"), b"").unwrap();
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), None);
        std::fs::remove_file(dir.path().join("empty.safetensors")).unwrap();
        std::fs::write(dir.path().join("model-00001.safetensors"), vec![0u8; 4096]).unwrap();
        std::fs::write(dir.path().join("model-00002.SAFETENSORS"), vec![1u8; 2048]).unwrap();
        std::fs::create_dir(dir.path().join("nested.safetensors")).unwrap();
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), Some(6144));

        // When model.safetensors.index.json lists a missing shard, measurement returns None.
        std::fs::write(
            dir.path().join("model.safetensors.index.json"),
            r#"{"weight_map":{"a":"model-00001.safetensors","b":"model-00003.safetensors"}}"#,
        )
        .unwrap();
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), None);

        // Once all indexed shards exist and are non-empty, measurement returns their exact sum.
        std::fs::write(dir.path().join("model-00003.safetensors"), vec![2u8; 1024]).unwrap();
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), Some(5120));
    }

    #[test]
    fn metal_budget_gates_non_spark_models_and_distinguishes_budget_rejection() {
        // 64 GB Mac with a restrictive 12 GiB wired Metal limit cannot run Flint (25 GiB min).
        let tight_wired = FlintHardware::with_metal_budget(true, 64 * GIB, 12 * GIB);
        let a_flint = assess_hardware_for_model(tight_wired, NativeModelKind::Flint, None);
        assert!(!a_flint.ram_supported);
        assert_eq!(a_flint.tier, RamTier::InsufficientRam);
        let err =
            validate_context_for_model_assessment(&a_flint, NativeModelKind::Flint, 8_192, None)
                .unwrap_err();
        assert!(err.contains("Metal memory budget"), "{err}");
        assert!(err.contains("12 GB"), "{err}");

        // 64 GB Mac with 34 GiB wired limit caps Flint at 32K (31 GiB) and rejects 64K (37 GiB).
        let mid_wired = FlintHardware::with_metal_budget(true, 64 * GIB, 34 * GIB);
        let a_mid = assess_hardware_for_model(mid_wired, NativeModelKind::Flint, None);
        assert!(a_mid.ram_supported);
        assert_eq!(a_mid.max_context, 32_768);
        assert_eq!(a_mid.tier, RamTier::Good);

        // Partial/tiny checkpoint (e.g. 50 GiB) must NOT qualify as 2-bit Spark.
        let m256 = FlintHardware::new(true, 274_877_906_944);
        let partial = assess_hardware_for_model(m256, NativeModelKind::Spark, Some(50 * GIB));
        assert!(!partial.ram_supported);
        assert_eq!(partial.min_ram_gb, 512);
    }

    #[test]
    fn validate_context_for_model_uses_model_label_and_footprint() {
        let m32 = assess_hardware_for_model(
            FlintHardware::new(true, 32 * GIB),
            NativeModelKind::Glimmer,
            None,
        );
        let err =
            validate_context_for_model_assessment(&m32, NativeModelKind::Glimmer, 32_768, None)
                .unwrap_err();
        assert!(err.contains("Muse-Glimmer-1.5-30B-INT4"), "{err}");
        assert!(err.contains("~23 GB"), "{err}");
    }

    #[test]
    fn checkpoint_validation_checks_required_files_and_config() {
        let dir = tempfile::tempdir().unwrap();
        assert!(validate_checkpoint_dir(dir.path()).is_err());

        std::fs::write(
            dir.path().join("config.json"),
            r#"{"vocab_size":150144,"max_position_embeddings":131072,"eos_token_id":[150001,150003]}"#,
        )
        .unwrap();
        assert!(validate_checkpoint_dir(dir.path()).is_err());

        std::fs::write(dir.path().join("tokenizer.json"), "{}").unwrap();
        assert!(validate_checkpoint_dir(dir.path()).is_err());

        std::fs::write(dir.path().join("model-00001.safetensors"), b"").unwrap();
        let cfg = validate_checkpoint_dir(dir.path()).unwrap();
        assert_eq!(cfg.model_kind, NativeModelKind::Flint);
        assert_eq!(cfg.vocab_size, 150_144);
        assert_eq!(cfg.max_position_embeddings, 131_072);
        assert_eq!(cfg.eos_token_ids, vec![150_001, 150_003]);
    }

    /// An Inkling 2 Mini checkpoint keeps its vocabulary and context under
    /// `text_config`; before Inkling support the validator rejected it for
    /// a missing top-level `vocab_size`. Synthetic files, no weights.
    #[test]
    fn inkling_config_json_validates_as_a_checkpoint() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("config.json"),
            r#"{"model_type":"inkling2_loop","eos_token_id":200006,"text_config":{"unpadded_vocab_size":200058,"vocab_size":201024,"model_max_length":1048576}}"#,
        )
        .unwrap();
        std::fs::write(dir.path().join("tokenizer.json"), "{}").unwrap();
        std::fs::write(dir.path().join("model-00001-of-00001.safetensors"), b"").unwrap();
        let cfg = validate_checkpoint_dir(dir.path()).expect("an Inkling checkpoint validates");
        assert_eq!(cfg.vocab_size, 200_058);
        assert_eq!(cfg.max_position_embeddings, 1_048_576);
        assert_eq!(cfg.eos_token_ids, vec![200_006]);
    }

    #[test]
    fn inkling_validation_and_footprint_tables_match_spec() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("config.json"),
            r#"{"model_type":"inkling2_loop","eos_token_id":200006,"text_config":{"unpadded_vocab_size":200058,"vocab_size":201024,"model_max_length":1048576}}"#,
        )
        .unwrap();
        std::fs::write(dir.path().join("tokenizer.json"), "{}").unwrap();
        std::fs::write(dir.path().join("model-00001-of-00001.safetensors"), b"").unwrap();

        let cfg = validate_checkpoint_dir(dir.path()).unwrap();
        assert_eq!(cfg.model_kind, NativeModelKind::Inkling);
        assert_eq!(cfg.vocab_size, 200_058);
        assert_eq!(cfg.max_position_embeddings, 1_048_576);
        assert_eq!(cfg.eos_token_ids, vec![200_006]);

        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Flint, 32_768),
            31
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Inkling, 8_192),
            24
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Inkling, 16_384),
            25
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Inkling, 32_768),
            27
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Inkling, 65_536),
            31
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Inkling, 131_072),
            39
        );
    }

    #[test]
    fn resolve_nano_skips_generic_path_and_prefers_bundle_or_flint_sibling() {
        let root = tempfile::tempdir().unwrap();
        let data_dir = root.path().join("data");
        // With nothing bundled/managed, resolve_nano_in returns None even though
        // /usr/bin/nano exists on macOS PATH.
        assert_eq!(resolve_nano_in(None, None, &data_dir, None), None);

        // Sibling next to a resolved `flint` binary is discovered automatically.
        let flint_dir = root.path().join("nanoattention-bin");
        std::fs::create_dir_all(&flint_dir).unwrap();
        let flint_bin = flint_dir.join("flint");
        let nano_bin = flint_dir.join("nano");
        std::fs::write(&flint_bin, b"#!/bin/sh\n").unwrap();
        std::fs::write(&nano_bin, b"#!/bin/sh\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            for p in [&flint_bin, &nano_bin] {
                let mut perms = std::fs::metadata(p).unwrap().permissions();
                perms.set_mode(0o755);
                std::fs::set_permissions(p, perms).unwrap();
            }
        }
        assert_eq!(
            resolve_nano_in(None, None, &data_dir, Some(&flint_bin)),
            Some(nano_bin)
        );
    }

    #[test]
    fn qwen4_and_flint11_checkpoints_and_dflash2_draft_validate() {
        let root = tempfile::tempdir().unwrap();

        // Flint 1.1 includes model_type="flint" and a 4-element eos_token_id list.
        let flint11 = root.path().join("flint-v1.1-int4");
        std::fs::create_dir_all(&flint11).unwrap();
        std::fs::write(
            flint11.join("config.json"),
            r#"{"model_type":"flint","vocab_size":150144,"max_position_embeddings":262144,"eos_token_id":[150001,150003,150005,150018]}"#,
        )
        .unwrap();
        std::fs::write(flint11.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(flint11.join("model-00001.safetensors"), b"").unwrap();
        let flint_cfg = validate_checkpoint_dir(&flint11).unwrap();
        assert_eq!(flint_cfg.model_kind, NativeModelKind::Flint);
        assert_eq!(flint_cfg.max_position_embeddings, 262_144);

        // Qwen4-35B-A3B stores vocab_size / max_position_embeddings inside text_config.
        let qwen4 = root.path().join("qwen4-35b-a3b-mlx-4bit");
        std::fs::create_dir_all(&qwen4).unwrap();
        std::fs::write(
            qwen4.join("config.json"),
            r#"{"model_type":"qwen4_moe","eos_token_id":[248046,248044],"text_config":{"model_type":"qwen4_moe_text","vocab_size":248320,"max_position_embeddings":1048576,"eos_token_id":248044}}"#,
        )
        .unwrap();
        std::fs::write(qwen4.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(qwen4.join("model-00001-of-00004.safetensors"), b"").unwrap();
        let qwen4_cfg = validate_checkpoint_dir(&qwen4).unwrap();
        assert_eq!(qwen4_cfg.model_kind, NativeModelKind::Qwen4);
        assert_eq!(qwen4_cfg.vocab_size, 248_320);
        assert_eq!(qwen4_cfg.max_position_embeddings, 1_048_576);
        assert_eq!(qwen4_cfg.eos_token_ids, vec![248_046, 248_044]);
        assert_eq!(detect_qwen4_draft_dir(&qwen4), None);

        // Adjacent DFlash2 speculative draft is detected once valid config + shards exist.
        let draft = root.path().join("qwen4-35b-a3b-dflash2");
        std::fs::create_dir_all(&draft).unwrap();
        std::fs::write(
            draft.join("config.json"),
            r#"{"model_type":"qwen3","architectures":["DFlash2DraftModel"],"target_layer_ids":[1,5,9]}"#,
        )
        .unwrap();
        std::fs::write(draft.join("model.safetensors"), b"").unwrap();
        assert_eq!(detect_qwen4_draft_dir(&qwen4), Some(draft));

        assert_eq!(
            NativeModelKind::parse("qwen4_moe_text"),
            Some(NativeModelKind::Qwen4)
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Qwen4, 8_192),
            24
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Qwen4, 32_768),
            26
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Qwen4, 65_536),
            28
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Qwen4, 131_072),
            32
        );
    }

    #[test]
    fn glimmer_checkpoint_dflash2_draft_binary_and_shaders_resolve() {
        let root = tempfile::tempdir().unwrap();
        let data_dir = root.path().join("data");
        let glimmer = root.path().join("muse-glimmer-1.5-30b-int4");
        std::fs::create_dir_all(&glimmer).unwrap();
        std::fs::write(
            glimmer.join("config.json"),
            r#"{"model_type":"muse_glimmer","text_config":{"model_type":"muse_glimmer_text","vocab_size":202048,"max_position_embeddings":1048576,"eos_token_id":200001}}"#,
        )
        .unwrap();
        std::fs::write(
            glimmer.join("generation_config.json"),
            r#"{"bos_token_id":200000,"eos_token_id":[200001,200008]}"#,
        )
        .unwrap();
        std::fs::write(glimmer.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(glimmer.join("model-00001-of-00004.safetensors"), b"").unwrap();

        let cfg = validate_checkpoint_dir(&glimmer).unwrap();
        assert_eq!(cfg.model_kind, NativeModelKind::Glimmer);
        assert_eq!(cfg.vocab_size, 202_048);
        assert_eq!(cfg.max_position_embeddings, 1_048_576);
        assert_eq!(cfg.eos_token_ids, vec![200_001, 200_008]);
        assert_eq!(detect_glimmer_draft_dir_in(&glimmer), None);

        // Adjacent DFlash2 assistant checkpoint (INT4 or BF16-gs64) is auto-detected.
        let draft = root.path().join("muse-glimmer-1.5-30b-int4-assistant");
        std::fs::create_dir_all(&draft).unwrap();
        std::fs::write(
            draft.join("config.json"),
            r#"{"architectures":["DFlash2DraftModel"],"model_type":"qwen3","dflash_config":{"target_layer_ids":[1,13,25,37,49]}}"#,
        )
        .unwrap();
        std::fs::write(draft.join("model.safetensors"), b"").unwrap();
        assert_eq!(detect_glimmer_draft_dir_in(&glimmer), Some(draft));

        // Explicit binary override & adjacent metallib shader discovery.
        let bin_dir = root.path().join("glimmer-bin");
        let shaders_dir = bin_dir.join("glimmer-shaders");
        std::fs::create_dir_all(&shaders_dir).unwrap();
        let glimmer_bin = bin_dir.join("nano-glimmer");
        std::fs::write(&glimmer_bin, b"#!/bin/sh\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = std::fs::metadata(&glimmer_bin).unwrap().permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&glimmer_bin, perms).unwrap();
        }
        std::fs::write(shaders_dir.join("mg_kernels_m4.metallib"), b"MTLB").unwrap();

        assert_eq!(
            resolve_glimmer_in(Some(&glimmer_bin), None, &data_dir, None, None),
            Some(glimmer_bin.clone())
        );
        assert_eq!(
            resolve_glimmer_shaders_in(None, &glimmer_bin, &data_dir),
            Some(shaders_dir)
        );
        assert_eq!(
            NativeModelKind::parse("muse-glimmer-1.5-30b-int4"),
            Some(NativeModelKind::Glimmer)
        );
        assert_eq!(
            NativeModelKind::parse("muse_glimmer_text"),
            Some(NativeModelKind::Glimmer)
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Glimmer, 8_192),
            20
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Glimmer, 32_768),
            23
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::Glimmer, 131_072),
            35
        );
    }

    #[test]
    fn spark_checkpoint_dflash2_draft_and_binary_resolve() {
        let root = tempfile::tempdir().unwrap();
        let data_dir = root.path().join("data");
        let spark = root.path().join("muse-spark-open-816b-a42b");
        std::fs::create_dir_all(&spark).unwrap();
        std::fs::write(
            spark.join("config.json"),
            r#"{"model_type":"musespark1x_omni","text_config":{"model_type":"muse_spark_text","vocab_size":202048,"max_position_embeddings":1048576,"eos_token_id":200001}}"#,
        )
        .unwrap();
        std::fs::write(spark.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(spark.join("model-00001-of-00090.safetensors"), b"weights").unwrap();

        let cfg = validate_checkpoint_dir(&spark).unwrap();
        assert_eq!(cfg.model_kind, NativeModelKind::Spark);
        assert_eq!(cfg.vocab_size, 202_048);
        assert_eq!(cfg.max_position_embeddings, 1_048_576);
        assert_eq!(cfg.eos_token_ids, vec![200_001, 200_008]);
        assert_eq!(detect_spark_draft_dir_in(&spark), None);

        let draft = root.path().join("muse-spark-open-dflash2");
        std::fs::create_dir_all(&draft).unwrap();
        std::fs::write(
            draft.join("config.json"),
            r#"{"architectures":["DFlash2DraftModel"],"model_type":"qwen3","dflash_config":{"target_layer_ids":[1,16,32,48]}}"#,
        )
        .unwrap();
        std::fs::write(draft.join("model.safetensors"), b"draft").unwrap();
        assert_eq!(detect_spark_draft_dir_in(&spark), Some(draft));

        let bin_dir = root.path().join("spark-bin");
        std::fs::create_dir_all(&bin_dir).unwrap();
        let spark_bin = bin_dir.join("nano-spark");
        std::fs::write(&spark_bin, b"#!/bin/sh\n").unwrap();
        #[cfg(unix)]
        {
            use std::os::unix::fs::PermissionsExt;
            let mut perms = std::fs::metadata(&spark_bin).unwrap().permissions();
            perms.set_mode(0o755);
            std::fs::set_permissions(&spark_bin, perms).unwrap();
        }
        assert_eq!(
            resolve_spark_in(Some(&spark_bin), None, &data_dir, None, None, None),
            Some(spark_bin)
        );
        for alias in [
            "spark",
            "muse-spark",
            "muse-spark-open",
            "muse-spark-open-816b-a42b",
            "muse_spark",
            "muse_spark_text",
            "musespark1x_omni",
        ] {
            assert_eq!(NativeModelKind::parse(alias), Some(NativeModelKind::Spark));
        }
        assert_eq!(NativeModelKind::Spark.as_str(), "spark");
        assert_eq!(NativeModelKind::Spark.model_id(), "muse-spark");
        assert_eq!(NativeModelKind::Spark.label(), "Muse-Spark-Open-816B-A42B");
        assert_eq!(
            NativeModelKind::Spark.download_page(),
            "https://huggingface.co/meta-models/Muse-Spark-Open-816B-A42B"
        );
    }

    #[test]
    fn ram_matrix_across_16_32_64_256_and_512_gb_for_flint_glimmer_and_spark() {
        let m16 = FlintHardware::new(true, 16 * GIB);
        let m32 = FlintHardware::new(true, 32 * GIB);
        let m64 = FlintHardware::new(true, 64 * GIB);
        // Exact 256 GiB byte count (274_877_906_944 B — M3 Ultra live equivalence).
        let m256 = FlintHardware::new(true, 274_877_906_944);
        let m512 = FlintHardware::new(true, 512 * GIB);
        let oq3e_bytes = Some(346 * GIB);
        let two_bit_bytes = Some(221 * GIB);
        let four_bit_bytes = Some(467 * GIB);

        assert_eq!(round_ram_gb(m256.total_ram_bytes), 256);

        // Flint & Glimmer: identical 32 GB minimum across 16..512 GB Macs.
        for kind in [NativeModelKind::Flint, NativeModelKind::Glimmer] {
            let a16 = assess_hardware_for_model(m16, kind, None);
            assert!(!a16.ram_supported);
            assert_eq!(a16.tier, RamTier::InsufficientRam);
            assert_eq!(a16.min_ram_gb, 32);

            let a32 = assess_hardware_for_model(m32, kind, None);
            assert!(a32.ram_supported);
            assert_eq!(a32.tier, RamTier::Tight);
            assert_eq!(a32.max_context, 16_384);

            let a64 = assess_hardware_for_model(m64, kind, None);
            assert!(a64.ram_supported);
            assert_eq!(a64.tier, RamTier::Optimal);
            assert_eq!(a64.max_context, 131_072);

            let a256 = assess_hardware_for_model(m256, kind, None);
            assert!(a256.ram_supported);
            assert_eq!(a256.tier, RamTier::Optimal);
            assert_eq!(a256.recommended_context, 65_536);
            assert_eq!(a256.max_context, 131_072);

            let a512 = assess_hardware_for_model(m512, kind, None);
            assert!(a512.ram_supported);
            assert_eq!(a512.tier, RamTier::Optimal);
            assert_eq!(a512.max_context, 131_072);
        }

        // Spark on 16 / 32 / 64 GB Macs: always refused regardless of checkpoint.
        for hw in [m16, m32, m64] {
            for ckpt in [None, oq3e_bytes, two_bit_bytes] {
                let a = assess_hardware_for_model(hw, NativeModelKind::Spark, ckpt);
                assert!(!a.ram_supported);
                assert_eq!(a.tier, RamTier::InsufficientRam);
                assert_eq!(a.max_context, 0);
            }
        }

        // Spark on 256 GB Mac: refused without checkpoint or with oQ3e (346 GiB).
        for ckpt in [None, oq3e_bytes] {
            let a = assess_hardware_for_model(m256, NativeModelKind::Spark, ckpt);
            assert!(!a.ram_supported);
            assert_eq!(a.tier, RamTier::InsufficientRam);
            assert_eq!(a.min_ram_gb, 512);
            assert_eq!(a.max_context, 0);
            let err =
                validate_context_for_model_assessment(&a, NativeModelKind::Spark, 8_192, ckpt)
                    .unwrap_err();
            assert!(err.contains("Muse-Spark-Open-816B-A42B"), "{err}");
            assert!(err.contains("512 GB"), "{err}");
        }

        // Spark on 256 GB Mac with 2-bit mixed checkpoint (221 GiB): Tight fit (8K rec, 16K max).
        let s256_2bit = assess_hardware_for_model(m256, NativeModelKind::Spark, two_bit_bytes);
        assert!(s256_2bit.ram_supported);
        assert_eq!(s256_2bit.tier, RamTier::Tight);
        assert_eq!(s256_2bit.min_ram_gb, 256);
        assert_eq!(s256_2bit.recommended_context, 8_192);
        assert_eq!(s256_2bit.max_context, 16_384);
        assert_eq!(
            estimated_footprint_gb_for_checkpoint(NativeModelKind::Spark, 8_192, two_bit_bytes),
            229
        );
        assert_eq!(
            estimated_footprint_gb_for_checkpoint(NativeModelKind::Spark, 16_384, two_bit_bytes),
            230
        );
        assert!(
            validate_context_for_model_assessment(
                &s256_2bit,
                NativeModelKind::Spark,
                16_384,
                two_bit_bytes,
            )
            .is_ok()
        );
        let cap_err = validate_context_for_model_assessment(
            &s256_2bit,
            NativeModelKind::Spark,
            32_768,
            two_bit_bytes,
        )
        .unwrap_err();
        assert!(cap_err.contains("Muse-Spark-Open-816B-A42B"), "{cap_err}");
        assert!(cap_err.contains("~231 GB"), "{cap_err}");

        // Spark on 256 GB Mac when Metal wired budget is capped below 229 GiB: refused.
        let m256_tight_wired = FlintHardware::with_metal_budget(true, 274_877_906_944, 200 * GIB);
        let s256_wired_fail =
            assess_hardware_for_model(m256_tight_wired, NativeModelKind::Spark, two_bit_bytes);
        assert!(!s256_wired_fail.ram_supported);
        assert_eq!(s256_wired_fail.tier, RamTier::InsufficientRam);
        assert_eq!(s256_wired_fail.min_ram_gb, 256);

        // Spark on 512 GB Mac: Optimal across 8K-128K for default, oQ3e (346 GiB), and 2-bit (221 GiB).
        for (ckpt, expected_min) in [(None, 512), (oq3e_bytes, 512), (two_bit_bytes, 256)] {
            let a = assess_hardware_for_model(m512, NativeModelKind::Spark, ckpt);
            assert!(a.ram_supported);
            assert_eq!(a.tier, RamTier::Optimal);
            assert_eq!(a.min_ram_gb, expected_min);
            assert_eq!(a.max_context, 131_072);
            assert!(
                validate_context_for_model_assessment(&a, NativeModelKind::Spark, 131_072, ckpt)
                    .is_ok()
            );
        }

        // Spark 4-bit (467 GiB) exceeds 512 GB Mac's default 460.8 GiB Metal budget.
        let s512_4bit = assess_hardware_for_model(m512, NativeModelKind::Spark, four_bit_bytes);
        assert!(!s512_4bit.ram_supported);
        assert_eq!(s512_4bit.tier, RamTier::InsufficientRam);
        let budget_err = validate_context_for_model_assessment(
            &s512_4bit,
            NativeModelKind::Spark,
            8_192,
            four_bit_bytes,
        )
        .unwrap_err();
        assert!(budget_err.contains("Metal memory budget"), "{budget_err}");
    }

    #[test]
    fn glimmer_int8_ram_guard_config_classification_and_draft_priority() {
        // RAM guard: blocked on 32 GB and 36 GB Macs with 48 GB message; allowed on 48 GB+ Macs.
        for gb in [16u64, 32, 36] {
            let a = assess_hardware_for_model(
                FlintHardware::new(true, gb * GIB),
                NativeModelKind::GlimmerInt8,
                None,
            );
            assert!(!a.ram_supported, "{gb} GB must block Glimmer INT8");
            assert_eq!(a.tier, RamTier::InsufficientRam);
            assert_eq!(a.min_ram_gb, 48);
            let err = validate_context_for_model_assessment(
                &a,
                NativeModelKind::GlimmerInt8,
                8_192,
                None,
            )
            .unwrap_err();
            assert!(
                err.contains("requires at least 48 GB of unified memory"),
                "{err}"
            );
            assert!(err.contains("Muse-Glimmer-1.5-30B-INT8"), "{err}");
        }

        // 48 GB Mac: default Metal budget is 43.2 GiB -> allows 8K (40), 16K (41), 32K (43); caps 64K (47).
        let a48 = assess_hardware_for_model(
            FlintHardware::new(true, 48 * GIB),
            NativeModelKind::GlimmerInt8,
            None,
        );
        assert!(a48.ram_supported);
        assert_eq!(a48.min_ram_gb, 48);
        assert_eq!(a48.max_context, 32_768);
        assert_eq!(a48.recommended_context, 32_768);
        assert!(
            validate_context_for_model_assessment(&a48, NativeModelKind::GlimmerInt8, 32_768, None)
                .is_ok()
        );
        assert!(
            validate_context_for_model_assessment(&a48, NativeModelKind::GlimmerInt8, 65_536, None)
                .is_err()
        );

        // 64 GB Mac: Optimal across 8K–128K (55 GB <= 57.6 GB default Metal budget).
        let a64 = assess_hardware_for_model(
            FlintHardware::new(true, 64 * GIB),
            NativeModelKind::GlimmerInt8,
            None,
        );
        assert!(a64.ram_supported);
        assert_eq!(a64.tier, RamTier::Optimal);
        assert_eq!(a64.max_context, 131_072);

        // Footprint table verification.
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::GlimmerInt8, 8_192),
            40
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::GlimmerInt8, 16_384),
            41
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::GlimmerInt8, 32_768),
            43
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::GlimmerInt8, 65_536),
            47
        );
        assert_eq!(
            estimated_footprint_gb_for(NativeModelKind::GlimmerInt8, 131_072),
            55
        );

        // Metadata & parsing: no collision with Glimmer INT4.
        assert_eq!(NativeModelKind::GlimmerInt8.as_str(), "glimmer_int8");
        assert_eq!(
            NativeModelKind::GlimmerInt8.model_id(),
            "muse-glimmer-1.5-30b-int8"
        );
        assert_eq!(
            NativeModelKind::GlimmerInt8.label(),
            "Muse-Glimmer-1.5-30B-INT8"
        );
        assert_eq!(
            NativeModelKind::Glimmer.download_page(),
            "https://codegraff.com/glimmer"
        );
        assert_eq!(
            NativeModelKind::GlimmerInt8.download_page(),
            "https://codegraff.com/glimmer"
        );
        for alias in [
            "glimmer_int8",
            "glimmer-int8",
            "muse-glimmer-1.5-30b-int8",
            "muse-glimmer-1.5-30b-mlx-8bit",
        ] {
            assert_eq!(
                NativeModelKind::parse(alias),
                Some(NativeModelKind::GlimmerInt8)
            );
        }
        assert_eq!(
            NativeModelKind::parse("glimmer"),
            Some(NativeModelKind::Glimmer)
        );

        // Config bits==8 classifies as GlimmerInt8 and merges generation_config EOS [200001, 200008].
        let root = tempfile::tempdir().unwrap();
        let int8_dir = root.path().join("muse-glimmer-1.5-30b-mlx-8bit");
        std::fs::create_dir_all(&int8_dir).unwrap();
        std::fs::write(
            int8_dir.join("config.json"),
            r#"{"model_type":"muse_glimmer","quantization":{"bits":8,"group_size":64},"text_config":{"model_type":"muse_glimmer_text","vocab_size":202048,"max_position_embeddings":1048576,"eos_token_id":200001}}"#,
        )
        .unwrap();
        std::fs::write(
            int8_dir.join("generation_config.json"),
            r#"{"bos_token_id":200000,"eos_token_id":[200001,200008]}"#,
        )
        .unwrap();
        std::fs::write(int8_dir.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(int8_dir.join("model-00001-of-00007.safetensors"), b"w").unwrap();

        let cfg8 = validate_checkpoint_dir(&int8_dir).unwrap();
        assert_eq!(cfg8.model_kind, NativeModelKind::GlimmerInt8);
        assert_eq!(cfg8.eos_token_ids, vec![200_001, 200_008]);

        // Draft priority: when both INT4 and BF16 drafts exist beside the weights,
        // INT8 picks `muse-glimmer-1.5-30b-assistant` and INT4 picks `muse-glimmer-1.5-30b-int4-assistant`.
        let int4_dir = root.path().join("muse-glimmer-1.5-30b-int4");
        std::fs::create_dir_all(&int4_dir).unwrap();
        std::fs::write(
            int4_dir.join("config.json"),
            r#"{"model_type":"muse_glimmer","text_config":{"model_type":"muse_glimmer_text","vocab_size":202048,"max_position_embeddings":1048576,"eos_token_id":200001}}"#,
        )
        .unwrap();
        std::fs::write(int4_dir.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(int4_dir.join("model-00001-of-00004.safetensors"), b"w").unwrap();

        let draft_int4 = root.path().join("muse-glimmer-1.5-30b-int4-assistant");
        let draft_bf16 = root.path().join("muse-glimmer-1.5-30b-assistant");
        for d in [&draft_int4, &draft_bf16] {
            std::fs::create_dir_all(d).unwrap();
            std::fs::write(
                d.join("config.json"),
                r#"{"architectures":["DFlash2DraftModel"],"model_type":"qwen3","dflash_config":{"target_layer_ids":[1,13,25,37,49]}}"#,
            )
            .unwrap();
            std::fs::write(d.join("model.safetensors"), b"d").unwrap();
        }
        assert_eq!(detect_glimmer_draft_dir_in(&int8_dir), Some(draft_bf16));
        assert_eq!(detect_glimmer_draft_dir_in(&int4_dir), Some(draft_int4));
    }

    #[cfg(target_os = "macos")]
    #[test]
    fn probe_host_hardware_reports_positive_memory_and_bounded_metal_budget() {
        let hw = probe_host_hardware();
        assert!(hw.total_ram_bytes > 0);
        assert!(hw.metal_budget_bytes > 0);
        assert!(hw.metal_budget_bytes <= hw.total_ram_bytes);
        let total_gb = round_ram_gb(hw.total_ram_bytes);
        let budget_gb = round_ram_gb(hw.metal_budget_bytes);
        eprintln!(
            "live host probe: hw.memsize={} ({} GB), metal_budget_bytes={} ({} GB)",
            hw.total_ram_bytes, total_gb, hw.metal_budget_bytes, budget_gb
        );
        assert!(total_gb > 0);
        assert!(budget_gb > 0 && budget_gb <= total_gb);
    }
}
