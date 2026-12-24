///|
pub const CODEMODE_TOOL_NAME : String = @codemode_tool.CODEMODE_TOOL_NAME

///|
/// Creates the codemode tool backed by websocket streams.
/// `now` returns milliseconds from a monotonic clock and is used only to
/// measure reported durations; execution deadlines still use async runtime timers.
pub fn new_codemode_tool_definition(
  streams : WsStreams,
  tools~ : ArrayView[@tools.ToolDefinition],
  journal~ : &@agent_session.SessionJournal? = None,
  timeout_ms~ : Int32 = 0,
  write_temp_file~ : @codemode_tool.TempFileWriter? = None,
  now~ : () -> Int64 = @async.now,
  declared~ : Ref[Array[String]] = Ref([]),
) -> @tools.ToolDefinition {
  @codemode_tool.new_codemode_tool_definition(
    fn() -> &@codemode.VmChannel { streams.new_stream() },
    tools~,
    journal~,
    timeout_ms~,
    write_temp_file~,
    now~,
    declared~,
  )
}
