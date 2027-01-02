//! Engine-owned managed Native Flint (`justrach/nanoattention`) loopback server.
//!
//! Runs strictly on Apple Silicon macOS (`aarch64-apple-darwin`) with an explicit
//! per-model unified-memory guard and explicit Start / Stop lifecycle. Exposes
//! an authenticated loopback OpenAI-compatible HTTP/1.1 API (`/health`,
//! `/v1/models`, `/v1/chat/completions` JSON + SSE) backed by `flint session`
//! with zero Python dependencies.

use std::io::{BufRead, BufReader, Write};
use std::net::SocketAddr;
use std::path::{Path, PathBuf};
use std::process::{Child, ChildStdin, ChildStdout, Command, Stdio};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use rand_core::{OsRng, RngCore};
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use subtle::ConstantTimeEq;
use tokio::io::{AsyncBufReadExt, AsyncReadExt, AsyncWriteExt, BufReader as TokioBufReader};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::Semaphore;
use tokio_util::sync::CancellationToken;

use harness_adapters::NativeFlintEnv;

use crate::flint_policy::{
    FlintHardware, FlintRamAssessment, NativeModelKind, RamTier, assess_hardware_for_model,
    checkpoint_safetensors_bytes, clamp_context_for_assessment, detect_glimmer_draft_dir,
    detect_qwen4_draft_dir, detect_spark_draft_dir, discover_default_checkpoint_for,
    estimated_footprint_gb_for_checkpoint, probe_host_hardware, resolve_flint_binary,
    resolve_glimmer_binary, resolve_glimmer_shaders, resolve_nano_binary, resolve_runtime_binary,
    resolve_spark_binary, validate_checkpoint_dir, validate_context_for_model_assessment,
};
use crate::flint_protocol::{
    AdapterError, DEFAULT_MAX_OUTPUT_TOKENS, FlintBackend, FlintTokenizer, FlintWorker,
    WorkerRequest, WorkerResponse, sse_events, validate_request_for_model,
};
use crate::model_download::{
    DownloadState, HttpTransport, ModelDownloadStatus, ModelDownloader, VolumeProbe,
    default_models_root, shipped_manifests,
};
use crate::registry::HarnessRegistry;

const MAX_HTTP_BODY_BYTES: usize = 8 * 1024 * 1024;
const MAX_HTTP_HEADER_BYTES: usize = 64 * 1024;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum NativeFlintState {
    Stopped,
    Starting,
    Running,
    Error,
}

pub const INKLING_KNOBS: &[&str] = &[
    "batch=4096",
    "expert_simd=true",
    "expert_wide_dot=true",
    "expert_gate_pair=true",
    "expert_prefill=true",
    "expert_wide_k=true",
    "expert_bf16_tiles=true",
    "expert_mlx_scale=true",
    "bf16_linear_tile=true",
    "bf16_prefill_tile=8",
    "bf16_prefill_matrix=true",
    "bf16_decode_vec=true",
    "fuse_bf16_cast=true",
    "concurrent_scratch=true",
    "relative_split=true",
    "relative_split_4=true",
    "relative_tile_prefill=true",
    "relative_stripes=true",
    "scratch_reuse=true",
    "expert_tile_rows=4096",
    "bf16_matrix_small=true",
    "tail_trim=512",
    "relative_bias16=true",
    "relative_bias_d8=true",
    "conv_ring=true",
    "expert_lists_split=true",
    "fuse_add_norm=true",
    "d2_gate=true",
    "decode_argmax=1",
    "fuse_controller_merge=true",
    "fuse_bf16_projections=true",
    "bf16_decode_splitk=true",
    "bf16_decode_wide=true",
    "fuse_head_softcap=true",
    "depth_attention_fast=true",
    "fuse_depth_norm=true",
    "rmsnorm_fast=true",
    "store_pack_bf16=true",
    "fuse_inkling_conv=true",
    "relative_bias_decode=true",
    "expert_nvfp4_fast=true",
    "relative_long_fast=true",
    "fuse_relative_gate=true",
    "relative_prefill_fast=true",
    "expert_block_m64n64=true",
    "expert_fp_lut=true",
    "expert_compact_tiles=true",
    "expert_bf16_io=true",
    "fuse_qkvr_prep=true",
    "relative_inline_bias=true",
    "fuse_merge_norm=true",
];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeFlintStatus {
    pub platform_supported: bool,
    #[serde(default)]
    pub external_override: bool,
    pub ram_supported: bool,
    pub ram_tier: RamTier,
    pub total_ram_gb: u32,
    #[serde(default)]
    pub total_ram_bytes: u64,
    #[serde(default)]
    pub metal_budget_gb: u32,
    pub min_ram_gb: u32,
    pub recommended_context: u32,
    pub max_context: u32,
    pub estimated_footprint_gb: u32,
    pub model_kind: NativeModelKind,
    pub model_id: String,
    pub binary_available: bool,
    pub binary_path: Option<String>,
    pub flint_binary_available: bool,
    pub nano_binary_available: bool,
    #[serde(default)]
    pub glimmer_binary_available: bool,
    #[serde(default)]
    pub spark_binary_available: bool,
    pub checkpoint_dir: String,
    pub checkpoint_valid: bool,
    pub checkpoint_hint: Option<String>,
    #[serde(default)]
    pub checkpoint_bytes: u64,
    pub flint_checkpoint_dir: String,
    pub flint_checkpoint_valid: bool,
    pub flint_checkpoint_hint: Option<String>,
    pub inkling_checkpoint_dir: String,
    pub inkling_checkpoint_valid: bool,
    pub inkling_checkpoint_hint: Option<String>,
    pub qwen4_checkpoint_dir: String,
    pub qwen4_checkpoint_valid: bool,
    pub qwen4_checkpoint_hint: Option<String>,
    #[serde(default)]
    pub qwen4_draft_detected: bool,
    #[serde(default)]
    pub glimmer_checkpoint_dir: String,
    #[serde(default)]
    pub glimmer_checkpoint_valid: bool,
    #[serde(default)]
    pub glimmer_checkpoint_hint: Option<String>,
    #[serde(default)]
    pub glimmer_draft_detected: bool,
    #[serde(default)]
    pub glimmer_int8_checkpoint_dir: String,
    #[serde(default)]
    pub glimmer_int8_checkpoint_valid: bool,
    #[serde(default)]
    pub glimmer_int8_checkpoint_hint: Option<String>,
    #[serde(default)]
    pub glimmer_int8_draft_detected: bool,
    #[serde(default)]
    pub spark_checkpoint_dir: String,
    #[serde(default)]
    pub spark_checkpoint_valid: bool,
    #[serde(default)]
    pub spark_checkpoint_hint: Option<String>,
    #[serde(default)]
    pub spark_draft_detected: bool,
    /// One entry per model that downloads in the app (`model_download.rs`);
    /// a model without one keeps its browser link.
    #[serde(default)]
    pub downloads: Vec<ModelDownloadStatus>,
    pub state: NativeFlintState,
    pub context: u32,
    pub endpoint_url: Option<String>,
    pub error: Option<String>,
}

/// `StartNativeModelDownload`, `PauseNativeModelDownload` and
/// `CancelNativeModelDownload`.
#[derive(Debug, Clone, Copy, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct NativeModelDownloadParams {
    pub model_kind: NativeModelKind,
}

#[derive(Debug, Clone, Default, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct StartNativeFlintParams {
    #[serde(default)]
    pub checkpoint_dir: Option<String>,
    #[serde(default)]
    pub context: Option<u32>,
    #[serde(default)]
    pub model_kind: Option<NativeModelKind>,
}

/// Type-erased backend so the HTTP server stays monomorphized once.
trait DynBackend: Send {
    fn model_kind(&self) -> NativeModelKind;
    fn model_id(&self) -> &'static str;
    fn context(&self) -> u32;
    fn complete(
        &mut self,
        req: &crate::flint_protocol::ValidatedRequest,
    ) -> Result<Value, AdapterError>;
    fn close(&mut self);
}

impl<T: FlintTokenizer, W: FlintWorker> DynBackend for FlintBackend<T, W> {
    fn model_kind(&self) -> NativeModelKind {
        FlintBackend::model_kind(self)
    }
    fn model_id(&self) -> &'static str {
        FlintBackend::model_id(self)
    }
    fn context(&self) -> u32 {
        FlintBackend::context(self)
    }
    fn complete(
        &mut self,
        req: &crate::flint_protocol::ValidatedRequest,
    ) -> Result<Value, AdapterError> {
        FlintBackend::complete(self, req)
    }
    fn close(&mut self) {
        FlintBackend::close(self)
    }
}

const MODEL_BUSY: &str = "A local model is answering. Wait for it to finish before switching.";

struct RunningServer {
    addr: SocketAddr,
    #[allow(dead_code)]
    api_key: String,
    model_kind: NativeModelKind,
    context: u32,
    checkpoint_dir: PathBuf,
    cancel: CancellationToken,
    gate: Arc<Semaphore>,
    backend: Arc<Mutex<Box<dyn DynBackend>>>,
}

impl RunningServer {
    fn retire_if_idle(&self) -> bool {
        let Ok(_permit) = self.gate.try_acquire() else {
            return false;
        };
        self.gate.close();
        true
    }

    fn stop(self) {
        self.gate.close();
        self.cancel.cancel();
        if let Ok(mut guard) = self.backend.lock() {
            guard.close();
        }
    }
}

struct Inner {
    generation: u64,
    closing: usize,
    state: NativeFlintState,
    server: Option<RunningServer>,
    last_error: Option<String>,
}

impl Inner {
    fn take_server(&mut self) -> Option<RunningServer> {
        let server = self.server.take()?;
        self.closing += 1;
        Some(server)
    }
}

type LocalHttpServer = (
    SocketAddr,
    String,
    CancellationToken,
    Arc<Mutex<Box<dyn DynBackend>>>,
    Arc<Semaphore>,
);

#[path = "glimmer_session.rs"]
mod glimmer_session;

#[derive(Clone, Copy, Serialize)]
pub(crate) struct NativeGlimmerProgress {
    model: NativeModelKind,
    phase: &'static str,
    current: u32,
    total: u32,
}
type GlimmerProgressSlot = Arc<Mutex<Option<NativeGlimmerProgress>>>;

pub struct FlintManager {
    // Reading counters must never contend with the backend's inference lock.
    glimmer_progress: GlimmerProgressSlot,
    data_dir: PathBuf,
    registry: Arc<HarnessRegistry>,
    hardware: FlintHardware,
    inner: Mutex<Inner>,
    /// The in-app weights downloads; `None` where none are offered.
    downloader: Option<Arc<ModelDownloader>>,
}

fn validate_expected_checkpoint(dir: &Path, expected: NativeModelKind) -> (bool, Option<String>) {
    match validate_checkpoint_dir(dir) {
        Ok(cfg) if cfg.model_kind == expected => (true, None),
        Ok(cfg) => (
            false,
            Some(format!(
                "{} holds {} weights, not {}. Choose a folder of {} weights or switch the model.",
                dir.display(),
                cfg.model_kind.label(),
                expected.label(),
                expected.label()
            )),
        ),
        Err(hint) => (false, Some(hint)),
    }
}

fn external_nanoattention() -> bool {
    std::env::var_os("GRAFF_NANOATTENTION_URL").is_some()
        || std::env::var_os("NANOATTENTION_API_KEY").is_some()
}

impl FlintManager {
    /// Graff caches its single-model catalog across loopback server restarts.
    /// Read the current server after discovery, without probing checkpoints or
    /// taking the inference lock. Explicit process overrides own their catalog.
    pub(crate) fn reconcile_graff_models(&self, models: &mut Vec<harness_proto::Model>) {
        if external_nanoattention() {
            return;
        }
        let guard = self.inner.lock().unwrap_or_else(|p| p.into_inner());
        let Some(server) = &guard.server else { return };
        let (kind, context) = (server.model_kind, server.context);
        drop(guard);
        reconcile_nanoattention(models, kind, context);
    }

    fn glimmer_progress_slot(&self) -> GlimmerProgressSlot {
        self.glimmer_progress.clone()
    }

    pub(crate) fn glimmer_progress(&self) -> Option<NativeGlimmerProgress> {
        *self
            .glimmer_progress
            .lock()
            .unwrap_or_else(|p| p.into_inner())
    }

    /// The app's manager: this Mac's hardware, and the shipped downloads
    /// over HTTPS into `~/.harness/models`.
    pub fn new(data_dir: PathBuf, registry: Arc<HarnessRegistry>) -> Self {
        let downloader = Arc::new(ModelDownloader::new(
            default_models_root(&data_dir),
            shipped_manifests(),
            Arc::new(HttpTransport::default()),
            Arc::new(VolumeProbe),
        ));
        Self::with_model_downloader(data_dir, registry, probe_host_hardware(), downloader)
    }

    pub fn with_hardware(
        data_dir: PathBuf,
        registry: Arc<HarnessRegistry>,
        hardware: FlintHardware,
    ) -> Self {
        Self {
            data_dir,
            registry,
            hardware,
            glimmer_progress: Arc::default(),
            inner: Mutex::new(Inner {
                generation: 0,
                closing: 0,
                state: NativeFlintState::Stopped,
                server: None,
                last_error: None,
            }),
            downloader: None,
        }
    }

    /// As `with_hardware`, with the downloader `status` reports and the
    /// download requests drive.
    pub fn with_model_downloader(
        data_dir: PathBuf,
        registry: Arc<HarnessRegistry>,
        hardware: FlintHardware,
        downloader: Arc<ModelDownloader>,
    ) -> Self {
        // A finished download becomes its model's weights folder, so the
        // card and the server use it. The selected model stays as it is.
        let saved_to = registry.clone();
        downloader.set_observer(Arc::new(move |download: &ModelDownloadStatus| {
            if download.state == DownloadState::Complete
                && let Some(kind) = NativeModelKind::parse(&download.model)
            {
                saved_to.set_native_checkpoint_dir(kind, download.destination.clone());
            }
        }));
        let mut manager = Self::with_hardware(data_dir, registry, hardware);
        manager.downloader = Some(downloader);
        manager
    }

