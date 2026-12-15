///|
/// Validated configuration for one remote MCP server reached over streamable HTTP.
pub(all) struct RemoteMcpServerConfig {
  name : String
  description : String
  enabled : Bool
  /// Per-request timeout in seconds; defaults to 60.
  timeout_seconds : Double
  url : String
  headers : Array[(String, String)]
}
