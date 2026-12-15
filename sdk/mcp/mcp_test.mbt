///|
let mock_stdio_script : String =
  #|const readline = require("node:readline");
  #|const fs = require("node:fs");
  #|if (process.env.MOCK_MCP_PIDFILE) {
  #|  fs.writeFileSync(process.env.MOCK_MCP_PIDFILE, String(process.pid));
  #|}
  #|const hang = process.env.MOCK_MCP_HANG === "1";
  #|const failConnect = process.env.MOCK_MCP_FAIL === "1";
  #|const rl = readline.createInterface({ input: process.stdin });
  #|function send(value) {
  #|  process.stdout.write(JSON.stringify(value) + "\n");
  #|}
  #|rl.on("line", (line) => {
  #|  if (!line.trim()) return;
  #|  let msg;
  #|  try { msg = JSON.parse(line); } catch { return; }
  #|  if (hang) return;
  #|  if (failConnect) process.exit(1);
  #|  if (msg.method === "server/discover") {
  #|    send({
  #|      jsonrpc: "2.0",
  #|      id: msg.id,
  #|      result: {
  #|        supportedVersions: ["2026-07-28"],
  #|        capabilities: { tools: {} },
  #|      },
  #|    });
  #|    return;
  #|  }
  #|  if (msg.method === "tools/list") {
  #|    send({
  #|      jsonrpc: "2.0",
  #|      id: msg.id,
  #|      result: {
  #|        tools: [
  #|          {
  #|            name: "echo",
  #|            description: "Echo text",
  #|            inputSchema: {
  #|              type: "object",
  #|              properties: { text: { type: "string" } },
  #|              required: ["text"],
  #|            },
  #|          },
  #|          {
  #|            name: "fail",
  #|            description: "Fail with tool error",
  #|            inputSchema: { type: "object", properties: {} },
  #|          },
  #|          {
  #|            name: "image",
  #|            description: "Return an image",
  #|            inputSchema: { type: "object", properties: {} },
  #|          },
  #|          {
  #|            name: "a-b",
  #|            description: "dash",
  #|            inputSchema: { type: "object", properties: {} },
  #|          },
  #|          {
  #|            name: "a_b",
  #|            description: "underscore",
  #|            inputSchema: { type: "object", properties: {} },
  #|          },
  #|          {
  #|            name: "x".repeat(90),
  #|            description: "long",
  #|            inputSchema: { type: "object", properties: {} },
  #|          },
  #|        ],
  #|      },
  #|    });
  #|    return;
  #|  }
  #|  if (msg.method === "tools/call") {
  #|    const name = msg.params.name;
  #|    const args = msg.params.arguments || {};
  #|    if (name === "echo") {
  #|      send({
  #|        jsonrpc: "2.0",
  #|        id: msg.id,
  #|        result: {
  #|          content: [{ type: "text", text: String(args.text ?? "") }],
  #|          structuredContent: { echoed: args.text ?? null },
  #|          isError: false,
  #|        },
  #|      });
  #|    } else if (name === "fail") {
  #|      send({
  #|        jsonrpc: "2.0",
  #|        id: msg.id,
  #|        result: {
  #|          content: [{ type: "text", text: "boom" }],
  #|          structuredContent: { reason: "bad" },
  #|          isError: true,
  #|        },
  #|      });
  #|    } else if (name === "image") {
  #|      send({
  #|        jsonrpc: "2.0",
  #|        id: msg.id,
  #|        result: {
  #|          content: [{ type: "image", data: "aGk=", mimeType: "image/png" }],
  #|          isError: false,
  #|        },
  #|      });
  #|    } else {
  #|      send({
  #|        jsonrpc: "2.0",
  #|        id: msg.id,
  #|        result: {
  #|          content: [{ type: "text", text: name }],
  #|          isError: false,
  #|        },
  #|      });
  #|    }
  #|  }
  #|});
  #|

///|
fn write_mock_script(dir : String) -> String raise {
  let path = "\{dir}/mock-mcp.cjs"
  @coding_agent.write_bytes_file(path, @utf8.encode(mock_stdio_script))
  path
}

