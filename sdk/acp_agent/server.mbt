///|
priv struct ServerState {
  config : AcpConfig
  sessions : Map[String, AcpSession]
  transitioning : Set[String]
  mut next_session_seq : UInt64
}

///|
fn ServerState::ServerState(config : AcpConfig) -> ServerState {
  { config, sessions: Map([]), transitioning: Set([]), next_session_seq: 0, }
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
  _context : @acp.AgentContext,
  params : @acp.CancelParams,
) -> Unit {
  @async.pause()
  match self.sessions.get(params.session_id) {
    Some(session) => session.cancel()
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
  let path = "\{dir}/\{params.session_id}.jsonl"
  if !@coding_agent.path_exists(path) {
    raise @acp.HandlerError::InvalidParams(
      message="Unknown sessionId: \{params.session_id}",
    )
  }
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
      close=async fn(context, params) { state.close_session(context, params) },
    ),
    support=@acp.agent_support(prompt_image=state.config.prompt_image),
  )
  let endpoint = @acp.agent_endpoint_from_spec(spec)
  let protocol_config : @acp.AgentProtocolConfig = {
    agent_capabilities: @acp.ProtocolNullable::Value(endpoint.capabilities()),
    auth_methods: endpoint.auth_methods(),
    agent_info: @acp.ProtocolNullable::Omitted,
  }
  let base_ports = @acp_runtime.runtime_stdio_ports()
  let pending : Ref[Bytes] = Ref(b"")
  let output : Ref[Bytes] = Ref(b"")
  let eof = Ref(false)
  let reader : @acp_runtime.RuntimeReaderPort = {
    read: async fn(max_len) {
      while output.val.is_empty() && !eof.val {
        let next = (base_ports.reader.read)(max_len)
        match next {
          Some(chunk) => {
            let bytes = pending.val + chunk
            pending.val = b""
            let mut start = 0
            for i, byte in bytes {
              if byte == b'\n' {
                let line = bytes[start:i].to_owned()
                let normalized = normalize_initialize_frame(line)
                output.val = output.val + normalized + b"\n"
                start = i + 1
              }
            }
            if start < bytes.length() {
              pending.val = bytes[start:].to_owned()
            }
          }
          None => {
            eof.val = true
            if !pending.val.is_empty() {
              output.val = normalize_initialize_frame(pending.val)
              pending.val = b""
            }
          }
        }
      }
      if output.val.is_empty() {
        None
      } else {
        let take = if output.val.length() > max_len {
          max_len
        } else {
          output.val.length()
        }
        let chunk = output.val[:take].to_owned()
        output.val = output.val[take:].to_owned()
        Some(chunk)
      }
    },
  }
  let ports : @acp_runtime.RuntimePorts = { ..base_ports, reader, }
  @acp_core_agent.agent_runtime_run_with_outbound(
    endpoint~,
    context_factory=channel => @acp.agent_context_over_channel(channel~),
    initial_state=@acp.agent_adapter_state_new(
      protocol=@acp.agent_protocol_state_new(config=protocol_config),
    ),
    ports~,
    options=@acp_runtime.runtime_default_options(),
  )
}
