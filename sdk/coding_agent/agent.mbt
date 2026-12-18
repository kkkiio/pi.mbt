///|
/// Create a new coding agent session pre-configured with the default
/// system prompt (including optional global AGENTS.md, project instructions,
/// and `.agents/skills/`) and the bash tool. `tools` registers custom tools
/// alongside the builtins and nests them into `codemode`; their `exposure`
/// decides whether scripts can call them when they are not in `active_tools`.
/// `global_agents_path` optionally loads that file as `<global_context>` before
/// project instructions; `None` or an unreadable path skips global context.
///
/// `bg` enables background bash tasks: `bash` gains `run_in_background`, the
/// `bg_list`/`bg_output`/`bg_stop`/`bg_wait` tools are registered and
/// activated, foreground timeouts detach instead of killing, and completions
/// notify the agent. The host must bind the registry's supervisor task group
/// (`BgTasks::bind`) before the first prompt that uses background features;
/// `None` keeps the plain bash tool exactly.
pub fn new_coding_session(
  llm : &@agent_loop.LLM,
  cwd~ : String,
  journal~ : &@agent_session.SessionJournal = @agent_session.InMemorySessionJournal(),
  tools~ : ArrayView[@tools.ToolDefinition] = [],
  active_tools~ : ArrayView[String] = [BASH_TOOL_NAME, CODEMODE_TOOL_NAME],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  global_agents_path~ : String? = None,
  bg~ : BgTasks? = None,
) -> @agent_session.AgentSession {
  let tool_registry = @tools.ToolRegistry()
  let bash_tool = new_bash_tool_definition(cwd~, bg~)
  let bg_tools : Array[@tools.ToolDefinition] = match bg {
    Some(bg) => new_bg_tool_definitions(bg)
    None => []
  }
  let all_tools : Array[@tools.ToolDefinition] = [
    bash_tool, ..bg_tools, ..tools,
  ]
  let active : Array[String] = active_tools.to_owned()
  for tool in bg_tools {
    if !active.contains(tool.name) {
      active.push(tool.name)
    }
  }
  let declared : Ref[Array[String]] = Ref(active.copy())
  let codemode_tool = new_codemode_tool_definition(
    tools=all_tools,
    journal=Some(journal),
    declared~,
  )
  for
    tool in @codemode_tool.prepare_codemode_loadout(all_tools, declared=active) {
    tool_registry.register_tool(tool)
  }
  tool_registry.register_tool(codemode_tool)
  let session = @agent_session.AgentSession(
    llm,
    system_prompt_contributes=[
      coding_assistant_system_prompt_contributor(),
      tools_guidelines_system_prompt_contributor(tool_registry),
      global_agents_system_prompt_contributor(path=global_agents_path),
      project_context_system_prompt_contributor(cwd~),
      skills_system_prompt_contributor(cwd~),
      cwd_system_prompt_contributor(cwd~),
      @codemode_tool.codemode_system_prompt_contributor(tool_registry),
    ],
    journal~,
    tool_registry~,
    active_tools=active,
    hosted_tools~,
    on_active_tools_changed=names => {
      declared.val = names.to_owned()
      for
        tool in @codemode_tool.prepare_codemode_loadout(
          all_tools,
          declared=names,
        ) {
        tool_registry.register_tool(tool)
      }
    },
  )
  match bg {
    Some(bg) => bg.attach_session(session)
    None => ()
  }
  session
}
