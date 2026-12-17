# Selecting the bundled Graff release on macOS

Run `scripts/heavy-build.sh cargo test -p harness-adapters --lib embedded_graff`.
The resolver fixture uses an isolated home, a temporary Harness bundle and synthetic Graff executables.

| ID | Input | Expected result | Test |
|---|---|---|---|
| CUR-1 | Native embedded Graff and a newer external Graff advertising the legacy `nanocua` origin | The bundled copy wins. Native alternatives still compete by version. | `embedded_graff_prefers_compatible_binary` |
| CUR-2 | Bundled 0.302.74.104 with its private alias, identical managed copy and newer external Graff without the alias | Only the bundled copy qualifies. | `embedded_graff_prefers_compatible_binary` |
| CUR-3 | Remove the alias, then point it at another executable without changing Graff | The cached probe cannot keep reporting the alias as valid. | `embedded_graff_prefers_compatible_binary` |
| CUR-4 | Graff lists a standalone command, extra arguments, wrong name, disabled entry or duplicate entries | Only one enabled nanocua command pointing to the exact private alias with the sole argument `mcp` qualifies. | `lists_private_alias_requires_one_exact_enabled_command` in harness-engine |
