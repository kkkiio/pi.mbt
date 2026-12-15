///|
priv struct McpConnection {
  config : McpServerConfig
  stop : @aqueue.Queue[Unit]
  ready : @aqueue.Queue[Unit]
  mut client : @mcp_sdk.MCPClient?
  mut tools : Array[@mcp_sdk.ToolDefinition]
  mut error : String?
}

///|
fn McpConnection::McpConnection(config : McpServerConfig) -> McpConnection {
  {
    config,
    stop: @aqueue.Queue(kind=@aqueue.Unbounded),
    ready: @aqueue.Queue(kind=@aqueue.Unbounded),
    client: None,
    tools: [],
    error: None,
  }
}

///|
/// Connected MCP servers and the tools they registered.
pub struct McpManager {
  priv connections : Array[McpConnection]
  priv tasks : Array[@async.Task[Unit]]
  priv tool_definitions : Array[@tools.ToolDefinition]
  priv connection_errors : Array[String]
}

///|
fn config_timeout_ms(config : McpServerConfig) -> Int32 {
  let ms = (config.timeout_seconds * 1000.0).to_int()
  if ms < 1 {
    1
  } else {
    ms
  }
}

///|
fn clean_error_text(error : Error) -> String {
  let text = error.to_string()
  match text.rev_split_once(" FAILED: ") {
    Some((_, message)) =>
      match message.strip_suffix(")") {
        Some(rest) => rest.to_owned()
        None => message.to_owned()
      }
    None => text
  }
}

///|
fn wrap_stdio_cwd(
  command : String,
  args : Array[String],
  cwd : String?,
) -> (String, Array[String]) {
  match cwd {
    Some(cwd) if !cwd.is_empty() => {
      let wrapped : Array[String] = [
        "-c", "cd \"$1\" || exit 1; shift; exec \"$@\"", "pim-mcp-cwd", cwd, command,
      ]
      wrapped.append(args)
      ("sh", wrapped)
    }
    _ => (command, args)
  }
}

///|
async fn connect_client(
  config : McpServerConfig,
  group : @async.TaskGroup,
) -> @mcp_sdk.MCPClient {
  match config.transport {
    McpTransport::Stdio(command~, args~, env~, cwd~) => {
      let (command, args) = wrap_stdio_cwd(command, args, cwd)
      @mcp_sdk.MCPClient::connect_stdio(
        cmd=command,
        args~,
        name="pim",
        version="0.6.0",
        extra_env=env,
        group~,
      )
    }
    McpTransport::Http(url~, headers~) =>
      @mcp_sdk.MCPClient::connect_http(
        url~,
        name="pim",
        version="0.6.0",
        extra_headers=headers,
      )
  }
}

///|
async fn run_connection(connection : McpConnection) -> Unit {
  let mut ready_signaled = false
  let signal_ready = () => {
    if !ready_signaled {
      ready_signaled = true
      ignore(connection.ready.try_put(()) catch { _ => false })
    }
  }
  defer signal_ready()
  let timeout_ms = config_timeout_ms(connection.config)
  @async.with_task_group(conn_group => {
    let outcome : Result[
      (@mcp_sdk.MCPClient, Array[@mcp_sdk.ToolDefinition]),
      Error,
    ] = Ok(
      @async.with_timeout(timeout_ms, async fn() {
        let client = connect_client(connection.config, conn_group)
        let listed = client.list_tools()
        (client, listed.tools)
      }),
    ) catch {
      err if @async.is_being_cancelled() => raise err
      err => Err(err)
    }
    match outcome {
      Ok((client, tools)) => {
        connection.client = Some(client)
        connection.tools = tools
        defer @async.protect_from_cancel(async fn() {
          connection.client = None
          client.close()
        })
        signal_ready()
        let _ = connection.stop.get() catch {
          err if @async.is_being_cancelled() => raise err
          _ => ()
        }
      }
      Err(err) => {
        connection.error = Some(
          "MCP server \"\{connection.config.name}\" failed to connect: \{clean_error_text(err)}",
        )
        signal_ready()
      }
    }
  })
}

///|
fn normalize_input_schema(schema : Json) -> Json {
  match schema {
    Object(fields) => {
      let normalized = fields.copy()
      if !normalized.contains("type") {
        normalized.set("type", Json::string("object"))
      }
      if !normalized.contains("properties") {
        normalized.set("properties", Json::object({}))
      }
      Json::object(normalized)
    }
    _ => { "type": "object", "properties": {} }
  }
}

///|
fn mcp_tool_description(
  server : String,
  tool : @mcp_sdk.ToolDefinition,
) -> String {
  match tool.description {
    Some(description) if !description.trim().is_empty() =>
      description.trim().to_owned()
    _ =>
      match tool.title {
        Some(title) if !title.trim().is_empty() => title.trim().to_owned()
        _ => "MCP tool \{tool.name} from server \{server}"
      }
  }
}

