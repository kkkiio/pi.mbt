///|
/// A tool exposed to the model in a trajectory snapshot.
pub(all) enum SnapshotTool {
  /// A function tool with a name, description, and JSON schema.
  Function(@agent_loop.ToolDefinition)
  /// A provider-hosted tool without a local schema.
  Hosted(@agent_loop.HostedTool)
}

///|
/// A deterministic snapshot of one model-facing trajectory.
pub(all) struct Snapshot {
  system_prompt : String
  tools : Array[SnapshotTool]
  messages : Array[@agent_loop.AgentMessage]
}

///|
/// Builds a snapshot from messages and model-facing context.
///
/// - `messages`: conversation messages in trajectory order.
/// - `system_prompt`: assembled system prompt; omitted from YAML when empty.
/// - `tools`: function tool definitions exposed to the model.
/// - `hosted_tools`: provider-hosted tools exposed alongside function tools.
/// - Returns: a snapshot with function tools followed by hosted tools.
pub fn Snapshot::new(
  messages~ : ArrayView[@agent_loop.AgentMessage] = [],
  system_prompt~ : String = "",
  tools~ : ArrayView[@agent_loop.ToolDefinition] = [],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
) -> Snapshot {
  let all_tools : Array[SnapshotTool] = []
  for tool in tools {
    all_tools.push(Function(tool))
  }
  for tool in hosted_tools {
    all_tools.push(Hosted(tool))
  }
  { system_prompt, tools: all_tools, messages: messages.to_owned(), }
}

///|
/// Builds a snapshot from session journal entries after applying `ContextEdit` omissions.
///
/// - `entries`: session journal entries.
/// - `system_prompt`: assembled system prompt; omitted from YAML when empty.
/// - `tools`: function tool definitions exposed to the model.
/// - `hosted_tools`: provider-hosted tools exposed alongside function tools.
/// - Returns: a snapshot whose messages exclude entries replaced by `ContextEdit`.
pub fn Snapshot::from_entries(
  entries : ArrayView[@agent_session.SessionEntry],
  system_prompt~ : String = "",
  tools~ : ArrayView[@agent_loop.ToolDefinition] = [],
  hosted_tools~ : ArrayView[@agent_loop.HostedTool] = [],
) -> Snapshot {
  let omitted : Set[String] = Set([])
  for entry in entries {
    if entry.content
      is @agent_session.SessionEntryContent::ContextEdit(target_id~) {
      omitted.insert(target_id)
    }
  }
  let messages : Array[@agent_loop.AgentMessage] = []
  for entry in entries {
    if !omitted.contains(entry.id) &&
      entry.content is @agent_session.SessionEntryContent::Message(message) {
      messages.push(message)
    }
  }
  Snapshot::new(messages~, system_prompt~, tools~, hosted_tools~)
}

///|
/// Renders the snapshot as deterministic YAML with `system_prompt`, `tools`, and `messages` sections.
///
/// - Returns: YAML document with empty sections omitted; an empty snapshot renders as `{}`.
pub fn Snapshot::to_yaml(self : Snapshot) -> String {
  let buf = StringBuilder()
  let mut wrote_section = false
  if !self.system_prompt.is_empty() {
    write_yaml_field(buf, "system_prompt", self.system_prompt, 2)
    wrote_section = true
  }
  if !self.tools.is_empty() {
    if wrote_section {
      buf.write_string("\n")
    }
    buf.write_string("tools:\n")
    for i, tool in self.tools {
      if i > 0 {
        buf.write_string("\n")
      }
      match tool {
        Function(definition) => {
          buf.write_string("  - kind: function\n")
          write_yaml_field(buf, "    name", definition.name, 6)
          write_yaml_field(buf, "    description", definition.description, 6)
          write_yaml_json_entry(
            buf,
            "    ",
            "parameters",
            definition.parameters,
            4,
          )
        }
        Hosted(tool) => {
          buf.write_string("  - kind: hosted\n")
          write_yaml_field(buf, "    name", hosted_tool_name(tool), 6)
        }
      }
    }
    wrote_section = true
  }
  if !self.messages.is_empty() {
    if wrote_section {
      buf.write_string("\n")
    }
    buf.write_string("messages:\n")
    let body = StringBuilder()
    render_messages(body, self.messages)
    append_indented(buf, body.to_string(), 2)
    wrote_section = true
  }
  if !wrote_section {
    buf.write_string("{}\n")
  }
  buf.to_string()
}

