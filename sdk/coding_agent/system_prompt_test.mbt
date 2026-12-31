///|
/// With no guidelines, project context, or skills, the prompt is the role line
/// plus the working directory.
async test "system prompt names the role and the working directory" {
  let llm = PromptCapturingLLM::{
    cwd: "/nonexistent",
    prompts: [],
    requests: [],
  }
  let session = @agent_session.AgentSession(llm, system_prompt_contributes=[
    @coding_agent.coding_assistant_system_prompt_contributor(),
    @coding_agent.cwd_system_prompt_contributor(cwd="/workspaces/pi.mbt"),
  ])
  session.prompt([user_message("hi")])
  inspect(
    llm.prompts[0],
    content=(
      #|You are an expert coding assistant operating inside pi, a coding agent harness. You help users by reading files, executing commands, editing code, and writing new files.
      #|
      #|Current working directory: /workspaces/pi.mbt
      #|
    ),
  )
}

///|
/// Global AGENTS.md renders in its own `<global_context>` block before project context.
async test "coding session loads global AGENTS.md before project context" {
  let cwd = @xfs.create_temp_dir("pim-global-agents-cwd-")
  defer @xfs.remove_dir(cwd)
  let global_dir = @xfs.create_temp_dir("pim-global-agents-config-")
  defer @xfs.remove_dir(global_dir)
  let project_path = "\{cwd}/AGENTS.md"
  let global_path = "\{global_dir}/AGENTS.md"
  @xfs.write_bytes_file(project_path, b"Project guidance.")
  @xfs.write_bytes_file(global_path, b"Global guidance.")
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    active_tools=[],
    global_agents_path=Some(global_path),
  )
  session.prompt([user_message("hi")])
  let prompt = llm.prompts[0]
  assert_true(prompt.contains("<global_context>"))
  assert_true(prompt.contains("<global_instructions path=\"\{global_path}\">"))
  assert_true(prompt.contains("Global guidance."))
  assert_true(prompt.contains("<project_context>"))
  assert_true(prompt.contains("Project guidance."))
  match prompt.split_once("<global_context>") {
    Some((_, rest)) => assert_true(rest.contains("<project_context>"))
    None => fail("missing global context block")
  }
}

///|
test "global agents contributor rereads the file on every call" {
  let dir = @xfs.create_temp_dir("pim-global-agents-reload-")
  defer @xfs.remove_dir(dir)
  let path = "\{dir}/AGENTS.md"
  @xfs.write_bytes_file(path, b"First global guidance.")
  let contributor = @coding_agent.global_agents_system_prompt_contributor(
    path=Some(path),
  )
  let tools : Array[String] = []
  assert_true(contributor(tools[:]).contains("First global guidance."))
  @xfs.write_bytes_file(path, b"Second global guidance.")
  let updated = contributor(tools[:])
  assert_true(updated.contains("Second global guidance."))
  assert_false(updated.contains("First global guidance."))
}

///|
test "global agents contributor is empty when the file is missing" {
  let contributor = @coding_agent.global_agents_system_prompt_contributor(
    path=Some("/nonexistent/AGENTS.md"),
  )
  let tools : Array[String] = []
  assert_eq(contributor(tools[:]), "")
}

///|
fn prompt_test_tool(
  name : String,
  exposure : @tools.ToolExposure,
) -> @tools.ToolDefinition {
  @tools.ToolDefinition::new(
    name~,
    description="\{name} tool",
    parameters={ "type": "object", "properties": {} },
    execute=(_, _, _) => {
      content: [],
      details: {},
      is_error: false,
      structured_content: None,
      usage: None,
    },
    exposure~,
  )
}

///|
async test "codemode section is absent when codemode is not active" {
  let cwd = @xfs.create_temp_dir("pim-codemode-inactive-")
  defer @xfs.remove_dir(cwd)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    tools=[prompt_test_tool("search", @tools.ToolExposure::Codemode)],
    active_tools=["bash"],
  )
  session.prompt([user_message("hi")])
  let prompt = llm.prompts[0]
  assert_false(prompt.contains("<codemode>"))
  assert_false(prompt.contains("### `search`"))
}

