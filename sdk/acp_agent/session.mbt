///|
priv struct OpenTool {
  id : String
  args_text : StringBuilder
  mut announced : Bool
  mut completed : Bool
  mut last_emit_ms : UInt64
  mut plan : (String, String)?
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
  context : @acp_v2.SessionContext
  content : Array[@agent_loop.InputMessageContent]
  message_id : String
  idempotency_key : String?
  mut cancelled : Bool
}

///|
/// Accumulates token usage over the model calls of one prompt, keeping fresh
/// input separate from cache reads and writes for the legacy v1 prompt total.
priv struct PromptUsageTotals {
  mut measured : Bool
  mut total : Int32
  mut fresh_input : Int32
  mut cache_read : Int32
  mut cache_write : Int32
  mut output : Int32
  mut thought : Int32?
}

///|
fn PromptUsageTotals::PromptUsageTotals() -> PromptUsageTotals {
  {
    measured: false,
    total: 0,
    fresh_input: 0,
    cache_read: 0,
    cache_write: 0,
    output: 0,
    thought: None,
  }
}

///|
fn PromptUsageTotals::reset(self : PromptUsageTotals) -> Unit {
  self.measured = false
  self.total = 0
  self.fresh_input = 0
  self.cache_read = 0
  self.cache_write = 0
  self.output = 0
  self.thought = None
}

///|
/// Adds one measured call. Calls that report no tokens at all are ignored so
/// an empty report never marks the prompt as measured.
fn PromptUsageTotals::add(
  self : PromptUsageTotals,
  usage : @agent_loop.Usage,
) -> Unit {
  let total = usage.input + usage.cache_read + usage.cache_write + usage.output
  guard total > 0 else { return }
  self.measured = true
  self.total += total
  self.fresh_input += usage.input
  self.cache_read += usage.cache_read
  self.cache_write += usage.cache_write
  self.output += usage.output
  self.thought = match (self.thought, usage.reasoning) {
    (None, None) => None
    (seen, next) => Some(seen.unwrap_or(0) + next.unwrap_or(0))
  }
}

///|
/// Returns the legacy v1 prompt total, or `None` when no call was measured.
fn PromptUsageTotals::prompt_usage(
  self : PromptUsageTotals,
) -> @acp_v2.PromptUsage? {
  if !self.measured {
    return None
  }
  Some({
    total_tokens: self.total,
    input_tokens: self.fresh_input,
    cached_read_tokens: Some(self.cache_read),
    cached_write_tokens: Some(self.cache_write),
    output_tokens: Some(self.output),
    thought_tokens: self.thought,
  })
}

///|
priv struct AcpSession {
  session : @coding_agent.CodingSession
  journal : &@agent_session.SessionJournal
  close_journal : () -> Unit
  pending : Array[PendingPrompt]
  mut next_message_seq : Int32
  mut active : Bool
  mut cancelled : Bool
  mut drained : @aqueue.Queue[Unit]?
  mut stream : DeltaStream?
  mut last_stop : @agent_loop.StopReason?
  mut last_error : String?
  mut translation : TranslationState
  plan_dir : String?
  mut thought_message_id : String?
  mut text_message_id : String?
  mut active_user_message_id : String?
  mut active_user_message_key : String?
  message_nonce : String
  idempotency : Map[String, String]
  jobs : @bgjobs.BgJobs?
  mut last_context : @acp_v2.SessionContext?
  context_window : Int32?
  prompt_usage : PromptUsageTotals
}

///|
fn AcpSession::AcpSession(
  session : @coding_agent.CodingSession,
  journal~ : &@agent_session.SessionJournal,
  close_journal : () -> Unit,
  plan_dir~ : String? = None,
  jobs~ : @bgjobs.BgJobs? = None,
  context_window~ : Int32? = None,
) -> AcpSession {
  let acp_session = AcpSession::{
    session,
    journal,
    close_journal,
    pending: [],
    next_message_seq: 0,
    active: false,
    cancelled: false,
    drained: None,
    stream: None,
    last_stop: None,
    last_error: None,
    translation: TranslationState::TranslationState(),
    plan_dir,
    thought_message_id: None,
    text_message_id: None,
    active_user_message_id: None,
    active_user_message_key: None,
    message_nonce: "\{@env.now()}-\{@random.Rand().uint64()}",
    idempotency: Map([]),
    jobs,
    last_context: None,
    context_window,
    prompt_usage: PromptUsageTotals::PromptUsageTotals(),
  }
  for entry in journal.get_entries() {
    if acp_user_message_binding(entry) is Some(binding) &&
      binding.idempotency_key is Some(key) {
      acp_session.idempotency.set(key, binding.message_id)
    }
  }
  match jobs {
    Some(jobs) =>
      jobs.set_idle_delivery(message => acp_session.deliver_job_notice(message))
    None => ()
  }
  acp_session.session.subscribe(event => acp_session.on_event(event))
  acp_session
}

