//! Synthetic native turns through request validation, generation and SSE.
use super::*;
use NativeModelKind::{Glimmer, GlimmerInt8, Inkling};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

const TASK: &str = "Print the word ready once.";
const GLIMMER_CALL: &str = r#" to=rlm<|message|><atem:function_calls>
<atem:invoke name="rlm">
<atem:parameter name="code">print("ready")</atem:parameter>
</atem:invoke>
</atem:function_calls><|eot|>"#;
const INKLING_CALL: &str = r#"<|message_model|>shell<|content_invoke_tool_json|>{"name":"shell","args":{"command":"printf ready"}}<|end_message|><|content_model_end_sampling|>"#;
const INKLING_CUT: &str = r#"<|message_model|>shell<|content_invoke_tool_json|>{"name":"shell","args":{"command":{"command":"printf STALE"}"#;
const INKLING_TEXT: &str =
    "<|message_model|><|content_text|>Ready.<|end_message|><|content_model_end_sampling|>";

fn tool(name: &str, key: &str) -> Value {
    json!({"type":"function","function":{"name":name,"parameters":{
        "type":"object", "properties":{(key):{"type":"string"}},
        "required":[key], "additionalProperties":false
    }}})
}

fn request(kind: NativeModelKind, tools: Vec<Value>, choice: Value) -> ValidatedRequest {
    validate_request_for_model(
        &json!({
            "model":kind.model_id(),
            "messages":[{"role":"user","content":TASK}],
            "tools":tools, "tool_choice":choice, "stream":true
        }),
        512,
        kind,
    )
    .unwrap()
}

