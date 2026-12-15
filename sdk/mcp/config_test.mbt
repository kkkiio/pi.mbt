///|
fn write_test_file(path : String, content : String) -> Unit raise {
  @coding_agent.write_bytes_file(path, @utf8.encode(content))
}

///|
test "mcp config parses stdio and http entries and expands env values" {
  let dir = @coding_agent.create_temp_dir("pim-mcp-config-")
  defer @coding_agent.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @coding_agent.create_dir(config_dir)
  @coding_agent.create_dir(project_dir)
  @env.set_env_var("PIM_TEST_MCP_TOKEN", "secret-token")
  defer @env.unset_env_var("PIM_TEST_MCP_TOKEN")
  write_test_file(
    "\{config_dir}/mcp.json",
    (
      #|{
      #|  "mcpServers": {
      #|    "local": {
      #|      "command": "node",
      #|      "args": ["server.mjs", "arg"],
      #|      "env": { "TOKEN": "pre-${PIM_TEST_MCP_TOKEN}", "PLAIN": "v" },
      #|      "cwd": "sub",
      #|      "description": "Local tools",
      #|      "timeout": 2.5
      #|    },
      #|    "remote": {
      #|      "url": "http://127.0.0.1:4242/mcp",
      #|      "headers": { "Authorization": "Bearer ${PIM_TEST_MCP_TOKEN}" }
      #|    }
      #|  }
      #|}
    ),
  )
  let loaded = @mcp.load_mcp_config(config_dir~, cwd=project_dir)
  assert_true(loaded.errors.is_empty(), msg=loaded.errors.join("\n"))
  assert_eq(loaded.servers.length(), 2)
  let local_cfg = loaded.servers[0]
  assert_eq(local_cfg.name, "local")
  assert_eq(local_cfg.description, "Local tools")
  assert_true(local_cfg.enabled)
  assert_eq(local_cfg.timeout_seconds, 2.5)
  match local_cfg.transport {
    @mcp.McpTransport::Stdio(command~, args~, env~, cwd~) => {
      assert_eq(command, "node")
      assert_eq(args, ["server.mjs", "arg"])
      assert_eq(env.get("TOKEN"), Some("pre-secret-token"))
      assert_eq(env.get("PLAIN"), Some("v"))
      guard cwd is Some(path) else { fail("expected resolved cwd") }
      assert_eq(path, "\{project_dir}/sub")
    }
    _ => fail("expected stdio")
  }
  let remote = loaded.servers[1]
  assert_eq(remote.name, "remote")
  assert_eq(remote.timeout_seconds, 60.0)
  assert_eq(remote.description, "")
  match remote.transport {
    @mcp.McpTransport::Http(url~, headers~) => {
      assert_eq(url, "http://127.0.0.1:4242/mcp")
      assert_true(
        headers
        .iter()
        .any(pair => {
          pair.0 == "Authorization" && pair.1 == "Bearer secret-token"
        }),
      )
    }
    _ => fail("expected http")
  }
}

