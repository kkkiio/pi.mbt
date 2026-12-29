///|
async test "acp v2 injects background job reminders and completion notifications" {
  guard e2e_enabled() else { return }
  @async.with_timeout(90000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-jobs-")
      defer sandbox.drop()
      let bg_acked = Ref(false)
      let detach_acked = Ref(false)
      let reminder_turns = Ref(0)
      let mock = start_mock_provider(group, async fn(req, conn) {
        let transcript = req.body.stringify()
        let last_user = last_user_text(req.body)
        if !transcript.contains("\"call_bg_start\"") {
          respond_sse(
            conn,
            tool_call_events("call_bg_start", "bash", {
              "command": "sleep 0.6; echo job-done",
              "run_in_background": true,
            }),
          )
        } else if !bg_acked.val {
          bg_acked.val = true
          respond_sse(conn, text_events("bg", "bg-ack"))
        } else if last_user.contains("<job-reminder>") {
          reminder_turns.val += 1
          respond_sse(conn, text_events("reminder", "reminder-ack"))
        } else if last_user.contains("<job-notification>") {
          respond_sse(conn, text_events("notify", "notify-ack"))
        } else if last_user.contains("start a long build") &&
          !transcript.contains("\"call_detach\"") {
          respond_sse(
            conn,
            tool_call_events("call_detach", "bash", {
              "command": "sleep 8",
              "timeout": 1,
            }),
          )
        } else if !detach_acked.val && last_user.contains("start a long build") {
          detach_acked.val = true
          respond_sse(conn, text_events("detach", "detach-ack"))
        } else {
          respond_sse(conn, text_events("unexpected", "unexpected"))
        }
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session(sandbox.workspace)
      ignore(client.prompt(session_id, "start the background job"))
      wait_until(
        () => {
          user_message_texts(client.updates(session_id))
          .iter()
          .any(text => text.contains("<job-notification>"))
        },
        "job notification",
        timeout_ms=8000,
      )
      wait_until(
        () => idle_count(client.updates(session_id)) >= 2,
        "idle after notification",
        timeout_ms=8000,
      )
      let notifications : Array[String] = []
      for text in user_message_texts(client.updates(session_id)) {
        if text.contains("<job-notification>") {
          notifications.push(text)
        }
      }
      assert_eq(notifications.length(), 1)
      let notification_text = notifications[0]
      assert_true(notification_text.contains("exit code 0"))
      assert_true(notification_text.contains("job-done"))
      assert_true(notification_text.contains("job-"))
      wait_until(
        () => reminder_turns.val >= 1,
        "reminder turn",
        timeout_ms=3000,
      )
      assert_eq(reminder_turns.val, 1)
      assert_true(
        any_request_contains(
          mock.requests,
          "running in background with ID: job-",
        ),
      )
      assert_true(
        instructions(mock.requests[0].body).contains("run_in_background"),
      )
      let tool_names0 = tool_names(mock.requests[0].body)
      for name in ["job_list", "job_output", "job_stop", "job_wait"] {
        assert_true(tool_names0.contains(name))
      }
      ignore(client.prompt(session_id, "start a long build"))
      wait_until(
        () => idle_count(client.updates(session_id)) >= 3,
        "idle after detach",
        timeout_ms=8000,
      )
      assert_true(
        any_request_contains(
          mock.requests,
          "auto-backgrounded after 1s with ID: job-",
        ),
      )
      let jobs_dir = sandbox.session_dir + "/jobs"
      let logs = @xfs.read_dir(jobs_dir)
      let mut found_log = false
      for name in logs {
        if name.has_prefix("job-") && name.has_suffix(".log") {
          found_log = true
        }
      }
      assert_true(found_log)
      ignore(client.shutdown())
    })
  })
}
