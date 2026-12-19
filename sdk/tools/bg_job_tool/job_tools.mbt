///|
pub const JOB_LIST_TOOL_NAME : String = "job_list"

///|
pub const JOB_OUTPUT_TOOL_NAME : String = "job_output"

///|
pub const JOB_STOP_TOOL_NAME : String = "job_stop"

///|
pub const JOB_WAIT_TOOL_NAME : String = "job_wait"

///|
const JOB_STOP_GRACE_MS : Int32 = 5000

///|
fn job_text_result(text : String) -> @agent_loop.ToolResult {
  {
    content: [@agent_loop.InputMessageContent::Text(text)],
    details: {},
    is_error: false,
    structured_content: None,
    usage: None,
  }
}

///|
fn find_job_or_fail(
  bg : @bgjobs.BgJobs,
  job_id : String,
) -> @bgjobs.JobSnapshot raise {
  match bg.snapshot(job_id) {
    Some(job) => job
    None =>
      fail(
        "unknown background job: \{job_id}. Use job_list to see running and recently finished jobs.",
      )
  }
}

///|
fn job_meta_lines(job : @bgjobs.JobSnapshot) -> Array[String] {
  let lines = [
    "Job: \{job.id}",
    "Status: \{job.status_label()}",
    "Command: \{@bgjobs.brief_job_command(job.command)}",
    "Log: \{job.log_path}",
  ]
  match job.stop_reason {
    Some(reason) => lines.push("Stop reason: \{reason}")
    None => ()
  }
  lines
}

