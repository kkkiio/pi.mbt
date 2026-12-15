///|
/// Adapted for Pi from moonbitlang/openseek (mcp/stdio/ndjson.mbt, Apache-2.0).
/// A `@jsonrpc.Transport` that frames messages as newline-delimited JSON over a
/// reader/writer pair. `on_close` is the synchronous teardown (e.g. terminate
/// the subprocess and close its pipes) run when the client closes.
priv struct NdjsonTransport {
  reader : &@io.TextReader
  writer : &@io.TextWriter
  mut modern : Bool
  on_close : () -> Unit
}

///|
/// Build an NDJSON transport over `reader`/`writer`. `on_close` is the required,
/// synchronous, idempotent teardown the client runs when it closes the
/// transport. It MUST actually unblock a reader/writer parked on this pair —
/// closing the underlying fd does not wake a coroutine suspended on it, so a
/// subprocess transport cancels its reader/writer tasks — and should close the
/// endpoints (and terminate any process). There is deliberately no default: a
/// no-op `on_close` would leave the client's tasks and fds alive.
fn NdjsonTransport::NdjsonTransport(
  reader : &@io.TextReader,
  writer : &@io.TextWriter,
  on_close~ : () -> Unit,
) -> NdjsonTransport {
  { reader, writer, on_close, modern: false, }
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn send(self, message) {
  if @wire.request_version(message) is Some(_) {
    self.modern = true
  }
  if message is { "method": "initialize", .. } {
    self.modern = false
  }

  self.writer.write("\{message.stringify()}\n")
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn recv(self) {
  for ;; {
    let line = self.reader.read_until("\n") catch { _ => None }
    guard line is Some(line) else { return None }
    let trimmed = line.trim(chars="\r\n")
    if trimmed == "" {
      continue
    }
    try @json.parse(trimmed) catch {
      _ => continue
    } noraise {
      message => {
        if self.modern && message is { "method": _, "id": _, .. } {
          continue
        }
        return Some(message)
      }
    }
  }
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn close(self) {
  (self.on_close)()
}
