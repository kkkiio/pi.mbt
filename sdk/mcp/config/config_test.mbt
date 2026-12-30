///|
fn write_test_file(path : String, content : String) -> Unit raise {
  @xfs.write_bytes_file(path, @utf8.encode(content))
}

///|
test "mcp config parses stdio and http entries and expands env values" {
  let dir = @xfs.create_temp_dir("pim-mcp-config-")
  defer @xfs.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @xfs.create_dir(config_dir)
  @xfs.create_dir(project_dir)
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
  let loaded = @config.load_mcp_config(config_dir~, cwd=project_dir)
  assert_true(loaded.errors.is_empty(), msg=loaded.errors.join("\n"))
  assert_eq(loaded.local_servers.length(), 1)
  let local_cfg = loaded.local_servers[0]
  assert_eq(local_cfg.name, "local")
  assert_eq(local_cfg.description, "Local tools")
  assert_true(local_cfg.enabled)
  assert_eq(local_cfg.timeout_seconds, 2.5)
  assert_eq(local_cfg.command, "node")
  assert_eq(local_cfg.args, ["server.mjs", "arg"])
  assert_eq(local_cfg.env.get("TOKEN"), Some("pre-secret-token"))
  assert_eq(local_cfg.env.get("PLAIN"), Some("v"))
  assert_eq(local_cfg.cwd, Some("\{project_dir}/sub"))
  assert_eq(loaded.remote_servers.length(), 1)
  let remote = loaded.remote_servers[0]
  assert_eq(remote.name, "remote")
  assert_eq(remote.timeout_seconds, 60.0)
  assert_eq(remote.description, "")
  assert_eq(remote.url, "http://127.0.0.1:4242/mcp")
  assert_true(
    remote.headers
    .iter()
    .any(pair => pair.0 == "Authorization" && pair.1 == "Bearer secret-token"),
  )
}

///|
test "mcp config skips disabled invalid entries and applies project overrides" {
  let dir = @xfs.create_temp_dir("pim-mcp-config-merge-")
  defer @xfs.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @xfs.create_dir(config_dir)
  @xfs.create_dir("\{project_dir}/.pim")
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
  let loaded = @config.load_mcp_config(config_dir~, cwd=project_dir)
  assert_eq(loaded.local_servers.map(server => server.name), [
    "keep", "project-only",
  ])
  assert_eq(loaded.remote_servers.map(server => server.name), ["override-url"])
  assert_eq(loaded.errors.length(), 4)
  for expected in ["invalid", "bad-timeout", "sse", "missing-env"] {
    assert_true(
      loaded.errors.iter().any(error => error.contains(expected)),
      msg=loaded.errors.join("\n"),
    )
  }
  let remote = loaded.remote_servers[0]
  assert_eq(remote.url, "http://127.0.0.1:2/mcp")
  assert_true(
    remote.headers.iter().any(pair => pair.0 == "X-Test" && pair.1 == "yes"),
  )
}

///|
test "mcp config reports malformed file and still loads the other scope" {
  let dir = @xfs.create_temp_dir("pim-mcp-config-bad-json-")
  defer @xfs.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @xfs.create_dir(config_dir)
  @xfs.create_dir("\{project_dir}/.pim")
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
  let loaded = @config.load_mcp_config(config_dir~, cwd=project_dir)
  assert_eq(loaded.local_servers.map(server => server.name), ["project"])
  assert_eq(loaded.errors.length(), 1)
  assert_true(loaded.errors[0].contains("\{config_dir}/mcp.json"))
}

///|
test "mcp stdio cwd defaults to session cwd and keeps explicit overrides" {
  let dir = @xfs.create_temp_dir("pim-mcp-config-cwd-")
  defer @xfs.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @xfs.create_dir(config_dir)
  @xfs.create_dir(project_dir)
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
  let loaded = @config.load_mcp_config(config_dir~, cwd=project_dir)
  assert_true(loaded.errors.is_empty(), msg=loaded.errors.join("\n"))
  let cwds : Map[String, String?] = Map([])
  for server in loaded.local_servers {
    cwds.set(server.name, server.cwd)
  }
  assert_eq(cwds.get("default-cwd"), Some(Some(project_dir)))
  assert_eq(cwds.get("relative-cwd"), Some(Some("\{project_dir}/sub")))
  assert_eq(cwds.get("absolute-cwd"), Some(Some(explicit_abs)))
}

///|
test "mcp config parses exposure and toolExposure with project overrides" {
  let dir = @xfs.create_temp_dir("pim-mcp-exposure-")
  defer @xfs.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @xfs.create_dir(config_dir)
  @xfs.create_dir("\{project_dir}/.pim")
  write_test_file(
    "\{config_dir}/mcp.json",
    (
      #|{
      #|  "mcpServers": {
      #|    "cua": {
      #|      "command": "node",
      #|      "exposure": "codemode",
      #|      "toolExposure": {
      #|        "js": "direct",
      #|        "js_reset": "direct",
      #|        "turn_ended": "hidden",
      #|        "*": "deferred"
      #|      }
      #|    },
      #|    "bad-exposure": { "command": "node", "exposure": "loud" },
      #|    "bad-tool-exposure": {
      #|      "command": "node",
      #|      "toolExposure": { "js": "loud" }
      #|    },
      #|    "bad-shape": { "command": "node", "toolExposure": ["js"] }
      #|  }
      #|}
    ),
  )
  write_test_file(
    "\{project_dir}/.pim/mcp.json",
    (
      #|{
      #|  "mcpServers": {
      #|    "cua": { "exposure": "direct", "toolExposure": { "js": "codemode" } }
      #|  }
      #|}
    ),
  )
  let loaded = @config.load_mcp_config(config_dir~, cwd=project_dir)
  assert_eq(loaded.local_servers.length(), 1)
  assert_eq(loaded.errors.length(), 3)
  for expected in ["bad-exposure", "bad-tool-exposure", "bad-shape"] {
    assert_true(
      loaded.errors.iter().any(error => error.contains(expected)),
      msg=loaded.errors.join("\n"),
    )
  }
  let cua = loaded.local_servers[0]
  assert_true(cua.exposure is @mcp.McpExposure::Direct)
  assert_eq(cua.tool_exposure.get("js"), Some(@mcp.McpExposure::Codemode))
}

///|
test "mcp config keeps server toolExposure order and defaults" {
  let dir = @xfs.create_temp_dir("pim-mcp-exposure-order-")
  defer @xfs.remove_dir(dir)
  let config_dir = "\{dir}/config"
  let project_dir = "\{dir}/project"
  @xfs.create_dir(config_dir)
  @xfs.create_dir(project_dir)
  write_test_file(
    "\{config_dir}/mcp.json",
    (
      #|{
      #|  "mcpServers": {
      #|    "plain": { "command": "node" },
      #|    "ordered": {
      #|      "command": "node",
      #|      "toolExposure": { "mcp__a*": "direct", "mcp__ab*": "hidden" }
      #|    }
      #|  }
      #|}
    ),
  )
  let loaded = @config.load_mcp_config(config_dir~, cwd=project_dir)
  assert_true(loaded.errors.is_empty(), msg=loaded.errors.join("\n"))
  let plain = loaded.local_servers[0]
  assert_true(plain.exposure is @mcp.McpExposure::Codemode)
  assert_eq(plain.tool_exposure.length(), 0)
  let ordered = loaded.local_servers[1]
  let names : Array[String] = []
  for name, _ in ordered.tool_exposure {
    names.push(name)
  }
  assert_eq(names, ["mcp__a*", "mcp__ab*"])
}
