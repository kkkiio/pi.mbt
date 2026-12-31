# pim

pim is a small native coding agent harness built with the [pi.mbt SDK](../../README.md). Run it from a shell for a single prompt or connect an editor over the [Agent Client Protocol](https://agentclientprotocol.com/) (ACP v2).

## Installation

Install the latest release from the Mooncakes registry.

```bash
moon install KKKIIO/pi/cmd/pim
```

From a local checkout, run `moon install ./cmd/pim` at the repository root. Clone with submodules (`git clone --recursive ...` or `git submodule update --init`) because the embedded QuickJS backend vendors its sources as a submodule. Installing directly from a Git URL is not supported: `moon` clones Git sources without submodules, so the QuickJS sources would be missing. Make sure the install directory is on your `PATH`. It defaults to `~/.moon/bin` and can be changed with `--bin <dir>`.

## Usage

### Print a reply

Set your API key and pass a prompt with `-p` or `--print`.

```bash
export DEEPSEEK_API_KEY="your-api-key"
pim -p "What is the capital of France? Reply with only the city name."
# Paris
```

Use OpenCode Go with GLM-5.3:

```bash
export OPENCODE_API_KEY="your-opencode-key"
pim --provider opencode-go --model glm-5.3 --thinking low -p "hello"
```

Attach a file with `@path`, then continue the conversation in the same directory.

```bash
pim -p "Summarize this project." @README.md
pim -c -p "How do I install it?"
```

Use `-c` to continue the latest session, `-r <prefix>` to resume a session by filename prefix, or `--no-session` to run without saving the conversation.

For scripts, `--mode json` streams one JSON object per line, from `agent_start` through `agent_settled`.

```bash
pim --no-session --mode json -p "Summarize the latest commit."
```

### Connect an ACP client

Configure [Zed](https://zed.dev) or Devin to launch `pim acp` over stdio. Stock Zed 1.33 connects over the ACP v1 compatibility layer; Devin and Zed with `acp-beta` use native ACP v2. The client can list, create, resume, and close sessions; stream prompts with `messageId` and `state_update`; cancel turns; and display text, thinking, and tool calls as they arrive.

Prompts accepted while a turn is running are queued and run one after another in order; each `session/prompt` returns its `messageId` immediately and completion arrives through `state_update idle`. `session/cancel` stops the running turn and drops queued prompts.

Add this entry to `~/.config/zed/settings.json`:

```json
{
  "agent_servers": {
    "pim": {
      "type": "custom",
      "command": "pim",
      "args": ["acp"]
    }
  }
}
```

Each provider/model combination is a separate agent profile. For example, configure both DeepSeek and OpenCode Go GLM-5.3:

```json
{
  "agent_servers": {
    "pim-deepseek": {
      "type": "custom",
      "command": "pim",
      "args": ["acp", "--provider", "deepseek", "--model", "deepseek-v4-flash"]
    },
    "pim-opencode-glm": {
      "type": "custom",
      "command": "pim",
      "args": ["acp", "--provider", "opencode-go", "--model", "glm-5.3", "--thinking", "low"],
      "env": { "OPENCODE_API_KEY": "your-opencode-key" }
    }
  }
}
```

`--append-system-prompt <text>` (or `--append-system-prompt-file <path>` pointing at a file) appends extra text after pim's built-in system prompt, so two entries over the same binary can behave differently. For example, an interactive entry that prefers asking clarifying questions and narrating progress:

```json
{
  "agent_servers": {
    "pim-deepseek": {
      "type": "custom",
      "command": "pim",
      "args": ["acp", "--provider", "deepseek", "--model", "deepseek-v4-flash"]
    },
    "pim-deepseek-interactive": {
      "type": "custom",
      "command": "pim",
      "args": [
        "acp",
        "--provider", "deepseek",
        "--model", "deepseek-v4-flash",
        "--append-system-prompt-file", "/Users/you/.pim/interactive-prompt.md"
      ]
    }
  }
}
```

Open the Agent Panel, start a thread with the desired profile, and send a prompt. If Zed cannot find `pim`, set `command` to the absolute path printed by `command -v pim`. Model/provider is fixed per session; switching models means selecting another profile and starting a new session.

Zed negotiates ACP v1 by default; `pim acp` answers through its v1 compatibility layer, so no extra flags are needed for stock Zed.

Any other ACP client works the same way. For example, drive pim headlessly with [acpx](https://github.com/openclaw/acpx):

```console
$ acpx --agent 'pim acp --provider deepseek --model deepseek-v4-flash' exec 'summarize this repository'
$ acpx --agent 'pim acp --provider deepseek --model deepseek-v4-flash' sessions new
$ acpx --agent 'pim acp --provider deepseek --model deepseek-v4-flash' 'continue the review'
```

## Configuration

### Authentication

pim checks `~/.pim/auth.json` first, then provider-specific environment variables.

```json
{
  "deepseek": { "type": "api_key", "key": "your-deepseek-key" },
  "opencode-go": { "type": "api_key", "key": "your-opencode-key" }
}
```

- `deepseek` falls back to `DEEPSEEK_API_KEY`.
- `opencode-go` falls back to `opencode`, then `OPENCODE_API_KEY`.
- `opencode` falls back to `OPENCODE_API_KEY`.

`openai-codex` uses ChatGPT subscription OAuth credentials instead of an API
key. Sign in once with:

```bash
pim login openai-codex
```

The command opens a browser URL and listens on
`http://localhost:1455/auth/callback`; on a headless machine pass `--manual`
and paste the redirect URL or authorization code. Credentials are stored as the
`openai-codex` OAuth entry in `<config>/auth.json` (the same shape pi uses) and
refreshed automatically. Use `pim logout openai-codex` to remove them.

```bash
pim --provider openai-codex --model gpt-6.3-astra --thinking high -p "hello"
```

`openai-codex` supports hosted `web_search`; `web_fetch` is only available on
DeepSeek.

### Global instructions

pim loads `$XDG_CONFIG_HOME/agents/AGENTS.md` as global context, falling back to `~/.config/agents/AGENTS.md` when `XDG_CONFIG_HOME` is unset or not absolute. It is sent to the model before any project `AGENTS.md`, and applies to both print mode and `pim acp`.

### Tools and sessions

By default, pim can run shell commands in the working directory, execute JavaScript in the codemode sandbox, search the web, and read the URLs in the prompt. `web_search` and `web_fetch` are hosted tools: the provider runs them, and `web_fetch` reads links from the last user message. To enable only web search, use `--tools web_search` in print mode or set `PIM_TOOLS=web_search` in the ACP client's environment.

OpenCode Go uses OpenAI Chat Completions and supports local tools only: hosted tools (`web_search`, `web_fetch`) are disabled and image prompts are not advertised for `opencode` / `opencode-go`.

Native pim runs codemode in an embedded QuickJS VM, so Node.js is not required. To disable it, override the tool list, for example with `PIM_TOOLS=bash,web_search,web_fetch`. Set `PIM_CODEMODE_SIDECAR` to a [codemode sidecar](../../scripts/codemode-sidecar.mjs) path to use the Node/Wasm sandbox instead for debugging or stronger isolation; that mode requires Node.js and `@earendil-works/pi-codemode`.

### MCP servers

pim loads MCP servers from `$PIM_CONFIG_DIR/mcp.json` (default `~/.pim/mcp.json`) and then `<cwd>/.pim/mcp.json`; a project entry replaces the user entry with the same name. In `pim acp`, each session uses its own `cwd` for the project file and connections are reused per cwd. The `mcpServers` object accepts stdio entries (`command`, `args`, `env`, `cwd`) and streamable HTTP entries (`url`, `headers`), plus `enabled`, `timeout` (seconds, default 60), and `description`. `env` and `headers` values expand `${VAR}` from the environment. Invalid or unreachable servers are reported on stderr and skipped.

MCP tools are registered as `mcp__<server>__<tool>` with `codemode` exposure, so codemode scripts can call them while `codemode` is enabled (the default). Failed MCP results (`isError`) resolve to the full `CallToolResult` in scripts and are reported as errors for direct calls.

```json
{
  "mcpServers": {
    "docs": {
      "url": "https://example.com/mcp",
      "headers": { "Authorization": "Bearer ${DOCS_TOKEN}" }
    },
    "local": { "command": "node", "args": ["server.mjs"], "timeout": 30 }
  }
}
```

Sessions are saved as JSONL files under `~/.pim/sessions/`, grouped by working directory.

| Environment variable | Purpose |
| --- | --- |
| `PIM_CONFIG_DIR` | Directory for `auth.json` and default session storage. Defaults to `~/.pim`. |
| `PIM_SESSION_DIR` | Override the session directory. Equivalent to `--session-dir` in print mode. |
| `PIM_PROVIDER` | Provider: `deepseek` (default), `opencode`, or `opencode-go`. |
| `PIM_MODEL` | Model id (default `deepseek-v4-flash` or `glm-5.3`). |
| `PIM_THINKING` | Thinking effort: `low`, `high` (default), or `max`. |
| `PIM_TOOLS` | Comma-separated tool names. Defaults to `bash,codemode,web_search,web_fetch`. |
| `PIM_CODEMODE_SIDECAR` | Optional codemode sidecar script path. When set, codemode uses the Node/Wasm sidecar instead of embedded QuickJS. |
| `XDG_CONFIG_HOME` | Config base for global instructions (`<dir>/agents/AGENTS.md`). Defaults to `~/.config`. |
| `DEEPSEEK_API_KEY` | API key used when no `deepseek` key is configured in `auth.json`. |
| `DEEPSEEK_BASE_URL` | Base URL for a DeepSeek-compatible API. |
| `PIM_CONFIG_DIR` | Also locates the `openai-codex` OAuth entry in `auth.json`. |
| `OPENCODE_API_KEY` | API key for `opencode` / `opencode-go`. |
| `OPENCODE_BASE_URL` | Base URL for an OpenCode-compatible API. |
| `OPENCODE_GO_BASE_URL` | Base URL for an OpenCode Go-compatible API. |
