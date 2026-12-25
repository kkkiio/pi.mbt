///|
pub(all) struct Chat {
  endpoint : String
  provider : String
  model : String
  headers : Map[String, String]
  reasoning_effort : String?
}

///|
fn text(blocks : Array[@agent_loop.InputMessageContent]) -> String raise {
  blocks
  .map(b => {
    match b {
      Text(s) => s
      Image(..) => fail("Text input required")
    }
  })
  .join("\n")
}

///|
pub fn Chat::request(self : Chat, ctx : @agent_loop.Context) -> Json raise {
  guard ctx.hosted_tools.is_empty() else { fail("Hosted tools unavailable") }
  let messages : Array[Json] = []
  if !ctx.system_prompt.is_empty() {
    messages.push({ "role": "system", "content": ctx.system_prompt })
  }
  for msg in @providers.transform_messages(ctx.messages, supports_images=false) {
    match msg {
      User(u) => messages.push({ "role": "user", "content": text(u.content) })
      ToolResult(t) =>
        messages.push({
          "role": "tool",
          "tool_call_id": t.tool_call_id,
          "content": text(t.content),
        })
      Assistant(a) => {
        let calls : Array[Json] = []
        let reply = StringBuilder()
        let reasoning = StringBuilder()
        for block in a.content {
          match block {
            Text(s, ..) => reply.write_string(s)
            Thinking(s, ..) =>
              if a.provider == self.provider && a.model == self.model {
                reasoning.write_string(s)
              }
            ToolCall(c, ..) => {
              if c.provider_executed {
                fail("Hosted tools unavailable")
              }
              calls.push({
                "id": c.id,
                "type": "function",
                "function": {
                  "name": c.name,
                  "arguments": c.arguments.stringify(),
                },
              })
            }
            HostedToolResult(_) => fail("Hosted tools unavailable")
          }
        }
        let m : Map[String, Json] = {
          "role": "assistant",
          "content": Json(reply.to_string()),
        }
        if !calls.is_empty() {
          m["tool_calls"] = Json(calls)
        }
        if !reasoning.to_string().is_empty() {
          m["reasoning_content"] = Json(reasoning.to_string())
        }
        messages.push(Json::object(m))
      }
    }
  }
  let body : Map[String, Json] = {
    "model": Json(self.model),
    "stream": true,
    "stream_options": { "include_usage": true },
    "messages": Json(messages),
  }
  if self.reasoning_effort is Some(e) {
    body["reasoning_effort"] = Json(e)
  }
  if !ctx.tools.is_empty() {
    let tools : Array[Json] = []
    for t in ctx.tools {
      guard t.constrained_sampling is JsonSchema(strict~) else {
        fail("Chat tools require JSON Schema")
      }
      tools.push({
        "type": "function",
        "function": {
          "name": t.name,
          "description": t.description,
          "parameters": t.parameters,
          "strict": strict,
        },
      })
    }
    body["tools"] = Json(tools)
  }
  Json::object(body)
}

///|
pub impl @agent_loop.LLM for Chat with fn generate(self, ctx, sink~) {
  let body = self.request(ctx).stringify()
  let headers : Map[@http.CaseInsensitiveString, String] = Map([])
  for k, v in self.headers {
    headers[@http.CaseInsensitiveString(k)] = v
  }
  headers["Content-Type"] = "application/json"
  headers["Accept-Encoding"] = "identity"
  let client = @http.post_stream(self.endpoint, headers~)
  defer client.close()
  client.write(@utf8.encode(body))
  let res = client.end_request()
  guard res.code == 200 else { fail("\{self.provider} HTTP \{res.code}") }
  self.read_stream(client, sink~)
}

///|
/// Reports the 1M context window of GLM-5.3 served by OpenCode; other
/// chat-completions models stay unknown instead of borrowing a default.
pub impl @agent_loop.LLM for Chat with fn model_info(self : Chat) -> @agent_loop.ModelInfo {
  match self.model {
    "glm-5.3" => @agent_loop.ModelInfo::ModelInfo(context_window=1_000_000)
    _ => @agent_loop.ModelInfo::ModelInfo()
  }
}
