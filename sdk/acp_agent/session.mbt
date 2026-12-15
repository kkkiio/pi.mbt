///|
priv struct OpenTool {
  id : String
  args_text : StringBuilder
  mut announced : Bool
  mut completed : Bool
  mut last_emit_ms : UInt64
}

///|
priv struct TranslationState {
  by_content : Map[Int32, String]
  tools : Map[String, OpenTool]
}

///|
fn TranslationState::TranslationState() -> TranslationState {
  { by_content: Map([]), tools: Map([]), }
}

///|
priv struct PendingPrompt {
  id : Int32
  context : @acp.AgentContext
  params : @acp.PromptParams
  gate : @aqueue.Queue[Unit]
  mut cancelled : Bool
}

///|
priv struct AcpSession {
  id : String
  session : @agent_session.AgentSession
  close_journal : () -> Unit
  pending : Array[PendingPrompt]
  mut next_prompt_id : Int32
  mut drained : @aqueue.Queue[Unit]?
  mut active : Bool
  mut cancelled : Bool
  mut stream : DeltaStream?
  mut last_stop : @agent_loop.StopReason?
  mut last_error : String?
  mut translation : TranslationState
}

///|
fn AcpSession::AcpSession(
  id : String,
  session : @agent_session.AgentSession,
  close_journal : () -> Unit,
) -> AcpSession {
  let acp_session = AcpSession::{
    id,
    session,
    close_journal,
    pending: [],
    next_prompt_id: 1,
    drained: None,
    active: false,
    cancelled: false,
    stream: None,
    last_stop: None,
    last_error: None,
    translation: TranslationState::TranslationState(),
  }
  acp_session.session.subscribe(event => acp_session.on_event(event))
  acp_session
}

///|
async fn AcpSession::close(self : AcpSession) -> Unit {
  self.cancel_prompts()
  if self.active || !self.pending.is_empty() {
    let drained = @aqueue.Queue(kind=@aqueue.Unbounded)
    self.drained = Some(drained)
    @async.protect_from_cancel(async fn() { drained.get() })
  }
  (self.close_journal)()
}

///|
async fn AcpSession::on_event(
  self : AcpSession,
  event : @agent_session.AgentSessionEvent,
) -> Unit {
  guard self.stream is Some(stream) else { return }
  match event {
    Loop(MessageUpdate(ThinkingDelta(delta~, ..))) =>
      stream.push(delta, thought=true)
    Loop(MessageUpdate(TextDelta(delta~, ..))) =>
      stream.push(delta, thought=false)
    _ => {
      stream.flush()
      self.handle_event(stream.context, event)
    }
  }
}

///|
async fn AcpSession::handle_event(
  self : AcpSession,
  context : @acp.AgentContext,
  event : @agent_session.AgentSessionEvent,
) -> Unit {
  match event {
    @agent_session.AgentSessionEvent::Loop(event) =>
      self.handle_loop_event(context, event)
    @agent_session.AgentSessionEvent::AutoRetryStart(
      attempt~,
      max_attempts~,
      error_message~,
      ..
    ) =>
      send_update(
        context,
        self.id,
        @acp.SessionUpdate::AgentMessageChunk(
          content_chunk(
            text_block(
              "\nRetrying (attempt \{attempt}/\{max_attempts}): \{error_message}\n",
            ),
          ),
        ),
      )
    @agent_session.AgentSessionEvent::AutoRetryEnd(
      attempt~,
      success~,
      final_error~,
    ) =>
      if success {
        self.last_error = None
        send_update(
          context,
          self.id,
          @acp.SessionUpdate::AgentMessageChunk(
            content_chunk(text_block("\nRetry finished, resuming.\n")),
          ),
        )
      } else {
        let message = match final_error {
          Some(message) if !message.is_empty() =>
            "\{message} (after \{attempt} \{if attempt == 1 { "retry" } else { "retries" }})"
          _ => "retry failed"
        }
        self.last_error = Some(message)
      }
  }
}

///|
async fn AcpSession::handle_loop_event(
  self : AcpSession,
  context : @acp.AgentContext,
  event : @agent_loop.AgentEvent,
) -> Unit {
  match event {
    @agent_loop.AgentEvent::MessageUpdate(update) =>
      self.handle_generation_event(context, update)
    @agent_loop.AgentEvent::MessageEnd(
      @agent_loop.AgentMessage::Assistant(message),
    ) => self.handle_assistant_end(context, message)
    @agent_loop.AgentEvent::ToolExecutionStart(call) =>
      self.handle_tool_execution_start(context, call)
    @agent_loop.AgentEvent::ToolExecutionUpdate(call, content, details) =>
      self.handle_tool_execution_update(context, call, content, details)
    @agent_loop.AgentEvent::ToolExecutionEnd(result) =>
      self.handle_tool_execution_end(context, result)
    _ => ()
  }
}

