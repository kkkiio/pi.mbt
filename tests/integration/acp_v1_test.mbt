///|
async test "acp v1 serves the compatibility field matrix and session load replay" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-v1-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, async fn(req, conn) {
        if has_tool_output(req.body) {
          respond_sse(conn, text_events("v1", "v1-reply"))
        } else {
          respond_sse(
            conn,
            tool_call_events("call_v1", "bash", { "command": "echo v1-offline" }),
          )
        }
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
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
      assert_true(session_caps is { "list": Object(_), "close": Object(_), .. })
      let session_id = client.new_session(sandbox.workspace)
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
      let _ = client.shutdown()

      let resumed = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(resumed.initialize_v1())
      let loaded = resumed.request("session/load", {
        "sessionId": session_id,
        "cwd": sandbox.workspace,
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
      let _ = resumed.shutdown()
    })
  })
}

///|
async test "acp v1 resolves queued prompts as cancelled on session cancel" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-v1-cancel-")
      defer sandbox.drop()
      let first_received : @async.Queue[Unit] = @async.Queue(kind=Unbounded)
      let release = Gate::Gate()
      let mock = start_mock_provider(group, async fn(req, conn) {
        let text = user_text(req.body)
        if text.contains("first slow") {
          first_received.put(())
          release.wait()
        }
        respond_sse(conn, text_events("v1cancel", "cancelled"))
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v1())
      let session_id = client.new_session(sandbox.workspace)
      let first = group.spawn(() => {
        client.request("session/prompt", {
          "sessionId": session_id,
          "prompt": [{ "type": "text", "text": "first slow" }],
        })
      })
      first_received.get()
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
      release.release()
      let _ = client.shutdown()
    })
  })
}
