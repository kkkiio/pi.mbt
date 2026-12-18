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