///|
async test "codemode section lists only codemode-exposed tools in registration order" {
  let cwd = @xfs.create_temp_dir("pim-codemode-active-")
  defer @xfs.remove_dir(cwd)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    tools=[
      prompt_test_tool("first_visible", @tools.ToolExposure::Codemode),
      prompt_test_tool("deferred_tool", @tools.ToolExposure::Deferred),
      prompt_test_tool("direct_tool", @tools.ToolExposure::Direct),
      prompt_test_tool("hidden_tool", @tools.ToolExposure::Hidden),
      prompt_test_tool("model_only_tool", @tools.ToolExposure::ModelOnly),
      prompt_test_tool("second_visible", @tools.ToolExposure::Codemode),
    ],
    active_tools=[
      "bash", "codemode", "deferred_tool", "direct_tool", "hidden_tool", "model_only_tool",
    ],
  )
  session.prompt([user_message("hi")])
  let prompt = llm.prompts[0]
  assert_true(prompt.contains("<codemode>"))
  assert_true(prompt.contains("### `first_visible`"))
  assert_true(prompt.contains("### `second_visible`"))
  assert_true(prompt.contains("declare const tools"))
  assert_false(prompt.contains("### `codemode`"))
  assert_false(prompt.contains("### `deferred_tool`"))
  assert_false(prompt.contains("### `direct_tool`"))
  assert_false(prompt.contains("### `hidden_tool`"))
  assert_false(prompt.contains("### `model_only_tool`"))
  let first = prompt.find("### `first_visible`").unwrap()
  let second = prompt.find("### `second_visible`").unwrap()
  assert_true(first < second)
}

///|
async test "codemode section is omitted when codemode lists no tools" {
  let cwd = @xfs.create_temp_dir("pim-codemode-empty-")
  defer @xfs.remove_dir(cwd)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    tools=[prompt_test_tool("direct_tool", @tools.ToolExposure::Direct)],
    active_tools=["bash", "codemode", "direct_tool"],
  )
  session.prompt([user_message("hi")])
  let prompt = llm.prompts[0]
  assert_false(prompt.contains("<codemode>"))
  assert_false(prompt.contains("### `direct_tool`"))
}

///|
async test "enabling codemode after a run adds the codemode system prompt section" {
  let cwd = @xfs.create_temp_dir("pim-codemode-enable-")
  defer @xfs.remove_dir(cwd)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    tools=[prompt_test_tool("search", @tools.ToolExposure::Codemode)],
    active_tools=["bash"],
  )
  session.prompt([user_message("without codemode")])
  assert_false(llm.prompts[0].contains("<codemode>"))
  session.set_active_tools(["bash", "codemode"])
  session.prompt([user_message("with codemode")])
  assert_true(llm.prompts[1].contains("<codemode>"))
  assert_true(llm.prompts[1].contains("### `search`"))
}

///|
struct PromptCapturingLLM {
  cwd : String
  prompts : Array[String]
  requests : Array[Json]
}

///|
impl @agent_loop.LLM for PromptCapturingLLM with fn generate(
  self : PromptCapturingLLM,
  context : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  let prompt = context.system_prompt.replace_all(old=self.cwd, new="/work")
  self.prompts.push(prompt)
  self.requests.push({
    "prompt": prompt,
    "tools": [
      for tool in context.tools => Json(tool.name)
    ],
  })
  let message = @faux.faux_message([@faux.faux_text("ok")])
  sink(@agent_loop.Start(partial=message))
  message
}

///|
/// Changing active tools invalidates the cached system prompt so active-tool
/// contributors reflect the new set on the next run.
async test "coding session refreshes the prompt as active tools change" {
  let cwd = @xfs.create_temp_dir("pim-prompt-tools-")
  defer @xfs.remove_dir(cwd)
  let path = "\{cwd}/AGENTS.md"
  @xfs.write_bytes_file(path, b"Keep project guidance.")
  defer @xfs.remove_file(path)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(llm, cwd~, active_tools=[])
  session.prompt([user_message("initial")])
  session.set_active_tools(["bash"])
  session.prompt([user_message("enable bash")])
  session.set_active_tools([])
  session.prompt([user_message("disable bash")])
  assert_eq(llm.prompts[0], llm.prompts[2])
  assert_true(llm.prompts[1] != llm.prompts[0])
  json_inspect(llm.requests, content=[
    {
      "prompt": "You are an expert coding assistant operating inside pi, a coding agent harness. You help users by reading files, executing commands, editing code, and writing new files.\n\n<project_context>\n\nProject-specific instructions and guidelines:\n<project_instructions path=\"/work/AGENTS.md\">\n\nKeep project guidance.\n\n</project_instructions>\n</project_context>\n\nCurrent working directory: /work\n",
      "tools": [],
    },
    {
      "prompt": "You are an expert coding assistant operating inside pi, a coding agent harness. You help users by reading files, executing commands, editing code, and writing new files.\n\nGuidelines:\n- Use bash for file operations like ls, rg, find\n\n<project_context>\n\nProject-specific instructions and guidelines:\n<project_instructions path=\"/work/AGENTS.md\">\n\nKeep project guidance.\n\n</project_instructions>\n</project_context>\n\nCurrent working directory: /work\n",
      "tools": ["bash"],
    },
    {
      "prompt": "You are an expert coding assistant operating inside pi, a coding agent harness. You help users by reading files, executing commands, editing code, and writing new files.\n\n<project_context>\n\nProject-specific instructions and guidelines:\n<project_instructions path=\"/work/AGENTS.md\">\n\nKeep project guidance.\n\n</project_instructions>\n</project_context>\n\nCurrent working directory: /work\n",
      "tools": [],
    },
  ])
}

