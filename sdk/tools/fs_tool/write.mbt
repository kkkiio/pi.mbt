///|
pub const WRITE_TOOL_NAME = "write"

///|
let write_output_schema : Json = {
  "type": "object",
  "properties": {
    "path": {
      "type": "string",
      "description": "Path of the written file, as given",
    },
    "created": {
      "type": "boolean",
      "description": "Whether the file was newly created rather than overwritten",
    },
    "bytes": {
      "type": "integer",
      "description": "UTF-8 byte length of the written content",
    },
    "lines": {
      "type": "integer",
      "description": "Line count of the written content",
    },
  },
  "required": ["path", "created", "bytes", "lines"],
}

///|
/// Count lines the way `text.split("\\n").length` does: an empty text has no
/// lines, and a trailing newline does not open a new one.
fn count_lines(text : String) -> Int32 {
  if text.is_empty() {
    return 0
  }
  let mut lines = 1
  let mut i = 0
  while i < text.length() {
    if text[i] == '\n' && i + 1 < text.length() {
      lines = lines + 1
    }
    i = i + 1
  }
  lines
}

///|
/// Build the write tool.
///
/// `cwd` resolves relative paths.
pub fn new_write_tool_definition(
  cwd~ : String = @env.current_dir().unwrap(),
) -> @tools.ToolDefinition {
  @tools.ToolDefinition::new(
    name=WRITE_TOOL_NAME,
    label="write",
    description="Write content to a file. Creates the file if it doesn't exist, overwrites if it does. Automatically creates parent directories.",
    prompt_guidelines=[
      "Use write only for new files or complete rewrites; use edit for targeted changes to existing files.",
    ],
    parameters={
      "type": "object",
      "properties": {
        "path": {
          "type": "string",
          "description": "Path to the file to write (relative or absolute)",
        },
        "content": {
          "type": "string",
          "description": "Content to write to the file",
        },
      },
      "required": ["path", "content"],
      "additionalProperties": false,
    },
    output_schema=Some(write_output_schema),
    execute=(_, input, _) => execute_write_tool(cwd, input),
  )
}

///|
async fn execute_write_tool(
  cwd : String,
  input : Json,
) -> @agent_loop.ToolResult {
  let (path, content) = match input {
    { "path": String(path), "content": String(content), .. } => (path, content)
    _ =>
      return tool_error(
        "write tool input is invalid. Provide string fields \"path\" and \"content\".",
      )
  }
  if path.is_empty() {
    return tool_error("path must not be empty.")
  }
  let absolute = resolve_to_cwd(path, cwd)
  let lock = file_lock(absolute)
  lock.acquire()
  defer lock.release()
  write_file(absolute, path, content) catch {
    @xfs.FsError(message) =>
      tool_error("Could not write to \{path}. \{message}.")
    err => raise err
  }
}

///|
/// Create parent directories as needed and write `content` to `absolute` in
/// place, like pi's `fsWriteFile`: an existing destination keeps its
/// permissions, and a symlink target receives the write. Raises `FsError` on
/// I/O failure. The caller holds the file's lock, so the
/// created/overwritten distinction cannot race.
fn write_file(
  absolute : String,
  path : String,
  content : String,
) -> @agent_loop.ToolResult raise {
  let created = !@xfs.path_exists(absolute)
  if created {
    let parent = parent_dir(absolute)
    if !parent.is_empty() {
      @xfs.create_dir(parent)
    }
  }
  @xfs.write_bytes_file(absolute, @utf8.encode(content))
  let bytes = @utf8.encode(content).length()
  let lines = count_lines(content)
  let status = if created {
    "created new file"
  } else {
    "overwrote existing file"
  }
  let structured : Map[String, Json] = {
    "path": Json::string(path),
    "created": Json(created),
    "bytes": Json(bytes),
    "lines": Json(lines),
  }
  {
    content: [
      @agent_loop.InputMessageContent::Text(
        "Successfully wrote to \{path} (\{status}, \{lines} lines, \{bytes} bytes)",
      ),
    ],
    details: {},
    is_error: false,
    structured_content: Some(Json::object(structured)),
    usage: None,
  }
}

///|
/// An error tool result carrying `message` as its model-facing text.
fn tool_error(message : String) -> @agent_loop.ToolResult {
  {
    content: [@agent_loop.InputMessageContent::Text(message)],
    details: {},
    is_error: true,
    structured_content: None,
    usage: None,
  }
}
