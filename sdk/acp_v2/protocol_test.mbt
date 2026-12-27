///|
fn prompt_params_json(idempotency_key : Json) -> Json {
  {
    "sessionId": "session-1",
    "prompt": [{ "type": "text", "text": "hello" }],
    "idempotencyKey": idempotency_key,
  }
}

///|
test "prompt parser reads a valid idempotency key" {
  let parsed = @acp_v2.parse_prompt_params(prompt_params_json("retry-key"))
  assert_eq(parsed.idempotency_key, Some("retry-key"))
}

///|
test "prompt parser ignores idempotency key when unsupported" {
  let parsed = @acp_v2.parse_prompt_params(
    prompt_params_json({ "not": "a string" }),
    support_idempotency_key=false,
  )
  assert_eq(parsed.idempotency_key, None)
}

///|
test "prompt parser rejects a malformed supported idempotency key" {
  let outcome = try {
    @acp_v2.parse_prompt_params(prompt_params_json({ "not": "a string" }))
    |> ignore
    "accepted"
  } catch {
    @acp_v2.AcpError::InvalidParams(..) => "invalid"
    _ => "other error"
  }
  assert_eq(outcome, "invalid")
}
