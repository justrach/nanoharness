# Graff request attribution

A temporary executable stands in for each agent. Its child records just the
three Graff variables in an isolated home. The OpenCode launcher may probe
its own loopback port during startup. No provider or gateway is contacted.
These tests cover the app's launch environment. Graff controls which headers
it ultimately sends.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| RT-1 | Starts Graff after naming the device | The app tag is `harness/<version> graff`. The device name is trimmed and clearing it removes the default. | Rule | `graff_gets_the_harness_version_and_device_name` |
| RT-2 | Starts Graff chat and requests a title | Chat uses `graff`, the dedicated title call uses `graff title`, and both keep the configured device. | Launch | `request_tags_identify_each_launcher` |
| RT-3 | Launches Claude, Codex, Cursor, OpenCode or Pi | A descendant inherits `harness/<version> <launcher>` without an app-supplied device name. The ASCII tag fits 64 bytes and contains no chat, submission, prompt or path data. | Launch | `request_tags_identify_each_launcher` |
| RT-4 | Launches Grok, Devin, Hermes, Antigravity, Exo, Gemini, GitHub Copilot CLI or a local ACP executable | The same rules hold, including the stable `local-acp` label for a custom path. | Launch | `request_tags_identify_each_launcher` |
| RT-5 | Sets either `GRAFF_HOST_APP` or `GRAFF_DEVICE_NAME` | The explicit value survives direct and nested launches. The other field still follows its own default. | Override | `request_tags_respect_independent_overrides` |
| RT-6 | Sets `GRAFF_CLIENT_TAGS=off` | The switch survives direct, title and nested launches. Neither app nor device defaults are added. | Opt-out | `request_tags_off_suppresses_synthesized_values` |
| RT-7 | Sets `GRAFF_CLIENT_TAGS` | `off`, `0` and `false` disable defaults regardless of case or surrounding whitespace. Other values leave them enabled. | Rule | `client_tag_opt_out_values` |

Run from the repository root. The subprocess tests use a Unix shell.

```sh
scripts/heavy-build.sh cargo test -p harness-adapters --lib acp::graff_client
scripts/heavy-build.sh cargo test -p harness-adapters --test request_tags
```
