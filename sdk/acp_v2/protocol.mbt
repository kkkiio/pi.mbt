///|
pub(all) suberror AcpError {
  InvalidParams(message~ : String)
  InvalidRequest(message~ : String)
  MethodNotFound(method_name~ : String)
  UnsupportedProtocolVersion(version~ : Int32)
  SessionNotFound(session_id~ : String)
  SessionBusy(session_id~ : String)
  UnsupportedContent(message~ : String)
  Internal(message~ : String)
}

///|
pub(all) struct Implementation {
  name : String
  title : String?
  version : String
}

///|
pub(all) struct AgentCapabilities {
  prompt_image : Bool
  prompt_embedded_context : Bool
}

///|
pub(all) struct InitializeParams {
  protocol_version : Int32
  info : Implementation
  capabilities : Json
}

///|
pub(all) struct InitializeResult {
  protocol_version : Int32
  info : Implementation
  capabilities : AgentCapabilities
}

///|
pub(all) struct NewSessionParams {
  cwd : String
  additional_directories : Array[String]
  mcp_servers : Json?
}

///|
pub(all) struct NewSessionResult {
  session_id : String
  available_commands : Array[AvailableCommand]?
}

///|
pub(all) enum ReplayFrom {
  ReplayFromStart
}

///|
pub(all) struct ResumeSessionParams {
  session_id : String
  cwd : String
  replay_from : ReplayFrom?
  additional_directories : Array[String]
  mcp_servers : Json?
}

///|
pub(all) struct ResumeSessionResult {
  available_commands : Array[AvailableCommand]?
}

///|
pub(all) struct ListSessionsParams {
  cwd : String?
  cursor : String?
}

///|
pub(all) struct SessionInfo {
  session_id : String
  cwd : String
  title : String?
  updated_at : String?
}

///|
pub(all) struct ListSessionsResult {
  sessions : Array[SessionInfo]
  next_cursor : String?
}

///|
pub(all) struct CloseSessionParams {
  session_id : String
}

///|
pub(all) struct PromptParams {
  session_id : String
  prompt : Array[ContentBlock]
  idempotency_key : String?
}

///|
pub(all) struct PromptResult {
  message_id : String
}

///|
pub(all) struct CancelParams {
  session_id : String
}

///|
pub(all) enum ContentBlock {
  TextBlock(text~ : String)
  ImageBlock(data~ : String, mime_type~ : String)
  ResourceLinkBlock(uri~ : String, name~ : String)
  ResourceTextBlock(uri~ : String, text~ : String)
  ResourceBlobBlock(uri~ : String, blob~ : String, mime_type~ : String)
  AudioBlock(data~ : String, mime_type~ : String)
}

///|
pub(all) struct AvailableCommand {
  name : String
  description : String
  input_hint : String?
}

///|
pub(all) enum StopReason {
  StopEndTurn
  StopMaxTokens
  StopMaxTurnRequests
  StopRefusal
  StopCancelled
  StopError
}

///|
pub(all) struct ErrorInfo {
  code : Int32
  message : String
}

///|
pub(all) enum SessionState {
  StateRunning
  StateIdle
}

///|
pub(all) enum ToolKind {
  ToolRead
  ToolEdit
  ToolDelete
  ToolMove
  ToolSearch
  ToolExecute
  ToolThink
  ToolFetch
  ToolSwitchMode
  ToolOther
}

///|
pub(all) enum ToolCallStatus {
  ToolPending
  ToolInProgress
  ToolPaused
  ToolCompleted
  ToolFailed
  ToolCancelled
}

///|
pub(all) enum Patch[T] {
  PatchOmit
  PatchNull
  PatchSet(T)
}

///|
pub(all) struct ToolCallUpdate {
  tool_call_id : String
  title : Patch[String]
  kind : Patch[ToolKind]
  status : Patch[ToolCallStatus]
  content : Patch[Array[ContentBlock]]
  raw_input : Patch[Json]
  raw_output : Patch[Json]
}

///|
/// Token counts for one model call, in ACP's `Usage` shape.
///
/// `input_tokens` counts all input including cached input, so
/// `cached_read_tokens` and `cached_write_tokens` are parts of it;
/// `thought_tokens` is a part of `output_tokens`. `total_tokens` must equal
/// `input_tokens + output_tokens` whenever both are reported.
pub(all) struct TokenUsage {
  total_tokens : Int32
  input_tokens : Int32?
  cached_read_tokens : Int32?
  cached_write_tokens : Int32?
  output_tokens : Int32?
  thought_tokens : Int32?
}

