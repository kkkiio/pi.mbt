///|
fn usage_tool() -> Json {
  {
    "input_tokens": 100,
    "output_tokens": 20,
    "total_tokens": 120,
    "input_tokens_details": { "cached_tokens": 60, "cache_write_tokens": 10 },
    "output_tokens_details": { "reasoning_tokens": 5 },
  }
}

///|
fn usage_reply() -> Json {
  {
    "input_tokens": 130,
    "output_tokens": 10,
    "total_tokens": 140,
    "input_tokens_details": { "cached_tokens": 100 },
    "output_tokens_details": { "reasoning_tokens": 0 },
  }
}

///|
fn first_call_expected() -> Json {
  {
    "totalTokens": 120,
    "inputTokens": 100,
    "cachedReadTokens": 60,
    "cachedWriteTokens": 10,
    "outputTokens": 20,
    "thoughtTokens": 5,
  }
}

///|
fn second_call_expected() -> Json {
  {
    "totalTokens": 140,
    "inputTokens": 130,
    "cachedReadTokens": 100,
    "cachedWriteTokens": 0,
    "outputTokens": 10,
    "thoughtTokens": 0,
  }
}

///|
async fn start_usage_mock(group : @async.TaskGroup) -> MockProvider {
  start_mock_provider(group, async fn(req, conn) {
    if has_tool_output(req.body) {
      respond_sse(conn, text_events("usage", "usage-done", usage=usage_reply()))
    } else if user_text(req.body).contains("no-usage") {
      respond_sse(conn, text_events_without_usage("no-usage", "no-usage-done"))
    } else if user_text(req.body).contains("single") {
      respond_sse(
        conn,
        text_events("single", "single-done", usage=usage_tool()),
      )
    } else {
      respond_sse(
        conn,
        tool_call_events(
          "call_usage",
          "bash",
          { "command": "echo usage-tool" },
          usage=usage_tool(),
        ),
      )
    }
  })
}

///|
fn token_usage_entries(model : String) -> Array[Json] {
  [
    {
      "sessionUpdate": "token_usage",
      "usage": first_call_expected(),
      "model": model,
    },
    {
      "sessionUpdate": "token_usage",
      "usage": second_call_expected(),
      "model": model,
    },
  ]
}

///|
fn usage_windows() -> Array[Json] {
  [
    { "sessionUpdate": "usage_update", "used": 120, "size": 1000000 },
    { "sessionUpdate": "usage_update", "used": 140, "size": 1000000 },
  ]
}

///|
async test "acp v2 reports per-call token usage and usage windows without opt-in" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-usage-v2-")
      defer sandbox.drop()
      let mock = start_usage_mock(group)
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session(sandbox.workspace)
      ignore(client.prompt(session_id, "usage tool"))
      client.wait_idle(session_id)
      let updates = client.updates(session_id)
      assert_eq(
        updates_of(updates, "token_usage"),
        token_usage_entries("deepseek-v4-flash"),
      )
      assert_eq(updates_of(updates, "usage_update"), usage_windows())
      guard updates is [.., last] else { fail("missing idle update") }
      assert_true(is_idle_update(last))
      let _ = client.shutdown()

      let resumed = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(resumed.initialize_v2())
      ignore(
        resumed.request("session/resume", {
          "sessionId": session_id,
          "cwd": sandbox.workspace,
          "replayFrom": { "type": "start" },
        }),
      )
      let replayed = resumed.updates(session_id)
      assert_true(updates_of(replayed, "replay_complete").length() == 1)
      assert_true(updates_of(replayed, "agent_message_chunk").length() > 0)
      assert_true(updates_of(replayed, "token_usage").is_empty())
      assert_true(updates_of(replayed, "usage_update").is_empty())
      let _ = resumed.shutdown()
    })
  })
}

///|
async test "acp v1 reports the aggregated prompt usage without opt-in" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-usage-v1-")
      defer sandbox.drop()
      let mock = start_usage_mock(group)
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v1())
      let session_id = client.new_session(sandbox.workspace)
      let result = client.prompt(session_id, "usage tool v1")
      assert_eq(json_str(result, "stopReason"), "end_turn")
      assert_eq(json_get(result, "usage"), {
        "totalTokens": 260,
        "inputTokens": 60,
        "cachedReadTokens": 160,
        "cachedWriteTokens": 10,
        "outputTokens": 30,
        "thoughtTokens": 5,
      })
      let updates = client.updates(session_id)
      assert_true(updates_of(updates, "token_usage").is_empty())
      assert_eq(updates_of(updates, "usage_update"), usage_windows())
      let _ = client.shutdown()
    })
  })
}

///|
async test "acp v1 opt-in tokenUsage switches to per-call updates" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-usage-v1-opt-")
      defer sandbox.drop()
      let mock = start_usage_mock(group)
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(
        client.initialize_v1(client_capabilities={
          "session": { "tokenUsage": {} },
        }),
      )
      let session_id = client.new_session(sandbox.workspace)
      let result = client.prompt(session_id, "usage tool v1 opt-in")
      assert_eq(json_str(result, "stopReason"), "end_turn")
      assert_false(result is { "usage": _, .. })
      assert_eq(
        updates_of(client.updates(session_id), "token_usage"),
        token_usage_entries("deepseek-v4-flash"),
      )
      let _ = client.shutdown()
    })
  })
}

///|
async test "acp v1 reports null usage when no call was measured" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-usage-v1-null-")
      defer sandbox.drop()
      let mock = start_usage_mock(group)
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v1())
      let session_id = client.new_session(sandbox.workspace)
      let result = client.prompt(session_id, "usage no-usage")
      assert_eq(json_str(result, "stopReason"), "end_turn")
      assert_eq(json_get(result, "usage"), Json::null())
      let updates = client.updates(session_id)
      assert_true(updates_of(updates, "token_usage").is_empty())
      assert_true(updates_of(updates, "usage_update").is_empty())
      let _ = client.shutdown()
    })
  })
}

///|
async test "unknown models report token usage without a context window" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-usage-unknown-")
      defer sandbox.drop()
      let mock = start_usage_mock(group)
      let env = sandbox.env(mock.base_url())
      env["PIM_MODEL"] = "custom-unknown-model"
      env["PIM_TOOLS"] = "bash"
      let client = start_acp(group, ["acp"], env, sandbox.workspace)
      ignore(client.initialize_v2())
      let session_id = client.new_session(sandbox.workspace)
      ignore(client.prompt(session_id, "usage single"))
      client.wait_idle(session_id)
      let updates = client.updates(session_id)
      assert_eq(updates_of(updates, "token_usage"), [
        {
          "sessionUpdate": "token_usage",
          "usage": first_call_expected(),
          "model": "custom-unknown-model",
        },
      ])
      assert_true(updates_of(updates, "usage_update").is_empty())
      let _ = client.shutdown()
    })
  })
}
