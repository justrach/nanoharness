# Opt-in ACP agents on desktop

The [ACP registry](https://cdn.agentclientprotocol.com/registry/v1/latest/registry.json) lists Gemini CLI 0.74.1 and GitHub Copilot 1.0.129 with the argument `--acp`. The tests use the pinned package names in `protocol/desktop/registry-agent.json`. They run offline with a synthetic ACP process, isolated home and empty inherited environment.

Local ACP is one slot per host. Its executable comes from `CODEGRAFF_ACP_EXECUTABLE` and its optional arguments from `CODEGRAFF_ACP_ARGS` as a JSON array of strings. The chat only needs the agent ID.

| Id | User or caller | Expected result | Layer | Test |
|---|---|---|---|---|
| RA1 | Looks up an agent by ID | All three IDs round-trip and start off. Manual installation uses pinned packages for Gemini and Copilot only. | Rule | `registry_agent_ids_and_installation` |
| RA2 | Opens Settings → Agents on a host with all three CLIs, then switches on Local ACP while offline | Rows and setup hints match the shared vector. The switch reports that the engine is offline. | UI tree | `Settings › Agents: registry agent names, setup and off-by-default toggles` |
| RA3 | Tries to enable Local ACP without an executable, with a relative path, or with malformed, scalar or mixed-type arguments | The host reports unavailable, refuses opt-in and never starts the executable. | Refusal | `launch::registry_agent_unavailable` |
| RA4 | Enables each detected agent, restarts the engine and sends a prompt | Settings launches no agent. Opt-in survives restart. The chosen adapter streams a reply and completes over stdio. Each curated CLI receives exactly `--acp`. | State and transport | `launch::registry_agent_session` |
| RA5 | Configures Local ACP with a path containing spaces, with and without an argument array | Spaces, punctuation, Unicode, dollar signs and wildcards arrive literally. Omitting the array passes zero arguments. | Transport | `launch::registry_agent_session` |
| RA6 | Opens Settings → Agents before configuring Local ACP | Both curated agents are visible. Local ACP shows the variable to set. | Scene | `registry-agent.json` |
| RA7 | Asks for models or starts a turn before enabling an agent, or keeps a resolved adapter after switching that agent off | Both calls fail before the executable starts. The check applies to all three agents, including an adapter resolved while enabled. | Refusal | `launch::registry_agent_requires_current_opt_in` |
