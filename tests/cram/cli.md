---
defaults:
  environment:
    DEEPSEEK_API_KEY: ""
---

# pim CLI 契约测试

这些示例被 `moon cram test` 使用，所有命令都是离线的。

## 顶层 Help

`pim --help` 把用法输出到 stdout 并以 0 退出:

```mooncram
$ moon run --target native cmd/pim -- --help
Usage: pim [options] [args...]

Coding agent CLI. Run `pim acp` to serve the Agent Client Protocol over stdio.

Arguments:
  args...  prompt texts and @file attachments

Options:
  -h, --help                   Show help information.
  -c, --continue               continue the most recent session
  --no-session                 don't save the session (ephemeral)
  -p, --print <print>          prompt text
  -r, --resume <resume>        continue the session whose name starts with this prefix
  --session-dir <session_dir>  directory to store session JSONL files (default: <config>/sessions/<cwd>) [env: PIM_SESSION_DIR]
  --mode <mode>                output mode: text or json (default text)
  --thinking <thinking>        thinking effort level: low, high (default), or max [env: PIM_THINKING]
  --provider <provider>        provider: deepseek, opencode, or opencode-go (default deepseek) [env: PIM_PROVIDER]
  --model <model>              model id (default deepseek-v4-flash or glm-5.3) [env: PIM_MODEL]
  --tools <tools>              comma-separated tools to enable (default: bash,web_search,web_fetch) [env: PIM_TOOLS]
```

`pim acp --help` 在进入 stdio 循环前打印 ACP 用法并以 0 退出,不读凭证、不碰网络:

```mooncram
$ moon run --target native cmd/pim -- acp --help
Usage: pim acp

Serve the Agent Client Protocol (ACP) over stdio. Connect Zed or Devin and
configure it to launch `pim acp`.

Sessions are stored under the config directory, keyed by the session's
working directory. Configuration is read from flags or the environment:

  --provider, PIM_PROVIDER   provider: deepseek, opencode, opencode-go
  --model, PIM_MODEL         model id (default deepseek-v4-flash or glm-5.3)
  --thinking, PIM_THINKING   thinking effort: low, high, or max
  PIM_CONFIG_DIR             directory for auth.json, mcp.json, and config.json (default ~/.pim)
  PIM_TOOLS                  comma-separated tools (default bash,web_search,web_fetch)
  PIM_BASH_BACKGROUND_AFTER_S  foreground seconds before bash moves to the background (default 300)
  XDG_CONFIG_HOME            base directory for the global AGENTS.md (default ~/.config)
  DEEPSEEK_API_KEY           API key used when auth.json has none
  OPENCODE_API_KEY           API key for opencode / opencode-go
```

## 会话参数

会话默认落盘到 `<config>/sessions/--<cwd 转义>--/`,`--no-session` 关闭落盘,
`-c` 续写最新会话、`-r <前缀>` 按名字前缀续写。

两个参数互斥,这一条在参数阶段就被拒绝 —— 不读凭证、不碰网络:

```mooncram {output_stream: stderr}
$ moon run --target native cmd/pim -- --no-session -c -p hi
Error: --no-session cannot be combined with --continue/--resume
[1]
```

`-c` 与 `-r` 同理互斥 —— 隐式让其中一个优先会无声忽略用户指定的选择器:

```mooncram {output_stream: stderr}
$ moon run --target native cmd/pim -- -c -r xyz -p hi
Error: --continue cannot be combined with --resume
[1]
```

