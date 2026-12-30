///|
fn codex_sse_event(event : String, data : String) -> String {
  "event: \{event}\ndata: \{data}\n\n"
}

///|
fn make_codex_test_jwt(
  account_id : String,
  plan_type~ : String = "plus",
) -> String {
  fn b64url(text : String) -> String {
    @base64.encode(@utf8.encode(text), padding=false, url_safe=true)
  }

  let payload : Json = {
    "https://api.openai.com/auth": {
      "chatgpt_account_id": account_id,
      "chatgpt_plan_type": plan_type,
    },
    "email": "dev@example.com",
  }
  let header = b64url("{\"alg\":\"RS256\",\"typ\":\"JWT\"}")
  "\{header}.\{b64url(payload.stringify())}.sig"
}

///|
fn codex_search_sse() -> String {
  let search_added = "{\"id\":\"ws_1\",\"type\":\"web_search_call\",\"status\":\"in_progress\",\"action\":{\"type\":\"search\",\"queries\":[\"MoonBit\"]}}"
  let search_done = "{\"id\":\"ws_1\",\"type\":\"web_search_call\",\"status\":\"completed\",\"action\":{\"type\":\"search\",\"queries\":[\"MoonBit\"],\"sources\":[{\"type\":\"url\",\"url\":\"https://www.moonbitlang.com/\",\"title\":\"MoonBit\",\"snippet\":\"A programming language\"}]}}"
  let message = "{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"status\":\"completed\",\"content\":[{\"type\":\"output_text\",\"text\":\"ok\",\"annotations\":[]}]}"
  let added_message = "{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"status\":\"in_progress\",\"content\":[]}"
  codex_sse_event(
    "response.created", "{\"type\":\"response.created\",\"response\":{\"status\":\"in_progress\"}}",
  ) +
  codex_sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":" +
    search_added +
    "}",
  ) +
  codex_sse_event(
    "response.web_search_call.searching", "{\"type\":\"response.web_search_call.searching\",\"output_index\":0}",
  ) +
  codex_sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":" +
    search_done +
    "}",
  ) +
  codex_sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":1,\"item\":" +
    added_message +
    "}",
  ) +
  codex_sse_event(
    "response.output_text.delta", "{\"type\":\"response.output_text.delta\",\"output_index\":1,\"delta\":\"ok\"}",
  ) +
  codex_sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":1,\"item\":" +
    message +
    "}",
  ) +
  codex_sse_event(
    "response.completed",
    "{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[" +
    search_done +
    "," +
    message +
    "],\"error\":null,\"incomplete_details\":null,\"usage\":{\"input_tokens\":3,\"output_tokens\":2,\"total_tokens\":5}}}",
  )
}

///|
fn codex_simple_sse() -> String {
  let message = "{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"status\":\"completed\",\"content\":[{\"type\":\"output_text\",\"text\":\"ok\",\"annotations\":[]}]}"
  let added_message = "{\"id\":\"msg_1\",\"type\":\"message\",\"role\":\"assistant\",\"status\":\"in_progress\",\"content\":[]}"
  codex_sse_event(
    "response.created", "{\"type\":\"response.created\",\"response\":{\"status\":\"in_progress\"}}",
  ) +
  codex_sse_event(
    "response.output_item.added",
    "{\"type\":\"response.output_item.added\",\"output_index\":0,\"item\":" +
    added_message +
    "}",
  ) +
  codex_sse_event(
    "response.output_text.delta", "{\"type\":\"response.output_text.delta\",\"output_index\":0,\"delta\":\"ok\"}",
  ) +
  codex_sse_event(
    "response.output_item.done",
    "{\"type\":\"response.output_item.done\",\"output_index\":0,\"item\":" +
    message +
    "}",
  ) +
  codex_sse_event(
    "response.completed",
    "{\"type\":\"response.completed\",\"response\":{\"status\":\"completed\",\"output\":[" +
    message +
    "],\"error\":null,\"incomplete_details\":null,\"usage\":{\"input_tokens\":1,\"output_tokens\":1,\"total_tokens\":2}}}",
  )
}

///|
async fn respond_codex_sse(
  conn : @http.ServerConnection,
  body : String,
) -> Unit {
  conn.send_response(200, "OK", extra_headers={
    "Content-Type": "text/event-stream",
  })
  conn.text.write(body)
  conn.end_response()
}

