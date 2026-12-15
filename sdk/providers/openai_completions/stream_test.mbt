///|
fn model() -> @openai_completions.Chat {
  {
    endpoint: "",
    provider: "opencode-go",
    model: "glm-5.3",
    headers: Map([]),
    reasoning_effort: Some("high"),
  }
}

///|
async test "assemble streamed tool arguments and replay reasoning with tool results" {
  let s =
    #|data: {"choices":[{"delta":{"reasoning_content":"inspect"}}]}
    #|data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"abc","function":{"name":"bash","arguments":"{\"command\":"}}]}}]}
    #|data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\"date\"}"}}]},"finish_reason":"tool_calls"}]}
    #|data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":3,"total_tokens":13}}
    #|data: [DONE]
  let reader = @io.MemoryReader::MemoryReader(async fn(w) {
    w.write(@utf8.encode(s))
  })
  let reply = model().read_stream(reader, sink=_ => ())
  assert_true(
    reply.content
    is [
      Thinking("inspect", ..),
      ToolCall({ id: "abc", arguments: { "command": "date", .. }, .. }, ..),
    ],
  )
  assert_true(reply.usage is Some({ total_tokens: 13, .. }))
  let request = model().request({
    system_prompt: "",
    tools: [],
    hosted_tools: [],
    messages: [
      Assistant(reply),
      ToolResult({
        tool_call_id: "abc",
        tool_name: "bash",
        content: [Text("today")],
        timestamp: 0,
        details: None,
        is_error: false,
        usage: None,
      }),
    ],
  })
  assert_true(
    request
    is {
      "reasoning_effort": "high",
      "messages": [
        { "reasoning_content": "inspect", .. },
        { "tool_call_id": "abc", .. },
      ],
      ..
    },
  )
}

///|
async test "a broken stream never authorizes a partial tool call" {
  let reader = @io.MemoryReader::MemoryReader(async fn(w) {
    w.write(b"data: {\"choices\":[{\"delta\":{}}]}\n")
  })
  try model().read_stream(reader, sink=_ => ()) catch {
    _ => ()
  } noraise {
    _ => fail("expected an incomplete stream")
  }
}
