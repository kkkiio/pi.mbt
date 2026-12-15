///|
priv struct LocalConnection {
  config : LocalMcpServerConfig
  stop : @aqueue.Queue[Unit]
  ready : @aqueue.Queue[Unit]
  mut client : @mcp_sdk.MCPClient?
  mut tools : Array[@mcp_sdk.ToolDefinition]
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
pub struct LocalMcpManager {
  priv connections : Array[LocalConnection]
  priv tasks : Array[@async.Task[Unit]]
  priv bindings : Array[@mcp.McpToolBinding]
  priv tool_definitions : Array[@tools.ToolDefinition]
  priv connection_errors : Array[String]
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
  config : LocalMcpServerConfig,
  group : @async.TaskGroup,
) -> @mcp_sdk.MCPClient {
  let (command, args) = wrap_stdio_cwd(config.command, config.args, config.cwd)
  @mcp_sdk.MCPClient::connect_stdio(
    cmd=command,
    args~,
    name="pim",
    version="0.6.0",
    extra_env=config.env,
    group~,
  )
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
    let outcome : Result[
      (@mcp_sdk.MCPClient, Array[@mcp_sdk.ToolDefinition]),
      Error,
    ] = Ok(
      @async.with_timeout(timeout_ms, async fn() {
        let client = connect_client(connection.config, conn_group)
        let tools = @mcp.list_all_mcp_tools(client)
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
) -> Array[@mcp.McpToolBinding] {
  let bindings : Array[@mcp.McpToolBinding] = []
  for connection in connections {
    match connection.client {
      Some(client) => {
        let server = connection.config.name
        let timeout_ms = @mcp.mcp_timeout_ms(connection.config.timeout_seconds)
        for tool in connection.tools {
          bindings.push(@mcp.McpToolBinding::{
            server,
            timeout_ms,
            tool,
            call: async fn(tool_name, input) {
              @async.with_timeout(timeout_ms, async fn() {
                client.call_tool_json(tool_name, arguments=input)
              })
            },
          })
        }
      }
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
  let bindings = build_bindings(connections)
  {
    connections,
    tasks,
    bindings,
    tool_definitions: @mcp.build_mcp_tool_definitions(bindings),
    connection_errors: errors,
  }
}

///|
/// Returns the local MCP tools with `codemode` exposure, in connection and tool order.
pub fn LocalMcpManager::bindings(
  self : LocalMcpManager,
) -> Array[@mcp.McpToolBinding] {
  self.bindings.copy()
}

///|
/// Returns the local MCP tools with `codemode` exposure, in connection and tool order.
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