`-r` 找不到会话同样是错误。这里把 `PIM_CONFIG_DIR` 指向空的配置目录,默认会话
目录下自然一个会话都没有,所以**不需要新增任何 fixture**:

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=tests/cram/testdata/auth-absent DEEPSEEK_API_KEY=sk-fake moon run --target native cmd/pim -- -r xyz -p hi
Error: no session matches 'xyz'
[1]
```

离线验证首次对话落盘后，`-c` 和 `-r` 都会带着历史继续对话。

```mooncram
$ node tests/cram/testdata/session-cli.mjs
session-contract-ok
```

## 没有 -p

没有 `-p` 时按 print 模式处理,必须有提示词 —— 诊断写入 stderr,退出码为 1:

```mooncram {output_stream: stderr}
$ moon run --target native cmd/pim --
Error: no prompt (pass -p <prompt>)
[1]
```

## 未实现的 --mode rpc

`--mode` 只支持 text/json(与 pi 一致,rpc 未实现),错误同样是单行诊断:

```mooncram {output_stream: stderr}
$ moon run --target native cmd/pim -- --mode rpc -p hi
Error: mode 'rpc' is not supported yet
[1]
```

## 选项缺值

`-p` 缺省值由 argparse 拒绝;诊断写入 stderr(丢弃 usage 块),退出码为 1:

```mooncram {output_stream: stderr}
$ moon run --target native cmd/pim -- -p
Error: a value is required for '-p' but none was supplied
[1]
```

## 未知选项

```mooncram {output_stream: stderr}
$ moon run --target native cmd/pim -- --bogus
Error: unexpected argument '--bogus' found
[1]
```

## 非法 --mode 取值

`--mode` 只接受 `text` 或 `json`;非法取值在接触 provider 之前被拒绝,
诊断写入 stderr,退出码为 1:

```mooncram {output_stream: stderr}
$ moon run --target native cmd/pim -- --mode yaml -p hi
Error: invalid mode 'yaml' (expected text or json)
[1]
```

## 凭证来源与顺序

凭证按 `auth.json` → 环境变量的顺序解析: pi 的顺序是 `--api-key` → `auth.json` → env,pim 还 没有 `--api-key`。
配置目录由 `PIM_CONFIG_DIR` 覆盖,默认 `~/.pim`。

目录存在但没有 `auth.json`、`DEEPSEEK_API_KEY` 也没配时失败,退出码 1:

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=tests/cram/testdata/auth-absent moon run --target native cmd/pim -- -p hi
Error: no DeepSeek API key (set DEEPSEEK_API_KEY, or add a "deepseek" entry to tests/cram/testdata/auth-absent/auth.json)
[1]
```

`auth.json` 存在但 JSON 损坏时明确报错(不静默降级到环境变量):

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=tests/cram/testdata/auth-invalid-json moon run --target native cmd/pim -- -p hi
Error: tests/cram/testdata/auth-invalid-json/auth.json is not valid JSON: Invalid character 'n' at line 1, column 2
[1]
```

`deepseek` 条目存在但不是 api_key 形状时同样报错 —— 拼错的条目如果被环境变量
悄悄兜住,用户很难解释“为什么换了 key 没生效”:

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=tests/cram/testdata/auth-oauth-credential moon run --target native cmd/pim -- -p hi
Error: tests/cram/testdata/auth-oauth-credential/auth.json: "deepseek" is not an api_key credential (expected {"type": "api_key", "key": "sk-..."})
[1]
```

`key` 为空同样不算凭证:

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=tests/cram/testdata/auth-empty-key moon run --target native cmd/pim -- -p hi
Error: tests/cram/testdata/auth-empty-key/auth.json: "deepseek" is not an api_key credential (expected {"type": "api_key", "key": "sk-..."})
[1]
```

## @file 附件

位置参数里以 `@` 开头的条目是文件附件(pi `fileArgs`):图片文件按魔数
嗅探后 base64 内联成 image 块并带 `Image <abs> [mime]` 标签,文本文件展开为 `<file name="abs">` 文本块;
两者都只挂在首条消息上。不存在的路径是单行错误:

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=tests/cram/testdata/auth-absent DEEPSEEK_API_KEY=sk-fake moon run --target native cmd/pim -- --no-session -p hi @missing.png
Error: File not found: */missing.png (glob)
[1]
```

下面的离线桩断言整条约路:位置参数 `describe-this` 是提示词,
`@pixel.png` 先输出 `Image <abs> [image/png]` 标签,再内联成 image 块并按 data-URL 编码进 `input_image`
(`deepseek-v4-flash` 即 v4.1,支持视觉输入;无视觉模型则降级为占位文本),
`@note.txt` 展开成 `<file>` 文本块:

```mooncram
$ node tests/cram/testdata/image-cli.mjs
image-contract-ok
```

## 离线 JSONL 事件流

通过 Node preload 替换 HTTP fetch,实际执行 `pim --no-session --mode json`:
第一轮产生 bash 工具调用并执行 `echo pim-offline`,第二轮返回两段文本增量。
fixture 禁止联网,并检查第二轮请求确实携带工具结果;配置目录和凭证都隔离。

检查器验证子进程成功退出、stdout 每行都能解析为 JSON、最终回复和生命周期,
然后保留完整的 `message_update` / `tool_execution_*` / toolResult message 行作为快照。
换行与引号故意放在文本 delta 中,覆盖 JSONL 转义;不把时间戳纳入快照。
真实 provider 的补充覆盖仍在 `tests/live/deepseek.md`。

