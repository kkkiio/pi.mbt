///|
const MAX_FRAME_BYTES : Int32 = 32 * 1024 * 1024

///|
fn paced_context(
  context : @acp.AgentContext,
  output : @async.Mutex,
) -> @acp.AgentContext {
  @acp_core_agent.agent_context(
    request_broker=context.request_broker,
    notification_broker=async fn(
      notification,
    ) -> Unit raise @acp_core_agent.AgentContextError {
      output.acquire()
      output.release()
      (context.notification_broker)(notification)
    },
    client_info=context.client_info,
  )
}

///|
fn stdio_ports(lock : @async.Mutex) -> @acp_runtime.RuntimePorts {
  let base = @acp_runtime.runtime_stdio_ports(trace=event => {
    if !event.error_kind.is_empty() {
      @acp_runtime.runtime_stderr_trace(event)
    }
  })
  let writer : @acp_runtime.RuntimeWriterPort = {
    write: async fn(frame) {
      lock.acquire()
      defer lock.release()
      (base.writer.write)(frame)
    },
  }
  let rest = Ref(b"")
  let offset = Ref(0)
  let initial = Ref(true)
  let reader : @acp_runtime.RuntimeReaderPort = {
    read: async fn(max_len) {
      @async.pause()
      let line = @buffer.Buffer()
      let mut oversized = false
      while true {
        if offset.val == rest.val.length() {
          offset.val = 0
          match (base.reader.read)(64 * 1024) {
            Some(chunk) => rest.val = chunk
            None => {
              if line.is_empty() && !oversized {
                return None
              }
              rest.val = b"\n"
            }
          }
        }
        let chunk = rest.val[offset.val:]
        let end = chunk.find(b"\n")
        let n = end.unwrap_or(chunk.length())
        if line.length() + n > max_len - 1 {
          oversized = true
        }
        if !oversized {
          line.write_bytesview(chunk[:n])
        }
        if end is None {
          offset.val = rest.val.length()
          continue
        }
        offset.val += n + 1
        if oversized ||
          (
            line.length() > MAX_FRAME_BYTES &&
            line.view()[line.length() - 1] != b'\r'
          ) {
          (writer.write)(
            b"{\"jsonrpc\":\"2.0\",\"id\":null,\"error\":{\"code\":-32600,\"message\":\"ACP frame exceeds 32 MiB\"}}\n",
          )
          oversized = false
          line.reset()
          continue
        }
        if line.is_empty() || (line.length() == 1 && line.view()[0] == b'\r') {
          line.reset()
          continue
        }
        line.write_byte(b'\n')
        lock.acquire()
        lock.release()
        let frame = line.to_bytes()
        if initial.val {
          initial.val = false
          return Some(normalize_initialize_frame(frame))
        }
        return Some(frame)
      }
      None
    },
  }
  { ..base, reader, writer, }
}
