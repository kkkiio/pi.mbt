# acp_agent

`pim`'s ACP v2 adapter: persistent sessions, prompt queueing/cancellation, journal replay, session listing, and model-facing event translation.

## Configuration

`AcpConfig` is constructed by the CLI and passed to `serve`:

- `llm_factory : (String) -> &LLM` creates the model bound to a session id.
- `session_dir` / `session_dirs` resolve persistence and listing locations.
- `active_tools`, `hosted_tools`, `tools`, `tools_provider` configure tools per connection.
- `prompt_image` controls the advertised `image` prompt capability.
- `version` is advertised as the agent implementation version.

```mbt nocheck
let config = @acp_agent.AcpConfig::AcpConfig(
  llm_factory=fn(session_id) { ... },
  session_dir=fn(cwd) { Some(dir) },
  prompt_image=true,
)
@acp_agent.serve(config)
```

## Files

- `config.mbt` — `AcpConfig`, `LlmFactory`, `SessionDirResolver`, and `ToolsProvider`.
- `server.mbt` — ACP v2 handlers for `session/new`, `session/resume`, `session/list`, `session/close`, `session/prompt`, and `session/cancel`; journal replay.
- `session.mbt` — session prompt queue, background turn execution, `state_update` lifecycle, cancellation, and model event translation.
- `sessions.mbt` — persisted JSONL session discovery, title extraction, mtime ordering, and cursor pagination.
- `translate.mbt` — translation from pim messages and tool events to ACP v2 content and tool-call updates.
- `stream.mbt` — text/thought delta batching with per-message ids.
- `plan.mbt` — the `plan` tool: writes plan Markdown to `<session_dir>/plans/` and feeds the ACP plan channel.

## Prompt lifecycle

A `session/prompt` request immediately creates a user `messageId` and returns `PromptResult { message_id }`. Accepted prompts are queued per session and executed in FIFO order. Each turn emits `state_update running`, streamed message/thought chunks, tool-call patch updates, per-call `token_usage` and context-window `usage_update` reports, and a final `state_update idle` with `stopReason` (`end_turn`, `max_tokens`, `cancelled`, or `error`). `session/cancel` aborts the active turn and drops queued prompts; `session/close` and `session/resume` cancel active work before releasing or replacing the session.

Model/provider selection is fixed per agent process; session configuration options are not advertised, so models do not change inside a session.

## Token usage

Every measured model call emits one `token_usage` update carrying ACP `Usage` counts: `inputTokens` includes cached input (`cachedReadTokens` and `cachedWriteTokens` are parts of it), `outputTokens` includes reasoning (`thoughtTokens`), `totalTokens` equals `inputTokens + outputTokens`, and `model` is the provider's model id. When the model's context window is known, a `usage_update` with `used` (the call's total tokens) and `size` (the window) follows it; unknown models omit `usage_update` but still report `token_usage`. History replay does not repeat model calls.

ACP v2 clients always receive per-call `token_usage`; v1 clients must opt in with `clientCapabilities.session.tokenUsage: {}`. Without opt-in, the blocking v1 prompt response carries the deprecated `usage` prompt total (fresh `inputTokens`, cache counts beside it, `null` when nothing was measured).

## Plan tool

Every session registers the `plan` tool (`ModelOnly` exposure: declared to the model, not callable from codemode scripts). The model records a research plan as complete Markdown (`content`, optional `title`); the tool writes it to the session-scoped `<session_dir>/plans/<session-id>/<slug>-plan.md` and the adapter reports a v2 `plan_update` (Markdown plus the absolute file path) for client-side review. The plan replaces any earlier plan under the same `planId`. ACP v1 clients have no plan channel, so the same content degrades to an `agent_message_chunk`. `session/resume` and `session/load` re-derive the `plan_update` from the journal during replay, and when session persistence is disabled the tool reports the plan without a file. The same adapter serves ACP v2 clients (Devin, Zed `acp-beta`) and ACP v1 clients (stock Zed 1.33) through `sdk/acp_v2` protocol-version routing.
