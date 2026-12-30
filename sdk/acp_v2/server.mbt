///|
priv struct ServerState {
  spec : AgentSpec
  mut initialized : Bool
  mut protocol_version : Int32
  mut v1_token_usage : Bool
  mut non_initialize_request_seen : Bool
}

///|
fn ServerState::ServerState(spec : AgentSpec) -> ServerState {
  {
    spec,
    initialized: false,
    protocol_version: 0,
    v1_token_usage: false,
    non_initialize_request_seen: false,
  }
}

///|
fn session_context(
  client : @jsonrpc.Client,
  session_id : String,
  group : @async.TaskGroup,
  protocol_version : Int32,
  v1_token_usage~ : Bool = false,
) -> SessionContext {
  SessionContext::SessionContext(
    client,
    session_id,
    group,
    protocol_version,
    token_usage=v1_token_usage,
  )
}

///|
fn ensure_initialized(
  self : ServerState,
  method_name : String,
) -> Unit raise AcpError {
  if !self.initialized {
    raise AcpError::InvalidRequest(
      message="initialize required before " + method_name,
    )
  }
}

///|
fn check_prompt_capabilities(
  spec : AgentSpec,
  prompt : Array[ContentBlock],
) -> Unit raise AcpError {
  for block in prompt {
    match block {
      TextBlock(..)
      | ResourceLinkBlock(..)
      | ResourceTextBlock(..)
      | ResourceBlobBlock(..) => ()
      ImageBlock(..) =>
        if !spec.prompt_image {
          raise AcpError::UnsupportedContent(
            message="image content is not supported",
          )
        }
      AudioBlock(..) =>
        raise AcpError::UnsupportedContent(
          message="audio content is not supported",
        )
    }
  }
}

