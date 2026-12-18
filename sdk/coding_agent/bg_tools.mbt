///|
pub const BG_LIST_TOOL_NAME = "bg_list"

///|
pub const BG_OUTPUT_TOOL_NAME = "bg_output"

///|
pub const BG_STOP_TOOL_NAME = "bg_stop"

///|
pub const BG_WAIT_TOOL_NAME = "bg_wait"

///|
const BG_OUTPUT_TAIL_BYTES : Int32 = 32 * 1024

///|
const BG_STOP_GRACE_MS : Int32 = 5000

///|
fn bg_text_result(text : String) -> @agent_loop.ToolResult {
  {
    content: [@agent_loop.InputMessageContent::Text(text)],
    details: {},
    is_error: false,
    structured_content: None,
    usage: None,
  }
}

///|
fn find_task_or_fail(bg : BgTasks, task_id : String) -> BgJob raise {
  match bg.find_job(task_id) {
    Some(job) => job
    None =>
      fail(
        "unknown background task: \{task_id}. Use bg_list to see running and recently finished tasks.",
      )
  }
}

///|
fn job_meta_lines(job : BgJob) -> Array[String] {
  let lines = [
    "Task: \{job.id}",
    "Status: \{job.label()}",
    "Command: \{brief_command(job.command)}",
    "Log: \{job.log_path}",
  ]
  match job.stop_reason {
    Some(reason) => lines.push("Stop reason: \{reason}")
    None => ()
  }
  lines
}