///|
async fn AcpSession::handle_generation_event(
  self : AcpSession,
  context : @acp.AgentContext,
  event : @agent_loop.GenerationEvent,
) -> Unit {
  match event {
    @agent_loop.GenerationEvent::ToolCallStart(content_index~, partial~) =>
      self.on_tool_call_start(context, content_index, partial)
    @agent_loop.GenerationEvent::ToolCallDelta(content_index~, delta~, ..) =>
      self.on_tool_call_delta(context, content_index, delta)
    @agent_loop.GenerationEvent::ToolCallEnd(content_index~, tool_call~, ..) =>
      self.on_tool_call_end(context, content_index, tool_call)
    _ => ()
  }
}

///|
fn tool_call_at(
  partial : @agent_loop.AssistantMessage,
  index : Int32,
) -> @agent_loop.ToolCall? {
  if index >= 0 && index < partial.content.length() {
    match partial.content[index] {
      @agent_loop.AssistantMessageContent::ToolCall(call, ..) => Some(call)
      _ => None
    }
  } else {
    None
  }
}

///|
fn AcpSession::find_or_create_tool(
  self : AcpSession,
  id : String,
  name : String,
) -> OpenTool {
  match self.translation.tools.get(id) {
    Some(tool) => tool
    None => {
      let _ = name
      let tool = OpenTool::{
        id,
        args_text: StringBuilder(),
        announced: false,
        completed: false,
        last_emit_ms: 0,
      }
      self.translation.tools.set(id, tool)
      tool
    }
  }
}

///|
async fn AcpSession::on_tool_call_start(
  self : AcpSession,
  context : @acp.AgentContext,
  content_index : Int32,
  partial : @agent_loop.AssistantMessage,
) -> Unit {
  match tool_call_at(partial, content_index) {
    Some(call) => {
      let tool = self.find_or_create_tool(call.id, call.name)
      self.translation.by_content.set(content_index, call.id)
      if !tool.announced {
        tool.announced = true
        tool.last_emit_ms = @env.now()
        send_update(
          context,
          self.id,
          @acp.SessionUpdate::ToolCall(
            make_tool_call(
              call.id,
              tool_title(call.name, None),
              tool_kind(call.name),
              @acp.ToolCallStatus::Pending,
              None,
            ),
          ),
        )
      }
    }
    None => ()
  }
}

///|
async fn AcpSession::on_tool_call_delta(
  self : AcpSession,
  context : @acp.AgentContext,
  content_index : Int32,
  delta : String,
) -> Unit {
  match self.translation.by_content.get(content_index) {
    None => ()
    Some(id) =>
      match self.translation.tools.get(id) {
        None => ()
        Some(tool) => {
          tool.args_text.write_string(delta)
          let now = @env.now()
          if now >= tool.last_emit_ms + 100 {
            tool.last_emit_ms = now
            send_update(
              context,
              self.id,
              @acp.SessionUpdate::ToolCallUpdate(
                make_tool_update(
                  id,
                  Some(@acp.ToolCallStatus::Pending),
                  None,
                  None,
                  Some(parse_partial_args(tool.args_text.to_string())),
                  None,
                ),
              ),
            )
          }
        }
      }
  }
}