///|
fn hosted_tool_name(tool : @agent_loop.HostedTool) -> String {
  match tool {
    @agent_loop.HostedTool::WebSearch => "web_search"
    @agent_loop.HostedTool::WebFetch => "web_fetch"
  }
}

///|
fn render_messages(
  buf : StringBuilder,
  messages : ArrayView[@agent_loop.AgentMessage],
) -> Unit {
  for i, message in messages {
    if i > 0 {
      buf.write_string("\n")
    }
    match message {
      @agent_loop.AgentMessage::User(user) => {
        let text = format_input_contents(user.content)
        write_yaml_field(buf, "- user", text, 4)
      }
      @agent_loop.AgentMessage::Assistant(assistant) => {
        let normal_stop = assistant.stop_reason is @agent_loop.StopReason::Stop ||
          assistant.stop_reason is @agent_loop.StopReason::ToolUse
        if normal_stop &&
          assistant.error_message is None &&
          assistant.content
          is [@agent_loop.GenerationMessageContent::Text(text, ..)] {
          write_yaml_field(buf, "- assistant", text, 4)
        } else {
          buf.write_string("- assistant:\n")
          for block in assistant.content {
            match block {
              @agent_loop.GenerationMessageContent::Thinking(thinking, ..) =>
                write_yaml_field(buf, "    - thinking", thinking, 8)
              @agent_loop.GenerationMessageContent::Text(text, ..) =>
                write_yaml_field(buf, "    - text", text, 8)
              @agent_loop.GenerationMessageContent::HostedToolResult(result) => {
                buf.write_string(
                  "    - hosted_tool_result: \{result.tool_name}\n",
                )
                write_yaml_json_entry(buf, "      ", "result", result.result, 6)
              }
              @agent_loop.GenerationMessageContent::ToolCall(call, ..) => {
                buf.write_string("    - tool_call: \{call.name}\n")
                if call.name == "codemode" &&
                  call.arguments is Object(fields) &&
                  fields.length() == 1 &&
                  fields.get("code") is Some(String(code)) {
                  write_yaml_field(buf, "      code", code, 8)
                } else if !(call.arguments is Object(fields) &&
                  fields.is_empty()) {
                  write_yaml_json_entry(
                    buf,
                    "      ",
                    "args",
                    call.arguments,
                    6,
                  )
                }
              }
            }
          }
          if !normal_stop {
            let reason = match assistant.stop_reason {
              @agent_loop.StopReason::Pending => "pending"
              @agent_loop.StopReason::Stop => "stop"
              @agent_loop.StopReason::Length => "length"
              @agent_loop.StopReason::ToolUse => "toolUse"
              @agent_loop.StopReason::Aborted => "aborted"
              @agent_loop.StopReason::Error => "error"
            }
            buf.write_string("    - stop_reason: \{reason}\n")
            if assistant.error_message is Some(err) {
              write_yaml_field(buf, "      error_message", err, 8)
            }
          }
        }
      }
      @agent_loop.AgentMessage::ToolResult(result) => {
        buf.write_string("- tool_result: \{result.tool_name}\n")
        if result.is_error {
          buf.write_string("  is_error: true\n")
        }
        if result.details is Some({ "calls": Array(calls), .. }) &&
          !calls.is_empty() {
          buf.write_string("  calls:\n")
          for call in calls {
            if call
              is {
                "name": String(name),
                "args": String(args),
                "status": String(status),
                ..
              } {
              let entry = if call is { "error": String(err), .. } {
                "\{name}(\{args}) -> \{status}: \{err}"
              } else {
                "\{name}(\{args}) -> \{status}"
              }
              write_yaml_list_item(buf, entry, 4)
            }
          }
        }
        let output = format_input_contents(result.content)
        write_yaml_field(buf, "  output", output, 4)
      }
    }
  }
}

///|
fn format_input_contents(
  contents : ArrayView[@agent_loop.InputMessageContent],
) -> String {
  let parts : Array[String] = []
  for item in contents {
    match item {
      @agent_loop.InputMessageContent::Text(text) => parts.push(text)
      @agent_loop.InputMessageContent::Image(mime_type~, ..) =>
        parts.push("![image](\{mime_type})")
    }
  }
  parts.join("\n")
}

