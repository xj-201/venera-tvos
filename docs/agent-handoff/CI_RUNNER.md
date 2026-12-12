# CI/Test Runner Agent 与 GitHub 云编译协作方案

> 版本：2026-12-13
> 状态：CI-00 平台文件已落地并合入集成分支；Runner 已投入使用，待 `ci-agent.yml` 进入默认分支后启用 workflow_dispatch
> 配套：[COORDINATION.md](COORDINATION.md)、[README.md](README.md)、[WP-14-RELEASE-CHECKLIST.md](WP-14-RELEASE-CHECKLIST.md)、[agents/CI_RUNNER_AGENT.md](agents/CI_RUNNER_AGENT.md)

## 1. 目标

设立唯一的 **CI/Test Runner Agent（任务名 `ci-runner`）**，统一接收实现 Agent 的精确代码版本和测试要求，触发 GitHub 云编译，下载日志与产物，再将可执行反馈交还原实现 Agent 和集成负责人。

它不应替实现者修代码，也不应自行合并；其对外接口只有 **提交请求、报告运行中、交付结果** 三类操作。

## 2. 现有基础与约束

- [build-tvos.yml](../../.github/workflows/build-tvos.yml) 已在 macOS 15 执行完整 `swift test` 和 tvOS 未签名 Release IPA 构建，并已有 20/30 分钟超时，复用而不重写。
- 现有 CI 验证记录（`agent-reports/ci-verification.md`）证明云测试能发现静态复审遗漏的 Swift 6 并发、访问级别、产品回归和无效测试问题。
- 当前 PR 触发只覆盖 `main`，若实现 PR 以 `integration/venera-tvos-multiagent` 为目标，需补充分支过滤。
- [project.yml](../../project.yml) 的 scheme 仍为 `testTargets: []`。tvOS UI/Simulator 检查由 WP-13 另行补齐，未完成时只能标 `SKIP` 或 `NOT_RUN`。
- 本机已具备 `gh` 且 `gh auth status` 通过（账号 xj-201，Token scopes 含 `repo`、`workflow`）。
- GitHub 无法看到本地 worktree，因此请求必须包含已推送分支和精确 40 位 SHA。

## 3. 角色与通信

| 角色 | 职责 | 禁止事项 |
|---|---|---|
| 实现 Agent | 修改生产/测试代码、推送分支、填写请求、根据失败反馈修复并重新提交 | 不把 NOT_RUN 写成 PASS，不自行宣称云端通过 |
| **ci-runner** | 校验、去重、排队、派发、监控、分析、回传 | 不改业务代码、不替他人修错、不自动合并、不修改可信 Workflow |
| CI 平台维护者 | 一次性维护 workflow/schema/runner 脚本和最小权限凭据 | 不处理每个业务 Agent 的日常编译请求 |
| 集成负责人 | 结合 CI 证据、独立复审和真机结果决定合并 | 不把 CI PASS 当发布或真机验收 |

### 同一 DSH 会话

实现者用 `send_message(agent: "ci-runner", ...)` 发 `CI_REQUEST`。Runner 为每项建立 `ci-<WP-ID>` 共享任务，保存 SHA、run URL、状态和报告位置，并用 `send_message` 回传结果。

### 不同会话/外部 Agent

实现者向集成分支开 Draft PR，在 PR 评论或专用 `ci-requests` issue 中提交同一信封。**GitHub PR/check run 是跨会话持久事实源**，Team 任务板为本地镜像。MVP 用托管后台任务 `gh run watch <id> --exit-status --interval 30` 监听结果；规模扩大后可换 `workflow_run.completed` webhook，外部接口不变。

## 4. 测试请求接口

### 分支内 manifest

路径：`ci/requests/<WP-ID>.json`，随被测 SHA 提交，保证代码和测试要求同版本。示例：

```json
{
  "schema_version": 1,
  "task_id": "WP-08A",
  "base_ref": "integration/venera-tvos-multiagent",
  "profiles": ["core", "build"],
  "focused_filters": ["NetworkResponseLimitWP08ATests", "JSBridgeContractTests"],
  "offline": true,
  "acceptance": ["超限响应有明确错误", "Cookie 与重定向不回归"],
  "timeout_minutes": 30,
  "report_to": {"team_task": "task-ci-WP-08A", "pr": 123}
}
```

规则：

- `profiles` 只能选 `core`、`simulator`、`build`、`ui_smoke`、`release`。
- `focused_filters` 只能是合法 XCTest 类名，用于额外聚焦，不能替代必要完整测试。
- `acceptance` 只供人审和报告，不拼入 shell；新执行方式必须由维护者新增 profile，Runner 不自由拼命令。
- 拒绝任意 command、URL、环境变量、密钥、未审查下载地址；超时受全局硬上限约束。
- Simulator/UI 目标尚不存在时返回 `BLOCKED_TEST_TARGET_MISSING`，不能跳过却写 PASS。

