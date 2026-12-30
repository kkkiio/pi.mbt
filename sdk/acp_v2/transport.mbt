///|
/// Builds the stdio transport used by the native ACP server.
fn stdio_transport() -> @ndjson.NdjsonTransport {
  @ndjson.NdjsonTransport(@stdio.stdin.text, @stdio.stdout.text, on_close=fn() {
    ()
  })
}
