///|
test "mcp tool names avoid collisions across servers with the same sanitized name" {
  let bindings = [
    @mcp.McpToolBinding::{
      server: "docs-server",
      timeout_ms: 1000,
      tool: @mcp_sdk.ToolDefinition::new("search", {
        "type": "object",
        "properties": {},
      }),
      call: fn(_, _) { @mcp_sdk.ToolResult::text("local") },
    },
    @mcp.McpToolBinding::{
      server: "docs_server",
      timeout_ms: 1000,
      tool: @mcp_sdk.ToolDefinition::new("search", {
        "type": "object",
        "properties": {},
      }),
      call: fn(_, _) { @mcp_sdk.ToolResult::text("remote") },
    },
  ]
  let tools = @mcp.build_mcp_tool_definitions(bindings)
  assert_eq(tools.length(), 2)
  assert_true(tools[0].name != tools[1].name)
  assert_true(tools[0].name.has_prefix("mcp__docs_server__search_"))
  assert_true(tools[1].name.has_prefix("mcp__docs_server__search_"))
}
