///|
/// Journal-backed session over an `Agent`: it persists every loop event, owns
/// the auto-retry window and fans events out to subscribers. Transcript, tools
/// and the system prompt live on `agent`.
pub struct AgentSession {
  journal : &SessionJournal
  agent : Agent
  fanout : FanOutListener
  /// Agent-level auto-retry policy, read at every retryable failure.
  retry_settings : RetrySettings
  on_steer : () -> Unit
  priv mut active_run : ActiveRun?
}

///|
priv struct ActiveRun {
  mut task : @async.Task[Unit?]?
  mut cancelled : Bool
  mut accepting_input : Bool
}

///|
pub fn AgentSession::AgentSession(
  llm : &@agent_loop.LLM,
  system_prompt_contributes~ : Array[SystemPromptContributor] = [],
  journal~ : &SessionJournal = InMemorySessionJournal(),
  tool_registry~ : @tools.ToolRegistry = @tools.ToolRegistry(),
  active_tools~ : ArrayView[String] = [],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  retry_settings~ : RetrySettings = RetrySettings::default(),
  finish_turn_hook~ : @agent_loop.FinishTurnHook = (_, _) => None,
  auto_refresh_system_prompt~ : Bool = false,
  tool_execution~ : @agent_loop.ToolExecutionMode = @agent_loop.ToolExecutionMode::Parallel,
  on_active_tools_changed~ : (ArrayView[String]) -> Unit = _ => (),
  on_steer~ : () -> Unit = () => (),
) -> AgentSession {
  let agent = Agent::Agent(
    llm,
    system_prompt_contributes~,
    tool_registry~,
    active_tools~,
    hosted_tools~,
    messages=project_messages(journal.get_entries()),
    finish_turn_hook~,
    auto_refresh_system_prompt~,
    tool_execution~,
    on_active_tools_changed~,
  )
  AgentSession::{
    journal,
    agent,
    fanout: FanOutListener::FanOutListener(),
    retry_settings,
    on_steer,
    active_run: None,
  }
}

