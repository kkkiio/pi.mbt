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
/// A `@codemode.VmChannel` that never answers: `recv` blocks on a queue until
/// `close` releases it, which is how the deadline's `stop` reaches the loop.
priv struct BlockingVm {
  sent : Array[Json]
  queue : @aqueue.Queue[Json]
}

///|
/// A `@codemode.VmChannel` driven through `inbox`: `send` is captured, and
/// after `results_left` `{type:"result"}` sends it feeds a `done` frame
/// itself — the call-result round trip is then deterministic. A nonpositive
/// `results_left` never auto-finishes.
priv struct ScriptedVm {
  sent : Array[Json]
  inbox : @aqueue.Queue[Json]
  mut results_left : Int32
  mut closed : Bool
}

///|
impl @codemode.VmChannel for ScriptedVm with fn send(
  self : ScriptedVm,
  data : Json,
) -> Unit {
  self.sent.push(data)
  if data is { "type": "result", .. } {
    self.results_left -= 1
    if self.results_left == 0 {
      self.inbox.put({ "type": "done", "ok": true, "writes": "[]" })
    }
  }
}

///|
impl @codemode.VmChannel for ScriptedVm with fn recv(self : ScriptedVm) -> Json {
  self.inbox.get()
}

///|
impl @codemode.VmChannel for ScriptedVm with fn close(self : ScriptedVm) -> Unit {
  self.closed = true
  self.inbox.close()
}

///|
fn call_frame(id : Int32, name : String, args : String) -> Json {
  { "type": "call", "id": id, "target": "tool", "name": name, "args": args }
}

///|
impl @codemode.VmChannel for BlockingVm with fn send(
  self : BlockingVm,
  data : Json,
) -> Unit {
  self.sent.push(data)
}

///|
impl @codemode.VmChannel for BlockingVm with fn recv(self : BlockingVm) -> Json {
  self.queue.get()
}

///|
impl @codemode.VmChannel for BlockingVm with fn close(self : BlockingVm) -> Unit {
  self.queue.close()
}

///|
fn codemode_tool(vm : &@codemode.VmChannel) -> @tools.ToolDefinition {
  @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { vm },
    tools=[],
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
fn text_at(result : @agent_loop.ToolResult, index : Int32) -> String raise {
  guard result.content[index] is @agent_loop.InputMessageContent::Text(text) else {
    fail("expected a text item at \{index}")
  }
  text
}

///|
/// `// @options:` 的每个解析错误都是一个 is_error 结果("Script failed" +
/// "Script error:" + 消息),而不是抛出的失败。VM 从未启动。
async test "codemode tool reports @options parse errors as a failed result" {
  let unused = FakeVm::{ feed: [], sent: [], }
  let tool = @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { unused },
    tools=[],
  )
  let cases : Array[(String, String)] = [
    (
      "   ", "Expected JavaScript source text (non-empty). Provide JS only, optionally with a first line `// @options: {\"max_output_tokens\": 1000}`.",
    ),
    (
      "work()\n// @options: {}", "The // @options: line must be the first line of the input; found one on line 2",
    ),
    (
      "// @options: {}\n   ", "The @options line must be followed by JavaScript source on subsequent lines",
    ),
    (
      "// @options: {\"foo\": 1}\nwork()", "@options only supports `max_output_tokens` and `timeout_ms`; got `foo`",
    ),
    (
      "// @options: [1]\nwork()", "@options must be a JSON object with supported fields `max_output_tokens` and `timeout_ms`",
    ),
    (
      "// @options: \nwork()", "@options must be a JSON object with supported fields `max_output_tokens` and `timeout_ms`",
    ),
    (
      "// @options: {\"max_output_tokens\": -1}\nwork()", "@options field `max_output_tokens` must be a non-negative safe integer",
    ),
    (
      "// @options: {\"max_output_tokens\": 1.5}\nwork()", "@options field `max_output_tokens` must be a non-negative safe integer",
    ),
    (
      "// @options: {\"timeout_ms\": 0}\nwork()", "@options field `timeout_ms` must be a positive integer up to 2147483647",
    ),
    (
      "// @options: {\"timeout_ms\": -1}\nwork()", "@options field `timeout_ms` must be a positive integer up to 2147483647",
    ),
    (
      "// @options: {\"timeout_ms\": 2147483648}\nwork()", "@options field `timeout_ms` must be a positive integer up to 2147483647",
    ),
  ]
  for pair in cases {
    let (input, expected) = pair
    let result = run_codemode(tool, input)
    assert_true(result.is_error)
    assert_eq(result.content.length(), 2)
    assert_true(text_at(result, 0).has_prefix("Script failed\nWall time "))
    assert_eq(text_at(result, 1), "Script error:\n" + expected)
  }
}

///|
/// 非法 JSON 的 options 也走同一条错误路径;只钉稳定前缀,解析器自己的
/// 报错文本不锁进测试。
async test "codemode tool reports invalid @options JSON" {
  let unused = FakeVm::{ feed: [], sent: [], }
  let tool = @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { unused },
    tools=[],
  )
  let result = run_codemode(tool, "// @options: {oops\nwork()")
  assert_true(result.is_error)
  assert_true(
    text_at(result, 1).has_prefix(
      "Script error:\n@options must be valid JSON with supported fields `max_output_tokens` and `timeout_ms`: ",
    ),
  )
}

