# ADR 0006: Embedded Native QuickJS Codemode for pim CLI

- Status: Accepted
- Date: 2026-12-25
- Supersedes: ADR 0005 中“pim 本地执行必须通过外部 VM Server”的结论；不取代 `VmChannel` 远程协议与高隔离部署方案

## Context

[ADR 0005](0005-remote-codemode-sandbox.md) 为了获得 OS 进程与 Wasm 线性内存双重隔离，把 codemode 执行层放到外部 VM Server / Node sidecar，并把 `sdk/codemode` 固定为纯 MoonBit 协议宿主包。这个决定的安全边界仍然正确，但给 `pim` CLI 与 ACP 带来了运行时依赖：用户必须另外安装 Node.js、分发 `scripts/codemode-sidecar.mjs`，并安装 `@earendil-works/pi-codemode`，否则 `PIM_TOOLS=bash,codemode` 不能工作。

`pim` 的首要本地形态是单用户 CLI / coding agent，而不是多租户托管沙箱。对这个形态重新评估后，可以明确放松 ADR 0005 中最严格的内存隔离要求：QuickJS 的语言与能力隔离已经能阻止普通脚本直接访问文件系统、网络、进程和环境变量；不再把“主动利用 QuickJS C 内存破坏漏洞读取宿主内存”列为本地 CLI 默认必须防御的威胁。

上游 `pi-codemode` 的关键安全语义仍必须保留：每次执行全新 VM、`lockdown()` 原型冻结、无 timers / filesystem / process capability、工具只能经宿主显式注入、输出与 store 限额、内存限制、interrupt budget、超时与取消清理。

## Decision

### 1. 新增 `sdk/codemode/embedded` 作为 native-only 下游包

`sdk/codemode` 继续保持纯 MoonBit 协议包，不内嵌 C 代码；`sdk/codemode/embedded` 依赖它并提供 `launch_vm() -> &VmChannel`。包边界为：

```text
sdk/codemode              # 协议、宿主状态机、VmChannel seam
    ↑
sdk/codemode/embedded     # native-only QuickJS backend
sdk/codemode/node_sidecar # Node/Wasm sidecar backend（启动 node codemode-sidecar.mjs）
    ↑
sdk/coding_agent          # 默认 launcher 选择
```

embedded 实现接收与 Node sidecar 相同的 `StartVmRequest` / `HostToVmMessage` JSON，并发出相同的非 deterministic `VmToHostMessage` JSON。它不绕过协议，也不要求宿主状态机了解 QuickJS。

### 2. 同进程 pthread 运行 vendored QuickJS-NG

`quickjs-ng` 以 git submodule 放在 `sdk/codemode/embedded/vendor/quickjs`，固定到与 `quickjs-wasi 3.2` 相同的 QuickJS `v0.17.0`。每次执行创建一个 pthread，线程中只运行 C 与 QuickJS，不执行 MoonBit 代码、不操作 MoonBit 对象引用计数；工具调用仍在主线程 async event loop 中执行。

跨线程边界只传递复制后的字节：

- VM → host：C bridge 生成协议 JSON，进入 mutex 保护队列，并向 non-blocking pipe 写一个字节唤醒主线程；队列有字节/消息高水位，超过后 VM 线程等待 host drain，避免绕过 QuickJS heap limit 造成宿主 OOM；
- host → VM：工具结果序列化后进入 condvar 队列，VM 在 idle 时等待；
- close：设置 interrupt flag、唤醒 condvar、`pthread_join`，再释放 C 侧资源。

prelude 与 `@earendil-works/pi-codemode 1.0` 的 `PRELUDE_SOURCE` 同源，提交为 `prelude.js` 并嵌入二进制；`just sync-codemode-prelude` 用于升级依赖后重新提取。

### 3. `sdk/coding_agent` 默认使用 embedded launcher

未显式传 `vm_launcher` 时，`new_codemode_tool_definition` 使用 embedded QuickJS；因此 native `pim` 分发物不再依赖 Node sidecar。设置 `PIM_CODEMODE_SIDECAR` 可切回 Node sidecar，用于协议对照、调试或需要更强隔离的本地运行；远程 VM / WebSocket 仍通过既有 `vm_launcher` seam 接入。

### 4. deterministic execution 暂不支持

embedded backend 当前拒绝带 `deterministic` 的 start frame。现有 `Codemode::execute` 始终使用非 deterministic mode，因此 CLI / coding agent 路径不受影响。需要 deterministic replay、`started` fingerprint、`idle` 或 `during` 帧的调用方必须使用上游 Node/Wasm sidecar或远程 VM。

## Threat Model

embedded backend 保护的是**语言与能力边界**：

