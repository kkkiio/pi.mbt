///|
pub const EDIT_TOOL_NAME = "edit"

///|
let edit_output_schema : Json = {
  "type": "object",
  "properties": {
    "path": {
      "type": "string",
      "description": "Path of the edited file, as given",
    },
    "applied": {
      "type": "integer",
      "description": "Number of replacements applied",
    },
    "diff": {
      "type": "string",
      "description": "Line-numbered display diff of the applied edits",
    },
    "first_changed_line": {
      "description": "1-based line of the first change in the new file, if any",
      "anyOf": [{ "type": "integer" }, { "type": "null" }],
    },
  },
  "required": ["path", "applied", "diff", "first_changed_line"],
}

///|
/// One targeted replacement: `old_text` replaced by `new_text`.
priv struct EditInput {
  old_text : String
  new_text : String
}

///|
/// Parse edit tool arguments: `path` plus either `edits` or the legacy
/// top-level `oldText`/`newText` pair. Raises nothing; invalid input returns
/// an error result through the caller.
fn parse_edit_arguments(
  input : Json,
) -> Result[(String, Array[EditInput]), String] {
  match input {
    { "path": String(path), "edits": Array(edits), .. } => {
      if path.is_empty() {
        return Err("path must not be empty.")
      }
      let parsed : Array[EditInput] = []
      for edit in edits {
        guard edit
          is { "oldText": String(old_text), "newText": String(new_text), .. } else {
          return Err(
            "Edit tool input is invalid. Each edits[] item needs string fields \"oldText\" and \"newText\".",
          )
        }
        parsed.push({ old_text, new_text, })
      }
      if parsed.is_empty() {
        return Err(
          "Edit tool input is invalid. edits must contain at least one replacement.",
        )
      }
      Ok((path, parsed))
    }
    {
      "path": String(path),
      "oldText": String(old_text),
      "newText": String(new_text),
      ..
    } => {
      if path.is_empty() {
        return Err("path must not be empty.")
      }
      Ok((path, [{ old_text, new_text, }]))
    }
    _ =>
      Err(
        "Edit tool input is invalid. Provide \"path\" with either \"edits\" or \"oldText\"/\"newText\".",
      )
  }
}

///|
/// Build the edit tool.
///
/// `cwd` resolves relative paths.
pub fn new_edit_tool_definition(
  cwd~ : String = @env.current_dir().unwrap(),
) -> @tools.ToolDefinition {
  @tools.ToolDefinition::new(
    name=EDIT_TOOL_NAME,
    label="edit",
    description="Edit a single file using exact text replacement. Every edits[].oldText must match a unique, non-overlapping region of the original file. If two changes affect the same block or nearby lines, merge them into one edit instead of emitting overlapping edits. Do not include large unchanged regions just to connect distant changes.",
    prompt_guidelines=[
      "Use edit for targeted changes. Batch changes to one file in a single call.",
      "Each edits[].oldText must exactly and uniquely match the original file. Keep matches short and non-overlapping; merge nearby changes without including large unchanged regions.",
    ],
    parameters={
      "type": "object",
      "properties": {
        "path": {
          "type": "string",
          "description": "Path to the file to edit (relative or absolute)",
        },
        "edits": {
          "type": "array",
          "description": "One or more targeted replacements. Each edit is matched against the original file, not incrementally. Do not include overlapping or nested edits. If two changes touch the same block or nearby lines, merge them into one edit instead.",
          "items": {
            "type": "object",
            "properties": {
              "oldText": {
                "type": "string",
                "description": "Exact text for one targeted replacement. It must be unique in the original file and must not overlap with any other edits[].oldText in the same call.",
              },
              "newText": {
                "type": "string",
                "description": "Replacement text for this targeted edit.",
              },
            },
            "required": ["oldText", "newText"],
            "additionalProperties": false,
          },
        },
      },
      "required": ["path", "edits"],
      "additionalProperties": false,
    },
    output_schema=Some(edit_output_schema),
    execute=(_, input, _) => execute_edit_tool(cwd, input),
  )
}

///|
async fn execute_edit_tool(
  cwd : String,
  input : Json,
) -> @agent_loop.ToolResult {
  let (path, edits) = match parse_edit_arguments(input) {
    Ok(parsed) => parsed
    Err(message) => return tool_error(message)
  }
  let absolute = resolve_to_cwd(path, cwd)
  let lock = file_lock(absolute)
  lock.acquire()
  defer lock.release()
  let outcome : @agent_loop.ToolResult = apply_edits_to_file(
    absolute, path, edits,
  ) catch {
    EditError(message) => tool_error(message)
    @xfs.FsError(message) =>
      tool_error("Could not edit file: \{path}. \{message}.")
    err => raise err
  }
  outcome
}

///|
/// Read the file at `absolute`, validate and apply `edits`, and write the
/// result back in place, like pi's `fsWriteFile`: an existing destination
/// keeps its permissions, and a symlink target receives the write. Returns
/// the success tool result; raises `EditError` for invalid edits and
/// `FsError` for I/O failures.
fn apply_edits_to_file(
  absolute : String,
  path : String,
  edits : Array[EditInput],
) -> @agent_loop.ToolResult raise {
  if !@xfs.path_exists(absolute) {
    raise EditError("Could not edit file: \{path}. File does not exist.")
  }
  if !@xfs.is_regular_file(absolute) {
    raise EditError("Could not edit file: \{path}. Not a regular file.")
  }
  let raw = @xfs.read_text_file(absolute)
  let (bom, content) = if raw.has_prefix("\u{FEFF}") {
    ("\u{FEFF}", raw[1:].to_owned())
  } else {
    ("", raw)
  }
  let normalized = normalize_to_lf(content)
  let normalized_edits : Array[(String, String)] = edits.map(edit => {
    (normalize_to_lf(edit.old_text), normalize_to_lf(edit.new_text))
  })
  let replacements = plan_edits(normalized, normalized_edits, path)
  let new_content = apply_replacements(normalized, replacements, 0)
  let (diff, first_changed_line) = generate_display_diff(
    normalized, replacements,
  )
  let final_content = if content == normalized {
    new_content
  } else {
    apply_replacements_to_original(content, replacements)
  }
  @xfs.write_bytes_file(absolute, @utf8.encode("\{bom}\{final_content}"))
  let structured : Map[String, Json] = {
    "path": Json::string(path),
    "applied": Json(edits.length()),
    "diff": Json::string(diff),
    "first_changed_line": match first_changed_line {
      Some(line) => Json(line)
      None => Json::null()
    },
  }
  let details : Map[String, Json] = {
    "diff": Json::string(diff),
    "firstChangedLine": match first_changed_line {
      Some(line) => Json(line)
      None => Json::null()
    },
  }
  {
    content: [
      @agent_loop.InputMessageContent::Text(
        "Successfully replaced \{edits.length()} block(s) in \{path}.\n\n\{diff}",
      ),
    ],
    details: Json::object(details),
    is_error: false,
    structured_content: Some(Json::object(structured)),
    usage: None,
  }
}
