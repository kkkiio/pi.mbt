///|
fn opencode_sse() -> String {
  let chunks : Array[String] = [
    "data: {\"choices\":[{\"index\":0,\"delta\":{\"role\":\"assistant\",\"content\":\"glm \"},\"finish_reason\":null}]}\n\n",
    "data: {\"choices\":[{\"index\":0,\"delta\":{\"content\":\"ok\"},\"finish_reason\":null}]}\n\n",
    "data: {\"choices\":[{\"index\":0,\"delta\":{},\"finish_reason\":\"stop\"}],\"usage\":{\"prompt_tokens\":5,\"completion_tokens\":2,\"total_tokens\":7}}\n\n",
    "data: [DONE]\n\n",
  ]
  chunks.join("")
}

///|
async test "opencode provider routing and prompt idempotency" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-opencode-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, async fn(_req, conn) {
        conn.send_response(200, "OK", extra_headers={
          "Content-Type": "text/event-stream",
        })
        conn.text.write(opencode_sse())
        conn.end_response()
      })
      let env = sandbox.env(mock.base_url())
      env["PIM_PROVIDER"] = "opencode-go"
      env["PIM_MODEL"] = "glm-5.3"
      env["PIM_THINKING"] = "low"
      env["PIM_TOOLS"] = "bash"
      env["OPENCODE_API_KEY"] = "offline-opencode-key"
      env["OPENCODE_GO_BASE_URL"] = mock.base_url() + "/v1"
      let client = start_acp(group, ["acp"], env, sandbox.workspace)
      let init = client.initialize_v2()
      assert_eq(json_get(init, "protocolVersion"), Json::number(2.0))
      let session_caps = json_get(json_get(init, "capabilities"), "session")
      if json_has(session_caps, "prompt") {
        assert_false(json_has(json_get(session_caps, "prompt"), "image"))
      }
      let session_id = client.new_session(sandbox.workspace)
      let accepted = client.prompt(session_id, "hello glm")
      assert_true(json_str(accepted, "messageId").length() > 0)
      client.wait_idle(session_id)
      let idle = first_idle(client.updates(session_id))
      assert_eq(json_str(idle, "stopReason"), "end_turn")
      assert_eq(agent_text(client.updates(session_id)), "glm ok")
      assert_eq(mock.requests.length(), 1)
      let request = mock.requests[0]
      assert_eq(request.path, "/v1/chat/completions")
      assert_eq(
        request.headers.get("authorization"),
        Some("Bearer offline-opencode-key"),
      )
      assert_eq(request.headers.get("x-opencode-session"), Some(session_id))
      assert_eq(json_get(request.body, "model"), Json::string("glm-5.3"))
      assert_eq(json_get(request.body, "reasoning_effort"), Json::string("low"))
      assert_eq(json_get(request.body, "stream"), Json::boolean(true))
      let idem_accepted = client.request("session/prompt", {
        "sessionId": session_id,
        "idempotencyKey": "idem-1",
        "prompt": [{ "type": "text", "text": "hello glm" }],
      })
      let idem_retry = client.request("session/prompt", {
        "sessionId": session_id,
        "idempotencyKey": "idem-1",
        "prompt": [{ "type": "text", "text": "hello glm" }],
      })
      assert_eq(
        json_str(idem_retry, "messageId"),
        json_str(idem_accepted, "messageId"),
      )
      wait_until(
        () => idle_count(client.updates(session_id)) >= 2,
        "second idle state update",
      )
      assert_eq(mock.requests.length(), 2)
      ignore(client.shutdown())
    })
  })
}
