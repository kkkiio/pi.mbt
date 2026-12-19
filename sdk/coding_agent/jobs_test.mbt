///|
fn content_text(content : Array[@agent_loop.InputMessageContent]) -> String {
  let parts = StringBuilder()
  for block in content {
    match block {
      @agent_loop.InputMessageContent::Text(text) => parts.write_string(text)
      _ => ()
    }
  }
  parts.to_string()
}

///|
fn job_tool(
  jobs : @bgjobs.BgJobs,
  name : String,
) -> @tools.ToolDefinition raise {
  for tool in @bg_job_tool.new_job_tool_definitions(jobs) {
    if tool.name == name {
      return tool
    }
  }
  fail("missing tool \{name}")
}

///|
fn job_id_from_text(text : String) -> String raise {
  let marker = "ID: "
  guard text.find(marker) is Some(start) else { fail("no job id in: \{text}") }
  let id_start = start + marker.length()
  let id_end = id_start + 12
  guard text.length() >= id_end else { fail("no job id in: \{text}") }
  let id = text[id_start:id_end].to_owned()
  guard id.has_prefix("job-") else { fail("no job id in: \{text}") }
  id
}

///|
fn user_texts(journal : @agent_session.InMemorySessionJournal) -> Array[String] {
  journal
  .get_entries()
  .filter_map(entry => {
    match entry.content {
      @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::User(message),
      ) => Some(content_text(message.content))
      _ => None
    }
  })
}

///|
async test "background job completion steers a notification into the run" {
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([
    @faux.faux_message(
      [
        @faux.faux_tool_call("bash", {
          "command": "echo done-job",
          "run_in_background": true,
        }),
      ],
      stop_reason=@agent_loop.StopReason::ToolUse,
    ),
    @faux.faux_message(
      [@faux.faux_tool_call("bash", { "command": "sleep 0.6" })],
      stop_reason=@agent_loop.StopReason::ToolUse,
    ),
    @faux.faux_message([@faux.faux_text("noted")]),
  ])
  let jobs = @bgjobs.BgJobs::new()
  let journal = @agent_session.InMemorySessionJournal()
  let session = @coding_agent.new_coding_session(
    llm,
    cwd="/tmp",
    journal~,
    jobs=Some(jobs),
  )
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    session.prompt([
      {
        content: [@agent_loop.InputMessageContent::Text("start it")],
        timestamp: 1786903823973,
      },
    ])
  }
  let results = journal
    .get_entries()
    .filter_map(entry => {
      match entry.content {
        @agent_session.SessionEntryContent::Message(
          @agent_loop.AgentMessage::ToolResult(result),
        ) => Some(result)
        _ => None
      }
    })
  let handoff = content_text(results[0].content)
  assert_true(handoff.contains("running in background with ID: job-"))
  let marker = "Output is being written to: "
  let log_start = handoff.find(marker)
  assert_true(log_start is Some(_))
  let id = job_id_from_text(handoff)
  let rest = handoff[log_start.unwrap() + marker.length():]
  let log_path = match rest.find("\n") {
    Some(end) => rest[:end].to_owned()
    None => rest.to_owned()
  }
  assert_true(log_path.has_prefix("/"))
  assert_true(log_path.has_suffix("\{id}.log"))
  assert_true(@xfs.path_exists(log_path))
  let notifications = user_texts(journal).filter(text => {
    text.contains("<job-notification>")
  })
  assert_eq(notifications.length(), 1)
  assert_true(notifications[0].contains(id))
  assert_true(notifications[0].contains("exit code 0"))
  assert_true(notifications[0].contains("done-job"))
  assert_true(notifications[0].contains("grep -n --"))
}

///|
test "background capability is absent without jobs" {
  let plain = @coding_agent.new_bash_tool_definition(cwd="/tmp")
  assert_false(plain.parameters.stringify().contains("run_in_background"))
  let jobs = @bgjobs.BgJobs::new()
  let enabled = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    jobs=Some(jobs),
  )
  assert_true(enabled.parameters.stringify().contains("run_in_background"))
}

