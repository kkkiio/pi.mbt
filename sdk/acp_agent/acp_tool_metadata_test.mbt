///|
fn last_title(updates : Array[Json]) -> String raise {
  let mut title = ""
  for update in updates {
    if json_has(update, "title") {
      title = json_str(update, "title")
    }
  }
  title
}

///|
async test "codemode tool calls report execute kind and a code summary title" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let code = "const total = rows.length()\nreturn total\n"
      let llm = ScriptedLLM::new([
        reply_tool("call_codemode", @coding_agent.CODEMODE_TOOL_NAME, {
          "code": code,
        }),
        reply_text("done"),
      ])
      let client = start_acp_test(
        group,
        test_config(llm, active_tools=[@coding_agent.CODEMODE_TOOL_NAME]),
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session("/tmp")
      ignore(client.prompt(session_id, "count rows"))
      client.wait_idle(session_id)
      let updates = updates_of(client.updates(session_id), "tool_call_update")
      guard updates is [first, ..] else { fail("expected tool call updates") }
      assert_eq(json_str(first, "kind"), "execute")
      assert_eq(last_title(updates), "const total = rows.length()")
    })
  })
}

///|
async test "codemode title truncates long code and falls back to the tool name" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let long_line = "const value = " + repeated_x(100)
      let llm = ScriptedLLM::new([
        reply_tool("call_codemode_long", @coding_agent.CODEMODE_TOOL_NAME, {
          "code": long_line,
        }),
        reply_text("done"),
        reply_tool("call_codemode_blank", @coding_agent.CODEMODE_TOOL_NAME, {
          "code": "\n  \n",
        }),
        reply_text("done"),
      ])
      let client = start_acp_test(
        group,
        test_config(llm, active_tools=[@coding_agent.CODEMODE_TOOL_NAME]),
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session("/tmp")
      ignore(client.prompt(session_id, "first"))
      client.wait_idle(session_id)
      ignore(client.prompt(session_id, "second"))
      client.wait_idle(session_id, count=2)
      let updates = updates_of(client.updates(session_id), "tool_call_update")
      let mut long_title = ""
      let mut blank_title = ""
      for update in updates {
        if !json_has(update, "title") {
          continue
        }
        let id = json_str(update, "toolCallId")
        let title = json_str(update, "title")
        if id == "call_codemode_long" {
          long_title = title
        }
        if id == "call_codemode_blank" {
          blank_title = title
        }
      }
      assert_true(long_title.has_prefix("const value = "))
      assert_true(long_title.has_suffix("…"))
      assert_eq(long_title.length(), 81)
      assert_eq(blank_title, @coding_agent.CODEMODE_TOOL_NAME)
    })
  })
}
