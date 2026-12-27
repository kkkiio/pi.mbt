///|
struct MemoryTransport {
  sent : @async.Queue[Json]
  incoming : @async.Queue[Json]
}

///|
impl @jsonrpc.Transport for MemoryTransport with fn send(self, message) {
  self.sent.put(message)
}

///|
impl @jsonrpc.Transport for MemoryTransport with fn recv(self) {
  Some(self.incoming.get()) catch {
    _ => None
  }
}

///|
impl @jsonrpc.Transport for MemoryTransport with fn close(self) {
  self.sent.close()
  self.incoming.close()
}

///|
fn memory_transport() -> MemoryTransport {
  { sent: Queue(kind=Unbounded), incoming: Queue(kind=Unbounded), }
}

///|
async test "legacy batch mode dispatches elements" {
  @async.with_timeout(2000, () => {
    @async.with_task_group(group => {
      let transport = memory_transport()
      let client = @jsonrpc.Client(transport)
      defer client.close()
      let seen : @async.Queue[String] = Queue(kind=Unbounded)
      client.set_notification_handler((method_name, _) => {
        ignore(seen.try_put(method_name) catch { _ => false })
      })
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        client.run_message_pump()
      })
      group.spawn_bg(no_wait=true, allow_failure=true, () => client.run_writer())
      transport.incoming.put(
        Json::array([
          { "jsonrpc": "2.0", "method": "first", "params": {} },
          { "jsonrpc": "2.0", "method": "second", "params": {} },
        ]),
      )
      assert_eq(seen.get(), "first")
      assert_eq(seen.get(), "second")
    })
  })
}

///|
async test "reject_batches answers the batch with one invalid request error" {
  @async.with_timeout(2000, () => {
    @async.with_task_group(group => {
      let transport = memory_transport()
      let client = @jsonrpc.Client(transport, reject_batches=true)
      defer client.close()
      let seen : @async.Queue[String] = Queue(kind=Unbounded)
      client.set_notification_handler((method_name, _) => {
        ignore(seen.try_put(method_name) catch { _ => false })
      })
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        client.run_message_pump()
      })
      group.spawn_bg(no_wait=true, allow_failure=true, () => client.run_writer())
      transport.incoming.put(
        Json::array([{ "jsonrpc": "2.0", "method": "first", "params": {} }]),
      )
      assert_eq(transport.sent.get(), {
        "jsonrpc": "2.0",
        "id": null,
        "error": { "code": -32600, "message": "Invalid request" },
      })
      assert_true(seen.try_get() is None)
    })
  })
}
