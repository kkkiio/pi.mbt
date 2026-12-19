///|
fn bash_tool() -> @tools.ToolDefinition {
  @coding_agent.new_bash_tool_definition(cwd="/tmp")
}

///|
/// The tool reports failures with `fail(...)`, whose text carries the raise
/// location; drop that wrapper so a snapshot pins the message itself.
fn failure_message(error_text : String) -> String {
  match error_text.rev_split_once(" FAILED: ") {
    Some((_, message)) =>
      match message.strip_suffix(")") {
        Some(rest) => rest.to_owned()
        None => message.to_owned()
      }
    None => error_text
  }
}

///|
/// stdout and stderr merge into one stream in arrival order; a successful run
/// reports no truncation and the full text in `content`.
async test "bash tool returns merged output, exit code and details" {
  let result = (bash_tool().execute)(
    "call-1",
    { "command": "echo out; echo err 1>&2" },
    (_, _) => (),
  )
  json_inspect(result, content={
    "content": [{ "type": "text", "text": "out\nerr\n" }],
    "details": { "truncation": null, "fullOutputPath": null },
    "isError": false,
    "usage": null,
  })
}

///|
/// A non-zero exit is an error result — not a thrown failure — so its
/// `structured_content` survives for programmatic callers such as codemode
/// scripts, which resolve to it instead of rejecting (pi's `toScriptValue`).
async test "bash tool reports a non-zero exit code" {
  let result = (bash_tool().execute)(
    "call-2",
    { "command": "echo before; exit 3" },
    (_, _) => (),
  )
  assert_true(result.is_error)
  guard result.content
    is [
      @agent_loop.InputMessageContent::Text(
        "before\n\n\nCommand exited with code 3",
      ),
    ] else {
    fail("unexpected content \{Json(result.content).stringify()}")
  }
  guard result.structured_content
    is Some(
      {
        "output": "before\n",
        "truncated": False,
        "exit_code": Number(3, ..),
        "wall_time_seconds": Number(_, ..),
        ..
      },
    ) else {
    fail(
      "unexpected structured content \{result.structured_content.unwrap_or(Json::null()).stringify()}",
    )
  }
}

///|
/// `timeout` kills the running command and fails with the elapsed seconds.
async test "bash tool kills the command on timeout" {
  let message = try {
    ignore(
      (bash_tool().execute)(
        "call-3",
        { "command": "echo started; sleep 5", "timeout": 1 },
        (_, _) => (),
      ),
    )
    fail("expected the tool to fail")
  } catch {
    err => failure_message(err.to_string())
  }
  inspect(message, content="started\n\n\nCommand timed out after 1 seconds")
}

///|
/// Progress updates arrive while the command is still running, and the last
/// one replays exactly the content the call returns.
async test "bash tool streams throttled updates and a terminal update" {
  let updates : Array[Array[@agent_loop.InputMessageContent]] = []
  let result = (bash_tool().execute)(
    "call-4",
    { "command": "for i in 1 2 3 4; do echo tick$i; sleep 0.15; done" },
    (content, _detail) => updates.push(content),
  )
  json_inspect(result, content={
    "content": [{ "type": "text", "text": "tick1\ntick2\ntick3\ntick4\n" }],
    "details": { "truncation": null, "fullOutputPath": null },
    "isError": false,
    "usage": null,
  })
  // The terminal update replays exactly what the tool returned; `> 2` also pins
  // that a mid-stream update arrived while the command was still running.
  // How many arrive depends on timing, so only the threshold is asserted.
  assert_eq(Json(updates[updates.length() - 1]), Json(result.content))
  assert_true(updates.length() > 2)
}

///|
async test "bash tool spills truncated output to a temp file" {
  let result = (bash_tool().execute)(
    "call-5",
    { "command": "seq 1 200 | awk '{printf \"%0600d\\n\", $1}'" },
    (_, _) => (),
  )
  guard result.details is { "fullOutputPath": String(path), .. } else {
    fail(
      "expected a spilled output path, details=\{result.details.stringify()}",
    )
  }
  guard result.content is [@agent_loop.InputMessageContent::Text(text)] else {
    fail("expected a single text part, got \{result.details.stringify()}")
  }
  let full = @xfs.read_text_file(path)
  let marker = "[... 108781 bytes omitted ...]\n[Full output: \{path}]\n[Search: grep -n -- 'pattern' '\{path}']"
  assert_eq(text, "\{full[:6*601]}\n\{marker}\n\{full[187*601:]}")
  let spilled = @xfs.read_bytes_file(path)
  assert_eq(spilled.length(), 200 * 601)
  @xfs.remove_file(path)
  match path.rev_before("/") {
    Some(directory) => @xfs.remove_dir(directory.to_owned())
    None => ()
  }
}
