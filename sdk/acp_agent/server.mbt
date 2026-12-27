///|
priv struct ServerState {
  config : AcpConfig
  sessions : Map[String, AcpSession]
  transitioning : Set[String]
  mut next_session_seq : UInt64
  mut last_cwd : String?
}

///|
fn ServerState::ServerState(config : AcpConfig) -> ServerState {
  {
    config,
    sessions: Map([]),
    transitioning: Set([]),
    next_session_seq: 0,
    last_cwd: None,
  }
}

///|
async fn ServerState::tools_for(
  self : ServerState,
  cwd : String,
  session_id : String,
) -> Array[@tools.ToolDefinition] {
  let tools = match self.config.tools_provider {
    Some(provider) => provider(cwd)
    None => self.config.tools.copy()
  }
  let has_plan_tool = {
    let mut found = false
    for tool in tools {
      if tool.name == PLAN_TOOL_NAME {
        found = true
        break
      }
    }
    found
  }
  if !has_plan_tool {
    tools.push(
      new_plan_tool_definition((self.config.session_dir)(cwd), session_id),
    )
  }
  tools
}

///|
fn ServerState::session_tool_names(self : ServerState) -> Array[String] {
  let names = self.config.active_tools.copy()
  if !names.contains(PLAN_TOOL_NAME) {
    names.push(PLAN_TOOL_NAME)
  }
  names
}

///|
fn ServerState::new_session_id(self : ServerState, cwd : String) -> String {
  let rand = @random.Rand()
  self.next_session_seq += 1
  let id = "\{@env.now()}-\{self.next_session_seq}-\{rand.uint64()}"
  let _ = cwd
  id
}

///|
async fn ServerState::new_session(
  self : ServerState,
  params : @acp_v2.NewSessionParams,
) -> @acp_v2.NewSessionResult {
  let cwd = params.cwd
  let id = self.new_session_id(cwd)
  self.last_cwd = Some(cwd)
  let tools = self.tools_for(cwd, id)
  let session_dir = (self.config.session_dir)(cwd)
  let (journal, close_journal) : (&@agent_session.SessionJournal, () -> Unit) = match
    session_dir {
    Some(dir) => {
      @xfs.create_dir(dir) catch {
        err =>
          raise @acp_v2.AcpError::Internal(
            message="cannot create session directory: \{err}",
          )
      }
      let path = "\{dir}/\{id}.jsonl"
      let file = @session_files.create_persistent(path, cwd~)
      (file as &@agent_session.SessionJournal, () => file.close())
    }
    None => (@agent_session.InMemorySessionJournal(), () => ())
  }
  let llm = (self.config.llm_factory)(id)
  let model_info = llm.model_info()
  let jobs = self.new_jobs(session_dir)
  let session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    journal~,
    tools~,
    active_tools=self.session_tool_names(),
    hosted_tools=self.config.hosted_tools,
    global_agents_path=self.config.global_agents_path,
    jobs=Some(jobs),
  )
  let acp_session = AcpSession::AcpSession(
    session,
    journal~,
    close_journal,
    plan_dir=plans_dir_path(session_dir, id),
    jobs=Some(jobs),
    context_window=model_info.context_window,
  )
  self.sessions.set(id, acp_session)
  { session_id: id, available_commands: None, }
}

///|
async fn ServerState::prompt(
  self : ServerState,
  context : @acp_v2.SessionContext,
  params : @acp_v2.PromptParams,
) -> @acp_v2.PromptResult {
  guard self.sessions.get(params.session_id) is Some(session) else {
    raise @acp_v2.AcpError::SessionNotFound(session_id=params.session_id)
  }
  session.submit_prompt(context, params)
}

///|
fn ServerState::cancel(
  self : ServerState,
  context : @acp_v2.SessionContext,
  params : @acp_v2.CancelParams,
) -> Unit {
  match self.sessions.get(params.session_id) {
    Some(session) => session.cancel(context)
    None => ()
  }
}

