---
defaults:
  environment:
    DEEPSEEK_API_KEY: ""
---

# pim CLI 使用与参数契约

这些示例直接调用 `pim.exe` native 构建产物；`moon cram test` 会先构建项目并把它放入 `PATH`。本文件只覆盖不需要 provider 的本地行为；需要 mock provider、ACP client 或 MCP 子进程的离线契约在 `tests/integration/`，不作为使用示例混进这里的转录。

## 顶层 Help

`pim --help` 把用法输出到 stdout 并以 0 退出:

```mooncram
$ pim.exe --help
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
  --provider <provider>        provider: deepseek, opencode, opencode-go, or openai-codex (default deepseek) [env: PIM_PROVIDER]
  --model <model>              model id (default deepseek-v4-flash, glm-5.3, or gpt-6.3-astra) [env: PIM_MODEL]
  --tools <tools>              comma-separated tools to enable (default: bash,write,edit,codemode,web_search,web_fetch) [env: PIM_TOOLS]
```

`pim acp --help` 在进入 stdio 循环前打印 ACP 用法并以 0 退出,不读凭证、不碰网络:

```mooncram
$ pim.exe acp --help
Usage: pim acp

Serve the Agent Client Protocol (ACP) over stdio. Connect Zed or Devin and
configure it to launch `pim acp`.

Sessions are stored under the config directory, keyed by the session's
working directory. Configuration is read from flags or the environment:

  --provider, PIM_PROVIDER   provider: deepseek, opencode, opencode-go, openai-codex
  --model, PIM_MODEL         model id (default deepseek-v4-flash, glm-5.3, or gpt-6.3-astra)
  --thinking, PIM_THINKING   thinking effort: low, high, or max
  --append-system-prompt <text>  extra text appended after the built-in system prompt
  --append-system-prompt-file <path>  read the extra system prompt from a file
  PIM_CONFIG_DIR             directory for auth.json, mcp.json, and config.json (default ~/.pim)
  PIM_TOOLS                  comma-separated tools (default bash,write,edit,codemode,web_search,web_fetch)
  PIM_BASH_BACKGROUND_AFTER_S  foreground seconds before bash moves to the background (default 300)
  PIM_CUA_REPL               set 1 to enable cua_repl (overrides config.json)
  XDG_CONFIG_HOME            base directory for the global AGENTS.md (default ~/.config)
  DEEPSEEK_API_KEY           API key used when auth.json has none
  OPENCODE_API_KEY           API key for opencode / opencode-go
```

## 会话参数

会话默认落盘到 `<config>/sessions/--<cwd 转义>--/`,`--no-session` 关闭落盘,
`-c` 续写最新会话、`-r <前缀>` 按名字前缀续写。

两个参数互斥,这一条在参数阶段就被拒绝 —— 不读凭证、不碰网络:

```mooncram {output_stream: stderr}
$ pim.exe --no-session -c -p hi
Error: --no-session cannot be combined with --continue/--resume
[1]
```

`-c` 与 `-r` 同理互斥 —— 隐式让其中一个优先会无声忽略用户指定的选择器:

```mooncram {output_stream: stderr}
$ pim.exe -c -r xyz -p hi
Error: --continue cannot be combined with --resume
[1]
```

`-r` 找不到会话同样是错误。这里使用空的配置目录,默认会话目录下自然一个会话都没有:

```mooncram
$ mkdir -p auth-absent
```

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=auth-absent DEEPSEEK_API_KEY=sk-fake pim.exe -r xyz -p hi
Error: no session matches 'xyz'
[1]
```

## 没有 -p

没有 `-p` 时按 print 模式处理,必须有提示词 —— 诊断写入 stderr,退出码为 1:

```mooncram {output_stream: stderr}
$ pim.exe
Error: no prompt (pass -p <prompt>)
[1]
```

## 未实现的 --mode rpc

`--mode` 只支持 text/json(与 pi 一致,rpc 未实现),错误同样是单行诊断:

```mooncram {output_stream: stderr}
$ pim.exe --mode rpc -p hi
Error: mode 'rpc' is not supported yet
[1]
```

## 选项缺值

`-p` 缺省值由 argparse 拒绝;诊断写入 stderr(丢弃 usage 块),退出码为 1:

```mooncram {output_stream: stderr}
$ pim.exe -p
Error: a value is required for '-p' but none was supplied
[1]
```

## 未知选项

```mooncram {output_stream: stderr}
$ pim.exe --bogus
Error: unexpected argument '--bogus' found
[1]
```

## 非法 --mode 取值

`--mode` 只接受 `text` 或 `json`;非法取值在接触 provider 之前被拒绝,
诊断写入 stderr,退出码为 1:

```mooncram {output_stream: stderr}
$ pim.exe --mode yaml -p hi
Error: invalid mode 'yaml' (expected text or json)
[1]
```

## 凭证来源与顺序

凭证按 `auth.json` → 环境变量的顺序解析: pi 的顺序是 `--api-key` → `auth.json` → env,pim 还没有 `--api-key`。
配置目录由 `PIM_CONFIG_DIR` 覆盖,默认 `~/.pim`。

目录存在但没有 `auth.json`、`DEEPSEEK_API_KEY` 也没配时失败,退出码 1:

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=auth-absent pim.exe -p hi
Error: no DeepSeek API key (set DEEPSEEK_API_KEY, or add a "deepseek" entry to auth-absent/auth.json)
[1]
```

