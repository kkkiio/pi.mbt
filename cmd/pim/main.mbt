///|
/// The default tool list, shared by print mode and the ACP server.
const DEFAULT_TOOLS : String = "bash,write,edit,codemode,web_search,web_fetch"

///|
/// Parse a comma-separated tool list into trimmed, non-empty names.
///
/// - `raw`: comma-separated tool names, e.g. `bash,web_search`.
/// - Returns: tool names in declaration order; empty when `raw` has no names.
fn split_tool_names(raw : String) -> Array[String] {
  let names : Array[String] = []
  for name in raw.split(",") {
    let name = name.trim()
    if !name.is_empty() {
      names.push(name.to_owned())
    }
  }
  names
}

///|
/// The hosted tool a CLI tool name selects, if any. Hosted tools run inside
/// the provider instead of as local tools.
///
/// - `name`: one entry from the enabled tool list.
/// - Returns: the matching hosted tool, or `None` for a local tool name.
fn hosted_tool(name : String) -> @agent_loop.HostedTool? {
  match name {
    "web_search" => Some(WebSearch)
    "web_fetch" => Some(WebFetch)
    _ => None
  }
}

///|
/// Split an enabled tool list into local tool names and hosted tools.
fn partition_tools(
  names : Array[String],
) -> (Array[String], Array[@agent_loop.HostedTool]) {
  let active : Array[String] = []
  let hosted : Array[@agent_loop.HostedTool] = []
  for name in names {
    match hosted_tool(name) {
      Some(tool) => hosted.push(tool)
      None => active.push(name)
    }
  }
  (active, hosted)
}

///|
fn acp_enabled_tools() -> Array[String] {
  match @env.get_env_var("PIM_TOOLS") {
    Some(value) if !value.trim().is_empty() => split_tool_names(value)
    _ => split_tool_names(DEFAULT_TOOLS)
  }
}

///|
suberror ProviderConfigError {
  ProviderConfigError(String)
}

///|
priv struct ProviderSelection {
  provider : String
  model : String
  thinking : String
}

///|
fn resolve_provider_selection(
  provider_arg : String?,
  model_arg : String?,
  thinking_arg : String?,
) -> ProviderSelection raise ProviderConfigError {
  let provider = match (provider_arg, @env.get_env_var("PIM_PROVIDER")) {
    (Some(value), _) | (None, Some(value)) if !value.trim().is_empty() =>
      value.trim().to_owned()
    _ => "deepseek"
  }
  match provider {
    "deepseek" | "opencode" | "opencode-go" | "openai-codex" => ()
    other =>
      raise ProviderConfigError(
        "unknown provider '\{other}' (expected deepseek, opencode, opencode-go, or openai-codex)",
      )
  }
  let default_model = match provider {
    "deepseek" => "deepseek-v4-flash"
    "openai-codex" => "gpt-6.3-astra"
    _ => "glm-5.3"
  }
  let model = match (model_arg, @env.get_env_var("PIM_MODEL")) {
    (Some(value), _) | (None, Some(value)) if !value.trim().is_empty() =>
      value.trim().to_owned()
    _ => default_model
  }
  if (provider == "opencode" || provider == "opencode-go") && model != "glm-5.3" {
    raise ProviderConfigError(
      "unsupported model '\{model}' for \{provider} (expected glm-5.3)",
    )
  }
  let thinking = match (thinking_arg, @env.get_env_var("PIM_THINKING")) {
    (Some(value), _) | (None, Some(value)) if !value.trim().is_empty() =>
      value.trim().to_owned()
    _ => "high"
  }
  guard thinking is ("low" | "high" | "max") else {
    raise ProviderConfigError(
      "invalid thinking level '\{thinking}' (expected low, high, or max)",
    )
  }
  { provider, model, thinking, }
}