///|
/// Encodes token counts as the ACP `Usage` object.
fn token_usage_json(usage : TokenUsage) -> Json {
  let fields : Map[String, Json] = {
    "totalTokens": Json::number(usage.total_tokens.to_double()),
  }
  match usage.input_tokens {
    Some(value) => fields["inputTokens"] = Json::number(value.to_double())
    None => ()
  }
  match usage.cached_read_tokens {
    Some(value) => fields["cachedReadTokens"] = Json::number(value.to_double())
    None => ()
  }
  match usage.cached_write_tokens {
    Some(value) => fields["cachedWriteTokens"] = Json::number(value.to_double())
    None => ()
  }
  match usage.output_tokens {
    Some(value) => fields["outputTokens"] = Json::number(value.to_double())
    None => ()
  }
  match usage.thought_tokens {
    Some(value) => fields["thoughtTokens"] = Json::number(value.to_double())
    None => ()
  }
  Json::object(fields)
}

///|
/// Token counts for a prompt total in the legacy v1 `PromptResponse.usage`
/// shape, where `input_tokens` counts fresh input only and the cache counts
/// sit beside it.
pub(all) struct PromptUsage {
  total_tokens : Int32
  input_tokens : Int32
  cached_read_tokens : Int32?
  cached_write_tokens : Int32?
  output_tokens : Int32?
  thought_tokens : Int32?
}

///|
/// Encodes a legacy prompt total as the deprecated `PromptResponse.usage` object.
pub fn prompt_usage_json(usage : PromptUsage) -> Json {
  let fields : Map[String, Json] = {
    "totalTokens": Json::number(usage.total_tokens.to_double()),
    "inputTokens": Json::number(usage.input_tokens.to_double()),
  }
  match usage.cached_read_tokens {
    Some(value) => fields["cachedReadTokens"] = Json::number(value.to_double())
    None => ()
  }
  match usage.cached_write_tokens {
    Some(value) => fields["cachedWriteTokens"] = Json::number(value.to_double())
    None => ()
  }
  match usage.output_tokens {
    Some(value) => fields["outputTokens"] = Json::number(value.to_double())
    None => ()
  }
  match usage.thought_tokens {
    Some(value) => fields["thoughtTokens"] = Json::number(value.to_double())
    None => ()
  }
  Json::object(fields)
}

///|
pub(all) enum SessionUpdate {
  UserMessage(message_id~ : String, content~ : Array[ContentBlock])
  AgentMessage(message_id~ : String, content~ : Array[ContentBlock])
  AgentThought(message_id~ : String, content~ : Array[ContentBlock])
  AgentMessageChunk(message_id~ : String, content~ : ContentBlock)
  AgentThoughtChunk(message_id~ : String, content~ : ContentBlock)
  StateUpdate(
    state~ : SessionState,
    stop_reason~ : StopReason?,
    error~ : ErrorInfo?,
  )
  ToolCallUpdate(update~ : ToolCallUpdate)
  AvailableCommandsUpdate(commands~ : Array[AvailableCommand])
  PlanUpdate(plan_id~ : String, content~ : String, path~ : String?)
  /// Experimental per-call token report; v1 clients must opt in.
  TokenUsage(usage~ : TokenUsage, model~ : String?)
  /// Context window occupancy from the last request.
  UsageUpdate(used~ : Int32, size~ : Int32)
  SessionInfoUpdate(title~ : String?, updated_at~ : String?)
  ReplayComplete
}

///|
fn parse_absolute_path(cwd : String, what : String) -> String raise AcpError {
  if cwd.is_empty() || !cwd.has_prefix("/") {
    raise AcpError::InvalidParams(message="\{what} must be an absolute path")
  }
  cwd
}

///|
pub fn parse_initialize_params(json : Json) -> InitializeParams raise AcpError {
  guard json is { "protocolVersion": Number(version, ..), .. } else {
    raise AcpError::InvalidParams(
      message="initialize.protocolVersion is required",
    )
  }
  let protocol_version = version.to_int()
  let info = match json {
    {
      "info": { "name": String(name), "version": String(version), .. } as info,
      ..
    } => {
      let title = match info {
        { "title": String(title), .. } => Some(title)
        _ => None
      }
      { name, title, version, }
    }
    _ => { name: "client", title: None, version: "", }
  }
  let capabilities = match json {
    { "capabilities": capabilities, .. } => capabilities
    _ => Json::empty_object()
  }
  { protocol_version, info, capabilities, }
}