///|
/// options 行在送给 VM 的代码里被替换为空行;`timeout_ms` 透传到
/// `Codemode::execute`。
async test "codemode tool strips the @options line and honors its timeout" {
  let vm = FakeVm::{
    feed: [{ "type": "done", "ok": true, "writes": "[]" }],
    sent: [],
  }
  let result = run_codemode(
    codemode_tool(vm),
    "// @options: {\"timeout_ms\": 5000}\nwork()",
  )
  assert_false(result.is_error)
  guard vm.sent[0] is { "data": { "code": String(code), .. }, .. } else {
    fail("expected a StartVmRequest, sent=\{vm.sent[0].stringify()}")
  }
  assert_eq(code, "\nwork()")
}

///|
/// `timeout_ms` 覆盖默认值:50ms 的期限到期时 VM 收到 stop,结果是带
/// "Execution timed out after 50 ms" 的 Timeout,而不是默认的 300000。
async test "@options timeout_ms overrides the sandbox deadline" {
  let vm = BlockingVm::{
    sent: [],
    queue: @aqueue.Queue(kind=@aqueue.Blocking(4)),
  }
  let result = run_codemode(
    codemode_tool(vm),
    "// @options: {\"timeout_ms\": 50}\nloop()",
  )
  assert_true(result.is_error)
  assert_eq(
    text_at(result, 1),
    "Script error:\nScript timed out: Execution timed out after 50 ms\n\nNo tool calls were made.",
  )
}

///|
/// 相邻 text 项在 `joinAdjacentText` 里按行界合并:多段文本各带
/// `==> text N/M <==` 头,段间补换行。
async test "codemode adjacent text items join on line boundaries" {
  let vm = FakeVm::{
    feed: [
      { "type": "output", "item": { "type": "text", "text": "a" } },
      { "type": "output", "item": { "type": "text", "text": "b" } },
      { "type": "done", "ok": true, "writes": "[]" },
    ],
    sent: [],
  }
  let result = run_codemode(codemode_tool(vm), "work()")
  assert_false(result.is_error)
  assert_eq(text_at(result, 1), "==> text 1/2 <==\na\n==> text 2/2 <==\nb")
}

///|
/// 失败时 "Script error:" 文本块尾部带 call 台账;未登记的 tool 立即
/// `error`,于是摘要里是 `ghost (error)`。
async test "codemode failure appends the call summary to the script error" {
  let vm = FakeVm::{
    feed: [
      {
        "type": "call",
        "id": 1,
        "target": "tool",
        "name": "ghost",
        "args": "{}",
      },
      {
        "type": "done",
        "ok": false,
        "error": "{\"name\":\"Error\",\"message\":\"boom\"}",
      },
    ],
    sent: [],
  }
  let result = run_codemode(codemode_tool(vm), "work()")
  assert_true(result.is_error)
  assert_eq(
    text_at(result, 1),
    "Script error:\nError: boom\n\nTool calls made before the failure (they are not undone): ghost (error)",
  )
}

///|
/// A session tool with just enough shape for nested-call tests: `execute` is
/// supplied per case.
fn stub_tool(
  name : String,
  execute : async (String, Json, @agent_loop.ToolExecUpdateCallback) -> @agent_loop.ToolResult,
  output_schema~ : Json? = None,
  exposure~ : @tools.ToolExposure = @tools.ToolExposure::Codemode,
) -> @tools.ToolDefinition {
  {
    name,
    label: name,
    prompt_guidelines: [],
    description: "\{name} tool",
    parameters: { "type": "object", "properties": {} },
    output_schema,
    exposure,
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execution_mode: @agent_loop.ToolExecutionMode::Parallel,
    execute,
  }
}

///|
fn codemode_tool_with(
  vm : &@codemode.VmChannel,
  tools : Array[@tools.ToolDefinition],
) -> @tools.ToolDefinition {
  @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { vm },
    tools~,
  )
}

///|
/// 一个 nested call:工具结果返回 VM,台账行带 `<父调用id>/<n>` id、args 预览、
/// ok 状态与 durationMs;partial update 依次是空台账、running、ok。
async test "a nested call lands in details.calls and mirrors to on_update" {
  let echo = stub_tool("echo", (_id, args, _on_update) => {
    content: [@agent_loop.InputMessageContent::Text("echo:\{args.stringify()}")],
    details: {},
    is_error: false,
    structured_content: None,
    usage: None,
  })
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 1,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "echo", "{\"a\":1}"))
  let updates : Array[Json] = []
  let result = run_codemode(
    codemode_tool_with(vm, [echo]),
    "work()",
    tool_call_id="parent-9",
    on_update=(_, details) => updates.push(details),
  )
  assert_false(result.is_error)
  guard vm.sent
    .iter()
    .any(frame => {
      frame is { "type": "result", "id": Number(1, ..), "ok": True, .. }
    }) else {
    fail(
      "expected a result frame back to the vm, sent=\{Json::array(vm.sent).stringify()}",
    )
  }
  guard result.details is { "calls": [call], .. } else {
    fail("expected one ledger row, details=\{result.details.stringify()}")
  }
  guard call
    is {
      "id": "parent-9/1",
      "name": "echo",
      "args": "{\"a\":1}",
      "status": "ok",
      "durationMs": _,
      ..
    } else {
    fail("unexpected ledger row \{call.stringify()}")
  }
  // 初始 publish(脚本运行中)→ call start(running)→ call end(ok)。
  guard updates
    is [
      { "calls": [], .. },
      { "calls": [{ "status": "running", .. }], .. },
      { "calls": [{ "status": "ok", .. }], .. },
    ] else {
    fail("unexpected update sequence \{Json::array(updates).stringify()}")
  }
}

