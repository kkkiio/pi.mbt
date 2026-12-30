///|
/// A user message with the timestamp these tests pin.
fn user_message(text : String) -> @agent_loop.UserMessage {
  {
    content: [@agent_loop.InputMessageContent::Text(text)],
    timestamp: 1786903823973,
  }
}

///|
/// Records the messages each generation call sees, so a test can assert what a
/// resumed session hydrated into the prompt. (`FauxLLM` ignores the context.)
struct ContextCapturingLLM {
  seen : Array[@agent_loop.AgentMessage]
}

///|
impl @agent_loop.LLM for ContextCapturingLLM with fn generate(
  self : ContextCapturingLLM,
  ctx : @agent_loop.Context,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  self.seen.clear()
  for message in ctx.messages {
    self.seen.push(message)
  }
  let message = @faux.faux_message([@faux.faux_text("resumed reply")])
  sink(@agent_loop.GenerationEvent::Start(partial=message))
  message
}

///|
/// A real turn — driven by the scripted `faux` provider, so no network call and
/// no credentials — writes exactly one session file, and that file only appears
/// once the turn has produced an assistant message. This is the contract behind
/// "sessions persist by default, but a turn that never completed leaves nothing
/// behind".
async test "a session turn persists exactly one journal file" {
  let dir = @xfs.create_temp_dir("pim-session-persist-")
  let path = "\{dir}/s1.jsonl"
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([@faux.faux_message([@faux.faux_text("hi")])])
  let file = @session_files.create(path, cwd=dir)
  let journal = file as &@agent_session.SessionJournal
  let session = @coding_agent.new_coding_session(llm, cwd=dir, journal~)
  // Nothing has been said yet: the file must not exist.
  assert_false(@xfs.path_exists(path))
  session.prompt([user_message("hello")])
  file.close()
  assert_true(@xfs.path_exists(path))
  assert_eq(@session_files.list(dir), ["s1"])
  let roles = @session_files.read(path).map(entry => {
    match entry.content {
      Message(User(_)) => "user"
      Message(Assistant(_)) => "assistant"
      _ => "other"
    }
  })
  assert_eq(roles, ["user", "assistant"])
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}

///|
/// Resuming an existing journal hydrates its messages into the next prompt and
/// keeps a single header — the contract `-c` / `/resume` rely on.
async test "a resumed session hydrates its journal into the next prompt" {
  let dir = @xfs.create_temp_dir("pim-session-resume-")
  let path = "\{dir}/s1.jsonl"
  let first = @faux.FauxLLM::FauxLLM()
  first.set_responses([@faux.faux_message([@faux.faux_text("first reply")])])
  let file = @session_files.create(path, cwd=dir)
  let journal = file as &@agent_session.SessionJournal
  let session = @coding_agent.new_coding_session(first, cwd=dir, journal~)
  session.prompt([user_message("hello")])
  file.close()

  let second = ContextCapturingLLM::{ seen: [], }
  let resumed_file = @session_files.open(path)
  let resumed_journal = resumed_file as &@agent_session.SessionJournal
  let resumed = @coding_agent.new_coding_session(
    second,
    cwd=dir,
    journal=resumed_journal,
  )
  resumed.prompt([user_message("and now?")])
  resumed_file.close()

  // 上一轮的两条消息已经在水合后的上下文里,新提问追加在后面。
  let roles = second.seen.map(message => {
    match message {
      User(_) => "user"
      Assistant(_) => "assistant"
      ToolResult(_) => "tool"
    }
  })
  assert_eq(roles, ["user", "assistant", "user"])
  let headers = @xfs.read_text_file(path)
    .split("\n")
    .to_array()
    .filter(line => {
      let json = Some(@json.parse(line.to_owned())) catch { _ => None }
      json is Some({ "type": "session", .. })
    })
    .length()
  assert_eq(headers, 1)
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}

