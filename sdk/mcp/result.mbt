///|
let mcp_content_schema : Json = {
  "title": "McpContent",
  "type": "object",
  "properties": {
    "type": { "enum": ["text", "image", "audio", "resource_link", "resource"] },
    "text": { "type": "string" },
    "data": { "type": "string" },
    "mimeType": { "type": "string" },
  },
  "required": ["type"],
  "additionalProperties": true,
}

///|
let schema_data_keywords : Array[String] = [
  "const", "enum", "default", "examples",
]

///|
let schema_map_keywords : Array[String] = [
  "properties", "patternProperties", "dependentSchemas", "dependencies", "$defs",
  "definitions",
]

///|
fn relocate_schema(schema : Json, pointer : String) -> Json {
  match schema {
    Array(items) =>
      Json::array(items.map(item => relocate_schema(item, pointer)))
    Object(fields) => {
      let out : Map[String, Json] = Map([])
      for key, value in fields {
        if key == "$ref" &&
          value is String(reference) &&
          (reference == "#" || reference.has_prefix("#/")) {
          out.set(key, Json::string(pointer + reference[1:].to_owned()))
        } else if schema_data_keywords.contains(key) {
          out.set(key, value)
        } else if schema_map_keywords.contains(key) && value is Object(entries) {
          let relocated : Map[String, Json] = Map([])
          for name, sub in entries {
            relocated.set(name, relocate_schema(sub, pointer))
          }
          out.set(key, Json::object(relocated))
        } else {
          out.set(key, relocate_schema(value, pointer))
        }
      }
      Json::object(out)
    }
    _ => schema
  }
}

///|
fn create_mcp_result_schema(structured_schema : Json?) -> Json {
  let structured = match structured_schema {
    Some(schema) => relocate_schema(schema, "#/properties/structuredContent")
    None => Json::object({})
  }
  {
    "type": "object",
    "properties": {
      "content": { "type": "array", "items": mcp_content_schema },
      "structuredContent": structured,
      "isError": { "type": "boolean" },
    },
    "required": ["content"],
    "additionalProperties": true,
  }
}

///|
fn resource_source(resource : Json) -> @agent_loop.ContentSource {
  let uri = match resource {
    { "uri": String(uri), .. } => uri
    _ => ""
  }
  let name = match resource {
    { "name": String(name), .. } => Some(name)
    _ => None
  }
  @agent_loop.ContentSource::Resource(uri~, name~)
}

///|
fn model_content_blocks(block : Json) -> Array[@agent_loop.InputMessageContent] {
  match block {
    { "type": "text", "text": String(text), .. } => [Text(text)]
    { "type": "image", "data": String(data), "mimeType": String(mime_type), .. } =>
      @agent_loop.sourced_image(data~, mime_type~)
    { "type": "audio", "mimeType": String(mime), .. } =>
      [Text("[audio \{mime} omitted]")]
    { "type": "resource_link", "name": String(name), "uri": String(uri), .. } =>
      match
        @agent_loop.source_ref_text(
          @agent_loop.ContentSource::Resource(uri~, name=Some(name)),
        ) {
        Some(reference) => [Text(reference)]
        None => []
      }
    {
      "type": "resource",
      "resource": { "text": String(text), .. } as resource,
      ..
    } =>
      match @agent_loop.source_ref_text(resource_source(resource)) {
        Some(reference) => [Text("\n[Embedded Context] \{reference}\n\{text}")]
        None => [Text(text)]
      }
    {
      "type": "resource",
      "resource": { "blob": String(data), "mimeType": String(mime_type), .. } as resource,
      ..
    } if mime_type.has_prefix("image/") =>
      @agent_loop.sourced_image(
        source=Some(resource_source(resource)),
        data~,
        mime_type~,
      )
    {
      "type": "resource",
      "resource": { "uri": String(uri), .. } as resource,
      ..
    } => {
      let mime = match resource {
        { "mimeType": String(m), .. } => m
        _ => "unknown type"
      }
      [Text("[binary resource \{uri} (\{mime}) omitted]")]
    }
    { "type": String(kind), .. } => [Text("[unsupported MCP content \{kind}]")]
    _ => [Text("[unsupported MCP content]")]
  }
}

///|
fn mcp_result_to_tool_result(
  server : String,
  tool : String,
  result : @mcp_sdk.CallToolResult,
) -> @agent_loop.ToolResult {
  let content : Array[@agent_loop.InputMessageContent] = []
  for block in result.content {
    for item in model_content_blocks(block) {
      content.push(item)
    }
  }
  if content.is_empty() {
    match result.structured_content {
      Some(value) =>
        content.push(@agent_loop.InputMessageContent::Text(value.stringify()))
      None => ()
    }
  }
  let fields : Map[String, Json] = { "content": Json(result.content) }
  if result.structured_content is Some(value) {
    fields["structuredContent"] = value
  }
  if result.raw is { "isError": True | False as value, .. } {
    fields["isError"] = value
  }
  let is_error = result.is_error
  if is_error {
    let has_text = content
      .iter()
      .any(item => {
        item is @agent_loop.InputMessageContent::Text(text) && !text.is_empty()
      })
    if !has_text {
      content.push(
        @agent_loop.InputMessageContent::Text(
          "MCP tool \{server}/\{tool} returned an error",
        ),
      )
    }
  }
  {
    content,
    details: { "server": Json::string(server), "tool": Json::string(tool) },
    is_error,
    structured_content: Some(Json(fields)),
    usage: None,
  }
}
