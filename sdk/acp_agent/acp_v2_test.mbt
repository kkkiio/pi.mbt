///|
async test "acp v2 streams tool call updates" {
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let llm = ScriptedLLM::new([
        reply_tool("call_acp", "bash", { "command": "echo acp-offline" }),
        reply_text("acp-offline"),
      ])
      let client = start_acp_test(group, test_config(llm))
      let init = client.initialize_v2()
      assert_eq(json_get(init, "protocolVersion"), Json::number(2.0))
      assert_eq(json_str(json_get(init, "info"), "name"), "pim")
      let prompt_caps = json_get(
        json_get(json_get(init, "capabilities"), "session"),
        "prompt",
      )
      assert_true(prompt_caps is { "image": Object(_), .. })
      let session_id = client.new_session("/tmp")
      let prompt_text = "hello acp"
      let accepted = client.prompt(session_id, prompt_text)
      let message_id = json_str(accepted, "messageId")
      client.wait_idle(session_id)
      let updates = client.updates(session_id)
      guard updates_of(updates, "user_message") is [user] else {
        fail("expected one user_message")
      }
      assert_eq(json_get(user, "messageId"), Json::string(message_id))
      assert_true(
        match json_get(user, "content") {
          Array([part, ..]) => json_str(part, "text") == prompt_text
          _ => false
        },
      )
      assert_true(has_state(updates, "running"))
      let idle = first_idle(updates)
      assert_eq(json_get(idle, "stopReason"), Json::string("end_turn"))
      let tool_updates = updates_of(updates, "tool_call_update")
      assert_true(has_status(tool_updates, "pending"))
      assert_true(has_status(tool_updates, "in_progress"))
      assert_true(has_completed_content(tool_updates, "acp-offline"))
      assert_true(updates_of(updates, "tool_call").is_empty())
      let chunks = updates_of(updates, "agent_message_chunk")
      assert_true(chunks.length() > 0)
      for chunk in chunks {
        assert_true(json_str(chunk, "messageId").length() > 0)
      }
      assert_eq(agent_text(updates), "acp-offline")
    })
  })
}

///|
async test "acp v2 negotiates an unsupported protocol version down to 2" {
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let llm = ScriptedLLM::new([])
      let client = start_acp_test(group, test_config(llm))
      let init = client.request("initialize", {
        "protocolVersion": 3,
        "info": { "name": "future", "version": "1.0" },
        "capabilities": {},
      })
      assert_eq(json_get(init, "protocolVersion"), Json::number(2.0))
    })
  })
}

///|
async test "new sessions do not advertise commands" {
  @async.with_timeout(10000, () => {
    @async.with_task_group(group => {
      let llm = ScriptedLLM::new([])
      let client = start_acp_test(group, test_config(llm))
      ignore(client.initialize_v2())
      let result = client.request("session/new", {
        "cwd": "/tmp",
        "mcpServers": [],
      })
      assert_false(result is { "availableCommands": _, .. })
    })
  })
}