///|
async test "timeout detaches the command and notifies through the idle hook" {
  let jobs = @bgjobs.BgJobs::new()
  let outbox : Array[@agent_loop.UserMessage] = []
  jobs.set_idle_delivery(message => outbox.push(message))
  let tool = @coding_agent.new_bash_tool_definition(cwd="/tmp", jobs=Some(jobs))
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let result = (tool.execute)(
      "call-detach",
      { "command": "sleep 2", "timeout": 1 },
      (_, _) => (),
    )
    let text = content_text(result.content)
    assert_true(text.contains("auto-backgrounded after 1s with ID: job-"))
    let id = job_id_from_text(text)
    @async.sleep(2500)
    assert_eq(outbox.length(), 1)
    let notification_text = match outbox[0].content {
      [@agent_loop.InputMessageContent::Text(text), ..] => text
      _ => ""
    }
    assert_true(notification_text.contains("<job-notification>"))
    assert_true(notification_text.contains(id))
    assert_true(notification_text.contains("exit code 0"))
  }
}

///|
async test "job_stop stops a running job without a notification" {
  let jobs = @bgjobs.BgJobs::new()
  let outbox : Array[@agent_loop.UserMessage] = []
  jobs.set_idle_delivery(message => outbox.push(message))
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    jobs=Some(jobs),
  )
  let stop_tool = job_tool(jobs, @bg_job_tool.JOB_STOP_TOOL_NAME)
  let wait_tool = job_tool(jobs, @bg_job_tool.JOB_WAIT_TOOL_NAME)
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let started = (bash_tool.execute)(
      "call-stop-1",
      { "command": "sleep 30", "run_in_background": true },
      (_, _) => (),
    )
    let id = job_id_from_text(content_text(started.content))
    let stopped = (stop_tool.execute)(
      "call-stop-2",
      { "job_id": Json::string(id) },
      (_, _) => (),
    )
    assert_true(content_text(stopped.content).contains("stopped"))
    @async.sleep(500)
    assert_eq(outbox.length(), 0)
    let waited = (wait_tool.execute)(
      "call-stop-3",
      { "job_ids": [Json::string(id)] },
      (_, _) => (),
    )
    let wait_text = content_text(waited.content)
    assert_true(wait_text.contains("reason=job_completed"))
    assert_true(wait_text.contains("stopped"))
  }
}

///|
async test "job_wait wakes on completion, user input, and timeout" {
  let jobs = @bgjobs.BgJobs::new()
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    jobs=Some(jobs),
  )
  let wait_tool = job_tool(jobs, @bg_job_tool.JOB_WAIT_TOOL_NAME)
  let stop_tool = job_tool(jobs, @bg_job_tool.JOB_STOP_TOOL_NAME)
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let quick = (bash_tool.execute)(
      "call-wait-1",
      { "command": "sleep 0.4; echo waitdone", "run_in_background": true },
      (_, _) => (),
    )
    let quick_id = job_id_from_text(content_text(quick.content))
    let completed = (wait_tool.execute)(
      "call-wait-2",
      { "job_ids": [Json::string(quick_id)] },
      (_, _) => (),
    )
    let completed_text = content_text(completed.content)
    assert_true(completed_text.contains("reason=job_completed"))
    assert_true(completed_text.contains("exit=0"))
    let slow = (bash_tool.execute)(
      "call-wait-3",
      { "command": "sleep 30", "run_in_background": true },
      (_, _) => (),
    )
    let slow_id = job_id_from_text(content_text(slow.content))
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(200)
      jobs.poke_user_input()
    })
    let woken = (wait_tool.execute)(
      "call-wait-4",
      { "job_ids": [Json::string(slow_id)], "timeout": 10 },
      (_, _) => (),
    )
    assert_true(content_text(woken.content).contains("reason=user_input"))
    let timed_out = (wait_tool.execute)(
      "call-wait-5",
      { "job_ids": [Json::string(slow_id)], "timeout": 1 },
      (_, _) => (),
    )
    assert_true(content_text(timed_out.content).contains("reason=timeout"))
    ignore(
      (stop_tool.execute)("call-wait-6", { "job_id": Json::string(slow_id) }, (
        _,
        _,
      ) => ()),
    )
  }
}

///|
async test "job_output reads a live job tail" {
  let jobs = @bgjobs.BgJobs::new()
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    jobs=Some(jobs),
  )
  let output_tool = job_tool(jobs, @bg_job_tool.JOB_OUTPUT_TOOL_NAME)
  let stop_tool = job_tool(jobs, @bg_job_tool.JOB_STOP_TOOL_NAME)
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let started = (bash_tool.execute)(
      "call-out-1",
      {
        "command": "echo line1; echo line2; sleep 30",
        "run_in_background": true,
      },
      (_, _) => (),
    )
    let id = job_id_from_text(content_text(started.content))
    @async.sleep(300)
    let output = (output_tool.execute)(
      "call-out-2",
      { "job_id": Json::string(id) },
      (_, _) => (),
    )
    let output_text = content_text(output.content)
    assert_true(output_text.contains("line1"))
    assert_true(output_text.contains("line2"))
    assert_true(output_text.contains("Job: \{id}"))
    ignore(
      (stop_tool.execute)("call-out-3", { "job_id": Json::string(id) }, (_, _) => {
        ()
      }),
    )
  }
}

