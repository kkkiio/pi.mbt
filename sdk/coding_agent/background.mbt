///|
priv enum BgJobStatus {
  Running
  Exited(Int32)
  Stopped
}

///|
priv struct BgJob {
  id : String
  command : String
  log_path : String
  exec : BashExecution
  started_at : UInt64
  mut status : BgJobStatus
  mut notified : Bool
  mut deliberate_stop : Bool
  mut stop_reason : String?
}

///|
fn BgJob::label(self : BgJob) -> String {
  match self.status {
    Running => "running"
    Exited(code) => "exit=\{code}"
    Stopped => {
      let reason = self.stop_reason.map_or("", reason => " (\{reason})")
      "stopped\{reason}"
    }
  }
}

///|
/// Session-scoped registry of background bash tasks. The host binds a task
/// group (`bind`) whose lifetime owns every spawned process, monitor, and
/// watcher; without a binding, background calls fail with an actionable
/// error while plain foreground bash is unaffected. One `BgTasks` is created
/// by the host and passed to `new_coding_session(bg~)`, which attaches the
/// session and registers the background tools.
pub struct BgTasks {
  priv mut group : @async.TaskGroup?
  priv log_dir_override : String?
  priv mut resolved_log_dir : String?
  priv jobs : Map[String, BgJob]
  priv recent : Array[BgJob]
  priv settled : @async.Cond
  priv user_input : @async.Cond
  priv mut session : @agent_session.AgentSession?
  priv mut idle_delivery : (async (@agent_loop.UserMessage) -> Unit)?
  priv mut stopping : Bool
  priv reminded : Map[String, Bool]
  priv default_timeout_s : Int32
  priv max_running : Int32
  priv keep_recent : Int32
  priv hard_output_cap : Int32
  priv hard_timeout_ms : Int32
}

///|
/// Read a positive integer environment variable, falling back to `fallback`.
/// Values that are missing, blank, or fail to parse keep the default.
fn bg_env_int(name : String, fallback : Int32) -> Int32 {
  match @env.get_env_var(name) {
    Some(value) => {
      let parsed = @string.parse_int(value.trim()) catch { _ => 0 }
      if parsed > 0 {
        parsed
      } else {
        fallback
      }
    }
    None => fallback
  }
}

///|
/// Create an empty background task registry.
///
/// - `log_dir`: directory holding per-task output logs; `None` creates a
///   fresh temporary directory on first use.
pub fn new_bg_tasks(log_dir~ : String? = None) -> BgTasks {
  {
    group: None,
    log_dir_override: log_dir,
    resolved_log_dir: None,
    jobs: Map([]),
    recent: [],
    settled: @async.Cond(),
    user_input: @async.Cond(),
    session: None,
    idle_delivery: None,
    stopping: false,
    reminded: Map([]),
    default_timeout_s: bg_env_int("PIM_BASH_TIMEOUT", 300),
    max_running: bg_env_int("PIM_BG_MAX_RUNNING", 16),
    keep_recent: bg_env_int("PIM_BG_KEEP_RECENT", 20),
    hard_output_cap: bg_env_int("PIM_BG_OUTPUT_CAP_MB", 64) * 1024 * 1024,
    hard_timeout_ms: bg_env_int("PIM_BG_HARD_TIMEOUT_S", 1800) * 1000,
  }
}

///|
/// Bind the supervisor task group that owns background processes. Returns
/// `false` (leaving the previous binding) when one is already bound.
pub fn BgTasks::bind(self : BgTasks, group : @async.TaskGroup) -> Bool {
  if self.group is Some(_) {
    return false
  }
  self.group = Some(group)
  true
}

///|
/// Whether a supervisor task group is bound.
pub fn BgTasks::bound(self : BgTasks) -> Bool {
  self.group is Some(_)
}

///|
/// Set the delivery hook used when the session has no active run to steer a
/// notification into (for example an idle ACP session that must be woken by
/// starting a new prompt). Without a hook, undelivered notifications retry
/// once per second until a run accepts them or the registry shuts down.
pub fn BgTasks::set_idle_delivery(
  self : BgTasks,
  hook : async (@agent_loop.UserMessage) -> Unit,
) -> Unit {
  self.idle_delivery = Some(hook)
}

///|
/// Wake any `bg_wait` call: user input arrived, so blocked waits should
/// return control to the model.
pub fn BgTasks::poke_user_input(self : BgTasks) -> Unit {
  self.user_input.broadcast()
}

