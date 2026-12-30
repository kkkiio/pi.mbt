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
priv struct Options {
  provider : String
  model : String
  thinking : String
  hosted_tools : Array[String]
  prompt : String
}

///|
fn flag_value(
  args : Array[String],
  index : Int32,
  name : String,
) -> String? raise {
  let arg = args[index]
  if arg == name {
    if index + 1 < args.length() {
      Some(args[index + 1])
    } else {
      fail("Missing value for \{name}")
    }
  } else if arg.has_prefix(name + "=") {
    Some(arg[name.length() + 1:].to_owned())
  } else {
    None
  }
}

///|
fn parse_options(args : Array[String]) -> Options raise {
  let mut provider : String? = None
  let mut model : String? = None
  let mut thinking : String? = None
  let mut hosted_tools_arg : String? = None
  let words : Array[String] = []
  let mut index = 0
  while index < args.length() {
    let arg = args[index]
    if arg == "--provider" || arg.has_prefix("--provider=") {
      provider = Some(flag_value(args, index, "--provider").unwrap())
      if arg == "--provider" {
        index += 1
      }
    } else if arg == "--model" || arg.has_prefix("--model=") {
      model = Some(flag_value(args, index, "--model").unwrap())
      if arg == "--model" {
        index += 1
      }
    } else if arg == "--thinking" || arg.has_prefix("--thinking=") {
      thinking = Some(flag_value(args, index, "--thinking").unwrap())
      if arg == "--thinking" {
        index += 1
      }
    } else if arg == "--hosted-tools" || arg.has_prefix("--hosted-tools=") {
      hosted_tools_arg = Some(
        flag_value(args, index, "--hosted-tools").unwrap(),
      )
      if arg == "--hosted-tools" {
        index += 1
      }
    } else if arg.has_prefix("--") {
      fail("Unknown option: \{arg}")
    } else {
      words.push(arg)
    }
    index += 1
  }
  let provider = match provider {
    Some(value) if !value.is_blank() => value.trim().to_owned()
    _ => "deepseek"
  }
  guard provider is ("deepseek" | "openai-codex") else {
    fail(
      "Unsupported provider '\{provider}' (expected deepseek or openai-codex)",
    )
  }
  let default_model = if provider == "deepseek" {
    "deepseek-v4-flash"
  } else {
    "gpt-6.3-astra"
  }
  let model = match model {
    Some(value) if !value.is_blank() => value.trim().to_owned()
    _ => default_model
  }
  let thinking = match thinking {
    Some(value) if !value.is_blank() => value.trim().to_owned()
    _ => "high"
  }
  let allowed_thinking = if provider == "deepseek" {
    ["low", "high", "max"]
  } else {
    ["low", "medium", "high", "xhigh", "max"]
  }
  guard allowed_thinking.contains(thinking) else {
    fail(
      "Unsupported thinking level '\{thinking}' for \{provider} (expected \{allowed_thinking.join(", ")})",
    )
  }
  let hosted_tools = match hosted_tools_arg {
    Some(raw) => {
      let names : Array[String] = []
      for part in raw.split(",") {
        let name = part.trim().to_owned()
        if name.is_empty() {
          continue
        }
        guard name is ("web_search" | "web_fetch") else {
          fail(
            "Unsupported hosted tool '\{name}' (expected web_search or web_fetch)",
          )
        }
        names.push(name)
      }
      guard !names.is_empty() else {
        fail("--hosted-tools requires at least one tool name")
      }
      names
    }
    None =>
      if provider == "deepseek" {
        ["web_search", "web_fetch"]
      } else {
        ["web_search"]
      }
  }
  if provider == "openai-codex" && hosted_tools.contains("web_fetch") {
    fail("Hosted web fetch is unsupported for openai-codex")
  }
  let prompt = if words.is_empty() { default_prompt } else { words.join(" ") }
  { provider, model, thinking, hosted_tools, prompt, }
}

///|
fn resolve_llm(options : Options) -> &@agent_loop.LLM raise {
  match options.provider {
    "deepseek" => {
      guard @env.get_env_var("DEEPSEEK_API_KEY") is Some(api_key) &&
        !api_key.is_empty() else {
        fail("Set DEEPSEEK_API_KEY before running the DeepSeek example")
      }
      @deepseek.DeepSeekProvider(api_key~).new_llm(
        options.model,
        thinking=options.thinking,
      )
    }
    "openai-codex" => {
      let store_path = @openai_oauth.default_store_path()
      let signed_in = @openai_oauth.status(path=store_path) catch {
        err => fail("Cannot read OpenAI credentials from \{store_path}: \{err}")
      }
      guard signed_in.signed_in else {
        fail(
          "Not signed in to OpenAI (no \"openai-codex\" entry in \{store_path}); run 'pim login openai-codex' or copy the entry from pi's auth.json",
        )
      }
      @openai_codex.OpenAICodexProvider().new_llm(
        options.model,
        thinking=options.thinking,
      )
    }
    _ => abort("unreachable provider")
  }
}

///|
async fn main {
  let raw_args = @env.args()
  let rest_args = if raw_args.length() > 1 {
    raw_args[1:].to_owned()
  } else {
    []
  }
  let options = parse_options(rest_args) catch { err => fail(err.to_string()) }
  let llm = resolve_llm(options) catch { err => fail(err.to_string()) }
  let hosted_tools : Array[@agent_loop.HostedTool] = []
  for name in options.hosted_tools {
    match name {
      "web_search" => hosted_tools.push(WebSearch)
      "web_fetch" => hosted_tools.push(WebFetch)
      _ => ()
    }
  }
  let now = @env.now()
  let today = @agent_session.format_journal_timestamp(now)[:10]
  let session = @agent_session.AgentSession(
    llm,
    system_prompt_contributes=[_ => "Today is \{today} (UTC)."],
    hosted_tools~,
  )
  session.subscribe(trace)
  session.prompt([
    {
      content: [@agent_loop.InputMessageContent::Text(options.prompt)],
      timestamp: now,
    },
  ])
  let messages = session.messages()
  if messages.last()
    is Some(Assistant({ stop_reason: Error | Aborted, error_message, .. })) {
    fail(error_message.unwrap_or("\{options.provider} request failed"))
  }
  println(
    @trajectory_snapshot.Snapshot::new(
      messages~,
      system_prompt=session.system_prompt(),
      hosted_tools=session.hosted_tools(),
    ).to_yaml(),
  )
}
