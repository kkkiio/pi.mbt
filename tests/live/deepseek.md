# Live DeepSeek CLI Documentation

Unlike [`tests/cram/cli.md`](../cram/cli.md), the examples here make **real**
DeepSeek API calls — there is no mocking. They live in a separate directory so
the offline suite can run in CI without credentials, while these are opt-in:

```bash
export DEEPSEEK_API_KEY=sk-...   # a real DeepSeek provider API key
moon cram test tests/live
```

## Smoke: A Real Round Trip That Answers

`-p` prints the agent's final reply text to stdout, and the assertion is the
full stdout content.

```mooncram
$ moon run --target native cmd/pim -- -p "What's the capital of France? Respond with only the city name."
Paris
```

## Watching The Agent Use Bash

`--mode json` streams one event per line, so we can verify the agent really _acts_: the task forces the `bash` tool, and the `tool_execution_start` / `tool_execution_end` records join the stream.

```mooncram
$ moon run --target native cmd/pim -- --mode json -p "Use the bash tool to run exactly: echo pim-cram. Then respond with only the command output." 2>/dev/null \
>   | moon run --target native -e='----
>   import {
>   "moonbitlang/jsonl@0.2.1",
>   "moonbitlang/async",
>   }
> ----
>
>   async fn main {
>   let mut used_bash = false
>   let mut bash_output_seen = false
>   let mut user_timestamp_seen = false
>   for value in @jsonl.read_stdin() {
>     if value is { "type": String("message_start"), "message": { "role": String("user"), "timestamp": Number(_), .. }, .. } {
>       user_timestamp_seen = true
>     }
>     if value is { "type": String("tool_execution_start"), "toolName": String("bash"), "args": Object(args), .. } {
>       if args.get("command") is Some(String(cmd)) && cmd =~ re"echo pim-cram" {
>         used_bash = true
>       }
>     }
>     if value is { "type": String("tool_execution_end"), "toolName": String("bash"), "result": { "content": Array(parts), .. }, .. } {
>       for part in parts {
>         if part is { "type": String("text"), "text": String(text), .. } && text =~ re"pim-cram" {
>           bash_output_seen = true
>         }
>       }
>     }
>   }
>   println("used_bash=\{used_bash}")
>   println("bash_output_seen=\{bash_output_seen}")
>   println("user_timestamp_seen=\{user_timestamp_seen}")
> }' 2>/dev/null \
>   | grep '='
used_bash=true
bash_output_seen=true
user_timestamp_seen=true
```

## Watching The Agent Use Hosted Web Search

Hosted tools execute provider-side, so their progress arrives as
`hosted_tool_execution_*` update events rather than `tool_execution_*`. With
local tools disabled the model must use the hosted `web_search`, and the
assertions are content-independent: the execution bracket and the verbatim
result item shape.

```mooncram
$ moon run --target native cmd/pim -- --tools web_search --mode json -p "What is the MoonBit programming language? Use the web_search tool to check, then answer in one sentence." 2>/dev/null \
>   | moon run --target native -e='----
>   import {
>   "moonbitlang/jsonl@0.2.1",
>   "moonbitlang/async",
>   }
> ----
>
>   async fn main {
>   let mut hosted_start_seen = false
>   let mut hosted_end_seen = false
>   let mut verbatim_item_seen = false
>   for value in @jsonl.read_stdin() {
>     if value is { "type": String("message_update"), "assistantMessageEvent": { "type": String("hosted_tool_execution_start"), "toolName": String("web_search"), .. }, .. } {
>       hosted_start_seen = true
>     }
>     if value is { "type": String("message_update"), "assistantMessageEvent": { "type": String("hosted_tool_execution_end"), "toolName": String("web_search"), "result": { "type": String("web_search_call"), .. }, .. }, .. } {
>       hosted_end_seen = true
>       verbatim_item_seen = true
>     }
>   }
>   println("hosted_start_seen=\{hosted_start_seen}")
>   println("hosted_end_seen=\{hosted_end_seen}")
>   println("verbatim_item_seen=\{verbatim_item_seen}")
> }' 2>/dev/null \
>   | grep '='
hosted_start_seen=true
hosted_end_seen=true
verbatim_item_seen=true
```
