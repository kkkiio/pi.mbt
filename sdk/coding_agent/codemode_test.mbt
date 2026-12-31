///|
/// A scripted `@codemode.VmChannel`: `recv` returns each queued frame (a
/// message or a batch array) and raises once the feed is empty; `send` is
/// captured so tests can inspect the `StartVmRequest`.
priv struct FakeVm {
  feed : Array[Json]
  sent : Array[Json]
}

///|
impl @codemode.VmChannel for FakeVm with fn send(self : FakeVm, data : Json) -> Unit {
  self.sent.push(data)
}

///|
impl @codemode.VmChannel for FakeVm with fn recv(self : FakeVm) -> Json {
  if self.feed is [] {
    fail("channel closed")
  } else {
    self.feed.remove(0)
  }
}

///|
impl @codemode.VmChannel for FakeVm with fn close(self : FakeVm) -> Unit {
  self.feed.clear()
}

///|
fn codemode_tool(vm : &@codemode.VmChannel) -> @tools.ToolDefinition {
  @coding_agent.new_codemode_tool_definition(
    tools=[],
    vm_launcher=Some(fn() -> &@codemode.VmChannel { vm }),
  )
}

///|
async fn run_codemode(
  tool : @tools.ToolDefinition,
  code : String,
  tool_call_id~ : String = "call-1",
  on_update~ : @agent_loop.ToolExecUpdateCallback = (_, _) => (),
) -> @agent_loop.ToolResult {
  (tool.execute)(tool_call_id, { "code": Json::string(code) }, on_update)
}

///|
/// 超过 `max_output_tokens` 预算的文本折成一项(头尾各留一半),全文写到
/// 溢出文件;`details.fullOutputPath` 与文本里的路径一致。
async test "codemode output over the token budget truncates and spills" {
  let big = "x".repeat(1200)
  let vm = FakeVm::{
    feed: [
      {
        "type": "output",
        "item": { "type": "text", "text": Json::string(big) },
      },
      { "type": "done", "ok": true, "writes": "[]" },
    ],
    sent: [],
  }
  let result = run_codemode(
    codemode_tool(vm),
    "// @options: {\"max_output_tokens\": 50}\nwork()",
  )
  assert_false(result.is_error)
  guard result.details is { "fullOutputPath": String(path), .. } else {
    fail(
      "expected a spilled output path, details=\{result.details.stringify()}",
    )
  }
  guard result.content is [_, @agent_loop.InputMessageContent::Text(text)] else {
    fail("expected a single collapsed text item")
  }
  let head = "x".repeat(100)
  assert_true(
    text.has_prefix(
      "Warning: truncated output (original token count: 300)\nTotal output lines: 1\n\n\{head}…250 tokens truncated…\{head}",
    ),
  )
  assert_true(
    text.has_suffix("\n\n[Full output: \{path} (read with offset/limit)]"),
  )
  assert_true(path.contains("pi-codemode-"))
  assert_true(path.has_suffix("/output.log"))
  assert_eq(@xfs.read_text_file(path), big)
  @xfs.remove_file(path)
  match path.rev_before("/") {
    Some(directory) => @xfs.remove_dir(directory.to_owned())
    None => ()
  }
}

///|
/// 图片项落盘成临时文件,前面贴 `[Image saved to PATH (mimeType, SIZE)]`;
/// 相同 data 只保存一次。
async test "codemode image output is saved to a temp file with a label" {
  let bytes : Bytes = b"\x01\x02\x03"
  let data = @base64.encode(bytes[:])
  let vm = FakeVm::{
    feed: [
      {
        "type": "output",
        "item": {
          "type": "image",
          "data": Json::string(data),
          "mimeType": "image/png",
        },
      },
      {
        "type": "output",
        "item": {
          "type": "image",
          "data": Json::string(data),
          "mimeType": "image/png",
        },
      },
      { "type": "done", "ok": true, "writes": "[]" },
    ],
    sent: [],
  }
  let result = run_codemode(codemode_tool(vm), "work()")
  assert_false(result.is_error)
  guard result.content
    is [
      _,
      @agent_loop.InputMessageContent::Text(first_label),
      @agent_loop.InputMessageContent::Image(..),
      @agent_loop.InputMessageContent::Text(_),
      @agent_loop.InputMessageContent::Image(..),
    ] else {
    fail("expected label/image pairs")
  }
  guard first_label.strip_prefix("[Image saved to ") is Some(rest) else {
    fail("unexpected label \{first_label}")
  }
  guard rest.rev_before(" (image/png, 3B)]") is Some(path_view) else {
    fail("unexpected label \{first_label}")
  }
  let path = path_view.to_owned()
  json_inspect(
    result.content[1:].map(item => {
      match item {
        @agent_loop.InputMessageContent::Text(text) =>
          @agent_loop.InputMessageContent::Text(
            text.replace_all(old=path, new="<tmp>/output.png"),
          )
        image => image
      }
    }),
    content=[
      {
        "type": "text",
        "text": "[Image saved to <tmp>/output.png (image/png, 3B)]",
      },
      { "type": "image", "data": "AQID", "mimeType": "image/png" },
      {
        "type": "text",
        "text": "[Image saved to <tmp>/output.png (image/png, 3B)]",
      },
      { "type": "image", "data": "AQID", "mimeType": "image/png" },
    ],
  )
  assert_eq(@xfs.read_bytes_file(path), bytes)
  @xfs.remove_file(path)
  match path.rev_before("/") {
    Some(directory) => @xfs.remove_dir(directory.to_owned())
    None => ()
  }
}

