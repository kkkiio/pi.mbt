# cua_repl_trajectory

Ask a model to open Hacker News in Chrome, visit the top 3 stories, and
summarize them using the local `cua_repl` MCP server from ChatGPT.app. The
model-facing trajectory is printed as YAML.

Requires a local macOS setup with ChatGPT.app, the Codex unified-computer-use
plugin cache, Chrome, and a DeepSeek API key (`DEEPSEEK_API_KEY` or `.env`).
This example is live-only and is not part of the offline test suite.

Sample trajectory from a live run with the default prompt:

- [DeepSeek V4 Flash](./trajectory.deepseek.deepseek-v4-flash.yaml)

## Run

```bash
moon run examples/cua_repl_trajectory > trajectory.deepseek.deepseek-v4-flash.yaml
```

Or with an OpenAI ChatGPT subscription:

```bash
pim login openai-codex
moon run examples/cua_repl_trajectory -- --provider openai-codex > trajectory.openai.gpt-6.3-astra.yaml
```

Pass a custom prompt after `--`:

```bash
moon run examples/cua_repl_trajectory -- 'Open https://example.com in Chrome and report the page title.'
```

Note: `cua.getState()` returns every currently open Chrome tab, so generated
trajectories can contain personal browsing data. Redact them before committing.
The committed sample was redacted: its `cua.getState()` output (app inventory,
browser metadata, tab ids) was replaced with synthetic data; the rest of the
trajectory is unmodified.