///|
/// Prompts the agent and owns its cancellable retry window.
/// User cancellation returns normally; extension and storage errors propagate.
/// Rejects overlapping prompts and restores journal-backed context on exit.
pub async fn AgentSession::prompt(
  self : AgentSession,
  input : Array[@agent_loop.UserMessage],
) -> Unit {
  guard self.active_run is None else {
    fail(
      "Agent is already processing. Use 'steer' or 'follow_up' to queue the message.",
    )
  }
  for name in self.agent.active_tool_names() {
    guard self.agent.has_tool(name) else { fail("unknown tool: \{name}") }
  }
  let run = ActiveRun::{ task: None, cancelled: false, accepting_input: true, }
  self.active_run = Some(run)
  defer {
    self.agent.steering.clear()
    self.agent.follow_ups.clear()
    self.active_run = None
    self.agent.set_messages(project_messages(self.journal.get_entries()))
  }
  @async.with_task_group() <| group => {
    let task = group.spawn(allow_failure=true, () => {
      defer {
        run.accepting_input = false
      }
      @async.handle_cancellation(() => {
        let mut failure : Error? = None
        let mut retry_attempt = 0
        let mut pending_retry_end : AgentSessionEvent? = None
        let mut last_assistant_entry_id : String? = None
        let settle_retry = (
          success : Bool,
          final_error : String?,
          is_cancelling : Bool,
        ) => {
          let event = if pending_retry_end is Some(event) {
            Some(event)
          } else if retry_attempt > 0 {
            Some(AutoRetryEnd(attempt=retry_attempt, success~, final_error~))
          } else {
            None
          }
          retry_attempt = 0
          pending_retry_end = None
          if event is Some(event) {
            self.fanout.on_event(event, is_cancelling~)
          }
        }
        errdefer (if failure is None && @async.is_being_cancelled() {
          run.accepting_input = false
          @async.protect_from_cancel(() => {
            settle_retry(false, Some("Retry cancelled"), true)
          })
        })
        let outcome : Result[Unit, Error] = try {
          let mut pending_prompts : ArrayView[@agent_loop.UserMessage] = input
          let mut queued_prompt = false
          for ;; {
            let sink : @agent_loop.EventSink = (event, context) => {
              if context.is_cancelling {
                run.accepting_input = false
              }
              let content : SessionEntryContent? = match event {
                MessageEnd(User(_) as message) => Some(Message(message))
                MessageEnd(Assistant(message) as msg) => {
                  guard !(message.stop_reason is Pending) else {
                    fail(
                      "journal cannot persist a message with pending stop_reason",
                    )
                  }
                  Some(Message(msg))
                }
                MessageEnd(ToolResult(_) as message) => Some(Message(message))
                _ => None
              }
              if content is Some(content) {
                @async.protect_from_cancel(() => {
                  let stored = self.journal.append([
                    { id: self.journal.generate_id(), content, },
                  ])
                  if content is Message(Assistant(_)) {
                    last_assistant_entry_id = Some(stored[0].id)
                  }
                })
              }
              if retry_attempt > 0 &&
                event is MessageEnd(Assistant(message)) &&
                !(message.stop_reason is Error) {
                let attempt = retry_attempt
                retry_attempt = 0
                pending_retry_end = Some(
                  AutoRetryEnd(
                    attempt~,
                    success=!(message.stop_reason is Aborted),
                    final_error=if message.stop_reason is Aborted {
                      Some("Retry cancelled")
                    } else {
                      None
                    },
                  ),
                )
              }
              self.fanout.on_event(
                Loop(event),
                is_cancelling=context.is_cancelling,
              )
              if pending_retry_end is Some(event) {
                pending_retry_end = None
                self.fanout.on_event(event, is_cancelling=context.is_cancelling)
              }
            }
            let ended_by_hook = self.agent.run_attempt(
              pending_prompts,
              on_event=sink,
              queued_prompt~,
            )
            self.agent.set_messages(
              project_messages(self.journal.get_entries()),
            )
            if self.agent.messages().last()
              is Some(
                @agent_loop.AgentMessage::Assistant(
                  { stop_reason: Error, error_message, .. },
                ),
              ) {
              if !ended_by_hook &&
                self.retry_settings.enabled &&
                error_message is Some(message) &&
                is_retryable_error_message(message) &&
                retry_attempt < self.retry_settings.max_retries {
                retry_attempt += 1
                let delay_ms = self.retry_settings.delay_ms(retry_attempt)
                self.fanout.on_event(
                  AutoRetryStart(
                    attempt=retry_attempt,
                    max_attempts=self.retry_settings.max_retries,
                    delay_ms~,
                    error_message=message,
                  ),
                )
                @async.pause()
                if last_assistant_entry_id is Some(entry_id) {
                  @async.protect_from_cancel(() => {
                    ignore(
                      self.journal.append([
                        {
                          id: self.journal.generate_id(),
                          content: ContextEdit(target_id=entry_id),
                        },
                      ]),
                    )
                  })
                }
                self.agent.set_messages(
                  project_messages(self.journal.get_entries()),
                )
                @async.sleep(delay_ms)
                pending_prompts = []
                queued_prompt = false
                continue
              }
              run.accepting_input = false
              settle_retry(false, error_message, false)
              break
            }
            if !ended_by_hook &&
              !run.cancelled &&
              !(self.agent.messages().last()
              is Some(Assistant({ stop_reason: Aborted, .. }))) {
              let next = match self.agent.steering.pop_front() {
                Some(message) => Some(message)
                None => self.agent.follow_ups.pop_front()
              }
              if next is Some(message) {
                pending_prompts = [message]
                queued_prompt = true
                continue
              }
            }
            run.accepting_input = false
            settle_retry(false, Some("Retry cancelled"), false)
            break
          }
          Ok(())
        } catch {
          err => Err(err)
        }
        match outcome {
          Ok(_) => ()
          Err(err) => {
            failure = Some(err)
            raise err
          }
        }
      })
    })
    run.task = Some(task)
    if run.cancelled {
      task.cancel()
    }
    ignore(task.wait())
  }
}

///|
fn AgentSession::enqueue_steer(
  self : AgentSession,
  message : @agent_loop.UserMessage,
) -> Bool {
  guard self.active_run is Some({ accepting_input: true, .. }) else {
    return false
  }
  self.agent.steering.push_back(message)
  true
}

///|
/// Queues a user message for the next available model turn. Returns whether it was accepted.
pub fn AgentSession::steer(
  self : AgentSession,
  message : @agent_loop.UserMessage,
) -> Bool {
  let accepted = self.enqueue_steer(message)
  if accepted {
    (self.on_steer)()
  }
  accepted
}