///|
/// Active tools contribute their `prompt_guidelines` as a Guidelines section
/// between the role line and the working directory; the bash tool contributes
/// one.
async test "system prompt lists active tool guidelines" {
  let tool_registry = @tools.ToolRegistry()
  tool_registry.register_tool(@coding_agent.new_bash_tool_definition())
  let llm = PromptCapturingLLM::{
    cwd: "/nonexistent",
    prompts: [],
    requests: [],
  }
  let session = @agent_session.AgentSession(
    llm,
    system_prompt_contributes=[
      @coding_agent.coding_assistant_system_prompt_contributor(),
      @coding_agent.tools_guidelines_system_prompt_contributor(tool_registry),
      @coding_agent.cwd_system_prompt_contributor(cwd="/workspaces/pi.mbt"),
    ],
    tool_registry~,
    active_tools=["bash"],
  )
  session.prompt([user_message("hi")])
  inspect(
    llm.prompts[0],
    content=(
      #|You are an expert coding assistant operating inside pi, a coding agent harness. You help users by reading files, executing commands, editing code, and writing new files.
      #|
      #|Guidelines:
      #|- Use bash for file operations like ls, rg, find
      #|
      #|Current working directory: /workspaces/pi.mbt
      #|
    ),
  )
}

///|
impl @agent_loop.LLM for PromptCapturingLLM with fn model_info(_) {
  @agent_loop.ModelInfo::ModelInfo()
}

///|
async test "direct and model-only custom tools activate on registration" {
  let cwd = @xfs.create_temp_dir("pim-direct-tools-")
  defer @xfs.remove_dir(cwd)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    tools=[
      prompt_test_tool("direct_tool", @tools.ToolExposure::Direct),
      prompt_test_tool("model_only_tool", @tools.ToolExposure::ModelOnly),
      prompt_test_tool("hidden_tool", @tools.ToolExposure::Hidden),
      prompt_test_tool("codemode_tool", @tools.ToolExposure::Codemode),
    ],
    active_tools=["bash"],
  )
  session.prompt([user_message("hi")])
  let tools = match llm.requests[0] {
    { "tools": Array(names), .. } =>
      names.map(name => {
        match name {
          String(name) => name
          _ => ""
        }
      })
    _ => []
  }
  assert_true(tools.contains("bash"))
  assert_true(tools.contains("direct_tool"))
  assert_true(tools.contains("model_only_tool"))
  assert_false(tools.contains("hidden_tool"))
  assert_false(tools.contains("codemode_tool"))
  let names = session.active_tool_names().to_owned()
  assert_true(names.contains("direct_tool"))
  assert_true(names.contains("model_only_tool"))
}

///|
async test "additional system prompt lands after the built-in prompt" {
  let cwd = @xfs.create_temp_dir("pim-additional-prompt-")
  defer @xfs.remove_dir(cwd)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    active_tools=[],
    additional_system_prompt=Some(
      "You are in interactive mode. Ask clarifying questions before acting.",
    ),
  )
  session.prompt([user_message("hi")])
  let prompt = llm.prompts[0]
  assert_true(prompt.contains("expert coding assistant"))
  assert_true(
    prompt.contains("You are in interactive mode. Ask clarifying questions"),
  )
  guard prompt.split_once("Current working directory:") is Some((_, rest)) else {
    fail("missing cwd line")
  }
  assert_true(rest.contains("You are in interactive mode"))
}

///|
async test "whitespace-only additional system prompt is dropped" {
  let cwd = @xfs.create_temp_dir("pim-additional-prompt-blank-")
  defer @xfs.remove_dir(cwd)
  let llm = PromptCapturingLLM::{ cwd, prompts: [], requests: [], }
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    active_tools=[],
    additional_system_prompt=Some("  \n\t"),
  )
  session.prompt([user_message("hi")])
  let prompt = llm.prompts[0]
  assert_false(prompt.contains("  \n"))
  assert_true(prompt.has_prefix("You are an expert coding assistant"))
}
