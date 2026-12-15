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
}
