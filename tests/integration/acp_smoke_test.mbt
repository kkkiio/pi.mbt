///|

///|
async test "acp v2 negotiates an unsupported protocol version down to 2" {
  guard e2e_enabled() else { return }
  @async.with_timeout(30000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-v2-neg-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, async fn(_req, conn) {
        respond_sse(conn, text_events("neg", "ok"))
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      let _ = ()
      let init = client.request("initialize", {
        "protocolVersion": 3,
        "info": { "name": "future", "version": "1.0" },
        "capabilities": {},
      })
      assert_eq(json_get(init, "protocolVersion"), Json::number(2.0))
      let _ = client.shutdown()
    })
  })
}
