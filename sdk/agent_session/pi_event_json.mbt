///|
/// Serializes a session `event` to a single-line `--mode json` event object.
/// Raises if the inner loop event cannot be projected (see `agent_event_to_pi_json`).
pub fn to_pi_json(event : AgentSessionEvent) -> Json raise {
  match event {
    Loop(agent_event) => agent_event_to_pi_json(agent_event)
    AutoRetryStart(attempt~, max_attempts~, delay_ms~, error_message~) =>
      {
        "type": "auto_retry_start",
        "attempt": attempt,
        "maxAttempts": max_attempts,
        "delayMs": delay_ms,
        "errorMessage": error_message,
      }
    AutoRetryEnd(attempt~, success~, final_error~) =>
      {
        "type": "auto_retry_end",
        "success": success,
        "attempt": attempt,
        "finalError": match final_error {
          Some(message) => Json(message)
          None => null
        },
      }
    AgentSettled(aborted~) => { "type": "agent_settled", "aborted": aborted }
  }
}

///|
/// Serializes an agent loop `event` to its `--mode json` wire representation.
/// Raises if a `ToolCallStart` update references an out-of-range or non-tool-call content block.
pub fn agent_event_to_pi_json(event : @agent_loop.AgentEvent) -> Json raise {
  match event {
    AgentStart => { "type": "agent_start" }
    TurnStart => { "type": "turn_start" }
    MessageStart(message) =>
      { "type": "message_start", "message": message.to_json() }
    MessageUpdate(update) =>
      {
        "type": "message_update",
        "usage": @agent_loop.usage_json(generation_partial(update).usage),
        "assistantMessageEvent": generation_event_to_pi_json(update),
      }
    MessageEnd(message) =>
      { "type": "message_end", "message": message.to_json() }
    ToolExecutionStart(call) =>
      {
        "type": "tool_execution_start",
        "toolCallId": call.id,
        "toolName": call.name,
        "args": call.arguments,
      }
    ToolExecutionUpdate(call, content, details) =>
      {
        "type": "tool_execution_update",
        "toolCallId": call.id,
        "toolName": call.name,
        "args": call.arguments,
        "partialResult": {
          "content": [
            for c in content => c.to_json()
          ],
          "details": details,
        },
      }
    ToolExecutionEnd(result) =>
      {
        "type": "tool_execution_end",
        "toolCallId": result.tool_call_id,
        "toolName": result.tool_name,
        "result": tool_result_payload(result),
        "isError": result.is_error,
      }
    TurnEnd(assistant_message, tool_results) =>
      {
        "type": "turn_end",
        "message": assistant_message.to_json(),
        "toolResults": [
          for r in tool_results => {
            @agent_loop.AgentMessage::ToolResult(r).to_json()
          }
        ],
      }
    AgentEnd(_) => { "type": "agent_end" }
  }
}

///|
fn tool_result_payload(result : @agent_loop.ToolResultMessage) -> Json {
  let payload : Map[String, Json] = {
    "content": [
      for c in result.content => c.to_json()
    ],
    "details": result.details.unwrap_or({}),
  }
  if result.usage is Some(usage) {
    payload["usage"] = usage.to_json()
  }
  Json::object(payload)
}

///|
fn generation_partial(
  event : @agent_loop.GenerationEvent,
) -> @agent_loop.GenerationMessage {
  match event {
    Start(partial~)
    | TextStart(partial~, ..)
    | TextDelta(partial~, ..)
    | TextEnd(partial~, ..)
    | ThinkingStart(partial~, ..)
    | ThinkingDelta(partial~, ..)
    | ThinkingEnd(partial~, ..)
    | ToolCallStart(partial~, ..)
    | ToolCallDelta(partial~, ..)
    | ToolCallEnd(partial~, ..)
    | HostedToolExecutionStart(partial~, ..)
    | HostedToolExecutionUpdate(partial~, ..)
    | HostedToolExecutionEnd(partial~, ..) => partial
  }
}

///|
fn generation_event_to_pi_json(
  event : @agent_loop.GenerationEvent,
) -> Json raise {
  match event {
    Start(_) => { "type": "start" }
    TextStart(content_index~, ..) =>
      { "type": "text_start", "contentIndex": content_index }
    TextDelta(content_index~, delta~, ..) =>
      { "type": "text_delta", "contentIndex": content_index, "delta": delta }
    TextEnd(content_index~, content~, ..) =>
      { "type": "text_end", "contentIndex": content_index, "content": content }
    ThinkingStart(content_index~, ..) =>
      { "type": "thinking_start", "contentIndex": content_index }
    ThinkingDelta(content_index~, delta~, ..) =>
      {
        "type": "thinking_delta",
        "contentIndex": content_index,
        "delta": delta,
      }
    ThinkingEnd(content_index~, content~, ..) =>
      {
        "type": "thinking_end",
        "contentIndex": content_index,
        "content": content,
      }
    ToolCallStart(content_index~, partial~) => {
      guard content_index >= 0 && content_index < partial.content.length() else {
        fail("toolcall_start content at index \{content_index} is out of range")
      }
      let call = match partial.content[content_index] {
        ToolCall(call, ..) => call
        _ =>
          fail(
            "toolcall_start content at index \{content_index} is not a tool call",
          )
      }
      {
        "type": "toolcall_start",
        "contentIndex": content_index,
        "id": call.id,
        "toolName": call.name,
      }
    }
    ToolCallDelta(content_index~, delta~, ..) =>
      {
        "type": "toolcall_delta",
        "contentIndex": content_index,
        "delta": delta,
      }
    ToolCallEnd(content_index~, tool_call~, ..) =>
      {
        "type": "toolcall_end",
        "contentIndex": content_index,
        "toolCall": tool_call.to_json(),
      }
    HostedToolExecutionStart(content_index~, tool_call~, ..) =>
      {
        "type": "hosted_tool_execution_start",
        "contentIndex": content_index,
        "toolCallId": tool_call.id,
        "toolName": tool_call.name,
      }
    HostedToolExecutionUpdate(content_index~, state~, ..) =>
      {
        "type": "hosted_tool_execution_update",
        "contentIndex": content_index,
        "state": state,
      }
    HostedToolExecutionEnd(content_index~, result~, ..) =>
      {
        "type": "hosted_tool_execution_end",
        "contentIndex": content_index,
        "toolCallId": result.tool_call_id,
        "toolName": result.tool_name,
        "result": result.result,
      }
  }
}