///|
fn stdio_config(
  name : String,
  script : String,
  env : Map[String, String],
  timeout_seconds : Double,
) -> @mcp.McpServerConfig {
  @mcp.McpServerConfig::{
    name,
    description: "",
    enabled: true,
    timeout_seconds,
    transport: @mcp.McpTransport::Stdio(
      command="node",
      args=[script],
      env~,
      cwd=None,
    ),
  }
}

///|
fn find_tool(
  tools : Array[@tools.ToolDefinition],
  label : String,
) -> @tools.ToolDefinition raise {
  for tool in tools {
    if tool.label == label {
      return tool
    }
  }
  fail(
    "missing tool \{label}; have \{tools.map(tool => tool.label).join(", ")}",
  )
}

///|
fn result_text(result : @agent_loop.ToolResult) -> String {
  let parts : Array[String] = []
  for item in result.content {
    if item is @agent_loop.InputMessageContent::Text(text) {
      parts.push(text)
    }
  }
  if parts.is_empty() {
    Json(result.content).stringify()
  } else {
    parts.join("")
  }
}

///|
async fn pid_is_alive(pid : String) -> Bool {
  let result = @process.run("sh", ["-c", "kill -0 \{pid} 2>/dev/null"])
  result.exit_code == 0
}

///|
async fn wait_pid_gone(pid : String, timeout_ms : Int32) -> Bool {
  let deadline = @async.now() + timeout_ms.to_int64()
  while pid_is_alive(pid) {
    if @async.now() >= deadline {
      return false
    }
    @async.sleep(10)
  }
  true
}

///|
async test "mcp stdio connects lists tools calls results and closes child" {
  let dir = @coding_agent.create_temp_dir("pim-mcp-stdio-")
  defer @coding_agent.remove_dir(dir)
  let script = write_mock_script(dir)
  let pid_file = "\{dir}/pid"
  let env : Map[String, String] = { "MOCK_MCP_PIDFILE": pid_file }
  let config = stdio_config("mock", script, env, 5.0)
  @async.with_task_group(group => {
    let manager = @mcp.McpManager::connect([config], group~)
    assert_true(manager.errors().is_empty(), msg=manager.errors().join("\n"))
    let tools = manager.tools()
    assert_eq(tools.length(), 6)
    assert_true(
      tools.iter().all(tool => tool.exposure is @tools.ToolExposure::Codemode),
    )
    let echo = find_tool(tools, "mock/echo")
    assert_eq(echo.name, "mcp__mock__echo")
    let echoed = (echo.execute)("call-echo", { "text": "hello" }, (_, _) => ())
    assert_false(echoed.is_error)
    assert_eq(result_text(echoed), "hello")
    guard echoed.structured_content
      is Some(
        {
          "content": [_],
          "structuredContent": { "echoed": "hello", .. },
          "isError": False,
          ..
        },
      ) else {
      fail(
        "unexpected structured content: \{echoed.structured_content.unwrap_or(Json::null()).stringify()}",
      )
    }
    let fail_tool = find_tool(tools, "mock/fail")
    let failed = (fail_tool.execute)("call-fail", {}, (_, _) => ())
    assert_true(failed.is_error)
    assert_eq(result_text(failed), "boom")
    guard failed.structured_content
      is Some(
        {
          "content": [{ "type": "text", "text": "boom", .. }],
          "structuredContent": { "reason": "bad", .. },
          "isError": True,
          ..
        },
      ) else {
      fail("error tool result must keep the full CallToolResult")
    }
    let image_tool = find_tool(tools, "mock/image")
    let image = (image_tool.execute)("call-image", {}, (_, _) => ())
    assert_false(image.is_error)
    guard image.content
      is [
        @agent_loop.InputMessageContent::Image(
          data="aGk=",
          mime_type="image/png",
        ),
      ] else {
      fail("expected image content: \{Json(image.content).stringify()}")
    }
    let dash = find_tool(tools, "mock/a-b")
    let underscore = find_tool(tools, "mock/a_b")
    assert_true(dash.name != underscore.name)
    assert_true(dash.name != "mcp__mock__a_b")
    assert_true(underscore.name != "mcp__mock__a_b")
    assert_true(dash.name.has_prefix("mcp__mock__a_b_"))
    assert_true(underscore.name.has_prefix("mcp__mock__a_b_"))
    let long_tools = tools.filter(tool => tool.label.contains("mock/xxx"))
    assert_eq(long_tools.length(), 1)
    assert_eq(long_tools[0].name.length(), 64)
    let image_tool_name = image_tool.name
    assert_true(image_tool_name.length() <= 64)
    manager.close()
  })
  let pid = @coding_agent.read_text_file(pid_file).trim().to_owned()
  assert_true(
    wait_pid_gone(pid, 2000),
    msg="stdio child must be terminated on close",
  )
}

