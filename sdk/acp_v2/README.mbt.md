# acp_v2

Native ACP v2 protocol model, NDJSON transport, and server state machine for `pim`.

## Files

- `protocol.mbt` — ACP v2 wire types, JSON codecs, and protocol semantics (message ids, state updates, tool-call patch updates, token usage, content blocks, slash-command metadata). Decoding is intentionally tolerant of unknown extension fields and uses JSON pattern matching instead of closed-schema validation.
- `protocol_v1.mbt` — ACP v1 compatibility codecs: initialize response, `session/load` parameters, blocking prompt results, and v1 session-update translation (`user_message_chunk`, `tool_call` creation, no `state_update`).
- `service.mbt` — `AgentSpec` and `SessionContext` interfaces that connect ACP dispatch to an application session implementation.
- `server.mbt` — JSON-RPC method dispatch, `initialize` negotiation, session lifecycle, prompt acceptance, cancellation notifications, and error-code mapping.
- `transport.mbt` — newline-delimited JSON transport over `moonbitlang/core/async/stdio` wired to `@jsonrpc.Client`.

## Usage

Create an `AgentSpec` with session handlers, then serve the connection over stdio:

```mbt nocheck
let spec = @acp_v2.agent_spec(
  info={ name: "pim", title: Some("pim"), version: "0.1.0" },
  prompt_image=false,
  prompt_embedded_context=true,
  new_session=async fn(params) { ... },
  resume_session=async fn(context, params) { ... },
  list_sessions=async fn(params) { ... },
  close_session=async fn(context, params) { ... },
  prompt=async fn(context, params) { ... },
)
@acp_v2.serve(spec)
```

`session/prompt` handlers return a `PromptResult { message_id }` immediately. The application is responsible for streaming `SessionUpdate` notifications through `SessionContext::session_update`, including `user_message`, `agent_message_chunk`, `tool_call_update`, `token_usage`, `usage_update`, `state_update running`, and final `state_update idle`. Before the final idle update, the application records the prompt total with `SessionContext::set_prompt_usage` so v1 clients receive the deprecated `PromptResponse.usage` field.

## Behavior

- ACP v2 and a ACP v1 compatibility mode are selected by the initialize `protocolVersion`; unsupported versions return JSON-RPC error `-32022`.
- `session/resume` with `replayFrom: { "type": "start" }` replays updates before responding and emits `replay_complete`.
- `session/cancel` is a notification handled by the session implementation.
- `token_usage` updates are sent to v2 clients unconditionally; v1 clients receive them only after advertising `clientCapabilities.session.tokenUsage` in `initialize`, otherwise their blocking prompt response carries the deprecated `usage` total (`inputTokens` counts fresh input only, `null` when no call was measured).
- No `session/set_config_option` or model selector is advertised; provider/model selection belongs to the agent process configuration.
