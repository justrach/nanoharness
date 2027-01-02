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
| LT-9 | Gets a positional Inkling array with the right function name and a valid argument object | Reject the array. Only the new object from one correction reaches JSON and SSE. | Backend | `inkling_rejects_positional_invocation` |
| LT-10 | Gets an Inkling object with repeated name, args or command fields, including an escaped spelling of command | Reject the ambiguous object and keep the rejected content out of the retry prompt and reply. | Backend | `inkling_rejects_duplicate_invocation_fields` |
| LT-11 | Has just enough room for the corrected prompt plus reserved output, then one token less | The exact fit succeeds. A one-token overflow returns a context error before the second generation. | Boundary | `correction_respects_exact_context_capacity` |
| LT-12 | Gets an ATEM recipient mismatch between functions with identical parameters, two envelopes in one message, a nested invoke, duplicate parameters or trailing prose | Reject the whole message even when a single call would pass the argument schema. | Parser | `glimmer_rejects_ambiguous_atem_envelopes` |
| LT-13 | Receives two complete Glimmer tool messages with parallel calls enabled or disabled | When allowed, preserve both calls with distinct IDs. Otherwise accept only a fresh single call or stop after one failed correction. | Backend | `glimmer_parallel_limit_applies_to_both_attempts` |

Run `scripts/heavy-build.sh cargo test -p harness-engine --lib local_first_turn`. A corrected reply must pass the same tool restrictions as the original. The fixtures deliberately change the argument on retry to detect attempts to extract or rewrite a rejected call.

## Independent checks

LT-9 reproduced a bug before the fix. Serde accepted an array of positional values as an invocation struct. The worker generated once and the backend accepted the malformed response. With the explicit object check the backend asks for a fresh invocation and returns only that call.

Seven independent changes to `flint_protocol.rs` at `954d9aa6` were grouped in one filtered build. Seven distinct tests failed and six passed. All seven changes were detected, with zero survivors. After restoring the source byte for byte, all 13 tests passed the filtered Cargo run and 20 consecutive runs of the test binary.

| Temporary change | Test that detected it | Observed failure |
|---|---|---|
| Prefix the example recipient with `example.` | LT-1 | No exact `to=rlm` in the prompt |
| Let a forced choice return prose | LT-5 | The named choice ended after one generation |
| Permit a positional array instead of an object | LT-9 | The array was accepted without correction |
| Keep the last of two identical argument keys | LT-10 | A repeated command was accepted without correction |
| Reject an exact context fit using `>=` | LT-11 | The exact fit stopped before correction |
| Skip the recipient and invoke name comparison | LT-12 | The parser accepted `to=notes` paired with `invoke name="rlm"`. LT-7 alone missed this change because its two tools have different schemas. |
| Omit the parallel-call restriction from the correction decision | LT-13 | Two calls stopped the request before a fresh single call could be generated |