///|
async test "mcp connection timeout skips failed server without blocking others" {
  let dir = @coding_agent.create_temp_dir("pim-mcp-timeout-")
  defer @coding_agent.remove_dir(dir)
  let script = write_mock_script(dir)
  let hang_pid_file = "\{dir}/hang.pid"
  let hang = @mcp.McpServerConfig::{
    name: "hang",
    description: "",
    enabled: true,
    timeout_seconds: 1.0,
    transport: @mcp.McpTransport::Stdio(
      command="sh",
      args=[
        "-c", "echo $$ > \"$1\"; exec sleep 60", "pim-mcp-hang", hang_pid_file,
      ],
      env={},
      cwd=None,
    ),
  }
  let failing_env : Map[String, String] = { "MOCK_MCP_FAIL": "1" }
  let failing = stdio_config("failing", script, failing_env, 5.0)
  let started = @async.now()
  @async.with_task_group(group => {
    let manager = @mcp.McpManager::connect(
      [hang, failing, stdio_config("good", script, {}, 5.0)],
      group~,
    )
    let errors = manager.errors()
    assert_eq(errors.length(), 2)
    assert_true(
      errors.iter().any(error => error.contains("\"hang\" failed to connect")),
    )
    assert_true(
      errors
      .iter()
      .any(error => error.contains("\"failing\" failed to connect")),
    )
    let tools = manager.tools()
    assert_eq(tools.length(), 6)
    assert_true(tools.iter().any(tool => tool.name == "mcp__good__echo"))
    manager.close()
  })
  let elapsed = @async.now() - started
  assert_true(
    elapsed < 8000,
    msg="connection timeout took too long: \{elapsed}ms",
  )
  assert_true(
    @coding_agent.path_exists(hang_pid_file),
    msg="hang server did not start before timing out",
  )
  let pid = @coding_agent.read_text_file(hang_pid_file).trim().to_owned()
  assert_true(
    wait_pid_gone(pid, 2000),
    msg="timed out stdio child must be terminated",
  )
}

///|
fn parse_content_length(head : String) -> Int32 {
  let lower = head.to_lower()
  let marker = "content-length:"
  match lower.find(marker) {
    None => 0
    Some(start) => {
      let value = lower[start + marker.length():].trim()
      let mut result = 0
      for c in value {
        if c is ('0'..<='9') {
          result = result * 10 + (c.to_int() - '0'.to_int())
        } else {
          break
        }
      }
      result
    }
  }
}

///|
async fn read_http_request(conn : @socket.Tcp) -> String? {
  let head_bytes = conn.read_until(b"\r\n\r\n") catch { _ => return None }
  guard head_bytes is Some(bytes) else { return None }
  let head = @utf8.decode(bytes)
  let length = parse_content_length(head)
  if length <= 0 {
    return Some("")
  }
  let body = conn.read_exactly(length) catch { _ => return None }
  Some(@utf8.decode(body))
}

///|
fn http_json_response(body : Json) -> String {
  let text = body.stringify()
  let bytes = @utf8.encode(text)
  "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \{bytes.length()}\r\nConnection: close\r\n\r\n\{text}"
}

