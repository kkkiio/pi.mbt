# AGENTS.md

## Project Structure Guide

### Repo Structure & Important Files

```text
.
├── AGENTS.md
├── README.md
├── justfile
├── moon.mod
├── package.json
├── scripts/
│   ├── codemode-sidecar.mjs  # Node codemode sandbox sidecar (SDK use)
│   ├── extract-codemode-prelude.mjs  # 从上游 pi-codemode 提取 embedded prelude
│   ├── test-acp-tck.mjs      # pinned uvx ACP TCK v2 conformance runner
│   └── test-acpx.mjs         # pinned acpx 真实客户端 ACP e2e(mock provider)
├── cmd/
│   └── pim/                  # native pim 可执行入口: ACP agent + print 模式
│       ├── main.mbt
│       ├── config.mbt        # 用户配置目录、config.json、环境变量与凭证读取
│       └── io.mbt            # native stdout/stderr
├── sdk/
│   ├── acp_agent/            # pim ACP v2 adapter: session/prompt 队列、事件翻译、持久化
│   ├── acp_v2/               # 原生 ACP v2 protocol 类型/编解码
│   ├── ndjson/               # NDJSON 行分帧的 jsonrpc Transport
│   ├── agent_loop/           # agent 事件循环与消息类型
│   ├── agent_session/        # 会话、journal、listener、tool registry
│   ├── bgjobs/               # 后台 job registry: id/状态/日志/watcher/等待与停止
│   ├── coding_agent/
│   ├── codemode/             # sandbox 协议与执行
│   │   ├── embedded/         # native embedded QuickJS VM backend
│   │   └── node_sidecar/     # Node/Wasm sidecar VM backend
│   ├── providers/            # LLM provider
│   │   └── faux/             # 脚本化假 provider(测试基建)
│   ├── session_storage/      # JSONL journal 与 session files
│   ├── tools/                # 工具定义
│   │   ├── bash_tool/        # bash 工具与本地执行层
│   │   ├── bg_job_tool/      # job_list/job_output/job_stop/job_wait 工具
│   │   └── codemode_tool/    # codemode 工具:描述、执行、输出整形
│   ├── xfs/                  # 文件系统 API 与输出累加/spill 文件
│   └── trajectory_snapshot/  # 轨迹快照渲染(YAML)
└── tests/
    ├── cram/                 # 直接调用 pim.exe 的 CLI 使用/参数契约转录
    │   └── cli.md
    ├── integration/          # MoonBit 离线端到端包: mock provider/ACP client/MCP 子进程
    │   ├── support_*_test.mbt # harness: 沙箱、子进程、ACP 客户端、mock provider、SSE
    │   └── *_test.mbt        # 按主题划分的离线契约(需 PIM_E2E=1 才运行)
    └── live/                 # 真实 provider 测试转录(opt-in,需 DEEPSEEK_API_KEY)
        └── deepseek.md
```

### 参考项目

- [Pi](https://github.com/earendil-works/pi)
- [openseek](https://github.com/moonbitlang/openseek)

## Domain Language

- **pi** — 上游 TypeScript coding agent(https://github.com/earendil-works/pi),pim 的行为对齐目标。
- **pim** — 本项目的 native CLI 产物,通过 `pim acp` 提供 ACP agent,也保留 `-p` print 模式。
- **ACP** — Agent Client Protocol;第三方 UI（Zed、Devin、Toad 等）通过 stdio JSON-RPC 驱动 pim。
- **codemode** — 在 sandbox 中运行 js 代码的机制。

## Policies & Mandatory Rules

### Black-Box Test Policy

只写黑盒测试: 通过公共 API 或 CLI 行为验证.

### CLI Contract Test Policy

CLI 的使用方式与本地参数契约由 `tests/cram/` 下的 `mooncram` 转录持续验证.

- 转录是面向使用者的示例,必须直接调用 `pim.exe`(`moon cram test` 会把 native 产物目录放入 `PATH`),不要包一层 `moon run` 或测试驱动程序.
- 在对应的转录文件(`tests/cram/cli.md` 等)中同步行为.
- ACP agent 的协议语义(版本矩阵、usage、队列/取消、hosted 翻译、job 提醒、会话列表与回放)在 `sdk/acp_agent` 的测试里进程内覆盖: `serve(config, transport=...)` 注入内存 transport 和脚本化 LLM,不启动进程.
- `tests/integration/` 只放必须跨进程且需要手术刀控制的离线契约(print 模式与 `--mode json`、provider 路由、MCP 子进程生命周期、协议版本降级协商),由 `PIM_E2E=1 moon test tests/integration` 运行(`just integration` 会先 `moon build`);不要把它们伪装成 cram 使用示例. 正常使用旅程(一次性 exec、跨进程会话 resume)由 `scripts/test-acpx.mjs` 用真实 ACP 客户端 acpx 驱动(pinned 版本, mock provider),不要为此扩展 integration 的自写 ACP client.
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

跑真实 provider 的 live 测试(需要 `DEEPSEEK_API_KEY`):

```bash
# 若本地存在 `.env` 会自动加载(just 内建 dotenv)
just eval
# 或者手动设置 key
DEEPSEEK_API_KEY=sk-... moon cram test tests/live
```

### PR Workflow

GitHub PRs are gated by [Codex Review Check](.github/workflows/codex-review-check.yml) (`require-lgtm: true`) and structured by [`.github/PULL_REQUEST_TEMPLATE.md`](.github/PULL_REQUEST_TEMPLATE.md).

When asked to open or update a PR (e.g. after aligning on a design/spec):

1. **Write a high-signal PR description**: Read [`.github/PULL_REQUEST_TEMPLATE.md`](.github/PULL_REQUEST_TEMPLATE.md) and fill out every section following its inline guidance as an implementation report for the human.
2. **Self-heal CI & Codex Review in the background**:
   - Wait for checks with `gh pr checks --watch`.
   - If CI or `Codex Review Gate` fails, inspect the failure with `gh run view <run-id> --log-failed`. Fix valid findings (or reply with reasoning and resolve the thread), push, and trigger `@codex review` as instructed until the current `HEAD` receives an LGTM.
   - Update the PR description if fixes introduce new plan drifts or findings worth noting.
3. **Hand off for human merge (or escalate)**:
   - Once CI and `Codex Review Gate` pass on the current `HEAD`, stop and share the PR URL with the maintainer to review and merge — do **not** merge the PR yourself.
   - Stop early and discuss with the maintainer if the review loop does not pass after 3 rounds or a finding requires changing the agreed design/spec.
