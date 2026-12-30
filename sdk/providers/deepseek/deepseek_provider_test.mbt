///|
fn sse_event(event : String, data : String) -> String {
  "event: \{event}\ndata: \{data}\n\n"
}

///|
fn message_item_json(text : String, annotations : String) -> String {
  "{\"id\":\"msg_capture\",\"type\":\"message\",\"role\":\"assistant\",\"status\":\"completed\",\"content\":[{\"type\":\"output_text\",\"text\":\"" +
  text +
  "\",\"annotations\":[" +
  annotations +
  "]}]}"
}

///|
fn added_message_json() -> String {
  "{\"id\":\"msg_capture\",\"type\":\"message\",\"role\":\"assistant\",\"status\":\"in_progress\",\"content\":[]}"
}

///|
fn simple_completion_sse() -> String {
  let message = message_item_json("ok", "")
  sse_event(
    "response.created", "{\"type\":\"response.created\",\"response\":{\"status\":\"in_progress\"}}",
  ) +
  sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":" +
    added_message_json() +
    "}",
  ) +
  sse_event(
    "response.output_text.delta", "{\"type\":\"response.output_text.delta\",\"output_index\":0,\"delta\":\"ok\"}",
  ) +
  sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":" +
    message +
    "}",
  ) +
  sse_event(
    "response.completed",
    "{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[" +
    message +
    "],\"error\":null,\"incomplete_details\":null,\"usage\":{\"input_tokens\":1,\"output_tokens\":1,\"total_tokens\":2}}}",
  )
}

///|
fn hosted_search_sse() -> String {
  let search_done = "{\"id\":\"ws_1\",\"type\":\"web_search_call\",\"status\":\"completed\",\"kind\":\"deep_search\",\"action\":{\"type\":\"search\",\"queries\":[\"MoonBit\"],\"sources\":[{\"type\":\"url\",\"url\":\"https://www.moonbitlang.com/\",\"title\":\"MoonBit\",\"snippet\":\"A programming language\"}]}}"
  let search_added = "{\"id\":\"ws_1\",\"type\":\"web_search_call\",\"status\":\"in_progress\",\"kind\":\"deep_search\",\"action\":{\"type\":\"search\",\"queries\":[\"MoonBit\"]}}"
  let message = "{\"id\":\"msg_capture\",\"type\":\"message\",\"role\":\"assistant\",\"status\":\"completed\",\"content\":[{\"type\":\"output_text\",\"text\":\"ok\",\"annotations\":[]},{\"type\":\"output_text\",\"text\":\" MoonBit\",\"annotations\":[{\"type\":\"url_citation\",\"url\":\"https://www.moonbitlang.com/\",\"title\":\"MoonBit\",\"start_index\":1,\"end_index\":8}]}]}"
  sse_event(
    "response.created", "{\"type\":\"response.created\",\"response\":{\"status\":\"in_progress\"}}",
  ) +
  sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":" +
    search_added +
    "}",
  ) +
  sse_event(
    "response.web_search_call.in_progress", "{\"type\":\"response.web_search_call.in_progress\",\"output_index\":0}",
  ) +
  sse_event(
    "response.web_search_call.searching", "{\"type\":\"response.web_search_call.searching\",\"output_index\":0}",
  ) +
  sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":" +
    search_done +
    "}",
  ) +
  sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":" +
    added_message_json() +
    "}",
  ) +
  sse_event(
    "response.output_text.delta", "{\"type\":\"response.output_text.delta\",\"output_index\":1,\"delta\":\"ok\"}",
  ) +
  sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":" +
    message +
    "}",
  ) +
  sse_event(
    "response.completed",
    "{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[" +
    search_done +
    "," +
    message +
    "],\"error\":null,\"incomplete_details\":null,\"usage\":{\"input_tokens\":1,\"output_tokens\":1,\"total_tokens\":2}}}",
  )
}