    /// The downloader, if `kind` downloads in the app; else where its
    /// weights come from instead.
    fn downloader_for(&self, kind: NativeModelKind) -> Result<&Arc<ModelDownloader>, String> {
        self.downloader
            .as_ref()
            .filter(|downloader| downloader.status(kind.as_str()).is_some())
            .ok_or_else(|| {
                format!(
                    "{} has no in-app download. Get its weights from {}.",
                    kind.label(),
                    kind.download_page()
                )
            })
    }

    /// Starts, resumes or retries `kind`'s in-app download.
    pub fn start_model_download(&self, kind: NativeModelKind) -> Result<NativeFlintStatus, String> {
        self.downloader_for(kind)?.start(kind.as_str())?;
        Ok(self.status())
    }

    /// Pauses `kind`'s in-app download.
    pub fn pause_model_download(&self, kind: NativeModelKind) -> Result<NativeFlintStatus, String> {
        self.downloader_for(kind)?.pause(kind.as_str())?;
        Ok(self.status())
    }

    /// Cancels `kind`'s in-app download.
    pub fn cancel_model_download(
        &self,
        kind: NativeModelKind,
    ) -> Result<NativeFlintStatus, String> {
        self.downloader_for(kind)?.cancel(kind.as_str())?;
        Ok(self.status())
    }

    pub fn status(&self) -> NativeFlintStatus {
        let saved_flint_dir = self.registry.native_flint_checkpoint_dir();
        let saved_inkling_dir = self.registry.native_inkling_checkpoint_dir();
        let saved_qwen4_dir = self.registry.native_qwen4_checkpoint_dir();
        let saved_glimmer_dir = self.registry.native_glimmer_checkpoint_dir();
        let saved_glimmer_int8_dir = self.registry.native_glimmer_int8_checkpoint_dir();
        let saved_spark_dir = self.registry.native_spark_checkpoint_dir();
        let saved_kind = self
            .registry
            .native_model_kind()
            .unwrap_or(NativeModelKind::Flint);
        let saved_ctx = self.registry.native_flint_context();
        let flint_binary = resolve_flint_binary(&self.data_dir);
        let nano_binary = resolve_nano_binary(&self.data_dir);
        let glimmer_binary = resolve_glimmer_binary(&self.data_dir);
        let spark_binary = resolve_spark_binary(&self.data_dir);

        let guard = self.inner.lock().unwrap_or_else(|p| p.into_inner());
        let (state, active_kind, running_ctx, running_dir, endpoint_url, error) =
            match &guard.server {
                Some(srv) => (
                    NativeFlintState::Running,
                    srv.model_kind,
                    Some(srv.context),
                    Some(srv.checkpoint_dir.clone()),
                    Some(format!("http://{}/v1/chat/completions", srv.addr)),
                    None,
                ),
                None => (
                    guard.state,
                    saved_kind,
                    None,
                    None,
                    None,
                    guard.last_error.clone(),
                ),
            };
        drop(guard);

        let flint_dir = match (&running_dir, active_kind) {
            (Some(dir), NativeModelKind::Flint) => dir.clone(),
            _ => discover_default_checkpoint_for(
                NativeModelKind::Flint,
                saved_flint_dir.as_deref(),
                &self.data_dir,
            ),
        };
        let inkling_dir = match (&running_dir, active_kind) {
            (Some(dir), NativeModelKind::Inkling) => dir.clone(),
            _ => discover_default_checkpoint_for(
                NativeModelKind::Inkling,
                saved_inkling_dir.as_deref(),
                &self.data_dir,
            ),
        };
        let qwen4_dir = match (&running_dir, active_kind) {
            (Some(dir), NativeModelKind::Qwen4) => dir.clone(),
            _ => discover_default_checkpoint_for(
                NativeModelKind::Qwen4,
                saved_qwen4_dir.as_deref(),
                &self.data_dir,
            ),
        };
        let glimmer_dir = match (&running_dir, active_kind) {
            (Some(dir), NativeModelKind::Glimmer) => dir.clone(),
            _ => discover_default_checkpoint_for(
                NativeModelKind::Glimmer,
                saved_glimmer_dir.as_deref(),
                &self.data_dir,
            ),
        };
        let glimmer_int8_dir = match (&running_dir, active_kind) {
            (Some(dir), NativeModelKind::GlimmerInt8) => dir.clone(),
            _ => discover_default_checkpoint_for(
                NativeModelKind::GlimmerInt8,
                saved_glimmer_int8_dir.as_deref(),
                &self.data_dir,
            ),
        };
        let spark_dir = match (&running_dir, active_kind) {
            (Some(dir), NativeModelKind::Spark) => dir.clone(),
            _ => discover_default_checkpoint_for(
                NativeModelKind::Spark,
                saved_spark_dir.as_deref(),
                &self.data_dir,
            ),
        };

        let (flint_checkpoint_valid, flint_checkpoint_hint) =
            validate_expected_checkpoint(&flint_dir, NativeModelKind::Flint);
        let (inkling_checkpoint_valid, inkling_checkpoint_hint) =
            validate_expected_checkpoint(&inkling_dir, NativeModelKind::Inkling);
        let (qwen4_checkpoint_valid, qwen4_checkpoint_hint) =
            validate_expected_checkpoint(&qwen4_dir, NativeModelKind::Qwen4);
        let qwen4_draft_detected =
            qwen4_checkpoint_valid && detect_qwen4_draft_dir(&qwen4_dir).is_some();
        let (glimmer_checkpoint_valid, glimmer_checkpoint_hint) =
            validate_expected_checkpoint(&glimmer_dir, NativeModelKind::Glimmer);
        let glimmer_draft_detected =
            glimmer_checkpoint_valid && detect_glimmer_draft_dir(&glimmer_dir).is_some();
        let (glimmer_int8_checkpoint_valid, glimmer_int8_checkpoint_hint) =
            validate_expected_checkpoint(&glimmer_int8_dir, NativeModelKind::GlimmerInt8);
        let glimmer_int8_draft_detected =
            glimmer_int8_checkpoint_valid && detect_glimmer_draft_dir(&glimmer_int8_dir).is_some();
        let (spark_checkpoint_valid, spark_checkpoint_hint) =
            validate_expected_checkpoint(&spark_dir, NativeModelKind::Spark);
        let spark_draft_detected =
            spark_checkpoint_valid && detect_spark_draft_dir(&spark_dir).is_some();

        let (binary, active_dir, checkpoint_valid, checkpoint_hint) = match active_kind {
            NativeModelKind::Flint => (
                flint_binary.clone(),
                flint_dir.clone(),
                flint_checkpoint_valid,
                flint_checkpoint_hint.clone(),
            ),
            NativeModelKind::Inkling => (
                nano_binary.clone(),
                inkling_dir.clone(),
                inkling_checkpoint_valid,
                inkling_checkpoint_hint.clone(),
            ),
            NativeModelKind::Qwen4 => (
                nano_binary.clone(),
                qwen4_dir.clone(),
                qwen4_checkpoint_valid,
                qwen4_checkpoint_hint.clone(),
            ),
            NativeModelKind::Glimmer => (
                glimmer_binary.clone(),
                glimmer_dir.clone(),
                glimmer_checkpoint_valid,
                glimmer_checkpoint_hint.clone(),
            ),
            NativeModelKind::GlimmerInt8 => (
                glimmer_binary.clone(),
                glimmer_int8_dir.clone(),
                glimmer_int8_checkpoint_valid,
                glimmer_int8_checkpoint_hint.clone(),
            ),
            NativeModelKind::Spark => (
                spark_binary.clone(),
                spark_dir.clone(),
                spark_checkpoint_valid,
                spark_checkpoint_hint.clone(),
            ),
        };
        let checkpoint_bytes = checkpoint_safetensors_bytes(&active_dir);
        let assessment = self.assessment_for(active_kind, checkpoint_bytes);
        let active_ctx =
            running_ctx.unwrap_or_else(|| clamp_context_for_assessment(&assessment, saved_ctx));
        let footprint_ctx = if active_ctx > 0 {
            active_ctx
        } else if assessment.recommended_context > 0 {
            assessment.recommended_context
        } else {
            8_192
        };
        let footprint =
            estimated_footprint_gb_for_checkpoint(active_kind, footprint_ctx, checkpoint_bytes);

        NativeFlintStatus {
            platform_supported: assessment.platform_supported,
            external_override: external_nanoattention(),
            ram_supported: assessment.ram_supported,
            ram_tier: assessment.tier,
            total_ram_gb: assessment.total_ram_gb,
            total_ram_bytes: self.hardware.total_ram_bytes,
            metal_budget_gb: assessment.metal_budget_gb,
            min_ram_gb: assessment.min_ram_gb,
            recommended_context: assessment.recommended_context,
            max_context: assessment.max_context,
            estimated_footprint_gb: footprint,
            model_kind: active_kind,
            model_id: active_kind.model_id().to_string(),
            binary_available: binary.is_some(),
            binary_path: binary.map(|p| p.display().to_string()),
            flint_binary_available: flint_binary.is_some(),
            nano_binary_available: nano_binary.is_some(),
            glimmer_binary_available: glimmer_binary.is_some(),
            spark_binary_available: spark_binary.is_some(),
            checkpoint_dir: active_dir.display().to_string(),
            checkpoint_valid,
            checkpoint_hint,
            checkpoint_bytes: checkpoint_bytes.unwrap_or(0),
            flint_checkpoint_dir: flint_dir.display().to_string(),
            flint_checkpoint_valid,
            flint_checkpoint_hint,
            inkling_checkpoint_dir: inkling_dir.display().to_string(),
            inkling_checkpoint_valid,
            inkling_checkpoint_hint,
            qwen4_checkpoint_dir: qwen4_dir.display().to_string(),
            qwen4_checkpoint_valid,
            qwen4_checkpoint_hint,
            qwen4_draft_detected,
            glimmer_checkpoint_dir: glimmer_dir.display().to_string(),
            glimmer_checkpoint_valid,
            glimmer_checkpoint_hint,
            glimmer_draft_detected,
            glimmer_int8_checkpoint_dir: glimmer_int8_dir.display().to_string(),
            glimmer_int8_checkpoint_valid,
            glimmer_int8_checkpoint_hint,
            glimmer_int8_draft_detected,
            spark_checkpoint_dir: spark_dir.display().to_string(),
            spark_checkpoint_valid,
            spark_checkpoint_hint,
            spark_draft_detected,
            downloads: self
                .downloader
                .as_ref()
                .map(|downloader| downloader.statuses())
                .unwrap_or_default(),
            state,
            context: active_ctx,
            endpoint_url,
            error,
        }
    }

    pub async fn start(&self, params: StartNativeFlintParams) -> Result<NativeFlintStatus, String> {
        self.start_inner(params, None).await
    }

    /// A picker click may reuse a server or replace an idle one. Unlike a
    /// Settings restart, it must never interrupt an already admitted request.
    pub async fn ensure_model(&self, kind: NativeModelKind) -> Result<NativeFlintStatus, String> {
        if external_nanoattention() {
            return Err(
                "This Mac uses a custom NanoAttention provider. Choose one of its models.".into(),
            );
        }
        let generation = {
            let guard = self.inner.lock().unwrap_or_else(|p| p.into_inner());
            if guard.closing != 0 || guard.state == NativeFlintState::Starting {
                return Err("A local model is starting or stopping. Try again in a moment.".into());
            }
            if let Some(server) = &guard.server {
                if server.model_kind == kind {
                    drop(guard);
                    return Ok(self.status());
                }
                if server.gate.available_permits() == 0 {
                    return Err(MODEL_BUSY.into());
                }
            }
            guard.generation
        };
        self.start_inner(
            StartNativeFlintParams {
                model_kind: Some(kind),
                ..Default::default()
            },
            Some(generation),
        )
        .await
    }

