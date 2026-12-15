///|
/// Adapted for Pi from moonbitlang/openseek (mcp/streamhttp/transport.mbt, Apache-2.0).
/// Cap on concurrently running POST exchanges. A legitimate agent workload
/// stays in single digits; the cap exists so a server flooding peer requests
/// (each answered by a POST) or stalling response streams cannot grow tasks and
/// connections without bound. At the cap, a client request fails fast with a
/// synthesized error and a server-bound reply/notification is dropped.
const MaxInFlightExchanges : Int32 = 32

///|
/// Deadline for one whole POST exchange, independent of the caller's
/// per-call timeout: when a caller has long since timed out, the exchange must
/// not keep holding a socket and a cap slot on an endpoint that never closes
/// its response.
const ExchangeTimeoutMs : Int32 = 150000

///|
/// Deadline for the best-effort session DELETE sent at close.
const SessionDeleteTimeoutMs : Int32 = 5000

///|
/// A `@jsonrpc.Transport` speaking MCP Streamable HTTP against `url`.
priv struct HttpTransport {
  url : String
  requester : Requester
  extra_headers : Map[String, String]
  spawn : (async () -> Unit) -> @async.Task[Unit]
  pending_posts : Map[Int32, @async.Task[Unit]]
  mut next_post : Int32
  inbound : @async.Queue[Json]
  mut initialized_gate : @async.Queue[Unit]?
  mut session_id : String?
  mut initialize_id : Json?
  mut protocol_version : String?
  mut legacy_probe : Bool
  modern_requests : Map[String, Int32]
  tool_schemas : Map[String, Json]
  mut closed : Bool
}

///|
/// Build a Streamable HTTP transport for the MCP endpoint at `url`. `spawn`
/// runs one POST exchange as a cancellable task on the connection's group
/// (`connect` wires it); `extra_headers` (e.g. `Authorization`) are added to
/// every request.
fn HttpTransport::HttpTransport(
  url : String,
  spawn~ : (async () -> Unit) -> @async.Task[Unit],
  requester~ : Requester,
  extra_headers~ : Map[String, String],
) -> HttpTransport {
  {
    url,
    requester,
    extra_headers,
    spawn,
    pending_posts: Map([]),
    next_post: 0,
    inbound: Queue(kind=Unbounded),
    initialized_gate: None,
    session_id: None,
    initialize_id: None,
    protocol_version: None,
    legacy_probe: false,
    modern_requests: Map([]),
    tool_schemas: Map([]),
    closed: false,
  }
}

///|
/// The headers for one POST: the MCP-required set, the session/version state,
/// and the user's extras. `Accept-Encoding: identity` keeps an intermediary from
/// re-buffering the event stream (same pitfall the DeepSeek client pins).
fn HttpTransport::request_headers(
  self : HttpTransport,
  message : Json,
) -> @core_http.Headers raise {
  let headers : @core_http.Headers = {
    "Content-Type": "application/json",
    "Accept": "application/json, text/event-stream",
    "Accept-Encoding": "identity",
  }
  if @wire.request_version(message) is Some(version) {
    headers["MCP-Protocol-Version"] = version
    if message is { "method": String(method_), .. } {
      headers["Mcp-Method"] = method_
    }
    if message
      is {
        "method": "tools/call",
        "params": { "name": String(name), "arguments": arguments, .. },
        ..
      } {
      headers["Mcp-Name"] = @wire.encode_header(name)
      if self.tool_schemas.get(name) is Some(schema) {
        for key, value in @wire.parameter_headers(schema, arguments) {
          headers[CaseInsensitiveString(key)] = value
        }
      }
    }
  } else if self.session_id is Some(session_id) {
    headers["Mcp-Session-Id"] = session_id
  }
  if @wire.request_version(message) is None &&
    self.protocol_version is Some(version) {
    headers["MCP-Protocol-Version"] = version
  }
  self.add_extra_headers(
    headers,
    modern=@wire.request_version(message) is Some(_),
  )
  headers
}

///|
/// Whether `name` is a transport-owned header a configured extra must not
/// replace: the protocol-managed set plus the message-framing headers the HTTP
/// layer computes. Case-insensitive (differently cased user keys would
/// otherwise emit conflicting duplicates on the wire).
fn reserved_header(name : String, modern : Bool) -> Bool {
  let lower = name.to_lower()
  (
    modern &&
    (lower.has_prefix("mcp-param-") || lower is ("mcp-method" | "mcp-name"))
  ) ||
  lower
  is ("content-type"
  | "accept"
  | "accept-encoding"
  | "mcp-session-id"
  | "mcp-protocol-version"
  | "content-length"
  | "transfer-encoding"
  | "host")
}

