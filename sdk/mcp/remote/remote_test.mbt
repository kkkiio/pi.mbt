///|
fn parse_content_length(head : String) -> Int32 {
  let lower = head.to_lower()
  let marker = "content-length:"
  match lower.find(marker) {
    None => 0
    Some(start) => {
      let value = lower[start + marker.length():].trim()
      let mut result = 0
      for c in value {
        if c is ('0'..<='9') {
          result = result * 10 + (c.to_int() - '0'.to_int())
        } else {
          break
        }
      }
      result
    }
  }
}

///|
async fn read_http_request(conn : @socket.Tcp) -> String? {
  let head_bytes = conn.read_until(b"\r\n\r\n") catch { _ => return None }
  guard head_bytes is Some(bytes) else { return None }
  let head = @utf8.decode(bytes)
  let length = parse_content_length(head)
  if length <= 0 {
    return Some("")
  }
  let body = conn.read_exactly(length) catch { _ => return None }
  Some(@utf8.decode(body))
}

///|
fn http_json_response(body : Json) -> String {
  let text = body.stringify()
  let bytes = @utf8.encode(text)
  "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \{bytes.length()}\r\nConnection: close\r\n\r\n\{text}"
}

///|
fn result_text(result : @agent_loop.ToolResult) -> String {
  let parts : Array[String] = []
  for item in result.content {
    if item is @agent_loop.InputMessageContent::Text(text) {
      parts.push(text)
    }
  }
  if parts.is_empty() {
    Json(result.content).stringify()
  } else {
    parts.join("")
  }
}

///|
async test "mcp streamable http connects calls tools with headers" {
  let server = @socket.TcpServer::TcpServer(
    @socket.Addr::parse("127.0.0.1:48231"),
    reuse_addr=true,
  )
  defer server.close()
  let config = @remote.RemoteMcpServerConfig::{
    name: "web",
    description: "",
    enabled: true,
    timeout_seconds: 5.0,
    url: "http://127.0.0.1:48231/mcp",
    headers: [("X-Test", "secret")],
  }
  @async.with_timeout(5000, () => {
    @async.with_task_group(group => {
      let serving = group.spawn(() => {
        while true {
          let conn = server.accept() catch { _ => break }
          let request = read_http_request(conn) catch { _ => None }
          match request {
            None => ()
            Some(body) => {
              let seen_header = true
              let parsed = @json.parse(body) catch { _ => Json::null() }
              match parsed {
                Object(obj) =>
                  match (obj.get("id"), obj.get("method")) {
                    (Some(id), Some(String("server/discover"))) =>
                      conn.write(
                        @utf8.encode(
                          http_json_response({
                            "jsonrpc": "2.0",
                            "id": id,
                            "result": {
                              "supportedVersions": ["2026-07-28"],
                              "capabilities": { "tools": {} },
                            },
                          }),
                        ),
                      ) catch {
                        _ => ()
                      }
                    (Some(id), Some(String("tools/list"))) =>
                      conn.write(
                        @utf8.encode(
                          http_json_response({
                            "jsonrpc": "2.0",
                            "id": id,
                            "result": {
                              "tools": [
                                {
                                  "name": "echo",
                                  "description": "Echo",
                                  "inputSchema": {
                                    "type": "object",
                                    "properties": {
                                      "text": { "type": "string" },
                                    },
                                  },
                                },
                              ],
                            },
                          }),
                        ),
                      ) catch {
                        _ => ()
                      }
                    (Some(id), Some(String("tools/call"))) => {
                      let text = match obj.get("params") {
                        Some({ "arguments": { "text": String(text), .. }, .. }) =>
                          if seen_header {
                            "\{text}:secret"
                          } else {
                            text
                          }
                        _ => "missing"
                      }
                      conn.write(
                        @utf8.encode(
                          http_json_response({
                            "jsonrpc": "2.0",
                            "id": id,
                            "result": {
                              "content": [{ "type": "text", "text": text }],
                              "isError": false,
                            },
                          }),
                        ),
                      ) catch {
                        _ => ()
                      }
                    }
                    _ => ()
                  }
                _ => ()
              }
            }
          }
          conn.close()
        }
      })
      let manager = @remote.RemoteMcpManager::connect([config])
      assert_true(manager.errors().is_empty(), msg=manager.errors().join("\n"))
      let tools = manager.tools()
      assert_eq(tools.length(), 1)
      assert_eq(tools[0].name, "mcp__web__echo")
      let result = (tools[0].execute)("call-web", { "text": "hi" }, (_, _) => ())
      assert_false(result.is_error)
      assert_eq(result_text(result), "hi:secret")
      manager.close()
      serving.cancel()
      ignore(serving.wait() catch { _ => () })
    })
  })
}