- 脚本拿不到 `std`、`os`、`process`、`require` 或宿主文件描述符；
- 文件、网络、进程和凭证能力只能通过宿主显式注入的工具获得；
- 每次执行是新的 QuickJS runtime/context，跨执行状态只能经协议中的 store snapshot 显式传递；
- heap limit、stack limit、output/store limit 与 interrupt budget 仍生效。

embedded backend **不提供** native memory isolation：

- QuickJS 与 `pim` 共享进程地址空间。QuickJS C 引擎或 `vm_worker.c` 中的内存破坏漏洞理论上可读写宿主内存，包括 provider API key 与其它会话数据；
- QuickJS native crash 会直接终止 `pim` 进程；
- 取消依赖 QuickJS interrupt handler 的合作式轮询。若脚本卡在很少见且长时间不轮询 interrupt 的 native builtin 中，`pthread_join` 可能阻塞宿主 event loop；in-process 线程无法像子进程一样安全强杀。

因此，embedded backend 适用于单用户 CLI、coding agent 与测试场景；多租户服务、 hostile workload 或要求内存级隔离的部署应继续使用远程 Wasm sandbox / sidecar。

## Rationale

### 1. 用明确威胁模型换取单二进制可用性

对本地 CLI 来说，用户本来就会把 shell 工具、工作目录文件和 provider 凭证托付给 `pim` 进程。模型生成代码最主要的现实风险是意外或受 prompt injection 驱动地调用过强能力；QuickJS 不暴露这些能力时，语言级隔离已经覆盖大部分风险。相比要求每个用户安装 Node，接受“无法防御 C 内存 exploit”的残余风险更符合 pim CLI 的部署目标。

### 2. 保留上游语义，而不是重新发明 sandbox

实现复用 quickjs-ng 版本、上游 prelude、`StartVmRequest` 协议和 interrupt budget 语义。C bridge 只做消息搬运，不重新实现 tool declaration、output shaping、store limit 或 lockdown。黑盒 parity 测试用同一组输入比较 embedded 与 Node sidecar 的宿主侧结果，避免“能 eval JS”但语义漂移。

### 3. pthread 是当前约束下成本最低的 embedded 形态

MoonBit native runtime 的引用计数与 cycle collector 不是多线程安全的，`moonbitlang/async` 的 thread pool 也只执行 C job，不执行任意 MoonBit closure。因此 VM 线程严格保持为 C/QuickJS-only，MoonBit 侧只做复制、队列 drain 与 async pipe 等待。这个约束比“把解释器或工具逻辑移到 worker thread”简单，也避免在 foreign thread 中触碰 MoonBit对象。

## Alternatives Considered

### 1. hidden self-subprocess 运行 native QuickJS

把 `pim __codemode-vm` 作为同一二进制的隐藏子进程，可恢复 OS 进程隔离并允许 timeout 后 kill。代价是需要自 spawn、参数/environment 过滤、子进程生命周期与跨平台 process 管理；崩溃或僵尸进程处理也比 pthread 复杂。当前先接受 in-process threat model；如果之后需要更强默认隔离，可复用同一 `VmChannel` seam 增加该 backend。

### 2. WASI QuickJS + wasm5 / Wasmtime / WAMR

Wasm linear memory 能恢复内存隔离，但需要引入或实现 Wasm runtime、重写 WASI driver，并解决 CPU 性能、构建体积和 runtime 成熟度问题。quickjs-wasi 语义已经由上游维护；在 pim 内复刻整套 host ABI 的工程量明显高于 native pthread。

### 3. Bun-compiled sidecar

单文件 Bun binary 能最快复用上游 runtime，但 gzip 后仍约 23 MB，并且每个 OS/arch 都要分发很大的 artifact。它适合作为临时分发方案，不适合作为 pim 的长期内置执行引擎。

### 4. 继续只支持 Node sidecar

安全边界最强且语义最准，但不满足 embedded codemode 的核心需求：干净安装的 CLI / ACP 不应要求用户额外安装 Node 和 sidecar 文件。

## Consequences

### Gained

- `PIM_TOOLS=bash,codemode` 在 native `pim` 干净安装后即可工作，无需 Node.js；
- `sdk/codemode` 的纯协议边界与外部 VM 扩展能力保持不变；
- embedded 与 Node sidecar 可以互相作为黑盒对照实现；
- quickjs-ng 用 submodule 固定上游 commit，升级与偏离审计明确。

### Cost / Risk

- native build 需要编译 QuickJS C 源码，构建时间与 binary size 增加；
- `vm_worker.c` 仍是手写多线程 C glue，需要保持小型、只传 bytes，并在 review 中重点审计内存所有权；
- 同进程方案不防御 QuickJS native memory exploit，crash 会带崩宿主；
- deterministic mode 与高隔离部署仍依赖外部 Wasm/Node sandbox；
- Mooncakes 包与 CI checkout 必须包含 submodule 内容，release workflow 需要 recursive checkout。