///|
async test "injected clock controls wall time and nested durations" {
  let current = Ref(0L)
  let advance = stub_tool("advance", (_id, _args, _on_update) => {
    current.val = 1400L
    {
      content: [@agent_loop.InputMessageContent::Text("done")],
      details: {},
      is_error: false,
      structured_content: None,
      usage: None,
    }
  })
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 1,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "advance", "{}"))
  let tool = @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { vm },
    tools=[advance],
    now=() => current.val,
  )
  let result = run_codemode(tool, "work()")
  assert_false(result.is_error)
  assert_eq(
    text_at(result, 0),
    "Script completed\nWall time 1.4 seconds\nOutput:\n",
  )
  guard result.details is { "calls": [call], .. } else {
    fail("expected one ledger row, details=\{result.details.stringify()}")
  }
  guard call is { "durationMs": Number(duration, ..), .. } else {
    fail("expected a duration, call=\{call.stringify()}")
  }
  assert_eq(duration, 1400.0)
}

///|
/// 两个并发 call 各自在台账留行:两个工具都被放行前都已启动(由 started 闸
/// 门证明并发),结束后两行都是 ok。
async test "two concurrent nested calls each get a ledger row" {
  let started : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let release : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let gate = fn(name : String) -> @tools.ToolDefinition {
    stub_tool(name, (_id, _args, _on_update) => {
      started.put(())
      release.get()
      {
        content: [@agent_loop.InputMessageContent::Text("\{name}-ok")],
        details: {},
        is_error: false,
        structured_content: None,
        usage: None,
      }
    })
  }
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 2,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "first", "{}"))
  vm.inbox.put(call_frame(2, "second", "{}"))
  let result : Ref[@agent_loop.ToolResult?] = Ref(None)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      started.get()
      started.get()
      release.put(())
      release.put(())
    })
    result.val = Some(
      run_codemode(
        codemode_tool_with(vm, [gate("first"), gate("second")]),
        "work()",
        tool_call_id="p",
      ),
    )
  })
  let result = result.val.unwrap()
  assert_false(result.is_error)
  guard result.details is { "calls": [first, second], .. } else {
    fail("expected two ledger rows, details=\{result.details.stringify()}")
  }
  let rows = [first, second]
  assert_true(rows.iter().all(row => row is { "status": "ok", .. }))
  let ids = rows
    .iter()
    .filter_map(row => {
      if row is { "id": String(id), .. } {
        Some(id)
      } else {
        None
      }
    })
    .collect()
    ..sort()
  assert_eq(ids, ["p/1", "p/2"])
  let names = rows
    .iter()
    .filter_map(row => {
      if row is { "name": String(name), .. } {
        Some(name)
      } else {
        None
      }
    })
    .collect()
    ..sort()
  assert_eq(names, ["first", "second"])
}

///|
/// 脚本结束时仍在运行的 nested call 在台账里标 cancelled;工具的协程被
/// group 取消。
async test "a nested call still running at script end is marked cancelled" {
  let started : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let never : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let hang = stub_tool("hang", (_id, _args, _on_update) => {
    started.put(())
    never.get()
    fail("unreachable")
  })
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 0,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "hang", "{}"))
  let result : Ref[@agent_loop.ToolResult?] = Ref(None)
  @async.with_task_group(group => {
    group.spawn_bg(() => {
      started.get()
      vm.inbox.put({ "type": "done", "ok": true, "writes": "[]" })
    })
    result.val = Some(run_codemode(codemode_tool_with(vm, [hang]), "work()"))
  })
  let result = result.val.unwrap()
  assert_false(result.is_error)
  guard result.details is { "calls": [call], .. } else {
    fail("expected one ledger row, details=\{result.details.stringify()}")
  }
  guard call is { "name": "hang", "status": "cancelled", .. } else {
    fail("unexpected ledger row \{call.stringify()}")
  }
}

///|
/// 失败的 nested call:台账 status=error、error 文本入档,脚本拿到
/// reject(`ok:false` + payload 为错误文本)。
async test "a failing nested call records the error and rejects the call" {
  let boom = stub_tool("boom", (_id, _args, _on_update) => fail("nested boom"))
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 1,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "boom", "{}"))
  let result = run_codemode(codemode_tool_with(vm, [boom]), "work()")
  // 脚本本身正常结束:reject 只发生在 `tools.boom` 的 promise 上。
  assert_false(result.is_error)
  guard result.details is { "calls": [call], .. } else {
    fail("expected one ledger row, details=\{result.details.stringify()}")
  }
  guard call is { "status": "error", "error": String(recorded), .. } else {
    fail("unexpected ledger row \{call.stringify()}")
  }
  assert_true(recorded.contains("nested boom"))
  guard vm.sent
    .iter()
    .any(frame => {
      frame is { "type": "result", "ok": False, "payload": String(payload), .. } &&
      payload.contains("nested boom")
    }) else {
    fail("expected a reject frame, sent=\{Json::array(vm.sent).stringify()}")
  }
}