///|
fn append_indented(buf : StringBuilder, text : String, indent : Int32) -> Unit {
  let pad = " ".repeat(indent)
  let trimmed = text.trim_end(chars="\n")
  for line in trimmed.split("\n") {
    if line.is_empty() {
      buf.write_string("\n")
    } else {
      buf.write_string("\{pad}\{line}\n")
    }
  }
}

///|
fn write_yaml_json_entry(
  buf : StringBuilder,
  prefix : String,
  key : String,
  value : Json,
  map_indent : Int32,
) -> Unit {
  let key_text = yaml_key(key)
  match value {
    Json::String(text) =>
      write_yaml_field(buf, "\{prefix}\{key_text}", text, map_indent + 2)
    Json::Null | Json::True | Json::False | Json::Number(_) =>
      buf.write_string("\{prefix}\{key_text}: \{value.stringify()}\n")
    Json::Array(items) =>
      if items.is_empty() {
        buf.write_string("\{prefix}\{key_text}: []\n")
      } else {
        buf.write_string("\{prefix}\{key_text}:\n")
        write_yaml_json_array(buf, items, map_indent + 2)
      }
    Json::Object(fields) =>
      if fields.is_empty() {
        buf.write_string("\{prefix}\{key_text}: {}\n")
      } else {
        buf.write_string("\{prefix}\{key_text}:\n")
        write_yaml_json_object(buf, fields, map_indent + 2)
      }
  }
}

///|
fn write_yaml_json_object(
  buf : StringBuilder,
  fields : Map[String, Json],
  indent : Int32,
) -> Unit {
  let keys = fields.keys().to_array()
  keys.sort()
  let pad = " ".repeat(indent)
  for key in keys {
    match fields.get(key) {
      Some(value) => write_yaml_json_entry(buf, pad, key, value, indent)
      None => ()
    }
  }
}

///|
fn write_yaml_json_array(
  buf : StringBuilder,
  items : Array[Json],
  indent : Int32,
) -> Unit {
  let pad = " ".repeat(indent)
  for item in items {
    match item {
      Json::String(text) => write_yaml_list_item(buf, text, indent)
      Json::Null | Json::True | Json::False | Json::Number(_) =>
        buf.write_string("\{pad}- \{item.stringify()}\n")
      Json::Array(inner) =>
        if inner.is_empty() {
          buf.write_string("\{pad}- []\n")
        } else {
          buf.write_string("\{pad}-\n")
          write_yaml_json_array(buf, inner, indent + 2)
        }
      Json::Object(fields) =>
        if fields.is_empty() {
          buf.write_string("\{pad}- {}\n")
        } else {
          let keys = fields.keys().to_array()
          keys.sort()
          for i, key in keys {
            match fields.get(key) {
              Some(value) =>
                if i == 0 {
                  write_yaml_json_entry(buf, "\{pad}- ", key, value, indent + 2)
                } else {
                  write_yaml_json_entry(
                    buf,
                    " ".repeat(indent + 2),
                    key,
                    value,
                    indent + 2,
                  )
                }
              None => ()
            }
          }
        }
    }
  }
}

///|
fn yaml_key(key : String) -> String {
  if is_simple_yaml_key(key) {
    key
  } else {
    Json::string(key).stringify()
  }
}

///|
fn is_simple_yaml_key(key : String) -> Bool {
  if key.is_empty() {
    return false
  }
  let mut first = true
  for c in key {
    if first {
      guard c.is_ascii_alphabetic() || c == '_' else { return false }
      first = false
    } else {
      guard c.is_ascii_alphabetic() ||
        c.is_ascii_digit() ||
        c == '_' ||
        c == '-' ||
        c == '.' else {
        return false
      }
    }
  }
  !is_yaml_non_string_scalar(key)
}

///|
fn write_yaml_field(
  buf : StringBuilder,
  key : String,
  value : String,
  block_indent : Int32,
) -> Unit {
  if value.is_empty() {
    buf.write_string("\{key}: \"\"\n")
    return
  }
  if can_plain_yaml(value) {
    buf.write_string("\{key}: \{value}\n")
    return
  }
  if value.contains("\n") && can_block_yaml(value) {
    buf.write_string("\{key}: ")
    write_yaml_block_tail(buf, value, block_indent)
    return
  }
  buf.write_string("\{key}: \{Json::string(value).stringify()}\n")
}

