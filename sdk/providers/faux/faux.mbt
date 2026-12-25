///|
/// Scripted stand-in LLM provider that replays enqueued `GenerationMessage`s as streaming events.
pub struct FauxLLM {
  api : String
  provider : String
  model : String
  mut responses : Array[@agent_loop.GenerationMessage]
  mut cursor : Int32
  /// Delay between streamed chunks in milliseconds (`0` disables pacing).
  chunk_delay_ms : Int32
  /// Maximum UTF-16 code units per streamed chunk (at least `1`).
  chunk_size : Int32
  context_window : Int32?
}

///|
pub fn FauxLLM::FauxLLM(
  api~ : String = "faux",
  provider~ : String = "faux",
  model~ : String = "faux-1",
  chunk_delay_ms~ : Int32 = 0,
  chunk_size~ : Int32 = 16,
  context_window~ : Int32? = None,
) -> FauxLLM {
  let size = if chunk_size <= 0 { 1 } else { chunk_size }
  FauxLLM::{
    api,
    provider,
    model,
    responses: [],
    cursor: 0,
    chunk_delay_ms,
    chunk_size: size,
    context_window,
  }
}

///|
/// Replace the scripted queue and rewind to its start.
pub fn FauxLLM::set_responses(
  self : FauxLLM,
  responses : ArrayView[@agent_loop.GenerationMessage],
) -> Unit {
  self.responses = responses.to_owned()
  self.cursor = 0
}

///|
/// Append to the scripted queue without rewinding.
pub fn FauxLLM::append_responses(
  self : FauxLLM,
  responses : ArrayView[@agent_loop.GenerationMessage],
) -> Unit {
  for response in responses {
    self.responses.push(response)
  }
}

///|
/// How many scripted responses have not been consumed yet.
pub fn FauxLLM::pending_responses(self : FauxLLM) -> Int32 {
  self.responses.length() - self.cursor
}

///|
/// A text block for use inside `faux_message`.
pub fn faux_text(text : String) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::Text(text, signature={})
}

///|
/// A thinking block for use inside `faux_message`.
pub fn faux_thinking(text : String) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::Thinking(text, signature={})
}

///|
/// Monotonic default tool-call ids so a batch of `faux_tool_call`s stays
/// addressable without the test threading an id through.
let faux_call_seq : Ref[Int32] = Ref(0)

///|
/// A tool-call block for use inside `faux_message`.
pub fn faux_tool_call(
  name : String,
  arguments : Json,
  id? : String,
) -> @agent_loop.GenerationMessageContent {
  let id = match id {
    Some(id) => id
    None => {
      faux_call_seq.val += 1
      "call-\{faux_call_seq.val}"
    }
  }
  @agent_loop.GenerationMessageContent::ToolCall(
    { id, name, arguments, provider_executed: false, },
    signature={},
  )
}

///|
/// A hosted-tool call block for use inside `faux_message`: replays as whole
/// `ToolCallStart`/`ToolCallEnd` events with no argument deltas.
pub fn faux_hosted_call(
  name : String,
  arguments : Json,
  id : String,
) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::ToolCall(
    { id, name, arguments, provider_executed: true, },
    signature={},
  )
}