///|
/// Stop every running task (SIGTERM, then SIGKILL after five seconds) and
/// suppress further notifications. Synchronous; monitors reap the results
/// asynchronously on the bound task group.
pub fn BgTasks::shutdown(self : BgTasks) -> Unit {
  self.stopping = true
  for _, job in self.jobs {
    if job.status is Running {
      job.deliberate_stop = true
      job.exec.request_stop()
    }
  }
}

///|
fn BgTasks::supervisor_group(self : BgTasks) -> @async.TaskGroup raise {
  guard self.group is Some(group) else {
    fail(
      "background tasks are unavailable: the host did not bind a supervisor task group",
    )
  }
  group
}

///|
fn BgTasks::spawn_bg(self : BgTasks, task : async () -> Unit) -> Unit raise {
  let group = self.supervisor_group()
  group.spawn_bg(no_wait=true, allow_failure=true, task)
}

///|
/// Directory holding per-task output logs; created on first use and reused
/// afterwards. Raises `FsError` when creation fails.
fn BgTasks::ensure_log_dir(self : BgTasks) -> String raise FsError {
  match self.resolved_log_dir {
    Some(dir) => return dir
    None => ()
  }
  let dir = match self.log_dir_override {
    Some(dir) => {
      create_dir(dir)
      dir
    }
    None => create_temp_dir("pim-bg")
  }
  self.resolved_log_dir = Some(dir)
  dir
}

///|
const BG_ID_ALPHABET : String = "0123456789abcdefghijklmnopqrstuvwxyz"

///|
fn BgTasks::next_task_id(self : BgTasks) -> String {
  let rand = @random.Rand()
  for _ in 0..<100 {
    let suffix = StringBuilder()
    for _ in 0..<8 {
      suffix.write_char(
        BG_ID_ALPHABET.get_char((rand.uint64() % 36).to_int()).unwrap(),
      )
    }
    let id = "bg-\{suffix.to_string()}"
    if self.find_job(id) is None {
      return id
    }
  }
  "bg-\{@env.now()}"
}

///|
/// Output log path for `id`, creating the log directory on first use.
fn BgTasks::log_path_for(self : BgTasks, id : String) -> String raise FsError {
  let dir = self.ensure_log_dir()
  join_output_path(dir, "\{id}.log")
}

///|
fn BgTasks::running_count(self : BgTasks) -> Int32 {
  let mut count = 0
  for _, job in self.jobs {
    if job.status is Running {
      count += 1
    }
  }
  count
}

///|
fn BgTasks::running_jobs(self : BgTasks) -> Array[BgJob] {
  let jobs : Array[BgJob] = []
  for _, job in self.jobs {
    if job.status is Running {
      jobs.push(job)
    }
  }
  jobs.sort_by((a, b) => {
    if a.started_at < b.started_at {
      -1
    } else if a.started_at > b.started_at {
      1
    } else {
      a.id.compare(b.id)
    }
  })
  jobs
}

///|
/// Look up a task by id: live registry first, then recently finished ones.
fn BgTasks::find_job(self : BgTasks, id : String) -> BgJob? {
  match self.jobs.get(id) {
    Some(job) => Some(job)
    None => {
      for job in self.recent {
        if job.id == id {
          return Some(job)
        }
      }
      None
    }
  }
}

///|
/// Reserve a task id and its output log path, creating the log directory on
/// first use.
fn BgTasks::allocate(self : BgTasks) -> (String, String) raise FsError {
  let id = self.next_task_id()
  let path = self.log_path_for(id)
  (id, path)
}

///|
/// Fail when the running-task cap is reached.
fn BgTasks::check_capacity(self : BgTasks) -> Unit raise {
  guard self.running_count() < self.max_running else {
    fail(
      "too many background tasks (limit \{self.max_running}); stop one with bg_stop or wait for a task to finish",
    )
  }
}

