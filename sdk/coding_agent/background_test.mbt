///|
fn bg_text_of(content : Array[@agent_loop.InputMessageContent]) -> String {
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
fn bg_defs(bg : @coding_agent.BgTasks) -> Array[@tools.ToolDefinition] {
  @coding_agent.new_bg_tool_definitions(bg)
}

///|
fn bg_tool(
  bg : @coding_agent.BgTasks,
  name : String,
) -> @tools.ToolDefinition raise {
  let mut found : @tools.ToolDefinition? = None
  for tool in bg_defs(bg) {
    if tool.name == name {
      found = Some(tool)
      break
    }
  }
  match found {
    Some(tool) => tool
    None => fail("missing tool \{name}")
  }
}

///|
/// Extract the task id from a backgrounded command's hand-off text.
fn extract_task_id(text : String) -> String raise {
  let marker = "ID: "
  guard text.find(marker) is Some(start) else { fail("no task id in: \{text}") }
  let id_start = start + marker.length()
  let id_end = id_start + 11
  guard text.length() >= id_end else { fail("no task id in: \{text}") }
  let id = text[id_start:id_end].to_owned()
  guard id.has_prefix("bg-") else { fail("no task id in: \{text}") }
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
      ) => Some(bg_text_of(message.content))
      _ => None
    }
  })
}

