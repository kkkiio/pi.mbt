///|
async test "output accumulator preserves split UTF-8 and truncates complete lines" {
  let output = @xfs.OutputAccumulator(max_lines=2, max_bytes=100)
  output.append(b"first\nsecond\n\xe4\xbd")
  output.append(b"\xa0\nlast")
  output.finish()
  let snapshot = output.snapshot()
  inspect(snapshot.content, content="你\nlast")
  json_inspect(snapshot.truncation, content={
    "content": "你\nlast",
    "truncated": true,
    "truncatedBy": "lines",
    "totalLines": 4,
    "totalBytes": 21,
    "outputLines": 2,
    "outputBytes": 8,
    "lastLinePartial": false,
    "firstLineExceedsLimit": false,
    "maxLines": 2,
    "maxBytes": 100,
  })
  output.close_temp_file()
}

///|
async test "output accumulator truncates a long final line at a UTF-8 boundary" {
  let output = @xfs.OutputAccumulator(max_lines=10, max_bytes=5)
  output.append(@utf8.encode("prefix你好"))
  output.finish()
  let snapshot = output.snapshot()
  inspect(snapshot.content, content="好")
  assert_eq(snapshot.truncation.truncated_by, Some("bytes"))
  inspect(snapshot.truncation.output_bytes, content="3")
  inspect(snapshot.truncation.last_line_partial, content="true")
  inspect(output.get_last_line_bytes(), content="12")
  output.close_temp_file()
}

///|
async test "output accumulator persists the original bytes after truncation" {
  let output = @xfs.OutputAccumulator(
    max_lines=10,
    max_bytes=4,
    temp_file_prefix="pim-output-accumulator-test",
  )
  output.append(b"abc")
  output.append(b"def")
  output.finish()
  let snapshot = output.snapshot(persist_if_truncated=true)
  guard snapshot.full_output_path is Some(path) else {
    fail("expected persisted output path")
  }
  output.close_temp_file()
  inspect(@xfs.read_bytes_file(path), content="b\"abcdef\"")
  @xfs.remove_file(path)
  guard path.rev_before("/") is Some(directory) else {
    fail("expected temporary output directory")
  }
  @xfs.remove_dir(directory.to_owned())
}

///|
async test "read_full_output applies its byte budget to in-memory output" {
  let output = @xfs.OutputAccumulator(max_lines=10, max_bytes=100)
  output.append(@utf8.encode("abcdefghijklmnopqrstuvwxyz"))
  output.finish()
  let full = output.read_full_output(20)
  assert_true(full.truncated)
  inspect(
    full.content,
    content="abcdefghij\n\n[... 6 bytes omitted ...]\n\nqrstuvwxyz",
  )
  let complete = output.read_full_output(26)
  assert_false(complete.truncated)
  inspect(complete.content, content="abcdefghijklmnopqrstuvwxyz")
}

///|
test "command previews preserve whole lines at half budget and split shorter candidates" {
  for (first, last) in [(2000, 4000), (1999, 4000), (2000, 3999), (1999, 3999)] {
    let output = @xfs.OutputAccumulator(max_lines=100, max_bytes=50000)
    let prefix = "a".repeat(first - 1) + "\n"
    let suffix = "z".repeat(last)
    let text = prefix + "b".repeat(16000) + "\n" + suffix
    output.append(@utf8.encode(text))
    output.finish()
    let preview = output.command_preview()
    let path = preview.full_output_path.unwrap()
    output.close_temp_file()
    let h = if first == 2000 { first } else { 4000 }
    let t = if last == 4000 { last } else { 8000 }
    assert_eq(preview.omitted_bytes, (text.length() - h - t).to_int64())
    assert_true(preview.content.has_prefix("\{text[:h]}\n[... "))
    assert_true(preview.content.has_suffix("]\n\{text[text.length()-t:]}"))
    assert_eq(@xfs.read_text_file(path), text)
    @xfs.remove_file(path)
    @xfs.remove_dir(path.rev_before("/").unwrap().to_owned())
  }
}

///|
test "command preview handles split UTF-8 and counts only omitted raw bytes" {
  let output = @xfs.OutputAccumulator(max_lines=50000, max_bytes=50000)
  let first = "界".repeat(3999)
  let last = "尾".repeat(7999)
  output.append(@utf8.encode(first))
  output.append(b"\xf0\x9f")
  assert_eq(output.command_preview().content, first)
  output.append(b"\x98\x80")
  output.append(@utf8.encode("中".repeat(10000)))
  output.append(@utf8.encode("😀" + last))
  output.finish()
  let preview = output.command_preview()
  let path = preview.full_output_path.unwrap()
  output.close_temp_file()
  assert_eq(preview.omitted_bytes, 30008L)
  assert_true(
    preview.content.has_prefix(first + "\n[... 30008 bytes omitted ...]"),
  )
  assert_true(preview.content.has_suffix("]\n" + last))
  assert_eq(
    @xfs.read_command_preview(path, running=false).content,
    preview.content,
  )
  @xfs.remove_file(path)
  @xfs.remove_dir(path.rev_before("/").unwrap().to_owned())
}

///|
test "command preview at the limit and one character beyond" {
  let output = @xfs.OutputAccumulator(max_lines=50000, max_bytes=50000)
  let text = "你\n".repeat(6000)
  output.append(@utf8.encode(text))
  assert_eq(output.command_preview().content, text)
  output.append(b"x")
  output.finish()
  let preview = output.command_preview()
  assert_eq(preview.omitted_bytes, 4L)
  let path = preview.full_output_path.unwrap()
  output.close_temp_file()
  assert_eq(@xfs.read_text_file(path), text + "x")
  @xfs.remove_file(path)
  @xfs.remove_dir(path.rev_before("/").unwrap().to_owned())
}

///|
test "a rolling preview follows an expanding log across handoff" {
  let output = @xfs.OutputAccumulator(max_lines=1000, max_bytes=1000)
  let dir = @xfs.create_temp_dir("pim job's log")
  let path = dir + "/command.log"
  output.append(b"start\xff")
  ignore(output.command_preview())
  let chunk = @utf8.encode("中".repeat(1000))
  for i in 0..<60 {
    output.append(chunk)
    if i == 40 {
      output.switch_spill_path(path)
    }
  }
  output.append(b"\xffend\xe4\xbd")
  let live = @xfs.read_command_preview(path, running=true)
  assert_eq(live.content, output.command_preview().content)
  assert_true(live.content.has_suffix("�end"))
  assert_true(live.content.contains("job'\\''s log"))
  output.append(b"\xa0")
  output.finish()
  output.close_temp_file()
  let done = @xfs.read_command_preview(path, running=false)
  assert_true(done.content.has_prefix("start�"))
  assert_true(done.content.has_suffix("�end你"))
  assert_eq(done.omitted_bytes, (60000L - 3994L - 7995L) * 3L)
  assert_eq(done.content, output.command_preview().content)
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}