///|
test "mcp config skips disabled invalid entries and applies project overrides" {
  let dir = @coding_agent.create_temp_dir("pim-mcp-config-merge-")
  defer @coding_agent.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @coding_agent.create_dir(config_dir)
  @coding_agent.create_dir("\{project_dir}/.pim")
  @env.unset_env_var("PIM_TEST_MISSING_MCP_VAR")
  write_test_file(
    "\{config_dir}/mcp.json",
    (
      #|{
      #|  "mcpServers": {
      #|    "keep": { "command": "node", "args": ["a.mjs"] },
      #|    "user-disabled": { "command": "node", "enabled": false },
      #|    "override-disabled": { "command": "node" },
      #|    "override-url": { "url": "http://127.0.0.1:1/mcp" },
      #|    "invalid": { "args": ["missing command"] },
      #|    "bad-timeout": { "command": "node", "timeout": 0 },
      #|    "sse": { "type": "sse", "url": "http://127.0.0.1:1/sse" },
      #|    "missing-env": {
      #|      "command": "node",
      #|      "env": { "TOKEN": "${PIM_TEST_MISSING_MCP_VAR}" }
      #|    }
      #|  }
      #|}
    ),
  )
  write_test_file(
    "\{project_dir}/.pim/mcp.json",
    (
      #|{
      #|  "mcpServers": {
      #|    "override-disabled": { "enabled": false },
      #|    "override-url": {
      #|      "url": "http://127.0.0.1:2/mcp",
      #|      "headers": { "X-Test": "yes" }
      #|    },
      #|    "project-only": { "command": "node", "args": ["p.mjs"] }
      #|  }
      #|}
    ),
  )
  let loaded = @mcp.load_mcp_config(config_dir~, cwd=project_dir)
  assert_eq(loaded.servers.map(server => server.name), [
    "keep", "override-url", "project-only",
  ])
  assert_eq(loaded.errors.length(), 4)
  for expected in ["invalid", "bad-timeout", "sse", "missing-env"] {
    assert_true(
      loaded.errors.iter().any(error => error.contains(expected)),
      msg=loaded.errors.join("\n"),
    )
  }
  match loaded.servers[1].transport {
    @mcp.McpTransport::Http(url~, headers~) => {
      assert_eq(url, "http://127.0.0.1:2/mcp")
      assert_true(
        headers.iter().any(pair => pair.0 == "X-Test" && pair.1 == "yes"),
      )
    }
    _ => fail("expected project override to select http")
  }
}

///|
test "mcp config reports malformed file and still loads the other scope" {
  let dir = @coding_agent.create_temp_dir("pim-mcp-config-bad-json-")
  defer @coding_agent.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @coding_agent.create_dir(config_dir)
  @coding_agent.create_dir("\{project_dir}/.pim")
  write_test_file("\{config_dir}/mcp.json", "{ not json")
  write_test_file(
    "\{project_dir}/.pim/mcp.json",
    (
      #|{
      #|  "mcpServers": {
      #|    "project": { "command": "node" }
      #|  }
      #|}
    ),
  )
  let loaded = @mcp.load_mcp_config(config_dir~, cwd=project_dir)
  assert_eq(loaded.servers.map(server => server.name), ["project"])
  assert_eq(loaded.errors.length(), 1)
  assert_true(loaded.errors[0].contains("\{config_dir}/mcp.json"))
}

///|
test "mcp stdio cwd defaults to session cwd and keeps explicit overrides" {
  let dir = @coding_agent.create_temp_dir("pim-mcp-config-cwd-")
  defer @coding_agent.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @coding_agent.create_dir(config_dir)
  @coding_agent.create_dir(project_dir)
  let explicit_abs = project_dir + "/explicit"
  write_test_file(
    "\{config_dir}/mcp.json",
    "{\n" +
    "  \"mcpServers\": {\n" +
    "    \"default-cwd\": { \"command\": \"node\" },\n" +
    "    \"relative-cwd\": { \"command\": \"node\", \"cwd\": \"sub\" },\n" +
    "    \"absolute-cwd\": { \"command\": \"node\", \"cwd\": \"" +
    explicit_abs +
    "\" }\n" +
    "  }\n" +
    "}",
  )
  let loaded = @mcp.load_mcp_config(config_dir~, cwd=project_dir)
  assert_true(loaded.errors.is_empty(), msg=loaded.errors.join("\n"))
  let cwds : Map[String, String?] = Map([])
  for server in loaded.servers {
    match server.transport {
      @mcp.McpTransport::Stdio(cwd~, ..) => cwds.set(server.name, cwd)
      _ => fail("expected stdio transport")
    }
  }
  assert_eq(cwds.get("default-cwd"), Some(Some(project_dir)))
  assert_eq(cwds.get("relative-cwd"), Some(Some("\{project_dir}/sub")))
  assert_eq(cwds.get("absolute-cwd"), Some(Some(explicit_abs)))
}