///|
async fn replay_history(
  entries : ArrayView[@agent_session.SessionEntry],
  context : @acp_v2.SessionContext,
  plans_dir : String?,
) -> Unit {
  let open_tools : Map[String, @agent_loop.ToolCall] = Map([])
  let user_bindings = acp_user_message_bindings(entries)
  for entry in entries {
    match entry.content {
      @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::User(message),
      ) => {
        let blocks : Array[@acp_v2.ContentBlock] = []
        for content in message.content {
          match content {
            @agent_loop.InputMessageContent::Text(text) =>
              blocks.push(text_block(text))
            @agent_loop.InputMessageContent::Image(data~, mime_type~) =>
              blocks.push(image_block(data, mime_type))
          }
        }
        let message_id = match user_bindings.get(entry.id) {
          Some(binding) => binding.message_id
          None => "replay-user-\{entry.id}"
        }
        context.session_update(
          @acp_v2.SessionUpdate::UserMessage(message_id~, content=blocks),
        )
      }
      @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::Assistant(message),
      ) => {
        let agent_message_id = "replay-agent-\{entry.id}"
        let thought_message_id = "replay-thought-\{entry.id}"
        let mut agent_primed = false
        let mut thought_primed = false
        for block in message.content {
          match block {
            @agent_loop.GenerationMessageContent::Text(text, ..) =>
              if !text.is_empty() {
                if !agent_primed {
                  context.session_update(
                    @acp_v2.SessionUpdate::AgentMessage(
                      message_id=agent_message_id,
                      content=[],
                    ),
                  )
                  agent_primed = true
                }
                context.session_update(
                  @acp_v2.SessionUpdate::AgentMessageChunk(
                    message_id=agent_message_id,
                    content=text_block(text),
                  ),
                )
              }
            @agent_loop.GenerationMessageContent::Thinking(text, ..) =>
              if !text.is_empty() {
                if !thought_primed {
                  context.session_update(
                    @acp_v2.SessionUpdate::AgentThought(
                      message_id=thought_message_id,
                      content=[],
                    ),
                  )
                  thought_primed = true
                }
                context.session_update(
                  @acp_v2.SessionUpdate::AgentThoughtChunk(
                    message_id=thought_message_id,
                    content=text_block(text),
                  ),
                )
              }
            @agent_loop.GenerationMessageContent::ToolCall(call, ..) => {
              open_tools.set(call.id, call)
              context.session_update(
                tool_call_update(
                  call.id,
                  title=@acp_v2.Patch::PatchSet(
                    tool_title(call.name, Some(call.arguments)),
                  ),
                  kind=@acp_v2.Patch::PatchSet(tool_kind(call.name)),
                  status=@acp_v2.Patch::PatchSet(
                    @acp_v2.ToolCallStatus::ToolPending,
                  ),
                  content=@acp_v2.Patch::PatchOmit,
                  raw_input=@acp_v2.Patch::PatchSet(call.arguments),
                  raw_output=@acp_v2.Patch::PatchOmit,
                ),
              )
            }
            @agent_loop.GenerationMessageContent::HostedToolResult(result) => {
              open_tools.remove(result.tool_call_id)
              let failed = result.result is { "status": String("failed"), .. }
              context.session_update(
                tool_call_update(
                  result.tool_call_id,
                  title=@acp_v2.Patch::PatchOmit,
                  kind=@acp_v2.Patch::PatchOmit,
                  status=@acp_v2.Patch::PatchSet(
                    if failed {
                      @acp_v2.ToolCallStatus::ToolFailed
                    } else {
                      @acp_v2.ToolCallStatus::ToolCompleted
                    },
                  ),
                  content=@acp_v2.Patch::PatchOmit,
                  raw_input=@acp_v2.Patch::PatchOmit,
                  raw_output=@acp_v2.Patch::PatchSet(result.result),
                ),
              )
            }
          }
        }
      }
      @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::ToolResult(result),
      ) => {
        let call = open_tools.get(result.tool_call_id)
        open_tools.remove(result.tool_call_id)
        let contents = tool_contents(result.content)
        context.session_update(
          tool_call_update(
            result.tool_call_id,
            title=@acp_v2.Patch::PatchOmit,
            kind=@acp_v2.Patch::PatchOmit,
            status=@acp_v2.Patch::PatchSet(
              if result.is_error {
                @acp_v2.ToolCallStatus::ToolFailed
              } else {
                @acp_v2.ToolCallStatus::ToolCompleted
              },
            ),
            content=if contents.is_empty() {
              @acp_v2.Patch::PatchOmit
            } else {
              @acp_v2.Patch::PatchSet(contents)
            },
            raw_input=@acp_v2.Patch::PatchOmit,
            raw_output=patch_json(result.details),
          ),
        )
        if call is Some(call) &&
          call.name == PLAN_TOOL_NAME &&
          parse_plan_args(call.arguments) is Some((title, content)) &&
          !result.is_error {
          context.session_update(plan_session_update(plans_dir, title, content))
        }
      }
      _ => ()
    }
  }
  for _, call in open_tools {
    context.session_update(
      tool_call_update(
        call.id,
        title=@acp_v2.Patch::PatchOmit,
        kind=@acp_v2.Patch::PatchOmit,
        status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolFailed),
        content=@acp_v2.Patch::PatchOmit,
        raw_input=@acp_v2.Patch::PatchOmit,
        raw_output=@acp_v2.Patch::PatchOmit,
      ),
    )
  }
}

