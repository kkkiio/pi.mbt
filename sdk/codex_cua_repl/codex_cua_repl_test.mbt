///|
fn write_text(path : String, text : String) -> Unit raise {
  @xfs.write_bytes_file(path, @utf8.encode(text))
}

///|
fn make_fake_app(dir : String) -> (String, String, String) raise {
  let app = "\{dir}/ChatGPT.app"
  let bin = "\{app}/Contents/Resources/cua_node/bin"
  @xfs.create_dir(bin)
  let node = "\{bin}/node"
  let node_repl = "\{bin}/node_repl"
  write_text(node, "fake-node")
  write_text(node_repl, "fake-node-repl")
  (app, node, node_repl)
}

///|
fn make_plugin_config(
  codex_home : String,
  version : String,
  server : Json,
) -> Unit raise {
  let dir = "\{codex_home}/plugins/cache/openai-bundled/unified-computer-use/\{version}"
  @xfs.create_dir(dir)
  let payload : Json = { "mcpServers": { "cua_repl": server } }
  write_text("\{dir}/.mcp.json", payload.stringify())
}

///|
test "discovery picks the newest plugin, filters app-only args, and builds shim command" {
  let dir = @xfs.create_temp_dir("pim-cua-discovery-")
  defer @xfs.remove_dir(dir)
  let (app, node, node_repl) = make_fake_app(dir)
  let codex_home = "\{dir}/.codex"
  let env_json : Map[String, Json] = Map([])
  env_json.set(
    "BROWSER_USE_AVAILABLE_BACKENDS",
    Json::string("chrome,iab,mcpapps"),
  )
  env_json.set("CUA_REPL_ENABLED_SURFACES", Json::string("browser,computer"))
  env_json.set("NODE_REPL_NODE_PATH", Json::string("/wrong/node"))
  let server : Json = {
    "command": Json::string(node_repl),
    "args": [Json::string("--require-browser-access"), Json::string("--flag")],
    "env": Json::object(env_json),
  }
  make_plugin_config(codex_home, "1.9.0", server)
  make_plugin_config(codex_home, "1.10.0", server)
  let runtime = @codex_cua_repl.discover_runtime(
    options=@codex_cua_repl.CuaReplOptions::new(
      app_path=Some(app),
      codex_home=Some(codex_home),
    ),
  )
  assert_eq(runtime.plugin_version, Some("1.10.0"))
  assert_eq(runtime.node_repl_path, node_repl)
  assert_eq(runtime.args, ["--flag"])
  assert_eq(runtime.env.get("BROWSER_USE_AVAILABLE_BACKENDS"), Some("chrome"))
  assert_eq(runtime.env.get("NODE_REPL_NODE_PATH"), Some(node))
  assert_eq(
    runtime.env.get("CUA_REPL_ENABLED_SURFACES"),
    Some("browser,computer"),
  )
  let (command, args) = @codex_cua_repl.stdio_command(runtime)
  assert_eq(command, node)
  assert_eq(args.length(), 5)
  assert_eq(args[0], "-e")
  assert_eq(args[2], "--")
  assert_eq(args[3], node_repl)
  assert_eq(args[4], "--flag")
  assert_true(args[1].contains("child_process"))
  assert_true(args[1].contains("process.argv[1]"))
}

///|
let mock_cua_script : String =
  #|const fs = require("node:fs");
  #|const readline = require("node:readline");
  #|const capture = process.env.MOCK_CUA_CAPTURE;
  #|function record(value) {
  #|  if (capture) fs.appendFileSync(capture, JSON.stringify(value) + "\n");
  #|}
  #|function send(value) { process.stdout.write(JSON.stringify(value) + "\n"); }
  #|const rl = readline.createInterface({ input: process.stdin });
  #|rl.on("line", (line) => {
  #|  if (!line.trim()) return;
  #|  let msg;
  #|  try { msg = JSON.parse(line); } catch { return; }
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
  #|          { name: "js", description: "run js", inputSchema: { type: "object", properties: {} } },
  #|          { name: "js_reset", description: "reset", inputSchema: { type: "object", properties: {} } },
  #|          { name: "turn_ended", description: "turn ended", inputSchema: { type: "object", properties: {} } },
  #|        ],
  #|      },
  #|    });
  #|    return;
  #|  }
  #|  if (msg.method === "tools/call") {
  #|    record({ method: msg.method, name: msg.params.name, args: msg.params.arguments, meta: msg.params._meta });
  #|    send({
  #|      jsonrpc: "2.0",
  #|      id: msg.id,
  #|      result: { content: [{ type: "text", text: "ok" }], isError: false },
  #|    });
  #|  }
  #|});

///|
async fn node_path() -> String {
  let result = @process.run("sh", ["-c", "command -v node"], stdout=Collect)
  result.stdout_text().trim().to_owned()
}

///|
fn read_capture(path : String) -> Array[Json] {
  let text = @xfs.read_text_file(path) catch { _ => return [] }
  let lines : Array[Json] = []
  for line in text.split("\n") {
    if line.trim().is_empty() {
      continue
    }
    let parsed : Json? = Some(@json.parse(line)) catch { _ => None }
    match parsed {
      Some(value) => lines.push(value)
      None => ()
    }
  }
  lines
}

///|
async fn wait_for_capture(
  path : String,
  predicate : (Json) -> Bool,
) -> Array[Json] {
  for _ in 0..<200 {
    let lines = read_capture(path)
    let mut found = false
    for line in lines {
      if predicate(line) {
        found = true
        break
      }
    }
    if found {
      return lines
    }
    @async.sleep(10)
  }
  read_capture(path)
}