///|
fn create_llm(
  selection : ProviderSelection,
  api_key : String,
  session_id : String,
) -> &@agent_loop.LLM raise {
  match selection.provider {
    "deepseek" => {
      let provider = @deepseek.DeepSeekProvider(api_key~)
      provider.new_llm(selection.model, thinking=selection.thinking)
    }
    "opencode" => {
      let provider = @opencode.OpenCodeProvider::{
        api_key,
        session_id,
        go: false,
      }
      provider.new_llm(selection.model, thinking=selection.thinking)
    }
    "opencode-go" => {
      let provider = @opencode.OpenCodeProvider::{
        api_key,
        session_id,
        go: true,
      }
      provider.new_llm(selection.model, thinking=selection.thinking)
    }
    "openai-codex" => {
      let provider = @openai_codex.OpenAICodexProvider()
      provider.new_llm(selection.model, thinking=selection.thinking)
    }
    _ => abort("unreachable provider")
  }
}

///|
fn provider_hosted_tools(
  provider : String,
  raw : Array[@agent_loop.HostedTool],
) -> Array[@agent_loop.HostedTool] {
  match provider {
    "deepseek" => raw
    "openai-codex" => {
      let out : Array[@agent_loop.HostedTool] = []
      for tool in raw {
        match tool {
          WebSearch => out.push(tool)
          WebFetch => ()
        }
      }
      out
    }
    _ => []
  }
}

///|
async fn provider_api_key_or_fatal(provider : String) -> String {
  if provider == "openai-codex" {
    return ""
  }
  let api_key = resolve_provider_api_key(provider) catch {
    AuthConfigError(message) => fatal("Error: \{message}")
  }
  match api_key {
    Some(api_key) => api_key
    None => fatal("Error: \{missing_api_key_message(provider)}")
  }
}

///|
fn login_usage() -> String {
  (
    #|Usage: pim login openai-codex [--manual]
    #|
    #|Sign in with ChatGPT for the openai-codex provider and save OAuth
    #|credentials to <config>/auth.json.
    #|
    #|  --manual    print the authorization URL and read the pasted redirect
    #|              URL or authorization code from stdin
    #|  -h, --help  show this help
  )
}

///|
async fn run_login_openai_codex(args : Array[String]) -> Unit {
  for arg in args {
    if arg == "-h" || arg == "--help" {
      println(login_usage())
      return
    }
    guard arg == "--manual" else {
      fatal("Error: unexpected login argument '\{arg}'")
      return
    }
  }
  let manual = args.contains("--manual")
  let store_path = @openai_oauth.default_store_path()
  let session = @openai_oauth.LoginSession::new(store_path~) catch {
    err => fatal("Error: \{err}")
  }
  let creds : @openai_oauth.Credentials = if manual {
    write_stderr("Open this URL in your browser to sign in with ChatGPT:")
    write_stderr("  \{session.authorize_url()}")
    write_stderr("Paste the redirect URL or authorization code:")
    let line = @stdio.stdin.text.read_line() catch { _ => None }
    match line {
      Some(raw) =>
        match
          @openai_oauth.parse_manual_input(raw, expected_state=session.state) {
          Granted(code) =>
            session.complete_with_code(code) catch {
              err => fatal("Error: \{err}")
            }
          Denied(reason) =>
            fatal("Error: OpenAI sign-in was declined: \{reason}")
          Invalid(reason) => fatal("Error: \{reason}")
        }
      None => fatal("Error: cancelled: no callback input received")
    }
  } else {
    let mut completed : @openai_oauth.Credentials? = None
    @async.with_task_group(group => {
      group.spawn_bg(no_wait=true, () => {
        for ;; {
          let line = @stdio.stdin.text.read_line() catch { _ => None }
          match line {
            None => break
            Some(raw) => {
              if raw.trim().is_empty() {
                continue
              }
              try session.submit_manual(raw) catch {
                err =>
                  write_stderr("Invalid callback input (\{err}); try again:")
              } noraise {
                _ => break
              }
            }
          }
        }
      })
      println("Open this URL in your browser to sign in with ChatGPT:")
      println("  \{session.authorize_url()}")
      println(
        "Waiting for callback on http://localhost:\{@openai_oauth.DefaultCallbackPort}/auth/callback (if the port is busy, paste the redirect URL here)...",
      )
      completed = Some(session.wait_and_complete(bind_loopback=true))
    })
    match completed {
      Some(creds) => creds
      None => fatal("Error: OpenAI sign-in did not complete")
    }
  }
  let identity = match (creds.email, creds.plan_type) {
    (Some(email), Some(plan)) => "\{email} (\{plan})"
    (Some(email), None) => email
    (None, Some(plan)) => "\{creds.account_id} (\{plan})"
    (None, None) => creds.account_id
  }
  println("Signed in to OpenAI as \{identity}.")
  println("Credentials saved to \{display_path(store_path)}.")
}

