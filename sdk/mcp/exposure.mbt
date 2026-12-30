///|
/// How an MCP server's tools reach the model: `Codemode` keeps them callable
/// only from codemode scripts, `Deferred` leaves them undeclared until loaded,
/// `Direct` declares them to the model, and `Hidden` makes them unreachable.
#derive(Eq, Debug)
pub(all) enum McpExposure {
  Codemode
  Deferred
  Direct
  Hidden
}

///|
/// Maps an MCP exposure to the tool exposure used by the tool registry.
pub fn McpExposure::to_tool_exposure(self : McpExposure) -> @tools.ToolExposure {
  match self {
    Codemode => @tools.ToolExposure::Codemode
    Deferred => @tools.ToolExposure::Deferred
    Direct => @tools.ToolExposure::Direct
    Hidden => @tools.ToolExposure::Hidden
  }
}

///|
/// Matches `name` against a tool name pattern where `*` matches any characters.
fn exposure_pattern_matches(pattern : String, name : String) -> Bool {
  let parts = pattern.split("*").collect()
  if parts.length() == 1 {
    return parts[0] == name
  }
  let mut rest = name
  let first = parts[0]
  if !first.is_empty() {
    match rest.strip_prefix(first) {
      Some(tail) => rest = tail.to_owned()
      None => return false
    }
  }
  for i = 1; i < parts.length() - 1; i = i + 1 {
    let part = parts[i]
    if part.is_empty() {
      continue
    }
    match rest.find(part) {
      Some(index) => rest = rest[index + part.length():].to_owned()
      None => return false
    }
  }
  let last = parts[parts.length() - 1]
  last.is_empty() || rest.has_suffix(last)
}

///|
/// Resolves the exposure for one tool. An exact tool name in `tool_exposures`
/// wins over `*` patterns; among patterns the first match in iteration order
/// wins; otherwise the server-level `exposure` applies.
pub fn resolve_mcp_tool_exposure(
  exposure~ : McpExposure,
  tool_exposures~ : Map[String, McpExposure],
  tool_name~ : String,
) -> McpExposure {
  match tool_exposures.get(tool_name) {
    Some(chosen) => return chosen
    None => ()
  }
  for pattern, chosen in tool_exposures {
    if pattern.contains("*") && exposure_pattern_matches(pattern, tool_name) {
      return chosen
    }
  }
  exposure
}
