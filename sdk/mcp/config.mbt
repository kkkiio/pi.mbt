///|
/// Transport settings for an MCP server.
pub(all) enum McpTransport {
  /// stdio server started from `command` with `args`, `env`, and optional `cwd`.
  Stdio(
    command~ : String,
    args~ : Array[String],
    env~ : Map[String, String],
    cwd~ : String?,
  )
  /// Streamable HTTP server addressed by `url` with optional `headers`.
  Http(url~ : String, headers~ : Array[(String, String)])
}

///|
/// Validated configuration for one MCP server.
pub(all) struct McpServerConfig {
  name : String
  description : String
  enabled : Bool
  /// Per-request timeout in seconds; defaults to 60.
  timeout_seconds : Double
  transport : McpTransport
}

///|
/// Result of loading user and project MCP configuration files.
pub(all) struct McpConfig {
  servers : Array[McpServerConfig]
  errors : Array[String]
}

///|
priv suberror McpConfigError {
  McpConfigError(String)
}

///|
fn config_error(message : String) -> McpConfigError {
  McpConfigError(message)
}

///|
fn is_valid_server_name(name : String) -> Bool {
  if name.is_empty() {
    return false
  }
  for c in name {
    if !(c is ('A'..<='Z' | 'a'..<='z' | '0'..<='9' | '_' | '-')) {
      return false
    }
  }
  true
}

///|
fn env_name_start(c : Char) -> Bool {
  c is ('A'..<='Z' | 'a'..<='z' | '_')
}

///|
fn env_name_char(c : Char) -> Bool {
  c is ('A'..<='Z' | 'a'..<='z' | '0'..<='9' | '_')
}

///|
fn expand_env_value(
  value : String,
  context : String,
) -> String raise McpConfigError {
  let chars = value.to_array()
  let out = StringBuilder()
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
        let valid = name.length() > 0 &&
          env_name_start(chars[i + 2]) &&
          name.to_array().iter().all(env_name_char)
        if valid {
          match @env.get_env_var(name) {
            Some(resolved) if !resolved.is_empty() => {
              out.write_string(resolved)
              i = end + 1
              continue
            }
            _ =>
              raise config_error(
                "\{context}: environment variable \{name} is not set",
              )
          }
        }
      }
    }
    out.write_char(chars[i])
    i += 1
  }
  out.to_string()
}

///|
fn expand_home(path : String) -> String {
  let home = match @env.get_env_var("HOME") {
    Some(home) if !home.is_empty() => home
    _ => ""
  }
  if home.is_empty() {
    return path
  }
  if path == "~" {
    home
  } else if path.has_prefix("~/") {
    home + path[1:].to_owned()
  } else {
    path
  }
}

///|
fn join_path(base : String, path : String) -> String {
  if path.has_prefix("/") || base.is_empty() {
    path
  } else if base.has_suffix("/") {
    base + path
  } else {
    base + "/" + path
  }
}

///|
fn patch_string(
  entry : Map[String, Json],
  key : String,
  default : String,
) -> String raise McpConfigError {
  match entry.get(key) {
    None => default
    Some(String(value)) => value
    Some(_) => raise config_error("\{key} must be a string")
  }
}

///|
fn patch_bool(
  entry : Map[String, Json],
  key : String,
  default : Bool,
) -> Bool raise McpConfigError {
  match entry.get(key) {
    None => default
    Some(True) => true
    Some(False) => false
    Some(_) => raise config_error("\{key} must be a boolean")
  }
}

///|
fn patch_timeout(
  entry : Map[String, Json],
  default : Double,
) -> Double raise McpConfigError {
  match entry.get("timeout") {
    None => default
    Some(Number(value, ..)) if value > 0.0 => value
    Some(_) =>
      raise config_error("timeout must be a positive number of seconds")
  }
}

