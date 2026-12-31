///|
/// Resolves the JSONL session directory for a session cwd.
pub type SessionDirResolver = (String) -> String?

///|
/// Tools bound to one ACP session and the cleanup run when it closes.
pub(all) struct SessionTools {
  /// Tools registered for the session.
  tools : Array[@tools.ToolDefinition]
  /// Releases resources owned by the session's tools when the session closes;
  /// `None` when the tools own nothing to release.
  close : (async () -> Unit)?
  /// Session event listener installed after the session is created.
  listener : (async (@agent_session.AgentSessionEvent) -> Unit)?
}

///|
/// Builds the tools for one session when it starts or resumes, from its id and cwd.
pub type SessionToolsProvider = async (String, String) -> SessionTools

///|
/// Creates the LLM bound to one ACP session id.
pub type LlmFactory = (String) -> &@agent_loop.LLM raise

///|
/// Configuration injected by the CLI entry point.
struct AcpConfig {
  llm_factory : LlmFactory
  session_dir : SessionDirResolver
  session_dirs : () -> Array[String]
  active_tools : Array[String]
  hosted_tools : Array[@agent_loop.HostedTool]
  tools : Array[@tools.ToolDefinition]
  session_tools_provider : SessionToolsProvider?
  version : String
  prompt_image : Bool
  global_agents_path : String?
  bash_background_after_s : Int32
  append_system_prompt : String?
}

///|
/// Creates an ACP agent configuration.
pub fn AcpConfig::AcpConfig(
  llm_factory~ : LlmFactory,
  session_dir~ : SessionDirResolver = fn(_cwd) { None },
  session_dirs~ : () -> Array[String] = fn() { [] },
  active_tools~ : ArrayView[String] = [
    @coding_agent.BASH_TOOL_NAME,
    @coding_agent.CODEMODE_TOOL_NAME,
  ],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  tools~ : ArrayView[@tools.ToolDefinition] = [],
  session_tools_provider~ : SessionToolsProvider? = None,
  version~ : String = "0.1.0",
  prompt_image~ : Bool = true,
  global_agents_path~ : String? = None,
  bash_background_after_s~ : Int32 = 300,
  append_system_prompt~ : String? = None,
) -> AcpConfig {
  {
    llm_factory,
    session_dir,
    session_dirs,
    active_tools: active_tools.to_owned(),
    hosted_tools: hosted_tools.to_owned(),
    tools: tools.to_owned(),
    session_tools_provider,
    version,
    prompt_image,
    global_agents_path,
    bash_background_after_s,
    append_system_prompt,
  }
}

///|
/// Returns the LLM factory for this configuration.
pub fn AcpConfig::llm_factory(self : AcpConfig) -> LlmFactory {
  self.llm_factory
}

///|
/// Foreground timeout before bash moves a command to the background.
pub fn AcpConfig::bash_background_after_s(self : AcpConfig) -> Int32 {
  self.bash_background_after_s
}