    async fn start_inner(
        &self,
        params: StartNativeFlintParams,
        ensure_generation: Option<u64>,
    ) -> Result<NativeFlintStatus, String> {
        let requested_kind = params
            .model_kind
            .or_else(|| self.registry.native_model_kind())
            .unwrap_or(NativeModelKind::Flint);
        if !self.hardware.macos_arm64 {
            let pre = self.assessment_for(requested_kind, None);
            validate_context_for_model_assessment(&pre, requested_kind, 8_192, None)?;
        }
        let saved_dir = match requested_kind {
            NativeModelKind::Flint => self.registry.native_flint_checkpoint_dir(),
            NativeModelKind::Inkling => self.registry.native_inkling_checkpoint_dir(),
            NativeModelKind::Qwen4 => self.registry.native_qwen4_checkpoint_dir(),
            NativeModelKind::Glimmer => self.registry.native_glimmer_checkpoint_dir(),
            NativeModelKind::GlimmerInt8 => self.registry.native_glimmer_int8_checkpoint_dir(),
            NativeModelKind::Spark => self.registry.native_spark_checkpoint_dir(),
        };

        let checkpoint_dir = match params
            .checkpoint_dir
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            Some(dir) => crate::flint_policy::expand_tilde(dir),
            None => discover_default_checkpoint_for(
                requested_kind,
                saved_dir.as_deref(),
                &self.data_dir,
            ),
        };
        let checkpoint_cfg = match validate_checkpoint_dir(&checkpoint_dir) {
            Ok(cfg) => cfg,
            Err(ckpt_err) => {
                // If the checkpoint is not present yet, still surface a clear RAM
                // error first when the host cannot run the requested model at all.
                let pre = self.assessment_for(requested_kind, None);
                if !pre.ram_supported {
                    validate_context_for_model_assessment(&pre, requested_kind, 8_192, None)?;
                }
                return Err(ckpt_err);
            }
        };
        if let Some(explicit) = params.model_kind
            && explicit != checkpoint_cfg.model_kind
        {
            return Err(format!(
                "{} holds {} weights, not {}. Choose a folder of {} weights or switch the model to {}.",
                checkpoint_dir.display(),
                checkpoint_cfg.model_kind.label(),
                explicit.label(),
                explicit.label(),
                checkpoint_cfg.model_kind.label()
            ));
        }
        let effective_kind = checkpoint_cfg.model_kind;
        let checkpoint_bytes = checkpoint_safetensors_bytes(&checkpoint_dir);
        let assessment = self.assessment_for(effective_kind, checkpoint_bytes);
        let requested_ctx = match params.context {
            Some(explicit) => explicit,
            None => clamp_context_for_assessment(&assessment, self.registry.native_flint_context()),
        };
        let requested_ctx = if ensure_generation.is_some() {
            crate::flint_policy::CONTEXT_PRESETS
                .into_iter()
                .rev()
                .find(|&size| {
                    size <= requested_ctx && size <= checkpoint_cfg.max_position_embeddings
                })
                .unwrap_or(requested_ctx)
        } else {
            requested_ctx
        };
        let context = validate_context_for_model_assessment(
            &assessment,
            effective_kind,
            requested_ctx,
            checkpoint_bytes,
        )?;
        if context > checkpoint_cfg.max_position_embeddings {
            return Err(format!(
                "Requested context {context} exceeds checkpoint max_position_embeddings ({}).",
                checkpoint_cfg.max_position_embeddings
            ));
        }

        let binary = resolve_runtime_binary(effective_kind, &self.data_dir).ok_or_else(|| {
            match effective_kind {
                NativeModelKind::Flint => {
                    "Native Flint runtime (`flint`) was not found in this app bundle or PATH (set FLINT_BINARY).".to_string()
                }
                NativeModelKind::Inkling => {
                    "Native Inkling runtime (`nano`) was not found in this app bundle or beside `flint` (set NANO_BINARY).".to_string()
                }
                NativeModelKind::Qwen4 => {
                    "Native Qwen4 runtime (`nano`) was not found in this app bundle or beside `flint` (set NANO_BINARY).".to_string()
                }
                NativeModelKind::Glimmer | NativeModelKind::GlimmerInt8 => {
                    "Native Glimmer runtime (`nano-glimmer`) was not found in this app bundle or PATH (set NANO_GLIMMER_BIN).".to_string()
                }
                NativeModelKind::Spark => {
                    "Native Muse-Spark runtime (`nano-spark`) was not found in this app bundle or PATH (set NANO_SPARK_BIN).".to_string()
                }
            }
        })?;

        let draft_dir = match effective_kind {
            NativeModelKind::Qwen4 => detect_qwen4_draft_dir(&checkpoint_dir),
            NativeModelKind::Glimmer | NativeModelKind::GlimmerInt8 => {
                detect_glimmer_draft_dir(&checkpoint_dir)
            }
            NativeModelKind::Spark => detect_spark_draft_dir(&checkpoint_dir),
            NativeModelKind::Flint | NativeModelKind::Inkling => None,
        };
        let shaders_dir = if matches!(
            effective_kind,
            NativeModelKind::Glimmer | NativeModelKind::GlimmerInt8
        ) {
            resolve_glimmer_shaders(&binary, &self.data_dir)
        } else {
            None
        };

        // Explicit restarts retire the old worker immediately. Picker requests
        // prepare the lazy backend first, keeping the current model available
        // if the new tokenizer is invalid or loopback setup fails.
        let save_prefs = || {
            self.registry.set_native_model_prefs(
                effective_kind,
                Some(checkpoint_dir.display().to_string()),
                Some(context),
            )
        };
        let start_gen = if let Some(generation) = ensure_generation {
            generation
        } else {
            let (generation, previous) = {
                let mut guard = self.inner.lock().unwrap_or_else(|p| p.into_inner());
                save_prefs();
                guard.generation = guard.generation.wrapping_add(1);
                guard.state = NativeFlintState::Starting;
                guard.last_error = None;
                if guard.server.is_some() {
                    self.registry.set_graff_native_flint(None);
                }
                (guard.generation, guard.take_server())
            };
            self.close_previous(previous);
            generation
        };

        match start_native_backend(
            binary,
            checkpoint_dir.clone(),
            checkpoint_cfg,
            context,
            self.hardware.total_ram_bytes,
            self.glimmer_progress_slot(),
            draft_dir,
            shaders_dir,
        )
        .await
        {
            Ok((addr, api_key, cancel, backend, gate)) => {
                let server = RunningServer {
                    addr,
                    api_key: api_key.clone(),
                    model_kind: effective_kind,
                    context,
                    checkpoint_dir: checkpoint_dir.clone(),
                    cancel,
                    backend,
                    gate,
                };
                let previous = {
                    let mut guard = self.inner.lock().unwrap_or_else(|p| p.into_inner());
                    if guard.generation != start_gen {
                        drop(guard);
                        server.stop();
                        return Err("Start was cancelled by a newer stop or start request.".into());
                    }
                    if ensure_generation.is_some() {
                        // An HTTP request could arrive while loading the tokenizer.
                        // Acquire and close atomically with respect to admission.
                        if let Some(old) = &guard.server
                            && !old.retire_if_idle()
                        {
                            drop(guard);
                            server.stop();
                            return Err(MODEL_BUSY.into());
                        }
                        guard.generation = guard.generation.wrapping_add(1);
                        save_prefs();
                    }
                    let previous = guard.take_server();
                    guard.server = Some(server);
                    guard.state = NativeFlintState::Running;
                    guard.last_error = None;
                    self.registry.set_graff_native_flint(Some(NativeFlintEnv {
                        url: format!("http://{addr}/v1/chat/completions"),
                        api_key,
                        context,
                    }));
                    previous
                };
                self.close_previous(previous);
                Ok(self.status())
            }
            Err(err) => {
                let mut guard = self.inner.lock().unwrap_or_else(|p| p.into_inner());
                if ensure_generation.is_none() && guard.generation == start_gen {
                    guard.state = NativeFlintState::Error;
                    guard.last_error = Some(err.clone());
                }
                Err(err)
            }
        }
    }

    fn close_previous(&self, previous: Option<RunningServer>) {
        if let Some(prev) = previous {
            prev.stop();
            self.inner.lock().unwrap_or_else(|p| p.into_inner()).closing -= 1;
        }
    }

    pub fn stop(&self) -> NativeFlintStatus {
        let previous = {
            let mut guard = self.inner.lock().unwrap_or_else(|p| p.into_inner());
            guard.generation = guard.generation.wrapping_add(1);
            guard.state = NativeFlintState::Stopped;
            guard.last_error = None;
            self.registry.set_graff_native_flint(None);
            guard.take_server()
        };
        self.close_previous(previous);
        self.status()
    }

    pub fn assessment_for(
        &self,
        kind: NativeModelKind,
        checkpoint_bytes: Option<u64>,
    ) -> FlintRamAssessment {
        assess_hardware_for_model(self.hardware, kind, checkpoint_bytes)
    }

    pub fn assessment(&self) -> FlintRamAssessment {
        self.assessment_for(NativeModelKind::Flint, None)
    }
}

/// The managed endpoint serves exactly one model. Keep the provider's place
/// in Graff's order and prefer its exact model metadata over an older row.
fn reconcile_nanoattention(
    models: &mut Vec<harness_proto::Model>,
    kind: NativeModelKind,
    context: u32,
) {
    let native = |m: &harness_proto::Model| m.id.starts_with("nanoattention/");
    let slot = models.iter().position(native).unwrap_or(models.len());
    let id = format!("nanoattention/{}", kind.model_id());
    let mut active = if let Some(i) = models.iter().position(|m| m.id == id) {
        models.remove(i)
    } else {
        // Graff advertises one effort ladder for the whole local provider.
        // Do not invent capabilities when the first listing has no local row.
        let provider = models.get(slot);
        harness_proto::Model {
            id,
            label: kind.model_id().to_owned(),
            description: None,
            reasoning_levels: provider
                .map(|m| m.reasoning_levels.clone())
                .unwrap_or_default(),
            options: provider.map(|m| m.options.clone()).unwrap_or_default(),
            maker: None,
            billing: None,
            context: None,
        }
    };
    active.billing = Some("local".into());
    active.context = Some(context.into());
    active.description = Some(format!(
        "nanoattention · {} context",
        harness_proto::context_label(context.into())
    ));
    models.retain(|m| !native(m));
    models.insert(slot, active);
}

impl Drop for FlintManager {
    fn drop(&mut self) {
        self.stop();
    }
}

fn generate_ephemeral_api_key() -> String {
    let mut bytes = [0u8; 32];
    OsRng.fill_bytes(&mut bytes);
    const HEX: &[u8; 16] = b"0123456789abcdef";
    let mut out = String::with_capacity(64);
    for b in bytes {
        out.push(HEX[(b >> 4) as usize] as char);
        out.push(HEX[(b & 0xf) as usize] as char);
    }
    out
}

#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
enum NativeTokenizer {
    #[cfg(fire_native)]
    Fire(crate::fire_tokenizer::FireTokenizer),
    #[cfg(feature = "hf-tokenizers")]
    Hf(Box<tokenizers::Tokenizer>),
}

#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
impl NativeTokenizer {
    fn load(kind: NativeModelKind, bytes: &[u8]) -> Result<Self, String> {
        #[cfg(fire_native)]
        if kind == NativeModelKind::Qwen4 {
            match crate::fire_tokenizer::FireTokenizer::from_bytes(bytes) {
                Ok(fire) => return Ok(Self::Fire(fire)),
                #[cfg(not(feature = "hf-tokenizers"))]
                Err(e) => return Err(e),
                #[cfg(feature = "hf-tokenizers")]
                Err(_) => {} // Non-standard checkpoint: use the general tokenizer below.
            }
        }
        #[cfg(not(fire_native))]
        let _ = kind;
        #[cfg(feature = "hf-tokenizers")]
        return tokenizers::Tokenizer::from_bytes(bytes)
            .map(|inner| Self::Hf(Box::new(inner)))
            .map_err(|e| e.to_string());
        #[cfg(not(feature = "hf-tokenizers"))]
        Err("this model requires a build with hf-tokenizers".into())
    }
}

#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
impl FlintTokenizer for NativeTokenizer {
    fn encode(&self, text: &str) -> Result<Vec<u32>, String> {
        match *self {
            #[cfg(fire_native)]
            Self::Fire(ref fire) => fire.encode(text),
            #[cfg(feature = "hf-tokenizers")]
            Self::Hf(ref hf) => hf
                .encode(text, false)
                .map(|enc| enc.get_ids().to_vec())
                .map_err(|e| e.to_string()),
        }
    }

    fn decode(&self, ids: &[u32]) -> Result<String, String> {
        match *self {
            #[cfg(fire_native)]
            Self::Fire(ref fire) => fire.decode(ids),
            #[cfg(feature = "hf-tokenizers")]
            Self::Hf(ref hf) => hf.decode(ids, false).map_err(|e| e.to_string()),
        }
    }
}

struct ChildFlintWorker {
    child: Child,
    stdin: Option<ChildStdin>,
    stdout: BufReader<ChildStdout>,
}

fn session_args(
    checkpoint_dir: &Path,
    context: u32,
    model_kind: NativeModelKind,
    draft_dir: Option<&Path>,
    total_ram_bytes: u64,
) -> Vec<std::ffi::OsString> {
    let mut args = vec![
        std::ffi::OsString::from("session"),
        checkpoint_dir.as_os_str().to_os_string(),
        std::ffi::OsString::from("--context"),
        std::ffi::OsString::from(context.to_string()),
    ];
    match model_kind {
        NativeModelKind::Flint => {
            // nanoattention v0.3.95 restricts MLX attention at 16K and above
            // to M3 Ultra with GQA8. Standard staged attention works across Macs.
            let mlx_attention = if context < 16_384 { "1" } else { "0" };
            args.push("--mlx-attention".into());
            args.push(mlx_attention.into());
            args.push("--staged-row-tile".into());
            args.push("2".into());
        }
        NativeModelKind::Inkling => {
            // Inkling's 4096-token prefill can exhaust Metal memory on a 48 GiB
            // Mac. Keep the default when the host memory probe returns zero.
            let small_batch = (1..=48 * crate::flint_policy::GIB).contains(&total_ram_bytes);
            for &knob in INKLING_KNOBS {
                let value = if small_batch && knob.starts_with("batch=") {
                    "batch=512"
                } else {
                    knob
                };
                args.push("--knob".into());
                args.push(value.into());
            }
        }
        NativeModelKind::Qwen4 => {
            args.push("--knobs".into());
            args.push("qwen4".into());
            if let Some(draft) = draft_dir {
                args.push("--draft".into());
                args.push(draft.as_os_str().to_os_string());
            }
        }
        NativeModelKind::Glimmer | NativeModelKind::GlimmerInt8 => {}
        NativeModelKind::Spark => {
            if let Some(draft) = draft_dir {
                args.push("--draft".into());
                args.push(draft.as_os_str().to_os_string());
            }
        }
    }
    args
}

#[derive(Debug, Default, PartialEq)]
struct ParsedGlimmerOutput {
    tokens: Vec<u32>,
    prefill_seconds: f64,
    decode_seconds: f64,
    metal_alloc_bytes: u64,
    vram_bytes: u64,
}

