///|
/// One generated turn: the tool names its assistant calls, in call order.
/// Entry ids are derived from indices so the builder and the expectation
/// model stay in sync: turn t is "u<t>" / "a<t>" / "f<t>", call j of turn
/// t is "t<t>c<j>", its result "r<t>c<j>".
struct GenTurn {
  names : Array[String]
  final_text : Bool
  /// The assistant aborts mid-stream: `Aborted` stop reason, calls kept,
  /// nothing executed, no closing text. Request building drops it, so
  /// sealing must leave its calls alone whatever the crash position.
  failed : Bool
}

///|
/// A generated session: turns plus the fault shape a crash can leave.
/// `crash_sel` cuts the last turn's post-user entries ([assistant,
/// results..., final text]) at that position; `None` keeps everything.
/// `re_prompt` appends one more user prompt after the cut, the shape a
/// host produces when it resubmits after a crash.
struct GenScript {
  turns : Array[GenTurn]
  compaction : Array[Bool]
  /// Emit an older compaction entry just before the newest one; the
  /// projection replaces it, so the model is unchanged.
  stale_compaction : Array[Bool]
  noise : Array[Bool]
  crash_sel : Int32?
  re_prompt : Bool
}

///|
/// The effective cut position in the last turn's post-user entries,
/// clamped to the entries that exist; `None` when nothing is cut.
fn gen_cut(script : GenScript) -> Int32? {
  guard script.crash_sel is Some(sel) else { return None }
  let last = script.turns[script.turns.length() - 1]
  let total = if last.failed {
    1
  } else {
    1 + last.names.length() + (if last.final_text { 1 } else { 0 })
  }
  if sel >= total {
    None
  } else {
    Some(sel)
  }
}

///|
/// The call ids `@agent_session.seal_interrupted` must seal, from the script alone.
fn gen_expected_sealed(script : GenScript) -> Array[String] {
  let last = script.turns[script.turns.length() - 1]
  if last.failed {
    return []
  }
  match gen_cut(script) {
    None => []
    Some(k) => {
      let t = script.turns.length() - 1
      let n = script.turns[t].names.length()
      if k <= 0 || k > n {
        []
      } else {
        let ids : Array[String] = []
        for j = k - 1; j < n; j = j + 1 {
          ids.push("t\{t}c\{j}")
        }
        ids
      }
    }
  }
}

///|
fn gen_expected_unsealable(script : GenScript) -> Bool {
  !gen_expected_sealed(script).is_empty() && script.re_prompt
}