///|
/// pi 的 `read`:图片经 `output_schema` + `structured_content` 以
/// `{ type: "image", data, mimeType, note }` 块抵达脚本,`image()` 再转发给
/// 模型(顺带落临时文件)。
async test "nested tool images reach model content through the real pi sandbox" {
  let view : @tools.ToolDefinition = {
    name: "view_page",
    label: "view_page",
    prompt_guidelines: [],
    description: "Return a page image",
    parameters: { "type": "object", "properties": {} },
    output_schema: Some({
      "type": "object",
      "properties": {
        "type": { "const": "image" },
        "data": { "type": "string" },
        "mimeType": { "type": "string" },
        "note": { "type": "string" },
      },
      "required": ["type", "data", "mimeType", "note"],
    }),
    exposure: @tools.ToolExposure::Codemode,
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execution_mode: @agent_loop.ToolExecutionMode::Parallel,
    execute: (_, _, _) => {
      content: [
        @agent_loop.InputMessageContent::Text("Original page 31"),
        @agent_loop.InputMessageContent::Image(
          data="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=",
          mime_type="image/png",
        ),
      ],
      details: {},
      is_error: false,
      structured_content: Some({
        "type": "image",
        "data": "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=",
        "mimeType": "image/png",
        "note": "Original page 31",
      }),
      usage: None,
    },
  }
  let tool = @coding_agent.new_codemode_tool_definition(tools=[view])
  let result = run_codemode(
    tool,
    (
      #|const result = await tools.view_page({});
      #|image(result);
      #|text(result.note);
    ),
  )
  assert_false(result.is_error, msg=Json(result.content).stringify())
  assert_true(
    result.content
    .iter()
    .any(item => {
      item
      is Image(
        data="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=",
        mime_type="image/png",
      )
    }),
  )
  assert_true(
    result.content
    .iter()
    .any(item => item is Text(text) && text.contains("Original page 31")),
  )
  for item in result.content {
    if item is Text(text) && text.before("[Image saved to ") is Some(_) {
      guard text.after("[Image saved to ") is Some(rest) &&
        rest.before(" (image/png,") is Some(path) else {
        fail("expected saved image path")
      }
      @xfs.remove_file(path.to_owned())
      if path.rev_before("/") is Some(directory) {
        @xfs.remove_dir(directory.to_owned())
      }
    }
  }
}

///|
async test "real sandbox output is byte deterministic with an injected clock" {
  let wait150 : @tools.ToolDefinition = {
    name: "wait150",
    label: "wait150",
    prompt_guidelines: [],
    description: "Wait and return done",
    parameters: { "type": "object", "properties": {} },
    output_schema: None,
    exposure: @tools.ToolExposure::Codemode,
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execution_mode: @agent_loop.ToolExecutionMode::Parallel,
    execute: async fn(
      _id : String,
      _args : Json,
      _on_update : @agent_loop.ToolExecUpdateCallback,
    ) -> @agent_loop.ToolResult {
      @async.sleep(150)
      @agent_loop.ToolResult::{
        content: [@agent_loop.InputMessageContent::Text("done")],
        details: {},
        is_error: false,
        structured_content: None,
        usage: None,
      }
    },
  }
  let tool = @coding_agent.new_codemode_tool_definition(tools=[wait150], now=() => {
    0L
  })
  let code =
    #|const result = await tools.wait150({});
    #|return result;
  let first = run_codemode(tool, code)
  let second = run_codemode(tool, code)
  assert_false(first.is_error, msg=Json(first.content).stringify())
  assert_false(second.is_error, msg=Json(second.content).stringify())
  assert_eq(Json(first.content).stringify(), Json(second.content).stringify())
  guard first.content
    is [
      @agent_loop.InputMessageContent::Text(header),
      @agent_loop.InputMessageContent::Text("done"),
    ] else {
    fail("unexpected content \{Json(first.content).stringify()}")
  }
  assert_eq(header, "Script completed\nWall time 0.0 seconds\nOutput:\n")
}

///|
/// 脚本通过 `tools.write`/`tools.edit` 操作工作区文件,写工具的结构化返回
/// (output_schema)直接成为脚本里的对象;文件内容真实落盘。
async test "codemode scripts write and edit workspace files through the fs tools" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let tool = @coding_agent.new_codemode_tool_definition(
    tools=[
      @fs_tool.new_write_tool_definition(cwd~),
      @fs_tool.new_edit_tool_definition(cwd~),
    ],
    declared=Ref(["write", "edit"]),
  )
  let result = run_codemode(
    tool,
    (
      #|const w = await tools.write({ path: 'notes.txt', content: 'alpha\nbeta\n' });
      #|const e = await tools.edit({ path: 'notes.txt', edits: [{ oldText: 'beta', newText: 'BETA' }] });
      #|text(`created=${w.created} lines=${w.lines} applied=${e.applied} first=${e.first_changed_line}`);
    ),
  )
  assert_false(result.is_error)
  guard result.content
    is [
      @agent_loop.InputMessageContent::Text(summary),
      @agent_loop.InputMessageContent::Text(text),
    ] else {
    fail("unexpected \{Json(result.content).stringify()}")
  }
  assert_true(summary.has_prefix("Script completed\nWall time"))
  inspect(text, content="created=true lines=2 applied=1 first=2")
  inspect(@xfs.read_text_file("\{cwd}/notes.txt"), content="alpha\nBETA\n")
}
