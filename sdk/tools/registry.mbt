///|
struct ToolRegistry {
  tools : Map[String, ToolDefinition]
  names : Array[String]
}

///|
pub fn ToolRegistry::ToolRegistry() -> ToolRegistry {
  ToolRegistry::{ tools: {}, names: [], }
}

///|
pub fn ToolRegistry::register_tool(
  self : ToolRegistry,
  tool_def : ToolDefinition,
) -> Unit {
  if !self.tools.contains(tool_def.name) {
    self.names.push(tool_def.name)
  }
  self.tools[tool_def.name] = tool_def
}

///|
/// Returns the registered tools in registration order.
pub fn ToolRegistry::list_tools(self : ToolRegistry) -> Array[ToolDefinition] {
  self.names.iter().filter_map(name => self.tools.get(name)).collect()
}

///|
pub fn ToolRegistry::get_tool(
  self : ToolRegistry,
  name : String,
) -> ToolDefinition? {
  self.tools.get(name)
}
