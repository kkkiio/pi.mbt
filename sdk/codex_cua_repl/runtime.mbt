///|
pub suberror CuaReplError {
  CuaReplError(String)
}

///|
pub(all) enum CuaReplShimMode {
  /// Launch `node_repl` through ChatGPT.app's signed node as parent.
  Inline
  /// Launch `node_repl` directly (for local diagnostics).
  Direct
}

///|
pub(all) struct CuaReplOptions {
  app_path : String?
  codex_home : String?
  chrome_only_backends : Bool
  timeout_seconds : Double
  shim_mode : CuaReplShimMode
  env_overrides : Map[String, String]
  on_error : async (String) -> Unit
}

///|
pub fn CuaReplOptions::new(
  app_path~ : String? = None,
  codex_home~ : String? = None,
  chrome_only_backends~ : Bool = true,
  timeout_seconds~ : Double = 120.0,
  shim_mode~ : CuaReplShimMode = CuaReplShimMode::Inline,
  env_overrides~ : Map[String, String] = Map([]),
  on_error~ : async (String) -> Unit = async fn(_) { @async.pause() },
) -> CuaReplOptions {
  {
    app_path,
    codex_home,
    chrome_only_backends,
    timeout_seconds,
    shim_mode,
    env_overrides,
    on_error,
  }
}

///|
pub struct CuaReplRuntime {
  node_path : String
  node_repl_path : String
  args : Array[String]
  env : Map[String, String]
  plugin_version : String?
}

///|
let shim_script : String =
  #|const {spawn} = require("node:child_process");
  #|const child = spawn(process.argv[1], process.argv.slice(2), {stdio: "inherit"});
  #|for (const signal of ["SIGINT", "SIGTERM", "SIGHUP"]) {
  #|  process.on(signal, () => { try { child.kill(signal); } catch (_) {} });
  #|}
  #|child.on("error", () => process.exit(1));
  #|child.on("exit", (code, signal) => process.exit(signal ? 1 : (code ?? 0)));

///|
fn default_app_path() -> String {
  match @env.get_env_var("PIM_CHATGPT_APP_PATH") {
    Some(value) if !value.trim().is_empty() => value
    _ => "/Applications/ChatGPT.app"
  }
}

///|
fn resolve_app_path(options : CuaReplOptions) -> String {
  match options.app_path {
    Some(value) if !value.trim().is_empty() => value
    _ => default_app_path()
  }
}

///|
fn resolve_codex_home(options : CuaReplOptions) -> String {
  match options.codex_home {
    Some(value) if !value.trim().is_empty() => value
    _ =>
      match @env.get_env_var("CODEX_HOME") {
        Some(value) if !value.trim().is_empty() => value
        _ => @xfs.home_dir() + "/.codex"
      }
  }
}

///|
fn app_node_path(app_path : String) -> String {
  app_path + "/Contents/Resources/cua_node/bin/node"
}

///|
fn app_node_repl_path(app_path : String) -> String {
  app_path + "/Contents/Resources/cua_node/bin/node_repl"
}

///|
fn parse_version_parts(version : String) -> Array[Int32] {
  let parts : Array[Int32] = []
  for part in version.split(".").collect() {
    parts.push(@string.parse_int(part) catch { _ => 0 })
  }
  parts
}

///|
fn version_newer(candidate : String, current : String) -> Bool {
  let left = parse_version_parts(candidate)
  let right = parse_version_parts(current)
  let mut length = left.length()
  if right.length() > length {
    length = right.length()
  }
  for i in 0..<length {
    let a = if i < left.length() { left[i] } else { 0 }
    let b = if i < right.length() { right[i] } else { 0 }
    if a != b {
      return a > b
    }
  }
  false
}

///|
fn json_string_field(json : Json, key : String) -> String? {
  match json {
    Object(fields) =>
      match fields.get(key) {
        Some(String(value)) => Some(value)
        _ => None
      }
    _ => None
  }
}

