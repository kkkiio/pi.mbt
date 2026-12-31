///|
priv struct LocalConnection {
  config : LocalMcpServerConfig
  stop : @aqueue.Queue[Unit]
  ready : @aqueue.Queue[Unit]
  mut client : @mcp_sdk.McpClient?
  mut tools : Array[@mcp_sdk.McpTool]
  mut error : String?
}

///|
fn LocalConnection::LocalConnection(
  config : LocalMcpServerConfig,
) -> LocalConnection {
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
/// Connected local MCP servers and the tools they registered.
struct LocalMcpManager {
  connections : Array[LocalConnection]
  tasks : Array[@async.Task[Unit]]
  bindings : Array[@mcp.McpToolBinding]
  tool_definitions : Array[@tools.ToolDefinition]
  connection_errors : Array[String]
}

///|
async fn run_connection(connection : LocalConnection) -> Unit {
  let mut ready_signaled = false
  let signal_ready = () => {
    if !ready_signaled {
      ready_signaled = true
      ignore(connection.ready.try_put(()) catch { _ => false })
    }
  }
  defer signal_ready()
  let timeout_ms = @mcp.mcp_timeout_ms(connection.config.timeout_seconds)
  @async.with_task_group(conn_group => {
    let outcome : Result[(@mcp_sdk.McpClient, Array[@mcp_sdk.McpTool]), Error] = Ok(
      @async.with_timeout(timeout_ms, async fn() {
        let config = connection.config
        let client = @mcp_stdio.connect(
          conn_group,
          command=config.command,
          args=config.args,
          env=config.env,
          cwd?=config.cwd,
          client_name="pim",
          client_version="0.8.0",
          handshake_timeout_ms=timeout_ms,
        ).client()
        errdefer client.close()
        let tools = client.list_tools()
        (client, tools)
      }),
    ) catch {
      err if @async.is_being_cancelled() => raise err
      err => Err(err)
    }
    match outcome {
      Ok((client, tools)) => {
        connection.client = Some(client)
        connection.tools = tools
        defer {
          connection.client = None
          client.close()
        }
        signal_ready()
        let _ = connection.stop.get() catch {
          err if @async.is_being_cancelled() => raise err
          _ => ()
        }
      }
      Err(err) => {
        connection.error = Some(
          "MCP server \"\{connection.config.name}\" failed to connect: \{@mcp.mcp_error_text(err)}",
        )
        signal_ready()
      }
    }
  })
}

///|
fn build_bindings(
  connections : Array[LocalConnection],
  meta : @mcp.McpServerMetaProvider,
) -> Array[@mcp.McpToolBinding] {
  let bindings : Array[@mcp.McpToolBinding] = []
  for connection in connections {
    match connection.client {
      Some(client) =>
        bindings.append(
          @mcp.bind_tools(
            client,
            connection.tools,
            server=connection.config.name,
            timeout_ms=@mcp.mcp_timeout_ms(connection.config.timeout_seconds),
            exposure=connection.config.exposure,
            tool_exposure=connection.config.tool_exposure,
            meta=fn(tool_name, call_id) {
              meta(connection.config.name, tool_name, call_id)
            },
          ),
        )
      None => ()
    }
  }
  bindings
}

///|
/// Connects enabled local stdio MCP servers in the background and waits until
/// each has listed its tools or failed within its configured timeout.
/// Failed servers are skipped and reported by `errors`.
pub async fn LocalMcpManager::connect(
  configs : ArrayView[LocalMcpServerConfig],
  group~ : @async.TaskGroup,
  meta~ : @mcp.McpServerMetaProvider = fn(_, _, _) { None },
) -> LocalMcpManager {
  let connections : Array[LocalConnection] = []
  let tasks : Array[@async.Task[Unit]] = []
  for config in configs {
    if !config.enabled {
      continue
    }
    let connection = LocalConnection::LocalConnection(config)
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
  let bindings = build_bindings(connections, meta)
  {
    connections,
    tasks,
    bindings,
    tool_definitions: @mcp.build_mcp_tool_definitions(bindings),
    connection_errors: errors,
  }
}

///|
/// Returns the local MCP tools with their configured exposure, in connection and tool order.
pub fn LocalMcpManager::bindings(
  self : LocalMcpManager,
) -> Array[@mcp.McpToolBinding] {
  self.bindings.copy()
}

///|
/// Returns the local MCP tools with their configured exposure, in connection and tool order.
pub fn LocalMcpManager::tools(
  self : LocalMcpManager,
) -> Array[@tools.ToolDefinition] {
  self.tool_definitions.copy()
}

///|
/// Returns connection errors from local servers that failed to start.
pub fn LocalMcpManager::errors(self : LocalMcpManager) -> Array[String] {
  self.connection_errors.copy()
}

///|
/// Stops and closes every connected local client and waits for child processes
/// to be terminated.
pub async fn LocalMcpManager::close(self : LocalMcpManager) -> Unit {
  for connection in self.connections {
    ignore(connection.stop.try_put(()) catch { _ => false })
  }
  for task in self.tasks {
    @async.protect_from_cancel(async fn() {
      let _ = task.wait() catch { _ => () }
    })
  }
}