///|
/// Deliver a notification that arrived while no run could accept steering:
/// queue it as a synthetic prompt and wake the run queue.
async fn AcpSession::deliver_job_notice(
  self : AcpSession,
  message : @agent_loop.UserMessage,
) -> Unit {
  guard self.last_context is Some(context) else { return }
  let message_id = self.new_message_id("msg_job")
  self.pending.push({
    context,
    content: message.content.copy(),
    message_id,
    idempotency_key: None,
    cancelled: false,
  })
  context.session_update(
    @acp_v2.SessionUpdate::UserMessage(message_id~, content=[
      text_block(
        match message.content {
          [@agent_loop.InputMessageContent::Text(text), ..] => text
          _ => ""
        },
      ),
    ]),
  )
  if !self.active {
    self.active = true
    context.spawn(async fn() { self.run_queue() })
  }
}

///|
fn AcpSession::new_message_id(self : AcpSession, prefix : String) -> String {
  self.next_message_seq += 1
  "\{prefix}-\{self.message_nonce}-\{self.next_message_seq}"
}

///|
async fn AcpSession::close(self : AcpSession) -> Unit {
  match self.jobs {
    Some(jobs) => jobs.shutdown()
    None => ()
  }
  self.cancel_prompts()
  if self.active || !self.pending.is_empty() {
    let drained = @aqueue.Queue(kind=@aqueue.Unbounded)
    self.drained = Some(drained)
    @async.protect_from_cancel(async fn() { drained.get() })
  }
  (self.close_journal)()
}

///|
async fn AcpSession::send_update(
  _self : AcpSession,
  context : @acp_v2.SessionContext,
  update : @acp_v2.SessionUpdate,
) -> Unit {
  context.session_update(update)
}

///|
fn AcpSession::ensure_thought_message_id(self : AcpSession) -> String {
  match self.thought_message_id {
    Some(id) => id
    None => {
      let id = self.new_message_id("msg_thought")
      self.thought_message_id = Some(id)
      id
    }
  }
}

///|
fn AcpSession::ensure_text_message_id(self : AcpSession) -> String {
  match self.text_message_id {
    Some(id) => id
    None => {
      let id = self.new_message_id("msg_agent")
      self.text_message_id = Some(id)
      id
    }
  }
}

///|
const ACP_USER_BINDING_TYPE = "pim-acp-user-message"

///|
priv struct AcpUserMessageBinding {
  target_entry_id : String
  message_id : String
  idempotency_key : String?
}

///|
fn acp_user_message_binding(
  entry : @agent_session.SessionEntry,
) -> AcpUserMessageBinding? {
  guard entry.content
    is @agent_session.SessionEntryContent::Custom(custom_type~, data~) &&
    custom_type == ACP_USER_BINDING_TYPE else {
    return None
  }
  guard data
    is Some(
      {
        "messageId": String(message_id),
        "targetEntryId": String(target_entry_id),
        ..
      } as fields,
    ) else {
    return None
  }
  let idempotency_key = match fields {
    { "idempotencyKey": String(key), .. } => Some(key)
    _ => None
  }
  Some({ target_entry_id, message_id, idempotency_key, })
}

///|
fn acp_user_message_bindings(
  entries : ArrayView[@agent_session.SessionEntry],
) -> Map[String, AcpUserMessageBinding] {
  let bindings = Map([])
  for entry in entries {
    if acp_user_message_binding(entry) is Some(binding) {
      bindings.set(binding.target_entry_id, binding)
    }
  }
  bindings
}