///|
fn hosted_fetch_sse() -> String {
  let fetched = "{\"id\":\"srvtoolu_rl_1\",\"type\":\"web_search_call\",\"status\":\"completed\",\"kind\":\"read_link\",\"action\":{\"type\":\"open_page\",\"url\":\"https://example.com\"},\"page\":{\"url\":\"https://example.com\",\"title\":\"Example Domain\",\"published_at\":\"2026-01-02\"},\"signature\":\"encrypted-page\"}"
  let fetched_added = "{\"id\":\"srvtoolu_rl_1\",\"type\":\"web_search_call\",\"status\":\"in_progress\",\"kind\":\"read_link\",\"action\":{\"type\":\"open_page\",\"url\":\"https://example.com\"}}"
  let denied = "{\"id\":\"srvtoolu_rl_2\",\"type\":\"web_search_call\",\"status\":\"failed\",\"kind\":\"read_link\",\"action\":{\"type\":\"open_page\",\"url\":\"https://blocked.example\"},\"error\":{\"code\":\"url_not_allowed\"}}"
  let denied_added = "{\"id\":\"srvtoolu_rl_2\",\"type\":\"web_search_call\",\"status\":\"in_progress\",\"kind\":\"read_link\",\"action\":{\"type\":\"open_page\",\"url\":\"https://blocked.example\"}}"
  let message = message_item_json("ok", "")
  sse_event(
    "response.created", "{\"type\":\"response.created\",\"response\":{\"status\":\"in_progress\"}}",
  ) +
  sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":" +
    fetched_added +
    "}",
  ) +
  sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":" +
    fetched +
    "}",
  ) +
  sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":" +
    denied_added +
    "}",
  ) +
  sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":" +
    denied +
    "}",
  ) +
  sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":2,\"item\":" +
    added_message_json() +
    "}",
  ) +
  sse_event(
    "response.output_text.delta", "{\"type\":\"response.output_text.delta\",\"output_index\":2,\"delta\":\"ok\"}",
  ) +
  sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":2,\"item\":" +
    message +
    "}",
  ) +
  sse_event(
    "response.completed",
    "{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[" +
    fetched +
    "," +
    denied +
    "," +
    message +
    "],\"error\":null,\"incomplete_details\":null,\"usage\":{\"input_tokens\":1,\"output_tokens\":1,\"total_tokens\":2}}}",
  )
}

///|
async fn respond_sse(conn : @http.ServerConnection, body : String) -> Unit {
  conn.send_response(200, "OK", extra_headers={
    "Content-Type": "text/event-stream",
  })
  conn.text.write(body)
  conn.end_response()
}

///|
async fn with_deepseek_mock(
  handler : async (Json, @http.ServerConnection) -> Unit,
  run : async (String) -> Unit,
) -> Unit {
  let server : @http.Server = Server(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let base_url = "http://127.0.0.1:\{server.local_addr().port}"
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      server.run_forever((_, conn) => {
        let raw = conn.text.read_all() catch { _ => "" }
        let body = if raw == "" {
          Json::null()
        } else {
          @json.parse(raw) catch {
            _ => Json::null()
          }
        }
        handler(body, conn)
      })
    })
    run(base_url)
  })
}

///|
fn empty_context() -> @agent_loop.Context {
  { system_prompt: "", messages: [], tools: [], hosted_tools: [], }
}

///|
async test "cancelling a provider before startup makes no HTTP request" {
  let calls = Ref(0)
  with_deepseek_mock(
    (_, conn) => {
      calls.val += 1
      respond_sse(conn, simple_completion_sse())
    },
    base_url => {
      let llm = @deepseek.DeepSeekProvider(api_key="offline", base_url~).new_llm(
        "test-model",
      )
      @async.with_task_group() <| group => {
        let task = group.spawn(() => {
          @async.handle_cancellation(() => {
            llm.generate(empty_context(), sink=_ => {
              fail("unexpected streaming event")
            })
          })
        })
        task.cancel()
        assert_true(task.wait() is None)
      }
      @async.sleep(50)
      assert_eq(calls.val, 0)
    },
  )
}

///|
async test "cancellation stops the retry backoff before a second request" {
  let calls = Ref(0)
  let entered : @async.Queue[Unit] = @async.Queue(kind=Blocking(1))
  with_deepseek_mock(
    (_, conn) => {
      calls.val += 1
      ignore(entered.try_put(()) catch { _ => false })
      conn.send_response(429, "Too Many Requests", extra_headers={
        "Content-Type": "text/plain",
      })
      conn.text.write("rate limited")
      conn.end_response()
    },
    base_url => {
      let llm = @deepseek.DeepSeekProvider(api_key="offline", base_url~).new_llm(
        "test-model",
      )
      @async.with_timeout(2000, () => {
        @async.with_task_group(group => {
          let task = group.spawn(() => {
            @async.handle_cancellation(() => {
              llm.generate(empty_context(), sink=_ => {
                fail("unexpected streaming event")
              })
            })
          })
          entered.get()
          task.cancel()
          assert_true(task.wait() is None)
        })
      })
      @async.sleep(700)
      assert_eq(calls.val, 1)
    },
  )
}

