///|
test "mcp exposure resolution prefers exact names then first matching pattern" {
  let overrides : Map[String, @mcp.McpExposure] = {
    "mcp__a*": @mcp.McpExposure::Direct,
    "mcp__ab*": @mcp.McpExposure::Hidden,
    "mcp__ab__c": @mcp.McpExposure::Deferred,
  }
  assert_true(
    @mcp.resolve_mcp_tool_exposure(
      exposure=@mcp.McpExposure::Codemode,
      tool_exposures=overrides,
      tool_name="mcp__ab__c",
    )
    is @mcp.McpExposure::Deferred,
  )
  assert_true(
    @mcp.resolve_mcp_tool_exposure(
      exposure=@mcp.McpExposure::Codemode,
      tool_exposures=overrides,
      tool_name="mcp__ab__other",
    )
    is @mcp.McpExposure::Direct,
  )
  assert_true(
    @mcp.resolve_mcp_tool_exposure(
      exposure=@mcp.McpExposure::Codemode,
      tool_exposures=overrides,
      tool_name="other",
    )
    is @mcp.McpExposure::Codemode,
  )
}

///|
test "mcp exposure patterns match anywhere for interior stars" {
  let overrides : Map[String, @mcp.McpExposure] = {
    "mcp__*__js": @mcp.McpExposure::Direct,
  }
  assert_true(
    @mcp.resolve_mcp_tool_exposure(
      exposure=@mcp.McpExposure::Codemode,
      tool_exposures=overrides,
      tool_name="mcp__cua_repl__js",
    )
    is @mcp.McpExposure::Direct,
  )
  assert_true(
    @mcp.resolve_mcp_tool_exposure(
      exposure=@mcp.McpExposure::Codemode,
      tool_exposures=overrides,
      tool_name="mcp__cua_repl__js_reset",
    )
    is @mcp.McpExposure::Codemode,
  )
}
