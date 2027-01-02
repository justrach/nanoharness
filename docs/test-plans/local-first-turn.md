# Local model tool calls on the first turn

The tests exercise the engine's OpenAI request validator, native chat templates, response parsers and JSON/SSE output. A scripted worker records prompts and returns synthetic model tokens with the native end marker. No tool, command or model runs. The synthetic catalog narrows Graff's `rlm(code)` and `shell(command)` to one required string each.

| Id | The user or caller | Then | Layer | Test |
|---|---|---|---|---|
| LT-1 | Offers a single flat function on Glimmer | The prompt shows the exact recipient and matching ATEM invocation. No invented dotted names appear. | Template | `glimmer_uses_the_declared_name_in_both_positions` |
| LT-2 | Offers a single flat function on Inkling | The prompt explains the native invocation marker, exact function name and JSON argument object. With tools off there is no invocation example. | Template | `inkling_shows_a_flat_native_invocation` |
| LT-3 | Gets a valid Glimmer call or the undeclared `rlm.rlm` alias | An exact name, including a declared dotted name, takes one generation. An alias triggers one corrective prompt. Only the fresh call and arguments appear in JSON and SSE. | Backend | `glimmer_retries_an_alias_without_rewriting_it` |
| LT-4 | Gets a stopped Inkling invocation with incomplete nested shell JSON | One corrective prompt can obtain a fresh, flat call. A real token-limit cut cannot execute any partial call. | Backend | `inkling_retries_a_broken_shell_invocation` |
| LT-5 | Requires a function and gets ordinary prose, including a specifically named choice | Retry once with the same permitted functions. A named choice cannot be satisfied by a different function from the original catalog. | Request and backend | `required_and_forced_choices_survive_correction` |
| LT-6 | Gets a second invalid attempt after a required tool was absent | Fail after two generations. Reject wrong names, nested arguments, missing fields and extra fields on the retry. | Failure | `a_failed_correction_stops_after_one_retry` |
| LT-7 | Receives a Glimmer recipient mismatch, broken envelope or mixed batch | No call from that response is executable, including an otherwise valid sibling. | Parser | `glimmer_rejects_misdirected_or_partial_batches` |
| LT-8 | Reads prose or markup in a tool observation, or disables tools | No correction or tool action occurs. Markup addressed to the user or commentary remains text. | Backend | `ordinary_text_and_disabled_tools_never_trigger_repair` |

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib local_first_turn`. A corrected reply must pass the same tool restrictions as the original. The fixtures deliberately change the argument on retry to detect attempts to extract or rewrite a rejected call.
