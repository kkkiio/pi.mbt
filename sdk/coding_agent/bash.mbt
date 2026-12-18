///|
pub using @bash_tool {type BashExecParams, type BashExecError}

///|
pub const BASH_TOOL_NAME = "bash"

///|
/// Build the bash tool.
///
/// - `cwd`: working directory for commands.
/// - `exec`: executor used when no background registry is attached.
/// - `jobs`: when present, enables `run_in_background`, auto-backgrounding on
///   timeout, and the job tools; `None` keeps plain bash.
pub fn new_bash_tool_definition(
  cwd~ : String = @env.current_dir().unwrap(),
  exec~ : async (@bash_tool.BashExecParams) -> Int32 = @bash_tool.local_bash_exec,
  jobs~ : @bgjobs.BgJobs? = None,
) -> @tools.ToolDefinition {
  let tool = @bash_tool.new_bash_tool_definition(cwd~, exec~)
  match jobs {
    None =>
      {
        ..tool,
        description: "Execute a bash command in the current working directory. Returns stdout and stderr. Output is truncated to last \{DEFAULT_MAX_LINES} lines or \{DEFAULT_MAX_BYTES / 1024}KB (whichever is hit first). If truncated, full output is saved to a temp file. Optionally provide a timeout in seconds.",
        execute: (_, input, on_update) => {
          execute_bash_tool(cwd, input, on_update~, exec~)
        },
      }
    Some(jobs) => new_jobs_bash_tool_definition(cwd, jobs)
  }
}

///|
let bash_jobs_output_schema : Json = {
  "anyOf": [
    @bash_tool.bash_output_schema,
    {
      "type": "object",
      "properties": {
        "job_id": { "type": "string", "description": "Background job id" },
        "log_path": {
          "type": "string",
          "description": "Path to the job output log",
        },
      },
      "required": ["job_id", "log_path"],
    },
  ],
}

///|
fn new_jobs_bash_tool_definition(
  cwd : String,
  jobs : @bgjobs.BgJobs,
) -> @tools.ToolDefinition {
  let timeout_s = jobs.background_after_s()
  @tools.ToolDefinition::new(
    name=BASH_TOOL_NAME,
    label="bash",
    description="Execute a bash command in the current working directory. Returns stdout and stderr. Output is truncated to last \{DEFAULT_MAX_LINES} lines or \{DEFAULT_MAX_BYTES / 1024}KB (whichever is hit first); if truncated, full output is saved to a file. A command that outlives its timeout moves to the background instead of being killed and notifies you when it completes.",
    prompt_guidelines=[
      "Use bash for file operations like ls, rg, find", "Use run_in_background=true for commands expected to run for a long time (dev servers, watchers, long builds); do not poll or sleep on background jobs — continue with other work. Use nohup/setsid only for processes that must outlive the session.",
    ],
    parameters={
      "type": "object",
      "properties": {
        "command": {
          "type": "string",
          "description": "The bash command to execute",
        },
        "timeout": {
          "type": "integer",
          "description": "Timeout in seconds before the command moves to the background (default \{timeout_s})",
          "minimum": 1,
        },
        "run_in_background": {
          "type": "boolean",
          "description": "Start the command in the background immediately",
        },
      },
      "required": ["command"],
      "additionalProperties": false,
    },
    output_schema=Some(bash_jobs_output_schema),
    execute=(_, input, on_update) => {
      execute_bash_tool_jobs(jobs, cwd, input, on_update~)
    },
  )
}

///|
fn job_handoff_text(
  head : String,
  job_id : String,
  log_path : String,
) -> String {
  let text = StringBuilder()
  text.write_string("\{head} ID: \{job_id}.\n")
  text.write_string("Output is being written to: \{log_path}\n")
  text.write_string(
    "next_step: You will be automatically notified when it completes — do NOT wait or poll; continue with your current work.",
  )
  text.to_string()
}

