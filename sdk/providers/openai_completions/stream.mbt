///|
priv struct Call {
  pos : Int32
  mut id : String
  mut name : String
  args : StringBuilder
}

///|
pub async fn[R : @io.BinaryReader] Chat::read_stream(
  self : Chat,
  reader : R,
  sink~ : async (@agent_loop.GenerationEvent) -> Unit,
) -> @agent_loop.GenerationMessage {
  let content : Array[@agent_loop.GenerationMessageContent] = []
  let calls : Map[Int32, Call] = Map([])
  let start = @env.now()
  let mut usage : @agent_loop.Usage? = None
  let mut reason : @agent_loop.StopReason = Pending
  fn partial() -> @agent_loop.GenerationMessage {
    {
      content: content.copy(),
      api: "openai-completions",
      provider: self.provider,
      model: self.model,
      stop_reason: reason,
      error_message: None,
      usage,
      timestamp: start,
    }
  }
  sink(Start(partial=partial()))
  let mut ended = false
  while @async.with_timeout(120000, async fn() { reader.read_until(b"\n") })
        is Some(raw) {
    let line = @utf8.decode_lossy(raw[:])
    guard line.has_prefix("data:") else { continue }
    let data = line[5:].trim()
    if data == "[DONE]" {
      break
    }
    let chunk = @json.parse(data)
    if chunk is { "error": _, .. } {
      fail("Chat stream error")
    }
    if chunk
      is {
        "usage": {
          "prompt_tokens": Number(i, ..),
          "completion_tokens": Number(o, ..),
          "total_tokens": Number(t, ..),
          ..
        } as u,
        ..
      } {
      let cached = match u {
        { "prompt_tokens_details": { "cached_tokens": Number(n, ..), .. }, .. } =>
          n.to_int()
        _ => 0
      }
      let thinking = match u {
        {
          "completion_tokens_details": { "reasoning_tokens": Number(n, ..), .. },
          ..
        } => Some(n.to_int())
        _ => None
      }
      usage = Some({
        input: i.to_int() - cached,
        output: o.to_int(),
        cache_read: cached,
        cache_write: 0,
        cache_write_1h: None,
        reasoning: thinking,
        total_tokens: t.to_int(),
        cost: { input: 0, output: 0, cache_read: 0, cache_write: 0, total: 0, },
      })
    }
    guard chunk is { "choices": [choice, ..], .. } else { continue }
    guard !ended else { fail("Unexpected choice after finish") }
    if choice is { "delta": delta, .. } {
      let thinking = match delta {
        { "reasoning_content": String(s), .. }
        | { "reasoning": String(s), .. } => s
        _ => ""
      }
      let reply = match delta {
        { "content": String(s), .. } => s
        _ => ""
      }
      for i, value in [thinking, reply] {
        guard !value.is_empty() else { continue }
        let think = i == 0
        let pos = content.length() - 1
        let old = match (think, content.last()) {
          (true, Some(Thinking(s, ..))) | (false, Some(Text(s, ..))) => Some(s)
          _ => None
        }
        let idx = if old is None { pos + 1 } else { pos }
        if old is None {
          content.push(
            if think {
              Thinking("", signature=Json("reasoning_content"))
            } else {
              Text("", signature=null)
            },
          )
          sink(
            if think {
              ThinkingStart(content_index=idx, partial=partial())
            } else {
              TextStart(content_index=idx, partial=partial())
            },
          )
        }
        let s = old.unwrap_or("") + value
        content[idx] = if think {
          Thinking(s, signature=Json("reasoning_content"))
        } else {
          Text(s, signature=null)
        }
        sink(
          if think {
            ThinkingDelta(content_index=idx, delta=value, partial=partial())
          } else {
            TextDelta(content_index=idx, delta=value, partial=partial())
          },
        )
      }
      if delta is { "tool_calls": Array(items), .. } {
        for item in items {
          guard item is { "index": Number(k, ..), "function": f, .. } else {
            fail("Invalid tool delta")
          }
          let key = k.to_int()
          let fresh = !calls.contains(key)
          if fresh {
            calls[key] = {
              pos: content.length(),
              id: "",
              name: "",
              args: StringBuilder(),
            }
            content.push(
              ToolCall(
                { id: "", name: "", arguments: {}, provider_executed: false, },
                signature=null,
              ),
            )
          }
          let call = calls[key]
          if item is { "id": String(id), .. } {
            call.id = id
          }
          if f is { "name": String(name), .. } {
            call.name = name
          }
          content[call.pos] = ToolCall(
            {
              id: call.id,
              name: call.name,
              arguments: {},
              provider_executed: false,
            },
            signature=null,
          )
          if fresh {
            sink(ToolCallStart(content_index=call.pos, partial=partial()))
          }
          if f is { "arguments": String(arg), .. } {
            call.args.write_string(arg)
            sink(
              ToolCallDelta(
                content_index=call.pos,
                delta=arg,
                partial=partial(),
              ),
            )
          }
        }
      }
    }
    if choice is { "finish_reason": String(r), .. } {
      ended = true
      reason = match r {
        "stop" if calls.is_empty() => Stop
        "tool_calls" | "stop" if !calls.is_empty() => ToolUse
        "length" => Length
        _ => fail("Unexpected finish reason \{r}")
      }
    }
  }
  guard ended else { fail("Incomplete chat stream") }
  for _, c in calls {
    guard !c.id.is_empty() && !c.name.is_empty() else {
      fail("Incomplete tool call")
    }
    let arguments = match
      (Some(@json.parse(c.args.to_string())) catch { _ => None }) {
      Some(Object(_) as args) => args
      _ if reason is Length => Json::empty_object()
      _ => fail("Invalid tool arguments")
    }
    content[c.pos] = ToolCall(
      { id: c.id, name: c.name, arguments, provider_executed: false, },
      signature=null,
    )
  }
  for i, block in content {
    match block {
      Thinking(s, ..) =>
        sink(ThinkingEnd(content_index=i, content=s, partial=partial()))
      Text(s, ..) =>
        sink(TextEnd(content_index=i, content=s, partial=partial()))
      ToolCall(c, ..) =>
        sink(ToolCallEnd(content_index=i, tool_call=c, partial=partial()))
      _ => ()
    }
  }
  partial()
}
