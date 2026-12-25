///|
async test "ask agent codemode tool runs a script over ws" {
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.local_addr().port
    group.spawn_bg(() => {
      defer server.close()
      let conn = server.accept()
      defer conn.close()
      let request = conn.read_request()
      let ws = @websocket.Conn::from_http_server(request, conn)
      defer ws.close()
      try {
        while true {
          let msg = ws.recv()
          let frame = @json.parse(msg.text.read_all())
          if frame is { "close": True, .. } {
            continue
          }
          guard frame is { "stream_id": id, "data": data, .. } else {
            fail("bad frame")
          }
          if data is { "type": "result", .. } {
            continue
          }
          ws.send_text(
            (
              {
                "stream_id": id,
                "data": [
                  { "type": "done", "ok": true, "value": "42", "writes": "[]" },
                ],
              } : Json).stringify(),
          )
          ws.send_text(({ "stream_id": id, "close": true } : Json).stringify())
        }
      } catch {
        _ => ()
      }
    })
    let result = @ask_agent.with_ws_streams(url="ws://127.0.0.1:\{port}", streams => {
      let tool = @ask_agent.new_codemode_tool_definition(streams, tools=[], now=() => {
        0L
      })
      (tool.execute)("call-1", { "code": "return 42" }, (_, _) => ())
    })
    assert_false(result.is_error)
    guard result.content
      is [
        @agent_loop.InputMessageContent::Text(header),
        @agent_loop.InputMessageContent::Text(text),
      ] else {
      fail("unexpected content")
    }
    assert_eq(header, "Script completed\nWall time 0.0 seconds\nOutput:\n")
    assert_eq(text, "42")
  })
}

///|
struct AskPromptCapturingLLM {
  prompts : Array[String]
}

///|
impl @agent_loop.LLM for AskPromptCapturingLLM with fn generate(
  self : AskPromptCapturingLLM,
  context : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  self.prompts.push(context.system_prompt)
  let message = @faux.faux_message([@faux.faux_text("ok")])
  sink(@agent_loop.Start(partial=message))
  message
}

///|
async test "ask agent session installs the codemode system prompt section" {
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    let port = server.local_addr().port
    group.spawn_bg(() => {
      defer server.close()
      let conn = server.accept()
      defer conn.close()
      let request = conn.read_request()
      let ws = @websocket.Conn::from_http_server(request, conn)
      defer ws.close()
      try {
        while true {
          ignore(ws.recv())
        }
      } catch {
        _ => ()
      }
    })
    @ask_agent.with_ws_streams(url="ws://127.0.0.1:\{port}", streams => {
      let llm = AskPromptCapturingLLM::{ prompts: [], }
      let search = @tools.ToolDefinition::new(
        name="search",
        description="Search documents",
        parameters={ "type": "object", "properties": {} },
        execute=(_, _, _) => {
          content: [],
          details: {},
          is_error: false,
          structured_content: None,
          usage: None,
        },
        exposure=@tools.ToolExposure::Codemode,
      )
      let session = @ask_agent.new_ask_agent_session(
        llm,
        streams,
        system_prompt_contributes=[_ => "Custom ask prompt."],
        tools=[search],
        active_tools=[@ask_agent.CODEMODE_TOOL_NAME],
      )
      session.prompt([{ content: [Text("hi")], timestamp: 1, }])
      let prompt = llm.prompts[0]
      assert_true(prompt.contains("Custom ask prompt."))
      assert_true(prompt.contains("<codemode>"))
      assert_true(prompt.contains("### `search`"))
      assert_true(prompt.contains("declare const tools"))
    })
  })
}

///|
impl @agent_loop.LLM for AskPromptCapturingLLM with fn model_info(_) {
  @agent_loop.ModelInfo::ModelInfo()
}
