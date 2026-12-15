///|
/// Returns the sanitized provider tool name for an MCP tool.
///
/// `server` and `tool` are the raw MCP names; characters outside
/// `[A-Za-z0-9_]` become `_`. Names longer than 64 characters or rejected by
/// `is_taken` get a deterministic eight-hex-character SHA-256 suffix.
pub fn create_mcp_tool_name(
  server : String,
  tool : String,
  is_taken~ : (String) -> Bool = fn(_name) { false },
) -> String {
  let raw = "mcp__" + server + "__" + tool
  let builder = StringBuilder()
  for c in raw {
    if c is ('A'..<='Z' | 'a'..<='z' | '0'..<='9' | '_') {
      builder.write_char(c)
    } else {
      builder.write_char('_')
    }
  }
  let name = builder.to_string()
  let max_length : Int32 = 64
  if name.length() <= max_length && !is_taken(name) {
    return name
  }
  let digest = @crypto.bytes_to_hex_string(
    @crypto.sha256(@utf8.encode(server + "\u{0}" + tool)),
  )
  let hash = digest[:8].to_owned()
  let prefix_length = max_length - hash.length() - 1
  name[:prefix_length].to_owned() + "_" + hash
}