///|
async fn run_logout_openai_codex() -> Unit {
  let store_path = @openai_oauth.default_store_path()
  @openai_oauth.clear_credentials(path=store_path) catch {
    err => fatal("Error: \{err}")
  }
  println("Removed OpenAI OAuth credentials from \{display_path(store_path)}.")
}

///|
fn cli_option(args : Array[String], name : String) -> String? {
  let prefix = name + "="
  for i, arg in args {
    if arg == name {
      if i + 1 < args.length() {
        return Some(args[i + 1])
      }
      return Some("")
    }
    if arg.has_prefix(prefix) {
      return Some(arg[prefix.length():].to_owned())
    }
  }
  None
}

///|
fn matches_or_env(
  matches : @argparse.Matches,
  key : String,
  env_name : String,
) -> String? {
  match matches.values.get(key) {
    Some([value, ..]) if !value.trim().is_empty() => Some(value)
    _ =>
      match @env.get_env_var(env_name) {
        Some(value) if !value.trim().is_empty() => Some(value)
        _ => None
      }
  }
}

///|

///|
priv struct McpManagers {
  local_manager : @mcp_local.LocalMcpManager
  remote_manager : @mcp_remote.RemoteMcpManager
}

///|
async fn McpManagers::connect(
  config : @mcp_config.McpConfig,
  group : @async.TaskGroup,
) -> McpManagers {
  let local_manager = @mcp_local.LocalMcpManager::connect(
    config.local_servers,
    group~,
  )
  for message in local_manager.errors() {
    write_stderr(message)
  }
  let remote_manager = @mcp_remote.RemoteMcpManager::connect(
    config.remote_servers,
    group~,
  )
  for message in remote_manager.errors() {
    write_stderr(message)
  }
  { local_manager, remote_manager, }
}

///|
fn McpManagers::tools(self : McpManagers) -> Array[@tools.ToolDefinition] {
  let bindings = self.local_manager.bindings()
  bindings.append(self.remote_manager.bindings())
  @mcp.build_mcp_tool_definitions(bindings)
}

///|
async fn McpManagers::close(self : McpManagers) -> Unit {
  self.local_manager.close()
  self.remote_manager.close()
}

///|
fn merge_cua_repl_session(
  base : @acp_agent.SessionTools,
  cua : @codex_cua_repl.CuaReplSession,
) -> @acp_agent.SessionTools {
  let tools = base.tools.copy()
  tools.append(cua.tools)
  let base_close = base.close
  let cua_close = cua.close
  let base_listener = base.listener
  let cua_listener = cua.listener
  {
    tools,
    close: Some(async fn() {
      match base_close {
        Some(close) => close()
        None => ()
      }
      match cua_close {
        Some(close) => close()
        None => ()
      }
    }),
    listener: Some(async fn(event) {
      match base_listener {
        Some(listener) => listener(event)
        None => ()
      }
      match cua_listener {
        Some(listener) => listener(event)
        None => ()
      }
    }),
  }
}

///|
async fn report_mcp_config_errors(config : @mcp_config.McpConfig) -> Unit {
  for message in config.errors {
    write_stderr(message)
  }
}

