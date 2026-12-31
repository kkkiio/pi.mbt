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
    "bash" | "codemode" => @acp_v2.ToolKind::ToolExecute
    "read" => @acp_v2.ToolKind::ToolRead
    "edit" | "write" => @acp_v2.ToolKind::ToolEdit
    _ => @acp_v2.ToolKind::ToolOther
  }
}

///|
fn tool_title(name : String, args : @json.Json?) -> String {
  match name {
    _ if name == @coding_agent.BASH_TOOL_NAME =>
      match args {
        Some(Object(fields)) =>
          match fields.get("command") {
            Some(String(command)) => command
            _ => name
          }
        _ => name
      }
    _ if name == @coding_agent.CODEMODE_TOOL_NAME =>
      match args {
        Some(Object(fields)) =>
          match fields.get("code") {
            Some(String(code)) => codemode_call_title(code)
            _ => name
          }
        _ => name
      }
    _ => name
  }
}

///|
/// One-line title for a codemode call, taken from the first non-blank line of its code.
///
/// `code` is the raw script body. Returns `codemode` when `code` has no non-blank line; otherwise the first non-blank line, truncated to 80 characters.
fn codemode_call_title(code : String) -> String {
  let first = code
    .split("\n")
    .iter()
    .filter(line => line.trim() != "")
    .next()
    .map(line => line.trim().to_owned())
    .unwrap_or("")
  if first == "" {
    @coding_agent.CODEMODE_TOOL_NAME
  } else if first.length() > 80 {
    first[0:80].to_owned() + "…"
  } else {
    first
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
        for item in @agent_loop.sourced_image(data~, mime_type~) {
          content.push(item)
        }
      @acp_v2.ContentBlock::ResourceLinkBlock(uri~, name~) =>
        match
          @agent_loop.source_ref_text(
            @agent_loop.ContentSource::Resource(uri~, name=Some(name)),
          ) {
          Some(reference) =>
            content.push(
              @agent_loop.InputMessageContent::Text("\n[Context] \{reference}"),
            )
          None => ()
        }
      @acp_v2.ContentBlock::ResourceTextBlock(uri~, text~) =>
        match
          @agent_loop.source_ref_text(
            @agent_loop.ContentSource::Resource(uri~, name=None),
          ) {
          Some(reference) =>
            content.push(
              @agent_loop.InputMessageContent::Text(
                "\n[Embedded Context] \{reference}\n\{text}",
              ),
            )
          None => content.push(@agent_loop.InputMessageContent::Text(text))
        }
      @acp_v2.ContentBlock::ResourceBlobBlock(uri~, blob~, mime_type~) =>
        if mime_type.has_prefix("image/") {
          for
            item in @agent_loop.sourced_image(
              source=Some(@agent_loop.ContentSource::Resource(uri~, name=None)),
              data=blob,
              mime_type~,
            ) {
            content.push(item)
          }
        } else {
          match
            @agent_loop.source_ref_text(
              @agent_loop.ContentSource::Resource(uri~, name=None),
            ) {
            Some(reference) =>
              content.push(
                @agent_loop.InputMessageContent::Text(
                  "\n[Embedded Context] \{reference}",
                ),
              )
            None => ()
          }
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
