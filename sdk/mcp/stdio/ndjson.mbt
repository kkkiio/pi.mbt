///|
/// Adapted for Pi from moonbitlang/openseek (mcp/stdio/ndjson.mbt, Apache-2.0).
/// MCP-specific NDJSON transport: records modern protocol mode and drops server
/// requests that must not arrive in it.
priv struct NdjsonTransport {
  inner : @ndjson.NdjsonTransport
  mut modern : Bool
}

///|
/// Builds an MCP NDJSON transport over reader/writer; on_close is the required,
/// synchronous, idempotent teardown run when the client closes the transport.
/// It MUST actually unblock a reader/writer parked on this pair, and should
/// close the endpoints and terminate any process.
fn NdjsonTransport::NdjsonTransport(
  reader : &@io.TextReader,
  writer : &@io.TextWriter,
  on_close~ : () -> Unit,
) -> NdjsonTransport {
  { inner: @ndjson.NdjsonTransport(reader, writer, on_close~), modern: false, }
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn send(self, message) {
  if @wire.request_version(message) is Some(_) {
    self.modern = true
  }
  if message is { "method": "initialize", .. } {
    self.modern = false
  }
  @jsonrpc.Transport::send(self.inner, message)
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn recv(self) {
  for ;; {
    guard @jsonrpc.Transport::recv(self.inner) is Some(message) else {
      return None
    }
    if self.modern && message is { "method": _, "id": _, .. } {
      continue
    }
    return Some(message)
  }
  None
}

///|
impl @jsonrpc.Transport for NdjsonTransport with fn close(self) {
  @jsonrpc.Transport::close(self.inner)
}