///|
/// Build `job_list`, `job_output`, `job_stop`, and `job_wait` over one registry.
///
/// - `bg`: registry whose task group is bound by the host.
/// - Returns definitions in list/output/stop/wait order.
pub fn new_job_tool_definitions(
  bg : @bgjobs.BgJobs,
) -> Array[@tools.ToolDefinition] {
  let list = @tools.ToolDefinition::new(
    name=JOB_LIST_TOOL_NAME,
    label="Background Job List",
    description="List background jobs started with bash run_in_background: running jobs first (with elapsed seconds), then recently finished ones. Returns job ids for job_output, job_stop, and job_wait.",
    parameters={
      "type": "object",
      "properties": {},
      "additionalProperties": false,
    },
    execute=(_, _input, _on_update) => {
      let running = bg.running()
      let finished = bg.recent()
      if running.length() == 0 && finished.length() == 0 {
        return job_text_result("No background jobs.")
      }
      let lines : Array[String] = []
      if running.length() > 0 {
        lines.push("Running (\{running.length()}):")
        for job in running {
          let elapsed = ((@env.now() - job.started_at) / 100).to_double() / 10
          lines.push(
            "  \{job.id}  \{elapsed}s  \{@bgjobs.brief_job_command(job.command)}",
          )
        }
      }
      if finished.length() > 0 {
        lines.push("Finished (last \{finished.length()}):")
        for job in finished {
          lines.push(
            "  \{job.id}  \{job.status_label()}  \{@bgjobs.brief_job_command(job.command)}",
          )
        }
      }
      job_text_result(lines.join("\n"))
    },
  )
  let output = @tools.ToolDefinition::new(
    name=JOB_OUTPUT_TOOL_NAME,
    label="Background Job Output",
    description="Read a background job's status and output without waiting. Over 12,000 characters, shows up to 4,000 from the start and 8,000 from the end. Search the full log with grep -n in bash.",
    parameters={
      "type": "object",
      "properties": {
        "job_id": {
          "type": "string",
          "description": "Job id from bash run_in_background or job_list",
        },
        "tail_bytes": {
          "type": "integer",
          "description": "Return only the last N bytes instead of the default preview",
          "minimum": 1,
        },
      },
      "required": ["job_id"],
      "additionalProperties": false,
    },
    execute=(_, input, _on_update) => {
      guard input is { "job_id": String(job_id), .. } else {
        fail("job_output requires a string `job_id` argument")
      }
      let tail_bytes = match input {
        { "tail_bytes": Number(value, ..), .. } => {
          guard value.to_int() > 0 else {
            fail("tail_bytes should be greater than zero")
          }
          Some(value.to_int())
        }
        _ => None
      }
      let job = find_job_or_fail(bg, job_id)
      let running = !job.status.is_terminal()
      if !running {
        bg.mark_surfaced(job_id)
      }
      let lines = job_meta_lines(job)
      lines.push("")
      match tail_bytes {
        Some(n) => {
          lines.push("--- output tail ---")
          lines.push(
            bg.read_tail(job_id, n) catch {
              err => "failed to read job log: \{err}"
            },
          )
          lines.push(@xfs.log_search_hint(job.log_path))
        }
        None => {
          lines.push("--- output ---")
          let preview = @xfs.read_command_preview(job.log_path, running~) catch {
            err => fail("failed to read job log: \{err}")
          }
          lines.push(preview.content)
          if preview.full_output_path is None {
            lines.push(@xfs.log_search_hint(job.log_path))
          }
        }
      }
      job_text_result(lines.join("\n"))
    },
  )
  let stop = @tools.ToolDefinition::new(
    name=JOB_STOP_TOOL_NAME,
    label="Background Job Stop",
    description="Stop a running background job: SIGTERM first, then SIGKILL after a five second grace. Returns the final status.",
    parameters={
      "type": "object",
      "properties": {
        "job_id": {
          "type": "string",
          "description": "Job id from bash run_in_background or job_list",
        },
        "reason": {
          "type": "string",
          "description": "Optional reason recorded in the job list",
        },
      },
      "required": ["job_id"],
      "additionalProperties": false,
    },
    execute=(_, input, _on_update) => {
      guard input is { "job_id": String(job_id), .. } else {
        fail("job_stop requires a string `job_id` argument")
      }
      let reason = match input {
        { "reason": String(reason), .. } => Some(reason)
        _ => None
      }
      let job = find_job_or_fail(bg, job_id)
      if job.status.is_terminal() {
        bg.mark_surfaced(job_id)
        let lines = job_meta_lines(job)
        lines.push("")
        lines.push("Job \{job.id} is already \{job.status_label()}.")
        return job_text_result(lines.join("\n"))
      }
      bg.request_stop(job_id, reason~)
      let stopped = @async.any([
        () => {
          bg.wait_terminal(job_id)
          true
        },
        () => {
          @async.sleep(JOB_STOP_GRACE_MS + 2000)
          false
        },
      ])
      let current = match bg.snapshot(job_id) {
        Some(job) => job
        None => job
      }
      let lines = job_meta_lines(current)
      lines.push("")
      if stopped {
        lines.push("Job \{current.id} stopped.")
      } else {
        lines.push("Job \{current.id} stop requested; still shutting down.")
      }
      job_text_result(lines.join("\n"))
    },
  )
  let wait = @tools.ToolDefinition::new(
    name=JOB_WAIT_TOOL_NAME,
    label="Background Job Wait",
    description="Block until any of the given background jobs finishes, or new user input arrives, or the timeout (default 300 seconds) expires. Use it only when no useful independent work remains.",
    parameters={
      "type": "object",
      "properties": {
        "job_ids": {
          "type": "array",
          "items": { "type": "string" },
          "description": "Job ids to wait on",
        },
        "timeout": {
          "type": "integer",
          "description": "Optional wait timeout in seconds (default 300)",
          "minimum": 1,
        },
      },
      "required": ["job_ids"],
      "additionalProperties": false,
    },
    execute=(_, input, _on_update) => {
      let job_ids : Array[String] = match input {
        { "job_ids": Array(job_ids), .. } =>
          job_ids
          .iter()
          .filter_map(job_id => {
            match job_id {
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
      guard job_ids.length() > 0 else {
        fail("job_wait requires a non-empty `job_ids` array argument")
      }
      if timeout is Some(t) && t <= 0 {
        fail("timeout should be greater than zero")
      }
      for job_id in job_ids {
        ignore(find_job_or_fail(bg, job_id))
      }
      let woken = @async.any([
        () => {
          bg.wait_any_terminal(job_ids)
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
      let mut any_terminal = false
      for job_id in job_ids {
        match bg.snapshot(job_id) {
          Some(job) => if job.status.is_terminal() { any_terminal = true }
          None => ()
        }
      }
      let reason = if any_terminal { "job_completed" } else { woken }
      for job_id in job_ids {
        match bg.snapshot(job_id) {
          Some(job) => if job.status.is_terminal() { bg.mark_surfaced(job_id) }
          None => ()
        }
      }
      let lines : Array[String] = ["job_wait reason=\{reason}"]
      for job_id in job_ids {
        match bg.snapshot(job_id) {
          Some(job) => lines.push("\{job_id} \{job.status_label()}")
          None => lines.push("\{job_id} unavailable")
        }
      }
      lines.push("Read output with job_output.")
      job_text_result(lines.join("\n"))
    },
  )
  [list, output, stop, wait]
}