`auth.json` 存在但 JSON 损坏时明确报错(不静默降级到环境变量):

```mooncram
$ mkdir -p auth-invalid-json
```

```mooncram
$ cat > auth-invalid-json/auth.json <<'EOF'
> { nope
> EOF
```

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=auth-invalid-json pim.exe -p hi
Error: auth-invalid-json/auth.json is not valid JSON: Invalid character 'n' at line 1, column 2
[1]
```

`deepseek` 条目存在但不是 api_key 形状时同样报错 —— 拼错的条目如果被环境变量
悄悄兜住,用户很难解释“为什么换了 key 没生效”:

```mooncram
$ mkdir -p auth-oauth-credential
```

```mooncram
$ cat > auth-oauth-credential/auth.json <<'EOF'
> {"deepseek": {"type": "oauth", "access": "x"}}
> EOF
```

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=auth-oauth-credential pim.exe -p hi
Error: auth-oauth-credential/auth.json: "deepseek" is not an api_key credential (expected {"type": "api_key", "key": "sk-..."})
[1]
```

`key` 为空同样不算凭证:

```mooncram
$ mkdir -p auth-empty-key
```

```mooncram
$ cat > auth-empty-key/auth.json <<'EOF'
> {"deepseek": {"type": "api_key", "key": ""}}
> EOF
```

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=auth-empty-key pim.exe -p hi
Error: auth-empty-key/auth.json: "deepseek" is not an api_key credential (expected {"type": "api_key", "key": "sk-..."})
[1]
```

## openai-codex 登录

pim login openai-codex 用 ChatGPT 账号做 OAuth PKCE 登录,凭证写进
<config>/auth.json 的 openai-codex 条目;帮助不触网:

```mooncram
$ pim.exe login --help
Usage: pim login openai-codex [--manual]

Sign in with ChatGPT for the openai-codex provider and save OAuth
credentials to <config>/auth.json.

  --manual    print the authorization URL and read the pasted redirect
              URL or authorization code from stdin
  -h, --help  show this help
```

不支持的 login/logout 目标直接拒绝:

```mooncram {output_stream: stderr}
$ pim.exe login
Error: login supports only 'pim login openai-codex [--manual]'
[1]
```

```mooncram {output_stream: stderr}
$ pim.exe logout
Error: logout supports only 'pim logout openai-codex'
[1]
```

pim logout openai-codex 只删 openai-codex 条目,保留其他 provider:

```mooncram
$ mkdir -p auth-codex
```

```mooncram
$ cat > auth-codex/auth.json <<'EOF'
> {
>   "deepseek": {"type": "api_key", "key": "sk-fake"},
>   "openai-codex": {"type": "oauth", "access": "a", "refresh": "r", "expires": 1, "accountId": "acct"}
> }
> EOF
```

```mooncram
$ PIM_CONFIG_DIR=auth-codex pim.exe logout openai-codex
Removed OpenAI OAuth credentials from auth-codex/auth.json.
```

```mooncram
$ cat auth-codex/auth.json
{
  "deepseek": {
    "type": "api_key",
    "key": "sk-fake"
  }
}
```

## @file 附件

位置参数里以 `@` 开头的条目是文件附件(pi `fileArgs`):图片文件按魔数
嗅探后 base64 内联成 image 块并带 `Image <abs> [mime]` 标签,文本文件展开为 `<file name="abs">` 文本块;
两者都只挂在首条消息上。不存在的路径是单行错误:

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=auth-absent DEEPSEEK_API_KEY=sk-fake pim.exe --no-session -p hi @missing.png
Error: File not found: */missing.png (glob)
[1]
```

## config.json

`config.json` 是可选配置(例如 bash 转后台的阈值);损坏时在调用模型之前
报错退出,不静默忽略:

```mooncram
$ mkdir -p config-invalid-json
```

```mooncram
$ cat > config-invalid-json/config.json <<'EOF'
> { nope
> EOF
```

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=config-invalid-json DEEPSEEK_API_KEY=sk-fake pim.exe --no-session -p hi
Error: config-invalid-json/config.json is not valid JSON: Invalid character 'n' at line 1, column 2
[1]
```

```mooncram
$ mkdir -p config-invalid-cua
```

```mooncram
$ cat > config-invalid-cua/config.json <<'EOF'
> { "cuaRepl": { "enabled": "yes" } }
> EOF
```

```mooncram {output_stream: stderr}
$ PIM_CONFIG_DIR=config-invalid-cua DEEPSEEK_API_KEY=sk-fake pim.exe --no-session -p hi
Error: config-invalid-cua/config.json: cuaRepl.enabled must be a boolean
[1]
```
