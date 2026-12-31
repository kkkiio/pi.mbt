///|
/// Input queued into a coding session's steering channel.
pub(all) enum SteerInput {
  /// User-directed input; wakes a waiting `job_wait`.
  Prompt(@agent_loop.UserMessage)
  /// Harness notice; queued without waking `job_wait` unless `wake` is set.
  Notice(@agent_loop.UserMessage)
}

///|
/// Coding session wrapper around an `AgentSession` that coordinates background
/// job wakeups with steering input.
struct CodingSession {
  session : @agent_session.AgentSession
  jobs : @bgjobs.BgJobs?
}

///|
/// Queue steering input. Returns whether the session accepted it.
/// Accepted `Prompt` input (or any input with `wake=true`) wakes `job_wait`.
pub fn CodingSession::steer(
  self : CodingSession,
  input : SteerInput,
  wake~ : Bool = false,
) -> Bool {
  let (message, is_prompt) = match input {
    Prompt(message) => (message, true)
    Notice(message) => (message, false)
  }
  let accepted = self.session.steer(message)
  if accepted && (wake || is_prompt) {
    match self.jobs {
      Some(jobs) => jobs.poke_user_input()
      None => ()
    }
  }
  accepted
}

///|
/// Queue a follow-up message for after the current work completes.
pub fn CodingSession::follow_up(
  self : CodingSession,
  message : @agent_loop.UserMessage,
) -> Bool {
  self.session.follow_up(message)
}

///|
/// Prompt the agent. See `AgentSession::prompt`.
pub async fn CodingSession::prompt(
  self : CodingSession,
  input : Array[@agent_loop.UserMessage],
) -> Unit {
  self.session.prompt(input)
}

///|
/// Subscribe to session events. See `AgentSession::subscribe`.
pub fn CodingSession::subscribe(
  self : CodingSession,
  listener : async (@agent_session.AgentSessionEvent) -> Unit,
) -> Unit {
  self.session.subscribe(listener)
}

///|
/// Abort the active run. See `AgentSession::abort`.
pub fn CodingSession::abort(self : CodingSession) -> Unit {
  self.session.abort()
}

///|
/// Names of active tools. See `AgentSession::active_tool_names`.
pub fn CodingSession::active_tool_names(
  self : CodingSession,
) -> ArrayView[String] {
  self.session.active_tool_names()
}

///|
/// Projected transcript messages. See `AgentSession::messages`.
pub fn CodingSession::messages(
  self : CodingSession,
) -> ArrayView[@agent_loop.AgentMessage] {
  self.session.messages()
}

///|
/// Assembled system prompt. See `AgentSession::system_prompt`.
pub fn CodingSession::system_prompt(self : CodingSession) -> String {
  self.session.system_prompt()
}

///|
/// Function tool definitions. See `AgentSession::tool_definitions`.
pub fn CodingSession::tool_definitions(
  self : CodingSession,
) -> Array[@agent_loop.ToolDefinition] raise {
  self.session.tool_definitions()
}

///|
/// Hosted tools. See `AgentSession::hosted_tools`.
pub fn CodingSession::hosted_tools(
  self : CodingSession,
) -> ArrayView[@agent_loop.HostedTool] {
  self.session.hosted_tools()
}

///|
/// Replace active tools. See `AgentSession::set_active_tools`.
pub fn CodingSession::set_active_tools(
  self : CodingSession,
  names : ArrayView[String],
) -> Unit raise {
  self.session.set_active_tools(names)
}

///|
/// Set the finish-turn hook. See `AgentSession::set_finish_turn_hook`.
pub fn CodingSession::set_finish_turn_hook(
  self : CodingSession,
  hook : @agent_loop.FinishTurnHook,
) -> Unit {
  self.session.set_finish_turn_hook(hook)
}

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
  active_tools~ : ArrayView[String] = [
    BASH_TOOL_NAME,
    @fs_tool.WRITE_TOOL_NAME,
    @fs_tool.EDIT_TOOL_NAME,
    CODEMODE_TOOL_NAME,
  ],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  global_agents_path~ : String? = None,
  jobs~ : @bgjobs.BgJobs? = None,
  repeat_job_reminder~ : Bool = false,
  additional_system_prompt~ : String? = None,
) -> CodingSession {
  let tool_registry = @tools.ToolRegistry()
  let bash_tool = new_bash_tool_definition(cwd~, jobs~)
  let write_tool = @fs_tool.new_write_tool_definition(cwd~)
  let edit_tool = @fs_tool.new_edit_tool_definition(cwd~)
  let job_tools : Array[@tools.ToolDefinition] = match jobs {
    Some(jobs) => @bg_job_tool.new_job_tool_definitions(jobs)
    None => []
  }
  let all_tools : Array[@tools.ToolDefinition] = [
    bash_tool, write_tool, edit_tool, ..job_tools, ..tools,
  ]
  let active : Array[String] = active_tools.to_owned()
  for tool in job_tools {
    if !active.contains(tool.name) {
      active.push(tool.name)
    }
  }
  for tool in tools {
    if (
        tool.exposure is @tools.ToolExposure::Direct ||
        tool.exposure is @tools.ToolExposure::ModelOnly
      ) &&
      !active.contains(tool.name) {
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
      ..match additional_system_prompt {
        Some(prompt) => [additional_system_prompt_contributor(prompt~)]
        None => []
      },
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
  let coding = CodingSession::{ session, jobs, }
  match jobs {
    Some(jobs) => attach_jobs_to_session(jobs, coding, repeat_job_reminder)
    None => ()
  }
  coding
}
