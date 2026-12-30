# pi.mbt

[![Coverage Status](https://coveralls.io/repos/github/kkkiio/pi.mbt/badge.svg?branch=main)](https://coveralls.io/github/kkkiio/pi.mbt?branch=main)
[![doc](https://img.shields.io/badge/docs-mooncakes.io-green)](https://mooncakes.io/docs/KKKIIO/pi)

pi.mbt is a MoonBit SDK for building server-side agents, inspired by [pi](https://github.com/earendil-works/pi). Your service can keep a session for each conversation, give the agent tools, and stream replies and tool calls to clients.

[**pim**](cmd/pim/README.md) is a small command-line agent harness built with the SDK. Here it is running in Zed over the [Agent Client Protocol](https://agentclientprotocol.com/) (ACP).

![pim explaining prompt queues in Zed alongside the MoonBit source](https://raw.githubusercontent.com/kkkiio/pi.mbt/main/docs/assets/zed-session.png)

## Installation

Add the SDK to a MoonBit project. To start with a new project, run

```bash
moon new agent-demo --user example
cd agent-demo
moon add KKKIIO/pi
```

## Usage

This example sends two prompts to the same session. The second question refers to the city in the first reply. Each session event is written to stdout as one line of JSON.

Replace `cmd/main/moon.pkg` with

```moonbit
import {
  "KKKIIO/pi/sdk/agent_session",
  "KKKIIO/pi/sdk/providers/deepseek",
  "moonbitlang/core/env",
}

pkgtype(kind: "executable")
```

Replace `cmd/main/main.mbt` with

```moonbit
async fn main {
  guard @env.get_env_var("DEEPSEEK_API_KEY") is Some(api_key) else {
    fail("Set DEEPSEEK_API_KEY")
  }
  let provider = @deepseek.DeepSeekProvider(api_key~)
  let llm = provider.new_llm("deepseek-v4-flash")
  let session = @agent_session.AgentSession(llm)
  session.subscribe(event => {
    println(@agent_session.to_pi_json(event).stringify())
  })
  session.prompt([
    { content: [Text("What is the capital of France?")], timestamp: @env.now() },
  ])
  session.prompt([
    { content: [Text("Which river runs through it?")], timestamp: @env.now() },
  ])
}
```

Run the example with a DeepSeek API key.

```bash
export DEEPSEEK_API_KEY="your-api-key"
moon run --target native cmd/main
```

In a service, keep the `AgentSession` across requests for the same conversation. Subscribe once when you create it and forward events to your client. Call `session.abort()` when the user cancels a response.

## Building on the SDK

- **Add tools.** Register your own functions with [`ToolRegistry`](sdk/tools/) and choose which tools each session can use.
- **Build a coding agent.** Use [`new_coding_session`](sdk/coding_agent/) to give the agent a working directory, project instructions, and skills.
- **Connect another model.** Implement the [`LLM`](sdk/agent_loop/) trait and pass it to `AgentSession`.
- **Resume conversations.** Save sessions with [JSONL storage](sdk/session_storage/) and reload them after a restart.
- **Connect an editor.** Use the [ACP v2 server](sdk/acp_v2/) with the [pim adapter](sdk/acp_agent/) to handle sessions and stream agent events over stdio.
