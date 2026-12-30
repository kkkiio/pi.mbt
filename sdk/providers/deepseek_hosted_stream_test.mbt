///|
/// A trimmed capture of a real DeepSeek hosted-search stream
/// (`testdata/deepseek_hosted_search.sse`): the call arrives whole at
/// `output_item.added`, three state events follow, the done item carries
/// the verbatim payload, and the terminal output also contains a
/// terminal-only item reconciled without streaming events.
async test "hosted search reconciles streamed and terminal calls by ID without signatures" {
  let response = @xfs.read_text_file(
    "sdk/providers/testdata/deepseek_hosted_search.sse",
  )
  let events : Array[String] = []
  let reply = @providers.read_responses_sse_stream(
    @io.MemoryReader::MemoryReader(async fn(w) {
      w.write(@utf8.encode(response))
    }),
    sink=event => {
      let name = match event {
        Start(..) => "start"
        TextStart(..) => "text_start"
        TextDelta(..) => "text_delta"
        TextEnd(..) => "text_end"
        ThinkingStart(..) => "thinking_start"
        ThinkingDelta(..) => "thinking_delta"
        ThinkingEnd(..) => "thinking_end"
        ToolCallStart(content_index~, partial~) => {
          assert_true(
            partial.content[content_index] is ToolCall(_, signature=Null),
          )
          "toolcall_start"
        }
        ToolCallDelta(..) => "toolcall_delta"
        ToolCallEnd(..) => "toolcall_end"
        HostedToolExecutionStart(..) => "hosted_start"
        HostedToolExecutionUpdate(..) => "hosted_update"
        HostedToolExecutionEnd(..) => "hosted_end"
      }
      events.push(name)
    },
    api="openai-responses",
    provider="deepseek",
    model="deepseek-v4-flash",
    now=() => 1741290958000,
  )
  assert_eq(events, [
    "start", "toolcall_start", "hosted_start", "hosted_update", "hosted_update",
    "hosted_update", "toolcall_end", "hosted_end", "text_start", "text_end",
  ])
  guard reply.content
    is [
      ToolCall(
        {
          id: "srvtoolu_ds_00_b1e76ee3c46e451186fe6bf676fc3d75",
          name: "web_search",
          arguments: {
            "type": "search",
            "queries": ["MoonBit programming language one sentence overview"],
            ..
          },
          provider_executed: true,
        },
        signature=Null,
      ),
      HostedToolResult(
        {
          tool_call_id: "srvtoolu_ds_00_b1e76ee3c46e451186fe6bf676fc3d75",
          tool_name: "web_search",
          result: {
            "type": "web_search_call",
            "id": "srvtoolu_ds_00_b1e76ee3c46e451186fe6bf676fc3d75",
            "status": "completed",
            ..
          },
        },
      ),
      ToolCall(
        {
          id: "srvtoolu_ds_01_bf67f7e271d6407f9462aa40845cd2a1",
          name: "web_search",
          arguments: { "type": "open_page", .. },
          provider_executed: true,
        },
        signature=Null,
      ),
      HostedToolResult(
        {
          tool_call_id: "srvtoolu_ds_01_bf67f7e271d6407f9462aa40845cd2a1",
          tool_name: "web_search",
          result: {
            "type": "web_search_call",
            "id": "srvtoolu_ds_01_bf67f7e271d6407f9462aa40845cd2a1",
            "status": "completed",
            ..
          },
        },
      ),
      Text(_, ..),
    ] else {
    fail("expected both hosted pairs (one streamed, one terminal-only)")
  }
}

