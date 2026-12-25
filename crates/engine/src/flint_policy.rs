//! Pure hardware, unified-memory, binary, and checkpoint rules for Native Flint
//! (`justrach/nanoattention`). Kept free of I/O in the policy layer so every
//! RAM tier and context guard can be tested deterministically on every OS.

use serde::{Deserialize, Serialize};
use std::path::{Path, PathBuf};

pub const GIB: u64 = 1024 * 1024 * 1024;
pub const MIN_RAM_GB: u32 = 32;
pub const MIN_RAM_BYTES: u64 = 30 * GIB;
pub const TIGHT_MAX_RAM_BYTES: u64 = 46 * GIB;
pub const GOOD_MAX_RAM_BYTES: u64 = 62 * GIB;
pub const HIGH_RAM_BYTES: u64 = 94 * GIB;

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
}

impl NativeModelKind {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Flint => "flint",
            Self::Inkling => "inkling",
            Self::Qwen4 => "qwen4",
            Self::Glimmer => "glimmer",
        }
    }

    pub const fn model_id(self) -> &'static str {
        match self {
            Self::Flint => "flint",
            Self::Inkling => "inkling-2-mini",
            Self::Qwen4 => "qwen4-35b-a3b",
            Self::Glimmer => "muse-glimmer-1.5-30b",
        }
    }

    /// The name Settings shows for the model.
    pub const fn label(self) -> &'static str {
        match self {
            Self::Flint => "Flint INT4",
            Self::Inkling => "Inkling 2 Mini",
            Self::Qwen4 => "Qwen4-35B-A3B",
            Self::Glimmer => "Muse-Glimmer-1.5-30B-INT4",
        }
    }

    /// The page the model's weights come from, for a model the app doesn't
    /// download itself. Mirrors `apps/nano/src/native_flint.zig`.
    pub const fn download_page(self) -> &'static str {
        match self {
            Self::Flint => "https://codegraff.com/flint",
            Self::Inkling => "https://huggingface.co/thinkingmachines/Inkling-2-Mini",
            Self::Qwen4 => "https://codegraff.com/qwen4",
            Self::Glimmer => "https://huggingface.co/meta-models/Muse-Glimmer-1.5-30B-INT4",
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
    }
}

pub fn estimated_footprint_gb(context: u32) -> u32 {
    estimated_footprint_gb_for(NativeModelKind::Flint, context)
}

pub fn estimated_footprint_gb_for_checkpoint(
    kind: NativeModelKind,
    context: u32,
    _checkpoint_bytes: Option<u64>,
) -> u32 {
    estimated_footprint_gb_for(kind, context)
}

pub fn min_ram_gb_for(_kind: NativeModelKind, _checkpoint_bytes: Option<u64>) -> u32 {
    MIN_RAM_GB
}

pub fn round_ram_gb(bytes: u64) -> u32 {
    ((bytes.saturating_add(GIB / 2)) / GIB) as u32
}