///|
/// Merge the configured extras into `headers`, skipping every transport-owned
/// name (see `reserved_header`). The POST and the teardown DELETE must apply
/// exactly this policy, so both call it.
fn HttpTransport::add_extra_headers(
  self : HttpTransport,
  headers : @core_http.Headers,
  modern~ : Bool = false,
) -> Unit {
  for key, value in self.extra_headers {
    if !reserved_header(key, modern) {
      headers[key] = value
    }
  }
}

///|
/// Feed a lifecycle gate, if any: synchronous (a defer cannot await) and total
/// on the unbounded queue unless the transport already closed it.
fn feed_gate(completion : @async.Queue[Unit]?) -> Unit {
  if completion is Some(completion) {
    (completion.try_put(()) catch { _ => false }) |> ignore
  }
}

///|
impl @jsonrpc.Transport for HttpTransport with fn send(self, message) {
  guard !self.closed else { fail("transport closed") }
  if message
    is {
      "method": "notifications/cancelled",
      "params": { "requestId": id, .. },
      ..
    } {
    if self.modern_requests.get(id.stringify()) is Some(ticket) &&
      self.pending_posts.get(ticket) is Some(task) {
      task.cancel()
    }
    return
  }

  let request_id : Json? = match message {
    { "method": _, "id": id, .. } => Some(id)
    _ => None
  }

  if self.pending_posts.length() >= MaxInFlightExchanges {
    if request_id is Some(id) {
      self.deliver_error(
        id, "too many in-flight MCP exchanges (server flooding or stalling)",
      )
    }
    return
  }

  if message is { "method": "initialize", "id": id, .. } {
    self.initialize_id = Some(id)
  }

  let gate = self.initialized_gate
  let opens_gate = message is { "method": "notifications/initialized", .. }
  let completion : @async.Queue[Unit]? = if opens_gate {
    let completion : @async.Queue[Unit] = Queue(kind=Unbounded)
    self.initialized_gate = Some(completion)
    Some(completion)
  } else {
    None
  }
  let ticket = self.next_post
  self.next_post = self.next_post + 1

  let mut done : Bool = false
  let task = (self.spawn)(() => {
    defer {
      done = true
    }
    defer self.pending_posts.remove(ticket)
    defer (if request_id is Some(id) {
      self.modern_requests.remove(id.stringify())
    })
    defer feed_gate(completion)
    if gate is Some(gate) {
      gate.get() catch {
        _ => ()
      }
      (gate.try_put(()) catch { _ => false }) |> ignore
    }
    self.run_post(message, request_id)
  })

  if !done {
    self.pending_posts[ticket] = task
    if @wire.request_version(message) is Some(_) && request_id is Some(id) {
      self.modern_requests[id.stringify()] = ticket
    }
  }
}

///|
impl @jsonrpc.Transport for HttpTransport with fn recv(self) {
  Some(self.inbound.get()) catch {
    _ => None
  }
}

///|
impl @jsonrpc.Transport for HttpTransport with fn close(self) {
  let already_closed = self.closed
  self.closed = true
  self.inbound.close()

  for _, task in self.pending_posts {
    task.cancel()
  }
  self.pending_posts.clear()

  if !already_closed && self.session_id is Some(session_id) {
    let url = self.url
    let headers : @core_http.Headers = { "Mcp-Session-Id": session_id }

    if self.protocol_version is Some(version) {
      headers["MCP-Protocol-Version"] = version
    }
    self.add_extra_headers(headers)
    (self.spawn)(() => {
      @async.with_timeout_opt(SessionDeleteTimeoutMs, () => {
        delete_session(self.requester, url, headers)
      })
      |> ignore
    })
    |> ignore
  }
}

///|
/// Best-effort `DELETE <endpoint>` with the session (and negotiated-version)
/// headers; every failure — including 405 from a server that declines
/// client-initiated termination — is swallowed.
async fn delete_session(
  requester : Requester,
  url : String,
  headers : @core_http.Headers,
) -> Unit {
  let client = requester(Delete, url, headers) catch { _ => return }
  defer client.close()
  let _ = client.end_request() catch { _ => return }
  client.skip_response_body() catch {
    _ => ()
  }
}

///|
/// The server no longer knows this connection's legacy session: it answered
/// HTTP 404 to a request carrying the session id.
priv suberror SessionExpired

