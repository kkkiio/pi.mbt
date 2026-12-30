///|
async test "acp v2 injects background job reminders and completion notifications" {
  @async.with_timeout(30000, () => {
    @async.with_task_group(group => {
      let dir = @xfs.create_temp_dir("pim-acp-jobs-")
      defer remove_temp_dir(dir)
      let calls = Ref(0)
      let first_tools : Ref[Array[String]] = Ref([])
      let first_system_prompt = Ref("")
      let bg_acked = Ref(false)
      let detach_acked = Ref(false)
      let reminders = Ref(0)
      let saw_running = Ref(false)
      let saw_auto_background = Ref(false)
      let llm = FnLLM::new(fn(ctx) -> Reply {
        let transcript = transcript_text(ctx)
        let user = last_user_text(ctx)
        if calls.val == 0 {
          first_tools.val = context_tool_names(ctx)
          first_system_prompt.val = ctx.system_prompt
        }
        calls.val += 1
        if transcript.contains("running in background with ID: job-") {
          saw_running.val = true
        }
        if transcript.contains("auto-backgrounded after 1s with ID: job-") {
          saw_auto_background.val = true
        }
        if !transcript.contains("\"call_bg_start\"") {
          reply_tool("call_bg_start", "bash", {
            "command": "sleep 0.6; echo job-done",
            "run_in_background": true,
          })
        } else if !bg_acked.val {
          bg_acked.val = true
          reply_text("bg-ack")
        } else if user.contains("<job-reminder>") {
          reminders.val += 1
          reply_text("reminder-ack")
        } else if user.contains("<job-notification>") {
          reply_text("notify-ack")
        } else if user.contains("start a long build") &&
          !transcript.contains("\"call_detach\"") {
          reply_tool("call_detach", "bash", {
            "command": "sleep 8",
            "timeout": 1,
          })
        } else if !detach_acked.val && user.contains("start a long build") {
          detach_acked.val = true
          reply_text("detach-ack")
        } else {
          reply_text("unexpected")
        }
      })
      let client = start_acp_test(
        group,
        test_config(llm, session_dir=Some(dir), session_dirs=[dir]),
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session(dir)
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
      wait_until(() => reminders.val >= 1, "reminder turn", timeout_ms=3000)
      assert_eq(reminders.val, 1)
      assert_true(saw_running.val)
      assert_true(first_system_prompt.val.contains("run_in_background"))
      for name in ["job_list", "job_output", "job_stop", "job_wait"] {
        assert_true(first_tools.val.contains(name))
      }
      ignore(client.prompt(session_id, "start a long build"))
      wait_until(
        () => idle_count(client.updates(session_id)) >= 3,
        "idle after detach",
        timeout_ms=8000,
      )
      assert_true(saw_auto_background.val)
      let logs = @xfs.read_dir(dir + "/jobs")
      let mut found_log = false
      for name in logs {
        if name.has_prefix("job-") && name.has_suffix(".log") {
          found_log = true
        }
      }
      assert_true(found_log)
    })
  })
}