///|
async fn with_codex_mock(
  handler : async (String, Json, Map[String, String], @http.ServerConnection) -> Unit,
  run : async (String) -> Unit,
) -> Unit {
  let server : @http.Server = Server(@socket.Addr::parse("127.0.0.1:0"))
  defer server.close()
  let base_url = "http://127.0.0.1:\{server.local_addr().port}"
  @async.with_task_group(group => {
    group.spawn_bg(no_wait=true, allow_failure=true, () => {
      server.run_forever((req, conn) => {
        let headers : Map[String, String] = Map([])
        for key, value in req.headers {
          headers[key.to_string().to_lower()] = value
        }
        let raw = conn.text.read_all() catch { _ => "" }
        let body = if raw == "" {
          Json::null()
        } else {
          @json.parse(raw) catch {
            _ => Json::null()
          }
        }
        handler(req.path, body, headers, conn)
      })
    })
    run(base_url)
  })
}

///|
async fn write_codex_auth(
  dir : String,
  access_token : String,
  refresh_token : String,
  expires_at_ms : Int64,
) -> String {
  let path = "\{dir}/auth.json"
  let auth : Json = {
    "openai-codex": {
      "type": "oauth",
      "access": access_token,
      "refresh": refresh_token,
      "expires": expires_at_ms.to_double(),
      "accountId": "acct-test",
    },
  }
  @xfs.write_text_file_atomic(path, auth.stringify())
  path
}

///|
async test "codex request shape, hosted web search decoding, and replay" {
  let dir = @xfs.create_temp_dir("pim-codex-provider-")
  defer (@xfs.remove_dir(dir) catch { _ => () })
  let jwt = make_codex_test_jwt("acct-test")
  let store_path = write_codex_auth(
    dir,
    jwt,
    "rt-initial",
    @env.now().reinterpret_as_int64() + 3_600_000L,
  )
  let requests : Array[Json] = []
  let headers_seen : Array[Map[String, String]] = []
  with_codex_mock(
    (_path, body, headers, conn) => {
      requests.push(body)
      headers_seen.push(headers)
      respond_codex_sse(conn, codex_search_sse())
    },
    base_url => {
      let config : @openai_oauth.Config = {
        ..@openai_oauth.Config::default(),
        responses_url: "\{base_url}/backend-api/codex/responses",
      }
      let provider = @openai_codex.OpenAICodexProvider(store_path~, config~)
      let llm = provider.new_llm("gpt-6.3-astra", thinking="low")
      let user : @agent_loop.AgentMessage = User({
        content: [Text("Search for MoonBit")],
        timestamp: 1,
      })
      let context : @agent_loop.Context = {
        system_prompt: "Today is 2026-12-30 (UTC).",
        messages: [user],
        hosted_tools: [WebSearch],
        tools: [
          {
            name: "test_function",
            description: "A client-executed function",
            parameters: { "type": "object" },
            constrained_sampling: JsonSchema(strict=false),
            execution_mode: @agent_loop.ToolExecutionMode::Parallel,
          },
        ],
      }
      let first = llm.generate(context, sink=_ => ())
      assert_true(first.stop_reason is Stop)
      assert_eq(requests.length(), 1)
      let headers = headers_seen[0]
      assert_eq(headers.get("authorization"), Some("Bearer \{jwt}"))
      assert_eq(headers.get("chatgpt-account-id"), Some("acct-test"))
      assert_eq(headers.get("openai-beta"), Some("responses=experimental"))
      assert_eq(headers.get("originator"), Some("codex_cli_rs"))
      assert_eq(
        headers.get("user-agent"),
        Some("codex_cli_rs/\{@openai_oauth.DefaultClientVersion}"),
      )
      assert_eq(
        headers.get("version"),
        Some(@openai_oauth.DefaultClientVersion),
      )
      assert_eq(headers.get("accept"), Some("text/event-stream"))
      assert_eq(headers.get("accept-encoding"), Some("identity"))
      guard requests[0]
        is {
          "model": "gpt-6.3-astra",
          "store": false,
          "stream": true,
          "input": [developer, user_item, ..],
          "tools": [web_search, function],
          "tool_choice": "auto",
          "parallel_tool_calls": true,
          "text": { "verbosity": "low", .. },
          "include": ["reasoning.encrypted_content"],
          "reasoning": { "effort": "low", "summary": "auto", .. },
          ..
        } else {
        fail("unexpected codex request body")
      }
      guard developer
        is { "role": "developer", "content": "Today is 2026-12-30 (UTC).", .. } else {
        fail("system prompt should be a leading developer item")
      }
      guard user_item
        is {
          "role": "user",
          "content": [
            { "type": "input_text", "text": "Search for MoonBit", .. },
          ],
          ..
        } else {
        fail("unexpected user input item")
      }
      guard web_search
        is {
          "type": "web_search",
          "external_web_access": true,
          "search_content_types": ["text", "image"],
          ..
        } else {
        fail("expected hosted web_search declaration")
      }
      guard function
        is { "type": "function", "name": "test_function", "strict": false, .. } else {
        fail("expected local function tool declaration")
      }
      assert_true(!(requests[0] is { "instructions": _, .. }))
      guard first.content
        is [
          ToolCall(
            {
              id: "ws_1",
              name: "web_search",
              arguments: { "type": "search", "queries": ["MoonBit"], .. },
              provider_executed: true,
            },
            signature=Null,
          ),
          HostedToolResult(
            {
              tool_call_id: "ws_1",
              tool_name: "web_search",
              result: search_item,
            },
          ),
          Text("ok", ..),
        ] else {
        fail("expected hosted search followed by assistant text")
      }
      guard search_item
        is {
          "type": "web_search_call",
          "id": "ws_1",
          "status": "completed",
          "action": { "type": "search", "queries": ["MoonBit"], .. },
          ..
        } else {
        fail("expected verbatim web_search_call item")
      }
      let second = llm.generate(
        {
          ..context,
          messages: [user, Assistant(first), user],
          hosted_tools: [],
        },
        sink=_ => (),
      )
      guard requests[1]
        is {
          "tools": [{ "type": "function", .. }],
          "input": [
            developer2,
            user_item_first,
            replayed_search,
            replayed_text,
            user_item_last,
          ],
          ..
        } else {
        fail("expected replay input without hosted tools")
      }
      assert_eq(developer2, developer)
      assert_eq(user_item_first, user_item)
      assert_eq(user_item_last, user_item)
      assert_eq(replayed_search, search_item)
      assert_true(replayed_text is { "type": "message", .. })
      assert_eq(second.content[0].to_json(), first.content[0].to_json())
      let web_fetch_error = try {
        ignore(
          llm.generate({ ..context, hosted_tools: [WebFetch], tools: [], }, sink=_ => {
            ()
          }),
        )
        ""
      } catch {
        err => err.to_string()
      }
      assert_true(web_fetch_error.contains("Hosted web fetch is unsupported"))
    },
  )
}

