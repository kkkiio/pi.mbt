///|
/// Resolves the JSONL session directory for a session cwd.
pub type SessionDirResolver = (String) -> String?

///|
/// Configuration injected by the CLI entry point.
pub struct AcpConfig {
  priv llm : &@agent_loop.LLM
  priv session_dir : SessionDirResolver
  priv active_tools : Array[String]
  priv hosted_tools : Array[@agent_loop.HostedTool]
  priv tools : Array[@tools.ToolDefinition]
  priv version : String
  priv prompt_image : Bool
  priv global_agents_path : String?
}

///|
/// Creates an ACP agent configuration.
pub fn AcpConfig::AcpConfig(
  llm~ : &@agent_loop.LLM,
  session_dir~ : SessionDirResolver = fn(_cwd) { None },
  active_tools~ : ArrayView[String] = [
    @coding_agent.BASH_TOOL_NAME,
    @coding_agent.CODEMODE_TOOL_NAME,
  ],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  tools~ : ArrayView[@tools.ToolDefinition] = [],
  version~ : String = "0.1.0",
  prompt_image~ : Bool = true,
  global_agents_path~ : String? = None,
) -> AcpConfig {
  {
    llm,
    session_dir,
    active_tools: active_tools.to_owned(),
    hosted_tools: hosted_tools.to_owned(),
    tools: tools.to_owned(),
    version,
    prompt_image,
    global_agents_path,
  }
}