fn glimmer_session_args(
    checkpoint_dir: &Path,
    shaders_dir: Option<&Path>,
    draft_dir: Option<&Path>,
    prefix_cache_dir: &Path,
    context: u32,
    disable_ane: bool,
) -> Vec<std::ffi::OsString> {
    let mut args = vec![
        std::ffi::OsString::from("--model"),
        checkpoint_dir.as_os_str().to_os_string(),
        std::ffi::OsString::from("--raw"),
        std::ffi::OsString::from("--session"),
        std::ffi::OsString::from("--max-ctx"),
        std::ffi::OsString::from(context.to_string()),
        std::ffi::OsString::from("--prefix-cache"),
        prefix_cache_dir.as_os_str().to_os_string(),
    ];
    if let Some(shaders) = shaders_dir {
        args.push("--shaders".into());
        args.push(shaders.as_os_str().to_os_string());
    }
    if let Some(draft) = draft_dir {
        args.push("--draft".into());
        args.push(draft.as_os_str().to_os_string());
        args.push("--draft-tree".into());
    }
    if disable_ane {
        args.push("--disable-ane".into());
    }
    args
}

fn parse_glimmer_output(stdout: &str, stderr: &str) -> Result<ParsedGlimmerOutput, String> {
    let gen_line = stdout
        .lines()
        .find_map(|line| line.strip_prefix("GEN_TOKENS "))
        .ok_or_else(|| {
            let err_tail = stderr
                .lines()
                .rev()
                .take(4)
                .collect::<Vec<_>>()
                .into_iter()
                .rev()
                .collect::<Vec<_>>()
                .join(" | ");
            format!("nano-glimmer did not emit GEN_TOKENS ({err_tail})")
        })?;
    let mut tokens = Vec::new();
    for raw in gen_line.trim().split(',') {
        let piece = raw.trim();
        let id = piece
            .parse::<u32>()
            .map_err(|e| format!("invalid nano-glimmer token id {piece:?}: {e}"))?;
        tokens.push(id);
    }

    let mut parsed = ParsedGlimmerOutput {
        tokens,
        ..Default::default()
    };
    if let Some(stats_line) = stderr.lines().rev().find(|l| l.starts_with("STATS ")) {
        for field in stats_line.split_whitespace().skip(1) {
            let Some((k, v)) = field.split_once('=') else {
                continue;
            };
            match k {
                "prefill_ms" => {
                    if let Ok(ms) = v.parse::<f64>() {
                        parsed.prefill_seconds = ms / 1000.0;
                    }
                }
                "decode_ms" => {
                    if let Ok(ms) = v.parse::<f64>() {
                        parsed.decode_seconds = ms / 1000.0;
                    }
                }
                "metal_alloc_mib" => {
                    if let Ok(mib) = v.parse::<u64>() {
                        parsed.metal_alloc_bytes = mib.saturating_mul(1024 * 1024);
                    }
                }
                "vram_mib" => {
                    if let Ok(mib) = v.parse::<u64>() {
                        parsed.vram_bytes = mib.saturating_mul(1024 * 1024);
                    }
                }
                _ => {}
            }
        }
    }
    Ok(parsed)
}

struct ChildGlimmerWorker {
    session: Option<glimmer_session::Session>,
    model: NativeModelKind,
    progress: GlimmerProgressSlot,
    cancel: CancellationToken,
    binary: PathBuf,
    checkpoint_dir: PathBuf,
    shaders_dir: Option<PathBuf>,
    draft_dir: Option<PathBuf>,
    context: u32,
    eos_ids: std::collections::HashSet<u32>,
    prefix_cache_dir: Option<tempfile::TempDir>,
    prefix_cache_override: Option<PathBuf>,
    accumulated_tokens: Vec<u32>,
}

impl ChildGlimmerWorker {
    #[allow(clippy::too_many_arguments)]
    fn new_with_progress(
        binary: PathBuf,
        checkpoint_dir: PathBuf,
        shaders_dir: Option<PathBuf>,
        draft_dir: Option<PathBuf>,
        context: u32,
        eos_ids: Vec<u32>,
        model: NativeModelKind,
        progress: GlimmerProgressSlot,
    ) -> Result<Self, String> {
        let prefix_cache_override = std::env::var_os("NANO_GLIMMER_PREFIX_CACHE")
            .map(PathBuf::from)
            .filter(|p| !p.as_os_str().is_empty());
        let prefix_cache_dir = if prefix_cache_override.is_none() {
            Some(
                tempfile::tempdir()
                    .map_err(|e| format!("could not create nano-glimmer prefix cache dir: {e}"))?,
            )
        } else {
            None
        };
        Ok(Self {
            binary,
            checkpoint_dir,
            shaders_dir,
            draft_dir,
            context,
            session: None,
            progress,
            model,
            cancel: CancellationToken::new(),
            eos_ids: eos_ids.into_iter().collect(),
            prefix_cache_dir,
            prefix_cache_override,
            accumulated_tokens: Vec::new(),
        })
    }

    fn generate(&mut self, budget: u32) -> Result<ParsedGlimmerOutput, String> {
        if self.cancel.is_cancelled() {
            return Err("Glimmer stopped".into());
        }
        if self.session.is_none() {
            *self.progress.lock().unwrap_or_else(|p| p.into_inner()) =
                Some(NativeGlimmerProgress {
                    model: self.model,
                    phase: "loading",
                    current: 0,
                    total: 0,
                });
            let enable_ane = std::env::var("NANO_GLIMMER_ANE")
                .ok()
                .is_some_and(|v| matches!(v.trim(), "1" | "true" | "TRUE" | "yes"));
            let mut cmd = Command::new(&self.binary);
            cmd.args(glimmer_session_args(
                &self.checkpoint_dir,
                self.shaders_dir.as_deref(),
                self.draft_dir.as_deref(),
                self.cache_dir(),
                self.context,
                !enable_ane,
            ));
            self.session = Some(glimmer_session::Session::open(cmd, &self.cancel)?);
        }
        self.session.as_ref().unwrap().generate(
            &self.accumulated_tokens,
            budget,
            self.model,
            &self.progress,
            &self.cancel,
        )
    }

    fn cache_dir(&self) -> &Path {
        if let Some(ref custom) = self.prefix_cache_override {
            custom.as_path()
        } else {
            self.prefix_cache_dir
                .as_ref()
                .expect("tempdir exists when no override is set")
                .path()
        }
    }
}

impl FlintWorker for ChildGlimmerWorker {
    fn request(&mut self, req: &WorkerRequest) -> Result<WorkerResponse, String> {
        if req.reset {
            self.accumulated_tokens.clear();
        }
        let cache_before = self.accumulated_tokens.len() as u32;
        self.accumulated_tokens.extend_from_slice(&req.tokens);

        if req.max_tokens == 0 {
            return Ok(WorkerResponse {
                id: req.id,
                tokens: Vec::new(),
                eos: false,
                cache_before,
                cache_after: self.accumulated_tokens.len() as u32,
                prefill_tokens: req.tokens.len(),
                decode_forward_tokens: 0,
                reused_prefix_tokens: cache_before,
                prefill_seconds: 0.0,
                decode_seconds: 0.0,
                kv_allocated_bytes: 0,
                kv_valid_bytes: 0,
                kv_storage: "bf16".into(),
            });
        }

        let result = self.generate(req.max_tokens);
        *self.progress.lock().unwrap_or_else(|p| p.into_inner()) = None;
        let parsed = match result {
            Ok(output) => output,
            Err(error) => {
                self.close(false);
                return Err(error);
            }
        };
        let eos = parsed
            .tokens
            .last()
            .is_some_and(|last| self.eos_ids.contains(last));
        self.accumulated_tokens.extend_from_slice(&parsed.tokens);
        Ok(WorkerResponse {
            id: req.id,
            tokens: parsed.tokens.clone(),
            eos,
            cache_before,
            cache_after: self.accumulated_tokens.len() as u32,
            prefill_tokens: req.tokens.len(),
            decode_forward_tokens: parsed.tokens.len(),
            reused_prefix_tokens: cache_before,
            prefill_seconds: parsed.prefill_seconds,
            decode_seconds: parsed.decode_seconds,
            kv_allocated_bytes: parsed.metal_alloc_bytes,
            kv_valid_bytes: parsed.vram_bytes,
            kv_storage: "bf16".into(),
        })
    }

    fn close(&mut self, graceful: bool) {
        if let Some(mut session) = self.session.take()
            && graceful
        {
            session.quit();
        }
        self.accumulated_tokens.clear();
    }
}

impl ChildFlintWorker {
    fn spawn(
        binary: &Path,
        checkpoint_dir: &Path,
        context: u32,
        model_kind: NativeModelKind,
        draft_dir: Option<&Path>,
        total_ram_bytes: u64,
    ) -> Result<Self, String> {
        let mut cmd = Command::new(binary);
        let args = session_args(
            checkpoint_dir,
            context,
            model_kind,
            draft_dir,
            total_ram_bytes,
        );
        cmd.args(args)
            .stdin(Stdio::piped())
            .stdout(Stdio::piped())
            .stderr(Stdio::null());
        let mut child = cmd
            .spawn()
            .map_err(|e| format!("could not spawn {}: {e}", binary.display()))?;
        let stdin = child
            .stdin
            .take()
            .ok_or_else(|| "flint child has no stdin".to_string())?;
        let stdout = child
            .stdout
            .take()
            .ok_or_else(|| "flint child has no stdout".to_string())?;
        Ok(Self {
            child,
            stdin: Some(stdin),
            stdout: BufReader::new(stdout),
        })
    }
}

impl FlintWorker for ChildFlintWorker {
    fn request(&mut self, req: &WorkerRequest) -> Result<WorkerResponse, String> {
        let stdin = self
            .stdin
            .as_mut()
            .ok_or_else(|| "flint stdin closed".to_string())?;
        #[cfg(fire_native)]
        let line = crate::fire_request::line(req).ok_or("failed encoding flint request")?;
        #[cfg(not(fire_native))]
        let line = {
            let mut line = serde_json::to_vec(req).map_err(|e| e.to_string())?;
            line.push(b'\n');
            line
        };
        stdin
            .write_all(&line)
            .and_then(|_| stdin.flush())
            .map_err(|e| format!("failed writing to flint session: {e}"))?;

        let mut resp_line = String::new();
        let n = self
            .stdout
            .read_line(&mut resp_line)
            .map_err(|e| format!("failed reading from flint session: {e}"))?;
        if n == 0 {
            return Err("flint session exited before replying".into());
        }
        serde_json::from_str::<WorkerResponse>(resp_line.trim())
            .map_err(|e| format!("invalid flint JSONL reply: {e}"))
    }

    fn close(&mut self, graceful: bool) {
        drop(self.stdin.take());
        if graceful {
            for _ in 0..20 {
                if matches!(self.child.try_wait(), Ok(Some(_))) {
                    return;
                }
                std::thread::sleep(Duration::from_millis(50));
            }
        }
        let _ = self.child.kill();
        let _ = self.child.wait();
    }
}

impl Drop for ChildFlintWorker {
    fn drop(&mut self) {
        self.close(false);
    }
}

#[cfg(all(target_os = "macos", target_arch = "aarch64"))]
#[allow(clippy::too_many_arguments)]
async fn start_native_backend(
    binary: PathBuf,
    checkpoint_dir: PathBuf,
    cfg: crate::flint_policy::CheckpointConfig,
    context: u32,
    total_ram_bytes: u64,
    progress: GlimmerProgressSlot,
    draft_dir: Option<PathBuf>,
    shaders_dir: Option<PathBuf>,
) -> Result<LocalHttpServer, String> {
    let tok_path = checkpoint_dir.join("tokenizer.json");
    let model_kind = cfg.model_kind;
    let tokenizer = tokio::task::spawn_blocking(move || {
        std::fs::read(&tok_path)
            .map_err(|e| e.to_string())
            .and_then(|bytes| NativeTokenizer::load(model_kind, &bytes))
            .map_err(|e| format!("failed to load {}: {e}", tok_path.display()))
    })
    .await
    .map_err(|e| format!("tokenizer load task failed: {e}"))??;

    let cancel = CancellationToken::new();
    let worker_binary = binary.clone();
    let worker_dir = checkpoint_dir.clone();
    let eos_ids = cfg.eos_token_ids.clone();
    let backend: Box<dyn DynBackend> = if matches!(
        model_kind,
        NativeModelKind::Glimmer | NativeModelKind::GlimmerInt8
    ) {
        let worker_cancel = cancel.clone();
        let worker_eos = eos_ids.clone();
        Box::new(FlintBackend::new_for_model(
            tokenizer,
            Box::new(move || {
                let mut worker = ChildGlimmerWorker::new_with_progress(
                    worker_binary.clone(),
                    worker_dir.clone(),
                    shaders_dir.clone(),
                    draft_dir.clone(),
                    context,
                    worker_eos.clone(),
                    model_kind,
                    progress.clone(),
                )?;
                worker.cancel = worker_cancel.clone();
                Ok(worker)
            }),
            model_kind,
            context,
            eos_ids,
            cfg.vocab_size,
        ))
    } else {
        Box::new(FlintBackend::new_for_model(
            tokenizer,
            Box::new(move || {
                ChildFlintWorker::spawn(
                    &worker_binary,
                    &worker_dir,
                    context,
                    model_kind,
                    draft_dir.as_deref(),
                    total_ram_bytes,
                )
            }),
            model_kind,
            context,
            eos_ids,
            cfg.vocab_size,
        ))
    };
    spawn_http_server(backend, cancel).await
}

#[cfg(not(all(target_os = "macos", target_arch = "aarch64")))]
#[allow(clippy::too_many_arguments)]
async fn start_native_backend(
    _binary: PathBuf,
    _checkpoint_dir: PathBuf,
    _cfg: crate::flint_policy::CheckpointConfig,
    _context: u32,
    _total_ram_bytes: u64,
    _progress: GlimmerProgressSlot,
    _draft_dir: Option<PathBuf>,
    _shaders_dir: Option<PathBuf>,
) -> Result<LocalHttpServer, String> {
    Err("Native Flint currently requires macOS on Apple Silicon (arm64).".into())
}