///|
/// One POST exchange: send `message`, parse the response (single JSON body or
/// SSE stream), and deliver each inbound message. Any failure before
/// `request_id`'s reply has been delivered fails that request via a synthesized
/// JSON-RPC error reply. Runs on its own task; cancellation propagates.
async fn HttpTransport::run_post(
  self : HttpTransport,
  message : Json,
  request_id : Json?,
) -> Unit {
  let mut answered = false
  let deliver = (inbound : Json) => {
    if @wire.request_version(message) is Some(_) &&
      inbound is ({ "id": id, "result": _, .. } | { "id": id, "error": _, .. }) &&
      request_id != Some(id) {
      return
    }

    if request_id is Some(expected) &&
      inbound is ({ "id": id, "result": _, .. } | { "id": id, "error": _, .. }) &&
      id == expected {
      answered = true
    }
    if @wire.request_version(message) is Some(_) &&
      inbound is { "method": _, "id": _, .. } {
      return
    }
    let inbound = if @wire.request_version(message) is Some(_) &&
      message is { "method": "tools/list", .. } &&
      inbound is Object(envelope) &&
      envelope.get("result") is Some(Object(result)) &&
      result.get("tools") is Some(Array(entries)) {
      let tools = entries.filter(entry => {
        guard entry is { "name": String(name), "inputSchema": schema, .. } else {
          return true
        }
        if !@wire.valid_header_schema(schema) {
          return false
        }
        self.tool_schemas[name] = schema
        true
      })
      let result = result.copy()
      result["tools"] = Json(tools)
      let envelope = envelope.copy()
      envelope["result"] = Json(result)
      Json(envelope)
    } else {
      inbound
    }
    self.deliver(inbound)
  }
  let bounded = @async.with_timeout_opt(ExchangeTimeoutMs, () => {
    self.exchange(message, deliver, answered=() => answered)
  }) catch {
    SessionExpired => {
      if request_id is Some(id) && !answered {
        answered = true
        self.deliver_error(
          id, "MCP session expired (HTTP 404); reconnect to reinitialize",
        )
      }
      self.session_id = None
      self.inbound.close()
      return
    }
    error => {
      if request_id is Some(id) && !answered {
        answered = true
        self.deliver_error(id, "MCP endpoint exchange failed: \{error}")
      }
      return
    }
  }

  if request_id is Some(id) && !answered {
    self.deliver_error(
      id,
      if bounded is None {
        "MCP endpoint exchange exceeded \{ExchangeTimeoutMs / 1000}s"
      } else {
        "MCP endpoint response ended without answering the request"
      },
    )
  }
}

///|
/// POST `message` and deliver every inbound message in the response. Raises on
/// an HTTP error status or a transport failure.
async fn HttpTransport::exchange(
  self : HttpTransport,
  message : Json,
  deliver : (Json) -> Unit,
  answered~ : () -> Bool,
) -> Unit {
  let client = (self.requester)(Post, self.url, self.request_headers(message))
  defer client.close()
  client.text.write(message.stringify())
  let response = client.end_request()

  if message is { "method": "initialize", .. } &&
    response.headers.get("Mcp-Session-Id") is Some(session_id) {
    self.session_id = Some(session_id)
  }
  if response.code >= 300 {
    if @wire.request_version(message) is None {
      if response.code == 404 && self.session_id is Some(_) {
        raise SessionExpired
      }
      fail("MCP endpoint answered HTTP \{response.code}")
    }
    let body = client.text.read_all()
    let parsed = @json.parse(body) catch { _ => Json::null() }
    let modern_error = parsed
      is { "error": { "code": Number(code, ..), .. }, .. } &&
      (
        @wire.modern_error(code.to_int()) ||
        (response.code == 404 && code == -32601)
      )
    if message is { "method": "server/discover", .. } &&
      response.code is (400 | 404 | 405) &&
      !modern_error {
      self.legacy_probe = true
    }
    if parsed is { "error": _, "id": _, .. } {
      deliver(parsed)
      return
    }
    fail("MCP endpoint answered HTTP \{response.code}")
  }

  let content_type = response.headers
    .get("Content-Type")
    .unwrap_or("")
    .to_lower()
  let deliver_success = (parsed : Json) => {
    if message is { "method": "server/discover", .. } &&
      parsed is { "error": { "code": Number(code, ..), .. }, .. } &&
      !@wire.modern_error(code.to_int()) {
      self.legacy_probe = true
    }
    deliver(parsed)
  }
  if content_type.contains("text/event-stream") {
    read_sse_stream(client, deliver_success, answered~)
  } else if content_type.contains("application/json") {
    let text = client.text.read_all()
    deliver_success(@json.parse(text))
  } else {
    client.skip_response_body()
  }
}