///|
fn parse_args_field(json : Json) -> Array[String] {
  let args : Array[String] = []
  match json {
    Object(fields) =>
      match fields.get("args") {
        Some(Array(items)) =>
          for item in items {
            match item {
              String(value) => args.push(value)
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  args
}

///|
fn parse_env_field(json : Json) -> Map[String, String] {
  let env : Map[String, String] = Map([])
  match json {
    Object(fields) =>
      match fields.get("env") {
        Some(Object(values)) =>
          for name, value in values {
            match value {
              String(text) => env.set(name, expand_env_placeholders(text))
              _ => ()
            }
          }
        _ => ()
      }
    _ => ()
  }
  env
}

///|
fn expand_env_placeholders(value : String) -> String {
  let out = StringBuilder()
  let chars = value.to_array()
  let mut i = 0
  while i < chars.length() {
    if chars[i] == '$' && i + 1 < chars.length() && chars[i + 1] == '{' {
      let mut end = i + 2
      while end < chars.length() && chars[end] != '}' {
        end += 1
      }
      if end < chars.length() {
        let name_builder = StringBuilder()
        let mut j = i + 2
        while j < end {
          name_builder.write_char(chars[j])
          j += 1
        }
        let name = name_builder.to_string()
        match @env.get_env_var(name) {
          Some(resolved) if !resolved.is_empty() => {
            out.write_string(resolved)
            i = end + 1
            continue
          }
          _ => ()
        }
      }
    }
    out.write_char(chars[i])
    i += 1
  }
  out.to_string()
}

///|
fn filter_args(args : Array[String]) -> Array[String] {
  let filtered : Array[String] = []
  for arg in args {
    if arg == "--require-browser-access" ||
      arg.has_prefix("--require-browser-access=") {
      continue
    }
    filtered.push(arg)
  }
  filtered
}

///|
fn assemble_env(
  config_env : Map[String, String],
  node_path : String,
  codex_home : String,
  options : CuaReplOptions,
) -> Map[String, String] {
  let env : Map[String, String] = Map([])
  for name, value in config_env {
    env.set(name, value)
  }
  if options.chrome_only_backends {
    env.set("BROWSER_USE_AVAILABLE_BACKENDS", "chrome")
  }
  if !env.contains("CUA_REPL_ENABLED_SURFACES") {
    env.set("CUA_REPL_ENABLED_SURFACES", "browser,computer")
  }
  env.set("NODE_REPL_NODE_PATH", node_path)
  if !env.contains("CODEX_HOME") {
    env.set("CODEX_HOME", codex_home)
  }
  for name, value in options.env_overrides {
    env.set(name, value)
  }
  env
}

///|
fn find_plugin_server(codex_home : String) -> (String, Json)? {
  let base = codex_home + "/plugins/cache/openai-bundled/unified-computer-use"
  let entries = @xfs.read_dir(base) catch { _ => return None }
  let mut best_version : String? = None
  for name in entries {
    let config_path = base + "/" + name + "/.mcp.json"
    if !@xfs.is_regular_file(config_path) {
      continue
    }
    match best_version {
      Some(current) =>
        if version_newer(name, current) {
          best_version = Some(name)
        }
      None => best_version = Some(name)
    }
  }
  match best_version {
    None => None
    Some(version) => {
      let path = base + "/" + version + "/.mcp.json"
      let text = @xfs.read_text_file(path) catch { _ => return None }
      let json = @json.parse(text) catch { _ => return None }
      match json {
        Object(root) =>
          match root.get("mcpServers") {
            Some(Object(servers)) =>
              match servers.get("cua_repl") {
                Some(Object(server)) => Some((version, Json::object(server)))
                _ => None
              }
            _ => None
          }
        _ => None
      }
    }
  }
}

///|
pub fn discover_runtime(
  options? : CuaReplOptions,
) -> CuaReplRuntime raise CuaReplError {
  let options = match options {
    Some(options) => options
    None => CuaReplOptions::new()
  }
  let app_path = resolve_app_path(options)
  let codex_home = resolve_codex_home(options)
  let node_path = app_node_path(app_path)
  let default_node_repl = app_node_repl_path(app_path)
  let (plugin_version, server) = match find_plugin_server(codex_home) {
    Some(found) => {
      let (version, server) = found
      (Some(version), Some(server))
    }
    None => (None, None)
  }
  let node_repl_path = match server {
    Some(server) =>
      match json_string_field(server, "command") {
        Some(command) if !command.trim().is_empty() => command
        _ => default_node_repl
      }
    None => default_node_repl
  }
  let raw_args = match server {
    Some(server) => parse_args_field(server)
    None => []
  }
  let config_env = match server {
    Some(server) => parse_env_field(server)
    None => Map([])
  }
  if !@xfs.is_regular_file(node_repl_path) {
    raise CuaReplError("cua_repl node_repl not found at \{node_repl_path}")
  }
  if options.shim_mode is CuaReplShimMode::Inline &&
    !@xfs.is_regular_file(node_path) {
    raise CuaReplError("cua_repl node not found at \{node_path}")
  }
  let env = assemble_env(config_env, node_path, codex_home, options)
  {
    node_path,
    node_repl_path,
    args: filter_args(raw_args),
    env,
    plugin_version,
  }
}

///|
pub fn stdio_command(
  runtime : CuaReplRuntime,
  shim_mode~ : CuaReplShimMode = CuaReplShimMode::Inline,
) -> (String, Array[String]) {
  match shim_mode {
    Direct => (runtime.node_repl_path, runtime.args.copy())
    Inline => {
      let args : Array[String] = [
        "-e",
        shim_script,
        "--",
        runtime.node_repl_path,
      ]
      args.append(runtime.args)
      (runtime.node_path, args)
    }
  }
}