///|
/// nested 工具的 usage 汇总进 codemode 的 ToolResult.usage。
async test "nested call usage sums into the codemode result usage" {
  let usage : @agent_loop.Usage = {
    input: 3,
    output: 2,
    cache_read: 0,
    cache_write: 0,
    cache_write_1h: None,
    reasoning: None,
    total_tokens: 5,
    cost: {
      input: 0.1,
      output: 0.2,
      cache_read: 0,
      cache_write: 0,
      total: 0.3,
    },
  }
  let metered = stub_tool("meter", (_id, _args, _on_update) => {
    content: [@agent_loop.InputMessageContent::Text("ok")],
    details: {},
    is_error: false,
    structured_content: None,
    usage: Some(usage),
  })
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 1,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "meter", "{}"))
  let result = run_codemode(codemode_tool_with(vm, [metered]), "work()")
  assert_false(result.is_error)
  guard result.usage is Some(u) else { fail("expected summed usage") }
  assert_eq(u.total_tokens, 5)
  assert_eq(u.input, 3)
  assert_eq(u.output, 2)
  assert_eq(u.cost.total, 0.3)
}

///|
async test "cancelling the codemode tool propagates without a tool result" {
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 0,
    closed: false,
  }
  let started : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let cleaned = Ref(false)
  let never : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let tool = stub_tool("wait", (_, _, _) => {
    defer {
      cleaned.val = true
    }
    started.put(())
    never.get()
    fail("unreachable")
  })
  vm.inbox.put(call_frame(1, "wait", "{}"))
  @async.with_task_group(group => {
    let task = group.spawn(() => {
      @async.handle_cancellation(() => {
        run_codemode(codemode_tool_with(vm, [tool]), "work()")
      })
    })
    started.get()
    task.cancel()
    assert_true(task.wait() is None)
    assert_true(cleaned.val)
    assert_true(vm.closed)
    assert_eq(vm.sent.length(), 1)
  })
}

///|
/// `store("k", v)` 的写入以 `codemode-store` 自定义条目落进 journal;第二次
/// execute 的 StartVmRequest 携带重放后的 store(`load()` 读到的就是它)。
/// 每次 execute 拿一个新的 FakeVm,但共享 feed/sent,两轮请求都留档。
async test "codemode store writes persist to the journal and feed the next run" {
  let journal : &@agent_session.SessionJournal = @agent_session.InMemorySessionJournal()
  let feed : Array[Json] = [
    { "type": "done", "ok": true, "writes": "[[\"k\",\"\\\"v\\\"\"]]" },
  ]
  let sent : Array[Json] = []
  let tool = @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { FakeVm::{ feed, sent, } },
    tools=[],
    journal=Some(journal),
  )
  let first = run_codemode(tool, "store-run()", tool_call_id="run-1")
  assert_false(first.is_error)
  let store_data : Array[Json] = []
  for entry in journal.get_entries() {
    if entry.content
      is @agent_session.SessionEntryContent::Custom(custom_type~, data~) &&
      custom_type == "codemode-store" {
      store_data.push(data.unwrap_or(Json::null()))
    }
  }
  assert_eq(store_data, [
    Json::object({ "set": Json::object({ "k": "v" }), "delete": [] }),
  ])
  feed.push({ "type": "done", "ok": true, "writes": "[]" })
  let second = run_codemode(tool, "load-run()", tool_call_id="run-2")
  assert_false(second.is_error)
  // 第二个 StartVmRequest:store 的 wire 形状是 {key: 值 JSON 文本}。
  guard sent is [_, { "data": { "store": Object(store), .. }, .. }] else {
    fail(
      "expected the second run to carry the persisted store, sent=\{Json::array(sent).stringify()}",
    )
  }
  assert_eq(store.length(), 1)
  guard store.get("k") is Some(String("\"v\"")) else {
    fail(
      "expected k -> \"v\" in the store, got \{Json::object(store).stringify()}",
    )
  }
}

///|
/// 失败的执行不落盘 `codemode-store` 条目。
async test "a failed codemode run appends no codemode-store entry" {
  let journal : &@agent_session.SessionJournal = @agent_session.InMemorySessionJournal()
  let vm = FakeVm::{
    feed: [
      {
        "type": "done",
        "ok": false,
        "error": "{\"name\":\"Error\",\"message\":\"boom\"}",
      },
    ],
    sent: [],
  }
  let tool = @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { vm },
    tools=[],
    journal=Some(journal),
  )
  let result = run_codemode(tool, "work()")
  assert_true(result.is_error)
  for entry in journal.get_entries() {
    if entry.content
      is @agent_session.SessionEntryContent::Custom(custom_type~, ..) {
      assert_not_eq(custom_type, "codemode-store")
    }
  }
}

