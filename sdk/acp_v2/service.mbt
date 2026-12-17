///|
/// Per-session context handed to agent handlers for updates and background work.
pub struct SessionContext {
  priv client : @jsonrpc.Client
  priv session_id : String
  priv group : @async.TaskGroup
}

///|
/// Builds a session context bound to one connection and session id.
pub fn SessionContext::SessionContext(
  client : @jsonrpc.Client,
  session_id : String,
  group : @async.TaskGroup,
) -> SessionContext {
  { client, session_id, group, }
}

///|
/// Returns the session id this context belongs to.
pub fn SessionContext::session_id(self : SessionContext) -> String {
  self.session_id
}

///|
/// Sends one `session/update` notification for this session.
pub async fn SessionContext::session_update(
  self : SessionContext,
  update : SessionUpdate,
) -> Unit {
  let params = session_update_params_json(self.session_id, update)
  self.client.notify(method_="session/update", params~)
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
