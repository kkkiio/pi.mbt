///|
/// Stateful wrapper around `@agent_loop.run_agent_loop` that owns the transcript,
/// active tool set, and assembled system prompt.
pub struct Agent {
  llm : &@agent_loop.LLM
  tool_registry : @tools.ToolRegistry
  active_tools : Array[String]
  hosted_tools : Array[@agent_loop.HostedTool]
  system_prompt_contributes : Array[SystemPromptContributor]
  auto_refresh_system_prompt : Bool
  tool_execution : @agent_loop.ToolExecutionMode
  mut system_prompt_cache : (String, Array[String])?
  mut messages : Array[@agent_loop.AgentMessage]
  mut finish_turn_hook : @agent_loop.FinishTurnHook
  steering : @deque.Deque[@agent_loop.UserMessage]
  follow_ups : @deque.Deque[@agent_loop.UserMessage]
  on_active_tools_changed : (ArrayView[String]) -> Unit
}

///|
pub fn Agent::Agent(
  llm : &@agent_loop.LLM,
  system_prompt_contributes~ : Array[SystemPromptContributor] = [],
  tool_registry~ : @tools.ToolRegistry = @tools.ToolRegistry(),
  active_tools~ : ArrayView[String] = [],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  messages~ : ArrayView[@agent_loop.AgentMessage] = [],
  finish_turn_hook~ : @agent_loop.FinishTurnHook = (_, _) => None,
  auto_refresh_system_prompt~ : Bool = false,
  tool_execution~ : @agent_loop.ToolExecutionMode = @agent_loop.ToolExecutionMode::Parallel,
  on_active_tools_changed~ : (ArrayView[String]) -> Unit = _ => (),
) -> Agent {
  Agent::{
    llm,
    tool_registry,
    active_tools: active_tools.to_owned(),
    hosted_tools: hosted_tools.to_owned(),
    system_prompt_contributes,
    auto_refresh_system_prompt,
    tool_execution,
    system_prompt_cache: None,
    messages: messages.to_owned(),
    finish_turn_hook,
    steering: @deque.Deque([]),
    follow_ups: @deque.Deque([]),
    on_active_tools_changed,
  }
}

///|
/// Returns the transcript for the next run.
pub fn Agent::messages(self : Agent) -> ArrayView[@agent_loop.AgentMessage] {
  self.messages
}

///|
/// Replaces the agent's transcript with `messages`.
pub fn Agent::set_messages(
  self : Agent,
  messages : ArrayView[@agent_loop.AgentMessage],
) -> Unit {
  self.messages = messages.to_owned()
}

///|
/// Sets the active tool names. Raises if any name in `names` is not registered.
pub fn Agent::set_active_tools(
  self : Agent,
  names : ArrayView[String],
) -> Unit raise {
  for name in names {
    guard self.tool_registry.get_tool(name) is Some(_) else {
      fail("unknown tool: \{name}")
    }
  }
  let next = names.to_owned()
  if self.active_tools != next {
    self.active_tools.clear()
    for name in next {
      self.active_tools.push(name)
    }
    self.system_prompt_cache = None
  }
  (self.on_active_tools_changed)(self.active_tools)
}

///|
pub fn Agent::active_tool_names(self : Agent) -> ArrayView[String] {
  self.active_tools
}

///|
/// Replaces the finish-turn hook.
pub fn Agent::set_finish_turn_hook(
  self : Agent,
  hook : @agent_loop.FinishTurnHook,
) -> Unit {
  self.finish_turn_hook = hook
}

///|
/// Returns whether `name` resolves in the tool registry.
pub fn Agent::has_tool(self : Agent, name : String) -> Bool {
  self.tool_registry.get_tool(name) is Some(_)
}

///|
/// Returns the assembled system prompt, recomputing when `auto_refresh_system_prompt` is enabled or active tools changed.
pub fn Agent::system_prompt(self : Agent) -> String {
  let contributions = () => {
    let parts = self.system_prompt_contributes.filter_map(f => {
      match f(self.active_tools) {
        "" => None
        s => Some(s)
      }
    })
    let prompt = parts.join("\n")
    (prompt, parts)
  }
  match self.system_prompt_cache {
    Some(cached) =>
      if self.auto_refresh_system_prompt {
        let next = contributions()
        if next.1 != cached.1 {
          self.system_prompt_cache = Some(next)
          next.0
        } else {
          cached.0
        }
      } else {
        cached.0
      }
    None => {
      let next = contributions()
      self.system_prompt_cache = Some(next)
      next.0
    }
  }
}

