///|
/// Static metadata about the model an LLM serves.
pub(all) struct ModelInfo {
  /// Total context window in tokens (prompt plus completion); `None` when unknown.
  context_window : Int32?
  /// Maximum output tokens for one response; `None` when unknown.
  max_output_tokens : Int32?
}

///|
/// Builds model metadata with unknown fields omitted.
pub fn ModelInfo::ModelInfo(
  context_window? : Int32,
  max_output_tokens? : Int32,
) -> ModelInfo {
  { context_window, max_output_tokens, }
}

///|
/// The LLM interface. `generate` runs one model turn to completion,
/// delivering streaming deltas through `sink` as they arrive and returning the
/// final `GenerationMessage` as the terminal outcome. Providers run their
/// response stream inline in the calling task (no background task), following
/// the callback/sink model. Cancellation unwinds without a terminal result.
///
/// `model_info` reports model limits for callers that size their own budget
/// (ACP usage reporting, compaction). Fields the provider does not know are
/// left empty instead of guessed.
pub(open) trait LLM {
  async fn generate(Self, Context, sink~ : async (GenerationEvent) -> Unit) -> GenerationMessage
  fn model_info(Self) -> ModelInfo
}

///|
pub(all) struct Context {
  system_prompt : String
  messages : ArrayView[AgentMessage]
  tools : ArrayView[ToolDefinition]
  hosted_tools : ArrayView[HostedTool]
}

///|
/// A tool executed by the model provider.
#derive(Eq)
pub(all) enum HostedTool {
  /// Let the provider search the web on its own.
  WebSearch
  /// Let the provider read the URLs found in the last user message.
  WebFetch
}

///|
#derive(Eq)
pub(all) enum ToolExecutionMode {
  Sequential
  Parallel
}

///|
/// A tool the model may call. 
pub(all) struct ToolDefinition {
  name : String
  description : String
  parameters : Json
  constrained_sampling : ConstrainedSampling
  execution_mode : ToolExecutionMode
}

///|
pub(all) enum ConstrainedSampling {
  JsonSchema(strict~ : Bool)
  Grammar(
    format~ : GrammarFormat,
    definition~ : String,
    input_property~ : String,
  )
}

///|
pub(all) enum GrammarFormat {
  Lark
  Regex
}

///|
/// Event protocol for `generate`'s sink: the phases of one generation call.
/// The terminal outcome is not an event — `generate` returns the final
/// `GenerationMessage`, whose `stop_reason` and `error_message` describe how
/// the turn ended.
///
/// `Start` carries the in-flight `GenerationMessage` created by the provider
/// when the stream begins: `api`/`provider`/`model`/`timestamp` are already
/// known, `stop_reason` is `Pending`, and `content` grows as deltas arrive.
/// Providers must emit `Start` before any other event; consumers drop
/// mid-stream events that arrive earlier (pi's `if (partialMessage)` guard).
#derive(Debug)
pub(all) enum GenerationEvent {
  Start(partial~ : GenerationMessage)
  TextStart(content_index~ : Int32, partial~ : GenerationMessage)
  TextDelta(
    content_index~ : Int32,
    delta~ : String,
    partial~ : GenerationMessage,
  )
  TextEnd(
    content_index~ : Int32,
    content~ : String,
    partial~ : GenerationMessage,
  )
  ThinkingStart(content_index~ : Int32, partial~ : GenerationMessage)
  ThinkingDelta(
    content_index~ : Int32,
    delta~ : String,
    partial~ : GenerationMessage,
  )
  ThinkingEnd(
    content_index~ : Int32,
    content~ : String,
    partial~ : GenerationMessage,
  )
  ToolCallStart(content_index~ : Int32, partial~ : GenerationMessage)
  ToolCallDelta(
    content_index~ : Int32,
    delta~ : String,
    partial~ : GenerationMessage,
  )
  ToolCallEnd(
    content_index~ : Int32,
    tool_call~ : ToolCall,
    partial~ : GenerationMessage,
  )
  ///
  /// The provider began executing a hosted call: the in-progress item
  /// arrived. Emitted right after the `ToolCallStart` of a
  /// `provider_executed` call, so every `HostedToolExecutionEnd` is
  /// bracketed by a matching start even when the provider emits no
  /// state events.
  HostedToolExecutionStart(
    content_index~ : Int32,
    tool_call~ : ToolCall,
    partial~ : GenerationMessage,
  )
  ///
  /// Transient progress about a hosted execution, correlated by
  /// `content_index`. `state` is the provider's state token as-is (e.g.
  /// `"searching"`; future providers may attach structured payloads). May
  /// repeat any number of times between `HostedToolExecutionStart` and
  /// `HostedToolExecutionEnd`; the partial buffer does not change.
  HostedToolExecutionUpdate(
    content_index~ : Int32,
    state~ : Json,
    partial~ : GenerationMessage,
  )
  ///
  /// A hosted tool finished executing provider-side: `result` was appended
  /// to the partial buffer right after the call part. Emitted after the
  /// `ToolCallEnd` of the matching `provider_executed` call; hosted calls
  /// otherwise reuse the `ToolCall*` events.
  HostedToolExecutionEnd(
    content_index~ : Int32,
    result~ : HostedToolResult,
    partial~ : GenerationMessage,
  )
}