///|
/// A hosted done event arriving after another item already started must
/// not corrupt that item's slot: inserting the result part shifts the
/// buffer, so the remaining slot indices are rebased and text deltas keep
/// landing on the text block.
async test "late hosted done does not corrupt concurrent text slots" {
  let response =
    #|event: response.created
    #|data: {"type":"response.created","response":{"id":"resp_late","status":"in_progress","output":[],"usage":null}}
    #|
    #|event: response.output_item.added
    #|data: {"type":"response.output_item.added","output_index":0,"item":{"type":"web_search_call","id":"ws_late_0","status":"in_progress","kind":"deep_search","action":{"type":"search","queries":["late"]}}}
    #|
    #|event: response.web_search_call.searching
    #|data: {"type":"response.web_search_call.searching","item_id":"ws_late_0","output_index":0}
    #|
    #|event: response.output_item.added
    #|data: {"type":"response.output_item.added","output_index":1,"item":{"type":"message","id":"msg_late","role":"assistant","status":"in_progress","content":[]}}
    #|
    #|event: response.output_text.delta
    #|data: {"type":"response.output_text.delta","item_id":"msg_late","output_index":1,"content_index":0,"delta":"hi"}
    #|
    #|event: response.output_item.done
    #|data: {"type":"response.output_item.done","output_index":0,"item":{"type":"web_search_call","id":"ws_late_0","status":"completed","kind":"deep_search","action":{"type":"search","queries":["late"],"sources":[{"type":"url","url":"https://example.com","title":"Example"}]}}}
    #|
    #|event: response.output_item.done
    #|data: {"type":"response.output_item.done","output_index":1,"item":{"type":"message","id":"msg_late","role":"assistant","status":"completed","content":[{"type":"output_text","text":"hi","annotations":[]}]}}
    #|
    #|event: response.completed
    #|data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"web_search_call","id":"ws_late_0","status":"completed","kind":"deep_search","action":{"type":"search","queries":["late"],"sources":[{"type":"url","url":"https://example.com","title":"Example"}]}},{"type":"message","id":"msg_late","role":"assistant","status":"completed","content":[{"type":"output_text","text":"hi","annotations":[]}]}],"usage":{"input_tokens":3,"output_tokens":2,"total_tokens":5}}}
    #|
  let events : Array[String] = []
  let reply = @providers.read_responses_sse_stream(
    @io.MemoryReader::MemoryReader(async fn(w) {
      w.write(@utf8.encode(response))
    }),
    sink=event => {
      let name = match event {
        Start(..) => "start"
        TextStart(..) => "text_start"
        TextDelta(..) => "text_delta"
        TextEnd(..) => "text_end"
        ThinkingStart(..) => "thinking_start"
        ThinkingDelta(..) => "thinking_delta"
        ThinkingEnd(..) => "thinking_end"
        ToolCallStart(..) => "toolcall_start"
        ToolCallDelta(..) => "toolcall_delta"
        ToolCallEnd(..) => "toolcall_end"
        HostedToolExecutionStart(..) => "hosted_start"
        HostedToolExecutionUpdate(..) => "hosted_update"
        HostedToolExecutionEnd(..) => "hosted_end"
      }
      events.push(name)
    },
    api="openai-responses",
    provider="deepseek",
    model="deepseek-v4-flash",
    now=() => 1741290958000,
  )
  assert_eq(events, [
    "start", "toolcall_start", "hosted_start", "hosted_update", "text_start", "text_delta",
    "toolcall_end", "hosted_end", "text_end",
  ])
  guard reply.content
    is [
      ToolCall({ id: "ws_late_0", name: "web_search", arguments, .. }, ..),
      HostedToolResult({ tool_call_id: "ws_late_0", .. }),
      Text("hi", ..),
    ] else {
    fail("expected the hosted pair followed by the intact text block")
  }
  assert_eq(arguments, { "type": "search", "queries": ["late"] })
}

///|
async test "search sources stay on results even without streamed calls" {
  let response =
    #|event: response.output_item.done
    #|data: {"type":"response.output_item.done","output_index":0,"item":{"type":"web_search_call","id":"done","status":"completed","action":{"type":"search","queries":["Go"],"sources":[{"url":"https://go.dev/"}]}}}
    #|
    #|event: response.completed
    #|data: {"type":"response.completed","response":{"status":"completed","output":[{"type":"web_search_call","id":"terminal","status":"completed","action":{"type":"search","queries":["MoonBit"],"sources":[{"url":"https://www.moonbitlang.com/"}]}}]}}
    #|
  let calls : Array[Json] = []
  let results : Array[Json] = []
  let reply = @providers.read_responses_sse_stream(
    @io.MemoryReader::MemoryReader(async fn(w) {
      w.write(@utf8.encode(response))
    }),
    sink=event => {
      match event {
        HostedToolExecutionStart(tool_call~, ..)
        | ToolCallEnd(tool_call~, ..) => calls.push(tool_call.arguments)
        HostedToolExecutionEnd(result~, ..) => results.push(result.result)
        _ => ()
      }
    },
    api="openai-responses",
    provider="deepseek",
    model="deepseek-v4-flash",
  )
  let args : Json = { "type": "search", "queries": ["Go"] }
  assert_eq(calls, [args, args])
  guard reply.content
    is [
      ToolCall(done, ..),
      HostedToolResult(first),
      ToolCall(terminal, ..),
      HostedToolResult(second),
    ] else {
    fail("expected both search pairs")
  }
  assert_eq(done.arguments, args)
  assert_eq(terminal.arguments, { "type": "search", "queries": ["MoonBit"] })
  assert_eq(results, [first.result])
  assert_true(
    first.result
    is { "action": { "sources": [{ "url": "https://go.dev/", .. }], .. }, .. },
  )
  assert_true(
    second.result
    is {
      "action": {
        "sources": [{ "url": "https://www.moonbitlang.com/", .. }],
        ..
      },
      ..
    },
  )
}
