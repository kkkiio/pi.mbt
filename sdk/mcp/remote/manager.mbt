///|
priv struct RemoteConnection {
  config : RemoteMcpServerConfig
  mut client : @mcp_sdk.MCPClient?
  mut tools : Array[@mcp_sdk.ToolDefinition]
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
pub struct RemoteMcpManager {
  priv connections : Array[RemoteConnection]
  priv bindings : Array[@mcp.McpToolBinding]
  priv tool_definitions : Array[@tools.ToolDefinition]
  priv connection_errors : Array[String]
}

///|
fn build_bindings(
  connections : Array[RemoteConnection],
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
/// Connects enabled remote streamable HTTP MCP servers and lists their tools.
/// Failed servers are skipped and reported by `errors`.
pub async fn RemoteMcpManager::connect(
  configs : ArrayView[RemoteMcpServerConfig],
) -> RemoteMcpManager {
  let connections : Array[RemoteConnection] = []
  for config in configs {
    if !config.enabled {
      continue
    }
    let connection = RemoteConnection::RemoteConnection(config)
    let timeout_ms = @mcp.mcp_timeout_ms(config.timeout_seconds)
    let outcome : Result[
      (@mcp_sdk.MCPClient, Array[@mcp_sdk.ToolDefinition]),
      Error,
    ] = Ok(
      @async.with_timeout(timeout_ms, async fn() {
        let client = @mcp_sdk.MCPClient::connect_http(
          url=config.url,
          name="pim",
          version="0.6.0",
          extra_headers=config.headers,
        )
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
  let bindings = build_bindings(connections)
  {
    connections,
    bindings,
    tool_definitions: @mcp.build_mcp_tool_definitions(bindings),
    connection_errors: errors,
  }
}

///|
/// Returns the remote MCP tools with `codemode` exposure, in connection and tool order.
pub fn RemoteMcpManager::bindings(
  self : RemoteMcpManager,
) -> Array[@mcp.McpToolBinding] {
  self.bindings.copy()
}

///|
/// Returns the remote MCP tools with `codemode` exposure, in connection and tool order.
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
pub async fn RemoteMcpManager::close(self : RemoteMcpManager) -> Unit {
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