///|
fn session_info_snapshot(
  entries : ArrayView[@agent_session.SessionEntry],
) -> (String?, String?) {
  let mut title : String? = None
  for entry in entries {
    if title is Some(_) {
      break
    }
    if entry.content
      is @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::User(message),
      ) {
      let texts : Array[String] = []
      for content in message.content {
        if content is @agent_loop.InputMessageContent::Text(text) {
          texts.push(text)
        }
      }
      if !texts.is_empty() {
        title = title_from_text(texts.join(" "))
      }
    }
  }
  let updated_at = if entries.length() == 0 {
    None
  } else {
    Some(
      @agent_session.format_journal_timestamp(
        entries[entries.length() - 1].timestamp,
      ),
    )
  }
  (title, updated_at)
}

///|
async fn ServerState::resume_session(
  self : ServerState,
  context : @acp_v2.SessionContext,
  params : @acp_v2.ResumeSessionParams,
) -> @acp_v2.ResumeSessionResult {
  let cwd = params.cwd
  let dir = match (self.config.session_dir)(cwd) {
    Some(dir) => dir
    None =>
      raise @acp_v2.AcpError::InvalidParams(
        message="session persistence is disabled",
      )
  }
  let session_id = params.session_id
  if session_id.contains("/") || session_id.contains("\u0000") {
    raise @acp_v2.AcpError::InvalidParams(message="Invalid sessionId")
  }
  let path = "\{dir}/\{session_id}.jsonl"
  if !@xfs.path_exists(path) {
    raise @acp_v2.AcpError::SessionNotFound(session_id~)
  }
  self.last_cwd = Some(cwd)
  if self.transitioning.contains(session_id) {
    raise @acp_v2.AcpError::SessionBusy(session_id~)
  }
  self.transitioning.insert(session_id)
  defer self.transitioning.remove(session_id)
  if self.sessions.remove_and_get(session_id) is Some(existing) {
    existing.close()
  }
  let file = @session_files.open(path, cwd~) catch {
    err =>
      raise @acp_v2.AcpError::InvalidParams(
        message="cannot open session: \{err}",
      )
  }
  let journal = file as &@agent_session.SessionJournal
  let tools = self.tools_for(cwd, session_id)
  let llm = (self.config.llm_factory)(session_id)
  let model_info = llm.model_info()
  let jobs = self.new_jobs(Some(dir))
  let agent_session = @coding_agent.new_coding_session(
    llm,
    cwd~,
    journal~,
    tools~,
    active_tools=self.session_tool_names(),
    hosted_tools=self.config.hosted_tools,
    global_agents_path=self.config.global_agents_path,
    jobs=Some(jobs),
  )
  let acp_session = AcpSession::AcpSession(
    agent_session,
    journal~,
    () => file.close(),
    plan_dir=plans_dir_path(Some(dir), session_id),
    jobs=Some(jobs),
    context_window=model_info.context_window,
  )
  errdefer file.close()
  let entries = file.get_entries()
  if params.replay_from is Some(@acp_v2.ReplayFrom::ReplayFromStart) {
    replay_history(entries, context, plans_dir_path(Some(dir), session_id))
    context.session_update(@acp_v2.SessionUpdate::ReplayComplete)
  }
  let (title, updated_at) = session_info_snapshot(entries)
  context.session_update(
    @acp_v2.SessionUpdate::SessionInfoUpdate(title~, updated_at~),
  )
  context.session_update(
    @acp_v2.SessionUpdate::StateUpdate(
      state=@acp_v2.SessionState::StateIdle,
      stop_reason=None,
      error=None,
    ),
  )
  self.sessions.set(session_id, acp_session)
  { available_commands: None, }
}