///|
/// Independently authored pi v3 entries exercise string user content,
/// metadata in the parent chain, compaction, and append after a branch.
async test "resuming a pi v3 journal reconstructs compacted branch context" {
  let dir = @xfs.create_temp_dir("pim-pi-v3-resume-")
  let path = "\{dir}/s1.jsonl"
  let fixture =
    #|{"type":"session","version":3,"id":"pi-session","timestamp":"2024-02-29T23:59:59.999Z","cwd":"/tmp"}
    #|{"type":"message","id":"root","parentId":null,"timestamp":"2024-02-29T23:59:59.999Z","message":{"role":"user","content":"summarized","timestamp":1}}
    #|{"type":"thinking_level_change","id":"level","parentId":"root","timestamp":"2024-03-01T00:00:00.000Z","thinkingLevel":"high"}
    #|{"type":"message","id":"kept","parentId":"level","timestamp":"2024-03-01T00:00:00.001Z","message":{"role":"user","content":[{"type":"text","text":"kept turn"}],"timestamp":2}}
    #|{"type":"compaction","id":"compact","parentId":"kept","timestamp":"2024-03-01T00:00:00.002Z","summary":"earlier greeting","firstKeptEntryId":"kept","tokensBefore":4096,"details":{"readFiles":["a.mbt"]}}
    #|{"type":"message","id":"abandoned","parentId":"compact","timestamp":"2024-03-01T00:00:00.003Z","message":{"role":"user","content":"abandoned branch","timestamp":3}}
    #|{"type":"message","id":"active","parentId":"compact","timestamp":"2024-03-01T00:00:00.004Z","message":{"role":"user","content":"active branch","timestamp":4}}
    #|
  @xfs.write_bytes_file(path, @utf8.encode(fixture))
  let entries = @jsonl.active_entries(@session_files.read(path)[:])
  assert_eq(entries[0].timestamp, 1709251199999)
  assert_eq(entries[1].timestamp, 1709251200000)
  json_inspect(entries, content=[
    {
      "id": "root",
      "parentId": null,
      "timestamp": "2024-02-29T23:59:59.999Z",
      "type": "message",
      "message": {
        "role": "user",
        "content": [{ "type": "text", "text": "summarized" }],
        "timestamp": 1,
      },
    },
    {
      "id": "level",
      "parentId": "root",
      "timestamp": "2024-03-01T00:00:00.000Z",
      "type": "thinking_level_change",
      "thinkingLevel": "high",
    },
    {
      "id": "kept",
      "parentId": "level",
      "timestamp": "2024-03-01T00:00:00.001Z",
      "type": "message",
      "message": {
        "role": "user",
        "content": [{ "type": "text", "text": "kept turn" }],
        "timestamp": 2,
      },
    },
    {
      "id": "compact",
      "parentId": "kept",
      "timestamp": "2024-03-01T00:00:00.002Z",
      "type": "compaction",
      "summary": "earlier greeting",
      "firstKeptEntryId": "kept",
      "tokensBefore": 4096,
      "details": { "readFiles": ["a.mbt"] },
    },
    {
      "id": "active",
      "parentId": "compact",
      "timestamp": "2024-03-01T00:00:00.004Z",
      "type": "message",
      "message": {
        "role": "user",
        "content": [{ "type": "text", "text": "active branch" }],
        "timestamp": 4,
      },
    },
  ])
  let llm = ContextCapturingLLM::{ seen: [], }
  let file = @session_files.open(path)
  let journal = file as &@agent_session.SessionJournal
  let session = @coding_agent.new_coding_session(llm, cwd=dir, journal~)
  session.prompt([user_message("next turn")])
  file.close()
  let texts = llm.seen.map(message => {
    match message {
      User(user) =>
        user.content
        .map(content => {
          match content {
            Text(text) => text
            _ => "<non-text>"
          }
        })
        .join("")
      _ => "<non-user>"
    }
  })
  json_inspect(texts, content=[
    "The conversation history before this point was compacted into the following summary:\n\n<summary>\nearlier greeting\n</summary>",
    "kept turn", "active branch", "next turn",
  ])
  let all = @session_files.read(path)
  assert_eq(all.length(), 8)
  assert_eq(all[6].parent_id, Some("active"))
  assert_eq(all[7].parent_id, Some(all[6].id))
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}