///|
/// Build the four background-task tool definitions sharing one `BgTasks`
/// registry: `bg_list`, `bg_output`, `bg_stop`, and `bg_wait`.
pub fn new_bg_tool_definitions(bg : BgTasks) -> Array[@tools.ToolDefinition] {
  let list = @tools.ToolDefinition::new(
    name=BG_LIST_TOOL_NAME,
    label="Background Task List",
    description="List background tasks started with bash run_in_background: running tasks first (with elapsed seconds), then recently finished ones. Returns task ids for bg_output, bg_stop, and bg_wait.",
    prompt_guidelines=[
      "Check background task status with bg_list; read a task's output with bg_output (non-blocking); stop one with bg_stop; block on specific tasks with bg_wait only when no useful independent work remains.",
    ],
    parameters={
      "type": "object",
      "properties": {},
      "additionalProperties": false,
    },
    execute=(_, _input, _on_update) => {
      let running = bg.running_jobs()
      let finished = bg.recent_jobs()
      if running.length() == 0 && finished.length() == 0 {
        return bg_text_result("No background tasks.")
      }
      let lines : Array[String] = []
      if running.length() > 0 {
        lines.push("Running (\{running.length()}):")
        for job in running {
          let elapsed = ((@env.now() - job.started_at) / 100).to_double() / 10
          lines.push("  \{job.id}  \{elapsed}s  \{brief_command(job.command)}")
        }
      }
      if finished.length() > 0 {
        lines.push("Finished (last \{finished.length()}):")
        for job in finished {
          lines.push(
            "  \{job.id}  \{job.label()}  \{brief_command(job.command)}",
          )
        }
      }
      bg_text_result(lines.join("\n"))
    },
  )
  let output = @tools.ToolDefinition::new(
    name=BG_OUTPUT_TOOL_NAME,
    label="Background Task Output",
    description="Read a background task's output: task meta, the last 32 KiB of its log, and the log path. Non-blocking; use the read tool with offset/limit to page through the full log file.",
    parameters={
      "type": "object",
      "properties": {
        "task_id": {
          "type": "string",
          "description": "Task id from bash run_in_background or bg_list",
        },
        "tail_bytes": {
          "type": "integer",
          "description": "Optional tail size in bytes (default 32768)",
          "minimum": 1,
        },
      },
      "required": ["task_id"],
      "additionalProperties": false,
    },
    execute=(_, input, _on_update) => {
      guard input is { "task_id": String(task_id), .. } else {
        fail("bg_output requires a string `task_id` argument")
      }
      let tail_bytes : Int32 = match input {
        { "tail_bytes": Number(tail_bytes, ..), .. } => tail_bytes.to_int()
        _ => BG_OUTPUT_TAIL_BYTES
      }
      guard tail_bytes > 0 else {
        fail("tail_bytes should be greater than zero")
      }
      let job = find_task_or_fail(bg, task_id)
      if !(job.status is Running) {
        mark_surfaced(job)
      }
      let tail = read_log_tail(job, tail_bytes) catch {
        err => "failed to read task log: \{err}"
      }
      let lines = job_meta_lines(job)
      lines.push("")
      lines.push("--- output tail ---")
      lines.push(tail)
      lines.push("")
      lines.push(
        "Full log: \{job.log_path} (use the read tool with offset/limit to page through it)",
      )
      bg_text_result(lines.join("\n"))
    },
  )
  let stop = @tools.ToolDefinition::new(
    name=BG_STOP_TOOL_NAME,
    label="Background Task Stop",
    description="Stop a running background task: SIGTERM first, then SIGKILL after a five second grace. Returns the final status.",
    parameters={
      "type": "object",
      "properties": {
        "task_id": {
          "type": "string",
          "description": "Task id from bash run_in_background or bg_list",
        },
        "reason": {
          "type": "string",
          "description": "Optional reason recorded in the task list",
        },
      },
      "required": ["task_id"],
      "additionalProperties": false,
    },
    execute=(_, input, _on_update) => {
      guard input is { "task_id": String(task_id), .. } else {
        fail("bg_stop requires a string `task_id` argument")
      }
      let reason = match input {
        { "reason": String(reason), .. } => Some(reason)
        _ => None
      }
      let job = find_task_or_fail(bg, task_id)
      if !(job.status is Running) {
        mark_surfaced(job)
        let lines = job_meta_lines(job)
        lines.push("")
        lines.push("Task \{job.id} is already \{job.label()}.")
        return bg_text_result(lines.join("\n"))
      }
      job.deliberate_stop = true
      match reason {
        Some(reason) => job.stop_reason = Some(reason)
        None => ()
      }
      job.exec.request_stop()
      let stopped = @async.any([
        () => {
          job.exec.wait_terminal()
          true
        },
        () => {
          @async.sleep(BG_STOP_GRACE_MS + 2000)
          false
        },
      ])
      let lines = job_meta_lines(job)
      lines.push("")
      if stopped {
        lines.push("Task \{job.id} stopped.")
      } else {
        lines.push("Task \{job.id} stop requested; still shutting down.")
      }
      bg_text_result(lines.join("\n"))
    },
  )
  let wait = @tools.ToolDefinition::new(
    name=BG_WAIT_TOOL_NAME,
    label="Background Task Wait",
    description="Block until any of the given background tasks finishes, or new user input arrives, or the timeout (default 300 seconds) expires. Use it only when no useful independent work remains; task completion is also notified automatically.",
    parameters={
      "type": "object",
      "properties": {
        "task_ids": {
          "type": "array",
          "items": { "type": "string" },
          "description": "Task ids to wait on",
        },
        "timeout": {
          "type": "integer",
          "description": "Optional wait timeout in seconds (default 300)",
          "minimum": 1,
        },
      },
      "required": ["task_ids"],
      "additionalProperties": false,
    },
    execute=(_, input, _on_update) => {
      let task_ids : Array[String] = match input {
        { "task_ids": Array(task_ids), .. } =>
          task_ids
          .iter()
          .filter_map(task_id => {
            match task_id {
              String(id) => Some(id)
              _ => None
            }
          })
          .collect()
        _ => []
      }
      let timeout : Int32? = match input {
        { "timeout": Number(timeout, ..), .. } => Some(timeout.to_int())
        _ => None
      }
      guard task_ids.length() > 0 else {
        fail("bg_wait requires a non-empty `task_ids` array argument")
      }
      if timeout is Some(t) && t <= 0 {
        fail("timeout should be greater than zero")
      }
      for task_id in task_ids {
        ignore(find_task_or_fail(bg, task_id))
      }
      let reason = @async.any([
        () => {
          bg.wait_jobs_terminal(task_ids)
          "job_completed"
        },
        () => {
          bg.wait_user_input()
          "user_input"
        },
        () => {
          @async.sleep(timeout.unwrap_or(300) * 1000)
          "timeout"
        },
      ])
      for task_id in task_ids {
        match bg.find_job(task_id) {
          Some(job) => if !(job.status is Running) { mark_surfaced(job) }
          None => ()
        }
      }
      let lines : Array[String] = ["bg_wait reason=\{reason}"]
      for task_id in task_ids {
        match bg.find_job(task_id) {
          Some(job) => lines.push("\{task_id} \{job.label()}")
          None => lines.push("\{task_id} unavailable")
        }
      }
      lines.push("Read output with bg_output.")
      bg_text_result(lines.join("\n"))
    },
  )
  [list, output, stop, wait]
}
