///|
async test "embedded quickjs evaluates a simple script" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let result = codemode.execute("return 1 + 2 * 3")
  guard result is @codemode.CodemodeResult::Ok(value=Some(Number(7.0, ..)), ..) else {
    unexpected(result)
  }
}

///|
fn result_summary(result : @codemode.CodemodeResult) -> Json {
  match result {
    @codemode.CodemodeResult::Ok(value~, output~, calls~, store_writes~, ..) =>
      {
        "type": "ok",
        "value": value.unwrap_or(Json::null()),
        "output": Json::array(output.map(item => Json(item))),
        "calls": Json::array(
          calls.map(call => {
            "name": call.name,
            "status": call.status,
            "duration_ms": call.duration_ms,
          }),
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
          calls.map(call => {
            "name": call.name,
            "status": call.status,
            "duration_ms": call.duration_ms,
          }),
        ),
      }
  }
}

///|
fn unexpected(result : @codemode.CodemodeResult) -> Unit raise {
  fail(result_summary(result).stringify())
}

///|
fn echo_tool() -> @codemode.CodemodeTool {
  {
    name: "echo",
    js_name: None,
    description: "Echo the first argument",
    input_schema: None,
    output_schema: None,
    spread: false,
    signature: None,
    execute: async fn(args : Json?) -> Json {
      @async.pause()
      args.unwrap_or(Json::null())
    },
  }
}

///|
async test "embedded quickjs resolves a tool call" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    tools=[echo_tool()],
    timeout_ms=1000,
  )
  let result = codemode.execute(
    "const value = await tools.echo({ x: 41 }); return value.x + 1",
  )
  guard result
    is @codemode.CodemodeResult::Ok(
      value=Some(Number(42.0, ..)),
      calls=[{ name: "echo", status: "ok", .. }],
      ..
    ) else {
    unexpected(result)
  }
}

///|
fn failing_tool() -> @codemode.CodemodeTool {
  {
    name: "fail",
    js_name: None,
    description: "Reject the call",
    input_schema: None,
    output_schema: None,
    spread: false,
    signature: None,
    execute: async fn(_args : Json?) -> Json {
      @async.pause()
      fail("boom")
    },
  }
}

///|
async test "embedded quickjs resolves and rejects tool calls" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    tools=[echo_tool(), failing_tool()],
    timeout_ms=1000,
  )
  let result = codemode.execute(
    "const ok = await tools.echo({ x: 41 });" +
    "let rejected = '';" +
    "try { await tools.fail({}) } catch (error) { rejected = error.message.includes('boom') }" +
    "return [ok.x + 1, rejected]",
  )
  guard result
    is @codemode.CodemodeResult::Ok(
      value=Some([Number(42.0, ..), True]),
      calls=[
        { name: "echo", status: "ok", .. },
        { name: "fail", status: "error", .. },
      ],
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs reports unknown tools as script-visible rejections" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let result = codemode.execute(
    "try { await tools.nope({}) } catch (error) { return error.message }",
  )
  guard result
    is @codemode.CodemodeResult::Ok(
      value=Some(
        String(
          "tools.nope does not exist. Available: . ALL_TOOLS lists every tool; searchTools(query) finds tools by topic. Check for a member with \"nope\" in tools.",
        ),
      ),
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs emits output and store writes" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let store : Map[String, Json] = Map([])
  store["gone"] = Json(1.0)
  let result = codemode.execute(
    "text('hello');" +
    "console.log('log');" +
    "store('count', 2);" +
    "store('gone', undefined);" +
    "return load('count') + (load('missing') === undefined ? 40 : 0)",
    store~,
  )
  guard result
    is @codemode.CodemodeResult::Ok(
      value=Some(Number(42.0, ..)),
      output=[
        @codemode.CodemodeOutputItem::Text(text="hello", console=false),
        @codemode.CodemodeOutputItem::Text(text="log", console=true),
      ],
      store_writes={ delete: ["gone"], .. },
      ..
    ) else {
    unexpected(result)
  }
  guard result is @codemode.CodemodeResult::Ok(store_writes={ set, .. }, ..) &&
    set.get("count") is Some(Number(2.0, ..)) else {
    fail("missing store write")
  }
}