///|
fn parse_string_map(
  entry : Map[String, Json],
  key : String,
  expand : Bool,
  context : String,
) -> Map[String, String] raise McpConfigError {
  let result : Map[String, String] = Map([])
  match entry.get(key) {
    None => ()
    Some(Object(fields)) =>
      for name, value in fields {
        match value {
          String(text) => {
            let resolved = if expand {
              expand_env_value(text, "\{context} \{key} \"\{name}\"")
            } else {
              text
            }
            result.set(name, resolved)
          }
          _ => raise config_error("\{key} must map names to strings")
        }
      }
    Some(_) => raise config_error("\{key} must map names to strings")
  }
  result
}

///|
fn parse_args(entry : Map[String, Json]) -> Array[String] raise McpConfigError {
  match entry.get("args") {
    None => []
    Some(Array(items)) => {
      let args : Array[String] = []
      for item in items {
        match item {
          String(value) => args.push(expand_home(value))
          _ => raise config_error("args must be an array of strings")
        }
      }
      args
    }
    Some(_) => raise config_error("args must be an array of strings")
  }
}

///|
fn parse_transport(
  entry : Map[String, Json],
  cwd : String,
  context : String,
) -> McpTransport raise McpConfigError {
  let kind = match entry.get("type") {
    None => None
    Some(String(kind)) =>
      if kind is ("stdio" | "http" | "streamable-http") {
        Some(kind)
      } else if kind == "sse" {
        raise config_error(
          "legacy SSE transport is not supported; use the streamable HTTP URL",
        )
      } else {
        raise config_error(
          "type must be \"stdio\", \"http\", or \"streamable-http\"",
        )
      }
    Some(_) => raise config_error("type must be a string")
  }
  let url : String? = match entry.get("url") {
    None => None
    Some(String(value)) => Some(value)
    Some(_) => raise config_error("url must be a string")
  }
  let command : String? = match entry.get("command") {
    None => None
    Some(String(value)) => Some(value)
    Some(_) => raise config_error("command must be a string")
  }
  let wants_http = match kind {
    Some("http" | "streamable-http") => true
    Some("stdio") => false
    _ => url is Some(_)
  }
  if wants_http {
    guard url is Some(url) && !url.is_empty() else {
      raise config_error("needs a non-empty \"url\"")
    }
    if !(url.has_prefix("http://") || url.has_prefix("https://")) {
      raise config_error("url must be an http or https URL")
    }
    let headers = parse_string_map(entry, "headers", true, context)
    let pairs : Array[(String, String)] = []
    for name, value in headers {
      pairs.push((name, value))
    }
    McpTransport::Http(url~, headers=pairs)
  } else {
    guard command is Some(command) && !command.is_empty() else {
      raise config_error("needs a non-empty \"command\"")
    }
    let args = parse_args(entry)
    let env = parse_string_map(entry, "env", true, context)
    let configured_cwd = match entry.get("cwd") {
      None => None
      Some(String(value)) => Some(value)
      Some(_) => raise config_error("cwd must be a string")
    }
    let resolved_cwd = match configured_cwd {
      None | Some("") => cwd
      Some(value) => join_path(cwd, expand_home(value))
    }
    let stdio_cwd = if resolved_cwd.is_empty() {
      None
    } else {
      Some(resolved_cwd)
    }
    McpTransport::Stdio(
      command=expand_home(command),
      args~,
      env~,
      cwd=stdio_cwd,
    )
  }
}

