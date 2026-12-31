///|
fn edit_tool(cwd : String) -> @tools.ToolDefinition {
  @fs_tool.new_edit_tool_definition(cwd~)
}

///|
/// Write `content` to a fresh file named `name` under a new temp directory,
/// and return the directory path.
fn file_with(name : String, content : String) -> String raise {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  @xfs.write_bytes_file("\{cwd}/\{name}", @utf8.encode(content))
  cwd
}

///|
fn result_text(result : @agent_loop.ToolResult) -> String {
  match result.content {
    [@agent_loop.InputMessageContent::Text(text)] => text
    _ => ""
  }
}

///|
async test "edit tool replaces one block and reports a numbered diff" {
  let cwd = file_with("a.txt", "line1\nline2\nline3\n")
  let result = (edit_tool(cwd).execute)(
    "call-1",
    { "path": "a.txt", "edits": [{ "oldText": "line2", "newText": "LINE2" }] },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(
    result_text(result),
    content="Successfully replaced 1 block(s) in a.txt.\n\n 1 line1\n-2 line2\n+2 LINE2\n 3 line3",
  )
  inspect(@xfs.read_text_file("\{cwd}/a.txt"), content="line1\nLINE2\nline3\n")
  json_inspect(result.structured_content.unwrap(), content={
    "path": "a.txt",
    "applied": 1,
    "diff": " 1 line1\n-2 line2\n+2 LINE2\n 3 line3",
    "first_changed_line": 2,
  })
  json_inspect(result.details, content={
    "diff": " 1 line1\n-2 line2\n+2 LINE2\n 3 line3",
    "firstChangedLine": 2,
  })
}

///|
async test "edit tool batches disjoint edits and skips far context" {
  let lines = StringBuilder()
  for i in 1..<21 {
    if i < 10 {
      lines.write_string("l0\{i}\n")
    } else {
      lines.write_string("l\{i}\n")
    }
  }
  let cwd = file_with("b.txt", lines.to_string())
  let result = (edit_tool(cwd).execute)(
    "call-2",
    {
      "path": "b.txt",
      "edits": [
        { "oldText": "l03", "newText": "L03" },
        { "oldText": "l18", "newText": "L18" },
      ],
    },
    (_, _) => (),
  )
  assert_false(result.is_error)
  let expected =
    #|Successfully replaced 2 block(s) in b.txt.
    #|
    #|  1 l01
    #|  2 l02
    #|- 3 l03
    #|+ 3 L03
    #|  4 l04
    #|  5 l05
    #|  6 l06
    #|  7 l07
    #|    ...
    #| 14 l14
    #| 15 l15
    #| 16 l16
    #| 17 l17
    #|-18 l18
    #|+18 L18
    #| 19 l19
    #| 20 l20
  inspect(result_text(result), content=expected)
}

///|
async test "edit tool accepts the legacy oldText/newText arguments" {
  let cwd = file_with("legacy.txt", "hello world\n")
  let result = (edit_tool(cwd).execute)(
    "call-3",
    { "path": "legacy.txt", "oldText": "hello", "newText": "hi" },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(@xfs.read_text_file("\{cwd}/legacy.txt"), content="hi world\n")
}

///|
async test "edit tool merges edits on the same line into one block" {
  let cwd = file_with("adjacent.txt", "foobar\n")
  let result = (edit_tool(cwd).execute)(
    "call-4",
    {
      "path": "adjacent.txt",
      "edits": [
        { "oldText": "foo", "newText": "FOO" },
        { "oldText": "bar", "newText": "BAR" },
      ],
    },
    (_, _) => (),
  )
  inspect(
    result_text(result),
    content="Successfully replaced 2 block(s) in adjacent.txt.\n\n-1 foobar\n+1 FOOBAR",
  )
  inspect(@xfs.read_text_file("\{cwd}/adjacent.txt"), content="FOOBAR\n")
}

///|
async test "edit tool preserves CRLF line endings outside edits" {
  let cwd = file_with("crlf.txt", "one\r\ntwo\r\nthree\r\n")
  let result = (edit_tool(cwd).execute)(
    "call-5",
    { "path": "crlf.txt", "edits": [{ "oldText": "two", "newText": "TWO" }] },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(
    @xfs.read_text_file("\{cwd}/crlf.txt"),
    content="one\r\nTWO\r\nthree\r\n",
  )
}

///|
async test "edit tool adopts the file's line ending inside edits" {
  let cwd = file_with("crlf2.txt", "one\r\ntwo\r\n")
  ignore(
    (edit_tool(cwd).execute)(
      "call-6",
      {
        "path": "crlf2.txt",
        "edits": [{ "oldText": "two", "newText": "two\nextra" }],
      },
      (_, _) => (),
    ),
  )
  inspect(
    @xfs.read_text_file("\{cwd}/crlf2.txt"),
    content="one\r\ntwo\r\nextra\r\n",
  )
}

///|
async test "edit tool keeps the byte order mark and matches without it" {
  let cwd = file_with("bom.txt", "﻿hello world")
  ignore(
    (edit_tool(cwd).execute)(
      "call-7",
      { "path": "bom.txt", "edits": [{ "oldText": "hello", "newText": "hi" }] },
      (_, _) => (),
    ),
  )
  inspect(@xfs.read_text_file("\{cwd}/bom.txt"), content="﻿hi world")
}

///|
async test "edit tool errors when oldText is missing" {
  let cwd = file_with("a.txt", "line1\nline2\nline3\n")
  let result = (edit_tool(cwd).execute)(
    "call-8",
    { "path": "a.txt", "edits": [{ "oldText": "nope", "newText": "x" }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Could not find the exact text in a.txt. The old text must match exactly including all whitespace and newlines.",
  )
  inspect(@xfs.read_text_file("\{cwd}/a.txt"), content="line1\nline2\nline3\n")
}

///|
async test "edit tool errors per edits[] index for multiple edits" {
  let cwd = file_with("m.txt", "alpha\nbeta\n")
  let result = (edit_tool(cwd).execute)(
    "call-9",
    {
      "path": "m.txt",
      "edits": [
        { "oldText": "alpha", "newText": "ALPHA" },
        { "oldText": "nope", "newText": "x" },
      ],
    },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Could not find edits[1] in m.txt. The oldText must match exactly including all whitespace and newlines.",
  )
  inspect(@xfs.read_text_file("\{cwd}/m.txt"), content="alpha\nbeta\n")
}

///|
async test "edit tool errors when oldText is not unique" {
  let cwd = file_with("dup.txt", "ab ab\n")
  let result = (edit_tool(cwd).execute)(
    "call-10",
    { "path": "dup.txt", "edits": [{ "oldText": "ab", "newText": "x" }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Found 2 occurrences of the text in dup.txt. The text must be unique. Please provide more context to make it unique.",
  )
}

///|
async test "edit tool errors when edits overlap" {
  let cwd = file_with("ovl.txt", "abcdef\n")
  let result = (edit_tool(cwd).execute)(
    "call-11",
    {
      "path": "ovl.txt",
      "edits": [
        { "oldText": "bcd", "newText": "x" },
        { "oldText": "cde", "newText": "y" },
      ],
    },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="edits[0] and edits[1] overlap in ovl.txt. Merge them into one edit or target disjoint regions.",
  )
}

///|
async test "edit tool errors when a replacement changes nothing" {
  let cwd = file_with("nc.txt", "same\n")
  let result = (edit_tool(cwd).execute)(
    "call-12",
    { "path": "nc.txt", "edits": [{ "oldText": "same", "newText": "same" }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="No changes made to nc.txt. The replacement produced identical content. This might indicate an issue with special characters or the text not existing as expected.",
  )
}

///|
async test "edit tool errors on an empty oldText" {
  let cwd = file_with("e.txt", "content\n")
  let result = (edit_tool(cwd).execute)(
    "call-13",
    { "path": "e.txt", "edits": [{ "oldText": "", "newText": "x" }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(result_text(result), content="oldText must not be empty in e.txt.")
}

///|
async test "edit tool rejects an empty edits list" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (edit_tool(cwd).execute)(
    "call-14",
    { "path": "a.txt", "edits": [] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Edit tool input is invalid. edits must contain at least one replacement.",
  )
}

///|
async test "edit tool rejects malformed input" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (edit_tool(cwd).execute)(
    "call-15",
    { "path": "a.txt", "edits": [{ "oldText": 1 }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Edit tool input is invalid. Each edits[] item needs string fields \"oldText\" and \"newText\".",
  )
}

///|
async test "edit tool errors when the file does not exist" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  let result = (edit_tool(cwd).execute)(
    "call-16",
    { "path": "nope.txt", "edits": [{ "oldText": "a", "newText": "b" }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Could not edit file: nope.txt. File does not exist.",
  )
}

///|
async test "edit tool errors when the path is a directory" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  @xfs.create_dir("\{cwd}/somedir")
  let result = (edit_tool(cwd).execute)(
    "call-17",
    { "path": "somedir", "edits": [{ "oldText": "a", "newText": "b" }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Could not edit file: somedir. Not a regular file.",
  )
}

///|
async test "edit tool numbers added lines after an unchanged prefix" {
  let cwd = file_with("prefix.txt", "one\ntwo\n")
  let result = (edit_tool(cwd).execute)(
    "call-18",
    {
      "path": "prefix.txt",
      "edits": [{ "oldText": "one\ntwo", "newText": "one\nTWO" }],
    },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(
    result_text(result),
    content="Successfully replaced 1 block(s) in prefix.txt.\n\n 1 one\n-2 two\n+2 TWO",
  )
  json_inspect(result.structured_content.unwrap(), content={
    "path": "prefix.txt",
    "applied": 1,
    "diff": " 1 one\n-2 two\n+2 TWO",
    "first_changed_line": 2,
  })
  inspect(@xfs.read_text_file("\{cwd}/prefix.txt"), content="one\nTWO\n")
}

///|
async test "edit tool rejects an oldText with overlapping occurrences" {
  let cwd = file_with("amb.txt", "banana\n")
  let result = (edit_tool(cwd).execute)(
    "call-19",
    { "path": "amb.txt", "edits": [{ "oldText": "ana", "newText": "x" }] },
    (_, _) => (),
  )
  assert_true(result.is_error)
  inspect(
    result_text(result),
    content="Found 2 occurrences of the text in amb.txt. The text must be unique. Please provide more context to make it unique.",
  )
  inspect(@xfs.read_text_file("\{cwd}/amb.txt"), content="banana\n")
}

///|
/// 原地写入跟随符号链接:编辑 link.txt 更新目标文件,链接本身不被替换。
async test "edit tool writes through a symlink and keeps the link" {
  let cwd = @xfs.create_temp_dir("pim-fs-tool-")
  @xfs.write_bytes_file("\{cwd}/real.txt", @utf8.encode("hello\n"))
  @core_fs.symlink("\{cwd}/link.txt", target="\{cwd}/real.txt")
  let result = (edit_tool(cwd).execute)(
    "call-20",
    { "path": "link.txt", "edits": [{ "oldText": "hello", "newText": "hi" }] },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(@xfs.read_text_file("\{cwd}/real.txt"), content="hi\n")
  guard @core_fs.kind("\{cwd}/link.txt", follow_symlink=false)
    is @core_fs.FileKind::SymLink else {
    fail("link.txt is no longer a symlink")
  }
}

///|
async test "edit tool reports a join when a line terminator is removed" {
  let cwd = file_with("join.txt", "a\nb")
  let result = (edit_tool(cwd).execute)(
    "call-21",
    { "path": "join.txt", "edits": [{ "oldText": "a\n", "newText": "a" }] },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(
    result_text(result),
    content="Successfully replaced 1 block(s) in join.txt.\n\n-1 a\n-2 b\n+1 ab",
  )
  inspect(@xfs.read_text_file("\{cwd}/join.txt"), content="ab")
}

///|
async test "edit tool reports a terminator-only change at end of file" {
  let cwd = file_with("term.txt", "a\nb")
  let result = (edit_tool(cwd).execute)(
    "call-22",
    { "path": "term.txt", "edits": [{ "oldText": "b", "newText": "b\n" }] },
    (_, _) => (),
  )
  assert_false(result.is_error)
  inspect(
    result_text(result),
    content="Successfully replaced 1 block(s) in term.txt.\n\n 1 a\n-2 b\n+2 b",
  )
  json_inspect(result.structured_content.unwrap(), content={
    "path": "term.txt",
    "applied": 1,
    "diff": " 1 a\n-2 b\n+2 b",
    "first_changed_line": 2,
  })
  inspect(@xfs.read_text_file("\{cwd}/term.txt"), content="a\nb\n")
}
