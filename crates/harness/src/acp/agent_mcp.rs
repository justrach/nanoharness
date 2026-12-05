//! What the ACP agents other than graff are given of MCP servers
//! (docs/test-plans/mcp-agents.md): the narrow `harness mcp` entry
//! (`propose_mcp_server` only, `HARNESS_MCP_PROFILE=propose`) and the
//! person's user-level servers the engine hands the run, by the shared
//! rule (`harness_proto::mcp_agents`).
//!
//! The agent's own servers win a name clash (A3), so the engine asks
//! [`own_server_names`] first. Each reader follows the agent's documented
//! config file; none of these formats was checked against a real agent
//! (the plan's "not verified" list).
//!
//! STUB (test author): every function returns a wrong value until the
//! implementer writes it.

use std::path::Path;

use harness_proto::HarnessId;

/// The names of `agent`'s own configured MCP servers, sorted, from its
/// user-level file under `home` and its project file under `cwd`:
///
/// - Grok: `~/.grok/config.toml`, `./.grok/config.toml`
///   (`[mcp_servers.<name>]` tables);
/// - Devin: `~/.config/devin/mcp_config.json`, `./.devin/mcp_config.json`,
///   `./.devin/mcp_config.local.json` (`mcpServers` keys);
/// - Hermes: `~/.hermes/config.yaml` (`mcp_servers` keys);
/// - Antigravity: `~/.gemini/config/mcp_config.json`,
///   `./.agents/mcp_config.json` (`mcpServers` keys).
///
/// Every other agent, and a file that is missing or doesn't read: none.
pub fn own_server_names(agent: HarnessId, home: &Path, cwd: Option<&Path>) -> Vec<String> {
    let _ = (agent, home, cwd);
    // STUB
    Vec::new()
}