///|
async test "cancellation stops a request waiting for response headers" {
  let entered : @async.Queue[Unit] = @async.Queue(kind=Blocking(1))
  with_deepseek_mock(
    (_, conn) => {
      ignore(entered.try_put(()) catch { _ => false })
      ignore(conn)
      @async.sleep(10_000)
    },
    base_url => {
      let llm = @deepseek.DeepSeekProvider(api_key="offline", base_url~).new_llm(
        "test-model",
      )
      @async.with_timeout(2000, () => {
        @async.with_task_group(group => {
          let task = group.spawn(() => {
            @async.handle_cancellation(() => {
              llm.generate(empty_context(), sink=_ => {
                fail("unexpected streaming event")
              })
            })
          })
          entered.get()
          task.cancel()
          assert_true(task.wait() is None)
        })
      })
    },
  )
}

///|
async test "provider cancellation keeps the partial streaming response" {
  let calls = Ref(0)
  let partial_sse = sse_event(
      "response.created", "{\"type\":\"response.created\",\"response\":{\"status\":\"in_progress\"}}",
    ) +
    sse_event(
      "response.output_item.added",
      "{\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":" +
      added_message_json() +
      "}",
    ) +
    sse_event(
      "response.output_text.delta", "{\"type\":\"response.output_text.delta\",\"output_index\":0,\"delta\":\"partial answer\"}",
    )
  with_deepseek_mock(
    (_, conn) => {
      calls.val += 1
      conn.send_response(200, "OK", extra_headers={
        "Content-Type": "text/event-stream",
      })
      conn.text.write(partial_sse)
      conn.flush_partial_data()
      @async.sleep(10_000)
    },
    base_url => {
      let llm = @deepseek.DeepSeekProvider(api_key="offline", base_url~).new_llm(
        "test-model",
      )
      let partial : Ref[@agent_loop.GenerationMessage?] = Ref(None)
      @async.with_timeout(2000, () => {
        @async.with_task_group(group => {
          let active : Ref[@async.Task[@agent_loop.GenerationMessage?]?] = Ref(
            None,
          )
          let task = group.spawn(() => {
            @async.handle_cancellation(() => {
              llm.generate(empty_context(), sink=event => {
                if event is TextDelta(partial=message, ..) {
                  partial.val = Some(message)
                  active.val.unwrap().cancel()
                }
              })
            })
          })
          active.val = Some(task)
          assert_true(task.wait() is None)
        })
      })
      assert_eq(calls.val, 1)
      guard partial.val is Some({ content: [Text(text, ..)], .. }) else {
        fail("missing partial")
      }
      assert_eq(text, "partial answer")
    },
  )
}

///|
async test "image blocks encode as input_image for vision models" {
  let requests : Array[Json] = []
  with_deepseek_mock(
    (body, conn) => {
      requests.push(body)
      respond_sse(conn, simple_completion_sse())
    },
    base_url => {
      let image = @agent_loop.InputMessageContent::Image(
        data="aGVsbG8=",
        mime_type="image/png",
      )
      let context : @agent_loop.Context = {
        system_prompt: "sys",
        messages: [
          @agent_loop.AgentMessage::User({
            content: [@agent_loop.InputMessageContent::Text("look"), image],
            timestamp: 1,
          }),
          @agent_loop.AgentMessage::ToolResult({
            tool_call_id: "call-1",
            tool_name: "screenshot",
            content: [@agent_loop.InputMessageContent::Text("ok"), image],
            details: None,
            usage: None,
            is_error: false,
            timestamp: 2,
          }),
        ],
        tools: [],
        hosted_tools: [],
      }
      for index, model_id in ["deepseek-v4-flash", "deepseek-flash"] {
        let llm = @deepseek.DeepSeekProvider(api_key="offline", base_url~).new_llm(
          model_id,
        )
        let message = llm.generate(context, sink=_ => ())
        assert_true(message.stop_reason is @agent_loop.StopReason::Stop)
        assert_eq(requests.length(), index + 1)
        guard requests[index]
          is { "model": String(sent_model), "input": input, .. } else {
          abort("request carried no input")
        }
        assert_eq(sent_model, model_id)
        json_inspect(input, content=[
          {
            "role": "user",
            "content": [
              { "type": "input_text", "text": "look" },
              {
                "type": "input_image",
                "detail": "auto",
                "image_url": "data:image/png;base64,aGVsbG8=",
              },
            ],
          },
          {
            "type": "function_call_output",
            "call_id": "call-1",
            "output": [
              { "type": "input_text", "text": "ok" },
              {
                "type": "input_image",
                "detail": "auto",
                "image_url": "data:image/png;base64,aGVsbG8=",
              },
            ],
          },
        ])
      }
    },
  )
}

