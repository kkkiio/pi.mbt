# web_research_trajectory

Use DeepSeek V4 Flash to compare recent developments in MoonBit and Go using official sources.
The system prompt includes the current UTC date at the start of each run.
The session enables only the provider-hosted `web_search` and `web_fetch` tools.

[View a sample trajectory](./trajectory.deepseek.deepseek-v4-flash.yaml) from a live run with the default prompt.

## Run

Set `DEEPSEEK_API_KEY` in the environment and run from the repository root.
Each run makes a live, billable request.

```bash
moon run examples/web_research_trajectory > trajectory.deepseek.deepseek-v4-flash.yaml
```

To replace the default research question, pass a prompt after `--`.
Include the URLs you want DeepSeek to read in the prompt.

```bash
moon run examples/web_research_trajectory -- 'Read https://www.moonbitlang.com/blog and search for recent MoonBit language changes. Include links to the original sources.'
```
