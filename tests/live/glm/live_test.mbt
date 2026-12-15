///|
async test "OpenCode Go GLM tool loop resumes from its journal" {
  guard @env.get_env_var("PI_LIVE_OPENCODE") == Some("1") else { return }
  let provider = @opencode.OpenCodeProvider::{
    api_key: @env.get_env_var("OPENCODE_API_KEY").unwrap(),
    session_id: "pi-live-\{@env.now()}",
    go: true,
  }
  let model = provider.new_llm("glm-5.3", thinking="high")
  let journal = @agent_session.InMemorySessionJournal()
  let registry = @tools.ToolRegistry()
  let calls : Array[String] = []
  registry.register_tool(
    @bash_tool.new_bash_tool_definition(cwd="/tmp", exec=async fn(p) {
      guard p.command == "printf 17" || p.command == "printf 25" else {
        fail("Use the exact requested command")
      }
      calls.push(p.command)
      @bash_tool.local_bash_exec(p)
    }),
  )
  fn session() -> @agent_session.AgentSession {
    @agent_session.AgentSession(
      model,
      journal~,
      tool_registry=registry,
      active_tools=["bash"],
      system_prompt_contributes=[
        _ => "Use bash when asked. Reply with digits only.",
      ],
    )
  }
  async fn ask(
    s : @agent_session.AgentSession,
    question : String,
    expected : String,
  ) -> Unit {
    s.prompt([{ content: [Text(question)], timestamp: @env.now(), }])
    guard s.messages() is [.., Assistant(reply)] else { fail("Missing reply") }
    if reply.error_message is Some(e) {
      fail(e)
    }
    guard reply.content.last() is Some(Text(t, ..)) else {
      fail("Expected text")
    }
    let mut number = ""
    let mut last = ""
    for c in t {
      if c >= '0' && c <= '9' {
        number += c.to_string()
        last = number
      } else {
        number = ""
      }
    }
    assert_eq(last, expected)
  }
  ask(
    session(),
    "Run exactly 'printf 17' and then 'printf 25' in two separate bash calls. Return only the digits of the sum, no Markdown or explanation.",
    "42",
  )
  assert_true(calls.contains("printf 17") && calls.contains("printf 25"))
  let count = calls.length()
  ask(
    session(),
    "Double the previous sum without running any more commands.",
    "84",
  )
  assert_eq(calls.length(), count)
}
