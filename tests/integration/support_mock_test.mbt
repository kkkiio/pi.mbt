///|
/// One recorded model request: path, lowercased headers, parsed JSON body.
priv struct MockRequest {
  path : String
  headers : Map[String, String]
  body : Json
}

///|
/// Local HTTP stand-in for the model provider.
priv struct MockProvider {
  port : UInt16
  requests : Array[MockRequest]
}

///|
/// Starts a local HTTP server on an ephemeral port; handler writes the response.
async fn start_mock_provider(
  group : @async.TaskGroup,
  handler : async (MockRequest, @core_http.ServerConnection) -> Unit,
) -> MockProvider {
  let server = @socket.TcpServer(@socket.Addr::parse("127.0.0.1:0"))
  let port = server.local_addr().port
  let requests : Array[MockRequest] = []
  group.spawn_bg(no_wait=true, allow_failure=true, () => {
    server.run_forever(tcp => {
      let conn = @core_http.ServerConnection(tcp)
      defer conn.close()
      let head = conn.read_request()
      let raw = conn.text.read_all() catch { _ => "" }
      let body = if raw == "" {
        Json::null()
      } else {
        @json.parse(raw) catch {
          _ => Json::null()
        }
      }
      let headers : Map[String, String] = Map([])
      for key, value in head.headers {
        headers.set(key.to_string().to_lower(), value)
      }
      let request = MockRequest::{ path: head.path, headers, body, }
      requests.push(request)
      handler(request, conn)
    })
  })
  { port, requests, }
}

///|
fn MockProvider::base_url(self : MockProvider) -> String {
  "http://127.0.0.1:" + self.port.to_string()
}

///|
/// Writes a 200 text/event-stream response with the encoded SSE body.
async fn respond_sse(
  conn : @core_http.ServerConnection,
  events : Array[(String, Json)],
) -> Unit {
  conn.send_response(200, "OK", extra_headers={
    "Content-Type": "text/event-stream",
  })
  conn.text.write(sse_body(events))
  conn.end_response()
}

///|
/// Last user message text in a Responses API request body.
fn user_text(body : Json) -> String {
  match body {
    { "input": Array(items), .. } => {
      let mut found = ""
      for item in items {
        if item is { "role": "user", "content": Array(parts), .. } {
          let buf = StringBuilder()
          for part in parts {
            if part is { "text": String(text), .. } {
              buf.write_string(text)
            }
          }
          found = buf.to_string()
        }
      }
      found
    }
    _ => ""
  }
}

///|
/// True when the last input item of a request is a function_call_output.
fn has_tool_output(body : Json) -> Bool {
  match body {
    { "input": Array(items), .. } =>
      if items.is_empty() {
        false
      } else {
        items[items.length() - 1] is { "type": "function_call_output", .. }
      }
    _ => false
  }
}

///|
fn tool_names(body : Json) -> Array[String] {
  let names : Array[String] = []
  match body {
    { "tools": Array(tools), .. } =>
      for tool in tools {
        if tool is { "name": String(name), .. } {
          names.push(name)
        }
      }
    _ => ()
  }
  names
}

///|
/// Instructions text of a recorded request.
fn instructions(body : Json) -> String {
  match body {
    { "instructions": String(text), .. } => text
    _ => ""
  }
}

///|
/// Text of every user message in a Responses API request body, in order.
fn user_texts(body : Json) -> Array[String] {
  let out : Array[String] = []
  match body {
    { "input": Array(items), .. } =>
      for item in items {
        if item is { "role": "user", "content": Array(parts), .. } {
          let buf = StringBuilder()
          for part in parts {
            if part is { "text": String(text), .. } {
              buf.write_string(text)
            }
          }
          out.push(buf.to_string())
        }
      }
    _ => ()
  }
  out
}

///|
/// True when some request body stringifies to text containing needle.
fn any_request_contains(requests : Array[MockRequest], needle : String) -> Bool {
  for request in requests {
    if request.body.stringify().contains(needle) {
      return true
    }
  }
  false
}

///|
/// Number of tools in a request body whose "type" equals tool_type.
fn count_tools_of_type(body : Json, tool_type : String) -> Int32 {
  let mut count = 0
  match body {
    { "tools": Array(tools), .. } =>
      for tool in tools {
        if tool is { "type": String(found), .. } && found == tool_type {
          count += 1
        }
      }
    _ => ()
  }
  count
}
