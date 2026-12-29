///|
async test "session prompt idempotency key deduplicates retries" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let llm = ScriptedLLM::new([reply_text("ok")])
      let client = start_acp_test(group, test_config(llm))
      ignore(client.initialize_v2())
      let session_id = client.new_session("/tmp")
      let accepted = client.request("session/prompt", {
        "sessionId": session_id,
        "idempotencyKey": "idem-1",
        "prompt": [{ "type": "text", "text": "hello" }],
      })
      let retry = client.request("session/prompt", {
        "sessionId": session_id,
        "idempotencyKey": "idem-1",
        "prompt": [{ "type": "text", "text": "hello" }],
      })
      assert_eq(json_str(retry, "messageId"), json_str(accepted, "messageId"))
      client.wait_idle(session_id)
      assert_eq(llm.cursor, 1)
      assert_eq(agent_text(client.updates(session_id)), "ok")
    })
  })
}
