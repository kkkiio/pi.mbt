///|
/// Live or terminal state of one bash execution. `Backgrounded` means the
/// child still runs but no tool call awaits it.
priv enum BashExecStatus {
  Running
  Backgrounded
  Exited(Int32)
  Killed
}

///|
/// Whether `status` can no longer change.
fn BashExecStatus::is_terminal(self : BashExecStatus) -> Bool {
  match self {
    Exited(_) | Killed => true
    Running | Backgrounded => false
  }
}

///|
priv struct BashExecution {
  proc : @process.Process
  accumulator : OutputAccumulator
  on_data : ((BytesView) -> Unit)?
  hard_output_cap : Int32
  mut status : BashExecStatus
  mut stop_requested : Bool
  mut killed_by_output_limit : Bool
  mut capture_error : String?
  settled : @async.Cond
}

///|
/// After the direct child exits, a descendant holding the pipe can keep the
/// reader alive; bound that drain with this grace window.
const READER_DRAIN_GRACE_MS : Int32 = 200

///|
fn BashExecution::BashExecution(
  proc : @process.Process,
  accumulator : OutputAccumulator,
  on_data? : (BytesView) -> Unit,
  hard_output_cap~ : Int32,
) -> BashExecution {
  {
    proc,
    accumulator,
    on_data,
    hard_output_cap,
    status: Running,
    stop_requested: false,
    killed_by_output_limit: false,
    capture_error: None,
    settled: @async.Cond(),
  }
}

///|
/// Spawn `bash -c command` on `group` with output flowing into `accumulator`,
/// and start a monitor task on the same group. The monitor decouples draining
/// the output pipe from awaiting the child, so an exited child with a pipe
/// holding descendant cannot hang it. `request_stop` uses the default
/// graceful cancel: SIGTERM, then SIGKILL after five seconds.
async fn BashExecution::start(
  group : @async.TaskGroup,
  command : String,
  cwd : String,
  accumulator : OutputAccumulator,
  on_data? : (BytesView) -> Unit,
  hard_output_cap~ : Int32,
) -> BashExecution {
  let proc = @process.spawn(
    group,
    "/bin/bash",
    ["-c", command],
    stdin=Empty,
    stdout=Collect,
    stderr=DuplicateStdout,
    cwd~,
    no_wait=true,
  )
  let exec = BashExecution(proc, accumulator, on_data?, hard_output_cap~)
  group.spawn_bg(no_wait=true, allow_failure=true, () => exec.monitor())
  exec
}

///|
async fn BashExecution::monitor(self : BashExecution) -> Unit {
  defer self.proc.stdout.close()
  errdefer (if !self.status.is_terminal() {
    self.status = Killed
    self.settled.broadcast()
  })
  let exit_code = Ref(-1)
  @async.with_task_group(reads => {
    let exited = reads.spawn(() => {
      exit_code.val = self.proc.wait() catch { _ => -1 }
      true
    })
    let reader = reads.spawn(allow_failure=true) <| () => {
      errdefer self.request_stop()
      for ;; {
        let chunk = @async.any([
          () => {
            let chunk = self.proc.stdout.read()
            Some(chunk)
          },
          () => {
            ignore(exited.wait() catch { _ => true })
            @async.sleep(READER_DRAIN_GRACE_MS)
            None
          },
        ]) catch {
          err => {
            if self.capture_error is None {
              self.capture_error = Some("failed to read process output: \{err}")
            }
            self.request_stop()
            break
          }
        }
        match chunk {
          None => break
          Some(None) => break
          Some(Some(chunk)) => self.handle_chunk(chunk)
        }
      }
    }
    ignore(exited.wait())
    let output_ok = try {
      reader.wait()
      true
    } catch {
      _ => false
    }
    if !output_ok && self.capture_error is None {
      self.capture_error = Some("output reader failed")
    }
  })
  self.accumulator.finish() catch {
    err =>
      if self.capture_error is None {
        self.capture_error = Some("failed to persist command output: \{err}")
      }
  }
  self.status = if self.capture_error is Some(_) ||
    self.stop_requested ||
    exit_code.val < 0 {
    Killed
  } else {
    Exited(exit_code.val)
  }
  self.settled.broadcast()
}

///|
fn BashExecution::handle_chunk(self : BashExecution, chunk : Bytes) -> Unit {
  if self.capture_error is Some(_) {
    return
  }
  self.accumulator.append(chunk) catch {
    err => {
      self.capture_error = Some("failed to persist command output: \{err}")
      self.request_stop()
      return
    }
  }
  match self.on_data {
    Some(callback) => callback(chunk)
    None => ()
  }
  if !self.stop_requested &&
    self.accumulator.raw_byte_count() > self.hard_output_cap {
    self.killed_by_output_limit = true
    self.request_stop()
  }
}

///|
/// Synchronously ask the child to stop (SIGTERM, then SIGKILL after five
/// seconds). Safe to call from a cancelled coroutine; the monitor reaps the
/// result asynchronously.
fn BashExecution::request_stop(self : BashExecution) -> Unit {
  self.stop_requested = true
  self.proc.cancel()
}

///|
/// Detach the execution: the child keeps running but no tool call awaits it.
/// Returns `false` when already detached or terminal.
fn BashExecution::background(self : BashExecution) -> Bool {
  guard self.status is Running else { return false }
  self.status = Backgrounded
  true
}

///|
/// Await a terminal status. Returns immediately when already terminal.
async fn BashExecution::wait_terminal(self : BashExecution) -> Unit {
  for ;; {
    if self.status.is_terminal() {
      return
    }
    self.settled.wait()
  }
}

///|
/// Why the child was stopped by this harness, when it was: the output-limit
/// watchdog or an output capture failure.
fn BashExecution::stop_reason_text(self : BashExecution) -> String? {
  if self.killed_by_output_limit {
    return Some("output limit exceeded")
  }
  match self.capture_error {
    Some(error) => Some("output capture failed: \{error}")
    None => None
  }
}