///|
async fn run_acp(args : Array[String]) -> Unit {
  let selection = resolve_provider_selection(
    cli_option(args, "--provider"),
    cli_option(args, "--model"),
    cli_option(args, "--thinking"),
  ) catch {
    ProviderConfigError(message) => fatal("Error: \{message}")
  }
  let append_system_prompt = load_append_system_prompt(
    cli_option(args, "--append-system-prompt"),
    cli_option(args, "--append-system-prompt-file"),
  ) catch {
    AppendSystemPromptError(message) => fatal("Error: \{message}")
  }
  let api_key = provider_api_key_or_fatal(selection.provider)
  let background_after_s = bash_background_after_s() catch {
    PimConfigError(message) => fatal("Error: \{message}")
  }
  let cua_repl = cua_repl_config() catch {
    PimConfigError(message) => fatal("Error: \{message}")
  }
  let (active_tools, hosted_tools_raw) = partition_tools(acp_enabled_tools())
  let hosted_tools = provider_hosted_tools(selection.provider, hosted_tools_raw)
  let session_dir_override = match @env.get_env_var("PIM_SESSION_DIR") {
    Some(dir) if !dir.trim().is_empty() => Some(dir)
    _ => None
  }
  @async.with_task_group(group => {
    let open_managers : Map[String, McpManagers] = Map([])
    let base_load_tools : @acp_agent.SessionToolsProvider = async fn(
      session_id,
      cwd,
    ) {
      let mcp_config = @mcp_config.load_mcp_config(
        config_dir=config_dir(),
        cwd~,
      )
      report_mcp_config_errors(mcp_config)
      let managers = McpManagers::connect(mcp_config, group)
      let tools = managers.tools()
      open_managers.set(session_id, managers)
      {
        tools,
        close: Some(async fn() {
          open_managers.remove(session_id)
          managers.close()
        }),
        listener: None,
      }
    }
    let cua_options : @codex_cua_repl.CuaReplOptions? = if cua_repl.enabled {
      Some(
        @codex_cua_repl.CuaReplOptions::new(
          app_path=cua_repl.app_path,
          codex_home=cua_repl.codex_home,
          on_error=write_stderr,
        ),
      )
    } else {
      None
    }
    let load_tools : @acp_agent.SessionToolsProvider = async fn(
      session_id,
      cwd,
    ) {
      let base_tools = base_load_tools(session_id, cwd)
      match cua_options {
        None => base_tools
        Some(options) => {
          let cua = @codex_cua_repl.open_session(group~, session_id~, options~)
          merge_cua_repl_session(base_tools, cua)
        }
      }
    }
    let llm_factory : @acp_agent.LlmFactory = fn(session_id) raise {
      create_llm(selection, api_key, session_id)
    }
    let config = @acp_agent.AcpConfig::AcpConfig(
      llm_factory~,
      session_dir=fn(cwd) {
        match session_dir_override {
          Some(dir) => Some(dir)
          None => Some(default_session_dir(cwd))
        }
      },
      session_dirs=fn() { list_session_dirs(session_dir_override) },
      active_tools~,
      hosted_tools~,
      session_tools_provider=Some(load_tools),
      version="0.5.1",
      prompt_image=selection.provider == "deepseek" ||
        selection.provider == "openai-codex",
      global_agents_path=Some(@coding_agent.default_global_agents_path()),
      bash_background_after_s=background_after_s,
      append_system_prompt~,
    )
    let outcome : Result[Unit, Error] = try {
      @acp_agent.serve(config)
      Ok(())
    } catch {
      err => Err(err)
    }
    for _, managers in open_managers {
      managers.close()
    }
    match outcome {
      Ok(_) => ()
      Err(err) => fatal("Error: \{clean_error_message(err.to_string())}")
    }
  })
}

///|
suberror AppendSystemPromptError {
  AppendSystemPromptError(String)
}

///|
fn load_append_system_prompt(
  inline_text : String?,
  file_path : String?,
) -> String? raise AppendSystemPromptError {
  if inline_text is Some(_) && file_path is Some(_) {
    raise AppendSystemPromptError(
      "pass only one of --append-system-prompt and --append-system-prompt-file",
    )
  }
  match (inline_text, file_path) {
    (Some(text), None) => Some(text)
    (None, Some(path)) => {
      let content = @xfs.read_text_file(path) catch {
        _ =>
          raise AppendSystemPromptError(
            "cannot read --append-system-prompt-file: \{path}",
          )
      }
      Some(content)
    }
    _ => None
  }
}