///|
async fn gen_build_journal(
  script : GenScript,
) -> @agent_session.InMemorySessionJournal {
  let journal = @agent_session.InMemorySessionJournal(now=() => 1)
  let entries : Array[@agent_session.NewSessionEntry] = []
  let turn_count = script.turns.length()
  for t = 0; t < turn_count; t = t + 1 {
    let turn = script.turns[t]
    if script.compaction[t] {
      if script.stale_compaction[t] {
        entries.push({
          id: "j\{t}",
          content: Compaction(
            summary="stale \{t}",
            first_kept_entry_id="u\{t}",
            tokens_before=10,
            details=None,
            usage=None,
          ),
        })
      }
      entries.push({
        id: "k\{t}",
        content: Compaction(
          summary="summary \{t}",
          first_kept_entry_id="u\{t}",
          tokens_before=10,
          details=None,
          usage=None,
        ),
      })
    }
    entries.push({
      id: "u\{t}",
      content: Message(
        User({
          content: [@agent_loop.InputMessageContent::Text("prompt \{t}")],
          timestamp: 1,
        }),
      ),
    })
    let calls : Array[@agent_loop.ToolCall] = []
    for j = 0; j < turn.names.length(); j = j + 1 {
      calls.push({
        id: "t\{t}c\{j}",
        name: turn.names[j],
        arguments: Json(true),
        provider_executed: false,
      })
    }
    let stop_reason = if turn.failed {
      @agent_loop.StopReason::Aborted
    } else {
      @agent_loop.StopReason::ToolUse
    }
    let post : Array[@agent_session.NewSessionEntry] = [
      {
        id: "a\{t}",
        content: Message(
          Assistant({
            content: calls.map(c => {
              @agent_loop.GenerationMessageContent::ToolCall(c, signature={
                "type": "tool_call",
              })
            }),
            api: "test",
            provider: "test",
            model: "test",
            stop_reason,
            error_message: None,
            usage: None,
            timestamp: 1,
          }),
        ),
      },
    ]
    for j = 0; j < turn.names.length() && !turn.failed; j = j + 1 {
      post.push({
        id: "r\{t}c\{j}",
        content: Message(
          ToolResult({
            tool_call_id: "t\{t}c\{j}",
            tool_name: turn.names[j],
            content: [@agent_loop.InputMessageContent::Text("ok")],
            details: None,
            usage: None,
            is_error: false,
            timestamp: 1,
          }),
        ),
      })
    }
    if turn.final_text && !turn.failed {
      post.push({
        id: "f\{t}",
        content: Message(
          Assistant({
            content: [
              @agent_loop.GenerationMessageContent::Text("done \{t}", signature={
                "type": "message",
              }),
            ],
            api: "test",
            provider: "test",
            model: "test",
            stop_reason: @agent_loop.StopReason::Stop,
            error_message: None,
            usage: None,
            timestamp: 1,
          }),
        ),
      })
    }
    let keep : Int32 = if t == turn_count - 1 {
      match gen_cut(script) {
        Some(k) => k
        None => post.length()
      }
    } else {
      post.length()
    }
    for i = 0; i < keep; i = i + 1 {
      entries.push(post[i])
    }
    if script.noise[t] {
      entries.push({
        id: "n\{t}",
        content: Custom(custom_type="marker", data=None),
      })
    }
  }
  if script.re_prompt {
    entries.push({
      id: "x",
      content: Message(
        User({
          content: [@agent_loop.InputMessageContent::Text("again")],
          timestamp: 1,
        }),
      ),
    })
  }
  ignore(journal.append(entries))
  journal
}

///|
/// Every client tool call of any kept assistant is covered by the tool
/// results that immediately follow it, before any other message kind:
/// the shape providers accept. Failed assistants (`Aborted` or `Error`)
/// are dropped by request building, so their calls need no results.
fn gen_well_formed(messages : Array[@agent_loop.AgentMessage]) -> Bool {
  let mut i = 0
  while i < messages.length() {
    guard messages[i] is Assistant(message) else {
      i = i + 1
      continue
    }
    if message.stop_reason is @agent_loop.StopReason::Aborted ||
      message.stop_reason is @agent_loop.StopReason::Error {
      i = i + 1
      continue
    }
    let expected : Array[String] = message.content.filter_map(block => {
      match block {
        @agent_loop.GenerationMessageContent::ToolCall(call, ..) if !call.provider_executed =>
          Some(call.id)
        _ => None
      }
    })
    i = i + 1
    let seen : Array[String] = []
    while i < messages.length() && messages[i] is ToolResult(result) {
      seen.push(result.tool_call_id)
      i = i + 1
    }
    if seen.length() != expected.length() {
      return false
    }
    for id in expected {
      if !seen.contains(id) {
        return false
      }
    }
  }
  true
}

///|
/// Every stored entry survives a to_json/from_json round trip unchanged.
fn gen_roundtrip_ok(journal : &@agent_session.SessionJournal) -> Bool {
  for entry in journal.get_entries() {
    let json = entry.to_json()
    let parsed : @agent_session.SessionEntry = @json.from_json(json) catch {
      _ => return false
    }
    if parsed.to_json().stringify() != json.stringify() {
      return false
    }
  }
  true
}