///|
/// 形状不合法的 `codemode-store` 条目(缺 `set`/`delete`、`delete` 不是
/// 字符串数组、别的 custom_type)在重放时被跳过;每条先 delete 再 set,
/// 按 journal 顺序生效。
async test "malformed codemode-store entries are skipped when reading the store" {
  let journal : &@agent_session.SessionJournal = @agent_session.InMemorySessionJournal()
  let entry = fn(id : String, custom_type : String, data : Json) {
    @agent_session.NewSessionEntry::{
      id,
      content: @agent_session.SessionEntryContent::Custom(
        custom_type~,
        data=Some(data),
      ),
    }
  }
  ignore(
    journal.append([
      entry("e1", "codemode-store", { "set": { "a": 1 } }),
      entry("e2", "codemode-store", { "set": { "b": 2 }, "delete": [1] }),
      entry("e3", "codemode-store", {
        "set": { "keep": 1, "gone": 2 },
        "delete": [],
      }),
      entry("e4", "codemode-store", { "set": {}, "delete": ["gone", "zzz"] }),
      entry("e5", "other", { "set": { "x": 9 }, "delete": [] }),
    ]),
  )
  let vm = FakeVm::{
    feed: [{ "type": "done", "ok": true, "writes": "[]" }],
    sent: [],
  }
  let tool = @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { vm },
    tools=[],
    journal=Some(journal),
  )
  let result = run_codemode(tool, "work()")
  assert_false(result.is_error)
  guard vm.sent[0] is { "data": { "store": Object(store), .. }, .. } else {
    fail(
      "expected only the valid entries replayed, sent=\{Json::array(vm.sent).stringify()}",
    )
  }
  assert_eq(store.length(), 1)
  guard store.get("keep") is Some(String("1")) else {
    fail(
      "expected keep -> 1 in the store, got \{Json::object(store).stringify()}",
    )
  }
}

///|
/// 工具自身的 description 是静态的脚本环境与 globals,不含具体工具声明,并指向
/// system prompt 的 `codemode` section;送进 VM 的 `Tool.description`
/// (ALL_TOOLS 条目)仍带 `codemode tool declaration:`。
async test "codemode description is stable and points to the codemode section" {
  let unused = stub_tool("unused", (_id, _args, _on_update) => {
    content: [@agent_loop.InputMessageContent::Text("unused")],
    details: {},
    is_error: false,
    structured_content: None,
    usage: None,
  })
  let bash = { ..unused, name: "bash", label: "bash", }
  let web = { ..unused, name: "web-search", label: "web-search", }
  // issue #57: a tool that declares `output_schema` shows its real return
  // type in the `declare const tools` signature instead of `Promise<string>`.
  let read_source = {
    ..unused,
    name: "read_source",
    label: "read_source",
    parameters: {
      "type": "object",
      "properties": { "page": { "type": "number" } },
      "required": ["page"],
    },
    output_schema: Some({
      "type": "object",
      "properties": {
        "page": { "type": "number" },
        "blocks": {
          "type": "array",
          "items": {
            "type": "object",
            "properties": {
              "id": { "type": "string" },
              "text": { "type": "string" },
            },
            "required": ["id", "text"],
          },
        },
      },
      "required": ["page", "blocks"],
    }),
  }
  let vm = FakeVm::{
    feed: [{ "type": "done", "ok": true, "writes": "[]" }],
    sent: [],
  }
  let tool = codemode_tool_with(vm, [bash, web, read_source])
  let empty = codemode_tool_with(FakeVm::{ feed: [], sent: [], }, [])
  assert_eq(tool.description, empty.description)
  assert_true(tool.description.contains("`codemode` section"))
  assert_false(tool.description.contains("Nested tools:"))
  assert_false(tool.description.contains("### `bash`"))
  assert_false(tool.description.contains("### `web_search`"))
  assert_false(tool.description.contains("declare const tools"))
  let result = run_codemode(tool, "work()")
  assert_false(result.is_error)
  guard vm.sent[0] is { "data": { "tools": Array(nested_tools), .. }, .. } else {
    fail(
      "expected a StartVmRequest with tools, sent=\{Json::array(vm.sent).stringify()}",
    )
  }
  assert_eq(nested_tools.length(), 3)
  for nested in nested_tools {
    guard nested is { "description": String(description), .. } else {
      fail("expected a tool description, got \{nested.stringify()}")
    }
    assert_true(description.contains("codemode tool declaration:"))
  }
  assert_true(
    Json::array(nested_tools)
    .stringify()
    .contains(
      "read_source(args: { page: number; }): Promise<{ blocks: Array<{ id: string; text: string; }>; page: number; }>;",
    ),
  )
}