///|
pub fn initialize_result_json(result : InitializeResult) -> Json {
  let info : Map[String, Json] = {
    "name": Json::string(result.info.name),
    "version": Json::string(result.info.version),
  }
  match result.info.title {
    Some(title) => info["title"] = Json::string(title)
    None => ()
  }
  let prompt : Map[String, Json] = Map([])
  if result.capabilities.prompt_image {
    prompt["image"] = Json::empty_object()
  }
  if result.capabilities.prompt_embedded_context {
    prompt["embeddedContext"] = Json::empty_object()
  }
  let session : Map[String, Json] = Map([])
  if !prompt.is_empty() {
    session["prompt"] = Json::object(prompt)
  }
  Json::object({
    "protocolVersion": Json::number(2.0),
    "info": Json::object(info),
    "capabilities": Json::object({ "session": Json::object(session) }),
  })
}

///|
fn parse_client_mcp_servers(
  json : Json,
  method_ : String,
) -> Json? raise AcpError {
  match json {
    { "mcpServers": Null, .. } => None
    { "mcpServers": Array([]), .. } => Some(Json::array([]))
    { "mcpServers": Array(_), .. } =>
      raise AcpError::InvalidParams(
        message="\{method_}.mcpServers uses an unsupported MCP transport",
      )
    { "mcpServers": _, .. } =>
      raise AcpError::InvalidParams(
        message="\{method_}.mcpServers must be an array",
      )
    _ => None
  }
}

///|
pub fn parse_new_session_params(json : Json) -> NewSessionParams raise AcpError {
  guard json is { "cwd": String(cwd), .. } else {
    raise AcpError::InvalidParams(message="session/new.cwd is required")
  }
  let cwd = parse_absolute_path(cwd, "session/new.cwd")
  let dirs : Array[String] = []
  match json {
    { "additionalDirectories": Array(items), .. } =>
      for item in items {
        match item {
          String(dir) => dirs.push(dir)
          _ => ()
        }
      }
    _ => ()
  }
  let mcp_servers = parse_client_mcp_servers(json, "session/new")
  { cwd, additional_directories: dirs, mcp_servers, }
}

///|
pub fn new_session_result_json(result : NewSessionResult) -> Json {
  let fields : Map[String, Json] = {
    "sessionId": Json::string(result.session_id),
  }
  match result.available_commands {
    Some(commands) =>
      fields["availableCommands"] = encode_available_commands(commands)
    None => ()
  }
  Json::object(fields)
}

///|
pub fn parse_resume_session_params(
  json : Json,
) -> ResumeSessionParams raise AcpError {
  guard json is { "sessionId": String(session_id), "cwd": String(cwd), .. } &&
    !session_id.is_empty() else {
    raise AcpError::InvalidParams(
      message="session/resume.sessionId and cwd are required",
    )
  }
  let cwd = parse_absolute_path(cwd, "session/resume.cwd")
  let replay_from = match json {
    { "replayFrom": Null, .. } => None
    { "replayFrom": { "type": "start", .. }, .. } => Some(ReplayFromStart)
    { "replayFrom": { "type": String(kind), .. }, .. } =>
      raise AcpError::InvalidParams(message="unsupported replayFrom: " + kind)
    { "replayFrom": _, .. } =>
      raise AcpError::InvalidParams(message="malformed replayFrom")
    _ => None
  }
  let dirs : Array[String] = []
  match json {
    { "additionalDirectories": Array(items), .. } =>
      for item in items {
        match item {
          String(dir) => dirs.push(dir)
          _ => ()
        }
      }
    _ => ()
  }
  let mcp_servers = parse_client_mcp_servers(json, "session/resume")
  { session_id, cwd, replay_from, additional_directories: dirs, mcp_servers, }
}

///|
pub fn resume_session_result_json(result : ResumeSessionResult) -> Json {
  let fields : Map[String, Json] = Map([])
  match result.available_commands {
    Some(commands) =>
      fields["availableCommands"] = encode_available_commands(commands)
    None => ()
  }
  Json::object(fields)
}