///|
async test "mcp streamable http connects calls tools with headers" {
  let server = @socket.TcpServer::TcpServer(
    @socket.Addr::parse("127.0.0.1:48231"),
    reuse_addr=true,
  )
  defer server.close()
  let config = @mcp.McpServerConfig::{
    name: "web",
    description: "",
    enabled: true,
    timeout_seconds: 5.0,
    transport: @mcp.McpTransport::Http(url="http://127.0.0.1:48231/mcp", headers=[
      ("X-Test", "secret"),
    ]),
  }
  @async.with_timeout(5000, () => {
    @async.with_task_group(group => {
      let serving = group.spawn(() => {
        while true {
          let conn = server.accept() catch { _ => break }
          let request = read_http_request(conn) catch { _ => None }
          match request {
            None => ()
            Some(body) => {
              let seen_header = true
              let parsed = @json.parse(body) catch { _ => Json::null() }
              match parsed {
                Object(obj) =>
                  match (obj.get("id"), obj.get("method")) {
                    (Some(id), Some(String("server/discover"))) =>
                      conn.write(
                        @utf8.encode(
                          http_json_response({
                            "jsonrpc": "2.0",
                            "id": id,
                            "result": {
                              "supportedVersions": ["2026-07-28"],
                              "capabilities": { "tools": {} },
                            },
                          }),
                        ),
                      ) catch {
                        _ => ()
                      }
                    (Some(id), Some(String("tools/list"))) =>
                      conn.write(
                        @utf8.encode(
                          http_json_response({
                            "jsonrpc": "2.0",
                            "id": id,
                            "result": {
                              "tools": [
                                {
                                  "name": "echo",
                                  "description": "Echo",
                                  "inputSchema": {
                                    "type": "object",
                                    "properties": {
                                      "text": { "type": "string" },
                                    },
                                  },
                                },
                              ],
                            },
                          }),
                        ),
                      ) catch {
                        _ => ()
                      }
                    (Some(id), Some(String("tools/call"))) => {
                      let text = match obj.get("params") {
                        Some({ "arguments": { "text": String(text), .. }, .. }) =>
                          if seen_header {
                            "\{text}:secret"
                          } else {
                            text
                          }
                        _ => "missing"
                      }
                      conn.write(
                        @utf8.encode(
                          http_json_response({
                            "jsonrpc": "2.0",
                            "id": id,
                            "result": {
                              "content": [{ "type": "text", "text": text }],
                              "isError": false,
                            },
                          }),
                        ),
                      ) catch {
                        _ => ()
                      }
                    }
                    _ => ()
                  }
                _ => ()
              }
            }
          }
          conn.close()
        }
      })
      let manager = @mcp.McpManager::connect([config], group~)
      assert_true(manager.errors().is_empty(), msg=manager.errors().join("\n"))
      let tools = manager.tools()
      assert_eq(tools.length(), 1)
      assert_eq(tools[0].name, "mcp__web__echo")
      let result = (tools[0].execute)("call-web", { "text": "hi" }, (_, _) => ())
      assert_false(result.is_error)
      assert_eq(result_text(result), "hi:secret")
      manager.close()
      serving.cancel()
      ignore(serving.wait() catch { _ => () })
    })
  })
}

///|
async test "mcp codemode resolves error CallToolResult instead of rejecting" {
  let dir = @coding_agent.create_temp_dir("pim-mcp-codemode-")
  defer @coding_agent.remove_dir(dir)
  let script = write_mock_script(dir)
  let config = stdio_config("mock", script, {}, 5.0)
  @async.with_task_group(group => {
    let manager = @mcp.McpManager::connect([config], group~)
    let tools = manager.tools()
    let codemode = @coding_agent.new_codemode_tool_definition(tools~)
    defer @coding_agent.close_codemode_sidecar()
    let fail_tool = find_tool(tools, "mock/fail")
    let code = "const r = await tools.\{fail_tool.name}({}); text(JSON.stringify(r));"
    let result = (codemode.execute)("call-codemode", { "code": code }, (_, _) => {
      ()
    })
    assert_false(result.is_error, msg=result_text(result))
    let text = result_text(result)
    assert_true(text.contains("\"isError\":true"), msg=text)
    assert_true(text.contains("\"reason\":\"bad\""), msg=text)
    assert_true(text.contains("\"content\":"), msg=text)
    manager.close()
  })
}
