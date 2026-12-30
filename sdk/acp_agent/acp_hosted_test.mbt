///|
fn hosted_search_result() -> Json {
  {
    "type": "web_search_call",
    "id": "ws_acp",
    "status": "completed",
    "kind": "deep_search",
    "action": {
      "type": "search",
      "queries": ["hosted"],
      "sources": [
        { "type": "url", "url": "https://example.com", "title": "Example" },
      ],
    },
  }
}

///|
async test "acp v2 completes hosted web search calls live and on replay" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let dir = @xfs.create_temp_dir("pim-acp-hosted-")
      defer remove_temp_dir(dir)
      let llm = ScriptedLLM::new([
        Reply::Reply(
          generation_message([
            tool_call_content(
              "ws_acp",
              "web_search",
              { "type": "search", "queries": ["hosted"] },
              provider_executed=true,
            ),
            hosted_result_content(
              "ws_acp",
              "web_search",
              hosted_search_result(),
            ),
            text_content("hosted-acp-answer"),
          ]),
        ),
      ])
      let client = start_acp_test(
        group,
        test_config(llm, session_dir=Some(dir), session_dirs=[dir], hosted_tools=[
          @agent_loop.HostedTool::WebSearch,
        ]),
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session(dir)
      ignore(client.prompt(session_id, "search hosted"))
      client.wait_idle(session_id)
      let updates = client.updates(session_id)
      assert_true(has_status(updates, "in_progress"))
      assert_true(completed_ids_include(updates, ["ws_acp"]))
      assert_true(completed_raw_output_is(updates, "web_search_call"))
      assert_false(has_status(updates, "failed"))
      assert_eq(agent_text(updates), "hosted-acp-answer")

      let resumed = start_acp_test(
        group,
        test_config(
          ScriptedLLM::new([]),
          session_dir=Some(dir),
          session_dirs=[dir],
          hosted_tools=[@agent_loop.HostedTool::WebSearch],
        ),
      )
      ignore(resumed.initialize_v2())
      ignore(
        resumed.request("session/resume", {
          "sessionId": session_id,
          "cwd": dir,
          "replayFrom": { "type": "start" },
        }),
      )
      let replayed = resumed.updates(session_id)
      assert_true(completed_ids_include(replayed, ["ws_acp"]))
      assert_false(has_status(replayed, "failed"))
    })
  })
}
