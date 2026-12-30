///|
async test "acp v2 gives each session its own MCP server and cleans it up" {
  guard e2e_enabled() else { return }
  @async.with_timeout(120000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-mcp-")
      defer sandbox.drop()
      let start_dir = sandbox.root + "/start"
      let project_dir = sandbox.root + "/project"
      let other_dir = sandbox.root + "/other"
      for dir in [start_dir, project_dir, other_dir] {
        @xfs.create_dir(dir)
      }
      let script_path = sandbox.root + "/mock-mcp.sh"
      let pid_file = sandbox.root + "/pid"
      let start_log = sandbox.root + "/starts.log"
      let cwd_file = sandbox.root + "/started-cwd"
      @xfs.write_bytes_file(script_path, @utf8.encode(mcp_mock_script()))
      write_mcp_config(project_dir + "/.pim", {
        "mcpServers": {
          "mock": {
            "command": "sh",
            "args": [script_path],
            "env": {
              "PID_FILE": pid_file,
              "START_LOG": start_log,
              "CWD_FILE": cwd_file,
            },
            "timeout": 5,
          },
          "broken": {
            "command": "/definitely/missing/mcp-server",
            "timeout": 0.2,
          },
          "bad": { "args": [] },
        },
      })
      let mock = start_mock_provider(group, async fn(req, conn) {
        let text = last_user_text(req.body)
        if text.contains("with-mcp-1") || text.contains("with-mcp-2") {
          let expected = if text.contains("with-mcp-1") {
            "acp-mcp-1"
          } else {
            "acp-mcp-2"
          }
          if !has_tool_output(req.body) {
            let code = "const r = await tools.mcp__mock__echo({ text: \"" +
              expected +
              "\" }); text(r.content[0].text);"
            respond_sse(
              conn,
              tool_call_events("call_acp_mcp", "codemode", { "code": code }),
            )
          } else {
            respond_sse(conn, text_events("mcp", "mcp-done-" + expected))
          }
        } else {
          respond_sse(conn, text_events("nomcp", "no-mcp-done"))
        }
      })
      let env = sandbox.env(mock.base_url())
      env["PIM_TOOLS"] = "bash,codemode"
      let client = start_acp(group, ["acp"], env, start_dir)
      ignore(client.initialize_v2())
      let first = group.spawn(() => client.new_session(project_dir))
      let second = group.spawn(() => client.new_session(project_dir))
      let session_id = first.wait()
      let race_session = second.wait()
      assert_true(session_id != race_session)
      assert_eq(non_empty_lines(@xfs.read_text_file(start_log)).length(), 2)
      ignore(client.prompt(session_id, "offline-acp with-mcp-1"))
      client.wait_idle(session_id)
      assert_true(
        has_completed_content(client.updates(session_id), "acp-mcp-1"),
      )
      ignore(client.prompt(race_session, "offline-acp with-mcp-1"))
      client.wait_idle(race_session)
      ignore(
        client.request("session/resume", {
          "sessionId": session_id,
          "cwd": project_dir,
        }),
      )
      ignore(client.prompt(session_id, "offline-acp with-mcp-2"))
      wait_until(
        () => has_completed_content(client.updates(session_id), "acp-mcp-2"),
        "second mcp turn",
      )
      let other_session = client.new_session(other_dir)
      ignore(client.prompt(other_session, "offline-acp without-mcp"))
      client.wait_idle(other_session)
      for request in mock.requests {
        let text = last_user_text(request.body)
        if text.contains("without-mcp") {
          assert_false(
            instructions(request.body).contains(
              "### \u{60}mcp__mock__echo\u{60}",
            ),
          )
        } else if text.contains("with-mcp") {
          assert_true(
            instructions(request.body).contains(
              "### \u{60}mcp__mock__echo\u{60}",
            ),
          )
        }
      }
      let code = client.shutdown()
      assert_eq(code, 0)
      let starts = non_empty_lines(@xfs.read_text_file(start_log))
      assert_eq(starts.length(), 3)
      for line in starts {
        let pid = @string.parse_int(line)
        assert_false(process_alive(pid))
      }
      let pid = @string.parse_int(@xfs.read_text_file(pid_file).trim())
      assert_false(process_alive(pid))
      assert_eq(
        @xfs.read_text_file(cwd_file).trim().to_owned(),
        real_path(project_dir),
      )
      assert_true(
        client.stderr.contains("MCP server \"broken\" failed to connect"),
      )
      assert_true(client.stderr.contains("server \"bad\""))
    })
  })
}
