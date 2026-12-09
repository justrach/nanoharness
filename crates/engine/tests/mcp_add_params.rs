//! Settings › MCP servers' three methods given params of the wrong shape
//! (docs/test-plans/mcp-add-server.md, "Breaker"). A paste carries secrets,
//! and serde's own words quote a value it can't read (`unknown variant
//! `…``, `invalid type: integer `…``): none of that may come back to the
//! caller, whose page shows the error as it is. Its own binary, so the
//! temp `HOME` it sets can't reach another test. Synthetic values only.

use std::sync::Arc;

use harness_adapters::mock::MockHarness;
use harness_engine::{EngineCore, HarnessRegistry};
use harness_proto::HarnessId;
use harness_rpc::{RpcError, RpcService, methods};
use serde_json::json;

#[tokio::test(flavor = "multi_thread")]
async fn wrong_typed_params_never_quote_a_value_back() {
    let dir = tempfile::tempdir().unwrap();
    let home = dir.path().join("home");
    std::fs::create_dir_all(&home).unwrap();
    // SAFETY: the only test in this binary, before the engine starts.
    unsafe {
        std::env::set_var("HOME", &home);
        std::env::set_var("CODEX_HOME", home.join("codex"));
        std::env::set_var("CLAUDE_CONFIG_DIR", home.join("claude"));
        std::env::set_var("GEMINI_HOME", home.join("gemini"));
    }
    let registry = HarnessRegistry::new();
    registry.register(Arc::new(MockHarness { script: vec![] }));
    let core = EngineCore::assemble(
        &dir.path().join("data"),
        Arc::new(registry),
        HarnessId::Mock,
        None,
    )
    .expect("engine core assembles");
    let rpc = core.rpc_service();
    let cases = [
        (
            methods::PREVIEW_MCP_SERVER,
            json!({ "text": "https://mcp.example.test/sse", "scope": "synthetic-scope-secret" }),
        ),
        (
            methods::PREVIEW_MCP_SERVER,
            json!({ "text": 271828182845u64, "scope": "user" }),
        ),
        (
            methods::PREVIEW_MCP_SERVER,
            json!({ "text": "https://mcp.example.test/sse", "scope": "user", "cwd": 314159265358u64 }),
        ),
        (
            methods::ADD_MCP_SERVER,
            json!({ "previewId": 161803398874u64 }),
        ),
        (
            methods::REMOVE_MCP_SERVER,
            json!({ "name": "acme-docs", "scope": "synthetic-scope-secret" }),
        ),
        (
            methods::REMOVE_MCP_SERVER,
            json!({ "name": 141421356237u64, "scope": "user" }),
        ),
    ];
    for (method, params) in cases {
        let shown = match rpc.handle(method, params.clone()).await {
            Err(RpcError::BadParams(e)) => e,
            Err(other) => panic!("{method} {params}: not a params refusal: {other}"),
            Ok(_) => panic!("{method} {params}: accepted"),
        };
        for value in [
            "synthetic-scope-secret",
            "271828182845",
            "314159265358",
            "161803398874",
            "141421356237",
        ] {
            assert!(
                !shown.contains(value),
                "{method}: the refusal quotes {value}: {shown}"
            );
        }
        assert!(
            shown.contains(method),
            "{method}: the refusal names the method: {shown}"
        );
    }
}