///|
async fn handle_request(
  state : ServerState,
  client : @jsonrpc.Client,
  group : @async.TaskGroup,
  request : @jsonrpc.PeerRequest,
) -> Unit {
  let method_name = request.method_name()
  let params = request.params()
  if method_name != "initialize" {
    state.non_initialize_request_seen = true
  }
  let result : Result[Json, Error] = try {
    match method_name {
      "initialize" => {
        if state.non_initialize_request_seen {
          raise AcpError::InvalidRequest(
            message="initialize must not be repeated after another request",
          )
        }
        let requested_version = parse_protocol_version(params)
        if requested_version == 0 {
          raise AcpError::UnsupportedProtocolVersion(version=requested_version)
        }
        let version = if requested_version >= 2 { 2 } else { 1 }
        if version == 1 {
          state.protocol_version = 1
          state.v1_token_usage = parse_v1_token_usage_capability(params)
          state.initialized = true
          Ok(
            initialize_result_v1_json(
              state.spec.info,
              state.spec.prompt_image,
              state.spec.prompt_embedded_context,
            ),
          )
        } else {
          let _parsed = parse_initialize_params(params)
          state.protocol_version = 2
          state.v1_token_usage = false
          state.initialized = true
          let result : InitializeResult = {
            protocol_version: 2,
            info: state.spec.info,
            capabilities: {
              prompt_image: state.spec.prompt_image,
              prompt_embedded_context: state.spec.prompt_embedded_context,
            },
          }
          Ok(initialize_result_json(result))
        }
      }
      "session/new" => {
        ensure_initialized(state, method_name)
        let parsed = parse_new_session_params(params)
        let result = (state.spec.new_session)(parsed)
        Ok(new_session_result_json(result))
      }
      "session/load" => {
        ensure_initialized(state, method_name)
        if state.protocol_version != 1 {
          raise AcpError::MethodNotFound(method_name~)
        }
        let parsed = parse_load_session_params(params)
        let context = session_context(
          client,
          parsed.session_id,
          group,
          1,
          v1_token_usage=state.v1_token_usage,
        )
        let resume_params : ResumeSessionParams = {
          session_id: parsed.session_id,
          cwd: parsed.cwd,
          replay_from: Some(ReplayFromStart),
          additional_directories: [],
          mcp_servers: None,
        }
        let _ = (state.spec.resume_session)(context, resume_params)
        Ok(Json::empty_object())
      }
      "session/resume" => {
        ensure_initialized(state, method_name)
        let parsed = parse_resume_session_params(params)
        let context = session_context(
          client,
          parsed.session_id,
          group,
          state.protocol_version,
          v1_token_usage=state.v1_token_usage,
        )
        let result = (state.spec.resume_session)(context, parsed)
        Ok(resume_session_result_json(result))
      }
      "session/list" => {
        ensure_initialized(state, method_name)
        let parsed = parse_list_sessions_params(params)
        let result = (state.spec.list_sessions)(parsed)
        Ok(list_sessions_result_json(result))
      }
      "session/close" => {
        ensure_initialized(state, method_name)
        let parsed = parse_close_session_params(params)
        let context = session_context(
          client,
          parsed.session_id,
          group,
          state.protocol_version,
          v1_token_usage=state.v1_token_usage,
        )
        (state.spec.close_session)(context, parsed)
        Ok(Json::empty_object())
      }
      "session/prompt" => {
        ensure_initialized(state, method_name)
        let parsed = parse_prompt_params(
          params,
          support_idempotency_key=state.protocol_version == 2,
        )
        check_prompt_capabilities(state.spec, parsed.prompt)
        let context = session_context(
          client,
          parsed.session_id,
          group,
          state.protocol_version,
          v1_token_usage=state.v1_token_usage,
        )
        let result = (state.spec.prompt)(context, parsed)
        if state.protocol_version == 1 {
          let done = context.wait_idle()
          match done.error {
            Some(error) => raise AcpError::Internal(message=error.message)
            None =>
              Ok(
                prompt_result_v1_json(
                  done.stop_reason.unwrap_or(StopEndTurn),
                  usage=context.prompt_usage(),
                  include_usage=!state.v1_token_usage,
                ),
              )
          }
        } else {
          Ok(prompt_result_json(result))
        }
      }
      _ => raise AcpError::MethodNotFound(method_name~)
    }
  } catch {
    error => Err(error)
  }
  match result {
    Ok(json) => client.respond(request, json)
    Err(error) =>
      match error {
        AcpError::InvalidParams(message~) =>
          client.respond_error(request, code=-32602, message~)
        AcpError::InvalidRequest(message~) =>
          client.respond_error(request, code=-32600, message~)
        AcpError::MethodNotFound(method_name~) =>
          client.respond_error(
            request,
            code=-32601,
            message="method not found: " + method_name,
          )
        AcpError::UnsupportedProtocolVersion(version~) =>
          client.respond_error(
            request,
            code=-32022,
            message="unsupported protocol version: " + version.to_string(),
            data={
              "requested": Json::number(version.to_double()),
              "supported": Json::array([Json::number(1.0), Json::number(2.0)]),
            },
          )
        AcpError::SessionNotFound(session_id~) =>
          client.respond_error(
            request,
            code=-32002,
            message="unknown sessionId: " + session_id,
            data={ "sessionId": Json::string(session_id) },
          )
        AcpError::SessionBusy(session_id~) =>
          client.respond_error(
            request,
            code=-32000,
            message="session is busy: " + session_id,
          )
        AcpError::UnsupportedContent(message~) =>
          client.respond_error(request, code=-32602, message~)
        AcpError::Internal(message~) =>
          client.respond_error(request, code=-32603, message~)
        error =>
          client.respond_error(request, code=-32603, message=error.to_string())
      }
  }
}

///|
fn handle_notification(
  state : ServerState,
  client : @jsonrpc.Client,
  group : @async.TaskGroup,
  method_name : String,
  params : Json,
) -> Unit {
  match method_name {
    "session/cancel" => {
      if !state.initialized {
        return
      }
      let parsed = parse_cancel_params(params) catch { _ => return }
      let context = session_context(
        client,
        parsed.session_id,
        group,
        state.protocol_version,
      )
      (state.spec.cancel)(context, parsed)
    }
    _ => ()
  }
}

///|
/// Serves one ACP v2 agent connection over transport, or over this process's
/// stdio when transport is omitted. A supplied transport is owned by the caller.
pub async fn serve(spec : AgentSpec, transport? : &@jsonrpc.Transport) -> Unit {
  let transport = match transport {
    Some(transport) => transport
    None => stdio_transport()
  }
  @async.with_task_group(group => {
    let client = @jsonrpc.Client(transport, reject_batches=true)
    let state = ServerState::ServerState(spec)
    client.set_request_handler(request => {
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        handle_request(state, client, group, request)
      })
      true
    })
    client.set_notification_handler((method_name, params) => {
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        handle_notification(state, client, group, method_name, params)
      })
    })
    group.spawn_bg(no_wait=true, allow_failure=true, () => client.run_writer())
    client.run_message_pump()
    (spec.on_close)()
  })
}
