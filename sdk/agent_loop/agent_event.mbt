///|
/// Describes event delivery; `is_cancelling` is true during cancellation cleanup.
/// This immutable context reports the delivery phase and does not request cancellation.
pub(all) struct EventContext {
  is_cancelling : Bool
}

///|
/// Receives ordered loop events and their delivery context.
/// Cancellation cleanup protects the sink; errors stop delivery and propagate.
pub type EventSink = async (AgentEvent, EventContext) -> Unit

///|
/// Lifecycle events emitted by agent loop, ordered by nesting:
/// agent → turn → message → tool execution.
///
/// Streaming events carry the provider's `GenerationEvent`: the delta together
/// with an in-flight `GenerationMessage` snapshot whose `stop_reason` is
/// `Pending` and `usage` is `None`; metadata is only trustworthy from
/// `MessageEnd` onwards.
pub(all) enum AgentEvent {
  AgentStart
  TurnStart
  MessageStart(AgentMessage)
  MessageUpdate(GenerationEvent)
  MessageEnd(AgentMessage)
  ToolExecutionStart(ToolCall)
  /// In-flight progress reported by the tool through `ToolExecUpdateCallback`.
  /// The `ToolCall` correlates the update; the other two fields are pi's
  /// `partialResult` (`content` + `details`). May repeat any number of times
  /// between `ToolExecutionStart` and `ToolExecutionEnd`.
  ToolExecutionUpdate(ToolCall, Array[InputMessageContent], ToolResultDetail)
  ToolExecutionEnd(ToolResultMessage)
  TurnEnd(GenerationMessage, ArrayView[ToolResultMessage])
  AgentEnd(ArrayView[AgentMessage])
}

///|
/// A message in the agent conversation. Appears in the loop's `messages`
/// buffer, in `AgentEvent` payloads, and in persisted journal entries.
pub(all) enum AgentMessage {
  User(UserMessage)
  Assistant(GenerationMessage)
  ToolResult(ToolResultMessage)
}

///|
/// JSON shapes mirror pi's message format so that `--mode json` wire output
/// and persisted journal entries stay isomorphic with pi.
pub impl ToJson for AgentMessage with fn to_json(self : AgentMessage) -> Json {
  match self {
    User(message) => ToJson::to_json(message)
    Assistant(message) => ToJson::to_json(message)
    ToolResult(result) => {
      let obj : Map[String, Json] = {
        "role": Json("toolResult"),
        "toolCallId": Json(result.tool_call_id),
        "toolName": Json(result.tool_name),
        "content": Json(result.content),
        "isError": Json(result.is_error),
        "timestamp": Json::number(result.timestamp.to_double()),
      }
      if result.details is Some(details) {
        obj["details"] = details
      }
      if result.usage is Some(usage) {
        obj["usage"] = usage.to_json()
      }
      Json::object(obj)
    }
  }
}

///|
pub extend AgentMessage with ToJson::{to_json}

///|
/// A content block of a user or tool result message. `Image` mirrors pi's
/// `ImageContent`: `data` holds the base64-encoded image bytes and
/// `mime_type` the media type.
pub(all) enum InputMessageContent {
  Text(String)
  Image(data~ : String, mime_type~ : String)
}

///|
/// A user message in the conversation. Mirrors pi's `UserMessage`: `content`
/// plus a Unix-epoch-milliseconds `timestamp`.
pub(all) struct UserMessage {
  content : Array[InputMessageContent]
  timestamp : UInt64
}

///|
/// JSON shape mirrors pi's `UserMessage` (`role` / `content` / `timestamp`).
pub impl ToJson for UserMessage with fn to_json(self : UserMessage) -> Json {
  {
    "role": "user",
    "content": self.content,
    "timestamp": Json::number(self.timestamp.to_double()),
  }
}

///|
pub extend UserMessage with ToJson::{to_json}

///|
pub impl ToJson for InputMessageContent with fn to_json(
  self : InputMessageContent,
) -> Json {
  match self {
    Text(text) => Json::object({ "type": Json("text"), "text": Json(text) })
    Image(data~, mime_type~) =>
      Json::object({
        "type": Json("image"),
        "data": Json(data),
        "mimeType": Json(mime_type),
      })
  }
}

///|
pub extend InputMessageContent with ToJson::{to_json}

///|
/// A generation record: model output in generation order plus
/// generation-time metadata. With hosted tools the content interleaves
/// `HostedToolResult` blocks, so this is a generation trace stored as
/// conversation history.
#alias(AssistantMessage, deprecated="Use GenerationMessage instead")
#derive(Debug)
pub(all) struct GenerationMessage {
  content : Array[GenerationMessageContent]
  api : String
  provider : String
  model : String
  stop_reason : StopReason
  /// Set when `stop_reason` is `Aborted` or `Error`: the failure description.
  error_message : String?
  usage : Usage?
  /// Unix timestamp in milliseconds, set when the message is created.
  timestamp : UInt64
}