///|
/// A hosted-tool result block for use inside `faux_message`, placed right
/// after the matching `faux_hosted_call`; replays as one
/// `HostedToolExecutionEnd` event.
pub fn faux_hosted_result(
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
/// A terminal assistant message for `set_responses`.
pub fn faux_message(
  content : Array[@agent_loop.GenerationMessageContent],
  stop_reason~ : @agent_loop.StopReason = @agent_loop.StopReason::Stop,
  error_message~ : String? = None,
  api~ : String = "faux",
  provider~ : String = "faux",
  model~ : String = "faux-1",
  timestamp~ : UInt64 = 0,
) -> @agent_loop.GenerationMessage {
  {
    content,
    api,
    provider,
    model,
    stop_reason,
    error_message,
    usage: None,
    timestamp,
  }
}

///|
/// Split `text` into chunks of at most `size` UTF-16 code units. Text always
/// yields at least one (possibly empty) chunk so a block still emits
/// start/delta/end.
fn split_chunks(text : String, size : Int32) -> Array[String] {
  let chunks : Array[String] = []
  let total = text.length()
  let mut index = 0
  while index < total {
    let end = if index + size < total { index + size } else { total }
    chunks.push(text[index:end].to_owned())
    index = end
  }
  if chunks.length() == 0 {
    chunks.push("")
  }
  chunks
}

///|
async fn FauxLLM::pace(self : FauxLLM) -> Unit {
  if self.chunk_delay_ms > 0 {
    @async.sleep(self.chunk_delay_ms)
  }
}

///|
/// Snapshot the in-flight message; `content` is copied so later mutation of the
/// accumulator cannot rewrite an already-emitted partial.
fn FauxLLM::snapshot(
  self : FauxLLM,
  content : Array[@agent_loop.GenerationMessageContent],
  stop_reason : @agent_loop.StopReason,
  error_message? : String,
) -> @agent_loop.GenerationMessage {
  {
    content: content.map(block => block),
    api: self.api,
    provider: self.provider,
    model: self.model,
    stop_reason,
    error_message,
    usage: None,
    timestamp: 0,
  }
}

///|
pub extend FauxLLM with @agent_loop.LLM::{generate, model_info}

///|
/// Reports the configured context window, or unknown when the fixture did not set one.
pub impl @agent_loop.LLM for FauxLLM with fn model_info(self : FauxLLM) -> @agent_loop.ModelInfo {
  match self.context_window {
    Some(window) => @agent_loop.ModelInfo::ModelInfo(context_window=window)
    None => @agent_loop.ModelInfo::ModelInfo()
  }
}

///|
pub impl @agent_loop.LLM for FauxLLM with fn generate(
  self : FauxLLM,
  _ctx : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  guard self.cursor < self.responses.length() else {
    fail(
      "FauxLLM: no scripted response left for generate call #\{self.cursor + 1}",
    )
  }
  @async.pause()
  let scripted = self.responses[self.cursor]
  self.cursor += 1
  let acc : Array[@agent_loop.GenerationMessageContent] = []
  sink(
    @agent_loop.GenerationEvent::Start(
      partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
    ),
  )
  let mut index = 0
  for block in scripted.content {
    match block {
      @agent_loop.GenerationMessageContent::Text(text, signature~) => {
        acc.push(@agent_loop.GenerationMessageContent::Text("", signature={}))
        sink(
          @agent_loop.GenerationEvent::TextStart(
            content_index=index,
            partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
          ),
        )
        let mut so_far = ""
        for piece in split_chunks(text, self.chunk_size) {
          self.pace()
          @async.pause()
          so_far += piece
          acc[index] = @agent_loop.GenerationMessageContent::Text(so_far, signature={})
          sink(
            @agent_loop.GenerationEvent::TextDelta(
              content_index=index,
              delta=piece,
              partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
            ),
          )
        }
        acc[index] = @agent_loop.GenerationMessageContent::Text(
          text,
          signature~,
        )
        sink(
          @agent_loop.GenerationEvent::TextEnd(
            content_index=index,
            content=text,
            partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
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
            partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
          ),
        )
        let mut so_far = ""
        for piece in split_chunks(text, self.chunk_size) {
          self.pace()
          @async.pause()
          so_far += piece
          acc[index] = @agent_loop.GenerationMessageContent::Thinking(so_far, signature={})
          sink(
            @agent_loop.GenerationEvent::ThinkingDelta(
              content_index=index,
              delta=piece,
              partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
            ),
          )
        }
        acc[index] = @agent_loop.GenerationMessageContent::Thinking(
          text,
          signature~,
        )
        sink(
          @agent_loop.GenerationEvent::ThinkingEnd(
            content_index=index,
            content=text,
            partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
          ),
        )
      }
      @agent_loop.GenerationMessageContent::ToolCall(tool_call, signature~) => {
        acc.push(
          @agent_loop.GenerationMessageContent::ToolCall(
            {
              id: tool_call.id,
              name: tool_call.name,
              arguments: {},
              provider_executed: tool_call.provider_executed,
            },
            signature={},
          ),
        )
        sink(
          @agent_loop.GenerationEvent::ToolCallStart(
            content_index=index,
            partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
          ),
        )
        if tool_call.provider_executed {
          sink(
            @agent_loop.GenerationEvent::HostedToolExecutionStart(
              content_index=index,
              tool_call~,
              partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
            ),
          )
          self.pace()
          @async.pause()
          sink(
            @agent_loop.GenerationEvent::HostedToolExecutionUpdate(
              content_index=index,
              state=Json("searching"),
              partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
            ),
          )
        } else {
          for
            piece in split_chunks(
              tool_call.arguments.stringify(),
              self.chunk_size,
            ) {
            self.pace()
            @async.pause()
            sink(
              @agent_loop.GenerationEvent::ToolCallDelta(
                content_index=index,
                delta=piece,
                partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
              ),
            )
          }
        }
        acc[index] = @agent_loop.GenerationMessageContent::ToolCall(
          tool_call,
          signature~,
        )
        sink(
          @agent_loop.GenerationEvent::ToolCallEnd(
            content_index=index,
            tool_call~,
            partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
          ),
        )
      }
      @agent_loop.GenerationMessageContent::HostedToolResult(result) => {
        acc.push(block)
        sink(
          @agent_loop.GenerationEvent::HostedToolExecutionEnd(
            content_index=index,
            result~,
            partial=self.snapshot(acc, @agent_loop.StopReason::Pending),
          ),
        )
      }
    }
    index += 1
  }
  guard !(scripted.stop_reason is @agent_loop.StopReason::Pending) else {
    fail("FauxLLM: scripted response must not have a Pending stop_reason")
  }
  scripted
}
