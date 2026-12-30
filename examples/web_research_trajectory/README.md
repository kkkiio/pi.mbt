# web_research_trajectory

Compare recent developments in MoonBit and Go using official sources, and save
the model-facing trajectory as YAML.
The system prompt includes the current UTC date at the start of each run.
The session enables the provider-hosted web tools.

Sample trajectories from live runs with the default prompt:

- [DeepSeek V4 Flash](./trajectory.deepseek.deepseek-v4-flash.yaml) (hosted web_search + web_fetch)
- [DeepSeek V4 Flash web_fetch](./trajectory.deepseek.deepseek-v4-flash.web-fetch.yaml) (hosted web_fetch only)
- [OpenAI GPT-6.3 Astra](./trajectory.openai.gpt-6.3-astra.yaml) (hosted web_search)

## Run

Each run makes a live, billable request.

### DeepSeek

Set DEEPSEEK_API_KEY in the environment and run from the repository root:

```bash
moon run examples/web_research_trajectory > trajectory.deepseek.deepseek-v4-flash.yaml
```

### OpenAI ChatGPT subscription (gpt-6.3-astra)

Sign in once so ~/.pim/auth.json has the openai-codex OAuth entry (or point
PIM_CONFIG_DIR at a config directory with one):

```bash
pim login openai-codex
moon run examples/web_research_trajectory -- --provider openai-codex --model gpt-6.3-astra > trajectory.openai.gpt-6.3-astra.yaml
```

OpenAI only exposes hosted web_search here; web_fetch is enabled for DeepSeek
only. The default thinking level is high for both providers.

To replace the default research question, pass a prompt after --:

```bash
moon run examples/web_research_trajectory -- 'Read https://www.moonbitlang.com/blog and search for recent MoonBit language changes. Include links to the original sources.'
moon run examples/web_research_trajectory -- --provider openai-codex 'Read https://www.moonbitlang.com/blog and search for recent MoonBit language changes. Include links to the original sources.'
```

## Web fetch use case (DeepSeek)

To read a specific URL with DeepSeek's hosted web_fetch tool only:

```bash
moon run examples/web_research_trajectory -- --hosted-tools web_fetch --thinking low 'Explain what https://www.moonbitlang.com/blog/moonbit-typesetting is about.'
```

DeepSeek's web_fetch result item contains the page metadata (`page.url`, `page.title`,
`page.published_at`) plus an opaque `signature`; the fetched page text itself is
consumed server-side by the model and is not part of the returned tool result.

`--hosted-tools` accepts a comma-separated subset of `web_search,web_fetch`
(default: both for DeepSeek, `web_search` only for OpenAI Codex).
