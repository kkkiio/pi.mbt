///|
fn attach_jobs_to_session(
  jobs : @bgjobs.BgJobs,
  session : @agent_session.AgentSession,
  repeat_reminder : Bool,
) -> Unit {
  jobs.set_steer(message => session.steer_notice(message))
  let reminded : Map[String, Bool] = Map([])
  session.subscribe(event => {
    match event {
      @agent_session.AgentSessionEvent::Loop(
        @agent_loop.AgentEvent::TurnEnd(_, tool_results),
      ) =>
        if tool_results.length() == 0 {
          maybe_remind_jobs(jobs, session, reminded, repeat_reminder)
        }
      _ => ()
    }
  })
}

///|
fn maybe_remind_jobs(
  jobs : @bgjobs.BgJobs,
  session : @agent_session.AgentSession,
  reminded : Map[String, Bool],
  repeat_reminder : Bool,
) -> Unit {
  guard !jobs.stopping() else { return }
  let running = jobs.running()
  guard running.length() > 0 else { return }
  if !repeat_reminder {
    let mut unreminded = false
    for job in running {
      if !(reminded.get(job.id) is Some(true)) {
        unreminded = true
        break
      }
    }
    guard unreminded else { return }
    for job in running {
      reminded.set(job.id, true)
    }
    if reminded.length() > 256 {
      reminded.clear()
    }
  }
  let lines = StringBuilder()
  for job in running {
    lines.write_string(
      "\n  \{job.id}: \{@bgjobs.brief_job_command(job.command)}",
    )
  }
  let text = StringBuilder()
  text.write_string("<job-reminder>\n")
  text.write_string("Background jobs are still running:\{lines.to_string()}\n")
  text.write_string(
    "If further work depends on their results, call job_wait with their job_ids. If they are no longer needed, call job_stop. Running jobs keep going while you finish, and are cleaned up when the session closes; processes that must outlive the session belong in nohup/setsid instead.\n",
  )
  text.write_string("</job-reminder>")
  let message : @agent_loop.UserMessage = {
    content: [@agent_loop.InputMessageContent::Text(text.to_string())],
    timestamp: @env.now(),
  }
  ignore(session.follow_up(message))
}
