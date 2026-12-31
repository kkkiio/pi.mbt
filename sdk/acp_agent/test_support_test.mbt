///|
/// One endpoint of an in-memory JSON-RPC link.
priv struct TestTransport {
  inbound : @async.Queue[Json]
  outbound : @async.Queue[Json]
}

///|
impl @jsonrpc.Transport for TestTransport with fn send(self, message) {
  self.outbound.put(message)
}

///|
impl @jsonrpc.Transport for TestTransport with fn recv(self) {
  Some(self.inbound.get()) catch {
    _ => None
  }
}

///|
impl @jsonrpc.Transport for TestTransport with fn close(self) {
  self.inbound.close()
  self.outbound.close()
}

///|
/// Client and server endpoints of one in-memory link.
fn transport_pair() -> (TestTransport, TestTransport) {
  let to_server : @aqueue.Queue[Json] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let to_client : @aqueue.Queue[Json] = @aqueue.Queue(kind=@aqueue.Unbounded)
  (
    { inbound: to_client, outbound: to_server, },
    { inbound: to_server, outbound: to_client, },
  )
}

///|
/// One-shot async gate: wait blocks until release.
priv struct Gate {
  mut open : Bool
  cond : @async.Cond
}

///|
fn Gate::Gate() -> Gate {
  { open: false, cond: @async.Cond(), }
}

///|
fn Gate::release(self : Gate) -> Unit {
  self.open = true
  self.cond.broadcast()
}

///|
async fn Gate::wait(self : Gate) -> Unit {
  while !self.open {
    self.cond.wait()
  }
}

///|
/// One scripted model reply with optional pause points.
priv struct Reply {
  message : @agent_loop.GenerationMessage
  deltas : Array[String]
  before : Gate?
  pause_after_delta : (Int32, Gate)?
  after : Gate?
}

///|
fn Reply::Reply(
  message : @agent_loop.GenerationMessage,
  deltas~ : Array[String] = [],
  before? : Gate,
  pause_after_delta? : (Int32, Gate),
  after? : Gate,
) -> Reply {
  { message, deltas, before, pause_after_delta, after, }
}

///|
fn usage_of(
  fresh_input : Int32,
  output : Int32,
  cache_read : Int32,
  cache_write : Int32,
  reasoning : Int32,
) -> @agent_loop.Usage {
  {
    input: fresh_input,
    output,
    cache_read,
    cache_write,
    cache_write_1h: None,
    reasoning: Some(reasoning),
    total_tokens: fresh_input + cache_read + cache_write + output,
    cost: {
      input: 0.0,
      output: 0.0,
      cache_read: 0.0,
      cache_write: 0.0,
      total: 0.0,
    },
  }
}

///|
fn generation_message(
  content : Array[@agent_loop.GenerationMessageContent],
  stop_reason~ : @agent_loop.StopReason = @agent_loop.StopReason::Stop,
  usage? : @agent_loop.Usage,
  model~ : String = "faux-1",
) -> @agent_loop.GenerationMessage {
  {
    content,
    api: "faux",
    provider: "faux",
    model,
    stop_reason,
    error_message: None,
    usage,
    timestamp: 0,
  }
}

///|
fn text_content(text : String) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::Text(text, signature={})
}

///|
fn tool_call_content(
  id : String,
  name : String,
  arguments : Json,
  provider_executed~ : Bool = false,
) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::ToolCall(
    { id, name, arguments, provider_executed, },
    signature={},
  )
}

///|
fn hosted_result_content(
  tool_call_id : String,
  tool_name : String,
  result : Json,
) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::HostedToolResult({
    tool_call_id,
    tool_name,
    result,
  })
}

///|
fn reply_text(
  text : String,
  usage? : @agent_loop.Usage,
  model~ : String = "faux-1",
  deltas~ : Array[String] = [],
  before? : Gate,
  pause_after_delta? : (Int32, Gate),
  after? : Gate,
) -> Reply {
  Reply::Reply(
    generation_message([text_content(text)], usage?, model~),
    deltas~,
    before?,
    pause_after_delta?,
    after?,
  )
}

