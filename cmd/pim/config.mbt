///|
/// `pim` 的用户配置目录解析与凭证读取。
///
/// 环境变量的值为空时，视同未设置(例如`DEEPSEEK_API_KEY=` 是没配)
/// 认证配置优先级:
/// 1. 文件 auth.json` 
/// 2. 环境变量`DEEPSEEK_API_KEY`

///|
suberror AuthConfigError {
  AuthConfigError(String)
}

///|
/// 配置目录:`PIM_CONFIG_DIR` 覆盖,默认 `~/.pim`。
fn config_dir() -> String {
  match @env.get_env_var("PIM_CONFIG_DIR") {
    Some(dir) if !dir.is_empty() => dir
    _ => "\{@xfs.home_dir()}/.pim"
  }
}

///|
fn auth_json_path() -> String {
  "\{config_dir()}/auth.json"
}

///|
/// 展示用路径:落在 home 下的简化成 `~/...`。
fn display_path(path : String) -> String {
  match path.strip_prefix("\{@xfs.home_dir()}/") {
    Some(rest) => "~/\{rest}"
    None => path
  }
}

///|
fn not_an_api_key_message(path : String, provider_id : String) -> String {
  "\{display_path(path)}: \"\{provider_id}\" is not an api_key credential (expected {\"type\": \"api_key\", \"key\": \"sk-...\"})"
}

///|
fn provider_env_name(provider_id : String) -> String {
  match provider_id {
    "opencode" | "opencode-go" => "OPENCODE_API_KEY"
    _ => "DEEPSEEK_API_KEY"
  }
}

///|
fn provider_display_name(provider_id : String) -> String {
  match provider_id {
    "opencode" => "OpenCode"
    "opencode-go" => "OpenCode Go"
    _ => "DeepSeek"
  }
}

///|
fn missing_api_key_message(provider_id : String) -> String {
  let name = provider_display_name(provider_id)
  let env_name = provider_env_name(provider_id)
  "no \{name} API key (set \{env_name}, or add a \"\{provider_id}\" entry to \{display_path(auth_json_path())})"
}

///|
fn read_auth_api_key(provider_id : String) -> String? raise AuthConfigError {
  let path = auth_json_path()
  if !@xfs.path_exists(path) {
    return None
  }
  let text = @xfs.read_text_file(path) catch {
    err => raise AuthConfigError("cannot read \{display_path(path)}: \{err}")
  }
  let json = @json.parse(text) catch {
    err =>
      raise AuthConfigError("\{display_path(path)} is not valid JSON: \{err}")
  }
  let entries = match json {
    Object(entries) => entries
    _ =>
      raise AuthConfigError(
        "\{display_path(path)} must be a JSON object keyed by provider id",
      )
  }
  match entries.get(provider_id) {
    None => None
    Some(entry) =>
      match entry {
        // 文档要求 {"type": "api_key", "key": "sk-..."}。只看 key 非空
        // 会把 oauth 之类的错误条目当 API key 用,还压掉了环境变量回落,
        // 所以先验 type 再接受 key。
        Object(fields) =>
          match (fields.get("type"), fields.get("key")) {
            (Some(String("api_key")), Some(String(key))) if !key.is_empty() =>
              Some(key)
            _ =>
              raise AuthConfigError(not_an_api_key_message(path, provider_id))
          }
        _ => raise AuthConfigError(not_an_api_key_message(path, provider_id))
      }
  }
}

///|
fn resolve_provider_api_key(
  provider_id : String,
) -> String? raise AuthConfigError {
  let from_file = match read_auth_api_key(provider_id) {
    Some(key) => Some(key)
    None =>
      if provider_id == "opencode-go" {
        read_auth_api_key("opencode")
      } else {
        None
      }
  }
  match from_file {
    Some(key) => Some(key)
    None =>
      match @env.get_env_var(provider_env_name(provider_id)) {
        Some(key) if !key.is_empty() => Some(key)
        _ => None
      }
  }
}

///|
/// 把 cwd 转成安全的目录名,与 pi `getDefaultSessionDir` 同规则:
/// 去掉前导分隔符,再把 `/ \ :` 换成 `-`,外包一层 `--`。
fn encode_cwd(cwd : String) -> String {
  let chars = cwd.to_array()
  let mut start = 0
  while start < chars.length() && (chars[start] == '/' || chars[start] == '\\') {
    start += 1
  }
  let out = StringBuilder()
  for i in start..<chars.length() {
    match chars[i] {
      '/' | '\\' | ':' => out.write_string("-")
      c => out.write_char(c)
    }
  }
  "--\{out.to_string()}--"
}

///|
/// 默认会话目录:`<config_dir>/sessions/--<cwd 转义>--`。
/// 未显式给 `--session-dir` / `PIM_SESSION_DIR` 时,会话按 cwd 分桶落盘。
fn default_session_dir(cwd : String) -> String {
  "\{config_dir()}/sessions/\{encode_cwd(cwd)}"
}