///|
/// Tool metadata must survive execution, JSONL serialization, decoding, and
/// hydration into the next generation call.
async test "tool details and usage survive journal resume" {
  let dir = @xfs.create_temp_dir("pim-tool-journal-")
  let path = "\{dir}/s1.jsonl"
  let usage : @agent_loop.Usage = {
    input: 11,
    output: 7,
    cache_read: 3,
    cache_write: 2,
    cache_write_1h: Some(1),
    reasoning: Some(0),
    total_tokens: 23,
    cost: { input: 0, output: 0, cache_read: 0, cache_write: 0, total: 0, },
  }
  let details : Json = { "files": ["a.mbt"], "truncated": false }
  let registry = @tools.ToolRegistry()
  registry.register_tool({
    name: "probe",
    label: "probe",
    prompt_guidelines: [],
    description: "metadata probe",
    parameters: {},
    output_schema: None,
    exposure: @tools.ToolExposure::Direct,
    constrained_sampling: @agent_loop.ConstrainedSampling::JsonSchema(
      strict=true,
    ),
    execution_mode: @agent_loop.ToolExecutionMode::Parallel,
    execute: (_, _, _) => {
      content: [Text("tool output")],
      details,
      structured_content: None,
      usage: Some(usage),
      is_error: false,
    },
  })
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([
    @faux.faux_message(
      [@faux.faux_tool_call("probe", {}, id="call-metadata")],
      stop_reason=@agent_loop.StopReason::ToolUse,
    ),
  ])
  let file = @xfs.open_lazy_file(path)
  let journal = @jsonl.JsonlSessionJournal::JsonlSessionJournal(
    file,
    now=() => 1709251200000,
    cwd="/tmp",
  )
  let session = @agent_session.AgentSession(
    llm,
    journal~,
    tool_registry=registry,
    active_tools=["probe"],
  )
  session.prompt([user_message("run probe")])
  file.close()
  let entries = @jsonl.active_entries(@session_files.read(path)[:])
  let result = match entries[2].content {
    Message(ToolResult(result)) => result
    _ => fail("expected tool result in journal")
  }
  assert_eq(result.details, Some(details))
  assert_eq(result.usage.map(usage => usage.to_json()), Some(usage.to_json()))
  // Tool timestamps are runtime-assigned; snapshot all other message fields.
  json_inspect(
    @agent_loop.AgentMessage::ToolResult({ ..result, timestamp: 9, }),
    content={
      "role": "toolResult",
      "toolCallId": "call-metadata",
      "toolName": "probe",
      "content": [{ "type": "text", "text": "tool output" }],
      "isError": false,
      "timestamp": 9,
      "details": { "files": ["a.mbt"], "truncated": false },
      "usage": {
        "input": 11,
        "output": 7,
        "cacheRead": 3,
        "cacheWrite": 2,
        "totalTokens": 23,
        "cost": {
          "input": 0,
          "output": 0,
          "cacheRead": 0,
          "cacheWrite": 0,
          "total": 0,
        },
        "cacheWrite1h": 1,
        "reasoning": 0,
      },
    },
  )
  let second = ContextCapturingLLM::{ seen: [], }
  let resumed_file = @session_files.open(path)
  let resumed_journal = resumed_file as &@agent_session.SessionJournal
  let resumed = @coding_agent.new_coding_session(
    second,
    cwd=dir,
    journal=resumed_journal,
  )
  resumed.prompt([user_message("continue")])
  resumed_file.close()
  guard second.seen[2] is ToolResult(restored) else {
    fail("expected hydrated tool result")
  }
  assert_eq(restored.details, Some(details))
  assert_eq(restored.usage.map(usage => usage.to_json()), Some(usage.to_json()))
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}