///|
/// Track one running execution as a background task and start its exit
/// watcher. `detached` flips the execution to backgrounded; an execution that
/// already detached itself keeps its status. Raises when the concurrency cap
/// is reached or no supervisor is bound.
fn BgTasks::register(
  self : BgTasks,
  id : String,
  log_path : String,
  exec : BashExecution,
  command : String,
  detached~ : Bool,
) -> BgJob raise {
  self.check_capacity()
  ignore(self.supervisor_group())
  let job : BgJob = {
    id,
    command,
    log_path,
    exec,
    started_at: @env.now(),
    status: Running,
    notified: false,
    deliberate_stop: false,
    stop_reason: None,
  }
  if detached {
    ignore(exec.background())
  }
  self.jobs.set(id, job)
  self.spawn_watcher(job)
  job
}

///|
/// Default foreground timeout in seconds.
fn BgTasks::default_timeout_s(self : BgTasks) -> Int32 {
  self.default_timeout_s
}

///|
/// Per-task full-output cap in bytes.
fn BgTasks::hard_output_cap(self : BgTasks) -> Int32 {
  self.hard_output_cap
}

///|
fn BgTasks::spawn_watcher(self : BgTasks, job : BgJob) -> Unit raise {
  self.spawn_bg(() => {
    let timeout = self.hard_timeout_ms
    let elapsed = (@env.now() - job.started_at).reinterpret_as_int64().to_int()
    let remaining = timeout - elapsed
    if remaining > 0 {
      ignore(
        @async.any([
          () => {
            job.exec.wait_terminal()
            true
          },
          () => {
            @async.sleep(remaining)
            true
          },
        ]),
      )
    } else {
      job.exec.wait_terminal()
    }
    if !job.exec.status_is_terminal() {
      job.stop_reason = Some("time limit")
      job.exec.request_stop()
      job.exec.wait_terminal()
    }
    self.handle_terminal(job)
  })
}

///|
fn BashExecution::status_is_terminal(self : BashExecution) -> Bool {
  self.status.is_terminal()
}

///|
async fn BgTasks::handle_terminal(self : BgTasks, job : BgJob) -> Unit {
  job.status = match job.exec.status {
    Exited(code) => Exited(code)
    _ => Stopped
  }
  if job.exec.killed_by_output_limit && job.stop_reason is None {
    job.stop_reason = Some("output limit")
  }
  self.jobs.remove(job.id)
  self.recent.push(job)
  if self.recent.length() > self.keep_recent {
    ignore(self.recent.remove(0))
  }
  self.settled.broadcast()
  if !job.notified && !job.deliberate_stop && !self.stopping {
    job.notified = true
    self.deliver_notification(job)
  }
}

///|
/// Recently finished tasks, oldest first.
fn BgTasks::recent_jobs(self : BgTasks) -> Array[BgJob] {
  self.recent.copy()
}

///|
/// Read up to `tail_bytes` from the end of the job's log file. Falls back to
/// the in-memory rolling tail when the log file is missing or unreadable.
fn read_log_tail(job : BgJob, tail_bytes : Int32) -> String raise FsError {
  let path = match job.exec.accumulator.full_output_path() {
    Some(path) => path
    None => return output_tail(job, tail_bytes)
  }
  let size = file_size(path)
  let length = @cmp.minimum(size, tail_bytes.to_int64()).to_int()
  let position = size - length.to_int64()
  @utf8.decode_lossy(read_file_at(path, position~, length~))
}

///|
/// Wake when `poke_user_input` fires.
async fn BgTasks::wait_user_input(self : BgTasks) -> Unit {
  self.user_input.wait()
}

///|
/// Await any of `ids` reaching a terminal state.
async fn BgTasks::wait_jobs_terminal(
  self : BgTasks,
  ids : ArrayView[String],
) -> Unit {
  for ;; {
    for id in ids {
      match self.find_job(id) {
        Some(job) => if !(job.status is Running) { return }
        None => ()
      }
    }
    self.settled.wait()
  }
}

///|
/// Record that a task's terminal outcome was already surfaced through a tool
/// result, suppressing the completion notification when it has not fired.
fn mark_surfaced(job : BgJob) -> Unit {
  job.notified = true
}

///|
/// One-line rendering of a command for lists and notifications, capped at
/// 100 characters on a UTF-8 boundary.
fn brief_command(command : String) -> String {
  let bytes = @utf8.encode(command.trim().to_owned())
  if bytes.length() <= 100 {
    return command.trim().to_owned()
  }
  let mut end = 97
  while end > 0 && (bytes[end].to_int() & 0xc0) == 0x80 {
    end -= 1
  }
  "\{@utf8.decode_lossy(bytes[:end])}..."
}