///|
pub extend GenerationEvent with Debug::{to_repr}

///|
#derive(Debug)
pub(all) enum StopReason {
  /// Streaming is still in progress; replaced by a terminal reason when the
  /// turn ends. Must never appear in persisted journal entries.
  Pending
  Stop
  /// The model stopped because it reached the maximum number of tokens allowed.
  Length
  ToolUse
  /// The model was aborted by the user or system.
  Aborted
  Error
}

///|
pub extend StopReason with Debug::{to_repr}

///|
#derive(Debug)
pub(all) struct Usage {
  input : Int32
  output : Int32
  cache_read : Int32
  cache_write : Int32
  /// Subset of `cache_write` written with 1h retention. Only Anthropic reports this split.
  cache_write_1h : Int32?
  /// Reasoning/thinking tokens, when the provider reports them. This is a subset of
  /// `output`: `output` already includes these tokens. Set to a number (possibly 0) by providers that expose a reasoning breakdown; left undefined by providers that don't.
  reasoning : Int32?
  total_tokens : Int32
  cost : UsageCost
}

///|
pub extend Usage with Debug::{to_repr}

///|
pub impl ToJson for Usage with fn to_json(self : Usage) -> Json {
  let obj : Map[String, Json] = {
    "input": Json(self.input),
    "output": Json(self.output),
    "cacheRead": Json(self.cache_read),
    "cacheWrite": Json(self.cache_write),
    "totalTokens": Json(self.total_tokens),
    "cost": self.cost.to_json(),
  }
  if self.cache_write_1h is Some(n) {
    obj["cacheWrite1h"] = Json(n)
  }
  if self.reasoning is Some(n) {
    obj["reasoning"] = Json(n)
  }
  Json::object(obj)
}

///|
pub extend Usage with ToJson::{to_json}

///|
#derive(Debug)
pub(all) struct UsageCost {
  input : Float
  output : Float
  cache_read : Float
  cache_write : Float
  total : Float
}

///|
pub extend UsageCost with Debug::{to_repr}

///|
pub impl ToJson for UsageCost with fn to_json(self : UsageCost) -> Json {
  Json::object({
    "input": Json(self.input),
    "output": Json(self.output),
    "cacheRead": Json(self.cache_read),
    "cacheWrite": Json(self.cache_write),
    "total": Json(self.total),
  })
}

///|
pub extend UsageCost with ToJson::{to_json}

///|
pub impl Show for StopReason with fn to_string(self : StopReason) -> String {
  match self {
    Pending => "pending"
    Stop => "stop"
    Length => "length"
    ToolUse => "toolUse"
    Aborted => "aborted"
    Error => "error"
  }
}

///|
pub extend StopReason with Show::{to_string, output}

///|
/// Serialized values match pi's `StopReason` strings.
pub impl ToJson for StopReason with fn to_json(self : StopReason) -> Json {
  match self {
    Pending => Json("pending")
    Stop => Json("stop")
    Length => Json("length")
    ToolUse => Json("toolUse")
    Aborted => Json("aborted")
    Error => Json("error")
  }
}

///|
pub extend StopReason with ToJson::{to_json}
