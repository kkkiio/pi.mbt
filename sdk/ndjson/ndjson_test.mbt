///|
async test "ndjson transport skips blank and invalid lines and frames outgoing messages" {
  @async.with_timeout(5000, () => {
    @async.with_task_group(group => {
      let (in_r, in_w) = @io.memory_pipe()
      let (out_r, out_w) = @io.memory_pipe()
      let closed = Ref(false)
      let transport = @ndjson.NdjsonTransport(
        @io.Utf8Reader(in_r),
        @io.Utf8Writer(out_w),
        on_close=fn() { closed.val = true },
      )
      let client = @jsonrpc.Client(transport)
      let seen : @async.Queue[String] = @async.Queue(kind=Unbounded)
      client.set_notification_handler((method_name, _) => {
        ignore(seen.try_put(method_name) catch { _ => false })
      })
      group.spawn_bg(no_wait=true, allow_failure=true, () => {
        client.run_message_pump()
      })
      group.spawn_bg(no_wait=true, allow_failure=true, () => client.run_writer())
      let first : Json = { "jsonrpc": "2.0", "method": "first", "params": {} }
      let second : Json = { "jsonrpc": "2.0", "method": "second", "params": {} }
      let incoming = "\n\r\nnot json\n" +
        first.stringify() +
        "\r\n" +
        second.stringify() +
        "\n"
      in_w.write(@utf8.encode(incoming))
      assert_eq(seen.get(), "first")
      assert_eq(seen.get(), "second")
      let outgoing : Json = {
        "jsonrpc": "2.0",
        "method": "outgoing",
        "params": { "v": 1 },
      }
      client.notify(method_="outgoing", params={ "v": 1 })
      let line = @io.Utf8Reader(out_r).read_until("\n")
      assert_eq(line, Some(outgoing.stringify()))
      client.close()
      assert_true(closed.val)
      in_w.close()
      out_r.close()
    })
  })
}

///|
async test "ndjson transport returns none at end of input" {
  @async.with_timeout(2000, () => {
    @async.with_task_group(group => {
      let (in_r, in_w) = @io.memory_pipe()
      let (out_r, out_w) = @io.memory_pipe()
      let transport = @ndjson.NdjsonTransport(
        @io.Utf8Reader(in_r),
        @io.Utf8Writer(out_w),
        on_close=fn() { () },
      )
      let only : Json = { "jsonrpc": "2.0", "method": "only", "params": {} }
      group.spawn_bg(no_wait=true, () => {
        in_w.write(@utf8.encode(only.stringify() + "\n"))
        in_w.close()
      })
      assert_eq(@jsonrpc.Transport::recv(transport), Some(only))
      assert_eq(@jsonrpc.Transport::recv(transport), None)
      out_r.close()
    })
  })
}

///|
async test "ndjson transport send writes one line" {
  @async.with_timeout(2000, () => {
    @async.with_task_group(group => {
      let (in_r, in_w) = @io.memory_pipe()
      let (out_r, out_w) = @io.memory_pipe()
      let transport = @ndjson.NdjsonTransport(
        @io.Utf8Reader(in_r),
        @io.Utf8Writer(out_w),
        on_close=fn() { () },
      )
      let echo : Json = { "jsonrpc": "2.0", "method": "echo", "params": {} }
      group.spawn_bg(no_wait=true, () => {
        assert_eq(
          @io.Utf8Reader(out_r).read_until("\n"),
          Some(echo.stringify()),
        )
      })
      @jsonrpc.Transport::send(transport, echo)
      in_w.close()
    })
  })
}