///|
fn reply_tool(
  id : String,
  name : String,
  arguments : Json,
  usage? : @agent_loop.Usage,
  model~ : String = "faux-1",
) -> Reply {
  Reply::Reply(
    generation_message(
      [tool_call_content(id, name, arguments)],
      stop_reason=@agent_loop.StopReason::ToolUse,
      usage?,
      model~,
    ),
  )
}

///|
priv struct ScriptedLLM {
  replies : Array[Reply]
  mut cursor : Int32
  context_window : Int32?
}

///|
fn ScriptedLLM::new(
  replies : Array[Reply],
  context_window? : Int32,
) -> ScriptedLLM {
  { replies, cursor: 0, context_window, }
}

///|
impl @agent_loop.LLM for ScriptedLLM with fn model_info(self : ScriptedLLM) -> @agent_loop.ModelInfo {
  match self.context_window {
    Some(window) => @agent_loop.ModelInfo::ModelInfo(context_window=window)
    None => @agent_loop.ModelInfo::ModelInfo()
  }
}

///|
impl @agent_loop.LLM for ScriptedLLM with fn generate(
  self : ScriptedLLM,
  _ctx : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  guard self.cursor < self.replies.length() else {
    fail("ScriptedLLM: no scripted reply left for call #\{self.cursor + 1}")
  }
  let reply = self.replies[self.cursor]
  self.cursor += 1
  emit_reply(reply, sink)
}

///|
/// An LLM that builds each reply from the call context.
priv struct FnLLM {
  respond : (@agent_loop.Context) -> Reply
  context_window : Int32?
}

///|
fn FnLLM::new(
  respond : (@agent_loop.Context) -> Reply,
  context_window? : Int32,
) -> FnLLM {
  { respond, context_window, }
}

///|
impl @agent_loop.LLM for FnLLM with fn model_info(self : FnLLM) -> @agent_loop.ModelInfo {
  match self.context_window {
    Some(window) => @agent_loop.ModelInfo::ModelInfo(context_window=window)
    None => @agent_loop.ModelInfo::ModelInfo()
  }
}

///|
impl @agent_loop.LLM for FnLLM with fn generate(
  self : FnLLM,
  ctx : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  let reply = (self.respond)(ctx)
  emit_reply(reply, sink)
}