///|
fn ServerState::new_jobs(
  self : ServerState,
  session_dir : String?,
) -> @bgjobs.BgJobs {
  @bgjobs.BgJobs::new(
    log_dir=jobs_log_dir(session_dir),
    background_after_s=self.config.bash_background_after_s(),
  )
}

///|
fn jobs_log_dir(session_dir : String?) -> String? {
  match session_dir {
    Some(dir) => Some("\{dir}/jobs")
    None => None
  }
}

///|
async fn ServerState::list_sessions(
  self : ServerState,
  params : @acp_v2.ListSessionsParams,
) -> @acp_v2.ListSessionsResult {
  @async.pause()
  let cwd_filter = params.cwd
  let dirs : Array[String] = []
  match cwd_filter {
    Some(cwd) =>
      match (self.config.session_dir)(cwd) {
        Some(dir) => dirs.push(dir)
        None => ()
      }
    None => {
      for dir in (self.config.session_dirs)() {
        dirs.push(dir)
      }
      if dirs.is_empty() {
        let cwd = match self.last_cwd {
          Some(cwd) => Some(cwd)
          None => @env.current_dir()
        }
        match cwd {
          Some(cwd) =>
            match (self.config.session_dir)(cwd) {
              Some(dir) => dirs.push(dir)
              None => ()
            }
          None => ()
        }
      }
    }
  }
  let sessions = list_persisted_sessions(dirs, cwd_filter)
  let offset = match params.cursor {
    Some(cursor) =>
      match parse_cursor_offset(cursor) {
        Some(offset) => offset
        None =>
          raise @acp_v2.AcpError::InvalidParams(
            message="unknown session/list cursor",
          )
      }
    None => 0
  }
  let total = sessions.length()
  let start = if offset < 0 {
    0
  } else if offset > total {
    total
  } else {
    offset
  }
  let end = if start + session_list_page_size < total {
    start + session_list_page_size
  } else {
    total
  }
  let infos : Array[@acp_v2.SessionInfo] = []
  for i = start; i < end; i = i + 1 {
    let session = sessions[i]
    infos.push({
      session_id: session.session_id,
      cwd: session.cwd,
      title: session.title,
      updated_at: Some(session.updated_at),
    })
  }
  let next_cursor = if end < total { Some(end.to_string()) } else { None }
  { sessions: infos, next_cursor, }
}

///|
async fn ServerState::close_session(
  self : ServerState,
  _context : @acp_v2.SessionContext,
  params : @acp_v2.CloseSessionParams,
) -> Unit {
  if self.transitioning.contains(params.session_id) {
    raise @acp_v2.AcpError::SessionBusy(session_id=params.session_id)
  }
  self.transitioning.insert(params.session_id)
  defer self.transitioning.remove(params.session_id)
  match self.sessions.remove_and_get(params.session_id) {
    Some(session) => session.close()
    None => ()
  }
}

///|
async fn ServerState::close_all(self : ServerState) -> Unit {
  for _, session in self.sessions {
    session.close()
  }
  self.sessions.clear()
}

///|
/// Serves one ACP v2 agent connection over this process's stdio.
pub async fn serve(config : AcpConfig) -> Unit {
  let state = ServerState::ServerState(config)
  let spec = @acp_v2.agent_spec(
    info={ name: "pim", title: Some("pim"), version: state.config.version, },
    prompt_image=state.config.prompt_image,
    prompt_embedded_context=true,
    new_session=async fn(params) -> @acp_v2.NewSessionResult {
      state.new_session(params)
    },
    resume_session=async fn(context, params) -> @acp_v2.ResumeSessionResult {
      state.resume_session(context, params)
    },
    list_sessions=async fn(params) -> @acp_v2.ListSessionsResult {
      state.list_sessions(params)
    },
    close_session=async fn(context, params) -> Unit {
      state.close_session(context, params)
    },
    prompt=async fn(context, params) -> @acp_v2.PromptResult {
      state.prompt(context, params)
    },
    cancel=fn(context, params) { state.cancel(context, params) },
    on_close=async fn() { state.close_all() },
  )
  @acp_v2.serve(spec)
}
