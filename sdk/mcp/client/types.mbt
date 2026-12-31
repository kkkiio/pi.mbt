///|
/// Adapted for Pi from moonbitlang/openseek (mcp/types.mbt, Apache-2.0).
/// An MCP-layer failure: the server sent a response that could not be read as
/// the expected MCP shape. A JSON-RPC *error* reply surfaces separately as
/// `@jsonrpc.ResponseError`.
pub suberror McpError {
  /// The server's response did not match the expected MCP shape; the string
  /// says what was wrong.
  Protocol(String)
  /// `server/discover` succeeded but only listed legacy protocol versions.
  LegacyOnly(String)
}

///|
impl Show for McpError with fn output(self, logger) {
  match self {
    Protocol(message) => logger.write_string("mcp protocol error: \{message}")
    LegacyOnly(message) =>
      logger.write_string("mcp legacy-only server: \{message}")
  }
}

///|
/// A tool advertised by an MCP server via `tools/list`.
#derive(Eq, Debug)
pub struct McpTool {
  /// The tool's name as the server exposes it (before Pi namespaces it).
  name : String
  title : String?
  /// Human-readable description, or "" when the server omits one.
  description : String
  annotations : Json?
  /// The tool's JSON Schema for arguments, forwarded to the model unchanged.
  /// Defaults to an open object schema when the server omits `inputSchema`.
  input_schema : Json
  /// The JSON Schema of the tool's `structuredContent`, when the server
  /// declares one (`outputSchema`, since 2025-06-18) as an object.
  output_schema : Json?
}

///|
/// Preserves the full tool response alongside the decoded content and error flag.
#derive(Eq, Debug)
pub struct CallToolResult {
  content : Array[Json]
  structured_content : Json?
  is_error : Bool
  raw : Json
}

///|
/// Builds a successful single-text response for an in-process tool.
pub fn CallToolResult::text(text : String) -> CallToolResult {
  let content : Array[Json] = [{ "type": "text", "text": text }]
  {
    content,
    structured_content: None,
    is_error: false,
    raw: { "content": content },
  }
}

///|
/// Joins the text blocks of a response in wire order.
pub fn CallToolResult::render_text(self : CallToolResult) -> String {
  let parts = []
  for block in self.content {
    if block is { "type": "text", "text": String(text), .. } {
      parts.push(text)
    }
  }
  parts.join("\n")
}

///|
/// What discovery or legacy initialization reported: the selected protocol version
/// and identity. `server_name`/`server_version` are absent when the server omits
/// `serverInfo`.
#derive(Eq, Debug)
pub struct InitializeResult {
  protocol_version : String
  server_name : String?
  server_version : String?
  instructions : String?
}

///|
/// Decode an `initialize` result. Raises `Protocol` when `protocolVersion` is
/// missing (the one field the handshake cannot proceed without).
fn decode_initialize_result(result : Json) -> InitializeResult raise {
  guard result is { "protocolVersion": String(protocol_version), .. } else {
    raise Protocol("initialize result is missing a string `protocolVersion`")
  }
  let server_name = match result {
    { "serverInfo": { "name": String(name), .. }, .. } => Some(name)
    _ => None
  }
  let server_version = match result {
    { "serverInfo": { "version": String(version), .. }, .. } => Some(version)
    _ => None
  }
  let instructions = optional_string(result, "instructions")
  { protocol_version, server_name, server_version, instructions, }
}

///|
/// Decode one page of a `tools/list` result: its tools and the `nextCursor`
/// (when the server paginates). Raises `Protocol` when the `tools` array is
/// absent.
fn decode_tools_page(result : Json) -> (Array[McpTool], String?) raise {
  guard result is { "tools": Array(entries), .. } else {
    raise Protocol("tools/list result is missing a `tools` array")
  }
  let tools = entries.map(decode_tool)
  let cursor = optional_string(result, "nextCursor")
  (tools, cursor)
}

///|
/// Decode one tool entry. Raises `Protocol` when it has no string `name`.
fn decode_tool(entry : Json) -> McpTool raise {
  guard entry is { "name": String(name), .. } else {
    raise Protocol("tool entry is missing a string `name`")
  }
  let description = optional_string(entry, "description").unwrap_or("")
  let input_schema : Json = match entry {
    { "inputSchema": schema, .. } => schema
    _ => { "type": "object" }
  }
  let output_schema = match entry {
    { "outputSchema": Object(_) as schema, .. } => Some(schema)
    _ => None
  }
  let annotations = match entry {
    { "annotations": value, .. } => Some(value)
    _ => None
  }
  {
    name,
    title: optional_string(entry, "title"),
    annotations,
    description,
    input_schema,
    output_schema,
  }
}

///|
/// Decode a `tools/call` result. A missing `content` array yields empty content;
/// `isError` defaults to false.
fn decode_call_result(result : Json) -> CallToolResult raise {
  let content = match result {
    { "content": Array(blocks), .. } => blocks
    { "content": _, .. } => raise Protocol("invalid tools/call content")
    _ => []
  }
  for block in content {
    guard block is { "type": String(_), .. } else {
      raise Protocol("invalid content block")
    }
  }
  let structured_content = match result {
    { "structuredContent": value, .. } => Some(value)
    _ => None
  }
  let is_error = result is { "isError": true, .. }
  { content, structured_content, is_error, raw: result, }
}

///|
/// Creates a tool description with a name and argument schema.
pub fn McpTool::new(name : String, input_schema : Json) -> McpTool {
  {
    name,
    input_schema,
    description: "",
    title: None,
    output_schema: None,
    annotations: None,
  }
}

///|
fn optional_string(json : Json, key : String) -> String? {
  guard json is Object(fields) && fields.get(key) is Some(String(text)) else {
    return None
  }
  Some(text)
}
