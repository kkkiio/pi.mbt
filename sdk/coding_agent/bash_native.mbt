///|
/// Failure mode of a bash execution (`TimedOut` or `Aborted`).
pub(all) suberror BashExecError {
  TimedOut(Int32)
  Aborted
}

///|
pub impl Show for BashExecError with fn output(self, logger) {
  match self {
    TimedOut(seconds) => logger.write_string("timeout:\{seconds}")
    Aborted => logger.write_string("aborted")
  }
}

///|
pub extend BashExecError with Show::{to_string, output}

///|
async fn local_bash_exec(params : BashExecParams) -> Int32 {
  let timeout_ms = params.timeout.map_or(0, seconds => seconds * 1000)
  let timed_out = Ref(false)
  let exit_code = Ref(-1)
  @async.with_task_group(group => {
    let proc = @process.spawn(
      group,
      "/bin/bash",
      ["-c", params.command],
      extra_env=params.override_envs,
      inherit_env=params.inherit_env,
      stdin=Empty,
      stdout=Collect,
      stderr=DuplicateStdout,
      cwd=params.cwd,
      cancel_handler=@process.hard_cancel(),
    )
    defer proc.stdout.close()
    let reader = group.spawn(no_wait=true, () => {
      while true {
        let chunk = proc.stdout.read() catch { _ => break }
        match chunk {
          Some(chunk) =>
            match params.on_data {
              Some(callback) => callback(chunk[:])
              None => ()
            }
          None => break
        }
      }
    })
    if timeout_ms > 0 {
      group.spawn_bg(no_wait=true, () => {
        @async.sleep(timeout_ms)
        timed_out.val = true
        proc.cancel()
      })
    }
    let code = proc.wait() catch {
      @async.WaitedTaskAlreadyCancelled => -1
      err => raise err
    }
    if timed_out.val {
      reader.cancel()
    }
    ignore(reader.wait() catch { _ => () })
    exit_code.val = code
  })
  if timed_out.val {
    raise BashExecError::TimedOut(params.timeout.unwrap_or(0))
  }
  exit_code.val
}

///|
fn join_output_path(base : String, name : String) -> String {
  if base.has_suffix("/") {
    "\{base}\{name}"
  } else {
    "\{base}/\{name}"
  }
}
