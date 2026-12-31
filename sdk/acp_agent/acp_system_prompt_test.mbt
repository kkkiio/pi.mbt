///|
async test "acp appends the configured system prompt after the built-in prompt" {
  @async.with_timeout(15000, () => {
    @async.with_task_group(group => {
      let dir = @xfs.create_temp_dir("pim-acp-append-prompt-")
      defer remove_temp_dir(dir)
      let seen = Ref("")
      let llm = FnLLM::new(fn(ctx) -> Reply {
        seen.val = ctx.system_prompt
        reply_text("ack")
      })
      let client = start_acp_test(
        group,
        test_config(
          llm,
          session_dir=Some(dir),
          session_dirs=[dir],
          append_system_prompt=Some(
            "You are in interactive mode, not a benchmark. Ask the user clarifying questions first when anything is unclear, and narrate progress as you work.",
          ),
        ),
      )
      ignore(client.initialize_v2())
      let session_id = client.new_session(dir)
      ignore(client.prompt(session_id, "hi"))
      client.wait_idle(session_id)
      guard seen.val.split_once("expert coding assistant") is Some(_) else {
        fail("missing built-in role line")
      }
      guard seen.val.split_once("You are in interactive mode") is Some(_) else {
        fail("missing appended prompt")
      }
      assert_true(
        seen.val
        .split_once("expert coding assistant")
        .map(pair => pair.1.contains("You are in interactive mode"))
        .unwrap_or(false),
      )
    })
  })
}
