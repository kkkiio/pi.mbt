///|
/// Resolve `path` against `cwd` for a workspace file tool: `~` expands to the
/// home directory, absolute paths stay as-is, and anything else joins `cwd`.
pub fn resolve_to_cwd(path : String, cwd : String) -> String {
  let expanded = if path == "~" {
    "\{@xfs.home_dir()}"
  } else if path.has_prefix("~/") {
    "\{@xfs.home_dir()}\{path[1:]}"
  } else {
    path
  }
  if expanded.has_prefix("/") {
    return expanded
  }
  if cwd.is_empty() || cwd.has_suffix("/") {
    "\{cwd}\{expanded}"
  } else {
    "\{cwd}/\{expanded}"
  }
}

///|
/// The directory part of `path`: everything before the last separator, `/` for
/// top-level paths, and an empty string when there is no separator.
pub fn parent_dir(path : String) -> String {
  let trimmed = if path.length() > 1 && path.has_suffix("/") {
    path[:path.length() - 1].to_owned()
  } else {
    path
  }
  match trimmed.rev_split_once("/") {
    None => ""
    Some(("", _)) => "/"
    Some((parent, _)) => parent.to_owned()
  }
}
