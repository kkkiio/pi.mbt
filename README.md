# pi.mbt

[![Coverage Status](https://coveralls.io/repos/github/kkkiio/pi.mbt/badge.svg?branch=main)](https://coveralls.io/github/kkkiio/pi.mbt?branch=main)

A subset of the [pi](https://github.com/earendil-works/pi) coding agent reimplemented in MoonBit, exposed as a native [Agent Client Protocol](https://agentclientprotocol.com/) (ACP) agent.

![pim in Zed explaining how concurrent prompts are queued alongside the MoonBit source](docs/assets/zed-session.png)

## Install

Install the native `pim` binary from this checkout (or from GitHub):

```bash
moon install ./cmd/pim
# or
moon install https://github.com/kkkiio/pi.mbt.git cmd/pim --branch main
```

`moon install` puts `pim` in `~/.moon/bin/` (override with `--bin <dir>`). Make sure that directory is on your `PATH`.

## Usage

### ACP agent (Toad, Zed, Devin, …)

Start `pim` as an ACP agent over stdio:

```bash
pim acp
```

The built-in terminal UI is gone; use any ACP client. For [Zed](https://zed.dev), add a custom agent server in settings (`~/.config/zed/settings.json`):

```json
{
  "agent_servers": {
    "pim": {
      "type": "custom",
      "command": "pim",
      "args": ["acp"],
      "env": { "DEEPSEEK_API_KEY": "sk-xxx" }
    }
  }
}
```

Then open the Agent Panel, create a new `pim` thread, and send a prompt. The same `pim acp` command works with any other ACP client (Devin, Toad, etc.).

ACP support includes session creation/loading, streamed text and thinking updates, tool call streaming (pending → in_progress → completed/failed), cancellation, and per-session prompt queues. Tools default to `bash,web_search`; set `PIM_TOOLS` to change them (for example `PIM_TOOLS=bash,codemode,web_search` when `node` and `@earendil-works/pi-codemode` are available).

### Print mode

Single-turn, non-interactive print mode (`-p/--print`):

```bash
DEEPSEEK_API_KEY=sk-xxx
pim -p "What's the capital of France? Respond with only the city name."
# Paris
```

Use `--mode json` to stream JSONL events:

```bash
pim -p "What's the capital of France? Respond with only the city name." --mode json
# {"type":"agent_start"}
# {"type":"turn_start"}
# {"type":"message_start","message":{"role":"user","content":[{"type":"text","text":"What's the capital of France? Respond with only the city name."}],"timestamp":1786903823973}}
# ...
# {"type":"agent_end"}
```

## Configuration

| Variable               | Description                                               |
| ---------------------- | --------------------------------------------------------- |
| `PIM_CONFIG_DIR`       | Configuration directory (default: `~/.pim`)               |
| `PIM_SESSION_DIR`      | Session JSONL directory (equivalent to `--session-dir`)   |
| `PIM_TOOLS`            | Comma-separated list of enabled tools (same as `--tools`) |
| `DEEPSEEK_API_KEY`     | DeepSeek API key (alternative to `auth.json`)             |
| `DEEPSEEK_BASE_URL`    | Optional DeepSeek-compatible API base URL                 |

Sessions are persisted by default under `~/.pim/sessions/`.

### Authentication

Credentials are read first from `~/.pim/auth.json`:

```json
{
  "deepseek": { "type": "api_key", "key": "sk-xxx" }
}
```

Or from environment variables:

```bash
DEEPSEEK_API_KEY=sk-xxx pim -p "hi"
```

## SDK

- `KKKIIO/pi/sdk/acp_agent`: ACP agent server adapter used by `pim acp`.
- `KKKIIO/pi/sdk/agent_loop`, `agent_session`, `coding_agent`, `providers`, `tools`, `codemode`: reusable agent building blocks.
- `KKKIIO/pi/sdk/session_storage/jsonl` and `session_files`: Pi v3 JSONL journals on Native and Node.js.