///|
/// Returns the function tool definitions currently exposed to the model.
///
/// - Returns: active non-hidden tools converted to model-facing definitions in declaration order.
pub fn Agent::tool_definitions(
  self : Agent,
) -> Array[@agent_loop.ToolDefinition] raise {
  self.resolved_tools().map(to_model_tool_definition)
}

///|
/// Returns the provider-hosted tools enabled for this agent.
pub fn Agent::hosted_tools(self : Agent) -> ArrayView[@agent_loop.HostedTool] {
  self.hosted_tools
}

///|
fn Agent::resolved_tools(self : Agent) -> Array[@tools.ToolDefinition] raise {
  let tools : Array[@tools.ToolDefinition] = []
  for name in self.active_tools {
    guard self.tool_registry.get_tool(name) is Some(tool) else {
      fail("unknown tool: \{name}")
    }
    if tool.exposure is @tools.ToolExposure::Hidden {
      continue
    }
    tools.push(tool)
  }
  tools
}

///|
fn to_model_tool_definition(
  tool : @tools.ToolDefinition,
) -> @agent_loop.ToolDefinition {
  @agent_loop.ToolDefinition::{
    name: tool.name,
    description: tool.description,
    parameters: tool.parameters,
    constrained_sampling: tool.constrained_sampling,
    execution_mode: tool.execution_mode,
  }
}

///|
/// Runs one attempt, delivering ordered events and delivery context to `on_event`.
/// Empty prompts continue the transcript; extension errors propagate.
/// Cancellation closes the current turn before leaving the task.
pub async fn Agent::run(
  self : Agent,
  prompts : ArrayView[@agent_loop.UserMessage],
  on_event~ : @agent_loop.EventSink,
) -> Unit {
  ignore(self.run_attempt(prompts, on_event~, queued_prompt=false))
}

///|
async fn Agent::run_attempt(
  self : Agent,
  prompts : ArrayView[@agent_loop.UserMessage],
  on_event~ : @agent_loop.EventSink,
  queued_prompt~ : Bool,
) -> Bool {
  let tools = self.resolved_tools()
  let tool_map = tools.iter().map(t => (t.name, t)) |> Map::from_iter
  let agent_tools = tools.map(to_model_tool_definition)
  let system_prompt = self.system_prompt()
  let mut skip_initial_steering = queued_prompt
  let steer_channel : () -> ArrayView[@agent_loop.UserMessage] = () => {
    if skip_initial_steering {
      skip_initial_steering = false
      []
    } else {
      take_message(self.steering)
    }
  }
  let follow_up_channel = () => take_message(self.follow_ups)
  let hook = self.finish_turn_hook
  let mut ended_by_hook = false
  let finish_turn_hook : @agent_loop.FinishTurnHook = (messages, results) => {
    let decision = hook(messages, results)
    ended_by_hook = decision is Some(End)
    decision
  }
  let sink : @agent_loop.EventSink = (event, context) => {
    match event {
      MessageEnd(User(message)) => self.messages.push(User(message))
      MessageEnd(Assistant(message)) => self.messages.push(Assistant(message))
      MessageEnd(ToolResult(result)) =>
        self.messages.push(@agent_loop.ToolResult(result))
      _ => ()
    }
    on_event(event, context)
  }
  if prompts.length() > 0 {
    @agent_loop.run_agent_loop(
      self.llm,
      system_prompt,
      self.messages.copy(),
      agent_tools,
      prompts,
      hosted_tools=self.hosted_tools,
      tool_executor=(c, hook) => @tools.run_tool(tool_map, c, hook),
      tool_execution=self.tool_execution,
      steer_channel~,
      follow_up_channel~,
      event_sink=sink,
      finish_turn_hook~,
    )
  } else {
    @agent_loop.run_agent_loop_continue(
      self.llm,
      system_prompt,
      self.messages.copy(),
      agent_tools,
      hosted_tools=self.hosted_tools,
      tool_executor=(c, hook) => @tools.run_tool(tool_map, c, hook),
      tool_execution=self.tool_execution,
      steer_channel~,
      follow_up_channel~,
      event_sink=sink,
      finish_turn_hook~,
    )
  }
  ended_by_hook
}

///|
fn take_message(
  queue : @deque.Deque[@agent_loop.UserMessage],
) -> ArrayView[@agent_loop.UserMessage] {
  match queue.pop_front() {
    Some(message) => [message]
    None => []
  }
}
