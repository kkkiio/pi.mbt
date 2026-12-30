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
async test "chat completions replays reasoning and tool calls without signatures" {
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
      Thinking("inspect", signature=Null),
      ToolCall(
        { id: "abc", arguments: { "command": "date", .. }, .. },
        signature=Null,
      ),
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

///|
async test "token limit preserves tool identity for a retry with complete arguments" {
  let s =
    #|data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"c1","function":{"name":"bash","arguments":"{"}}]},"finish_reason":"length"}]}
  let reader = @io.MemoryReader::MemoryReader(async fn(w) {
    w.write(@utf8.encode(s))
  })
  let reply = model().read_stream(reader, sink=_ => ())
  assert_true(reply.stop_reason is Length)
  assert_true(
    reply.content
    is [ToolCall({ id: "c1", name: "bash", arguments: Object(_), .. }, ..)],
  )
  let completed = s.replace_all(old="length", new="tool_calls")
  let reader = @io.MemoryReader::MemoryReader(async fn(w) {
    w.write(@utf8.encode(completed))
  })
  try model().read_stream(reader, sink=_ => ()) catch {
    _ => ()
  } noraise {
    _ => fail("invalid arguments must not be executed")
  }
}

///|
async test "stream text and report cached and reasoning tokens" {
  let s =
    #|data: {"choices":[{"delta":{"content":"Hel"}}]}
    #|data: {"choices":[{"delta":{"content":"lo"},"finish_reason":"stop"}]}
    #|data: {"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15,"prompt_tokens_details":{"cached_tokens":4},"completion_tokens_details":{"reasoning_tokens":3}}}
  let reader = @io.MemoryReader::MemoryReader(async fn(w) {
    w.write(@utf8.encode(s))
  })
  let reply = model().read_stream(reader, sink=_ => ())
  assert_true(reply.stop_reason is Stop && reply.content is [Text("Hello", ..)])
  assert_true(
    reply.usage is Some({ input: 6, cache_read: 4, reasoning: Some(3), .. }),
  )
  let request = model().request({
    system_prompt: "Be brief",
    messages: [User({ content: [Text("Hi")], timestamp: 0, }), Assistant(reply)],
    tools: [
      {
        name: "bash",
        description: "Run",
        parameters: { "type": "object" },
        constrained_sampling: JsonSchema(strict=false),
        execution_mode: Parallel,
      },
    ],
    hosted_tools: [],
  })
  assert_true(
    request
    is {
      "messages": [
        { "role": "system", .. },
        { "role": "user", "content": "Hi", .. },
        { "role": "assistant", "content": "Hello", .. },
      ],
      "tools": [{ "function": { "name": "bash", "strict": False, .. }, .. }],
      ..
    },
  )
}