```mooncram
$ node tests/cram/testdata/json-cli.mjs
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"toolcall_start","contentIndex":0,"id":"call_offline","toolName":"bash"}}
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"toolcall_delta","contentIndex":0,"delta":"{\"command\":"}}
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"toolcall_delta","contentIndex":0,"delta":"\"echo pim-offline\"}"}}
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"toolcall_end","contentIndex":0,"toolCall":{"type":"toolCall","id":"call_offline","name":"bash","arguments":{"command":"echo pim-offline"}}}}
{"type":"tool_execution_start","toolCallId":"call_offline","toolName":"bash","args":{"command":"echo pim-offline"}}
{"type":"tool_execution_update","toolCallId":"call_offline","toolName":"bash","args":{"command":"echo pim-offline"},"partialResult":{"content":[],"details":{}}}
{"type":"tool_execution_update","toolCallId":"call_offline","toolName":"bash","args":{"command":"echo pim-offline"},"partialResult":{"content":[{"type":"text","text":"pim-offline\n"}],"details":{"truncation":null,"fullOutputPath":null}}}
{"type":"tool_execution_end","toolCallId":"call_offline","toolName":"bash","result":{"content":[{"type":"text","text":"pim-offline\n"}],"details":{"truncation":null,"fullOutputPath":null}},"isError":false}
{"type":"message_start","message":{"role":"toolResult","toolCallId":"call_offline","toolName":"bash","content":[{"type":"text","text":"pim-offline\n"}],"isError":false,"timestamp":0,"details":{"truncation":null,"fullOutputPath":null}}}
{"type":"message_end","message":{"role":"toolResult","toolCallId":"call_offline","toolName":"bash","content":[{"type":"text","text":"pim-offline\n"}],"isError":false,"timestamp":0,"details":{"truncation":null,"fullOutputPath":null}}}
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"text_start","contentIndex":0}}
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"pim-offline"}}
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"text_delta","contentIndex":0,"delta":"\n\"complete\""}}
{"type":"message_update","usage":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"totalTokens":0,"cost":{"input":0,"output":0,"cacheRead":0,"cacheWrite":0,"total":0}},"assistantMessageEvent":{"type":"text_end","contentIndex":0,"content":"pim-offline\n\"complete\""}}
```


## 网页搜索默认开启

离线 fixture 检查默认请求包含 DeepSeek 托管搜索与网页读取，并验证显式工具列表可以选用或排除它们。

```mooncram
$ node tests/cram/testdata/json-cli.mjs bash,codemode > /dev/null
```

```mooncram
$ node tests/cram/testdata/json-cli.mjs bash,web_search > /dev/null
```

```mooncram
$ node tests/cram/testdata/json-cli.mjs bash,web_fetch > /dev/null
```

## ACP agent 契约

`pim acp` 通过 stdio 走 ACP v2。离线桩覆盖：v2 initialize（不支持的协议版本被拒绝）、
session/new、session/prompt（返回 messageId，随后以 state_update running/idle、
带 messageId 的 message chunk 和 tool_call_update 上报）、session/resume
重放历史与 replay_complete（含慢客户端背压）、session/list 按 cwd 过滤并按文件
mtime 倒序分页、session/close，以及从 `$XDG_CONFIG_HOME/agents/AGENTS.md` 加载
global context。

```mooncram
$ node tests/cram/testdata/acp-cli.mjs
acp-contract-ok
```

## Hosted 工具端到端

离线桩覆盖 hosted web_search 的两条端到端路径：文本模式 `-p` 打印最终答案
（provider 执行的调用不进本地执行、也不触发 "unexpected tool call" 退出），
以及 ACP 会话内 in_progress → completed 的 tool_call_update、verbatim
`web_search_call` rawOutput，与 resume 重放后仍为 completed（不被 open-tool
清理误标 failed）。

```mooncram
$ node tests/cram/testdata/hosted-text-cli.mjs
hosted-text-ok
```

```mooncram
$ node tests/cram/testdata/acp-hosted-cli.mjs
acp-hosted-replay-ok
```

## Bash 后台 job

`bash` 的 `run_in_background` 启动后台 job，完成后以 `<job-notification>` 通知并唤醒
空闲 ACP session；前台命令超过 timeout 自动转后台而不是被杀；`job_list` /
`job_output` / `job_stop` / `job_wait` 管理 job，日志落在 `<session>/jobs/`。
`session/resume` 重建的 session 同样保留后台 job 能力。

```mooncram
$ node tests/cram/testdata/acp-job-cli.mjs
acp-job-contract-ok
```

