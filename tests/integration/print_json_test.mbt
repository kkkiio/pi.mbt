///|
fn json_mode_mock() -> async (MockRequest, @core_http.ServerConnection) -> Unit {
  async fn(req, conn) {
    if has_tool_output(req.body) {
      respond_sse(conn, text_events("json", "pim-offline\n\"complete\""))
    } else {
      respond_sse(
        conn,
        tool_call_events("call_offline", "bash", {
          "command": "echo pim-offline",
        }),
      )
    }
  }
}

///|
async test "print json mode streams the agent event contract" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-print-json-")
      defer sandbox.drop()
      @xfs.create_dir(sandbox.xdg_config + "/agents")
      @xfs.write_bytes_file(
        sandbox.xdg_config + "/agents/AGENTS.md",
        @utf8.encode("Global guidance from XDG."),
      )
      let mock = start_mock_provider(group, json_mode_mock())
      let out = run_pim(
        ["--no-session", "--mode", "json", "-p", "offline-json"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      assert_eq(out.code, 0)
      assert_true(out.stdout.has_suffix("\n"))
      let events = parse_jsonl(out.stdout)
      assert_true(events.length() > 0)
      assert_eq(json_str(events[0], "type"), "agent_start")
      let last = events[events.length() - 1]
      assert_eq(json_str(last, "type"), "agent_settled")
      assert_true(last is { "aborted": False, .. })
      let replies : Array[Json] = []
      let tool_results : Array[Json] = []
      let mut saw_tool_start = false
      let mut saw_tool_end = false
      let mut saw_text_delta = false
      for event in events {
        let kind = json_str(event, "type")
        if kind == "tool_execution_start" {
          saw_tool_start = true
        } else if kind == "tool_execution_end" {
          saw_tool_end = true
        } else if kind == "message_update" {
          if event
            is { "assistantMessageEvent": { "type": String(name), .. }, .. } &&
            name == "text_delta" {
            saw_text_delta = true
          }
        } else if event is { "type": "message_end", "message": message, .. } {
          if json_str(message, "role") == "assistant" {
            replies.push(message)
          } else if json_str(message, "role") == "toolResult" {
            tool_results.push(message)
          }
        }
      }
      assert_true(saw_tool_start && saw_tool_end && saw_text_delta)
      assert_eq(replies.length(), 2)
      assert_eq(json_str(replies[0], "stopReason"), "toolUse")
      assert_eq(json_str(replies[1], "stopReason"), "stop")
      assert_eq(
        json_str(json_array_get(json_get(replies[1], "content"), 0), "text"),
        "pim-offline\n\"complete\"",
      )
      assert_eq(tool_results.length(), 1)
      assert_eq(json_str(tool_results[0], "toolName"), "bash")
      assert_true(
        json_str(
          json_array_get(json_get(tool_results[0], "content"), 0),
          "text",
        ).contains("pim-offline"),
      )
      assert_eq(mock.requests.length(), 2)
      let first = mock.requests[0]
      assert_eq(first.path, "/v1/responses")
      assert_eq(json_get(first.body, "stream"), Json::boolean(true))
      let prompt_instructions = instructions(first.body)
      assert_true(prompt_instructions.contains("<global_context>"))
      assert_true(prompt_instructions.contains("Global guidance from XDG."))
      let input = json_get(first.body, "input")
      assert_eq(json_array_length(input), 1)
      let user_item = json_array_get(input, 0)
      assert_eq(json_str(user_item, "role"), "user")
      assert_eq(json_get(user_item, "content"), [
        { "type": "input_text", "text": "offline-json" },
      ])
      assert_eq(count_tools_of_type(first.body, "deepseek_web_search"), 1)
      assert_eq(count_tools_of_type(first.body, "deepseek_read_url"), 1)
      let names = tool_names(first.body)
      assert_true(names.contains("bash") && names.contains("codemode"))
      assert_true(
        tool_description(first.body, "bash").contains(
          "Codemode: \u{60}tools.bash(args)\u{60}",
        ),
      )
      let second = mock.requests[1]
      let second_input = json_get(second.body, "input")
      assert_eq(
        json_array_get(second_input, json_array_length(second_input) - 1),
        {
          "type": "function_call_output",
          "call_id": "call_offline",
          "output": [{ "type": "input_text", "text": "pim-offline\n" }],
        },
      )
    })
  })
}

///|
priv struct ToolsCase {
  args : Array[String]
  web_search : Bool
  web_fetch : Bool
  codemode : Bool
}

///|
async test "tools selection shapes the provider request" {
  guard e2e_enabled() else { return }
  @async.with_timeout(90000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-print-tools-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, json_mode_mock())
      let cases : Array[ToolsCase] = [
        { args: [], web_search: true, web_fetch: true, codemode: true, },
        {
          args: ["--tools", "bash,codemode"],
          web_search: false,
          web_fetch: false,
          codemode: true,
        },
        {
          args: ["--tools", "bash,web_search"],
          web_search: true,
          web_fetch: false,
          codemode: false,
        },
        {
          args: ["--tools", "bash,web_fetch"],
          web_search: false,
          web_fetch: true,
          codemode: false,
        },
      ]
      for index, case in cases {
        let args : Array[String] = ["--no-session", "--mode", "json"]
        args.append(case.args)
        args.push("-p")
        args.push("offline-json")
        let out = run_pim(args, sandbox.env(mock.base_url()), sandbox.workspace)
        assert_eq(out.code, 0)
        let body = mock.requests[index * 2].body
        assert_eq(
          count_tools_of_type(body, "deepseek_web_search"),
          if case.web_search {
            1
          } else {
            0
          },
        )
        assert_eq(
          count_tools_of_type(body, "deepseek_read_url"),
          if case.web_fetch {
            1
          } else {
            0
          },
        )
        let names = tool_names(body)
        assert_eq(names.contains("codemode"), case.codemode)
        assert_eq(
          tool_description(body, "bash").contains(
            "Codemode: \u{60}tools.bash(args)\u{60}",
          ),
          case.codemode,
        )
        assert_true(names.contains("bash"))
      }
      assert_eq(mock.requests.length(), 8)
    })
  })
}
