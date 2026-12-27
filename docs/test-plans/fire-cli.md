# Fire engine CLI compatibility

Use the existing Clap binary as the reference for the Fire migration. Each case invokes `harness-engine` with a clean environment, disposable home and closed stdin. Success means exit 0 and stdout only; rejection means exit 2 and stderr only. Neither may write state. Only parser exits are exercised, never a running engine, bridge or GUI.

| Id | Caller | Required result | Layer | Test |
|---|---|---|---|---|
| FC1 | Ask for `--help`, `-h` or `help` | List both commands and the help and version options | CLI | `root_help_lists_commands_and_options` |
| FC2 | Ask for `--version` or `-V` | Print the engine name and package version | CLI | `version_reports_the_engine_package` |
| FC3 | Ask for either command's `--help`, `-h` or `help <command>` | Show the requested command and help flag; only headless offers `--opt-in` | CLI | `subcommand_help_scopes_opt_in_to_headless` |
| FC4 | Put `--opt-in=id` or repeated `--opt-in ID` before headless help | Accept both forms and print headless help | CLI | `headless_accepts_attached_and_repeated_opt_ins_before_help` |
| FC5 | Omit the command | Reject and list both commands | failure | `missing_command_prints_usage_as_an_error` |
| FC6 | Omit an opt-in value at end of input, before help or after a valid opt-in | Reject and identify `--opt-in` | failure | `opt_in_requires_a_value_even_before_help` |
| FC7 | Supply an unknown command, help topic, flag, extra operand or option in the wrong scope | Reject and identify the offending input | failure | `invalid_arguments_name_the_rejected_input` |
| FC8 | Parse a separator, a command as opt-in data, a missing value or a wrong-scope option | Preserve the service across `--`; inputs must not authorize another service. | parser | `separator_preserves_service_and_opt_ins_never_select_one` |

Before the port, all seven original tests failed against an inert exit-0 stub (missing output or wrong status). All 26 invocations passed in each of 20 runs against the Clap baseline on macOS arm64, using `rustc --test` with the existing build artifacts.

The original Fire proof rejected 7 of 12 mutations. Constraining the incoming transitions to the option, separator and missing-command states caught all five remaining mutants: missing command succeeding, wrong-scope opt-in, unknown command promotion, switching service at `--`, and missing-value help bypass. FC8 probes the same paths without starting a service.

Run `scripts/heavy-build.sh cargo test --locked -p harness-engine --bin harness-engine --test fire_cli` from the repository root.
