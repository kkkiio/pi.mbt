///|
fn parity_tool(name : String, reject : Bool) -> @codemode.CodemodeTool {
  {
    name,
    js_name: None,
    description: name,
    input_schema: None,
    output_schema: None,
    spread: false,
    signature: None,
    execute: async fn(args : Json?) -> Json {
      @async.pause()
      if reject {
        fail("boom")
      }
      args.unwrap_or(Json::null())
    },
  }
}

///|
fn parity_summary(result : @codemode.CodemodeResult) -> Json {
  match result {
    @codemode.CodemodeResult::Ok(value~, output~, calls~, store_writes~, ..) =>
      {
        "type": "ok",
        "value": value.unwrap_or(Json::null()),
        "output": Json::array(output.map(item => Json(item))),
        "calls": Json::array(
          calls.map(call => { "name": call.name, "status": call.status }),
        ),
        "store_set": Json::object(store_writes.set),
        "store_delete": Json::array(store_writes.delete.map(key => Json(key))),
      }
    @codemode.CodemodeResult::Err(error~, output~, calls~, ..) =>
      {
        "type": "err",
        "error": Json(error),
        "output": Json::array(output.map(item => Json(item))),
        "calls": Json::array(
          calls.map(call => { "name": call.name, "status": call.status }),
        ),
      }
  }
}

///|
async fn parity_execute(
  launcher : async () -> &@codemode.VmChannel,
  tools : Array[@codemode.CodemodeTool],
  code : String,
) -> String {
  @codemode.Codemode::Codemode(launcher, tools~, timeout_ms=3000).execute(code)
  |> parity_summary
  |> Json::stringify
}

///|
async test "embedded quickjs matches the node sidecar for successful and failing executions" {
  let tools = [parity_tool("echo", false), parity_tool("fail", true)]
  let code =
    #|text('hello');
    #|console.log('log');
    #|store('x', { a: 1 });
    #|const ok = await tools.echo({ x: 2 });
    #|let rejected = false;
    #|try { await tools.fail({}) } catch (error) { rejected = error.message.includes('boom') }
    #|return [ok.x, rejected, load('x').a];
  let cases = [
    code,
    (
      #|text('before');
      #|throw new Error('script boom');
    ),
    "return [",
    "new Promise(() => {})",
  ]
  for case_code in cases {
    let embedded = parity_execute(
      @codemode_embedded.launch_vm, tools, case_code,
    )
    let sidecar = parity_execute(
      @coding_agent.codemode_sidecar_launcher(),
      tools,
      case_code,
    )
    assert_eq(embedded, sidecar)
  }
}
