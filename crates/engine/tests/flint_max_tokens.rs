//! Flint context boundary: fill the last slot with generated output, then
//! add one prompt token and require rejection before a worker is launched.

use harness_engine::flint_policy::{
    FlintHardware, GIB, assess_hardware, validate_context_for_assessment,
};
use harness_engine::flint_protocol::{
    DEFAULT_MAX_OUTPUT_TOKENS, FlintBackend, FlintTokenizer, FlintWorker, ValidatedRequest,
    WorkerRequest, WorkerResponse, validate_request,
};
use serde_json::json;

// One token per scalar, so UTF-8 byte counts cannot stand in for token counts.
struct CharTokenizer;

impl FlintTokenizer for CharTokenizer {
    fn encode(&self, text: &str) -> Result<Vec<u32>, String> {
        Ok(text.chars().map(u32::from).collect())
    }

    fn decode(&self, ids: &[u32]) -> Result<String, String> {
        ids.iter()
            .map(|&id| char::try_from(id).map_err(|err| err.to_string()))
            .collect()
    }
}

struct FullBudgetWorker {
    cached: u32,
    expected: Option<Vec<u32>>,
    output_id: u32,
}

impl FullBudgetWorker {
    fn synthetic() -> Self {
        Self {
            cached: 0,
            expected: None,
            output_id: u32::from('ü'),
        }
    }
}

impl FlintWorker for FullBudgetWorker {
    fn request(&mut self, req: &WorkerRequest) -> Result<WorkerResponse, String> {
        let before = self.cached;
        let frame = (req.tokens.len(), req.reset, req.max_tokens);
        match before {
            0 => assert_eq!(frame, (65_536, true, 0)),
            65_536 => assert_eq!(frame, (61_440, false, 4_096)),
            _ => panic!("unexpected prefill after {before} tokens"),
        }
        if let Some(expected) = &self.expected {
            let start = before as usize;
            for (i, id) in req.tokens.iter().enumerate() {
                assert_eq!(*id, expected[start + i], "prefill token {}", start + i);
            }
        }
        let tokens = vec![self.output_id; req.max_tokens as usize];
        self.cached += (req.tokens.len() + tokens.len()) as u32;
        Ok(WorkerResponse {
            id: req.id,
            eos: false,
            cache_before: before,
            cache_after: self.cached,
            prefill_tokens: req.tokens.len(),
            decode_forward_tokens: tokens.len(),
            tokens,
            reused_prefix_tokens: before,
            prefill_seconds: 0.0,
            decode_seconds: 0.0,
            kv_allocated_bytes: 0,
            kv_valid_bytes: 0,
            kv_storage: "fp32".into(),
        })
    }

    fn close(&mut self, _graceful: bool) {}
}

fn backend(
    factory: fn() -> Result<FullBudgetWorker, String>,
) -> FlintBackend<CharTokenizer, FullBudgetWorker> {
    let hardware = assess_hardware(FlintHardware::new(true, 128 * GIB));
    assert_eq!(hardware.max_context, 131_072);
    let context = validate_context_for_assessment(&hardware, hardware.max_context).unwrap();
    FlintBackend::new(CharTokenizer, Box::new(factory), context, vec![255], 256)
}

fn request(prompt_tokens: usize) -> ValidatedRequest {
    let content = "é".repeat(prompt_tokens - "<|user|><|assistant|>".len());
    let req = validate_request(
        &json!({"messages": [{"role": "user", "content": content}]}),
        DEFAULT_MAX_OUTPUT_TOKENS,
    )
    .unwrap();
    assert_eq!(req.budget, 4_096);
    req
}

#[test]
fn exact_fit_uses_two_prefills_and_returns_the_full_output_budget() {
    let mut backend = backend(|| Ok(FullBudgetWorker::synthetic()));
    let result = backend.complete(&request(126_976)).unwrap();

    let choice = &result["choices"][0];
    assert_eq!(choice["message"]["content"], "ü".repeat(4_096));
    assert_eq!(choice["finish_reason"], "length");
    let usage = &result["usage"];
    assert_eq!(usage["prompt_tokens"], 126_976);
    assert_eq!(usage["completion_tokens"], 4_096);
    assert_eq!(usage["total_tokens"], 131_072);
    let native = &result["nanoattention"];
    assert_eq!(native["effective_max_tokens"], 4_096);
    assert_eq!(native["new_prefill_tokens"], 126_976);
    assert_eq!(native["cache_after"], 131_072);
}

#[test]
fn one_token_over_with_reserved_output_is_rejected_before_worker_launch() {
    let mut backend = backend(|| panic!("over-budget prompt launched the worker"));
    let err = backend.complete(&request(126_977)).unwrap_err();
    assert_eq!(err.status, 400);
    assert!(err.message.contains("exceeds context"), "{err}");
    assert!(err.message.contains("start a new chat"), "{err}");
}

#[cfg(fire_native)]
#[allow(dead_code)]
#[path = "../src/fire_delta.rs"]
mod fire_delta;
#[cfg(fire_native)]
#[path = "../src/fire_tokenizer.rs"]
mod fire_tokenizer;
#[cfg(fire_native)]
use harness_engine::flint_protocol;

#[cfg(fire_native)]
#[test]
#[ignore = "set QWEN4_TOKENIZER to the pinned tokenizer.json"]
fn qwen4_full_context_matches_reference_in_both_worker_frames() {
    use flint_protocol::{render_qwen4_chat_template, validate_request_for_model};
    use harness_engine::flint_policy::NativeModelKind::Qwen4;
    let bytes = std::fs::read(std::env::var_os("QWEN4_TOKENIZER").unwrap()).unwrap();
    let reference = tokenizers::Tokenizer::from_bytes(&bytes).unwrap();
    let fire = fire_tokenizer::FireTokenizer::from_bytes(&bytes).unwrap();
    let request = |digits| {
        validate_request_for_model(
        &json!({"reasoning_effort":"off", "messages":[{"role":"user", "content":"7".repeat(digits)}]}),
        DEFAULT_MAX_OUTPUT_TOKENS, Qwen4,
    ).unwrap()
    };
    let encode = |req: &ValidatedRequest| {
        let template = render_qwen4_chat_template(&req.messages, &req.tools, "off");
        reference
            .encode(template, false)
            .unwrap()
            .get_ids()
            .to_vec()
    };
    // Digits are isolated, so one extra digit always costs one token.
    let digits = 126_976 - (encode(&request(1)).len() - 1);
    let req = request(digits);
    let expected = encode(&req);
    assert_eq!(expected.len(), 126_976);
    let output_id = reference.token_to_id("7").unwrap();
    let mut backend = FlintBackend::new_for_model(
        fire,
        Box::new(move || {
            Ok(FullBudgetWorker {
                cached: 0,
                expected: Some(expected.clone()),
                output_id,
            })
        }),
        Qwen4,
        131_072,
        vec![reference.token_to_id("<|im_end|>").unwrap()],
        reference.get_vocab_size(true),
    );
    let err = backend.complete(&request(digits + 1)).unwrap_err();
    assert_eq!(err.status, 400);
    assert!(err.message.contains("exceeds context"));
    let result = backend.complete(&req).unwrap();
    assert_eq!(result["usage"]["total_tokens"], 131_072);
    assert_eq!(
        result["choices"][0]["message"]["content"],
        "7".repeat(4_096)
    );
    assert_eq!(result["choices"][0]["finish_reason"], "length");
}