///|
/// Run one script through `@agent_session.seal_interrupted` and check the report against
/// the model, then idempotence, prefix preservation, transcript shape and
/// the JSON round trip. Returns the failure description, `None` on pass.
async fn gen_check(script : GenScript) -> String? {
  let journal = gen_build_journal(script)
  let before = sealed_snapshot(journal)
  let expected = gen_expected_sealed(script)
  let expected_unsealable = gen_expected_unsealable(script)
  let report = @agent_session.seal_interrupted(journal)
  let sealed_ids = report.calls.map(c => c.tool_call_id)
  if report.unsealable != expected_unsealable {
    return Some(
      "unsealable \{report.unsealable} expected \{expected_unsealable}",
    )
  }
  if report.unsealable {
    if !sealed_ids.is_empty() {
      return Some("an unsealable report still sealed calls")
    }
    if sealed_snapshot(journal) != before {
      return Some("an unsealable report still wrote entries")
    }
    return None
  }
  if sealed_ids.join(",") != expected.join(",") {
    return Some(
      "sealed [\{sealed_ids.join(",")}] expected [\{expected.join(",")}]",
    )
  }
  let again = @agent_session.seal_interrupted(journal)
  if !again.calls.is_empty() || again.unsealable {
    return Some("the second seal was not a no-op")
  }
  let after = sealed_snapshot(journal)
  if after.length() != before.length() + expected.length() {
    return Some(
      "entry count \{after.length()} after seal, expected \{before.length() + expected.length()}",
    )
  }
  for i = 0; i < before.length(); i = i + 1 {
    if after[i] != before[i] {
      return Some("seal rewrote the prefix entry at \{i}")
    }
  }
  let session = @agent_session.AgentSession(StubLLM::{ }, journal~)
  if !gen_well_formed(session.messages().to_owned()) {
    return Some("the hydrated transcript is not provider-valid")
  }
  if !gen_roundtrip_ok(journal) {
    return Some("an entry failed the JSON round trip")
  }
  None
}

///|
fn gen_shrink_candidates(script : GenScript) -> Array[GenScript] {
  let out : Array[GenScript] = []
  let last = script.turns[script.turns.length() - 1]
  if !last.names.is_empty() {
    let names = last.names.copy()
    ignore(names.pop())
    let turns = script.turns.copy()
    turns[turns.length() - 1] = GenTurn::{
      names,
      final_text: last.final_text,
      failed: last.failed,
    }
    out.push({ ..script, turns, })
  }
  if last.final_text {
    let turns = script.turns.copy()
    turns[turns.length() - 1] = GenTurn::{ ..last, final_text: false, }
    out.push({ ..script, turns, })
  }
  if last.failed {
    let turns = script.turns.copy()
    turns[turns.length() - 1] = GenTurn::{ ..last, failed: false, }
    out.push({ ..script, turns, })
  }
  if script.turns.length() > 1 {
    let turns : Array[GenTurn] = []
    for i = 1; i < script.turns.length(); i = i + 1 {
      turns.push(script.turns[i])
    }
    let compaction : Array[Bool] = []
    let stale_compaction : Array[Bool] = []
    let noise : Array[Bool] = []
    for i = 1; i < script.turns.length(); i = i + 1 {
      compaction.push(script.compaction[i])
      stale_compaction.push(script.stale_compaction[i])
      noise.push(script.noise[i])
    }
    out.push({ ..script, turns, compaction, stale_compaction, noise, })
  }
  if script.crash_sel is Some(_) {
    out.push({ ..script, crash_sel: None, })
  }
  if script.re_prompt {
    out.push({ ..script, re_prompt: false, })
  }
  if script.compaction.contains(true) {
    out.push({ ..script, compaction: script.compaction.map(_ => false), })
  }
  if script.stale_compaction.contains(true) {
    out.push({
      ..script,
      stale_compaction: script.stale_compaction.map(_ => false),
    })
  }
  if script.noise.contains(true) {
    out.push({ ..script, noise: script.noise.map(_ => false), })
  }
  if script.crash_sel is Some(sel) && sel > 0 {
    out.push({ ..script, crash_sel: Some(sel - 1), })
  }
  out
}

