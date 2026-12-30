///|
/// A jsonrpc Transport that frames messages as newline-delimited JSON over a
/// reader/writer pair. on_close is the synchronous, idempotent teardown run
/// when the client closes the transport; it must unblock a reader or writer
/// parked on this pair and close its endpoints.
pub struct NdjsonTransport {
  reader : &@io.TextReader
  writer : &@io.TextWriter
  on_close : () -> Unit
}

///|
/// Builds an NDJSON transport over reader/writer; on_close is the required
/// teardown run by close.
pub fn NdjsonTransport::NdjsonTransport(
  reader : &@io.TextReader,
  writer : &@io.TextWriter,
  on_close~ : () -> Unit,
) -> NdjsonTransport {
  { reader, writer, on_close, }
}

///|
/// Writes one JSON message per line; write failures propagate to the caller.
pub impl @jsonrpc.Transport for NdjsonTransport with fn send(self, message) {
  self.writer.write("\{message.stringify()}\n")
}

///|
/// Reads the next parseable JSON line, skipping blank and unparseable lines;
/// returns None at end of input.
pub impl @jsonrpc.Transport for NdjsonTransport with fn recv(self) {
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
      message => return Some(message)
    }
  }
  None
}

///|
/// Runs the on_close teardown passed at construction.
pub impl @jsonrpc.Transport for NdjsonTransport with fn close(self) {
  (self.on_close)()
}
