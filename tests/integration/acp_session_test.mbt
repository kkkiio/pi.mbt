///|
fn write_session_file(
  dir : String,
  name : String,
  content : String,
) -> Unit raise {
  @xfs.create_dir(dir)
  @xfs.write_bytes_file(dir + "/" + name, @utf8.encode(content))
}

///|
fn session_header(cwd : String) -> String {
  let header : Json = {
    "type": "session",
    "version": 3,
    "id": "header",
    "cwd": cwd,
    "timestamp": "2026-01-01T00:00:00.000Z",
  }
  header.stringify()
}

///|
fn session_user_entry(text : String) -> String {
  let entry : Json = {
    "type": "message",
    "id": "u1",
    "parentId": null,
    "timestamp": "2026-01-01T00:00:01.000Z",
    "message": {
      "role": "user",
      "content": [{ "type": "text", "text": text }],
      "timestamp": 1,
    },
  }
  entry.stringify()
}

///|
fn repeated_x(count : Int32) -> String {
  let buf = StringBuilder()
  for _ in 0..<count {
    buf.write_char('x')
  }
  buf.to_string()
}

///|
async test "session list paginates filters by cwd and normalizes titles" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-list-")
      defer sandbox.drop()
      let dir = sandbox.session_dir
      write_session_file(
        dir,
        "titled.jsonl",
        session_header(sandbox.workspace) +
        "\n" +
        session_user_entry("  hello \n  world  ") +
        "\n",
      )
      write_session_file(
        dir,
        "other-cwd.jsonl",
        session_header("/other/project") +
        "\n" +
        session_user_entry("other project") +
        "\n",
      )
      write_session_file(dir, "broken.jsonl", "not json\n")
      write_session_file(
        dir,
        "header-only.jsonl",
        session_header(sandbox.workspace) + "\n",
      )
      write_session_file(
        dir,
        "large.jsonl",
        session_header(sandbox.workspace) +
        "\n" +
        session_user_entry("LargePrompt " + repeated_x(70 * 1024)) +
        "\n",
      )
      for i in 0..<52 {
        let name = "page-\{i}.jsonl"
        write_session_file(
          dir,
          name,
          session_header(sandbox.workspace) +
          "\n" +
          session_user_entry("page \{i}") +
          "\n",
        )
      }
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env("http://127.0.0.1:1"),
        sandbox.workspace,
      )
      ignore(client.initialize_v2())
      let listed = client.request("session/list", { "cwd": sandbox.workspace })
      let sessions = json_get(listed, "sessions")
      assert_eq(json_array_length(sessions), 50)
      assert_eq(json_str(listed, "nextCursor"), "50")
      let page2 = client.request("session/list", {
        "cwd": sandbox.workspace,
        "cursor": "50",
      })
      assert_eq(json_array_length(json_get(page2, "sessions")), 5)
      assert_false(json_has(page2, "nextCursor"))
      let ids : Array[String] = []
      let titled : Array[Json] = []
      let mut header_only_title_missing = false
      let mut large_title = ""
      for page in [sessions, json_get(page2, "sessions")] {
        let count = json_array_length(page)
        for i in 0..<count {
          let session = json_array_get(page, i)
          let id = json_str(session, "sessionId")
          ids.push(id)
          if id == "titled" {
            titled.push(session)
          }
          if id == "header-only" {
            header_only_title_missing = !json_has(session, "title")
          }
          if id == "large" {
            large_title = json_str(session, "title")
          }
        }
      }
      assert_eq(ids.length(), 55)
      assert_false(ids.contains("other-cwd"))
      assert_false(ids.contains("broken"))
      guard titled is [titled_session] else { fail("expected titled session") }
      assert_eq(json_str(titled_session, "cwd"), sandbox.workspace)
      assert_eq(json_str(titled_session, "title"), "hello world")
      assert_true(header_only_title_missing)
      assert_true(large_title.has_prefix("LargePrompt"))
      let mut other_cwd = ""
      let mut cursor : String? = None
      for _ in 0..<3 {
        let params : Json = match cursor {
          Some(cursor) => { "cursor": cursor }
          None => {}
        }
        let page_result = client.request("session/list", params)
        let page_sessions = json_get(page_result, "sessions")
        for i in 0..<json_array_length(page_sessions) {
          let session = json_array_get(page_sessions, i)
          if json_str(session, "sessionId") == "other-cwd" {
            other_cwd = json_str(session, "cwd")
          }
        }
        match page_result {
          { "nextCursor": String(next), .. } => cursor = Some(next)
          _ => {
            cursor = None
            break
          }
        }
      }
      assert_eq(other_cwd, "/other/project")
      let scoped = client.request("session/list", { "cwd": "/other/project" })
      let other_sessions = json_get(scoped, "sessions")
      assert_eq(json_array_length(other_sessions), 1)
      assert_eq(
        json_str(json_array_get(other_sessions, 0), "sessionId"),
        "other-cwd",
      )
      ignore(client.shutdown())
    })
  })
}

///|
async test "session resume replay filters orphaned journal entries" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-acp-replay-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, async fn(req, conn) {
        if has_tool_output(req.body) {
          respond_sse(conn, text_events("replay", "acp-offline"))
        } else {
          respond_sse(
            conn,
            tool_call_events("call_replay", "bash", {
              "command": "echo acp-offline",
            }),
          )
        }
      })
      let client = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session(sandbox.workspace)
      let prompt_text = "hello replay"
      let accepted = client.prompt(session_id, prompt_text)
      let message_id = json_str(accepted, "messageId")
      client.wait_idle(session_id)
      ignore(client.shutdown())

      let path = sandbox.session_dir + "/" + session_id + ".jsonl"
      let entries = parse_jsonl(@xfs.read_text_file(path))
      let out : Array[Json] = []
      let mut inserted = false
      for entry in entries {
        if !inserted &&
          entry is { "type": "message", "message": { "role": "user", .. }, .. } {
          out.push({
            "type": "message",
            "id": "other",
            "parentId": null,
            "timestamp": "2026-01-01T00:00:01.000Z",
            "message": {
              "role": "user",
              "content": [{ "type": "text", "text": "abandoned" }],
              "timestamp": 1,
            },
          })
          inserted = true
        }
        out.push(entry)
      }
      let buf = StringBuilder()
      for entry in out {
        buf.write_string(entry.stringify())
        buf.write_string("\n")
      }
      @xfs.write_bytes_file(path, @utf8.encode(buf.to_string()))

      let resumed = start_acp(
        group,
        ["acp"],
        sandbox.env(mock.base_url()),
        sandbox.workspace,
      )
      ignore(resumed.initialize_v2())
      ignore(
        resumed.request("session/resume", {
          "sessionId": session_id,
          "cwd": sandbox.workspace,
          "replayFrom": { "type": "start" },
        }),
      )
      let replayed = resumed.updates(session_id)
      assert_true(updates_of(replayed, "replay_complete").length() == 1)
      guard updates_of(replayed, "user_message") is [user] else {
        fail("expected one replayed user_message")
      }
      assert_eq(json_get(user, "messageId"), Json::string(message_id))
      assert_eq(
        json_str(json_array_get(json_get(user, "content"), 0), "text"),
        prompt_text,
      )
      assert_eq(agent_text(replayed), "acp-offline")
      assert_true(
        has_status(updates_of(replayed, "tool_call_update"), "completed"),
      )
      ignore(resumed.shutdown())
    })
  })
}