///|
async test "image blocks downgrade to placeholder for non-vision models" {
  let requests : Array[Json] = []
  with_deepseek_mock(
    (body, conn) => {
      requests.push(body)
      respond_sse(conn, simple_completion_sse())
    },
    base_url => {
      let context : @agent_loop.Context = {
        system_prompt: "sys",
        messages: [
          @agent_loop.AgentMessage::User({
            content: [
              @agent_loop.InputMessageContent::Text("look"),
              @agent_loop.InputMessageContent::Image(
                data="aGVsbG8=",
                mime_type="image/png",
              ),
            ],
            timestamp: 1,
          }),
        ],
        tools: [],
        hosted_tools: [],
      }
      let llm = @deepseek.DeepSeekProvider(api_key="offline", base_url~).new_llm(
        "test-model",
      )
      let message = llm.generate(context, sink=_ => ())
      assert_true(message.stop_reason is @agent_loop.StopReason::Stop)
      assert_eq(requests.length(), 1)
      guard requests[0] is { "input": input, .. } else {
        abort("request carried no input")
      }
      json_inspect(input, content=[
        {
          "role": "user",
          "content": [
            { "type": "input_text", "text": "look" },
            {
              "type": "input_text",
              "text": "(image omitted: model does not support images)",
            },
          ],
        },
      ])
    },
  )
}

///|
async test "hosted search replays the result without a tool call signature" {
  let requests : Array[Json] = []
  with_deepseek_mock(
    (body, conn) => {
      requests.push(body)
      respond_sse(conn, hosted_search_sse())
    },
    base_url => {
      let provider = @deepseek.DeepSeekProvider(api_key="offline", base_url~)
      let flash = provider.new_llm("deepseek-flash")
      let user : @agent_loop.AgentMessage = User({
        content: [Text("Search for MoonBit")],
        timestamp: 1,
      })
      let context : @agent_loop.Context = {
        ..empty_context(),
        messages: [user],
        hosted_tools: [WebSearch, WebSearch],
        tools: [
          {
            name: "test_function",
            description: "A client-executed function",
            parameters: { "type": "object" },
            constrained_sampling: JsonSchema(strict=false),
            execution_mode: @agent_loop.ToolExecutionMode::Parallel,
          },
        ],
      }
      let first = flash.generate(context, sink=_ => ())
      assert_true(first.stop_reason is Stop)
      guard requests[0]
        is {
          "tools": [
            { "type": "deepseek_web_search", .. },
            { "type": "function", "name": "test_function", .. },
          ],
          ..
        } else {
        fail(
          "expected one Flash hosted declaration alongside the local function",
        )
      }
      guard first.content
        is [
          ToolCall(
            {
              id: "ws_1",
              name: "web_search",
              arguments: { "type": "search", "queries": ["MoonBit"], .. },
              provider_executed: true,
            },
            signature=Null,
          ),
          HostedToolResult(
            {
              tool_call_id: "ws_1",
              tool_name: "web_search",
              result: search_item,
            },
          ),
          Text("ok MoonBit", signature=text_item),
        ] else {
        fail("expected a completed web search followed by assistant text")
      }
      guard search_item
        is {
          "type": "web_search_call",
          "id": "ws_1",
          "status": "completed",
          "action": {
            "type": "search",
            "queries": ["MoonBit"],
            "sources": [
              {
                "url": "https://www.moonbitlang.com/",
                "title": "MoonBit",
                "snippet": "A programming language",
                ..
              },
            ],
            ..
          },
          ..
        } else {
        fail("expected the verbatim web-search item retained for replay")
      }
      guard text_item
        is {
          "content": [
            { "text": "ok", .. },
            { "annotations": [{ "type": "url_citation", .. }], .. },
          ],
          ..
        } else {
        fail("expected annotations attached to the original text part")
      }
      let second = flash.generate(
        {
          ..context,
          messages: [user, Assistant(first), user],
          hosted_tools: [],
        },
        sink=_ => (),
      )
      guard requests[1]
        is {
          "tools": [{ "type": "function", .. }],
          "input": [_, replayed_search, replayed_text, _],
          ..
        } else {
        fail("expected replay even when hosted search is disabled")
      }
      assert_eq(replayed_search, search_item)
      assert_eq(replayed_text, text_item)
      assert_eq(second.content[0].to_json(), first.content[0].to_json())
      let pro = provider.new_llm("deepseek-v4-pro")
      ignore(pro.generate({ ..context, tools: [], }, sink=_ => ()))
      guard requests[2] is { "tools": [{ "type": "web_search", .. }], .. } else {
        fail("expected Pro hosted declaration")
      }
    },
  )
}

