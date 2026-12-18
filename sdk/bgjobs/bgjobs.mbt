///|
/// Lifecycle state of a background job.
#derive(Eq)
pub(all) enum JobStatus {
  Running
  Exited(Int32)
  Stopped
}

///|
/// Whether `self` can no longer change.
pub fn JobStatus::is_terminal(self : JobStatus) -> Bool {
  match self {
    Exited(_) | Stopped => true
    Running => false
  }
}

///|
/// Immutable view of a background job.
pub(all) struct JobSnapshot {
  id : String
  command : String
  log_path : String
  started_at : UInt64
  status : JobStatus
  stop_reason : String?
}

///|
/// One-line status text: `running`, `exit=<code>`, or `stopped (<reason>)`.
pub fn JobSnapshot::status_label(self : JobSnapshot) -> String {
  match self.status {
    Running => "running"
    Exited(code) => "exit=\{code}"
    Stopped =>
      match self.stop_reason {
        Some(reason) => "stopped (\{reason})"
        None => "stopped"
      }
  }
}

///|
/// Execution callbacks a job producer hands to the registry.
pub struct JobHandle {
  priv wait_fn : async () -> Unit
  priv stop_fn : () -> Unit
  priv status_fn : () -> JobStatus
  priv stop_reason_fn : () -> String?
}

///|
/// Build a job handle from lifecycle callbacks.
pub fn JobHandle::new(
  wait_terminal~ : async () -> Unit,
  request_stop~ : () -> Unit,
  status~ : () -> JobStatus,
  stop_reason~ : () -> String? = fn() { None },
) -> JobHandle {
  {
    wait_fn: wait_terminal,
    stop_fn: request_stop,
    status_fn: status,
    stop_reason_fn: stop_reason,
  }
}

///|
/// Block until the job reaches a terminal state.
pub async fn JobHandle::wait_terminal(self : JobHandle) -> Unit {
  (self.wait_fn)()
}

///|
/// Ask the job to stop; completion is observed through `wait_terminal`.
pub fn JobHandle::request_stop(self : JobHandle) -> Unit {
  (self.stop_fn)()
}

///|
/// Current lifecycle state of the job.
pub fn JobHandle::status(self : JobHandle) -> JobStatus {
  (self.status_fn)()
}

///|
/// Harness-caused stop reason, when any.
pub fn JobHandle::stop_reason(self : JobHandle) -> String? {
  (self.stop_reason_fn)()
}

///|
priv struct BgJob {
  id : String
  command : String
  log_path : String
  handle : JobHandle
  started_at : UInt64
  mut status : JobStatus
  mut notified : Bool
  mut deliberate_stop : Bool
  mut stop_reason : String?
}

///|
fn BgJob::snapshot(self : BgJob) -> JobSnapshot {
  {
    id: self.id,
    command: self.command,
    log_path: self.log_path,
    started_at: self.started_at,
    status: self.status,
    stop_reason: self.stop_reason,
  }
}

///|
/// Session-scoped registry of background jobs.
pub struct BgJobs {
  priv mut group : @async.TaskGroup?
  priv log_dir_override : String?
  priv mut resolved_log_dir : String?
  priv jobs : Map[String, BgJob]
  priv recent : Array[BgJob]
  priv settled : @async.Cond
  priv user_input : @async.Cond
  priv mut steer : ((@agent_loop.UserMessage) -> Bool)?
  priv mut idle_delivery : (async (@agent_loop.UserMessage) -> Unit)?
  priv mut stopping : Bool
  priv background_after_s : Int32
  priv max_running : Int32
  priv keep_recent : Int32
  priv hard_output_cap : Int32
  priv hard_timeout_ms : Int32
}

///|
/// Create an empty registry.
///
/// - `log_dir`: per-job log directory; `None` uses a fresh temp directory.
/// - `background_after_s`: foreground seconds before bash moves to the background.
/// - Returns an unbound registry; call `bind` before use.
pub fn BgJobs::new(
  log_dir~ : String? = None,
  background_after_s~ : Int32 = 300,
  max_running~ : Int32 = 16,
  keep_recent~ : Int32 = 20,
  hard_output_cap_mb~ : Int32 = 64,
  hard_timeout_s~ : Int32 = 1800,
) -> BgJobs {
  {
    group: None,
    log_dir_override: log_dir,
    resolved_log_dir: None,
    jobs: Map([]),
    recent: [],
    settled: @async.Cond(),
    user_input: @async.Cond(),
    steer: None,
    idle_delivery: None,
    stopping: false,
    background_after_s,
    max_running,
    keep_recent,
    hard_output_cap: hard_output_cap_mb * 1024 * 1024,
    hard_timeout_ms: hard_timeout_s * 1000,
  }
}

///|
/// Bind the owning task group; returns `false` when one is already bound.
pub fn BgJobs::bind(self : BgJobs, group : @async.TaskGroup) -> Bool {
  if self.group is Some(_) {
    return false
  }
  self.group = Some(group)
  true
}

///|
/// Whether a task group is bound.
pub fn BgJobs::bound(self : BgJobs) -> Bool {
  self.group is Some(_)
}