///|
/// Journals written before hosted tools were removed can still hold a
/// `hostedToolCall` block. Dropping that block keeps the session resumable
/// instead of failing the whole file on an assistant-content type this version
/// no longer has.
async test "resuming a journal with a legacy hosted tool call" {
  let dir = @xfs.create_temp_dir("pim-legacy-hosted-")
  let path = "\{dir}/s1.jsonl"
  let fixture =
    #|{"type":"session","version":3,"id":"legacy","timestamp":"2024-02-29T23:59:59.999Z","cwd":"/tmp"}
    #|{"type":"message","id":"u1","parentId":null,"timestamp":"2024-02-29T23:59:59.999Z","message":{"role":"user","content":"search for it","timestamp":1}}
    #|{"type":"message","id":"a1","parentId":"u1","timestamp":"2024-03-01T00:00:00.001Z","message":{"role":"assistant","content":[{"type":"text","text":"found it"},{"type":"hostedToolCall","tool":"web_search","signature":{"id":"ws_1"}}],"api":"openai-responses","provider":"openai","model":"gpt","stopReason":"stop","timestamp":2}}
    #|
  @xfs.write_bytes_file(path, @utf8.encode(fixture))
  let entries = @jsonl.active_entries(@session_files.read(path)[:])
  assert_eq(entries.length(), 2)
  guard entries[1].content is Message(Assistant(message)) else {
    fail("expected the assistant message to decode")
  }
  assert_eq(message.content.length(), 1)
  guard message.content[0] is Text(text, ..) else {
    fail("expected the legacy block to be dropped, keeping the text block")
  }
  assert_eq(text, "found it")
}

///|
/// A legacy `hostedToolCall` entry carrying a full item signature converts
/// to the mixed-parts shape on load: a hosted call followed by its result.
async test "resuming a journal converts a legacy hosted tool call with a full item" {
  let dir = @xfs.create_temp_dir("pim-legacy-hosted-item-")
  let path = "\{dir}/s1.jsonl"
  let fixture =
    #|{"type":"session","version":3,"id":"legacy","timestamp":"2024-02-29T23:59:59.999Z","cwd":"/tmp"}
    #|{"type":"message","id":"u1","parentId":null,"timestamp":"2024-02-29T23:59:59.999Z","message":{"role":"user","content":"search for it","timestamp":1}}
    #|{"type":"message","id":"a1","parentId":"u1","timestamp":"2024-03-01T00:00:00.001Z","message":{"role":"assistant","content":[{"type":"text","text":"checking"},{"type":"hostedToolCall","tool":"web_search","call":{"WebSearch":{"id":"ws_1","status":"completed"}},"signature":{"type":"web_search_call","id":"ws_1","status":"completed","kind":"deep_search","action":{"type":"search","queries":["MoonBit"]}}}],"api":"openai-responses","provider":"openai","model":"gpt","stopReason":"stop","timestamp":2}}
    #|
  @xfs.write_bytes_file(path, @utf8.encode(fixture))
  let entries = @jsonl.active_entries(@session_files.read(path)[:])
  assert_eq(entries.length(), 2)
  guard entries[1].content
    is Message(
      Assistant(
        {
          content: [
            Text("checking", ..),
            ToolCall(
              {
                id: "ws_1",
                name: "web_search",
                arguments: { "type": "search", "queries": ["MoonBit"], .. },
                provider_executed: true,
              },
              signature=Null,
            ),
            HostedToolResult(
              {
                tool_call_id: "ws_1",
                tool_name: "web_search",
                result: { "type": "web_search_call", "id": "ws_1", .. },
              },
            ),
          ],
          ..
        },
      ),
    ) else {
    fail("expected the legacy entry to convert to call plus result blocks")
  }
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}

