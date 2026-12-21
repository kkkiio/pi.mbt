///|
/// Mark a tool call completed and drop its content-index translations,
/// keeping the entry so end-of-turn reconciliation can tell streamed
/// completions from pairs the stream never announced.
fn AcpSession::complete_tool(self : AcpSession, id : String) -> Unit {
  match self.translation.tools.get(id) {
    Some(tool) => tool.completed = true
    None => ()
  }
  let stale : Array[Int32] = []
  for index, tool_id in self.translation.by_content {
    if tool_id == id {
      stale.push(index)
    }
  }
  for index in stale {
    self.translation.by_content.remove(index)
  }
}

///|
/// Announce a hosted call as an in-progress ACP tool call: the provider is
/// already executing it, so it skips the pending stage.
async fn AcpSession::on_hosted_execution_start(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  content_index : Int32,
  call : @agent_loop.ToolCall,
) -> Unit {
  let tool = self.find_or_create_tool(call.id, call.name)
  self.translation.by_content.set(content_index, call.id)
  if !tool.announced {
    tool.announced = true
    tool.last_emit_ms = @env.now()
    self.send_update(
      context,
      tool_call_update(
        call.id,
        title=@acp_v2.Patch::PatchSet(
          tool_title(call.name, Some(call.arguments)),
        ),
        kind=@acp_v2.Patch::PatchSet(tool_kind(call.name)),
        status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolInProgress),
        content=@acp_v2.Patch::PatchOmit,
        raw_input=@acp_v2.Patch::PatchSet(call.arguments),
        raw_output=@acp_v2.Patch::PatchOmit,
      ),
    )
  }
}

///|
/// Surface one transient hosted state (e.g. `searching`) as the tool call's
/// display content while it stays in progress.
async fn AcpSession::on_hosted_execution_update(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  content_index : Int32,
  state : Json,
) -> Unit {
  match self.translation.by_content.get(content_index) {
    Some(id) => {
      let text = match state {
        String(text) => text
        other => other.stringify()
      }
      self.send_update(
        context,
        tool_call_update(
          id,
          title=@acp_v2.Patch::PatchOmit,
          kind=@acp_v2.Patch::PatchOmit,
          status=@acp_v2.Patch::PatchSet(@acp_v2.ToolCallStatus::ToolInProgress),
          content=@acp_v2.Patch::PatchSet([text_block(text)]),
          raw_input=@acp_v2.Patch::PatchOmit,
          raw_output=@acp_v2.Patch::PatchOmit,
        ),
      )
    }
    None => ()
  }
}

///|
/// Complete a hosted call: the verbatim item becomes the raw output and a
/// failed item status marks the tool call failed.
async fn AcpSession::on_hosted_execution_end(
  self : AcpSession,
  context : @acp_v2.SessionContext,
  result : @agent_loop.HostedToolResult,
) -> Unit {
  let id = result.tool_call_id
  let failed = result.result is { "status": String("failed"), .. }
  self.send_update(
    context,
    tool_call_update(
      id,
      title=@acp_v2.Patch::PatchOmit,
      kind=@acp_v2.Patch::PatchOmit,
      status=@acp_v2.Patch::PatchSet(
        if failed {
          @acp_v2.ToolCallStatus::ToolFailed
        } else {
          @acp_v2.ToolCallStatus::ToolCompleted
        },
      ),
      content=@acp_v2.Patch::PatchOmit,
      raw_input=@acp_v2.Patch::PatchOmit,
      raw_output=@acp_v2.Patch::PatchSet(result.result),
    ),
  )
  self.complete_tool(id)
}
