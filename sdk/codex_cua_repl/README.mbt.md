# codex_cua_repl

Native-only integration with ChatGPT.app's `cua_repl` MCP server: browser use and
computer use through a persistent JavaScript REPL.

## Session flow

```mermaid
sequenceDiagram
    participant U as User
    participant S as ACP session
    participant P as codex_cua_repl session
    participant N as cua_repl

    U->>S: session/new or session/resume
    S->>P: open_session(group, session_id, options)
    P->>N: connect per-session MCP server
    N-->>P: tools/list: js, js_reset, turn_ended
    P-->>S: CuaReplSession { tools, listener, close }

    U->>S: prompt
    S->>P: Loop(AgentStart) (first attempt)
    P->>P: create turn_id and started_at
    S->>N: tools/call js + _meta[x-codex-turn-metadata]
    N-->>S: text/image result
    S-->>U: agent_settled(aborted)
    S->>P: AgentSettled event
    P->>N: spawn turn_ended {Stop|Interrupt, session_id, turn_id}

    U->>S: session/close
    S->>P: close()
    P->>N: wait pending turn_ended (≤5s), then close
```

## API

```mbt nocheck
pub fn discover_runtime(options? : CuaReplOptions) -> CuaReplRuntime raise CuaReplError

pub fn stdio_command(
  runtime : CuaReplRuntime,
  shim_mode? : CuaReplShimMode = Inline,
) -> (String, Array[String])

pub struct CuaReplSession {
  tools : Array[@tools.ToolDefinition]
  close : (async () -> Unit)?
  listener : (async (@agent_session.AgentSessionEvent) -> Unit)?
}

pub async fn open_session(
  group~ : @async.TaskGroup,
  session_id~ : String,
  options~ : CuaReplOptions = CuaReplOptions::new(),
) -> CuaReplSession
```

- `CuaReplOptions`: `app_path`, `codex_home`, `chrome_only_backends=true`,
  `timeout_seconds=120.0`, `shim_mode=Inline`, `env_overrides`, `on_error`.
- `CuaReplRuntime`: resolved launch command, arguments, environment, and plugin
  version.
- `discover_runtime` / `stdio_command` resolve the local runtime: ChatGPT.app,
  the newest Codex `unified-computer-use` plugin config (falling back to the
  app's `cua_node/bin/node_repl`), and the launch spec. It filters app-only flags
  and defaults browser backends to Chrome.
- `open_session` opens one independent `cua_repl` connection and returns its
  tools, event listener, and cleanup; the host merges these into its own
  per-session tools. On discovery/connection failure it reports through
  `on_error` and returns an empty session.

## What the agent sees

- `js` is a `Direct` tool: a persistent JavaScript REPL with the `cua` API.
  - The first call (and the first call after `js_reset`) returns the full cua
    documentation plus the initial UI state (apps, browsers, tabs).
  - Later calls execute JavaScript with bindings kept between calls.
  - Results are text and images; browser/computer state is exposed as
    accessibility trees, DOM/page state, and screenshots.
- `js_reset` is `Direct`: discards JavaScript bindings and resets the REPL; it
  does not close browser tabs or native apps.
- `turn_ended` is `Hidden`: host-only lifecycle hook, never shown to the model.
- Unknown tools default to `Hidden`.

### Browser use

The `cua` API exposes Chrome browsers and tabs:

- inspect existing tabs and create/select tabs (`cua.getState()`,
  `cua.getBrowser()`, `cua.getTab()`, `cua.createBrowserTab()`)
- read and interact with pages through accessibility state and Playwright
  locators (`tab.playwright`)
- take screenshots and return them as image content
- tabs created by the agent are temporary by default; `tab.markDeliverable()`
  and `tab.markHandoff()` keep them open across turn end

### Computer use

The same `js` tool controls native apps and windows:

- inspect running apps and windows
- read UI state and accessibility trees
- click, type, scroll, and otherwise operate UI controls
- capture screenshots

`CUA_REPL_ENABLED_SURFACES` defaults to `browser,computer`.

### Turn lifecycle

- The session listener treats the first `Loop(AgentStart)` of a prompt run as the
  turn start and `AgentSettled(aborted)` as the end; additional `AgentStart`
  events from retries or queued continuations within the same prompt are
  ignored.
- On the first `AgentStart` it creates its own `turn_id` and
  `turn_started_at_unix_ms`; every `tools/call` then carries `_meta` with
  `callId`, `sessionId`, `threadId`, `x-codex-turn-metadata` (`session_id`,
  `thread_id`, `turn_id`, `turn_started_at_unix_ms`), and
  `openai/confirmation_policies`.
- On `AgentSettled(aborted)` it spawns `tools/call turn_ended` with
  `hook_event_name: "Stop" | "Interrupt"` and the stored turn id. This lets
  cua_repl clean up unmarked temporary tabs and release claims without blocking
  prompt return.
- Each `open_session` call has its own `cua_repl` process; discovery or
  connection errors are reported through `on_error` and the host's other tools
  remain usable.

## Context Injection

### Tool and server descriptions

`.mcp.json` env `NODE_REPL_TOOL_OVERRIDES` is a JSON object:

- `server_instructions` becomes the MCP `initialize` result's `instructions`
  field (server-level guidance, not a tool description).
- `tools.js.description` and `tools.js_reset.description` become the
  `tools/list` descriptions.

`@oai/cua-repl`'s `create_launch_environment` assembles these strings from
`@oai/cua-repl/instructions/macos/*.md` (`description.md`, `browser.md`,
`computer.md`, `output.md`, `task-completion.md`, `server.md`, `reset.md`).
The plugin cache `.mcp.json` already contains the computed result; `node_repl`
reads it from env when serving MCP.

### First-call documentation

`NODE_REPL_JS_BANNER` imports `@oai/cua/tinyskyAlt`. Its
`read_documentation.js` finds the `@oai/cua` package root and reads
`@oai/cua/docs/tinysky-alt-*.md` (`core-cua-repl-mac.md`,
`other-browser-apis.md`, `audio.md`, etc.). Browser runtime docs come from
`@oai/browser-desktop` (`browser-service-core.mjs` and
`environment-docs/codex-app/*.md`); computer-use docs come from
`@oai/sky/docs/*.md`. The apps/browsers/tabs JSON is live state from
`cua.getState()`.

Paths are under
`/Applications/ChatGPT.app/Contents/Resources/cua_node/lib/node_modules/`.