///|
/// Set the callback steering notifications into an active run; `true` means accepted.
pub fn BgJobs::set_steer(
  self : BgJobs,
  steer : (@agent_loop.UserMessage) -> Bool,
) -> Unit {
  self.steer = Some(steer)
}

///|
/// Set the hook called when no active run can accept a notification.
pub fn BgJobs::set_idle_delivery(
  self : BgJobs,
  hook : async (@agent_loop.UserMessage) -> Unit,
) -> Unit {
  self.idle_delivery = Some(hook)
}

///|
/// Wake blocked `job_wait` calls because user input arrived.
pub fn BgJobs::poke_user_input(self : BgJobs) -> Unit {
  self.user_input.broadcast()
}

///|
/// Request every running job to stop and suppress further notifications.
pub fn BgJobs::shutdown(self : BgJobs) -> Unit {
  self.stopping = true
  for _, job in self.jobs {
    if job.status is Running {
      job.deliberate_stop = true
      job.handle.request_stop()
    }
  }
}

///|
/// Whether the registry has been shut down.
pub fn BgJobs::stopping(self : BgJobs) -> Bool {
  self.stopping
}

///|
/// The bound task group; raises when the host did not bind one.
pub fn BgJobs::supervisor_group(self : BgJobs) -> @async.TaskGroup raise {
  guard self.group is Some(group) else {
    fail(
      "background jobs are unavailable: the host did not bind a supervisor task group",
    )
  }
  group
}

///|
fn BgJobs::spawn_bg(self : BgJobs, task : async () -> Unit) -> Unit raise {
  self.supervisor_group().spawn_bg(no_wait=true, allow_failure=true, task)
}

///|
fn BgJobs::ensure_log_dir(self : BgJobs) -> String raise @xfs.FsError {
  match self.resolved_log_dir {
    Some(dir) => return dir
    None => ()
  }
  let dir = match self.log_dir_override {
    Some(dir) => {
      @xfs.create_dir(dir)
      dir
    }
    None => @xfs.create_temp_dir("pim-jobs")
  }
  self.resolved_log_dir = Some(dir)
  dir
}

///|
const JOB_ID_ALPHABET : String = "0123456789abcdefghijklmnopqrstuvwxyz"

///|
fn BgJobs::next_job_id(self : BgJobs) -> String {
  let rand = @random.Rand()
  for _ in 0..<100 {
    let suffix = StringBuilder()
    for _ in 0..<8 {
      suffix.write_char(
        JOB_ID_ALPHABET.get_char((rand.uint64() % 36).to_int()).unwrap(),
      )
    }
    let id = "job-\{suffix.to_string()}"
    if self.find_job(id) is None {
      return id
    }
  }
  "job-\{@env.now()}"
}

///|
fn join_log_path(base : String, name : String) -> String {
  if base.has_suffix("/") {
    "\{base}\{name}"
  } else {
    "\{base}/\{name}"
  }
}

///|
fn BgJobs::log_path_for(
  self : BgJobs,
  id : String,
) -> String raise @xfs.FsError {
  let dir = self.ensure_log_dir()
  join_log_path(dir, "\{id}.log")
}

///|
fn BgJobs::running_count(self : BgJobs) -> Int32 {
  let mut count = 0
  for _, job in self.jobs {
    if job.status is Running {
      count += 1
    }
  }
  count
}

///|
/// Running jobs, oldest first.
pub fn BgJobs::running(self : BgJobs) -> Array[JobSnapshot] {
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
  jobs.map(job => job.snapshot())
}

///|
/// Recently finished jobs, oldest first.
pub fn BgJobs::recent(self : BgJobs) -> Array[JobSnapshot] {
  self.recent.map(job => job.snapshot())
}

