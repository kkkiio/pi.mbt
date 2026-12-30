///|
async test "remote tools keep configured headers and obtain credentials on each request" {
  @async.with_timeout(5000, () => {
    @async.with_task_group(group => {
      let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
      let url = "http://127.0.0.1:\{server.local_addr().port}/mcp"
      let seen = []
      group.spawn_bg(no_wait=true, () => {
        server.run_forever((request, conn) => {
          let body = @json.parse(conn.text.read_all())
          guard body is { "id": id, "method": String(method_), .. } else {
            fail("missing method")
          }
          seen.push(
            (
              request.headers.get("X-Test"),
              request.headers.get("Authorization"),
            ),
          )
          let result : Json = match method_ {
            "server/discover" =>
              {
                "supportedVersions": ["2026-07-28"],
                "capabilities": { "tools": {} },
              }
            "tools/list" =>
              {
                "tools": [
                  { "name": "echo", "inputSchema": { "type": "object" } },
                ],
              }
            "tools/call" => { "content": [{ "type": "text", "text": "ok" }] }
            _ => fail("unexpected method")
          }
          conn.send_response(200, "OK", extra_headers={
            "Content-Type": "application/json",
          })
          conn.text.write(
            ({ "jsonrpc": "2.0", "id": id, "result": result } : Json).stringify(),
          )
        })
      })
      let config = @remote.RemoteMcpServerConfig::{
        name: "web",
        description: "",
        enabled: true,
        timeout_seconds: 5.0,
        url,
        headers: [("X-Test", "fixed")],
        exposure: @mcp.McpExposure::Codemode,
        tool_exposure: {},
      }
      let mut token = "first"
      let manager = @remote.RemoteMcpManager::connect([config], group~, requester_for=config => {
        if config.name != "web" {
          return None
        }
        Some(async fn(method_, endpoint, headers) {
          assert_eq(endpoint, url)
          headers["Authorization"] = "Bearer " + token
          @http.request_stream(method_, endpoint, headers~)
        })
      })
      defer manager.close()
      assert_true(manager.errors().is_empty(), msg=manager.errors().join("\n"))
      let tools = manager.tools()
      assert_eq(tools.length(), 1)
      assert_eq(tools[0].name, "mcp__web__echo")
      for value in ["second", "third"] {
        token = value
        let result = (tools[0].execute)(value, {}, (_, _) => ())
        assert_false(result.is_error)
        assert_true(result.content is [Text("ok")])
      }
      assert_eq(
        seen,
        ["first", "first", "second", "third"].map(t => {
          (Some("fixed"), Some("Bearer " + t))
        }),
      )
    })
  })
}
