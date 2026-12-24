///|
/// Resolves the JSONL session directory for a session cwd.
pub type SessionDirResolver = (String) -> String?

///|
/// Resolves custom tools for a session cwd.
pub type ToolsProvider = async (String) -> Array[@tools.ToolDefinition]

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
  tools_provider : ToolsProvider?
  version : String
  prompt_image : Bool
  global_agents_path : String?
  bash_background_after_s : Int32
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
  tools_provider~ : ToolsProvider? = None,
  version~ : String = "0.1.0",
  prompt_image~ : Bool = true,
  global_agents_path~ : String? = None,
  bash_background_after_s~ : Int32 = 300,
) -> AcpConfig {
  {
    llm_factory,
    session_dir,
    session_dirs,
    active_tools: active_tools.to_owned(),
    hosted_tools: hosted_tools.to_owned(),
    tools: tools.to_owned(),
    tools_provider,
    version,
    prompt_image,
    global_agents_path,
    bash_background_after_s,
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