///|
fn BgJobs::find_job(self : BgJobs, id : String) -> BgJob? {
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
/// Look up a job by id among running and recently finished jobs.
pub fn BgJobs::snapshot(self : BgJobs, id : String) -> JobSnapshot? {
  self.find_job(id).map(job => job.snapshot())
}

///|
/// Reserve a job id and its log path, creating the log directory on first use.
pub fn BgJobs::allocate(self : BgJobs) -> (String, String) raise @xfs.FsError {
  let id = self.next_job_id()
  let path = self.log_path_for(id)
  (id, path)
}

///|
/// Fail when the running-job cap is reached.
pub fn BgJobs::check_capacity(self : BgJobs) -> Unit raise {
  guard self.running_count() < self.max_running else {
    fail(
      "too many background jobs (limit \{self.max_running}); stop one with job_stop or wait for a job to finish",
    )
  }
}

///|
/// Register a job and start its watcher; raises on capacity cap or missing task group.
pub fn BgJobs::register(
  self : BgJobs,
  id : String,
  log_path : String,
  command : String,
  handle : JobHandle,
) -> JobSnapshot raise {
  self.check_capacity()
  ignore(self.supervisor_group())
  let job : BgJob = {
    id,
    command,
    log_path,
    handle,
    started_at: @env.now(),
    status: Running,
    notified: false,
    deliberate_stop: false,
    stop_reason: None,
  }
  self.jobs.set(id, job)
  self.spawn_watcher(job)
  job.snapshot()
}

///|
/// Foreground timeout before a command moves to the background.
pub fn BgJobs::background_after_s(self : BgJobs) -> Int32 {
  self.background_after_s
}

///|
/// Per-job output cap in bytes.
pub fn BgJobs::hard_output_cap(self : BgJobs) -> Int32 {
  self.hard_output_cap
}

///|
fn BgJobs::spawn_watcher(self : BgJobs, job : BgJob) -> Unit raise {
  self.spawn_bg(() => {
    let timeout = self.hard_timeout_ms
    let elapsed = (@env.now() - job.started_at).reinterpret_as_int64().to_int()
    let remaining = timeout - elapsed
    if remaining > 0 {
      ignore(
        @async.any([
          () => {
            job.handle.wait_terminal()
            true
          },
          () => {
            @async.sleep(remaining)
            true
          },
        ]),
      )
    } else {
      job.handle.wait_terminal()
    }
    if job.handle.status() is Running {
      job.stop_reason = Some("time limit")
      job.handle.request_stop()
      job.handle.wait_terminal()
    }
    self.handle_terminal(job)
  })
}

///|
async fn BgJobs::handle_terminal(self : BgJobs, job : BgJob) -> Unit {
  job.status = match job.handle.status() {
    Exited(code) => Exited(code)
    _ => Stopped
  }
  if job.stop_reason is None {
    job.stop_reason = job.handle.stop_reason()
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
/// Suppress the completion notification for a surfaced job.
pub fn BgJobs::mark_surfaced(self : BgJobs, id : String) -> Unit {
  match self.find_job(id) {
    Some(job) => job.notified = true
    None => ()
  }
}

///|
/// Ask a running job to stop, recording an optional reason.
pub fn BgJobs::request_stop(
  self : BgJobs,
  id : String,
  reason~ : String? = None,
) -> Unit {
  match self.find_job(id) {
    Some(job) =>
      if job.status is Running {
        job.deliberate_stop = true
        match reason {
          Some(reason) => job.stop_reason = Some(reason)
          None => ()
        }
        job.handle.request_stop()
      }
    None => ()
  }
}

///|
/// Read up to `tail_bytes` from the end of the job's log.
pub fn BgJobs::read_tail(
  self : BgJobs,
  id : String,
  tail_bytes : Int32,
) -> String raise @xfs.FsError {
  let job = match self.find_job(id) {
    Some(job) => job
    None => raise @xfs.FsError("unknown background job: \{id}")
  }
  let size = @xfs.file_size(job.log_path)
  let length = @cmp.minimum(size, tail_bytes.to_int64()).to_int()
  if length <= 0 {
    return ""
  }
  let position = size - length.to_int64()
  @utf8.decode_lossy(@xfs.read_file_at(job.log_path, position~, length~))
}

///|
/// Await terminal state of `id`; unknown ids return immediately.
pub async fn BgJobs::wait_terminal(self : BgJobs, id : String) -> Unit {
  for ;; {
    match self.find_job(id) {
      Some(job) => if !(job.status is Running) { return }
      None => return
    }
    self.settled.wait()
  }
}

///|
/// Await until any of `ids` reaches a terminal state.
pub async fn BgJobs::wait_any_terminal(
  self : BgJobs,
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
/// Await user input.
pub async fn BgJobs::wait_user_input(self : BgJobs) -> Unit {
  self.user_input.wait()
}

///|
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
async fn BgJobs::deliver_notification(self : BgJobs, job : BgJob) -> Unit {
  let status_line = match job.status {
    Exited(code) => "completed (exit code \{code})"
    Stopped => "stopped\{job.stop_reason.map_or("", reason => " (\{reason})")}"
    Running => "finished"
  }
  let tail = (self.read_tail(job.id, 1024) catch { _ => "" }).trim()
  let tail_block = if tail.is_empty() {
    ""
  } else {
    "--- output tail ---\n\{tail}\n"
  }
  let text = StringBuilder()
  text.write_string("<job-notification>\n")
  text.write_string("Background job \{job.id} \{status_line}.\n")
  text.write_string("Command: \{brief_command(job.command)}\n")
  text.write_string(
    "\{tail_block}Full log: \{job.log_path} (read it with job_output or the read tool)\n",
  )
  text.write_string("</job-notification>")
  self.deliver_message(text.to_string())
}

///|
async fn BgJobs::deliver_message(self : BgJobs, text : String) -> Unit {
  let message : @agent_loop.UserMessage = {
    content: [@agent_loop.InputMessageContent::Text(text)],
    timestamp: @env.now(),
  }
  match self.steer {
    Some(steer) => if steer(message) { return }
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
      match self.steer {
        Some(steer) => if steer(message) { return }
        None => ()
      }
    }
  }
  ignore(self.spawn_bg(task) catch { _ => () })
}

///|
/// Render a command for lists and notices, capped at 100 characters.
pub fn brief_job_command(command : String) -> String {
  brief_command(command)
}
