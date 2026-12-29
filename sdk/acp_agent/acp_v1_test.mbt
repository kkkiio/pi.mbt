///|
async test "acp v1 serves the compatibility field matrix and session load replay" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let dir = @xfs.create_temp_dir("pim-acp-v1-")
      defer remove_temp_dir(dir)
      let llm = ScriptedLLM::new([
        reply_tool("call_v1", "bash", { "command": "echo v1-offline" }),
        reply_text("v1-reply"),
      ])
      let config = test_config(llm, session_dir=Some(dir), session_dirs=[dir])
      let client = start_acp_test(group, config)
      let init = client.request("initialize", {
        "protocolVersion": 1,
        "clientCapabilities": {
          "fs": { "readTextFile": false, "writeTextFile": false },
          "terminal": false,
        },
        "clientInfo": { "name": "zed", "version": "1.0" },
      })
      assert_eq(json_get(init, "protocolVersion"), Json::number(1.0))
      assert_eq(json_str(json_get(init, "agentInfo"), "name"), "pim")
      let caps = json_get(init, "agentCapabilities")
      assert_eq(
        json_get(json_get(caps, "promptCapabilities"), "image"),
        Json::boolean(true),
      )
      assert_eq(json_get(caps, "loadSession"), Json::boolean(true))
      let session_caps = json_get(caps, "sessionCapabilities")
      assert_true(
        json_has(session_caps, "list") && json_has(session_caps, "close"),
      )
      let session_id = client.new_session("/tmp")
      let result = client.prompt(session_id, "hello v1 tool")
      assert_eq(json_str(result, "stopReason"), "end_turn")
      let updates = client.updates(session_id)
      guard updates_of(updates, "user_message_chunk") is [user] else {
        fail("expected one user_message_chunk")
      }
      assert_eq(json_str(json_get(user, "content"), "text"), "hello v1 tool")
      let tool_calls = updates_of(updates, "tool_call")
      assert_true(tool_calls.length() >= 1)
      assert_true(has_status(tool_calls, "pending"))
      assert_true(
        has_completed_content(
          updates_of(updates, "tool_call_update"),
          "v1-offline",
        ),
      )
      assert_eq(agent_text(updates), "v1-reply")
      assert_true(updates_of(updates, "state_update").is_empty())
      assert_true(updates_of(updates, "user_message").is_empty())

      let resumed_llm = ScriptedLLM::new([])
      let resumed = start_acp_test(
        group,
        test_config(resumed_llm, session_dir=Some(dir), session_dirs=[dir]),
      )
      ignore(resumed.initialize_v1())
      let loaded = resumed.request("session/load", {
        "sessionId": session_id,
        "cwd": "/tmp",
        "mcpServers": [],
      })
      assert_eq(loaded, {})
      let replayed = resumed.updates(session_id)
      guard updates_of(replayed, "user_message_chunk") is [replayed_user] else {
        fail("expected one replayed user_message_chunk")
      }
      assert_eq(
        json_str(json_get(replayed_user, "content"), "text"),
        "hello v1 tool",
      )
      assert_eq(agent_text(replayed), "v1-reply")
      assert_true(updates_of(replayed, "replay_complete").is_empty())
    })
  })
}

///|
async test "acp v1 resolves queued prompts as cancelled on session cancel" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let gate = Gate::Gate()
      let llm = ScriptedLLM::new([
        Reply::Reply(
          generation_message([text_content("cancelled")]),
          before=gate,
        ),
      ])
      let client = start_acp_test(group, test_config(llm))
      ignore(client.initialize_v1())
      let session_id = client.new_session("/tmp")
      let first = group.spawn(() => {
        client.request("session/prompt", {
          "sessionId": session_id,
          "prompt": [{ "type": "text", "text": "first slow" }],
        })
      })
      wait_until(() => llm.cursor == 1, "first generate started")
      let second = group.spawn(() => {
        client.request("session/prompt", {
          "sessionId": session_id,
          "prompt": [{ "type": "text", "text": "second queued" }],
        })
      })
      @async.sleep(50)
      client.notify("session/cancel", { "sessionId": session_id })
      let first_result = first.wait()
      let second_result = second.wait()
      assert_eq(json_str(first_result, "stopReason"), "cancelled")
      assert_eq(json_str(second_result, "stopReason"), "cancelled")
      gate.release()
    })
  })
}