///|
fn parse_server_config(
  name : String,
  raw : Json,
  scope : String,
  base : McpServerConfig?,
  cwd : String,
) -> McpServerConfig raise McpConfigError {
  guard is_valid_server_name(name) else {
    raise config_error(
      "server \"\{name}\": invalid server name (use letters, digits, \"_\" and \"-\")",
    )
  }
  guard raw is Object(entry) else {
    raise config_error("server \"\{name}\": must be an object")
  }
  let is_override = scope == "project" &&
    !entry.contains("command") &&
    !entry.contains("url") &&
    !entry.contains("type")
  if is_override {
    guard base is Some(base) else {
      raise config_error(
        "server \"\{name}\": needs \"command\" or \"url\", or a global server to override",
      )
    }
    let enabled = patch_bool(entry, "enabled", base.enabled) catch {
      McpConfigError(message) =>
        raise config_error("server \"\{name}\": \{message}")
    }
    let description = patch_string(entry, "description", base.description) catch {
      McpConfigError(message) =>
        raise config_error("server \"\{name}\": \{message}")
    }
    let timeout_seconds = patch_timeout(entry, base.timeout_seconds) catch {
      McpConfigError(message) =>
        raise config_error("server \"\{name}\": \{message}")
    }
    return { ..base, enabled, description, timeout_seconds, }
  }
  let context = "server \"\{name}\""
  let enabled = patch_bool(entry, "enabled", true) catch {
    McpConfigError(message) => raise config_error("\{context}: \{message}")
  }
  let description = patch_string(entry, "description", "") catch {
    McpConfigError(message) => raise config_error("\{context}: \{message}")
  }
  let timeout_seconds = patch_timeout(entry, 60.0) catch {
    McpConfigError(message) => raise config_error("\{context}: \{message}")
  }
  let transport = parse_transport(entry, cwd, context) catch {
    McpConfigError(message) =>
      if message.has_prefix(context) {
        raise config_error(message)
      } else {
        raise config_error("\{context}: \{message}")
      }
  }
  { name, description, enabled, timeout_seconds, transport, }
}

///|
fn read_mcp_config_file(
  path : String,
  scope : String,
  cwd : String,
  order : Array[String],
  servers : Map[String, McpServerConfig],
  errors : Array[String],
) -> Unit {
  if !@xfs.path_exists(path) {
    return
  }
  let text = @xfs.read_file_to_string(path) catch {
    @xfs.IOError(message) => {
      errors.push("\{path}: \{message}")
      return
    }
  }
  let text = match text.strip_prefix("\u{FEFF}") {
    Some(rest) => rest.to_owned()
    None => text
  }
  let parsed = @json.parse(text) catch {
    err => {
      errors.push("\{path}: \{err}")
      return
    }
  }
  guard parsed is Object(root) else {
    errors.push("\{path}: expected an object with an \"mcpServers\" object")
    return
  }
  let entries = match root.get("mcpServers") {
    None => return
    Some(Object(entries)) => entries
    Some(_) => {
      errors.push("\{path}: expected an object with an \"mcpServers\" object")
      return
    }
  }
  for name, raw in entries {
    let base = servers.get(name)
    let config = parse_server_config(name, raw, scope, base, cwd) catch {
      McpConfigError(message) => {
        errors.push("\{path}: \{message}")
        continue
      }
    }
    if !servers.contains(name) {
      order.push(name)
    }
    servers.set(name, config)
  }
}

///|
/// Loads `mcp.json` from `config_dir` and then `<cwd>/.pim/mcp.json`.
///
/// Project entries replace user entries with the same name; a project entry
/// without `command`, `url`, or `type` overrides only enabled/description/timeout
/// of the user entry. Disabled entries are skipped; invalid entries and files
/// are reported in `errors` without blocking other servers.
pub fn load_mcp_config(config_dir~ : String, cwd~ : String) -> McpConfig {
  let order : Array[String] = []
  let servers : Map[String, McpServerConfig] = Map([])
  let errors : Array[String] = []
  read_mcp_config_file(
    "\{config_dir}/mcp.json",
    "global",
    cwd,
    order,
    servers,
    errors,
  )
  read_mcp_config_file(
    "\{cwd}/.pim/mcp.json",
    "project",
    cwd,
    order,
    servers,
    errors,
  )
  let enabled : Array[McpServerConfig] = []
  for name in order {
    guard servers.get(name) is Some(config) else { continue }
    if config.enabled {
      enabled.push(config)
    }
  }
  { servers: enabled, errors, }
}