///|
async test "hosted search survives journal round trip without executing a local tool" {
  let dir = @xfs.create_temp_dir("pim-hosted-search-")
  let path = "\{dir}/search.jsonl"
  let file = @session_files.create(path, cwd=dir)
  let journal = file as &@agent_session.SessionJournal
  let call : @agent_loop.GenerationMessageContent = @faux.faux_hosted_call(
    "web_search",
    { "type": "search", "queries": ["MoonBit"] },
    "ws_saved",
  )
  let result : @agent_loop.GenerationMessageContent = @faux.faux_hosted_result(
    "ws_saved",
    "web_search",
    {
      "type": "web_search_call",
      "id": "ws_saved",
      "status": "completed",
      "action": { "type": "search", "queries": ["MoonBit"] },
      "sources": [
        {
          "url": "https://www.moonbitlang.com/",
          "title": "MoonBit",
          "snippet": "A programming language",
        },
      ],
    },
  )
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([
    @faux.faux_message([call, result, @faux.faux_text("found it")]),
  ])
  let session = @coding_agent.new_coding_session(llm, cwd=dir, journal~, hosted_tools=[
    WebSearch,
  ])
  session.prompt([user_message("find MoonBit")])
  file.close()
  let entries = @jsonl.active_entries(@session_files.read(path)[:])
  assert_eq(entries.length(), 2)
  guard entries[1].content
    is Message(
      Assistant(
        { content: [restored_call, restored_result, Text("found it", ..)], .. },
      ),
    ) else {
    fail("expected only the user and assistant messages")
  }
  assert_eq(restored_call.to_json(), call.to_json())
  assert_eq(restored_result.to_json(), result.to_json())
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}

///|
async test "hosted web fetch survives journal round trip with its page signature" {
  let dir = @xfs.create_temp_dir("pim-hosted-fetch-")
  let path = "\{dir}/fetch.jsonl"
  let file = @session_files.create(path, cwd=dir)
  let journal = file as &@agent_session.SessionJournal
  let call : @agent_loop.GenerationMessageContent = @faux.faux_hosted_call(
    "web_fetch",
    { "type": "open_page", "url": "https://example.com" },
    "srvtoolu_rl_saved",
  )
  let result : @agent_loop.GenerationMessageContent = @faux.faux_hosted_result(
    "srvtoolu_rl_saved",
    "web_fetch",
    {
      "type": "web_search_call",
      "id": "srvtoolu_rl_saved",
      "status": "completed",
      "kind": "read_link",
      "action": { "type": "open_page", "url": "https://example.com" },
      "page": {
        "url": "https://example.com",
        "title": "Example Domain",
        "published_at": null,
      },
      "signature": "encrypted-page",
    },
  )
  let llm = @faux.FauxLLM::FauxLLM()
  llm.set_responses([
    @faux.faux_message([call, result, @faux.faux_text("read it")]),
  ])
  let session = @coding_agent.new_coding_session(llm, cwd=dir, journal~, hosted_tools=[
    WebFetch,
  ])
  session.prompt([user_message("read https://example.com")])
  file.close()
  let entries = @jsonl.active_entries(@session_files.read(path)[:])
  assert_eq(entries.length(), 2)
  guard entries[1].content
    is Message(
      Assistant(
        { content: [restored_call, restored_result, Text("read it", ..)], .. },
      ),
    ) else {
    fail("expected only the user and assistant messages")
  }
  assert_eq(restored_call.to_json(), call.to_json())
  assert_eq(restored_result.to_json(), result.to_json())
  @xfs.remove_file(path)
  @xfs.remove_dir(dir)
}

///|
impl @agent_loop.LLM for ContextCapturingLLM with fn model_info(_) {
  @agent_loop.ModelInfo::ModelInfo()
}
