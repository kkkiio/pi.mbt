///|
priv struct TurnCompletion {
  stop_reason : StopReason?
  error : ErrorInfo?
}

///|
priv struct ContextState {
  protocol_version : Int32
  seen_tools : Set[String]
  completion : @aqueue.Queue[TurnCompletion]?
  token_usage : Bool
  prompt_usage : Ref[PromptUsage?]
}

///|
/// Per-session context handed to agent handlers for updates and background work.
struct SessionContext {
  client : @jsonrpc.Client
  session_id : String
  group : @async.TaskGroup
  state : ContextState
}

///|
/// Builds a session context bound to one connection and session id.
///
/// `token_usage` is the v1 client's opt-in to per-call `token_usage` updates;
/// v2 clients receive them without opting in.
pub fn SessionContext::SessionContext(
  client : @jsonrpc.Client,
  session_id : String,
  group : @async.TaskGroup,
  protocol_version : Int32,
  token_usage~ : Bool = false,
) -> SessionContext {
  {
    client,
    session_id,
    group,
    state: {
      protocol_version,
      seen_tools: Set([]),
      completion: if protocol_version == 1 {
        Some(@aqueue.Queue(kind=@aqueue.Unbounded))
      } else {
        None
      },
      token_usage,
      prompt_usage: Ref(None),
    },
  }
}

///|
/// Returns the session id this context belongs to.
pub fn SessionContext::session_id(self : SessionContext) -> String {
  self.session_id
}

///|
/// The connection's task group. Work spawned on it lives as long as the
/// ACP connection, which is the right owner for session-scoped background
/// tasks that must outlive individual prompts.
pub fn SessionContext::task_group(self : SessionContext) -> @async.TaskGroup {
  self.group
}

///|
/// Records the measured prompt total reported on the legacy v1 prompt
/// response. Passing `None` clears a previous value.
pub fn SessionContext::set_prompt_usage(
  self : SessionContext,
  usage : PromptUsage?,
) -> Unit {
  self.state.prompt_usage.val = usage
}

///|
/// Returns the prompt total recorded for the turn that just finished.
pub fn SessionContext::prompt_usage(self : SessionContext) -> PromptUsage? {
  self.state.prompt_usage.val
}

///|
/// Sends one `session/update` notification for this session, translating to v1 when needed.
pub async fn SessionContext::session_update(
  self : SessionContext,
  update : SessionUpdate,
) -> Unit {
  if self.state.protocol_version == 1 {
    if !self.state.token_usage && update is TokenUsage(..) {
      return
    }
    let completion = match update {
      StateUpdate(state=StateIdle, stop_reason~, error~) =>
        Some({ stop_reason, error, })
      _ => None
    }
    let updates = v1_session_updates(
      self.session_id,
      update,
      self.state.seen_tools,
    )
    for params in updates {
      self.client.notify(method_="session/update", params~)
    }
    match completion {
      Some(done) =>
        match self.state.completion {
          Some(queue) => ignore(queue.try_put(done) catch { _ => false })
          None => ()
        }
      None => ()
    }
  } else {
    let params = session_update_params_json(self.session_id, update)
    self.client.notify(method_="session/update", params~)
  }
}

///|
/// Completes a deduplicated prompt as finished for ACP v1 clients without emitting an update.
pub fn SessionContext::complete_end_turn(self : SessionContext) -> Unit {
  if self.state.protocol_version == 1 {
    match self.state.completion {
      Some(queue) =>
        ignore(
          queue.try_put({ stop_reason: Some(StopEndTurn), error: None, }) catch {
            _ => false
          },
        )
      None => ()
    }
  }
}

///|
/// Completes a queued prompt as cancelled for ACP v1 clients without emitting an update.
pub fn SessionContext::complete_cancelled(self : SessionContext) -> Unit {
  if self.state.protocol_version == 1 {
    match self.state.completion {
      Some(queue) =>
        ignore(
          queue.try_put({ stop_reason: Some(StopCancelled), error: None, }) catch {
            _ => false
          },
        )
      None => ()
    }
  }
}

///|
async fn SessionContext::wait_idle(self : SessionContext) -> TurnCompletion {
  match self.state.completion {
    Some(queue) =>
      queue.get() catch {
        _ => { stop_reason: Some(StopEndTurn), error: None, }
      }
    None => { stop_reason: Some(StopEndTurn), error: None, }
  }
}

///|
/// Spawns one connection-scoped background task.
pub fn SessionContext::spawn(
  self : SessionContext,
  task : async () -> Unit,
) -> Unit {
  self.group.spawn_bg(no_wait=true, allow_failure=true, task)
}

///|
/// Agent-side handlers for one ACP v2 connection.
pub struct AgentSpec {
  info : Implementation
  prompt_image : Bool
  prompt_embedded_context : Bool
  new_session : async (NewSessionParams) -> NewSessionResult
  resume_session : async (SessionContext, ResumeSessionParams) -> ResumeSessionResult
  list_sessions : async (ListSessionsParams) -> ListSessionsResult
  close_session : async (SessionContext, CloseSessionParams) -> Unit
  prompt : async (SessionContext, PromptParams) -> PromptResult
  cancel : (SessionContext, CancelParams) -> Unit
  on_close : async () -> Unit
}

///|
/// Composes one ACP v2 agent specification. Optional callbacks default to empty/no-op behavior.
pub fn agent_spec(
  info~ : Implementation,
  new_session~ : async (NewSessionParams) -> NewSessionResult,
  resume_session~ : async (SessionContext, ResumeSessionParams) -> ResumeSessionResult,
  list_sessions~ : async (ListSessionsParams) -> ListSessionsResult,
  close_session~ : async (SessionContext, CloseSessionParams) -> Unit,
  prompt~ : async (SessionContext, PromptParams) -> PromptResult,
  cancel~ : (SessionContext, CancelParams) -> Unit = fn(_context, _params) {
    ()
  },
  on_close~ : async () -> Unit = async fn() { @async.pause() },
  prompt_image~ : Bool = false,
  prompt_embedded_context~ : Bool = false,
) -> AgentSpec {
  {
    info,
    prompt_image,
    prompt_embedded_context,
    new_session,
    resume_session,
    list_sessions,
    close_session,
    prompt,
    cancel,
    on_close,
  }
}

///|
/// Returns the implementation info advertised by an agent spec.
pub fn AgentSpec::info(self : AgentSpec) -> Implementation {
  self.info
}