///|
/// Emits the generation events for one scripted reply.
async fn emit_reply(
  reply : Reply,
  sink : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  match reply.before {
    Some(gate) => gate.wait()
    None => ()
  }
  let scripted = reply.message
  let acc : Array[@agent_loop.GenerationMessageContent] = []
  let snapshot = fn(
    stop_reason : @agent_loop.StopReason,
  ) -> @agent_loop.GenerationMessage {
    {
      content: acc.copy(),
      api: "faux",
      provider: "faux",
      model: scripted.model,
      stop_reason,
      error_message: None,
      usage: None,
      timestamp: 0,
    }
  }
  sink(
    @agent_loop.GenerationEvent::Start(
      partial=snapshot(@agent_loop.StopReason::Pending),
    ),
  )
  let mut index = 0
  let mut delta_cursor = 0
  for block in scripted.content {
    match block {
      @agent_loop.GenerationMessageContent::Text(text, signature~) => {
        acc.push(@agent_loop.GenerationMessageContent::Text("", signature={}))
        sink(
          @agent_loop.GenerationEvent::TextStart(
            content_index=index,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
        let chunks : Array[String] = if reply.deltas.is_empty() {
          [text]
        } else {
          reply.deltas
        }
        let mut so_far = ""
        for piece in chunks {
          so_far += piece
          acc[index] = @agent_loop.GenerationMessageContent::Text(so_far, signature={})
          sink(
            @agent_loop.GenerationEvent::TextDelta(
              content_index=index,
              delta=piece,
              partial=snapshot(@agent_loop.StopReason::Pending),
            ),
          )
          match reply.pause_after_delta {
            Some((at, gate)) if at == delta_cursor => gate.wait()
            _ => ()
          }
          delta_cursor += 1
        }
        acc[index] = @agent_loop.GenerationMessageContent::Text(
          text,
          signature~,
        )
        sink(
          @agent_loop.GenerationEvent::TextEnd(
            content_index=index,
            content=text,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
      }
      @agent_loop.GenerationMessageContent::Thinking(text, signature~) => {
        acc.push(
          @agent_loop.GenerationMessageContent::Thinking("", signature={}),
        )
        sink(
          @agent_loop.GenerationEvent::ThinkingStart(
            content_index=index,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
        acc[index] = @agent_loop.GenerationMessageContent::Thinking(
          text,
          signature~,
        )
        sink(
          @agent_loop.GenerationEvent::ThinkingDelta(
            content_index=index,
            delta=text,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
        sink(
          @agent_loop.GenerationEvent::ThinkingEnd(
            content_index=index,
            content=text,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
      }
      @agent_loop.GenerationMessageContent::ToolCall(call, signature~) => {
        acc.push(
          @agent_loop.GenerationMessageContent::ToolCall(
            {
              id: call.id,
              name: call.name,
              arguments: {},
              provider_executed: call.provider_executed,
            },
            signature={},
          ),
        )
        sink(
          @agent_loop.GenerationEvent::ToolCallStart(
            content_index=index,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
        if call.provider_executed {
          sink(
            @agent_loop.GenerationEvent::HostedToolExecutionStart(
              content_index=index,
              tool_call=call,
              partial=snapshot(@agent_loop.StopReason::Pending),
            ),
          )
          sink(
            @agent_loop.GenerationEvent::HostedToolExecutionUpdate(
              content_index=index,
              state=Json("searching"),
              partial=snapshot(@agent_loop.StopReason::Pending),
            ),
          )
        } else {
          sink(
            @agent_loop.GenerationEvent::ToolCallDelta(
              content_index=index,
              delta=call.arguments.stringify(),
              partial=snapshot(@agent_loop.StopReason::Pending),
            ),
          )
        }
        acc[index] = @agent_loop.GenerationMessageContent::ToolCall(
          call,
          signature~,
        )
        sink(
          @agent_loop.GenerationEvent::ToolCallEnd(
            content_index=index,
            tool_call=call,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
      }
      @agent_loop.GenerationMessageContent::HostedToolResult(result) => {
        acc.push(block)
        sink(
          @agent_loop.GenerationEvent::HostedToolExecutionEnd(
            content_index=index,
            result~,
            partial=snapshot(@agent_loop.StopReason::Pending),
          ),
        )
      }
    }
    index += 1
  }
  match reply.after {
    Some(gate) => gate.wait()
    None => ()
  }
  scripted
}

///|
/// JSON text of all messages in the request context.
fn transcript_text(ctx : @agent_loop.Context) -> String {
  let buf = StringBuilder()
  for message in ctx.messages {
    buf.write_string(message.to_json().stringify())
  }
  buf.to_string()
}

///|
/// Text of the last user message in the request context.
fn last_user_text(ctx : @agent_loop.Context) -> String {
  let mut found = ""
  for message in ctx.messages {
    match message {
      @agent_loop.AgentMessage::User(user) => {
        let buf = StringBuilder()
        for content in user.content {
          match content {
            @agent_loop.InputMessageContent::Text(text) =>
              buf.write_string(text)
            _ => ()
          }
        }
        found = buf.to_string()
      }
      _ => ()
    }
  }
  found
}

///|
/// Names of the tools declared to the model in this request.
fn context_tool_names(ctx : @agent_loop.Context) -> Array[String] {
  let out : Array[String] = []
  for tool in ctx.tools {
    out.push(tool.name)
  }
  out
}

///|
/// A running in-process ACP agent server plus its client.
priv struct AcpTestClient {
  client : @jsonrpc.Client
  notifications : Array[Json]
}

///|
fn start_acp_test(
  group : @async.TaskGroup,
  config : @acp_agent.AcpConfig,
) -> AcpTestClient {
  let (client_transport, server_transport) = transport_pair()
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    @acp_agent.serve(config, transport=server_transport)
  })
  let client = @jsonrpc.Client(client_transport)
  let notifications : Array[Json] = []
  client.set_notification_handler((method_name, params) => {
    notifications.push({ "method": method_name, "params": params })
  })
  group.spawn_bg(no_wait=true, allow_failure=true, () => client.run_writer())
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    client.run_message_pump()
  })
  { client, notifications, }
}

///|
async fn AcpTestClient::request(
  self : AcpTestClient,
  method_name : String,
  params : Json,
) -> Json {
  self.client.request(method_=method_name, params~)
}

///|
async fn AcpTestClient::notify(
  self : AcpTestClient,
  method_name : String,
  params : Json,
) -> Unit {
  self.client.notify(method_=method_name, params~)
}

///|
fn AcpTestClient::updates(
  self : AcpTestClient,
  session_id : String,
) -> Array[Json] {
  let out : Array[Json] = []
  for notification in self.notifications {
    if notification
      is {
        "method": "session/update",
        "params": { "sessionId": String(sid), "update": update, .. },
        ..
      } &&
      sid == session_id {
      out.push(update)
    }
  }
  out
}

///|
async fn AcpTestClient::initialize_v2(self : AcpTestClient) -> Json {
  self.request("initialize", {
    "protocolVersion": 2,
    "info": { "name": "zed", "title": "Zed", "version": "1.0" },
    "capabilities": {},
  })
}

///|
async fn AcpTestClient::initialize_v1(
  self : AcpTestClient,
  client_capabilities~ : Json = {},
) -> Json {
  self.request("initialize", {
    "protocolVersion": 1,
    "clientCapabilities": client_capabilities,
    "clientInfo": { "name": "zed", "version": "1.0" },
  })
}

///|
async fn AcpTestClient::new_session(
  self : AcpTestClient,
  cwd : String,
) -> String {
  let result = self.request("session/new", { "cwd": cwd, "mcpServers": [] })
  match result {
    { "sessionId": String(id), .. } => id
    _ => fail("session/new returned no sessionId: " + result.stringify())
  }
}

///|
async fn AcpTestClient::prompt(
  self : AcpTestClient,
  session_id : String,
  text : String,
) -> Json {
  self.request("session/prompt", {
    "sessionId": session_id,
    "prompt": [{ "type": "text", "text": text }],
  })
}

///|
/// Polls predicate every 10 ms until it holds or timeout_ms elapses.
async fn wait_until(
  predicate : () -> Bool,
  label : String,
  timeout_ms~ : Int32 = 5000,
) -> Unit {
  let deadline = @async.now() + timeout_ms.to_int64()
  while @async.now() < deadline {
    if predicate() {
      return
    }
    @async.sleep(10)
  }
  fail("timed out waiting for: " + label)
}

///|
fn json_get(value : Json, key : String) -> Json raise {
  match value {
    Object(fields) =>
      match fields.get(key) {
        Some(found) => found
        None => fail("missing key " + key + " in " + value.stringify())
      }
    _ => fail("expected object, got " + value.stringify())
  }
}

///|
fn json_str(value : Json, key : String) -> String raise {
  match json_get(value, key) {
    String(text) => text
    other => fail("expected string " + key + ": " + other.stringify())
  }
}

///|
fn json_has(value : Json, key : String) -> Bool {
  match value {
    Object(fields) =>
      match fields.get(key) {
        Some(_) => true
        None => false
      }
    _ => false
  }
}

///|
fn json_array_get(value : Json, index : Int32) -> Json raise {
  match value {
    Array(items) =>
      if index >= 0 && index < items.length() {
        items[index]
      } else {
        fail("index out of range: " + index.to_string())
      }
    _ => fail("expected array, got " + value.stringify())
  }
}

///|
fn json_array_length(value : Json) -> Int32 raise {
  match value {
    Array(items) => items.length()
    _ => fail("expected array, got " + value.stringify())
  }
}

///|
fn parse_jsonl(text : String) -> Array[Json] raise {
  let out : Array[Json] = []
  for line in text.split("\n") {
    let trimmed = line.trim()
    if !trimmed.is_empty() {
      out.push(@json.parse(trimmed))
    }
  }
  out
}

///|
fn update_is(update : Json, kind : String) -> Bool {
  match update {
    { "sessionUpdate": String(k), .. } => k == kind
    _ => false
  }
}

///|
fn updates_of(updates : Array[Json], kind : String) -> Array[Json] {
  let out : Array[Json] = []
  for update in updates {
    if update_is(update, kind) {
      out.push(update)
    }
  }
  out
}

///|
fn is_idle_update(update : Json) -> Bool {
  match update {
    { "sessionUpdate": "state_update", "state": "idle", .. } => true
    _ => false
  }
}

///|
fn idle_count(updates : Array[Json]) -> Int32 {
  let mut count = 0
  for update in updates {
    if is_idle_update(update) {
      count += 1
    }
  }
  count
}

///|
async fn AcpTestClient::wait_idle(
  self : AcpTestClient,
  session_id : String,
  count~ : Int32 = 1,
) -> Unit {
  wait_until(
    () => idle_count(self.updates(session_id)) >= count,
    "idle state update",
  )
}

///|
fn first_idle(updates : Array[Json]) -> Json raise {
  for update in updates {
    if is_idle_update(update) {
      return update
    }
  }
  fail("no idle state update")
}

///|
fn has_state(updates : Array[Json], state : String) -> Bool {
  for update in updates {
    if update is { "sessionUpdate": "state_update", "state": String(found), .. } &&
      found == state {
      return true
    }
  }
  false
}

///|
fn has_idle_with_stop(updates : Array[Json], stop : String) -> Bool {
  for update in updates {
    if update
      is {
        "sessionUpdate": "state_update",
        "state": "idle",
        "stopReason": String(found),
        ..
      } &&
      found == stop {
      return true
    }
  }
  false
}

///|
fn agent_text(updates : Array[Json]) -> String {
  let buf = StringBuilder()
  for update in updates {
    if update
      is {
        "sessionUpdate": "agent_message_chunk",
        "content": { "text": String(text), .. },
        ..
      } {
      buf.write_string(text)
    }
  }
  buf.to_string()
}

///|
fn user_message_texts(updates : Array[Json]) -> Array[String] {
  let out : Array[String] = []
  for update in updates {
    if update
      is { "sessionUpdate": "user_message", "content": Array(parts), .. } {
      let buf = StringBuilder()
      for part in parts {
        if part is { "text": String(text), .. } {
          buf.write_string(text)
        }
      }
      out.push(buf.to_string())
    }
  }
  out
}

///|
fn has_status(updates : Array[Json], status : String) -> Bool {
  for update in updates {
    if update is { "status": String(found), .. } && found == status {
      return true
    }
  }
  false
}

///|
fn has_completed_content(updates : Array[Json], text : String) -> Bool {
  for update in updates {
    if update is { "status": "completed", "content": content, .. } &&
      content.stringify().contains(text) {
      return true
    }
  }
  false
}

///|
fn completed_tool_ids(updates : Array[Json]) -> Array[String] {
  let out : Array[String] = []
  for update in updates {
    if update
      is {
        "sessionUpdate": "tool_call_update",
        "status": "completed",
        "toolCallId": String(id),
        ..
      } {
      out.push(id)
    }
  }
  out
}

///|
fn completed_raw_output_is(updates : Array[Json], kind : String) -> Bool {
  for update in updates {
    if update
      is { "sessionUpdate": "tool_call_update", "status": "completed", .. } {
      guard update is { "rawOutput": { "type": String(found), .. }, .. } &&
        found == kind else {
        return false
      }
    }
  }
  true
}

///|
fn completed_ids_include(updates : Array[Json], ids : Array[String]) -> Bool {
  let completed = completed_tool_ids(updates)
  for id in ids {
    let mut found = false
    for candidate in completed {
      if candidate == id {
        found = true
      }
    }
    if !found {
      return false
    }
  }
  true
}

///|
/// Builds an ACP config whose LLM factory always returns llm.
fn test_config(
  llm : &@agent_loop.LLM,
  session_dir~ : String? = None,
  session_dirs~ : Array[String] = [],
  active_tools~ : ArrayView[String] = ["bash"],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
  prompt_image~ : Bool = true,
  bash_background_after_s~ : Int32 = 300,
  append_system_prompt~ : String? = None,
) -> @acp_agent.AcpConfig {
  let dir = session_dir
  let dirs = session_dirs
  @acp_agent.AcpConfig::AcpConfig(
    llm_factory=fn(_session_id) { llm },
    session_dir=fn(_cwd) { dir },
    session_dirs=fn() { dirs },
    active_tools~,
    hosted_tools~,
    tools=[],
    version="test",
    prompt_image~,
    global_agents_path=None,
    bash_background_after_s~,
    append_system_prompt~,
  )
}

///|
/// Removes a temporary directory, ignoring errors.
fn remove_temp_dir(dir : String) -> Unit {
  @xfs.remove_dir(dir) catch {
    _ => ()
  }
}
