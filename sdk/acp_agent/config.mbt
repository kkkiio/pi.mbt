///|
/// Resolves the JSONL session directory for a session cwd.
pub type SessionDirResolver = (String) -> String?

///|
/// Resolves custom tools for a session cwd.
pub type ToolsProvider = async (String) -> Array[@tools.ToolDefinition]

///|
/// Configuration injected by the CLI entry point.
pub struct AcpConfig {
  priv llm : &@agent_loop.LLM
  priv session_dir : SessionDirResolver
  priv session_dirs : () -> Array[String]
  priv active_tools : Array[String]
  priv hosted_tools : Array[@agent_loop.HostedTool]
  priv tools : Array[@tools.ToolDefinition]
  priv tools_provider : ToolsProvider?
  priv version : String
  priv prompt_image : Bool
  priv global_agents_path : String?
}

///|
/// Creates an ACP agent configuration.
pub fn AcpConfig::AcpConfig(
  llm~ : &@agent_loop.LLM,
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
) -> AcpConfig {
  {
    llm,
    session_dir,
    session_dirs,
    active_tools: active_tools.to_owned(),
    hosted_tools: hosted_tools.to_owned(),
    tools: tools.to_owned(),
    tools_provider,
    version,
    prompt_image,
    global_agents_path,
  }
}