///|
fn acp_usage() -> String {
  (
    #|Usage: pim acp
    #|
    #|Serve the Agent Client Protocol (ACP) over stdio. Connect Zed or Devin and
    #|configure it to launch `pim acp`.
    #|
    #|Sessions are stored under the config directory, keyed by the session's
    #|working directory. Configuration is read from flags or the environment:
    #|
    #|  --provider, PIM_PROVIDER   provider: deepseek, opencode, opencode-go, openai-codex
    #|  --model, PIM_MODEL         model id (default deepseek-v4-flash, glm-5.3, or gpt-6.3-astra)
    #|  --thinking, PIM_THINKING   thinking effort: low, high, or max
    #|  --append-system-prompt <text>  extra text appended after the built-in system prompt
    #|  --append-system-prompt-file <path>  read the extra system prompt from a file
    #|  PIM_CONFIG_DIR             directory for auth.json, mcp.json, and config.json (default ~/.pim)
    #|  PIM_TOOLS                  comma-separated tools (default bash,write,edit,codemode,web_search,web_fetch)
    #|  PIM_BASH_BACKGROUND_AFTER_S  foreground seconds before bash moves to the background (default 300)
    #|  PIM_CUA_REPL               set 1 to enable cua_repl (overrides config.json)
    #|  XDG_CONFIG_HOME            base directory for the global AGENTS.md (default ~/.config)
    #|  DEEPSEEK_API_KEY           API key used when auth.json has none
    #|  OPENCODE_API_KEY           API key for opencode / opencode-go
  )
}

