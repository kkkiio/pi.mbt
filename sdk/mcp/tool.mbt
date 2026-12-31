///|
/// Converts a per-request timeout in seconds to milliseconds, at least 1ms.
pub fn mcp_timeout_ms(timeout_seconds : Double) -> Int32 {
  let ms = (timeout_seconds * 1000.0).to_int()
  if ms < 1 {
    1
  } else {
    ms
  }
}

///|
/// Extracts the readable message from an MCP client error.
pub fn mcp_error_text(error : Error) -> String {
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
fn mcp_tool_description(server : String, tool : @mcp_sdk.McpTool) -> String {
  if !tool.description.trim().is_empty() {
    tool.description.trim().to_owned()
  } else {
    match tool.title {
      Some(title) if !title.trim().is_empty() => title.trim().to_owned()
      _ => "MCP tool \{tool.name} from server \{server}"
    }
  }
}

///|
/// Builds the per-call `_meta` object for a tool invocation.
pub type McpCallMetaProvider = (String, String) -> Json?

///|
/// Builds the per-call `_meta` object for a server, tool, and call id.
pub type McpServerMetaProvider = (String, String, String) -> Json?

///|
/// One MCP tool together with its server metadata and a caller that invokes it.
pub(all) struct McpToolBinding {
  server : String
  timeout_ms : Int32
  tool : @mcp_sdk.McpTool
  /// Tool exposure registered for this tool; defaults to `Codemode`.
  exposure : @tools.ToolExposure
  /// Sends a tools/call request for the tool with the call id and JSON arguments.
  call : async (String, Json) -> @mcp_sdk.CallToolResult
}

///|
fn new_mcp_tool_definition(
  binding : McpToolBinding,
  name : String,
) -> @tools.ToolDefinition {
  let server = binding.server
  let tool = binding.tool
  @tools.ToolDefinition::new(
    name~,
    label="\{server}/\{tool.name}",
    description=mcp_tool_description(server, tool),
    parameters=normalize_input_schema(tool.input_schema),
    output_schema=Some(create_mcp_result_schema(tool.output_schema)),
    exposure=binding.exposure,
    execute=(call_id, input, _) => {
      let outcome : Result[@mcp_sdk.CallToolResult, Error] = Ok(
        (binding.call)(call_id, input),
      ) catch {
        err if @async.is_being_cancelled() => raise err
        err => Err(err)
      }
      match outcome {
        Ok(result) => mcp_result_to_tool_result(server, tool.name, result)
        Err(err) =>
          {
            content: [
              @agent_loop.InputMessageContent::Text(
                "MCP tool \{server}/\{tool.name} failed: \{mcp_error_text(err)}",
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
/// Builds tool definitions with each binding's exposure from connected MCP tools.
/// Names are sanitized and collisions or overlong names get deterministic hash suffixes.
pub fn build_mcp_tool_definitions(
  bindings : ArrayView[McpToolBinding],
) -> Array[@tools.ToolDefinition] {
  let base_names = bindings.map(binding => {
    create_mcp_tool_name(binding.server, binding.tool.name)
  })
  let owners : Map[String, String] = Map([])
  let definitions : Array[@tools.ToolDefinition] = []
  for index, binding in bindings {
    let owner = binding.server + "\u{0}" + binding.tool.name
    let base = base_names[index]
    let duplicated = base_names
      .iter()
      .filter(candidate => candidate == base)
      .count() >
      1
    let final_name = create_mcp_tool_name(binding.server, binding.tool.name, is_taken=name => {
      if duplicated && name == base {
        return true
      }
      match owners.get(name) {
        Some(existing) => existing != owner
        None => false
      }
    })
    owners.set(final_name, owner)
    definitions.push(new_mcp_tool_definition(binding, final_name))
  }
  definitions
}

///|
/// Binds discovered tools to a live client under a server name.
/// Each call has an independent timeout. Keep the client open while using the bindings.
pub fn bind_tools(
  client : @mcp_sdk.McpClient,
  tools : ArrayView[@mcp_sdk.McpTool],
  server~ : String,
  timeout_ms~ : Int32 = 60000,
  exposure~ : McpExposure = McpExposure::Codemode,
  tool_exposure~ : Map[String, McpExposure] = Map([]),
  meta~ : McpCallMetaProvider = fn(_, _) { None },
) -> Array[McpToolBinding] {
  tools.map(tool => McpToolBinding::{
    server,
    timeout_ms,
    tool,
    exposure: resolve_mcp_tool_exposure(
      exposure~,
      tool_exposures=tool_exposure,
      tool_name=tool.name,
    ).to_tool_exposure(),
    call: async fn(call_id, input) {
      let meta_json = meta(tool.name, call_id)
      @async.with_timeout(timeout_ms, () => {
        client.call_tool(name=tool.name, arguments=input, meta?=meta_json)
      })
    },
  })
}
