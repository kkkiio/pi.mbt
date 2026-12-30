///|
/// Isolated config, session, XDG, temp, and workspace directories for one test.
priv struct Sandbox {
  root : String
  config_dir : String
  session_dir : String
  xdg_config : String
  tmp : String
  home : String
  workspace : String
}

///|
fn new_sandbox(prefix : String) -> Sandbox raise {
  let root = @xfs.create_temp_dir(prefix)
  let config_dir = root + "/config"
  let session_dir = root + "/sessions"
  let xdg_config = root + "/xdg"
  let tmp = root + "/tmp"
  let home = root + "/home"
  let workspace = root + "/workspace"
  for dir in [config_dir, session_dir, xdg_config, tmp, home, workspace] {
    @xfs.create_dir(dir)
  }
  { root, config_dir, session_dir, xdg_config, tmp, home, workspace, }
}

///|
fn Sandbox::drop(self : Sandbox) -> Unit {
  @xfs.remove_dir(self.root) catch {
    _ => ()
  }
}

///|
/// Environment that isolates the child from the developer machine and points
/// the deepseek provider at base_url.
fn Sandbox::env(self : Sandbox, base_url : String) -> Map[String, String] {
  {
    "PIM_CONFIG_DIR": self.config_dir,
    "PIM_SESSION_DIR": self.session_dir,
    "XDG_CONFIG_HOME": self.xdg_config,
    "TMPDIR": self.tmp,
    "HOME": self.home,
    "PIM_TOOLS": "bash,codemode,web_search,web_fetch",
    "PIM_PROVIDER": "",
    "PIM_MODEL": "",
    "PIM_THINKING": "",
    "DEEPSEEK_API_KEY": "offline-fixture-key",
    "DEEPSEEK_BASE_URL": base_url,
  }
}

///|
fn write_mcp_config(path : String, json : Json) -> Unit raise {
  @xfs.create_dir(path)
  @xfs.write_bytes_file(path + "/mcp.json", @utf8.encode(json.stringify()))
}
