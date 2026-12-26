///|
fn sealed_call(id : String, name : String) -> @agent_loop.ToolCall {
  { id, name, arguments: Json(true), provider_executed: false, }
}

///|
fn hosted_seal_call(id : String, name : String) -> @agent_loop.ToolCall {
  { id, name, arguments: Json(true), provider_executed: true, }
}

///|
fn sealed_user(text : String) -> @agent_loop.UserMessage {
  { content: [@agent_loop.InputMessageContent::Text(text)], timestamp: 1, }
}

///|
fn sealed_assistant(
  calls : Array[@agent_loop.ToolCall],
  final_text : String?,
) -> @agent_loop.GenerationMessage {
  let content : Array[@agent_loop.GenerationMessageContent] = calls.map(c => {
    @agent_loop.GenerationMessageContent::ToolCall(c, signature={
      "type": "tool_call",
    })
  })
  match final_text {
    Some(text) =>
      content.push(
        @agent_loop.GenerationMessageContent::Text(text, signature={
          "type": "message",
        }),
      )
    None => ()
  }
  {
    content,
    api: "test",
    provider: "test",
    model: "test",
    stop_reason: if final_text is Some(_) {
      @agent_loop.StopReason::Stop
    } else {
      @agent_loop.StopReason::ToolUse
    },
    error_message: None,
    usage: None,
    timestamp: 1,
  }
}

///|
fn sealed_result(id : String, name : String) -> @agent_loop.ToolResultMessage {
  {
    tool_call_id: id,
    tool_name: name,
    content: [@agent_loop.InputMessageContent::Text("ok")],
    details: None,
    usage: None,
    is_error: false,
    timestamp: 1,
  }
}

///|
fn sealed_entry(
  id : String,
  message : @agent_loop.AgentMessage,
) -> @agent_session.NewSessionEntry {
  { id, content: Message(message), }
}

///|
async fn sealed_journal(
  entries : Array[@agent_session.NewSessionEntry],
) -> @agent_session.InMemorySessionJournal {
  let journal = @agent_session.InMemorySessionJournal(now=() => 1)
  ignore(journal.append(entries))
  journal
}

///|
fn sealed_snapshot(journal : &@agent_session.SessionJournal) -> Array[String] {
  let out : Array[String] = []
  for entry in journal.get_entries() {
    out.push(entry.to_json().stringify())
  }
  out
}

///|
async test "seal leaves a completed tail untouched" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    sealed_entry("r1", ToolResult(sealed_result("c1", "bash"))),
    sealed_entry("f1", Assistant(sealed_assistant([], Some("done")))),
  ])
  let before = sealed_snapshot(journal)
  let report = @agent_session.seal_interrupted(journal)
  assert_true(report.calls.is_empty())
  assert_false(report.unsealable)
  assert_eq(sealed_snapshot(journal), before)
}

///|
async test "seal closes one dangling call with the aborted result" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
  ])
  let report = @agent_session.seal_interrupted(journal)
  assert_eq(report.calls.length(), 1)
  assert_eq(report.calls[0].tool_call_id, "c1")
  assert_eq(report.calls[0].tool_name, "bash")
  assert_false(report.unsealable)
  let after = sealed_snapshot(journal)
  assert_eq(after.length(), 3)
  guard journal.get_entries()[2].content is Message(ToolResult(result)) else {
    fail("sealed entry is not a tool result")
  }
  assert_true(result.is_error)
  assert_eq(result.tool_call_id, "c1")
  assert_eq(result.tool_name, "bash")
  match result.content[0] {
    @agent_loop.InputMessageContent::Text("Operation aborted") => ()
    _ => fail("sealed result text does not match the cancel path")
  }
}

///|
async test "seal closes every dangling call in content order" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(
        sealed_assistant(
          [
            sealed_call("c1", "bash"),
            sealed_call("c2", "read"),
            sealed_call("c3", "edit"),
          ],
          None,
        ),
      ),
    ),
  ])
  let report = @agent_session.seal_interrupted(journal)
  assert_eq(report.calls.map(c => c.tool_call_id), ["c1", "c2", "c3"])
  let entries = journal.get_entries().to_owned()
  assert_eq(entries.length(), 5)
  for i = 2; i < 5; i = i + 1 {
    guard entries[i].content is Message(ToolResult(result)) else {
      fail("expected a tool result entry at \{i}")
    }
    assert_eq(result.tool_call_id, "c\{i - 1}")
  }
}

///|
async test "seal skips non-projecting entries after a dangling assistant" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    { id: "m1", content: Custom(custom_type="marker", data=None), },
  ])
  let report = @agent_session.seal_interrupted(journal)
  assert_eq(report.calls.length(), 1)
  assert_eq(sealed_snapshot(journal).length(), 4)
}

///|
async test "seal refuses when a prompt follows the dangling assistant" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    sealed_entry("u2", User(sealed_user("again"))),
  ])
  let before = sealed_snapshot(journal)
  let report = @agent_session.seal_interrupted(journal)
  assert_true(report.unsealable)
  assert_true(report.calls.is_empty())
  assert_eq(sealed_snapshot(journal), before)
}

///|
async test "sealing twice is a no-op the second time" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
  ])
  ignore(@agent_session.seal_interrupted(journal))
  let once = sealed_snapshot(journal)
  let again = @agent_session.seal_interrupted(journal)
  assert_true(again.calls.is_empty())
  assert_false(again.unsealable)
  assert_eq(sealed_snapshot(journal), once)
}

///|
async test "seal leaves a text-only assistant alone" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry("a1", Assistant(sealed_assistant([], Some("done")))),
  ])
  let before = sealed_snapshot(journal)
  let report = @agent_session.seal_interrupted(journal)
  assert_true(report.calls.is_empty())
  assert_eq(sealed_snapshot(journal), before)
}

