///|
pub const CODEMODE_TOOL_NAME : String = @codemode_tool.CODEMODE_TOOL_NAME

///|
pub fn codemode_sidecar_path() -> String {
  match @env.get_env_var("PIM_CODEMODE_SIDECAR") {
    Some(path) if path.length() > 0 => path
    _ => default_codemode_sidecar_path()
  }
}

///|
/// Sidecar launched as `node <script>` and driven directly over one NDJSON stream.
priv struct SidecarStream {
  proc : @process.OrphanProcess
  mut closed : Bool
}

///|
async fn SidecarStream::send_json(self : SidecarStream, data : Json) -> Unit {
  guard !self.closed else { fail("codemode sidecar is closed") }
  let line = ({ "stream_id": 1, "data": data } : Json).stringify() + "\n"
  self.proc.stdin.write(@utf8.encode(line)) catch {
    _ => fail("codemode sidecar write failed")
  }
}

///|
async fn SidecarStream::recv_json(self : SidecarStream) -> Json {
  guard !self.closed else { fail("codemode sidecar is closed") }
  for ;; {
    let line = self.proc.stdout.read_until(b"\n") catch {
      _ => fail("codemode sidecar read failed")
    }
    let line = match line {
      Some(line) => line
      None => fail("codemode sidecar ended unexpectedly")
    }
    let frame = @json.parse(@utf8.decode_lossy(line[:])) catch {
      _ => fail("codemode sidecar returned invalid JSON")
    }
    guard frame is { "stream_id": Number(id, ..), .. } && id == 1.0 else {
      continue
    }
    if frame is { "close": True, .. } {
      fail("codemode stream closed")
    }
    guard frame is { "data": data, .. } else { continue }
    return data
  } nobreak {
    fail("unreachable")
  }
}

///|
impl @codemode.VmChannel for SidecarStream with fn send(
  self : SidecarStream,
  data : Json,
) -> Unit {
  self.send_json(data)
}

///|
impl @codemode.VmChannel for SidecarStream with fn recv(self : SidecarStream) -> Json {
  self.recv_json()
}

///|
impl @codemode.VmChannel for SidecarStream with fn close(self : SidecarStream) {
  if self.closed {
    return
  }
  self.closed = true
  self.proc.stdin.close()
  self.proc.close()
}

///|
fn default_codemode_sidecar_path() -> String {
  let candidates : Array[String] = []
  match @env.args() {
    [entry, ..] => {
      let dir = match entry.rev_split_once("/") {
        Some((parent, _)) if !parent.is_empty() => parent.to_owned()
        _ => "."
      }
      candidates.push(join_output_path(dir, "codemode-sidecar.mjs"))
    }
    _ => ()
  }
  match @env.current_dir() {
    Some(cwd) =>
      candidates.push(join_output_path(cwd, "scripts/codemode-sidecar.mjs"))
    None => ()
  }
  for candidate in candidates {
    if @xfs.path_exists(candidate) {
      return candidate
    }
  }
  match candidates {
    [first, ..] => first
    [] => "codemode-sidecar.mjs"
  }
}

///|
pub fn close_codemode_sidecar() -> Unit {
  ()
}

///|
/// Returns a launcher that runs each codemode execution in the Node sidecar.
pub fn codemode_sidecar_launcher(
  script~ : String = codemode_sidecar_path(),
) -> async () -> &@codemode.VmChannel {
  async fn() -> &@codemode.VmChannel { spawn_codemode_sidecar(script) }
}

///|
async fn spawn_codemode_sidecar(script : String) -> &@codemode.VmChannel {
  let proc = @process.spawn_orphan(
    "node",
    [script],
    stdin=FeedFromParent,
    stdout=Collect,
    stderr=Inherit,
  ) catch {
    err => fail("failed to spawn codemode sidecar: \{err}")
  }
  SidecarStream::{ proc, closed: false, }
}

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
        codemode_sidecar_launcher(script=sidecar_path)
      } else {
        match @env.get_env_var("PIM_CODEMODE_SIDECAR") {
          Some(script) if !script.is_empty() =>
            codemode_sidecar_launcher(script~)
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