///|
async test "embedded quickjs emits image output" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
  let result = codemode.execute("image('data:image/png;base64,\{png}')")
  guard result
    is @codemode.CodemodeResult::Ok(
      output=[
        @codemode.CodemodeOutputItem::Image(
          data="iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==",
          mimeType="image/png",
        ),
      ],
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs reports thrown script errors" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let result = codemode.execute("throw new Error('boom')")
  guard result
    is @codemode.CodemodeResult::Err(
      error={
        kind: @codemode.CodemodeErrorKind::Script,
        name: Some("Error"),
        message: "boom",
        ..
      },
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs reports syntax errors" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let result = codemode.execute("const =")
  guard result
    is @codemode.CodemodeResult::Err(
      error={
        kind: @codemode.CodemodeErrorKind::Script,
        name: Some("SyntaxError"),
        ..
      },
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs reports promises that can never settle" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let result = codemode.execute("await new Promise(() => {})")
  guard result
    is @codemode.CodemodeResult::Err(
      error={
        kind: @codemode.CodemodeErrorKind::Script,
        name: Some("Error"),
        message: "The script is waiting on a promise that can never settle: no tool call is pending, and timers do not exist here.",
        ..
      },
      ..
    ) else {
    unexpected(result)
  }
}

///|
/// 压小 heap 使 prelude 的参数序列化成功、bridge 的协议帧编码失败:
/// 丢弃的 call 帧必须变成 terminal Sandbox 错误,而不是把回合悬挂在
/// 永不到达的 tool 结果上。
async test "embedded quickjs reports a failed frame delivery instead of hanging" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    tools=[echo_tool()],
    timeout_ms=10000,
    memory_limit_bytes=Some(14_000_000.0),
  )
  let result = codemode.execute(
    (
      #|const big = 'x'.repeat(4_000_000);
      #|return (await tools.echo(big)).length;
    ),
  )
  guard result
    is @codemode.CodemodeResult::Err(
      error={
        kind: @codemode.CodemodeErrorKind::Sandbox,
        message: "Error: codemode transport failed to deliver a message",
        ..
      },
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs times out and cleans up an infinite loop" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=100,
  )
  let result = codemode.execute("while (true) {}")
  guard result
    is @codemode.CodemodeResult::Err(
      error={
        kind: @codemode.CodemodeErrorKind::Timeout,
        message: "Execution timed out after 100 ms",
        ..
      },
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs exposes no host process or filesystem globals" {
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    timeout_ms=1000,
  )
  let result = codemode.execute(
    "return [typeof process, typeof std, typeof os, typeof require]",
  )
  guard result
    is @codemode.CodemodeResult::Ok(
      value=Some(
        [
          String("undefined"),
          String("undefined"),
          String("undefined"),
          String("undefined"),
        ],
      ),
      ..
    ) else {
    unexpected(result)
  }
}

///|
async test "embedded quickjs honors the start frame interrupt budget" {
  let vm = @embedded.launch_vm()
  defer vm.close()
  vm.send({
    "data": {
      "code": "while (true) {}",
      "tools": [],
      "globals": [],
      "store": {},
    },
    "interruptBudget": 1,
  })
  guard vm.recv()
    is {
      "type": "failure",
      "error": {
        "kind": "timeout",
        "message": "Execution exceeded its interrupt budget of 1",
        ..
      },
      ..
    } else {
    fail("expected an interrupt-budget failure")
  }
}

