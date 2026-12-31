///|
async test "session tools provider builds and closes tools per session" {
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let llm = ScriptedLLM::new([])
      let built : Array[String] = []
      let closed : Array[String] = []
      let config = @acp_agent.AcpConfig::AcpConfig(
        llm_factory=fn(_session_id) { llm },
        session_dir=fn(_cwd) { None },
        session_dirs=fn() { [] },
        active_tools=["bash"],
        tools=[],
        session_tools_provider=Some(async fn(session_id, cwd) {
          @async.pause()
          built.push(session_id + "@" + cwd)
          let tool = @tools.ToolDefinition::new(
            name="session_probe",
            description="probe",
            parameters={ "type": "object", "properties": {} },
            execute=(_, _, _) => {
              content: [],
              details: {},
              is_error: false,
              structured_content: None,
              usage: None,
            },
          )
          @acp_agent.SessionTools::{
            tools: [tool],
            close: Some(async fn() {
              @async.pause()
              closed.push(session_id)
            }),
            listener: None,
          }
        }),
        version="test",
      )
      let client = start_acp_test(group, config)
      ignore(client.initialize_v2())
      let first = client.new_session("/tmp")
      let second = client.new_session("/tmp")
      assert_true(first != second)
      assert_eq(built.length(), 2)
      assert_true(built[0] == first + "@" + "/tmp")
      assert_true(built[1] == second + "@" + "/tmp")
      assert_eq(closed.length(), 0)
      ignore(client.request("session/close", { "sessionId": first }))
      assert_eq(closed, [first])
      ignore(client.request("session/close", { "sessionId": second }))
      assert_eq(closed, [first, second])
    })
  })
}

///|
async test "session tools listener sees prompt start and settled events" {
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let llm = FnLLM::new(fn(_ctx) { reply_text("ok") })
      let events : Array[String] = []
      let config = @acp_agent.AcpConfig::AcpConfig(
        llm_factory=fn(_session_id) { llm },
        session_dir=fn(_cwd) { None },
        session_dirs=fn() { [] },
        active_tools=["bash"],
        tools=[],
        session_tools_provider=Some(async fn(_session_id, _cwd) {
          @async.pause()
          @acp_agent.SessionTools::{
            tools: [],
            close: None,
            listener: Some(async fn(event) {
              match event {
                @agent_session.AgentSessionEvent::Loop(
                  @agent_loop.AgentEvent::AgentStart,
                ) => events.push("started")
                @agent_session.AgentSessionEvent::AgentSettled(aborted~) =>
                  events.push(
                    if aborted {
                      "settled:aborted"
                    } else {
                      "settled"
                    },
                  )
                _ => ()
              }
              @async.pause()
            }),
          }
        }),
        version="test",
      )
      let client = start_acp_test(group, config)
      ignore(client.initialize_v2())
      let session_id = client.new_session("/tmp")
      ignore(client.prompt(session_id, "go"))
      client.wait_idle(session_id)
      assert_eq(events, ["started", "settled"])
    })
  })
}