///|
test "jobs bash output schema covers completed results and handoffs" {
  let jobs = @bgjobs.BgJobs::new()
  let tool = @coding_agent.new_bash_tool_definition(cwd="/tmp", jobs=Some(jobs))
  guard tool.output_schema is Some(schema) else {
    fail("expected an output schema")
  }
  let text = schema.stringify()
  assert_true(text.contains("anyOf"))
  assert_true(text.contains("exit_code"))
  assert_true(text.contains("job_id"))
  assert_true(text.contains("log_path"))
  let plain = @coding_agent.new_bash_tool_definition(cwd="/tmp")
  guard plain.output_schema is Some(plain_schema) else {
    fail("expected an output schema")
  }
  assert_false(plain_schema.stringify().contains("job_id"))
}

///|
async test "foreground bash still runs when job capacity is full" {
  let jobs = @bgjobs.BgJobs::new(max_running=1)
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    jobs=Some(jobs),
  )
  let stop_tool = job_tool(jobs, @bg_job_tool.JOB_STOP_TOOL_NAME)
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let started = (bash_tool.execute)(
      "call-full-1",
      { "command": "sleep 30", "run_in_background": true },
      (_, _) => (),
    )
    let id = job_id_from_text(content_text(started.content))
    let foreground = (bash_tool.execute)(
      "call-full-2",
      { "command": "echo foreground-ok" },
      (_, _) => (),
    )
    assert_false(foreground.is_error)
    assert_true(content_text(foreground.content).contains("foreground-ok"))
    let marker_dir = @xfs.create_temp_dir("pim-job-capacity-")
    defer @xfs.remove_dir(marker_dir)
    let marker = "\{marker_dir}/side-effect"
    let rejected = try {
      ignore(
        (bash_tool.execute)(
          "call-full-3",
          { "command": "touch \{marker}", "run_in_background": true },
          (_, _) => (),
        ),
      )
      false
    } catch {
      _ => true
    }
    assert_true(rejected)
    assert_false(@xfs.path_exists(marker))
    ignore(
      (stop_tool.execute)("call-full-4", { "job_id": Json::string(id) }, (_, _) => {
        ()
      }),
    )
  }
}

///|
async test "steering an SDK session wakes a waiting job_wait" {
  let jobs = @bgjobs.BgJobs::new()
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    jobs=Some(jobs),
  )
  let stop_tool = job_tool(jobs, @bg_job_tool.JOB_STOP_TOOL_NAME)
  let journal = @agent_session.InMemorySessionJournal()
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let started = (bash_tool.execute)(
      "call-steer-start",
      { "command": "sleep 30", "run_in_background": true },
      (_, _) => (),
    )
    let id = job_id_from_text(content_text(started.content))
    let llm = @faux.FauxLLM::FauxLLM()
    llm.set_responses([
      @faux.faux_message(
        [
          @faux.faux_tool_call("job_wait", {
            "job_ids": [Json::string(id)],
            "timeout": 10,
          }),
        ],
        stop_reason=@agent_loop.StopReason::ToolUse,
      ),
      @faux.faux_message([@faux.faux_text("done")]),
      @faux.faux_message([@faux.faux_text("noted")]),
    ])
    let session = @coding_agent.new_coding_session(
      llm,
      cwd="/tmp",
      journal~,
      jobs=Some(jobs),
    )
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(300)
      ignore(
        session.steer(
          @coding_agent.SteerInput::Prompt({
            content: [@agent_loop.InputMessageContent::Text("interrupt")],
            timestamp: 1786903823973,
          }),
        ),
      )
    })
    session.prompt([
      {
        content: [@agent_loop.InputMessageContent::Text("wait")],
        timestamp: 1786903823973,
      },
    ])
    let results = journal
      .get_entries()
      .filter_map(entry => {
        match entry.content {
          @agent_session.SessionEntryContent::Message(
            @agent_loop.AgentMessage::ToolResult(result),
          ) =>
            if result.tool_name == "job_wait" {
              Some(content_text(result.content))
            } else {
              None
            }
          _ => None
        }
      })
    assert_eq(results.length(), 1)
    assert_true(results[0].contains("reason=user_input"))
    ignore(
      (stop_tool.execute)("call-steer-stop", { "job_id": Json::string(id) }, (
        _,
        _,
      ) => ()),
    )
  }
}