///|
/// Read one SSE response stream to its end, delivering each event's JSON-RPC
/// message. Multi-line `data:` fields are joined with newlines per the SSE spec;
/// `event:`/`id:`/comment lines are ignored. Raises on a read failure (which
/// fails the owning request) rather than masking it as a clean end of stream.
async fn read_sse_stream(
  client : @core_http.ClientConnection,
  deliver : (Json) -> Unit,
  answered~ : () -> Bool,
) -> Unit {
  let data = StringBuilder()
  let mut has_data = false
  let lines = SseLineReader::SseLineReader(client)
  for ;; {
    guard lines.next_line() is Some(line) else { break }
    if line == "" {
      if has_data {
        let text = data.to_string()
        data.reset()
        has_data = false
        if (Some(@json.parse(text)) catch { _ => None }) is Some(message) {
          deliver(message)

          if answered() {
            break
          }
        }
      }
      continue
    }
    if line.strip_prefix("data:") is Some(content) {
      let payload = content.trim(chars=" ").to_owned()
      if has_data {
        data.write_string("\n")
      }
      data.write_string(payload)
      has_data = true
    }
  }

  if has_data &&
    (Some(@json.parse(data.to_string())) catch { _ => None }) is Some(message) {
    deliver(message)
  }
}

///|
/// Incremental SSE line reader over `read`, recognizing all three
/// terminators the SSE grammar allows — LF, CRLF, and lone CR — without
/// waiting for an LF (a `read_until("\n")` on a held-open CR-only stream
/// would stall until EOF). The buffer grows with unterminated input, matching
/// `read_until`; the exchange deadline bounds a hostile stream.
priv struct SseLineReader {
  client : @core_http.ClientConnection
  buf : Array[Byte]
  mut start : Int32
  mut scan : Int32
  mut eof : Bool
}

///|
/// Compaction threshold: once this many consumed bytes accumulate, shift the
/// live tail down so a long-lived stream retains only the current line.
const SseCompactAt : Int32 = 4096

///|
fn SseLineReader::SseLineReader(
  client : @core_http.ClientConnection,
) -> SseLineReader {
  { client, buf: [], start: 0, scan: 0, eof: false, }
}

///|
/// The next logical line (terminator excluded), the final unterminated line at
/// end of stream, then `None`. Raises on a read failure or invalid UTF-8 (which
/// fails the owning request) rather than masking either as a clean end.
async fn SseLineReader::next_line(self : SseLineReader) -> String? {
  if self.start >= SseCompactAt {
    let remaining = self.buf.length() - self.start
    for j in 0..<remaining {
      self.buf[j] = self.buf[self.start + j]
    }
    self.buf.truncate(remaining)
    self.scan -= self.start
    self.start = 0
  }
  for ;; {
    let mut i = self.scan.max(self.start)
    while i < self.buf.length() {
      let byte = self.buf[i]
      if byte == b'\n' {
        return Some(self.take(i, i + 1))
      }
      if byte == b'\r' {
        if i + 1 < self.buf.length() {
          let after = if self.buf[i + 1] == b'\n' { i + 2 } else { i + 1 }
          return Some(self.take(i, after))
        }
        if self.eof {
          return Some(self.take(i, i + 1))
        }

        break
      }
      i += 1
    }
    self.scan = i
    if self.eof {
      if self.start < self.buf.length() {
        return Some(self.take(self.buf.length(), self.buf.length()))
      }
      return None
    }
    match self.client.read() {
      None => self.eof = true
      Some(chunk) => self.buf.push_iter(chunk.iter())
    }
  }
}

///|
/// Decode `[start, until)` as the line, consume through `consumed`, and return
/// it. Terminator bytes are ASCII, so the cut never splits a UTF-8 sequence;
/// decoding is strict (malformed UTF-8 raises, failing the exchange).
fn SseLineReader::take(
  self : SseLineReader,
  until : Int32,
  consumed : Int32,
) -> String raise {
  let bytes = Bytes::makei(until - self.start, i => self.buf[self.start + i])
  self.start = consumed
  self.scan = consumed
  @utf8.decode(bytes)
}

///|
/// Fail a pending request with a synthesized JSON-RPC error. The endpoint
/// never answered, so this is the only reply its caller will get; -32000 is
/// the code the transport uses for every one of them, and it was spelled out
/// at each site.
fn HttpTransport::deliver_error(
  self : HttpTransport,
  id : Json,
  message : String,
) -> Unit {
  self.deliver({
    "jsonrpc": "2.0",
    "id": id,
    "error": { "code": -32000, "message": message },
  })
}

///|
/// Queue one inbound message for the reader, noting the initialize reply's
/// negotiated protocol version on the way past.
fn HttpTransport::deliver(self : HttpTransport, message : Json) -> Unit {
  if self.initialize_id is Some(expected) &&
    message is { "id": id, "result": result, .. } &&
    id == expected {
    self.initialize_id = None
    if result is { "protocolVersion": String(version), .. } {
      self.protocol_version = Some(version)
    }
  }
  (self.inbound.try_put(message) catch { _ => false }) |> ignore
}