///|
async test "hosted web fetch preserves the page signature only in the replayed result" {
  let requests : Array[Json] = []
  with_deepseek_mock(
    (body, conn) => {
      requests.push(body)
      respond_sse(conn, hosted_fetch_sse())
    },
    base_url => {
      let provider = @deepseek.DeepSeekProvider(api_key="offline", base_url~)
      let flash = provider.new_llm("deepseek-flash")
      let user : @agent_loop.AgentMessage = User({
        content: [Text("Summarize https://example.com")],
        timestamp: 1,
      })
      let context : @agent_loop.Context = {
        ..empty_context(),
        messages: [user],
        hosted_tools: [WebFetch],
      }
      let first = flash.generate(context, sink=_ => ())
      assert_true(first.stop_reason is Stop)
      guard requests[0]
        is { "tools": [{ "type": "deepseek_read_url", .. }], .. } else {
        fail("expected a Flash hosted web fetch declaration")
      }
      guard first.content
        is [
          ToolCall(
            {
              id: "srvtoolu_rl_1",
              name: "web_fetch",
              arguments: {
                "type": "open_page",
                "url": "https://example.com",
                ..
              },
              provider_executed: true,
            },
            signature=Null,
          ),
          HostedToolResult(
            {
              tool_call_id: "srvtoolu_rl_1",
              tool_name: "web_fetch",
              result: fetched_item,
            },
          ),
          ToolCall(
            {
              id: "srvtoolu_rl_2",
              name: "web_fetch",
              arguments: {
                "type": "open_page",
                "url": "https://blocked.example",
                ..
              },
              provider_executed: true,
            },
            signature=Null,
          ),
          HostedToolResult(
            {
              tool_call_id: "srvtoolu_rl_2",
              tool_name: "web_fetch",
              result: denied_item,
            },
          ),
          Text("ok", ..),
        ] else {
        fail(
          "expected a completed and a failed hosted web fetch before the text",
        )
      }
      guard fetched_item
        is {
          "type": "web_search_call",
          "id": "srvtoolu_rl_1",
          "status": "completed",
          "kind": "read_link",
          "page": {
            "url": "https://example.com",
            "title": "Example Domain",
            "published_at": "2026-01-02",
            ..
          },
          "signature": "encrypted-page",
          ..
        } else {
        fail("expected the fetched item with its page signature retained")
      }
      guard denied_item
        is {
          "type": "web_search_call",
          "id": "srvtoolu_rl_2",
          "status": "failed",
          "error": { "code": "url_not_allowed", .. },
          ..
        } else {
        fail("expected the denied item with its error retained")
      }
      let second = flash.generate(
        {
          ..context,
          messages: [user, Assistant(first), user],
          hosted_tools: [],
        },
        sink=_ => (),
      )
      guard requests[1]
        is {
          "tools": [],
          "input": [_, replayed_fetch, replayed_denied, replayed_text, _],
          ..
        } else {
        fail("expected replay even when hosted web fetch is disabled")
      }
      assert_eq(replayed_fetch, fetched_item)
      assert_eq(replayed_denied, denied_item)
      guard replayed_text
        is {
          "type": "message",
          "id": "msg_capture",
          "role": "assistant",
          "status": "completed",
          "content": [{ "type": "output_text", "text": "ok", .. }],
          ..
        } else {
        fail("expected the rebuilt text item on replay")
      }
      assert_eq(second.content[0].to_json(), first.content[0].to_json())
      let pro_error = try {
        ignore(
          provider
          .new_llm("deepseek-v4-pro")
          .generate({ ..context, tools: [], }, sink=_ => ()),
        )
        ""
      } catch {
        err => err.to_string()
      }
      assert_true(pro_error.contains("Hosted web fetch is unsupported"))
    },
  )
}
