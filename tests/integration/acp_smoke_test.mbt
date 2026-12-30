///|
async test "acp v2 streams tool call updates and persists the journal" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-v2-")
      defer sandbox.drop()
      @xfs.create_dir(sandbox.xdg_config + "/agents")
      @xfs.write_bytes_file(
        sandbox.xdg_config + "/agents/AGENTS.md",
        @utf8.encode("Global guidance from XDG."),
      )
      let mock = start_mock_provider(group, async fn(req, conn) {
        if has_tool_output(req.body) {
          respond_sse(conn, text_events("acp", "acp-offline"))
        } else {
          respond_sse(
            conn,
            tool_call_events("call_acp", "bash", {
              "command": "echo acp-offline",
            }),
          )
        }
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      let _ = ()
      let init = client.initialize_v2()
      assert_eq(json_get(init, "protocolVersion"), Json::number(2.0))
      assert_eq(json_str(json_get(init, "info"), "name"), "pim")
      let prompt_caps = json_get(
        json_get(json_get(init, "capabilities"), "session"),
        "prompt",
      )
      assert_true(prompt_caps is { "image": Object(_), .. })
      let new_result = client.request("session/new", {
        "cwd": sandbox.workspace,
        "mcpServers": [],
      })
      assert_false(new_result is { "availableCommands": _, .. })
      let session_id = json_str(new_result, "sessionId")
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
      assert_eq(has_state(updates, "running"), true)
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
      assert_eq(mock.requests.length(), 2)
      let first = mock.requests[0]
      assert_eq(first.path, "/v1/responses")
      assert_true(
        instructions(first.body).contains("Global guidance from XDG."),
      )
      assert_eq(json_get(first.body, "stream"), Json::boolean(true))
      assert_true(
        json_get(mock.requests[1].body, "input")
        .stringify()
        .contains("acp-offline"),
      )
      let _ = client.shutdown()
    })
  })
}

///|
async test "acp v2 negotiates an unsupported protocol version down to 2" {
  guard e2e_enabled() else { return }
  @async.with_timeout(30000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-v2-neg-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, async fn(_req, conn) {
        respond_sse(conn, text_events("neg", "ok"))
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      let _ = ()
      let init = client.request("initialize", {
        "protocolVersion": 3,
        "info": { "name": "future", "version": "1.0" },
        "capabilities": {},
      })
      assert_eq(json_get(init, "protocolVersion"), Json::number(2.0))
      let _ = client.shutdown()
    })
  })
}