///|
/// Last up to `max_bytes` bytes of `text`, cut on a UTF-8 boundary.
fn text_tail(text : String, max_bytes : Int32) -> String {
  let bytes = @utf8.encode(text)
  if bytes.length() <= max_bytes {
    return text
  }
  let mut start = bytes.length() - max_bytes
  while start < bytes.length() && (bytes[start].to_int() & 0xc0) == 0x80 {
    start += 1
  }
  @utf8.decode_lossy(bytes[start:])
}

///|
fn output_tail(job : BgJob, max_bytes : Int32) -> String {
  let snapshot = job.exec.accumulator.snapshot() catch { _ => return "" }
  text_tail(snapshot.content, max_bytes)
}

///|
async fn BgTasks::deliver_notification(self : BgTasks, job : BgJob) -> Unit {
  let status_line = match job.status {
    Exited(code) => "completed (exit code \{code})"
    Stopped => "stopped\{job.stop_reason.map_or("", reason => " (\{reason})")}"
    Running => "finished"
  }
  let tail = output_tail(job, 1024).trim()
  let tail_block = if tail.is_empty() {
    ""
  } else {
    "--- output tail ---\n\{tail}\n"
  }
  let text = StringBuilder()
  text.write_string("<task-notification>\n")
  text.write_string("Background task \{job.id} \{status_line}.\n")
  text.write_string("Command: \{brief_command(job.command)}\n")
  text.write_string(
    "\{tail_block}Full log: \{job.log_path} (read it with bg_output or the read tool)\n",
  )
  text.write_string("</task-notification>")
  self.deliver_message(text.to_string())
}

///|
async fn BgTasks::deliver_message(self : BgTasks, text : String) -> Unit {
  let message : @agent_loop.UserMessage = {
    content: [@agent_loop.InputMessageContent::Text(text)],
    timestamp: @env.now(),
  }
  match self.session {
    Some(session) => if session.steer(message) { return }
    None => ()
  }
  match self.idle_delivery {
    Some(hook) => {
      hook(message)
      return
    }
    None => ()
  }
  let task : async () -> Unit = () => {
    for ;; {
      @async.sleep(1000)
      if self.stopping {
        return
      }
      match self.session {
        Some(session) => if session.steer(message) { return }
        None => ()
      }
    }
  }
  ignore(self.spawn_bg(task) catch { _ => () })
}

///|
fn BgTasks::attach_session(
  self : BgTasks,
  session : @agent_session.AgentSession,
) -> Unit {
  self.session = Some(session)
  session.subscribe(event => self.on_session_event(event))
}

///|
fn BgTasks::on_session_event(
  self : BgTasks,
  event : @agent_session.AgentSessionEvent,
) -> Unit {
  match event {
    @agent_session.AgentSessionEvent::Loop(
      @agent_loop.AgentEvent::TurnEnd(_, tool_results),
    ) => if tool_results.length() == 0 { self.maybe_remind() }
    _ => ()
  }
}

///|
/// When a text-only turn ends while unreminded tasks still run, queue one
/// advisory follow-up listing them. Fires at most once per task.
fn BgTasks::maybe_remind(self : BgTasks) -> Unit {
  guard !self.stopping else { return }
  let running = self.running_jobs()
  guard running.length() > 0 else { return }
  let mut unreminded = false
  for job in running {
    if !(self.reminded.get(job.id) is Some(true)) {
      unreminded = true
      break
    }
  }
  guard unreminded else { return }
  for job in running {
    self.reminded.set(job.id, true)
  }
  if self.reminded.length() > 256 {
    self.reminded.clear()
  }
  let lines = StringBuilder()
  for job in running {
    lines.write_string("\n  \{job.id}: \{brief_command(job.command)}")
  }
  let text = StringBuilder()
  text.write_string("<task-reminder>\n")
  text.write_string("Background tasks are still running:\{lines.to_string()}\n")
  text.write_string(
    "If further work depends on their results, call bg_wait with their ids. If they are no longer needed, call bg_stop. Running tasks keep going while you finish, and are cleaned up when the session closes.\n",
  )
  text.write_string("</task-reminder>")
  let message : @agent_loop.UserMessage = {
    content: [@agent_loop.InputMessageContent::Text(text.to_string())],
    timestamp: @env.now(),
  }
  match self.session {
    Some(session) => ignore(session.follow_up(message))
    None => ()
  }
}
