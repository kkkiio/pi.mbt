///|
/// Resolves the Node sidecar script path: `PIM_CODEMODE_SIDECAR` when set to a
/// non-empty value, else a default `codemode-sidecar.mjs` candidate.
pub fn script_path() -> String {
  match @env.get_env_var("PIM_CODEMODE_SIDECAR") {
    Some(path) if path.length() > 0 => path
    _ => default_script_path()
  }
}

///|
fn join_output_path(base : String, name : String) -> String {
  if base.has_suffix("/") {
    "\{base}\{name}"
  } else {
    "\{base}/\{name}"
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
fn default_script_path() -> String {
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
/// Returns a launcher that runs each codemode execution in the Node sidecar.
pub fn launcher(
  script~ : String = script_path(),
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
