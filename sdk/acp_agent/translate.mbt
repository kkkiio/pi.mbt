///|
fn text_block(text : String) -> @acp_v2.ContentBlock {
  @acp_v2.ContentBlock::TextBlock(text~)
}

///|
fn image_block(data : String, mime_type : String) -> @acp_v2.ContentBlock {
  @acp_v2.ContentBlock::ImageBlock(data~, mime_type~)
}

///|
fn tool_kind(name : String) -> @acp_v2.ToolKind {
  match name {
    "bash" => @acp_v2.ToolKind::ToolExecute
    "read" => @acp_v2.ToolKind::ToolRead
    "edit" | "write" => @acp_v2.ToolKind::ToolEdit
    _ => @acp_v2.ToolKind::ToolOther
  }
}

///|
fn tool_title(name : String, args : @json.Json?) -> String {
  if name == @coding_agent.BASH_TOOL_NAME {
    match args {
      Some(Object(fields)) =>
        match fields.get("command") {
          Some(String(command)) => command
          _ => name
        }
      _ => name
    }
  } else {
    name
  }
}

///|
fn parse_partial_args(text : String) -> @json.Json {
  let parsed = @json.parse(text) catch { _ => @json.Json::null() }
  match parsed {
    Object(_) => parsed
    _ => @json.Json::object({ "partialArgs": @json.Json::string(text) })
  }
}

///|
fn tool_call_update(
  id : String,
  title~ : @acp_v2.Patch[String],
  kind~ : @acp_v2.Patch[@acp_v2.ToolKind],
  status~ : @acp_v2.Patch[@acp_v2.ToolCallStatus],
  content~ : @acp_v2.Patch[Array[@acp_v2.ContentBlock]],
  raw_input~ : @acp_v2.Patch[@json.Json],
  raw_output~ : @acp_v2.Patch[@json.Json],
) -> @acp_v2.SessionUpdate {
  @acp_v2.SessionUpdate::ToolCallUpdate(update={
    tool_call_id: id,
    title,
    kind,
    status,
    content,
    raw_input,
    raw_output,
  })
}

///|
fn tool_contents(
  content : ArrayView[@agent_loop.InputMessageContent],
) -> Array[@acp_v2.ContentBlock] {
  let out : Array[@acp_v2.ContentBlock] = []
  for item in content {
    match item {
      @agent_loop.InputMessageContent::Text(text) => out.push(text_block(text))
      @agent_loop.InputMessageContent::Image(data~, mime_type~) =>
        out.push(image_block(data, mime_type))
    }
  }
  out
}

///|
fn content_blocks_from_prompt(
  blocks : Array[@acp_v2.ContentBlock],
) -> Array[@agent_loop.InputMessageContent] {
  let content : Array[@agent_loop.InputMessageContent] = []
  for block in blocks {
    match block {
      @acp_v2.ContentBlock::TextBlock(text~) =>
        content.push(@agent_loop.InputMessageContent::Text(text))
      @acp_v2.ContentBlock::ImageBlock(data~, mime_type~) =>
        content.push(@agent_loop.InputMessageContent::Image(data~, mime_type~))
      @acp_v2.ContentBlock::ResourceLinkBlock(uri~, name~) => {
        let _ = name
        content.push(
          @agent_loop.InputMessageContent::Text("\n[Context] \{uri}"),
        )
      }
      @acp_v2.ContentBlock::ResourceTextBlock(uri~, text~) =>
        content.push(
          @agent_loop.InputMessageContent::Text(
            "\n[Embedded Context] \{uri}\n\{text}",
          ),
        )
      @acp_v2.ContentBlock::ResourceBlobBlock(uri~, blob~, mime_type~) => {
        let _ = (blob, mime_type)
        content.push(
          @agent_loop.InputMessageContent::Text("\n[Embedded Context] \{uri}"),
        )
      }
      @acp_v2.ContentBlock::AudioBlock(data~, mime_type~) => {
        let _ = data
        content.push(
          @agent_loop.InputMessageContent::Text(
            "\n[Audio] (\{mime_type}) not supported",
          ),
        )
      }
    }
  }
  content
}

///|
fn patch_json(value : @json.Json?) -> @acp_v2.Patch[@json.Json] {
  match value {
    Some(json) => @acp_v2.Patch::PatchSet(json)
    None => @acp_v2.Patch::PatchOmit
  }
}
