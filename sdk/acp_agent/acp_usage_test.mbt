///|
fn usage_first_call() -> @agent_loop.Usage {
  usage_of(30, 20, 60, 10, 5)
}

///|
fn usage_second_call() -> @agent_loop.Usage {
  usage_of(30, 10, 100, 0, 0)
}

///|
fn usage_first_expected() -> Json {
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
fn usage_second_expected() -> Json {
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
fn usage_token_entries(model : String) -> Array[Json] {
  [
    {
      "sessionUpdate": "token_usage",
      "usage": usage_first_expected(),
      "model": model,
    },
    {
      "sessionUpdate": "token_usage",
      "usage": usage_second_expected(),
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
fn usage_llm(context_window~ : Int32 = 1000000) -> ScriptedLLM {
  ScriptedLLM::new(
    [
      reply_tool(
        "call_usage",
        "bash",
        { "command": "echo usage-tool" },
        usage=usage_first_call(),
        model="deepseek-v4-flash",
      ),
      reply_text(
        "usage-done",
        usage=usage_second_call(),
        model="deepseek-v4-flash",
      ),
    ],
    context_window~,
  )
}

///|
async test "acp v2 reports per-call token usage and usage windows without opt-in" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let dir = @xfs.create_temp_dir("pim-acp-usage-")
      defer remove_temp_dir(dir)
      let llm = usage_llm()
      let client = start_acp_test(
        group,
        test_config(llm, session_dir=Some(dir), session_dirs=[dir]),
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session("/tmp")
      ignore(client.prompt(session_id, "usage tool"))
      client.wait_idle(session_id)
      let updates = client.updates(session_id)
      assert_eq(
        updates_of(updates, "token_usage"),
        usage_token_entries("deepseek-v4-flash"),
      )
      assert_eq(updates_of(updates, "usage_update"), usage_windows())
      guard updates is [.., last] else { fail("missing idle update") }
      assert_true(is_idle_update(last))

      let resumed = start_acp_test(
        group,
        test_config(ScriptedLLM::new([]), session_dir=Some(dir), session_dirs=[
          dir,
        ]),
      )
      ignore(resumed.initialize_v2())
      ignore(
        resumed.request("session/resume", {
          "sessionId": session_id,
          "cwd": "/tmp",
          "replayFrom": { "type": "start" },
        }),
      )
      let replayed = resumed.updates(session_id)
      assert_true(updates_of(replayed, "replay_complete").length() == 1)
      assert_true(updates_of(replayed, "agent_message_chunk").length() > 0)
      assert_true(updates_of(replayed, "token_usage").is_empty())
      assert_true(updates_of(replayed, "usage_update").is_empty())
    })
  })
}

///|
async test "acp v1 reports the aggregated prompt usage without opt-in" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let client = start_acp_test(group, test_config(usage_llm()))
      ignore(client.initialize_v1())
      let session_id = client.new_session("/tmp")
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
    })
  })
}

///|
async test "acp v1 opt-in tokenUsage switches to per-call updates" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let client = start_acp_test(group, test_config(usage_llm()))
      ignore(
        client.initialize_v1(client_capabilities={
          "session": { "tokenUsage": {} },
        }),
      )
      let session_id = client.new_session("/tmp")
      let result = client.prompt(session_id, "usage tool v1 opt-in")
      assert_eq(json_str(result, "stopReason"), "end_turn")
      assert_false(result is { "usage": _, .. })
      assert_eq(
        updates_of(client.updates(session_id), "token_usage"),
        usage_token_entries("deepseek-v4-flash"),
      )
    })
  })
}

///|
async test "acp v1 reports null usage when no call was measured" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let llm = ScriptedLLM::new([reply_text("no-usage-done")])
      let client = start_acp_test(group, test_config(llm))
      ignore(client.initialize_v1())
      let session_id = client.new_session("/tmp")
      let result = client.prompt(session_id, "usage no-usage")
      assert_eq(json_str(result, "stopReason"), "end_turn")
      assert_eq(json_get(result, "usage"), Json::null())
      let updates = client.updates(session_id)
      assert_true(updates_of(updates, "token_usage").is_empty())
      assert_true(updates_of(updates, "usage_update").is_empty())
    })
  })
}

///|
async test "unknown models report token usage without a context window" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let llm = ScriptedLLM::new([
        reply_text(
          "single-done",
          usage=usage_first_call(),
          model="custom-unknown-model",
        ),
      ])
      let client = start_acp_test(group, test_config(llm))
      ignore(client.initialize_v2())
      let session_id = client.new_session("/tmp")
      ignore(client.prompt(session_id, "usage single"))
      client.wait_idle(session_id)
      let updates = client.updates(session_id)
      assert_eq(updates_of(updates, "token_usage"), [
        {
          "sessionUpdate": "token_usage",
          "usage": usage_first_expected(),
          "model": "custom-unknown-model",
        },
      ])
      assert_true(updates_of(updates, "usage_update").is_empty())
    })
  })
}
