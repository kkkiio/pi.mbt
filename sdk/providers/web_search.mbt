///|
/// Decode a hosted `web_search_call` item into its tool call. `kind ==
/// "read_link"` marks URL reading (`web_fetch`); everything else is search
/// activity (`web_search`). `arguments` is the item's `action` payload,
/// kept opaque.
///
/// - `item`: one `web_search_call` output item.
/// - Returns: the hosted call, or `None` when the item has no `id` to key
///   it by.
fn decode_hosted_call(item : Json) -> @agent_loop.ToolCall? {
  guard item is { "id": String(id), .. } else { return None }
  let kind = match item {
    { "kind": String(kind), .. } => kind
    _ => ""
  }
  let name = if kind == "read_link" { "web_fetch" } else { "web_search" }
  let arguments : Json = match item {
    { "action": action, .. } => action
    _ => Json::empty_object()
  }
  Some({ id, name, arguments, provider_executed: true, })
}

///|
/// The assistant-content block for a hosted item's outcome: the verbatim
/// done item, which same-provider history replay pushes back unchanged.
fn hosted_result_block(
  item : Json,
  call : @agent_loop.ToolCall,
) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::HostedToolResult({
    tool_call_id: call.id,
    tool_name: call.name,
    result: item,
  })
}

///|
/// The in-flight call block for a hosted item, keyed by the item id in its
/// signature for done-item reconciliation.
fn hosted_call_block(
  call : @agent_loop.ToolCall,
) -> @agent_loop.GenerationMessageContent {
  @agent_loop.GenerationMessageContent::ToolCall(call, signature={
    "type": "web_search_call",
    "id": call.id,
  })
}