///|
/// A backgrounded command returns its id and a real log path immediately,
/// and its completion is steered into the same run as a task notification.
async test "background task completion steers a notification into the run" {
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([
    @faux.faux_message(
      [
        @faux.faux_tool_call("bash", {
          "command": "echo done-bg",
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
  let bg = @coding_agent.new_bg_tasks()
  let journal = @agent_session.InMemorySessionJournal()
  let session = @coding_agent.new_coding_session(
    llm,
    cwd="/tmp",
    journal~,
    bg=Some(bg),
  )
  @async.with_task_group() <| group => {
    assert_true(bg.bind(group))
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
  let handoff = bg_text_of(results[0].content)
  assert_true(handoff.contains("running in background with ID: bg-"))
  let marker = "Output is being written to: "
  let log_start = handoff.find(marker)
  assert_true(log_start is Some(_))
  let id = extract_task_id(handoff)
  let rest = handoff[log_start.unwrap() + marker.length():]
  let log_path = match rest.find("\n") {
    Some(end) => rest[:end].to_owned()
    None => rest.to_owned()
  }
  assert_true(log_path.has_prefix("/"))
  assert_true(log_path.has_suffix("\{id}.log"))
  assert_true(@xfs.path_exists(log_path))
  let texts = user_texts(journal)
  let notifications = texts.filter(text => text.contains("<task-notification>"))
  assert_eq(notifications.length(), 1)
  assert_true(notifications[0].contains(id))
  assert_true(notifications[0].contains("exit code 0"))
  assert_true(notifications[0].contains("done-bg"))
}

///|
/// With no `bg`, the bash tool keeps its plain shape: no run_in_background
/// parameter and no background tools registered.
test "background capability is absent without bg" {
  let plain = @coding_agent.new_bash_tool_definition(cwd="/tmp")
  assert_false(plain.parameters.stringify().contains("run_in_background"))
  let bg = @coding_agent.new_bg_tasks()
  let enabled = @coding_agent.new_bash_tool_definition(cwd="/tmp", bg=Some(bg))
  assert_true(enabled.parameters.stringify().contains("run_in_background"))
}

///|
/// A foreground command that outlives its timeout detaches into a background
/// task instead of dying; its completion goes through the idle hook once the
/// run has ended, and a deliberate stop produces no notification.
async test "timeout detaches the command and notifies through the idle hook" {
  let bg = @coding_agent.new_bg_tasks()
  let outbox : Array[@agent_loop.UserMessage] = []
  bg.set_idle_delivery(message => outbox.push(message))
  let tool = @coding_agent.new_bash_tool_definition(cwd="/tmp", bg=Some(bg))
  @async.with_task_group() <| group => {
    assert_true(bg.bind(group))
    let result = (tool.execute)(
      "call-detach",
      { "command": "sleep 2", "timeout": 1 },
      (_, _) => (),
    )
    let text = bg_text_of(result.content)
    assert_true(text.contains("auto-backgrounded after 1s with ID: bg-"))
    let id = extract_task_id(text)
    @async.sleep(2500)
    assert_eq(outbox.length(), 1)
    let notification = outbox[0]
    let notification_text = match notification.content {
      [@agent_loop.InputMessageContent::Text(text), ..] => text
      _ => ""
    }
    assert_true(notification_text.contains("<task-notification>"))
    assert_true(notification_text.contains(id))
    assert_true(notification_text.contains("exit code 0"))
  }
}

///|
/// A deliberate stop kills the task and suppresses the completion
/// notification.
async test "bg_stop stops a running task without a notification" {
  let bg = @coding_agent.new_bg_tasks()
  let outbox : Array[@agent_loop.UserMessage] = []
  bg.set_idle_delivery(message => outbox.push(message))
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    bg=Some(bg),
  )
  let stop_tool = bg_tool(bg, @coding_agent.BG_STOP_TOOL_NAME)
  let wait_tool = bg_tool(bg, @coding_agent.BG_WAIT_TOOL_NAME)
  @async.with_task_group() <| group => {
    assert_true(bg.bind(group))
    let started = (bash_tool.execute)(
      "call-stop-1",
      { "command": "sleep 30", "run_in_background": true },
      (_, _) => (),
    )
    let id = extract_task_id(bg_text_of(started.content))
    let stopped = (stop_tool.execute)(
      "call-stop-2",
      { "task_id": Json::string(id) },
      (_, _) => (),
    )
    let stop_text = bg_text_of(stopped.content)
    assert_true(stop_text.contains("stopped"))
    @async.sleep(500)
    assert_eq(outbox.length(), 0)
    let waited = (wait_tool.execute)(
      "call-stop-3",
      { "task_ids": [Json::string(id)] },
      (_, _) => (),
    )
    let wait_text = bg_text_of(waited.content)
    assert_true(wait_text.contains("reason=job_completed"))
    assert_true(wait_text.contains("stopped"))
  }
}

///|
/// bg_wait unblocks on task completion, on user input, and on timeout.
async test "bg_wait wakes on completion, user input, and timeout" {
  let bg = @coding_agent.new_bg_tasks()
  let outbox : Array[@agent_loop.UserMessage] = []
  bg.set_idle_delivery(message => outbox.push(message))
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    bg=Some(bg),
  )
  let wait_tool = bg_tool(bg, @coding_agent.BG_WAIT_TOOL_NAME)
  @async.with_task_group() <| group => {
    assert_true(bg.bind(group))
    let quick = (bash_tool.execute)(
      "call-wait-1",
      { "command": "sleep 0.4; echo waitdone", "run_in_background": true },
      (_, _) => (),
    )
    let quick_id = extract_task_id(bg_text_of(quick.content))
    let completed = (wait_tool.execute)(
      "call-wait-2",
      { "task_ids": [Json::string(quick_id)] },
      (_, _) => (),
    )
    let completed_text = bg_text_of(completed.content)
    assert_true(completed_text.contains("reason=job_completed"))
    assert_true(completed_text.contains("exit=0"))
    let slow = (bash_tool.execute)(
      "call-wait-3",
      { "command": "sleep 30", "run_in_background": true },
      (_, _) => (),
    )
    let slow_id = extract_task_id(bg_text_of(slow.content))
    group.spawn_bg(no_wait=true, async fn() {
      @async.sleep(200)
      bg.poke_user_input()
    })
    let woken = (wait_tool.execute)(
      "call-wait-4",
      { "task_ids": [Json::string(slow_id)], "timeout": 10 },
      (_, _) => (),
    )
    assert_true(bg_text_of(woken.content).contains("reason=user_input"))
    let timed_out = (wait_tool.execute)(
      "call-wait-5",
      { "task_ids": [Json::string(slow_id)], "timeout": 1 },
      (_, _) => (),
    )
    assert_true(bg_text_of(timed_out.content).contains("reason=timeout"))
    ignore(
      (bg_tool(bg, @coding_agent.BG_STOP_TOOL_NAME).execute)(
        "call-wait-6",
        { "task_id": Json::string(slow_id) },
        (_, _) => (),
      ),
    )
  }
}

///|
/// A task's log is readable while it runs and after it finishes.
async test "bg_output reads a live task tail" {
  let bg = @coding_agent.new_bg_tasks()
  let bash_tool = @coding_agent.new_bash_tool_definition(
    cwd="/tmp",
    bg=Some(bg),
  )
  let output_tool = bg_tool(bg, @coding_agent.BG_OUTPUT_TOOL_NAME)
  @async.with_task_group() <| group => {
    assert_true(bg.bind(group))
    let started = (bash_tool.execute)(
      "call-out-1",
      {
        "command": "echo line1; echo line2; sleep 30",
        "run_in_background": true,
      },
      (_, _) => (),
    )
    let id = extract_task_id(bg_text_of(started.content))
    @async.sleep(300)
    let output = (output_tool.execute)(
      "call-out-2",
      { "task_id": Json::string(id) },
      (_, _) => (),
    )
    let output_text = bg_text_of(output.content)
    assert_true(output_text.contains("line1"))
    assert_true(output_text.contains("line2"))
    assert_true(output_text.contains("Task: \{id}"))
    ignore(
      (bg_tool(bg, @coding_agent.BG_STOP_TOOL_NAME).execute)(
        "call-out-3",
        { "task_id": Json::string(id) },
        (_, _) => (),
      ),
    )
  }
}
