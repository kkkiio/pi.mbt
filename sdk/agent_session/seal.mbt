///|
using @agent_loop {type GenerationMessageContent}

///|
/// One tool call sealed by `seal_interrupted`.
pub(all) struct SealedCall {
  tool_call_id : String
  tool_name : String
}

///|
/// The outcome of sealing a journal tail left open by a crash.
pub(all) struct SealReport {
  /// Sealed calls in assistant content order; empty when the tail was
  /// already sealed or clean.
  calls : Array[SealedCall]
  /// `true` when projected messages follow the dangling assistant: the
  /// append-only parent chain cannot be reordered, so nothing was written.
  unsealable : Bool
}

///|
/// Seal a journal tail left open by a process crash: every client tool
/// call of the last projected assistant without a matching result gets
/// one synthesized error result, so the projected messages stay
/// well-formed for providers that reject an assistant tool call without
/// its result. Hosted calls are skipped: their results are provider-side
/// and never travel as client results. Entries the projection drops are
/// ignored, whether omitted by `ContextEdit` or cut by a `Compaction`
/// boundary, as if they were never written. A failed assistant
/// (`Aborted` or `Error`) is left alone: request building drops it, so
/// sealing its calls would orphan the results. A clean or already-sealed
/// tail returns an empty report without writing. When projected messages
/// follow the dangling assistant, returns `unsealable` without writing;
/// the caller decides how to surface that state. Never rewrites or
/// removes existing entries: sealing only appends.
pub async fn seal_interrupted(journal : &SessionJournal) -> SealReport {
  let entries = journal.get_entries().to_owned()
  let omitted : Set[String] = Set([])
  for entry in entries {
    if entry.content is ContextEdit(target_id~) {
      omitted.insert(target_id)
    }
  }
  let index_of : Map[String, Int32] = Map([])
  for i, entry in entries {
    index_of[entry.id] = i
  }
  let covered : Set[String] = Set([])
  let mut saw_user = false
  let mut floor : Int32? = None
  let mut candidate : @agent_loop.GenerationMessage? = None
  for i = entries.length() - 1; i >= 0; i = i - 1 {
    let entry = entries[i]
    if entry.content is Compaction(first_kept_entry_id~, ..) {
      if floor is None {
        floor = match index_of.get(first_kept_entry_id) {
          Some(f) => Some(f)
          None => Some(i)
        }
      }
      continue
    }
    if omitted.contains(entry.id) {
      continue
    }
    if floor is Some(f) && i < f {
      continue
    }
    match entry.content {
      Message(AgentMessage::ToolResult(result)) =>
        covered.insert(result.tool_call_id)
      Message(AgentMessage::User(_)) => saw_user = true
      Message(AgentMessage::Assistant(message)) => {
        candidate = Some(message)
        break
      }
      _ => ()
    }
  }
  guard candidate is Some(message) else {
    return { calls: [], unsealable: false, }
  }
  if message.stop_reason is @agent_loop.StopReason::Aborted ||
    message.stop_reason is @agent_loop.StopReason::Error {
    return { calls: [], unsealable: false, }
  }
  let pending : Array[@agent_loop.ToolCall] = message.content
    .filter_map(block => {
      match block {
        GenerationMessageContent::ToolCall(call, ..) if !call.provider_executed =>
          Some(call)
        _ => None
      }
    })
    .filter(call => !covered.contains(call.id))
  if pending.is_empty() {
    return { calls: [], unsealable: false, }
  }
  if saw_user {
    return { calls: [], unsealable: true, }
  }
  let seal_entries : Array[NewSessionEntry] = pending.map(call => {
    id: journal.generate_id(),
    content: Message(
      AgentMessage::ToolResult(@agent_loop.aborted_tool_result(call)),
    ),
  })
  ignore(journal.append(seal_entries))
  {
    calls: pending.map(call => { tool_call_id: call.id, tool_name: call.name, }),
    unsealable: false,
  }
}