///|
fn job_handle(exec : BashExecution) -> @bgjobs.JobHandle {
  @bgjobs.JobHandle::new(
    wait_terminal=async fn() { exec.wait_terminal() },
    request_stop=fn() { exec.request_stop() },
    status=fn() {
      match exec.status {
        Exited(code) => @bgjobs.JobStatus::Exited(code)
        Killed => @bgjobs.JobStatus::Stopped
        Running | Backgrounded => @bgjobs.JobStatus::Running
      }
    },
    stop_reason=fn() {
      if exec.killed_by_output_limit {
        Some("output limit")
      } else {
        match exec.capture_error {
          Some(_) => Some("output capture failed")
          None => None
        }
      }
    },
  )
}

///|
async fn execute_bash_tool_jobs(
  jobs : @bgjobs.BgJobs,
  cwd : String,
  input : Json,
  on_update? : @agent_loop.ToolExecUpdateCallback,
) -> @agent_loop.ToolResult {
  let params : BashToolInput = @json.from_json(input)
  let command = params.command
  if command.length() <= 0 {
    fail("command should not be empty")
  }
  if params.timeout is Some(timeout) && timeout <= 0 {
    fail("timeout should be greater than zero")
  }
  jobs.check_capacity()
  if params.run_in_background is Some(true) {
    return start_background_command(jobs, cwd, command)
  }
  await_foreground_command(jobs, cwd, command, params.timeout, on_update?)
}

///|
async fn start_background_command(
  jobs : @bgjobs.BgJobs,
  cwd : String,
  command : String,
) -> @agent_loop.ToolResult {
  let group = jobs.supervisor_group() catch { err => fail(err.to_string()) }
  let (job_id, log_path) = jobs.allocate() catch {
    err => fail(err.to_string())
  }
  let accumulator = @xfs.OutputAccumulator(
    max_lines=DEFAULT_MAX_LINES,
    max_bytes=DEFAULT_MAX_BYTES,
    temp_file_prefix="pim-bash",
    spill_path=Some(log_path),
  )
  accumulator.materialize() catch {
    err => fail("failed to create job log \{log_path}: \{err}")
  }
  let exec = BashExecution::start(
    group,
    command,
    cwd,
    accumulator,
    hard_output_cap=jobs.hard_output_cap(),
  )
  ignore(exec.background())
  let job = jobs.register(job_id, log_path, command, job_handle(exec)) catch {
    err => {
      exec.request_stop()
      fail(err.to_string())
    }
  }
  let text = job_handoff_text(
    "Command running in background with",
    job.id,
    job.log_path,
  )
  {
    content: [@agent_loop.InputMessageContent::Text(text)],
    details: {
      "job_id": Json::string(job.id),
      "log_path": Json::string(job.log_path),
    },
    is_error: false,
    structured_content: Some({
      "job_id": Json::string(job.id),
      "log_path": Json::string(job.log_path),
    }),
    usage: None,
  }
}

