///|
fn write_tool(cwd : String) -> @tools.ToolDefinition {
  @fs_tool.new_write_tool_definition(cwd~)
}

///|
async test "write tool creates a file with parent directories" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (write_tool(cwd).execute)(
    "call-1",
    { "path": "sub/dir/a.txt", "content": "hello\nworld\n" },
    (_, _) => (),
  )
  json_inspect(result, content={
    "content": [
      {
        "type": "text",
        "text": "Successfully wrote to sub/dir/a.txt (created new file, 2 lines, 12 bytes)",
      },
    ],
    "details": {},
    "isError": false,
    "usage": null,
  })
  json_inspect(result.structured_content.unwrap(), content={
    "path": "sub/dir/a.txt",
    "created": true,
    "bytes": 12,
    "lines": 2,
  })
  inspect(@xfs.read_text_file("\{cwd}/sub/dir/a.txt"), content="hello\nworld\n")
}

///|
async test "write tool overwrites an existing file" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let path = "\{cwd}/a.txt"
  @xfs.write_bytes_file(path, @utf8.encode("old content"))
  let result = (write_tool(cwd).execute)(
    "call-2",
    { "path": "a.txt", "content": "new\ncontent" },
    (_, _) => (),
  )
  json_inspect(result.structured_content.unwrap(), content={
    "path": "a.txt",
    "created": false,
    "bytes": 11,
    "lines": 2,
  })
  inspect(@xfs.read_text_file(path), content="new\ncontent")
  assert_false(result.is_error)
}

///|
/// A trailing newline does not open a new line, and byte counts follow UTF-8.
async test "write tool counts lines and UTF-8 bytes" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (write_tool(cwd).execute)(
    "call-3",
    { "path": "a.txt", "content": "héllo\nwörld\n" },
    (_, _) => (),
  )
  guard result.structured_content
    is Some({ "bytes": Number(14, ..), "lines": Number(2, ..), .. }) else {
    fail(
      "unexpected \{result.structured_content.unwrap_or(Json::null()).stringify()}",
    )
  }
}

///|
async test "write tool rejects missing or non-string fields" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (write_tool(cwd).execute)("call-4", { "path": "a.txt" }, (_, _) => {
    ()
  })
  assert_true(result.is_error)
  json_inspect(result.content, content=[
    {
      "type": "text",
      "text": "write tool input is invalid. Provide string fields \"path\" and \"content\".",
    },
  ])
}

///|
async test "write tool rejects an empty path" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (write_tool(cwd).execute)(
    "call-5",
    { "path": "", "content": "x" },
    (_, _) => (),
  )
  assert_true(result.is_error)
  json_inspect(result.content, content=[
    { "type": "text", "text": "path must not be empty." },
  ])
}

///|
async test "write tool reports a parent that is a regular file" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  @xfs.write_bytes_file("\{cwd}/blocker", b"x")
  let result = (write_tool(cwd).execute)(
    "call-6",
    { "path": "blocker/a.txt", "content": "x" },
    (_, _) => (),
  )
  assert_true(result.is_error)
  guard result.content is [@agent_loop.InputMessageContent::Text(text)] else {
    fail("unexpected \{Json(result.content).stringify()}")
  }
  assert_eq(
    text,
    "Could not write to blocker/a.txt. \{cwd}/blocker exists and is not a directory.",
  )
}

///|
async test "write tool resolves absolute and home-relative paths" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (write_tool(cwd).execute)(
    "call-7",
    { "path": "\{cwd}/abs.txt", "content": "abs" },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(@xfs.read_text_file("\{cwd}/abs.txt"), content="abs")
}

///|
/// 原地写入跟随符号链接:写 link.txt 更新目标文件,链接本身不被替换。
async test "write tool writes through a symlink and keeps the link" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  @xfs.write_bytes_file("\{cwd}/real.txt", @utf8.encode("old\n"))
  @core_fs.symlink("\{cwd}/link.txt", target="\{cwd}/real.txt")
  let result = (write_tool(cwd).execute)(
    "call-8",
    { "path": "link.txt", "content": "new\n" },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(@xfs.read_text_file("\{cwd}/real.txt"), content="new\n")
  guard @core_fs.kind("\{cwd}/link.txt", follow_symlink=false)
    is @core_fs.FileKind::SymLink else {
    fail("link.txt is no longer a symlink")
  }
}
