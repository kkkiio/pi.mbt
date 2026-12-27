///|
pub(all) struct LoadSessionParamsV1 {
  session_id : String
  cwd : String
}

///|
pub fn parse_protocol_version(json : Json) -> Int32 raise AcpError {
  guard json is { "protocolVersion": Number(version, ..), .. } else {
    raise AcpError::InvalidParams(
      message="initialize.protocolVersion is required",
    )
  }
  if version < 0.0 || version > 65535.0 {
    raise AcpError::InvalidParams(
      message="initialize.protocolVersion must be in range 0..65535",
    )
  }
  let int_version = version.to_int()
  if int_version.to_double() != version {
    raise AcpError::InvalidParams(
      message="initialize.protocolVersion must be an integer",
    )
  }
  int_version
}

///|
pub fn initialize_result_v1_json(
  info : Implementation,
  prompt_image : Bool,
  prompt_embedded_context : Bool,
) -> Json {
  let agent_info : Map[String, Json] = {
    "name": Json::string(info.name),
    "version": Json::string(info.version),
  }
  match info.title {
    Some(title) => agent_info["title"] = Json::string(title)
    None => ()
  }
  Json::object({
    "protocolVersion": Json::number(1.0),
    "agentCapabilities": Json::object({
      "loadSession": Json::boolean(true),
      "promptCapabilities": Json::object({
        "image": Json::boolean(prompt_image),
        "embeddedContext": Json::boolean(prompt_embedded_context),
      }),
      "mcpCapabilities": Json::object({
        "http": Json::boolean(false),
        "sse": Json::boolean(false),
      }),
      "sessionCapabilities": Json::object({
        "list": Json::empty_object(),
        "resume": Json::empty_object(),
        "close": Json::empty_object(),
      }),
    }),
    "authMethods": Json::array([]),
    "agentInfo": Json::object(agent_info),
  })
}

///|
pub fn parse_load_session_params(
  json : Json,
) -> LoadSessionParamsV1 raise AcpError {
  guard json is { "sessionId": String(session_id), "cwd": String(cwd), .. } &&
    !session_id.is_empty() else {
    raise AcpError::InvalidParams(
      message="session/load.sessionId and cwd are required",
    )
  }
  { session_id, cwd: parse_absolute_path(cwd, "session/load.cwd"), }
}

///|
/// Reports whether a v1 `initialize` request opted into per-call `token_usage`
/// updates by advertising `clientCapabilities.session.tokenUsage` as an object.
pub fn parse_v1_token_usage_capability(json : Json) -> Bool {
  match json {
    {
      "clientCapabilities": { "session": { "tokenUsage": Object(_), .. }, .. },
      ..
    } => true
    _ => false
  }
}

///|
/// Encodes a v1 prompt response. `usage` is the deprecated prompt total, sent
/// only to clients that did not opt in to per-call `token_usage` updates; it
/// is `null` when no call was measured.
pub fn prompt_result_v1_json(
  reason : StopReason,
  usage~ : PromptUsage?,
  include_usage~ : Bool = true,
) -> Json {
  let fields : Map[String, Json] = {
    "stopReason": Json::string(
      match reason {
        StopEndTurn => "end_turn"
        StopMaxTokens => "max_tokens"
        StopMaxTurnRequests => "max_turn_requests"
        StopRefusal => "refusal"
        StopCancelled => "cancelled"
        StopError => "end_turn"
      },
    ),
  }
  if include_usage {
    fields["usage"] = match usage {
      Some(value) => prompt_usage_json(value)
      None => Json::null()
    }
  }
  Json::object(fields)
}

///|
fn v1_update_params(session_id : String, update : Json) -> Json {
  { "sessionId": Json::string(session_id), "update": update }
}

///|
pub fn v1_session_updates(
  session_id : String,
  update : SessionUpdate,
  seen_tools : Set[String],
) -> Array[Json] {
  let out : Array[Json] = []
  match update {
    UserMessage(content~, ..) =>
      for block in content {
        out.push(
          v1_update_params(session_id, {
            "sessionUpdate": Json::string("user_message_chunk"),
            "content": content_block_json(block),
          }),
        )
      }
    AgentMessage(content~, ..) =>
      for block in content {
        out.push(
          v1_update_params(session_id, {
            "sessionUpdate": Json::string("agent_message_chunk"),
            "content": content_block_json(block),
          }),
        )
      }
    AgentThought(content~, ..) =>
      for block in content {
        out.push(
          v1_update_params(session_id, {
            "sessionUpdate": Json::string("agent_thought_chunk"),
            "content": content_block_json(block),
          }),
        )
      }
    AgentMessageChunk(content~, ..) =>
      out.push(
        v1_update_params(session_id, {
          "sessionUpdate": Json::string("agent_message_chunk"),
          "content": content_block_json(content),
        }),
      )
    AgentThoughtChunk(content~, ..) =>
      out.push(
        v1_update_params(session_id, {
          "sessionUpdate": Json::string("agent_thought_chunk"),
          "content": content_block_json(content),
        }),
      )
    PlanUpdate(content~, ..) =>
      out.push(
        v1_update_params(session_id, {
          "sessionUpdate": Json::string("agent_message_chunk"),
          "content": content_block_json(ContentBlock::TextBlock(text=content)),
        }),
      )
    StateUpdate(..)
    | ReplayComplete
    | AvailableCommandsUpdate(..)
    | SessionInfoUpdate(..) => ()
    TokenUsage(..) | UsageUpdate(..) =>
      out.push(v1_update_params(session_id, session_update_json(update)))
    ToolCallUpdate(update~) => {
      let fields = tool_call_update_json(update)
      if seen_tools.contains(update.tool_call_id) {
        fields["sessionUpdate"] = Json::string("tool_call_update")
      } else {
        seen_tools.insert(update.tool_call_id)
        fields["sessionUpdate"] = Json::string("tool_call")
        match update.title {
          PatchSet(_) | PatchNull => ()
          PatchOmit => fields["title"] = Json::string("tool")
        }
        match update.kind {
          PatchSet(_) | PatchNull => ()
          PatchOmit => fields["kind"] = Json::string("other")
        }
        match update.status {
          PatchSet(_) | PatchNull => ()
          PatchOmit => fields["status"] = Json::string("pending")
        }
      }
      out.push(v1_update_params(session_id, Json::object(fields)))
    }
  }
  out
}
