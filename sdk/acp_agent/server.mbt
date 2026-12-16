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
) -> Array[@tools.ToolDefinition] {
  match self.config.tools_provider {
    Some(provider) => provider(cwd)
    None => self.config.tools.copy()
  }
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
  context : @acp.AgentContext,
  params : @acp.NewSessionParams,
) -> @acp.NewSessionResult {
  @async.pause()
  let cwd = params.cwd
  if cwd.is_empty() || !cwd.has_prefix("/") {
    raise @acp.HandlerError::InvalidParams(
      message="cwd must be an absolute path: \{cwd}",
    )
  }
  let id = self.new_session_id(cwd)
  self.last_cwd = Some(cwd)
  let tools = self.tools_for(cwd)
  let (journal, close_journal) : (&@agent_session.SessionJournal, () -> Unit) = match
    (self.config.session_dir)(cwd) {
    Some(dir) => {
      @coding_agent.create_dir(dir) catch {
        err =>
          raise @acp.HandlerError::Application(
            message="cannot create session directory: \{err}",
          )
      }
      let path = "\{dir}/\{id}.jsonl"
      let file = @session_files.create_persistent(path, cwd~)
      (file as &@agent_session.SessionJournal, () => file.close())
    }
    None => (@agent_session.InMemorySessionJournal(), () => ())
  }
  let session = @coding_agent.new_coding_session(
    self.config.llm,
    cwd~,
    journal~,
    tools~,
    active_tools=self.config.active_tools,
    hosted_tools=self.config.hosted_tools,
    global_agents_path=self.config.global_agents_path,
  )
  let acp_session = AcpSession::AcpSession(id, session, close_journal)
  self.sessions.set(id, acp_session)
  let _ = context
  {
    session_id: id,
    modes: @acp.ProtocolNullable::Omitted,
    config_options: @acp.ProtocolNullable::Omitted,
    meta: @acp.ProtocolNullable::Omitted,
  }
}

///|
async fn ServerState::prompt(
  self : ServerState,
  context : @acp.AgentContext,
  params : @acp.PromptParams,
) -> @acp.PromptResult {
  guard self.sessions.get(params.session_id) is Some(session) else {
    raise @acp.HandlerError::InvalidParams(
      message="Unknown sessionId: \{params.session_id}",
    )
  }
  session.queue_prompt(context, params)
}

///|
async fn ServerState::cancel(
  self : ServerState,
  context : @acp.AgentContext,
  params : @acp.CancelParams,
) -> Unit {
  @async.pause()
  match self.sessions.get(params.session_id) {
    Some(session) => session.cancel(context)
    None => ()
  }
}

