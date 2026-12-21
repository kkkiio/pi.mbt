///|
/// The outcome of a hosted tool call, stored in assistant content right
/// after the call. `result` is the verbatim provider item; same-provider
/// history replay pushes it back unchanged.
#derive(Debug)
pub(all) struct HostedToolResult {
  tool_call_id : String
  tool_name : String
  result : Json
}