///|
async test "seal leaves a failed assistant alone" {
  for reason in [@agent_loop.StopReason::Aborted, @agent_loop.StopReason::Error] {
    let journal = sealed_journal([
      sealed_entry("u1", User(sealed_user("hi"))),
      {
        id: "a1",
        content: Message(
          Assistant({
            content: [
              @agent_loop.GenerationMessageContent::ToolCall(
                sealed_call("c1", "bash"),
                signature={ "type": "tool_call" },
              ),
            ],
            api: "test",
            provider: "test",
            model: "test",
            stop_reason: reason,
            error_message: None,
            usage: None,
            timestamp: 1,
          }),
        ),
      },
    ])
    let before = sealed_snapshot(journal)
    let report = @agent_session.seal_interrupted(journal)
    assert_true(report.calls.is_empty())
    assert_false(report.unsealable)
    assert_eq(sealed_snapshot(journal), before)
  }
}

///|
async test "seal leaves hosted calls alone" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([hosted_seal_call("h1", "web_search")], None)),
    ),
  ])
  let before = sealed_snapshot(journal)
  let report = @agent_session.seal_interrupted(journal)
  assert_true(report.calls.is_empty())
  assert_eq(sealed_snapshot(journal), before)
}

///|
async test "seal ignores an assistant omitted by ContextEdit" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    { id: "e1", content: ContextEdit(target_id="a1"), },
  ])
  let before = sealed_snapshot(journal)
  let report = @agent_session.seal_interrupted(journal)
  assert_true(report.calls.is_empty())
  assert_eq(sealed_snapshot(journal), before)
}

///|
async test "seal closes a call whose result was omitted by ContextEdit" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    sealed_entry("r1", ToolResult(sealed_result("c1", "bash"))),
    { id: "e1", content: ContextEdit(target_id="r1"), },
  ])
  let report = @agent_session.seal_interrupted(journal)
  assert_eq(report.calls.length(), 1)
  assert_eq(report.calls[0].tool_call_id, "c1")
  assert_eq(sealed_snapshot(journal).length(), 5)
}

///|
async test "seal reaches a dangling assistant kept by compaction" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    {
      id: "k1",
      content: Compaction(
        summary="summary",
        first_kept_entry_id="a1",
        tokens_before=10,
        details=None,
        usage=None,
      ),
    },
  ])
  let report = @agent_session.seal_interrupted(journal)
  assert_eq(report.calls.length(), 1)
  assert_eq(report.calls[0].tool_call_id, "c1")
  assert_eq(sealed_snapshot(journal).length(), 4)
}

///|
async test "seal ignores an older compaction the projection replaces" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    {
      id: "k1",
      content: Compaction(
        summary="older",
        first_kept_entry_id="a1",
        tokens_before=10,
        details=None,
        usage=None,
      ),
    },
    {
      id: "k2",
      content: Compaction(
        summary="newest",
        first_kept_entry_id="a1",
        tokens_before=10,
        details=None,
        usage=None,
      ),
    },
  ])
  let report = @agent_session.seal_interrupted(journal)
  assert_eq(report.calls.length(), 1)
  assert_eq(report.calls[0].tool_call_id, "c1")
  assert_false(report.unsealable)
  assert_eq(sealed_snapshot(journal).length(), 5)
}

///|
async test "seal ignores a dangling assistant dropped by compaction" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    {
      id: "k1",
      content: Compaction(
        summary="summary",
        first_kept_entry_id="u2",
        tokens_before=10,
        details=None,
        usage=None,
      ),
    },
    sealed_entry("u2", User(sealed_user("next"))),
    sealed_entry("a2", Assistant(sealed_assistant([], Some("done")))),
  ])
  let before = sealed_snapshot(journal)
  let report = @agent_session.seal_interrupted(journal)
  assert_true(report.calls.is_empty())
  assert_eq(sealed_snapshot(journal), before)
}

///|
async test "seal preserves a compaction boundary when its summary is omitted" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(sealed_assistant([sealed_call("c1", "bash")], None)),
    ),
    { id: "m1", content: Custom(custom_type="marker", data=None), },
    {
      id: "k1",
      content: Compaction(
        summary="summary",
        first_kept_entry_id="m1",
        tokens_before=10,
        details=None,
        usage=None,
      ),
    },
    { id: "e1", content: ContextEdit(target_id="k1"), },
  ])
  let before = sealed_snapshot(journal)
  let report = @agent_session.seal_interrupted(journal)
  assert_true(report.calls.is_empty())
  assert_false(report.unsealable)
  assert_eq(sealed_snapshot(journal), before)
}

///|
async test "a sealed journal hydrates into a provider-valid transcript" {
  let journal = sealed_journal([
    sealed_entry("u1", User(sealed_user("hi"))),
    sealed_entry(
      "a1",
      Assistant(
        sealed_assistant(
          [sealed_call("c1", "bash"), sealed_call("c2", "read")],
          None,
        ),
      ),
    ),
  ])
  ignore(@agent_session.seal_interrupted(journal))
  let session = @agent_session.AgentSession(StubLLM::{ }, journal~)
  let messages = session.messages()
  assert_eq(messages.length(), 4)
  guard messages[2] is @agent_loop.AgentMessage::ToolResult(first) else {
    fail("expected a tool result at index 2")
  }
  guard messages[3] is @agent_loop.AgentMessage::ToolResult(second) else {
    fail("expected a tool result at index 3")
  }
  assert_eq(first.tool_call_id, "c1")
  assert_eq(second.tool_call_id, "c2")
  assert_true(first.is_error)
  assert_true(second.is_error)
}