///|
async fn await_foreground_command(
  jobs : @bgjobs.BgJobs,
  cwd : String,
  command : String,
  timeout : Int32?,
  on_update? : @agent_loop.ToolExecUpdateCallback,
) -> @agent_loop.ToolResult {
  let group = jobs.supervisor_group() catch { err => fail(err.to_string()) }
  let timeout_s = timeout.unwrap_or(jobs.background_after_s())
  let accumulator = @xfs.OutputAccumulator(
    max_lines=DEFAULT_MAX_LINES,
    max_bytes=DEFAULT_MAX_BYTES,
    temp_file_prefix="pim-bash",
  )
  let started_at = @async.now()
  let mut update_dirty = false
  let mut last_update_at : UInt64 = 0
  let emit_output_update = () => {
    guard on_update is Some(onUpdate) && update_dirty is true else { return }
    update_dirty = false
    last_update_at = @env.now()
    let snapshot = accumulator.snapshot(persist_if_truncated=true) catch {
      _ => return
    }
    onUpdate([@agent_loop.InputMessageContent::Text(snapshot.content)], {
      "truncation": if snapshot.truncation.truncated {
        snapshot.truncation
      } else {
        null
      },
      "fullOutputPath": match snapshot.full_output_path {
        Some(value) => Json(value)
        None => null
      },
    })
  }
  let on_data : ((BytesView) -> Unit)? = match on_update {
    Some(_) =>
      Some(_data => {
        update_dirty = true
        let now = @env.now()
        if now >= last_update_at + BASH_UPDATE_THROTTLE_MS.to_uint64() {
          emit_output_update()
        }
      })
    None => None
  }
  if on_update is Some(onUpdate) {
    onUpdate([], {})
  }
  let exec = BashExecution::start(
    group,
    command,
    cwd,
    accumulator,
    on_data?,
    hard_output_cap=jobs.hard_output_cap(),
  )
  let completed = @async.handle_cancellation(() => {
    errdefer exec.request_stop()
    @async.any([
      () => {
        exec.wait_terminal()
        true
      },
      () => {
        @async.sleep(timeout_s * 1000)
        false
      },
    ])
  })
  match completed {
    Some(true) => render_foreground_result(accumulator, exec, started_at)
    Some(false) => detach_foreground_command(jobs, exec, command, timeout_s)
    None => {
      exec.request_stop()
      let snapshot = accumulator.snapshot()
      let (text, _) = format_bash_snapshot(accumulator, snapshot, "")
      fail(append_status(text, "Command aborted"))
    }
  }
}

///|
fn detach_foreground_command(
  jobs : @bgjobs.BgJobs,
  exec : BashExecution,
  command : String,
  timeout_s : Int32,
) -> @agent_loop.ToolResult raise {
  ignore(exec.background())
  let (job_id, log_path) = jobs.allocate() catch {
    err => {
      exec.request_stop()
      fail(err.to_string())
    }
  }
  exec.accumulator.switch_spill_path(log_path) catch {
    err => {
      exec.request_stop()
      fail("failed to create job log \{log_path}: \{err}")
    }
  }
  let job = jobs.register(job_id, log_path, command, job_handle(exec)) catch {
    err => {
      exec.request_stop()
      fail(err.to_string())
    }
  }
  let text = job_handoff_text(
    "Command auto-backgrounded after \{timeout_s}s with",
    job.id,
    job.log_path,
  )
  {
    content: [@agent_loop.InputMessageContent::Text(text)],
    details: {
      "job_id": Json::string(job.id),
      "log_path": Json::string(job.log_path),
    },
    is_error: false,
    structured_content: Some({
      "job_id": Json::string(job.id),
      "log_path": Json::string(job.log_path),
    }),
    usage: None,
  }
}

///|
fn render_foreground_result(
  accumulator : @xfs.OutputAccumulator,
  exec : BashExecution,
  started_at : Int64,
) -> @agent_loop.ToolResult raise {
  let snapshot = accumulator.snapshot(persist_if_truncated=true)
  accumulator.close_temp_file()
  let (output_text, details) = format_bash_snapshot(
    accumulator, snapshot, "(no output)",
  )
  let wall_seconds = ((@async.now() - started_at + 50) / 100).to_double() / 10
  let full_output = accumulator.read_full_output(STRUCTURED_OUTPUT_MAX_BYTES)
  match exec.status {
    Exited(exit_code) => {
      let structured : Map[String, Json] = {
        "output": Json::string(full_output.content),
        "truncated": Json(full_output.truncated),
        "exit_code": Json(exit_code),
        "wall_time_seconds": Json(wall_seconds),
      }
      if full_output.truncated && snapshot.full_output_path is Some(path) {
        structured["full_output_path"] = Json::string(path)
      }
      let structured_content = Some(Json::object(structured))
      if exit_code != 0 {
        return {
          content: [
            @agent_loop.InputMessageContent::Text(
              append_status(
                output_text,
                "Command exited with code \{exit_code}",
              ),
            ),
          ],
          details,
          is_error: true,
          structured_content,
          usage: None,
        }
      }
      {
        content: [@agent_loop.InputMessageContent::Text(output_text)],
        details,
        is_error: false,
        structured_content,
        usage: None,
      }
    }
    _ => {
      let reason = match exec.stop_reason_text() {
        Some(reason) => " (\{reason})"
        None => ""
      }
      {
        content: [
          @agent_loop.InputMessageContent::Text(
            append_status(output_text, "Command was killed\{reason}"),
          ),
        ],
        details,
        is_error: true,
        structured_content: Some({
          "output": Json::string(full_output.content),
          "truncated": Json(full_output.truncated),
          "exit_code": Json(-1),
          "wall_time_seconds": Json(wall_seconds),
        }),
        usage: None,
      }
    }
  }
}

