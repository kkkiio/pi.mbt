///|
async fn run_session_prompt(
  sandbox : Sandbox,
  mock : MockProvider,
  prompt_text : String,
  extra_args : Array[String],
) -> Unit {
  let args : Array[String] = [
    "--session-dir",
    sandbox.session_dir,
    "--tools",
    "",
  ]
  args.append(extra_args)
  args.push("-p")
  args.push(prompt_text)
  let out = run_pim(args, sandbox.env(mock.base_url()), sandbox.workspace)
  assert_eq(out.code, 0)
  assert_eq(out.stdout.trim(), "offline reply")
}

///|
async test "print sessions continue and resume from the journal" {
  guard e2e_enabled() else { return }
  @async.with_timeout(60000, () => {
    @async.with_task_group(group => {
      let sandbox = new_sandbox("pim-print-session-")
      defer sandbox.drop()
      let mock = start_mock_provider(group, async fn(_req, conn) {
        respond_sse(conn, text_events("session", "offline reply"))
      })
      run_session_prompt(sandbox, mock, "first", [])
      let names = @xfs.read_dir(sandbox.session_dir)
      assert_eq(names.length(), 1)
      let file = names[0]
      run_session_prompt(sandbox, mock, "second", ["--continue"])
      let id = match file.strip_suffix(".jsonl") {
        Some(prefix) => prefix.to_owned()
        None => file
      }
      run_session_prompt(sandbox, mock, "third", ["--resume", id])
      assert_eq(@xfs.read_dir(sandbox.session_dir).length(), 1)
      assert_eq(mock.requests.length(), 3)
      assert_eq(user_texts(mock.requests[0].body), ["first"])
      assert_eq(user_texts(mock.requests[1].body), ["first", "second"])
      assert_eq(user_texts(mock.requests[2].body), ["first", "second", "third"])
      let lines = parse_jsonl(
        @xfs.read_text_file(sandbox.session_dir + "/" + file),
      )
      assert_eq(json_str(lines[0], "type"), "session")
      let roles : Array[String] = []
      for index in 1..<lines.length() {
        roles.push(json_str(json_get(lines[index], "message"), "role"))
      }
      assert_eq(roles, [
        "user", "assistant", "user", "assistant", "user", "assistant",
      ])
    })
  })
}