///|
/// Queues a harness notice for steering without firing the user-input hook.
pub fn AgentSession::steer_notice(
  self : AgentSession,
  message : @agent_loop.UserMessage,
) -> Bool {
  self.enqueue_steer(message)
}

///|
/// Queues a user message for natural completion of the current work. Returns whether it was accepted.
pub fn AgentSession::follow_up(
  self : AgentSession,
  message : @agent_loop.UserMessage,
) -> Bool {
  guard self.active_run is Some({ accepting_input: true, .. }) else {
    return false
  }
  self.agent.follow_ups.push_back(message)
  true
}

///|
/// Subscribes `listener` to future session events in registration order.
/// During cancellation cleanup each listener enters a cancelled task; protect required async work.
/// Listener errors propagate from `prompt`; previously delivered events are not replayed.
pub fn AgentSession::subscribe(
  self : AgentSession,
  listener : EventListener,
) -> Unit {
  self.fanout.listeners.push(listener)
}

///|
/// The transcript the session projects from its journal.
pub fn AgentSession::messages(
  self : AgentSession,
) -> ArrayView[@agent_loop.AgentMessage] {
  self.agent.messages()
}

///|
/// Returns the assembled system prompt for the current active tools.
pub fn AgentSession::system_prompt(self : AgentSession) -> String {
  self.agent.system_prompt()
}

///|
/// Returns the function tool definitions currently exposed to the model.
pub fn AgentSession::tool_definitions(
  self : AgentSession,
) -> Array[@agent_loop.ToolDefinition] raise {
  self.agent.tool_definitions()
}

///|
/// Returns the provider-hosted tools enabled for this session.
pub fn AgentSession::hosted_tools(
  self : AgentSession,
) -> ArrayView[@agent_loop.HostedTool] {
  self.agent.hosted_tools()
}

///|
/// Delegates to the inner agent.
pub fn AgentSession::set_finish_turn_hook(
  self : AgentSession,
  hook : @agent_loop.FinishTurnHook,
) -> Unit {
  self.agent.set_finish_turn_hook(hook)
}

///|
/// Delegates to the inner agent.
pub fn AgentSession::set_active_tools(
  self : AgentSession,
  names : ArrayView[String],
) -> Unit raise {
  self.agent.set_active_tools(names)
}

///|
/// Delegates to the inner agent.
pub fn AgentSession::active_tool_names(
  self : AgentSession,
) -> ArrayView[String] {
  self.agent.active_tool_names()
}

///|
/// Cancels the currently active prompt run, if any.
pub fn AgentSession::abort(self : AgentSession) -> Unit {
  guard self.active_run is Some(run) else { return }
  if !run.cancelled {
    run.cancelled = true
    run.accepting_input = false
    if run.task is Some(task) {
      task.cancel()
    }
  }
}

///|
/// A function that contributes to the system prompt based on the active tools.
pub type SystemPromptContributor = (ArrayView[String]) -> String

///|
fn project_messages(
  entries : ArrayView[SessionEntry],
) -> Array[@agent_loop.AgentMessage] {
  let messages : Array[@agent_loop.AgentMessage] = []
  let mut compaction_index : Int32? = None
  for i, entry in entries {
    if entry.content is Compaction(_) {
      compaction_index = Some(i)
    }
  }
  let selected = match compaction_index {
    None => entries.to_owned()
    Some(i) => {
      guard entries[i].content is Compaction(first_kept_entry_id~, ..) else {
        abort("expected compaction")
      }
      let selected = [entries[i]]
      let mut keep = false
      for j in 0..<i {
        keep = keep || entries[j].id == first_kept_entry_id
        if keep {
          selected.push(entries[j])
        }
      }
      selected.append(entries[i + 1:].to_owned())
      selected
    }
  }
  let omitted : Set[String] = Set([])
  for entry in selected {
    if entry.content is ContextEdit(target_id~) {
      omitted.insert(target_id)
    }
  }
  for i, entry in selected {
    guard !omitted.contains(entry.id) else { continue }
    match entry.content {
      Compaction(_) if i > 0 => ()
      Compaction(summary~, ..) =>
        messages.push(
          @agent_loop.AgentMessage::User({
            content: [
              @agent_loop.InputMessageContent::Text(
                COMPACTION_SUMMARY_PREFIX + summary + COMPACTION_SUMMARY_SUFFIX,
              ),
            ],
            timestamp: entry.timestamp,
          }),
        )
      Message(m) => messages.push(m)
      _ => ()
    }
  }
  messages
}