///|
async test "session abort waits for nested codemode cleanup and journals one aborted result" {
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 0,
    closed: false,
  }
  let started : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let never : @aqueue.Queue[Unit] = @aqueue.Queue(kind=@aqueue.Unbounded)
  let cleaned = Ref(false)
  let wait = stub_tool("wait", (_, _, _) => {
    defer @async.protect_from_cancel(() => {
      @async.pause()
      cleaned.val = true
    })
    started.put(())
    never.get()
    fail("unreachable")
  })
  let registry = @tools.ToolRegistry()
  let journal = @agent_session.InMemorySessionJournal()
  registry.register_tool(
    @codemode_tool.new_codemode_tool_definition(
      fn() -> &@codemode.VmChannel { vm },
      tools=[wait],
      journal=Some(journal),
    ),
  )
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([
    @faux.faux_message(
      [@faux.faux_tool_call("codemode", { "code": "work()" })],
      stop_reason=ToolUse,
    ),
  ])
  let hooks = Ref(0)
  let ends = Ref(0)
  let session = @agent_session.AgentSession(
    llm,
    journal~,
    tool_registry=registry,
    active_tools=["codemode"],
    finish_turn_hook=(_, _) => {
      hooks.val += 1
      None
    },
  )
  ignore(
    session.subscribe(event => if event is Loop(AgentEnd(_)) { ends.val += 1 }),
  )
  vm.inbox.put(call_frame(1, "wait", "{}"))
  @async.with_timeout(3000, () => {
    @async.with_task_group(group => {
      group.spawn_bg(() => {
        started.get()
        session.abort()
        session.abort()
      })
      session.prompt([
        {
          content: [@agent_loop.InputMessageContent::Text("run it")],
          timestamp: 1,
        },
      ])
    })
  })
  assert_true(cleaned.val)
  assert_true(vm.closed)
  assert_eq(hooks.val, 0)
  assert_eq(ends.val, 1)
  let results = journal
    .get_entries()
    .filter_map(entry => {
      if entry.content is Message(ToolResult(result)) {
        Some(result)
      } else {
        None
      }
    })
  assert_eq(results.length(), 1)
  assert_true(results[0].is_error)
  assert_true(results[0].content is [Text("Operation aborted")])
  assert_false(
    journal
    .get_entries()
    .iter()
    .any(entry => entry.content is Custom(custom_type="codemode-store", ..)),
  )
  assert_eq(vm.sent.length(), 1)
}

///|
async test "truncated output keeps no spill path without a temp file writer" {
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
  assert_false(result.details is { "fullOutputPath": String(_), .. })
  guard result.content is [_, @agent_loop.InputMessageContent::Text(text)] else {
    fail("expected a single collapsed text item")
  }
  assert_true(text.has_prefix("Warning: truncated output"))
  assert_false(text.contains("[Full output:"))
}

///|
async test "images stay inline without a temp file writer" {
  let vm = FakeVm::{
    feed: [
      {
        "type": "output",
        "item": { "type": "image", "data": "AQID", "mimeType": "image/png" },
      },
      { "type": "done", "ok": true, "writes": "[]" },
    ],
    sent: [],
  }
  let result = run_codemode(codemode_tool(vm), "work()")
  assert_false(result.is_error)
  guard result.content is [_, @agent_loop.InputMessageContent::Image(..)] else {
    fail("expected the image inline without a label")
  }
}

///|
/// pi 的 `toScriptValue`:没声明 `output_schema` 的工具只把文本块交给脚本,
/// 图片块被丢弃(pi 的 `textOf`)。
async test "nested results without an output schema resolve to their text" {
  let cases : Array[(Array[@agent_loop.InputMessageContent], Json)] = [
    (
      [
        @agent_loop.InputMessageContent::Image(
          data="AQID",
          mime_type="image/png",
        ),
      ],
      Json::string(""),
    ),
    (
      [
        @agent_loop.InputMessageContent::Text("Original page 31"),
        @agent_loop.InputMessageContent::Image(
          data="AQID",
          mime_type="image/png",
        ),
        @agent_loop.InputMessageContent::Text("Crop"),
      ],
      Json::string("Original page 31\nCrop"),
    ),
    (
      [
        @agent_loop.InputMessageContent::Text("one"),
        @agent_loop.InputMessageContent::Text("two"),
      ],
      Json::string("one\ntwo"),
    ),
    ([], Json::string("")),
  ]
  for pair in cases {
    let (content, expected) = pair
    let view = stub_tool("view_page", (_, _, _) => {
      content,
      details: { "other": true },
      is_error: false,
      structured_content: None,
      usage: None,
    })
    let vm = ScriptedVm::{
      sent: [],
      inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
      results_left: 1,
      closed: false,
    }
    vm.inbox.put(call_frame(1, "view_page", "{}"))
    let result = run_codemode(codemode_tool_with(vm, [view]), "work()")
    assert_false(result.is_error)
    let mut found = false
    for frame in vm.sent {
      if frame is { "type": "result", "ok": True, "payload": String(value), .. } {
        assert_eq(@json.parse(value), expected)
        found = true
      }
    }
    assert_true(found)
    assert_true(result.content.iter().all(item => item is Text(_)))
  }
}