///|
async fn replay_history(
  entries : ArrayView[@agent_session.SessionEntry],
  context : @acp.AgentContext,
  session_id : String,
) -> Unit {
  let open_tools : Map[String, @agent_loop.ToolCall] = Map([])
  for entry in entries {
    match entry.content {
      @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::User(message),
      ) =>
        for content in message.content {
          match content {
            @agent_loop.InputMessageContent::Text(text) =>
              send_update(
                context,
                session_id,
                @acp.SessionUpdate::UserMessageChunk(
                  content_chunk(text_block(text)),
                ),
              )
            @agent_loop.InputMessageContent::Image(data~, mime_type~) =>
              send_update(
                context,
                session_id,
                @acp.SessionUpdate::UserMessageChunk(
                  content_chunk(image_block(data, mime_type)),
                ),
              )
          }
        }
      @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::Assistant(message),
      ) =>
        for block in message.content {
          match block {
            @agent_loop.AssistantMessageContent::Text(text, ..) =>
              if !text.is_empty() {
                send_update(
                  context,
                  session_id,
                  @acp.SessionUpdate::AgentMessageChunk(
                    content_chunk(text_block(text)),
                  ),
                )
              }
            @agent_loop.AssistantMessageContent::Thinking(text, ..) =>
              if !text.is_empty() {
                send_update(
                  context,
                  session_id,
                  @acp.SessionUpdate::AgentThoughtChunk(
                    content_chunk(text_block(text)),
                  ),
                )
              }
            @agent_loop.AssistantMessageContent::ToolCall(call, ..) => {
              open_tools.set(call.id, call)
              send_update(
                context,
                session_id,
                @acp.SessionUpdate::ToolCall(
                  make_tool_call(
                    call.id,
                    tool_title(call.name, Some(call.arguments)),
                    tool_kind(call.name),
                    @acp.ToolCallStatus::Pending,
                    Some(call.arguments),
                  ),
                ),
              )
            }
            @agent_loop.AssistantMessageContent::HostedToolCall(_, ..) => ()
          }
        }
      @agent_session.SessionEntryContent::Message(
        @agent_loop.AgentMessage::ToolResult(result),
      ) => {
        open_tools.remove(result.tool_call_id)
        let contents = tool_contents(result.content)
        send_update(
          context,
          session_id,
          @acp.SessionUpdate::ToolCallUpdate(
            make_tool_update(
              result.tool_call_id,
              Some(
                if result.is_error {
                  @acp.ToolCallStatus::Failed
                } else {
                  @acp.ToolCallStatus::Completed
                },
              ),
              None,
              if contents.is_empty() {
                None
              } else {
                Some(contents)
              },
              None,
              result.details,
            ),
          ),
        )
      }
      _ => ()
    }
  }
  for _, call in open_tools {
    send_update(
      context,
      session_id,
      @acp.SessionUpdate::ToolCallUpdate(
        make_tool_update(
          call.id,
          Some(@acp.ToolCallStatus::Failed),
          None,
          None,
          None,
          None,
        ),
      ),
    )
  }
}

///|
async fn ServerState::load_session(
  self : ServerState,
  context : @acp.AgentContext,
  params : @acp.LoadSessionParams,
) -> @acp.LoadSessionResult {
  let cwd = params.cwd
  if cwd.is_empty() || !cwd.has_prefix("/") {
    raise @acp.HandlerError::InvalidParams(
      message="cwd must be an absolute path: \{cwd}",
    )
  }
  let dir = match (self.config.session_dir)(cwd) {
    Some(dir) => dir
    None =>
      raise @acp.HandlerError::InvalidParams(
        message="session persistence is disabled",
      )
  }
  if params.session_id.contains("/") || params.session_id.contains("\u0000") {
    raise @acp.HandlerError::InvalidParams(message="Invalid sessionId")
  }
  let path = "\{dir}/\{params.session_id}.jsonl"
  if !@coding_agent.path_exists(path) {
    raise @acp.HandlerError::InvalidParams(
      message="Unknown sessionId: \{params.session_id}",
    )
  }
  self.last_cwd = Some(cwd)
  self.begin_transition(params.session_id)
  defer self.transitioning.remove(params.session_id)
  if self.sessions.remove_and_get(params.session_id) is Some(existing) {
    existing.close()
  }
  let file = @session_files.open(path, cwd~) catch {
    err =>
      raise @acp.HandlerError::InvalidParams(
        message="cannot open session: \{err}",
      )
  }
  let journal = file as &@agent_session.SessionJournal
  let tools = self.tools_for(cwd)
  let agent_session = @coding_agent.new_coding_session(
    self.config.llm,
    cwd~,
    journal~,
    tools~,
    active_tools=self.config.active_tools,
    hosted_tools=self.config.hosted_tools,
    global_agents_path=self.config.global_agents_path,
  )
  let acp_session = AcpSession::AcpSession(params.session_id, agent_session, () => {
    file.close()
  })
  errdefer file.close()
  replay_history(file.get_entries(), context, params.session_id)
  self.sessions.set(params.session_id, acp_session)
  {
    modes: @acp.ProtocolNullable::Omitted,
    config_options: @acp.ProtocolNullable::Omitted,
    meta: @acp.ProtocolNullable::Omitted,
  }
}