/// Sums regular `.safetensors` file sizes in `dir`. Returns `None` if `dir`
/// does not exist, cannot be read, or contains no non-empty `.safetensors`
/// shards.
pub fn checkpoint_safetensors_bytes(dir: &Path) -> Option<u64> {
    let entries = std::fs::read_dir(dir).ok()?;
    let mut total: u64 = 0;
    let mut found = false;
    for entry in entries.filter_map(Result::ok) {
        let path = entry.path();
        if !path
            .extension()
            .and_then(|ext| ext.to_str())
            .is_some_and(|ext| ext.eq_ignore_ascii_case("safetensors"))
        {
            continue;
        }
        let Ok(meta) = std::fs::metadata(&path) else {
            continue;
        };
        if meta.is_file() {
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
    if hw.total_ram_bytes < MIN_RAM_BYTES {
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
    if hw.total_ram_bytes < TIGHT_MAX_RAM_BYTES {
        return FlintRamAssessment {
            platform_supported: true,
            ram_supported: true,
            tier: RamTier::Tight,
            total_ram_gb,
            metal_budget_gb,
            min_ram_gb,
            recommended_context: 8_192,
            max_context: 16_384,
        };
    }
    if hw.total_ram_bytes < GOOD_MAX_RAM_BYTES {
        return FlintRamAssessment {
            platform_supported: true,
            ram_supported: true,
            tier: RamTier::Good,
            total_ram_gb,
            metal_budget_gb,
            min_ram_gb,
            recommended_context: 32_768,
            max_context: 65_536,
        };
    }
    let recommended_context = if hw.total_ram_bytes >= HIGH_RAM_BYTES {
        65_536
    } else {
        32_768
    };
    FlintRamAssessment {
        platform_supported: true,
        ram_supported: true,
        tier: RamTier::Optimal,
        total_ram_gb,
        metal_budget_gb,
        min_ram_gb,
        recommended_context,
        max_context: 131_072,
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
    } else if is_qwen4 || is_glimmer {
        let kind = if is_glimmer {
            NativeModelKind::Glimmer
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
    if model_kind == NativeModelKind::Glimmer {
        // Muse-Glimmer checkpoints list <|end_of_text|> (200001) in config.json
        // and [200001, 200008] (<|eot|>) in generation_config.json; nano-glimmer
        // stops on both.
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

    candidates.into_iter().find(|c| is_valid_dflash_draft_dir(c))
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

fn detect_glimmer_draft_dir_in(checkpoint_dir: &Path) -> Option<PathBuf> {
    let mut candidates = Vec::new();
    if let Some(parent) = checkpoint_dir.parent() {
        if let Some(name) = checkpoint_dir.file_name().and_then(|n| n.to_str()) {
            candidates.push(parent.join(format!("{name}-assistant")));
            candidates.push(parent.join(format!("{name}-dflash2")));
        }
        candidates.push(parent.join("muse-glimmer-1.5-30b-int4-assistant"));
        candidates.push(parent.join("muse-glimmer-1.5-30b-bf16-gs64-assistant"));
        candidates.push(parent.join("muse-glimmer-1.5-30b-dflash2"));
    }
    candidates.push(checkpoint_dir.join("assistant"));
    candidates.push(checkpoint_dir.join("dflash2"));

    candidates.into_iter().find(|c| is_valid_dflash_draft_dir(c))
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
                candidates.push(home.join(".cache").join("muse-glimmer-1.5-30b-int4"));
                candidates.push(
                    home.join(".harness")
                        .join("models")
                        .join("muse-glimmer-1.5-30b-int4"),
                );
                candidates.push(home.join("models").join("muse-glimmer-1.5-30b-int4"));
            }
            let fallback = data_dir.join("models").join("muse-glimmer-1.5-30b-int4");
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

pub fn resolve_runtime_binary(kind: NativeModelKind, data_dir: &Path) -> Option<PathBuf> {
    match kind {
        NativeModelKind::Flint => resolve_flint_binary(data_dir),
        NativeModelKind::Inkling | NativeModelKind::Qwen4 => resolve_nano_binary(data_dir),
        NativeModelKind::Glimmer => resolve_glimmer_binary(data_dir),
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
        assert_eq!(checkpoint_safetensors_bytes(&dir.path().join("missing")), None);
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), None);
        std::fs::write(dir.path().join("config.json"), b"{}").unwrap();
        std::fs::write(dir.path().join("empty.safetensors"), b"").unwrap();
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), None);
        std::fs::write(dir.path().join("model-00001.safetensors"), vec![0u8; 4096]).unwrap();
        std::fs::write(dir.path().join("model-00002.SAFETENSORS"), vec![1u8; 2048]).unwrap();
        std::fs::create_dir(dir.path().join("nested.safetensors")).unwrap();
        assert_eq!(checkpoint_safetensors_bytes(dir.path()), Some(6144));
    }

    #[test]
    fn validate_context_for_model_uses_model_label_and_footprint() {
        let m32 = assess_hardware_for_model(
            FlintHardware::new(true, 32 * GIB),
            NativeModelKind::Glimmer,
            None,
        );
        let err = validate_context_for_model_assessment(
            &m32,
            NativeModelKind::Glimmer,
            32_768,
            None,
        )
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
}
