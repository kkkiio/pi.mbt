///|
/// True when the end-to-end suite is enabled with PIM_E2E=1.
fn e2e_enabled() -> Bool {
  @env.get_env_var("PIM_E2E") == Some("1")
}

///|
/// Repository root; moon test runs with the module root as the working directory.
fn repo_root() -> String {
  match @env.get_env_var("PIM_REPO_ROOT") {
    Some(root) if root != "" => root
    _ => @env.current_dir().unwrap_or(".")
  }
}

///|
/// Path of the built pim executable; fails with a build hint when it is missing.
fn pim_bin() -> String raise {
  let path = match @env.get_env_var("PIM_BIN") {
    Some(path) if path != "" => path
    _ => repo_root() + "/_build/native/debug/build/cmd/pim/pim.exe"
  }
  if !@xfs.path_exists(path) {
    fail("pim binary not found at \{path}; run moon build")
  }
  path
}
