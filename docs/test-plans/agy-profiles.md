# Antigravity launch profiles

Set `CODEGRAFF_AGY_PROFILE` on the host before launching the engine. Each test runs the adapter against a synthetic agy executable under a temporary home, with its working directory in a separate project. The peer records only the launch path and protocol phase. There are no credentials, browsers, or provider connections. This is a host option with no new desktop controls.

| ID | Caller | Expected | Layer | Test |
| --- | --- | --- | --- | --- |
| AP1 | Start with a relative GEMINI_HOME, switch from default to studio-1 to second_team, then unset the profile | Both sign-in methods, live model discovery and a completed prompt use the same absolute home for each launch. The named profiles use separate codegraff-profiles subdirectories and their own business auth settings. The original home still uses personal auth. | ACP subprocess | `named_profiles_and_default_switch_without_moving_accounts` |
| AP2 | Set studio-1 without overriding GEMINI_HOME | Login, discovery and the prompt use ~/.gemini/codegraff-profiles/studio-1 regardless of project directory. | ACP subprocess | `named_profile_respects_standard_gemini_home` |
| AP3 | Supply an empty, whitespace, dot, parent, absolute or nested path as a profile | The login error names CODEGRAFF_AGY_PROFILE. Sign-in and discovery reject the name without contacting an account. | ACP refusal | `invalid_profiles_do_not_fall_back_to_personal_login` |

Run `scripts/heavy-build.sh cargo test -p harness-adapters --test agy_profiles`.
