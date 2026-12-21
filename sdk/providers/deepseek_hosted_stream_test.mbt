///|
/// A trimmed capture of a real DeepSeek hosted-search stream
/// (`testdata/deepseek_hosted_search.sse`): the call arrives whole at
/// `output_item.added`, three state events follow, the done item carries
/// the verbatim payload, and the terminal output also contains a
/// terminal-only item reconciled without streaming events.
async test "deepseek hosted web search streams execution events" {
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
        ..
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
        ..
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