///|
const STRUCTURED_OUTPUT_MAX_BYTES : Int32 = 1024 * 1024

///|
#derive(FromJson)
struct BashToolInput {
  command : String
  timeout : Int32?
  run_in_background : Bool?
}

///|
pub extend BashToolInput with @json.FromJson::{from_json}

///|
async fn execute_bash_tool(
  cwd : String,
  input : Json,
  on_update? : @agent_loop.ToolExecUpdateCallback,
  exec~ : async (BashExecParams) -> Int32,
) -> @agent_loop.ToolResult {
  let params : BashToolInput = @json.from_json(input)
  let command = params.command
  if command.length() <= 0 {
    fail("command should not be empty")
  }
  if params.timeout is Some(timeout) && timeout <= 0 {
    fail("timeout should be greater than zero")
  }
  let started_at = @async.now()
  let override_envs : Map[String, String] = Map([])
  let output = @xfs.OutputAccumulator(
    max_lines=DEFAULT_MAX_LINES,
    max_bytes=DEFAULT_MAX_BYTES,
    temp_file_prefix="pim-bash",
  )
  let mut acceptingOutput = true
  let mut updateDirty = false
  let mut lastUpdateAt : UInt64 = 0
  let mut dataError : String? = None

  let emitOutputUpdate = () => {
    guard on_update is Some(onUpdate) && updateDirty is true else { return }
    updateDirty = false
    lastUpdateAt = @env.now()
    let snapshot = output.snapshot(persist_if_truncated=true) catch {
      _ => return
    }
    onUpdate([@agent_loop.InputMessageContent::Text(snapshot.content)], {
      "truncation": if snapshot.truncation.truncated {
        snapshot.truncation
      } else {
        null
      },
      "fullOutputPath": match snapshot.full_output_path {
        Some(value) => Json(value)
        None => null
      },
    })
  }

  let scheduleOutputUpdate = () => {
    guard on_update is Some(_) else { return }
    updateDirty = true
    let now = @env.now()
    if now >= lastUpdateAt + BASH_UPDATE_THROTTLE_MS.to_uint64() {
      emitOutputUpdate()
    }
  }

  if on_update is Some(onUpdate) {
    onUpdate([], {})
  }

  let handleData = fn(data : BytesView) {
    if !acceptingOutput || dataError is Some(_) {
      return
    }
    output.append(data) catch {
      err => dataError = Some(err.to_string())
    }
    if dataError is None {
      scheduleOutputUpdate()
    }
  }

  let finish_output = fn() raise {
    acceptingOutput = false
    output.finish()
    emitOutputUpdate()
    let snapshot = output.snapshot(persist_if_truncated=true)
    output.close_temp_file()
    return snapshot
  }

  let formatOutput = fn(
    snapshot : @xfs.OutputSnapshot,
    emptyText : String,
  ) -> (String, Json) {
    format_bash_snapshot(output, snapshot, emptyText)
  }

  let appendStatus = fn(text : String, status : String) -> String {
    append_status(text, status)
  }

  let exitCode = try {
    let exitCode = exec({
      command,
      cwd,
      timeout: params.timeout,
      on_data: Some(handleData),
      override_envs,
      inherit_env: true,
    })
    exitCode
  } catch {
    err => {
      let snapshot = finish_output()
      let (text, _) = formatOutput(snapshot, "")
      match err.to_string() {
        "aborted" => fail(appendStatus(text, "Command aborted"))
        [.. "timeout:", .. timeoutSecs] =>
          fail(
            appendStatus(text, "Command timed out after \{timeoutSecs} seconds"),
          )
        _ => raise err
      }
    }
  }

  match dataError {
    Some(message) => fail("failed to persist command output: \{message}")
    None => ()
  }

  let snapshot = finish_output()
  let (outputText, details) = formatOutput(snapshot, "(no output)")
  let wall_seconds = ((@async.now() - started_at + 50) / 100).to_double() / 10
  let full_output = output.read_full_output(STRUCTURED_OUTPUT_MAX_BYTES)
  let structured : Map[String, Json] = {
    "output": Json::string(full_output.content),
    "truncated": Json(full_output.truncated),
    "exit_code": Json(exitCode),
    "wall_time_seconds": Json(wall_seconds),
  }
  if full_output.truncated && snapshot.full_output_path is Some(path) {
    structured["full_output_path"] = Json::string(path)
  }
  let structured_content = Some(Json::object(structured))
  if exitCode != 0 {
    return {
      content: [
        @agent_loop.InputMessageContent::Text(
          appendStatus(outputText, "Command exited with code \{exitCode}"),
        ),
      ],
      details,
      is_error: true,
      structured_content,
      usage: None,
    }
  }
  {
    content: [@agent_loop.InputMessageContent::Text(outputText)],
    details,
    is_error: false,
    structured_content,
    usage: None,
  }
}