///|
async fn AcpSession::record_user_message_binding(self : AcpSession) -> Unit {
  guard self.active_user_message_id is Some(message_id) else { return }
  let entries = self.journal.get_entries()
  guard entries.length() > 0 else { return }
  let entry = entries[entries.length() - 1]
  guard entry.content
    is @agent_session.SessionEntryContent::Message(
      @agent_loop.AgentMessage::User(_),
    ) else {
    return
  }
  let fields : Map[String, Json] = {
    "messageId": Json::string(message_id),
    "targetEntryId": Json::string(entry.id),
  }
  if self.active_user_message_key is Some(key) {
    fields["idempotencyKey"] = Json::string(key)
  }
  self.active_user_message_id = None
  self.active_user_message_key = None
  @async.protect_from_cancel(() => {
    ignore(
      self.journal.append([
        {
          id: self.journal.generate_id(),
          content: @agent_session.SessionEntryContent::Custom(
            custom_type=ACP_USER_BINDING_TYPE,
            data=Some(Json::object(fields)),
          ),
        },
      ]),
    )
  })
}

///|
async fn AcpSession::on_event(
  self : AcpSession,
  event : @agent_session.AgentSessionEvent,
) -> Unit {
  guard self.stream is Some(stream) else { return }
  match event {
    Loop(MessageUpdate(ThinkingDelta(delta~, ..))) => {
      let message_id = self.ensure_thought_message_id()
      stream.push(delta, thought=true, message_id~)
    }
    Loop(MessageUpdate(TextDelta(delta~, ..))) => {
      let message_id = self.ensure_text_message_id()
      stream.push(delta, thought=false, message_id~)
    }
    Loop(MessageEnd(Assistant(_))) => {
      stream.flush()
      self.thought_message_id = None
      self.text_message_id = None
      self.handle_event(stream.context, event)
    }
    _ => {
      stream.flush()
      self.handle_event(stream.context, event)
    }
  }
}