///|
async fn steer_wait_reason(
  input_kind : String,
  wake : Bool,
  wait_timeout_s : Int32,
) -> String {
  let jobs = @bgjobs.BgJobs::new()
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    jobs=Some(jobs),
  )
  let stop_tool = job_tool(jobs, @bg_job_tool.JOB_STOP_TOOL_NAME)
  let journal = @agent_session.InMemorySessionJournal()
  let mut reason = ""
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let started = (bash_tool.execute)(
      "call-steer-start",
      { "command": "sleep 30", "run_in_background": true },
      (_, _) => (),
    )
    let id = job_id_from_text(content_text(started.content))
    let llm = @faux.FauxLLM::FauxLLM()
    llm.set_responses([
      @faux.faux_message(
        [
          @faux.faux_tool_call("job_wait", {
            "job_ids": [Json::string(id)],
            "timeout": wait_timeout_s,
          }),
        ],
        stop_reason=@agent_loop.StopReason::ToolUse,
      ),
      @faux.faux_message([@faux.faux_text("done")]),
      @faux.faux_message([@faux.faux_text("noted")]),
    ])
    let session = @coding_agent.new_coding_session(
      llm,
      cwd="/tmp",
      journal~,
      jobs=Some(jobs),
    )
    let input : @coding_agent.SteerInput = if input_kind == "notice" {
      @coding_agent.SteerInput::Notice({
        content: [@agent_loop.InputMessageContent::Text("notice")],
        timestamp: 1786903823973,
      })
    } else {
      @coding_agent.SteerInput::Prompt({
        content: [@agent_loop.InputMessageContent::Text("interrupt")],
        timestamp: 1786903823973,
      })
    }
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(200)
      ignore(session.steer(input, wake~))
    })
    session.prompt([
      {
        content: [@agent_loop.InputMessageContent::Text("wait")],
        timestamp: 1786903823973,
      },
    ])
    let results = journal
      .get_entries()
      .filter_map(entry => {
        match entry.content {
          @agent_session.SessionEntryContent::Message(
            @agent_loop.AgentMessage::ToolResult(result),
          ) =>
            if result.tool_name == "job_wait" {
              Some(content_text(result.content))
            } else {
              None
            }
          _ => None
        }
      })
    assert_eq(results.length(), 1)
    reason = results[0]
    ignore(
      (stop_tool.execute)("call-steer-stop", { "job_id": Json::string(id) }, (
        _,
        _,
      ) => ()),
    )
  }
  reason
}

///|
async test "notice steer does not wake job_wait unless wake is requested" {
  let timed_out = steer_wait_reason("notice", false, 1)
  assert_true(timed_out.contains("reason=timeout"))
  let woken = steer_wait_reason("notice", true, 10)
  assert_true(woken.contains("reason=user_input"))
}

///|
async test "foreground and background commands share a searchable preview and support byte tails" {
  let jobs = @bgjobs.BgJobs::new()
  let bash = @coding_agent.new_bash_tool_definition(cwd="/tmp", jobs=Some(jobs))
  let output = job_tool(jobs, @bg_job_tool.JOB_OUTPUT_TOOL_NAME)
  let wait = job_tool(jobs, @bg_job_tool.JOB_WAIT_TOOL_NAME)
  let command = "printf 'BEGIN%060000dEND' 0"
  @async.with_task_group() <| group => {
    assert_true(jobs.bind(group))
    let foreground = (bash.execute)("fg", { "command": command }, (_, _) => ())
    let started = (bash.execute)(
      "bg",
      { "command": command, "run_in_background": true },
      (_, _) => (),
    )
    let id = job_id_from_text(content_text(started.content))
    ignore(
      (wait.execute)("wait", { "job_ids": [Json::string(id)] }, (_, _) => ()),
    )
    let result = (output.execute)("out", { "job_id": id }, (_, _) => ())
    for text in [content_text(foreground.content), content_text(result.content)] {
      assert_true(
        text.contains(
          "BEGIN" + "0".repeat(3995) + "\n[... 48008 bytes omitted ...]",
        ),
      )
      assert_true(text.contains("[Search: grep -n -- 'pattern' "))
      assert_true(text.has_suffix("\n" + "0".repeat(7997) + "END"))
    }
    let tail = (output.execute)("tail", { "job_id": id, "tail_bytes": 5 }, (
      _,
      _,
    ) => ())
    assert_true(
      content_text(tail.content).contains("--- output tail ---\n00END\n"),
    )
  }
}