///|
async fn main {
  let raw_args = @env.args()
  match raw_args {
    [_, "acp", "-h" | "--help", ..] => {
      println(acp_usage())
      return
    }
    [_, "acp", ..] => {
      run_acp(raw_args[2:].to_owned())
      return
    }
    [_, "login", "-h" | "--help", ..] => {
      println(login_usage())
      return
    }
    [_, "login", "openai-codex", .. rest] => {
      run_login_openai_codex(rest.to_owned())
      return
    }
    [_, "login", ..] => {
      fatal("Error: login supports only 'pim login openai-codex [--manual]'")
      return
    }
    [_, "logout", "openai-codex", ..] => {
      run_logout_openai_codex()
      return
    }
    [_, "logout", ..] => {
      fatal("Error: logout supports only 'pim logout openai-codex'")
      return
    }
    _ => ()
  }
  let matches = @argparse.parse(
    Command(
      "pim",
      about="Coding agent CLI. Run `pim acp` to serve the Agent Client Protocol over stdio.",
      flags=[
        FlagArg("continue", short='c', about="continue the most recent session"),
        FlagArg(
          "no_session",
          long="no-session",
          about="don't save the session (ephemeral)",
        ),
      ],
      options=[
        OptionArg("print", short='p', about="prompt text"),
        OptionArg(
          "resume",
          short='r',
          about="continue the session whose name starts with this prefix",
        ),
        OptionArg(
          "session_dir",
          long="session-dir",
          env="PIM_SESSION_DIR",
          about="directory to store session JSONL files (default: <config>/sessions/<cwd>)",
        ),
        OptionArg(
          "mode",
          long="mode",
          about="output mode: text or json (default text)",
        ),
        OptionArg(
          "thinking",
          long="thinking",
          env="PIM_THINKING",
          about="thinking effort level: low, high (default), or max",
        ),
        OptionArg(
          "provider",
          long="provider",
          env="PIM_PROVIDER",
          about="provider: deepseek, opencode, opencode-go, or openai-codex (default deepseek)",
        ),
        OptionArg(
          "model",
          long="model",
          env="PIM_MODEL",
          about="model id (default deepseek-v4-flash, glm-5.3, or gpt-6.3-astra)",
        ),
        OptionArg(
          "tools",
          long="tools",
          env="PIM_TOOLS",
          about="comma-separated tools to enable (default: bash,write,edit,codemode,web_search,web_fetch)",
        ),
      ],
      positionals=[
        PositionArg(
          "args",
          num_args=@argparse.ValueRange(lower=0),
          about="prompt texts and @file attachments",
        ),
      ],
    ),
    env=@env.get_env_vars(),
  ) catch {
    err => arg_error("\{err}")
  }
  let print_values = match matches.values {
    { "print": prompts, .. } => prompts
    _ => []
  }
  // pi 的位置参数:`@path` 进 fileArgs,其余是 message(args.ts)。`-p` 值在
  // 位置参数消息之前(argparse 不保留交错顺序)。
  let prompts : Array[String] = print_values.copy()
  let file_args : Array[String] = []
  match matches.values {
    { "args": args, .. } =>
      for arg in args {
        if arg.has_prefix("@") {
          file_args.push(arg[1:].to_owned())
        } else {
          prompts.push(arg)
        }
      }
    _ => ()
  }
  let mode = match matches.values {
    { "mode": [m, ..], .. } =>
      match m {
        "text" => Text
        "json" => Json
        "rpc" => fatal("Error: mode 'rpc' is not supported yet")
        _ => fatal("Error: invalid mode '\{m}' (expected text or json)")
      }
    _ => Text
  }
  if prompts.length() == 0 && file_args.length() == 0 {
    fatal("Error: no prompt (pass -p <prompt>)")
  }
  let no_session = matches.flags.get("no_session").unwrap_or(false)
  let continue_session = matches.flags.get("continue").unwrap_or(false)
  let resume_prefix = match matches.values.get("resume") {
    Some([name, ..]) => Some(name)
    _ => None
  }
  if no_session && (continue_session || resume_prefix is Some(_)) {
    fatal("Error: --no-session cannot be combined with --continue/--resume")
  }
  // 隐式让 --continue 优先会无声忽略用户指定的 resume 前缀,可能恢复到
  // 错误的会话:两个选择器同时给出直接报错。
  if continue_session && resume_prefix is Some(_) {
    fatal("Error: --continue cannot be combined with --resume")
  }
  let selection = resolve_provider_selection(
    matches_or_env(matches, "provider", "PIM_PROVIDER"),
    matches_or_env(matches, "model", "PIM_MODEL"),
    matches_or_env(matches, "thinking", "PIM_THINKING"),
  ) catch {
    ProviderConfigError(message) => fatal("Error: \{message}")
  }
  let api_key = provider_api_key_or_fatal(selection.provider)
  let background_after_s = bash_background_after_s() catch {
    PimConfigError(message) => fatal("Error: \{message}")
  }
  let cua_repl = cua_repl_config() catch {
    PimConfigError(message) => fatal("Error: \{message}")
  }
  let print_session_id = "pim-print-\{@env.now()}-\{@random.Rand().uint64()}"
  let llm = create_llm(selection, api_key, print_session_id) catch {
    err => fatal("Error: \{clean_error_message(err.to_string())}")
  }
  let cwd = @env.current_dir().unwrap()
  // @file 只作用于首条消息(pi `processFileArguments` + `buildInitialMessage`);
  // 这里解析失败要在 TUI/会话副作用之前报错。
  let attached = @coding_agent.process_file_arguments(cwd~, file_args) catch {
    err => fatal("Error: \{err}")
  }
  // 首条消息 = <file> 文本块 + 第一条提示词 + 图片附件;文件全部被跳过时
  // (空文件)没有可挂的消息,附件随之丢弃(同 pi 不发空 initial message)。
  let messages : Array[@agent_loop.UserMessage] = []
  if prompts.length() > 0 || attached.text != "" || !attached.images.is_empty() {
    let content : Array[@agent_loop.InputMessageContent] = [
      @agent_loop.InputMessageContent::Text(
        attached.text + prompts.get(0).unwrap_or(""),
      ),
    ]
    for image in attached.images {
      for
        block in @agent_loop.sourced_image(
          source=Some(@agent_loop.ContentSource::File(path=image.path)),
          data=image.data,
          mime_type=image.mime_type,
        ) {
        content.push(block)
      }
    }
    messages.push({ content, timestamp: @env.now(), })
    // prompts 可能为空(纯 @file):切片走 clamped_view,越界返回空 view。
    for prompt in prompts[1:] {
      messages.push({
        content: [@agent_loop.InputMessageContent::Text(prompt)],
        timestamp: @env.now(),
      })
    }
  }
  if messages.is_empty() {
    fatal("Error: no prompt (pass -p <prompt>)")
  }
  let session_dir = if no_session {
    None
  } else {
    match matches.values.get("session_dir") {
      Some(dirs) if dirs.length() > 0 => Some(dirs[0])
      _ => Some(default_session_dir(cwd))
    }
  }
  let resume_path = match session_dir {
    Some(dir) if continue_session || resume_prefix is Some(_) => {
      let sessions = @session_files.list(dir) catch {
        err => fatal("Error: \{clean_error_message("\{err}")}")
      }
      let pick = @coding_agent.pick_session(
        sessions,
        resume_prefix.unwrap_or(""),
      )
      match pick {
        Found(name) => Some("\{dir}/\{name}.jsonl")
        None =>
          match resume_prefix {
            Some(prefix) => {
              let detail = "no session matches '\{prefix}'"
              fatal("Error: \{detail}")
            }
            None => None
          }
        Ambiguous(candidates) => {
          let label = resume_prefix.unwrap_or("")
          let detail = "'\{label}' matches \{candidates.length()} sessions: \{candidates.join(", ")}"
          fatal("Error: \{detail}")
        }
      }
    }
    _ => None
  }
  let enabled_tools : Array[String] = match matches.values {
    { "tools": [tools, ..], .. } => split_tool_names(tools)
    _ => split_tool_names(DEFAULT_TOOLS)
  }
  let (active_tools, hosted_tools_raw) = partition_tools(enabled_tools)
  let hosted_tools = provider_hosted_tools(selection.provider, hosted_tools_raw)
  let mcp_config = @mcp_config.load_mcp_config(config_dir=config_dir(), cwd~)
  report_mcp_config_errors(mcp_config)
  let (journal, cleanup) = match resume_path {
    Some(path) => {
      let file = @session_files.open(path, cwd~) catch {
        err => fatal("Error: \{clean_error_message("\{err}")}")
      }
      (file as &@agent_session.SessionJournal, () => file.close())
    }
    None =>
      match session_dir {
        Some(dir) => {
          @xfs.create_dir(dir) catch {
            err => fatal("Error: \{clean_error_message(err.to_string())}")
          }
          let rand = @random.Rand()
          let path = "\{dir}/\{@env.now()}_\{rand.uint64()}.jsonl"
          let file = @session_files.create(path, cwd~)
          (file as &@agent_session.SessionJournal, () => file.close())
        }
        None => (@agent_session.InMemorySessionJournal(), () => ())
      }
  }
  defer cleanup()
  let mut last_message : @agent_loop.AgentMessage? = None
  let mut fatal_message : String? = None
  let mut output_text : String? = None
  let mut failure : Error? = None
  @async.with_task_group(group => {
    let managers = McpManagers::connect(mcp_config, group)
    let custom_tools = managers.tools()
    let cua_session : @codex_cua_repl.CuaReplSession? = if cua_repl.enabled {
      Some(
        @codex_cua_repl.open_session(
          group~,
          session_id=print_session_id,
          options=@codex_cua_repl.CuaReplOptions::new(
            app_path=cua_repl.app_path,
            codex_home=cua_repl.codex_home,
            on_error=write_stderr,
          ),
        ),
      )
    } else {
      None
    }
    match cua_session {
      Some(cua) => custom_tools.append(cua.tools)
      None => ()
    }
    let jobs = @bgjobs.BgJobs::new(background_after_s~)
    ignore(jobs.bind(group))
    let session = @coding_agent.new_coding_session(
      llm,
      cwd~,
      journal~,
      tools=custom_tools,
      active_tools~,
      hosted_tools~,
      global_agents_path=Some(@coding_agent.default_global_agents_path()),
      jobs=Some(jobs),
      repeat_job_reminder=true,
    )
    match cua_session {
      Some(cua) =>
        match cua.listener {
          Some(listener) => session.subscribe(listener)
          None => ()
        }
      None => ()
    }
    if mode is Json {
      // JSONL 模式:每个 AgentSessionEvent 一行 JSON 输出到 stdout(对齐 pi --mode json)。
      session.subscribe(event => {
        let line = @agent_session.to_pi_json(event) catch {
          err => fatal("Error: \{clean_error_message("\{err}")}")
        }
        write_stdout(line.stringify())
      })
    } else {
      session.subscribe(event => {
        match event {
          Loop(MessageEnd(Assistant(_) as m)) => last_message = Some(m)
          _ => ()
        }
      })
    }
    let outcome : Result[Unit, Error] = try {
      session.prompt(messages)
      Ok(())
    } catch {
      err => Err(err)
    }
    match outcome {
      Ok(_) =>
        if mode is Text {
          match last_message {
            Some(Assistant({ content: [_, ..] as reply, .. })) => {
              let output = StringBuilder()
              for content in reply {
                match content {
                  Text(text, ..) => output.write_string(text)
                  ToolCall(call, ..) if call.provider_executed => ()
                  ToolCall(_, ..) => {
                    fatal_message = Some("unexpected tool call in reply")
                    break
                  }
                  Thinking(_, ..) | HostedToolResult(_) => ()
                }
              }
              if fatal_message is None {
                output_text = Some(output.to_string())
              }
            }
            _ => fatal_message = Some("no reply from agent")
          }
        }
      Err(err) => failure = Some(err)
    }
    jobs.shutdown()
    match cua_session {
      Some(cua) =>
        match cua.close {
          Some(close) => close()
          None => ()
        }
      None => ()
    }
    managers.close()
  })
  match failure {
    Some(err) => raise err
    None => ()
  }
  match fatal_message {
    Some(message) => fatal(message)
    None => ()
  }
  match output_text {
    Some(text) => write_stdout(text)
    None => ()
  }
  // pi's `flushRawStdout`: never let the exit truncate queued output.
  flush_output()
}