async fn spawn_http_server(
    backend: Box<dyn DynBackend>,
    cancel: CancellationToken,
) -> Result<LocalHttpServer, String> {
    let listener = TcpListener::bind(("127.0.0.1", 0))
        .await
        .map_err(|e| format!("could not bind Native Flint loopback port: {e}"))?;
    let addr = listener
        .local_addr()
        .map_err(|e| format!("could not read loopback address: {e}"))?;
    let api_key = generate_ephemeral_api_key();
    let shared_backend = Arc::new(Mutex::new(backend));
    let gate = Arc::new(Semaphore::new(1));

    let admission = gate.clone();
    let loop_cancel = cancel.clone();
    let loop_backend = shared_backend.clone();
    let loop_key = api_key.clone();
    tokio::spawn(async move {
        loop {
            tokio::select! {
                _ = loop_cancel.cancelled() => break,
                accepted = listener.accept() => {
                    let Ok((stream, _peer)) = accepted else { continue };
                    let backend = loop_backend.clone();
                    let gate = gate.clone();
                    let key = loop_key.clone();
                    tokio::spawn(async move {
                        let _ = handle_connection(stream, backend, gate, &key).await;
                    });
                }
            }
        }
    });

    Ok((addr, api_key, cancel, shared_backend, admission))
}

fn check_bearer(auth_header: Option<&str>, api_key: &str) -> bool {
    let expected = format!("Bearer {api_key}");
    let Some(actual) = auth_header else {
        return false;
    };
    actual.as_bytes().ct_eq(expected.as_bytes()).into()
}

async fn write_json(stream: &mut TcpStream, status: u16, body: &Value) -> std::io::Result<()> {
    let reason = match status {
        200 => "OK",
        400 => "Bad Request",
        401 => "Unauthorized",
        404 => "Not Found",
        413 => "Payload Too Large",
        429 => "Too Many Requests",
        502 => "Bad Gateway",
        _ => "Internal Server Error",
    };
    let payload = serde_json::to_vec(body).unwrap_or_else(|_| b"{}".to_vec());
    let header = format!(
        "HTTP/1.1 {status} {reason}\r\nContent-Type: application/json\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
        payload.len()
    );
    stream.write_all(header.as_bytes()).await?;
    stream.write_all(&payload).await?;
    stream.flush().await
}

async fn handle_connection(
    stream: TcpStream,
    backend: Arc<Mutex<Box<dyn DynBackend>>>,
    gate: Arc<Semaphore>,
    api_key: &str,
) -> std::io::Result<()> {
    let mut reader = TokioBufReader::new(stream);
    let mut req_line = String::new();
    let n = tokio::time::timeout(Duration::from_secs(15), reader.read_line(&mut req_line))
        .await
        .map_err(|_| std::io::Error::new(std::io::ErrorKind::TimedOut, "header timeout"))??;
    if n == 0 {
        return Ok(());
    }
    let mut parts = req_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let raw_path = parts.next().unwrap_or("");
    let path = raw_path.split('?').next().unwrap_or(raw_path);

    let mut total_hdr = req_line.len();
    let mut auth_header: Option<String> = None;
    let mut content_lengths: Vec<usize> = Vec::new();
    let mut has_transfer_encoding = false;

    loop {
        let mut line = String::new();
        let read = tokio::time::timeout(Duration::from_secs(15), reader.read_line(&mut line))
            .await
            .map_err(|_| std::io::Error::new(std::io::ErrorKind::TimedOut, "header timeout"))??;
        if read == 0 || line == "\r\n" || line == "\n" {
            break;
        }
        total_hdr += read;
        if total_hdr > MAX_HTTP_HEADER_BYTES {
            let mut s = reader.into_inner();
            return write_json(
                &mut s,
                413,
                &json!({"error": {"message": "headers too large"}}),
            )
            .await;
        }
        if let Some((k, v)) = line.split_once(':') {
            let key = k.trim().to_ascii_lowercase();
            let val = v.trim();
            match key.as_str() {
                "authorization" => auth_header = Some(val.to_string()),
                "transfer-encoding" => has_transfer_encoding = true,
                "content-length" => {
                    if let Ok(len) = val.parse::<usize>() {
                        content_lengths.push(len);
                    } else {
                        let mut s = reader.into_inner();
                        return write_json(
                            &mut s,
                            400,
                            &json!({"error": {"message": "invalid Content-Length"}}),
                        )
                        .await;
                    }
                }
                _ => {}
            }
        }
    }

    if method == "GET" {
        let (model_id, context) = {
            let guard = backend.lock().unwrap_or_else(|p| p.into_inner());
            (guard.model_id(), guard.context())
        };
        let mut s = reader.into_inner();
        return match path {
            "/health" => {
                write_json(
                    &mut s,
                    200,
                    &json!({"status": "listening", "model": model_id, "context_length": context}),
                )
                .await
            }
            "/v1/models" => {
                if !check_bearer(auth_header.as_deref(), api_key) {
                    write_json(&mut s, 401, &json!({"error": {"message": "unauthorized"}})).await
                } else {
                    write_json(
                        &mut s,
                        200,
                        &json!({
                            "object": "list",
                            "data": [{
                                "id": model_id,
                                "object": "model",
                                "owned_by": "nanoattention",
                                "context_length": context,
                            }]
                        }),
                    )
                    .await
                }
            }
            _ => {
                write_json(
                    &mut s,
                    404,
                    &json!({"error": {"message": "unknown endpoint"}}),
                )
                .await
            }
        };
    }

    if method != "POST" || path != "/v1/chat/completions" {
        let mut s = reader.into_inner();
        return write_json(
            &mut s,
            404,
            &json!({"error": {"message": "unknown endpoint"}}),
        )
        .await;
    }

    if !check_bearer(auth_header.as_deref(), api_key) {
        let mut s = reader.into_inner();
        return write_json(&mut s, 401, &json!({"error": {"message": "unauthorized"}})).await;
    }

    if has_transfer_encoding || content_lengths.len() != 1 {
        let mut s = reader.into_inner();
        return write_json(
            &mut s,
            400,
            &json!({"error": {"message": "one Content-Length is required"}}),
        )
        .await;
    }

    let length = content_lengths[0];
    if length == 0 || length > MAX_HTTP_BODY_BYTES {
        let mut s = reader.into_inner();
        return write_json(
            &mut s,
            413,
            &json!({"error": {"message": "request body exceeds limit"}}),
        )
        .await;
    }

    let mut body = vec![0u8; length];
    if reader.read_exact(&mut body).await.is_err() {
        let mut s = reader.into_inner();
        return write_json(
            &mut s,
            400,
            &json!({"error": {"message": "incomplete request body"}}),
        )
        .await;
    }
    let mut stream = reader.into_inner();

    let payload: Value = match serde_json::from_slice(&body) {
        Ok(v) => v,
        Err(_) => {
            return write_json(
                &mut stream,
                400,
                &json!({"error": {"message": "invalid JSON request"}}),
            )
            .await;
        }
    };

    let Ok(permit) = gate.try_acquire_owned() else {
        return write_json(
            &mut stream,
            429,
            &json!({"error": {"message": "one native sequence is already running", "type": "rate_limit_error"}}),
        )
        .await;
    };

    let (model_kind, context) = {
        let guard = backend.lock().unwrap_or_else(|p| p.into_inner());
        (guard.model_kind(), guard.context())
    };
    let max_output = DEFAULT_MAX_OUTPUT_TOKENS.min(context.saturating_sub(1).max(1));
    let validated = match validate_request_for_model(&payload, max_output, model_kind) {
        Ok(v) => v,
        Err(err) => {
            return write_json(
                &mut stream,
                err.status,
                &json!({"error": {"message": err.message, "type": "invalid_request_error"}}),
            )
            .await;
        }
    };

    if !validated.stream {
        let b = backend.clone();
        let req = validated;
        let result = tokio::task::spawn_blocking(move || {
            let mut guard = b.lock().unwrap_or_else(|p| p.into_inner());
            guard.complete(&req)
        })
        .await
        .map_err(|_| AdapterError::new(502, "native inference worker failed"))
        .and_then(|r| r);
        return match result {
            Ok(val) => write_json(&mut stream, 200, &val).await,
            Err(err) => {
                write_json(
                    &mut stream,
                    err.status,
                    &json!({"error": {"message": err.message, "type": if err.status < 500 { "invalid_request_error" } else { "server_error" }}}),
                )
                .await
            }
        };
    }

    let sse_head = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream\r\nCache-Control: no-cache\r\nConnection: close\r\n\r\n";
    stream.write_all(sse_head.as_bytes()).await?;
    stream.flush().await?;

    let include_usage = validated.include_usage;
    let b = backend.clone();
    // A disconnected SSE reader can leave blocking inference alive. Hold
    // admission until both inference and delivery have finished.
    let admission = Arc::new(permit);
    let worker_admission = admission.clone();
    let mut task = tokio::task::spawn_blocking(move || {
        let _permit = worker_admission;
        let mut guard = b.lock().unwrap_or_else(|p| p.into_inner());
        guard.complete(&validated)
    });

    let result = loop {
        tokio::select! {
            res = &mut task => {
                break res
                    .map_err(|_| AdapterError::new(502, "native inference worker failed"))
                    .and_then(|r| r);
            }
            _ = tokio::time::sleep(Duration::from_secs(5)) => {
                stream.write_all(b": native inference in progress\n\n").await?;
                stream.flush().await?;
            }
        }
    };

    match result {
        Ok(val) => {
            for event in sse_events(&val, include_usage) {
                let line = format!(
                    "data: {}\n\n",
                    serde_json::to_string(&event).unwrap_or_else(|_| "{}".into())
                );
                stream.write_all(line.as_bytes()).await?;
            }
        }
        Err(err) => {
            let line = format!(
                "data: {}\n\n",
                serde_json::to_string(&json!({"error": {"message": err.message}}))
                    .unwrap_or_else(|_| "{}".into())
            );
            stream.write_all(line.as_bytes()).await?;
        }
    }
    stream.write_all(b"data: [DONE]\n\n").await?;
    stream.flush().await
}

#[cfg(all(test, unix))]
#[path = "glimmer_resident_tests.rs"]
mod glimmer_resident_tests;

#[cfg(test)]
mod ensure_native_model_tests;
#[cfg(test)]
mod tests {
    use super::*;
    use crate::flint_policy::GIB;