#[test]
fn glimmer_uses_the_declared_name_in_both_positions() {
    for (name, key) in [("rlm", "code"), ("shell", "command")] {
        let req = request(GlimmerInt8, vec![tool(name, key)], json!("auto"));
        let prompt = render_glimmer_chat_template(&req.messages, &req.tools, "low");
        assert!(!prompt.contains("example_tool_name_1.example_function_name_1"));
        assert!(!prompt.contains(&format!("{name}.{name}")));
        assert!(prompt.contains(&format!("to={name}")));
        assert!(prompt.contains(&format!(r#"<atem:invoke name="{name}">"#)));
        assert!(prompt.ends_with("<|start|>assistant"));
    }
}

#[test]
fn inkling_shows_a_flat_native_invocation() {
    for (name, key) in [("shell", "command"), ("rlm", "code")] {
        let req = request(Inkling, vec![tool(name, key)], json!("auto"));
        let prompt = render_inkling_chat_template(&req.messages, &req.tools, "low");
        assert!(prompt.starts_with("<|message_system|>tool_declare<|content_xml|>"));
        assert!(prompt.contains("content_invoke_tool_json"));
        let compact = prompt.replace(' ', "");
        assert!(compact.contains(&format!(r#""name":"{name}","args":{{"#)));
        assert!(!prompt.contains(&format!("{name}.{name}")));
        let plain = render_inkling_chat_template(&req.messages, &[], "low");
        assert!(!plain.contains("content_invoke_tool_json"));
    }
}

/// One byte per token. Zero is reserved for the model's native EOS.
#[derive(Clone, Copy)]
struct Bytes(&'static str);

impl FlintTokenizer for Bytes {
    fn encode(&self, text: &str) -> Result<Vec<u32>, String> {
        Ok(text.replace(self.0, "\0").bytes().map(u32::from).collect())
    }

    fn decode(&self, ids: &[u32]) -> Result<String, String> {
        let bytes = ids.iter().map(|&id| id as u8).collect();
        Ok(String::from_utf8(bytes)
            .map_err(|e| e.to_string())?
            .replace('\0', self.0))
    }
}

struct Script {
    prompts: Vec<String>,
    replies: VecDeque<Vec<u32>>,
}

struct Worker {
    tokenizer: Bytes,
    script: Arc<Mutex<Script>>,
    cache: Vec<u32>,
}

impl FlintWorker for Worker {
    fn request(&mut self, req: &WorkerRequest) -> Result<WorkerResponse, String> {
        if req.reset {
            self.cache.clear();
        }
        let before = self.cache.len() as u32;
        self.cache.extend_from_slice(&req.tokens);
        let tokens = if req.max_tokens == 0 {
            vec![]
        } else {
            let mut script = self.script.lock().unwrap();
            script.prompts.push(self.tokenizer.decode(&self.cache)?);
            script
                .replies
                .pop_front()
                .expect("unexpected extra generation")
        };
        self.cache.extend_from_slice(&tokens);
        Ok(WorkerResponse {
            id: req.id,
            eos: tokens.last() == Some(&0),
            cache_before: before,
            cache_after: self.cache.len() as u32,
            prefill_tokens: req.tokens.len(),
            decode_forward_tokens: tokens.len(),
            reused_prefix_tokens: before,
            prefill_seconds: 0.01,
            decode_seconds: 0.02,
            kv_allocated_bytes: 1024,
            kv_valid_bytes: 512,
            kv_storage: "bf16".into(),
            tokens,
        })
    }

    fn close(&mut self, _: bool) {}
}

fn generate(
    kind: NativeModelKind,
    req: &ValidatedRequest,
    replies: &[&str],
) -> (Result<Value, AdapterError>, Vec<String>) {
    generate_with_context(kind, req, replies, 32_768)
}

fn generate_with_context(
    kind: NativeModelKind,
    req: &ValidatedRequest,
    replies: &[&str],
    context: u32,
) -> (Result<Value, AdapterError>, Vec<String>) {
    let tokenizer = Bytes(if kind == Inkling {
        "<|content_model_end_sampling|>"
    } else {
        "<|eot|>"
    });
    let script = Arc::new(Mutex::new(Script {
        prompts: Vec::new(),
        replies: replies
            .iter()
            .map(|s| tokenizer.encode(s).unwrap())
            .collect(),
    }));
    let shared = Arc::clone(&script);
    let mut backend = FlintBackend::new_for_model(
        tokenizer,
        Box::new(move || {
            Ok(Worker {
                tokenizer,
                script: Arc::clone(&shared),
                cache: Vec::new(),
            })
        }),
        kind,
        context,
        vec![0],
        256,
    );
    let result = backend.complete(req);
    let prompts = std::mem::take(&mut script.lock().unwrap().prompts);
    (result, prompts)
}

fn assert_correction(prompts: &[String], name: &str, key: &str) {
    assert_eq!(prompts.len(), 2, "one corrective generation");
    assert_ne!(
        prompts[0], prompts[1],
        "greedy decoding needs a changed prompt"
    );
    for prompt in prompts {
        assert!(prompt.contains(TASK));
        assert!(prompt.contains(&format!("\"{name}\"")));
        assert!(prompt.contains(&format!("\"{key}\"")));
    }
}

fn assert_call(out: Value, name: &str, args: Value) {
    let choice = &out["choices"][0];
    assert_eq!(choice["finish_reason"], "tool_calls");
    let calls = choice["message"]["tool_calls"].as_array().unwrap();
    assert_eq!(calls.len(), 1);
    let call = &calls[0];
    assert_eq!(call["function"]["name"], name);
    assert_eq!(
        serde_json::from_str::<Value>(call["function"]["arguments"].as_str().unwrap()).unwrap(),
        args
    );
    assert!(!out.to_string().contains("STALE"));
    let events = sse_events(&out, true);
    assert!(!json!(events).to_string().contains("STALE"));
    let streamed: Vec<_> = events
        .iter()
        .filter_map(|e| e["choices"][0]["delta"]["tool_calls"].as_array())
        .flatten()
        .collect();
    assert_eq!(streamed.len(), 1);
    assert_eq!(streamed[0]["id"], call["id"]);
    assert_eq!(streamed[0]["function"], call["function"]);
}

#[test]
fn glimmer_retries_an_alias_without_rewriting_it() {
    let alias = GLIMMER_CALL
        .replace("rlm", "rlm.rlm")
        .replace("ready", "STALE");
    for kind in [GlimmerInt8, Glimmer] {
        let req = request(kind, vec![tool("rlm", "code")], json!("auto"));
        let expected = json!({"code":r#"print("ready")"#});
        let (first, prompts) = generate(kind, &req, &[GLIMMER_CALL]);
        assert_eq!(prompts.len(), 1);
        assert_call(first.unwrap(), "rlm", expected.clone());
        let (out, prompts) = generate(kind, &req, &[&alias, GLIMMER_CALL]);
        assert_correction(&prompts, "rlm", "code");
        assert_call(out.unwrap(), "rlm", expected);

        let exact = request(kind, vec![tool("notes.show", "code")], json!("auto"));
        let declared = GLIMMER_CALL.replace("rlm", "notes.show");
        let (out, prompts) = generate(kind, &exact, &[&declared]);
        assert_eq!(prompts.len(), 1);
        assert_call(
            out.unwrap(),
            "notes.show",
            json!({"code":r#"print("ready")"#}),
        );
    }
}

#[test]
fn inkling_retries_a_broken_shell_invocation() {
    let req = request(Inkling, vec![tool("shell", "command")], json!("auto"));
    let mut short = req.clone();
    short.budget = INKLING_CUT.len() as u32;
    let (cut, _) = generate(Inkling, &short, &[INKLING_CUT]);
    let cut = cut.unwrap();
    assert_eq!(cut["choices"][0]["finish_reason"], "length");
    assert!(cut["choices"][0]["message"].get("tool_calls").is_none());

    let stopped = format!("{INKLING_CUT}<|end_message|><|content_model_end_sampling|>");
    let (out, prompts) = generate(Inkling, &req, &[&stopped, INKLING_CALL]);
    assert_correction(&prompts, "shell", "command");
    assert_call(out.unwrap(), "shell", json!({"command":"printf ready"}));
}

fn assert_invalid_inkling_payload(payload: &str) {
    let req = request(Inkling, vec![tool("shell", "command")], json!("auto"));
    let invalid = format!(
        "<|message_model|>shell<|content_invoke_tool_json|>{payload}<|end_message|><|content_model_end_sampling|>"
    );
    let (out, prompts) = generate(Inkling, &req, &[&invalid, INKLING_CALL]);
    assert_correction(&prompts, "shell", "command");
    assert!(!prompts[1].contains("STALE"));
    assert_call(out.unwrap(), "shell", json!({"command":"printf ready"}));
}

#[test]
fn inkling_rejects_positional_invocation() {
    assert_invalid_inkling_payload(r#"["shell",{"command":"printf STALE"}]"#);
}

#[test]
fn inkling_rejects_duplicate_invocation_fields() {
    for payload in [
        r#"{"name":"other","name":"shell","args":{"command":"printf STALE"}}"#,
        r#"{"name":"shell","args":{},"args":{"command":"printf STALE"}}"#,
        r#"{"name":"shell","args":{"command":"one","command":"printf STALE"}}"#,
        r#"{"name":"shell","args":{"comm\u0061nd":"one","command":"printf STALE"}}"#,
    ] {
        assert_invalid_inkling_payload(payload);
    }
}

#[test]
fn correction_respects_exact_context_capacity() {
    let req = request(Inkling, vec![tool("shell", "command")], json!("required"));
    let replies = [INKLING_TEXT, INKLING_CALL];
    let (out, prompts) = generate(Inkling, &req, &replies);
    assert_correction(&prompts, "shell", "command");
    assert_call(out.unwrap(), "shell", json!({"command":"printf ready"}));
    let tokenizer = Bytes("<|content_model_end_sampling|>");
    let capacity = tokenizer.encode(&prompts[1]).unwrap().len() as u32 + req.budget;
    let (out, prompts) = generate_with_context(Inkling, &req, &replies, capacity);
    assert_correction(&prompts, "shell", "command");
    assert_call(out.unwrap(), "shell", json!({"command":"printf ready"}));
    let (out, prompts) = generate_with_context(Inkling, &req, &[INKLING_TEXT], capacity - 1);
    let err = out.unwrap_err();
    assert_eq!(err.status, 400);
    assert!(err.message.contains("context"));
    assert_eq!(prompts.len(), 1);
}

#[test]
fn required_and_forced_choices_survive_correction() {
    let forced = json!({"type":"function","function":{"name":"shell"}});
    for choice in [json!("required"), forced.clone()] {
        let req = request(
            Inkling,
            vec![tool("rlm", "code"), tool("shell", "command")],
            choice.clone(),
        );
        let (out, prompts) = generate(Inkling, &req, &[INKLING_TEXT, INKLING_CALL]);
        assert_correction(&prompts, "shell", "command");
        assert_call(out.unwrap(), "shell", json!({"command":"printf ready"}));
        if choice == forced {
            assert!(prompts.iter().all(|p| !p.contains("\"rlm\"")));
            let other = INKLING_CALL
                .replace("shell", "rlm")
                .replace("command", "code");
            let (out, prompts) = generate(Inkling, &req, &[INKLING_TEXT, &other]);
            assert_eq!(prompts.len(), 2);
            assert_eq!(out.unwrap_err().status, 502);
        }
    }
}

#[test]
fn a_failed_correction_stops_after_one_retry() {
    let req = request(Inkling, vec![tool("shell", "command")], json!("required"));
    for second in [
        INKLING_TEXT.to_owned(),
        INKLING_CALL.replace("shell", "shell.shell"),
        INKLING_CALL.replace(r#""name":"shell""#, r#""name":"bash""#),
        INKLING_CALL.replace(r#""printf ready""#, r#"{"command":"printf ready"}"#),
        INKLING_CALL.replace(r#""command":"printf ready""#, ""),
        INKLING_CALL.replace(r#""printf ready""#, r#""printf ready","extra":1"#),
    ] {
        let (out, prompts) = generate(Inkling, &req, &[INKLING_TEXT, &second]);
        assert_eq!(prompts.len(), 2, "{second}");
        let err = out.unwrap_err();
        assert_eq!(err.status, 502, "{second}");
        assert!(err.message.contains("No action ran") && err.message.contains("try again"));
    }
    let req = request(GlimmerInt8, vec![tool("rlm", "code")], json!("required"));
    let wrong = GLIMMER_CALL.replace("rlm", "rlm.rlm");
    let (out, prompts) = generate(
        GlimmerInt8,
        &req,
        &[" to=user<|message|>Ready.<|eot|>", &wrong],
    );
    assert_eq!(prompts.len(), 2);
    assert_eq!(out.unwrap_err().status, 502);
}

#[test]
fn glimmer_rejects_misdirected_or_partial_batches() {
    let tools = [tool("rlm", "code"), tool("shell", "command")];
    let mixed = format!(
        "{}<|eom|><|start|>assistant{}",
        GLIMMER_CALL.trim_end_matches("<|eot|>"),
        GLIMMER_CALL.replace("rlm", "rlm.rlm")
    );
    for raw in [
        GLIMMER_CALL.replace("to=rlm", "to=rlm.rlm"),
        GLIMMER_CALL.replace("to=rlm", "to=shell"),
        GLIMMER_CALL.replace("</atem:function_calls>", ""),
        mixed,
    ] {
        if let Ok(parsed) = parse_glimmer_completion(&raw, &tools, true) {
            assert!(parsed.tool_calls.is_empty(), "{raw}");
        }
    }
}

#[test]
fn glimmer_rejects_ambiguous_atem_envelopes() {
    // Both recipients accept code, so a mismatch cannot fail on schema alone.
    let tools = [tool("rlm", "code"), tool("notes", "code")];
    let block = GLIMMER_CALL
        .split_once("<|message|>")
        .unwrap()
        .1
        .trim_end_matches("<|eot|>");
    for invalid in [
        GLIMMER_CALL.replace("to=rlm", "to=notes"),
        GLIMMER_CALL.replace(block, &format!("{block}\n{block}")),
        GLIMMER_CALL.replace("print", "<atem:invoke name=\"notes\">print"),
        GLIMMER_CALL.replace(
            "</atem:invoke>",
            r#"<atem:parameter name="code">two</atem:parameter></atem:invoke>"#,
        ),
        GLIMMER_CALL.replace("</atem:function_calls>", "</atem:function_calls> extra"),
    ] {
        let parsed = parse_glimmer_completion(&invalid, &tools, true).unwrap();
        assert!(parsed.tool_calls.is_empty(), "{invalid}");
    }
}

#[test]
fn glimmer_parallel_limit_applies_to_both_attempts() {
    let mut req = request(Glimmer, vec![tool("rlm", "code")], json!("auto"));
    let pair = format!(
        "{}<|eom|><|start|>assistant{}",
        GLIMMER_CALL
            .trim_end_matches("<|eot|>")
            .replace("ready", "STALE"),
        GLIMMER_CALL,
    );
    let (out, prompts) = generate(Glimmer, &req, &[&pair]);
    assert_eq!(prompts.len(), 1);
    let out = out.unwrap();
    let calls = out["choices"][0]["message"]["tool_calls"]
        .as_array()
        .unwrap();
    assert_eq!(calls.len(), 2);
    assert_ne!(calls[0]["id"], calls[1]["id"]);

    req.parallel_tool_calls = false;
    let (out, prompts) = generate(Glimmer, &req, &[&pair, GLIMMER_CALL]);
    assert_correction(&prompts, "rlm", "code");
    assert!(!prompts[1].contains("STALE"));
    assert_call(out.unwrap(), "rlm", json!({"code":r#"print("ready")"#}));
    let (out, prompts) = generate(Glimmer, &req, &[&pair, &pair]);
    assert_eq!(prompts.len(), 2);
    assert_eq!(out.unwrap_err().status, 502);
}

#[test]
fn ordinary_text_and_disabled_tools_never_trigger_repair() {
    let ink = request(Inkling, vec![tool("shell", "command")], json!("auto"));
    let (out, _) = generate(Inkling, &ink, &[INKLING_TEXT]);
    assert_eq!(out.unwrap()["choices"][0]["message"]["content"], "Ready.");
    let prose = INKLING_TEXT.replace("Ready.", "The marker is <|content_invoke_tool_json|>.");
    let (out, _) = generate(Inkling, &ink, &[&prose]);
    assert_eq!(
        out.unwrap()["choices"][0]["message"]["content"],
        "The marker is <|content_invoke_tool_json|>."
    );
    let disabled = request(GlimmerInt8, vec![tool("rlm", "code")], json!("none"));
    let (out, _) = generate(GlimmerInt8, &disabled, &[GLIMMER_CALL]);
    if let Ok(reply) = out {
        assert!(reply["choices"][0]["message"].get("tool_calls").is_none());
    }
    let mut req = request(GlimmerInt8, vec![tool("rlm", "code")], json!("auto"));
    req.messages = normalize_messages(Some(&json!([
        {"role":"user", "content":"Explain the tool example in the notes."},
        {"role":"assistant", "tool_calls":[{"type":"function","id":"one",
            "function":{"name":"rlm","arguments":{"code":"print(notes)"}}}]},
        {"role":"tool","tool_call_id":"one","content":GLIMMER_CALL}
    ])))
    .unwrap();
    let (out, _) = generate(
        GlimmerInt8,
        &req,
        &[" to=user<|message|>It prints ready.<|eot|>"],
    );
    let out = out.unwrap();
    assert_eq!(out["choices"][0]["finish_reason"], "stop");
    assert!(out["choices"][0]["message"].get("tool_calls").is_none());
    for role in ["user", "commentary"] {
        let example = GLIMMER_CALL
            .replace("to=rlm", &format!("to={role}"))
            .replace("<|message|>", "<|message|>Example markup:\n");
        let (out, _) = generate(GlimmerInt8, &req, &[&example]);
        let out = out.unwrap();
        let message = &out["choices"][0]["message"];
        assert!(message.get("tool_calls").is_none());
        assert!(
            message["content"]
                .as_str()
                .unwrap()
                .contains("Example markup:")
        );
    }
}
