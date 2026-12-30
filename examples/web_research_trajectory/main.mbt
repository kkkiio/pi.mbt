///|
let default_prompt =
  #|Compare recent developments in MoonBit and Go across language features, standard libraries, and toolchains, using official sources and linking to the original publications.

///|
async fn trace(event : @agent_session.AgentSessionEvent) -> Unit {
  let line = match event {
    Loop(MessageUpdate(HostedToolExecutionStart(tool_call~, ..))) =>
      "[\{tool_call.id}] \{tool_call.name} \{tool_call.arguments.stringify()}"
    Loop(
      MessageUpdate(HostedToolExecutionUpdate(content_index~, state~, partial~)),
    ) =>
      match partial.content.get(content_index) {
        Some(ToolCall(call, ..)) => "[\{call.id}] \{state.stringify()}"
        _ => return
      }
    Loop(MessageUpdate(HostedToolExecutionEnd(result~, ..))) =>
      "[\{result.tool_call_id}] \{result.tool_name} ended"
    Loop(MessageEnd(Assistant({ usage: Some(usage), .. }))) =>
      "tokens: \{usage.total_tokens}"
    AutoRetryStart(attempt~, error_message~, ..) =>
      "retry \{attempt}: \{error_message}"
    _ => return
  }
  @stdio.stderr.write(@utf8.encode(line + "\n")) catch {
    _ => ()
  }
}

///|
async fn main {
  guard @env.get_env_var("DEEPSEEK_API_KEY") is Some(api_key) &&
    !api_key.is_empty() else {
    fail("Set DEEPSEEK_API_KEY before running this example")
  }
  let prompt = match @env.args() {
    [_, first, .. rest] => [first, ..rest].join(" ")
    _ => default_prompt
  }
  let llm = @providers.DeepSeekProvider(api_key~).new_llm(
    "deepseek-v4-flash",
    thinking="low",
  )
  let now = @env.now()
  let today = @agent_session.format_journal_timestamp(now)[:10]
  let session = @agent_session.AgentSession(
    llm,
    system_prompt_contributes=[_ => "Today is \{today} (UTC)."],
    hosted_tools=[WebSearch, WebFetch],
  )
  session.subscribe(trace)
  session.prompt([
    {
      content: [@agent_loop.InputMessageContent::Text(prompt)],
      timestamp: now,
    },
  ])
  let messages = session.messages()
  if messages.last()
    is Some(Assistant({ stop_reason: Error | Aborted, error_message, .. })) {
    fail(error_message.unwrap_or("DeepSeek request failed"))
  }
  println(
    @trajectory_snapshot.Snapshot::new(
      messages~,
      system_prompt=session.system_prompt(),
      hosted_tools=session.hosted_tools(),
    ).to_yaml(),
  )
}