///|
pub fn parse_list_sessions_params(
  json : Json,
) -> ListSessionsParams raise AcpError {
  let cwd = match json {
    { "cwd": Null, .. } => None
    { "cwd": String(cwd), .. } =>
      Some(parse_absolute_path(cwd, "session/list.cwd"))
    { "cwd": _, .. } =>
      raise AcpError::InvalidParams(message="session/list.cwd must be a string")
    _ => None
  }
  let cursor = match json {
    { "cursor": Null, .. } => None
    { "cursor": String(cursor), .. } => Some(cursor)
    { "cursor": _, .. } =>
      raise AcpError::InvalidParams(
        message="session/list.cursor must be a string",
      )
    _ => None
  }
  { cwd, cursor, }
}

///|
pub fn list_sessions_result_json(result : ListSessionsResult) -> Json {
  let sessions : Array[Json] = []
  for session in result.sessions {
    let fields : Map[String, Json] = {
      "sessionId": Json::string(session.session_id),
      "cwd": Json::string(session.cwd),
    }
    match session.title {
      Some(title) => fields["title"] = Json::string(title)
      None => ()
    }
    match session.updated_at {
      Some(updated_at) => fields["updatedAt"] = Json::string(updated_at)
      None => ()
    }
    sessions.push(Json::object(fields))
  }
  let fields : Map[String, Json] = { "sessions": Json::array(sessions) }
  match result.next_cursor {
    Some(cursor) => fields["nextCursor"] = Json::string(cursor)
    None => ()
  }
  Json::object(fields)
}

///|
pub fn parse_close_session_params(
  json : Json,
) -> CloseSessionParams raise AcpError {
  guard json is { "sessionId": String(session_id), .. } &&
    !session_id.is_empty() else {
    raise AcpError::InvalidParams(message="session/close.sessionId is required")
  }
  { session_id, }
}

///|
pub fn parse_prompt_params(
  json : Json,
  support_idempotency_key~ : Bool = true,
) -> PromptParams raise AcpError {
  guard json is { "sessionId": String(session_id), "prompt": Array(blocks), .. } &&
    !session_id.is_empty() else {
    raise AcpError::InvalidParams(
      message="session/prompt.sessionId and prompt are required",
    )
  }
  let prompt : Array[ContentBlock] = []
  for block in blocks {
    prompt.push(parse_content_block(block))
  }
  let idempotency_key = if !support_idempotency_key {
    None
  } else {
    match json {
      { "idempotencyKey": Null, .. } => None
      { "idempotencyKey": String(key), .. } =>
        if key.is_empty() || key.length() > 255 {
          raise AcpError::InvalidParams(
            message="session/prompt.idempotencyKey must have 1 to 255 characters",
          )
        } else {
          Some(key)
        }
      { "idempotencyKey": _, .. } =>
        raise AcpError::InvalidParams(
          message="session/prompt.idempotencyKey must be a string",
        )
      _ => None
    }
  }
  { session_id, prompt, idempotency_key, }
}

///|
pub fn prompt_result_json(result : PromptResult) -> Json {
  Json::object({ "messageId": Json::string(result.message_id) })
}

///|
pub fn parse_cancel_params(json : Json) -> CancelParams raise AcpError {
  guard json is { "sessionId": String(session_id), .. } &&
    !session_id.is_empty() else {
    raise AcpError::InvalidParams(
      message="session/cancel.sessionId is required",
    )
  }
  { session_id, }
}

///|
fn parse_content_block(value : Json) -> ContentBlock raise AcpError {
  match value {
    { "type": "text", "text": String(text), .. } => TextBlock(text~)
    { "type": "image", "data": String(data), "mimeType": String(mime_type), .. } =>
      ImageBlock(data~, mime_type~)
    { "type": "audio", "data": String(data), "mimeType": String(mime_type), .. } =>
      AudioBlock(data~, mime_type~)
    { "type": "resource_link", "uri": String(uri), .. } as link => {
      let name = match link {
        { "name": String(name), .. } => name
        _ => ""
      }
      ResourceLinkBlock(uri~, name~)
    }
    {
      "type": "resource",
      "resource": { "uri": String(uri), "text": String(text), .. },
      ..
    } => ResourceTextBlock(uri~, text~)
    {
      "type": "resource",
      "resource": { "uri": String(uri), "blob": String(blob), .. } as res,
      ..
    } => {
      let mime_type = match res {
        { "mimeType": String(mime_type), .. } => mime_type
        _ => ""
      }
      ResourceBlobBlock(uri~, blob~, mime_type~)
    }
    { "type": String(kind), .. } =>
      raise AcpError::UnsupportedContent(
        message="unsupported content block type: " + kind,
      )
    _ => raise AcpError::UnsupportedContent(message="invalid content block")
  }
}