///|
async fn ServerState::list_sessions(
  self : ServerState,
  _context : @acp.AgentContext,
  params : @acp.ListSessionsParams,
) -> @acp.ListSessionsResult {
  @async.pause()
  let cwd_filter = match params.cwd {
    @acp.ProtocolNullable::Value(cwd) => {
      if cwd.is_empty() || !cwd.has_prefix("/") {
        raise @acp.HandlerError::InvalidParams(
          message="cwd must be an absolute path: \{cwd}",
        )
      }
      Some(cwd)
    }
    _ => None
  }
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
    @acp.ProtocolNullable::Value(cursor) => parse_cursor_offset(cursor)
    _ => 0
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
  let infos : Array[@acp.SessionInfo] = []
  for i = start; i < end; i = i + 1 {
    let session = sessions[i]
    infos.push({
      session_id: session.session_id,
      cwd: session.cwd,
      additional_directories: @acp.ProtocolNullable::Omitted,
      title: match session.title {
        Some(title) => @acp.ProtocolNullable::Value(title)
        None => @acp.ProtocolNullable::Null
      },
      updated_at: @acp.ProtocolNullable::Value(session.updated_at),
      meta: @acp.ProtocolNullable::Omitted,
    })
  }
  let next_cursor = if end < total {
    @acp.ProtocolNullable::Value(end.to_string())
  } else {
    @acp.ProtocolNullable::Null
  }
  { sessions: infos, next_cursor, meta: @acp.ProtocolNullable::Omitted, }
}

///|
fn ServerState::begin_transition(self : ServerState, id : String) -> Unit raise {
  if self.transitioning.contains(id) {
    raise @acp.HandlerError::InvalidParams(message="Session is busy: \{id}")
  }
  self.transitioning.insert(id)
}

///|
async fn ServerState::close_session(
  self : ServerState,
  _context : @acp.AgentContext,
  params : @acp.CloseSessionParams,
) -> @acp.CloseSessionResult {
  self.begin_transition(params.session_id)
  defer self.transitioning.remove(params.session_id)
  match self.sessions.remove_and_get(params.session_id) {
    Some(session) => session.close()
    None => ()
  }
  { meta: @acp.ProtocolNullable::Omitted, }
}

///|
/// Serves one ACP v1 agent connection over this process's stdio.
pub async fn serve(config : AcpConfig) -> Unit {
  let state = ServerState::ServerState(config)
  let spec = @acp.agent_spec(
    info=@acp.Implementation::{
      name: "pim",
      title: @acp.ProtocolNullable::Value("pim"),
      version: state.config.version,
      meta: @acp.ProtocolNullable::Omitted,
    },
    sessions=@acp.agent_session_service(
      new_session=async fn(context, params) {
        state.new_session(context, params)
      },
      prompt=async fn(context, params) { state.prompt(context, params) },
      cancel=async fn(context, params) { state.cancel(context, params) },
      load=async fn(context, params) { state.load_session(context, params) },
      list=async fn(context, params) { state.list_sessions(context, params) },
      close=async fn(context, params) { state.close_session(context, params) },
    ),
    support=@acp.agent_support(
      prompt_image=state.config.prompt_image,
      prompt_embedded_context=true,
    ),
  )
  let endpoint = @acp.agent_endpoint_from_spec(spec)
  let protocol_config : @acp.AgentProtocolConfig = {
    agent_capabilities: @acp.ProtocolNullable::Value(endpoint.capabilities()),
    auth_methods: endpoint.auth_methods(),
    agent_info: @acp.ProtocolNullable::Omitted,
  }
  let output = @async.Mutex()
  let ports = stdio_ports(output)
  defer (for _, session in state.sessions {
    (session.close_journal)()
  })
  @acp_core_agent.agent_runtime_run_with_outbound(
    endpoint~,
    context_factory=channel => {
      paced_context(@acp.agent_context_over_channel(channel~), output)
    },
    initial_state=@acp.agent_adapter_state_new(
      protocol=@acp.agent_protocol_state_new(config=protocol_config),
    ),
    ports~,
    options={
      ..@acp_runtime.runtime_default_options(),
      max_frame_bytes: MAX_FRAME_BYTES,
      read_chunk_bytes: MAX_FRAME_BYTES + 2,
    },
  )
}
