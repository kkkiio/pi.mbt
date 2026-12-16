///|
fn[T] some(value : T) -> @acp.ProtocolNullable[T] {
  @acp.ProtocolNullable::Value(value)
}

///|
fn[T] optional(value : T?) -> @acp.ProtocolNullable[T] {
  match value {
    Some(value) => @acp.ProtocolNullable::Value(value)
    None => @acp.ProtocolNullable::Omitted
  }
}

///|
fn text_block(text : String) -> @acp.ContentBlock {
  @acp.ContentBlock::Text(@acp.TextContent::{
    annotations: @acp.ProtocolNullable::Omitted,
    text,
    meta: @acp.ProtocolNullable::Omitted,
  })
}

///|
fn image_block(data : String, mime_type : String) -> @acp.ContentBlock {
  @acp.ContentBlock::Image(@acp.ImageContent::{
    annotations: @acp.ProtocolNullable::Omitted,
    data,
    mime_type,
    uri: @acp.ProtocolNullable::Omitted,
    meta: @acp.ProtocolNullable::Omitted,
  })
}

///|
fn content_chunk(content : @acp.ContentBlock) -> @acp.ContentChunk {
  {
    content,
    message_id: @acp.ProtocolNullable::Omitted,
    meta: @acp.ProtocolNullable::Omitted,
  }
}

///|
fn update_params(
  session_id : String,
  update : @acp.SessionUpdate,
) -> @acp.SessionUpdateParams {
  { session_id, update, meta: @acp.ProtocolNullable::Omitted, }
}

///|
async fn send_update(
  context : @acp.AgentContext,
  session_id : String,
  update : @acp.SessionUpdate,
) -> Unit {
  ignore(
    context.session_update(update_params(session_id, update)) catch {
      _ => ()
    },
  )
}

///|
fn tool_kind(name : String) -> @acp.ToolKind {
  match name {
    "bash" => @acp.ToolKind::Execute
    "read" => @acp.ToolKind::Read
    "edit" | "write" => @acp.ToolKind::Edit
    _ => @acp.ToolKind::Other
  }
}

///|
fn tool_title(name : String, args : @json.Json?) -> String {
  if name == @coding_agent.BASH_TOOL_NAME {
    match args {
      Some(Object(fields)) =>
        match fields.get("command") {
          Some(String(command)) => command
          _ => name
        }
      _ => name
    }
  } else {
    name
  }
}

///|
fn make_tool_call(
  id : String,
  title : String,
  kind : @acp.ToolKind,
  status : @acp.ToolCallStatus,
  raw_input : @json.Json?,
) -> @acp.ToolCall {
  {
    tool_call_id: id,
    title,
    kind: some(kind),
    status: some(status),
    content: @acp.ProtocolNullable::Omitted,
    locations: @acp.ProtocolNullable::Omitted,
    raw_input: optional(raw_input),
    raw_output: @acp.ProtocolNullable::Omitted,
    meta: @acp.ProtocolNullable::Omitted,
  }
}

///|
fn make_tool_update(
  id : String,
  status : @acp.ToolCallStatus?,
  title : String?,
  content : Array[@acp.ToolCallContent]?,
  raw_input : @json.Json?,
  raw_output : @json.Json?,
) -> @acp.ToolCallUpdate {
  {
    tool_call_id: id,
    kind: @acp.ProtocolNullable::Omitted,
    status: optional(status),
    title: optional(title),
    content: optional(content),
    locations: @acp.ProtocolNullable::Omitted,
    raw_input: optional(raw_input),
    raw_output: optional(raw_output),
    meta: @acp.ProtocolNullable::Omitted,
  }
}

///|
fn tool_contents(
  content : ArrayView[@agent_loop.InputMessageContent],
) -> Array[@acp.ToolCallContent] {
  let out : Array[@acp.ToolCallContent] = []
  for item in content {
    match item {
      @agent_loop.InputMessageContent::Text(text) =>
        out.push(
          @acp.ToolCallContent::Content(@acp.Content::{
            content: text_block(text),
            meta: @acp.ProtocolNullable::Omitted,
          }),
        )
      @agent_loop.InputMessageContent::Image(data~, mime_type~) =>
        out.push(
          @acp.ToolCallContent::Content(@acp.Content::{
            content: image_block(data, mime_type),
            meta: @acp.ProtocolNullable::Omitted,
          }),
        )
    }
  }
  out
}

///|
fn parse_partial_args(text : String) -> @json.Json {
  let parsed = @json.parse(text) catch { _ => @json.Json::null() }
  match parsed {
    Object(_) => parsed
    _ => {
      let fields : Map[String, @json.Json] = Map([])
      fields["partialArgs"] = @json.Json::string(text)
      @json.Json::object(fields)
    }
  }
}

///|
fn normalize_initialize_frame(frame : Bytes) -> Bytes {
  let text = @utf8.decode_lossy(frame[:])
  let parsed = @json.parse(text) catch { _ => return frame }
  let obj = match parsed {
    Object(obj) => obj
    _ => return frame
  }
  guard obj.get("method") is Some(String("initialize")) else { return frame }
  guard obj.get("params") is Some(Object(params)) else { return frame }
  match params.get("protocolVersion") {
    Some(Number(version, ..)) =>
      if version > 1.0 {
        params["protocolVersion"] = Json::number(1.0)
      }
    _ => ()
  }
  if params.get("clientInfo") is None {
    match params.remove_and_get("info") {
      Some(info) => params["clientInfo"] = info
      None => ()
    }
  } else {
    params.remove("info")
  }
  if params.get("clientCapabilities") is None {
    match params.remove_and_get("capabilities") {
      Some(capabilities) => params["clientCapabilities"] = capabilities
      None => ()
    }
  } else {
    params.remove("capabilities")
  }
  match params.get("clientCapabilities") {
    Some(Object(capabilities)) => {
      let supported : Map[String, Json] = Map([])
      for key, value in capabilities {
        let field : Map[String, Json] = Map([])
        field[key] = value
        try {
          ignore(@acp.client_capabilities_from_json(Json::object(field)))
          supported[key] = value
        } catch {
          _ => ()
        }
      }
      params["clientCapabilities"] = Json::object(supported)
    }
    _ => ()
  }
  @utf8.encode(parsed.stringify() + "\n")
}