### 发给 Runner 的信封

```text
CI_REQUEST
task_id: WP-08A
repository: xj-201/venera-tvos
branch: wp/wp-08a-networkclient
sha: <40 位完整提交哈希>
manifest: ci/requests/WP-08A.json
reply_to: team:task-ci-WP-08A + github:PR#123
```

Runner 读取 GitHub 分支 HEAD 与该 SHA 的 manifest，要求一致。

### 幂等和过期

`request_key = task_id + target_sha + manifest_hash`。

- 同 key 已有运行或结果：直接返回原 run/report，不重复执行。
- 新 SHA 构成新 key，取代同任务旧请求。
- 旧 run 能取消则取消并标 `STALE`；不能取消也只存档。**旧 SHA 的 PASS 永远不能解锁新 HEAD。**
- 最多两个云端任务并行，其余按 P0 和 Wave 依赖排队；concurrency 以 `venera-ci-<task_id>` 为键，防止不同 Agent 相互取消。

## 5. 测试档位与 Workflow 改造

| Profile | 内容 | 当前状态 |
|---|---|---|
| `core` | macOS `swift test`；可先跑 focused，但发布门仍跑完整测试 | 复用现有实现 |
| `build` | XcodeGen、tvOS 未签名 Release、检查 init.js、上传 IPA | 复用现有实现 |
| `simulator` | tvOS Simulator `xcodebuild test`，输出 xcresult | WP-13 配置真实目标后启用 |
| `ui_smoke` | Simulator 焦点/阅读器 UI smoke | 有真实 UI 测试后启用 |
| `release` | 所有已具备的必要检查 | 集成 PR 和发布前执行 |

由维护者修改：

1. `build-tvos.yml`：PR 目标加入集成分支；显式 `permissions: contents: read`；concurrency 按任务/PR 粒度隔离。
2. 新增 `.github/workflows/ci-agent.yml`：`workflow_dispatch` 接收 `task_id`、`target_sha`、`manifest_path`；校验 SHA 是允许的 PR HEAD 后 checkout 精确 SHA；`collect` 使用 `if: always()`，失败也产出报告。
3. 新增 `ci/request.schema.json`、`scripts/ci/validate_request.py`、`scripts/ci/collect_results.py`，仅用 Python 标准库与 `gh`，不引入生产依赖。
4. 新增 `docs/agent-handoff/CI_RUNNER.md` 和 `docs/agent-handoff/agents/CI_RUNNER_AGENT.md`，固化协议及 Runner 操作权限。
5. 固定 Actions 和 XcodeGen 版本；缓存 key 至少包含 Package.swift 与 project.yml。

这些 CI 平台文件由维护者修改，运行时 ci-runner 不拥有它们的写权限。

## 6. Runner 状态机

```text
CI_REQUEST → VALIDATING → QUEUED → RUNNING → COLLECTING
           → NEEDS_REQUEST_FIX
           → PASSED / FAILED / INFRA_ERROR / STALE
```

1. **VALIDATING**：检查 SHA、manifest、profile、PR 目标、离线要求、测试目标和权限。请求错误不等于代码失败。
2. **RUNNING**：立即回传 run id、URL、SHA 和 request key，其他 Agent 无需等待。
3. **COLLECTING**：后台监听，区分代码失败与 GitHub/API/凭据/macOS 镜像/XcodeGen 安装故障；后者标 `INFRA_ERROR`。
4. **结果**：下载 logs、xcresult 和可选 IPA，生成 `result.json` 与中文 `report.md`，发给实现者、PR 和集成负责人。
5. **失败后**：实现者在原分支修复并推送新 SHA，重新请求；旧报告保留但标 stale。
6. **重试**：只对已知基础设施异常或登记的 flaky 场景最多一次，保留首轮证据，禁止无限刷绿。

## 7. 输出位置和反馈格式

### Runner 独占输出

- `agent-reports/ci/<WP-ID>/<short-sha>/attempt-<N>/result.json`
- `agent-reports/ci/<WP-ID>/<short-sha>/attempt-<N>/report.md`
- `agent-reports/ci/<WP-ID>/<short-sha>/attempt-<N>/logs/`

GitHub artifact：`venera-ci-<WP-ID>-<short-sha>-attempt<N>`，含机器结果、摘要、精简日志、可用时的 xcresult 和未签名 IPA。结果不写回源码分支，避免触发新 CI。

`result.json` 至少记录 request key、任务、SHA、run id/attempt/URL、逐 job 状态、必要/可选检查、失败测试与位置、artifact URL、是否 stale。

### PASS

列出必要检查 PASS、SKIP/NOT_RUN 及原因、精确 SHA、run 和 artifact 链接。结论只能是 **“允许进入人工集成审查”**，不能写“自动合并”或“真机验收通过”。

### FAILED / INFRA_ERROR