///|
/// Lists session directories that can be scanned for unscoped session listing.
fn list_session_dirs(session_dir_override : String?) -> Array[String] {
  match session_dir_override {
    Some(dir) => [dir]
    None => {
      let base = "\{config_dir()}/sessions"
      let dirs : Array[String] = []
      let names = @xfs.read_dir(base) catch { _ => return dirs }
      for name in names {
        dirs.push("\{base}/\{name}")
      }
      dirs
    }
  }
}

///|
suberror PimConfigError {
  PimConfigError(String)
}

///|
fn config_json_path() -> String {
  "\{config_dir()}/config.json"
}

///|
fn positive_int_env(name : String) -> Int32? raise PimConfigError {
  match @env.get_env_var(name) {
    Some(raw) if !raw.trim().is_empty() => {
      let value = @string.parse_int(raw.trim()) catch { _ => 0 }
      guard value > 0 else {
        raise PimConfigError(
          "\{name} must be a positive integer (got '\{raw}')",
        )
      }
      Some(value)
    }
    _ => None
  }
}

///|
fn read_config_bash_background_after_s() -> Int32? raise PimConfigError {
  let path = config_json_path()
  if !@xfs.path_exists(path) {
    return None
  }
  let text = @xfs.read_text_file(path) catch {
    err => raise PimConfigError("cannot read \{display_path(path)}: \{err}")
  }
  let json = @json.parse(text) catch {
    err =>
      raise PimConfigError("\{display_path(path)} is not valid JSON: \{err}")
  }
  guard json is Object(root) else {
    raise PimConfigError("\{display_path(path)} must be a JSON object")
  }
  match root.get("bash") {
    None => None
    Some(bash) =>
      match bash {
        Object(section) =>
          match section.get("background_after_s") {
            None => None
            Some(Number(value, ..)) if value > 0.0 &&
              value == value.to_int().to_double() => Some(value.to_int())
            Some(_) =>
              raise PimConfigError(
                "\{display_path(path)}: bash.background_after_s must be a positive integer",
              )
          }
        _ =>
          raise PimConfigError("\{display_path(path)}: bash must be an object")
      }
  }
}

///|
fn bash_background_after_s() -> Int32 raise PimConfigError {
  match positive_int_env("PIM_BASH_BACKGROUND_AFTER_S") {
    Some(value) => return value
    None => ()
  }
  match read_config_bash_background_after_s() {
    Some(value) => return value
    None => ()
  }
  300
}

///|
struct CuaReplConfig {
  enabled : Bool
  codex_home : String?
  app_path : String?
}

///|
fn empty_cua_repl_config() -> CuaReplConfig {
  { enabled: false, codex_home: None, app_path: None, }
}

///|
fn optional_config_string(
  section : Map[String, Json],
  key : String,
  path : String,
) -> String? raise PimConfigError {
  match section.get(key) {
    None => None
    Some(String(value)) if !value.trim().is_empty() => Some(value)
    Some(String(_)) => None
    Some(_) =>
      raise PimConfigError(
        "\{display_path(path)}: cuaRepl.\{key} must be a string",
      )
  }
}

///|
fn read_config_cua_repl() -> CuaReplConfig raise PimConfigError {
  let path = config_json_path()
  if !@xfs.path_exists(path) {
    return empty_cua_repl_config()
  }
  let text = @xfs.read_text_file(path) catch {
    err => raise PimConfigError("cannot read \{display_path(path)}: \{err}")
  }
  let json = @json.parse(text) catch {
    err =>
      raise PimConfigError("\{display_path(path)} is not valid JSON: \{err}")
  }
  guard json is Object(root) else {
    raise PimConfigError("\{display_path(path)} must be a JSON object")
  }
  match root.get("cuaRepl") {
    None => empty_cua_repl_config()
    Some(Object(section)) => {
      let enabled = match section.get("enabled") {
        None => false
        Some(True) => true
        Some(False) => false
        Some(_) =>
          raise PimConfigError(
            "\{display_path(path)}: cuaRepl.enabled must be a boolean",
          )
      }
      let codex_home = optional_config_string(section, "codex_home", path)
      let app_path = optional_config_string(section, "app_path", path)
      { enabled, codex_home, app_path, }
    }
    Some(_) =>
      raise PimConfigError("\{display_path(path)}: cuaRepl must be an object")
  }
}

///|
fn cua_repl_config() -> CuaReplConfig raise PimConfigError {
  let config = read_config_cua_repl()
  match @env.get_env_var("PIM_CUA_REPL") {
    Some(raw) if !raw.trim().is_empty() =>
      match raw.trim() {
        "1" | "true" | "TRUE" | "yes" => { ..config, enabled: true, }
        "0" | "false" | "FALSE" | "no" => { ..config, enabled: false, }
        _ => raise PimConfigError("PIM_CUA_REPL must be 1/0 (got '\{raw}')")
      }
    _ => config
  }
}
