///|
async test "timeout interrupts background output after the shell exits" {
  let tool = @bash_tool.new_bash_tool_definition(cwd="/tmp")
  let start = @async.now()
  try
    (tool.execute)("timeout", { "command": "sleep 5 &", "timeout": 1 }, (_, _) => {
      ()
    })
  catch {
    @bash_tool.TimedOut(1) => ()
    err => raise err
  } noraise {
    _ => fail("expected a timeout")
  }
  assert_true(@async.now() - start < 4000)
}
