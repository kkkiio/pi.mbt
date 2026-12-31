///|
let default_prompt =
  #|Open Hacker News (https://news.ycombinator.com) in Chrome. Take the top 3 stories, open each story's page, summarize each in one or two sentences, and return the three links.

///|
async fn trace(event : @agent_session.AgentSessionEvent) -> Unit {
  let line = match event {
    Loop(ToolExecutionStart(call)) =>
      "[\{call.id}] \{call.name} \{call.arguments.stringify()}"
    Loop(ToolExecutionEnd(result)) =>
      "[\{result.tool_call_id}] \{result.tool_name} ended (is_error=\{result.is_error})"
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
    _ => "low"
  }
  let prompt = if words.is_empty() { default_prompt } else { words.join(" ") }
  { provider, model, thinking, prompt, }
}

///|
fn resolve_llm(options : Options) -> &@agent_loop.LLM raise {
  match options.provider {
    "deepseek" => {
      guard @env.get_env_var("DEEPSEEK_API_KEY") is Some(api_key) &&
        !api_key.is_empty() else {
        fail("Set DEEPSEEK_API_KEY before running the cua_repl example")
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
          "Not signed in to OpenAI (no \"openai-codex\" entry in \{store_path}); run 'pim login openai-codex'",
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
  let session_id = "cua-repl-example-\{@env.now()}"
  @async.with_task_group(group => {
    let session_tools = @codex_cua_repl.open_session(
      group~,
      session_id~,
      options=@codex_cua_repl.CuaReplOptions::new(on_error=async fn(message) {
        @stdio.stderr.write(@utf8.encode(message + "\n")) catch {
          _ => ()
        }
      }),
    )
    guard !session_tools.tools.is_empty() else {
      fail(
        "cua_repl produced no tools; check ChatGPT.app and Codex plugin cache",
      )
    }
    let registry = @tools.ToolRegistry::ToolRegistry()
    let active_tools : Array[String] = []
    for tool in session_tools.tools {
      registry.register_tool(tool)
      if tool.exposure is @tools.ToolExposure::Direct ||
        tool.exposure is @tools.ToolExposure::ModelOnly {
        active_tools.push(tool.name)
      }
    }
    let journal = @agent_session.InMemorySessionJournal()
    let session = @agent_session.AgentSession(
      llm,
      system_prompt_contributes=[
        @coding_agent.coding_assistant_system_prompt_contributor(),
      ],
      journal~,
      tool_registry=registry,
      active_tools~,
    )
    match session_tools.listener {
      Some(listener) => session.subscribe(listener)
      None => ()
    }
    session.subscribe(trace)
    session.prompt([
      {
        content: [@agent_loop.InputMessageContent::Text(options.prompt)],
        timestamp: @env.now(),
      },
    ])
    let messages = session.messages()
    if messages.last()
      is Some(Assistant({ stop_reason: Error | Aborted, error_message, .. })) {
      fail(error_message.unwrap_or("\{options.provider} request failed"))
    }
    match session_tools.close {
      Some(close) => close()
      None => ()
    }
    println(
      @trajectory_snapshot.Snapshot::new(
        messages~,
        system_prompt=session.system_prompt(),
        tools=session.tool_definitions(),
      ).to_yaml(),
    )
  })
}