    #[cfg(all(
        target_os = "macos",
        target_arch = "aarch64",
        feature = "hf-tokenizers"
    ))]
    #[test]
    fn nonstandard_tokenizers_keep_the_general_loader() {
        let bytes = br#"{"version":"1.0","model":{"type":"WordLevel","vocab":{"ok":0,"[UNK]":1},"unk_token":"[UNK]"}}"#;
        for kind in [
            NativeModelKind::Flint,
            NativeModelKind::Inkling,
            NativeModelKind::Qwen4,
        ] {
            let tokenizer = NativeTokenizer::load(kind, bytes).unwrap();
            assert_eq!(tokenizer.encode("ok").unwrap(), [0]);
            assert_eq!(tokenizer.decode(&[0]).unwrap(), "ok");
        }
    }

    struct ByteTok;
    impl FlintTokenizer for ByteTok {
        fn encode(&self, text: &str) -> Result<Vec<u32>, String> {
            let mut out = Vec::new();
            let mut rest = text;
            while !rest.is_empty() {
                if let Some(after) = rest.strip_prefix("<|end_of_text|>") {
                    out.push(255);
                    rest = after;
                } else {
                    out.push(rest.as_bytes()[0] as u32);
                    rest = &rest[1..];
                }
            }
            Ok(out)
        }
        fn decode(&self, ids: &[u32]) -> Result<String, String> {
            let mut out = String::new();
            let mut buf = Vec::new();
            for &id in ids {
                if id == 255 {
                    out.push_str(
                        &String::from_utf8(std::mem::take(&mut buf)).map_err(|e| e.to_string())?,
                    );
                    out.push_str("<|end_of_text|>");
                } else {
                    buf.push(id as u8);
                }
            }
            out.push_str(&String::from_utf8(buf).map_err(|e| e.to_string())?);
            Ok(out)
        }
    }

    struct SlowMockWorker {
        delay: Duration,
        cache_len: u32,
    }
    impl FlintWorker for SlowMockWorker {
        fn request(&mut self, req: &WorkerRequest) -> Result<WorkerResponse, String> {
            if !self.delay.is_zero() {
                std::thread::sleep(self.delay);
            }
            if req.reset {
                self.cache_len = 0;
            }
            let before = self.cache_len;
            let mut reply: Vec<u32> = b"ok".iter().map(|&b| b as u32).collect();
            reply.push(255);
            self.cache_len = before + (req.tokens.len() as u32) + (reply.len() as u32);
            Ok(WorkerResponse {
                id: req.id,
                eos: true,
                tokens: reply.clone(),
                cache_before: before,
                cache_after: self.cache_len,
                prefill_tokens: req.tokens.len(),
                decode_forward_tokens: reply.len(),
                reused_prefix_tokens: before,
                prefill_seconds: 0.01,
                decode_seconds: 0.01,
                kv_allocated_bytes: 1024,
                kv_valid_bytes: 256,
                kv_storage: "fp32".into(),
            })
        }
        fn close(&mut self, _graceful: bool) {}
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn list_models_uses_running_nanoattention_even_when_graff_still_lists_inkling() {
        use harness_rpc::RpcService;
        use std::os::unix::fs::PermissionsExt;

        let data = tempfile::tempdir().unwrap();
        let exe = data.path().join("fake-graff");
        std::fs::write(
            &exe,
            r#"#!/usr/bin/python3 -I
import json, pathlib, sys
for line in sys.stdin:
    r = json.loads(line)
    if "id" not in r:
        continue
    result = {
        "initialize": {"protocolVersion": 1},
        "session/new": {"sessionId": "fixture"},
        "graff/models": {"models": [
            {"provider": "other", "name": "inkling-2-mini", "cost": "api",
             "authenticated": True, "context": 65536, "maker": "other"},
            {"provider": "nanoattention", "name": "inkling-2-mini", "cost": "local",
             "authenticated": True, "context": 32768, "effortLevels": ["none", "low", "high", "xhigh"]},
        ]},
    }[r["method"]]
    if r["method"] == "graff/models" and pathlib.Path(__file__).with_name("first-start").exists():
        result["models"].pop()
    elif r["method"] == "graff/models" and r.get("params", {}).get("force"):
        result["models"].append({
            "provider": "nanoattention", "name": "muse-glimmer-1.5-30b-int8",
            "authenticated": True, "cost": "local", "context": 16384,
            "maker": "meta", "effortLevels": ["low", "high"], "orchestratorSupported": True,
        })
    print(json.dumps({"jsonrpc": "2.0", "id": r["id"], "result": result}), flush=True)
"#,
        )
        .unwrap();
        std::fs::set_permissions(&exe, std::fs::Permissions::from_mode(0o755)).unwrap();
        let registry = Arc::new(HarnessRegistry::new());
        registry.register(Arc::new(
            harness_adapters::AcpHarness::graff().with_executable(&exe),
        ));
        let core = crate::EngineCore::assemble(data.path(), registry, crate::HarnessId::Mock, None)
            .unwrap();
        // Keep status probes on synthetic paths. A saved choice alone must not
        // override Graff when the managed server is stopped.
        for preset in [
            NativeModelKind::Flint,
            NativeModelKind::Inkling,
            NativeModelKind::Qwen4,
            NativeModelKind::Glimmer,
            NativeModelKind::GlimmerInt8,
            NativeModelKind::Spark,
        ] {
            core.registry.set_native_model_prefs(
                preset,
                Some(data.path().display().to_string()),
                None,
            );
        }
        let rpc = core.rpc_service();
        let list =
            |force: bool| rpc.handle("ListModels", json!({"harness": "graff", "force": force}));
        let before = list(false).await.unwrap().into_value().unwrap();
        assert_eq!(before[1]["id"], "nanoattention/inkling-2-mini");
        let refreshed = list(true).await.unwrap().into_value().unwrap();
        assert_eq!(refreshed[2]["maker"], "meta");

        // Only the live server changed. Graff still has its previous disk snapshot.
        let kind = NativeModelKind::GlimmerInt8;
        let backend = FlintBackend::new_for_model(
            ByteTok,
            Box::new(|| -> Result<SlowMockWorker, String> { unreachable!() }),
            kind,
            8192,
            vec![255],
            300,
        );
        {
            let mut inner = core.flint.inner.lock().unwrap();
            inner.state = NativeFlintState::Running;
            inner.server = Some(RunningServer {
                addr: "127.0.0.1:9001".parse().unwrap(),
                api_key: "fixture".into(),
                model_kind: kind,
                context: 8192,
                checkpoint_dir: data.path().into(),
                cancel: CancellationToken::new(),
                gate: Arc::new(Semaphore::new(1)),
                backend: Arc::new(Mutex::new(Box::new(backend))),
            });
        }
        for force in [false, true] {
            let now = list(force).await.unwrap().into_value().unwrap();
            assert_eq!(now.as_array().unwrap().len(), 2);
            assert_eq!(now[0], before[0]);
            assert_eq!(now[1]["id"], "nanoattention/muse-glimmer-1.5-30b-int8");
            assert_eq!(now[1]["label"], kind.model_id());
            assert_eq!(now[1]["billing"], "local");
            assert_eq!(now[1]["context"], 8192);
            assert_eq!(now[1]["description"], "nanoattention · 8k context");
            let provider = if force { &refreshed[2] } else { &before[1] };
            assert_eq!(now[1]["reasoningLevels"], provider["reasoningLevels"]);
            assert_eq!(now[1]["options"], provider["options"]);
            assert_eq!(now[1]["maker"], provider["maker"]);
        }
        // A discovery process started just before activation can have no local rows.
        let marker = exe.with_file_name("first-start");
        std::fs::write(&marker, "").unwrap();
        let first = list(false).await.unwrap().into_value().unwrap();
        assert_eq!(first[0], before[0]);
        assert_eq!(first[1]["id"], "nanoattention/muse-glimmer-1.5-30b-int8");
        assert_eq!(first[1]["context"], 8192);
        assert_eq!(first[1]["billing"], "local");
        assert_eq!(first[1]["reasoningLevels"], json!([]));
        std::fs::remove_file(marker).unwrap();
        core.flint.stop();
        assert_eq!(list(false).await.unwrap().into_value().unwrap(), before);
        core.shutdown().await;
    }

    #[tokio::test]
    async fn loopback_http_enforces_auth_serves_models_and_returns_429_on_overlap() {
        let backend: Box<dyn DynBackend> = Box::new(FlintBackend::new(
            ByteTok,
            Box::new(|| {
                Ok(SlowMockWorker {
                    delay: Duration::from_millis(180),
                    cache_len: 0,
                })
            }),
            8192,
            vec![255],
            300,
        ));
        let (addr, api_key, cancel, _shared, _gate) =
            spawn_http_server(backend, CancellationToken::new())
                .await
                .unwrap();
        let client = reqwest::Client::new();

        // /health requires no auth
        let health = client
            .get(format!("http://{addr}/health"))
            .send()
            .await
            .unwrap();
        assert_eq!(health.status(), 200);

        // /v1/models rejects bad auth
        let unauth = client
            .get(format!("http://{addr}/v1/models"))
            .send()
            .await
            .unwrap();
        assert_eq!(unauth.status(), 401);

        // /v1/models succeeds with ephemeral bearer
        let models: Value = client
            .get(format!("http://{addr}/v1/models"))
            .bearer_auth(&api_key)
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(models["data"][0]["id"], "flint");

        // Concurrent /v1/chat/completions returns 429 for the second request
        let body = json!({
            "model": "flint",
            "messages": [{"role": "user", "content": "hello"}],
            "stream": false
        });
        let f1 = client
            .post(format!("http://{addr}/v1/chat/completions"))
            .bearer_auth(&api_key)
            .json(&body)
            .send();
        let f2 = async {
            tokio::time::sleep(Duration::from_millis(30)).await;
            client
                .post(format!("http://{addr}/v1/chat/completions"))
                .bearer_auth(&api_key)
                .json(&body)
                .send()
                .await
        };
        let (r1, r2) = tokio::join!(f1, f2);
        let r1 = r1.unwrap();
        let r2 = r2.unwrap();
        assert_eq!(r1.status(), 200);
        assert_eq!(r2.status(), 429);
        let j1: Value = r1.json().await.unwrap();
        assert_eq!(j1["choices"][0]["message"]["content"], "ok");

        // SSE streaming returns chunks + [DONE]
        let sse = client
            .post(format!("http://{addr}/v1/chat/completions"))
            .bearer_auth(&api_key)
            .json(&json!({
                "model": "flint",
                "messages": [{"role": "user", "content": "stream"}],
                "stream": true
            }))
            .send()
            .await
            .unwrap();
        assert_eq!(sse.status(), 200);
        let text = sse.text().await.unwrap();
        assert!(text.contains("data: [DONE]"));
        assert!(text.contains("\"content\":\"ok\""));

        cancel.cancel();
    }

    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    #[tokio::test(flavor = "multi_thread", worker_threads = 2)]
    async fn qwen4_cannot_report_running_before_graff_has_its_token() {
        let root = tempfile::tempdir().unwrap();
        let dir = root.path();
        synthetic_flint_checkpoint(dir);
        std::fs::write(
            dir.join("config.json"),
            r#"{"model_type":"qwen4_moe","eos_token_id":248046,"text_config":{"model_type":"qwen4_moe_text","vocab_size":248320,"max_position_embeddings":1048576}}"#,
        )
        .unwrap();
        std::fs::write(
            dir.join("tokenizer.json"),
            r#"{"version":"1.0","model":{"type":"WordLevel","vocab":{"[UNK]":0},"unk_token":"[UNK]"}}"#,
        )
        .unwrap();
        // The worker is lazy: only the tokenizer and loopback listener start.
        std::fs::create_dir_all(dir.join("bin")).unwrap();
        std::os::unix::fs::symlink("/usr/bin/false", dir.join("bin/nano")).unwrap();
        let registry = Arc::new(HarnessRegistry::new());
        let mgr = Arc::new(FlintManager::with_hardware(
            dir.to_owned(),
            registry.clone(),
            FlintHardware::new(true, 48 * GIB),
        ));
        let slot = registry.graff_native_flint_slot();
        let reader = slot.read().unwrap();
        let starting = mgr.clone();
        let task = tokio::spawn(async move {
            starting
                .start(StartNativeFlintParams {
                    checkpoint_dir: Some(starting.data_dir.display().to_string()),
                    context: Some(65_536),
                    model_kind: Some(NativeModelKind::Qwen4),
                })
                .await
        });
        // Hold a spawn's read lock until the publisher queues behind it.
        let deadline = std::time::Instant::now() + Duration::from_secs(5);
        while slot.try_read().is_ok() && !task.is_finished() {
            assert!(
                std::time::Instant::now() < deadline,
                "publisher did not queue"
            );
            std::thread::yield_now();
        }
        let premature = mgr.inner.try_lock().is_ok_and(|g| g.server.is_some());
        drop(reader);
        let status = task.await.unwrap().unwrap();
        assert!(!premature, "Running was visible before Graff had a token");
        let env = slot.read().unwrap().clone().unwrap();
        assert_eq!(status.endpoint_url.as_deref(), Some(env.url.as_str()));
        assert!(!env.api_key.is_empty());
        assert_eq!(env.context, 65_536);
        mgr.stop();
        assert!(slot.read().unwrap().is_none());
    }

    #[tokio::test]
    async fn manager_refuses_start_when_ram_below_32gb() {
        let dir = tempfile::tempdir().unwrap();
        let registry = Arc::new(HarnessRegistry::new());
        let mgr = FlintManager::with_hardware(
            dir.path().to_path_buf(),
            registry,
            FlintHardware::new(true, 16 * GIB),
        );
        let st = mgr.status();
        assert!(st.platform_supported);
        assert!(!st.ram_supported);
        assert_eq!(st.ram_tier, RamTier::InsufficientRam);
        let err = mgr
            .start(StartNativeFlintParams::default())
            .await
            .unwrap_err();
        assert!(err.contains("32 GB"));
    }

    /// A synthetic Flint-shaped checkpoint: config, tokenizer and an empty
    /// shard. Nothing here is ever loaded by a runtime.
    fn synthetic_flint_checkpoint(dir: &Path) {
        std::fs::create_dir_all(dir).unwrap();
        std::fs::write(
            dir.join("config.json"),
            r#"{"vocab_size":150144,"max_position_embeddings":131072,"eos_token_id":150001}"#,
        )
        .unwrap();
        std::fs::write(dir.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(dir.join("model-00001.safetensors"), b"").unwrap();
    }

    #[tokio::test]
    async fn manager_refuses_inkling_on_flint_weights_before_spawning_or_saving() {
        let root = tempfile::tempdir().unwrap();
        let weights = root.path().join("flint-int4");
        synthetic_flint_checkpoint(&weights);
        let registry = Arc::new(HarnessRegistry::new());
        let mgr = FlintManager::with_hardware(
            root.path().to_path_buf(),
            registry.clone(),
            FlintHardware::new(true, 64 * GIB),
        );
        let err = mgr
            .start(StartNativeFlintParams {
                checkpoint_dir: Some(weights.display().to_string()),
                context: Some(8_192),
                model_kind: Some(NativeModelKind::Inkling),
            })
            .await
            .unwrap_err();
        assert!(
            err.contains("holds Flint INT4 weights, not Inkling 2 Mini"),
            "{err}"
        );
        assert!(
            err.contains("switch the model to Flint INT4"),
            "a remedy: {err}"
        );
        // Refused before resolving a runtime: nothing saved, nothing running.
        assert_eq!(registry.native_model_kind(), None);
        assert_eq!(registry.native_inkling_checkpoint_dir(), None);
        assert_eq!(mgr.status().state, NativeFlintState::Stopped);
    }

    #[tokio::test]
    async fn status_reports_each_model_with_its_own_weights_and_remedy() {
        let root = tempfile::tempdir().unwrap();
        let weights = root.path().join("flint-int4");
        synthetic_flint_checkpoint(&weights);
        let registry = Arc::new(HarnessRegistry::new());
        // Both models point at Flint weights; Inkling was picked last.
        registry.set_native_model_prefs(
            NativeModelKind::Flint,
            Some(weights.display().to_string()),
            Some(16_384),
        );
        registry.set_native_model_prefs(
            NativeModelKind::Inkling,
            Some(weights.display().to_string()),
            None,
        );
        let mgr = FlintManager::with_hardware(
            root.path().to_path_buf(),
            registry,
            FlintHardware::new(true, 64 * GIB),
        );
        let st = mgr.status();
        assert_eq!(st.model_kind, NativeModelKind::Inkling);
        assert_eq!(st.model_id, "inkling-2-mini");
        assert!(st.flint_checkpoint_valid);
        assert_eq!(st.flint_checkpoint_hint, None);
        assert!(!st.inkling_checkpoint_valid);
        let hint = st.inkling_checkpoint_hint.unwrap();
        assert!(
            hint.contains("holds Flint INT4 weights, not Inkling 2 Mini"),
            "{hint}"
        );
        assert!(
            hint.contains("Choose a folder of Inkling 2 Mini weights"),
            "{hint}"
        );
        // The top-level fields an older desktop reads describe the picked model.
        assert!(!st.checkpoint_valid);
        assert_eq!(st.state, NativeFlintState::Stopped);
        // Inkling's footprint table, not Flint's.
        assert_eq!(st.context, 16_384);
        assert_eq!(st.estimated_footprint_gb, 25);
    }

    #[tokio::test]
    async fn loopback_http_serves_inkling_model_id_and_completion() {
        struct InklingByteTok;
        impl FlintTokenizer for InklingByteTok {
            fn encode(&self, text: &str) -> Result<Vec<u32>, String> {
                let mut out = Vec::new();
                let mut rest = text;
                while !rest.is_empty() {
                    if let Some(after) = rest.strip_prefix("<|content_model_end_sampling|>") {
                        out.push(254);
                        rest = after;
                    } else {
                        out.push(rest.as_bytes()[0] as u32);
                        rest = &rest[1..];
                    }
                }
                Ok(out)
            }
            fn decode(&self, ids: &[u32]) -> Result<String, String> {
                let mut out = String::new();
                let mut buf = Vec::new();
                for &id in ids {
                    if id == 254 {
                        out.push_str(
                            &String::from_utf8(std::mem::take(&mut buf))
                                .map_err(|e| e.to_string())?,
                        );
                        out.push_str("<|content_model_end_sampling|>");
                    } else {
                        buf.push(id as u8);
                    }
                }
                out.push_str(&String::from_utf8(buf).map_err(|e| e.to_string())?);
                Ok(out)
            }
        }
        struct InklingMockWorker {
            cache_len: u32,
        }
        impl FlintWorker for InklingMockWorker {
            fn request(&mut self, req: &WorkerRequest) -> Result<WorkerResponse, String> {
                if req.reset {
                    self.cache_len = 0;
                }
                let before = self.cache_len;
                let msg = "<|message_model|><|content_text|>inkling ok<|end_message|>";
                let mut reply: Vec<u32> = msg.bytes().map(|b| b as u32).collect();
                reply.push(254);
                self.cache_len = before + (req.tokens.len() as u32) + (reply.len() as u32);
                Ok(WorkerResponse {
                    id: req.id,
                    eos: true,
                    tokens: reply.clone(),
                    cache_before: before,
                    cache_after: self.cache_len,
                    prefill_tokens: req.tokens.len(),
                    decode_forward_tokens: reply.len(),
                    reused_prefix_tokens: before,
                    prefill_seconds: 0.01,
                    decode_seconds: 0.01,
                    kv_allocated_bytes: 1024,
                    kv_valid_bytes: 256,
                    kv_storage: "bf16".into(),
                })
            }
            fn close(&mut self, _graceful: bool) {}
        }

        let backend: Box<dyn DynBackend> = Box::new(FlintBackend::new_for_model(
            InklingByteTok,
            Box::new(|| Ok(InklingMockWorker { cache_len: 0 })),
            NativeModelKind::Inkling,
            32_768,
            vec![254],
            300,
        ));
        let (addr, api_key, cancel, _shared, _gate) =
            spawn_http_server(backend, CancellationToken::new())
                .await
                .unwrap();
        let client = reqwest::Client::new();

        let models: Value = client
            .get(format!("http://{addr}/v1/models"))
            .bearer_auth(&api_key)
            .send()
            .await
            .unwrap()
            .json()
            .await
            .unwrap();
        assert_eq!(models["data"][0]["id"], "inkling-2-mini");

        let http_resp = client
            .post(format!("http://{addr}/v1/chat/completions"))
            .bearer_auth(&api_key)
            .json(&json!({
                "model": "inkling-2-mini",
                "messages": [{"role": "user", "content": "hi"}],
                "stream": false
            }))
            .send()
            .await
            .unwrap();
        assert_eq!(http_resp.status(), 200);
        let resp: Value = http_resp.json().await.unwrap();
        assert_eq!(resp["model"], "inkling-2-mini");
        assert_eq!(resp["choices"][0]["message"]["content"], "inkling ok");

        cancel.cancel();
    }

    #[test]
    fn flint_session_args_use_standard_attention_from_16k() {
        for (context, mlx) in [
            (8_192, "1"),
            (16_384, "0"),
            (32_768, "0"),
            (65_536, "0"),
            (131_072, "0"),
        ] {
            let args = session_args(Path::new("flint"), context, NativeModelKind::Flint, None, 0);
            assert_eq!(
                args,
                [
                    "session",
                    "flint",
                    "--context",
                    &context.to_string(),
                    "--mlx-attention",
                    mlx,
                    "--staged-row-tile",
                    "2",
                ],
                "Flint launch arguments for {context} tokens"
            );
        }
    }

    #[test]
    fn inkling_session_args_limit_prefill_on_48_gib_macs() {
        let dir = Path::new("inkling");
        for (ram, expected) in [
            (48 * GIB, "512"),
            (32 * GIB, "512"),
            (48 * GIB + 1, "4096"),
            (64 * GIB, "4096"),
            (0, "4096"),
        ] {
            let args = session_args(dir, 16_384, NativeModelKind::Inkling, None, ram);
            let batches: Vec<_> = args
                .iter()
                .filter_map(|arg| arg.to_str()?.strip_prefix("batch="))
                .collect();
            assert_eq!(batches, [expected], "Inkling 16K prefill with {ram} bytes");
        }
    }

    #[test]
    fn inkling_session_args_keep_only_inkling_knobs() {
        let dir = Path::new("inkling");
        let args = session_args(dir, 16_384, NativeModelKind::Inkling, None, 64 * GIB);
        let mut expected = vec!["session", "inkling", "--context", "16384"];
        expected.extend(INKLING_KNOBS.iter().flat_map(|&knob| ["--knob", knob]));
        assert_eq!(args, expected);
    }

    #[test]
    fn qwen4_session_args_include_knobs_and_optional_dflash2_draft() {
        let dir = Path::new("/tmp/qwen4-35b-a3b-mlx-4bit");
        let draft = Path::new("/tmp/qwen4-35b-a3b-dflash2");

        let no_draft = session_args(dir, 65_536, NativeModelKind::Qwen4, None, 48 * GIB);
        assert_eq!(
            no_draft
                .iter()
                .map(|s| s.to_string_lossy().into_owned())
                .collect::<Vec<_>>(),
            vec![
                "session",
                "/tmp/qwen4-35b-a3b-mlx-4bit",
                "--context",
                "65536",
                "--knobs",
                "qwen4",
            ]
        );

        let with_draft = session_args(dir, 131_072, NativeModelKind::Qwen4, Some(draft), 64 * GIB);
        assert_eq!(
            with_draft
                .iter()
                .map(|s| s.to_string_lossy().into_owned())
                .collect::<Vec<_>>(),
            vec![
                "session",
                "/tmp/qwen4-35b-a3b-mlx-4bit",
                "--context",
                "131072",
                "--knobs",
                "qwen4",
                "--draft",
                "/tmp/qwen4-35b-a3b-dflash2",
            ]
        );
    }

    #[tokio::test]
    async fn status_and_http_serve_qwen4_with_dflash2_detection() {
        let root = tempfile::tempdir().unwrap();
        let qwen4_dir = root.path().join("qwen4-35b-a3b-mlx-4bit");
        std::fs::create_dir_all(&qwen4_dir).unwrap();
        std::fs::write(
            qwen4_dir.join("config.json"),
            r#"{"model_type":"qwen4_moe","eos_token_id":[248046,248044],"text_config":{"model_type":"qwen4_moe_text","vocab_size":248320,"max_position_embeddings":1048576}}"#,
        )
        .unwrap();
        std::fs::write(qwen4_dir.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(qwen4_dir.join("model-00001.safetensors"), b"").unwrap();

        let draft_dir = root.path().join("qwen4-35b-a3b-dflash2");
        std::fs::create_dir_all(&draft_dir).unwrap();
        std::fs::write(
            draft_dir.join("config.json"),
            r#"{"model_type":"qwen3","architectures":["DFlash2DraftModel"],"target_layer_ids":[1,5,9]}"#,
        )
        .unwrap();
        std::fs::write(draft_dir.join("model.safetensors"), b"").unwrap();

        let registry = Arc::new(HarnessRegistry::new());
        registry.set_native_model_prefs(
            NativeModelKind::Qwen4,
            Some(qwen4_dir.display().to_string()),
            Some(65_536),
        );
        let mgr = FlintManager::with_hardware(
            root.path().to_path_buf(),
            registry,
            FlintHardware::new(true, 128 * GIB),
        );
        let st = mgr.status();
        assert_eq!(st.model_kind, NativeModelKind::Qwen4);
        assert_eq!(st.model_id, "qwen4-35b-a3b");
        assert!(st.qwen4_checkpoint_valid);
        assert!(st.qwen4_draft_detected);
        assert_eq!(st.qwen4_checkpoint_hint, None);
        assert_eq!(st.estimated_footprint_gb, 28);

        struct Qwen4HttpTok;
        impl FlintTokenizer for Qwen4HttpTok {
            fn encode(&self, text: &str) -> Result<Vec<u32>, String> {
                let mut out = Vec::new();
                let mut rest = text;
                while !rest.is_empty() {
                    if let Some(after) = rest.strip_prefix("<|im_end|>") {
                        out.push(253);
                        rest = after;
                    } else {
                        out.push(rest.as_bytes()[0] as u32);
                        rest = &rest[1..];
                    }
                }
                Ok(out)
            }
            fn decode(&self, ids: &[u32]) -> Result<String, String> {
                let mut out = String::new();
                let mut buf = Vec::new();
                for &id in ids {
                    if id == 253 {
                        out.push_str(
                            &String::from_utf8(std::mem::take(&mut buf))
                                .map_err(|e| e.to_string())?,
                        );
                        out.push_str("<|im_end|>");
                    } else {
                        buf.push(id as u8);
                    }
                }
                out.push_str(&String::from_utf8(buf).map_err(|e| e.to_string())?);
                Ok(out)
            }
        }
        struct Qwen4HttpWorker {
            cache_len: u32,
        }
        impl FlintWorker for Qwen4HttpWorker {
            fn request(&mut self, req: &WorkerRequest) -> Result<WorkerResponse, String> {
                if req.reset {
                    self.cache_len = 0;
                }
                let before = self.cache_len;
                let msg = "step</think>qwen4 ok";
                let mut reply: Vec<u32> = msg.bytes().map(|b| b as u32).collect();
                reply.push(253);
                self.cache_len = before + (req.tokens.len() as u32) + (reply.len() as u32);
                Ok(WorkerResponse {
                    id: req.id,
                    eos: true,
                    tokens: reply.clone(),
                    cache_before: before,
                    cache_after: self.cache_len,
                    prefill_tokens: req.tokens.len(),
                    decode_forward_tokens: reply.len(),
                    reused_prefix_tokens: before,
                    prefill_seconds: 0.01,
                    decode_seconds: 0.01,
                    kv_allocated_bytes: 1024,
                    kv_valid_bytes: 256,
                    kv_storage: "fp32".into(),
                })
            }
            fn close(&mut self, _graceful: bool) {}
        }

        let backend: Box<dyn DynBackend> = Box::new(FlintBackend::new_for_model(
            Qwen4HttpTok,
            Box::new(|| Ok(Qwen4HttpWorker { cache_len: 0 })),
            NativeModelKind::Qwen4,
            65_536,
            vec![253],
            300,
        ));
        let (addr, api_key, cancel, _shared, _gate) =
            spawn_http_server(backend, CancellationToken::new())
                .await
                .unwrap();
        let client = reqwest::Client::new();
        let http_resp = client
            .post(format!("http://{addr}/v1/chat/completions"))
            .bearer_auth(&api_key)
            .json(&json!({
                "model": "qwen4-35b-a3b",
                "messages": [{"role": "user", "content": "hi"}],
                "stream": false
            }))
            .send()
            .await
            .unwrap();
        assert_eq!(http_resp.status(), 200);
        let resp: Value = http_resp.json().await.unwrap();
        assert_eq!(resp["model"], "qwen4-35b-a3b");
        assert_eq!(resp["choices"][0]["message"]["content"], "qwen4 ok");
        assert_eq!(resp["choices"][0]["message"]["reasoning_content"], "step");
        cancel.cancel();
    }

    #[test]
    fn glimmer_args_and_output_parser_handle_dflash2_shaders_and_prefix_cache() {
        let model = Path::new("/tmp/muse-glimmer-1.5-30b-int4");
        let shaders = Path::new("/tmp/glimmer-shaders");
        let draft = Path::new("/tmp/muse-glimmer-1.5-30b-int4-assistant");
        let cache = Path::new("/tmp/glimmer-prefix-cache");

        let args = glimmer_session_args(model, Some(shaders), Some(draft), cache, 32_768, true);
        assert_eq!(
            args.iter()
                .map(|s| s.to_string_lossy().into_owned())
                .collect::<Vec<_>>(),
            vec![
                "--model",
                "/tmp/muse-glimmer-1.5-30b-int4",
                "--raw",
                "--session",
                "--max-ctx",
                "32768",
                "--prefix-cache",
                "/tmp/glimmer-prefix-cache",
                "--shaders",
                "/tmp/glimmer-shaders",
                "--draft",
                "/tmp/muse-glimmer-1.5-30b-int4-assistant",
                "--draft-tree",
                "--disable-ane",
            ]
        );

        let parsed = parse_glimmer_output(
            "GEN_TOKENS 10,20,200008\nhello\n",
            "STATS load_ms=520 prompt_tok=128 gen_tok=3 prefill_ms=14.50 prefill_tok_s=8827.58 decode_ms=19.25 decode_tok_s=155.84 metal_alloc_mib=18000 vram_mib=17900 draft_steps=1 draft_acc=2 mean_acc_x100=300\n",
        )
        .unwrap();
        assert_eq!(parsed.tokens, vec![10, 20, 200_008]);
        assert!((parsed.prefill_seconds - 0.0145).abs() < 1e-6);
        assert!((parsed.decode_seconds - 0.01925).abs() < 1e-6);
        assert_eq!(parsed.metal_alloc_bytes, 18_000 * 1024 * 1024);
        assert_eq!(parsed.vram_bytes, 17_900 * 1024 * 1024);
    }

    #[tokio::test]
    async fn status_and_http_serve_glimmer_with_dflash2_detection() {
        let root = tempfile::tempdir().unwrap();
        let glimmer_dir = root.path().join("muse-glimmer-1.5-30b-int4");
        std::fs::create_dir_all(&glimmer_dir).unwrap();
        std::fs::write(
            glimmer_dir.join("config.json"),
            r#"{"model_type":"muse_glimmer","text_config":{"model_type":"muse_glimmer_text","vocab_size":202048,"max_position_embeddings":1048576,"eos_token_id":200001}}"#,
        )
        .unwrap();
        std::fs::write(
            glimmer_dir.join("generation_config.json"),
            r#"{"bos_token_id":200000,"eos_token_id":[200001,200008]}"#,
        )
        .unwrap();
        std::fs::write(glimmer_dir.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(glimmer_dir.join("model-00001.safetensors"), b"").unwrap();

        let draft_dir = root.path().join("muse-glimmer-1.5-30b-int4-assistant");
        std::fs::create_dir_all(&draft_dir).unwrap();
        std::fs::write(
            draft_dir.join("config.json"),
            r#"{"architectures":["DFlash2DraftModel"],"model_type":"qwen3","dflash_config":{"target_layer_ids":[1,13,25,37,49]}}"#,
        )
        .unwrap();
        std::fs::write(draft_dir.join("model.safetensors"), b"").unwrap();

        let registry = Arc::new(HarnessRegistry::new());
        registry.set_native_model_prefs(
            NativeModelKind::Glimmer,
            Some(glimmer_dir.display().to_string()),
            Some(32_768),
        );
        let mgr = FlintManager::with_hardware(
            root.path().to_path_buf(),
            registry,
            FlintHardware::new(true, 128 * GIB),
        );
        let st = mgr.status();
        assert_eq!(st.model_kind, NativeModelKind::Glimmer);
        assert_eq!(st.model_id, "muse-glimmer-1.5-30b");
        assert!(st.glimmer_checkpoint_valid);
        assert!(st.glimmer_draft_detected);
        assert_eq!(st.glimmer_checkpoint_hint, None);
        assert_eq!(st.estimated_footprint_gb, 23);
    }

    #[test]
    fn spark_session_args_include_optional_dflash2_draft() {
        let dir = Path::new("/tmp/muse-spark-open-816b-a42b");
        let draft = Path::new("/tmp/muse-spark-open-dflash2");

        let no_draft = session_args(dir, 65_536, NativeModelKind::Spark, None, 256 * GIB);
        assert_eq!(
            no_draft
                .iter()
                .map(|s| s.to_string_lossy().into_owned())
                .collect::<Vec<_>>(),
            vec![
                "session",
                "/tmp/muse-spark-open-816b-a42b",
                "--context",
                "65536",
            ]
        );

        let with_draft = session_args(dir, 131_072, NativeModelKind::Spark, Some(draft), 512 * GIB);
        assert_eq!(
            with_draft
                .iter()
                .map(|s| s.to_string_lossy().into_owned())
                .collect::<Vec<_>>(),
            vec![
                "session",
                "/tmp/muse-spark-open-816b-a42b",
                "--context",
                "131072",
                "--draft",
                "/tmp/muse-spark-open-dflash2",
            ]
        );
    }

    #[tokio::test]
    async fn manager_gates_spark_on_256gb_and_allows_on_512gb() {
        let root = tempfile::tempdir().unwrap();
        let spark_dir = root.path().join("muse-spark-open-816b-a42b");
        std::fs::create_dir_all(&spark_dir).unwrap();
        std::fs::write(
            spark_dir.join("config.json"),
            r#"{"model_type":"musespark1x_omni","text_config":{"model_type":"muse_spark_text","vocab_size":202048,"max_position_embeddings":1048576,"eos_token_id":200001}}"#,
        )
        .unwrap();
        std::fs::write(spark_dir.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(spark_dir.join("model-00001.safetensors"), b"").unwrap();

        let draft_dir = root.path().join("muse-spark-open-dflash2");
        std::fs::create_dir_all(&draft_dir).unwrap();
        std::fs::write(
            draft_dir.join("config.json"),
            r#"{"architectures":["DFlash2DraftModel"],"model_type":"qwen3","dflash_config":{"target_layer_ids":[1,16,32,48]}}"#,
        )
        .unwrap();
        std::fs::write(draft_dir.join("model.safetensors"), b"draft").unwrap();

        // 256 GB Mac (live M3 Ultra equivalence) with unmeasured/default Spark weights -> refused.
        let reg_256 = Arc::new(HarnessRegistry::new());
        reg_256.set_native_model_prefs(
            NativeModelKind::Spark,
            Some(spark_dir.display().to_string()),
            Some(32_768),
        );
        let mgr_256 = FlintManager::with_hardware(
            root.path().to_path_buf(),
            reg_256,
            FlintHardware::new(true, 274_877_906_944),
        );
        let st_256 = mgr_256.status();
        assert_eq!(st_256.model_kind, NativeModelKind::Spark);
        assert_eq!(st_256.model_id, "muse-spark");
        assert_eq!(st_256.total_ram_gb, 256);
        assert_eq!(st_256.total_ram_bytes, 274_877_906_944);
        assert_eq!(st_256.metal_budget_gb, 230);
        assert!(!st_256.ram_supported);
        assert_eq!(st_256.ram_tier, RamTier::InsufficientRam);
        assert_eq!(st_256.min_ram_gb, 512);
        assert!(st_256.spark_checkpoint_valid);
        assert!(st_256.spark_draft_detected);

        let err = mgr_256
            .start(StartNativeFlintParams {
                checkpoint_dir: Some(spark_dir.display().to_string()),
                context: Some(8_192),
                model_kind: Some(NativeModelKind::Spark),
            })
            .await
            .unwrap_err();
        assert!(err.contains("Muse-Spark-Open-816B-A42B"), "{err}");
        assert!(err.contains("512 GB"), "{err}");

        // 512 GB Mac: Spark is Optimal with full 128K max context and DFlash2 draft detected.
        let reg_512 = Arc::new(HarnessRegistry::new());
        reg_512.set_native_model_prefs(
            NativeModelKind::Spark,
            Some(spark_dir.display().to_string()),
            Some(65_536),
        );
        let mgr_512 = FlintManager::with_hardware(
            root.path().to_path_buf(),
            reg_512,
            FlintHardware::new(true, 512 * GIB),
        );
        let st_512 = mgr_512.status();
        assert_eq!(st_512.model_kind, NativeModelKind::Spark);
        assert!(st_512.ram_supported);
        assert_eq!(st_512.ram_tier, RamTier::Optimal);
        assert_eq!(st_512.min_ram_gb, 512);
        assert_eq!(st_512.max_context, 131_072);
        assert_eq!(st_512.estimated_footprint_gb, 400);
        assert!(st_512.spark_checkpoint_valid);
        assert!(st_512.spark_draft_detected);
    }

    #[tokio::test]
    async fn manager_gates_glimmer_int8_on_32gb_and_reports_shipped_downloads() {
        let root = tempfile::tempdir().unwrap();
        let int8_dir = root.path().join("muse-glimmer-1.5-30b-mlx-8bit");
        std::fs::create_dir_all(&int8_dir).unwrap();
        std::fs::write(
            int8_dir.join("config.json"),
            r#"{"model_type":"muse_glimmer","quantization":{"bits":8,"group_size":64},"text_config":{"model_type":"muse_glimmer_text","vocab_size":202048,"max_position_embeddings":1048576,"eos_token_id":200001}}"#,
        )
        .unwrap();
        std::fs::write(int8_dir.join("tokenizer.json"), "{}").unwrap();
        std::fs::write(int8_dir.join("model-00001-of-00007.safetensors"), b"w").unwrap();

        let draft_dir = root.path().join("muse-glimmer-1.5-30b-assistant");
        std::fs::create_dir_all(&draft_dir).unwrap();
        std::fs::write(
            draft_dir.join("config.json"),
            r#"{"architectures":["DFlash2DraftModel"],"model_type":"qwen3","dflash_config":{"target_layer_ids":[1,13,25,37,49]}}"#,
        )
        .unwrap();
        std::fs::write(draft_dir.join("model.safetensors"), b"draft").unwrap();

        // 32 GB Mac blocks Glimmer INT8 with 48 GB requirement.
        let reg_32 = Arc::new(HarnessRegistry::new());
        reg_32.set_native_model_prefs(
            NativeModelKind::GlimmerInt8,
            Some(int8_dir.display().to_string()),
            Some(8_192),
        );
        let mgr_32 = FlintManager::with_hardware(
            root.path().to_path_buf(),
            reg_32,
            FlintHardware::new(true, 32 * GIB),
        );
        let st_32 = mgr_32.status();
        assert_eq!(st_32.model_kind, NativeModelKind::GlimmerInt8);
        assert_eq!(st_32.model_id, "muse-glimmer-1.5-30b-int8");
        assert!(!st_32.ram_supported);
        assert_eq!(st_32.min_ram_gb, 48);
        assert!(st_32.glimmer_int8_checkpoint_valid);
        assert!(st_32.glimmer_int8_draft_detected);
        let err = mgr_32
            .start(StartNativeFlintParams {
                checkpoint_dir: Some(int8_dir.display().to_string()),
                context: Some(8_192),
                model_kind: Some(NativeModelKind::GlimmerInt8),
            })
            .await
            .unwrap_err();
        assert!(err.contains("requires at least 48 GB"), "{err}");

        // 64 GB Mac allows Glimmer INT8 up to 128K and exposes all 3 shipped R2 downloads.
        let reg_64 = Arc::new(HarnessRegistry::new());
        reg_64.set_native_model_prefs(
            NativeModelKind::GlimmerInt8,
            Some(int8_dir.display().to_string()),
            Some(32_768),
        );
        let dl = Arc::new(ModelDownloader::new(
            root.path().join("models"),
            shipped_manifests(),
            Arc::new(HttpTransport::default()),
            Arc::new(VolumeProbe),
        ));
        let mgr_64 = FlintManager::with_model_downloader(
            root.path().to_path_buf(),
            reg_64,
            FlintHardware::new(true, 64 * GIB),
            dl,
        );
        let st_64 = mgr_64.status();
        assert!(st_64.ram_supported);
        assert_eq!(st_64.max_context, 131_072);
        assert_eq!(st_64.estimated_footprint_gb, 43);
        let dl_models: Vec<&str> = st_64.downloads.iter().map(|d| d.model.as_str()).collect();
        assert_eq!(dl_models, ["qwen4", "glimmer", "glimmer_int8"]);
    }

    /// Manual loopback server harness for verifying local NanoAttention models
    /// end-to-end with `graff`. Reads `HARNESS_LOCAL_SERVE_DIR`,
    /// `HARNESS_LOCAL_MODEL_DIR`, `HARNESS_LOCAL_MODEL_KIND`,
    /// `HARNESS_LOCAL_CONTEXT`, and `HARNESS_LOCAL_SERVE_SECONDS`.
    #[cfg(all(target_os = "macos", target_arch = "aarch64"))]
    #[tokio::test(flavor = "multi_thread")]
    #[ignore = "requires local weights and native runtime binary"]
    async fn serve_native_model_loopback() {
        let control = PathBuf::from(
            std::env::var_os("HARNESS_LOCAL_SERVE_DIR").expect("HARNESS_LOCAL_SERVE_DIR"),
        );
        let model_dir = PathBuf::from(
            std::env::var_os("HARNESS_LOCAL_MODEL_DIR").expect("HARNESS_LOCAL_MODEL_DIR"),
        );
        let kind = std::env::var("HARNESS_LOCAL_MODEL_KIND")
            .ok()
            .and_then(|s| NativeModelKind::parse(&s))
            .unwrap_or(NativeModelKind::Glimmer);
        let context: u32 = std::env::var("HARNESS_LOCAL_CONTEXT")
            .ok()
            .and_then(|s| s.parse().ok())
            .unwrap_or(32_768);
        let limit = Duration::from_secs(
            std::env::var("HARNESS_LOCAL_SERVE_SECONDS")
                .ok()
                .and_then(|s| s.parse().ok())
                .unwrap_or(600),
        );

        let registry = Arc::new(HarnessRegistry::new());
        let mgr = FlintManager::new(control.join("data"), registry.clone());
        let st = mgr
            .start(StartNativeFlintParams {
                checkpoint_dir: Some(model_dir.display().to_string()),
                context: Some(context),
                model_kind: Some(kind),
            })
            .await
            .expect("failed to start native local server");
        let env = registry
            .graff_native_flint_slot()
            .read()
            .unwrap()
            .clone()
            .expect("graff native env published");

        let ready_path = control.join("ready.json");
        std::fs::write(
            &ready_path,
            json!({
                "url": env.url,
                "api_key": env.api_key,
                "context": env.context,
                "model": st.model_id,
                "model_kind": st.model_kind,
                "glimmer_draft_detected": st.glimmer_draft_detected,
                "pid": std::process::id(),
            })
            .to_string(),
        )
        .unwrap();

        let started = std::time::Instant::now();
        while !control.join("stop").exists() && started.elapsed() < limit {
            tokio::time::sleep(Duration::from_millis(100)).await;
        }
        mgr.stop();
        let _ = std::fs::remove_file(&ready_path);
    }
}
