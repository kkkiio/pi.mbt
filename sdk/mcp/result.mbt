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
fn script_content_block(block : @mcp_sdk.ContentBlock) -> Json {
  block.to_json()
}

///|
fn script_call_result(result : @mcp_sdk.ToolResult) -> Json {
  let fields : Map[String, Json] = Map([])
  fields.set("content", Json::array(result.content.map(script_content_block)))
  match result.structured_content {
    Some(value) => fields.set("structuredContent", value)
    None => ()
  }
  match result.is_error {
    Some(value) => fields.set("isError", Json::boolean(value))
    None => ()
  }
  Json::object(fields)
}

///|
fn model_content_block(
  block : @mcp_sdk.ContentBlock,
) -> @agent_loop.InputMessageContent {
  match block {
    @mcp_sdk.ContentBlock::Text(text, ..) =>
      @agent_loop.InputMessageContent::Text(text)
    @mcp_sdk.ContentBlock::Image(data, mime_type~, ..) =>
      @agent_loop.InputMessageContent::Image(data~, mime_type~)
    @mcp_sdk.ContentBlock::Audio(_, mime_type~, ..) =>
      @agent_loop.InputMessageContent::Text("[audio \{mime_type} omitted]")
    @mcp_sdk.ContentBlock::ResourceLink(link, ..) =>
      @agent_loop.InputMessageContent::Text("\{link.name}: \{link.uri}")
    @mcp_sdk.ContentBlock::EmbeddedResource(resource, ..) =>
      match resource.data {
        @mcp_sdk.ResourceData::Text(text) =>
          @agent_loop.InputMessageContent::Text(text)
        @mcp_sdk.ResourceData::Blob(blob) =>
          match resource.mime_type {
            Some(mime_type) if mime_type.has_prefix("image/") =>
              @agent_loop.InputMessageContent::Image(data=blob, mime_type~)
            Some(mime_type) =>
              @agent_loop.InputMessageContent::Text(
                "[binary resource \{resource.uri} (\{mime_type}) omitted]",
              )
            None =>
              @agent_loop.InputMessageContent::Text(
                "[binary resource \{resource.uri} (unknown type) omitted]",
              )
          }
      }
    @mcp_sdk.ContentBlock::Unknown(raw) => {
      let kind = match raw {
        Object(fields) =>
          match fields.get("type") {
            Some(String(kind)) => kind
            _ => ""
          }
        _ => ""
      }
      @agent_loop.InputMessageContent::Text(
        if kind.is_empty() {
          "[unsupported MCP content]"
        } else {
          "[unsupported MCP content \{kind}]"
        },
      )
    }
  }
}

///|
fn mcp_result_to_tool_result(
  server : String,
  tool : String,
  result : @mcp_sdk.ToolResult,
) -> @agent_loop.ToolResult {
  let content : Array[@agent_loop.InputMessageContent] = result.content.map(
    model_content_block,
  )
  if content.is_empty() {
    match result.structured_content {
      Some(value) =>
        content.push(@agent_loop.InputMessageContent::Text(value.stringify()))
      None => ()
    }
  }
  let is_error = result.is_error.unwrap_or(false)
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
    structured_content: Some(script_call_result(result)),
    usage: None,
  }
}
