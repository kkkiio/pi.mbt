# AGENTS.md

## Project Structure Guide

### Repo Structure & Important Files

```text
.
├── AGENTS.md
├── README.md
├── justfile
├── moon.mod
├── package.json              # dev/test deps for codemode sidecar + README screenshot
├── scripts/
│   ├── codemode-sidecar.mjs  # Node codemode sandbox sidecar (SDK use)
│   └── screenshot/           # Toad tmux capture + xterm renderer
├── cmd/
│   └── pim/                  # native pim 可执行入口: ACP agent + print 模式
│       ├── main.mbt
│       ├── config.mbt        # 用户配置目录与凭证读取(PIM_CONFIG_DIR / auth.json)
│       └── io.mbt            # native stdout/stderr
├── sdk/                      # 库代码(agent 组装与 provider 集成)
│   ├── acp_agent/            # ACP v1 agent server: session/prompt 队列、事件翻译
│   ├── agent_loop/           # agent 事件循环与消息类型
│   ├── agent_session/        # 会话、journal、listener、tool registry
│   ├── coding_agent/         # agent 组装、system prompt、bash 工具、@file 附件、输出累加
│   ├── codemode/             # JS sandbox 协议与执行
│   ├── providers/            # LLM provider
│   │   └── faux/             # 脚本化假 provider(测试基建)
│   ├── session_storage/      # JSONL journal 与 session files
│   ├── tools/                # 工具定义
│   │   └── codemode_tool/    # codemode 工具:描述、执行、输出整形
│   └── transcript/           # 会话记录渲染
└── tests/
    ├── cram/                 # CLI/ACP 契约离线测试转录(由 moon cram test 执行)
    │   ├── cli.md
    │   └── testdata/         # 隔离配置目录 + 本地 mock HTTP 桩
    └── live/                 # 真实 provider 测试转录(opt-in,需 DEEPSEEK_API_KEY)
        └── deepseek.md
```

### 参考项目

- [Pi](https://github.com/earendil-works/pi)
- [openseek](https://github.com/moonbitlang/openseek)
- [ACP SDK](https://github.com/colmugx/acp.mbt)

## Domain Language

- **pi** — 上游 TypeScript coding agent(https://github.com/earendil-works/pi),pim 的行为对齐目标。
- **pim** — 本项目的 native CLI 产物,通过 `pim acp` 提供 ACP agent,也保留 `-p` print 模式。
- **ACP** — Agent Client Protocol;第三方 UI（Toad、Zed、Devin 等）通过 stdio JSON-RPC 驱动 pim。
- **codemode** — 在 sandbox 中运行 js 代码的机制;CLI 默认不启用 codemode 工具,主要作为 SDK 能力保留。

## Policies & Mandatory Rules

### Black-Box Test Policy

只写黑盒测试: 通过公共 API 或 CLI 行为验证.
不要为了可测性, 添加 `_for_test` 公开符号、暴露私有类型、扩大 facade .

### CLI Contract Test Policy

CLI 契约由 `tests/cram/` 下的 `mooncram` 转录持续验证.

- 在对应的转录文件(`tests/cram/cli.md` 等)中同步行为.
- 涉及凭证的用例必须把 `PIM_CONFIG_DIR` 指向隔离目录,避免开发机的 `~/.pim/auth.json` 影响结果.
- 离线 provider 测试通过 `DEEPSEEK_BASE_URL` 指向本地 mock HTTP server,不用真实网络.

### Live Provider Test Policy

真实 provider 测试放在 `tests/live/`,与离线套件分离。
可以只断言稳定契约(如最终回复恰好为 `Paris`)，避免测试太脆弱。

### Github Issues Tracking Policy

创建 `enhancement` 时，只描述需求，不写方案。

### Less Comments

不要在实现代码里写注释。

API docs comments 写：

- 一句话用途
- 参数含义
- 返回值含义
- 边界条件/异常情况

## Operation Guide

日常迭代流程:

```bash
just check
just fmt
just test
just build
```

README 截图（需要 Toad、tmux、Chromium/Playwright）:

```bash
just screenshot
```

跑真实 provider 的 live 测试(需要 `DEEPSEEK_API_KEY`):

```bash
# 若本地存在 `.env` 会自动加载(just 内建 dotenv)
just eval
# 或者手动设置 key
DEEPSEEK_API_KEY=sk-... moon cram test --work-directory . tests/live
```

### PR Review

Github PR 配置了 codex review (on pr).
新提交的 PR 可以 watch [codex review check](.github/workflows/codex-review-check.yml) 来等待 review 结果.

Review 通过后可以 squash merge.
如果有 review 意见, 可以根据意见修复, 推送后 `@codex review` 重新 review.
如果 review 超过 3 次仍未通过, 可能是 PR 方向有误, 或者是 codex 理解不对, 停下并联系项目维护者沟通.