///|
async fn AcpSession::on_tool_call_end(
  self : AcpSession,
  context : @acp.AgentContext,
  content_index : Int32,
  call : @agent_loop.ToolCall,
) -> Unit {
  let tool = self.find_or_create_tool(call.id, call.name)
  self.translation.by_content.set(content_index, call.id)
  if !tool.announced {
    tool.announced = true
    tool.last_emit_ms = @env.now()
    send_update(
      context,
      self.id,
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
  } else {
    send_update(
      context,
      self.id,
      @acp.SessionUpdate::ToolCallUpdate(
        make_tool_update(
          call.id,
          Some(@acp.ToolCallStatus::Pending),
          Some(tool_title(call.name, Some(call.arguments))),
          None,
          Some(call.arguments),
          None,
        ),
      ),
    )
  }
}

///|
async fn AcpSession::handle_assistant_end(
  self : AcpSession,
  context : @acp.AgentContext,
  message : @agent_loop.AssistantMessage,
) -> Unit {
  self.last_stop = Some(message.stop_reason)
  match message.stop_reason {
    @agent_loop.StopReason::Error =>
      self.last_error = Some(
        message.error_message.unwrap_or("agent request failed"),
      )
    @agent_loop.StopReason::Aborted => ()
    _ => self.last_error = None
  }
  for content in message.content {
    match content {
      @agent_loop.AssistantMessageContent::ToolCall(call, ..) =>
        if !self.translation.tools.contains(call.id) {
          let tool = self.find_or_create_tool(call.id, call.name)
          if !tool.announced {
            tool.announced = true
            send_update(
              context,
              self.id,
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
        }
      _ => ()
    }
  }
}

///|
async fn AcpSession::handle_tool_execution_start(
  self : AcpSession,
  context : @acp.AgentContext,
  call : @agent_loop.ToolCall,
) -> Unit {
  let tool = self.find_or_create_tool(call.id, call.name)
  if tool.announced {
    send_update(
      context,
      self.id,
      @acp.SessionUpdate::ToolCallUpdate(
        make_tool_update(
          call.id,
          Some(@acp.ToolCallStatus::InProgress),
          Some(tool_title(call.name, Some(call.arguments))),
          None,
          Some(call.arguments),
          None,
        ),
      ),
    )
  } else {
    tool.announced = true
    send_update(
      context,
      self.id,
      @acp.SessionUpdate::ToolCall(
        make_tool_call(
          call.id,
          tool_title(call.name, Some(call.arguments)),
          tool_kind(call.name),
          @acp.ToolCallStatus::InProgress,
          Some(call.arguments),
        ),
      ),
    )
  }
}

///|
async fn AcpSession::handle_tool_execution_update(
  self : AcpSession,
  context : @acp.AgentContext,
  call : @agent_loop.ToolCall,
  content : Array[@agent_loop.InputMessageContent],
  details : @agent_loop.ToolResultDetail,
) -> Unit {
  let _ = self.find_or_create_tool(call.id, call.name)
  let contents = tool_contents(content)
  send_update(
    context,
    self.id,
    @acp.SessionUpdate::ToolCallUpdate(
      make_tool_update(
        call.id,
        Some(@acp.ToolCallStatus::InProgress),
        None,
        if contents.is_empty() {
          None
        } else {
          Some(contents)
        },
        None,
        Some(details),
      ),
    ),
  )
}

///|
fn AcpSession::remove_tool(self : AcpSession, id : String) -> Unit {
  self.translation.tools.remove(id)
  let stale : Array[Int32] = []
  for index, tool_id in self.translation.by_content {
    if tool_id == id {
      stale.push(index)
    }
  }
  for index in stale {
    self.translation.by_content.remove(index)
  }
}

///|
async fn AcpSession::handle_tool_execution_end(
  self : AcpSession,
  context : @acp.AgentContext,
  result : @agent_loop.ToolResultMessage,
) -> Unit {
  let id = result.tool_call_id
  let tool = self.find_or_create_tool(id, result.tool_name)
  tool.completed = true
  let contents = tool_contents(result.content)
  send_update(
    context,
    self.id,
    @acp.SessionUpdate::ToolCallUpdate(
      make_tool_update(
        id,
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
  self.remove_tool(id)
}

///|
async fn AcpSession::finish_prompt_updates(
  self : AcpSession,
  context : @acp.AgentContext,
) -> Unit {
  for _, tool in self.translation.tools {
    if !tool.completed && tool.announced {
      send_update(
        context,
        self.id,
        @acp.SessionUpdate::ToolCallUpdate(
          make_tool_update(
            tool.id,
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
  self.translation = TranslationState::TranslationState()
}

///|
fn prompt_content_blocks(
  blocks : Array[@acp.ContentBlock],
) -> Array[@agent_loop.InputMessageContent] {
  let content : Array[@agent_loop.InputMessageContent] = []
  for block in blocks {
    match block {
      @acp.ContentBlock::Text(text) =>
        content.push(@agent_loop.InputMessageContent::Text(text.text))
      @acp.ContentBlock::Image(image) =>
        content.push(
          @agent_loop.InputMessageContent::Image(
            data=image.data,
            mime_type=image.mime_type,
          ),
        )
      @acp.ContentBlock::ResourceLink(link) =>
        content.push(
          @agent_loop.InputMessageContent::Text("\n[Context] \{link.uri}"),
        )
      @acp.ContentBlock::Resource(resource) =>
        match resource.resource {
          @acp.EmbeddedResourceResource::Text(text) =>
            content.push(
              @agent_loop.InputMessageContent::Text(
                "\n[Embedded Context] \{text.uri}\n\{text.text}",
              ),
            )
          @acp.EmbeddedResourceResource::Blob(blob) =>
            content.push(
              @agent_loop.InputMessageContent::Text(
                "\n[Embedded Context] \{blob.uri}",
              ),
            )
        }
      @acp.ContentBlock::Audio(audio) =>
        content.push(
          @agent_loop.InputMessageContent::Text(
            "\n[Audio] (\{audio.mime_type}) not supported",
          ),
        )
    }
  }
  content
}

///|
async fn AcpSession::run_prompt(
  self : AcpSession,
  context : @acp.AgentContext,
  params : @acp.PromptParams,
) -> @acp.PromptResult {
  self.cancelled = false
  self.last_stop = None
  self.last_error = None
  self.translation = TranslationState::TranslationState()
  defer {
    self.stream = None
  }
  let message : @agent_loop.UserMessage = {
    content: prompt_content_blocks(params.prompt),
    timestamp: @env.now(),
  }
  let outcome : Result[Unit, Error] = try {
    @async.with_task_group(group => {
      let stream = DeltaStream::new(group, context, self.id)
      self.stream = Some(stream)
      defer @async.protect_from_cancel(() => stream.flush())
      self.session.prompt([message])
    })
    Ok(())
  } catch {
    err => Err(err)
  }
  self.finish_prompt_updates(context)
  match outcome {
    Err(err) => raise @acp.HandlerError::Application(message=err.to_string())
    Ok(_) => ()
  }
  if self.cancelled ||
    (match self.last_stop {
      Some(@agent_loop.StopReason::Aborted) => true
      _ => false
    }) {
    return {
      stop_reason: @acp.StopReason::Cancelled,
      meta: @acp.ProtocolNullable::Omitted,
    }
  }
  match self.last_error {
    Some(message) => raise @acp.HandlerError::Application(message~)
    None => ()
  }
  let stop_reason = match self.last_stop {
    Some(@agent_loop.StopReason::Length) => @acp.StopReason::MaxTokens
    _ => @acp.StopReason::EndTurn
  }
  { stop_reason, meta: @acp.ProtocolNullable::Omitted, }
}

///|
fn AcpSession::remove_pending(self : AcpSession, id : Int32) -> Unit {
  for index, pending in self.pending {
    if pending.id == id {
      ignore(self.pending.remove(index))
      break
    }
  }
}

///|
async fn AcpSession::queue_prompt(
  self : AcpSession,
  context : @acp.AgentContext,
  params : @acp.PromptParams,
) -> @acp.PromptResult {
  let pending = PendingPrompt::{
    id: self.next_prompt_id,
    context,
    params,
    gate: @aqueue.Queue(kind=@aqueue.Unbounded),
    cancelled: false,
  }
  self.next_prompt_id += 1
  defer (if !self.active &&
    self.pending.is_empty() &&
    self.drained is Some(drained) {
    ignore(drained.try_put(()) catch { _ => false })
  })
  self.pending.push(pending)
  while true {
    if pending.cancelled {
      self.remove_pending(pending.id)
      if !self.active && self.pending.length() > 0 {
        ignore(self.pending[0].gate.try_put(()) catch { _ => false })
      }
      return {
        stop_reason: @acp.StopReason::Cancelled,
        meta: @acp.ProtocolNullable::Omitted,
      }
    }
    if !self.active &&
      self.pending.length() > 0 &&
      self.pending[0].id == pending.id {
      ignore(self.pending.remove(0))
      break
    }
    errdefer {
      self.remove_pending(pending.id)
      if !self.active && self.pending.length() > 0 {
        ignore(self.pending[0].gate.try_put(()) catch { _ => false })
      }
    }
    pending.gate.get()
  }
  self.active = true
  defer {
    self.active = false
    if self.pending.length() > 0 {
      ignore(self.pending[0].gate.try_put(()) catch { _ => false })
    }
  }
  self.run_prompt(pending.context, pending.params)
}

///|
async fn AcpSession::cancel(
  self : AcpSession,
  context : @acp.AgentContext,
) -> Unit {
  let had_queued = self.pending.length() > 0
  self.cancel_prompts()
  if had_queued {
    send_update(
      context,
      self.id,
      @acp.SessionUpdate::AgentMessageChunk(
        content_chunk(text_block("Cleared queued prompts.")),
      ),
    )
  }
}

///|
fn AcpSession::cancel_prompts(self : AcpSession) -> Unit {
  self.cancelled = true
  self.session.abort()
  for pending in self.pending {
    pending.cancelled = true
    ignore(pending.gate.try_put(()) catch { _ => false })
  }
}