///|
priv enum McpCallOutcome {
  McpCallOk(@mcp_sdk.ToolResult)
  McpCallFailed(String)
}

///|
async fn call_mcp_tool(
  connection : McpConnection,
  tool_name : String,
  input : Json,
  timeout_ms : Int32,
) -> McpCallOutcome {
  let client = match connection.client {
    Some(client) => client
    None =>
      return McpCallFailed(
        "MCP server \"\{connection.config.name}\" is not connected",
      )
  }
  McpCallOk(
    @async.with_timeout(timeout_ms, async fn() {
      client.call_tool_json(tool_name, arguments=input)
    }),
  ) catch {
    err if @async.is_being_cancelled() => raise err
    err => McpCallFailed(clean_error_text(err))
  }
}

///|
fn new_mcp_tool_definition(
  connection : McpConnection,
  tool : @mcp_sdk.ToolDefinition,
  name : String,
) -> @tools.ToolDefinition {
  let server = connection.config.name
  let timeout_ms = config_timeout_ms(connection.config)
  @tools.ToolDefinition::new(
    name~,
    label="\{server}/\{tool.name}",
    description=mcp_tool_description(server, tool),
    parameters=normalize_input_schema(tool.input_schema),
    output_schema=Some(create_mcp_result_schema(tool.output_schema)),
    exposure=@tools.ToolExposure::Codemode,
    execute=(_, input, _) => {
      let outcome = call_mcp_tool(connection, tool.name, input, timeout_ms)
      match outcome {
        McpCallOk(result) =>
          mcp_result_to_tool_result(server, tool.name, result)
        McpCallFailed(message) =>
          {
            content: [
              @agent_loop.InputMessageContent::Text(
                "MCP tool \{server}/\{tool.name} failed: \{message}",
              ),
            ],
            details: {
              "server": Json::string(server),
              "tool": Json::string(tool.name),
            },
            is_error: true,
            structured_content: None,
            usage: None,
          }
      }
    },
  )
}

///|
fn build_tool_definitions(
  connections : Array[McpConnection],
) -> Array[@tools.ToolDefinition] {
  let entries : Array[(McpConnection, @mcp_sdk.ToolDefinition)] = []
  for connection in connections {
    if connection.client is Some(_) {
      for tool in connection.tools {
        entries.push((connection, tool))
      }
    }
  }
  let base_names = entries.map(entry => {
    create_mcp_tool_name(entry.0.config.name, entry.1.name)
  })
  let owners : Map[String, String] = Map([])
  let definitions : Array[@tools.ToolDefinition] = []
  for index, entry in entries {
    let (connection, tool) = entry
    let owner = connection.config.name + "\u{0}" + tool.name
    let base = base_names[index]
    let duplicated = base_names
      .iter()
      .filter(candidate => candidate == base)
      .count() >
      1
    let final_name = create_mcp_tool_name(connection.config.name, tool.name, is_taken=name => {
      if duplicated && name == base {
        return true
      }
      match owners.get(name) {
        Some(existing) => existing != owner
        None => false
      }
    })
    owners.set(final_name, owner)
    definitions.push(new_mcp_tool_definition(connection, tool, final_name))
  }
  definitions
}

///|
/// Connects enabled MCP servers in the background and waits until each has
/// connected and listed its tools or failed within its configured timeout.
/// Failed servers are skipped and reported by `errors`.
pub async fn McpManager::connect(
  configs : ArrayView[McpServerConfig],
  group~ : @async.TaskGroup,
) -> McpManager {
  let connections : Array[McpConnection] = []
  let tasks : Array[@async.Task[Unit]] = []
  for config in configs {
    if !config.enabled {
      continue
    }
    let connection = McpConnection::McpConnection(config)
    connections.push(connection)
    tasks.push(
      group.spawn(allow_failure=true, () => run_connection(connection)),
    )
  }
  for connection in connections {
    let _ = connection.ready.get() catch { _ => () }
  }
  let errors : Array[String] = []
  for connection in connections {
    match connection.error {
      Some(message) => errors.push(message)
      None => ()
    }
  }
  {
    connections,
    tasks,
    tool_definitions: build_tool_definitions(connections),
    connection_errors: errors,
  }
}

///|
/// Returns the MCP tools with `codemode` exposure, in connection and tool order.
pub fn McpManager::tools(self : McpManager) -> Array[@tools.ToolDefinition] {
  self.tool_definitions.copy()
}

///|
/// Returns connection errors from servers that failed to start, in config order.
pub fn McpManager::errors(self : McpManager) -> Array[String] {
  self.connection_errors.copy()
}

///|
/// Stops and closes every connected MCP client and waits for child processes
/// to be terminated.
pub async fn McpManager::close(self : McpManager) -> Unit {
  for connection in self.connections {
    ignore(connection.stop.try_put(()) catch { _ => false })
  }
  for task in self.tasks {
    @async.protect_from_cancel(async fn() {
      let _ = task.wait() catch { _ => () }
    })
  }
}