///|
async test "embedded quickjs delivers rejection properties to the script" {
  let vm = @embedded.launch_vm()
  defer vm.close()
  vm.send({
    "data": {
      "code": "try { await tools.fail({}) } catch (error) { return [error.message, error.code] }",
      "tools": [
        { "name": "fail", "jsName": "fail", "description": "Always fail" },
      ],
      "globals": [],
      "store": {},
    },
  })
  guard vm.recv()
    is {
      "type": "call",
      "id": Number(1, ..),
      "target": "tool",
      "name": "fail",
      ..
    } else {
    fail("expected the initial tool call")
  }
  vm.send({
    "type": "result",
    "id": 1,
    "ok": false,
    "payload": "boom",
    "properties": "{\"code\":\"E_FAIL\"}",
  })
  guard vm.recv() is { "type": "done", "ok": True, "value": String(value), .. } else {
    fail("expected a successful done frame")
  }
  guard @json.parse(value) is [String("boom"), String("E_FAIL")] else {
    fail("unexpected script result \{value}")
  }
}

///|
async test "embedded quickjs runs concurrent executions independently" {
  let active = Ref(0)
  let max_active = Ref(0)
  let delayed_echo : @codemode.CodemodeTool = {
    name: "echo",
    js_name: None,
    description: "Echo after a delay",
    input_schema: None,
    output_schema: None,
    spread: false,
    signature: None,
    execute: async fn(args : Json?) -> Json {
      active.val += 1
      if active.val > max_active.val {
        max_active.val = active.val
      }
      let deadline = @async.now() + 500L
      while active.val < 2 && @async.now() < deadline {
        @async.sleep(5)
      }
      active.val -= 1
      args.unwrap_or(Json::null())
    },
  }
  let codemode = @codemode.Codemode::Codemode(
    @embedded.launch_vm,
    tools=[delayed_echo],
    timeout_ms=3000,
  )
  let first : Ref[@codemode.CodemodeResult?] = Ref(None)
  let second : Ref[@codemode.CodemodeResult?] = Ref(None)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      first.val = Some(
        codemode.execute("return (await tools.echo({ x: 41 })).x + 1"),
      )
    })
    group.spawn_bg(() => {
      second.val = Some(
        codemode.execute("return (await tools.echo({ x: 42 })).x"),
      )
    })
  })
  assert_eq(max_active.val, 2)
  guard first.val
    is Some(@codemode.CodemodeResult::Ok(value=Some(Number(42.0, ..)), ..)) &&
    second.val
    is Some(@codemode.CodemodeResult::Ok(value=Some(Number(42.0, ..)), ..)) else {
    fail("unexpected concurrent results")
  }
}

///|
async test "embedded quickjs caps the requested interrupt budget" {
  let vm = @embedded.launch_vm()
  defer vm.close()
  vm.send({
    "data": {
      "code": "while (true) {}",
      "tools": [],
      "globals": [],
      "store": {},
    },
    "interruptBudget": 100001,
  })
  guard vm.recv()
    is {
      "type": "failure",
      "error": {
        "kind": "timeout",
        "message": "Execution exceeded its interrupt budget of 100000",
        ..
      },
      ..
    } else {
    fail("expected the interrupt budget to be capped")
  }
}

///|
async test "embedded quickjs preserves large unicode output frames" {
  let vm = @embedded.launch_vm()
  defer vm.close()
  vm.send({
    "data": {
      "code": "text('x'.repeat(1024 * 1024) + '😀'); return 1",
      "tools": [],
      "globals": [],
      "store": {},
    },
  })
  guard vm.recv()
    is {
      "type": "output",
      "item": { "type": "text", "text": String(text), .. },
      ..
    } else {
    fail("expected large text output")
  }
  assert_eq(text.length(), 1024 * 1024 + 2)
  assert_true(text.has_suffix("😀"))
  guard vm.recv() is { "type": "done", "ok": True, .. } else {
    fail("expected a successful done frame")
  }
}

///|
async test "embedded quickjs close interrupts a running loop promptly" {
  let vm = @embedded.launch_vm()
  vm.send({
    "data": {
      "code": "while (true) {}",
      "tools": [],
      "globals": [],
      "store": {},
    },
  })
  @async.sleep(50)
  let started = @async.now()
  vm.close()
  let elapsed = @async.now() - started
  assert_true(elapsed < 500, msg="close took \{elapsed}ms")
}