///|
/// Greedily shrink a failing script: keep the first candidate that still
/// fails, repeat until no candidate fails.
async fn gen_shrink(script : GenScript) -> GenScript {
  let mut current = script
  for round = 0; round < 60; round = round + 1 {
    let mut progressed = false
    for candidate in gen_shrink_candidates(current) {
      let outcome = gen_check(candidate)
      if outcome is Some(_) {
        current = candidate
        progressed = true
        break
      }
    }
    if !progressed {
      break
    }
  }
  current
}

///|
fn gen_repr(script : GenScript) -> String {
  let parts : Array[String] = []
  for t, turn in script.turns {
    parts.push(
      "turn\{t}(calls=\{turn.names.join(",")},final=\{turn.final_text},failed=\{turn.failed},compact=\{script.compaction[t]},stale=\{script.stale_compaction[t]},noise=\{script.noise[t]})",
    )
  }
  let crash = match script.crash_sel {
    Some(sel) => sel.to_string()
    None => "none"
  }
  "turns[\{parts.join("; ")}] crash=\{crash} re_prompt=\{script.re_prompt}"
}

///|
async test "seal property: crash-cut journals seal to provider-valid tails" {
  let gen_name : @quickcheck.Generator[String] = @quickcheck.elements([
    "bash", "read", "edit", "grep",
  ])
  let gen_bool : @quickcheck.Generator[Bool] = @quickcheck.elements([
    true, false,
  ])
  let gen_names : @quickcheck.Generator[Array[String]] = @quickcheck.int_range(
    0,
    4,
    inclusive=true,
  ).flat_map(count => gen_name.array_with_size(count))
  let gen_cut : @quickcheck.Generator[Int32?] = @quickcheck.one_of([
    @quickcheck.pure(None),
    @quickcheck.int_range(0, 8, inclusive=true).map(sel => Some(sel)),
  ])
  let gen_turn : @quickcheck.Generator[GenTurn] = gen_names.flat_map(names => {
    gen_bool.flat_map(final_text => {
      gen_bool.map(failed => GenTurn::{ names, final_text, failed, })
    })
  })
  let gen_script : @quickcheck.Generator[GenScript] = @quickcheck.int_range(
    1,
    4,
    inclusive=true,
  ).flat_map(count => {
    gen_turn
    .array_with_size(count)
    .flat_map(turns => {
      gen_bool
      .array_with_size(count)
      .flat_map(compaction => {
        gen_bool
        .array_with_size(count)
        .flat_map(stale_compaction => {
          gen_bool
          .array_with_size(count)
          .flat_map(noise => {
            gen_cut.flat_map(crash_sel => {
              gen_bool.map(re_prompt => {
                turns,
                compaction,
                stale_compaction,
                noise,
                crash_sel,
                re_prompt,
              })
            })
          })
        })
      })
    })
  })
  for seed = 1; seed <= 300; seed = seed + 1 {
    let state = @splitmix.RandomState(seed=seed.to_uint64())
    let size : Int32 = 4 + seed % 8
    let script = @quickcheck.Generator::run(gen_script, size, state)
    let outcome = gen_check(script)
    if outcome is Some(reason) {
      let shrunk = gen_shrink(script)
      let shrunk_outcome = gen_check(shrunk)
      guard shrunk_outcome is Some(shrunk_reason) else {
        fail(
          "seed=\{seed} passed after shrinking; original reason: \{reason}; script: \{gen_repr(script)}",
        )
      }
      fail("seed=\{seed} reason=\{shrunk_reason} script=\{gen_repr(shrunk)}")
    }
  }
}