一次性 `pim -p` 模式同样启用后台 job：模型想以纯文本结束时收到 `<job-reminder>`，
必须 `job_wait` 等完或 `job_stop` 停掉才能退出。`config.json` 的
`bash.background_after_s` 控制前台自动转后台的秒数（默认 300，环境变量
`PIM_BASH_BACKGROUND_AFTER_S` 覆盖）。

```mooncram
$ node tests/cram/testdata/job-print-cli.mjs
job-print-contract-ok
```

## ACP plan 工具

`pim acp` 注册 `plan` 工具:模型把完整计划以 Markdown 记录,工具写入按
session 隔离的 `<session>/plans/<session-id>/<slug>-plan.md` 并以 v2
`plan_update`(markdown + 绝对 path)上报,
客户端呈现给用户审查;v1 没有 plan 渠道,同一内容降级为 `agent_message_chunk`,
工具集不随连接版本分叉。`session/resume` / `session/load` 重放时从 journal
重新派发 `plan_update`。

```mooncram
$ node tests/cram/testdata/acp-plan-cli.mjs
acp-plan-contract-ok
```

## ACP v1 兼容

当前 Zed 稳定版仍以 ACP v1 连接；同一个 `pim acp` 按 initialize 请求版本分流。
离线桩验证 v1 initialize 能力、`session/new`、阻塞式 `session/prompt` stopReason、
v1 `user_message_chunk` / `agent_message_chunk` / `tool_call` / `tool_call_update`、
`session/load` 重放和 `session/list`：

```mooncram
$ node tests/cram/testdata/acp-v1-cli.mjs
acp-v1-contract-ok
```

取消正在运行的 v1 prompt 时，排队中的 prompt 也必须结束，避免 `session/prompt` 永久挂起：

```mooncram
$ node tests/cram/testdata/acp-v1-cancel-cli.mjs
acp-v1-cancel-contract-ok
```

## ACP token usage

ACP v2 客户端自动收到每次模型调用的 `token_usage` update（`totalTokens` = 含缓存的
input + output，`model` 为 provider 的 model id），并在模型上下文窗口已知时收到
`usage_update`（`used` 取最后一次调用的总量，`size` 为窗口大小）；未知模型只发
`token_usage`，不发 `usage_update`。历史 replay 不重复上报调用。

ACP v1 客户端默认只在 `session/prompt` 响应的 deprecated `usage` 字段拿到 prompt
总计（`inputTokens` 只算净输入，缓存读写单列；未测得 usage 时为 `null`）；在
initialize 声明 `clientCapabilities.session.tokenUsage: {}` 后改为逐次
`token_usage` update 且响应省略 `usage`。

```mooncram
$ node tests/cram/testdata/acp-usage-cli.mjs
acp-usage-contract-ok
```

## ACP prompt 队列与取消

同一 session 上并发 `session/prompt` 返回各自的 messageId 并按 FIFO 串行执行；
`session/cancel` 取消正在执行的 turn 并丢弃队列里的等待请求，以 `state_update`
`idle` + `stopReason: cancelled` 收尾；`session/close` 与 `session/resume` 切换也会
取消当前 turn。

```mooncram
$ node tests/cram/testdata/acp-queue-cli.mjs
acp-queue-contract-ok
```

## ACP OpenCode Go GLM-5.3

离线 mock Chat Completions 验证 `PIM_PROVIDER=opencode-go`、`PIM_MODEL=glm-5.3`
和 `OPENCODE_API_KEY`：请求携带 `x-opencode-session`、reasoning effort 为
thinking 配置，文本回复经 ACP v2 update 流式返回，且图片 prompt 因能力未声明被拒绝。

```mooncram
$ node tests/cram/testdata/opencode-acp-cli.mjs
opencode-acp-contract-ok
```

## MCP 工具

离线桩验证用户级 `mcp.json` 的连接、环境变量展开、失败 server 跳过，以及
`codemode` 脚本调用 MCP 工具时拿到完整 `CallToolResult`（包括 `isError` 结果）：

```mooncram
$ node tests/cram/testdata/mcp-cli.mjs
mcp-contract-ok
```

ACP 模式使用同一个配置连接 MCP，并把工具接入会话；进程退出时关闭 stdio 子进程：

```mooncram
$ node tests/cram/testdata/mcp-acp-cli.mjs
mcp-acp-contract-ok
```

## 搜索超长命令输出

命令输出只展示首尾时，可以按提示搜索完整日志，找到中间的错误及行号。

```mooncram
$ node tests/cram/testdata/command-preview-cli.mjs
2:FAIL middle
```
