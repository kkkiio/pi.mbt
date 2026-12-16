# pim

pim is a small native coding agent harness built with the [pi.mbt SDK](../../README.md). Run it from a shell for a single prompt or connect an editor over the [Agent Client Protocol](https://agentclientprotocol.com/) (ACP).

## Installation

Install with the MoonBit toolchain.

```bash
moon install https://github.com/kkkiio/pi.mbt.git cmd/pim --branch main
```

From a local checkout, run `moon install ./cmd/pim` at the repository root. Make sure the install directory is on your `PATH`. It defaults to `~/.moon/bin` and can be changed with `--bin <dir>`.

## Usage

### Print a reply

Set your DeepSeek API key and pass a prompt with `-p` or `--print`.

```bash
export DEEPSEEK_API_KEY="your-api-key"
pim -p "What is the capital of France? Reply with only the city name."
# Paris
```

Attach a file with `@path`, then continue the conversation in the same directory.

```bash
pim -p "Summarize this project." @README.md
pim -c -p "How do I install it?"
```

Use `-c` to continue the latest session, `-r <prefix>` to resume a session by filename prefix, or `--no-session` to run without saving the conversation.

For scripts, `--mode json` streams one JSON object per line, from `agent_start` through `agent_end`.

```bash
pim --no-session --mode json -p "Summarize the latest commit."
```

### Connect an ACP client

Configure Zed, Toad, Devin, or another ACP client to launch `pim acp` over stdio. The client can list, create, and load sessions, queue prompts within a session, cancel a response, and display text, thinking, and tool calls as they arrive.

Prompts sent to a session while a turn is running are queued and run one after another in order. `session/cancel` stops the running turn and also drops every queued prompt; each affected `session/prompt` request returns `stopReason: "cancelled"`. This matches [pi-acp](https://github.com/svkozak/pi-acp), which also sends the `agent_message_chunk` text `Cleared queued prompts.` when queued prompts are dropped.

For [Zed](https://zed.dev), save your key in [auth.json](#authentication) and add this entry to `~/.config/zed/settings.json`.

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

Open the Agent Panel, start a new `pim` thread, and send a prompt. If Zed cannot find `pim`, set `command` to the absolute path printed by `command -v pim`.

## Configuration

### Authentication

pim looks for a DeepSeek key in `~/.pim/auth.json` first. If the file or the `deepseek` entry is missing, it reads `DEEPSEEK_API_KEY` from the environment.

```json
{
  "deepseek": { "type": "api_key", "key": "your-api-key" }
}
```

### Global instructions

pim loads `$XDG_CONFIG_HOME/agents/AGENTS.md` as global context, falling back to `~/.config/agents/AGENTS.md` when `XDG_CONFIG_HOME` is unset or not absolute. It is sent to the model before any project `AGENTS.md`, and applies to both print mode and `pim acp`.

### Tools and sessions

By default, pim can run shell commands in the working directory, search the web, and read the URLs in the prompt. `web_search` and `web_fetch` are hosted tools: the provider runs them, and `web_fetch` reads links from the last user message. To enable only web search, use `--tools web_search` in print mode or set `PIM_TOOLS=web_search` in the ACP client's environment.

To add the optional JavaScript sandbox, set `PIM_TOOLS=bash,codemode,web_search`. This requires Node.js and the [codemode sidecar](../../scripts/codemode-sidecar.mjs) with `@earendil-works/pi-codemode` installed.

### MCP servers

pim loads MCP servers from `$PIM_CONFIG_DIR/mcp.json` (default `~/.pim/mcp.json`) and then `<cwd>/.pim/mcp.json`; a project entry replaces the user entry with the same name. In `pim acp`, each session uses its own `cwd` for the project file and connections are reused per cwd. The `mcpServers` object accepts stdio entries (`command`, `args`, `env`, `cwd`) and streamable HTTP entries (`url`, `headers`), plus `enabled`, `timeout` (seconds, default 60), and `description`. `env` and `headers` values expand `${VAR}` from the environment. Invalid or unreachable servers are reported on stderr and skipped.

MCP tools are registered as `mcp__<server>__<tool>` with `codemode` exposure, so enable `codemode` (for example `PIM_TOOLS=bash,codemode,web_search`) to call them from scripts. Failed MCP results (`isError`) resolve to the full `CallToolResult` in scripts and are reported as errors for direct calls.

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
| `PIM_TOOLS` | Comma-separated tool names. Defaults to `bash,web_search,web_fetch`. |
| `XDG_CONFIG_HOME` | Config base for global instructions (`<dir>/agents/AGENTS.md`). Defaults to `~/.config`. |
| `DEEPSEEK_API_KEY` | API key used when no key is configured in `auth.json`. |
| `DEEPSEEK_BASE_URL` | Base URL for a DeepSeek-compatible API. |
