///|
async test "print mode calls MCP tools through codemode and stops the server on exit" {
  guard e2e_enabled() else { return }
  @async.with_timeout(90000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-print-mcp-")
      defer sandbox.drop()
      let script_path = sandbox.root + "/mock-mcp.sh"
      let pid_file = sandbox.root + "/pid"
      @xfs.write_bytes_file(script_path, @utf8.encode(mcp_mock_script()))
      let config : Json = {
        "mcpServers": {
          "mock": {
            "command": "sh",
            "args": [script_path],
            "env": {
              "MOCK_MCP_TAG": "\u{24}{PIM_MCP_TAG}",
              "PID_FILE": pid_file,
            },
            "timeout": 5,
          },
          "broken": {
            "command": "/definitely/missing/mcp-server",
            "timeout": 0.2,
          },
        },
      }
      @xfs.write_bytes_file(
        sandbox.config_dir + "/mcp.json",
        @utf8.encode(config.stringify()),
      )
      let code = "const ok = await tools.mcp__mock__echo({ text: \"hello\" });\n" +
        "text(ok.content[0].text + \":\" + ok.isError + \":\" + ok.structuredContent.tag);\n" +
        "const bad = await tools.mcp__mock__fail({});\n" +
        "text(bad.content[0].text + \":\" + bad.isError + \":\" + bad.structuredContent.reason);"
      let mock = start_mock_provider(group, async fn(req, conn) {
        if has_tool_output(req.body) {
          respond_sse(conn, text_events("mcp", "mcp-done"))
        } else {
          respond_sse(
            conn,
            tool_call_events("call_mcp", "codemode", { "code": code }),
          )
        }
      })
      let env = sandbox.env(mock.base_url())
      env["PIM_MCP_TAG"] = "from-env"
      let out = run_pim(
        ["--no-session", "--tools", "bash,codemode", "-p", "offline-mcp"],
        env,
        sandbox.workspace,
      )
      assert_eq(out.code, 0)
      assert_eq(out.stdout.trim(), "mcp-done")
      let instr = instructions(mock.requests[0].body)
      assert_true(instr.contains("<codemode>"))
      assert_true(instr.contains("### \u{60}mcp__mock__echo\u{60}"))
      assert_true(instr.contains("### \u{60}mcp__mock__fail\u{60}"))
      let tool_output = json_get(mock.requests[1].body, "input").stringify()
      assert_true(tool_output.contains("hello:false:from-env"))
      assert_true(tool_output.contains("boom:true:bad"))
      assert_true(
        out.stderr.contains("MCP server \"broken\" failed to connect"),
      )
      let pid = @string.parse_int(@xfs.read_text_file(pid_file).trim())
      assert_false(process_alive(pid))
    })
  })
}
