///|
test "mcp tool names sanitize invalid characters" {
  assert_eq(
    @mcp.create_mcp_tool_name("docs-server", "search.docs"),
    "mcp__docs_server__search_docs",
  )
}

///|
test "mcp tool names shorten long names with a deterministic hash suffix" {
  let tool = "x".repeat(100)
  let first = @mcp.create_mcp_tool_name("server", tool)
  let second = @mcp.create_mcp_tool_name("server", tool)
  assert_eq(first, second)
  assert_eq(first.length(), 64)
  assert_true(first.has_prefix("mcp__server__xxx"))
  assert_true(first.contains("_"))
  let other = @mcp.create_mcp_tool_name("server", tool + "y")
  assert_true(other != first)
  assert_eq(other.length(), 64)
}

///|
test "mcp tool name appends a hash when a sanitized name is taken" {
  let name = @mcp.create_mcp_tool_name("server", "a-b", is_taken=name => {
    name == "mcp__server__a_b"
  })
  assert_true(name != "mcp__server__a_b")
  assert_eq(name.length(), "mcp__server__a_b".length() + 9)
  let digest = @crypto.bytes_to_hex_string(
    @crypto.sha256(@utf8.encode("server\u{0}a-b")),
  )
  assert_true(name.has_suffix("_" + digest[:8].to_owned()))
}
