//! Opt-in ACP servers. The curated commands are installed by the host owner.
//! Local ACP is one host-defined program, never a command supplied by a chat.
use super::*;

impl AcpHarness {
    pub fn gemini() -> Self {
        registry_agent(
            HarnessId::Gemini,
            "gemini",
            "GEMINI_ACP_EXECUTABLE",
            &["--acp"],
            "Install Gemini CLI or set GEMINI_ACP_EXECUTABLE.",
        )
    }

    pub fn github_copilot_cli() -> Self {
        registry_agent(
            HarnessId::GithubCopilotCli,
            "copilot",
            "COPILOT_ACP_EXECUTABLE",
            &["--acp"],
            "Install GitHub Copilot CLI or set COPILOT_ACP_EXECUTABLE.",
        )
    }

    pub fn local_acp() -> Self {
        registry_agent(
            HarnessId::LocalAcp,
            "local-acp",
            "CODEGRAFF_ACP_EXECUTABLE",
            &[],
            "Set CODEGRAFF_ACP_EXECUTABLE to the absolute path of a runnable ACP server.",
        )
    }

    pub fn with_registry_opt_in(
        mut self,
        enabled: impl Fn(HarnessId) -> bool + Send + Sync + 'static,
    ) -> Self {
        self.registry_opt_in = Some(Box::new(enabled));
        self
    }

    // Detection and launch resolve the same program. No version probes even
    // when multiple binaries are present. Local ACP never searches the PATH.
    pub(super) fn registry_launch(&self) -> Result<Launch, HarnessError> {
        let unavailable = || HarnessError::NotInstalled(self.spec.install_hint.into());
        let path = self
            .executable
            .clone()
            .or_else(|| std::env::var_os(self.spec.env_override).map(PathBuf::from))
            .or_else(|| {
                if self.spec.id == HarnessId::LocalAcp {
                    return None;
                }
                crate::executable::find_on_paths_matching_with(
                    self.spec.executable,
                    Vec::new(),
                    &|key| std::env::var_os(key),
                    crate::shell_env::login_shell_path().map(std::ffi::OsString::from),
                    crate::executable::Platform::current(),
                    |path| path.is_absolute() && crate::executable::runnable(path),
                )
            })
            .filter(|path| path.is_absolute() && crate::executable::runnable(path))
            .ok_or_else(unavailable)?;
        let program = crate::executable::validate_native_override(&path)?;
        if self.spec.id != HarnessId::LocalAcp {
            let args = self.launch_args(&program);
            return Ok(Launch::Program(program, args));
        }
        // Windows dispatches batch files through cmd.exe rather than preserving argv.
        #[cfg(windows)]
        if !program
            .extension()
            .is_some_and(|ext| ext.eq_ignore_ascii_case("exe") || ext.eq_ignore_ascii_case("com"))
        {
            return Err(unavailable());
        }
        let args = match std::env::var_os("CODEGRAFF_ACP_ARGS") {
            None => Vec::new(),
            Some(raw) => raw
                .to_str()
                .and_then(|s| serde_json::from_str::<Vec<String>>(s).ok())
                .filter(|args| !args.iter().any(|arg| arg.contains('\0')))
                .ok_or_else(|| {
                    HarnessError::NotInstalled(
                        "Set CODEGRAFF_ACP_ARGS to a JSON array of strings.".into(),
                    )
                })?,
        };
        Ok(Launch::Program(program, args))
    }
}

fn registry_agent(
    id: HarnessId,
    executable: &'static str,
    env_override: &'static str,
    args: &'static [&'static str],
    install_hint: &'static str,
) -> AcpHarness {
    AcpHarness::with_spec(AcpAgentSpec {
        id,
        display_name: harness_proto::mcp_agents::agent_name(id),
        executable,
        env_override,
        args,
        npm_package: None,
        archive: None,
        extra_paths: Vec::new,
        cli_executable: executable,
        cli_extra_paths: Vec::new,
        install_hint,
        models: || {
            vec![Model {
                id: "default".into(),
                label: "Agent default".into(),
                description: Some("Use the model configured in this agent.".into()),
                reasoning_levels: Vec::new(),
                options: Vec::new(),
                maker: None,
                billing: None,
                context: None,
            }]
        },
        steering_mode: SteeringMode::TurnBoundary,
        reasoning_levels: &[],
        prompt_transform: identity_transform,
        effort_values: default_effort_values,
        ladder_extras: &[],
        prompt_complete_extension: false,
        prompt_stall: None,
        stall_hint: "",
        effort_in_model_id: false,
        auth_method: None,
        skill_dirs: Vec::new,
        hidden_commands: &[],
    })
}
