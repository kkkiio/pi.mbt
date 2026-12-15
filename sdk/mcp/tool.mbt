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
/// One MCP tool together with its server metadata and a caller that invokes it.
pub(all) struct McpToolBinding {
  server : String
  timeout_ms : Int32
  tool : @mcp_sdk.ToolDefinition
  /// Sends a tools/call request for the tool and its JSON arguments.
  call : async (String, Json) -> @mcp_sdk.ToolResult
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
    exposure=@tools.ToolExposure::Codemode,
    execute=(_, input, _) => {
      let outcome : Result[@mcp_sdk.ToolResult, Error] = Ok(
        (binding.call)(tool.name, input),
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
/// Builds tool definitions with `codemode` exposure from connected MCP tools.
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
/// Lists every MCP tool from `client`, following `nextCursor` pages until complete.
pub async fn list_all_mcp_tools(
  client : @mcp_sdk.MCPClient,
) -> Array[@mcp_sdk.ToolDefinition] {
  let tools : Array[@mcp_sdk.ToolDefinition] = []
  let mut cursor : String? = None
  for ;; {
    let listed = match cursor {
      None => client.list_tools()
      Some(cursor) => client.list_tools(cursor~)
    }
    tools.append(listed.tools)
    match listed.next_cursor {
      Some(next) if !next.is_empty() => cursor = Some(next)
      _ => break
    }
  }
  tools
}
