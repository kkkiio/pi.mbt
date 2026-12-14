///|
pub async fn local_bash_exec(params : BashExecParams) -> Int32 {
  let run = async fn() {
    let (r, w) = @process.read_from_process()
    defer r.close()
    @async.with_task_group() <| group => {
      let child = group.spawn(() => {
        @process.run(
          "/bin/bash",
          ["-c", params.command],
          cwd=params.cwd,
          stdout=w,
          stderr=w,
          extra_env=params.override_envs,
          inherit_env=params.inherit_env,
        )
      })
      while r.read_some() is Some(data) {
        if params.on_data is Some(send) {
          send(data)
        }
      }
      child.wait()
    }
  }
  match params.timeout {
    None => run()
    Some(t) => @async.with_timeout(t * 1000, run, error=TimedOut(t))
  }
}
