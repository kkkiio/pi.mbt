///|
test "OpenCode and Go accept GLM reasoning settings and require session credentials" {
  for go in [true, false] {
    let provider = @opencode.OpenCodeProvider::{
      api_key: "test",
      session_id: "session",
      go,
    }
    for effort in ["low", "high", "max"] {
      ignore(provider.new_llm("glm-5.3", thinking=effort))
    }
    for
      invalid in [{ ..provider, api_key: "", }, { ..provider, session_id: "", }] {
      try invalid.new_llm("glm-5.3") catch {
        _ => ()
      } noraise {
        _ => fail("missing session credentials")
      }
    }
  }
}