///|
/// `pim` 的输出模式,对齐 pi 的 `--mode`。
#derive(Eq)
enum OutputMode {
  /// 只把 agent 的最终回复文本写到 stdout。
  Text
  /// 把每个会话事件投影成一行 JSON(JSONL)写到 stdout。
  Json
}

///|
/// 把 argparse 错误按 pi 风格输出到 stderr 并退出：
/// 只取首行（丢弃 usage 块），去掉小写 "error: " 前缀，改写成单行
/// `Error: <detail>`。pi 的对应输出例如 `Error: Unknown option: --bogus`。
async fn[T] arg_error(message : String) -> T {
  let first_line = match message.split_once("\n") {
    Some((head, _)) => head.to_owned()
    None => message
  }
  let detail = match first_line.strip_prefix("error: ") {
    Some(rest) => rest.to_owned()
    None => first_line
  }
  fatal("Error: \{detail}")
}

///|
/// 从 Error 的字符串形式中提取干净消息(openseek `failure_message` 的等效实现):
/// - 去掉 argparse 已带的小写 `error: ` 前缀
/// - 对 `Failure(<loc> FAILED: <msg>)` 包装,取 ` FAILED: ` 之后的内容并去掉尾部 `)`
fn clean_error_message(error_text : String) -> String {
  let without_prefix = match error_text.strip_prefix("error: ") {
    Some(rest) => rest.to_owned()
    None => error_text
  }
  match without_prefix.rev_split_once(" FAILED: ") {
    Some((_, message)) =>
      match message.strip_suffix(")") {
        Some(rest) => rest.to_owned()
        None => message.to_owned()
      }
    None => without_prefix
  }
}

///|
/// Exit with code 1 after the queued diagnostics have reached the OS. The
/// writes are queued on the shared output chain, so `process.exit` cannot drop
/// them; `panic()` after it only satisfies the type checker (`exit` never
/// returns).
async fn[T] fatal(message : String) -> T {
  write_stderr(message)
  @env.exit(1)
}
