///|
async test "report output and nonzero exit" {
  let tool = @bash_tool.new_bash_tool_definition(cwd="/tmp")
  let result = (tool.execute)("1", { "command": "printf hello; exit 7" }, (_, _) => {
    ()
  })
  assert_true(result.is_error)
  assert_true(
    result.structured_content is Some({ "output": "hello", "exit_code": 7, .. }),
  )
}

///|
async test "bound injected executor output" {
  let tool = @bash_tool.new_bash_tool_definition(cwd="/remote", exec=p => {
    assert_eq(p.cwd, "/remote")
    let send = p.on_data.unwrap()
    send(Bytes::make(60000, b'a'))
    send(b"end")
    0
  })
  let result = (tool.execute)("2", { "command": "query" }, (_, _) => ())
  guard result.structured_content
    is Some({ "output": String(s), "truncated": True, .. }) else {
    fail("expected truncation")
  }
  assert_true(s.length() == 51200 && s.has_suffix("end"))
}
