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
  #|            name: "resource",
  #|            description: "Return resources",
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
  #|    } else if (name === "resource") {
  #|      send({
  #|        jsonrpc: "2.0",
  #|        id: msg.id,
  #|        result: {
  #|          content: [
  #|            {
  #|              type: "resource",
  #|              resource: {
  #|                uri: "file:///tmp/note.txt",
  #|                name: "note.txt",
  #|                text: "hello",
  #|              },
  #|            },
  #|            {
  #|              type: "resource",
  #|              resource: {
  #|                uri: "file:///tmp/chart.png",
  #|                name: "chart.png",
  #|                blob: "aGk=",
  #|                mimeType: "image/png",
  #|              },
  #|            },
  #|          ],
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
  @xfs.write_bytes_file(path, @utf8.encode(mock_stdio_script))
  path
}

///|
fn stdio_config(
  name : String,
  script : String,
  env : Map[String, String],
  timeout_seconds : Double,
) -> @local.LocalMcpServerConfig {
  @local.LocalMcpServerConfig::{
    name,
    description: "",
    enabled: true,
    timeout_seconds,
    command: "node",
    args: [script],
    env,
    cwd: None,
    exposure: @mcp.McpExposure::Codemode,
    tool_exposure: {},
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
  let dir = @xfs.create_temp_dir("pim-mcp-stdio-")
  defer @xfs.remove_dir(dir)
  let script = write_mock_script(dir)
  let pid_file = "\{dir}/pid"
  let env : Map[String, String] = { "MOCK_MCP_PIDFILE": pid_file }
  let config = stdio_config("mock", script, env, 5.0)
  @async.with_task_group(group => {
    let manager = @local.LocalMcpManager::connect([config], group~)
    assert_true(manager.errors().is_empty(), msg=manager.errors().join("\n"))
    let tools = manager.tools()
    assert_eq(tools.length(), 7)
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
    let resource_tool = find_tool(tools, "mock/resource")
    let resources = (resource_tool.execute)("call-resource", {}, (_, _) => ())
    json_inspect(resources, content={
      "content": [
        {
          "type": "text",
          "text": "\n[Embedded Context] note.txt (file:///tmp/note.txt)\nhello",
        },
        {
          "type": "text",
          "text": "Image chart.png (file:///tmp/chart.png) [image/png]",
        },
        { "type": "image", "data": "aGk=", "mimeType": "image/png" },
      ],
      "details": { "server": "mock", "tool": "resource" },
      "isError": false,
      "usage": null,
    })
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
  let pid = @xfs.read_text_file(pid_file).trim().to_owned()
  assert_true(
    wait_pid_gone(pid, 2000),
    msg="stdio child must be terminated on close",
  )
}

///|
async test "mcp connection timeout skips failed server without blocking others" {
  let dir = @xfs.create_temp_dir("pim-mcp-timeout-")
  defer @xfs.remove_dir(dir)
  let script = write_mock_script(dir)
  let hang_pid_file = "\{dir}/hang.pid"
  let hang = @local.LocalMcpServerConfig::{
    name: "hang",
    description: "",
    enabled: true,
    timeout_seconds: 1.0,
    command: "sh",
    args: [
      "-c", "echo $$ > \"$1\"; exec sleep 60", "pim-mcp-hang", hang_pid_file,
    ],
    env: {},
    cwd: None,
    exposure: @mcp.McpExposure::Codemode,
    tool_exposure: {},
  }
  let failing_env : Map[String, String] = { "MOCK_MCP_FAIL": "1" }
  let failing = stdio_config("failing", script, failing_env, 5.0)
  let started = @async.now()
  @async.with_task_group(group => {
    let manager = @local.LocalMcpManager::connect(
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
    assert_eq(tools.length(), 7)
    assert_true(tools.iter().any(tool => tool.name == "mcp__good__echo"))
    manager.close()
  })
  let elapsed = @async.now() - started
  assert_true(
    elapsed < 8000,
    msg="connection timeout took too long: \{elapsed}ms",
  )
  assert_true(
    @xfs.path_exists(hang_pid_file),
    msg="hang server did not start before timing out",
  )
  let pid = @xfs.read_text_file(hang_pid_file).trim().to_owned()
  assert_true(
    wait_pid_gone(pid, 2000),
    msg="timed out stdio child must be terminated",
  )
}

///|
async test "mcp codemode resolves error CallToolResult instead of rejecting" {
  let dir = @xfs.create_temp_dir("pim-mcp-codemode-")
  defer @xfs.remove_dir(dir)
  let script = write_mock_script(dir)
  let config = stdio_config("mock", script, {}, 5.0)
  @async.with_task_group(group => {
    let manager = @local.LocalMcpManager::connect([config], group~)
    let tools = manager.tools()
    let codemode = @coding_agent.new_codemode_tool_definition(tools~)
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

///|
async test "mcp stdio follows tools/list pagination" {
  let dir = @xfs.create_temp_dir("pim-mcp-pagination-")
  defer @xfs.remove_dir(dir)
  let script = "\{dir}/paginate.cjs"
  @xfs.write_bytes_file(
    script,
    @utf8.encode(
      (
        #|const readline = require("node:readline");
        #|const rl = readline.createInterface({ input: process.stdin });
        #|function send(value) { process.stdout.write(JSON.stringify(value) + "\n"); }
        #|rl.on("line", (line) => {
        #|  let msg;
        #|  try { msg = JSON.parse(line); } catch { return; }
        #|  if (msg.method === "server/discover") {
        #|    send({ jsonrpc: "2.0", id: msg.id, result: {
        #|      supportedVersions: ["2026-07-28"], capabilities: { tools: {} },
        #|    }});
        #|    return;
        #|  }
        #|  if (msg.method === "tools/list") {
        #|    const cursor = msg.params && msg.params.cursor;
        #|    if (!cursor) {
        #|      send({ jsonrpc: "2.0", id: msg.id, result: {
        #|        tools: [{ name: "first", inputSchema: { type: "object" } }],
        #|        nextCursor: "page-2",
        #|      }});
        #|    } else {
        #|      send({ jsonrpc: "2.0", id: msg.id, result: {
        #|        tools: [{ name: "second", inputSchema: { type: "object" } }],
        #|      }});
        #|    }
        #|  }
        #|});
      ),
    ),
  )
  let config = @local.LocalMcpServerConfig::{
    name: "pages",
    description: "",
    enabled: true,
    timeout_seconds: 5.0,
    command: "node",
    args: [script],
    env: {},
    cwd: None,
    exposure: @mcp.McpExposure::Codemode,
    tool_exposure: {},
  }
  @async.with_task_group(group => {
    let manager = @local.LocalMcpManager::connect([config], group~)
    assert_true(manager.errors().is_empty(), msg=manager.errors().join("\n"))
    let tools = manager.tools()
    assert_eq(tools.length(), 2)
    assert_eq(tools.map(tool => tool.name), [
      "mcp__pages__first", "mcp__pages__second",
    ])
    manager.close()
  })
}
