///|
async test "acp v2 streams incrementally and serializes queued prompts" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-queue-")
      defer sandbox.drop()
      let stream_gate = Gate::Gate()
      let queue_gate = Gate::Gate()
      let stream_head = [
        ev_created(),
        ev_item_added(0, text_item_in_progress("stream")),
        ev_text_delta(0, "first"),
        ev_text_delta(0, "-middle"),
      ]
      let stream_tail = [
        ev_text_delta(0, "-last"),
        ev_item_done(0, text_item("stream", "first-middle-last")),
        ev_completed(
          [text_item("stream", "first-middle-last")],
          usage=usage_json(10, 4),
        ),
      ]
      let mock = start_mock_provider(group, async fn(req, conn) {
        let text = user_text(req.body)
        if text == "stream" {
          conn.send_response(200, "OK", extra_headers={
            "Content-Type": "text/event-stream",
          })
          conn.text.write(sse_body(stream_head))
          conn.flush_partial_data()
          stream_gate.wait()
          conn.text.write(sse_body(stream_tail))
          conn.end_response()
        } else if text.contains("queue-first") {
          queue_gate.wait()
          respond_sse(conn, text_events("queue", "first-reply"))
        } else {
          respond_sse(conn, text_events("echo", text))
        }
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v2())
      let stream_session = client.new_session(sandbox.workspace)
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

      let queue_session = client.new_session(sandbox.workspace)
      let before = mock.requests.length()
      ignore(client.prompt(queue_session, "queue-first"))
      wait_until(
        () => mock.requests.length() == before + 1,
        "first model request",
      )
      let second = client.prompt(queue_session, "queue-second")
      assert_true(json_str(second, "messageId").length() > 0)
      @async.sleep(50)
      assert_eq(mock.requests.length(), before + 1)
      queue_gate.release()
      wait_until(
        () => mock.requests.length() == before + 2,
        "second model request",
      )
      wait_until(
        () => idle_count(client.updates(queue_session)) >= 2,
        "two idle turns",
      )
      let requests = mock.requests
      assert_eq(user_text(requests[requests.length() - 2].body), "queue-first")
      assert_eq(user_text(requests[requests.length() - 1].body), "queue-second")
    })
  })
}

///|
async test "acp v2 cancel close and resume drop queued prompts" {
  guard e2e_enabled() else { return }
  @async.with_timeout(90000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-queue-cancel-")
      defer sandbox.drop()
      let gates : Map[String, Gate] = Map([])
      let mock = start_mock_provider(group, async fn(req, conn) {
        let text = user_text(req.body)
        if text.contains("cancel-first") {
          for key in ["cancel", "close", "resume"] {
            if text.contains("-" + key) {
              match gates.get(key) {
                Some(gate) => gate.wait()
                None => ()
              }
            }
          }
          respond_sse(conn, text_events("cancelled", "cancelled"))
        } else if text.contains("cancel-second") {
          respond_sse(conn, text_events("second", "should-not-run"))
        } else {
          respond_sse(conn, text_events("echo", text))
        }
      })
      for key in ["cancel", "close", "resume"] {
        gates.set(key, Gate::Gate())
      }
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v2())
      for action in ["cancel", "close", "resume"] {
        let session_id = client.new_session(sandbox.workspace)
        let before = mock.requests.length()
        ignore(client.prompt(session_id, "cancel-first-" + action))
        wait_until(
          () => mock.requests.length() == before + 1,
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
              "cwd": sandbox.workspace,
            }),
          )
        }
        wait_until(
          () => has_idle_with_stop(client.updates(session_id), "cancelled"),
          action + " idle after cancel",
        )
        assert_eq(mock.requests.length(), before + 1)
        assert_eq(agent_text(client.updates(session_id)), "")
        match gates.get(action) {
          Some(gate) => gate.release()
          None => ()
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
      ignore(client.shutdown())
    })
  })
}
