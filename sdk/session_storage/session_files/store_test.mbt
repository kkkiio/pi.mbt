///|
async fn with_session_path(run : async (String, String) -> Unit) -> Unit {
  let dir = "./.pim-session-test-\{@random.Rand().uint64()}"
  let path = "\{dir}/session.jsonl"
  @fixture_fs.create_dir(dir)
  defer {
    if @fixture_fs.path_exists(path) {
      @fixture_fs.remove_file(path)
    }
    @fixture_fs.remove_dir(dir)
  }
  run(dir, path)
}

///|
async test "a file journal can be resumed into another agent session" {
  with_session_path((dir, path) => {
    let fresh = @session_files.create(path, cwd=dir)
    defer fresh.close()
    let llm = @faux.FauxLLM()
    llm.set_responses([
      @faux.faux_message([@faux.faux_text("first reply")]),
      @faux.faux_message([@faux.faux_text("second reply")]),
    ])
    assert_eq(@session_files.list(dir), [])
    let first = @agent_session.AgentSession(llm, journal=fresh)
    first.prompt([{ content: [Text("first")], timestamp: 1, }])
    fresh.close()
    assert_eq(@session_files.list(dir), ["session"])
    let restored = @session_files.open(path)
    defer restored.close()
    let second = @agent_session.AgentSession(llm, journal=restored)
    assert_eq(second.messages().length(), 2)
    second.prompt([{ content: [Text("second")], timestamp: 2, }])
    let saved = @session_files.read(path)
    assert_eq(saved.length(), 4)
    assert_eq(saved[2].parent_id, Some(saved[1].id))
  })
}

///|
async test "opening a journal with a torn UTF-8 tail preserves the active branch" {
  with_session_path((_, path) => {
    let complete =
      #|{"type":"session","version":3,"id":"hdr","timestamp":"1970-01-01T00:00:00.000Z","cwd":"/tmp"}
      #|{"type":"custom","id":"root","parentId":null,"timestamp":"1970-01-01T00:00:00.000Z","customType":"root"}
      #|{"type":"custom","id":"old","parentId":"root","timestamp":"1970-01-01T00:00:00.000Z","customType":"old"}
      #|{"type":"custom","id":"active","parentId":"root","timestamp":"1970-01-01T00:00:00.000Z","customType":"active"}
      #|
    let prefix = @utf8.encode(complete)
    let original = prefix + b"{\"data\":\"\xe4\xbd"
    @fixture_fs.write_bytes_to_file(path, original)
    assert_eq(@session_files.read(path).length(), 3)
    assert_eq(@fixture_fs.read_file_to_bytes(path), original)

    let restored = @session_files.open(path)
    defer restored.close()
    assert_eq([ for entry in restored.get_entries() => entry.id ], [
      "root", "active",
    ])
    assert_eq(@fixture_fs.read_file_to_bytes(path), prefix)
    let duplicate = try {
      ignore(
        restored.append([
          { id: "old", content: Custom(custom_type="duplicate", data=None), },
        ]),
      )
      false
    } catch {
      _ => true
    }
    assert_true(duplicate)
    let stored = restored.append([
      { id: "next", content: Custom(custom_type="next", data=None), },
    ])
    assert_eq(stored[0].parent_id, Some("active"))
    assert_eq([ for entry in @session_files.read(path) => entry.id ], [
      "root", "old", "active", "next",
    ])
  })
}

///|
async test "an unterminated complete entry survives reopening" {
  with_session_path((_, path) => {
    let original =
      #|{"type":"session","version":3,"id":"hdr","timestamp":"1970-01-01T00:00:00.000Z","cwd":"/tmp"}
      #|{"type":"custom","id":"last","parentId":null,"timestamp":"1970-01-01T00:00:00.000Z","customType":"last"}
    @fixture_fs.write_string_to_file(path, original)
    let restored = @session_files.open(path)
    defer restored.close()
    let stored = restored.append([
      { id: "next", content: Custom(custom_type="next", data=None), },
    ])
    assert_eq(stored[0].parent_id, Some("last"))
    assert_eq(@session_files.read(path).length(), 2)
  })
}