///|
struct BashToolDetails {
  truncation : @xfs.TruncationResult?
  full_output_path : String?
}

///|
pub impl ToJson for BashToolDetails with fn to_json(self : BashToolDetails) -> Json {
  {
    "truncation": match self.truncation {
      Some(value) => value.to_json()
      None => null
    },
    "fullOutputPath": match self.full_output_path {
      Some(value) => Json(value)
      None => null
    },
  }
}

///|
pub extend BashToolDetails with ToJson::{to_json}

///|
const DEFAULT_MAX_LINES : Int32 = 2000

///|
const DEFAULT_MAX_BYTES : Int32 = 50 * 1024

///|
const BASH_UPDATE_THROTTLE_MS = 100

///|
/// Render a command snapshot as bounded text and details JSON.
fn format_bash_snapshot(
  accumulator : @xfs.OutputAccumulator,
  snapshot : @xfs.OutputSnapshot,
  emptyText : String,
) -> (String, Json) {
  let truncation = snapshot.truncation
  let text = StringBuilder()
  text.write_string() <| (match snapshot.content {
    "" => emptyText
    c => c
  })
  let details = if truncation.truncated {
    let startLine = truncation.total_lines - truncation.output_lines + 1
    let endLine = truncation.total_lines
    let fullOutputPath = snapshot.full_output_path.unwrap_or("")
    if truncation.last_line_partial {
      let lastLineSize = accumulator.get_last_line_bytes()
      text <+
        "\n\n[Showing last \{truncation.output_bytes} bytes of line \{endLine} (line is \{lastLineSize} bytes). Full output: \{fullOutputPath}]"
    } else if truncation.truncated_by is Some("lines") {
      text <+
        "\n\n[Showing lines \{startLine}-\{endLine} of \{truncation.total_lines}. Full output: \{fullOutputPath}]"
    } else {
      text <+
        "\n\n[Showing lines \{startLine}-\{endLine} of \{truncation.total_lines} (\{DEFAULT_MAX_BYTES} byte limit). Full output: \{fullOutputPath}]"
    }
    BashToolDetails::{
      truncation: Some(truncation),
      full_output_path: snapshot.full_output_path,
    }
  } else {
    BashToolDetails::{ truncation: None, full_output_path: None, }
  }
  return (text.to_string(), @json.to_json(details))
}

///|
/// Append a one-line status to non-empty output, or return the status alone.
fn append_status(text : String, status : String) -> String {
  match text {
    "" => status
    text =>
      (
        $|\{text}
        $|
        $|\{status}
      )
  }
}
