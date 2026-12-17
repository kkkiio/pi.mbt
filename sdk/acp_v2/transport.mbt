///|
priv struct NdjsonTransport {
  reader : &@io.TextReader
  writer : &@io.TextWriter
}

///|
/// Builds a newline-delimited JSON-RPC transport over a text reader/writer pair.
fn NdjsonTransport::NdjsonTransport(
  reader : &@io.TextReader,
  writer : &@io.TextWriter,
) -> NdjsonTransport {
  { reader, writer, }
}

///|
/// Builds the stdio transport used by the native ACP server.
fn stdio_transport() -> NdjsonTransport {
  NdjsonTransport::NdjsonTransport(@stdio.stdin.text, @stdio.stdout.text)
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn send(self, message) {
  self.writer.write("\{message.stringify()}\n") catch {
    _ => ()
  }
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn recv(self) {
  for ;; {
    let line = self.reader.read_until("\n") catch { _ => None }
    match line {
      None => return None
      Some(line) => {
        let trimmed = line.trim(chars="\r\n")
        if trimmed == "" {
          continue
        }
        let parsed = try @json.parse(trimmed) catch {
          _ => None
        } noraise {
          message => Some(message)
        }
        match parsed {
          Some(message) => return Some(message)
          None => continue
        }
      }
    }
  }
  None
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn close(_self) {
  ()
}
