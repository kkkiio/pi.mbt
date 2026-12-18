///|
/// Create a new coding agent session pre-configured with the default
/// system prompt and the bash tool.
///
/// - `tools`: custom tools registered alongside the builtins and nested into
///   `codemode`.
/// - `global_agents_path`: optional `<global_context>` file loaded before
///   project instructions; `None` or an unreadable path skips it.
/// - `jobs`: when present, `bash` gains `run_in_background` and
///   auto-backgrounding, the `job_list`/`job_output`/`job_stop`/`job_wait`
///   tools are registered and activated, and completions notify the session.
///   The host must bind the registry's task group before use; `None` keeps
///   plain bash.
/// - `repeat_job_reminder`: when true, a text-only turn with running jobs is
///   reminded every time instead of once per job (used by headless print runs).
pub fn new_coding_session(
  llm : &@agent_loop.LLM,
  cwd~ : String,
  journal~ : &@agent_session.SessionJournal = @agent_session.InMemorySessionJournal(),
  tools~ : ArrayView[@tools.ToolDefinition] = [],
  active_tools~ : ArrayView[String] = [BASH_TOOL_NAME, CODEMODE_TOOL_NAME],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  global_agents_path~ : String? = None,
  jobs~ : @bgjobs.BgJobs? = None,
  repeat_job_reminder~ : Bool = false,
) -> @agent_session.AgentSession {
  let tool_registry = @tools.ToolRegistry()
  let bash_tool = new_bash_tool_definition(cwd~, jobs~)
  let job_tools : Array[@tools.ToolDefinition] = match jobs {
    Some(jobs) => @bg_job_tool.new_job_tool_definitions(jobs)
    None => []
  }
  let all_tools : Array[@tools.ToolDefinition] = [
    bash_tool, ..job_tools, ..tools,
  ]
  let active : Array[String] = active_tools.to_owned()
  for tool in job_tools {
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
    on_steer=fn() {
      match jobs {
        Some(jobs) => jobs.poke_user_input()
        None => ()
      }
    },
  )
  match jobs {
    Some(jobs) => attach_jobs_to_session(jobs, session, repeat_job_reminder)
    None => ()
  }
  session
}