///|
fn content_block_json(block : ContentBlock) -> Json {
  match block {
    TextBlock(text~) => { "type": "text", "text": Json::string(text) }
    ImageBlock(data~, mime_type~) =>
      {
        "type": "image",
        "data": Json::string(data),
        "mimeType": Json::string(mime_type),
      }
    AudioBlock(data~, mime_type~) =>
      {
        "type": "audio",
        "data": Json::string(data),
        "mimeType": Json::string(mime_type),
      }
    ResourceLinkBlock(uri~, name~) =>
      {
        "type": "resource_link",
        "uri": Json::string(uri),
        "name": Json::string(name),
      }
    ResourceTextBlock(uri~, text~) =>
      {
        "type": "resource",
        "resource": { "uri": Json::string(uri), "text": Json::string(text) },
      }
    ResourceBlobBlock(uri~, blob~, mime_type~) =>
      {
        "type": "resource",
        "resource": {
          "uri": Json::string(uri),
          "blob": Json::string(blob),
          "mimeType": Json::string(mime_type),
        },
      }
  }
}

///|
fn content_blocks_json(blocks : Array[ContentBlock]) -> Json {
  let items : Array[Json] = []
  for block in blocks {
    items.push(content_block_json(block))
  }
  Json::array(items)
}

///|
fn tool_contents_json(blocks : Array[ContentBlock]) -> Json {
  let items : Array[Json] = []
  for block in blocks {
    items.push({ "type": "content", "content": content_block_json(block) })
  }
  Json::array(items)
}

///|
fn encode_available_commands(commands : Array[AvailableCommand]) -> Json {
  let items : Array[Json] = []
  for command in commands {
    let fields : Map[String, Json] = {
      "type": Json::string("command"),
      "name": Json::string(command.name),
      "description": Json::string(command.description),
    }
    match command.input_hint {
      Some(hint) =>
        fields["input"] = Json::object({
          "type": Json::string("text"),
          "hint": Json::string(hint),
        })
      None => ()
    }
    items.push(Json::object(fields))
  }
  Json::array(items)
}

///|
fn stop_reason_text(reason : StopReason) -> String {
  match reason {
    StopEndTurn => "end_turn"
    StopMaxTokens => "max_tokens"
    StopMaxTurnRequests => "max_turn_requests"
    StopRefusal => "refusal"
    StopCancelled => "cancelled"
    StopError => "error"
  }
}

///|
fn tool_kind_text(kind : ToolKind) -> String {
  match kind {
    ToolRead => "read"
    ToolEdit => "edit"
    ToolDelete => "delete"
    ToolMove => "move"
    ToolSearch => "search"
    ToolExecute => "execute"
    ToolThink => "think"
    ToolFetch => "fetch"
    ToolSwitchMode => "switch_mode"
    ToolOther => "other"
  }
}

///|
fn tool_status_text(status : ToolCallStatus) -> String {
  match status {
    ToolPending => "pending"
    ToolInProgress => "in_progress"
    ToolPaused => "paused"
    ToolCompleted => "completed"
    ToolFailed => "failed"
    ToolCancelled => "cancelled"
  }
}

///|
fn[T] put_patch(
  fields : Map[String, Json],
  key : String,
  value : Patch[T],
  encode : (T) -> Json,
) -> Unit {
  match value {
    PatchOmit => ()
    PatchNull => fields[key] = Json::null()
    PatchSet(v) => fields[key] = encode(v)
  }
}

///|
fn tool_call_update_json(update : ToolCallUpdate) -> Map[String, Json] {
  let fields : Map[String, Json] = {
    "toolCallId": Json::string(update.tool_call_id),
  }
  put_patch(fields, "title", update.title, Json::string)
  put_patch(fields, "kind", update.kind, kind => {
    Json::string(tool_kind_text(kind))
  })
  put_patch(fields, "status", update.status, status => {
    Json::string(tool_status_text(status))
  })
  put_patch(fields, "content", update.content, tool_contents_json)
  put_patch(fields, "rawInput", update.raw_input, value => value)
  put_patch(fields, "rawOutput", update.raw_output, value => value)
  fields
}

