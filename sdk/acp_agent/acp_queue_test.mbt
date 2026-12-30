///|
async test "acp v2 streams incrementally and serializes queued prompts" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let stream_gate = Gate::Gate()
      let queue_gate = Gate::Gate()
      let llm = ScriptedLLM::new([
        reply_text(
          "first-middle-last",
          deltas=["first", "-middle", "-last"],
          pause_after_delta=(1, stream_gate),
        ),
        reply_text("first-reply", before=queue_gate),
        reply_text("second-reply"),
      ])
      let client = start_acp_test(group, test_config(llm))
      ignore(client.initialize_v2())
      let stream_session = client.new_session("/tmp")
      ignore(client.prompt(stream_session, "stream"))
      wait_until(
        () => agent_text(client.updates(stream_session)) == "first-middle",
        "text before the provider completes",
      )
      stream_gate.release()
      client.wait_idle(stream_session)
      assert_eq(agent_text(client.updates(stream_session)), "first-middle-last")
      assert_true(
        has_idle_with_stop(client.updates(stream_session), "end_turn"),
      )
      assert_eq(llm.cursor, 1)

      let queue_session = client.new_session("/tmp")
      ignore(client.prompt(queue_session, "queue-first"))
      wait_until(() => llm.cursor == 2, "first queued generate started")
      let second = client.prompt(queue_session, "queue-second")
      assert_true(json_str(second, "messageId").length() > 0)
      @async.sleep(50)
      assert_eq(llm.cursor, 2)
      queue_gate.release()
      wait_until(() => llm.cursor == 3, "second queued generate started")
      wait_until(
        () => idle_count(client.updates(queue_session)) >= 2,
        "two idle turns",
      )
    })
  })
}

///|
async test "acp v2 cancel close and resume drop queued prompts" {
  @async.with_timeout(30000, () => {
    @async.with_task_group(group => {
      let dir = @xfs.create_temp_dir("pim-acp-queue-")
      defer remove_temp_dir(dir)
      let cancel_gate = Gate::Gate()
      let close_gate = Gate::Gate()
      let resume_gate = Gate::Gate()
      let llm = ScriptedLLM::new([
        Reply::Reply(
          generation_message([text_content("cancelled")]),
          before=cancel_gate,
        ),
        reply_text("after-cancel"),
        Reply::Reply(
          generation_message([text_content("cancelled")]),
          before=close_gate,
        ),
        Reply::Reply(
          generation_message([text_content("cancelled")]),
          before=resume_gate,
        ),
        reply_text("after-resume"),
      ])
      let client = start_acp_test(
        group,
        test_config(llm, session_dir=Some(dir), session_dirs=[dir]),
      )
      ignore(client.initialize_v2())
      for action in ["cancel", "close", "resume"] {
        let session_id = client.new_session(dir)
        let cursor_before = llm.cursor
        ignore(client.prompt(session_id, "cancel-first-" + action))
        wait_until(
          () => llm.cursor == cursor_before + 1,
          action + " active turn",
        )
        let queued = client.prompt(session_id, "cancel-second-" + action)
        assert_true(json_str(queued, "messageId").length() > 0)
        @async.sleep(50)
        if action == "cancel" {
          client.notify("session/cancel", { "sessionId": session_id })
        } else if action == "close" {
          ignore(client.request("session/close", { "sessionId": session_id }))
        } else {
          ignore(
            client.request("session/resume", {
              "sessionId": session_id,
              "cwd": dir,
            }),
          )
        }
        wait_until(
          () => has_idle_with_stop(client.updates(session_id), "cancelled"),
          action + " idle after cancel",
        )
        assert_eq(llm.cursor, cursor_before + 1)
        assert_eq(agent_text(client.updates(session_id)), "")
        if action == "cancel" {
          cancel_gate.release()
        } else if action == "close" {
          close_gate.release()
        } else {
          resume_gate.release()
        }
        @async.sleep(50)
        if action == "close" {
          let mut rejected = false
          ignore(client.prompt(session_id, "after-close")) catch {
            @jsonrpc.ResponseError::Failed(message~, ..) => {
              assert_true(message.contains("unknown sessionId"))
              rejected = true
            }
            _ => ()
          }
          assert_true(rejected)
        } else {
          ignore(client.prompt(session_id, "after-" + action))
          wait_until(
            () => has_idle_with_stop(client.updates(session_id), "end_turn"),
            action + " follow-up idle",
          )
        }
      }
    })
  })
}
