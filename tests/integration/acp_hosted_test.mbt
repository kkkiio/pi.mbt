///|
fn hosted_search_item() -> Json {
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
fn hosted_search_in_progress() -> Json {
  {
    "type": "web_search_call",
    "id": "ws_acp",
    "status": "in_progress",
    "kind": "deep_search",
    "action": { "type": "search", "queries": ["hosted"] },
  }
}

///|
fn hosted_late_item() -> Json {
  {
    "type": "web_search_call",
    "id": "ws_acp_late",
    "status": "completed",
    "kind": "deep_search",
    "action": { "type": "open_page", "url": "https://example.com/page" },
  }
}

///|
fn hosted_orphan_item() -> Json {
  {
    "type": "web_search_call",
    "id": "ws_acp_orphan",
    "status": "completed",
    "kind": "deep_search",
    "action": { "type": "search", "queries": ["orphan"], "sources": [] },
  }
}

///|
fn hosted_orphan_in_progress() -> Json {
  {
    "type": "web_search_call",
    "id": "ws_acp_orphan",
    "status": "in_progress",
    "kind": "deep_search",
    "action": { "type": "search", "queries": ["orphan"] },
  }
}

///|
fn hosted_events() -> Array[(String, Json)] {
  let message = text_item("hosted", "hosted-acp-answer")
  let events : Array[(String, Json)] = [ev_created()]
  events.push(ev_item_added(0, hosted_search_in_progress()))
  events.push(("response.web_search_call.in_progress", { "output_index": 0 }))
  events.push(("response.web_search_call.searching", { "output_index": 0 }))
  events.push(("response.web_search_call.completed", { "output_index": 0 }))
  events.push(ev_item_done(0, hosted_search_item()))
  events.push(ev_item_added(1, hosted_orphan_in_progress()))
  events.push(("response.web_search_call.in_progress", { "output_index": 1 }))
  events.push(ev_item_added(2, text_item_in_progress("hosted")))
  for ch in "hosted-acp-answer" {
    events.push(ev_text_delta(2, ch.to_string()))
  }
  events.push(ev_item_done(2, message))
  events.push(
    ev_completed(
      [hosted_search_item(), hosted_late_item(), hosted_orphan_item(), message],
      usage=usage_json(10, 4),
    ),
  )
  events
}

///|
async test "acp v2 completes hosted web search calls live and on replay" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-hosted-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, async fn(_req, conn) {
        respond_sse(conn, hosted_events())
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session(sandbox.workspace)
      ignore(client.prompt(session_id, "search hosted"))
      client.wait_idle(session_id)
      let updates = client.updates(session_id)
      assert_true(has_tool_status(updates, "in_progress"))
      assert_true(
        completed_ids_include(updates, [
          "ws_acp", "ws_acp_late", "ws_acp_orphan",
        ]),
      )
      assert_true(completed_raw_output_is(updates, "web_search_call"))
      assert_false(has_tool_status(updates, "failed"))
      assert_eq(agent_text(updates), "hosted-acp-answer")
      assert_eq(
        count_tools_of_type(mock.requests[0].body, "deepseek_web_search"),
        1,
      )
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
      assert_true(
        completed_ids_include(replayed, [
          "ws_acp", "ws_acp_late", "ws_acp_orphan",
        ]),
      )
      assert_false(has_tool_status(replayed, "failed"))
      let _ = resumed.shutdown()
    })
  })
}