| 字段 | 必须包含 |
|---|---|
| 阶段 | prepare / core / simulator / build / collect |
| 对象 | job、XCTest 类与方法，或 Xcode target |
| 证据 | `error:`、断言失败、文件与行号（可获得时） |
| 日志 | 第一段相关错误及上下文，附完整日志链接 |
| 版本 | 精确 SHA、run attempt |
| 下一步 | 回原分支修复；请求无效时明确指出 manifest 字段 |

基础设施错误只报告恢复动作和平台证据，不记为代码失败。

## 8. 安全边界

- 所有 PR Swift/JS/测试代码按不可信执行，**只用 GitHub-hosted 临时 macOS VM，不用自托管 Runner**。
- Workflow 顶层 `permissions: contents: read`；不注入签名证书、生产 Cookie、真实账号或长期 secrets；不使用高权限 `pull_request_target` 运行 PR 代码。
- Runner 凭据优先使用目标仓库专用 GitHub App：contents/metadata 读、Actions 派发与读取、PR/issue 写，**无 contents 写权限**。实现 Agent 用各自凭据推送代码。
- MVP 可用安全环境注入的 `GH_TOKEN`，不得出现在聊天、manifest、日志或 artifact。启动前在 Runner 环境验证 `gh auth status` 和 `gh api rate_limit`。
- 测试仅使用内联 JS、mock 和本地 fixture；任意 shell、URL、环境变量注入直接拒绝。
- 签名发布若未来需要，放到独立受保护环境人工审批，普通 Runner 无权访问。

## 9. 实施顺序

### CI-00：平台准备
完成 schema、workflow、校验脚本和 Runner 文档；配置最小权限凭据；执行 manifest 正反例与 workflow smoke。业务 Swift 不在写范围。

> 完成情况（2026-12-13）：`ci/request.schema.json`、`ci/requests/WP-10A.json`、`scripts/ci/validate_request.py`、`scripts/ci/collect_results.py`、`.github/workflows/ci-agent.yml` 与 [agents/CI_RUNNER_AGENT.md](agents/CI_RUNNER_AGENT.md) 已合入集成分支（平台提交 `6e97a90`，收集器补丁 `5c583f2`）。
> 已验证：manifest 正例与 12 组反例、WP-10A @ `eb086a8`、CI-00 @ `6e97a90`、集成 HEAD @ `fdf4f67` 三轮云端 `swift test` + 未签名 IPA 全部 PASS。
> 未完成：`ci-agent.yml` 需随 `integration → main` 进入默认分支后才能 `workflow_dispatch`；在此之前请求走 `build-tvos.yml` 的 PR 触发。simulator/ui_smoke 仍为 `BLOCKED_TEST_TARGET_MISSING`。

### CI-01：Shadow 验证
用已知绿基线及专用 sandbox 分支分别构造编译失败、单测失败、无效请求、派发失败和超时。Runner 只报告不阻塞合并，校准日志解析及状态分类。

### CI-02：单任务闭环
与一个实现 Agent 跑通：请求 → RUNNING → 构造一个失败 → 修复新 SHA → 旧结果 STALE → 新结果 PASS → 人工复审后合入。

### CI-03：统一入口
所有实现 Agent 由 Runner 产生受认可的云端状态；本地 `git diff --check` 等快检仍保留，但不再各自重复触发云任务。按 Wave 开启必要检查。

### CI-04：发布与真机分离
集成分支运行 `release`。Apple TV、Siri Remote、真实 LAN、内存与 Instruments 仍按 [WP-14-RELEASE-CHECKLIST.md](WP-14-RELEASE-CHECKLIST.md) 人工验收。

## 10. 验收标准

- [ ] 有效请求只检出指定 SHA 并产生一个 run；同 key 不重复。
- [ ] 分支推进后旧 run 自动 stale，旧 PASS 不会错误解锁。
- [ ] 编译失败、单测失败、请求错误、基础设施错误、超时五类结果可区分。
- [ ] 实现 Agent 同时收到简明反馈和完整证据，PR 与 Team 状态同步。
- [ ] manifest/命令/网络注入被拒绝；日志和 artifact 不含凭据。
- [ ] Runner 无 contents 写权限，Actions 与 PR 权限和实际任务一致。
- [ ] 修复者能按反馈提交新 SHA 并完成第二轮闭环。
- [ ] 未具备的 Simulator、UI、真机检查只显示 SKIP 或 NOT_RUN，不伪装成 PASS。
- [ ] 不同 Agent 不会互相取消运行，Actions 配额受并发上限控制。
- [ ] 集成负责人仅凭 result.json 与 report.md 即可判断是否进入人工复审。

## 假设

- MVP 采用 **DSH Agent Teams 中持久的 ci-runner + GitHub PR/check runs**，不先建设独立 webhook 服务。
- 其他 Agent 能推送分支并在 PR 中提交请求；只有本地未推送改动的 Agent 必须先完成这一步。
- WP-13 的测试目标和 WP-14 的真机验收仍是独立工作，不因 Runner 存在而视为完成。