///|
pub fn session_update_json(update : SessionUpdate) -> Json {
  let fields : Map[String, Json] = Map([])
  match update {
    UserMessage(message_id~, content~) => {
      fields["sessionUpdate"] = Json::string("user_message")
      fields["messageId"] = Json::string(message_id)
      fields["content"] = content_blocks_json(content)
    }
    AgentMessage(message_id~, content~) => {
      fields["sessionUpdate"] = Json::string("agent_message")
      fields["messageId"] = Json::string(message_id)
      fields["content"] = content_blocks_json(content)
    }
    AgentThought(message_id~, content~) => {
      fields["sessionUpdate"] = Json::string("agent_thought")
      fields["messageId"] = Json::string(message_id)
      fields["content"] = content_blocks_json(content)
    }
    AgentMessageChunk(message_id~, content~) => {
      fields["sessionUpdate"] = Json::string("agent_message_chunk")
      fields["messageId"] = Json::string(message_id)
      fields["content"] = content_block_json(content)
    }
    AgentThoughtChunk(message_id~, content~) => {
      fields["sessionUpdate"] = Json::string("agent_thought_chunk")
      fields["messageId"] = Json::string(message_id)
      fields["content"] = content_block_json(content)
    }
    StateUpdate(state~, stop_reason~, error~) => {
      fields["sessionUpdate"] = Json::string("state_update")
      fields["state"] = Json::string(
        match state {
          StateRunning => "running"
          StateIdle => "idle"
        },
      )
      match stop_reason {
        Some(reason) =>
          fields["stopReason"] = Json::string(stop_reason_text(reason))
        None => ()
      }
      match error {
        Some(info) =>
          fields["error"] = Json::object({
            "code": Json::number(info.code.to_double()),
            "message": Json::string(info.message),
          })
        None => ()
      }
    }
    ToolCallUpdate(update~) => {
      fields["sessionUpdate"] = Json::string("tool_call_update")
      for key, value in tool_call_update_json(update) {
        fields[key] = value
      }
    }
    AvailableCommandsUpdate(commands~) => {
      fields["sessionUpdate"] = Json::string("available_commands_update")
      fields["availableCommands"] = encode_available_commands(commands)
    }
    PlanUpdate(plan_id~, content~, path~) => {
      fields["sessionUpdate"] = Json::string("plan_update")
      let plan : Map[String, Json] = {
        "type": Json::string("markdown"),
        "planId": Json::string(plan_id),
        "content": Json::string(content),
      }
      match path {
        Some(path) => plan["path"] = Json::string(path)
        None => ()
      }
      fields["plan"] = Json::object(plan)
    }
    TokenUsage(usage~, model~) => {
      fields["sessionUpdate"] = Json::string("token_usage")
      fields["usage"] = token_usage_json(usage)
      match model {
        Some(name) if !name.is_empty() => fields["model"] = Json::string(name)
        _ => ()
      }
    }
    UsageUpdate(used~, size~) => {
      fields["sessionUpdate"] = Json::string("usage_update")
      fields["used"] = Json::number(used.to_double())
      fields["size"] = Json::number(size.to_double())
    }
    SessionInfoUpdate(title~, updated_at~) => {
      fields["sessionUpdate"] = Json::string("session_info_update")
      match title {
        Some(value) => fields["title"] = Json::string(value)
        None => ()
      }
      match updated_at {
        Some(value) => fields["updatedAt"] = Json::string(value)
        None => ()
      }
    }
    ReplayComplete => fields["sessionUpdate"] = Json::string("replay_complete")
  }
  Json::object(fields)
}

///|
pub fn session_update_params_json(
  session_id : String,
  update : SessionUpdate,
) -> Json {
  {
    "sessionId": Json::string(session_id),
    "update": session_update_json(update),
  }
}

///|
pub fn error_code(error : AcpError) -> Int32 {
  match error {
    InvalidParams(_) | UnsupportedContent(_) => -32602
    InvalidRequest(_) => -32600
    MethodNotFound(_) => -32601
    UnsupportedProtocolVersion(_) => -32022
    SessionNotFound(_) => -32002
    SessionBusy(_) => -32000
    Internal(_) => -32603
  }
}

///|
pub fn error_message(error : AcpError) -> String {
  match error {
    InvalidParams(message~)
    | InvalidRequest(message~)
    | UnsupportedContent(message~)
    | Internal(message~) => message
    MethodNotFound(method_name~) => "method not found: " + method_name
    UnsupportedProtocolVersion(version~) =>
      "unsupported protocol version: " + version.to_string()
    SessionNotFound(session_id~) => "unknown sessionId: " + session_id
    SessionBusy(session_id~) => "session is busy: " + session_id
  }
}
