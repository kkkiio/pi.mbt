///|
test "mcp tool names avoid collisions across servers with the same sanitized name" {
  let bindings = [
    @mcp.McpToolBinding::{
      server: "docs-server",
      timeout_ms: 1000,
      tool: @mcp_sdk.McpTool::new("search", {
        "type": "object",
        "properties": {},
      }),
      exposure: @tools.ToolExposure::Codemode,
      call: fn(_, _) { @mcp_sdk.CallToolResult::text("local") },
    },
    @mcp.McpToolBinding::{
      server: "docs_server",
      timeout_ms: 1000,
      tool: @mcp_sdk.McpTool::new("search", {
        "type": "object",
        "properties": {},
      }),
      exposure: @tools.ToolExposure::Codemode,
      call: fn(_, _) { @mcp_sdk.CallToolResult::text("remote") },
    },
  ]
  let tools = @mcp.build_mcp_tool_definitions(bindings)
  assert_eq(tools.length(), 2)
  assert_true(tools[0].name != tools[1].name)
  assert_true(tools[0].name.has_prefix("mcp__docs_server__search_"))
  assert_true(tools[1].name.has_prefix("mcp__docs_server__search_"))
}

///|
test "mcp tool definitions use each binding's exposure" {
  let bindings = [
    @mcp.McpToolBinding::{
      server: "cua",
      timeout_ms: 1000,
      tool: @mcp_sdk.McpTool::new("js", { "type": "object", "properties": {} }),
      exposure: @tools.ToolExposure::Direct,
      call: fn(_, _) { @mcp_sdk.CallToolResult::text("ok") },
    },
    @mcp.McpToolBinding::{
      server: "cua",
      timeout_ms: 1000,
      tool: @mcp_sdk.McpTool::new("turn_ended", {
        "type": "object",
        "properties": {},
      }),
      exposure: @tools.ToolExposure::Hidden,
      call: fn(_, _) { @mcp_sdk.CallToolResult::text("ok") },
    },
  ]
  let tools = @mcp.build_mcp_tool_definitions(bindings)
  assert_eq(tools.length(), 2)
  assert_true(tools[0].exposure is @tools.ToolExposure::Direct)
  assert_true(tools[1].exposure is @tools.ToolExposure::Hidden)
}