///|
async test "codex 401 forces one token refresh and retry" {
  let dir = @xfs.create_temp_dir("pim-codex-provider-401-")
  defer (@xfs.remove_dir(dir) catch { _ => () })
  let initial_jwt = make_codex_test_jwt("acct-test")
  let refreshed_jwt = make_codex_test_jwt("acct-test", plan_type="pro")
  let store_path = write_codex_auth(
    dir,
    initial_jwt,
    "rt-initial",
    @env.now().reinterpret_as_int64() + 3_600_000L,
  )
  let responses_calls = Ref(0)
  let refresh_calls = Ref(0)
  with_codex_mock(
    (path, _body, headers, conn) => {
      if path == "/oauth/token" {
        refresh_calls.val += 1
        conn.send_response(200, "OK", extra_headers={
          "Content-Type": "application/json",
        })
        conn.text.write(
          "{\"access_token\":\"" +
          refreshed_jwt +
          "\",\"refresh_token\":\"rt-rotated\",\"expires_in\":3600}",
        )
        conn.end_response()
      } else {
        responses_calls.val += 1
        if headers.get("authorization") == Some("Bearer \{initial_jwt}") {
          conn.send_response(401, "Unauthorized", extra_headers={
            "Content-Type": "application/json",
          })
          conn.text.write("{\"error\":{\"message\":\"token expired\"}}")
          conn.end_response()
        } else if headers.get("authorization") ==
          Some("Bearer \{refreshed_jwt}") {
          respond_codex_sse(conn, codex_simple_sse())
        } else {
          conn.send_response(403, "Forbidden")
          conn.end_response()
        }
      }
    },
    base_url => {
      let config : @openai_oauth.Config = {
        ..@openai_oauth.Config::default(),
        token_url: "\{base_url}/oauth/token",
        responses_url: "\{base_url}/backend-api/codex/responses",
      }
      let provider = @openai_codex.OpenAICodexProvider(store_path~, config~)
      let llm = provider.new_llm("gpt-6.3-astra", thinking="low")
      let message = llm.generate(
        { system_prompt: "", messages: [], tools: [], hosted_tools: [], },
        sink=_ => (),
      )
      assert_true(message.stop_reason is Stop)
      assert_eq(responses_calls.val, 2)
      assert_eq(refresh_calls.val, 1)
      let auth = @json.parse(@xfs.read_text_file(store_path))
      assert_true(
        auth
        is {
          "openai-codex": {
            "type": "oauth",
            "access": String(access),
            "refresh": String(refresh),
            ..
          },
          ..
        } &&
        access == refreshed_jwt &&
        refresh == "rt-rotated",
      )
    },
  )
}