///|
async test "provider injects turn metadata and calls turn_ended without blocking" {
  let dir = @xfs.create_temp_dir("pim-cua-provider-")
  defer @xfs.remove_dir(dir)
  let (app, _node, _node_repl) = make_fake_app(dir)
  let codex_home = "\{dir}/.codex"
  let capture = "\{dir}/capture.jsonl"
  let mock_script = "\{dir}/mock-cua.cjs"
  write_text(mock_script, mock_cua_script)
  let node = node_path()
  let env_json : Map[String, Json] = Map([])
  env_json.set("MOCK_CUA_CAPTURE", Json::string(capture))
  let server : Json = {
    "command": Json::string(node),
    "args": [Json::string(mock_script)],
    "env": Json::object(env_json),
  }
  make_plugin_config(codex_home, "1.0.0", server)
  let errors : Array[String] = []
  @async.with_task_group(group => {
    let session_tools = @codex_cua_repl.open_session(
      group~,
      session_id="sess-1",
      options=@codex_cua_repl.CuaReplOptions::new(
        app_path=Some(app),
        codex_home=Some(codex_home),
        shim_mode=@codex_cua_repl.CuaReplShimMode::Direct,
        timeout_seconds=5.0,
        on_error=async fn(message) {
          errors.push(message)
          @async.pause()
        },
      ),
    )
    assert_true(errors.is_empty(), msg=errors.join("\n"))
    assert_eq(session_tools.tools.length(), 3)
    let mut js_tool : @tools.ToolDefinition? = None
    let mut turn_ended_tool : @tools.ToolDefinition? = None
    for tool in session_tools.tools {
      if tool.label == "cua_repl/js" {
        js_tool = Some(tool)
      } else if tool.label == "cua_repl/turn_ended" {
        turn_ended_tool = Some(tool)
      }
    }
    guard js_tool is Some(js_tool) else { fail("missing js tool") }
    guard turn_ended_tool is Some(turn_ended_tool) else {
      fail("missing turn_ended tool")
    }
    assert_true(js_tool.exposure is @tools.ToolExposure::Direct)
    assert_true(turn_ended_tool.exposure is @tools.ToolExposure::Hidden)
    let listener = session_tools.listener.unwrap()
    listener(
      @agent_session.AgentSessionEvent::Loop(@agent_loop.AgentEvent::AgentStart),
    )
    let result = (js_tool.execute)("call-1", {}, (_, _) => ())
    assert_false(result.is_error)
    let after_js = wait_for_capture(capture, json => {
      json is { "name": "js", .. }
    })
    guard after_js.length() == 1 else {
      fail("expected one js call, got \{after_js.length()}")
    }
    let js_call = after_js[0]
    guard js_call
      is {
        "meta": {
          "callId": "call-1",
          "sessionId": "sess-1",
          "threadId": "sess-1",
          "x-codex-turn-metadata": {
            "session_id": "sess-1",
            "thread_id": "sess-1",
            "turn_id": String(turn_id),
            "turn_started_at_unix_ms": Number(started_at, ..),
            "auto_review_enabled": False,
            "node_repl_auto_review_required": False,
            "node_repl_disabled": False,
            ..
          },
          "io.modelcontextprotocol/protocolVersion": "2026-07-28",
          ..
        },
        ..
      } else {
      fail("unexpected js call: \{js_call.stringify()}")
    }
    assert_true(!turn_id.is_empty())
    assert_true(started_at > 0.0)
    listener(@agent_session.AgentSettled(aborted=false))
    let after_settle = wait_for_capture(capture, json => {
      json is { "name": "turn_ended", .. }
    })
    let turn_ended_calls = after_settle.filter(json => {
      json is { "name": "turn_ended", .. }
    })
    assert_eq(turn_ended_calls.length(), 1)
    guard turn_ended_calls[0]
      is {
        "args": {
          "hook_event_name": "Stop",
          "session_id": "sess-1",
          "turn_id": String(ended_turn_id),
          ..
        },
        "meta": {
          "x-codex-turn-metadata": { "turn_id": String(ended_meta_turn_id), .. },
          ..
        },
        ..
      } else {
      fail("unexpected turn_ended call")
    }
    assert_eq(ended_turn_id, turn_id)
    assert_eq(ended_meta_turn_id, turn_id)
    listener(
      @agent_session.AgentSessionEvent::Loop(@agent_loop.AgentEvent::AgentStart),
    )
    listener(@agent_session.AgentSettled(aborted=true))
    let after_abort = wait_for_capture(capture, json => {
      json
      is {
        "name": "turn_ended",
        "args": { "hook_event_name": "Interrupt", .. },
        ..
      }
    })
    let aborted_calls = after_abort.filter(json => {
      json
      is {
        "name": "turn_ended",
        "args": { "hook_event_name": "Interrupt", .. },
        ..
      }
    })
    assert_eq(aborted_calls.length(), 1)
    guard aborted_calls[0]
      is { "args": { "turn_id": String(aborted_turn_id), .. }, .. } else {
      fail("unexpected aborted turn_ended call")
    }
    assert_true(!aborted_turn_id.is_empty())
    assert_true(aborted_turn_id != turn_id)
    match session_tools.close {
      Some(close) => close()
      None => ()
    }
  })
}