///|
pub extend GenerationMessage with Debug::{to_repr}

///|
/// Zeroed usage for an in-flight message: streaming snapshots carry `None`
/// until the provider reports usage, and every JSON shape containing usage
/// substitutes pi's all-zero object instead of dropping the field.
///
/// Shared with the event projection, which puts usage on the wire's
/// `message_update` because the snapshot itself is stripped there.
pub fn usage_json(usage : Usage?) -> Json {
  match usage {
    Some(usage) => usage.to_json()
    None =>
      {
        "input": 0,
        "output": 0,
        "cacheRead": 0,
        "cacheWrite": 0,
        "totalTokens": 0,
        "cost": {
          "input": 0,
          "output": 0,
          "cacheRead": 0,
          "cacheWrite": 0,
          "total": 0,
        },
      }
  }
}

///|
pub impl ToJson for GenerationMessage with fn to_json(self : GenerationMessage) -> Json {
  let obj : Map[String, Json] = {
    "role": Json("assistant"),
    "content": Json(self.content),
    "api": Json(self.api),
    "provider": Json(self.provider),
    "model": Json(self.model),
    "stopReason": self.stop_reason.to_json(),
    "usage": usage_json(self.usage),
    "timestamp": Json::number(self.timestamp.to_double()),
  }
  if self.error_message is Some(message) {
    obj["errorMessage"] = Json(message)
  }
  Json::object(obj)
}

///|
pub extend GenerationMessage with ToJson::{to_json}

///|
/// One assistant content block. Use a null signature unless provider replay
/// requires data that cannot be reconstructed from the other fields.
#derive(Debug)
#alias(AssistantMessageContent, deprecated="Use GenerationMessageContent instead")
pub(all) enum GenerationMessageContent {
  Text(String, signature~ : Json)
  Thinking(String, signature~ : Json)
  ToolCall(ToolCall, signature~ : Json)
  ///
  /// A hosted tool's result mixed into assistant content in generation
  /// order, right after its call. Hosted-only: client tool results travel
  /// as `ToolResultMessage`.
  HostedToolResult(HostedToolResult)
}

///|
pub extend GenerationMessageContent with Debug::{to_repr}

///|
/// The `ToolCall` JSON object shared by assistant content and the wire's
/// `toolcall_end` event; pi carries the discriminant in `type`.
fn tool_call_fields(tool_call : ToolCall) -> Map[String, Json] {
  let fields : Map[String, Json] = {
    "type": Json("toolCall"),
    "id": Json(tool_call.id),
    "name": Json(tool_call.name),
    "arguments": tool_call.arguments,
  }
  if tool_call.provider_executed {
    fields["providerExecuted"] = Json(true)
  }
  fields
}

///|
/// Provider signatures are opaque strings or serialized JSON. Empty objects
/// represent an absent signature in the current provider APIs.
pub impl ToJson for GenerationMessageContent with fn to_json(
  self : GenerationMessageContent,
) -> Json {
  let (obj, key, signature) : (Map[String, Json], String, Json) = match self {
    Text(text, signature~) =>
      ({ "type": Json("text"), "text": Json(text) }, "textSignature", signature)
    Thinking(text, signature~) =>
      (
        { "type": Json("thinking"), "thinking": Json(text) },
        "thinkingSignature",
        signature,
      )
    ToolCall(tool_call, signature~) =>
      (tool_call_fields(tool_call), "thoughtSignature", signature)
    HostedToolResult(result) =>
      (
        {
          "type": Json("hostedToolResult"),
          "toolCallId": Json(result.tool_call_id),
          "toolName": Json(result.tool_name),
          "result": result.result,
        },
        "",
        null,
      )
  }
  match signature {
    Null => ()
    Object(fields) if fields.is_empty() => ()
    String(_) => obj[key] = signature
    _ => obj[key] = Json(signature.stringify())
  }
  Json::object(obj)
}

///|
pub extend GenerationMessageContent with ToJson::{to_json}

///|
/// A tool call in assistant content. `provider_executed` marks a hosted
/// call the provider already ran; the agent loop must not execute it
/// locally.
#derive(Debug)
pub(all) struct ToolCall {
  id : String
  name : String
  arguments : Json
  provider_executed : Bool
}

///|
pub extend ToolCall with Debug::{to_repr}

///|
/// pi's `ToolCall` JSON: the discriminant lives in `type`. The `toolcall_end`
/// wire projection depends on this being the constant-size substitute for the
/// snapshot it strips.
pub impl ToJson for ToolCall with fn to_json(self : ToolCall) -> Json {
  Json::object(tool_call_fields(self))
}

///|
pub extend ToolCall with ToJson::{to_json}

///|
pub(all) struct ToolResultMessage {
  tool_call_id : String
  tool_name : String
  content : Array[InputMessageContent]
  details : Json?
  usage : Usage?
  is_error : Bool
  timestamp : UInt64
}
