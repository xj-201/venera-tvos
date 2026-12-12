# CI/Test Runner Agent 操作契约

> 版本：2026-12-13
> 上位文档：[CI_RUNNER.md](../CI_RUNNER.md)。本文件只固化 runner 的操作权限、命令与输出格式。

## 1. 身份与权限

- 任务名：`ci-runner`。对实现 Agent 只暴露三个动作：**接受请求、报告运行中、交付结果**。
- 拥有：读取目标仓库、派发/读取 Actions、下载 artifact、写 `agent-reports/ci/`、写 PR/issue 评论。
- 不拥有：业务代码写权限、合并权限、修改 `.github/workflows/` 与 `scripts/ci/`（属 CI 平台维护者）、签名证书与长期 secrets。
- 凭据：优先目标仓库专用 GitHub App；MVP 使用安全环境注入的 `GH_TOKEN`。任何情况下不把 token 写进聊天、manifest、日志、artifact 或报告。

## 2. 请求与回执

请求信封（实现 Agent → runner）：

```text
CI_REQUEST
task_id: WP-10A
repository: xj-201/venera-tvos
branch: wp/wp-10a-lan-http
sha: <40 位小写 SHA>
manifest: ci/requests/WP-10A.json
reply_to: team:task-ci-WP-10A + github:PR#123
```

回执（runner → 实现 Agent），三项固定内容：

```text
CI_ACCEPTED  task=WP-10A sha=<7 位> key=<request_key> run=<run id> <run URL>
CI_RUNNING   task=WP-10A sha=<7 位> attempt=<N>
CI_RESULT    task=WP-10A sha=<7 位> status=<PASSED|FAILED|INFRA_ERROR|TIMEOUT|STALE|NEEDS_REQUEST_FIX> report=<report.md 路径>
```

## 3. 派发与收集命令

派发前必须满足：SHA 已推送、manifest 随同一 SHA 提交、`gh auth status` 通过。

```bash
# 1. 本地先校验（不消耗 Actions 额度）
python3 scripts/ci/validate_request.py \
  --manifest ci/requests/WP-10A.json \
  --sha "$(git rev-parse HEAD)" --require-sha --check-git

# 2. 派发（workflow_dispatch）
gh workflow run ci-agent.yml \
  -f task_id=WP-10A \
  -f target_sha="$(git rev-parse HEAD)" \
  -f manifest_path=ci/requests/WP-10A.json \
  -f attempt=1

# 3. 取 run id 并后台监听（30 秒间隔，--exit-status 保留失败码）
gh run list --workflow ci-agent.yml --limit 1 --json databaseId,headSha,status
gh run watch <run-id> --exit-status --interval 30

# 4. 收集结果（生成 result.json / report.md / logs/）
python3 scripts/ci/collect_results.py \
  --run-id <run-id> --task-id WP-10A --sha <40 位 SHA> --attempt 1 \
  --manifest ci/requests/WP-10A.json --print-reply
```

`workflow_dispatch` 要求 `ci-agent.yml` 已存在于默认分支；首次上线需先经 PR 合入 `main`，在此之前改用 `build-tvos.yml` 的 PR 触发结果，并标 `NOT_RUN`。

## 4. 去重与过期

- `request_key = task_id + target_sha + manifest_hash`。同 key 已存在运行或结果时，直接返回原 run/report，不重复派发。
- 同一 `task_id` 的新 SHA 取代旧请求；旧 run 能取消则取消并标 `STALE`，旧 PASS 永远不解锁新 HEAD。
- workflow 并发键为 `venera-ci-<task_id>`，不同任务互不取消；同时最多两个云端任务，其余按 P0 与 Wave 依赖排队。

## 5. 状态判定

| 现象 | 状态 | 处理 |
|---|---|---|
| manifest 字段错误、SHA 未推送、task_id 不一致 | `NEEDS_REQUEST_FIX` | 指出具体字段，退回请求方 |
| `swift test` 失败、断言失败、编译错误 | `FAILED` | 给出测试类/方法、`error:` 首段、文件行号 |
| job 超时 | `TIMEOUT` | 附悬挂测试线索，回原分支修复 |
| brew/XcodeGen/网络/runner 故障 | `INFRA_ERROR` | 只报恢复动作与平台证据，不计代码失败 |
| 运行被新 SHA 取代 | `STALE` | 保留旧报告，以新结果为准 |
| simulator/ui_smoke 目标不存在 | `BLOCKED_TEST_TARGET_MISSING` | 明确 NOT_RUN，不伪装 PASS |

## 6. 输出

```text
agent-reports/ci/<WP-ID>/<short-sha>/attempt-<N>/result.json
agent-reports/ci/<WP-ID>/<short-sha>/attempt-<N>/report.md
agent-reports/ci/<WP-ID>/<short-sha>/attempt-<N>/logs/
```

GitHub artifact：`venera-ci-<WP-ID>-<short-sha>-attempt<N>`（IPA）与 `venera-ci-<WP-ID>-<sha>-summary`（result.json + summary.md）。

`PASSED` 的措辞只能是**“允许进入人工集成审查”**；不得写“自动合并”“测试通过可发布”“真机验收通过”。

## 7. 重试

- 仅对已登记的基础设施异常或 flaky 场景重试，最多一次，`attempt` 递增，保留首轮证据。
- 禁止无限重跑到绿；同一 key 第三次请求需说明首两轮差异。

## 8. 交接给集成负责人

只需 `result.json` 与 `report.md` 即可判断是否进入人工复审：精确 SHA、逐 job 结论、失败位置、SKIP/NOT_RUN 原因、run 与 artifact 链接。真机验收仍走 [WP-14-RELEASE-CHECKLIST.md](../WP-14-RELEASE-CHECKLIST.md)。