///|
fn write_yaml_list_item(
  buf : StringBuilder,
  value : String,
  indent : Int32,
) -> Unit {
  let pad = " ".repeat(indent)
  if value.is_empty() {
    buf.write_string("\{pad}- \"\"\n")
    return
  }
  if can_plain_yaml(value) {
    buf.write_string("\{pad}- \{value}\n")
    return
  }
  if value.contains("\n") && can_block_yaml(value) {
    buf.write_string("\{pad}- ")
    write_yaml_block_tail(buf, value, indent + 2)
    return
  }
  buf.write_string("\{pad}- \{Json::string(value).stringify()}\n")
}

///|
fn write_yaml_block_tail(
  buf : StringBuilder,
  value : String,
  indent : Int32,
) -> Unit {
  let content = value.trim_end(chars="\n")
  let chomp = if trailing_newline_count(value) == 0 { "|-" } else { "|" }
  buf.write_string("\{chomp}\n")
  write_yaml_block_lines(buf, content, indent)
}

///|
fn write_yaml_block_lines(
  buf : StringBuilder,
  value : StringView,
  indent : Int32,
) -> Unit {
  let pad = " ".repeat(indent)
  for line in value.split("\n") {
    if line.is_empty() {
      buf.write_string("\n")
    } else {
      buf.write_string("\{pad}\{line}\n")
    }
  }
}

///|
fn trailing_newline_count(value : String) -> Int32 {
  let mut count = 0
  for c in value.rev_iter() {
    if c == '\n' {
      count += 1
    } else {
      break
    }
  }
  count
}

///|
fn can_plain_yaml(value : String) -> Bool {
  if value.is_empty() {
    return false
  }
  for c in value {
    if c == '\n' || c.is_ascii_control() {
      return false
    }
  }
  if value.has_prefix(" ") ||
    value.has_suffix(" ") ||
    value.has_suffix("\t") ||
    value.contains(": ") ||
    value.contains(" #") ||
    value.has_suffix(":") {
    return false
  }
  if is_yaml_non_string_scalar(value) {
    return false
  }
  let indicators = [
    "-", "?", ":", ",", "[", "]", "{", "}", "#", "&", "*", "!", "|", ">", "'", "\"",
    "%", "@", "`", "~", "=",
  ]
  for ind in indicators {
    if value.has_prefix(ind) {
      return false
    }
  }
  true
}

///|
fn is_yaml_non_string_scalar(value : String) -> Bool {
  if value
    is ("true"
    | "True"
    | "TRUE"
    | "false"
    | "False"
    | "FALSE"
    | "null"
    | "Null"
    | "NULL"
    | "yes"
    | "Yes"
    | "YES"
    | "no"
    | "No"
    | "NO"
    | "on"
    | "On"
    | "ON"
    | "off"
    | "Off"
    | "OFF"
    | "~") {
    return true
  }
  if value =~ re"^[0-9]{4}-[0-9]{1,2}-[0-9]{1,2}" || value =~ re"^[0-9][0-9_]*:" {
    return true
  }
  if value.has_prefix("+") || value.has_prefix("0x") || value.has_prefix("0o") {
    return true
  }
  if value is (".inf" | ".Inf" | ".INF" | ".nan" | ".NaN" | ".NAN") {
    return true
  }
  let int_ok = try {
    ignore(@string.parse_int64(value))
    true
  } catch {
    _ => false
  }
  if int_ok {
    return true
  }
  let double_ok = try {
    ignore(@string.parse_double(value))
    true
  } catch {
    _ => false
  }
  if double_ok {
    return true
  }
  let parsed : Json = @json.parse(value) catch { _ => return false }
  match parsed {
    Json::String(text) => text != value
    _ => true
  }
}

///|
fn can_block_yaml(value : String) -> Bool {
  if trailing_newline_count(value) > 1 {
    return false
  }
  let content = value.trim_end(chars="\n")
  if content.is_empty() {
    return false
  }
  for c in content {
    if c != '\n' && c.is_ascii_control() {
      return false
    }
  }
  let mut seen_non_empty = false
  for line in content.split("\n") {
    if !line.is_empty() {
      if line.has_suffix(" ") || line.has_suffix("\t") {
        return false
      }
      if !seen_non_empty {
        if line.has_prefix(" ") || line.has_prefix("\t") {
          return false
        }
        seen_non_empty = true
      }
    }
  }
  true
}