///|
async fn AcpSession::handle_event(
  self : AcpSession,
  context : @acp_v2.SessionContext,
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
    ) => {
      let message_id = self.ensure_text_message_id()
      self.send_update(
        context,
        @acp_v2.SessionUpdate::AgentMessageChunk(
          message_id~,
          content=@acp_v2.ContentBlock::TextBlock(
            text="\nRetrying (attempt \{attempt}/\{max_attempts}): \{error_message}\n",
          ),
        ),
      )
    }
    @agent_session.AgentSessionEvent::AutoRetryEnd(
      attempt~,
      success~,
      final_error~,
    ) =>
      if success {
        self.last_error = None
        let message_id = self.ensure_text_message_id()
        self.send_update(
          context,
          @acp_v2.SessionUpdate::AgentMessageChunk(
            message_id~,
            content=@acp_v2.ContentBlock::TextBlock(
              text="\nRetry finished, resuming.\n",
            ),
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
  context : @acp_v2.SessionContext,
  event : @agent_loop.AgentEvent,
) -> Unit {
  match event {
    @agent_loop.AgentEvent::MessageUpdate(update) =>
      self.handle_generation_event(context, update)
    @agent_loop.AgentEvent::MessageEnd(@agent_loop.AgentMessage::User(_)) =>
      self.record_user_message_binding()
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
  context : @acp_v2.SessionContext,
  event : @agent_loop.GenerationEvent,
) -> Unit {
  match event {
    @agent_loop.GenerationEvent::ToolCallStart(content_index~, partial~) =>
      self.on_tool_call_start(context, content_index, partial)
    @agent_loop.GenerationEvent::ToolCallDelta(content_index~, delta~, ..) =>
      self.on_tool_call_delta(context, content_index, delta)
    @agent_loop.GenerationEvent::ToolCallEnd(content_index~, tool_call~, ..) =>
      self.on_tool_call_end(context, content_index, tool_call)
    @agent_loop.GenerationEvent::HostedToolExecutionStart(
      content_index~,
      tool_call~,
      ..
    ) => self.on_hosted_execution_start(context, content_index, tool_call)
    @agent_loop.GenerationEvent::HostedToolExecutionUpdate(
      content_index~,
      state~,
      ..
    ) => self.on_hosted_execution_update(context, content_index, state)
    @agent_loop.GenerationEvent::HostedToolExecutionEnd(result~, ..) =>
      self.on_hosted_execution_end(context, result)
    _ => ()
  }
}

///|
fn tool_call_at(
  partial : @agent_loop.GenerationMessage,
  index : Int32,
) -> @agent_loop.ToolCall? {
  if index >= 0 && index < partial.content.length() {
    match partial.content[index] {
      @agent_loop.GenerationMessageContent::ToolCall(call, ..) => Some(call)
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
        plan: None,
      }
      self.translation.tools.set(id, tool)
      tool
    }
  }
}

///|
async fn AcpSession::on_tool_call_start(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  content_index : Int32,
  partial : @agent_loop.GenerationMessage,
) -> Unit {
  match tool_call_at(partial, content_index) {
    Some(call) if !call.provider_executed => {
      let tool = self.find_or_create_tool(call.id, call.name)
      self.translation.by_content.set(content_index, call.id)
      if !tool.announced {
        tool.announced = true
        tool.last_emit_ms = @env.now()
        self.send_update(
          context,
          tool_call_update(
            call.id,
            title=@acp_v2.Patch::PatchSet(tool_title(call.name, None)),
            kind=@acp_v2.Patch::PatchSet(tool_kind(call.name)),
            status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolPending),
            content=@acp_v2.Patch::PatchOmit,
            raw_input=@acp_v2.Patch::PatchOmit,
            raw_output=@acp_v2.Patch::PatchOmit,
          ),
        )
      }
    }
    _ => ()
  }
}

///|
async fn AcpSession::on_tool_call_delta(
  self : AcpSession,
  context : @acp_v2.SessionContext,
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
            self.send_update(
              context,
              tool_call_update(
                id,
                title=@acp_v2.Patch::PatchOmit,
                kind=@acp_v2.Patch::PatchOmit,
                status=@acp_v2.Patch::PatchSet(
                  @acp_v2.ToolCallStatus::ToolPending,
                ),
                content=@acp_v2.Patch::PatchOmit,
                raw_input=@acp_v2.Patch::PatchSet(
                  parse_partial_args(tool.args_text.to_string()),
                ),
                raw_output=@acp_v2.Patch::PatchOmit,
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
  context : @acp_v2.SessionContext,
  content_index : Int32,
  call : @agent_loop.ToolCall,
) -> Unit {
  if call.provider_executed {
    return
  }
  let tool = self.find_or_create_tool(call.id, call.name)
  self.translation.by_content.set(content_index, call.id)
  if !tool.announced {
    tool.announced = true
    tool.last_emit_ms = @env.now()
    self.send_update(
      context,
      tool_call_update(
        call.id,
        title=@acp_v2.Patch::PatchSet(
          tool_title(call.name, Some(call.arguments)),
        ),
        kind=@acp_v2.Patch::PatchSet(tool_kind(call.name)),
        status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolPending),
        content=@acp_v2.Patch::PatchOmit,
        raw_input=@acp_v2.Patch::PatchSet(call.arguments),
        raw_output=@acp_v2.Patch::PatchOmit,
      ),
    )
  } else {
    self.send_update(
      context,
      tool_call_update(
        call.id,
        title=@acp_v2.Patch::PatchSet(
          tool_title(call.name, Some(call.arguments)),
        ),
        kind=@acp_v2.Patch::PatchOmit,
        status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolPending),
        content=@acp_v2.Patch::PatchOmit,
        raw_input=@acp_v2.Patch::PatchSet(call.arguments),
        raw_output=@acp_v2.Patch::PatchOmit,
      ),
    )
  }
}

///|

///|
/// Finalizes one assistant turn: records the stop reason, announces
/// client calls the stream skipped, and reconciles hosted pairs the
/// stream never completed — terminal-output-only items, or calls whose
/// done event never arrived — so live clients see what the journal will
/// replay.
async fn AcpSession::handle_assistant_end(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  message : @agent_loop.GenerationMessage,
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
  for i, content in message.content {
    match content {
      @agent_loop.GenerationMessageContent::ToolCall(call, ..) if call.provider_executed => {
        let tool = self.find_or_create_tool(call.id, call.name)
        if !tool.completed {
          if !tool.announced {
            tool.announced = true
            self.send_update(
              context,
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
          if i + 1 < message.content.length() &&
            message.content[i + 1]
            is @agent_loop.GenerationMessageContent::HostedToolResult(result) &&
            result.tool_call_id == call.id {
            self.on_hosted_execution_end(context, result)
          }
        }
      }
      @agent_loop.GenerationMessageContent::ToolCall(call, ..) if !call.provider_executed =>
        if !self.translation.tools.contains(call.id) {
          let tool = self.find_or_create_tool(call.id, call.name)
          if !tool.announced {
            tool.announced = true
            self.send_update(
              context,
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
        }
      _ => ()
    }
  }
  self.record_usage(context, message)
}

///|
/// Reports one measured model call as a `token_usage` update, and the context
/// window occupancy as a `usage_update` when the model window is known.
async fn AcpSession::record_usage(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  message : @agent_loop.GenerationMessage,
) -> Unit {
  guard message.usage is Some(usage) else { return }
  self.prompt_usage.add(usage)
  let input_tokens = usage.input + usage.cache_read + usage.cache_write
  let output_tokens = usage.output
  let total_tokens = input_tokens + output_tokens
  guard total_tokens > 0 else { return }
  let acp_usage : @acp_v2.TokenUsage = {
    total_tokens,
    input_tokens: Some(input_tokens),
    cached_read_tokens: Some(usage.cache_read),
    cached_write_tokens: Some(usage.cache_write),
    output_tokens: Some(output_tokens),
    thought_tokens: usage.reasoning,
  }
  let model = if message.model.is_empty() { None } else { Some(message.model) }
  self.send_update(
    context,
    @acp_v2.SessionUpdate::TokenUsage(usage=acp_usage, model~),
  )
  match self.context_window {
    Some(size) if size > 0 =>
      self.send_update(
        context,
        @acp_v2.SessionUpdate::UsageUpdate(used=total_tokens, size~),
      )
    _ => ()
  }
}

///|
async fn AcpSession::handle_tool_execution_start(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  call : @agent_loop.ToolCall,
) -> Unit {
  let tool = self.find_or_create_tool(call.id, call.name)
  if call.name == PLAN_TOOL_NAME {
    tool.plan = parse_plan_args(call.arguments)
  }
  if tool.announced {
    self.send_update(
      context,
      tool_call_update(
        call.id,
        title=@acp_v2.Patch::PatchSet(
          tool_title(call.name, Some(call.arguments)),
        ),
        kind=@acp_v2.Patch::PatchOmit,
        status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolInProgress),
        content=@acp_v2.Patch::PatchOmit,
        raw_input=@acp_v2.Patch::PatchSet(call.arguments),
        raw_output=@acp_v2.Patch::PatchOmit,
      ),
    )
  } else {
    tool.announced = true
    self.send_update(
      context,
      tool_call_update(
        call.id,
        title=@acp_v2.Patch::PatchSet(
          tool_title(call.name, Some(call.arguments)),
        ),
        kind=@acp_v2.Patch::PatchSet(tool_kind(call.name)),
        status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolInProgress),
        content=@acp_v2.Patch::PatchOmit,
        raw_input=@acp_v2.Patch::PatchSet(call.arguments),
        raw_output=@acp_v2.Patch::PatchOmit,
      ),
    )
  }
}

///|
async fn AcpSession::handle_tool_execution_update(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  call : @agent_loop.ToolCall,
  content : Array[@agent_loop.InputMessageContent],
  details : @agent_loop.ToolResultDetail,
) -> Unit {
  let _ = self.find_or_create_tool(call.id, call.name)
  let contents = tool_contents(content)
  self.send_update(
    context,
    tool_call_update(
      call.id,
      title=@acp_v2.Patch::PatchOmit,
      kind=@acp_v2.Patch::PatchOmit,
      status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolInProgress),
      content=if contents.is_empty() {
        @acp_v2.Patch::PatchOmit
      } else {
        @acp_v2.Patch::PatchSet(contents)
      },
      raw_input=@acp_v2.Patch::PatchOmit,
      raw_output=@acp_v2.Patch::PatchSet(details),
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
  context : @acp_v2.SessionContext,
  result : @agent_loop.ToolResultMessage,
) -> Unit {
  let id = result.tool_call_id
  let tool = self.find_or_create_tool(id, result.tool_name)
  tool.completed = true
  let plan = tool.plan
  tool.plan = None
  let contents = tool_contents(result.content)
  self.send_update(
    context,
    tool_call_update(
      id,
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
  if plan is Some((title, content)) && !result.is_error {
    self.send_update(
      context,
      plan_session_update(self.plan_dir, title, content),
    )
  }
  self.remove_tool(id)
}

///|
async fn AcpSession::finish_prompt_updates(
  self : AcpSession,
  context : @acp_v2.SessionContext,
) -> Unit {
  for _, tool in self.translation.tools {
    if !tool.completed && tool.announced {
      self.send_update(
        context,
        tool_call_update(
          tool.id,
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
  self.translation = TranslationState::TranslationState()
}

///|
async fn AcpSession::submit_prompt(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  params : @acp_v2.PromptParams,
) -> @acp_v2.PromptResult {
  match params.idempotency_key {
    Some(key) =>
      match self.idempotency.get(key) {
        Some(message_id) => {
          context.complete_end_turn()
          return { message_id, }
        }
        None => ()
      }
    None => ()
  }
  let message_id = self.new_message_id("msg_user")
  match params.idempotency_key {
    Some(key) => self.idempotency.set(key, message_id)
    None => ()
  }
  let pending = PendingPrompt::{
    context,
    content: content_blocks_from_prompt(params.prompt),
    message_id,
    idempotency_key: params.idempotency_key,
    cancelled: false,
  }
  match self.jobs {
    Some(jobs) => {
      ignore(jobs.bind(context.task_group()))
      self.last_context = Some(context)
      jobs.poke_user_input()
    }
    None => ()
  }
  self.pending.push(pending)
  context.session_update(
    @acp_v2.SessionUpdate::UserMessage(message_id~, content=params.prompt),
  )
  if !self.active {
    self.active = true
    context.spawn(async fn() { self.run_queue() })
  }
  { message_id, }
}

///|
async fn AcpSession::run_queue(self : AcpSession) -> Unit {
  while self.pending.length() > 0 {
    let pending = self.pending[0]
    ignore(self.pending.remove(0))
    if pending.cancelled {
      pending.context.complete_cancelled()
      continue
    }
    let context = pending.context
    self.cancelled = false
    self.last_stop = None
    self.last_error = None
    self.translation = TranslationState::TranslationState()
    self.thought_message_id = None
    self.text_message_id = None
    self.prompt_usage.reset()
    context.set_prompt_usage(None)
    context.session_update(
      @acp_v2.SessionUpdate::StateUpdate(
        state=@acp_v2.SessionState::StateRunning,
        stop_reason=None,
        error=None,
      ),
    )
    if self.cancelled {
      context.session_update(
        @acp_v2.SessionUpdate::StateUpdate(
          state=@acp_v2.SessionState::StateIdle,
          stop_reason=Some(@acp_v2.StopReason::StopCancelled),
          error=None,
        ),
      )
      continue
    }
    let message : @agent_loop.UserMessage = {
      content: pending.content,
      timestamp: @env.now(),
    }
    self.active_user_message_id = Some(pending.message_id)
    self.active_user_message_key = pending.idempotency_key
    let outcome : Result[Unit, Error] = try {
      @async.with_task_group(group => {
        let stream = DeltaStream::new(group, context)
        self.stream = Some(stream)
        defer @async.protect_from_cancel(() => stream.flush())
        self.session.prompt([message])
      })
      Ok(())
    } catch {
      err => Err(err)
    }
    self.stream = None
    self.active_user_message_id = None
    self.active_user_message_key = None
    self.finish_prompt_updates(context)
    match outcome {
      Err(err) => self.last_error = Some(err.to_string())
      Ok(_) => ()
    }
    let (stop_reason, error_info) = if self.cancelled ||
      (match self.last_stop {
        Some(@agent_loop.StopReason::Aborted) => true
        _ => false
      }) {
      (@acp_v2.StopReason::StopCancelled, None)
    } else {
      match self.last_error {
        Some(message) =>
          (
            @acp_v2.StopReason::StopError,
            Some(@acp_v2.ErrorInfo::{ code: -32603, message, }),
          )
        None =>
          match self.last_stop {
            Some(@agent_loop.StopReason::Length) =>
              (@acp_v2.StopReason::StopMaxTokens, None)
            _ => (@acp_v2.StopReason::StopEndTurn, None)
          }
      }
    }
    context.set_prompt_usage(self.prompt_usage.prompt_usage())
    context.session_update(
      @acp_v2.SessionUpdate::StateUpdate(
        state=@acp_v2.SessionState::StateIdle,
        stop_reason=Some(stop_reason),
        error=error_info,
      ),
    )
  }
  self.active = false
  match self.drained {
    Some(drained) => ignore(drained.try_put(()) catch { _ => false })
    None => ()
  }
}

///|
fn AcpSession::cancel_prompts(self : AcpSession) -> Unit {
  self.cancelled = true
  self.session.abort()
  for pending in self.pending {
    pending.cancelled = true
  }
}

///|
fn AcpSession::cancel(
  self : AcpSession,
  _context : @acp_v2.SessionContext,
) -> Unit {
  self.cancel_prompts()
}