///|
/// pi 的 `toScriptValue`:声明了 `output_schema` 的工具 resolve 到
/// `structured_content`;携带它的 error result 也 resolve 而不是 reject
/// (台账仍记 error,如 bash 的非零退出)。
async test "nested tools with an output schema resolve to structured content" {
  let cases : Array[@agent_loop.ToolResult] = [
    {
      content: [@agent_loop.InputMessageContent::Text("page 31")],
      details: {},
      is_error: false,
      structured_content: Some({
        "page": 31,
        "blocks": [{ "id": "b1", "text": "hello" }],
      }),
      usage: None,
    },
    {
      content: [
        @agent_loop.InputMessageContent::Text("Command exited with code 3"),
      ],
      details: {},
      is_error: true,
      structured_content: Some({ "output": "boom", "exit_code": 3 }),
      usage: None,
    },
  ]
  for tool_result in cases {
    let view = stub_tool(
      "view_page",
      (_, _, _) => tool_result,
      output_schema=Some({ "type": "object" }),
    )
    let vm = ScriptedVm::{
      sent: [],
      inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
      results_left: 1,
      closed: false,
    }
    vm.inbox.put(call_frame(1, "view_page", "{}"))
    let result = run_codemode(codemode_tool_with(vm, [view]), "work()")
    assert_false(result.is_error)
    let mut found = false
    for frame in vm.sent {
      if frame is { "type": "result", "ok": True, "payload": String(value), .. } {
        assert_eq(@json.parse(value), tool_result.structured_content.unwrap())
        found = true
      }
    }
    assert_true(found)
    if tool_result.is_error {
      guard result.details is { "calls": [{ "status": "error", .. }], .. } else {
        fail(
          "expected an error ledger row, details=\{result.details.stringify()}",
        )
      }
    }
  }
}

///|
/// 声明了 `output_schema` 但结果没带 `structured_content` 时,退回文本语义。
async test "an output schema without structured content falls back to text" {
  let tool = stub_tool(
    "view",
    (_, _, _) => {
      content: [@agent_loop.InputMessageContent::Text("plain")],
      details: {},
      is_error: false,
      structured_content: None,
      usage: None,
    },
    output_schema=Some({ "type": "string" }),
  )
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 1,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "view", "{}"))
  ignore(run_codemode(codemode_tool_with(vm, [tool]), "work()"))
  assert_true(
    vm.sent
    .iter()
    .any(frame => {
      frame
      is { "type": "result", "ok": True, "payload": String("\"plain\""), .. }
    }),
  )
}

///|
async test "nested errors reject with the tool's error text" {
  let tool = stub_tool("view", (_, _, _) => {
    content: [
      @agent_loop.InputMessageContent::Text("failed"),
      @agent_loop.InputMessageContent::Image(data="AQID", mime_type="image/png"),
    ],
    details: {},
    is_error: true,
    structured_content: None,
    usage: None,
  })
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 1,
    closed: false,
  }
  vm.inbox.put(call_frame(1, "view", "{}"))
  ignore(run_codemode(codemode_tool_with(vm, [tool]), "work()"))
  assert_true(
    vm.sent
    .iter()
    .any(frame => {
      frame is { "type": "result", "ok": False, "payload": String(message), .. } &&
      message.contains("failed")
    }),
  )
}

///|
/// pi 的 `prepareCodemodeLoadout` mode "on":同时声明 + 可调用的工具描述尾部
/// 追加 `Codemode: tools.x(args) resolves to ...`;`a string` 是没有
/// `output_schema` 的默认,object schema 列字段名;codemode 未声明时不改。
test "prepare_codemode_loadout rewrites declared callable descriptions" {
  let exec : async (String, Json, @agent_loop.ToolExecUpdateCallback) -> @agent_loop.ToolResult = (
    _,
    _,
    _,
  ) => {
    content: [],
    details: {},
    is_error: false,
    structured_content: None,
    usage: None,
  }
  let bash = stub_tool(
    "bash",
    exec,
    exposure=@tools.ToolExposure::Direct,
    output_schema=Some({
      "type": "object",
      "properties": {
        "output": { "type": "string" },
        "exit_code": { "type": "number" },
        "full_output_path": { "type": "string" },
      },
      "required": ["output", "exit_code"],
    }),
  )
  let echo = stub_tool("echo", exec, exposure=@tools.ToolExposure::Direct)
  let mcp_search = stub_tool(
    "mcp__docs__search",
    exec,
    exposure=@tools.ToolExposure::Codemode,
  )
  let declared = ["bash", "codemode"]
  let rewritten = @codemode_tool.prepare_codemode_loadout(
    [bash, echo, mcp_search],
    declared=declared[:],
  )
  // bash:声明(direct)+ 可调用 → 追加 resolve 行,object schema 列字段名。
  assert_eq(
    rewritten[0].description,
    "bash tool\n\nCodemode: `tools.bash(args)` resolves to `{ output, exit_code, full_output_path? }`.",
  )
  // echo:direct 但未声明 → 不可调用,描述不改写。
  assert_eq(rewritten[1].description, "echo tool")
  // mcp_search:codemode 曝光但不在 declared → 不改写。
  assert_eq(rewritten[2].description, "mcp__docs__search tool")
  // codemode 未声明:全部原样返回。
  let untouched = @codemode_tool.prepare_codemode_loadout([bash], declared=[
    "bash",
  ])
  assert_eq(untouched[0].description, "bash tool")
}

