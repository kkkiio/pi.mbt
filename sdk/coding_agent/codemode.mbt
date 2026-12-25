///|
pub const CODEMODE_TOOL_NAME : String = @codemode_tool.CODEMODE_TOOL_NAME

///|
/// Creates the codemode tool backed by the embedded QuickJS VM.
/// Setting `PIM_CODEMODE_SIDECAR` or passing a non-empty `sidecar_path`
/// switches the default launcher to the local Node sidecar for protocol
/// comparison and debugging. Pass `vm_launcher` to use another VM endpoint
/// explicitly.
/// `now` returns milliseconds from a monotonic clock and is used only to
/// measure reported durations; execution deadlines still use async runtime timers.
pub fn new_codemode_tool_definition(
  tools~ : ArrayView[@tools.ToolDefinition],
  journal~ : &@agent_session.SessionJournal? = None,
  sidecar_path~ : String = "",
  timeout_ms~ : Int32 = 0,
  vm_launcher~ : (async () -> &@codemode.VmChannel)? = None,
  now~ : () -> Int64 = @async.now,
  declared~ : Ref[Array[String]] = Ref([]),
) -> @tools.ToolDefinition {
  let launcher : async () -> &@codemode.VmChannel = match vm_launcher {
    Some(launcher) => launcher
    None =>
      if !sidecar_path.is_empty() {
        @codemode_node_sidecar.launcher(script=sidecar_path)
      } else {
        match @env.get_env_var("PIM_CODEMODE_SIDECAR") {
          Some(script) if !script.is_empty() =>
            @codemode_node_sidecar.launcher(script~)
          _ => @codemode_embedded.launch_vm
        }
      }
  }
  @codemode_tool.new_codemode_tool_definition(
    launcher,
    tools~,
    journal~,
    timeout_ms~,
    write_temp_file=Some(fn(
      extension : String,
      data : Bytes,
    ) -> Result[String, String] {
      Ok(write_codemode_output_file(extension, data)) catch {
        error => Err(error.to_string())
      }
    }),
    now~,
    declared~,
  )
}

///|
fn write_codemode_output_file(
  extension : String,
  data : Bytes,
) -> String raise @xfs.FsError {
  let directory = @xfs.create_temp_dir("pi-codemode-")
  let path = "\{directory}/output\{extension}"
  let file = @xfs.create_file(path)
  defer file.close()
  file.write_bytes(data)
  path
}
