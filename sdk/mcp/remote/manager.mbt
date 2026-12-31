///|
priv struct RemoteConnection {
  config : RemoteMcpServerConfig
  mut client : @mcp_sdk.McpClient?
  mut tools : Array[@mcp_sdk.McpTool]
  mut error : String?
}

///|
fn RemoteConnection::RemoteConnection(
  config : RemoteMcpServerConfig,
) -> RemoteConnection {
  { config, client: None, tools: [], error: None, }
}

///|
/// Connected remote MCP servers and the tools they registered.
struct RemoteMcpManager {
  connections : Array[RemoteConnection]
  bindings : Array[@mcp.McpToolBinding]
  tool_definitions : Array[@tools.ToolDefinition]
  connection_errors : Array[String]
}

///|
fn build_bindings(
  connections : Array[RemoteConnection],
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
/// Connects enabled remote streamable HTTP MCP servers and lists their tools.
/// The supplied group owns background I/O. Use `requester_for` to bind credentials
/// to a particular endpoint. Return None to use the default HTTP requester.
/// Failed servers are skipped and reported by `errors`.
pub async fn RemoteMcpManager::connect(
  configs : ArrayView[RemoteMcpServerConfig],
  group~ : @async.TaskGroup,
  requester_for~ : (RemoteMcpServerConfig) -> @mcp_http.Requester? = _ => None,
  meta~ : @mcp.McpServerMetaProvider = fn(_, _, _) { None },
) -> RemoteMcpManager {
  let connections : Array[RemoteConnection] = []
  for config in configs {
    if !config.enabled {
      continue
    }
    let connection = RemoteConnection::RemoteConnection(config)
    let timeout_ms = @mcp.mcp_timeout_ms(config.timeout_seconds)
    let outcome : Result[(@mcp_sdk.McpClient, Array[@mcp_sdk.McpTool]), Error] = Ok(
      @async.with_timeout(timeout_ms, async fn() {
        let client = @mcp_http.connect(
          group,
          url=config.url,
          client_name="pim",
          client_version="0.8.0",
          headers=Map(config.headers),
          requester?=requester_for(config),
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
      }
      Err(err) =>
        connection.error = Some(
          "MCP server \"\{config.name}\" failed to connect: \{@mcp.mcp_error_text(err)}",
        )
    }
    connections.push(connection)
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
    bindings,
    tool_definitions: @mcp.build_mcp_tool_definitions(bindings),
    connection_errors: errors,
  }
}

///|
/// Returns the remote MCP tools with their configured exposure, in connection and tool order.
pub fn RemoteMcpManager::bindings(
  self : RemoteMcpManager,
) -> Array[@mcp.McpToolBinding] {
  self.bindings.copy()
}

///|
/// Returns the remote MCP tools with their configured exposure, in connection and tool order.
pub fn RemoteMcpManager::tools(
  self : RemoteMcpManager,
) -> Array[@tools.ToolDefinition] {
  self.tool_definitions.copy()
}

///|
/// Returns connection errors from remote servers that failed to start.
pub fn RemoteMcpManager::errors(self : RemoteMcpManager) -> Array[String] {
  self.connection_errors.copy()
}

///|
/// Closes every connected remote MCP client.
pub fn RemoteMcpManager::close(self : RemoteMcpManager) -> Unit {
  for connection in self.connections {
    match connection.client {
      Some(client) => {
        connection.client = None
        client.close()
      }
      None => ()
    }
  }
}
