///|
/// Validated configuration for one local MCP server launched over stdio.
pub(all) struct LocalMcpServerConfig {
  name : String
  description : String
  enabled : Bool
  /// Per-request timeout in seconds; defaults to 60.
  timeout_seconds : Double
  command : String
  args : Array[String]
  env : Map[String, String]
  cwd : String?
  /// Exposure of the server's tools; defaults to `Codemode`.
  exposure : @mcp.McpExposure
  /// Per-tool exposure overrides keyed by tool name or `*` pattern.
  tool_exposure : Map[String, @mcp.McpExposure]
}