///|
/// 曝光决定脚本可见性:direct 未声明不可调用,codemode/deferred 注册即可调用,
/// model-only/hidden 永不可调用。
async test "exposure controls script reachability" {
  let exec : async (String, Json, @agent_loop.ToolExecUpdateCallback) -> @agent_loop.ToolResult = (
    _,
    _,
    _,
  ) => {
    content: [@agent_loop.InputMessageContent::Text("ok")],
    details: {},
    is_error: false,
    structured_content: None,
    usage: None,
  }
  let inactive = stub_tool(
    "inactive",
    exec,
    exposure=@tools.ToolExposure::Direct,
  )
  let callable = stub_tool(
    "callable",
    exec,
    exposure=@tools.ToolExposure::Codemode,
  )
  let quiet = stub_tool("quiet", exec, exposure=@tools.ToolExposure::Deferred)
  let walled = stub_tool("walled", exec, exposure=@tools.ToolExposure::Hidden)
  let vm = ScriptedVm::{
    sent: [],
    inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
    results_left: 0,
    closed: false,
  }
  let tool = codemode_tool_with(vm, [inactive, callable, quiet, walled])
  assert_false(tool.description.contains("### `callable`"))
  assert_false(tool.description.contains("### `inactive`"))
  assert_false(tool.description.contains("### `quiet`"))
  assert_false(tool.description.contains("### `walled`"))
  // 送进 VM 的 callable 名单:callable + quiet(deferred 可调),其余不在。
  vm.inbox.put({ "type": "done", "ok": true, "writes": "[]" })
  ignore(run_codemode(tool, "work()"))
  guard vm.sent[0] is { "data": { "tools": Array(names), .. }, .. } else {
    fail("expected a StartVmRequest with tools")
  }
  let callable_names = names.filter_map(n => {
    if n is { "name": String(name), .. } {
      Some(name)
    } else {
      None
    }
  })
  callable_names.sort_by(String::lexical_compare)
  assert_eq(callable_names, ["callable", "quiet"])
}

///|
/// `declared` 在每次执行时读取:共享 ref 被 `set_active_tools` 更新后,
/// direct 工具的可调用性随之变化,无需重建 codemode 工具。
async test "a shared declared ref updates direct tool callability" {
  let exec : async (String, Json, @agent_loop.ToolExecUpdateCallback) -> @agent_loop.ToolResult = (
    _,
    _,
    _,
  ) => {
    content: [@agent_loop.InputMessageContent::Text("ok")],
    details: {},
    is_error: false,
    structured_content: None,
    usage: None,
  }
  let direct = stub_tool(
    "direct_tool",
    exec,
    exposure=@tools.ToolExposure::Direct,
  )
  let declared : Ref[Array[String]] = Ref(["direct_tool"])
  let vms : Array[ScriptedVm] = []
  let tool = @codemode_tool.new_codemode_tool_definition(
    async fn() -> &@codemode.VmChannel {
      let vm = ScriptedVm::{
        sent: [],
        inbox: @aqueue.Queue(kind=@aqueue.Unbounded),
        results_left: 0,
        closed: false,
      }
      vm.inbox.put({ "type": "done", "ok": true, "writes": "[]" })
      vms.push(vm)
      vm
    },
    tools=[direct],
    declared~,
  )
  let sent_names = fn(vm : ScriptedVm) -> Array[String] raise {
    guard vm.sent[0] is { "data": { "tools": Array(names), .. }, .. } else {
      fail("expected a StartVmRequest with tools")
    }
    names.filter_map(n => {
      if n is { "name": String(name), .. } {
        Some(name)
      } else {
        None
      }
    })
  }
  ignore(run_codemode(tool, "work()"))
  assert_eq(sent_names(vms[0]), ["direct_tool"])
  declared.val = []
  ignore(run_codemode(tool, "work()"))
  assert_eq(sent_names(vms[1]), [])
}

///|
async test "a codemode call sees the preceding store write in the same batch" {
  let journal = @agent_session.InMemorySessionJournal()
  let sent : Array[Json] = []
  let feed : Array[Json] = [
    { "type": "done", "ok": true, "writes": "[[\"key\",\"1\"]]" },
    { "type": "done", "ok": true, "writes": "[]" },
  ]
  let registry = @tools.ToolRegistry()
  registry.register_tool(
    @codemode_tool.new_codemode_tool_definition(
      async fn() -> &@codemode.VmChannel {
        @async.pause()
        FakeVm::{ feed, sent, }
      },
      tools=[],
      journal=Some(journal),
    ),
  )
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([
    @faux.faux_message(
      [
        @faux.faux_tool_call(
          "codemode",
          { "code": "store('key', 1)" },
          id="write",
        ),
        @faux.faux_tool_call("codemode", { "code": "load('key')" }, id="read"),
      ],
      stop_reason=ToolUse,
    ),
    @faux.faux_message([@faux.faux_text("done")]),
  ])
  let session = @agent_session.AgentSession(
    llm,
    journal~,
    tool_registry=registry,
    active_tools=["codemode"],
  )
  session.prompt([{ content: [Text("store and load")], timestamp: 1, }])
  assert_true(sent is [_, { "data": { "store": { "key": "1", .. }, .. }, .. }])
}
